package main

import "strings"

// NWP-20261120-44 (backlog: "A stored app whose split APKs come from two versions is refused at every sign-in ..."):
// an app's stored code is ONE set, replaced whole. The #apps stage is a tree of <pkg>/ dirs, each holding that
// package's APKs (base.apk and its splits) and its _meta. appcode_seal stages a package's live APKs all or nothing
// (stage_live_apks), and pushProfile's present-not-deleted carry (NOWHERE_CARRY_DEFERRED=1) carries every prior
// deferred entry the walk did not see. Rel by rel, that kept a split the new version no longer has beside the new
// base, and PackageInstaller refused the mixed set at every sign-in (frankel 0.5.60, NW-93d10124d97d). So a
// package with ANY APK in this walk has had its code re-staged, and no other APK of it is carried.

// apkSetPkg returns <pkg> when rel is one of a package's APKs in the #apps stage, "<pkg>/<name>.apk" with no deeper
// directory, and "" for anything else (_meta, manifest.tsv, a nested path, a bare ".apk" name).
func apkSetPkg(rel string) string {
	i := strings.IndexByte(rel, '/')
	if i <= 0 {
		return ""
	}
	name := rel[i+1:]
	if strings.IndexByte(name, '/') >= 0 || len(name) <= len(".apk") || !strings.HasSuffix(name, ".apk") {
		return ""
	}
	return rel[:i]
}

// restagedApkPkgs returns the packages with at least one APK the walk saw. A nil seen set (the legacy whole-tar
// path) returns nil: with no walk there is no evidence of a re-stage, so nothing is dropped.
func restagedApkPkgs(seen map[string]bool) map[string]bool {
	var out map[string]bool
	for rel, ok := range seen {
		if !ok {
			continue
		}
		if p := apkSetPkg(rel); p != "" {
			if out == nil {
				out = map[string]bool{}
			}
			out[p] = true
		}
	}
	return out
}
