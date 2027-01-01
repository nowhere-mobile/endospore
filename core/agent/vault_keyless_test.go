package main

// NWP-20270108-10: the readers that hold a name and a passphrase but no data key, on a sealed vault
// (vault_keyless.go). The vectors are testdata/sealed-heads-v1.json; the made vaults go through sealVault with random
// nonces. Every caller is driven through its own entry point, so a caller that goes back to parseVault fails here.

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"testing"
)

const keylessPass = "correct horse battery staple"

// keylessSeal writes a sealed vault of slots for scoped. A recovery slot goes under a rec_seed of its own.
func keylessSeal(t *testing.T, scoped, pass string, h sealedHeader, slots []keyslot, dk []byte) []byte {
	t.Helper()
	var in []sealedSlotIn
	for _, s := range slots {
		in = append(in, sealedSlotIn{keyslot: s})
	}
	h.RecSeed = randBytes(32)
	b, err := sealVault(&h, in, deriveKey(scoped, pass), dk, nil)
	if err != nil {
		t.Fatal(err)
	}
	if vaultFormOf(b) != vaultFormSealed {
		t.Fatal("the made vault is not of the sealed form")
	}
	return b
}

// keylessPutHead makes blob the head of scoped and gives its hash.
func keylessPutHead(base, scoped, pass string, blob []byte) string {
	hash := postBlob(base, blob)
	putRef(base, profileRefV2(scoped, pass), hash)
	return hash
}

// keylessChange changes one character inside the base64 value of the first `"<key>":"` of blob.
func keylessChange(t *testing.T, blob []byte, key string) []byte {
	t.Helper()
	at := bytes.Index(blob, []byte(`"`+key+`":"`))
	if at < 0 {
		t.Fatalf("no %s in the blob", key)
	}
	at += len(key) + 4 + 40
	out := append([]byte{}, blob...)
	if out[at] == 'A' {
		out[at] = 'B'
	} else {
		out[at] = 'A'
	}
	return out
}

// keylessWatch is base behind a proxy that calls on for each request before the store sees it.
func keylessWatch(t *testing.T, base string, on func(*http.Request)) string {
	t.Helper()
	u, err := url.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	p := httputil.NewSingleHostReverseProxy(u)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		on(r)
		p.ServeHTTP(w, r)
	}))
	t.Cleanup(srv.Close)
	return srv.URL
}

func TestKeylessRead_TelPub(t *testing.T) {
	f := sealedLoad(t)
	const name, pass = "goldenprofile", "goldenpass"
	var blob []byte
	withTelPubHead(t, func(string, string) []byte { return blob })
	for _, vec := range []string{"untied", "tied", "fido2"} {
		v := f.vault(t, vec)
		blob = v.Blob
		want := "OK " + v.KBox.TelPub + " " + profileRefV2(name, pass) + "\n"
		if got := driveLoginRaw(t, telPubReq(name, pass)); v.KBox.TelPub == "" || got != want {
			t.Errorf("%s: GET-TELPUB = %q, want %q", vec, got, want)
		}
	}
	dk := randBytes(32)
	for kind, kek := range map[string][]byte{"pass": deriveKey(name, pass), "se": randBytes(32)} {
		blob = keylessSeal(t, name, pass, sealedHeader{Version: 1}, []keyslot{{Kind: kind, Wrapped: wrap(kek, dk)}}, dk)
		if got := driveLoginRaw(t, telPubReq(name, pass)); got != "NOKEY\n" {
			t.Errorf("a sealed vault (%s slot) without a telephony key: GET-TELPUB = %q, want NOKEY", kind, got)
		}
	}
}

func TestKeylessRead_TelPubRefused(t *testing.T) {
	f := sealedLoad(t)
	const name, pass = "goldenprofile", "goldenpass"
	var blob []byte
	withTelPubHead(t, func(string, string) []byte { return blob })
	none := driveLoginRaw(t, telPubReq(name, pass)) // no head at all
	if none != "NONE\n" {
		t.Fatalf("GET-TELPUB with no head = %q", none)
	}
	cases := map[string][]byte{
		"the tied vault with k_box changed": keylessChange(t, f.vault(t, "tied").Blob, "k_box"),
	}
	want := map[string]bool{"header_bit_flipped": true, "header_damaged_sig_good": true, "slot_bit_flipped": true,
		"clear_slots_beside": true, "v2_with_old_slots": true, "sealed_cut_last_byte": true}
	for _, r := range f.Refusals {
		if want[r.Name] {
			cases[r.Name] = r.Blob
		}
	}
	for _, c := range f.Classify {
		if want[c.Name] {
			cases[c.Name] = c.Blob
		}
	}
	if len(cases) != len(want)+1 {
		t.Fatalf("found %d of the %d cases", len(cases), len(want)+1)
	}
	for what, b := range cases {
		blob = b
		var got string
		log := captureStderr(t, func() { got = driveLoginRaw(t, telPubReq(name, pass)) })
		if got != none {
			t.Errorf("%s: GET-TELPUB = %q, want what no head gives (%q)", what, got, none)
		}
		if strings.Contains(log, "telpub") {
			t.Errorf("%s: the log tells it from an unknown profile: %q", what, log)
		}
	}
}

func TestKeylessRead_SEStatus(t *testing.T) {
	base := newHTTPStore(t)
	t.Setenv("NOWHERE_STATE", t.TempDir())
	chip, other := []byte("keyless-chip-a"), []byte("keyless-chip-b")

	// one head: its slot kinds, and what is done to its bytes
	type head struct {
		kinds  string
		damage string // "": none; "header": the header (today's form: the sig); "cut": the last byte is gone;
		// "mixed": a key of the other form stands beside, and parseVault alone would still read today's slots
	}
	n := 0
	for _, c := range []struct {
		what   string
		bare   head
		scopes head
		odd    head // of #sys, when kinds is not empty
		se     []byte
		sealed string // "": an error
		today  string // main's answer for the same profile in today's form
	}{
		{what: "every small scope tied", bare: head{kinds: "se"}, scopes: head{kinds: "se"}, se: chip, sealed: "TIED", today: "TIED"},
		{what: "one scope with a damaged header", bare: head{kinds: "se"}, scopes: head{kinds: "se"}, odd: head{"se", "header"}, se: chip, sealed: "TIED PARTIAL", today: "TIED"},
		{what: "one scope with a pass slot", bare: head{kinds: "se"}, scopes: head{kinds: "se"}, odd: head{"pass se", ""}, se: chip, sealed: "TIED PARTIAL", today: "TIED PARTIAL"},
		{what: "one scope that mixes the two forms", bare: head{kinds: "se"}, scopes: head{kinds: "se"}, odd: head{"se", "mixed"}, se: chip, sealed: "TIED PARTIAL", today: "TIED PARTIAL"},
		{what: "another chip", bare: head{kinds: "se"}, scopes: head{kinds: "se"}, se: other, sealed: "TIED PARTIAL", today: "TIED PARTIAL"},
		{what: "pass only", bare: head{kinds: "pass"}, se: chip, sealed: "UNTIED", today: "UNTIED"},
		{what: "pass only, no chip", bare: head{kinds: "pass"}, sealed: "NOCHIP", today: "NOCHIP"},
		{what: "security key only", bare: head{kinds: "fido2"}, se: chip, sealed: "OTHER", today: "OTHER"},
		{what: "a damaged header beside a good pass slot", bare: head{"pass", "header"}, se: chip, today: "UNTIED"},
		{what: "a cut vault", bare: head{"pass", "cut"}, se: chip},
	} {
		for _, sealed := range []bool{true, false} {
			n++
			name := fmt.Sprintf("keylessse%d", n)
			put := func(scoped string, h head, hardened bool) {
				dk := randBytes(32)
				slots := []keyslot{}
				for _, kind := range strings.Fields(h.kinds) {
					kek := randBytes(32)
					switch kind {
					case "pass":
						kek = deriveKey(scoped, keylessPass)
					case "se":
						kek = kekSE(scoped, keylessPass, chip)
					}
					slots = append(slots, keyslot{Kind: kind, Wrapped: wrap(kek, dk)})
				}
				var b []byte
				if sealed {
					b = keylessSeal(t, scoped, keylessPass, sealedHeader{Version: 1, Hardened: hardened}, slots, dk)
				} else {
					v := &vault{V: 1, Version: 1, Hardened: hardened, Slots: slots}
					signVault(v, dk)
					b = serializeVault(v)
				}
				switch {
				case h.damage == "cut":
					b = b[:len(b)-1]
				case h.damage == "mixed":
					beside := `{"k_box":"x",`
					if sealed {
						beside = `{"slots":[],`
					}
					b = bytes.Replace(b, []byte(`{`), []byte(beside), 1)
				case h.damage != "" && sealed:
					b = keylessChange(t, b, "header")
				case h.damage != "":
					b = bytes.Replace(b, []byte(`"sig":"`), []byte(`"sig":"x`), 1)
				}
				keylessPutHead(base, scoped, keylessPass, b)
			}
			put(name, c.bare, c.bare.kinds == "se")
			if c.scopes.kinds != "" {
				for _, suf := range tieSmallScopes {
					h := c.scopes
					if suf == "#sys" && c.odd.kinds != "" {
						h = c.odd
					}
					put(name+suf, h, true)
				}
			}
			want := c.today
			if sealed {
				want = c.sealed
			}
			got, err := seSessionStatus(base, name, keylessPass, c.se)
			if got != want || (err != nil) != (want == "") {
				t.Errorf("%s (sealed %v): SE-STATUS = %q, %v; want %q", c.what, sealed, got, err, want)
			}

			// The tie itself is not built for a sealed vault: it must refuse and leave the head.
			if sealed && c.what == "pass only" {
				before := getRef(base, headKey(base, name, keylessPass))
				if err := sessionTie(base, name, keylessPass, chip); err == nil {
					t.Error("SE-TIE took a sealed vault")
				}
				if err := sessionUntie(base, name, keylessPass, chip); err == nil {
					t.Error("SE-UNTIE took a sealed vault")
				}
				if got := getRef(base, headKey(base, name, keylessPass)); got != before {
					t.Error("a refused tie moved the head")
				}
			}
		}
	}
}

func TestKeylessRead_Prefetch(t *testing.T) {
	t.Setenv("GATEWAY_URL", "")
	t.Setenv("S3_ACCESS_KEY", "")
	state := func(t *testing.T) { t.Setenv("NOWHERE_STATE", t.TempDir()) }
	// staged checks that the cache holds exactly the blobs in want
	staged := func(t *testing.T, want ...string) {
		t.Helper()
		var got []string
		es, _ := os.ReadDir(headBlobCacheDir())
		for _, e := range es {
			got = append(got, e.Name())
		}
		sort.Strings(got)
		sort.Strings(want)
		if strings.Join(got, " ") != strings.Join(want, " ") {
			t.Errorf("staged %d blob(s) %v, want %d %v", len(got), got, len(want), want)
		}
	}
	manifest := func(base, tag string) string { return postBlob(base, []byte("keyless manifest of "+tag)) }
	bare := func(t *testing.T, base, scoped, kind, man string) string {
		dk, kek := randBytes(32), deriveKey(scoped, keylessPass)
		if kind != "pass" {
			kek = randBytes(32)
		}
		return keylessPutHead(base, scoped, keylessPass, keylessSeal(t, scoped, keylessPass,
			sealedHeader{Manifest: man, Version: 3, Hardened: kind == "se"}, []keyslot{{Kind: kind, Wrapped: wrap(kek, dk)}}, dk))
	}
	envelope := func(t *testing.T, base, scoped, man string) string {
		b, err := sealHeadEnvelope(deriveKey(scoped, keylessPass), scoped, man, nil)
		if err != nil {
			t.Fatal(err)
		}
		return keylessPutHead(base, scoped, keylessPass, b)
	}

	t.Run("a sealed vault and an envelope", func(t *testing.T) {
		state(t)
		base := newHTTPStore(t)
		const name = "keylesswarm"
		m1, m2, m3 := manifest(base, "bare"), manifest(base, "media"), manifest(base, "de")
		h1, h2, h3 := bare(t, base, name, "pass", m1), envelope(t, base, name+"#media", m2), bare(t, base, name+"#de", "pass", m3)
		prefetchHeadBlobs(base, name, keylessPass)
		staged(t, m1, m2, m3, h1, h2, h3)
	})
	t.Run("no pass slot, or a head that cannot be read", func(t *testing.T) {
		state(t)
		base := newHTTPStore(t)
		const name = "keylesshead"
		m := manifest(base, "head only")
		tied, keyOnly := bare(t, base, name, "se", m), bare(t, base, name+"#de", "fido2", m)
		b, err := sealHeadEnvelope(deriveKey(name+"#apps", keylessPass), name+"#media", m, nil) // another scope's
		if err != nil {
			t.Fatal(err)
		}
		moved := keylessPutHead(base, name+"#apps", keylessPass, b)
		cut := keylessPutHead(base, name+"#sys", keylessPass, keylessChange(t, getBlob(base, bare(t, base, name+"#sys", "pass", m)), "header"))
		prefetchHeadBlobs(base, name, keylessPass)
		staged(t, tied, keyOnly, moved, cut)
	})
	t.Run("an envelope at a bare head", func(t *testing.T) {
		for _, name := range []string{"keylessbare", "keyless#bare"} {
			state(t)
			base := newHTTPStore(t)
			m := manifest(base, name)
			b, err := sealHeadEnvelope(deriveKey(name, keylessPass), "keyless#bare", m, nil)
			if err != nil {
				t.Fatal(err)
			}
			h := keylessPutHead(base, name, keylessPass, b)
			prefetchHeadBlobs(base, name, keylessPass)
			staged(t, h)
		}
	})
	t.Run("the heads of today cost what they cost", func(t *testing.T) {
		for _, c := range []struct {
			name        string
			refs, blobs int64
			seed        func(base, name string)
		}{
			{"keylesslegacy", 20, 1, func(base, name string) { seedLegacyProfile(t, base, name, keylessPass) }},
			{"keylesstoday", 20, 2, func(base, name string) {
				dk := randBytes(32)
				v := buildVault(dk, name, keylessPass, randBytes(16), manifest(base, name))
				signVault(v, dk)
				keylessPutHead(base, name, keylessPass, serializeVault(v))
			}},
		} {
			state(t)
			base, refs, blobs := countingStore(t)
			c.seed(base, c.name)
			r0, b0 := *refs, *blobs
			prefetchHeadBlobs(base, c.name, keylessPass)
			if r, b := *refs-r0, *blobs-b0; r != c.refs || b != c.blobs {
				t.Errorf("%s: %d ref and %d blob reads, want %d and %d as on main", c.name, r, b, c.refs, c.blobs)
			}
		}
	})
	t.Run("a sign-out clears the memo at the first blob", func(t *testing.T) {
		state(t)
		store := newHTTPStore(t)
		misses := func() int {
			deriveKeyMu.Lock()
			defer deriveKeyMu.Unlock()
			return deriveKeyMisses
		}
		var once sync.Once
		armed, at := false, -1
		base := keylessWatch(t, store, func(r *http.Request) {
			if armed && r.Method == "GET" && strings.HasPrefix(r.URL.Path, "/blob/") {
				once.Do(func() { deriveKeyForget(); at = misses() })
			}
		})
		const name = "keylessgone"
		m1, m2 := manifest(base, "gone bare"), manifest(base, "gone media")
		h1, h2 := bare(t, base, name, "pass", m1), envelope(t, base, name+"#media", m2)
		armed = true
		prefetchHeadBlobs(base, name, keylessPass)
		if at < 0 {
			t.Fatal("the store saw no blob request")
		}
		if got := misses(); got != at {
			t.Errorf("the prefetch derived %d key(s) after the memo was cleared", got-at)
		}
		staged(t, m1, m2, h1, h2)
	})
	t.Run("a sign-out clears the memo at the first ref capability", func(t *testing.T) {
		for _, c := range []struct {
			name        string
			seed, multi bool
		}{{"keylesscapsnone", false, false}, {"keylesscapshead", true, false}, {"keylesscapsunit", true, true}} {
			state(t)
			resetCapReadCache(t)
			store := newHTTPStore(t)
			var want []string
			if c.seed {
				m1, m2 := manifest(store, c.name), manifest(store, c.name+" media")
				want = []string{m1, m2, bare(t, store, c.name, "pass", m1), envelope(t, store, c.name+"#media", m2)}
			}
			if c.multi { // this phone's own head wins over the single head and the legacy one
				keylessUnitID(t)
				t.Setenv("NOWHERE_MULTIDEVICE", "1")
				own := postBlob(store, []byte("this phone's head of "+c.name))
				putRef(store, unitHeadRef(c.name, keylessPass, deviceUnitID()), own)
				putRef(store, profileRefLegacy(c.name, keylessPass), want[0])
				want = []string{own, want[1], want[3]}
			}
			var once sync.Once
			at := -1
			gw := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				var req struct {
					Refs []string `json:"refs"`
				}
				if r.URL.Path != "/caps" || json.NewDecoder(r.Body).Decode(&req) != nil {
					http.NotFound(w, r)
					return
				}
				once.Do(func() {
					deriveKeyForget()
					deriveKeyMu.Lock()
					at = deriveKeyMisses
					deriveKeyMu.Unlock()
				})
				caps := map[string]string{}
				for _, ref := range req.Refs {
					caps[ref] = store + "/" + ref
				}
				json.NewEncoder(w).Encode(capsResp{Caps: caps, TTLSeconds: 60})
			}))
			t.Cleanup(gw.Close)
			t.Setenv("GATEWAY_URL", gw.URL)
			prefetchHeadBlobs("s3", c.name, keylessPass)
			t.Setenv("GATEWAY_URL", "")
			t.Setenv("NOWHERE_MULTIDEVICE", "")
			if at < 0 {
				t.Fatal("the gateway saw no capability request")
			}
			deriveKeyMu.Lock()
			kept, got := len(deriveKeyCache), deriveKeyMisses
			deriveKeyMu.Unlock()
			if kept != 0 || got != at {
				t.Errorf("%s: after the sign-out the memo holds %d key(s) and %d were derived, want none", c.name, kept, got-at)
			}
			writeAuthMu.Lock()
			proofs := len(writeAuthReg)
			writeAuthMu.Unlock()
			if proofs != 0 {
				t.Errorf("%s: %d write proof(s) came back after the sign-out", c.name, proofs)
			}
			staged(t, want...)
		}
	})
}

// keylessUnitID gives the test a unit id file of its own.
func keylessUnitID(t *testing.T) {
	old := unitIDPath
	unitIDPath = filepath.Join(t.TempDir(), "unit-id")
	t.Cleanup(func() { unitIDPath = old })
}

func TestKeylessRead_Stranded(t *testing.T) {
	const name = "keylessstranded"
	k, dk := deriveKey(name, keylessPass), randBytes(32)
	se := keyslot{Kind: "se", Wrapped: wrap(randBytes(32), dk)}
	pass := keyslot{Kind: "pass", Wrapped: wrap(k, dk)}
	key := keyslot{Kind: "fido2", Wrapped: wrap(randBytes(32), dk), CredID: "cred", Salt: "salt", UV: true}
	rec := keyslot{Kind: "recovery", Wrapped: wrap(randBytes(32), dk)}
	rec2 := keyslot{Kind: "recovery", Wrapped: wrap(randBytes(32), dk)}
	sealed := func(s ...keyslot) []byte {
		return keylessSeal(t, name, keylessPass, sealedHeader{Version: 5, Hardened: true}, s, dk)
	}
	today := func(s ...keyslot) []byte { return serializeVault(&vault{V: 1, Slots: s}) }
	why := func(stored, known []byte) string {
		s, kn := strandedVaults(stored, known, k)
		if s == nil {
			if kn != nil {
				t.Error("a known vault without a stored one")
			}
			return "nil"
		}
		return strandedReason(s, kn, name, keylessPass)
	}
	cutHeader := keylessChange(t, sealed(se, rec), "header")
	for _, c := range []struct {
		what          string
		stored, known []byte
		want          string
	}{
		{"the same locks sealed twice", sealed(se, rec), sealed(se, rec), "unlock-lost"},
		{"a new pass slot", sealed(se, pass, rec), sealed(se, rec), "locks-changed"},
		{"the same locks and a key", sealed(se, key, rec), sealed(se, key, rec), "unlock-lost-key"},
		{"a new pass slot and a key", sealed(se, key, pass, rec), sealed(se, key, rec), "locks-changed-key"},
		{"sealed against today's form", sealed(se, rec), today(se, rec), "unlock-lost"},
		{"today's form against sealed", today(se, rec), sealed(se, rec), "unlock-lost"},
		{"today's form against sealed, another pass slot", today(se, pass, rec), sealed(se, rec), "locks-changed"},
		{"both of today's form", today(se, rec), today(se, rec), "unlock-lost"},
		{"both of today's form, another recovery slot: as on main", today(se, rec2), today(se, rec), "locks-changed"},
		{"the header is not needed", cutHeader, sealed(se, rec), "unlock-lost"},
		{"a cut known", sealed(se, rec), sealed(se, rec)[:300], "nil"},
		{"a cut stored", sealed(se, rec)[:300], sealed(se, rec), "nil"},
		{"a known slot that does not open", sealed(se, rec), keylessChange(t, sealed(se, rec), "box"), "nil"},
		{"a stored slot that does not open", keylessChange(t, sealed(se, rec), "box"), sealed(se, rec), "nil"},
		{"today's form, no known head", today(se, rec), nil, "nil"},
		{"a raw known head", today(se, rec), []byte("a raw head"), "nil"},
	} {
		if got := why(c.stored, c.known); got != c.want {
			t.Errorf("%s: %q, want %q", c.what, got, c.want)
		}
	}

	// The save itself. Today only the known head can be sealed there.
	for _, damaged := range []bool{false, true} {
		resetStrandedSeal(t)
		t.Setenv("NOWHERE_STATE", t.TempDir())
		t.Setenv("NOWHERE_FIDO2_HMAC", "")
		t.Setenv("NOWHERE_SE_SECRET", "")
		var mu sync.Mutex
		writes := 0
		base := keylessWatch(t, newHTTPStore(t), func(r *http.Request) {
			if r.Method != "GET" {
				mu.Lock()
				writes++
				mu.Unlock()
			}
		})
		name := fmt.Sprintf("keylesspush%v", damaged)
		src, rcptRef, _ := strandedSetup(t, base, name, keylessPass)
		chip := make([]byte, 32)
		rand.Read(chip)
		if err := enrollSE(base, name, keylessPass, chip); err != nil {
			t.Fatal(err)
		}
		h1 := getRef(base, headKey(base, name, keylessPass))
		v, ok := parseVault(getBlob(base, h1))
		if !ok {
			t.Fatal("the stored head is not a vault")
		}
		vdk := unwrapDK(v, "se", kekSE(name, keylessPass, chip))
		known := keylessSeal(t, name, keylessPass, sealedHeader{Manifest: v.Manifest, Version: v.Version, Hardened: true}, v.Slots, vdk)
		if damaged {
			known = known[:len(known)-1]
		}
		writeRestoreReceipt(rcptRef, postBlob(base, known))
		mu.Lock()
		writes = 0
		mu.Unlock()
		var failed any
		func() {
			defer func() { failed = recover() }()
			pushProfile(base, name, keylessPass, src)
		}()
		if damaged {
			if failed == nil || !strings.Contains(fmt.Sprint(failed), "no slot opens") || sealRefused {
				t.Errorf("a damaged known head: failed %v, refused %v %q; want the failure of today", failed, sealRefused, sealRefusedWhy)
			}
		} else if failed != nil || !sealRefused || sealRefusedWhy != "unlock-lost" {
			t.Errorf("a sealed known head: failed %v, refused %v %q; want unlock-lost", failed, sealRefused, sealRefusedWhy)
		}
		mu.Lock()
		if writes != 0 || getRef(base, headKey(base, name, keylessPass)) != h1 {
			t.Errorf("damaged %v: a push no slot opens wrote to the store (%d requests)", damaged, writes)
		}
		mu.Unlock()
	}
}

func TestKeylessRead_Versions(t *testing.T) {
	head := func(version uint64) []byte {
		dk := randBytes(32)
		return keylessSeal(t, "keylessversion", keylessPass, sealedHeader{Version: version},
			[]keyslot{{Kind: "pass", Wrapped: wrap(deriveKey("keylessversion", keylessPass), dk)}}, dk)
	}
	base := newHTTPStore(t)
	if got := headVersionOf(base, postBlob(base, head(9))); got != 0 {
		t.Errorf("headVersionOf a sealed vault = %d, want 0 (unknown)", got)
	}
	if got := headVersionOf(base, postBlob(base, cxeHead(9))); got != 9 {
		t.Errorf("headVersionOf a vault of today's form = %d, want 9", got)
	}

	s := newCxeStore(t, "cxe-keyless")
	cxeEnv(t, s, "cxe-ak", "cxe-sk")
	for _, c := range []struct {
		dest, export []byte
		words        string
	}{
		{head(9), head(4), "(dest=0 src=0"},
		{cxeHead(9), head(4), "(dest=9 src=0"},
	} {
		s.hold("blob/"+cxeHash(c.dest), c.dest)
		s.hold("ref/cxe-keyless-head", []byte(cxeHash(c.dest)))
		dir, _ := cxeFolder(t, [][]byte{c.export}, map[string]string{"cxe-keyless-head": cxeHash(c.export)})
		rc, out, errOut := cxeRun(t, dir, false)
		if rc != 2 || !strings.Contains(out, c.words) {
			t.Errorf("rc = %d, want 2 and %q\nstdout:\n%s\nstderr:\n%s", rc, c.words, out, errOut)
		}
	}
	if p := s.puts(); len(p) != 0 {
		t.Errorf("a refused copy wrote to the store: %v", p)
	}
}
