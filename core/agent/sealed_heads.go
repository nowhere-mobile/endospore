package main

// NWP-20261224-47: the byte format of the sealed vault and of the raw-head envelope, a pure codec.
//
// The contract is docs/rotating-head-names-design.md section 12; the vectors are testdata/sealed-heads-v1.json, which
// nowhere-cloud holds byte for byte. PRODUCTION ONLY READS THROUGH THIS FILE, AND NO WRITER CALLS IT: it reads and
// writes bytes and has no store access, no log line and no switch.
//
// The order a reader keeps: vaultFormOf first, because today's parser accepts a `slots` list that stands beside the
// sealed one, and a blob it refuses must not pass for a raw head; then parseSealedVault (no key is used), a DK from a
// slot or from the bare vault's scope index, and openHeader, which checks the signature itself. Every read error below
// means damage or a wrong key; the two write errors mean that nothing was made. A slot that does not open is not an
// error here: with K alone it cannot be told from a wrong passphrase, so the openers count it and the caller decides.

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"reflect"
	"strings"
	"unicode/utf8"
)

const (
	sealedOldV         = 1 // v of a vault of today's form
	sealedVaultV       = 2
	sealedKeyLen       = 32 // K, DK, dk_scope and rec_seed
	sealedMaxLevels    = 64 // the outermost object or list is level 1
	sealedSigLen       = 44 // base64 of 32 bytes
	sealedSlotBlock    = 512
	sealedKBoxLen      = 256
	sealedHeaderBlock  = 4096
	sealedByK          = "k"
	sealedByR          = "r"
	sealedByClear      = "clear"
	sealedSlotLabel    = "nowhere-slot-outer-v1"
	sealedKBoxLabel    = "nowhere-vault-kbox-v1"
	sealedHeaderLabel  = "nowhere-vault-header-v1"
	sealedRecSeedLabel = "nowhere-recovery-seed-v1"
	headEnvLabel       = "nowhere-head-envelope-v1"
	headEnvScopeLabel  = "nowhere-head-envelope-scope-v1"
)

var headEnvelopeMagic = []byte("DSPRHED1")

// One error per step, so a caller and a test can tell which check stopped the read.
var (
	errSealedShape       = errors.New("sealed vault: not the sealed form")
	errSealedSig         = errors.New("sealed vault: the signature is wrong")
	errSealedHeader      = errors.New("sealed vault: the header does not open")
	errSealedWrite       = errors.New("sealed vault: refused to write")
	errHeadEnvelopeOpen  = errors.New("head envelope: does not open")
	errHeadEnvelopeScope = errors.New("head envelope: names another scope")
	errHeadEnvelopeValue = errors.New("head envelope: the manifest is not 64 lower-case hex characters")
	errHeadEnvelopeWrite = errors.New("head envelope: refused to write")
)

// sealedField is one key of a JSON object with its value as received.
type sealedField struct {
	key string
	raw json.RawMessage
}

// sealedRetire is one entry of rec_retire: a retired recovery seed (base64) or a retired ref (hex).
type sealedRetire struct {
	Kind string `json:"kind"`
	V    string `json:"v"`
}

// sealedHeader is the plaintext of the header box. The keys carry the names, types and meaning they have in vault;
// unlike there, every one is left out when empty. A new vault field needs a place here or its value would stay behind
// at the first sealed save (TestSealedHeadsFieldGuard).
type sealedHeader struct {
	Manifest    string         `json:"manifest,omitempty"`
	RecoveryRef string         `json:"recovery_ref,omitempty"`
	Version     uint64         `json:"version,omitempty"`
	LastSeal    int64          `json:"last_seal,omitempty"`
	History     []headSnap     `json:"history,omitempty"`
	HeadKind    string         `json:"head_kind,omitempty"`
	Hardened    bool           `json:"hardened,omitempty"`
	ReleaseGen  uint64         `json:"release_gen,omitempty"`
	Pin         string         `json:"pin,omitempty"`
	TelPub      string         `json:"tel_pub,omitempty"`
	TelPriv     string         `json:"tel_priv,omitempty"`
	Scopes      string         `json:"scopes,omitempty"`
	Relay       string         `json:"relay,omitempty"`
	PortRoot    *portRoot      `json:"port_root,omitempty"`
	RecSeed     []byte         `json:"rec_seed,omitempty"` // recSeed's 32 bytes; empty on a vault that has none
	RecRetire   []sealedRetire `json:"rec_retire,omitempty"`
	V2Closed    bool           `json:"v2_closed,omitempty"`

	extra []sealedField // top-level keys this version does not know, written back unchanged
}

// sealedSlotIn is one keyslot as its box holds it. The zero value stands for a slot that did not open (slotsAll), and
// sealVault refuses it.
type sealedSlotIn struct {
	keyslot
	extra []sealedField // top-level keys this version does not know, written back unchanged
	from  sealedSlotBox // the entry it was read from, empty for a new slot: a recovery slot must not lose its seal
}

type sealedSlotBox struct {
	By  string `json:"by"`
	Box string `json:"box"`
}

type sealedKBox struct {
	TelPub   string `json:"tel_pub"`
	Hardened bool   `json:"hardened"`
}

// sealedVault is a blob whose shape is right and of which nothing has been opened. It does not hold the unknown keys
// that stand beside the boxes: the sig covers them, and no writer carries them.
type sealedVault struct {
	signed []byte // the blob as received, without the sig value
	sig    string
	slots  []sealedSlotBox
	kBox   string
	header string
}

// vaultForm is what a head blob is. Old and sealed are told apart by the keys at the top level alone.
type vaultForm int

const (
	// No vault magic: an envelope, nothing, or the oldest raw head. A bare head is that raw head only when it opens under
	// K: one that does not is damage too, because a store could cut a vault inside its magic.
	vaultFormNone    vaultForm = iota
	vaultFormOld               // a vault of today's form, for parseVault; one that parseVault refuses is damage too
	vaultFormSealed            // a sealed vault, for parseSealedVault
	vaultFormDamaged           // the vault magic and neither form: never a raw head, never an absent profile
)

var (
	sealedHeaderKeys = sealedTags(reflect.TypeFor[sealedHeader]())
	sealedSlotKeys   = sealedTags(reflect.TypeFor[keyslot]())
	sealedOldKeys    = sealedTags(reflect.TypeFor[vault]())
)

// sealedTags gives the field number of every json name of the struct t.
func sealedTags(t reflect.Type) map[string]int {
	m := map[string]int{}
	for i := range t.NumField() {
		if name, _, _ := strings.Cut(t.Field(i).Tag.Get("json"), ","); name != "" {
			m[name] = i
		}
	}
	return m
}

// sealedFold gives the one of keys that encoding/json would take name for: it ignores letter case, by strings.EqualFold.
func sealedFold(name string, keys map[string]int) (string, bool) {
	for k := range keys {
		if strings.EqualFold(name, k) {
			return k, true
		}
	}
	return "", false
}

// sealedClearKey says that name, in any letter case, is `slots` or a key of the header: outside the header it would be a
// linking value in the clear, or one that a reader who ignores case takes for the real one.
func sealedClearKey(name string) bool {
	_, ok := sealedFold(name, sealedHeaderKeys)
	return ok || strings.EqualFold(name, "slots")
}

// sealedKey makes the key of one box from K, a DK, a dk_scope or a recovery seed. One of another length gives no key, and
// nothing opens: anybody can seal under an empty one, and HMAC takes a key and the same key with a zero byte for one key.
func sealedKey(secret []byte, label string) []byte {
	if len(secret) != sealedKeyLen {
		return nil
	}
	return sealedMAC(secret, label)
}

func sealedMAC(key []byte, msg string) []byte {
	h := hmac.New(sha256.New, key)
	h.Write([]byte(msg))
	return h.Sum(nil)
}

// sealedSig is today's rule over the blob with the sig value empty.
func sealedSig(dk, signed []byte) string {
	return base64.StdEncoding.EncodeToString(sealedMAC(headSigKey(dk), string(signed)))
}

// recSeed is the seed the recovery slot's outer seal is made from. A vault keeps it in its header, so that a save can
// write the recovery slot again without the recovery code. For anything but the 16 bytes of 12 words it is empty and not
// nil: such a seed opens nothing and sealVault refuses it, while kekRecovery would make a key from no words at all, which
// anybody who knows the name can compute.
func recSeed(name string, entropy []byte) []byte {
	if len(entropy) != 16 {
		return []byte{}
	}
	return sealedMAC(kekRecovery(name, entropy), sealedRecSeedLabel)
}

// sealedStrictJSON says that b is one JSON value in UTF-8, at most sealedMaxLevels deep, in which no object at any depth
// has a key twice. encoding/json would replace a wrong byte, and would keep the last of the two keys.
func sealedStrictJSON(b []byte) bool {
	if !utf8.Valid(b) || !json.Valid(b) {
		return false
	}
	type level struct {
		seen map[string]bool // nil in a list
		key  bool            // the next token is a key, or the end of the object
	}
	var open []level
	d := json.NewDecoder(bytes.NewReader(b))
	d.UseNumber()
	for {
		t, err := d.Token()
		if err != nil {
			return err == io.EOF
		}
		if n := len(open) - 1; n >= 0 && open[n].key && t != json.Delim('}') {
			key, _ := t.(string)
			if open[n].seen[key] {
				return false
			}
			open[n].seen[key], open[n].key = true, false
			continue
		}
		if (t == json.Delim('{') || t == json.Delim('[')) && len(open) == sealedMaxLevels {
			return false
		}
		switch t {
		case json.Delim('{'):
			open = append(open, level{map[string]bool{}, true})
			continue
		case json.Delim('['):
			open = append(open, level{})
			continue
		case json.Delim('}'), json.Delim(']'):
			open = open[:len(open)-1]
		}
		if n := len(open) - 1; n >= 0 {
			open[n].key = open[n].seen != nil
		}
	}
}

// sealedObject splits one JSON object into its keys, in order, the values as received.
func sealedObject(b []byte) ([]sealedField, bool) {
	d := json.NewDecoder(bytes.NewReader(b))
	if t, err := d.Token(); err != nil || t != json.Delim('{') {
		return nil, false
	}
	var out []sealedField
	for d.More() {
		t, err := d.Token()
		key, ok := t.(string)
		var raw json.RawMessage
		if err != nil || !ok || d.Decode(&raw) != nil {
			return nil, false
		}
		out = append(out, sealedField{key, raw})
	}
	return out, true
}

// sealedText decodes base64 and takes only the one canonical spelling, which encoding/base64 does not ask for: it skips
// line breaks and ignores the unused bits of the last character.
func sealedText(s string) ([]byte, bool) {
	b, err := base64.StdEncoding.DecodeString(s)
	return b, err == nil && base64.StdEncoding.EncodeToString(b) == s
}

// sealedDecode reads the JSON value raw into v by the exact names of its json tags, at every depth: encoding/json also
// takes a name in another letter case. A null is no value of any type here. extra is the keys of the object raw itself
// that v has no field for.
func sealedDecode(raw []byte, v reflect.Value) (extra []sealedField, ok bool) {
	switch {
	case bytes.Equal(raw, []byte("null")):
		return nil, false
	case v.Kind() == reflect.Pointer:
		v.Set(reflect.New(v.Type().Elem()))
		return sealedDecode(raw, v.Elem())
	case v.Kind() == reflect.Struct:
		fields, ok := sealedObject(raw)
		if !ok {
			return nil, false
		}
		at := sealedTags(v.Type())
		for _, f := range fields {
			i, known := at[f.key]
			if !known {
				extra = append(extra, f)
			} else if _, ok := sealedDecode(f.raw, v.Field(i)); !ok {
				return nil, false
			}
		}
		return extra, true
	case v.Type() == reflect.TypeFor[[]byte]():
		var s string
		if json.Unmarshal(raw, &s) != nil {
			return nil, false
		}
		b, ok := sealedText(s)
		v.SetBytes(b)
		return nil, ok
	case v.Kind() == reflect.Slice:
		var list []json.RawMessage
		if json.Unmarshal(raw, &list) != nil {
			return nil, false
		}
		v.Set(reflect.MakeSlice(v.Type(), len(list), len(list)))
		for i, e := range list {
			if _, ok := sealedDecode(e, v.Index(i)); !ok {
				return nil, false
			}
		}
		return nil, true
	}
	return nil, json.Unmarshal(raw, v.Addr().Interface()) == nil
}

// sealedRead is sealedDecode for the plaintext of a box: one JSON object, into the struct at into.
func sealedRead(p []byte, into any) (extra []sealedField, ok bool) {
	if !sealedStrictJSON(p) {
		return nil, false
	}
	return sealedDecode(bytes.TrimSpace(p), reflect.ValueOf(into).Elem())
}

// sealedAppend adds fields at the end of the JSON object obj, their values unchanged. A name in taken, or an object that
// a reader would then not accept (a repeated name, too many levels), is refused.
func sealedAppend(obj []byte, taken map[string]int, fields []sealedField) ([]byte, error) {
	refused := fmt.Errorf("%w: a carried key cannot be written", errSealedWrite)
	out := append([]byte{}, obj[:len(obj)-1]...)
	for _, f := range fields {
		if _, known := taken[f.key]; known || !json.Valid(f.raw) {
			return nil, refused
		}
		key, err := json.Marshal(f.key)
		if err != nil {
			return nil, err
		}
		if len(out) > 1 {
			out = append(out, ',')
		}
		out = append(append(append(out, key...), ':'), f.raw...)
	}
	if out = append(out, '}'); !sealedStrictJSON(out) {
		return nil, refused
	}
	return out, nil
}

// readVaultForm is the one answer to what a head blob is; every reader goes through it before it parses anything else.
// The sealedVault is there for the sealed form only. It keeps the received bytes for verify: a serialised copy would
// lose a key that a later version adds, and the signature with it.
func readVaultForm(blob []byte) (vaultForm, *sealedVault) {
	body, ok := bytes.CutPrefix(blob, vaultMagic)
	if !ok {
		return vaultFormNone, nil
	}
	if !sealedStrictJSON(body) {
		return vaultFormDamaged, nil
	}
	fields, ok := sealedObject(body)
	if !ok {
		return vaultFormDamaged, nil
	}
	at := map[string][]byte{}
	for _, f := range fields {
		at[f.key] = f.raw
	}
	ver := 0
	if raw, there := at["v"]; there {
		if _, ok := sealedDecode(raw, reflect.ValueOf(&ver).Elem()); !ok {
			return vaultFormDamaged, nil
		}
	}
	if ver == sealedOldV && at["slots_v3"] == nil && at["k_box"] == nil && at["header"] == nil {
		var slots []json.RawMessage
		if json.Unmarshal(at["slots"], &slots) != nil || len(slots) == 0 {
			return vaultFormDamaged, nil
		}
		spelled := map[string]bool{}
		for _, f := range fields { // parseVault would take the last of two spellings of one key, and null for an empty value
			k, ok := sealedFold(f.key, sealedOldKeys)
			if ok && (spelled[k] || k == f.key && string(f.raw) == "null") {
				return vaultFormDamaged, nil
			}
			spelled[k] = ok
		}
		return vaultFormOld, nil
	}
	if ver != sealedVaultV {
		return vaultFormDamaged, nil
	}

	const sigKey = `,"sig":"`
	end := len(blob) - sealedSigLen - len(`"}`) // where the sig value starts
	if end < len(vaultMagic)+len(sigKey) || string(blob[end-len(sigKey):end]) != sigKey || string(blob[end+sealedSigLen:]) != `"}` {
		return vaultFormDamaged, nil
	}
	v := &sealedVault{sig: string(blob[end : end+sealedSigLen])}
	v.signed = append(append(v.signed, blob[:end]...), blob[end+sealedSigLen:]...)
	if string(at["sig"]) != `"`+v.sig+`"` { // the 44 characters are not the whole value of sig
		return vaultFormDamaged, nil
	}
	for key, into := range map[string]any{"slots_v3": &v.slots, "k_box": &v.kBox, "header": &v.header} {
		if _, ok := sealedDecode(at[key], reflect.ValueOf(into).Elem()); !ok {
			return vaultFormDamaged, nil
		}
	}
	if len(v.slots) == 0 {
		return vaultFormDamaged, nil
	}
	if v.kBox == "" || v.header == "" {
		return vaultFormDamaged, nil
	}
	for _, f := range fields {
		if sealedClearKey(f.key) {
			return vaultFormDamaged, nil
		}
	}
	return vaultFormSealed, v
}

func vaultFormOf(blob []byte) vaultForm {
	form, _ := readVaultForm(blob)
	return form
}

// parseSealedVault gives the vault of the sealed form and uses no key.
func parseSealedVault(blob []byte) (*sealedVault, error) {
	if form, v := readVaultForm(blob); form == vaultFormSealed {
		return v, nil
	}
	return nil, errSealedShape
}

// sealedUnbox is unwrap for the canonical spelling only.
func sealedUnbox(key []byte, box string) ([]byte, bool) {
	if _, ok := sealedText(box); !ok {
		return nil, false
	}
	return unwrap(key, box)
}

// open gives the keyslot in one entry. key is the outer key, unused for a clear entry.
func (e sealedSlotBox) open(key []byte) (sealedSlotIn, bool) {
	var p []byte
	var ok bool
	if e.By == sealedByClear {
		p, ok = sealedText(e.Box)
	} else {
		p, ok = sealedUnbox(key, e.Box)
	}
	if !ok {
		return sealedSlotIn{}, false
	}
	s := sealedSlotIn{from: e}
	if s.extra, ok = sealedRead(p, &s.keyslot); !ok || s.Kind == "" || s.Wrapped == "" {
		return sealedSlotIn{}, false
	}
	if e.By == sealedByClear && s.Kind != "recovery" {
		return sealedSlotIn{}, false // only the recovery slot may stand in the clear
	}
	return s, true
}

func (v *sealedVault) slotsBy(by string, key []byte) (open []sealedSlotIn, closed int) {
	for _, e := range v.slots {
		if e.By != by {
			continue
		}
		if s, ok := e.open(key); ok {
			open = append(open, s)
		} else {
			closed++
		}
	}
	return open, closed
}

// slotsK opens the slots sealed under K (every kind but recovery) and counts those that do not open.
func (v *sealedVault) slotsK(k []byte) ([]sealedSlotIn, int) {
	return v.slotsBy(sealedByK, sealedKey(k, sealedSlotLabel))
}

// slotRecovery is slotsK for the slots sealed under the recovery seed.
func (v *sealedVault) slotRecovery(seed []byte) ([]sealedSlotIn, int) {
	return v.slotsBy(sealedByR, sealedKey(seed, sealedSlotLabel))
}

// slotsClear reads the recovery slots of a vault from before rec_seed. The count is the clear entries it ignored:
// another kind, or not a keyslot.
func (v *sealedVault) slotsClear() ([]sealedSlotIn, int) { return v.slotsBy(sealedByClear, nil) }

// slotsAll gives every slot in its order, for a writer. One that K and seed do not open (or whose "by" is unknown) is
// the zero value, which sealVault refuses: a save that left it out would take a way in from its owner. A credential
// change takes from this list the slots that it keeps. A recovery with the 12 words keeps none and needs only
// slotRecovery or slotsClear.
func (v *sealedVault) slotsAll(k, seed []byte) []sealedSlotIn {
	keys := map[string][]byte{
		sealedByK: sealedKey(k, sealedSlotLabel), sealedByR: sealedKey(seed, sealedSlotLabel), sealedByClear: nil}
	var all []sealedSlotIn
	for _, e := range v.slots {
		s := sealedSlotIn{}
		if key, ok := keys[e.By]; ok {
			s, _ = e.open(key)
		}
		all = append(all, s)
	}
	return all
}

// verify checks the signature over the received bytes. It compares the text, as verifyVault does: base64 has more than
// one spelling of the same 32 bytes, and only the writer's is accepted. A DK that is not 32 bytes verifies nothing:
// anybody can sign under an empty one, and a caller that missed a failed unwrap has one.
func (v *sealedVault) verify(dk []byte) bool {
	if len(dk) != sealedKeyLen {
		return false
	}
	return hmac.Equal([]byte(sealedSig(dk, v.signed)), []byte(v.sig))
}

// dkAmong gives the candidate that signed the vault. There can be more than one when the DK of a scope vault comes from
// the bare vault's scope index: while a tie is in flight the index has the new key, and the scope may still be under
// the one before it.
func (v *sealedVault) dkAmong(candidates ...[]byte) ([]byte, bool) {
	for _, dk := range candidates {
		if v.verify(dk) {
			return dk, true
		}
	}
	return nil, false
}

// openHeader checks the signature and then opens the header. After a good signature a header that does not open, or
// does not read, is damage: it is never an empty header.
func (v *sealedVault) openHeader(dk []byte) (*sealedHeader, error) {
	if !v.verify(dk) {
		return nil, errSealedSig
	}
	p, ok := sealedUnbox(sealedKey(dk, sealedHeaderLabel), v.header)
	if !ok {
		return nil, errSealedHeader
	}
	h := &sealedHeader{}
	if h.extra, ok = sealedRead(p, h); !ok {
		return nil, errSealedHeader
	}
	if h.RecSeed != nil && len(h.RecSeed) != sealedKeyLen {
		return nil, errSealedHeader
	}
	return h, nil
}

// openKBox is for the two readers that hold the name and the passphrase but no data key. Not ok is the answer an
// unknown profile gives. The values are hints: without the DK nobody can check sig, so a store can serve an older box of
// the same K. A reader that holds the DK takes both values from the header.
func (v *sealedVault) openKBox(k []byte) (telPub string, hardened bool, ok bool) {
	p, ok := sealedUnbox(sealedKey(k, sealedKBoxLabel), v.kBox)
	if !ok {
		return "", false, false
	}
	var b sealedKBox
	if _, ok = sealedRead(p, &b); !ok {
		return "", false, false
	}
	return b.TelPub, b.Hardened, true
}

// sealedPad adds spaces up to the next multiple of n; a length already on one gets none.
func sealedPad(p []byte, n int) []byte {
	return append(p, bytes.Repeat([]byte{' '}, (n-len(p)%n)%n)...)
}

// sealedBoxer makes the boxes of one write. nonce is for the vectors; nil draws random ones. A nonce used twice under
// one key gives both plaintexts away, and all the "k" slots share a key, so a repeated one is refused.
func sealedBoxer(nonce func() []byte) func(key, p []byte) ([]byte, error) {
	if nonce == nil {
		nonce = func() []byte { return randBytes(12) }
	}
	seen := map[string]bool{}
	return func(key, p []byte) ([]byte, error) {
		block, err := aes.NewCipher(key)
		if err != nil {
			return nil, err
		}
		gcm, err := cipher.NewGCM(block)
		if err != nil {
			return nil, err
		}
		n := append([]byte{}, nonce()...)
		if len(n) != gcm.NonceSize() || seen[string(n)] {
			return nil, errors.New("a nonce of the wrong size, or a repeated one")
		}
		seen[string(n)] = true
		return gcm.Seal(n, n, p, nil), nil
	}
}

// sealVault writes a sealed vault: every box anew, the slots in the order given and the recovery slot after them, so that
// the order tells nothing. It refuses a write without slots, with a slot its caller could not open, or with a value a
// reader would refuse. A vault has one recovery slot, and a second is refused. It goes under rec_seed, which must be the
// seed of that slot's own 12 words: the caller that makes a new recovery slot puts its seed in the header, and the caller
// that takes the slot from another vault takes rec_seed, recovery_ref and rec_retire with it. It stands in the clear only while the header has no rec_seed,
// and never after it was read sealed: a header that lost its rec_seed on the way must not open it to a store again.
func sealVault(h *sealedHeader, slots []sealedSlotIn, k, dk []byte, nonce func() []byte) ([]byte, error) {
	refuse := func(why string) ([]byte, error) { return nil, fmt.Errorf("%w: %s", errSealedWrite, why) }
	if h == nil || len(k) != sealedKeyLen || len(dk) != sealedKeyLen {
		return refuse("no header, or a key of the wrong size")
	}
	if h.RecSeed != nil && len(h.RecSeed) != sealedKeyLen {
		return refuse("a recovery seed of the wrong size")
	}
	if len(slots) == 0 {
		return refuse("no slots")
	}
	box := sealedBoxer(nonce)
	text := func(key, p []byte) (string, error) {
		b, err := box(key, p)
		return base64.StdEncoding.EncodeToString(b), err
	}

	var ordered, last []sealedSlotIn
	for _, s := range slots {
		if s.Kind == "recovery" {
			last = append(last, s)
		} else {
			ordered = append(ordered, s)
		}
	}
	if len(last) > 1 {
		return refuse("a second recovery slot")
	}
	var boxes []sealedSlotBox
	for _, s := range append(ordered, last...) {
		if s.Kind == "" || s.Wrapped == "" {
			return refuse("a slot that did not open")
		}
		j, err := json.Marshal(s.keyslot)
		if err != nil {
			return nil, err
		}
		if j, err = sealedAppend(j, sealedSlotKeys, s.extra); err != nil {
			return nil, err
		}
		inner := sealedPad(j, sealedSlotBlock)
		e := sealedSlotBox{By: sealedByK}
		switch {
		case s.Kind != "recovery":
			e.Box, err = text(sealedKey(k, sealedSlotLabel), inner)
		case h.RecSeed != nil:
			e.By = sealedByR
			e.Box, err = text(sealedKey(h.RecSeed, sealedSlotLabel), inner)
		case s.from.By != "" && s.from.By != sealedByClear:
			return refuse("a sealed recovery slot, and no rec_seed to seal it again")
		default:
			e.By, e.Box = sealedByClear, base64.StdEncoding.EncodeToString(inner)
			if kept, ok := s.from.open(nil); ok && reflect.DeepEqual(kept, s) {
				e = s.from // unchanged, so it keeps its bytes, whatever writer made them
			}
		}
		if err != nil {
			return refuse(err.Error())
		}
		boxes = append(boxes, e)
	}

	p, err := json.Marshal(sealedKBox{h.TelPub, h.Hardened})
	if err != nil {
		return nil, err
	}
	if len(p) > sealedKBoxLen {
		return refuse("the telephony key does not fit in k_box")
	}
	kBox, err := text(sealedKey(k, sealedKBoxLabel), sealedPad(p, sealedKBoxLen))
	if err != nil {
		return refuse(err.Error())
	}

	if p, err = json.Marshal(h); err != nil {
		return nil, err
	}
	if p, err = sealedAppend(p, sealedHeaderKeys, h.extra); err != nil {
		return nil, err
	}
	header, err := text(sealedKey(dk, sealedHeaderLabel), sealedPad(p, sealedHeaderBlock))
	if err != nil {
		return refuse(err.Error())
	}

	body, err := json.Marshal(struct {
		V      int             `json:"v"`
		Slots  []sealedSlotBox `json:"slots_v3"`
		KBox   string          `json:"k_box"`
		Header string          `json:"header"`
	}{sealedVaultV, boxes, kBox, header})
	if err != nil {
		return nil, err
	}
	head := string(vaultMagic) + string(body[:len(body)-1]) + `,"sig":"`
	return []byte(head + sealedSig(dk, []byte(head+`"}`)) + `"}`), nil
}

func isHeadEnvelope(blob []byte) bool { return bytes.HasPrefix(blob, headEnvelopeMagic) }

// headEnvelopeScope is the scope value of an envelope. A bare profile name (no "#" suffix) has none: a bare head is a
// vault or the oldest raw form, never an envelope. The "#" is not proof of a scope, because a profile may be called
// "a#b": the caller must know which head it reads, and must never ask for an envelope at a bare one. For a unit head the
// name is the scope name alone, without the unit.
func headEnvelopeScope(scopeName string) (string, bool) {
	if !strings.Contains(scopeName, "#") {
		return "", false
	}
	h := sha256.Sum256([]byte(headEnvScopeLabel + "\x00" + scopeName))
	return hex.EncodeToString(h[:]), true
}

func headEnvelopeText(manifest, scope string) string {
	return `{"manifest":"` + manifest + `","scope":"` + scope + `"}`
}

func isHeadManifest(s string) bool { return len(s) == 2*sha256.Size && isLowerHex(s) }

// openHeadEnvelope gives the manifest that the head of scopeName names, and the one of dkScopes that opened the envelope.
// There can be more than one, as for dkAmong. The envelope does not open only when none of them opens it, and the checks
// after that are for the one that did. Every error is damage, never an absent scope. The head's own value stays the hash
// of blob: a caller that keeps or compares heads uses that, not this manifest.
func openHeadEnvelope(scopeName string, blob []byte, dkScopes ...[]byte) (dkScope []byte, manifest string, err error) {
	if !isHeadEnvelope(blob) {
		return nil, "", errHeadEnvelopeOpen
	}
	box := base64.StdEncoding.EncodeToString(blob[len(headEnvelopeMagic):])
	for _, dkScope := range dkScopes {
		p, ok := unwrap(sealedKey(dkScope, headEnvLabel), box)
		if !ok {
			continue
		}
		manifest, scope, ok := headEnvelopeValues(p)
		if !ok {
			continue
		}
		if want, ok := headEnvelopeScope(scopeName); !ok || scope != want {
			return nil, "", errHeadEnvelopeScope
		}
		if !isHeadManifest(manifest) {
			return nil, "", errHeadEnvelopeValue
		}
		return dkScope, manifest, nil
	}
	return nil, "", errHeadEnvelopeOpen
}

// headEnvelopeValues takes the two values from the opened text. It has one form and one size, so they stand at fixed
// places; nothing parses it, and a character that JSON forbids is for the check of the value that holds it.
func headEnvelopeValues(p []byte) (manifest, scope string, ok bool) {
	const at, n = len(`{"manifest":"`), 2 * sha256.Size
	const at2 = at + n + len(`","scope":"`)
	if len(p) != at2+n+len(`"}`) {
		return "", "", false
	}
	manifest, scope = string(p[at:at+n]), string(p[at2:at2+n])
	return manifest, scope, string(p) == headEnvelopeText(manifest, scope)
}

// sealHeadEnvelope writes the envelope of a scope's head. nonce is for the vectors; nil draws a random one.
func sealHeadEnvelope(dkScope []byte, scopeName, manifest string, nonce func() []byte) ([]byte, error) {
	scope, ok := headEnvelopeScope(scopeName)
	if !ok || !isHeadManifest(manifest) || len(dkScope) != sealedKeyLen {
		return nil, errHeadEnvelopeWrite
	}
	b, err := sealedBoxer(nonce)(sealedKey(dkScope, headEnvLabel), []byte(headEnvelopeText(manifest, scope)))
	if err != nil {
		return nil, fmt.Errorf("%w: %v", errHeadEnvelopeWrite, err)
	}
	return append(append([]byte{}, headEnvelopeMagic...), b...), nil
}
