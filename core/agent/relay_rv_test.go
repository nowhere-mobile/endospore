package main

// NWP-20261220-20 -- relay_rv.go, the call relay's rendezvous client (R4c). relayRvHub plays nowhere-cloud's
// GET /relay/rv/{id} as internal/gateway/relay.go serves it: refusals before the upgrade, joined first (A on 0, each
// B on the lowest free 1..8), peer/left to A, ended to each B when A leaves, binary frames from A routed by byte 0,
// frames from B to A behind B's channel byte, and an empty binary frame dropped as a keepalive.

import (
	"bytes"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"golang.org/x/net/websocket"
)

const relayRvTestID = "0123456789abcdef0123456789abcdef"

type relayRvHub struct {
	srv      *httptest.Server
	requests atomic.Int32 // every HTTP request the server saw
	status   int          // non-zero: refuse every request with it, before the upgrade
	turn     *relayRvTURN
	// first, when set, is the raw first frame for a role (text unless it starts with 0xff, then binary of the rest);
	// the hub then sends nothing else on that socket.
	first func(role string) []byte
	// relaySigBNeedsA, when set, refuses role b with 404 before the upgrade while no A is joined, as the gateway does
	// (NWP-20261221-06: phone B can reach the rendezvous id before phone A).
	relaySigBNeedsA bool

	mu         sync.Mutex
	a          *websocket.Conn
	bs         map[byte]*websocket.Conn
	keepalives map[string]int // empty binary frames received, per role
	fromA      [][]byte       // every non-empty binary frame A sent, as it arrived
}

func relayRvNewHub(t *testing.T) *relayRvHub {
	t.Helper()
	h := &relayRvHub{bs: map[byte]*websocket.Conn{}, keepalives: map[string]int{}}
	ws := websocket.Server{Handler: h.serveWS}
	h.srv = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		h.requests.Add(1)
		if h.status != 0 {
			w.WriteHeader(h.status)
			w.Write([]byte(`{"error":"no rendezvous"}`))
			return
		}
		if h.relaySigBNeedsA && r.URL.Query().Get("role") == "b" {
			h.mu.Lock()
			noA := h.a == nil
			h.mu.Unlock()
			if noA {
				w.WriteHeader(http.StatusNotFound)
				w.Write([]byte(`{"error":"no rendezvous"}`))
				return
			}
		}
		ws.ServeHTTP(w, r)
	}))
	t.Cleanup(h.srv.Close)
	relayRvTestVars(t)
	relayRvTLSConfig = h.srv.Client().Transport.(*http.Transport).TLSClientConfig
	return h
}

// relayRvTestVars turns the flag on and restores every var the tests change.
func relayRvTestVars(t *testing.T) {
	t.Setenv("NOWHERE_CALL_RELAY", "1")
	d, k, w, c := relayRvDialTimeout, relayRvKeepalive, relayRvWriteWait, relayRvTLSConfig
	t.Cleanup(func() { relayRvDialTimeout, relayRvKeepalive, relayRvWriteWait, relayRvTLSConfig = d, k, w, c })
	relayRvDialTimeout = 2 * time.Second
}

func relayRvSendText(ws *websocket.Conn, v interface{}) {
	b, _ := json.Marshal(v)
	ws.SetWriteDeadline(time.Now().Add(2 * time.Second))
	websocket.Message.Send(ws, string(b))
}

func relayRvSendBin(ws *websocket.Conn, b []byte) {
	ws.SetWriteDeadline(time.Now().Add(2 * time.Second))
	websocket.Message.Send(ws, b)
}

func (h *relayRvHub) serveWS(ws *websocket.Conn) {
	role := ws.Request().URL.Query().Get("role")
	ws.MaxPayloadBytes = 64*1024 + 1
	if h.first != nil {
		f := h.first(role)
		if len(f) > 0 && f[0] == 0xff {
			relayRvSendBin(ws, f[1:])
		} else {
			ws.SetWriteDeadline(time.Now().Add(2 * time.Second))
			websocket.Message.Send(ws, string(f))
		}
		var sink []byte
		for websocket.Message.Receive(ws, &sink) == nil {
		}
		return
	}
	h.mu.Lock()
	var ch byte
	if role == "b" {
		for ch = 1; ch <= 8 && h.bs[ch] != nil; ch++ {
		}
		h.bs[ch] = ws
	} else {
		h.a = ws
	}
	a := h.a
	h.mu.Unlock()
	// A hears of a B before that B hears it joined, so a test that dials B1 then B2 sees peer 1 before peer 2: with
	// joined first, B2's handler could reach A first (TestRelayRvControl C2 failed 3 in 900 on 2 CPUs, NWP-20261201-56).
	if role == "b" && a != nil {
		relayRvSendText(a, map[string]interface{}{"rv": "peer", "channel": int(ch)})
	}
	relayRvSendText(ws, map[string]interface{}{"rv": "joined", "channel": int(ch), "turn": h.turn})
	for {
		var data []byte
		if websocket.Message.Receive(ws, &data) != nil {
			break
		}
		if len(data) == 0 {
			h.mu.Lock()
			h.keepalives[role]++
			h.mu.Unlock()
			continue
		}
		h.mu.Lock()
		if role == "a" {
			h.fromA = append(h.fromA, append([]byte(nil), data...))
			if b := h.bs[data[0]]; b != nil {
				h.mu.Unlock()
				relayRvSendBin(b, data[1:])
				continue
			}
		} else if h.a != nil {
			a := h.a
			h.mu.Unlock()
			relayRvSendBin(a, append([]byte{ch}, data...))
			continue
		}
		h.mu.Unlock()
	}
	h.mu.Lock()
	defer h.mu.Unlock()
	if role == "a" {
		h.a = nil
		for c, b := range h.bs {
			relayRvSendText(b, map[string]string{"rv": "ended"})
			b.Close()
			delete(h.bs, c)
		}
	} else {
		delete(h.bs, ch)
		if h.a != nil {
			relayRvSendText(h.a, map[string]interface{}{"rv": "left", "channel": int(ch)})
		}
	}
	ws.Close()
}

// relayRvHubA sends raw to the hub's A socket, once A has joined.
func (h *relayRvHub) toA(t *testing.T, text bool, data []byte) {
	t.Helper()
	h.mu.Lock()
	a := h.a
	h.mu.Unlock()
	if a == nil {
		t.Fatal("no A on the hub")
	}
	if text {
		a.SetWriteDeadline(time.Now().Add(2 * time.Second))
		websocket.Message.Send(a, string(data))
	} else {
		relayRvSendBin(a, data)
	}
}

func relayRvMustDial(t *testing.T, h *relayRvHub, role string) *relayRvClient {
	t.Helper()
	c, err := relayRvDial(h.srv.URL, relayRvTestID, role)
	if err != nil {
		t.Fatalf("dial role %s: %v", role, err)
	}
	t.Cleanup(c.Close)
	return c
}

func relayRvMustRecv(t *testing.T, c *relayRvClient, what string) relayRvEvent {
	t.Helper()
	ev, ok := c.Recv(3 * time.Second)
	if !ok {
		t.Fatalf("%s: no event within 3 s", what)
	}
	return ev
}

func TestRelayRvURL(t *testing.T) {
	id := relayRvTestID
	good := []struct{ gw, role, want string }{
		{"https://api-beta.example", "a", "wss://api-beta.example/relay/rv/" + id + "?role=a"},
		{"https://api-beta.example/", "b", "wss://api-beta.example/relay/rv/" + id + "?role=b"},
		{"https://h.example:8443/gw", "b", "wss://h.example:8443/gw/relay/rv/" + id + "?role=b"},
	}
	for _, g := range good {
		got, err := relayRvURL(g.gw, id, g.role)
		if err != nil || got != g.want {
			t.Errorf("U1: relayRvURL(%q, id, %q) = %q, %v; want %q", g.gw, g.role, got, err, g.want)
		}
	}
	bad := []struct{ gw, id, role string }{
		{"", id, "a"},
		{"http://h.example", id, "a"},
		{"wss://h.example", id, "a"},
		{"https://", id, "a"},
		{"https://u:p@h.example", id, "a"},
		{"https://h.example?x=1", id, "a"},
		{"https://h.example#f", id, "a"},
		{"https://h.example", id[:31], "a"},
		{"https://h.example", id + "0", "a"},
		{"https://h.example", strings.ToUpper(id), "a"},
		{"https://h.example", "0123456789abcdef0123456789abcdeg", "a"},
		{"https://h.example", id, "c"},
		{"https://h.example", id, ""},
		{"https://h.example", id, "A"},
	}
	for _, b := range bad {
		if got, err := relayRvURL(b.gw, b.id, b.role); err == nil {
			t.Errorf("U2: relayRvURL(%q, %q, %q) = %q, want a refusal", b.gw, b.id, b.role, got)
		}
	}
}

func TestRelayRvFlagOff(t *testing.T) {
	h := relayRvNewHub(t)
	for _, v := range []string{"", "0", "true"} {
		t.Setenv("NOWHERE_CALL_RELAY", v)
		var err error
		logs := captureStderr(t, func() { _, err = relayRvDial(h.srv.URL, relayRvTestID, "a") })
		if relayRvClass(err) != "off" {
			t.Errorf("F1: flag %q: class %q, want off", v, relayRvClass(err))
		}
		if !strings.Contains(logs, "relay-rv: off") {
			t.Errorf("F2: flag %q: the log lacks the off class: %q", v, logs)
		}
	}
	if n := h.requests.Load(); n != 0 {
		t.Errorf("F3: the flag off, the server saw %d request(s), want none", n)
	}
}

func TestRelayRvFrames(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	if a.Channel() != 0 {
		t.Fatalf("R1: A joined on %d, want 0", a.Channel())
	}
	b := relayRvMustDial(t, h, "b")
	if b.Channel() != 1 {
		t.Fatalf("R2: B joined on %d, want 1", b.Channel())
	}
	if ev := relayRvMustRecv(t, a, "peer"); ev.Kind != relayRvPeer || ev.Channel != 1 {
		t.Fatalf("R3: A's first event %+v, want peer on 1", ev)
	}
	if err := b.Send(0, []byte("from-b")); err != nil {
		t.Fatalf("R4: B send: %v", err)
	}
	if ev := relayRvMustRecv(t, a, "B's frame"); ev.Kind != relayRvFrame || ev.Channel != 1 || string(ev.Payload) != "from-b" {
		t.Fatalf("R5: A got %+v, want B's frame on channel 1 without the channel byte", ev)
	}
	if err := a.Send(1, []byte("from-a")); err != nil {
		t.Fatalf("R6: A send: %v", err)
	}
	if ev := relayRvMustRecv(t, b, "A's frame"); ev.Kind != relayRvFrame || string(ev.Payload) != "from-a" {
		t.Fatalf("R7: B got %+v (payload %q), want A's payload as it is", ev, ev.Payload)
	}
	h.mu.Lock()
	wire := h.fromA[len(h.fromA)-1]
	h.mu.Unlock()
	if !bytes.Equal(wire, []byte("\x01from-a")) {
		t.Errorf("R8: A's frame on the wire is %q, want byte 1 then the payload", wire)
	}
	for _, ch := range []byte{0, 9} {
		if err := a.Send(ch, []byte("x")); relayRvClass(err) != "bad-channel" {
			t.Errorf("R9: A send to channel %d: %v, want bad-channel", ch, err)
		}
	}
	if err := b.Send(1, []byte("x")); relayRvClass(err) != "bad-channel" {
		t.Errorf("R10: B send naming a channel: %v, want bad-channel", err)
	}
}

func TestRelayRvKeepaliveHidden(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	h.toA(t, false, []byte{})
	h.toA(t, false, []byte("\x02after-keepalive"))
	ev := relayRvMustRecv(t, a, "the frame after a keepalive")
	if ev.Kind != relayRvFrame || ev.Channel != 2 || string(ev.Payload) != "after-keepalive" {
		t.Fatalf("K1: A's first event %+v, want the frame after the keepalive (a keepalive is never yielded)", ev)
	}
}

func TestRelayRvKeepaliveTicks(t *testing.T) {
	h := relayRvNewHub(t)
	relayRvKeepalive = 40 * time.Millisecond
	relayRvMustDial(t, h, "a")
	end := time.Now().Add(3 * time.Second)
	for {
		h.mu.Lock()
		n := h.keepalives["a"]
		h.mu.Unlock()
		if n >= 3 {
			return
		}
		if time.Now().After(end) {
			t.Fatalf("K2: the hub saw %d keepalive(s) in 3 s at a 40 ms interval, want at least 3", n)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestRelayRvBadJoin(t *testing.T) {
	cases := []struct {
		name, role string
		first      []byte
	}{
		{"a peer frame first", "a", []byte(`{"rv":"peer","channel":1}`)},
		{"a binary frame first", "a", []byte("\xff\x01x")},
		{"not json", "a", []byte(`joined`)},
		{"joined without a channel", "a", []byte(`{"rv":"joined"}`)},
		{"A joined on 1", "a", []byte(`{"rv":"joined","channel":1}`)},
		{"B joined on 0", "b", []byte(`{"rv":"joined","channel":0}`)},
		{"B joined on 9", "b", []byte(`{"rv":"joined","channel":9}`)},
	}
	for _, c := range cases {
		h := relayRvNewHub(t)
		first := c.first
		h.first = func(string) []byte { return first }
		cl, err := relayRvDial(h.srv.URL, relayRvTestID, c.role)
		if cl != nil {
			cl.Close()
		}
		if relayRvClass(err) != "bad-join" {
			t.Errorf("J1: %s: class %q, want bad-join", c.name, relayRvClass(err))
		}
	}
	h := relayRvNewHub(t)
	h.first = func(string) []byte { return []byte(`{"rv":"joined","channel":8}`) }
	cl, err := relayRvDial(h.srv.URL, relayRvTestID, "b")
	if err != nil {
		t.Fatalf("J2: B joined on 8 refused: %v", err)
	}
	cl.Close()
}

func TestRelayRvRefused(t *testing.T) {
	for _, st := range []int{http.StatusNotFound, http.StatusConflict, http.StatusBadRequest, http.StatusServiceUnavailable, http.StatusTooManyRequests} {
		h := relayRvNewHub(t)
		h.status = st
		_, err := relayRvDial(h.srv.URL, relayRvTestID, "b")
		if relayRvClass(err) != "refused" {
			t.Errorf("X1: a %d before the upgrade: class %q, want refused", st, relayRvClass(err))
		}
	}
}

func TestRelayRvDeadlines(t *testing.T) {
	relayRvTestVars(t)
	relayRvDialTimeout = 300 * time.Millisecond
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	var held []net.Conn
	var hmu sync.Mutex
	goSafe("relay-rv-test-accept", func() {
		for {
			c, err := ln.Accept()
			if err != nil {
				return
			}
			hmu.Lock()
			held = append(held, c) // accepts and says nothing: no TLS, no upgrade
			hmu.Unlock()
		}
	})
	defer func() {
		hmu.Lock()
		for _, c := range held {
			c.Close()
		}
		hmu.Unlock()
	}()
	start := time.Now()
	_, err = relayRvDial("https://"+ln.Addr().String(), relayRvTestID, "a")
	if relayRvClass(err) != "unreachable" || time.Since(start) > 2*time.Second {
		t.Errorf("D1: a silent server: class %q after %v, want unreachable within the dial bound", relayRvClass(err), time.Since(start))
	}

	h := relayRvNewHub(t)
	relayRvDialTimeout = 300 * time.Millisecond
	h.first = func(string) []byte { time.Sleep(time.Second); return []byte(`{"rv":"joined","channel":0}`) }
	start = time.Now()
	_, err = relayRvDial(h.srv.URL, relayRvTestID, "a")
	if relayRvClass(err) != "bad-join" || time.Since(start) > 900*time.Millisecond {
		t.Errorf("D2: a joined frame that never came in time: class %q after %v, want bad-join within the dial bound", relayRvClass(err), time.Since(start))
	}
}

func TestRelayRvEnded(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	b := relayRvMustDial(t, h, "b")
	relayRvMustRecv(t, a, "peer")
	a.Close()
	if ev := relayRvMustRecv(t, b, "ended"); ev.Kind != relayRvEnded {
		t.Fatalf("E1: B's event after A left: %+v, want ended", ev)
	}
	if ev := relayRvMustRecv(t, b, "closed"); ev.Kind != relayRvClosed {
		t.Fatalf("E2: B's event after ended: %+v, want closed", ev)
	}
}

func TestRelayRvControl(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	b1 := relayRvMustDial(t, h, "b")
	b2 := relayRvMustDial(t, h, "b")
	if b2.Channel() != 2 {
		t.Fatalf("C1: the second B joined on %d, want 2", b2.Channel())
	}
	for _, want := range []byte{1, 2} {
		if ev := relayRvMustRecv(t, a, "peer"); ev.Kind != relayRvPeer || ev.Channel != want {
			t.Fatalf("C2: A got %+v, want peer on %d", ev, want)
		}
	}
	b1.Close()
	if ev := relayRvMustRecv(t, a, "left"); ev.Kind != relayRvLeft || ev.Channel != 1 {
		t.Fatalf("C3: A got %+v, want left on 1", ev)
	}
	h.toA(t, true, []byte(`{"rv":"something-new","channel":3}`))
	h.toA(t, true, []byte(`not json`))
	h.toA(t, true, []byte(`{"rv":"peer","channel":9}`))
	h.toA(t, false, []byte("\x09bad channel byte"))
	h.toA(t, true, []byte(`{"rv":"peer","channel":3}`))
	if ev := relayRvMustRecv(t, a, "peer after unknown frames"); ev.Kind != relayRvPeer || ev.Channel != 3 {
		t.Fatalf("C4: A got %+v, want unknown text and bad frames skipped, then peer on 3", ev)
	}
	h.mu.Lock()
	hubA := h.a
	h.mu.Unlock()
	hubA.Close()
	if ev := relayRvMustRecv(t, a, "closed"); ev.Kind != relayRvClosed {
		t.Fatalf("C5: A got %+v after the server closed, want closed", ev)
	}
}

func TestRelayRvClose(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	got := make(chan relayRvEvent, 1)
	goSafe("relay-rv-test-recv", func() { ev, _ := a.Recv(0); got <- ev })
	time.Sleep(50 * time.Millisecond)
	a.Close()
	a.Close()
	select {
	case ev := <-got:
		if ev.Kind != relayRvClosed {
			t.Fatalf("S1: a blocked Recv yielded %+v at Close, want closed", ev)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("S2: Close did not unblock a waiting Recv")
	}
	if ev := relayRvMustRecv(t, a, "after close"); ev.Kind != relayRvClosed {
		t.Fatalf("S3: Recv after Close: %+v, want closed", ev)
	}
	if err := a.Send(1, []byte("x")); relayRvClass(err) != "closed" {
		t.Fatalf("S4: Send after Close: %v, want closed", err)
	}
}

func TestRelayRvTURN(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	if a.TURN() != nil {
		t.Fatalf("T1: no turn object, TURN() = %+v, want nil", a.TURN())
	}
	h2 := relayRvNewHub(t)
	h2.turn = &relayRvTURN{URLs: []string{"turn:t.example:3478?transport=udp", "turns:t.example:5349"}, Username: "1900000000:00ff00ff00ff00ff", Credential: "Y3JlZA==", TTL: 600}
	a2 := relayRvMustDial(t, h2, "a")
	got := a2.TURN()
	if got == nil || got.Username != h2.turn.Username || got.Credential != h2.turn.Credential || got.TTL != 600 || len(got.URLs) != 2 || got.URLs[1] != "turns:t.example:5349" {
		t.Fatalf("T2: TURN() = %+v, want the joined frame's turn object", got)
	}
	a2.Close()
	if a2.TURN() != nil {
		t.Fatal("T3: TURN() after Close is not nil")
	}
}

func TestRelayRvSize(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	b := relayRvMustDial(t, h, "b")
	relayRvMustRecv(t, a, "peer")
	if err := a.Send(1, make([]byte, 64*1024)); relayRvClass(err) != "too-large" {
		t.Errorf("Z1: A sending 65536 bytes: %v, want too-large", err)
	}
	if err := b.Send(0, make([]byte, 64*1024)); relayRvClass(err) != "too-large" {
		t.Errorf("Z2: B sending 65536 bytes: %v, want too-large", err)
	}
	max := bytes.Repeat([]byte{7}, 64*1024-1)
	if err := a.Send(1, max); err != nil {
		t.Fatalf("Z3: A sending 65535 bytes: %v, want sent", err)
	}
	if ev := relayRvMustRecv(t, b, "65535 bytes"); ev.Kind != relayRvFrame || !bytes.Equal(ev.Payload, max) {
		t.Fatalf("Z4: B got kind %d, %d bytes; want the 65535-byte payload", ev.Kind, len(ev.Payload))
	}
	if err := b.Send(0, max); err != nil {
		t.Fatalf("Z5: B sending 65535 bytes: %v, want sent", err)
	}
	if ev := relayRvMustRecv(t, a, "65535 bytes"); ev.Kind != relayRvFrame || !bytes.Equal(ev.Payload, max) {
		t.Fatalf("Z6: A got kind %d, %d bytes; want the 65535-byte payload", ev.Kind, len(ev.Payload))
	}
}

// The gateway lets a B frame of 64 KiB through to A behind its channel byte, so A takes 65537 bytes and a B 65536.
// A frame over the cap is skipped and the socket stays up for the next.
func TestRelayRvInboundLimits(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	full := append([]byte{3}, bytes.Repeat([]byte{5}, 64*1024)...)
	h.toA(t, false, full)
	if ev := relayRvMustRecv(t, a, "65537 bytes"); ev.Kind != relayRvFrame || ev.Channel != 3 || len(ev.Payload) != 64*1024 {
		t.Fatalf("L1: A got kind %d, %d bytes; want a 65536-byte payload on 3", ev.Kind, len(ev.Payload))
	}

	b := relayRvMustDial(t, h, "b")
	h.mu.Lock()
	hubB := h.bs[1]
	h.mu.Unlock()
	relayRvSendBin(hubB, bytes.Repeat([]byte{6}, 64*1024))
	if ev := relayRvMustRecv(t, b, "65536 bytes"); ev.Kind != relayRvFrame || len(ev.Payload) != 64*1024 {
		t.Fatalf("L2: B got kind %d, %d bytes; want a 65536-byte payload", ev.Kind, len(ev.Payload))
	}
}

func TestRelayRvOversizeInbound(t *testing.T) {
	h := relayRvNewHub(t)
	a := relayRvMustDial(t, h, "a")
	// Take the hub's end of A once: a client that wrongly ends the socket on the oversized frame makes the hub drop A,
	// and a second lookup would then fail on that instead of on O1.
	h.mu.Lock()
	hubA := h.a
	h.mu.Unlock()
	relayRvSendBin(hubA, append([]byte{3}, make([]byte, 64*1024+1)...))
	relayRvSendBin(hubA, []byte("\x04next"))
	ev := relayRvMustRecv(t, a, "the frame after an oversized one")
	if ev.Kind != relayRvFrame || ev.Channel != 4 || string(ev.Payload) != "next" {
		t.Fatalf("O1: A got %+v after a 65538-byte frame, want it skipped and the next frame on 4", ev)
	}
}

func TestRelayRvLogs(t *testing.T) {
	h := relayRvNewHub(t)
	h.turn = &relayRvTURN{URLs: []string{"turn:turn-host.example:3478"}, Username: "1900000000:feedfacecafebeef", Credential: "c2VjcmV0LWNyZWQ=", TTL: 600}
	var leaks []string
	logs := captureStderr(t, func() {
		a, err := relayRvDial(h.srv.URL, relayRvTestID, "a")
		if err != nil {
			t.Errorf("G0: dial A: %v", err)
			return
		}
		b, err := relayRvDial(h.srv.URL, relayRvTestID, "b")
		if err != nil {
			a.Close()
			t.Errorf("G0: dial B: %v", err)
			return
		}
		relayRvMustRecv(t, a, "peer")
		b.Send(0, []byte("PAYLOAD-MARK-B"))
		relayRvMustRecv(t, a, "B's frame")
		a.Send(1, []byte("PAYLOAD-MARK-A"))
		relayRvMustRecv(t, b, "A's frame")
		b.Close()
		a.Close()
		h.status = http.StatusNotFound
		relayRvDial(h.srv.URL, relayRvTestID, "b")
	})
	host := strings.TrimPrefix(h.srv.URL, "https://")
	for _, s := range []string{relayRvTestID, host, "/relay/rv", "wss:", h.turn.Credential, h.turn.Username, "turn-host", "PAYLOAD-MARK"} {
		if strings.Contains(logs, s) {
			leaks = append(leaks, s)
		}
	}
	if len(leaks) > 0 {
		t.Errorf("G1: a log line holds a sensitive value %q:\n%s", leaks, logs)
	}
	for _, class := range []string{"relay-rv: joined", "relay-rv: closed", "relay-rv: refused"} {
		if !strings.Contains(logs, class) {
			t.Errorf("G2: the log lacks %q (the control):\n%s", class, logs)
		}
	}
}
