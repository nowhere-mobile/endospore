package main

// NWP-20261221-06 -- call relay R5b, the signalling leg (docs/call-relay.md 4.3, 4.4, 5.1, 6.3; section 14 R5b).
//
// Phone A's RELAY-RING (relay_ring_verb.go) and phone B's RELAY-OPEN (relay_open.go) each start one session here. The
// session joins the rendezvous (relay_rv.go) and finishes the Noise KK handshake there (relay_noise.go). Then it
// carries four one-byte verbs: ACCEPT, WON, TAKEN and CANCEL. The first ACCEPT that reaches phone A wins.
//
// THE FRAME FORMAT IS AN ENGINEERING CHOICE, not a decision (docs/call-relay.md 6.3, marked (engineering)):
//   - phone B's first binary frame is the handshake frame: 'H' | SHA-256(hs1) (32 bytes) | msg2 (Noise message 2,
//     empty payload; the media leg puts the DTLS fingerprint there later). The digest tells phone A which pairing's
//     initiator to finish. relayNoiseFinish spends its state whatever the outcome, so phone A never tries a msg2 on
//     a state that the digest does not name;
//   - every later frame, both ways, is one relayNoiseTransport frame whose plaintext is exactly one byte: 1 ACCEPT
//     (B to A), 2 WON (A to the winner), 3 TAKEN (A to every other B), 4 CANCEL (A to every B but a winner), 5
//     HANGUP (A to the winner, or the winner to A; NWP-20261227-16). Anything else ends that channel (class
//     "bad-frame"): a HANGUP from a channel that did not win, or one that reaches phone B before WON, too.
//
// THE HANG-UP LEG BETWEEN THE PHONES (NWP-20261227-16, docs/call-relay.md 5.4): relaySigEnd sends HANGUP before it
// ends a session, phone B only after it WON and phone A to its winner only, sealed and written under the session's mu
// as relaySigAccept writes ACCEPT. Phone A publishes its winner and sends WON in one step under that mu, so HANGUP
// never comes before WON. The phone that gets HANGUP records "ended" and ends its session (class "hangup"); phone A
// records "ended" when its winner's channel leaves, too (class "left"), and each side records "ended" at its own
// relaySigEnd (class "end").
//
// A SECOND PHONE B OF THE SAME PROFILE answers a pairing whose initiator another channel already finished. DECIDED
// 2026-12-01 (docs/product-decisions.md, "two call relay answers and the forum's recovery code", answer 2), built by
// NWP-20261223-07: phone A mints a fresh initiator for that pairing (relayNoiseInitiator, its own ephemeral: never the
// spent state, never a shared one), keeps it on that channel only, and sends the channel 'K' | msg1 (plaintext, Noise
// message 1 with an empty payload, exactly relayNoiseMsg1Len bytes; the prologue is unchanged). Phone B answers with a
// normal handshake frame 'H' | SHA-256(that msg1) | msg2 and replaces its transport; it resends an ACCEPT it already
// sent under the old one. A channel gets at most one 'K': its next 'H' must name that msg1, and anything else ends it
// (class "bad-handshake"). Phone B takes 'K' once, before any transport frame: a later or second 'K' is "bad-frame",
// a 'K' that does not authenticate "bad-handshake". Every handshake state stays one-use. The keys a fresh handshake
// needs stay in RAM for the session only and are zeroed when it ends (relaySigRekeyKeys).
//
// NOTHING RUNS WHILE NOWHERE_CALL_RELAY IS OFF: each worker records the outcome "off" and dials nothing. Every
// goroutine starts through goSafe. Each log line is one fixed class (relaySigLog): never an id, a digest, a channel
// number, a phone number, a key or a URL. The outcomes stay in RAM and go at the role's TTL.
//
// relaySigAccept, relaySigOutcome and relaySigEnd are called by RELAY-ACCEPT, RELAY-OUTCOME and RELAY-HANGUP
// (relay_verbs.go, NWP-20261227-15), which the session chooser and the gate send. Left: phone A's call-control hand-off
// in the reserved chooser services, the libwebrtc JNI binding and the media leg. The TURN grant the rendezvous returns
// is not used here: the media leg uses it.

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"os"
	"sync"
	"time"
)

const (
	relaySigFrameH     = 'H'         // the first byte of phone B's handshake frame
	relaySigFrameK     = 'K'         // the first byte of phone A's fresh message 1 to one channel
	relaySigSumLen     = sha256.Size // SHA-256(hs1)
	relaySigVerbAccept = 1           // B to A
	relaySigVerbWon    = 2           // A to the winner
	relaySigVerbTaken  = 3           // A to every other B
	relaySigVerbCancel = 4           // A to every B but a winner
	relaySigVerbHangup = 5           // A to the winner, or the winner to A (relaySigEnd)
)

// Vars so tests can shorten them; production never changes them.
var (
	relaySigJoinTries = 3           // phone B's joins in all: B can reach the rendezvous id before A
	relaySigJoinGap   = time.Second // between two of phone B's joins
)

// relaySigBeforeRekeySend, when set, runs on phone A's worker just before it sends a channel 'K'. Nil in production;
// a test holds 'K' back with it, so it can order phone B's frames against it without a timing race.
var relaySigBeforeRekeySend func()

// relaySigRekeyKeys is what a fresh handshake for one pairing needs. Phone A: priv is its relay device private key and
// pub the profile's relay public key. Phone B: priv is the profile's relay private key and pub phone A's relay device
// public key. prologue is relayNoisePrologue(call id, rendezvous id). RAM only; zero ends its use.
type relaySigRekeyKeys struct {
	priv     [32]byte
	pub      [32]byte
	prologue []byte
}

// zero clears the keys and the prologue in place.
func (k *relaySigRekeyKeys) zero() {
	if k == nil {
		return
	}
	clear(k.priv[:])
	clear(k.pub[:])
	clear(k.prologue)
}

// relaySigSnap is one pairing's half of a call as phone A's session sees it: SHA-256(hs1), the initiator state, and
// the keys a fresh initiator for a second phone B of that pairing needs. RELAY-RING takes the snapshot before the
// session starts, so the session never reads relayCallTable. relaySigRunA zeroes keys when it returns.
type relaySigSnap struct {
	hs1Sum [relaySigSumLen]byte
	state  *relayNoiseInitiatorState
	keys   relaySigRekeyKeys
}

// relaySigHFrame is phone B's handshake frame: 'H' | sum | msg2.
func relaySigHFrame(sum [relaySigSumLen]byte, msg2 []byte) []byte {
	frame := make([]byte, 0, 1+relaySigSumLen+len(msg2))
	frame = append(frame, relaySigFrameH)
	frame = append(frame, sum[:]...)
	return append(frame, msg2...)
}

// relaySigRekeyA mints phone A's fresh initiator for one pairing: its own ephemeral, never a snapshot's state. It
// returns the 'K' frame and the state.
func relaySigRekeyA(k *relaySigRekeyKeys) ([]byte, *relayNoiseInitiatorState, error) {
	msg1, st, err := relayNoiseInitiator(k.priv, k.pub, k.prologue)
	if err != nil {
		return nil, nil, err
	}
	return append([]byte{relaySigFrameK}, msg1...), st, nil
}

// relaySigRekeyB is phone B on a 'K' frame's msg1: a fresh responder with the same keys and prologue. It returns the
// transport and the handshake frame that answers it.
func relaySigRekeyB(k *relaySigRekeyKeys, msg1 []byte) (*relayNoiseTransport, []byte, error) {
	hs, err := newRelayNoiseHandshake(false, k.priv[:], k.pub[:], k.prologue, relayNoiseFreshEphemeral)
	if err != nil {
		return nil, nil, err
	}
	if _, err := hs.readMessage1(msg1); err != nil {
		return nil, nil, err
	}
	msg2, err := hs.writeMessage2(nil)
	if err != nil {
		return nil, nil, err
	}
	t, _, err := hs.finish()
	if err != nil {
		return nil, nil, err
	}
	return t, relaySigHFrame(sha256.Sum256(msg1), msg2), nil
}

// relaySigKey names one session: the role ('a' or 'b') and the call id, so phone A and phone B share one process in
// tests.
type relaySigKey struct {
	role   byte
	callID [relayRingIDLen]byte
}

// relaySigSession is one live session. The start hook reserves it before the worker starts, so a cancel that comes
// before the dial is kept.
type relaySigSession struct {
	key     relaySigKey
	started bool // guarded by relaySigMu: a worker claimed this session

	cancel     chan struct{} // closed by relaySigCancelA / relaySigCancelB
	end        chan struct{} // closed by relaySigEnd
	done       chan struct{} // closed when the worker has returned
	cancelOnce sync.Once
	endOnce    sync.Once

	mu       sync.Mutex
	c        *relayRvClient       // the joined client from phone B's handshake frame or phone A's win; nil after the end
	t        *relayNoiseTransport // phone B: the transport, set with c; phone A: the winner's transport
	ch       byte                 // phone A: the winner's channel, set with c
	won      bool                 // phone B: WON arrived
	accepted bool                 // phone B: ACCEPT was sent
	ready    int                  // phone A: the channels with a transport
	ref      string               // phone B: profileRefV2 of the session that opened the ring, RAM only
}

func (s *relaySigSession) signalCancel() { s.cancelOnce.Do(func() { close(s.cancel) }) }
func (s *relaySigSession) signalEnd()    { s.endOnce.Do(func() { close(s.end) }) }

func (s *relaySigSession) cancelled() bool {
	select {
	case <-s.cancel:
		return true
	default:
		return false
	}
}

type relaySigOutcomeEntry struct {
	class   string
	expires time.Time
	seq     uint64 // which relaySigSetOutcome wrote it: an older expiry job leaves a newer outcome alone
	ref     string // phone B: the ref of the session for key when the outcome was kept (RELAY-OUTCOME's check), RAM only
}

var (
	relaySigMu       sync.Mutex
	relaySigSessions = map[relaySigKey]*relaySigSession{}
	relaySigOutcomes = map[relaySigKey]relaySigOutcomeEntry{}
	relaySigSeen     = map[string]int{} // how many times each class was logged: tests wait on it
	relaySigSeq      uint64             // the last seq given to an outcome, under relaySigMu
)

// relaySigLog writes one fixed class. Never pass it an id, a digest, a channel, a number, a key or a URL.
func relaySigLog(class string) {
	relaySigMu.Lock()
	relaySigSeen[class]++
	relaySigMu.Unlock()
	fmt.Fprintf(os.Stderr, "[logind] relay-sig: %s\n", class)
}

// relaySigSetOutcome keeps class as the outcome of key for ttl and drops every outcome past its time. An expiry job
// removes the outcome at ttl even when nothing reads or writes an outcome again, so a call's id and outcome never stay
// in RAM past its TTL. The job removes only the outcome this call wrote: a newer outcome for key keeps its own time.
// The outcome keeps the ref of the live session for key (phone B: the session that opened the ring), so RELAY-OUTCOME
// can check its reader after relaySigRelease has removed that session (NWP-20261227-15).
func relaySigSetOutcome(key relaySigKey, class string, ttl time.Duration) {
	now := time.Now()
	relaySigMu.Lock()
	ref := ""
	if s := relaySigSessions[key]; s != nil {
		ref = s.ref
	}
	for k, e := range relaySigOutcomes {
		if !now.Before(e.expires) {
			delete(relaySigOutcomes, k)
		}
	}
	relaySigSeq++
	seq := relaySigSeq
	relaySigOutcomes[key] = relaySigOutcomeEntry{class: class, expires: now.Add(ttl), seq: seq, ref: ref}
	relaySigMu.Unlock()
	goSafe("relay-sig-expire", func() {
		time.Sleep(ttl)
		relaySigExpire(key, seq)
	})
}

// relaySigExpire removes the outcome of key if it is still the one with seq.
func relaySigExpire(key relaySigKey, seq uint64) {
	relaySigMu.Lock()
	defer relaySigMu.Unlock()
	if e, ok := relaySigOutcomes[key]; ok && e.seq == seq {
		delete(relaySigOutcomes, key)
	}
}

// relaySigFinish logs class and keeps it as the outcome.
func relaySigFinish(key relaySigKey, class string, ttl time.Duration) {
	relaySigSetOutcome(key, class, ttl)
	relaySigLog(class)
}

// relaySigOutcome is the last outcome of the session of role ("a" or "b") for callID, or "" when there is none or it
// has gone. Phone A: off, no-join, accepted, cancelled, unanswered, ended. Phone B: off, no-join, bad-handshake, won,
// taken, cancelled, unanswered, ended, bad-frame.
func relaySigOutcome(role string, callID [relayRingIDLen]byte) string {
	class, _ := relaySigOutcomeRef(role, callID)
	return class
}

// relaySigOutcomeRef is relaySigOutcome with the ref the outcome kept ("" for phone A, or when no session had key).
func relaySigOutcomeRef(role string, callID [relayRingIDLen]byte) (class, ref string) {
	if role != "a" && role != "b" {
		return "", ""
	}
	key := relaySigKey{role: role[0], callID: callID}
	relaySigMu.Lock()
	defer relaySigMu.Unlock()
	e, ok := relaySigOutcomes[key]
	if !ok {
		return "", ""
	}
	if !time.Now().Before(e.expires) {
		delete(relaySigOutcomes, key)
		return "", ""
	}
	return e.class, e.ref
}

func relaySigNewSession(key relaySigKey) *relaySigSession {
	return &relaySigSession{key: key, cancel: make(chan struct{}), end: make(chan struct{}), done: make(chan struct{})}
}

// relaySigReserve registers a session for key before its worker starts; nil when a live session already has key (the
// caller then keeps that session and drops its own).
func relaySigReserve(key relaySigKey, ref string) *relaySigSession {
	relaySigMu.Lock()
	defer relaySigMu.Unlock()
	if relaySigSessions[key] != nil {
		return nil
	}
	s := relaySigNewSession(key)
	s.ref = ref
	relaySigSessions[key] = s
	return s
}

// relaySigClaim gives a worker the session reserved for key, or registers one; nil when another worker has it.
func relaySigClaim(key relaySigKey) *relaySigSession {
	relaySigMu.Lock()
	defer relaySigMu.Unlock()
	if s := relaySigSessions[key]; s != nil {
		if s.started {
			return nil
		}
		s.started = true
		return s
	}
	s := relaySigNewSession(key)
	s.started = true
	relaySigSessions[key] = s
	return s
}

// relaySigRelease removes s from the registry (only s: never a later session for the same key) and closes done.
func relaySigRelease(s *relaySigSession) {
	relaySigMu.Lock()
	if relaySigSessions[s.key] == s {
		delete(relaySigSessions, s.key)
	}
	relaySigMu.Unlock()
	close(s.done)
}

func relaySigLookup(key relaySigKey) *relaySigSession {
	relaySigMu.Lock()
	defer relaySigMu.Unlock()
	return relaySigSessions[key]
}

// relaySigPump hands the client's events to the worker until quit closes.
func relaySigPump(c *relayRvClient, quit chan struct{}) <-chan relayRvEvent {
	evs := make(chan relayRvEvent)
	goSafe("relay-sig read", func() {
		for {
			ev, _ := c.Recv(0)
			select {
			case evs <- ev:
			case <-quit:
				return
			}
			if ev.Kind == relayRvClosed {
				return
			}
		}
	})
	return evs
}

// relaySigMatch is the index of the snapshot whose hs1 digest is sum, or -1.
func relaySigMatch(snaps []relaySigSnap, sum [relaySigSumLen]byte) int {
	for i := range snaps {
		if snaps[i].hs1Sum == sum {
			return i
		}
	}
	return -1
}

// relaySigStartA is RELAY-RING's hook, called just before the push. A var so tests can record the call.
var relaySigStartA = relaySigStartAGo

// relaySigStartAGo reserves phone A's session for callID and starts relaySigRunA on it.
func relaySigStartAGo(callID, rvID [relayRingIDLen]byte, snaps []relaySigSnap) {
	if relaySigReserve(relaySigKey{role: 'a', callID: callID}, "") == nil {
		for i := range snaps {
			snaps[i].keys.zero()
		}
		relaySigLog("dup")
		return
	}
	goSafe("relay-sig a", func() { relaySigRunA(callID, rvID, snaps) })
}

// relaySigChanA is one B channel as phone A sees it.
type relaySigChanA struct {
	t        *relayNoiseTransport      // nil until the channel's handshake frame finishes an initiator
	ignored  bool                      // the channel ended (no-match, spent, bad-handshake, bad-frame): its frames are dropped
	rekeyed  bool                      // phone A sent this channel its one 'K'; never cleared
	fresh    *relayNoiseInitiatorState // this channel's own fresh initiator, after 'K'
	freshSum [relaySigSumLen]byte      // SHA-256 of the 'K' frame's msg1
}

// relaySigRunA is phone A's session for one call: it joins as role a, finishes one initiator per channel by the
// handshake frame's digest, and picks the first ACCEPT. It returns when the call is cancelled with no winner, when
// nobody accepts within relayCallTTL, at relaySigEnd, or when the socket ends.
func relaySigRunA(callID, rvID [relayRingIDLen]byte, snaps []relaySigSnap) {
	defer func() {
		for i := range snaps {
			snaps[i].keys.zero()
		}
	}()
	key := relaySigKey{role: 'a', callID: callID}
	s := relaySigClaim(key)
	if s == nil {
		relaySigLog("dup")
		return
	}
	defer relaySigRelease(s)
	ttl := relayCallTTL
	if !relayFlagOn() {
		relaySigFinish(key, "off", ttl) // phone A: nothing dialled
		return
	}
	deadline := time.NewTimer(ttl)
	defer deadline.Stop()
	if s.cancelled() {
		relaySigFinish(key, "cancelled", ttl)
		return
	}
	c, err := relayRvDial(issueGatewayURL(), hex.EncodeToString(rvID[:]), "a")
	if err != nil {
		relaySigFinish(key, "no-join", ttl)
		return
	}
	defer c.Close()
	defer func() { // before c.Close: relaySigEnd never sends on a closed client
		s.mu.Lock()
		s.c, s.t, s.ch = nil, nil, 0
		s.mu.Unlock()
	}()
	quit := make(chan struct{})
	defer close(quit)
	evs := relaySigPump(c, quit)

	chans := map[byte]*relaySigChanA{}
	spent := make([]bool, len(snaps))
	var winner byte // 0: no winner yet
	ready := func() {
		n := 0
		for _, ca := range chans {
			if ca.t != nil && !ca.ignored {
				n++
			}
		}
		s.mu.Lock()
		s.ready = n
		s.mu.Unlock()
	}
	// sendLocked needs s.mu: every transport frame phone A sends is sealed and written under it, so relaySigEnd's
	// HANGUP never comes before the winner's WON.
	sendLocked := func(ch, verb byte) {
		ca := chans[ch]
		if ca == nil || ca.t == nil || ca.ignored {
			return
		}
		if ct, err := ca.t.Encrypt([]byte{verb}); err == nil {
			c.Send(ch, ct)
		}
	}
	send := func(ch, verb byte) {
		s.mu.Lock()
		sendLocked(ch, verb)
		s.mu.Unlock()
	}
	drop := func(ch byte, class string) {
		chans[ch] = &relaySigChanA{ignored: true}
		ready()
		relaySigLog(class)
	}
	cancelCh := s.cancel
	timeout := deadline.C
	for {
		select {
		case <-s.end:
			relaySigSetOutcome(key, "ended", ttl)
			relaySigLog("end")
			return
		case <-cancelCh:
			for ch, ca := range chans {
				if ca.t != nil && !ca.ignored && ch != winner {
					send(ch, relaySigVerbCancel)
				}
			}
			if winner == 0 {
				relaySigFinish(key, "cancelled", ttl)
				return
			}
			relaySigLog("cancelled")
			cancelCh = nil // the winner's session stays
		case <-timeout:
			if winner == 0 {
				relaySigFinish(key, "unanswered", ttl)
				return
			}
			timeout = nil
		case ev := <-evs:
			switch ev.Kind {
			case relayRvClosed:
				if winner == 0 {
					relaySigFinish(key, "ended", ttl)
				}
				return
			case relayRvLeft:
				delete(chans, ev.Channel)
				ready()
				if winner != 0 && ev.Channel == winner {
					relaySigSetOutcome(key, "ended", ttl) // the winner left
					relaySigLog("left")
					return
				}
			case relayRvFrame:
				ch, p := ev.Channel, ev.Payload
				ca := chans[ch]
				if ca == nil {
					ca = &relaySigChanA{}
					chans[ch] = ca
				}
				if ca.ignored {
					continue
				}
				if ca.t == nil {
					if len(p) <= 1+relaySigSumLen || p[0] != relaySigFrameH {
						continue // a channel's frame before its handshake is ignored
					}
					var sum [relaySigSumLen]byte
					copy(sum[:], p[1:1+relaySigSumLen])
					var state *relayNoiseInitiatorState
					if ca.rekeyed && sum == ca.freshSum {
						state, ca.fresh = ca.fresh, nil // this channel's own fresh initiator, spent below
					} else {
						i := relaySigMatch(snaps, sum)
						if ca.rekeyed {
							drop(ch, "bad-handshake") // one 'K' per channel: its next 'H' names that msg1 or ends it
							continue
						}
						if i < 0 {
							drop(ch, "no-match")
							continue
						}
						if spent[i] { // a second phone B of one profile: a fresh first message, on this channel only
							k, fresh, err := relaySigRekeyA(&snaps[i].keys)
							if err != nil {
								drop(ch, "bad-handshake")
								continue
							}
							ca.rekeyed, ca.fresh, ca.freshSum = true, fresh, sha256.Sum256(k[1:])
							if relaySigBeforeRekeySend != nil {
								relaySigBeforeRekeySend()
							}
							c.Send(ch, k)
							relaySigLog("rekey")
							continue
						}
						spent[i] = true
						state = snaps[i].state
					}
					_, t, _, err := relayNoiseFinish(state, p[1+relaySigSumLen:])
					if err != nil {
						if errors.Is(err, errRelayNoiseUsed) {
							drop(ch, "spent")
						} else {
							drop(ch, "bad-handshake")
						}
						continue
					}
					ca.t = t
					ready()
					relaySigLog("handshake")
					if winner != 0 {
						send(ch, relaySigVerbTaken) // the call was taken before this B finished
					}
					continue
				}
				pt, err := ca.t.Decrypt(p)
				if err == nil && len(pt) == 1 && pt[0] == relaySigVerbHangup && ch == winner { // the winner hung up
					relaySigSetOutcome(key, "ended", ttl)
					relaySigLog("hangup")
					return
				}
				if err != nil || len(pt) != 1 || pt[0] != relaySigVerbAccept { // a HANGUP from any other channel too
					drop(ch, "bad-frame")
					continue
				}
				if ch == winner {
					continue // the winner's ACCEPT again
				}
				if winner != 0 { // the call is taken: a later ACCEPT loses
					send(ch, relaySigVerbTaken)
					relaySigLog("taken")
					continue
				}
				winner = ch
				s.mu.Lock() // WON and the winner's publication in one step: relaySigEnd's HANGUP comes after WON
				sendLocked(ch, relaySigVerbWon)
				s.c, s.t, s.ch = c, ca.t, ch
				s.mu.Unlock()
				for o := range chans {
					if o != ch {
						send(o, relaySigVerbTaken)
					}
				}
				relaySigFinish(key, "accepted", ttl)
			}
		}
	}
}

// relaySigCancelA is RELAY-RING-CANCEL's hook: phone A sends CANCEL to every B but a winner, and ends the session
// when there is no winner.
func relaySigCancelA(callID [relayRingIDLen]byte) {
	if s := relaySigLookup(relaySigKey{role: 'a', callID: callID}); s != nil {
		s.signalCancel()
	}
}

// relaySigEnd ends both roles' sessions for callID, a winner's too. Each session first sends the other phone HANGUP
// when it can (relaySigSession.hangup); then it ends and records "ended". No session is a no-op.
func relaySigEnd(callID [relayRingIDLen]byte) {
	for _, role := range []byte{'a', 'b'} {
		if s := relaySigLookup(relaySigKey{role: role, callID: callID}); s != nil {
			s.hangup()
			s.signalEnd()
		}
	}
}

// hangup sends HANGUP, sealed and written under s.mu as relaySigAccept sends ACCEPT: phone A to its winner only, phone
// B to phone A only after WON. It sends nothing with no live transport (phone A before a win, phone B before its
// handshake frame or WON, either after its worker ended). A failed seal or write is not retried: the session ends.
func (s *relaySigSession) hangup() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.c == nil || s.t == nil {
		return
	}
	ch := byte(0) // phone B sends on channel 0
	if s.key.role == 'a' {
		if s.ch == 0 {
			return
		}
		ch = s.ch
	} else if !s.won {
		return
	}
	if ct, err := s.t.Encrypt([]byte{relaySigVerbHangup}); err == nil {
		s.c.Send(ch, ct)
	}
}

// relaySigStartB is RELAY-OPEN's hook, called after relayOpenPut. A var so tests can record the call.
var relaySigStartB = relaySigStartBGo

// relaySigStartBGo takes the matched responder for callID OUT of relayOpenTable (one use), reserves phone B's
// session with the opening session's ref, and starts relaySigRunB on it. When a live session already has callID, it
// keeps that session and drops the new responder (class "dup").
func relaySigStartBGo(callID, rvID [relayRingIDLen]byte) {
	relayOpenMu.Lock()
	e := relayOpenTable[callID]
	keys := &relaySigRekeyKeys{}
	if e != nil {
		relayOpenRemoveLocked(callID)
		keys.priv, keys.pub, keys.prologue = e.relayPriv, e.devPub, e.prologue // moved: the entry keeps no copy
		clear(e.relayPriv[:])
		clear(e.devPub[:])
		e.prologue = nil
	}
	relayOpenMu.Unlock()
	if e == nil || e.hs == nil {
		keys.zero()
		return
	}
	if relaySigReserve(relaySigKey{role: 'b', callID: callID}, e.ref) == nil {
		keys.zero()
		relaySigLog("dup")
		return
	}
	hs, sum := e.hs, e.hs1Sum
	goSafe("relay-sig b", func() { relaySigRunB(callID, rvID, hs, sum, keys) })
}

// relaySigRunB is phone B's session for one call: it joins as role b (again after a refusal, up to relaySigJoinTries
// joins relaySigJoinGap apart, since B can reach the id before A), sends the handshake frame, and waits for WON,
// TAKEN or CANCEL. A winner's session stays until relaySigEnd or the socket ends. Before any transport frame, one 'K'
// frame from phone A starts a fresh handshake with keys (a second phone B of one profile, see the file header). keys is
// zeroed when the session ends.
func relaySigRunB(callID, rvID [relayRingIDLen]byte, hs *relayNoiseHandshake, hs1Sum [relaySigSumLen]byte, keys *relaySigRekeyKeys) {
	defer keys.zero()
	key := relaySigKey{role: 'b', callID: callID}
	s := relaySigClaim(key)
	if s == nil {
		relaySigLog("dup")
		return
	}
	defer relaySigRelease(s)
	ttl := relayOpenTTL
	if !relayFlagOn() {
		relaySigFinish(key, "off", ttl) // phone B: nothing dialled
		return
	}
	deadline := time.NewTimer(ttl)
	defer deadline.Stop()
	var c *relayRvClient
	for try := 1; ; try++ {
		if s.cancelled() {
			relaySigFinish(key, "cancelled", ttl)
			return
		}
		var err error
		c, err = relayRvDial(issueGatewayURL(), hex.EncodeToString(rvID[:]), "b")
		if err == nil {
			break
		}
		if relayRvClass(err) != "refused" || try >= relaySigJoinTries {
			relaySigFinish(key, "no-join", ttl)
			return
		}
		gap := time.NewTimer(relaySigJoinGap)
		select {
		case <-gap.C:
		case <-s.cancel:
		case <-s.end:
			gap.Stop()
			return
		case <-deadline.C:
			gap.Stop()
			relaySigFinish(key, "unanswered", ttl)
			return
		}
		gap.Stop()
	}
	defer c.Close()
	defer func() {
		s.mu.Lock()
		s.c, s.t = nil, nil
		s.mu.Unlock()
	}()
	if s.cancelled() {
		relaySigFinish(key, "cancelled", ttl)
		return
	}
	msg2, err := hs.writeMessage2(nil)
	var t *relayNoiseTransport
	if err == nil {
		t, _, err = hs.finish()
	}
	if err != nil {
		relaySigFinish(key, "bad-handshake", ttl)
		return
	}
	if c.Send(0, relaySigHFrame(hs1Sum, msg2)) != nil {
		relaySigFinish(key, "ended", ttl)
		return
	}
	quit := make(chan struct{})
	defer close(quit)
	evs := relaySigPump(c, quit)
	s.mu.Lock()
	s.c, s.t = c, t
	s.mu.Unlock()
	relaySigLog("handshake")

	won := false
	rekeyed := false // phone A's one 'K' was taken
	opened := false  // a transport frame was accepted: no 'K' after it
	cancelCh := s.cancel
	timeout := deadline.C
	for {
		select {
		case <-s.end:
			relaySigSetOutcome(key, "ended", ttl)
			relaySigLog("end")
			return
		case <-cancelCh:
			if won {
				cancelCh = nil // relaySigCancelB spares a winner
				continue
			}
			relaySigFinish(key, "cancelled", ttl)
			return
		case <-timeout:
			if !won {
				relaySigFinish(key, "unanswered", ttl)
				return
			}
			timeout = nil
		case ev := <-evs:
			switch ev.Kind {
			case relayRvEnded, relayRvClosed:
				relaySigFinish(key, "ended", ttl)
				return
			case relayRvFrame:
				p := ev.Payload
				if !opened && !rekeyed && len(p) == 1+relayNoiseMsg1Len && p[0] == relaySigFrameK {
					rekeyed = true
					nt, frame, err := relaySigRekeyB(keys, p[1:])
					if err != nil {
						relaySigFinish(key, "bad-handshake", ttl)
						return
					}
					// Under s.mu, so a concurrent relaySigAccept writes its ACCEPT after the new 'H', on nt.
					s.mu.Lock()
					err = c.Send(0, frame)
					if err == nil && s.accepted { // an ACCEPT under the old transport: phone A could not read it
						var ct []byte
						if ct, err = nt.Encrypt([]byte{relaySigVerbAccept}); err == nil {
							err = c.Send(0, ct)
						}
					}
					if err == nil {
						s.t = nt
					}
					s.mu.Unlock()
					if err != nil {
						relaySigFinish(key, "ended", ttl)
						return
					}
					t = nt
					relaySigLog("rekey")
					continue
				}
				pt, err := t.Decrypt(p)
				if err != nil || len(pt) != 1 {
					relaySigFinish(key, "bad-frame", ttl)
					return
				}
				opened = true
				switch pt[0] {
				case relaySigVerbWon:
					if !won {
						won = true
						s.mu.Lock()
						s.won = true
						s.mu.Unlock()
						relaySigFinish(key, "won", ttl)
					}
				case relaySigVerbTaken:
					if won {
						continue // never after WON: phone A sends a winner nothing but WON
					}
					relaySigFinish(key, "taken", ttl)
					return
				case relaySigVerbCancel:
					if won {
						continue // phone A never sends CANCEL to the winner
					}
					relaySigFinish(key, "cancelled", ttl)
					return
				case relaySigVerbHangup:
					if !won { // HANGUP before WON: phone A sends it to its winner only
						relaySigFinish(key, "bad-frame", ttl)
						return
					}
					relaySigSetOutcome(key, "ended", ttl)
					relaySigLog("hangup")
					return
				default:
					relaySigFinish(key, "bad-frame", ttl)
					return
				}
			}
		}
	}
}

// relaySigAccept sends phone B's ACCEPT for callID: "sent" once the frame is written (and again after, without a
// second frame), "no-session" when phone B has no session that finished its handshake. Nothing calls it yet: the
// chooser verb that accepts is a later slice.
func relaySigAccept(callID [relayRingIDLen]byte) string {
	s := relaySigLookup(relaySigKey{role: 'b', callID: callID})
	if s == nil {
		return "no-session"
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.c == nil || s.t == nil {
		return "no-session"
	}
	if s.accepted {
		return "sent"
	}
	ct, err := s.t.Encrypt([]byte{relaySigVerbAccept})
	if err == nil {
		err = s.c.Send(0, ct)
	}
	if err != nil {
		return "no-session"
	}
	s.accepted = true
	relaySigLog("accept")
	return "sent"
}

// relaySigCancelB is RELAY-OPEN's cancel hook: it ends phone B's session for callID unless that session has WON.
func relaySigCancelB(callID [relayRingIDLen]byte) {
	s := relaySigLookup(relaySigKey{role: 'b', callID: callID})
	if s == nil {
		return
	}
	s.mu.Lock()
	won := s.won
	s.mu.Unlock()
	if !won {
		s.signalCancel()
	}
}
