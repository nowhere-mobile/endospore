package main

// NWP-20261220-20 -- call relay R4c, the rendezvous client (docs/call-relay.md 4.4, 5.2, 7; section 14 R4).
//
// Phone A (role a) and each phone B that rings (role b) meet at nowhere-cloud's GET /relay/rv/{id}, a WebSocket
// (nowhere-cloud internal/gateway/relay.go, NWC-20261214-01, slice R3). The gateway forwards opaque frames: every
// payload is already encrypted under the Noise handshake of call-relay.md 6.3, so this client never reads one either.
//
// THE WIRE, as the gateway serves it:
//   - refusals come BEFORE the upgrade, as an HTTP status (400, 404, 409, 429, 503): every non-101 is class "refused";
//   - the first server frame is TEXT {"rv":"joined","channel":N,"turn":{...}}: N is 0 for A and 1..8 for a B, and
//     "turn" (urls, username, credential, ttl) is absent when TURN is off. Anything else is class "bad-join";
//   - later TEXT frames: {"rv":"peer","channel":N} and {"rv":"left","channel":N} to A, {"rv":"ended"} to each B when A
//     leaves. Any other text frame is skipped;
//   - BINARY frames carry the signalling. From A, byte 0 is the target channel 1..8 and the rest goes to that B as it
//     is; from B, the frame goes to A behind B's channel byte. A zero-length binary frame is a keepalive and is never
//     forwarded. The gateway closes a sender whose frame is over 64 KiB, and a socket idle for 90 s.
//
// So this client caps every payload it sends at relayRvMaxPayload (64 KiB - 1), the same for both roles, and sends a
// zero-length keepalive every relayRvKeepalive (30 s), well inside the 90 s idle close.
//
// THE PLACEMENT IS AN ENGINEERING CHOICE, not a decision: the Noise handshake states it carries live in this daemon
// (relayCallTable, relayOpenTable), so the client lives beside them. Nothing calls it yet: phone A's RELAY-RING and
// phone B's RELAY-OPEN join it in R5b. It is refused while NOWHERE_CALL_RELAY is off, before any network.
//
// LEAST KNOWLEDGE: the per-call TURN credentials stay in RAM on the client and are dropped at Close. Each log line is
// one fixed class (relayRvLog). No URL, id, channel, payload, TURN username or credential is logged, and no error text
// either: the library's dial errors name the URL.

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/websocket"
)

const (
	relayRvMaxPayload = 64*1024 - 1 // the largest payload Send takes: A's frame is this plus its channel byte
	relayRvChannels   = 8           // B channels 1..8
	relayRvQueue      = 16          // events the reader may hold before Recv takes them
)

// Vars so tests can shorten them or trust a test server; production never changes them.
var (
	relayRvDialTimeout = 5 * time.Second  // dial, TLS, upgrade and the joined frame, together
	relayRvKeepalive   = 30 * time.Second // the gateway closes a socket idle for 90 s
	relayRvWriteWait   = 10 * time.Second // one write, a Send or a keepalive
	relayRvTLSConfig   *tls.Config        // nil: the system roots, full verification
)

// relayRvError carries one fixed class and nothing else, so an error that reaches a log cannot hold the URL.
type relayRvError struct{ class string }

func (e *relayRvError) Error() string { return "relay-rv: " + e.class }

// relayRvClass returns the class of an error relayRvDial or Send returned, or "" for any other error.
func relayRvClass(err error) string {
	var e *relayRvError
	if errors.As(err, &e) {
		return e.class
	}
	return ""
}

func relayRvLog(class string) {
	fmt.Fprintf(os.Stderr, "[logind] relay-rv: %s\n", class)
}

// relayRvFail logs class and returns it as an error.
func relayRvFail(class string) error {
	relayRvLog(class)
	return &relayRvError{class}
}

// relayRvTURN is the per-call TURN grant the joined frame carries (coturn use-auth-secret). RAM only.
type relayRvTURN struct {
	URLs       []string `json:"urls"`
	Username   string   `json:"username"`
	Credential string   `json:"credential"`
	TTL        int      `json:"ttl"`
}

// relayRvServerText is every server text frame: joined, peer, left, ended.
type relayRvServerText struct {
	RV      string       `json:"rv"`
	Channel *int         `json:"channel"`
	Turn    *relayRvTURN `json:"turn"`
}

// relayRvKind is what Recv yields.
type relayRvKind int

const (
	relayRvFrame  relayRvKind = iota + 1 // a binary frame: Channel is the B it came from (A), or the client's own (B)
	relayRvPeer                          // to A: a B joined on Channel
	relayRvLeft                          // to A: the B on Channel left
	relayRvEnded                         // to B: A left, which ends the rendezvous
	relayRvClosed                        // the socket is gone (Close, the server's close, a transport loss)
)

type relayRvEvent struct {
	Kind    relayRvKind
	Channel byte
	Payload []byte
}

// relayRvClient is one joined side of one rendezvous.
type relayRvClient struct {
	role    byte // 'a' or 'b'
	channel byte // 0 for A; 1..8 for a B
	ws      *websocket.Conn

	tmu  sync.Mutex
	turn *relayRvTURN // nil when the gateway's TURN is off, and after Close

	wmu    sync.Mutex // one writer at a time: Send and the keepalive
	events chan relayRvEvent
	done   chan struct{}
	once   sync.Once
	wg     sync.WaitGroup
}

// relayRvURL is the rendezvous URL on gateway (issueGatewayURL(): GATEWAY_URL, else NOWHERE_GATEWAY_DEFAULT, the same
// base push registers at): https becomes wss, the path is /relay/rv/<id> and the query role=a or role=b. It refuses
// an empty or non-https gateway, one with credentials, a query or a fragment, an id that is not 32 lowercase hex, and
// a role other than "a" or "b".
func relayRvURL(gateway, idHex, role string) (string, error) {
	if role != "a" && role != "b" {
		return "", errors.New("relay-rv: role")
	}
	if len(idHex) != 32 {
		return "", errors.New("relay-rv: id")
	}
	for i := 0; i < len(idHex); i++ {
		if c := idHex[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return "", errors.New("relay-rv: id")
		}
	}
	u, err := url.Parse(strings.TrimRight(gateway, "/"))
	if err != nil || u.Scheme != "https" || u.Host == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" ||
		u.Opaque != "" {
		return "", errors.New("relay-rv: gateway")
	}
	u.Scheme = "wss"
	u.Path = strings.TrimRight(u.Path, "/") + "/relay/rv/" + idHex
	u.RawPath = ""
	u.RawQuery = "role=" + role
	return u.String(), nil
}

// relayRvDial joins rendezvous idHex on gateway as role "a" (phone A) or "b" (a phone B). The classes it logs and
// returns: "off" (NOWHERE_CALL_RELAY is not on; nothing touched the network), "bad-url", "refused" (the gateway
// answered without the upgrade), "unreachable" (no upgrade for any other reason, the dial bound included), "bad-join"
// (the first frame was not a joined frame for this role). On success it logs "joined".
func relayRvDial(gateway, idHex, role string) (*relayRvClient, error) {
	if !relayFlagOn() {
		return nil, relayRvFail("off")
	}
	loc, err := relayRvURL(gateway, idHex, role)
	if err != nil {
		return nil, relayRvFail("bad-url")
	}
	// The gateway's websocket.Server has a nil Handshake, so it reads no Origin; the library requires one.
	lu, _ := url.Parse(loc)
	cfg, err := websocket.NewConfig(loc, "https://"+lu.Host)
	if err != nil {
		return nil, relayRvFail("bad-url")
	}
	cfg.TlsConfig = relayRvTLSConfig
	deadline := time.Now().Add(relayRvDialTimeout)
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()
	ws, err := cfg.DialContext(ctx)
	if err != nil {
		var de *websocket.DialError
		if errors.As(err, &de) && de.Err == websocket.ErrBadStatus {
			return nil, relayRvFail("refused")
		}
		return nil, relayRvFail("unreachable")
	}
	c := &relayRvClient{role: role[0], ws: ws, events: make(chan relayRvEvent, relayRvQueue), done: make(chan struct{})}
	// A B's frame reaches A behind its channel byte, so A may receive one byte more than a B.
	ws.MaxPayloadBytes = relayRvMaxPayload + 2
	if c.role == 'b' {
		ws.MaxPayloadBytes = relayRvMaxPayload + 1
	}
	if !c.join(deadline) {
		ws.Close()
		return nil, relayRvFail("bad-join")
	}
	ws.SetDeadline(time.Time{})
	relayRvLog("joined")
	c.wg.Add(2)
	goSafe("relay-rv-read", func() { defer c.wg.Done(); c.readLoop() })
	goSafe("relay-rv-keepalive", func() { defer c.wg.Done(); c.keepaliveLoop() })
	return c, nil
}

// relayRvCodec receives one data frame with its type. Ping, pong and close are the library's.
var relayRvCodec = websocket.Codec{
	Marshal: func(v interface{}) ([]byte, byte, error) { return v.([]byte), websocket.BinaryFrame, nil },
	Unmarshal: func(data []byte, payloadType byte, v interface{}) error {
		f := v.(*relayRvWire)
		f.text, f.data = payloadType == websocket.TextFrame, data
		return nil
	},
}

type relayRvWire struct {
	text bool
	data []byte
}

// join reads the first frame, bounded by deadline, and keeps its channel and TURN grant.
func (c *relayRvClient) join(deadline time.Time) bool {
	c.ws.SetDeadline(deadline)
	var f relayRvWire
	if relayRvCodec.Receive(c.ws, &f) != nil || !f.text {
		return false
	}
	var m relayRvServerText
	if json.Unmarshal(f.data, &m) != nil || m.RV != "joined" || m.Channel == nil {
		return false
	}
	n := *m.Channel
	switch {
	case c.role == 'a' && n == 0:
	case c.role == 'b' && n >= 1 && n <= relayRvChannels:
	default:
		return false
	}
	c.channel = byte(n)
	c.turn = m.Turn
	return true
}

// Channel is the channel the gateway gave this side: 0 for A, 1..8 for a B.
func (c *relayRvClient) Channel() byte { return c.channel }

// TURN returns a copy of the per-call TURN grant, or nil when the gateway sent none or the client is closed.
func (c *relayRvClient) TURN() *relayRvTURN {
	c.tmu.Lock()
	defer c.tmu.Unlock()
	if c.turn == nil {
		return nil
	}
	t := *c.turn
	t.URLs = append([]string(nil), c.turn.URLs...)
	return &t
}

// Send writes one signalling payload. Go has no overloads, so both roles share one signature: phone A names the
// target B's channel (1..8), which goes in front as byte 0; a phone B passes 0, and its payload goes as it is. A
// payload over relayRvMaxPayload, a bad channel, or a closed client is refused before anything is written.
func (c *relayRvClient) Send(channel byte, payload []byte) error {
	if len(payload) > relayRvMaxPayload {
		return &relayRvError{"too-large"}
	}
	var frame []byte
	if c.role == 'a' {
		if channel < 1 || channel > relayRvChannels {
			return &relayRvError{"bad-channel"}
		}
		frame = make([]byte, 0, 1+len(payload))
		frame = append(frame, channel)
		frame = append(frame, payload...)
	} else {
		if channel != 0 {
			return &relayRvError{"bad-channel"}
		}
		frame = append([]byte(nil), payload...)
	}
	return c.write(frame)
}

// write sends one binary frame under the writer lock, bounded by relayRvWriteWait. A zero-length frame is the
// keepalive. A failed write ends the client.
func (c *relayRvClient) write(frame []byte) error {
	select {
	case <-c.done:
		return &relayRvError{"closed"}
	default:
	}
	c.wmu.Lock()
	c.ws.SetWriteDeadline(time.Now().Add(relayRvWriteWait))
	err := relayRvCodec.Send(c.ws, frame)
	c.wmu.Unlock()
	if err != nil {
		c.shutdown()
		return &relayRvError{"closed"}
	}
	return nil
}

func (c *relayRvClient) keepaliveLoop() {
	t := time.NewTicker(relayRvKeepalive)
	defer t.Stop()
	for {
		select {
		case <-c.done:
			return
		case <-t.C:
			if c.write([]byte{}) != nil {
				return
			}
		}
	}
}

// readLoop classifies every server frame until the socket ends, then closes events (Recv then yields closed).
func (c *relayRvClient) readLoop() {
	defer close(c.events)
	defer c.shutdown()
	for {
		var f relayRvWire
		err := relayRvCodec.Receive(c.ws, &f)
		if errors.Is(err, websocket.ErrFrameTooLarge) {
			continue // one oversized frame is skipped, not the end of the rendezvous for every B
		}
		if err != nil {
			return
		}
		ev, ok := c.classify(f)
		if !ok {
			continue
		}
		if ev.Kind == relayRvEnded {
			relayRvLog("ended")
		}
		select {
		case c.events <- ev:
		case <-c.done:
			return
		}
	}
}

// classify turns one frame into an event; ok is false for a frame Recv never yields (a keepalive, an unknown text
// frame, a frame from A that names no valid channel).
func (c *relayRvClient) classify(f relayRvWire) (relayRvEvent, bool) {
	if f.text {
		var m relayRvServerText
		if json.Unmarshal(f.data, &m) != nil {
			return relayRvEvent{}, false
		}
		switch m.RV {
		case "ended":
			return relayRvEvent{Kind: relayRvEnded}, true
		case "peer", "left":
			if c.role != 'a' || m.Channel == nil || *m.Channel < 1 || *m.Channel > relayRvChannels {
				return relayRvEvent{}, false
			}
			k := relayRvPeer
			if m.RV == "left" {
				k = relayRvLeft
			}
			return relayRvEvent{Kind: k, Channel: byte(*m.Channel)}, true
		}
		return relayRvEvent{}, false
	}
	if len(f.data) == 0 {
		return relayRvEvent{}, false // a keepalive
	}
	if c.role == 'b' {
		return relayRvEvent{Kind: relayRvFrame, Channel: c.channel, Payload: f.data}, true
	}
	if ch := f.data[0]; ch >= 1 && ch <= relayRvChannels {
		return relayRvEvent{Kind: relayRvFrame, Channel: ch, Payload: f.data[1:]}, true
	}
	return relayRvEvent{}, false
}

// Recv waits up to d (d <= 0: no bound) for the next event. ok is false only when d ran out. After the socket ends
// it yields relayRvClosed, every time.
func (c *relayRvClient) Recv(d time.Duration) (relayRvEvent, bool) {
	var timeout <-chan time.Time
	if d > 0 {
		t := time.NewTimer(d)
		defer t.Stop()
		timeout = t.C
	}
	select {
	case ev, open := <-c.events:
		if !open {
			return relayRvEvent{Kind: relayRvClosed}, true
		}
		return ev, true
	case <-timeout:
		return relayRvEvent{}, false
	}
}

// shutdown ends the client without waiting: the reader and the keepalive call it on their own failure.
func (c *relayRvClient) shutdown() {
	c.once.Do(func() {
		close(c.done)
		c.ws.Close()
		c.tmu.Lock()
		c.turn = nil
		c.tmu.Unlock()
		relayRvLog("closed")
	})
}

// Close ends the client and waits for its reader and keepalive. Safe to call more than once.
func (c *relayRvClient) Close() {
	c.shutdown()
	c.wg.Wait()
}
