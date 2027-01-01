package main

import (
	"bytes"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

// NWP-20261227-24: the sign-in step that stages a switched-on profile's portable key-root through roamd's stageroot
// (portable_stage.go, docs/portable-keys.md §7.2). Every test has its own profile; portRootStage is a recorder, and
// fido2KeyAssertFn fails the test if anything calls it: a sign-in never asserts over USB from this step.

type portStageCall struct{ UID, Line5 string }

// portStageRecorder replaces portRootStage with a recorder that answers reply, and stubs the USB assertion to fail.
func portStageRecorder(t *testing.T, reply string) *[]portStageCall {
	t.Helper()
	calls := &[]portStageCall{}
	orig := portRootStage
	t.Cleanup(func() { portRootStage = orig })
	portRootStage = func(dest, uid, line5 string) string {
		*calls = append(*calls, portStageCall{uid, line5})
		return reply
	}
	adoptStub(t, func(credID, salt []byte, uv bool) ([]byte, error) {
		t.Errorf("fido2KeyAssertFn was called during a sign-in stage (CredID %d bytes)", len(credID))
		return nil, errors.New("no assertion at sign-in")
	})
	return calls
}

// portStageCapture runs fn with os.Stderr sent to a file under t.TempDir and returns what it wrote.
func portStageCapture(t *testing.T, fn func()) string {
	t.Helper()
	f, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	prev := os.Stderr
	os.Stderr = f
	func() {
		defer func() { os.Stderr = prev }()
		fn()
	}()
	b, err := os.ReadFile(f.Name())
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

// portStageProfile creates a profile (a passphrase slot) and, when change is not nil, publishes its head with change
// applied. It returns the verified stored head and the DK.
func portStageProfile(t *testing.T, base, name, pass string, change func(v *vault, dk []byte)) (*vault, []byte) {
	t.Helper()
	if createVault(base, name, pass) == "" {
		t.Fatal("createVault returned no recovery phrase")
	}
	dk := resolveDK(base, name, pass, nil)
	if dk == nil {
		t.Fatal("control failed: the passphrase does not open the vault")
	}
	if change == nil {
		return portRootHead(t, base, name, pass, dk), dk
	}
	return portRootPublish(t, base, name, pass, dk, func(v *vault) { change(v, dk) }), dk
}

// portStageDKOnly seals a fresh key-root DK-only, with the switch set to on.
func portStageDKOnly(t *testing.T, on bool) func(v *vault, dk []byte) {
	return func(v *vault, dk []byte) {
		root, gen, err := portRootMake()
		if err != nil {
			t.Fatal(err)
		}
		if err := portRootSeal(v, dk, root, gen, nil); err != nil {
			t.Fatalf("portRootSeal: %v", err)
		}
		v.PortRoot.On = on
	}
}

var portStageLine5 = regexp.MustCompile(`^[0-9a-f]{16}:[0-9a-f]{64}$`)

// T1: a switched-on DK-only profile is staged once, for the session's uid, with a fresh generation and its own root.
func TestPortRootSignInStagesDKOnly(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass = "portstaget1", "portstage t1 passphrase"
	v, _ := portStageProfile(t, base, name, pass, portStageDKOnly(t, true))
	dk := openVaultDKSE(v, name, pass, nil)
	calls := portStageRecorder(t, "OK")
	log := portStageCapture(t, func() { stagePortRootAtSignIn(t.TempDir(), "11", v, dk) })
	if len(*calls) != 1 {
		t.Fatalf("stageroot called %d times, want 1", len(*calls))
	}
	c := (*calls)[0]
	if c.UID != "11" {
		t.Fatalf("stageroot uid = %q, want 11", c.UID)
	}
	if !portStageLine5.MatchString(c.Line5) {
		t.Fatalf("line 5 is not <16 hex>:<64 hex> (%d chars)", len(c.Line5))
	}
	want, _, err := portRootOpen(v, dk, nil)
	if err != nil {
		t.Fatal(err)
	}
	if c.Line5[17:] != hex.EncodeToString(want) {
		t.Fatal("line 5 carries another key-root than the profile's envelope")
	}
	if log != "[logind] portable keys user 11: staged\n" {
		t.Fatalf("log = %q, want one staged line", log)
	}
	// A second sign-in gets another generation.
	stagePortRootAtSignIn(t.TempDir(), "11", v, dk)
	if len(*calls) != 2 || (*calls)[1].Line5[:16] == c.Line5[:16] {
		t.Fatal("a second sign-in reused the session generation")
	}
}

// T2: the switch off, no field, and no head: no stageroot and no log line.
func TestPortRootSignInOffOrAbsent(t *testing.T) {
	base, _ := adoptSetup(t)
	const offName, offPass = "portstaget2off", "portstage t2 off passphrase"
	const noName, noPass = "portstaget2none", "portstage t2 none passphrase"
	off, _ := portStageProfile(t, base, offName, offPass, portStageDKOnly(t, false))
	none, _ := portStageProfile(t, base, noName, noPass, nil)
	if off.PortRoot == nil || off.PortRoot.On || off.PortRoot.DK == "" || none.PortRoot != nil {
		t.Fatal("control failed: the fixtures are not an off envelope and a head without the field")
	}
	calls := portStageRecorder(t, "OK")
	log := portStageCapture(t, func() {
		stagePortRootAtSignIn(t.TempDir(), "12", off, openVaultDKSE(off, offName, offPass, nil))
		stagePortRootAtSignIn(t.TempDir(), "12", none, openVaultDKSE(none, noName, noPass, nil))
		stagePortRootAtSignIn(t.TempDir(), "12", nil, nil)
	})
	if len(*calls) != 0 || log != "" {
		t.Fatalf("an off or absent key-root: %d stageroot call(s), log %q; want none", len(*calls), log)
	}
}

// T3: a profile whose key-root is sealed for two security keys (the matching one second, neither a login slot, as
// answer 16 allows) is staged with this session's hmac; with no hmac, a short one or a wrong one it is nokey, and
// nothing asserts over USB.
func TestPortRootSignInKeyRecord(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass = "portstaget3", "portstage t3 passphrase"
	k1, k2 := portRootKeyFor(t, "t3-other", false), portRootKeyFor(t, "t3-session", true)
	var root []byte
	v, _ := portStageProfile(t, base, name, pass, func(v *vault, dk []byte) {
		r, gen, err := portRootMake()
		if err != nil {
			t.Fatal(err)
		}
		root = r
		if err := portRootSeal(v, dk, r, gen, []portRootKeyIn{k1, k2}); err != nil {
			t.Fatalf("portRootSeal: %v", err)
		}
		v.PortRoot.On = true
	})
	if len(v.PortRoot.Keys) != 2 || v.PortRoot.DK != "" {
		t.Fatal("control failed: the head does not hold exactly two key records")
	}
	dk := openVaultDKSE(v, name, pass, nil)
	calls := portStageRecorder(t, "OK")
	for _, tc := range []struct {
		what, hmac, want string
	}{
		{"the session's key", hex.EncodeToString(k2.HMAC), "staged"},
		{"no hmac", "", "nokey"},
		{"a wrong hmac", hex.EncodeToString(adoptRandom(t, fido2HMACLen)), "nokey"},
		{"a short hmac", hex.EncodeToString(k2.HMAC[:fido2HMACLen/2]), "nokey"},
		{"a long hmac", hex.EncodeToString(append(append([]byte{}, k2.HMAC...), 1)), "nokey"},
	} {
		*calls = nil
		t.Setenv("NOWHERE_FIDO2_HMAC", tc.hmac)
		log := portStageCapture(t, func() { stagePortRootAtSignIn(t.TempDir(), "13", v, dk) })
		if log != "[logind] portable keys user 13: "+tc.want+"\n" {
			t.Fatalf("%s: log = %q, want %s", tc.what, log, tc.want)
		}
		if tc.want == "staged" {
			if len(*calls) != 1 || (*calls)[0].Line5[17:] != hex.EncodeToString(root) {
				t.Fatalf("%s: %d stageroot call(s), or another key-root; want one with the sealed root", tc.what, len(*calls))
			}
		} else if len(*calls) != 0 {
			t.Fatalf("%s: stageroot called %d times, want 0", tc.what, len(*calls))
		}
	}
}

// T4: the worker's replies map to fixed codes; ERR-NOTMPFS is notmpfs, never staged; every refusal returns to the
// caller, which goes on with the sign-in.
func TestPortRootSignInReplies(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass = "portstaget4", "portstage t4 passphrase"
	v, _ := portStageProfile(t, base, name, pass, portStageDKOnly(t, true))
	dk := openVaultDKSE(v, name, pass, nil)
	for _, tc := range []struct{ reply, want string }{
		{"ERR-NOTMPFS", "notmpfs"},
		{"ERR-NOTMPFS\n", "notmpfs"},
		{"ERR-BUSY", "refused"},
		{"ERR-WRITE", "refused"},
		{"ERR-KEY", "refused"},
		{"ERR-UID", "refused"},
		{"ERR-GUARD", "refused"},
		{"", "refused"},
		{"OK\n", "staged"},
	} {
		calls := portStageRecorder(t, tc.reply)
		wentOn := false
		log := portStageCapture(t, func() {
			stagePortRootAtSignIn(t.TempDir(), "14", v, dk)
			wentOn = true
		})
		if !wentOn || len(*calls) != 1 {
			t.Fatalf("reply %q: the caller did not go on, or %d stageroot calls", tc.reply, len(*calls))
		}
		if log != "[logind] portable keys user 14: "+tc.want+"\n" {
			t.Fatalf("reply %q: log = %q, want %s", tc.reply, log, tc.want)
		}
	}
	// No session generation: refused, and nothing is staged.
	calls := portStageRecorder(t, "OK")
	orig := portRootSignInRand
	t.Cleanup(func() { portRootSignInRand = orig })
	portRootSignInRand = func([]byte) (int, error) { return 0, errors.New("no entropy") }
	log := portStageCapture(t, func() { stagePortRootAtSignIn(t.TempDir(), "14", v, dk) })
	if len(*calls) != 0 || log != "[logind] portable keys user 14: refused\n" {
		t.Fatalf("no generation: %d stageroot calls, log %q; want 0 and refused", len(*calls), log)
	}
}

// T5: a head whose Sig does not verify under the DK, and a passphrase that opens no DK, are unverified and stage nothing.
// NWP-20270108-12: an UNSIGNED head with the switch on is unverified too; an unsigned head without the field is silent.
func TestPortRootSignInUnverified(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass = "portstaget5", "portstage t5 passphrase"
	v, dk := portStageProfile(t, base, name, pass, portStageDKOnly(t, true))
	bad := portRootClone(t, v)
	bad.Sig = base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{5}, 32))
	if verifyVault(bad, dk) {
		t.Fatal("control failed: the forged Sig verifies")
	}
	if _, _, err := portRootOpen(bad, dk, nil); err != nil {
		t.Fatal("control failed: the envelope of the forged head does not open, so the mutant could not show")
	}
	calls := portStageRecorder(t, "OK")
	log := portStageCapture(t, func() {
		stagePortRootAtSignIn(t.TempDir(), "15", bad, openVaultDKSE(bad, name, pass, nil))
		other := portRootClone(t, v)
		stagePortRootAtSignIn(t.TempDir(), "15", other, openVaultDKSE(other, name, "portstage t5 another passphrase", nil))
	})
	want := "[logind] portable keys user 15: unverified\n"
	if len(*calls) != 0 || log != want+want {
		t.Fatalf("%d stageroot call(s), log %q; want none and two unverified lines", len(*calls), log)
	}
	unsigned := portRootClone(t, v)
	unsigned.Sig = ""
	bare := portRootClone(t, unsigned)
	bare.PortRoot = nil
	log = portStageCapture(t, func() {
		stagePortRootAtSignIn(t.TempDir(), "15", unsigned, openVaultDKSE(unsigned, name, pass, nil))
	})
	if len(*calls) != 0 || log != want {
		t.Fatalf("unsigned, switch on: %d stageroot call(s), log %q; want none and one unverified line", len(*calls), log)
	}
	log = portStageCapture(t, func() {
		stagePortRootAtSignIn(t.TempDir(), "15", bare, openVaultDKSE(bare, name, pass, nil))
	})
	if len(*calls) != 0 || log != "" {
		t.Fatalf("unsigned, no field: %d stageroot call(s), log %q; want none", len(*calls), log)
	}
}

// T6: the log carries no hex run of 16 or more (generation, root), no profile name and no CredID.
func TestPortRootSignInNoSecretInLog(t *testing.T) {
	base, _ := adoptSetup(t)
	const dkName, dkPass = "portstaget6dk", "portstage t6 dk passphrase"
	const kName, kPass = "portstaget6key", "portstage t6 key passphrase"
	dkv, _ := portStageProfile(t, base, dkName, dkPass, portStageDKOnly(t, true))
	k := portRootKeyFor(t, "t6-key", true)
	kv, _ := portStageProfile(t, base, kName, kPass, func(v *vault, dk []byte) {
		r, gen, _ := portRootMake()
		if err := portRootSeal(v, dk, r, gen, []portRootKeyIn{k}); err != nil {
			t.Fatal(err)
		}
		v.PortRoot.On = true
	})
	calls := portStageRecorder(t, "OK")
	t.Setenv("NOWHERE_FIDO2_HMAC", hex.EncodeToString(k.HMAC))
	log := portStageCapture(t, func() {
		stagePortRootAtSignIn(t.TempDir(), "16", dkv, openVaultDKSE(dkv, dkName, dkPass, nil))
		stagePortRootAtSignIn(t.TempDir(), "16", kv, openVaultDKSE(kv, kName, kPass, nil))
	})
	if len(*calls) != 2 {
		t.Fatalf("control failed: %d stageroot calls, want 2", len(*calls))
	}
	if run := regexp.MustCompile(`[0-9a-fA-F]{16,}`).FindString(log); run != "" {
		t.Fatalf("the log holds a %d-char hex run", len(run))
	}
	for _, c := range *calls {
		gen, root, _ := strings.Cut(c.Line5, ":")
		if strings.Contains(log, gen) || strings.Contains(log, root) {
			t.Fatal("the log holds the generation or the key-root")
		}
	}
	for _, s := range []string{dkName, kName, k.Info.CredID, kv.PortRoot.Keys[0].CredID, hex.EncodeToString(k.HMAC)} {
		if strings.Contains(log, s) {
			t.Fatal("the log holds a profile name, a CredID or the hmac")
		}
	}
	if strings.Count(log, "\n") != 2 {
		t.Fatalf("log = %d lines, want 2", strings.Count(log, "\n"))
	}
}

// NWP-20270108-12: a signed head whose switch was turned off, or whose port_root was removed, without a new signature
// is unverified, never silent; the same head unaltered is staged once.
func TestPortRootSignInSwitchAltered(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass = "portstageswitch", "portstage switch passphrase"
	v, _ := portStageProfile(t, base, name, pass, portStageDKOnly(t, true))
	dk := openVaultDKSE(v, name, pass, nil)
	off, gone := portRootClone(t, v), portRootClone(t, v)
	off.PortRoot.On = false
	gone.PortRoot = nil
	if !v.PortRoot.On || off.Sig != v.Sig || gone.Sig != v.Sig || v.Sig == "" {
		t.Fatal("control failed: the clones do not carry the signature of the switched-on head")
	}
	for _, tc := range []struct {
		what  string
		v     *vault
		want  string
		calls int
	}{
		{"unaltered", v, "staged", 1},
		{"switch turned off", off, "unverified", 0},
		{"port_root removed", gone, "unverified", 0},
	} {
		calls := portStageRecorder(t, "OK")
		log := portStageCapture(t, func() { stagePortRootAtSignIn(t.TempDir(), "17", tc.v, dk) })
		if len(*calls) != tc.calls || log != "[logind] portable keys user 17: "+tc.want+"\n" {
			t.Errorf("%s: %d stageroot call(s), log %q; want %d and one %s line", tc.what, len(*calls), log, tc.calls, tc.want)
		}
	}
}

// NWP-20270108-12: with no key nothing in the vault can be verified, so a nil key is unverified whatever the switch
// says, even for a vault signed under the key derived from nil, which anybody can make.
func TestPortRootSignInNoKey(t *testing.T) {
	base, _ := adoptSetup(t)
	const name, pass = "portstagenokey", "portstage nokey passphrase"
	on, _ := portStageProfile(t, base, name, pass, portStageDKOnly(t, true))
	off := portRootClone(t, on)
	off.PortRoot.On = false
	nilSigned := portRootClone(t, on)
	signVault(nilSigned, nil)
	if !verifyVault(nilSigned, nil) {
		t.Fatal("control failed: the vault signed under a nil key does not verify under it")
	}
	for _, tc := range []struct {
		what string
		v    *vault
	}{{"switch on", on}, {"switch off", off}, {"signed under a nil key", nilSigned}} {
		calls := portStageRecorder(t, "OK")
		log := portStageCapture(t, func() { stagePortRootAtSignIn(t.TempDir(), "18", tc.v, nil) })
		if len(*calls) != 0 || log != "[logind] portable keys user 18: unverified\n" {
			t.Errorf("%s: %d stageroot call(s), log %q; want none and one unverified line", tc.what, len(*calls), log)
		}
	}
}

// NWP-20270108-12: the stage uses the key the sign-in opened; portable_stage.go names no function that opens a vault or
// derives its key. PORTROOT_STAGE_SRC names the source to read (the mutation run points it at its copy); unset,
// portable_stage.go.
func TestPortRootSignInNoSecondOpen(t *testing.T) {
	src := "portable_stage.go"
	if p := os.Getenv("PORTROOT_STAGE_SRC"); p != "" {
		src = p
	}
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, src, nil, parser.SkipObjectResolution)
	if err != nil {
		t.Fatalf("parse %s: %v", src, err)
	}
	stage := false
	ast.Inspect(f, func(n ast.Node) bool {
		id, ok := n.(*ast.Ident)
		if !ok {
			return true
		}
		switch id.Name {
		case "stagePortRootAtSignIn":
			stage = true
		case "openVaultDKSE", "openVaultDK", "kekSE":
			t.Errorf("%s line %d uses %s: the stage must take the key the sign-in opened", src, fset.Position(id.Pos()).Line, id.Name)
		}
		return true
	})
	if !stage {
		t.Fatalf("control failed: %s does not hold stagePortRootAtSignIn", src)
	}
}

// portStageKeptKey returns the variable that a vaultLocked call's closure assigns openVaultDKSE's key to and returns,
// or "" when the closure does not keep the key.
func portStageKeptKey(c *ast.CallExpr) string {
	if len(c.Args) != 2 {
		return ""
	}
	fl, ok := c.Args[1].(*ast.FuncLit)
	if !ok || len(fl.Body.List) != 2 {
		return ""
	}
	as, ok := fl.Body.List[0].(*ast.AssignStmt)
	if !ok || as.Tok != token.ASSIGN || len(as.Lhs) != 1 || len(as.Rhs) != 1 {
		return ""
	}
	ret, ok := fl.Body.List[1].(*ast.ReturnStmt)
	if !ok || len(ret.Results) != 1 {
		return ""
	}
	key, ok := as.Lhs[0].(*ast.Ident)
	if !ok {
		return ""
	}
	open, ok := as.Rhs[0].(*ast.CallExpr)
	if !ok {
		return ""
	}
	fn, _ := open.Fun.(*ast.Ident)
	back, _ := ret.Results[0].(*ast.Ident)
	if fn == nil || fn.Name != "openVaultDKSE" || back == nil || back.Name != key.Name {
		return ""
	}
	return key.Name
}

// T7: handleRoamIn calls stagePortRootAtSignIn exactly once, with the head it holds and the key that its vaultLocked
// check assigned, after the stored
// profile's stashRoamInPIN and before both OK reply lines. PORTROOT_WIRED_SRC names the source to read (the mutation
// run points it at its main.go copy); unset, main.go.
func TestPortRootSignInWired(t *testing.T) {
	src := "main.go"
	if p := os.Getenv("PORTROOT_WIRED_SRC"); p != "" {
		src = p
	}
	fset := token.NewFileSet()
	f, err := parser.ParseFile(fset, src, nil, parser.SkipObjectResolution)
	if err != nil {
		t.Fatalf("parse %s: %v", src, err)
	}
	var fn *ast.FuncDecl
	for _, d := range f.Decls {
		if fd, ok := d.(*ast.FuncDecl); ok && fd.Recv == nil && fd.Name.Name == "handleRoamIn" {
			fn = fd
		}
	}
	if fn == nil {
		t.Fatalf("%s: no handleRoamIn", src)
	}
	var stage, stash []*ast.CallExpr
	var kept []string // the variable each vaultLocked closure assigns from openVaultDKSE and returns
	var replies []token.Pos
	ast.Inspect(fn.Body, func(n ast.Node) bool {
		c, ok := n.(*ast.CallExpr)
		if !ok {
			return true
		}
		switch fun := c.Fun.(type) {
		case *ast.Ident:
			switch fun.Name {
			case "stagePortRootAtSignIn":
				stage = append(stage, c)
			case "vaultLocked":
				kept = append(kept, portStageKeptKey(c))
			case "stashRoamInPIN":
				if len(c.Args) > 1 {
					if l, ok := c.Args[1].(*ast.BasicLit); ok && l.Value == `"s3"` {
						stash = append(stash, c)
					}
				}
			}
		case *ast.SelectorExpr:
			if x, ok := fun.X.(*ast.Ident); ok && x.Name == "fmt" && fun.Sel.Name == "Fprintf" && len(c.Args) > 1 {
				if conn, ok := c.Args[0].(*ast.Ident); ok && conn.Name == "conn" {
					if l, ok := c.Args[1].(*ast.BasicLit); ok {
						if s, err := strconv.Unquote(l.Value); err == nil && (s == "%s\n" || s == "%s RECOVERY %s\n") {
							replies = append(replies, c.Pos())
						}
					}
				}
			}
		}
		return true
	})
	if len(stage) != 1 {
		t.Fatalf("handleRoamIn calls stagePortRootAtSignIn %d times, want exactly 1", len(stage))
	}
	if len(stash) != 1 {
		t.Fatalf("control failed: handleRoamIn has %d stashRoamInPIN(dest, \"s3\", ...) calls, want 1", len(stash))
	}
	var args []string
	for _, a := range stage[0].Args {
		id, ok := a.(*ast.Ident)
		if !ok {
			t.Fatal("stagePortRootAtSignIn takes a non-identifier argument")
		}
		args = append(args, id.Name)
	}
	if len(kept) != 1 || kept[0] == "" {
		t.Fatalf("handleRoamIn's vaultLocked closures keep the key they open in %q, want one variable", kept)
	}
	if got, want := strings.Join(args, ", "), "dest, uid, headVault, "+kept[0]; got != want {
		t.Fatalf("stagePortRootAtSignIn(%s), want (%s)", got, want)
	}
	at := stage[0].Pos()
	if at < stash[0].End() {
		t.Fatalf("stagePortRootAtSignIn (line %d) runs before the stored profile's stashRoamInPIN (line %d)",
			fset.Position(at).Line, fset.Position(stash[0].Pos()).Line)
	}
	after := 0
	for _, r := range replies {
		if r > at {
			after++
		}
	}
	if after < 2 {
		t.Fatalf("stagePortRootAtSignIn (line %d) is not before both stored-profile OK reply lines (%d after it)",
			fset.Position(at).Line, after)
	}
}
