package main

// NWP-20261224-47: sealed_heads.go against testdata/sealed-heads-v1.json, whose generator shares no code with it. When
// a vector and the codec disagree, docs/rotating-head-names-design.md section 12 decides: never paste the codec's
// output into the file.

import (
	"bytes"
	"crypto/ecdh"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/tyler-smith/go-bip39"
)

// nowhere-cloud pins the same value for its copy (internal/headseal/testdata/sealed-heads-v1.json).
const sealedVectorsSHA256 = "9b4f2d26c5882e56fcc0a9266f1da33fb97af686e70c52a4741cd16d81026294"

type sealedVec struct {
	Name        string
	Blob        []byte
	DK          string
	K           string
	RecKEK      string `json:"rec_kek"`
	RecSeed     string `json:"rec_seed"`
	Nonces      []string
	Slots       []json.RawMessage
	Header      json.RawMessage
	HeaderBytes int             `json:"header_bytes"`
	KBox        sealedKBox      `json:"k_box"`
	Outside     json.RawMessage `json:"outside"`
	ClearText   string          `json:"clear_text"` // the exact text of a clear slot that another writer spelled
	Resealed    []byte          // what a writer makes of a vault that has Outside or ClearText
	Escape      string
	Inner       []struct{ Where, Key, Nonce, Plain, AD string }
}

type sealedEnvVec struct {
	Name      string
	Blob      []byte
	DKScope   string `json:"dk_scope"`
	ScopeName string `json:"scope_name"`
	Manifest  string
	Nonce     string
	HeadValue string `json:"head_value"`
}

type sealedVectors struct {
	Constants map[string]string
	Vaults    []sealedVec
	Envelopes []sealedEnvVec
	Refusals  []struct {
		Name, Kind, Base string
		Blob             []byte
		ScopeName        string             `json:"scope_name"`
		Stop             map[string]*string // null: this reader reads the vault as its base
		Shut             []int
		Write            string // "refused": every slot opens, and a save must still be refused
		SigGood          bool   `json:"sig_good"`
	}
	WrongKeys []struct {
		Name, Kind, Base, Key, Given string
		Blob                         []byte
		ScopeName                    string `json:"scope_name"`
		WouldGive                    string `json:"would_give"` // what a reader without the length check returns
	} `json:"wrong_keys"`
	Classify []struct {
		Name, Class string
		Blob        []byte
		ReadsAs     string `json:"reads_as"`
	}
	Index []struct {
		Name, Bare, Scope, Vault, Envelope string // Vault or Envelope
		Candidates                         []struct {
			From, Key       string
			Verifies, Opens bool // Verifies for a vault, Opens for an envelope
		}
	}
	Recover []struct {
		Name, Base, Opens string
		Keeps             []int
		HeaderDrops       []string `json:"header_drops"`
		HeaderAdds        []string `json:"header_adds"`
		Result            sealedVec
	}
}

func sealedLoad(t *testing.T) *sealedVectors {
	t.Helper()
	b, err := os.ReadFile("testdata/sealed-heads-v1.json")
	if err != nil {
		t.Fatal(err)
	}
	if got := sha256.Sum256(b); hex.EncodeToString(got[:]) != sealedVectorsSHA256 {
		t.Fatalf("sealed-heads-v1.json has sha256 %x, want %s: both repositories hold this file byte for byte", got, sealedVectorsSHA256)
	}
	f := &sealedVectors{}
	if err := json.Unmarshal(b, f); err != nil {
		t.Fatal(err)
	}
	got := []int{len(f.Vaults), len(f.Envelopes), len(f.Refusals), len(f.WrongKeys), len(f.Classify), len(f.Index), len(f.Recover)}
	if want := []int{18, 3, 46, 4, 62, 3, 16}; !reflect.DeepEqual(got, want) {
		t.Fatalf("vaults, envelopes, refusals, wrong_keys, classify, index, recover: %v, want %v", got, want)
	}
	return f
}

func (f *sealedVectors) vault(t *testing.T, name string) *sealedVec {
	t.Helper()
	for i := range f.Vaults {
		if f.Vaults[i].Name == name {
			return &f.Vaults[i]
		}
	}
	t.Fatalf("no vault vector %q", name)
	return nil
}

func (f *sealedVectors) envelope(t *testing.T, name string) *sealedEnvVec {
	t.Helper()
	for i := range f.Envelopes {
		if f.Envelopes[i].Name == name {
			return &f.Envelopes[i]
		}
	}
	t.Fatalf("no envelope vector %q", name)
	return nil
}

func sealedHex(t *testing.T, s string) []byte {
	t.Helper()
	b, err := hex.DecodeString(s)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func sealedCompact(t *testing.T, raw []byte) string {
	t.Helper()
	var b bytes.Buffer
	if err := json.Compact(&b, raw); err != nil {
		t.Fatal(err)
	}
	return b.String()
}

// sealedExtra gives the one key of the object raw that a later version put there, if it has it. The vectors have two:
// x_later in a header and x_slot_later in a slot.
func sealedExtra(t *testing.T, raw json.RawMessage, key string) []sealedField {
	t.Helper()
	var all map[string]json.RawMessage
	if err := json.Unmarshal(raw, &all); err != nil {
		t.Fatal(err)
	}
	if x, ok := all[key]; ok {
		return []sealedField{{key, json.RawMessage(sealedCompact(t, x))}}
	}
	return nil
}

// sealedPlainSlots gives each slot vector's "by" and its keyslot, read without the codec. The value of an unknown key is
// as the slot's own text spells it.
func sealedPlainSlots(t *testing.T, v *sealedVec) (by []string, slots []sealedSlotIn) {
	t.Helper()
	for _, raw := range v.Slots {
		var s struct {
			By string `json:"by"`
			keyslot
		}
		if err := json.Unmarshal(raw, &s); err != nil {
			t.Fatal(err)
		}
		extra := sealedExtra(t, raw, "x_slot_later")
		if s.By == "clear" && v.ClearText != "" && extra != nil {
			var text map[string]json.RawMessage
			if err := json.Unmarshal([]byte(v.ClearText), &text); err != nil {
				t.Fatal(err)
			}
			extra[0].raw = text[extra[0].key]
		}
		by = append(by, s.By)
		slots = append(slots, sealedSlotIn{keyslot: s.keyslot, extra: extra})
	}
	return by, slots
}

// sealedPlainHeader reads the header vector without the codec.
func sealedPlainHeader(t *testing.T, v *sealedVec) *sealedHeader {
	t.Helper()
	h := &sealedHeader{}
	if err := json.Unmarshal(v.Header, h); err != nil {
		t.Fatal(err)
	}
	h.extra = sealedExtra(t, v.Header, "x_later")
	return h
}

// sealedUnread is slots without the note of the entry each was read from, as sealedPlainSlots gives them.
func sealedUnread(slots []sealedSlotIn) []sealedSlotIn {
	out := append([]sealedSlotIn{}, slots...)
	for i := range out {
		out[i].from = sealedSlotBox{}
	}
	return out
}

func sealedNonces(t *testing.T, list ...string) func() []byte {
	return func() []byte {
		if len(list) == 0 {
			t.Error("the codec drew more nonces than the vector has")
			return nil
		}
		n := sealedHex(t, list[0])
		list = list[1:]
		return n
	}
}

// sealedStage reads a blob as a caller will, holding K or the recovery KEK, and says where it stopped. The header is
// there only for the stage "read".
func sealedStage(t *testing.T, f *sealedVectors, blob, k, rec []byte) (stage string, h *sealedHeader) {
	t.Helper()
	v, err := parseSealedVault(blob)
	if err != nil {
		if !errors.Is(err, errSealedShape) || v != nil || vaultFormOf(blob) == vaultFormSealed {
			t.Fatalf("parse: %v, form %d", err, vaultFormOf(blob))
		}
		return "shape", nil
	}
	if vaultFormOf(blob) != vaultFormSealed {
		t.Fatal("parseSealedVault took what vaultFormOf does not call sealed")
	}
	var slots []sealedSlotIn
	keks := map[string][]byte{"se": sealedHex(t, f.Constants["se_kek"]), "fido2": sealedHex(t, f.Constants["fido2_kek"])}
	if k != nil {
		keks["pass"] = k
		slots, _ = v.slotsK(k)
	} else {
		keks["recovery"] = rec
		slots, _ = v.slotRecovery(sealedMAC(rec, "nowhere-recovery-seed-v1"))
		clear, _ := v.slotsClear()
		slots = append(slots, clear...)
	}
	for _, s := range slots {
		dk, ok := unwrap(keks[s.Kind], s.Wrapped)
		if !ok {
			continue
		}
		h, err := v.openHeader(dk)
		switch {
		case errors.Is(err, errSealedSig):
			return "sig", nil
		case errors.Is(err, errSealedHeader):
			return "header", nil
		case err != nil:
			t.Fatalf("header: %v", err)
		}
		return "read", h
	}
	return "slot", nil
}

// sealedReadsAs checks that a reader holding k (or rec) gets the header of vec from blob.
func sealedReadsAs(t *testing.T, f *sealedVectors, vec *sealedVec, blob, k, rec []byte) {
	t.Helper()
	if at, h := sealedStage(t, f, blob, k, rec); at != "read" || !reflect.DeepEqual(h, sealedPlainHeader(t, vec)) {
		t.Errorf("a reader holding K %v, the recovery KEK %v: stopped at %s, or read another header than %s: %+v",
			k != nil, rec != nil, at, vec.Name, h)
	}
}

func TestSealedHeadsOpen(t *testing.T) {
	f := sealedLoad(t)
	for i := range f.Vaults {
		vec := &f.Vaults[i]
		t.Run(vec.Name, func(t *testing.T) {
			k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
			if vaultFormOf(vec.Blob) != vaultFormSealed {
				t.Fatal("not taken for a sealed vault")
			}
			v, err := parseSealedVault(vec.Blob)
			if err != nil {
				t.Fatal(err)
			}

			// The slots: each opens under its own key alone, with the values the vector has.
			by, want := sealedPlainSlots(t, vec)
			seed := sealedHex(t, vec.RecSeed)
			byK, noK := v.slotsK(k)
			byR, noR := v.slotRecovery(seed)
			byClear, noClear := v.slotsClear()
			if noK+noR+noClear != 0 || len(byK)+len(byR)+len(byClear) != len(want) {
				t.Fatalf("slots: opened %d+%d+%d of %d, not opened %d+%d+%d",
					len(byK), len(byR), len(byClear), len(want), noK, noR, noClear)
			}
			got := map[string][]sealedSlotIn{"k": byK, "r": byR, "clear": byClear}
			for i, w := range want {
				if g := got[by[i]]; len(g) == 0 || g[0].from != v.slots[i] || !reflect.DeepEqual(sealedUnread(g)[0], w) {
					t.Fatalf("slot %d (%s): got %+v, want %+v", i, by[i], g, w)
				}
				got[by[i]] = got[by[i]][1:]
			}
			if all := v.slotsAll(k, seed); !reflect.DeepEqual(sealedUnread(all), want) {
				t.Fatalf("slotsAll: got %+v, want %+v", all, want)
			}

			if n := len(want) - 1; vec.ClearText != "" {
				if p, err := base64.StdEncoding.DecodeString(v.slots[n].Box); err != nil || strings.TrimRight(string(p), " ") != vec.ClearText {
					t.Errorf("the clear slot holds %q (%v), want %q", p, err, vec.ClearText)
				}
			}

			// Another K opens nothing, and the counts say so.
			if o, no := v.slotsK(make([]byte, 32)); len(o) != 0 || no != len(byK) {
				t.Errorf("a wrong K opened %d slots and counted %d closed, want 0 and %d", len(o), no, len(byK))
			}
			if o, no := v.slotRecovery(make([]byte, 32)); len(o) != 0 || no != len(byR) {
				t.Errorf("a wrong seed opened %d slots and counted %d closed, want 0 and %d", len(o), no, len(byR))
			}
			if _, _, ok := v.openKBox(make([]byte, 32)); ok {
				t.Error("a wrong K opened k_box")
			}

			telPub, hardened, ok := v.openKBox(k)
			if !ok || telPub != vec.KBox.TelPub || hardened != vec.KBox.Hardened {
				t.Errorf("k_box: %q %v %v, want %+v", telPub, hardened, ok, vec.KBox)
			}
			if !v.verify(dk) || v.verify(k) {
				t.Error("verify must accept the DK and nothing else")
			}
			h, err := v.openHeader(dk)
			if err != nil {
				t.Fatal(err)
			}
			if w := sealedPlainHeader(t, vec); !reflect.DeepEqual(h, w) {
				t.Errorf("header:\n got %+v\nwant %+v", h, w)
			}
			if h.TelPub != telPub || h.Hardened != hardened {
				t.Error("k_box and the header disagree")
			}

			// The sizes a store sees.
			if p, ok := unwrap(sealedMAC(dk, "nowhere-vault-header-v1"), v.header); !ok || len(p) != vec.HeaderBytes || len(p)%4096 != 0 {
				t.Errorf("the header box holds %d bytes, want %d", len(p), vec.HeaderBytes)
			}

			sealedReadsAs(t, f, vec, vec.Blob, k, nil)
			if vec.RecKEK != "" {
				sealedReadsAs(t, f, vec, vec.Blob, nil, sealedHex(t, vec.RecKEK))
			}
			sealedOpenInner(t, f, vec, h, dk)
		})
	}
}

// sealedOpenInner opens what the header carries sealed on its own, with today's code.
func sealedOpenInner(t *testing.T, f *sealedVectors, vec *sealedVec, h *sealedHeader, dk []byte) {
	t.Helper()
	for _, in := range vec.Inner {
		var box string
		switch in.Where {
		case "header.pin":
			box = h.Pin
		case "header.tel_priv":
			box = h.TelPriv
			priv, err := ecdh.X25519().NewPrivateKey(sealedHex(t, in.Plain))
			if err != nil || base64.StdEncoding.EncodeToString(priv.PublicKey().Bytes()) != h.TelPub {
				t.Errorf("tel_pub is not the public half of tel_priv (%v)", err)
			}
		case "header.scopes":
			box = h.Scopes
		case "header.relay":
			box = h.Relay
		default:
			continue
		}
		if p, ok := unwrap(sealedHex(t, in.Key), box); !ok || hex.EncodeToString(p) != in.Plain {
			t.Errorf("%s does not open to its value", in.Where)
		}
	}
	if h.PortRoot == nil {
		return
	}
	login := &portRootLogin{HMAC: sealedHex(t, f.Constants["port_root_hmac"])}
	if len(h.PortRoot.Keys) != 0 {
		login.CredID, login.Salt = h.PortRoot.Keys[0].CredID, h.PortRoot.Keys[0].Salt
	}
	root, _, err := portRootOpen(&vault{RecoveryRef: h.RecoveryRef, PortRoot: h.PortRoot}, dk, login)
	if err != nil || hex.EncodeToString(root) != f.Constants["port_root_secret"] {
		t.Errorf("port_root does not open: %v", err)
	}
}

// sealedCheckSeal checks a seal of vec's values with vec's nonces. The bytes must be want, but for a label with & < >
// that the generator wrote as it is: Go writes \u0026 and so on, which is the same JSON, so there the values count.
func sealedCheckSeal(t *testing.T, f *sealedVectors, vec *sealedVec, got, want []byte) {
	t.Helper()
	plain := string(vec.Header)
	for _, s := range vec.Slots {
		plain += string(s)
	}
	if !strings.ContainsAny(plain, "&<>") || vec.Escape == "html" {
		if !bytes.Equal(got, want) {
			t.Fatalf("other bytes (%d, want %d)", len(got), len(want))
		}
		return
	}
	k := sealedHex(t, vec.K)
	sealedReadsAs(t, f, vec, got, k, nil)
	v, err := parseSealedVault(got)
	if err != nil {
		t.Fatal(err)
	}
	if _, slots := sealedPlainSlots(t, vec); !reflect.DeepEqual(sealedUnread(v.slotsAll(k, sealedHex(t, vec.RecSeed))), slots) {
		t.Fatal("other slots")
	}
}

func TestSealedHeadsExactBytes(t *testing.T) {
	f := sealedLoad(t)
	for i := range f.Vaults {
		vec := &f.Vaults[i]
		t.Run(vec.Name, func(t *testing.T) {
			k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
			want := vec.Blob
			if vec.Resealed != nil { // a key outside the header is not carried, and a clear slot keeps its bytes
				want = vec.Resealed
			}
			if (vec.Outside == nil && vec.ClearText == "") != (vec.Resealed == nil) || bytes.Contains(want, []byte("x_outside")) {
				t.Fatal("the vector's outside, clear_text and resealed do not go together")
			}
			if vec.ClearText == "" { // the values alone do not tell how another writer spelled a clear slot
				_, slots := sealedPlainSlots(t, vec)
				got, err := sealVault(sealedPlainHeader(t, vec), slots, k, dk, sealedNonces(t, vec.Nonces...))
				if err != nil {
					t.Fatal(err)
				}
				sealedCheckSeal(t, f, vec, got, want)
			}

			// And from what the reader gives back, so a parse loses nothing the writer needs.
			v, err := parseSealedVault(vec.Blob)
			if err != nil {
				t.Fatal(err)
			}
			h, err := v.openHeader(dk)
			if err != nil {
				t.Fatal(err)
			}
			slots := v.slotsAll(k, h.RecSeed)
			got, err := sealVault(h, slots, k, dk, sealedNonces(t, vec.Nonces...))
			if err != nil {
				t.Fatal(err)
			}
			sealedCheckSeal(t, f, vec, got, want)

			// The recovery slot is written last wherever the caller has it.
			n := len(slots) - 1
			turned := append([]sealedSlotIn{slots[n]}, slots[:n]...)
			if got, err = sealVault(h, turned, k, dk, sealedNonces(t, vec.Nonces...)); err != nil {
				t.Fatal(err)
			}
			sealedCheckSeal(t, f, vec, got, want)
		})
	}
}

func TestSealedHeadsRefusals(t *testing.T) {
	f := sealedLoad(t)
	for _, r := range f.Refusals {
		t.Run(r.Name, func(t *testing.T) {
			switch r.Kind {
			case "vault":
				base := f.vault(t, r.Base)
				k, rec := sealedHex(t, base.K), sealedHex(t, base.RecKEK)
				form := vaultFormSealed
				for who, key := range map[string][2][]byte{"k": {k, nil}, "rec": {nil, rec}} {
					stop, ok := r.Stop[who]
					if !ok {
						t.Fatalf("no stop for %s", who)
					}
					if stop == nil {
						sealedReadsAs(t, f, base, r.Blob, key[0], key[1])
						continue
					}
					if at, _ := sealedStage(t, f, r.Blob, key[0], key[1]); at != *stop {
						t.Errorf("a reader holding %s stopped at %s, want %s", who, at, *stop)
					}
					if *stop == "shape" {
						form = vaultFormDamaged
					}
				}
				if got := vaultFormOf(r.Blob); got != form {
					t.Errorf("form %d, want %d", got, form)
				}

				// The sig as text, computed here, so that a stop is not for another reason than the vector says.
				n := len(r.Blob) - 46
				unsigned := string(r.Blob[:n]) + `"}`
				if good := string(r.Blob[n:]) == sealedSig(sealedHex(t, base.DK), []byte(unsigned))+`"}`; good != r.SigGood {
					t.Errorf("the sig is good: %v, want %v", good, r.SigGood)
				}
				if r.Shut == nil {
					return
				}
				v, err := parseSealedVault(r.Blob)
				if err != nil {
					t.Fatal(err)
				}
				_, want := sealedPlainSlots(t, base)
				for _, i := range r.Shut {
					want[i] = sealedSlotIn{}
				}
				seed := sealedHex(t, base.RecSeed)
				all := v.slotsAll(k, seed)
				if (r.Write == "refused") != (len(r.Shut) == 0) {
					t.Fatal("the vector does not say why a save is refused")
				}
				if r.Write == "refused" { // one recovery slot more than its base, and it opens
					n := len(want)
					if len(all) != n+1 || all[n].Kind != "recovery" || all[n].Wrapped == want[n-1].Wrapped {
						t.Fatalf("slots: %+v", all)
					}
					if dk, ok := unwrap(rec, all[n].Wrapped); !ok || hex.EncodeToString(dk) != base.DK {
						t.Error("the second recovery slot does not give the DK")
					}
					want = append(want, sealedUnread(all)[n])
				}
				if !reflect.DeepEqual(sealedUnread(all), want) {
					t.Errorf("slots: got %+v, want %+v", all, want)
				}
				_, noK := v.slotsK(k)
				_, noR := v.slotRecovery(seed)
				if noK+noR != len(r.Shut) {
					t.Errorf("%d+%d slots counted as closed, want %d", noK, noR, len(r.Shut))
				}
				if b, err := sealVault(sealedPlainHeader(t, base), all, k, sealedHex(t, base.DK), nil); !errors.Is(err, errSealedWrite) || b != nil {
					t.Errorf("a save was not refused: %v", err)
				}
			case "envelope":
				want := map[string]error{"open": errHeadEnvelopeOpen, "scope": errHeadEnvelopeScope, "manifest": errHeadEnvelopeValue}
				e := f.envelope(t, r.Base)
				stop := r.Stop["dk_scope"]
				if stop == nil || want[*stop] == nil || r.ScopeName == "" {
					t.Fatal("the vector has no known stop, or no scope_name")
				}
				if dk, m, err := openHeadEnvelope(r.ScopeName, r.Blob, sealedHex(t, e.DKScope)); !errors.Is(err, want[*stop]) || m != "" || dk != nil {
					t.Errorf("got %q, %v; want the stop %s", m, err, *stop)
				}
			default:
				t.Errorf("unknown kind %q", r.Kind)
			}
		})
	}
}

// TestSealedHeadsWrongKeys: a key that is not 32 bytes is refused, although each blob here reads under the one given. A
// store can make a vault or an envelope under an empty key, and a caller that missed a failed unwrap holds one.
func TestSealedHeadsWrongKeys(t *testing.T) {
	f := sealedLoad(t)
	for _, w := range f.WrongKeys {
		t.Run(w.Name, func(t *testing.T) {
			given := sealedHex(t, w.Given)
			switch w.Kind + " " + w.Key {
			case "vault dk":
				v, err := parseSealedVault(w.Blob)
				if err != nil {
					t.Fatal(err)
				}
				var h sealedHeader
				p, ok := unwrap(sealedMAC(given, sealedHeaderLabel), v.header)
				if !ok || json.Unmarshal(p, &h) != nil || h.Manifest != w.WouldGive || sealedSig(given, v.signed) != v.sig {
					t.Fatal("the blob does not read under the key given, so the case proves nothing")
				}
				if v.verify(given) {
					t.Error("verify took the key")
				}
				if dk, ok := v.dkAmong(given); ok || dk != nil {
					t.Error("dkAmong took the key")
				}
				if h, err := v.openHeader(given); !errors.Is(err, errSealedSig) || h != nil {
					t.Errorf("openHeader: %+v, %v", h, err)
				}
			case "envelope dk_scope":
				p, ok := unwrap(sealedMAC(given, headEnvLabel), base64.StdEncoding.EncodeToString(w.Blob[8:]))
				if !ok || !strings.HasPrefix(string(p), `{"manifest":"`+w.WouldGive+`"`) {
					t.Fatal("the blob does not open under the key given, so the case proves nothing")
				}
				if dk, m, err := openHeadEnvelope(w.ScopeName, w.Blob, given); !errors.Is(err, errHeadEnvelopeOpen) || m != "" || dk != nil {
					t.Errorf("got %q, %v", m, err)
				}
			default:
				t.Fatalf("unknown kind and key %q %q", w.Kind, w.Key)
			}
		})
	}

	// K and the recovery seed, which the vectors do not have: one zero byte more is the same HMAC key.
	vec := f.vault(t, "untied")
	k, seed := append(sealedHex(t, vec.K), 0), append(sealedHex(t, vec.RecSeed), 0)
	v, err := parseSealedVault(vec.Blob)
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := unwrap(sealedMAC(k, sealedKBoxLabel), v.kBox); !ok {
		t.Fatal("the longer K is another key, so the cases prove nothing")
	}
	t.Run("k", func(t *testing.T) {
		if open, closed := v.slotsK(k); len(open) != 0 || closed != 1 {
			t.Errorf("slotsK opened %d, closed %d", len(open), closed)
		}
		if _, _, ok := v.openKBox(k); ok {
			t.Error("k_box opened")
		}
	})
	t.Run("rec_seed", func(t *testing.T) {
		if open, closed := v.slotRecovery(seed); len(open) != 0 || closed != 1 {
			t.Errorf("slotRecovery opened %d, closed %d", len(open), closed)
		}
	})
	t.Run("both", func(t *testing.T) {
		if all := v.slotsAll(k, seed); !reflect.DeepEqual(all, make([]sealedSlotIn, 2)) {
			t.Errorf("slotsAll: %+v", all)
		}
	})
}

// TestSealedHeadsClassify: the three forms of a blob with the vault magic. A damaged one that passed for a raw head
// would let a delete answer "deleted" while the 12 words still open the profile.
func TestSealedHeadsClassify(t *testing.T) {
	f := sealedLoad(t)
	forms := map[string]vaultForm{"old": vaultFormOld, "sealed": vaultFormSealed, "damaged": vaultFormDamaged}
	for _, c := range f.Classify {
		t.Run(c.Name, func(t *testing.T) {
			want, ok := forms[c.Class]
			if !ok {
				t.Fatalf("unknown class %q", c.Class)
			}
			if got := vaultFormOf(c.Blob); got != want {
				t.Fatalf("form %d, want %d (%s)", got, want, c.Class)
			}
			if _, err := parseSealedVault(c.Blob); (err == nil) != (want == vaultFormSealed) {
				t.Errorf("parseSealedVault: %v", err)
			}
			if (c.ReadsAs != "") != (want == vaultFormSealed) {
				t.Fatal("reads_as must stand on a sealed row and on no other")
			}
			if want == vaultFormSealed {
				vec := f.vault(t, c.ReadsAs)
				sealedReadsAs(t, f, vec, c.Blob, sealedHex(t, vec.K), nil)
				sealedReadsAs(t, f, vec, c.Blob, nil, sealedHex(t, vec.RecKEK))
			}
			if _, ok := parseVault(c.Blob); want == vaultFormOld && !ok {
				t.Error("today's parser does not read it")
			}
		})
	}
	const slots = `"slots":[{"kind":"pass","wrapped":"AAAA"}]`
	for name, c := range map[string]struct {
		body string
		want vaultForm
	}{
		"an old one":              {`{"v":1,` + slots + `}`, vaultFormOld},
		"old, Header beside":      {`{"v":1,` + slots + `,"Header":"x"}`, vaultFormOld}, // no key of today's
		"old, Manifest alone":     {`{"v":1,` + slots + `,"Manifest":"x"}`, vaultFormOld},
		"old, Pin alone, null":    {`{"v":1,` + slots + `,"Pin":null}`, vaultFormOld},
		"old, V before v":         {`{"V":1,"v":1,` + slots + `}`, vaultFormDamaged},
		"old, v is 1.0":           {`{"v":1.0,` + slots + `}`, vaultFormDamaged},
		"old, v is text":          {`{"v":"1",` + slots + `}`, vaultFormDamaged},
		"old, v is negative":      {`{"v":-1,` + slots + `}`, vaultFormDamaged},
		"old, no UTF-8 in a name": {`{"v":1,` + slots + ",\"x\xff\":1}", vaultFormDamaged},
	} {
		t.Run(strings.ReplaceAll(name, " ", "_"), func(t *testing.T) {
			if got := vaultFormOf([]byte("DSPRVLT1" + c.body)); got != c.want {
				t.Errorf("form %d, want %d", got, c.want)
			}
		})
	}
	for _, blob := range [][]byte{nil, []byte("DSPRVLT"), []byte(strings.Repeat("a", 64)), f.Envelopes[0].Blob} {
		if got := vaultFormOf(blob); got != vaultFormNone {
			t.Errorf("%.8q: form %d, want none", blob, got)
		}
	}
}

// TestSealedHeadsIndex: the DK of a scope vault, or the key of a scope's envelope, from the bare vault's scope index, by a holder of the 12 words alone.
func TestSealedHeadsIndex(t *testing.T) {
	f := sealedLoad(t)
	for _, c := range f.Index {
		t.Run(c.Name, func(t *testing.T) {
			bareVec := f.vault(t, c.Bare)
			at, bare := sealedStage(t, f, bareVec.Blob, nil, sealedHex(t, bareVec.RecKEK))
			if at != "read" {
				t.Fatalf("the bare vault stopped at %s", at)
			}
			bareDK := sealedHex(t, bareVec.DK)
			idx, ok := openScopeIndex(bareDK, bare.Scopes)
			if !ok {
				t.Fatal("the scope index does not open")
			}
			wrapped := map[string]string{"wrapped": idx[c.Scope].Wrapped, "prev": idx[c.Scope].Prev}
			var keys [][]byte
			for _, w := range c.Candidates {
				key, ok := unwrap(kekScopes(bareDK), wrapped[w.From])
				if !ok || hex.EncodeToString(key) != w.Key {
					t.Fatalf("%s: %x, want %s", w.From, key, w.Key)
				}
				keys = append(keys, key)
			}
			if c.Envelope != "" {
				e := f.envelope(t, c.Envelope)
				for i, w := range c.Candidates {
					if _, _, err := openHeadEnvelope(e.ScopeName, e.Blob, keys[i]); (err == nil) != w.Opens {
						t.Errorf("%s: %v, want opens %v", w.From, err, w.Opens)
					}
				}
				dk, m, err := openHeadEnvelope(e.ScopeName, e.Blob, keys...)
				if err != nil || m != e.Manifest || hex.EncodeToString(dk) != e.DKScope {
					t.Errorf("got %q under %x, %v; want %q under %s", m, dk, err, e.Manifest, e.DKScope)
				}
				// The checks after the open are for the key that opened it, not one more that does not open.
				if _, _, err := openHeadEnvelope(f.Envelopes[0].ScopeName, e.Blob, keys...); !errors.Is(err, errHeadEnvelopeScope) {
					t.Errorf("at another scope: %v", err)
				}
				if _, _, err := openHeadEnvelope(e.ScopeName, e.Blob); !errors.Is(err, errHeadEnvelopeOpen) {
					t.Errorf("without a key: %v", err)
				}
				return
			}
			vec := f.vault(t, c.Vault)
			v, err := parseSealedVault(vec.Blob)
			if err != nil {
				t.Fatal(err)
			}
			for i, w := range c.Candidates {
				if v.verify(keys[i]) != w.Verifies {
					t.Errorf("%s verifies: %v, want %v", w.From, !w.Verifies, w.Verifies)
				}
			}
			dk, ok := v.dkAmong(keys...)
			if !ok || hex.EncodeToString(dk) != vec.DK {
				t.Fatalf("dkAmong: %x, %v; want %s", dk, ok, vec.DK)
			}
			if h, err := v.openHeader(dk); err != nil || !reflect.DeepEqual(h, sealedPlainHeader(t, vec)) {
				t.Errorf("header: %+v, %v", h, err)
			}
			if dk, ok := v.dkAmong(bareDK); ok || dk != nil {
				t.Error("dkAmong gave a key that signed nothing")
			}
		})
	}
}

// TestSealedHeadsRecover: a recovery has only the name, the 12 words and a new passphrase. It opens the recovery slot,
// keeps no slot, and must not be stopped by the ones it cannot open.
func TestSealedHeadsRecover(t *testing.T) {
	f := sealedLoad(t)
	name := f.Constants["name"]
	words, err := bip39.NewMnemonic(sealedHex(t, f.Constants["entropy"]))
	if err != nil {
		t.Fatal(err)
	}
	entropy, err := bip39.EntropyFromMnemonic(words)
	if err != nil {
		t.Fatal(err)
	}
	rec, seed, kNew := kekRecovery(name, entropy), recSeed(name, entropy), sealedHex(t, f.Constants["k_recovered"])
	for i := range f.Recover {
		c := &f.Recover[i]
		t.Run(c.Name, func(t *testing.T) {
			base := f.vault(t, c.Base)
			v, err := parseSealedVault(base.Blob)
			if err != nil {
				t.Fatal(err)
			}
			opened, closed := v.slotRecovery(seed)
			if len(opened) == 0 {
				opened, closed = v.slotsClear()
			}
			if len(opened) != 1 || closed != 0 || opened[0].from.By != c.Opens || len(c.Keeps) != 0 {
				t.Fatalf("opened %+v (%d closed), want one %q slot and nothing kept", opened, closed, c.Opens)
			}
			dk, ok := unwrap(rec, opened[0].Wrapped)
			if !ok {
				t.Fatal("the recovery KEK does not open the slot")
			}
			h, err := v.openHeader(dk)
			if err != nil {
				t.Fatal(err)
			}
			var drops, adds []string
			if h.Hardened {
				drops = append(drops, "hardened")
			}
			if h.Pin != "" {
				drops = append(drops, "pin")
			}
			if h.RecSeed == nil {
				adds = append(adds, "rec_seed")
			}
			if strings.Join(drops, " ") != strings.Join(c.HeaderDrops, " ") || strings.Join(adds, " ") != strings.Join(c.HeaderAdds, " ") {
				t.Errorf("header keys: drops %v adds %v, want %v and %v", drops, adds, c.HeaderDrops, c.HeaderAdds)
			}
			h.Version++
			h.Hardened, h.Pin, h.RecSeed = false, "", seed
			if want := sealedPlainHeader(t, &c.Result); !reflect.DeepEqual(h, want) {
				t.Errorf("header:\n got %+v\nwant %+v", h, want)
			}

			// A recovery as it will run: its own slots, random nonces. The recovery slot stands first here on purpose.
			b, err := sealVault(h, []sealedSlotIn{
				{keyslot: keyslot{Kind: "recovery", Wrapped: wrap(rec, dk)}},
				{keyslot: keyslot{Kind: "pass", Wrapped: wrap(kNew, dk)}},
			}, kNew, dk, nil)
			if err != nil {
				t.Fatal(err)
			}
			sealedReadsAs(t, f, &c.Result, b, kNew, nil)
			sealedReadsAs(t, f, &c.Result, b, nil, rec)
			if at, _ := sealedStage(t, f, b, sealedHex(t, base.K), nil); at != "slot" {
				t.Errorf("the old passphrase stops at %s, want slot", at)
			}
			w, err := parseSealedVault(b)
			if err != nil || len(w.slots) != 2 || w.slots[0].By != "k" || w.slots[1].By != "r" {
				t.Errorf("slots of the recovered vault: %+v, %v", w, err)
			}

			// And the vector's own slots and nonces give the vector's bytes.
			_, slots := sealedPlainSlots(t, &c.Result)
			if b, err = sealVault(h, slots, kNew, dk, sealedNonces(t, c.Result.Nonces...)); err != nil {
				t.Fatal(err)
			}
			sealedCheckSeal(t, f, &c.Result, b, c.Result.Blob)
			sealedReadsAs(t, f, &c.Result, c.Result.Blob, kNew, nil)
			sealedReadsAs(t, f, &c.Result, c.Result.Blob, nil, rec)
		})
	}
}

// TestSealedHeadsPassphrase: a passphrase change replaces the pass slot, keeps the others without the 12 words, and a
// removed security key is gone.
func TestSealedHeadsPassphrase(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "label_plain") // pass, fido2, recovery
	k, dk, kNew := sealedHex(t, vec.K), sealedHex(t, vec.DK), sealedHex(t, f.Constants["k_recovered"])
	v, err := parseSealedVault(vec.Blob)
	if err != nil {
		t.Fatal(err)
	}
	h, err := v.openHeader(dk)
	if err != nil {
		t.Fatal(err)
	}
	all := v.slotsAll(k, h.RecSeed)
	fido2, recovery := all[1], all[2]
	pass := sealedSlotIn{keyslot: keyslot{Kind: "pass", Wrapped: wrap(kNew, dk)}}
	for name, slots := range map[string][]sealedSlotIn{"kept": {pass, fido2, recovery}, "removed": {pass, recovery}} {
		b, err := sealVault(h, slots, kNew, dk, nil)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		v, err := parseSealedVault(b)
		if err != nil {
			t.Fatal(err)
		}
		if got := v.slotsAll(kNew, h.RecSeed); !reflect.DeepEqual(sealedUnread(got), sealedUnread(slots)) {
			t.Errorf("%s: got %+v, want %+v", name, got, slots)
		}
		if open, closed := v.slotsK(k); len(open) != 0 || closed != len(slots)-1 {
			t.Errorf("%s: the old K opens %d slots, %d closed", name, len(open), closed)
		}
		if _, _, ok := v.openKBox(k); ok {
			t.Errorf("%s: the old K opens k_box", name)
		}
	}
}

func TestSealedHeadsEnvelopes(t *testing.T) {
	f := sealedLoad(t)
	for _, e := range f.Envelopes {
		t.Run(e.Name, func(t *testing.T) {
			dk := sealedHex(t, e.DKScope)
			if !isHeadEnvelope(e.Blob) || len(e.Blob) != 190 || vaultFormOf(e.Blob) != vaultFormNone {
				t.Fatal("not an envelope of 190 bytes")
			}
			if _, m, err := openHeadEnvelope(e.ScopeName, e.Blob, dk); err != nil || m != e.Manifest {
				t.Fatalf("got %q, %v; want %s", m, err, e.Manifest)
			}
			got, err := sealHeadEnvelope(dk, e.ScopeName, e.Manifest, sealedNonces(t, e.Nonce))
			if err != nil || !bytes.Equal(got, e.Blob) {
				t.Fatalf("sealing gives other bytes (%v)", err)
			}
			if h := sha256.Sum256(got); hex.EncodeToString(h[:]) != e.HeadValue {
				t.Error("the head value is not the blob's hash")
			}
			a, errA := sealHeadEnvelope(dk, e.ScopeName, e.Manifest, nil)
			b, errB := sealHeadEnvelope(dk, e.ScopeName, e.Manifest, nil)
			if errA != nil || errB != nil || bytes.Equal(a, b) {
				t.Errorf("two seals gave the same bytes (%v, %v)", errA, errB)
			}
			if _, m, err := openHeadEnvelope(e.ScopeName, a, dk); err != nil || m != e.Manifest {
				t.Errorf("a random-nonce envelope reads %q, %v", m, err)
			}
			if _, _, err := openHeadEnvelope(e.ScopeName, e.Blob, make([]byte, 32)); !errors.Is(err, errHeadEnvelopeOpen) {
				t.Errorf("another key: %v", err)
			}
			if _, _, err := openHeadEnvelope("goldenprofile", e.Blob, dk); !errors.Is(err, errHeadEnvelopeScope) {
				t.Errorf("at a bare head: %v", err)
			}
		})
	}

	e := f.Envelopes[0]
	dk := sealedHex(t, e.DKScope)
	for name, call := range map[string]func() ([]byte, error){
		"a_bare_name":             func() ([]byte, error) { return sealHeadEnvelope(dk, "goldenprofile", e.Manifest, nil) },
		"an upper-case manifest":  func() ([]byte, error) { return sealHeadEnvelope(dk, e.ScopeName, strings.ToUpper(e.Manifest), nil) },
		"an empty manifest":       func() ([]byte, error) { return sealHeadEnvelope(dk, e.ScopeName, "", nil) },
		"a key of the wrong size": func() ([]byte, error) { return sealHeadEnvelope(nil, e.ScopeName, e.Manifest, nil) },
		"a nonce of the wrong size": func() ([]byte, error) {
			return sealHeadEnvelope(dk, e.ScopeName, e.Manifest, func() []byte { return nil })
		},
	} {
		t.Run(name, func(t *testing.T) {
			if b, err := call(); !errors.Is(err, errHeadEnvelopeWrite) || b != nil {
				t.Errorf("written: %d bytes, %v", len(b), err)
			}
		})
	}
}

// TestSealedHeadsTwoSeals: two saves of the same values share no box, or a store could tell what did not change.
func TestSealedHeadsTwoSeals(t *testing.T) {
	f := sealedLoad(t)
	for _, name := range []string{"untied", "fido2", "long_history"} {
		vec := f.vault(t, name)
		k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
		_, slots := sealedPlainSlots(t, vec)
		boxes, nonces := map[string]bool{}, map[string]bool{}
		for range 2 {
			b, err := sealVault(sealedPlainHeader(t, vec), slots, k, dk, nil)
			if err != nil {
				t.Fatal(err)
			}
			if at, _ := sealedStage(t, f, b, nil, sealedHex(t, vec.RecKEK)); at != "read" {
				t.Fatalf("%s: a random-nonce vault stops at %s", name, at)
			}
			v, err := parseSealedVault(b)
			if err != nil {
				t.Fatal(err)
			}
			all := []string{v.kBox, v.header}
			for _, s := range v.slots {
				all = append(all, s.Box)
			}
			for _, x := range all {
				raw, err := base64.StdEncoding.DecodeString(x)
				if err != nil || boxes[x] || nonces[string(raw[:12])] {
					t.Fatalf("%s: a box or its nonce stands twice in two seals (%v)", name, err)
				}
				boxes[x], nonces[string(raw[:12])] = true, true
			}
		}
		if len(boxes) != 2*(len(slots)+2) {
			t.Fatalf("%s: %d boxes", name, len(boxes))
		}
	}
}

func TestSealedHeadsRecSeed(t *testing.T) {
	f := sealedLoad(t)
	c := f.Constants
	if got := hex.EncodeToString(recSeed(c["name"], sealedHex(t, c["entropy"]))); got != f.vault(t, "untied").RecSeed {
		t.Errorf("recSeed: %s", got)
	}
	for _, n := range []int{0, 15, 17} {
		if got := recSeed(c["name"], make([]byte, n)); got == nil || len(got) != 0 {
			t.Errorf("recSeed of %d bytes: %x", n, got)
		}
	}
	if got := hex.EncodeToString(deriveKey(c["name"], c["pass"])); got != c["k"] {
		t.Errorf("K: %s", got)
	}
}

// TestSealedHeadsClearKind: only the recovery slot may stand in the clear.
func TestSealedHeadsClearKind(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "fielded")
	v, err := parseSealedVault(vec.Blob)
	if err != nil {
		t.Fatal(err)
	}
	inner := sealedPad([]byte(sealedCompact(t, []byte(`{"kind":"pass","wrapped":"AAAA"}`))), 512)
	v.slots = append(v.slots, sealedSlotBox{By: "clear", Box: base64.StdEncoding.EncodeToString(inner)})
	if open, ignored := v.slotsClear(); len(open) != 1 || open[0].Kind != "recovery" || ignored != 1 {
		t.Errorf("clear entries: read %+v, ignored %d; want the recovery slot and 1", open, ignored)
	}
}

// TestSealedHeadsClearBytes: a clear recovery slot keeps the bytes it was read in, also those of another writer, until it
// changes or the vault gets a rec_seed.
func TestSealedHeadsClearBytes(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "fielded")
	k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
	v, err := parseSealedVault(vec.Blob)
	if err != nil {
		t.Fatal(err)
	}
	h, err := v.openHeader(dk)
	if err != nil {
		t.Fatal(err)
	}
	slots := v.slotsAll(k, nil)
	text := sealedPad([]byte(`{ "wrapped":"`+slots[1].Wrapped+`", "kind":"r\u0065covery"}`), 512)
	v.slots[1].Box = base64.StdEncoding.EncodeToString(text)
	slots = v.slotsAll(k, nil)
	last := func(h *sealedHeader, slots []sealedSlotIn) sealedSlotBox {
		t.Helper()
		b, err := sealVault(h, slots, k, dk, nil)
		if err != nil {
			t.Fatal(err)
		}
		v, err := parseSealedVault(b)
		if err != nil {
			t.Fatal(err)
		}
		return v.slots[len(v.slots)-1]
	}
	if got := last(h, slots); got != v.slots[1] {
		t.Errorf("the clear slot has other bytes: %+v", got)
	}
	changed := append([]sealedSlotIn{}, slots...)
	changed[1].Wrapped = wrap(k, dk)
	if got, ok := last(h, changed).open(nil); !ok || got.Wrapped != changed[1].Wrapped {
		t.Errorf("a changed clear slot was written with its old value: %+v", got)
	}
	h.RecSeed = sealedHex(t, f.vault(t, "untied").RecSeed)
	if got := last(h, slots); got.By != "r" {
		t.Errorf("with a rec_seed the slot is written %q, want r", got.By)
	}
}

// TestSealedHeadsKBox: a k_box that opens to something else, or that is not in the canonical spelling, is no answer.
func TestSealedHeadsKBox(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "untied")
	k := sealedHex(t, vec.K)
	v, err := parseSealedVault(vec.Blob)
	if err != nil {
		t.Fatal(err)
	}
	box := func(p string) string {
		return wrap(sealedMAC(k, sealedKBoxLabel), sealedPad([]byte(p), sealedKBoxLen))
	}
	good := box(`{"tel_pub":"x","hardened":true}`)
	for name, c := range map[string]struct {
		box string
		ok  bool
	}{
		"good":           {good, true},
		"a_list":         {box(`[]`), false},
		"null":           {box(`null`), false},
		"a_wrong_type":   {box(`{"tel_pub":"x","hardened":"true"}`), false},
		"a_repeated_key": {box(`{"tel_pub":"x","tel_pub":"x","hardened":true}`), false},
		"a_line_break":   {good[:76] + "\n" + good[76:], false},
	} {
		t.Run(name, func(t *testing.T) {
			v.kBox = c.box
			telPub, hardened, ok := v.openKBox(k)
			if ok != c.ok || hardened != c.ok || (telPub == "x") != c.ok {
				t.Errorf("got %q %v %v, want ok %v", telPub, hardened, ok, c.ok)
			}
		})
	}
}

// TestSealedHeadsCarry: a parse and a re-seal keep the keys a later version put at the top level of the header and of a
// slot. A name counts by its letter case, at every depth.
func TestSealedHeadsCarry(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "unknown_keys")
	k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
	_, slots := sealedPlainSlots(t, vec)
	slots[0].extra = []sealedField{{"x_slot", json.RawMessage(`{"b": 2, "a":[1.50,"<&>"]}`)}, {"Kind", json.RawMessage(`"x"`)}}
	h := sealedPlainHeader(t, vec)
	h.extra = append(h.extra, sealedField{"Manifest", json.RawMessage(`"another key: case counts"`)})
	want := *h
	for round := range 2 {
		b, err := sealVault(h, slots, k, dk, nil)
		if err != nil {
			t.Fatal(err)
		}
		v, err := parseSealedVault(b)
		if err != nil {
			t.Fatal(err)
		}
		if h, err = v.openHeader(dk); err != nil {
			t.Fatal(err)
		}
		if !reflect.DeepEqual(*h, want) {
			t.Fatalf("round %d, header:\n got %+v\nwant %+v", round, *h, want)
		}
		got := v.slotsAll(k, h.RecSeed)
		if !reflect.DeepEqual(sealedUnread(got), sealedUnread(slots)) {
			t.Fatalf("round %d, slots:\n got %+v\nwant %+v", round, got, slots)
		}
		slots = got
	}
	var deep sealedHeader
	if _, ok := sealedRead([]byte(`{"history":[{"version":6,"Version":9,"MANIFEST":"x"}]}`), &deep); !ok ||
		!reflect.DeepEqual(deep.History, []headSnap{{Version: 6}}) {
		t.Errorf("history: %+v, %v", deep.History, ok)
	}
}

// TestSealedHeadsPutRight: a recovery slot that is not last, one under K, and a clear one beside a rec_seed are read, and
// the next save puts them right.
func TestSealedHeadsPutRight(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "untied")
	k, dk, seed := sealedHex(t, vec.K), sealedHex(t, vec.DK), sealedHex(t, vec.RecSeed)
	good, err := parseSealedVault(vec.Blob)
	if err != nil {
		t.Fatal(err)
	}
	pass, rec := good.slots[0], good.slots[1]
	inner, ok := unwrap(sealedMAC(seed, sealedSlotLabel), rec.Box)
	if !ok {
		t.Fatal("the recovery slot does not open")
	}
	for name, slots := range map[string][]sealedSlotBox{
		"first":   {rec, pass},
		"under_k": {pass, {"k", wrap(sealedMAC(k, sealedSlotLabel), inner)}},
		"clear":   {pass, {"clear", base64.StdEncoding.EncodeToString(inner)}},
	} {
		t.Run(name, func(t *testing.T) {
			was, err1 := json.Marshal(good.slots)
			now, err2 := json.Marshal(slots)
			if err1 != nil || err2 != nil {
				t.Fatal(err1, err2)
			}
			head := strings.Replace(string(vec.Blob[:len(vec.Blob)-46]), string(was), string(now), 1)
			blob := []byte(head + sealedSig(dk, []byte(head+`"}`)) + `"}`)
			if bytes.Equal(blob, vec.Blob) {
				t.Fatal("nothing was changed")
			}
			sealedReadsAs(t, f, vec, blob, k, nil)
			v, err := parseSealedVault(blob)
			if err != nil {
				t.Fatal(err)
			}
			b, err := sealVault(sealedPlainHeader(t, vec), v.slotsAll(k, seed), k, dk, sealedNonces(t, vec.Nonces...))
			if err != nil || !bytes.Equal(b, vec.Blob) {
				t.Errorf("a save does not give the vector's bytes (%v)", err)
			}
		})
	}
}

func TestSealedHeadsWriterRefuses(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "untied")
	k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
	v, err := parseSealedVault(vec.Blob)
	if err != nil {
		t.Fatal(err)
	}
	one := bytes.Repeat([]byte{7}, 12)
	cases := map[string]func(h *sealedHeader, s *[]sealedSlotIn, k, dk *[]byte, n *func() []byte){
		"unopened_slot": func(_ *sealedHeader, s *[]sealedSlotIn, k, _ *[]byte, _ *func() []byte) { *s = v.slotsAll(*k, nil) },
		"unknown_by":    func(_ *sealedHeader, s *[]sealedSlotIn, k, _ *[]byte, _ *func() []byte) { *s = sealedUnknownBy(v, *k) },
		"no_slots":      func(_ *sealedHeader, s *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) { *s = nil },
		"short_seed": func(h *sealedHeader, s *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.RecSeed, *s = h.RecSeed[:31], (*s)[:1] // without a recovery slot, or the seal of that one would refuse it
		},
		"short_k": func(_ *sealedHeader, _ *[]sealedSlotIn, k, _ *[]byte, _ *func() []byte) { *k = (*k)[:16] },
		"no_dk":   func(_ *sealedHeader, _ *[]sealedSlotIn, _, dk *[]byte, _ *func() []byte) { *dk = nil },
		"repeated_nonce": func(_ *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, n *func() []byte) {
			*n = func() []byte { return one }
		},
		"short_nonce": func(_ *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, n *func() []byte) {
			*n = func() []byte { return one[:8] }
		},
		"long_tel_pub": func(h *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.TelPub = strings.Repeat("A", 256)
		},
		"known_as_extra": func(h *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.extra = []sealedField{{"pin", []byte(`"x"`)}}
		},
		"seed_lost": func(h *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) { h.RecSeed = nil },
		"under_k_and_no_seed": func(h *sealedHeader, s *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.RecSeed, (*s)[1].from.By = nil, "k"
		},
		"second_recovery_slot": func(_ *sealedHeader, s *[]sealedSlotIn, k, dk *[]byte, _ *func() []byte) {
			*s = append(*s, sealedSlotIn{keyslot: keyslot{Kind: "recovery", Wrapped: wrap(*k, *dk)}})
		},
		"no_kind":    func(_ *sealedHeader, s *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) { (*s)[0].Kind = "" },
		"no_wrapped": func(_ *sealedHeader, s *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) { (*s)[0].Wrapped = "" },
		"extra_65_levels": func(h *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.extra = []sealedField{{"x", []byte(strings.Repeat("[", 64) + strings.Repeat("]", 64))}}
		},
		"extra_not_utf8": func(_ *sealedHeader, s *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			(*s)[0].extra = []sealedField{{"x", []byte("\"\xff\"")}}
		},
		"empty_seed": func(h *sealedHeader, s *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.RecSeed, *s = []byte{}, (*s)[:1]
		},
		"extra_not_json": func(h *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.extra = []sealedField{{"x", []byte(`1,"y":2`)}}
		},
		"extra_with_a_key_twice": func(h *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.extra = []sealedField{{"x", []byte(`{"a":1,"a":1}`)}}
		},
		"extra_twice": func(h *sealedHeader, _ *[]sealedSlotIn, _, _ *[]byte, _ *func() []byte) {
			h.extra = []sealedField{{"x", []byte(`1`)}, {"x", []byte(`2`)}}
		},
	}
	for name, change := range cases {
		t.Run(name, func(t *testing.T) {
			h, err := v.openHeader(dk)
			if err != nil {
				t.Fatal(err)
			}
			slots, kk, dd := v.slotsAll(k, h.RecSeed), k, dk
			var nonce func() []byte
			if _, err := sealVault(h, slots, kk, dd, nonce); err != nil {
				t.Fatalf("the unchanged values: %v", err)
			}
			change(h, &slots, &kk, &dd, &nonce)
			if b, err := sealVault(h, slots, kk, dd, nonce); !errors.Is(err, errSealedWrite) || b != nil {
				t.Errorf("written: %d bytes, %v", len(b), err)
			}
		})
	}
}

// sealedUnknownBy is slotsAll of v with one more entry, of a "by" this version does not know.
func sealedUnknownBy(v *sealedVault, k []byte) []sealedSlotIn {
	later := *v
	later.slots = append([]sealedSlotBox{{By: "later", Box: v.slots[0].Box}}, v.slots[:1]...)
	return later.slotsAll(k, nil)
}

// TestSealedHeadsShape: what the vectors do not hold. Every blob here has the right sig, except where the case is the
// sig itself.
func TestSealedHeadsShape(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "untied")
	k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
	base := string(vec.Blob[:len(vec.Blob)-46])
	resign := func(head string) []byte { return []byte(head + sealedSig(dk, []byte(head+`"}`)) + `"}`) }
	if !bytes.Equal(resign(base), vec.Blob) {
		t.Fatal("resign does not give the vector back")
	}
	beside := func(text string) []byte { return resign(strings.TrimSuffix(base, `,"sig":"`) + text + `,"sig":"`) }
	for name, c := range map[string]struct {
		blob []byte
		want string
	}{
		"port_root outside":     {beside(`,"port_root":null`), "shape"},
		"rec_seed outside":      {beside(`,"rec_seed":""`), "shape"},
		"an unknown key":        {beside(`,"x_y":{"slots":[1]}`), "read"},
		"a big number":          {beside(`,"x_n":1e999`), "read"},
		"a key twice, deep":     {beside(`,"x_y":[{"a":{"b":1,"b":1}}]`), "shape"},
		"Slots beside":          {beside(`,"Slots":[]`), "shape"},
		"slots with a long s":   {beside(",\"\u017flots\":[]"), "shape"},
		"Manifest beside":       {beside(`,"Manifest":""`), "shape"},
		"an unknown by":         {resign(strings.Replace(base, `"by":"r"`, `"by":"later"`, 1)), "read"},
		"by is null":            {resign(strings.Replace(base, `"by":"r"`, `"by":null`, 1)), "shape"},
		"a slot is a number":    {resign(strings.Replace(base, `"slots_v3":[`, `"slots_v3":[1,`, 1)), "shape"},
		"k_box is null":         {resign(base[:strings.Index(base, `,"k_box":"`)] + `,"k_box":null` + base[strings.Index(base, `,"header":"`):]), "shape"},
		"inside sig":            {[]byte(base + `","x":"` + strings.Repeat("a", 37) + `"}`), "shape"},
		"white space, signed":   {resign(strings.Replace(base, `,"k_box"`, `, "k_box"`, 1)), "read"},
		"white space, unsigned": {[]byte(strings.Replace(string(vec.Blob), `,"k_box"`, `, "k_box"`, 1)), "sig"},
		"old slots, slots_v3":   {[]byte(`DSPRVLT1{"v":1,"slots":[{"kind":"pass","wrapped":"AAAA"}],"slots_v3":[]}`), "shape"},
		"v 3":                   {resign(strings.Replace(base, `{"v":2`, `{"v":3`, 1)), "shape"},
		"v as text":             {resign(strings.Replace(base, `{"v":2`, `{"v":"2"`, 1)), "shape"},
		"no v":                  {resign(strings.Replace(base, `{"v":2,`, `{`, 1)), "shape"},
		"an empty header":       {resign(base[:strings.Index(base, `,"header":"`)] + `,"header":"","sig":"`), "shape"},
		"cut short":             {vec.Blob[:len(vec.Blob)/2], "shape"},
		"the magic alone":       {[]byte("DSPRVLT1"), "shape"},
		"nothing":               {nil, "shape"},
	} {
		t.Run(strings.ReplaceAll(name, " ", "_"), func(t *testing.T) {
			if got, _ := sealedStage(t, f, c.blob, k, nil); got != c.want {
				t.Errorf("stopped at %s, want %s", got, c.want)
			}
			if form := vaultFormOf(c.blob); c.want == "shape" && c.blob != nil && form != vaultFormDamaged {
				t.Errorf("form %d, want damaged", form)
			}
		})
	}
}

// TestSealedHeadsHeaderDamage: beyond the vectors, a header box that opens to something else than a header, after a good sig.
func TestSealedHeadsHeaderDamage(t *testing.T) {
	f := sealedLoad(t)
	vec := f.vault(t, "untied")
	k, dk := sealedHex(t, vec.K), sealedHex(t, vec.DK)
	whole := string(vec.Blob)
	at := strings.Index(whole, `,"header":"`)
	for name, plain := range map[string]string{
		"nothing": "", "a_wrong_type": `{"port_root":[]}`, "a_null_value": `{"port_root":null}`, "a_null_entry": `{"history":[null]}`,
		"a_float": `{"version":1.5}`, "a_rec_seed_in_another_spelling": `{"rec_seed":"` + strings.Repeat("A", 42) + `B="}`,
	} {
		head := whole[:at] + `,"header":"` + wrap(sealedMAC(dk, sealedHeaderLabel), []byte(plain)) + `","sig":"`
		blob := []byte(head + sealedSig(dk, []byte(head+`"}`)) + `"}`)
		t.Run(name, func(t *testing.T) {
			if got, _ := sealedStage(t, f, blob, k, nil); got != "header" {
				t.Errorf("stopped at %s, want header", got)
			}
		})
	}
}

// TestSealedHeadsOldParser: a build from before this format finds no slots in a sealed blob, so it reads no part of it;
// and this build takes what today's writer makes for a vault of today's form, whatever a label in it says.
func TestSealedHeadsOldParser(t *testing.T) {
	f := sealedLoad(t)
	for _, vec := range f.Vaults {
		if _, ok := parseVault(vec.Blob); ok {
			t.Errorf("%s: today's parseVault read a sealed vault", vec.Name)
		}
	}
	for _, label := range []string{"slots_v3", `"slots_v3":`, "header"} {
		old := &vault{V: 1, Slots: []keyslot{{Kind: "fido2", Wrapped: "AAAA", Label: label}}, Manifest: strings.Repeat("a", 64)}
		signVault(old, make([]byte, 32))
		if got := vaultFormOf(serializeVault(old)); got != vaultFormOld {
			t.Errorf("a vault of today's form with the label %s: form %d", label, got)
		}
	}
}

// TestSealedHeadsFieldGuard: a field someone adds to vault must be given a place in the sealed form, or the first sealed
// save would lose it without a word.
func TestSealedHeadsFieldGuard(t *testing.T) {
	elsewhere := map[string]bool{"v": true, "sig": true, "slots": true} // the blob's own v and sig, and slots_v3
	sealed := map[string]reflect.StructField{}
	st := reflect.TypeOf(sealedHeader{})
	for i := range st.NumField() {
		sf := st.Field(i)
		name, opt, _ := strings.Cut(sf.Tag.Get("json"), ",")
		if !sf.IsExported() {
			continue
		}
		if name == "" || opt != "omitempty" {
			t.Errorf("sealedHeader.%s: every key has a name and is left out when empty", sf.Name)
		}
		sealed[name] = sf
	}
	vt := reflect.TypeOf(vault{})
	for i := range vt.NumField() {
		vf := vt.Field(i)
		name, _, _ := strings.Cut(vf.Tag.Get("json"), ",")
		if elsewhere[name] {
			continue
		}
		if sf, ok := sealed[name]; !ok {
			t.Errorf("vault.%s (%q) has no place in the sealed form: add it to sealedHeader and to section 12", vf.Name, name)
		} else if sf.Type != vf.Type {
			t.Errorf("%q is %v in vault and %v in sealedHeader", name, vf.Type, sf.Type)
		}
	}
}
