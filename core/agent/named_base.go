package main

import (
	"errors"
	"strconv"
	"strings"
	"sync"
)

// named_base.go -- a base that names one of a move's stores (NWP-20270107-15, docs/beta-prod-move.md §3.A item 2).
//
// The export manifest, the restore preflight and the verify hand `base` down to seven leaf readers: getRefBytes,
// getRefBytesStrict, getBlob, getBlobSoft, blobPresent, blobSize and refExists. nameStore gives a storeReader a base of
// its own, and each of the seven looks it up BEFORE its older arms, so one process can read a move's source and its
// destination and no walk above them changes.
//
// The writers have no such branch: a name is no address an HTTP client can open, so a write through one fails before
// anything is sent (TestNamedBase_NoWriteThroughAName).
//
// Nothing calls nameStore yet. Its consumer is the move-store verb.

// namedStorePrefix starts every name. A name is the prefix and a counter, so it holds no URL and no key.
const namedStorePrefix = "store:"

var errNamedStoreNotOpen = errors.New("named store: this name is not open")

var (
	namedStoreMu sync.Mutex
	namedStoreN  int
	namedStores  = map[string]storeReader{}
)

// nameStore opens a name for r. The caller keeps it open until its last read through it has returned, then calls
// forget; a read that starts after that fails.
func nameStore(r storeReader) (base string, forget func()) {
	namedStoreMu.Lock()
	defer namedStoreMu.Unlock()
	namedStoreN++
	base = namedStorePrefix + strconv.Itoa(namedStoreN)
	namedStores[base] = r
	return base, func() {
		namedStoreMu.Lock()
		defer namedStoreMu.Unlock()
		delete(namedStores, base)
	}
}

// namedStore is the open reader behind base, or false when base is no name at all ("s3", "disco", a URL).
//
// ⚠ A name that is not open PANICS as a failed store read. It must never fall through: blobSize would size it at the
// process's gateway, and getBlobSoft, blobPresent and refExists would call it absent. It goes through checkRead, not
// fail(), because footprintSkip swallows every panic but errStoreUnreachable, and the manifest would come out short.
func namedStore(base string) (storeReader, bool) {
	if !strings.HasPrefix(base, namedStorePrefix) {
		return storeReader{}, false
	}
	namedStoreMu.Lock()
	r, open := namedStores[base]
	namedStoreMu.Unlock()
	if !open {
		checkRead(errNamedStoreNotOpen)
	}
	return r, true
}
