package main

import (
	"os"
	"path/filepath"
)

// odUnparkedPrefix names roamd's list of the packages one sign-in could not park, <dest>/od-unparked.<uid>
// (reap_stale_ondemand in nowhere_roamd.sh writes it at every sign-in; dest is roamd's $STATE).
const odUnparkedPrefix = "od-unparked."

// odUnparkedListed reports whether that list names pkg (NWP-20270107-36, docs/product-decisions.md, h55 #4). Such an
// app's data is still in its canonical dir, owned by root, and an install over it loses the data, so MATERIALIZE-APP
// downloads nothing for it. The lines are read by parseUnfetched's rule. A list that is absent or cannot be read, or a
// uid that is not all digits, is false: roamd's od_unparked_has asks again and stays the lock.
func odUnparkedListed(dest, uid, pkg string) bool {
	if !allDigits(uid) {
		return false
	}
	b, err := os.ReadFile(filepath.Join(dest, odUnparkedPrefix+uid))
	if err != nil {
		return false
	}
	return parseUnfetched(b)[pkg]
}
