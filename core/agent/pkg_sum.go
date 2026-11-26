package main

import (
	"archive/tar"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"hash"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"

	"golang.org/x/crypto/hkdf"
)

// NWP-20261209-02 (slice 1a of docs/multi-device-convergence.md, §4.3): the per-unit content digest a vault, #de or
// #keys head carries as chunkManifest.PkgSum (`psum`), with PkgIdx (`pidx`) saying the seal indexed every entry.
//
// A unit is a package, the chooser's own files ("com.nowhere.chooser"), or "" (everything that names no package).
// Every sealed entry of the scope belongs to exactly one unit. A unit's digest is a keyed hash over its entries,
// sorted by rel: rel, tar type, tar mode, and for a regular file its size and a keyed hash of exactly the bytes the
// seal wrote. mtime, owner and the chunk boundaries are NOT in it, so the same bytes give the same digest on every
// phone of the profile and on every seal, whatever the file times are. The key is derived from the key the seal's
// chunk nonces already use (seal(dk, ...)), so no new secret exists and another profile cannot compare digests.
//
// DATA ONLY in this slice: nothing outside its own tests reads PkgSum. Slice 1b (NOWHERE-1965) reads it through
// pkgSumOf.

// pkgSumOff is test-only: true disables the digest, so a test can compare a seal with and without it. Production
// never sets it.
var pkgSumOff bool

// pkgSumScope reports whether this seal writes psum: an incremental seal of the bare vault, #de or #keys. #media, #sys,
// #apps, #wallet and a full-tar seal (NOWHERE_SEAL_FULL=1) never do.
func pkgSumScope(profile string) bool {
	if !incrementalSeal() || pkgSumOff {
		return false
	}
	return strings.IndexByte(profile, '#') < 0 || strings.HasSuffix(profile, "#de") || strings.HasSuffix(profile, "#keys")
}

// pkgSumKind selects the unit rule: the data rule (vault, #de) or the flat #keys stage rule.
type pkgSumKind int

const (
	pkgSumData pkgSumKind = iota
	pkgSumKeys
)

func pkgSumKindOf(profile string) pkgSumKind {
	if strings.HasSuffix(profile, "#keys") {
		return pkgSumKeys
	}
	return pkgSumData
}

// pkgSumKey derives the digest key from dk, the key pushProfile passes to seal() for this scope.
func pkgSumKey(dk []byte) []byte {
	k := make([]byte, 32)
	if _, err := io.ReadFull(hkdf.New(sha256.New, dk, nil, []byte("nowhere-psum-v1")), k); err != nil {
		panic(err) // HKDF-SHA256 can always give 32 bytes
	}
	return k
}

// newContentMAC starts the keyed hash of one regular file's sealed bytes.
func newContentMAC(key []byte) hash.Hash {
	h := hmac.New(sha256.New, key)
	h.Write([]byte("c"))
	return h
}

// sumHex is the first 16 bytes of h's sum, as 32 lowercase hex.
func sumHex(h hash.Hash) string { return hex.EncodeToString(h.Sum(nil)[:16]) }

// isPsumHex reports whether s is 32 lowercase hex: a content hash or a unit digest.
func isPsumHex(s string) bool {
	if len(s) != 32 {
		return false
	}
	for i := 0; i < len(s); i++ {
		if c := s[i]; !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}

// pkgSumUnit is the unit of one sealed entry (design §4.3: every byte of the scope belongs to exactly one unit).
//
// Data (vault, #de): the package groupUnit names (spanPkgOfUnit's rule: <pkg> at the root, a held package
// com.nowhere.chooser/.nowhere-odhold/<pkg> its own unit); every other entry under com.nowhere.chooser is the chooser's
// own unit; a loose root entry and anything under a top-level folder with no dot is "". The mixed-group fold
// (pkgSumBuilder.foldMixed) is applied on top of this.
//
// #keys: the stage is flat <pkg>.keys files (nowhere_roamd.sh keystore_push). A root regular file named <pkg>.keys,
// <pkg> holding a dot, is unit <pkg>; anything else is "", never another package's unit.
func pkgSumUnit(kind pkgSumKind, rel string, isDir bool) string {
	r := filepath.ToSlash(rel)
	if kind == pkgSumKeys {
		if isDir || strings.IndexByte(r, '/') >= 0 || !strings.HasSuffix(r, ".keys") {
			return ""
		}
		p := strings.TrimSuffix(r, ".keys")
		if !strings.Contains(p, ".") {
			return ""
		}
		return p // a <pkg>.keys file is its package's unit
	}
	u := groupUnit(r, dirInfo{dir: isDir})
	if p := spanPkgOfUnit(u); p != "" {
		return p
	}
	if u == chooserPkg {
		return chooserPkg
	}
	return ""
}

// dirInfo is the one bit of os.FileInfo groupUnit reads (IsDir); the embedded nil FileInfo is never called.
type dirInfo struct {
	os.FileInfo
	dir bool
}

func (d dirInfo) IsDir() bool { return d.dir }

// entrySum is what one tar-region writer reports about the entry it wrote: the record the digest takes. ok is false
// when no entry was written (a symlink, a skipped file, a header error). h is set for a regular file only.
type entrySum struct {
	rel  string
	typ  byte
	mode int64
	size int64
	h    string
	ok   bool
}

// pkgSumRec is one entry of a unit: an entrySum and its unit.
type pkgSumRec struct {
	entrySum
	unit string
}

// pkgSumBuilder collects the walk's entries for one seal. Filled on the walk goroutine only. nil = the digest is off.
type pkgSumBuilder struct {
	kind     pkgSumKind
	key      []byte
	recs     []pkgSumRec
	folded   map[string]bool // units with an entry in a mixed group: folded whole into ""
	unhashed int             // regular-file records with no content hash (a guard; the walk gives none)
}

func newPkgSumBuilder(kind pkgSumKind, dk []byte) *pkgSumBuilder {
	return &pkgSumBuilder{kind: kind, key: pkgSumKey(dk), folded: map[string]bool{}}
}

// add records an entry a writer wrote. An entry not written (es.ok false) is absent from the head and gets no record.
func (b *pkgSumBuilder) add(es entrySum) {
	if b == nil || !es.ok {
		return
	}
	if es.typ == tar.TypeReg && es.h == "" {
		b.unhashed++
	}
	b.recs = append(b.recs, pkgSumRec{es, pkgSumUnit(b.kind, es.rel, es.typ == tar.TypeDir)})
}

// addHit records an entry a cache hit served without a read: the header from the walk stat, h from the cache.
func (b *pkgSumBuilder) addHit(rel string, info os.FileInfo, h string) {
	if b == nil || info.Mode()&os.ModeSymlink != 0 {
		return // writeTarEntryChecked seals no symlink
	}
	hdr, err := tar.FileInfoHeader(info, "")
	if err != nil {
		return // the writer would have written no entry
	}
	es := entrySum{rel: filepath.ToSlash(rel), typ: hdr.Typeflag, mode: hdr.Mode, ok: true}
	if hdr.Typeflag == tar.TypeReg {
		es.size, es.h = hdr.Size, h
	}
	b.add(es)
}

// foldMixed folds every unit a mixed group names into "": the group's own unit and the package of each regular
// member, the set buildPkgSpans leaves out whole. A unit's digest then covers exactly what one carry would move.
func (b *pkgSumBuilder) foldMixed(unit string, g []walkEnt) {
	if b == nil || b.kind != pkgSumData {
		return
	}
	b.folded[pkgSumUnit(pkgSumData, unit, true)] = true
	for _, e := range g {
		if e.info != nil && e.info.Mode().IsRegular() {
			b.folded[pkgSumUnit(pkgSumData, e.rel, false)] = true
			if p := attrPkgForRel(e.rel); p != "" {
				b.folded[p] = true
			}
		}
	}
}

// pkgSumFinishIn is what pushProfile knows after the walk and the carries: what went into the head unread.
type pkgSumFinishIn struct {
	deferred   map[string]deferredFile // deferredMap: bytes not in Chunks, no content hash
	excluded   map[string]bool         // walkExcl: unfetched packages the walk skipped
	carried    map[string][][2]int     // unfSpans: the unfetched packages carried by span from oldM
	oldM       chunkManifest           // the head the carries came from
	carriedEss int                     // carried essential regions (none for these scopes today)
}

// finish digests every unit. idx is true, and sum written, only when every entry of the scope has a digest:
// missing counts the units that do not (a deferred entry, an unfetched package with no digest in the old head or
// not carried, a carried essential region, an unhashed record). missing > 0 gives nil, false.
func (b *pkgSumBuilder) finish(in pkgSumFinishIn) (sum map[string]string, idx bool, missing int) {
	if b == nil {
		return nil, false, 0
	}
	miss := map[string]bool{}
	for rel := range in.deferred {
		miss[pkgSumUnit(b.kind, rel, false)] = true
	}
	old, oldOK := pkgSumOf(in.oldM)
	carry := map[string]string{}
	for p := range in.excluded {
		d, has := old[p]
		if _, ok := in.carried[p]; !ok || !oldOK || !has {
			miss[p] = true
			continue
		}
		carry[p] = d // a unit carried unread takes the digest of the head it came from
	}
	missing = len(miss) + in.carriedEss + b.unhashed
	if missing > 0 {
		return nil, false, missing
	}
	byUnit := map[string][]pkgSumRec{}
	for _, r := range b.recs {
		u := r.unit
		if b.folded[u] {
			u = ""
		}
		byUnit[u] = append(byUnit[u], r)
	}
	sum = map[string]string{}
	for u, rs := range byUnit {
		sum[u] = b.digest(rs)
	}
	for p, d := range carry {
		sum[p] = d
	}
	if len(sum) == 0 {
		sum = nil
	}
	return sum, true, 0
}

// digest is HMAC-SHA256(key, "u" || records sorted by rel), the first 16 bytes as hex. A record is u32 len(rel), rel,
// u8 type, i64 mode, and for a regular file i64 size plus the 16 content-hash bytes. No mtime, no owner.
func (b *pkgSumBuilder) digest(rs []pkgSumRec) string {
	sort.Slice(rs, func(i, j int) bool { return rs[i].rel < rs[j].rel })
	m := hmac.New(sha256.New, b.key)
	m.Write([]byte("u"))
	var n [8]byte
	for _, r := range rs {
		binary.BigEndian.PutUint32(n[:4], uint32(len(r.rel)))
		m.Write(n[:4])
		m.Write([]byte(r.rel))
		m.Write([]byte{r.typ})
		binary.BigEndian.PutUint64(n[:], uint64(r.mode))
		m.Write(n[:])
		if r.typ == tar.TypeReg {
			binary.BigEndian.PutUint64(n[:], uint64(r.size))
			m.Write(n[:])
			raw, _ := hex.DecodeString(r.h)
			m.Write(raw) // the content hash: the only place a file's bytes enter the digest
		}
	}
	return sumHex(m)
}

// pkgSumOf is the trusted reader of PkgSum (NWP-20261209-02). ok only when m.PkgIdx is true and every value is 32
// lowercase hex. A head with no pidx (every head before this build) or a malformed value is UNINDEXED (false), never
// an empty index. The returned map is non-nil when ok.
func pkgSumOf(m chunkManifest) (map[string]string, bool) {
	if !m.PkgIdx {
		return nil, false // no pidx: this head was not indexed
	}
	out := make(map[string]string, len(m.PkgSum))
	for u, d := range m.PkgSum {
		if !isPsumHex(d) {
			return nil, false
		}
		out[u] = d
	}
	return out, true
}
