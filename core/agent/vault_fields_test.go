package main

import (
	"bytes"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
)

// TestVaultFieldsAreClassified is a maintenance guard, not a behaviour test, and it exists because of how
// NWP-20260915-02 happened.
//
// The two credential-change paths are not symmetric. rotateVault MUTATES the vault it read, so every field
// it does not touch survives for free. recoverVault BUILDS A NEW ONE with buildVault and hand-carries a list
// of fields -- and a hand-carried list is a list someone can forget to extend. `Scopes` is now on that list,
// and the cost of a future field being forgotten is exactly this bug again: silent, because a dropped index
// is indistinguishable from a profile that predates the index.
//
// So every exported field of `vault` must land in exactly one of three buckets below. Adding a field to the
// struct without deciding which bucket it belongs to fails this test with a message that says so. The test
// deliberately asserts on NAMES rather than behaviour: it cannot tell you the carry is correct, only that
// somebody made a decision about it.
func TestVaultFieldsAreClassified(t *testing.T) {
	// BUILT: set by buildVault from its arguments on every rebuild, so there is nothing to carry.
	built := map[string]string{
		"V":           "schema version, literal 1",
		"Slots":       "the point of a rebuild -- a NEW pass slot + the recovery slot",
		"Manifest":    "passed in by the caller (the recovered/rotated head's manifest)",
		"RecoveryRef": "f(name, entropy), unchanged by a credential change",
	}
	// CARRIED: copied by carryForward. If you add a field here you must add the line there.
	carried := map[string]string{
		"Version":    "BUMPED, not copied -- a rebuild publishes a new head and a reset would read as a rollback",
		"LastSeal":   "when the profile was last active; survives a credential change",
		"History":    "#58 rollback snapshots",
		"HeadKind":   "#58 the live head's kind",
		"TelPub":     "#135 telephony pubkey, published in the SIM binding",
		"TelPriv":    "#135 telephony privkey, sealed under the DK, which a rebuild does not change",
		"Scopes":     "NWP-20260915-02 the scope index -- sealed under the DK, so it survives a rebuild",
		"ReleaseGen": "NWP-20261029-04 the release generation -- a rebuild must not make other handsets miss a release",
		"Relay":      "NWP-20261214-02 the call relay's profile side -- sealed under the DK, so it survives a rebuild",
		"PortRoot":   "NWP-20261223-09 the portable key-root envelope -- keyed by the DK (and a security key), never the passphrase, so a recovery keeps it",
	}
	// RESET: deliberately NOT carried. Each entry is a decision, recorded so it cannot be mistaken for an
	// oversight later -- which is the failure mode this whole test exists to prevent.
	reset := map[string]string{
		"Sig": "re-computed by signVault over the NEW header; carrying it would carry a signature that no " +
			"longer matches",
		"Hardened": "a recovery re-adds a pass slot, so the vault is by definition no longer pass-only-dropped; " +
			"carrying true would mark a vault hardened that is not",
		"Pin": "NOT carried today, and this is a classification of existing behaviour rather than a change " +
			"made here: a recovery drops the remembered session PIN, so the user sets one again. Defensible " +
			"(a credential reset resetting the local convenience factor), but it was never written down as a " +
			"decision -- if it should be carried, that is its own slice with its own test",
	}

	var unclassified []string
	rt := reflect.TypeOf(vault{})
	for i := 0; i < rt.NumField(); i++ {
		f := rt.Field(i)
		if f.PkgPath != "" {
			continue // unexported: not part of the stored shape
		}
		n := f.Name
		in := 0
		for _, m := range []map[string]string{built, carried, reset} {
			if _, ok := m[n]; ok {
				in++
			}
		}
		switch {
		case in == 0:
			unclassified = append(unclassified, n)
		case in > 1:
			t.Errorf("vault field %q is in more than one bucket -- it can only be built, carried or reset", n)
		}
	}
	sort.Strings(unclassified)
	if len(unclassified) > 0 {
		t.Fatalf("vault gained %d field(s) that nothing classifies: %s\n"+
			"\tDecide which bucket each belongs to in this test, and if it is CARRIED add the line to "+
			"carryForward() too. A field that is neither built nor carried is silently DROPPED by every "+
			"rebuild path (recoverVault), and a dropped field is indistinguishable from a profile that "+
			"predates it -- which is how NWP-20260915-02 stayed invisible.",
			len(unclassified), strings.Join(unclassified, " "))
	}
}

// TestCarryForwardActuallyCarries is the behavioural half: every field the test above calls CARRIED must
// survive carryForward with a non-zero value. It plants a sentinel in each and checks it arrives, so a
// carryForward line that is deleted or mistyped is caught by more than a name list.
func TestCarryForwardActuallyCarries(t *testing.T) {
	old := &vault{
		Version:  7,
		LastSeal: 1234567890,
		History:  []headSnap{{}},
		HeadKind: "manual",
		TelPub:   "tel-pub-sentinel",
		TelPriv:  "tel-priv-sentinel",
		Scopes:   "scope-index-sentinel",
	}
	nv := &vault{}
	carryForward(old, nv)

	if nv.Version != old.Version+1 {
		t.Errorf("Version: got %d, want %d (a rebuild BUMPS, so the anchor does not read a rollback)", nv.Version, old.Version+1)
	}
	if nv.LastSeal != old.LastSeal {
		t.Error("LastSeal was not carried")
	}
	if len(nv.History) != len(old.History) {
		t.Error("History was not carried -- the #58 rollback snapshots would be lost by a recovery")
	}
	if nv.HeadKind != old.HeadKind {
		t.Error("HeadKind was not carried")
	}
	if nv.TelPub != old.TelPub || nv.TelPriv != old.TelPriv {
		t.Error("the #135 telephony keypair was not carried -- the DK is unchanged, so it stays valid")
	}
	if nv.Scopes != old.Scopes {
		t.Fatal("THE SCOPE INDEX WAS NOT CARRIED. A rebuild that drops it puts the profile straight back " +
			"into NWP-20260915-02 -- every scope unfindable after the next recovery -- and does so silently, " +
			"because an absent index reads as a profile that predates the index.")
	}
}

// NWP-20270108-15: every publish of a vault goes through vaultBlob. A publisher that posts serializeVault's bytes
// itself would publish the save history in clear once the header is sealed, and nothing else would say so.

// vaultBlobPublishers: the functions that publish a vault, and how many mustVaultBlob calls each holds. One call is
// one publish; rotateVaultOnce publishes two vaults (the head and, with several devices, the account head).
var vaultBlobPublishers = map[string]int{
	"hardenVaultTo":         1, // add_device.go
	"createVaultWalletProg": 1, // main.go
	"migrateVault":          1,
	"rotateVaultOnce":       2,
	"recoverVault":          1,
	"dropBillPrevGuarded":   1,
	"dropBillRetag":         1,
	"roundRecord":           1,
	"rollbackHeadStore":     1,
	"pushProfile":           1,
	"publishKeyslotVault":   1, // fido2.go
	"syncAccountKeyslots":   1, // multidevice.go
	"setStoredPIN":          1, // pin.go
	"portKeysSet":           1, // portable_verbs.go
	"relayEditVaultStore":   1, // relay_pair.go
	"repointScopeHead":      1, // repoint.go
	"largeScopeRekeyStep":   1, // scope_rekey_job.go
	"repointScopes":         1, // scope_repoint.go
	"prepareScopeRekey":     1, // scope_tie.go
	"untieScopeHeads":       1,
	"addScopeSESlots":       1,
	"publishSessionVaultIn": 1, // se_tie.go
	"deleteSnapshotStore":   1, // snapshot_delete.go
}

// vaultBlobExempt is the one publisher that still signs and serializes by hand: the merge run's own publish in
// converge_retry.go, which the maintainer's own series owns and converts.
const vaultBlobExempt = "(*convergeRun).after"

// vaultBlobFuncName is a declaration's name, with its receiver for a method: "(*convergeRun).after".
func vaultBlobFuncName(fd *ast.FuncDecl) string {
	if fd.Recv == nil || len(fd.Recv.List) == 0 {
		return fd.Name.Name
	}
	switch r := fd.Recv.List[0].Type.(type) {
	case *ast.StarExpr:
		if id, ok := r.X.(*ast.Ident); ok {
			return "(*" + id.Name + ")." + fd.Name.Name
		}
	case *ast.Ident:
		return r.Name + "." + fd.Name.Name
	}
	return "(?)." + fd.Name.Name
}

// TestVaultBlobEverySite reads the package's own source. It counts every USE of the three names, not only calls, so
// a function value (f := serializeVault) is a site too.
func TestVaultBlobEverySite(t *testing.T) {
	want := map[string]map[string]int{
		"serializeVault": {"signVault": 1, "verifyVault": 1, "vaultBlob": 1, vaultBlobExempt: 1},
		"vaultBlob":      {"mustVaultBlob": 1},
		"mustVaultBlob":  vaultBlobPublishers,
	}
	got := map[string]map[string]int{}
	for n := range want {
		got[n] = map[string]int{}
	}
	files, err := filepath.Glob("*.go")
	if err != nil {
		t.Fatal(err)
	}
	fset := token.NewFileSet()
	for _, f := range files {
		if strings.HasSuffix(f, "_test.go") {
			continue
		}
		af, err := parser.ParseFile(fset, f, nil, parser.SkipObjectResolution)
		if err != nil {
			t.Fatal(err)
		}
		for _, d := range af.Decls {
			in := "package level of " + f
			var root ast.Node = d
			if fd, ok := d.(*ast.FuncDecl); ok {
				in = vaultBlobFuncName(fd)
				if fd.Body == nil {
					continue
				}
				root = fd.Body // not the declaration's own name
			}
			ast.Inspect(root, func(n ast.Node) bool {
				if id, ok := n.(*ast.Ident); ok && got[id.Name] != nil {
					got[id.Name][in]++
				}
				return true
			})
		}
	}
	for callee, sites := range want {
		for fn, n := range sites {
			if got[callee][fn] != n {
				t.Errorf("%s uses %s %d time(s), want %d: a vault is published by one mustVaultBlob call whose posted "+
					"hash is reused", fn, callee, got[callee][fn], n)
			}
		}
		for fn, n := range got[callee] {
			if _, ok := sites[fn]; !ok {
				t.Errorf("%s uses %s %d time(s) and this test does not know it: publish a vault through mustVaultBlob "+
					"with the name and passphrase that open it, and name the function in vaultBlobPublishers", fn, callee, n)
			}
		}
	}
}

type vaultBlobCall struct {
	name, pass string
	dk, out    []byte
}

// recordVaultBlobs hands back the list every vaultBlob call is appended to, until the test ends.
func recordVaultBlobs(t *testing.T) *[]vaultBlobCall {
	t.Helper()
	calls := new([]vaultBlobCall)
	prev := vaultBlobHook
	t.Cleanup(func() { vaultBlobHook = prev })
	vaultBlobHook = func(_ *vault, dk []byte, name, pass string, out []byte) {
		*calls = append(*calls, vaultBlobCall{name, pass, bytes.Clone(dk), bytes.Clone(out)})
	}
	return calls
}

// vaultBlobSave seals one small file as profile's next save.
func vaultBlobSave(t *testing.T, base, profile, pass, content string) {
	t.Helper()
	d := t.TempDir()
	if err := os.WriteFile(filepath.Join(d, "f.txt"), []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
	pushProfile(base, profile, pass, d)
	pushFenceSeq, pushFenceSampled = 0, false // see rotateFixture: one test binary shares the fence sample
}

// TestVaultBlobOpensWithItsArguments: the name and passphrase a publisher passes are the ones that open what it
// publishes. The sealed header will be locked under exactly these, so a wrong pair would be a profile nobody opens.
func TestVaultBlobOpensWithItsArguments(t *testing.T) {
	t.Setenv("NOWHERE_SE_SECRET", "") // the chip's secret only as an argument, as in the daemon
	calls := recordVaultBlobs(t)
	scoped := 0
	// op runs one operation and opens everything it published. wantScoped: at least one of them is a scope's vault.
	op := func(label string, se []byte, wantScoped bool, run func()) {
		t.Helper()
		*calls = nil
		run()
		if t.Failed() {
			t.FailNow()
		}
		if len(*calls) == 0 {
			t.Fatalf("%s: no vaultBlob call was recorded", label)
		}
		here := 0
		for i, c := range *calls {
			if strings.Contains(c.name, "#") {
				here++
			}
			v, ok := parseVault(c.out)
			if !ok {
				t.Fatalf("%s: call %d: the output does not parse as a vault", label, i)
			}
			if got := openVaultDKSE(v, c.name, c.pass, se); !bytes.Equal(got, c.dk) {
				t.Errorf("%s: call %d (scope vault: %v): the name and passphrase it was given do not open its output to "+
					"its key", label, i, strings.Contains(c.name, "#"))
			}
			if !verifyVault(v, c.dk) {
				t.Errorf("%s: call %d: the output is not signed under its key", label, i)
			}
		}
		if wantScoped && here == 0 {
			t.Errorf("%s: no scope vault was recorded under its scoped name", label)
		}
		scoped += here
	}
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}

	const name, p1, p2, p3 = "vblobopens", "horse battery staple correct", "a brand new passphrase", "a third passphrase here"
	base := newHTTPStore(t)
	var mnemonic string
	op("create", nil, false, func() { mnemonic = createVault(base, name, p1) })
	op("a save", nil, false, func() { vaultBlobSave(t, base, name, p1, "one") })
	vaultBlobSave(t, base, name+"#de", p1, "scope one") // a bare head: no vault is published
	vaultBlobSave(t, base, name, p1, "two")             // the index now records #de as seen
	op("a passphrase change with scope heads", nil, true, func() {
		_, err := rotateVault(base, name, p1, p2, nil, true)
		must(err)
	})
	op("a save of a scope vault", nil, true, func() { vaultBlobSave(t, base, name+"#de", p2, "scope two") })
	op("a scope re-point", nil, true, func() {
		v := scopeHeadVault(t, base, name+"#de", p2)
		if len(v.History) == 0 {
			t.Fatal("precondition: #de carries no earlier version to re-point to")
		}
		_, _, err := repointScopeHead(base, name+"#de", p2, v.History[0].Manifest)
		must(err)
	})
	op("a recovery", nil, true, func() { must(recoverVault(base, name, mnemonic, p3)) })

	const tname, t1, t2 = "vblobtied", "horse battery staple correct", "a brand new passphrase"
	tbase, tmnemonic := newTiedFixture(t, tname, t1)
	op("a tie", tieSE1, true, func() { tieWithScopes(t, tbase, tname, t1, tieSE1, true) })
	op("a passphrase change of a tied profile", tieSE1, true, func() {
		_, err := rotateVault(tbase, tname, t1, t2, tieSE1, true)
		must(err)
	})
	op("a second phone added to a tied profile", tieSE2, true, func() {
		must(enrollSEViaRecovery(tbase, tname, tmnemonic, t2, tieSE2))
	})
	op("an untie of the scopes", tieSE1, true, func() {
		_, dk, _ := sessionKeys(t, tbase, tname, t2)
		var err error
		capWrite(tname, t2, dk, func() { err = untieScopeHeads(tbase, tname, t2, tieSE1, tieSmallScopes) })
		must(err)
	})

	// With several devices a passphrase change publishes a second vault, the account head.
	orig := unitIDPath
	t.Cleanup(func() { unitIDPath = orig })
	t.Setenv("NOWHERE_MULTIDEVICE", "1")
	unitIDPath = filepath.Join(t.TempDir(), "unit-id")
	const mname = "vblobunits"
	createVault(base, mname, p1)
	op("a passphrase change with several devices", nil, false, func() {
		_, err := rotateVault(base, mname, p1, p2, nil, true)
		must(err)
		if len(*calls) != 2 {
			t.Errorf("recorded %d vaults, want 2: this unit's head and the account head", len(*calls))
		}
	})
	if scoped == 0 {
		t.Error("no operation recorded a scope vault")
	}
}

// TestVaultBlobSameBytes: vaultBlob adds nothing to and drops nothing from the stored bytes, and one publish is one
// blob: the head and the recovery ref name the same one.
func TestVaultBlobSameBytes(t *testing.T) {
	dk := vaultGoldDK()
	v, old := vaultGoldMinimal(), vaultGoldMinimal()
	v.LastSeal, v.HeadKind, v.Sig = 1700000000, "manual", "stale"
	v.History = []headSnap{{Version: 6, Manifest: vaultGoldC, Time: 1699990000, Kind: "manual"}}
	*old = *v
	signVault(old, dk)
	want := serializeVault(old)
	got, err := vaultBlob(v, dk, "vblobbytes", "any passphrase")
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, want) {
		t.Fatalf("vaultBlob changed the stored bytes:\n got %s\nwant %s", got, want)
	}
	if v.Sig != old.Sig {
		t.Fatalf("vaultBlob left Sig %q on the caller's vault, want %q", v.Sig, old.Sig)
	}
	if !bytes.Equal(mustVaultBlob(v, dk, "vblobbytes", "any passphrase"), want) {
		t.Fatal("mustVaultBlob's bytes differ from vaultBlob's")
	}

	const name, pass = "vblobbytes", "horse battery staple correct"
	base := newHTTPStore(t)
	oneBlob := func(label string) string {
		t.Helper()
		head := readHead(base, name, pass)
		v, isV := parseVault(getHeadBlob(base, head))
		if !isV {
			t.Fatalf("%s: the head is not a vault", label)
		}
		if rec := getRef(base, v.RecoveryRef); rec != head {
			t.Fatalf("%s: the head names %s and the recovery ref %s: one publish made two blobs", label, short(head), short(rec))
		}
		return head
	}
	createVault(base, name, pass)
	first := oneBlob("create")
	vaultBlobSave(t, base, name, pass, "one")
	if oneBlob("a save") == first {
		t.Fatal("the save published no new head")
	}
}
