package main

// NWP-20261223-02: the call log's deletion record (rec_del.go). D1-D7 of the task; test-rec-base.sh mutates them.

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"strings"
	"testing"
)

// recDelID is the i-th test identity: 32 lowercase hex, sorted by i.
func recDelID(i int) string { return fmt.Sprintf("%032x", i) }

// recDelBase is a call base of n identities, recDelID(0) .. recDelID(n-1).
func recDelBase(n int) recBaseTable {
	t := recBaseTable{V: 1, Kind: "call", IDs: make(map[string]string, n)}
	for i := 0; i < n; i++ {
		t.IDs[recDelID(i)] = strings.Repeat("d", 32)
	}
	return t
}

// recDelLive is every base identity except the first `gone`.
func recDelLive(n, gone int) map[string]bool {
	live := make(map[string]bool, n)
	for i := gone; i < n; i++ {
		live[recDelID(i)] = true
	}
	return live
}

// D1: the encoding, against a golden string written here, and the round trip.
func TestRecDelCodec(t *testing.T) {
	s := recDelSet{Kind: "call", Del: []recDelEntry{
		{ID: "0123456789abcdef0123456789abcdef", T: 29000000},
		{ID: "fedcba9876543210fedcba9876543210", T: 29000123},
	}}
	const golden = `{"v":1,"kind":"call","del":[{"id":"0123456789abcdef0123456789abcdef","t":29000000},` +
		`{"id":"fedcba9876543210fedcba9876543210","t":29000123}]}`
	if got := string(recDelEncode(s)); got != golden {
		t.Fatalf("encode:\n got %s\nwant %s", got, golden)
	}
	back, err := recDelDecode([]byte(golden))
	if err != nil {
		t.Fatalf("decode the golden string: %v", err)
	}
	if !reflect.DeepEqual(back, s) {
		t.Fatalf("round trip: got %+v, want %+v", back, s)
	}
	empty := recDelSet{Kind: "call"}
	if got := string(recDelEncode(empty)); got != `{"v":1,"kind":"call","del":[]}` {
		t.Fatalf("empty set: got %s", got)
	}
	if e, err := recDelDecode(recDelEncode(empty)); err != nil || e.Kind != "call" || len(e.Del) != 0 {
		t.Fatalf("empty round trip: %+v %v", e, err)
	}
}

// D2: every refusal of the format, one case each.
func TestRecDelDecode(t *testing.T) {
	a, b := recDelID(1), recDelID(2)
	ent := func(id string, tm int64) string { return fmt.Sprintf(`{"id":%q,"t":%d}`, id, tm) }
	set := func(v int, kind string, es ...string) string {
		return fmt.Sprintf(`{"v":%d,"kind":%q,"del":[%s]}`, v, kind, strings.Join(es, ","))
	}
	if _, err := recDelDecode([]byte(set(1, "call", ent(a, 5), ent(b, 6)))); err != nil {
		t.Fatalf("control: a valid set is refused: %v", err)
	}
	for _, v := range []int{2, 0} {
		_, err := recDelDecode([]byte(set(v, "call", ent(a, 5))))
		if !errors.Is(err, errRecDelVersion) {
			t.Errorf("version %d: got %v, want errRecDelVersion", v, err)
		}
	}
	cases := []struct{ name, in string }{
		{"kind x", set(1, "x", ent(a, 5))},
		{"kind empty", set(1, "", ent(a, 5))},
		{"id short", set(1, "call", ent(a[:31], 5))},
		{"id long", set(1, "call", ent(a+"0", 5))},
		{"id uppercase", set(1, "call", ent(strings.ToUpper("0123456789abcdef0123456789abcdef"), 5))},
		{"id not hex", set(1, "call", ent(strings.Repeat("g", 32), 5))},
		{"ids unsorted", set(1, "call", ent(b, 5), ent(a, 6))},
		{"id repeated", set(1, "call", ent(a, 5), ent(a, 6))},
		{"t zero", set(1, "call", ent(a, 0))},
		{"t negative", set(1, "call", ent(a, -1))},
		{"not json", `{"v":1,`},
		{"trailing data", set(1, "call", ent(a, 5)) + `{}`},
		{"trailing close brace", set(1, "call", ent(a, 5)) + `}`},
		{"trailing close bracket", set(1, "call", ent(a, 5)) + `]`},
		{"trailing close brace, empty set", set(1, "call") + `}`},
		{"trailing close bracket, empty set", set(1, "call") + `]`},
	}
	for _, c := range cases {
		_, err := recDelDecode([]byte(c.in))
		if err == nil {
			t.Errorf("%s: accepted", c.name)
			continue
		}
		if errors.Is(err, errRecDelVersion) {
			t.Errorf("%s: refused as a version error", c.name)
		}
		if strings.Contains(err.Error(), a) || strings.Contains(err.Error(), b) {
			t.Errorf("%s: the error holds an id: %v", c.name, err)
		}
	}
}

// D3: the union keeps the earlier t from either side, in both orders, sorted, and changes neither input.
func TestRecDelMerge(t *testing.T) {
	x := recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(1), 100}, {recDelID(3), 300}}}
	y := recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(2), 200}, {recDelID(4), 400}}}
	want := recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(1), 100}, {recDelID(2), 200}, {recDelID(3), 300}, {recDelID(4), 400}}}
	if got := recDelMerge(x, y); !reflect.DeepEqual(got, want) {
		t.Errorf("disjoint union: got %+v, want %+v", got, want)
	}
	if got := recDelMerge(y, x); !reflect.DeepEqual(got, want) {
		t.Errorf("disjoint union (swapped): got %+v, want %+v", got, want)
	}
	// id 5: the earlier t on the left; id 6: the earlier t on the right.
	l := recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(5), 10}, {recDelID(6), 90}, {recDelID(7), 70}}}
	r := recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(5), 50}, {recDelID(6), 20}}}
	wantShared := recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(5), 10}, {recDelID(6), 20}, {recDelID(7), 70}}}
	for _, o := range []struct {
		name string
		a, b recDelSet
	}{{"left, right", l, r}, {"right, left", r, l}} {
		if got := recDelMerge(o.a, o.b); !reflect.DeepEqual(got, wantShared) {
			t.Errorf("shared ids (%s): got %+v, want the earlier t %+v", o.name, got, wantShared)
		}
	}
	if l.Del[0].T != 10 || l.Del[1].T != 90 || r.Del[0].T != 50 || r.Del[1].T != 20 {
		t.Errorf("an input changed: %+v %+v", l, r)
	}
	if b, err := recDelDecode(recDelEncode(recDelMerge(r, l))); err != nil || len(b.Del) != 3 {
		t.Errorf("a merged set does not decode: %+v %v", b, err)
	}
}

// D4: an entry exactly 90 days old is kept, one minute older is dropped; the base-age check at the same boundary.
func TestRecDelAge(t *testing.T) {
	const now = int64(30000000)
	const day = int64(24 * 60)
	s := recDelSet{Kind: "call", Del: []recDelEntry{
		{recDelID(1), now - 90*day - 1},
		{recDelID(2), now - 90*day},
		{recDelID(3), now - 1},
		{recDelID(4), now + 5},
	}}
	want := recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(2), now - 90*day}, {recDelID(3), now - 1}, {recDelID(4), now + 5}}}
	if got := recDelPrune(s, now); !reflect.DeepEqual(got, want) {
		t.Errorf("prune: got %+v, want %+v", got, want)
	}
	if len(s.Del) != 4 {
		t.Errorf("prune changed its input: %+v", s)
	}
	if recDelBaseTooOld(now-90*day, now) {
		t.Errorf("a base exactly 90 days old is too old")
	}
	if !recDelBaseTooOld(now-90*day-1, now) {
		t.Errorf("a base 90 days and one minute old is not too old")
	}
	if recDelBaseTooOld(now, now) {
		t.Errorf("a base taken now is too old")
	}
}

// D5: a deletion comes from the base; nothing on doubt.
func TestRecDelDetect(t *testing.T) {
	const now = int64(29500000)
	base := recDelBase(20)
	live := recDelLive(20, 0)
	gone := []int{17, 3, 9}
	for _, i := range gone {
		delete(live, recDelID(i))
	}
	live[recDelID(99)] = true // a call the base never held is not a deletion, nor anything else here
	add, v := recDelDetect(base, live, true, true, now)
	want := []recDelEntry{{recDelID(3), now}, {recDelID(9), now}, {recDelID(17), now}}
	if v != "ok" || !reflect.DeepEqual(add, want) {
		t.Errorf("three of twenty gone: got %q %+v, want ok %+v", v, add, want)
	}
	if add, v := recDelDetect(base, live, false, true, now); v != "doubt" || len(add) != 0 {
		t.Errorf("live not read: got %q %+v, want doubt and nothing", v, add)
	}
	if add, v := recDelDetect(base, live, true, false, now); v != "doubt" || len(add) != 0 {
		t.Errorf("no restore receipt: got %q %+v, want doubt and nothing", v, add)
	}
	other := recDelBase(20)
	other.Kind = "x"
	if add, v := recDelDetect(other, live, true, true, now); v != "doubt" || len(add) != 0 {
		t.Errorf("a base of another kind: got %q %+v, want doubt and nothing", v, add)
	}
	if add, v := recDelDetect(recDelBase(0), map[string]bool{}, true, true, now); v != "ok" || len(add) != 0 {
		t.Errorf("an empty base: got %q %+v, want ok and nothing", v, add)
	}
	if add, v := recDelDetect(base, recDelLive(20, 0), true, true, now); v != "ok" || len(add) != 0 {
		t.Errorf("nothing gone: got %q %+v, want ok and nothing", v, add)
	}
}

// D6: the mass-deletion bound (§7.3, decided answer 6): more than 200, or more than a quarter of the base, records
// nothing. This is the test §10 row 3 names.
func TestRecDelBound(t *testing.T) {
	for _, c := range []struct {
		gone, n int
		want    string
	}{
		{201, 2000, "bound"}, // the count bound alone (201*4 <= 2000)
		{200, 1000, "ok"},
		{26, 100, "bound"}, // the quarter bound alone (26 <= 200)
		{25, 100, "ok"},
	} {
		add, v := recDelDetect(recDelBase(c.n), recDelLive(c.n, c.gone), true, true, 1)
		if v != c.want {
			t.Errorf("%d of %d gone: verdict %q, want %q", c.gone, c.n, v, c.want)
		}
		wantN := c.gone
		if c.want == "bound" {
			wantN = 0
		}
		if len(add) != wantN {
			t.Errorf("%d of %d gone: %d entries, want %d", c.gone, c.n, len(add), wantN)
		}
	}
}

// D7: the line holds counts and fixed words, never an identity.
func TestRecDelLine(t *testing.T) {
	got := recDelLine("call", "bound", 201, 2000)
	if got != "rec del call: bound would=201 base=2000" {
		t.Errorf("line: got %q", got)
	}
	if !strings.Contains(got, "would=201") || !strings.Contains(got, "base=2000") {
		t.Errorf("control: the counts are missing: %q", got)
	}
	if regexp.MustCompile(`[0-9a-f]{32}`).MatchString(got) {
		t.Errorf("the line holds an identity: %q", got)
	}
}

// NWP-20261226-03: the text kinds. sms and mms round-trip and detect like call; "" and an unknown kind stay refused
// (contact and event are accepted since NWP-20261227-02: TestRecDelSlice5Kinds).
func TestRecDelTextKinds(t *testing.T) {
	const now = int64(29500000)
	for _, kind := range []string{"sms", "mms"} {
		s := recDelSet{Kind: kind, Del: []recDelEntry{{recDelID(1), 100}, {recDelID(2), 200}}}
		back, err := recDelDecode(recDelEncode(s))
		if err != nil || !reflect.DeepEqual(back, s) {
			t.Errorf("kind %s: round trip got %+v %v, want %+v", kind, back, err, s)
		}
		base := recDelBase(8)
		base.Kind = kind
		add, v := recDelDetect(base, recDelLive(8, 1), true, true, now)
		if v != "ok" || !reflect.DeepEqual(add, []recDelEntry{{recDelID(0), now}}) {
			t.Errorf("kind %s: detect on its base: got %q %+v, want ok and one entry", kind, v, add)
		}
	}
	for _, kind := range []string{"", "x"} {
		in := fmt.Sprintf(`{"v":1,"kind":%q,"del":[{"id":%q,"t":5}]}`, kind, recDelID(1))
		if _, err := recDelDecode([]byte(in)); err == nil || errors.Is(err, errRecDelVersion) {
			t.Errorf("kind %q: decode got %v, want an unknown-kind refusal", kind, err)
		}
		base := recDelBase(8)
		base.Kind = kind
		if add, v := recDelDetect(base, recDelLive(8, 1), true, true, now); v != "doubt" || len(add) != 0 {
			t.Errorf("kind %q: detect got %q %+v, want doubt and nothing", kind, v, add)
		}
	}
}

// NWP-20261227-02: slice 5's kinds. contact and event round-trip; detect reads an event base of v 1 and a contact
// base of v 1 or v 2 (the ids are what it reads), and gives "doubt" on any other version, "" or an unknown kind.
func TestRecDelSlice5Kinds(t *testing.T) {
	const now = int64(29500000)
	for _, kind := range []string{"contact", "event"} {
		s := recDelSet{Kind: kind, Del: []recDelEntry{{recDelID(1), 100}, {recDelID(2), 200}}}
		back, err := recDelDecode(recDelEncode(s))
		if err != nil || !reflect.DeepEqual(back, s) {
			t.Errorf("kind %s: round trip got %+v %v, want %+v", kind, back, err, s)
		}
		if back, err := recDelDecodeKind(recDelEncode(s), kind); err != nil || back.Kind != kind {
			t.Errorf("kind %s: recDelDecodeKind got %+v %v", kind, back, err)
		}
		if _, err := recDelDecodeKind(recDelEncode(s), "call"); err == nil {
			t.Errorf("kind %s: recDelDecodeKind(call) accepted it", kind)
		}
	}
	detect := func(kind string, v int) ([]recDelEntry, string) {
		base := recDelBase(8)
		base.Kind, base.V = kind, v
		return recDelDetect(base, recDelLive(8, 1), true, true, now)
	}
	for _, c := range []struct {
		kind string
		v    int
	}{{"event", 1}, {"contact", 1}, {"contact", 2}} {
		add, v := detect(c.kind, c.v)
		if v != "ok" || !reflect.DeepEqual(add, []recDelEntry{{recDelID(0), now}}) {
			t.Errorf("kind %s v %d: detect got %q %+v, want ok and one entry", c.kind, c.v, v, add)
		}
	}
	for _, c := range []struct {
		kind string
		v    int
	}{{"event", 2}, {"event", 0}, {"contact", 3}, {"contact", 0}, {"", 1}, {"x", 1}} {
		if add, v := detect(c.kind, c.v); v != "doubt" || len(add) != 0 {
			t.Errorf("kind %q v %d: detect got %q %+v, want doubt and nothing", c.kind, c.v, v, add)
		}
	}
	for _, kind := range []string{"", "x"} {
		in := fmt.Sprintf(`{"v":1,"kind":%q,"del":[{"id":%q,"t":5}]}`, kind, recDelID(1))
		if _, err := recDelDecode([]byte(in)); err == nil || errors.Is(err, errRecDelVersion) {
			t.Errorf("kind %q: decode got %v, want an unknown-kind refusal", kind, err)
		}
	}
}

// RF-001 (NWP-20261226-03 review): the call reader keeps its kind. recDelDecode reads the three kinds, but call.del is
// the call log's: recDelDecodeKind refuses a set of another kind there, so recWireReadSet never takes an sms or mms set
// as the call deletions and recSaveCall never merges call entries into one (it refuses, exit 1, and writes nothing).
func TestRecDelCallKindBoundary(t *testing.T) {
	const p = "rdkindbound"
	o := rwSaveWorld(t, p, rwRows(rwA, rwB))
	for _, kind := range []string{"sms", "mms"} {
		b := recDelEncode(recDelSet{Kind: kind, Del: []recDelEntry{{recDelID(1), 100}}})
		if s, err := recDelDecodeKind(b, "call"); err == nil {
			t.Errorf("kind %s: recDelDecodeKind(call) accepted %+v", kind, s)
		}
		if s, err := recDelDecodeKind(b, kind); err != nil || s.Kind != kind {
			t.Errorf("kind %s: recDelDecodeKind(%s) got %+v %v", kind, kind, s, err)
		}
		d := t.TempDir()
		if err := os.WriteFile(filepath.Join(d, "call.del"), b, 0o600); err != nil {
			t.Fatal(err)
		}
		if s, err := recWireReadSet(d, mergeKey(rwDK)); err == nil {
			t.Errorf("kind %s: the call reader accepted %+v", kind, s.Del)
		}
		t.Setenv("NOWHERE_REC_SET", d)
		t.Setenv("NOWHERE_REC_SET_RC", "0")
		rc, out := rwSave(p, "call", rwRows(rwA))
		if ents, _ := os.ReadDir(o); rc != 1 || out != "rec save call: doubt decode\n" || len(ents) != 0 {
			t.Errorf("kind %s: save got rc %d %q, %d files out", kind, rc, out, len(ents))
		}
	}
	b := recDelEncode(recDelSet{Kind: "call", Del: []recDelEntry{{recDelID(1), 100}}})
	if s, err := recDelDecodeKind(b, "call"); err != nil || s.Kind != "call" || len(s.Del) != 1 {
		t.Errorf("a call set: recDelDecodeKind(call) got %+v %v", s, err)
	}
}
