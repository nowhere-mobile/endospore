package main

import (
	"errors"
	"strings"
	"sync"
	"testing"
)

// NWP-20261017-31, backlog row "A publish refused at the flush withholds only the head pointer; the recovery ref
// and the account head's keyslots in the same batch still land". capFlush refuses a pointer only when ITS OWN
// key fails the stale check, so a vault head another process moved between the in-bracket read and the flush
// was refused while the recovery ref from the stale basis, beside it in the batch, still landed. The recovery
// ref is now armed at its own in-bracket value (capHoldRecovery), so the two refuse together.

const (
	movedHead     = "cd"
	movedRecovery = "ef"
)

// recoveryArmEdit is a vault edit that buffers a new head and recovery ref the way SET-PIN and a key enrol do:
// it reads inside the bracket (capReadVaultForEdit), then publishes.
func recoveryArmEdit(name, pass string, dk []byte) capVerdict {
	return capWrite(name, pass, dk, func() {
		v, err := capReadVaultForEdit("s3", "test edit", name, pass, dk, true)
		if err != nil {
			panic(err)
		}
		publishSessionVaultIn("s3", name, pass, v, dk)
	})
}

// moveBothAtFlush moves (name, pass)'s head AND recovery ref in the store as the flush starts uploading, as a
// publish from another process would. Either may be left alone with "".
func moveBothAtFlush(objs map[string][]byte, mu *sync.Mutex, name, pass, rref string, moveHead, moveRec bool) {
	wref, _ := headWriteRef(name, pass)
	var once sync.Once
	capStorePutHook = func(key string, _ []byte) error {
		if strings.HasPrefix(key, "blob/") {
			once.Do(func() {
				mu.Lock()
				if moveHead {
					objs["ref/"+wref] = []byte(strings.Repeat(movedHead, 32))
				}
				if moveRec {
					objs["ref/"+rref] = []byte(strings.Repeat(movedRecovery, 32))
				}
				mu.Unlock()
			})
		}
		return nil
	}
}

func recoveryArmProfile(t *testing.T, name, pass string) (v *vault, dk []byte, objs map[string][]byte, mu *sync.Mutex) {
	t.Helper()
	objs, mu = capLockEnv(t)
	t.Cleanup(clearStaleHit)
	t.Cleanup(func() { capStorePutHook = nil })
	v, dk = sessionVaultForTest(t, name, pass)
	return v, dk, objs, mu
}

func storeRef(objs map[string][]byte, mu *sync.Mutex, ref string) string {
	mu.Lock()
	defer mu.Unlock()
	return strings.TrimSpace(string(objs["ref/"+ref]))
}

// The row's closing test: another process moves the vault head and the recovery ref after the in-bracket read;
// nothing of the batch lands and the verdict is stale.
func TestRecoveryRefArm_MovedHeadLandsNoPointerOfTheBatch(t *testing.T) {
	name, pass := "recarmmoved", "a head moved at the flush"
	v, dk, objs, mu := recoveryArmProfile(t, name, pass)
	wref, _ := headWriteRef(name, pass)
	moveBothAtFlush(objs, mu, name, pass, v.RecoveryRef, true, true)

	vd := recoveryArmEdit(name, pass, dk)

	if !vd.StaleHit {
		t.Error("the verdict is not stale: the caller would report success over a refused batch")
	}
	if got := storeRef(objs, mu, v.RecoveryRef); got != strings.Repeat(movedRecovery, 32) {
		t.Errorf("the recovery ref landed from the stale basis: store holds %q", got)
	}
	if got := storeRef(objs, mu, wref); got != strings.Repeat(movedHead, 32) {
		t.Errorf("the vault head landed over the one the other process published: store holds %q", got)
	}
}

// Control: nothing moved -> both land, on the same blob, and the verdict is clean.
func TestRecoveryRefArm_NothingMovedLandsBoth(t *testing.T) {
	name, pass := "recarmcontrol", "nothing moves"
	v, dk, _, _ := recoveryArmProfile(t, name, pass)

	vd := recoveryArmEdit(name, pass, dk)

	if vd.Refused() {
		t.Fatalf("a flush with nothing moved was refused: %+v", vd)
	}
	_, head, rec := headAndRecovery(t, name, pass)
	if rec != head {
		t.Errorf("the recovery ref names %s while the head names %s", short(rec), short(head))
	}
	if nv, err := readSessionVault("s3", name, pass); err != nil || nv.Version != v.Version+1 {
		t.Errorf("the edit did not land (err %v)", err)
	}
}

// Drift control: a profile whose stored recovery ref differs from its head -- an older publisher left it so --
// and nothing moves during the flush publishes both and is not stale. Arming the recovery ref at the HEAD's
// value would refuse it forever.
func TestRecoveryRefArm_DriftedRecoveryRefStillPublishes(t *testing.T) {
	name, pass := "recarmdrift", "a drifted recovery ref"
	v, dk, objs, mu := recoveryArmProfile(t, name, pass)
	drift := strings.Repeat("ab", 32)
	mu.Lock()
	objs["ref/"+v.RecoveryRef] = []byte(drift)
	mu.Unlock()
	capReadCache = map[string]capEntry{}

	vd := recoveryArmEdit(name, pass, dk)

	if vd.Refused() {
		t.Fatalf("a drifted recovery ref (nothing moved) was refused: %+v", vd)
	}
	_, head, rec := headAndRecovery(t, name, pass)
	if rec != head || rec == drift {
		t.Errorf("the recovery ref was not republished: names %s, head %s", short(rec), short(head))
	}
}

// A publisher that read the vault BEFORE its bracket (a tie, a rotation: capHoldHead) arms the recovery ref at
// the value it read, not at whatever the store holds when the bracket opens: another process publishing in
// between must refuse it. Driven through capHoldRecovery alone, because capHoldHead's early re-read refuses the
// same case first and would hide an arm taken at the wrong value.
func TestRecoveryRefArm_HeldAtTheValueReadNotTheValueNow(t *testing.T) {
	name, pass := "recarmheld", "read before the bracket"
	v, dk, objs, mu := recoveryArmProfile(t, name, pass)
	hd, _, ok := readVaultHead("s3", name, pass)
	hd.readRecoveryRef("s3", v)
	if !ok || hd.rref != v.RecoveryRef {
		t.Fatalf("readVaultHead did not read the recovery ref (ok %v, rref %q)", ok, hd.rref)
	}
	mu.Lock()
	objs["ref/"+v.RecoveryRef] = []byte(strings.Repeat(movedRecovery, 32)) // another process publishes meanwhile
	mu.Unlock()
	capReadCache = map[string]capEntry{}

	vd := capWrite(name, pass, dk, func() {
		capHoldRecovery("test hold", hd)
		cur, err := readSessionVault("s3", name, pass)
		if err != nil {
			panic(err)
		}
		publishSessionVaultIn("s3", name, pass, cur, dk)
	})

	if !vd.StaleHit {
		t.Error("the recovery ref landed over a publish made after it was read")
	}
	if got := storeRef(objs, mu, v.RecoveryRef); got != strings.Repeat(movedRecovery, 32) {
		t.Errorf("the recovery ref was overwritten: store holds %q", got)
	}
}

// NWP-20270108-02: the recovery address is read from an OPENED vault only (docs/rotating-head-names-design.md §5.5,
// rule F2), by readRecoveryRef in each of the five publishers that arm it. recoveryArmPublishers drives each one.
// open runs the publisher with the key that opens the vault; shut with one that does not. rotateTo is the
// passphrase the profile answers to after a landed run, "" when it does not change.
var recoveryArmPublishers = []struct {
	what     string
	tied     bool
	rotateTo string
	open     func(name, pass string, dk []byte) error
	shut     func(name, pass string, dk []byte) error
}{
	{"rotation", true, "the passphrase after",
		func(name, pass string, _ []byte) error {
			_, err := rotateVault("s3", name, pass, "the passphrase after", seA, true)
			return err
		},
		func(name, pass string, _ []byte) error {
			_, err := rotateVault("s3", name, pass, "the passphrase after", recoveryArmWrongChip, true)
			return err
		}},
	{"re-key step", true, "",
		func(name, pass string, _ []byte) error {
			_, err := largeScopeRekeyStep("s3", name, pass, seA, "#media")
			return err
		},
		func(name, pass string, _ []byte) error {
			_, err := largeScopeRekeyStep("s3", name, pass, recoveryArmWrongChip, "#media")
			return err
		}},
	{"tie", true, "", // of a tied profile, so that a wrong chip opens nothing: a tie runs again on one
		func(name, pass string, _ []byte) error { return sessionTie("s3", name, pass, seA) },
		func(name, pass string, _ []byte) error { return sessionTie("s3", name, pass, recoveryArmWrongChip) }},
	{"untie", true, "",
		func(name, pass string, _ []byte) error { return sessionUntie("s3", name, pass, seA) },
		func(name, pass string, _ []byte) error { return sessionUntie("s3", name, pass, recoveryArmWrongChip) }},
	{"in-bracket edit", false, "",
		func(name, pass string, dk []byte) error { return recoveryArmEditErr(name, pass, dk) },
		func(name, pass string, _ []byte) error { return recoveryArmEditErr(name, pass, make([]byte, 32)) }},
}

var recoveryArmWrongChip = []byte("phone-b-se-secret")

// recoveryArmEditErr is recoveryArmEdit for a caller whose read may be refused: that error, or the flush's refusal.
func recoveryArmEditErr(name, pass string, dk []byte) (err error) {
	vd := capWrite(name, pass, dk, func() {
		v, rerr := capReadVaultForEdit("s3", "test edit", name, pass, dk, true)
		if rerr != nil {
			err = rerr
			capAbort()
			return
		}
		publishSessionVaultIn("s3", name, pass, v, dk)
	})
	if err == nil && vd.Refused() {
		err = errors.New("refused at publish: the store did not accept the new head")
	}
	return err
}

// recoveryArmPublisherProfile is recoveryArmProfile, tied to seA's phone when asked, with every hook and the read
// cache as a fresh operation finds them.
func recoveryArmPublisherProfile(t *testing.T, name, pass string, tied bool) (v *vault, dk []byte, objs map[string][]byte, mu *sync.Mutex) {
	t.Helper()
	v, dk, objs, mu = recoveryArmProfile(t, name, pass)
	if tied {
		if err := sessionTie("s3", name, pass, seA); err != nil {
			t.Fatal(err)
		}
	}
	clearStaleHit()
	resetCapReadCache(t)
	return v, dk, objs, mu
}

// Only the recovery ref moves, at the flush: every publisher refuses, and the other phone's value stays there. The
// control beside it: with nothing moved, every publisher lands, so none of them forgot the read.
func TestRecoveryRefArm_EachPublisherArmsIt(t *testing.T) {
	for i, p := range recoveryArmPublishers {
		slug := string(rune('a' + i))
		t.Run(p.what+"/moved", func(t *testing.T) {
			name, pass := "recarmeach"+slug, "only the recovery ref moves "+slug
			v, dk, objs, mu := recoveryArmPublisherProfile(t, name, pass, p.tied)
			moveBothAtFlush(objs, mu, name, pass, v.RecoveryRef, false, true)

			err := p.open(name, pass, dk)

			if err == nil || !strings.Contains(err.Error(), "refused") {
				t.Errorf("the verdict = %v, want a refusal", err)
			}
			if got := storeRef(objs, mu, v.RecoveryRef); got != strings.Repeat(movedRecovery, 32) {
				t.Errorf("the recovery ref landed over the other phone's: store holds %q", got)
			}
		})
		t.Run(p.what+"/not moved", func(t *testing.T) {
			name, pass := "recarmland"+slug, "nothing moves "+slug
			v, dk, objs, mu := recoveryArmPublisherProfile(t, name, pass, p.tied)
			before := storeRef(objs, mu, v.RecoveryRef)

			if err := p.open(name, pass, dk); err != nil {
				t.Fatalf("with nothing moved: %v", err)
			}

			if p.rotateTo != "" {
				pass = p.rotateTo
			}
			_, head, rec := headAndRecovery(t, name, pass)
			if rec != head || rec == before {
				t.Errorf("the recovery ref names %s, the head %s, and it was %s before", short(rec), short(head), short(before))
			}
		})
	}
}

// A publisher that never read the recovery address is refused, whatever it would have written: an unread address
// must not pass for "no recovery ref to guard".
func TestRecoveryRefArm_NotReadIsRefused(t *testing.T) {
	name, pass := "recarmunread", "the address was never read"
	v, dk, objs, mu := recoveryArmProfile(t, name, pass)
	hd, _, ok := readVaultHead("s3", name, pass)
	if !ok || hd.rread || hd.rref != "" {
		t.Fatalf("readVaultHead read the recovery address of a vault nobody opened (ok %v, %+v)", ok, hd)
	}
	snap := func() map[string]string {
		mu.Lock()
		defer mu.Unlock()
		m := map[string]string{}
		for k, b := range objs {
			m[k] = string(b)
		}
		return m
	}
	before := snap()

	held := true
	var vd capVerdict
	line := captureStderr(t, func() {
		vd = capWrite(name, pass, dk, func() {
			if held = capHoldHead("s3", "test hold", hd); !held {
				capAbort()
				return
			}
			publishSessionVaultIn("s3", name, pass, v, dk)
		})
	})

	if held {
		t.Error("capHoldHead accepted a head whose recovery address was never read")
	}
	if !vd.StaleHit {
		t.Error("the bracket's verdict is not stale: the caller would report success")
	}
	after := snap()
	for k, b := range after {
		if was, had := before[k]; !had || was != b {
			t.Errorf("the refused publish wrote %s", k)
		}
	}
	if len(after) != len(before) {
		t.Errorf("the store went from %d objects to %d", len(before), len(after))
	}
	if !strings.Contains(line, "test hold: refused -- the recovery address was not read, and nothing was written.") {
		t.Errorf("the refusal line does not say what happened: %q", line)
	}
	if strings.Contains(line, "moved") || strings.Contains(line, short(hd.val)) || strings.Contains(line, short(hd.wref)) {
		t.Errorf("the refusal line names a head or a move: %q", line)
	}
}

// An address that was read and is empty is no refusal: a scope vault names no recovery ref, and under
// NOWHERE_MULTIDEVICE the ref is not guarded.
func TestRecoveryRefArm_ReadAndEmptyIsHeld(t *testing.T) {
	name, pass := "recarmempty", "read and nothing there"
	v, dk, _, _ := recoveryArmProfile(t, name, pass)
	hd, _, _ := readVaultHead("s3", name, pass)
	none, multi := hd, hd
	none.readRecoveryRef("s3", &vault{})
	t.Setenv("NOWHERE_MULTIDEVICE", "1")
	multi.readRecoveryRef("s3", v)
	t.Setenv("NOWHERE_MULTIDEVICE", "")
	for what, h := range map[string]vaultHead{"no recovery ref": none, "multi-device": multi} {
		if !h.rread || h.rref != "" || h.rold != "" {
			t.Errorf("%s: rread %v, rref %q, rold %q; want read, and nothing to guard", what, h.rread, h.rref, h.rold)
		}
		held := false
		vd := capWrite(name, pass, dk, func() { held = capHoldHead("s3", "test hold", h) })
		if !held || vd.Refused() {
			t.Errorf("%s: refused (held %v, %+v)", what, held, vd)
		}
	}
}

// A key that does not open the vault never makes the agent ask the store for the recovery ref: under a sealed
// header there is no address to read yet. Control: the run whose key opens it does ask.
func TestRecoveryRefArm_NotReadBeforeTheOpen(t *testing.T) {
	for i, p := range recoveryArmPublishers {
		slug := string(rune('a' + i))
		t.Run(p.what, func(t *testing.T) {
			name, pass := "recarmopen"+slug, "opened before it is read "+slug
			v, dk, _, _ := recoveryArmPublisherProfile(t, name, pass, p.tied)
			key := "ref/" + v.RecoveryRef

			err := p.shut(name, pass, dk)

			if err == nil {
				t.Fatal("a key that does not open the vault published it")
			}
			if strings.Contains(err.Error(), "refused at publish") {
				t.Errorf("it failed at the publish, not at the open: %v", err)
			}
			if wref, _ := headWriteRef(name, pass); !capReadHas("ref/" + wref) {
				t.Fatal("the cache shows no read of the head: this test cannot see what the store was asked")
			}
			if capReadHas(key) {
				t.Error("the store was asked for the recovery ref of a vault that never opened")
			}
			if err := p.open(name, pass, dk); err != nil {
				t.Fatalf("control: %v", err)
			}
			if !capReadHas(key) {
				t.Error("control: a run that opened the vault never asked for the recovery ref")
			}
		})
	}
}

// The recovery ref is read after the open, so after a rival save that lands through rotateAfterRead: its recovery
// value agrees with the store, and the HEAD's value alone must still refuse every attempt.
func TestRecoveryRefArm_RotationRivalSaveStillRefused(t *testing.T) {
	name, pass, next := "recarmrival", "a rival saves each time", "the passphrase it never gets"
	v, dk, objs, mu := recoveryArmProfile(t, name, pass)
	saves := 0
	t.Cleanup(func() { rotateAfterRead = nil })
	rotateAfterRead = func() {
		saves++
		if vd := recoveryArmEdit(name, pass, dk); vd.Refused() {
			t.Errorf("the rival save %d was refused: %+v", saves, vd)
		}
	}

	_, err := rotateVault("s3", name, pass, next, nil, true)

	if !errors.Is(err, errRotateHeadMoved) {
		t.Errorf("the rotation = %v, want errRotateHeadMoved", err)
	}
	if saves != rotateHeadAttempts {
		t.Errorf("%d attempts, want %d", saves, rotateHeadAttempts)
	}
	nv, head, rec := headAndRecovery(t, name, pass)
	if nv.Version != v.Version+uint64(saves) || rec != head {
		t.Errorf("version %d, recovery %s, head %s: want the last rival save, version %d, at both", nv.Version,
			short(rec), short(head), v.Version+uint64(saves))
	}
	if got := storeRef(objs, mu, profileRefV2(name, next)); got != "" {
		t.Errorf("the refused rotation published a head under the new passphrase: %q", got)
	}
}
