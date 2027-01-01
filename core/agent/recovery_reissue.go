package main

import (
	"bufio"
	"bytes"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/tyler-smith/go-bip39"
)

// handleReissueRecovery answers REISSUE-RECOVERY ("REISSUE-RECOVERY\n<passphrase>\n"): a signed-in profile mints a
// replacement 12-word recovery code, and the old code stops working in the same operation. base is the store name
// handleLogin passes ("s3").
//
// NWP-20261216-09, backlog row "A signed-in profile has no way to mint a replacement 12-word recovery code". The
// decisions (docs/product-decisions.md): #24 of 2026-10-22 (the current passphrase plus every enrolled factor; the old
// code is revoked in the same seal), h53 #3 of 2026-11-02 (every enrolled factor = the passphrase plus one FRESH tap
// of ANY enrolled key; a tied profile adds nothing) and h57 #6 of 2026-11-04 (its own slice, on the same fresh tap).
// This is the agent half over USB-C. The NFC tap and the chooser button are later slices.
//
// Replies: OK RECOVERY <12 words> | ERR (the passphrase line did not arrive with its LF) | ERR-NOSESSION |
// ERR-NOTSTORED (a local or offline session) | ERR-PASS (not the session's passphrase) | ERR-TAP (a key-enrolled
// vault and no fresh tap that opens one of its fido2 slots) | ERR-STORE (the store refused the new head, or refused
// the tombstone of the old code after the new head landed, or the vault's security-key slots could not be read).
//
// ⚠ THE WORDS AND THE PASSPHRASE GO TO THE SOCKET ONLY. They are never logged, never put in the create-code memo
// (rememberCreatedCode) and never written to disk. Log lines name the profile with %q and nothing else.
//
// ⚠ THE RESIDUAL OF A REFUSED TOMBSTONE. The new head and the old code's tombstone are two store operations: the
// head is published in one cap bracket (publishKeyslotVault), the tombstone after it (delRef). When the tombstone
// is refused the new head has landed but the old ref still resolves the head it pointed at before. That head's
// recovery slot is the old one, so until a retry the old words still open that older vault. The reply is ERR-STORE,
// not OK, so the chooser shows no words and the user retries. The head now names the ref of the code the refused
// attempt minted, so a retry tombstones that one from the head, and the older one from reissueRefused, a list held
// in memory only. A daemon restart or a power-off between the refusal and the retry loses that list: the older ref
// is then named by nothing and keeps resolving its last head, and the old words keep opening that older vault.
func handleReissueRecovery(conn net.Conn, r *bufio.Reader, dest, base string) {
	line, err := r.ReadString('\n')
	if err != nil {
		fmt.Fprint(os.Stderr, "[logind] reissue-recovery: refused -- the passphrase line did not arrive\n")
		fmt.Fprint(conn, "ERR\n")
		return
	}
	pass := strings.TrimRight(line, "\r\n")
	nm, ps, ud := readRoamSession(dest)
	if nm == "" || ud == "" {
		fmt.Fprint(conn, "ERR-NOSESSION\n")
		return
	}
	if isLocalSession(dest) || isOfflineSession(dest) {
		fmt.Fprint(conn, "ERR-NOTSTORED\n") // only a real stored profile has a recovery code to replace
		return
	}
	if subtle.ConstantTimeCompare([]byte(pass), []byte(ps)) != 1 {
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: refused -- not the session's passphrase\n", nm)
		fmt.Fprint(conn, "ERR-PASS\n")
		return
	}
	// The worker's 90s bound + the paid vault write's 120s + margin, as REMOVE-FIDO2-KEY (#744, NWP-20261116-05).
	conn.SetDeadline(time.Now().Add(220 * time.Second))
	var v *vault
	func() {
		defer func() { recover() }() // a store hiccup -> no vault -> ERR-STORE, not a crash
		if _, hv, isV := readVaultHead(base, nm, ps); isV {
			v = hv
		}
	}()
	if v == nil {
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: refused -- no vault head\n", nm)
		fmt.Fprint(conn, "ERR-STORE\n")
		return
	}
	se := seFromSession(dest)
	slots, err := fido2SlotsOf(v, nm, ps)
	if err != nil { // never the keyless path: the passphrase alone must not answer for a key that could not be seen
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery: refused -- %v\n", err) // names no profile
		fmt.Fprint(conn, "ERR-STORE\n")
		return
	}
	var tap []byte
	if len(slots) > 0 {
		tap = reissueFreshTap(dest, nm, ps, ud)
	}
	dk, err := reissueOpenDK(v, nm, ps, tap, se)
	if errors.Is(err, errFido2SlotsUnread) {
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery: refused -- %v\n", err) // names no profile
		fmt.Fprint(conn, "ERR-STORE\n")
		return
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: refused -- no fresh tap of an enrolled key\n", nm)
		fmt.Fprint(conn, "ERR-TAP\n")
		return
	}
	if dk == nil {
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: refused -- no slot of the head opens\n", nm)
		fmt.Fprint(conn, "ERR-STORE\n")
		return
	}
	if tap != nil {
		loadFido2HmacEnv(dest) // the daemon's own seals use the key just tapped from here on, as after REMOVE-FIDO2-KEY
	}
	words, refused, err := reissueRecoveryCode(base, nm, ps, dk, v.Sig != "", tap, se)
	switch {
	case err == nil:
	case errors.Is(err, errReissueTap):
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: refused -- the tap opens no fido2 slot of the current head\n", nm)
		fmt.Fprint(conn, "ERR-TAP\n")
		return
	case errors.Is(err, errReissueTombstone):
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery: %d old-code tombstone(s) refused after the new head landed\n", refused)
		fmt.Fprint(conn, "ERR-STORE\n")
		return
	default:
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: refused -- the store did not take the new code\n", nm)
		fmt.Fprint(conn, "ERR-STORE\n")
		return
	}
	fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: new code published, old code revoked\n", nm)
	fmt.Fprintf(conn, "OK RECOVERY %s\n", words)
}

// errReissueTap is the refusal of a key-enrolled vault with no fresh tap, or a tap that opens none of its fido2
// slots (h53 #3). errReissueTombstone is an old code's tombstone refused after the new head landed.
var (
	errReissueTap       = errors.New("no fresh tap of an enrolled key opens the vault")
	errReissueTombstone = errors.New("the old code's tombstone was refused")
)

// reissueFreshTap takes one fresh USB-C tap exactly as the REMOVE-FIDO2-KEY arm does: roamd's fido2adopt asserts the
// plugged key and rewrites .fido2hmac, and only a stash that MOVED after the call is the tap. The hmac cached at
// sign-in (.fido2hmac as it was, NOWHERE_FIDO2_HMAC) never answers for it. nil = no tap.
func reissueFreshTap(dest, nm, ps, ud string) []byte {
	stash := filepath.Join(dest, ".fido2hmac")
	var before time.Time // absent = the zero time, so any write moves past it
	if fi, err := os.Stat(stash); err == nil {
		before = fi.ModTime()
	}
	if out := adoptFido2Worker(dest, "fido2adopt", nm, ps, ud, readRoamSessionSE(dest), nil); out != "OK" {
		fmt.Fprintf(os.Stderr, "[logind] reissue-recovery %q: tap: %s\n", nm, out)
		return nil
	}
	fi, err := os.Stat(stash)
	if err != nil || !fi.ModTime().After(before) {
		return nil
	}
	b, err := os.ReadFile(stash)
	if err != nil {
		return nil
	}
	h, err := hex.DecodeString(strings.TrimSpace(string(b)))
	if err != nil || len(h) != fido2HMACLen {
		return nil
	}
	return h
}

// reissueOpenDK opens v's DK for a reissue. A vault with a fido2 slot opens ONLY through the fresh tap, which must open
// one of its fido2 slots (any enrolled key, h53 #3); nothing else answers for it. A vault with no key opens from the
// passphrase, or the session's secure-element secret for a tied profile (a tie adds no factor). nil, nil = no slot
// opens a keyless vault. Slots that could not be read are errFido2SlotsUnread, never a keyless vault.
func reissueOpenDK(v *vault, nm, ps string, tap, se []byte) ([]byte, error) {
	slots, err := fido2SlotsOf(v, nm, ps)
	if err != nil {
		return nil, err
	}
	if len(slots) > 0 {
		if len(tap) == 0 {
			return nil, errReissueTap
		}
		dk := fido2DKWith(v, deriveKey(nm, ps), tap)
		if dk == nil {
			return nil, errReissueTap
		}
		return dk, nil
	}
	return openVaultDKSE(v, nm, ps, se), nil
}

// reissueRecoveryCode mints new entropy and words as createVault does, and publishes them in ONE cap bracket through
// publishKeyslotVault: the head is re-read and verified inside the bracket, the recovery slot is replaced with
// wrap(kekRecovery(name, entropy), dk), RecoveryRef is set to recoveryRef(name, entropy), then Version++, signVault,
// putHead, putRef(the new RecoveryRef) and syncAccountKeyslots. The authority is re-checked on the head the bracket
// read: a key enrolled since the first read needs the tap, and the tap or passphrase must still open the same DK.
// After the head lands the OLD recovery ref is tombstoned with the bare profile string; a refusal there is
// errReissueTombstone, with the number of refused tombstones (see handleReissueRecovery for the residual). Returns the
// words only on full success.
func reissueRecoveryCode(base, nm, ps string, dk []byte, signed bool, tap, se []byte) (string, int, error) {
	entropy, err := bip39.NewEntropy(128)
	if err != nil {
		return "", 0, err
	}
	words, err := bip39.NewMnemonic(entropy)
	if err != nil {
		return "", 0, err
	}
	newRef := recoveryRef(nm, entropy)
	var oldRef string
	err = daemonVaultErr(func() error {
		return publishKeyslotVault(base, "recovery-code reissue", nm, ps, dk, signed, "", func(cur *vault) (bool, error) {
			got, err := reissueOpenDK(cur, nm, ps, tap, se)
			if err != nil {
				return false, err
			}
			if got == nil || !bytes.Equal(got, dk) {
				return false, errors.New("the current head does not open with this DK")
			}
			oldRef = cur.RecoveryRef
			slot := keyslot{Kind: "recovery", Wrapped: wrap(kekRecovery(nm, entropy), dk)}
			kept := make([]keyslot, 0, len(cur.Slots)+1)
			placed := false
			for _, s := range cur.Slots {
				if s.Kind != "recovery" {
					kept = append(kept, s)
				} else if !placed { // the new slot takes the old one's place; a second recovery slot is dropped
					kept, placed = append(kept, slot), true
				}
			}
			if !placed {
				kept = append(kept, slot)
			}
			cur.Slots = kept
			cur.RecoveryRef = newRef
			return true, nil
		})
	})
	if err != nil {
		return "", 0, err
	}
	profile := profileRefV2(nm, ps)
	tombs := reissueTakeRefused(profile)
	if oldRef != "" && oldRef != newRef {
		tombs = append(tombs, oldRef)
	}
	var refused []string
	for _, ref := range tombs {
		if daemonVaultErr(func() error { return delRef(base, ref, profile, nil) }) != nil {
			refused = append(refused, ref)
		}
	}
	if len(refused) > 0 {
		reissueKeepRefused(profile, refused)
		return "", len(refused), errReissueTombstone
	}
	return words, 0, nil
}

// reissueRefused holds, IN MEMORY ONLY, the old recovery refs whose tombstone a reissue's store refused after its new
// head landed, keyed by the bare profile string. The head then names the new ref, so without this a retry would
// tombstone only the code the refused attempt minted and leave the older one resolving its last head. A retry in the
// same daemon tombstones these too. It is lost at a daemon restart or power-off (no disk, by the amnesiac rule): that
// is the residual handleReissueRecovery states. The refs are hashes (recoveryRef); no words are kept.
var (
	reissueRefusedMu sync.Mutex
	reissueRefused   = map[string][]string{}
)

func reissueTakeRefused(profile string) []string {
	reissueRefusedMu.Lock()
	defer reissueRefusedMu.Unlock()
	refs := reissueRefused[profile]
	delete(reissueRefused, profile)
	return refs
}

func reissueKeepRefused(profile string, refs []string) {
	reissueRefusedMu.Lock()
	defer reissueRefusedMu.Unlock()
	reissueRefused[profile] = append(reissueRefused[profile], refs...)
}
