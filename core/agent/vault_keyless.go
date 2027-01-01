package main

// NWP-20270108-10: the readers that hold a name and a passphrase but no data key, on a sealed vault
// (docs/rotating-head-names-design.md section 12). They used to read TelPub, Hardened, Manifest and the slots from a vault
// nobody had opened. A sealed vault has those in its header, under the data key; K = deriveKey(name, pass) opens only
// k_box, the "k" slots and, where one of them is a pass slot, the header.
//
// Nothing here writes, logs or asks the store for anything.

import "errors"

// The texts are fixed. A caller never shows them to the gate: there, each of them is the answer an unknown profile gives.
var (
	errKeylessNotVault = errors.New("not a vault")
	errKeylessDamaged  = errors.New("a damaged vault")
	errKeylessClosed   = errors.New("a sealed vault that the name and passphrase do not open")
)

// keylessVault reads a head blob with K alone. A vault of today's form comes back as parseVault gives it, unverified, as
// before. A sealed one comes back as a VIEW: V, the opened "k" slots, TelPub, Hardened and, with a pass slot, Manifest;
// every other field is empty. A view is for reading only: it is never signed or published.
//
// With a pass slot that K opens, the data key is there, so the header must open under it, and the values are the
// header's: a slot that opens beside a header that does not is not an opened vault. Without one (a tied profile, or one
// with security keys only) nothing can check sig, the two values are k_box's hints, and Manifest stays empty.
func keylessVault(blob, k []byte) (*vault, error) {
	form, sv := readVaultForm(blob)
	switch form {
	case vaultFormDamaged:
		return nil, errKeylessDamaged
	case vaultFormSealed:
	default:
		v, ok := parseVault(blob)
		if !ok {
			return nil, errKeylessNotVault
		}
		return v, nil
	}
	telPub, hardened, ok := sv.openKBox(k)
	if !ok {
		return nil, errKeylessClosed
	}
	slots, closed := sv.slotsK(k)
	if closed != 0 {
		return nil, errKeylessClosed
	}
	view := &vault{V: sealedVaultV, TelPub: telPub, Hardened: hardened}
	for _, s := range slots {
		view.Slots = append(view.Slots, s.keyslot)
	}
	if dk := unwrapDK(view, "pass", k); dk != nil {
		h, err := sv.openHeader(dk)
		if err != nil {
			return nil, errKeylessDamaged
		}
		view.TelPub, view.Hardened, view.Manifest = h.TelPub, h.Hardened, h.Manifest
	}
	return view, nil
}

// strandedVaults gives strandedReason the locks of the stored head and of the head this session knew. Two vaults of
// today's form are parsed as before. When one is sealed, its outer slot layer has to come off first: every save draws
// new nonces, so the same locks would look different. Recovery slots are then left out of both, because K does not open
// a sealed one, and so a new recovery code alone is not seen as a lock change. The header is not needed: it holds no
// lock. When either cannot be read, both are nil: that is "cannot tell", never a verdict.
func strandedVaults(storedBlob, knownBlob, k []byte) (stored, known *vault) {
	bothOld := vaultFormOf(storedBlob) == vaultFormOld && vaultFormOf(knownBlob) == vaultFormOld
	locks := func(blob []byte) *vault {
		var all []keyslot
		switch form, sv := readVaultForm(blob); form {
		case vaultFormOld:
			v, ok := parseVault(blob)
			if !ok || bothOld {
				return v
			}
			all = v.Slots
		case vaultFormSealed:
			slots, closed := sv.slotsK(k)
			if closed != 0 {
				return nil
			}
			for _, s := range slots {
				all = append(all, s.keyslot)
			}
		default:
			return nil
		}
		v := &vault{}
		for _, s := range all {
			if s.Kind != "recovery" {
				v.Slots = append(v.Slots, s)
			}
		}
		return v
	}
	stored, known = locks(storedBlob), locks(knownBlob)
	if stored == nil || known == nil {
		return nil, nil
	}
	return stored, known
}
