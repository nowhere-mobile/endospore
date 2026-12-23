package main

import (
	"fmt"
	"io"
	"math/bits"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

// NWP-20270103-05 (h92): each save's sealed bytes and changed files by folder kind. One evening's report showed 11 saves
// of 5.2 GB, one of 1,417 MB, whose changed files were cache=1706 of 1,958, and nothing could say which folders the
// bytes came from. Whether app caches are worth saving is Chester's decision from these numbers. This is a MEASUREMENT
// ONLY: nothing here changes what a seal saves, skips, defers or when.
//
// Each push leaves `save-kinds.<label>` beside its NOWHERE_PUSH_STAT file (the RAM state tmpfs, the daemon's dest). The
// issue report carries it at session scope as save_kinds_<label>. The file holds counts and the fixed words below
// only: no package, path, file or profile name. Package names live in the push process's RAM while it ranks them.
//
// NWP-20270104-13: the "other" kind was 62% (lynx) and 40% (husky) of a session's saved app-data bytes, and nothing
// could say which folders those were. The record's third line splits it by folder shape (saveOtherOf), in the fixed
// words of saveOtherWords only: never a folder's own name. Each word's KiB is rounded down on its own, so the words can
// sum to a few KiB less than other=. Still a MEASUREMENT ONLY: the "other" folders are saved exactly as before.

const (
	saveKindsPrefix = "save-kinds." // + a label of saveKindsLabels; the writer's temp file adds ".tmp"
	saveKindsMax    = 2048          // a full record is at most 1,607 bytes with 18-digit figures and 10 top lines
	saveKindsTopN   = 10            // ranked packages per push
	saveKindsKey    = "save_kinds_" // + the label: the issue report's status key
)

// saveKindWords are the print order, the backlog row's seven words. sealWriterKind folds cache and code_cache; these
// do not, since the question is the caches themselves.
var saveKindWords = []string{"cache", "code_cache", "files", "databases", "shared_prefs", "no_backup", "other"}

// saveKindsLabels are the scopes roamd names in NOWHERE_PUSH_STAT (pushstat.<label>).
var saveKindsLabels = []string{"vault", "de", "media", "sys", "apps"}

// saveKindOf names the save kind of a rel, from the component after its package (sealWriterParts). An app_* folder, a
// media folder and a rel with no package are "other".
func saveKindOf(rel string) string {
	_, _, next := sealWriterParts(rel)
	switch next {
	case "cache", "code_cache", "files", "databases", "shared_prefs", "no_backup":
		return next
	}
	return "other"
}

// saveOtherWords are the print order of the "other" kind's split (saveOtherOf): the Chromium engine's cache folders
// below any app_* folder, the rest of app_webview and of app_chrome (the WebView/Chromium engine's own folder names,
// shared by every app built on it, so neither names an app), any other app_* folder, a rel with no package (a media
// folder), and everything else.
var saveOtherWords = []string{"webcache", "app_webview", "app_chrome", "app_other", "nopkg", "rest"}

// saveWebCacheDirs are the Chromium engine's cache folder names. A component matches only when it is one of these
// exactly.
var saveWebCacheDirs = map[string]bool{
	"Cache": true, "HTTP Cache": true, "Code Cache": true, "GPUCache": true, "GrShaderCache": true, "ShaderCache": true,
	"CacheStorage": true,
}

// saveOtherOf names the folder shape of a rel whose save kind is "other", as one of saveOtherWords. The folder's own
// name never leaves this function. Pure.
func saveOtherOf(rel string) string {
	pkg, held, next := sealWriterParts(rel)
	if !held && !strings.Contains(pkg, ".") && pkg != "android" {
		return "nopkg"
	}
	if !strings.HasPrefix(next, "app_") {
		return "rest"
	}
	parts := strings.Split(filepath.ToSlash(rel), "/")
	at := 1 // the index of next in parts: after the package, as sealWriterParts finds it
	if held {
		at = 3
	}
	if parts[0] == "Android" {
		at += 2
	}
	if at < len(parts) && parts[at] == next {
		for _, c := range parts[at+1:] {
			if saveWebCacheDirs[c] {
				return "webcache"
			}
		}
	}
	switch next {
	case "app_webview":
		return "app_webview"
	case "app_chrome":
		return "app_chrome"
	}
	return "app_other"
}

// ownOther records the "other" word of the large file that owns chunk i, beside ownKind. Nil-safe; a rel of another
// kind records nothing.
func (a *pkgAcct) ownOther(i int, rel string) {
	if a == nil || saveKindOf(rel) != "other" {
		return
	}
	if a.singleOther == nil {
		a.singleOther = map[int]string{}
	}
	a.singleOther[i] = saveOtherOf(rel)
}

// ownKind records the save kind of the large file that owns chunk i, and its package for the ranking. Nil-safe, as own
// is. The package goes to kindPkg, not to single: a deferred file's chunks stay out of attributePkgBytes (its Deferred
// record carries its size), while this measurement still ranks the package that sealed them.
func (a *pkgAcct) ownKind(i int, kind, pkg string) {
	if a == nil {
		return
	}
	if a.singleKind == nil {
		a.singleKind = map[int]string{}
	}
	a.singleKind[i] = kind
	if pkg == "" {
		return
	}
	if a.kindPkg == nil {
		a.kindPkg = map[int]string{}
	}
	a.kindPkg[i] = pkg
}

// skShare is span*w/sum rounded DOWN, without overflow: a group of many small files can weigh more than 4 GiB, and the
// product of two such int64s does not fit in 64 bits. 0 for a value out of range (w <= 0, sum <= 0, w > sum).
func skShare(span, w, sum int64) int64 {
	if span <= 0 || w <= 0 || sum <= 0 || w > sum {
		return 0
	}
	hi, lo := bits.Mul64(uint64(span), uint64(w))
	q, _ := bits.Div64(hi, lo, uint64(sum)) // w <= sum, so the quotient is <= span: hi < sum, no panic
	return int64(q)
}

// weighKind adds one regular group member's plaintext bytes to its save kind, and to its package's kind when it has a
// package. flushGroup calls it beside the package weights, from the same FileInfo.
func (gs *groupSpan) weighKind(pkg, rel string, n int64) {
	kind := saveKindOf(rel)
	if gs.kinds == nil {
		gs.kinds = map[string]int64{}
	}
	gs.kinds[kind] += n
	if kind == "other" { // NWP-20270104-13
		if gs.others == nil {
			gs.others = map[string]int64{}
		}
		gs.others[saveOtherOf(rel)] += n
	}
	if pkg == "" {
		return
	}
	if gs.pkgKinds == nil {
		gs.pkgKinds = map[string]map[string]int64{}
	}
	if gs.pkgKinds[pkg] == nil {
		gs.pkgKinds[pkg] = map[string]int64{}
	}
	gs.pkgKinds[pkg][kind] += n
}

// noteSaveKindFile counts one regular file the walk handles by its save kind, on noteWriterFile's rule: written at or
// after the baseline (the last committed seal), with the FileInfo the walk already has. No baseline, no count.
func (a *pkgAcct) noteSaveKindFile(sc *fileScanCache, rel string, info os.FileInfo) {
	if a == nil || sc == nil || !info.Mode().IsRegular() {
		return
	}
	sc.mu.Lock()
	since := sc.writer.since
	sc.mu.Unlock()
	if since.IsZero() || info.ModTime().Before(since) {
		return
	}
	if a.files == nil {
		a.files = map[string]int{}
	}
	kind := saveKindOf(rel)
	a.files[kind]++
	if kind == "other" { // NWP-20270104-13
		if a.otherFiles == nil {
			a.otherFiles = map[string]int{}
		}
		a.otherFiles[saveOtherOf(rel)]++
	}
}

// skPkgFresh is one package's fresh sealed bytes in a push, and those bytes by save kind. bytes is the package's share
// from its combined weight, so it is not the sum of the rounded kind shares; kinds only picks the dominant kind.
type skPkgFresh struct {
	bytes int64
	kinds map[string]int64
}

// attributeFresh splits the chunks this push sealed afresh (fresh: emit index -> sealed length) by save kind, and by
// package. These are the bytes this push SEALED AND HANDED TO THE UPLOAD: a content-cache hit and a reused chunk
// (cachedChunk) are not in fresh, so they count nothing. A blob the gateway already holds is still counted here; the
// cap-flush's own `already in the store` line gives that share. Grouped chunks split pro rata by plaintext weight,
// rounded DOWN as attributePkgBytes does, so the parts never exceed the bytes sealed. A package's share is taken ONCE
// from its combined weight in the group, as attributePkgBytes takes it, so a package with bytes in several kinds is not
// rounded down once per kind. The full-tar arm leaves acct empty, so it attributes nothing.
func attributeFresh(a *pkgAcct, fresh map[int]int64) (kinds map[string]int64, pkgs map[string]*skPkgFresh) {
	kinds, pkgs = map[string]int64{}, map[string]*skPkgFresh{}
	if a == nil {
		return kinds, pkgs
	}
	pkgOf := func(pkg string) *skPkgFresh {
		if pkgs[pkg] == nil {
			pkgs[pkg] = &skPkgFresh{kinds: map[string]int64{}}
		}
		return pkgs[pkg]
	}
	for i, kind := range a.singleKind {
		b := fresh[i]
		if b <= 0 {
			continue
		}
		kinds[kind] += b
		if pkg := a.kindPkg[i]; pkg != "" {
			pf := pkgOf(pkg)
			pf.bytes += b
			pf.kinds[kind] += b
		}
	}
	for _, g := range a.groups {
		var span, wsum int64
		for i := g.start; i < g.end; i++ {
			span += fresh[i]
		}
		for _, w := range g.kinds {
			wsum += w
		}
		if span <= 0 || wsum <= 0 {
			continue
		}
		for kind, w := range g.kinds {
			if b := skShare(span, w, wsum); b > 0 { // rounds DOWN
				kinds[kind] += b
			}
		}
		for pkg, m := range g.pkgKinds {
			var pw int64
			for _, w := range m {
				pw += w
			}
			b := skShare(span, pw, wsum)
			if b <= 0 {
				continue
			}
			pf := pkgOf(pkg)
			pf.bytes += b
			for kind, w := range m {
				pf.kinds[kind] += skShare(span, w, wsum)
			}
		}
	}
	return kinds, pkgs
}

// attributeFreshOther splits the fresh bytes of the "other" kind by saveOtherWords, on attributeFresh's exact rules:
// fresh chunks only, a large file's chunk to its word, a group's fresh span pro rata by plaintext weight over ALL the
// group's kinds, rounded DOWN.
func attributeFreshOther(a *pkgAcct, fresh map[int]int64) map[string]int64 {
	others := map[string]int64{}
	if a == nil {
		return others
	}
	for i, w := range a.singleOther {
		if b := fresh[i]; b > 0 {
			others[w] += b
		}
	}
	for _, g := range a.groups {
		var span, wsum int64
		for i := g.start; i < g.end; i++ {
			span += fresh[i]
		}
		for _, w := range g.kinds {
			wsum += w
		}
		if span <= 0 || wsum <= 0 {
			continue
		}
		for word, w := range g.others {
			if b := skShare(span, w, wsum); b > 0 { // rounds DOWN
				others[word] += b
			}
		}
	}
	return others
}

// saveKindsTop is one ranked package of a push: its fresh sealed KiB and the kind with the most bytes. No name.
type saveKindsTop struct {
	kib  int64
	kind string
}

// saveKindsPush is one push's measurement, as the record writes it.
type saveKindsPush struct {
	kib   map[string]int64 // fresh sealed KiB by save kind
	files map[string]int   // changed regular files by save kind
	top   []saveKindsTop   // ranks 1.. by fresh sealed bytes
	// NWP-20270104-13: the "other" kind by saveOtherWords.
	other      map[string]int64 // fresh sealed KiB, each word rounded down on its own
	otherFiles map[string]int   // changed regular files
}

// measureSaveKinds is this push's measurement: attributeFresh's figures, the walk's changed files and the top packages
// ranked by fresh sealed bytes. The package names are dropped here; only ranks, KiB and kinds leave this function.
func measureSaveKinds(a *pkgAcct, fresh map[int]int64) *saveKindsPush {
	kinds, pkgs := attributeFresh(a, fresh)
	p := &saveKindsPush{kib: map[string]int64{}, files: map[string]int{}, other: map[string]int64{}, otherFiles: map[string]int{}}
	for k, b := range kinds {
		p.kib[k] = b >> 10
	}
	for w, b := range attributeFreshOther(a, fresh) {
		p.other[w] = b >> 10
	}
	if a != nil {
		for k, n := range a.files {
			p.files[k] = n
		}
		for w, n := range a.otherFiles {
			p.otherFiles[w] = n
		}
	}
	type ranked struct {
		pkg   string
		bytes int64
		kind  string
	}
	var rs []ranked
	for pkg, pf := range pkgs {
		r := ranked{pkg: pkg, bytes: pf.bytes}
		var most int64 = -1
		for _, k := range saveKindWords { // the fixed order breaks a tie between kinds
			if pf.kinds[k] > most {
				most, r.kind = pf.kinds[k], k
			}
		}
		if r.bytes > 0 {
			rs = append(rs, r)
		}
	}
	sort.Slice(rs, func(i, j int) bool {
		if rs[i].bytes != rs[j].bytes {
			return rs[i].bytes > rs[j].bytes
		}
		return rs[i].pkg < rs[j].pkg
	})
	for i := 0; i < len(rs) && i < saveKindsTopN; i++ {
		p.top = append(p.top, saveKindsTop{kib: rs[i].bytes >> 10, kind: rs[i].kind})
	}
	return p
}

// saveKindsPairs prints one count per save kind, in saveKindWords' order.
func saveKindsPairs(m map[string]int64) string {
	out := make([]string, 0, len(saveKindWords))
	for _, k := range saveKindWords {
		out = append(out, fmt.Sprintf("%s=%d", k, m[k]))
	}
	return strings.Join(out, " ")
}

// saveOtherPairs prints one count per word of the "other" split, in saveOtherWords' order.
func saveOtherPairs(m map[string]int64) string {
	out := make([]string, 0, len(saveOtherWords))
	for _, w := range saveOtherWords {
		out = append(out, fmt.Sprintf("%s=%d", w, m[w]))
	}
	return strings.Join(out, " ")
}

// skPairsRe is the pattern of one count per word, in the words' order.
func skPairsRe(words []string) string {
	out := make([]string, 0, len(words))
	for _, k := range words {
		out = append(out, regexp.QuoteMeta(k)+`=([0-9]{1,18})`)
	}
	return strings.Join(out, " ")
}

// The four line shapes of a record, built from the fixed word lists.
var (
	saveKindsPairsRe = skPairsRe(saveKindWords)
	saveOtherPairsRe = skPairsRe(saveOtherWords)
	saveKindsOtherRe = regexp.MustCompile(`^v=1 other kib ` + saveOtherPairsRe + ` sum kib ` + saveOtherPairsRe + ` files ` +
		saveOtherPairsRe + `$`)
	saveKindsPushRe = regexp.MustCompile(`^v=1 t=([0-9]{1,18}) saves=([0-9]{1,18}) kib ` + saveKindsPairsRe + `$`)
	saveKindsSumRe  = regexp.MustCompile(`^v=1 sum kib ` + saveKindsPairsRe + ` files ` + saveKindsPairsRe + `$`)
	saveKindsTopRe  = regexp.MustCompile(`^v=1 top ([0-9]{1,2})=([0-9]{1,18}):(` + strings.Join(saveKindWords, "|") + `)$`)
)

// saveKindsLines returns a record's lines when every line has its shape: the push line, the sum line, the other line,
// then top lines of ranks 1, 2, ... up to saveKindsTopN. One final newline is allowed; a blank line, an extra field, a
// missing or misplaced other line or any other line makes the record unreadable (nil).
func saveKindsLines(text string) []string {
	if len(text) > saveKindsMax {
		return nil
	}
	lines := strings.Split(strings.TrimSuffix(text, "\n"), "\n")
	if len(lines) < 3 || len(lines) > 3+saveKindsTopN {
		return nil
	}
	if !saveKindsPushRe.MatchString(lines[0]) || !saveKindsSumRe.MatchString(lines[1]) {
		return nil
	}
	if !saveKindsOtherRe.MatchString(lines[2]) {
		return nil
	}
	for i, l := range lines[3:] {
		m := saveKindsTopRe.FindStringSubmatch(l)
		if m == nil || m[1] != strconv.Itoa(i+1) {
			return nil
		}
	}
	return lines
}

// saveKindsRead reads one record, bounded. present is false only when the file does not exist.
func saveKindsRead(p string) (lines []string, present bool) {
	f, err := os.Open(p)
	if err != nil {
		return nil, !os.IsNotExist(err)
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, saveKindsMax+1))
	if err != nil {
		return nil, true
	}
	return saveKindsLines(string(b)), true
}

// saveKindsRecord is the text of the record after one push: this push, the session's sum with this push added, the
// "other" kind's split (this push, and the session's sum with this push added), and the ranked packages. prev is the record's previous lines; nil (none, or not readable) starts the sum again.
func saveKindsRecord(prev []string, p *saveKindsPush, now time.Time) string {
	if p == nil {
		p = &saveKindsPush{}
	}
	var saves int64
	sumKiB, sumFiles := map[string]int64{}, map[string]int64{}
	oSumKiB, oSumFiles := map[string]int64{}, map[string]int64{}
	var m0, m1, m2 []string
	if len(prev) >= 3 {
		m0, m1 = saveKindsPushRe.FindStringSubmatch(prev[0]), saveKindsSumRe.FindStringSubmatch(prev[1])
		m2 = saveKindsOtherRe.FindStringSubmatch(prev[2])
	}
	if m0 != nil && m1 != nil && m2 != nil {
		saves, _ = strconv.ParseInt(m0[2], 10, 64)
		n := len(saveKindWords)
		for i, k := range saveKindWords {
			sumKiB[k], _ = strconv.ParseInt(m1[1+i], 10, 64)
			sumFiles[k], _ = strconv.ParseInt(m1[1+n+i], 10, 64)
		}
		o := len(saveOtherWords) // m2: this push's KiB, then the sum's KiB, then its files
		for i, w := range saveOtherWords {
			oSumKiB[w], _ = strconv.ParseInt(m2[1+o+i], 10, 64)
			oSumFiles[w], _ = strconv.ParseInt(m2[1+2*o+i], 10, 64)
		}
	}
	for _, k := range saveKindWords {
		sumKiB[k] += p.kib[k]
		sumFiles[k] += int64(p.files[k])
	}
	for _, w := range saveOtherWords {
		oSumKiB[w] += p.other[w]
		oSumFiles[w] += int64(p.otherFiles[w])
	}
	var b strings.Builder
	fmt.Fprintf(&b, "v=1 t=%d saves=%d kib %s\n", now.Unix(), saves+1, saveKindsPairs(p.kib))
	fmt.Fprintf(&b, "v=1 sum kib %s files %s\n", saveKindsPairs(sumKiB), saveKindsPairs(sumFiles))
	fmt.Fprintf(&b, "v=1 other kib %s sum kib %s files %s\n", saveOtherPairs(p.other), saveOtherPairs(oSumKiB),
		saveOtherPairs(oSumFiles))
	for i, t := range p.top {
		fmt.Fprintf(&b, "v=1 top %d=%d:%s\n", i+1, t.kib, t.kind)
	}
	return b.String()
}

// saveKindsLabelOf returns the label of a NOWHERE_PUSH_STAT path whose base name is pushstat.<label>, or "".
func saveKindsLabelOf(statPath string) string {
	base := filepath.Base(statPath)
	if !strings.HasPrefix(base, "pushstat.") {
		return ""
	}
	label := strings.TrimPrefix(base, "pushstat.")
	for _, l := range saveKindsLabels {
		if l == label {
			return label
		}
	}
	return ""
}

// writeSaveKinds writes the record of one push to dir/save-kinds.<label>, through a temp file in the same dir and a
// rename. Every error is ignored: a diagnostic never fails a seal, and nothing is printed.
func writeSaveKinds(dir, label string, p *saveKindsPush, now time.Time) {
	path := filepath.Join(dir, saveKindsPrefix+label)
	prev, _ := saveKindsRead(path)
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, []byte(saveKindsRecord(prev, p, now)), 0600); err != nil {
		os.Remove(tmp)
		return
	}
	if err := os.Rename(tmp, path); err != nil {
		os.Remove(tmp)
	}
}

// saveKindsAttributed reports whether a push attributed anything: a KiB or changed-files figure above 0, or a top line.
func saveKindsAttributed(p *saveKindsPush) bool {
	if p == nil {
		return false
	}
	for _, k := range saveKindWords {
		if p.kib[k] > 0 || p.files[k] > 0 {
			return true
		}
	}
	return len(p.top) > 0
}

// writeSaveKindsFromEnv writes this push's record beside NOWHERE_PUSH_STAT when its base name is pushstat.<label> of
// one of the five scopes; otherwise it writes nothing. pushProfile calls it beside writePushStatFromEnv. Since
// NWP-20270104-14 an unchanged scope writes no record: a nil p (an early return that publishes, or the full-tar arm)
// and a push that attributed nothing (saveKindsAttributed) leave the file as it was, so `saves=` counts the saves that
// sealed bytes or changed files, and the day summary's kinds (daySummarySaveKinds) reads no record of this run for it.
func writeSaveKindsFromEnv(p *saveKindsPush) {
	if !saveKindsAttributed(p) { // NWP-20270104-14: an unchanged scope writes no record
		return
	}
	statPath := os.Getenv("NOWHERE_PUSH_STAT")
	label := saveKindsLabelOf(statPath)
	if statPath == "" || label == "" {
		return
	}
	writeSaveKinds(filepath.Dir(statPath), label, p, time.Now())
}

// removeSaveKinds removes every save-kinds.* record under dest, the temp files included. Both sign-in sites call it
// after resetSealSignals, beside forgetShrinkIntents, so a session never reads the last one's counts. Since
// NWP-20270104-14 handleLogout also calls it at a landed sign-out, beside daySummaryForget, so the records do not
// outlive the session on the state tmpfs; a power-off or END-UNSAVED still leaves them to the next sign-in.
func removeSaveKinds(dest string) {
	ms, _ := filepath.Glob(filepath.Join(dest, saveKindsPrefix+"*"))
	for _, m := range ms {
		os.Remove(m)
	}
}

// mergeSaveKinds sets save_kinds_<label> for each record in dest, at session scope only: the record's lines joined by
// ';' when every line has its shape and the file is at most saveKindsMax bytes, else "unreadable". No file, no key. It
// deletes every save_kinds_ key the caller sent first, in every scope, so a chooser-sent key never stands in for it.
func mergeSaveKinds(status map[string]string, dest string, deviceScope bool) {
	for k := range status { // a nil map ranges zero times
		if strings.HasPrefix(k, saveKindsKey) {
			delete(status, k)
		}
	}
	if deviceScope || status == nil {
		return
	}
	for _, label := range saveKindsLabels {
		lines, present := saveKindsRead(filepath.Join(dest, saveKindsPrefix+label))
		switch {
		case !present:
		case lines == nil:
			status[saveKindsKey+label] = "unreadable"
		default:
			status[saveKindsKey+label] = strings.Join(lines, ";")
		}
	}
}
