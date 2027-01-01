package main

import (
	"errors"
	"strings"
	"sync"
	"time"
)

// gateway_store.go -- a cap-mode store behind ONE named gateway (NWP-20270106-10, docs/beta-prod-move.md §3.A item 2).
//
// Cap-mode store I/O is package functions that ask the process's one gateway (GATEWAY_URL), and their read-cap cache is
// keyed by the store key alone. A beta profile's move to production reads one store and writes another in one process,
// and the profile has the SAME keys in both, so the move names its two stores here: a storeReader for the source, which
// has no write method and holds no gateway client, and a storeWriter for the destination. Each store keeps its own read
// caps (NWP-20270107-14).
//
// Nothing calls moveStores yet. Its consumer is the move-store verb.

// capSource says where a cap-mode read gets the presigned GET URL for a store key, is told when a URL failed, and can be
// asked for many keys' URLs ahead of their reads.
type capSource interface {
	readURL(key string) (string, error)
	invalidate(key string)
	prefetch(keys []string) bool
}

// processCaps is the process's one gateway, through the read-cap cache: every read but a move's.
type processCaps struct{}

func (processCaps) readURL(key string) (string, error) { return capReadURL(key) }
func (processCaps) invalidate(key string)              { capInvalidate(key) }
func (processCaps) prefetch(keys []string) bool        { return prefetchReadCapsOK(keys) }

const (
	// gatewayStoreBatch is how many keys one /caps request of a named store asks for, as prefetchReadCapsOK's does.
	gatewayStoreBatch = 512
	// gatewayStoreCapKeep is how long a cap asked for alone is kept, as capReadURL's is. It is also the lifetime read
	// into a batch reply that names none.
	gatewayStoreCapKeep = 30 * time.Second
)

// gatewayStore is the capSource of one named gateway. It keeps its own read caps and never touches capReadCache, where
// the two stores of a move would answer for each other's keys. mu guards caps and is never held across a request, so
// parallel reads do not wait for each other.
type gatewayStore struct {
	gw   *gatewayClient
	mu   sync.Mutex
	caps map[string]capEntry
}

func newGatewayStore(gw *gatewayClient) *gatewayStore {
	return &gatewayStore{gw: gw, caps: map[string]capEntry{}}
}

// readURL gives the kept cap for key while it lasts, else asks the gateway for one. An error is returned and not kept.
func (s *gatewayStore) readURL(key string) (string, error) {
	s.mu.Lock()
	e, ok := s.caps[key]
	s.mu.Unlock()
	if ok && time.Now().Before(e.exp) {
		return e.url, nil
	}
	u, err := s.gw.readCap(key)
	if err != nil {
		return "", err
	}
	s.mu.Lock()
	s.caps[key] = capEntry{url: u, exp: time.Now().Add(gatewayStoreCapKeep)}
	s.mu.Unlock()
	return u, nil
}

// invalidate drops the kept cap for key, so the next readURL asks for a fresh one.
func (s *gatewayStore) invalidate(key string) {
	s.mu.Lock()
	delete(s.caps, key)
	s.mu.Unlock()
}

// prefetch asks for the read caps of keys, gatewayStoreBatch at a time, and keeps each for 3/4 of its life, counted from
// the reply that brought it. ⚠ A long copy outlives one batch's caps, so its caller asks a batch ahead of its reads, as
// cdcRestore does, and not for every key at the start. It stops at the first failed or empty batch and reports false; a
// key without a kept cap then costs its read one request of its own.
func (s *gatewayStore) prefetch(keys []string) bool {
	for i := 0; i < len(keys); i += gatewayStoreBatch {
		caps, ttl, err := s.gw.readCaps(keys[i:min(i+gatewayStoreBatch, len(keys))])
		if err != nil || len(caps) == 0 {
			return false
		}
		life := time.Duration(ttl) * time.Second
		if life <= 0 {
			life = gatewayStoreCapKeep
		}
		now := time.Now()
		exp := now.Add(life * 3 / 4)
		s.mu.Lock()
		for k, old := range s.caps {
			if !old.exp.After(now) {
				delete(s.caps, k)
			}
		}
		for k, u := range caps {
			s.caps[k] = capEntry{url: u, exp: exp}
		}
		s.mu.Unlock()
	}
	return true
}

// storeReader reads one store. ⚠ Its only field is the capSource and its only methods are these four, so a move cannot
// write to its source (TestStoreReaderHasNoWritePath).
type storeReader struct{ src capSource }

// get is capGet at this store: a 403 on a fresh cap reads as absence.
func (r storeReader) get(key string) ([]byte, bool) { return capGetMaxOpt(r.src, key, 0, true) }

// getStrict is capGetStrict at this store: a 403 on a fresh cap is a failed read, and panics like one.
func (r storeReader) getStrict(key string) ([]byte, bool) { return capGetMaxOpt(r.src, key, 0, false) }

// size is capSize at this store: -1 when the size cannot be read.
func (r storeReader) size(key string) int64 { return capSizeFrom(r.src, key) }

// prefetch asks this store's gateway for the read caps of keys ahead of their reads: false when a batch failed, and
// the reads then work one cap at a time.
func (r storeReader) prefetch(keys []string) bool { return r.src.prefetch(keys) }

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
	return storeReader{src: newGatewayStore(src)}, storeWriter{storeReader: storeReader{src: newGatewayStore(dst)}, gw: dst}, nil
}
