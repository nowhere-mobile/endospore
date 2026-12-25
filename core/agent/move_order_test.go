package main

import (
	"bytes"
	"errors"
	"go/ast"
	"go/parser"
	"go/printer"
	"go/token"
	"reflect"
	"sort"
	"strings"
	"testing"
)

// NWP-20270106-11: the order of a managed-to-managed move's copy, and its resume point.

// moveHex is a made-up 64-hex name: one digit, repeated.
func moveHex(digit string) string { return strings.Repeat(digit, 64) }

// moveFixture is a manifest of five blobs, three scope refs and the bare head, whose key is made of headDigit. The
// scope refs are 3, 7 and b, so "9" puts the head before the last ref.
func moveFixture(headDigit string) (*ExportManifest, string) {
	headKey := "ref/" + moveHex(headDigit)
	m := &ExportManifest{Version: exportManifestVersion}
	for i, d := range []string{"1", "2", "4", "5", "6"} {
		m.Blobs = append(m.Blobs, ManifestBlob{Key: "blob/" + moveHex(d), Size: int64(100 + i)})
	}
	for _, d := range []string{"3", "7", "b"} {
		m.Refs = append(m.Refs, ManifestRef{Key: "ref/" + moveHex(d), Value: moveHex("c") + d})
	}
	m.Refs = append(m.Refs, ManifestRef{Key: headKey, Value: moveHex("d")})
	sort.Slice(m.Refs, func(i, j int) bool { return m.Refs[i].Key < m.Refs[j].Key })
	return m, headKey
}

// moveFakeDest is a destination store: blob sizes by key, ref values by key ("" is a tombstone).
type moveFakeDest struct {
	blobs map[string]int64
	refs  map[string]string
}

func newMoveFakeDest() *moveFakeDest {
	return &moveFakeDest{blobs: map[string]int64{}, refs: map[string]string{}}
}

// preflight answers as preflightRestore does, one verdict per manifest ref.
func (d *moveFakeDest) preflight(m *ExportManifest) *PreflightReport {
	rep := &PreflightReport{}
	for _, r := range m.Refs {
		v := PreflightVerdict{Key: r.Key}
		got, present := d.refs[r.Key]
		switch {
		case !present:
			v.State = "absent"
		case got == "":
			v.State = "tombstone"
			rep.Tombstoned++
		case got == r.Value:
			v.State = "same"
		default:
			v.State = "differs"
			rep.Blocking++
		}
		rep.Verdicts = append(rep.Verdicts, v)
	}
	return rep
}

// sizes holds the manifest blobs the destination already has.
func (d *moveFakeDest) sizes(m *ExportManifest) map[string]int64 {
	out := map[string]int64{}
	for _, b := range m.Blobs {
		if n, ok := d.blobs[b.Key]; ok {
			out[b.Key] = n
		}
	}
	return out
}

func (d *moveFakeDest) apply(t *testing.T, s moveStep) {
	t.Helper()
	switch s.Kind {
	case moveStepBlob:
		d.blobs[s.Key] = s.Size
	case moveStepRef, moveStepHead:
		d.refs[s.Key] = s.Value
	default:
		t.Fatalf("a step of unknown kind %q", s.Kind)
	}
}

func (d *moveFakeDest) order(t *testing.T, m *ExportManifest, headKey string) *moveWork {
	t.Helper()
	w, err := moveOrder(m, headKey, d.preflight(m), d.sizes(m))
	if err != nil {
		t.Fatalf("moveOrder refused: %v", err)
	}
	return w
}

// moveWantFull is the whole copy, written out from the manifest: blobs, the other refs, the head.
func moveWantFull(m *ExportManifest, headKey string) []moveStep {
	var steps []moveStep
	for _, b := range m.Blobs {
		steps = append(steps, moveStep{Kind: moveStepBlob, Key: b.Key, Size: b.Size})
	}
	var head moveStep
	for _, r := range m.Refs {
		if r.Key == headKey {
			head = moveStep{Kind: moveStepHead, Key: r.Key, Value: r.Value}
			continue
		}
		steps = append(steps, moveStep{Kind: moveStepRef, Key: r.Key, Value: r.Value})
	}
	return append(steps, head)
}

func TestMoveOrder_EmptyDestination(t *testing.T) {
	m, headKey := moveFixture("9")
	if m.Refs[len(m.Refs)-1].Key == headKey {
		t.Fatal("the fixture's head sorts last, so this test could not see a head emitted in manifest order")
	}
	w := newMoveFakeDest().order(t, m, headKey)
	if len(w.Steps) != 9 {
		t.Fatalf("got %d steps, want 9", len(w.Steps))
	}
	want := &moveWork{Steps: moveWantFull(m, headKey)}
	if !reflect.DeepEqual(w, want) {
		t.Fatalf("got  %+v\nwant %+v", w, want)
	}
}

func TestMoveOrder_CutAtEveryStepAndResumed(t *testing.T) {
	m, headKey := moveFixture("9")
	full := newMoveFakeDest().order(t, m, headKey).Steps
	if len(full) != 9 {
		t.Fatalf("got %d steps, want 9", len(full))
	}
	for k := 0; k <= len(full); k++ {
		d := newMoveFakeDest()
		for _, s := range full[:k] {
			d.apply(t, s)
		}
		w := d.order(t, m, headKey)
		if len(w.Steps) != len(full)-k {
			t.Fatalf("cut after %d: %d steps left, want %d", k, len(w.Steps), len(full)-k)
		}
		for i, s := range w.Steps {
			if s != full[k+i] {
				t.Fatalf("cut after %d: step %d is %+v, want %+v", k, i, s, full[k+i])
			}
		}
		last := k == len(full)
		if _, held := d.refs[headKey]; held != last {
			t.Fatalf("cut after %d: the destination holds the head = %v", k, held)
		}
		if w.HeadPresent != last || w.Done != last {
			t.Fatalf("cut after %d: HeadPresent %v, Done %v, want both %v", k, w.HeadPresent, w.Done, last)
		}
	}
}

func TestMoveOrder_HeadIsLastForEveryHeadPosition(t *testing.T) {
	for _, tc := range []struct {
		digit string
		at    int
	}{{"0", 0}, {"9", 2}, {"f", 3}} {
		m, headKey := moveFixture(tc.digit)
		if m.Refs[tc.at].Key != headKey {
			t.Fatalf("head %s: the fixture did not put the head at ref %d", tc.digit, tc.at)
		}
		w := newMoveFakeDest().order(t, m, headKey)
		if got, want := w.Steps, moveWantFull(m, headKey); !reflect.DeepEqual(got, want) {
			t.Errorf("head %s: got %+v\nwant %+v", tc.digit, got, want)
		}
		for i, s := range w.Steps {
			if isLast := i == len(w.Steps)-1; (s.Kind == moveStepHead) != isLast {
				t.Errorf("head %s: step %d of %d has kind %s", tc.digit, i, len(w.Steps), s.Kind)
			}
		}
	}
}

func TestMoveOrder_SkipsAndCounts(t *testing.T) {
	m, headKey := moveFixture("9")
	d := newMoveFakeDest()
	full := moveWantFull(m, headKey)
	d.apply(t, full[1])
	d.apply(t, full[3])
	d.apply(t, full[6])
	w := d.order(t, m, headKey)
	want := &moveWork{
		Steps:        []moveStep{full[0], full[2], full[4], full[5], full[7], full[8]},
		BlobsPresent: 2,
		RefsSame:     1,
	}
	if !reflect.DeepEqual(w, want) {
		t.Fatalf("got  %+v\nwant %+v", w, want)
	}
}

func TestMoveOrder_TombstoneIsWrittenAndCounted(t *testing.T) {
	m, headKey := moveFixture("9")
	for _, key := range []string{m.Refs[0].Key, headKey} {
		d := newMoveFakeDest()
		d.refs[key] = ""
		w := d.order(t, m, headKey)
		want := &moveWork{Steps: moveWantFull(m, headKey), Tombstoned: 1}
		if !reflect.DeepEqual(w, want) {
			t.Errorf("tombstone at %s:\ngot  %+v\nwant %+v", key, w, want)
		}
	}
}

func TestMoveOrder_Refusals(t *testing.T) {
	type in struct {
		m       *ExportManifest
		headKey string
		pf      *PreflightReport
		blobs   map[string]int64
	}
	// Each row spoils one thing in an input that is otherwise accepted.
	rows := []struct {
		what  string
		spoil func(*in)
		want  error
	}{
		{"nil manifest", func(x *in) { x.m = nil }, errMoveManifest},
		{"no refs", func(x *in) { x.m.Refs = nil }, errMoveManifest},
		{"head not among the refs", func(x *in) { x.headKey = "ref/" + moveHex("e") }, errMoveHead},
		{"head key names a blob", func(x *in) { x.headKey = x.m.Blobs[0].Key }, errMoveHead},
		{"nil report", func(x *in) { x.pf = nil }, errMovePreflight},
		{"report not safe", func(x *in) { x.pf.Blocking = 1 }, errMovePreflight},
		{"differs, Blocking 0", func(x *in) { x.pf.Verdicts[1].State = "differs" }, errMovePreflight},
		{"unreadable, Blocking 0", func(x *in) { x.pf.Verdicts[1].State = "unreadable" }, errMovePreflight},
		{"no verdict for a ref", func(x *in) { x.pf.Verdicts = x.pf.Verdicts[1:] }, errMoveVerdict},
		{"empty report", func(x *in) { x.pf = &PreflightReport{} }, errMoveVerdict},
		{"unknown state", func(x *in) { x.pf.Verdicts[1].State = "gone" }, errMoveVerdict},
		{"empty state", func(x *in) { x.pf.Verdicts[1].State = "" }, errMoveVerdict},
		{"two verdicts for a ref", func(x *in) {
			x.pf.Verdicts = append(x.pf.Verdicts, PreflightVerdict{Key: x.pf.Verdicts[0].Key, State: "same"})
		}, errMoveVerdict},
		{"blob named twice", func(x *in) { x.m.Blobs = append(x.m.Blobs, x.m.Blobs[0]) }, errMoveDuplicateKey},
		{"ref named twice", func(x *in) { x.m.Refs = append(x.m.Refs, x.m.Refs[0]) }, errMoveDuplicateKey},
		{"key in both lists", func(x *in) {
			x.m.Blobs = append(x.m.Blobs, ManifestBlob{Key: x.m.Refs[0].Key, Size: 1})
		}, errMoveDuplicateKey},
		{"blob shorter there", func(x *in) { x.blobs[x.m.Blobs[2].Key] = x.m.Blobs[2].Size - 1 }, errMoveBlobSize},
		{"blob longer there", func(x *in) { x.blobs[x.m.Blobs[2].Key] = x.m.Blobs[2].Size + 1 }, errMoveBlobSize},
		{"blob empty there", func(x *in) { x.blobs[x.m.Blobs[2].Key] = 0 }, errMoveBlobSize},
	}
	fresh := func() *in {
		m, headKey := moveFixture("9")
		d := newMoveFakeDest()
		return &in{m, headKey, d.preflight(m), d.sizes(m)}
	}
	x := fresh()
	if _, err := moveOrder(x.m, x.headKey, x.pf, x.blobs); err != nil {
		t.Fatalf("the unspoiled input is refused: %v", err)
	}
	for _, r := range rows {
		x := fresh()
		r.spoil(x)
		w, err := moveOrder(x.m, x.headKey, x.pf, x.blobs)
		if !errors.Is(err, r.want) {
			t.Errorf("%s: got error %v, want %v", r.what, err, r.want)
		}
		if w != nil {
			t.Errorf("%s: a refusal returned work: %+v", r.what, w)
		}
	}

	m, _ := moveFixture("9")
	for _, e := range []error{errMoveManifest, errMoveHead, errMovePreflight, errMoveVerdict,
		errMoveDuplicateKey, errMoveBlobSize} {
		for _, b := range m.Blobs {
			if strings.Contains(e.Error(), b.Key) {
				t.Errorf("%q holds a fixture key", e)
			}
		}
		for _, r := range m.Refs {
			if strings.Contains(e.Error(), r.Key) || strings.Contains(e.Error(), r.Value) {
				t.Errorf("%q holds a fixture key or value", e)
			}
		}
	}
}

func TestMoveOrder_HeadPresentWithWorkLeft(t *testing.T) {
	m, headKey := moveFixture("9")
	d := newMoveFakeDest()
	full := moveWantFull(m, headKey)
	for i, s := range full {
		if i != 2 {
			d.apply(t, s)
		}
	}
	w := d.order(t, m, headKey)
	want := &moveWork{Steps: []moveStep{full[2]}, BlobsPresent: 4, RefsSame: 4, HeadPresent: true}
	if !reflect.DeepEqual(w, want) {
		t.Fatalf("got  %+v\nwant %+v", w, want)
	}
}

func TestMoveOrder_IsPure(t *testing.T) {
	fset := token.NewFileSet()
	// Mode 0 drops the comments, so the printed text is the code alone.
	f, err := parser.ParseFile(fset, "move_order.go", nil, 0)
	if err != nil {
		t.Fatal(err)
	}
	for _, imp := range f.Imports {
		path := strings.Trim(imp.Path.Value, `"`)
		switch root, _, _ := strings.Cut(path, "/"); root {
		case "os", "net", "io", "log":
			t.Errorf("move_order.go imports %s", path)
		}
	}
	for _, decl := range f.Decls {
		g, ok := decl.(*ast.GenDecl)
		if !ok || g.Tok != token.VAR {
			continue
		}
		for _, spec := range g.Specs {
			for _, n := range spec.(*ast.ValueSpec).Names {
				if !strings.HasPrefix(n.Name, "errMove") {
					t.Errorf("move_order.go holds package-level state: %s", n.Name)
				}
			}
		}
	}
	ast.Inspect(f, func(n ast.Node) bool {
		if _, ok := n.(*ast.GoStmt); ok {
			t.Error("move_order.go starts a goroutine")
		}
		return true
	})
	var code bytes.Buffer
	if err := printer.Fprint(&code, fset, f); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(code.String(), "func moveOrder(") {
		t.Fatal("the text read is not the planner's")
	}
	for _, bad := range []string{"getRef", "getBlob", "capGet", "capPut", "isS3", "capMode", "Getenv", "Print", "goSafe"} {
		if strings.Contains(code.String(), bad) {
			t.Errorf("move_order.go names %s", bad)
		}
	}
}
