package main

import (
	"errors"
	"strings"
)

// gateway_store.go -- a cap-mode store behind ONE named gateway (NWP-20270106-10, docs/beta-prod-move.md §3.A item 2).
//
// Cap-mode store I/O is package functions that ask the process's one gateway (GATEWAY_URL), and their read-cap cache is
// keyed by the store key alone. A beta profile's move to production reads one store and writes another in one process,
// and the profile has the SAME keys in both, so the move names its two stores here: a storeReader for the source, which
// has no write method and holds no gateway client, and a storeWriter for the destination.
//
// Nothing calls moveStores yet. Its consumer is the move-store verb.

// capSource says where a cap-mode read gets the presigned GET URL for a store key, and is told when a URL failed.
type capSource interface {
	readURL(key string) (string, error)
	invalidate(key string)
}

// processCaps is the process's one gateway, through the read-cap cache: every read but a move's.
type processCaps struct{}

func (processCaps) readURL(key string) (string, error) { return capReadURL(key) }
func (processCaps) invalidate(key string)              { capInvalidate(key) }

// gatewayStore is the capSource of one named gateway. It asks that gateway for every read and never touches
// capReadCache, where the two stores of a move would answer for each other's keys; so invalidate has nothing to drop.
type gatewayStore struct{ gw *gatewayClient }

func (s gatewayStore) readURL(key string) (string, error) { return s.gw.readCap(key) }
func (gatewayStore) invalidate(string)                    {}

// storeReader reads one store. ⚠ Its only field is the capSource and its only methods are these three, so a move cannot
// write to its source (TestStoreReaderHasNoWritePath).
type storeReader struct{ src capSource }

// get is capGet at this store: a 403 on a fresh cap reads as absence.
func (r storeReader) get(key string) ([]byte, bool) { return capGetMaxOpt(r.src, key, 0, true) }

// getStrict is capGetStrict at this store: a 403 on a fresh cap is a failed read, and panics like one.
func (r storeReader) getStrict(key string) ([]byte, bool) { return capGetMaxOpt(r.src, key, 0, false) }

// size is capSize at this store: -1 when the size cannot be read.
func (r storeReader) size(key string) int64 { return capSizeFrom(r.src, key) }

// storeWriter reads and writes one store. The embedded reader and gw are the same gateway.
type storeWriter struct {
	storeReader
	gw *gatewayClient
}

// mint asks this store's gateway for a write cap for key, as the holder of profile. sum is bodySum of the bytes the PUT
// will send.
func (w storeWriter) mint(key, profile string, prior []string, sum string) (string, map[string]string, error) {
	return w.gw.writeCapBound(key, profile, prior, sum)
}

// put sends data to key on a write cap this store's gateway gave. A refused cap is minted again once, at the same
// gateway (capPutErr).
func (w storeWriter) put(key, capURL string, hdrs map[string]string, data []byte, profile string, prior []string) error {
	return capPutErr(key, capURL, hdrs, data, func() (string, map[string]string, error) {
		return w.mint(key, profile, prior, bodySum(data))
	})
}

var (
	errMoveStoresEmpty = errors.New("move stores: a source and a destination gateway are both required")
	errMoveStoresSame  = errors.New("move stores: the source and the destination are the same gateway")
)

// moveStores names a move's two stores: the source, read only, and the destination. Its errors name no URL.
func moveStores(srcURL, dstURL string) (storeReader, storeWriter, error) {
	srcURL, dstURL = strings.TrimRight(srcURL, "/"), strings.TrimRight(dstURL, "/")
	if srcURL == "" || dstURL == "" {
		return storeReader{}, storeWriter{}, errMoveStoresEmpty
	}
	if srcURL == dstURL {
		return storeReader{}, storeWriter{}, errMoveStoresSame
	}
	src, dst := newGatewayClient(srcURL, gwDefault), newGatewayClient(dstURL, gwDefault)
	return storeReader{src: gatewayStore{src}}, storeWriter{storeReader: storeReader{src: gatewayStore{dst}}, gw: dst}, nil
}
