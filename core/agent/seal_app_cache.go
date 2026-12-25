package main

import (
	"path/filepath"
	"strings"
)

// NWP-20270104-05: an app's cache/ and code_cache/ folders are not saved. docs/product-decisions.md, "2026-12-20 --
// DECIDED: saves stop carrying app caches (`cache/`, `code_cache/`); the "other" folders keep being saved until they
// are split". Every scope is covered (CE, DE, Android/data and Android/obb, the On-demand hold). Each seal walker keeps
// the folder itself as an empty directory entry, so a restore brings it back empty with its mode, and leaves out
// everything below it. An old head that holds cache files still restores them; its next save drops them. That holds
// for an installed app only (NWP-20261223-24): a parked app's shared-storage cache files are carried from head to head
// by the #media essential carry, which has no app-cache arm, and land in its hold at every sign-in (docs/backlog.md,
// the row "A save carries every app's `cache/` and `code_cache/` folders ...").

// appCacheKeepPkgs is the decision's exception list: packages whose cache/ and code_cache/ are still saved. It ships
// EMPTY. A package goes in only for an app found to keep something real in its cache folders, with that evidence.
var appCacheKeepPkgs = map[string]bool{}

// isAppCacheRel reports whether rel (relative to a scope root) is an app's cache/ or code_cache/ folder (dir) or a
// path below one (inside). The folder must be the component right after a real package (one with a dot, or
// "android"), as sealWriterParts finds it, so files/cache, cache2, DCIM/cache and a rel with no package are neither.
// A held rel follows the same rule, its package checked here too. A package in appCacheKeepPkgs is neither.
func isAppCacheRel(rel string) (dir, inside bool) {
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
