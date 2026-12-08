package main

// NWP-20261218-08 (docs/store-write-authorization.md §11.5, §11.9 A1): the !wauth-prev / -retag / -mid twins.
// Each records, slot for slot, the W of the keys its !bill twin names, so a carry, a re-tag or a recovery retried
// in a LATER session (deriveKeyForget between the steps) presents the old W beside the old P. Every test has its
// own profile name; deriveKeyForget runs around each (wauthCleanup), so no W leaks between tests.

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"sort"
	"strings"
	"sync"
	"testing"
)

// wtGateway records the raw body of every /rebind and answers {"moved":0}, so the carry record stays.
type wtGateway struct {
	srv    *httptest.Server
	mu     sync.Mutex
	bodies []map[string]json.RawMessage
}

func newWtGateway(t *testing.T) *wtGateway {
	t.Helper()
	g := &wtGateway{}
	g.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		if r.URL.Path == "/rebind" {
			var m map[string]json.RawMessage
			if err := json.Unmarshal(b, &m); err != nil {
				t.Errorf("decode /rebind: %v", err)
			}
			g.mu.Lock()
			g.bodies = append(g.bodies, m)
			g.mu.Unlock()
		}
		_, _ = w.Write([]byte(`{"moved":0}`))
	}))
	t.Cleanup(g.srv.Close)
	return g
}

func (g *wtGateway) rebinds() []map[string]json.RawMessage {
	g.mu.Lock()
	defer g.mu.Unlock()
	return append([]map[string]json.RawMessage(nil), g.bodies...)
}

// wtTwin returns the twin record and fails the test when it is absent.
func wtTwin(t *testing.T, idx map[string]scopeRec, key string) scopeRec {
	t.Helper()
	rec, ok := idx[key]
	if !ok {
		t.Fatalf("%s is absent", key)
	}
	return rec
}

// wtRepublish edits the published head's scope index and republishes the vault.
func wtRepublish(t *testing.T, base, name, pass string, dk []byte, edit func(map[string]scopeRec)) {
	t.Helper()
	v, isV := openVaultHead(base, name, pass)
	if !isV || v == nil {
		t.Fatal("no vault at the head")
	}
	idx, ok := openScopeIndex(dk, v.Scopes)
	if !ok {
		t.Fatal("the scope index does not open")
	}
	edit(idx)
	v.Scopes = sealScopeIndex(dk, idx)
	signVault(v, dk)
	capWrite(name, pass, dk, func() {
		vh := postBlob(base, serializeVault(v))
		putHead(base, name, pass, vh)
		if v.RecoveryRef != "" {
			putRef(base, v.RecoveryRef, vh)
		}
	})
}

// (a) and (g): a rotation writes !wauth-prev beside !bill-prev with the prior W, in wauthRec's shape: Ref is the
// bare p2: (all an older walker can ask the store for) and W is in Wrapped. The re-tag twin gets the same W.
func TestWauthTwinsRotationWritesPrev(t *testing.T) {
	wauthCleanup(t)
	base, _ := chainFixture(t)
	t.Setenv("GATEWAY_URL", "")
	const name, pA, pB = "wtwins-rot", "wtwins rot first passphrase", "wtwins rot second passphrase"
	createVault(base, name, pA)
	chainRotate(t, base, name, pA, pB)
	dk, _, _ := resolveKey(base, name, pB)
	idx := chainIndexOfHead(t, base, name, pB, dk)
	if billPrevOf(idx) != profileRefV2(name, pA) {
		t.Fatalf("fixture bug: !bill-prev = %s, want key(A)", short(billPrevOf(idx)))
	}
	wA := writeAuth(name, pA)
	if rec := wtTwin(t, idx, scopeWauthPrevKey); rec != (scopeRec{Ref: billRefPrefix, Wrapped: wA}) {
		t.Errorf("WT-a: !wauth-prev is not {Ref p2:, Wrapped W(A)} (Ref len %d, Wrapped is W(A): %v)",
			len(rec.Ref), rec.Wrapped == wA)
	}
	if rec := wtTwin(t, idx, scopeWauthRetagKey); rec.Wrapped != wA {
		t.Errorf("WT-a: !wauth-retag after one rotation does not hold W(A)")
	}
	if _, has := idx[scopeWauthMidKey]; has {
		t.Error("WT-a: a single change wrote !wauth-mid")
	}
	// (g) an older walker takes each twin for a scope and asks the store for Ref: it must be the bare p2: only.
	for _, k := range []string{scopeWauthPrevKey, scopeWauthRetagKey} {
		if r := idx[k].Ref; r != billRefPrefix {
			t.Errorf("WT-g: %s Ref is %d bytes, want exactly %q: an older walker would ask the store for it", k, len(r), billRefPrefix)
		}
		if isScopeSuffix(k) {
			t.Errorf("WT-g: isScopeSuffix(%s) is true", k)
		}
	}
}

// (b): a chained change (A->B->C, a new session between the two) writes !wauth-mid with W(B), and !wauth-prev
// keeps W(A), which only the twin could still name after deriveKeyForget.
func TestWauthTwinsChainWritesMid(t *testing.T) {
	wauthCleanup(t)
	base, _ := chainFixture(t)
	t.Setenv("GATEWAY_URL", "")
	const name, pA, pB, pC = "wtwins-chain", "wtwins chain first", "wtwins chain second", "wtwins chain third"
	createVault(base, name, pA)
	chainRotate(t, base, name, pA, pB)
	deriveKeyForget() // a later session: nothing derives A again
	chainRotate(t, base, name, pB, pC)
	dk, _, _ := resolveKey(base, name, pC)
	idx := chainIndexOfHead(t, base, name, pC, dk)
	if billPrevOf(idx) != profileRefV2(name, pA) || !reflect.DeepEqual(billMidOf(idx), []string{profileRefV2(name, pB)}) {
		t.Fatal("fixture bug: the chain did not leave prev=key(A) mid=[key(B)]")
	}
	if rec := wtTwin(t, idx, scopeWauthMidKey); rec != (scopeRec{Ref: billRefPrefix, Wrapped: writeAuth(name, pB)}) {
		t.Error("WT-b: !wauth-mid is not {Ref p2:, Wrapped W(B)}")
	}
	if rec := wtTwin(t, idx, scopeWauthPrevKey); rec.Wrapped != writeAuth(name, pA) {
		t.Error("WT-b: !wauth-prev lost W(A) across the second change")
	}
	want := writeAuth(name, pA) + "," + writeAuth(name, pB)
	if rec := wtTwin(t, idx, scopeWauthRetagKey); rec.Wrapped != want || rec.Ref != billRefPrefix {
		t.Error("WT-b: !wauth-retag is not [W(A), W(B)] in the !bill-retag order")
	}
}

// (c): billRetagPush keeps the twin slot for slot with !bill-retag: capped at billRetagMax with the oldest dropped,
// no duplicates, the current key excluded, and an unknown W kept as an EMPTY slot in its own position.
func TestWauthTwinsRetagPushIsCappedAndPositional(t *testing.T) {
	wauthCleanup(t)
	var ps, ws []string
	for i := 0; i < billRetagMax+3; i++ {
		ps = append(ps, strings.Repeat(string("0123456789abcdef"[i]), 64))
		ws = append(ws, strings.Repeat(string("fedcba9876543210"[i])+"1", 32))
	}
	idx := map[string]scopeRec{}
	for i, p := range ps {
		if i != 5 { // key 5's W is not known in this session
			noteWriteAuth(p, ws[i])
		}
		idx = billRetagPush(idx, p, ps[len(ps)-1])
	}
	idx = billRetagPush(idx, ps[6], ps[len(ps)-1]) // a duplicate moves to the end
	got := billRetagOf(idx)
	wantP := []string{ps[2], ps[3], ps[4], ps[5], ps[7], ps[8], ps[9], ps[6]}
	// ps[10] is the current key and never recorded; ps[0] and ps[1] fell off the cap.
	if len(got) > billRetagMax || !reflect.DeepEqual(got, wantP) {
		t.Fatalf("fixture bug: !bill-retag order %d keys, want %d", len(got), len(wantP))
	}
	rec := wtTwin(t, idx, scopeWauthRetagKey)
	slots := strings.Split(rec.Wrapped, ",")
	if rec.Ref != billRefPrefix || len(slots) != len(wantP) {
		t.Fatalf("WT-c: !wauth-retag has %d slots (Ref %d bytes), want %d slots and Ref p2:", len(slots), len(rec.Ref), len(wantP))
	}
	for i, p := range wantP {
		want := ""
		if p != ps[5] {
			want = ws[strings.Index("0123456789abcdef", p[:1])]
		}
		if slots[i] != want {
			t.Errorf("WT-c: slot %d does not hold its own key's W (known %v)", i, want != "")
		}
	}
	// No known W at all writes no twin.
	idx2 := billRetagPush(map[string]scopeRec{}, strings.Repeat("e", 64), "")
	if _, has := idx2[scopeWauthRetagKey]; has {
		t.Error("WT-c: a push with no known W wrote !wauth-retag")
	}
}

// (d): dropBillPrev removes the W twins with !bill-prev and !bill-mid, and dropBillRetag removes the settled
// keys' slots and then the twin.
func TestWauthTwinsDropRemovesBoth(t *testing.T) {
	wauthCleanup(t)
	base, _ := chainFixture(t)
	t.Setenv("GATEWAY_URL", "")
	const name, pA, pB, pC = "wtwins-drop", "wtwins drop first", "wtwins drop second", "wtwins drop third"
	createVault(base, name, pA)
	chainRotate(t, base, name, pA, pB)
	chainRotate(t, base, name, pB, pC)
	dk, _, _ := resolveKey(base, name, pC)
	idx := chainIndexOfHead(t, base, name, pC, dk)
	for _, k := range []string{scopeWauthPrevKey, scopeWauthMidKey, scopeWauthRetagKey} {
		wtTwin(t, idx, k)
	}
	if !dropBillPrev(base, name, pC, dk) {
		t.Fatal("dropBillPrev did not clear")
	}
	idx = chainIndexOfHead(t, base, name, pC, dk)
	for _, k := range []string{scopeWauthPrevKey, scopeWauthMidKey} {
		if _, has := idx[k]; has {
			t.Errorf("WT-d: %s survived dropBillPrev", k)
		}
	}
	kA, kB := profileRefV2(name, pA), profileRefV2(name, pB)
	if !dropBillRetag(base, name, pC, dk, []string{kA}) {
		t.Fatal("dropBillRetag(A) did not clear")
	}
	idx = chainIndexOfHead(t, base, name, pC, dk)
	if rec := wtTwin(t, idx, scopeWauthRetagKey); rec.Wrapped != writeAuth(name, pB) {
		t.Error("WT-d: after settling key(A), !wauth-retag does not hold W(B) alone")
	}
	if !dropBillRetag(base, name, pC, dk, []string{kB}) {
		t.Fatal("dropBillRetag(B) did not clear")
	}
	idx = chainIndexOfHead(t, base, name, pC, dk)
	if _, has := idx[scopeWauthRetagKey]; has {
		t.Error("WT-d: !wauth-retag survived the settlement of its last key")
	}
}

// (e): the carry retry in a later session presents the prior W from !wauth-prev (/rebind old_write_auth and
// new_write_auth); with the twins removed (an old head) the request is exactly today's {old, new}. Neither run
// prints a P or a W.
func TestWauthTwinsCarryRetryPresentsPriorW(t *testing.T) {
	for _, withTwin := range []bool{true, false} {
		t.Run(map[bool]string{true: "with-twin", false: "old-head"}[withTwin], func(t *testing.T) {
			wauthCleanup(t)
			base, wpath := chainFixture(t)
			t.Setenv("GATEWAY_URL", "")
			name := "wtwins-retry-a"
			if !withTwin {
				name = "wtwins-retry-b"
			}
			const pA, pB = "wtwins retry first", "wtwins retry second"
			createVault(base, name, pA)
			chainRotate(t, base, name, pA, pB)
			dk, _, _ := resolveKey(base, name, pB)
			if !withTwin {
				wtRepublish(t, base, name, pB, dk, func(idx map[string]scopeRec) {
					delete(idx, scopeWauthPrevKey)
					delete(idx, scopeWauthMidKey)
					delete(idx, scopeWauthRetagKey)
				})
			}
			kA, kB := profileRefV2(name, pA), profileRefV2(name, pB)
			wA, wB := writeAuth(name, pA), writeAuth(name, pB)
			deriveKeyForget() // the retry runs at a later sign-in: nothing derives A
			gw := newWtGateway(t)
			t.Setenv("GATEWAY_URL", gw.srv.URL)
			logs := captureStderr(t, func() { retryPlanCarry(base, name, pB, dk, wpath) })
			bodies := gw.rebinds()
			if len(bodies) != 1 {
				t.Fatalf("the retry sent %d /rebind, want 1", len(bodies))
			}
			m := bodies[0]
			var keys []string
			for k := range m {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			old, _ := rawString(m, "old")
			nw, _ := rawString(m, "new")
			if old != kA || nw != kB {
				t.Fatal("fixture bug: the retry did not ask key(A) -> key(B)")
			}
			ow, _ := rawString(m, "old_write_auth")
			nwa, _ := rawString(m, "new_write_auth")
			if withTwin {
				if ow != wA || nwa != wB {
					t.Errorf("WT-e: the retry's /rebind did not name W(A) and W(B) (old_write_auth is W(A): %v, new is W(B): %v)", ow == wA, nwa == wB)
				}
			} else if !reflect.DeepEqual(keys, []string{"new", "old"}) {
				t.Errorf("WT-e: an old head's retry sent fields %v, want exactly [new old]", keys)
			}
			for _, secret := range []string{kA, kB, wA, wB} {
				if strings.Contains(logs, secret) {
					t.Error("WT-log: the retry printed a P or a W")
				}
			}
		})
	}
}

// Recovery: a recovery reads the old W from !wauth; it keeps the outstanding pairs the old twins named and adds
// the key it moves off, so prev, mid and retag all name their W after a recovery in a later session.
func TestWauthTwinsRecoveryCarriesPairs(t *testing.T) {
	wauthCleanup(t)
	base, _ := chainFixture(t)
	t.Setenv("GATEWAY_URL", "")
	const name, pA, pB, pC = "wtwins-recover", "wtwins recover first", "wtwins recover second", "wtwins recover third"
	mnemonic := createVault(base, name, pA)
	if mnemonic == "" {
		t.Fatal("createVault returned no recovery code")
	}
	chainRotate(t, base, name, pA, pB)
	deriveKeyForget() // a recovery holds neither A nor B
	if err := recoverVault(base, name, mnemonic, pC); err != nil {
		t.Fatalf("recoverVault: %v", err)
	}
	dk, _, _ := resolveKey(base, name, pC)
	idx := chainIndexOfHead(t, base, name, pC, dk)
	if billPrevOf(idx) != profileRefV2(name, pA) || !reflect.DeepEqual(billMidOf(idx), []string{profileRefV2(name, pB)}) {
		t.Fatal("fixture bug: the recovery did not leave prev=key(A) mid=[key(B)]")
	}
	if wtTwin(t, idx, scopeWauthPrevKey).Wrapped != writeAuth(name, pA) {
		t.Error("WT-rec: !wauth-prev lost W(A) across the recovery")
	}
	if wtTwin(t, idx, scopeWauthMidKey).Wrapped != writeAuth(name, pB) {
		t.Error("WT-rec: !wauth-mid does not hold W(B), which only !wauth could name")
	}
	if wtTwin(t, idx, scopeWauthRetagKey).Wrapped != writeAuth(name, pA)+","+writeAuth(name, pB) {
		t.Error("WT-rec: !wauth-retag is not [W(A), W(B)]")
	}
}

// (f): an index with no twins round-trips unchanged, pairs nothing and gains no twin from a reader; and a twin whose
// slot count differs from its !bill record, or a slot that is not a W, pairs nothing for that key.
func TestWauthTwinsOldHeadAndBadTwins(t *testing.T) {
	wauthCleanup(t)
	dk := make([]byte, 32)
	kA, kB := strings.Repeat("a1", 32), strings.Repeat("b2", 32)
	old := map[string]scopeRec{
		scopeBillKey:      {Ref: billRefPrefix + strings.Repeat("c3", 32)},
		scopeBillPrevKey:  {Ref: billRefPrefix + kA, At: 7},
		scopeBillMidKey:   billMidRec([]string{kB}),
		scopeBillRetagKey: billRetagRec([]string{kA, kB}),
	}
	back, ok := openScopeIndex(dk, sealScopeIndex(dk, old))
	if !ok || !reflect.DeepEqual(back, old) {
		t.Fatal("WT-f: an index without twins did not round-trip unchanged")
	}
	_, _, _ = billPrevOf(back), billMidOf(back), billRetagOf(back)
	if !reflect.DeepEqual(back, old) {
		t.Error("WT-f: a reader added a record to an old index")
	}
	if writeAuthFor(kA) != "" || writeAuthFor(kB) != "" {
		t.Error("WT-f: an old index paired a W nobody recorded")
	}
	wA := strings.Repeat("d4", 32)
	bad := map[string]scopeRec{
		scopeBillRetagKey:  billRetagRec([]string{kA, kB}),
		scopeWauthRetagKey: {Ref: billRefPrefix, Wrapped: wA}, // one slot for two keys
		scopeBillPrevKey:   {Ref: billRefPrefix + kA},
		scopeWauthPrevKey:  {Ref: billRefPrefix + wA, Wrapped: wA}, // not wauthRec's shape
		scopeBillMidKey:    billMidRec([]string{kB}),
		scopeWauthMidKey:   {Ref: billRefPrefix, Wrapped: "NOT-A-W"},
	}
	_, _, _ = billPrevOf(bad), billMidOf(bad), billRetagOf(bad)
	if writeAuthFor(kA) != "" || writeAuthFor(kB) != "" {
		t.Error("WT-bad: a malformed or misaligned twin paired a W")
	}
}
