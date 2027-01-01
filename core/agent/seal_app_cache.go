package main

import (
	"maps"
	"path/filepath"
	"strings"
)

// NWP-20270104-05: an app's cache/ and code_cache/ folders are not saved. docs/product-decisions.md, "2026-12-20 --
// DECIDED: saves stop carrying app caches (`cache/`, `code_cache/`); the "other" folders keep being saved until they
// are split". Every scope is covered (CE, DE, Android/data and Android/obb, the On-demand hold). Each seal walker keeps
// the folder itself as an empty directory entry, so a restore brings it back empty with its mode, and leaves out
// everything below it. An old head that holds cache files still restores them; its next save drops them. That holds
// for a parked app too (NWP-20270108-05): the #media essential carry (carryMediaEssentialRels) leaves out a rel inside
// an app's cache folder. The media lander has no such rule, so it still lands these files in the app's hold from a head
// that has not been saved again (NWP-20261223-24; docs/backlog.md, the row "A save carries every app's `cache/` and
// `code_cache/` folders ...").

// appCacheKeepPkgs is the decision's exception list: packages whose cache/ and code_cache/ are still saved. It ships
// EMPTY. A package goes in only for an app found to keep something real in its cache folders, with that evidence.
var appCacheKeepPkgs = map[string]bool{}

// isAppCacheRel reports whether rel (relative to a scope root) is an app's cache/ or code_cache/ folder (dir) or a
// path below one (inside). The folder must be the component right after a real package (one with a dot, or
// "android"), as sealWriterParts finds it, so files/cache, cache2, DCIM/cache and a rel with no package are neither.
// A held rel follows the same rule, its package checked here too. A package in appCacheKeepPkgs is neither.
//
// shared says the root is shared storage (the #media scope, isSharedMediaScope), not app data (NWP-20270107-12). There
// the top folders are the person's own, whatever their names: `example.com`, `android` or the app-data hold's shape is
// no app, so a rel whose first component is not exactly "Android" is neither. Only Android/data/<pkg>,
// Android/obb/<pkg> and the hold under them hold app folders there, and those keep the rule above. With shared false
// every top folder is a package's.
func isAppCacheRel(rel string, shared bool) (dir, inside bool) {
	if shared && !strings.HasPrefix(filepath.ToSlash(rel), "Android/") {
		return false, false
	}
	pkg, held, next := sealWriterParts(rel)
	if next != "cache" && next != "code_cache" || appCacheKeepPkgs[pkg] {
		return false, false
	}
	if !strings.Contains(pkg, ".") && pkg != "android" {
		return false, false // sealWriterParts returns a held name unchecked: a held folder with no real package is kept
	}
	parts := strings.Split(strings.Trim(filepath.ToSlash(rel), "/"), "/")
	at := 1 // <pkg>/<next> at a scope root (CE, DE)
	switch {
	case held && parts[0] == "Android":
		at = 5 // Android/data|obb/<chooser>/.nowhere-odhold/<pkg>/<next>
	case held:
		at = 3 // <chooser>/.nowhere-odhold/<pkg>/<next>
	case parts[0] == "Android":
		if parts[1] != "data" && parts[1] != "obb" {
			return false, false // Android/media/<pkg> is shared media, not an app's own folder
		}
		at = 3 // Android/data|obb/<pkg>/<next>
	}
	if len(parts) <= at || parts[at] != next {
		return false, false
	}
	return len(parts) == at+1, len(parts) > at+1
}

// guardHead is the stored head as the shrink guard judges it: chunks, their sealed bytes, the per-package bytes and the
// deferred records, all without the app cache files the head names. cacheFiles is how many files were left out.
type guardHead struct {
	chunks     int
	bytes      int64
	pkg        map[string]int64
	deferred   map[string]deferredFile
	cacheFiles int
}

// headWithoutAppCache takes every file inside an app's cache/ or code_cache/ off a stored shared-storage head, so the
// shrink guard decides as it would had the head never held them: a save leaves them out on purpose (NWP-20270108-05).
// Only those files leave. A folder entry is a chunk of its own, in no file's span, because every indexed file starts a
// new chunk; without the cache files the folder entries around them would have been one group. So the un-indexed chunks
// between two cache files go with them, and the group after the last one is counted with the group before the first when
// both lie in one top-level folder. Everything else counts as before. old is not changed.
func headWithoutAppCache(old chunkManifest) guardHead {
	g := guardHead{chunks: len(old.Chunks), pkg: old.Pkg, deferred: old.Deferred}
	measured := len(old.Sizes) == len(old.Chunks)
	for _, z := range old.Sizes {
		g.bytes += z
	}
	owner := make([]string, len(old.Chunks)) // the rel whose span holds the chunk, "" for none
	var cache []string
	for rel, r := range old.Ess {
		if r.S < 0 || r.E <= r.S || r.E > len(old.Chunks) {
			continue
		}
		for i := r.S; i < r.E; i++ {
			owner[i] = rel
		}
		if insideAppCache(rel) {
			cache = append(cache, rel)
		}
	}
	for rel := range old.Deferred {
		if insideAppCache(rel) {
			g.deferred = make(map[string]deferredFile, len(old.Deferred))
			for k, d := range old.Deferred {
				if !insideAppCache(k) {
					g.deferred[k] = d
				}
			}
			break
		}
	}
	if len(cache) == 0 {
		return g
	}
	g.cacheFiles = len(cache)
	drop := func(i int) {
		g.chunks--
		if measured {
			g.bytes -= old.Sizes[i]
		}
	}
	g.pkg = maps.Clone(old.Pkg)
	for _, rel := range cache {
		r, p := old.Ess[rel], attrPkgForRel(rel)
		for i := r.S; i < r.E; i++ {
			drop(i)
			if n, ok := g.pkg[p]; ok && measured {
				if n -= old.Sizes[i]; n > 0 {
					g.pkg[p] = n
				} else {
					delete(g.pkg, p)
				}
			}
		}
	}
	top := func(rel string) string { t, _, _ := strings.Cut(rel, "/"); return t }
	prev, lead := "", false // the last file before the run, and whether a folder group stands before its cache files
	for i := 0; i < len(owner); {
		if owner[i] != "" {
			prev = owner[i]
			i++
			continue
		}
		j := i
		for j < len(owner) && owner[j] == "" {
			j++
		}
		next := ""
		if j < len(owner) {
			next = owner[j]
		}
		switch after, before := prev != "" && insideAppCache(prev), next != "" && insideAppCache(next); {
		case after && before:
			for k := i; k < j; k++ {
				drop(k)
			}
		case after:
			if lead && next != "" && top(next) == top(prev) {
				g.chunks-- // one group with the one before the cache files; its bytes stay
			}
			lead = false
		default:
			lead = before
		}
		i = j
	}
	return g
}
