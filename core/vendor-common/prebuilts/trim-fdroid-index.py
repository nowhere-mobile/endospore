#!/usr/bin/env python3
# trim-fdroid-index.py -- Phase A of "store installs any F-Droid app" (docs/store-fdroid-search.md).
#
# Fetch F-Droid's index-v2.json, VERIFY its authenticity against F-Droid's PINNED repo signing cert (via the
# JAR-signed entry.jar -> its sha256 of index-v2.json), trim EVERY app to the Nowhere trimmed-index schema (a
# schema-1 `catalog` the daemon already parses), and emit a COMPACT trimmed-index.json. This job is the TRUST
# ROOT: `verify_entry_jar` and the pin below are the ONLY place F-Droid's index authenticity is established;
# curate-catalog.py (12 hand-checked apps) loads this script and verifies through the same `verify_entry_jar`
# (decided 2026-10-20), and an automated ~4000-app mirror MUST verify the repo signature.
#
# Signing the output (sign-catalog.sh with the INDEX key -- a SEPARATE ed25519 key from catalogPubKey) and the
# icon pack are SEPARATE later steps in Phase A. This tool only produces + verifies the trimmed JSON.
#
#   trim-fdroid-index.py OUT.json [--abi arm64-v8a] [--index index-v2.json --entry entry.jar] [--vendors FILE]
#                        [--prev FILE]
#
# Without --index/--entry it fetches entry.jar + index-v2.json from f-droid.org/repo and verifies both.
#
# VENDOR REPOSITORIES (NWP-20261223-10; docs/product-decisions.md 2026-12-01, "nApps lists apps from vendor-run F-Droid
# repositories ..."). --vendors FILE (default: fdroid-vendor-repos.txt beside this script) lists `<id> <base> <pin>`
# lines. The whole file is parsed before any fetch; a malformed one is FATAL. Each vendor is then fetched and
# verified the way main is, against ITS OWN pin. Unlike main, a vendor failure (fetch, signature, pin, sha256,
# malformed index) REFUSES only that repository and the run goes on; an index more than 90 days old is skipped.
# Its apps are merged with `source: <id>` and an iconRef under its own base (build-icon-pack.py fetches it from
# there, NWP-20261214-04); a package main also serves keeps main's entry.
#
# THE STAMP (NWP-20261214-07). A phone installs a refreshed index only when its `generated` is STRICTLY newer than the
# one it holds (core/agent/index.go), and `generated` was F-Droid main's own timestamp -- so a change that came only
# from a vendor repository (a repository added, a vendor app updated) carried the old stamp and no phone took it until
# F-Droid next published. --prev FILE names the index this job last wrote (publish-fdroid-index.sh passes its own
# OUT.json, read before it is overwritten); stamp() then keeps the stamp moving with the content and never backwards:
# the same entries keep max(main's stamp, the previous stamp); different entries take main's stamp when it is newer
# than the previous one, else the publish time (at least the previous stamp + 1). Without --prev, or with a previous
# index that is missing, unreadable or stamped more than a day ahead of now, the stamp is main's, as before.
# REQUIRES jarsigner + keytool (JDK) on PATH for the entry.jar signature + cert-fingerprint check.
import sys, os, json, time, tempfile, shutil, subprocess, hashlib, zipfile, re, posixpath, urllib.request, urllib.parse
import http.client

FDROID = "https://f-droid.org/repo"

# F-Droid.org repo signing-cert SHA-256 -- the trust anchor. This is the widely-published f-droid.org/repo
# fingerprint; it is also the signer of the F-Droid client (== org.fdroid.fdroid's signingCert in our catalog).
# TODO(release): re-confirm against fdroidserver / the F-Droid client's baked repo config before shipping.
FDROID_REPO_CERT_SHA256 = "43238d512c1e5eb2d6569f4a3afbf5523418b82e0a3ed1552770abb9a9c9ccab"


VENDORS_DEFAULT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fdroid-vendor-repos.txt")
VENDOR_RESERVED_IDS = ("fdroid", "nowhere", "play")       # main's source, our own apps, the Play store
VENDOR_MAX_AGE_DAYS = 90


def under_base(url, base):
    """Host allow-list: every apk url (+ its iconRef) MUST live under its repository's base. A plain startswith
    on base + "/" + name is true by construction, so it is checked structurally: https, the base's exact host, no
    params/query/fragment/backslash, and a path under the base's that survives normpath unchanged (no `..` or `.`
    segment, no sibling such as /repo2 for /repo)."""
    if "\\" in url or "\\" in base:
        return False
    u, b = urllib.parse.urlparse(url), urllib.parse.urlparse(base)
    if u.scheme != "https" or b.scheme != "https" or not b.netloc or u.netloc != b.netloc \
            or u.params or u.query or u.fragment:
        return False
    prefix = b.path.rstrip("/") + "/"
    return u.path.startswith(prefix) and posixpath.normpath(u.path).startswith(prefix) \
        and posixpath.normpath(u.path) == u.path


def under_repo(url):
    """under_base for F-Droid's main repository: https://f-droid.org/repo/ only."""
    return under_base(url, FDROID)


def _vendor_base_ok(base):
    """A vendor base: https, a lowercase host with no user or port, a normalised path, no query or fragment."""
    if "\\" in base or "?" in base or "#" in base or ";" in base or "%" in base:
        return False
    u = urllib.parse.urlparse(base)
    if u.scheme != "https" or not u.hostname or u.netloc != u.hostname:
        return False
    return u.path.startswith("/") and posixpath.normpath(u.path) == u.path and u.path != "/"


def parse_vendors(path):
    """[(id, base, pin), ...] in file order. Every line is checked before anything is fetched: a malformed line, a
    reserved or duplicate id, or a non-https base is FATAL. Blank lines and full-line `#` comments are ignored."""
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.read().splitlines()
    except (OSError, UnicodeDecodeError) as e:
        sys.exit("FATAL cannot read the vendor repository list %s: %s" % (path, type(e).__name__))
    out, seen = [], set()
    for n, line in enumerate(lines, 1):
        t = line.strip()
        if not t or t.startswith("#"):
            continue
        f = t.split()
        if len(f) != 3:
            sys.exit("FATAL %s line %d: want <id> <repo base URL> <signing-cert SHA-256>, got %d fields"
                     % (path, n, len(f)))
        vid, base, pin = f
        if not re.fullmatch(r"[a-z][a-z0-9-]{1,23}", vid):
            sys.exit("FATAL %s line %d: id is not [a-z][a-z0-9-]{1,23}" % (path, n))
        if vid in VENDOR_RESERVED_IDS:
            sys.exit("FATAL %s line %d: id %s is reserved" % (path, n, vid))
        if vid in seen:
            sys.exit("FATAL %s line %d: duplicate id %s" % (path, n, vid))
        base = base[:-1] if base.endswith("/") else base
        if not _vendor_base_ok(base):
            sys.exit("FATAL %s line %d: base is not an https URL with a host and a path, without a query or "
                     "fragment" % (path, n))
        if not re.fullmatch(r"[0-9a-f]{64}", pin):
            sys.exit("FATAL %s line %d: pin is not 64 lowercase hex" % (path, n))
        if pin == FDROID_REPO_CERT_SHA256:
            sys.exit("FATAL %s line %d: pin is F-Droid main's certificate, not a vendor's" % (path, n))
        seen.add(vid)
        out.append((vid, base, pin))
    return out


def _sh(*args):
    return subprocess.run(args, capture_output=True, text=True)


def _fetch(url, dest):
    sys.stderr.write("fetch %s\n" % url)
    with urllib.request.urlopen(url, timeout=300) as r, open(dest, "wb") as f:
        f.write(r.read())


def verify_entry_jar(entry_jar, *, pin=FDROID_REPO_CERT_SHA256):
    """entry.jar is JAR-signed by its repo key. Verify (1) the JAR signature is cryptographically valid AND
    (2) the signer cert's SHA-256 equals `pin` (default: our pinned F-Droid repo cert; a vendor passes its own,
    and curate-catalog.py's one-argument call keeps the default). Abort on any failure -- this is the trust
    root. NB: F-Droid signs with a SELF-SIGNED cert (no CA chain -- normal for Android/F-Droid; trust is by
    PINNING the fingerprint, not a CA path), so we do NOT use `jarsigner -strict` (it errors on self-signed). The
    fingerprint pin below -- not a CA chain -- is what establishes trust."""
    r = _sh("jarsigner", "-verify", entry_jar)
    out = ((r.stdout or "") + (r.stderr or "")).lower()
    if "jar verified" not in out or "jar is unsigned" in out or "not verif" in out:
        sys.exit("FATAL entry.jar signature did not verify:\n%s" % ((r.stdout or "") + (r.stderr or ""))[:500])
    r = _sh("keytool", "-printcert", "-jarfile", entry_jar)
    m = re.search(r"SHA256:\s*([0-9A-Fa-f:]+)", r.stdout or "")
    if not m:
        sys.exit("FATAL could not read entry.jar signer cert fingerprint:\n%s" % (r.stdout or r.stderr)[:400])
    got = m.group(1).replace(":", "").lower()
    if got != pin:
        sys.exit("FATAL entry.jar signer %s != pinned repo cert %s" % (got, pin))
    sys.stderr.write("entry.jar VERIFIED: JAR sig valid + signer == pinned repo cert %s..\n" % pin[:12])


def load_verified_index(cachedir, index_arg, entry_arg, *, base=FDROID, pin=FDROID_REPO_CERT_SHA256, name="fdroid"):
    """Return (index-v2 dict, timestamp-ms). Chain: verify entry.jar (signed, signer == pin) -> it names
    index-v2.json + its sha256 -> fetch index-v2.json from under base -> confirm its sha256 matches. So the index is
    trusted transitively. `name` keeps each repository's downloads apart in cachedir."""
    entry_jar = entry_arg or os.path.join(cachedir, name + "-entry.jar")
    if not entry_arg:
        _fetch(base + "/entry.jar", entry_jar)
    verify_entry_jar(entry_jar, pin=pin)
    with zipfile.ZipFile(entry_jar) as z:
        entry = json.loads(z.read("entry.json"))
    idx_meta = entry["index"]                       # {name, sha256, size, numPackages}
    idx_name = idx_meta["name"].lstrip("/")
    idx_sha = (idx_meta["sha256"] or "").lower()
    if not under_base(base + "/" + idx_name, base):
        sys.exit("FATAL signed entry.json names an index outside its repository")
    index_json = index_arg or os.path.join(cachedir, name + "-index-v2.json")
    if not index_arg:
        _fetch(base + "/" + idx_name, index_json)
    with open(index_json, "rb") as f:                       # read ONCE: the bytes hashed are the bytes parsed
        data = f.read()
    got = hashlib.sha256(data).hexdigest()
    if got != idx_sha:
        sys.exit("FATAL index-v2.json sha256 %s != signed entry.json's %s (tampered/stale mirror)" % (got, idx_sha))
    sys.stderr.write("index-v2.json VERIFIED: sha256 matches the signed entry.json (%d bytes)\n" % len(data))
    return json.loads(data), int(entry.get("timestamp") or 0)


# --- per-app trim. Mirrors curate-catalog.py's loc/pick_version/entry_for (canonical-apk tie-break) + adds
#     minSdk / nativecode / antiFeatures + a REQUIRED signer + host allow-list. TODO: dedupe into a shared module. ---
def loc(d):
    if isinstance(d, dict):
        for k in ("en-US", "en"):
            if k in d:
                return d[k]
        return next(iter(d.values()), "")
    return d if d is not None else ""


def pick_version(pkg, pkgobj, abi):
    vers = pkgobj.get("versions", {})
    cands = [(v.get("manifest", {}).get("versionCode"), v) for v in vers.values()
             if v.get("manifest", {}).get("versionCode")]
    if not cands:
        return None
    maxvc = max(c[0] for c in cands)
    same = [v for vc, v in cands if vc == maxvc]
    canonical = "%s_%d.apk" % (pkg, maxvc)

    def score(v):
        nc = v.get("manifest", {}).get("nativecode") or []
        abi_s = 2 if not nc else (1 if abi in nc else 0)
        fo = v.get("file")
        fn = fo.get("name") if isinstance(fo, dict) else ""   # a malformed `file` is the guard's to refuse
        canon_s = 1 if (fn if isinstance(fn, str) else "").lstrip("/") == canonical else 0
        return (abi_s, canon_s)

    same.sort(key=score, reverse=True)
    return maxvc, same[0]


# Q079 (docs/product-decisions.md, 2026-10-20): the trim ships every entry as ONE `base.apk`, so a version that is more
# than one file, or not an APK, would install incompletely. This is a fail-closed guard against a format change at
# F-Droid, not a filter on today's index (F-Droid lists one file per version). Only `file` is installable: `src` is the
# source tarball and, like releaseChannels / whatsNew / antiFeatures, is deliberately not a reason to refuse.
NOT_SINGLE_APK_KEYS = ("splits", "apks", "files", "obbMainFile", "obbPatchFile",
                       "obbMainFileSha256", "obbPatchFileSha256")


def single_apk(v):
    if any(v.get(k) for k in NOT_SINGLE_APK_KEYS):          # checked first: a null/absent `file` must not hide them
        return False
    f = v.get("file")
    if f is None:
        return True                                         # absent / null: the `nofile` gate refuses it
    if not isinstance(f, dict):
        return False
    name = f.get("name")
    if name is not None and not isinstance(name, str):
        return False
    if name and not re.split("[?#]", name)[0].lower().endswith(".apk"):   # a ?/# name is `badurl`'s to refuse
        return False
    return True


def trim_entry(pkg, pkgobj, abi, *, base=FDROID, source="fdroid"):
    pv = pick_version(pkg, pkgobj, abi)
    if not pv:
        return None, "noversion"
    vc, v = pv
    if not single_apk(v):
        return None, "notsingleapk"
    f = v.get("file") or {}
    name = (f.get("name") or "").lstrip("/")
    sha = (f.get("sha256") or "").lower()
    size = int(f.get("size") or 0)
    if not name or len(sha) != 64:
        return None, "nofile"
    man = v.get("manifest", {})
    shas = (man.get("signer") or {}).get("sha256") or []
    signer = shas[0].lower() if (shas and isinstance(shas[0], str)) else ""
    if len(signer) != 64:                                   # REQUIRE a signer -- fail-closed (never ship an
        return None, "nosigner"                             # entry whose install would silently skip the gate)
    url = base + "/" + name
    if not under_base(url, base):                           # host allow-list (apk), under its own repository
        return None, "badurl"
    meta = pkgobj.get("metadata", {})
    cats = meta.get("categories") or []
    iconRef = ""
    ic = meta.get("icon")                                    # a vendor's icon too: the pack fetches it under its base
    if isinstance(ic, dict):
        one = loc(ic)
        nm = one.get("name", "") if isinstance(one, dict) else ""
        if nm:
            iconRef = base + nm                              # icon `name` carries a leading slash, no /repo
            if not under_base(iconRef, base):               # host allow-list (icon), under its own repository
                iconRef = ""
    af = v.get("antiFeatures") or {}                         # per-version in index-v2 (feature -> localized reason)
    e = {
        "pkg": pkg,
        "versionCode": vc,
        "versionName": man.get("versionName", "") or "",
        "label": loc(meta.get("name")) or pkg,
        "category": (cats[0] if cats else "Apps"),
        "description": (loc(meta.get("summary")) or "").strip(),
        "sizeBytes": size,
        "source": source,
        "signingCert": signer,
        "iconRef": iconRef,
        "minSdk": int((man.get("usesSdk") or {}).get("minSdkVersion") or 0),
        "nativecode": man.get("nativecode") or [],
        "antiFeatures": sorted(af.keys()) if isinstance(af, dict) else list(af),
        "apks": [{"name": "base.apk", "url": url, "sha256": sha, "size": size}],
    }
    return e, None


def _now():
    return time.time()


def _exit_reason(e):
    """A bounded reason for a vendor's verification exit -- never the downloaded content or the tool output."""
    m = str(e.code)
    for prefix, why in (("FATAL entry.jar signer ", "certificate is not the pinned one"),
                        ("FATAL entry.jar signature did not verify", "entry.jar signature did not verify"),
                        ("FATAL could not read entry.jar signer cert", "no signer certificate fingerprint"),
                        ("FATAL index-v2.json sha256 ", "index sha256 does not match entry.json"),
                        ("FATAL signed entry.json names an index outside", "index outside its repository")):
        if m.startswith(prefix):
            return why
    return "verification failed"


def _refused(vid, why):
    sys.stderr.write("vendor %s: REFUSED %s\n" % (vid, why))
    return None


def vendor_entries(vendor, cachedir, abi, now):
    """One vendor repository behind one refusal boundary: load + verify against ITS pin, the 90-day age check, and
    the trim of every package into a staged list. Returns (entries, skip) only when all of it succeeded; any
    failure refuses the whole repository (None, a stderr line) and never exits the run."""
    vid, base, pin = vendor
    try:
        idx, ts_ms = load_verified_index(cachedir, None, None, base=base, pin=pin, name="vendor-" + vid)
    except SystemExit as e:
        return _refused(vid, _exit_reason(e))
    except (OSError, http.client.HTTPException) as e:       # URLError is an OSError; a truncated body is not
        return _refused(vid, "fetch failed (%s)" % type(e).__name__)
    except (zipfile.BadZipFile, ValueError, KeyError, TypeError, AttributeError):
        return _refused(vid, "malformed entry.json or index")
    if isinstance(ts_ms, bool) or not isinstance(ts_ms, int) or ts_ms <= 0:
        return _refused(vid, "entry.json has no timestamp")
    age_s = now - ts_ms / 1000.0
    if age_s > VENDOR_MAX_AGE_DAYS * 86400:
        sys.stderr.write("vendor %s: index %d days old, skipped\n" % (vid, int(age_s // 86400)))
        return None
    try:
        if not isinstance(idx, dict) or not isinstance(idx.get("packages"), dict):
            raise TypeError("packages")
        staged, skip = [], {}
        for pkg, po in idx["packages"].items():
            if not isinstance(pkg, str) or not isinstance(po, dict):
                raise TypeError("package")
            e, why = trim_entry(pkg, po, abi, base=base, source=vid)
            if e:
                staged.append(e)
            else:
                skip[why] = skip.get(why, 0) + 1
    except (ValueError, KeyError, TypeError, AttributeError):
        return _refused(vid, "malformed index")
    return staged, skip


def stamp(source_s, entries, prev_path, now):
    """Return (generated, why): see THE STAMP in the header. source_s is main's stamp in seconds."""
    if not prev_path:
        return source_s, "main's stamp"
    try:
        with open(prev_path) as f:
            prev = json.load(f)
    except FileNotFoundError:
        return source_s, "main's stamp; no previous index"
    except (OSError, ValueError):
        return source_s, "main's stamp; previous index unreadable"
    pg = prev.get("generated") if isinstance(prev, dict) else None
    if isinstance(pg, bool) or not isinstance(pg, int) or pg <= 0 or pg > now + 86400:
        return source_s, "main's stamp; previous stamp %r ignored" % (pg,)
    if prev.get("entries") == entries:
        return max(source_s, pg), "entries unchanged"
    if source_s > pg:
        return source_s, "entries changed; main's stamp is newer"
    return max(int(now), pg + 1), "entries changed; main's stamp is not newer: the publish time"


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit("usage: trim-fdroid-index.py OUT.json [--abi ABI] [--index F --entry F] [--vendors FILE] [--prev FILE]")
    out = args.pop(0)
    abi = "arm64-v8a"
    index_arg = entry_arg = None
    vendors_path = VENDORS_DEFAULT
    prev_path = None
    while args:
        a = args.pop(0)
        if a == "--abi":
            abi = args.pop(0)
        elif a == "--index":
            index_arg = args.pop(0)
        elif a == "--entry":
            entry_arg = args.pop(0)
        elif a == "--vendors":
            vendors_path = args.pop(0)
        elif a == "--prev":
            prev_path = args.pop(0)
        else:
            sys.exit("unknown arg " + a)
    vendors = parse_vendors(vendors_path)                  # the whole list is checked before anything is fetched

    cachedir = tempfile.mkdtemp()                           # 0700 by construction; the fixed names live only in it
    try:
        idx, ts_ms = load_verified_index(cachedir, index_arg, entry_arg)
        now = _now()
        staged = [(v[0], vendor_entries(v, cachedir, abi, now)) for v in vendors]
    finally:
        shutil.rmtree(cachedir, ignore_errors=True)
    pkgs = idx.get("packages", {})
    entries, skip = [], {}
    for pkg, po in pkgs.items():
        e, why = trim_entry(pkg, po, abi)
        if e:
            entries.append(e)
        else:
            skip[why] = skip.get(why, 0) + 1
    # Merge: main's entries first; a vendor package main also serves keeps main's (dupmain); between vendors the
    # earlier line wins (dupvendor). A refused or skipped vendor contributes nothing, not even a package name.
    main_pkgs = {e["pkg"] for e in entries}
    taken = set(main_pkgs)
    vsum = []
    for vid, got in staged:
        n = {"apps": 0, "dupmain": 0, "dupvendor": 0, "skipped": 0}
        if got is None:
            vsum.append("%s refused-or-stale" % vid)
            continue
        ves, vskip = got
        n["skipped"] = sum(vskip.values())
        for e in ves:
            if e["pkg"] in main_pkgs:
                n["dupmain"] += 1
            elif e["pkg"] in taken:
                n["dupvendor"] += 1
            else:
                entries.append(e)
                taken.add(e["pkg"])
                n["apps"] += 1
        vsum.append("%s apps=%d dupmain=%d dupvendor=%d skipped=%d"
                    % (vid, n["apps"], n["dupmain"], n["dupvendor"], n["skipped"]))
    entries.sort(key=lambda e: e["pkg"])                    # stable order; the daemon search re-ranks anyway
    source_s = int(ts_ms / 1000) if ts_ms else int(now)     # F-Droid timestamp is ms; daemon wants s
    generated, why = stamp(source_s, entries, prev_path, now)   # read BEFORE out is written: --prev may be out
    catalog = {"schema": 1, "ring": "stable", "generated": generated, "entries": entries}
    with open(out, "w", newline="\n") as f:
        json.dump(catalog, f, separators=(",", ":"))        # COMPACT -- ~4000 apps would balloon at indent=2
        f.write("\n")
    sys.stderr.write("wrote %s: %d apps (from %d packages; skipped %s; vendors [%s]; generated %d, %s) -> %d bytes\n"
                     % (out, len(entries), len(pkgs), skip, "; ".join(vsum), generated, why, os.path.getsize(out)))


if __name__ == "__main__":
    main()
