"""Executes trim-fdroid-index.py's trust-root checks (NWP-20261019-35): the entry.jar signature + fingerprint pin,
the index sha256 against the signed entry.json, and trim_entry's signer / file / URL / single-APK refusals.

Vendor repositories (NWP-20261223-10): V1 the --vendors allowlist parse (and the shipped file's provenance comments),
V2 a vendor that fails its pin, signature, sha256, fetch or shape is REFUSED alone and the run goes on, V3 the 90-day
skip, V4 main wins a duplicate package and the earlier vendor wins between vendors, V5 a vendor entry's source,
signer, base check and an iconRef under its own base (NWP-20261214-04), V6 curate-catalog.py still verifies through
the default (main) pin. The trim, not publish-fdroid-index.sh, owns these behaviours; test-publish-fdroid-index.sh
pins that step 1 passes the list.

No network and no JDK: the script's `_sh` and `_fetch` are stubbed. Run from anywhere:
    python3 -I core/vendor-common/prebuilts/test_trim_fdroid_index.py            (what CI runs)
    python3 -I core/vendor-common/prebuilts/test_trim_fdroid_index.py --mutate   (every broken copy must be convicted)
"""
import atexit
import builtins
import contextlib
import hashlib
import http.client
import importlib.util
import io
import json
import os
import shutil
import subprocess
import sys
import re
import tempfile
import types
import unittest
import urllib.error
import urllib.parse
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.environ.get("TRIM_SCRIPT") or os.path.join(HERE, "trim-fdroid-index.py")


def _load(path):
    spec = importlib.util.spec_from_file_location("trim_fdroid_index_under_test", path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


T = _load(SCRIPT)
ROOT = tempfile.mkdtemp(prefix="test-trim-fdroid-")      # every temp of this process lives in here
atexit.register(shutil.rmtree, ROOT, True)
PIN = T.FDROID_REPO_CERT_SHA256
SIGNER = "AB" * 32
SHA = "cd" * 32


def _run(out_by_cmd):
    def fake(*args):
        return types.SimpleNamespace(stdout=out_by_cmd[args[0]], stderr="")
    return fake


def _colon(h):
    return ":".join(h[i:i + 2].upper() for i in range(0, len(h), 2))


def _jar_ok(fp=None):
    return _run({"jarsigner": "jar verified.\n",
                 "keytool": "Certificate fingerprints:\n\t SHA256: %s\n" % _colon(fp or PIN)})


def _exits(fn):
    try:
        fn()
    except SystemExit as e:
        return str(e.code)
    return None


class VerifyEntryJar(unittest.TestCase):
    def check(self, runner):
        old, T._sh = T._sh, runner
        try:
            return _exits(lambda: T.verify_entry_jar("x.jar"))
        finally:
            T._sh = old

    def test_pass(self):
        self.assertIsNone(self.check(_jar_ok()))

    def test_unsigned(self):
        self.assertIsNotNone(self.check(_run({"jarsigner": "jar is unsigned.\n", "keytool": ""})))

    def test_not_verified(self):
        self.assertIsNotNone(self.check(_run({"jarsigner": "something else\n", "keytool": ""})))

    def test_no_sha256_line(self):
        r = _run({"jarsigner": "jar verified.\n", "keytool": "Certificate fingerprints:\n\t SHA1: AA:BB\n"})
        self.assertIn("could not read", self.check(r))

    def test_wrong_fingerprint(self):
        self.assertIn("!= pinned", self.check(_jar_ok("00" * 32)))


class LoadVerifiedIndex(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=ROOT)
        self.addCleanup(tmp.cleanup)
        self.d = tmp.name
        self.index = os.path.join(self.d, "index-v2.json")
        with open(self.index, "w") as f:
            json.dump({"packages": {"a.b": {}}}, f)
        with open(self.index, "rb") as f:
            self.sha = hashlib.sha256(f.read()).hexdigest()
        self.jar = os.path.join(self.d, "entry.jar")
        self.old = T.verify_entry_jar
        T.verify_entry_jar = lambda j, **k: None

    def tearDown(self):
        T.verify_entry_jar = self.old

    def entry(self, sha):
        with zipfile.ZipFile(self.jar, "w") as z:
            z.writestr("entry.json", json.dumps(
                {"timestamp": 5, "index": {"name": "/index-v2.json", "sha256": sha}}))

    def test_mismatch_exits(self):
        self.entry("0" * 64)
        msg = _exits(lambda: T.load_verified_index(self.d, self.index, self.jar))
        self.assertIn("tampered", msg or "")

    def test_match_returns_index(self):
        self.entry(self.sha.upper())
        idx, ts = T.load_verified_index(self.d, self.index, self.jar)
        self.assertEqual(idx, {"packages": {"a.b": {}}})
        self.assertEqual(ts, 5)


    def test_parses_the_bytes_it_hashed(self):
        self.entry(self.sha)
        opens = []
        real_open = builtins.open

        def fake_open(path, *a, **kw):
            if path == self.index:
                opens.append(path)
                if len(opens) > 1:
                    return io.BytesIO(b'{"packages": {"swapped": {}}}')
            return real_open(path, *a, **kw)

        T.open = fake_open
        try:
            idx, _ = T.load_verified_index(self.d, self.index, self.jar)
        finally:
            del T.open
        self.assertEqual(idx, {"packages": {"a.b": {}}})
        self.assertEqual(len(opens), 1)


class MainTempDir(unittest.TestCase):
    """main() keeps its fixed-name downloads in a private directory of its own, removed on every exit."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=ROOT)
        self.addCleanup(tmp.cleanup)
        self.root = tmp.name
        self.tmp = os.path.join(self.root, "tmp")
        os.mkdir(self.tmp)
        self.saved = (os.environ.get("TMPDIR"), tempfile.tempdir, T._fetch, T.verify_entry_jar, sys.argv)
        os.environ["TMPDIR"] = self.tmp
        tempfile.tempdir = None
        self.dests = []
        self.index = json.dumps({"packages": {}}).encode()
        T._fetch = self.fake_fetch
        T.verify_entry_jar = lambda j, **k: None
        self.addCleanup(self.restore)

    def restore(self):
        tm, tempfile.tempdir, T._fetch, T.verify_entry_jar, sys.argv = self.saved
        if tm is None:
            os.environ.pop("TMPDIR", None)
        else:
            os.environ["TMPDIR"] = tm

    def fake_fetch(self, url, dest):
        self.dests.append(dest)
        if dest.endswith(".jar"):
            sha = self.sha or hashlib.sha256(self.index).hexdigest()
            with zipfile.ZipFile(dest, "w") as z:
                z.writestr("entry.json", json.dumps(
                    {"timestamp": 5, "index": {"name": "/index-v2.json", "sha256": sha}}))
        else:
            with open(dest, "wb") as f:
                f.write(self.index)

    def run_main(self):
        vendors = os.path.join(self.root, "vendors.txt")
        with open(vendors, "w") as f:
            f.write("# no vendors\n")
        sys.argv = ["trim-fdroid-index.py", os.path.join(self.root, "out.json"), "--vendors", vendors]
        self.err = io.StringIO()
        with contextlib.redirect_stderr(self.err):
            return _exits(T.main)

    def check_dests(self):
        self.assertEqual(len(self.dests), 2)
        for dest in self.dests:
            d = os.path.dirname(dest)
            self.assertNotEqual(d, tempfile.gettempdir())
            self.assertFalse(os.path.exists(d), "left behind: " + d)
        self.assertEqual(os.listdir(self.tmp), [])

    def test_success_uses_and_removes_a_private_dir(self):
        self.sha = None
        self.assertIsNone(self.run_main())
        self.check_dests()

    def test_fatal_exit_removes_it_too(self):
        self.sha = "0" * 64
        self.assertIn("tampered", self.run_main() or "")
        self.check_dests()

    def test_tally_counts_notsingleapk(self):
        self.sha = None
        self.index = json.dumps({"packages": {"a.b": _pkg(), "c.d": _pkg(name="c.d_1.zip")}}).encode()
        self.assertIsNone(self.run_main())
        self.assertIn("'notsingleapk': 1", self.err.getvalue())
        with open(os.path.join(self.root, "out.json")) as f:
            self.assertEqual([e["pkg"] for e in json.load(f)["entries"]], ["a.b"])


def _pkg(name="a.b_1.apk", signer=SIGNER, sha=SHA, icon=None, native=None, file=None, **extra):
    man = {"versionCode": 1, "versionName": "1.0", "usesSdk": {"minSdkVersion": 21}}
    if signer is not None:
        man["signer"] = {"sha256": [signer]}
    if native:
        man["nativecode"] = native
    meta = {"name": {"en-US": "Ab"}, "summary": {"en-US": " sum "}, "categories": ["Tools"]}
    if icon:
        meta["icon"] = {"en-US": {"name": icon}}
    ver = {"manifest": man, "file": {"name": name, "sha256": sha, "size": 9} if file is None else file}
    ver.update(extra)
    return {"metadata": meta, "versions": {"h": ver}}


class TrimEntry(unittest.TestCase):
    def test_nosigner(self):
        self.assertEqual(T.trim_entry("a.b", _pkg(signer=None), "arm64-v8a")[1], "nosigner")
        self.assertEqual(T.trim_entry("a.b", _pkg(signer="ab" * 31 + "a"), "arm64-v8a")[1], "nosigner")

    def test_nofile(self):
        self.assertEqual(T.trim_entry("a.b", _pkg(name=""), "arm64-v8a")[1], "nofile")
        self.assertEqual(T.trim_entry("a.b", _pkg(sha="ab" * 31), "arm64-v8a")[1], "nofile")

    def test_badurl(self):
        for n in ("../evil.apk", "a/../../x.apk", "x.apk?y", "x.apk#y", "a\\b.apk"):
            self.assertEqual(T.trim_entry("a.b", _pkg(name=n), "arm64-v8a")[1], "badurl", n)

    def test_icon_outside_repo_blanked(self):
        e, why = T.trim_entry("a.b", _pkg(icon="/../x.png"), "arm64-v8a")
        self.assertIsNone(why)
        self.assertEqual(e["iconRef"], "")

    def test_icon_inside_repo_kept(self):
        e, _ = T.trim_entry("a.b", _pkg(icon="/icons/x.png"), "arm64-v8a")
        self.assertEqual(e["iconRef"], "https://f-droid.org/repo/icons/x.png")

    def test_well_formed(self):
        e, why = T.trim_entry("a.b", _pkg(icon="/a.b/en-US/icon.png"), "arm64-v8a")
        self.assertIsNone(why)
        self.assertEqual(e, {
            "pkg": "a.b", "versionCode": 1, "versionName": "1.0", "label": "Ab", "category": "Tools",
            "description": "sum", "sizeBytes": 9, "source": "fdroid", "signingCert": SIGNER.lower(),
            "iconRef": "https://f-droid.org/repo/a.b/en-US/icon.png", "minSdk": 21, "nativecode": [],
            "antiFeatures": [],
            "apks": [{"name": "base.apk", "url": "https://f-droid.org/repo/a.b_1.apk", "sha256": SHA, "size": 9}]})

    def refused(self, pkgobj):
        self.assertEqual(T.trim_entry("a.b", pkgobj, "arm64-v8a"), (None, "notsingleapk"))

    def test_not_an_apk_file_refused(self):
        self.refused(_pkg(name="x.zip"))

    def test_splits_refused(self):
        self.refused(_pkg(splits=["config.arm64_v8a.apk"]))

    def test_other_multi_file_keys_refused(self):
        for k in ("apks", "files", "obbMainFile", "obbPatchFile", "obbMainFileSha256", "obbPatchFileSha256"):
            self.refused(_pkg(**{k: {"name": "/main.obb"} if "Sha" not in k else "ab" * 32}))

    def test_obb_refused(self):
        self.refused(_pkg(obbMainFile={"name": "/main.1.a.b.obb", "sha256": SHA, "size": 5}))

    def test_file_as_list_refused_not_raised(self):
        self.refused(_pkg(file=[{"name": "a.b_1.apk", "sha256": SHA, "size": 9}]))

    def test_multi_file_keys_refused_when_file_is_null_or_absent(self):
        for how in ("null", "absent"):
            for extra in ({"splits": ["config.x.apk"]}, {"obbMainFile": {"name": "/main.obb"}}):
                po = _pkg(**extra)
                for v in po["versions"].values():
                    if how == "null":
                        v["file"] = None
                    else:
                        del v["file"]
                self.refused(po)
        plain = _pkg()
        plain["versions"]["h"]["file"] = None
        self.assertEqual(T.trim_entry("a.b", plain, "arm64-v8a")[1], "nofile")

    def test_uppercase_suffix_and_empty_split_keys_pass(self):
        self.assertIsNone(T.trim_entry("a.b", _pkg(name="a.b_1.APK", splits=[], obbMainFile=None), "arm64-v8a")[1])

    def test_normal_entry_with_src_channels_notes_is_unchanged(self):
        plain = T.trim_entry("a.b", _pkg(), "arm64-v8a")[0]
        rich, why = T.trim_entry("a.b", _pkg(
            added=1, src={"name": "/a.b_1_src.tar.gz", "sha256": SHA, "size": 4}, releaseChannels=["Beta"],
            whatsNew={"en-US": "fixes"}, antiFeatures={}), "arm64-v8a")
        self.assertIsNone(why)
        ser = lambda e: json.dumps(e, separators=(",", ":"))
        self.assertEqual(ser(rich), ser(plain))
        self.assertEqual(ser(rich), json.dumps({
            "pkg": "a.b", "versionCode": 1, "versionName": "1.0", "label": "Ab", "category": "Tools",
            "description": "sum", "sizeBytes": 9, "source": "fdroid", "signingCert": SIGNER.lower(), "iconRef": "",
            "minSdk": 21, "nativecode": [], "antiFeatures": [],
            "apks": [{"name": "base.apk", "url": "https://f-droid.org/repo/a.b_1.apk", "sha256": SHA, "size": 9}]},
            separators=(",", ":")))


class PickVersion(unittest.TestCase):
    def vers(self, *specs):
        return {"versions": {str(i): {"manifest": {"versionCode": 3, "nativecode": nc}, "file": {"name": n}}
                             for i, (n, nc) in enumerate(specs)}}

    def test_abi_match_beats_mismatch(self):
        po = self.vers(("p_3.apk", ["x86"]), ("other.apk", ["arm64-v8a"]))
        self.assertEqual(T.pick_version("p", po, "arm64-v8a")[1]["file"]["name"], "other.apk")

    def test_canonical_name_breaks_tie(self):
        po = self.vers(("other.apk", []), ("p_3.apk", []))
        self.assertEqual(T.pick_version("p", po, "arm64-v8a")[1]["file"]["name"], "p_3.apk")


# ---------------------------------------------------------------------------------------------------------------
# Vendor repositories (NWP-20261223-10). Repos serves fixture entry.jar / index files per base URL through _fetch,
# and answers jarsigner / keytool per jar path through _sh, so each repository has its own signature and certificate.
NOW = 1_800_000_000                                       # a fixed "now" (seconds); T._now is stubbed to it
DAY_MS = 86400 * 1000
VPIN_A = "a1" * 32                                        # vendor certificates: distinct from main's PIN
VPIN_B = "b2" * 32
VPIN_C = "c3" * 32
BASE_A = "https://apps.vendor-a.example/fdroid/repo"
BASE_B = "https://vendor-b.example/repo"
BASE_C = "https://vendor-c.example/fdroid/repo"


def _ix(pkgs):
    return json.dumps({"repo": {}, "packages": pkgs}).encode()


class _Sock:
    """A socket whose whole reply is fixed bytes, for a real http.client.HTTPResponse."""

    def __init__(self, data):
        self.data = data

    def makefile(self, *a, **k):
        return io.BytesIO(self.data)


def _truncated_read():
    """The server declares 100 bytes and closes after 7: a REAL HTTPResponse.read(), as _fetch makes it, raises
    http.client.IncompleteRead (an HTTPException, not an OSError)."""
    r = http.client.HTTPResponse(_Sock(b"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\npartial"))
    r.begin()
    r.read()
    raise AssertionError("the truncated response read completely")


class Repos(unittest.TestCase):
    """main() end to end against fixture repositories; a private TMPDIR that must be empty afterwards."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=ROOT)
        self.addCleanup(tmp.cleanup)
        self.root = tmp.name
        self.tmp = os.path.join(self.root, "tmp")
        os.mkdir(self.tmp)
        saved = (os.environ.get("TMPDIR"), tempfile.tempdir, T._fetch, T._sh, T._now, sys.argv)
        os.environ["TMPDIR"] = self.tmp
        tempfile.tempdir = None

        def restore():
            tm, tempfile.tempdir, T._fetch, T._sh, T._now, sys.argv = saved
            if tm is None:
                os.environ.pop("TMPDIR", None)
            else:
                os.environ["TMPDIR"] = tm
        self.addCleanup(restore)
        self.repos, self.jar_base, self.fetched = {}, {}, []
        self.repo(T.FDROID, PIN, {"x.y": _pkg(name="x.y_1.apk"), "m.only": _pkg(name="m.only_1.apk")})
        T._fetch, T._sh, T._now = self.fetch, self.sh, (lambda: NOW)

    def repo(self, base, fp, pkgs=None, age_days=1, raw=None, **how):
        self.repos[base] = dict(fp=fp, index=raw if raw is not None else _ix(pkgs or {}),
                                ts=(NOW * 1000 - int(age_days * DAY_MS)), **how)

    def fetch(self, url, dest):
        self.fetched.append(url)
        base = max((b for b in self.repos if url.startswith(b + "/")), key=len)
        r = self.repos[base]
        if r.get("down"):
            raise urllib.error.URLError("unreachable")
        if r.get("truncate") == ("entry" if url.endswith("/entry.jar") else "index"):
            _truncated_read()
        if url.endswith("/entry.jar"):
            sha = r.get("sha") or hashlib.sha256(r["index"]).hexdigest()
            with zipfile.ZipFile(dest, "w") as z:
                z.writestr("entry.json", json.dumps(
                    {"timestamp": r["ts"], "index": {"name": "/index-v2.json", "sha256": sha}}))
            self.jar_base[dest] = base
        else:
            with open(dest, "wb") as f:
                f.write(r["index"])

    def sh(self, *args):
        r = self.repos[self.jar_base[args[-1]]]
        if args[0] == "jarsigner":
            out = "jar is unsigned.\n" if r.get("unsigned") else "jar verified.\n"
        else:
            out = "Certificate fingerprints:\n\t SHA256: %s\n" % _colon(r["fp"])
        return types.SimpleNamespace(stdout=out, stderr="")

    def run_main(self, lines, extra=()):
        vendors = os.path.join(self.root, "vendors.txt")
        with open(vendors, "w") as f:
            f.write("# vendors\n" + "".join(l + "\n" for l in lines))
        self.out = os.path.join(self.root, "out.json")
        sys.argv = ["trim-fdroid-index.py", self.out, "--vendors", vendors] + list(extra)
        self.err = io.StringIO()
        with contextlib.redirect_stderr(self.err):
            code = _exits(T.main)
        self.assertEqual(os.listdir(self.tmp), [], "the run left temp files")
        return code

    def entries(self):
        with open(self.out) as f:
            return {e["pkg"]: e for e in json.load(f)["entries"]}

    def ok_run(self, lines):
        code = self.run_main(lines)
        self.assertIsNone(code, "the run must return, got exit %r\n%s" % (code, self.err.getvalue()))
        return self.entries()


class V1VendorList(Repos):
    def fatal(self, lines, why=""):
        code = self.run_main(lines)
        self.assertIsNotNone(code, "malformed list accepted: %r" % (lines,))
        self.assertIn("FATAL", code)
        self.assertIn(why, code)
        self.assertEqual(self.fetched, [], "fetched before the list was checked: %r" % (lines,))

    def test_good_list(self):
        got = T.parse_vendors(self.write("# c\n\n  # indented comment\nva %s/ %s\nvb %s %s\n"
                                         % (BASE_A, VPIN_A, BASE_B, VPIN_B)))
        self.assertEqual(got, [("va", BASE_A, VPIN_A), ("vb", BASE_B, VPIN_B)])
        self.assertEqual(T.parse_vendors(self.write("# only a header\n")), [])

    def write(self, text):
        p = os.path.join(self.root, "list.txt")
        with open(p, "w") as f:
            f.write(text)
        return p

    def test_malformed_lines_are_fatal_before_any_fetch(self):
        for line, why in (
                ("va %s" % BASE_A, "fields"),
                ("va %s %s extra" % (BASE_A, VPIN_A), "fields"),
                ("Va %s %s" % (BASE_A, VPIN_A), "id is not"),
                ("a %s %s" % (BASE_A, VPIN_A), "id is not"),
                ("a" * 25 + " %s %s" % (BASE_A, VPIN_A), "id is not"),
                ("1a %s %s" % (BASE_A, VPIN_A), "id is not"),
                ("va_x %s %s" % (BASE_A, VPIN_A), "id is not"),
                ("fdroid %s %s" % (BASE_A, VPIN_A), "reserved"),
                ("nowhere %s %s" % (BASE_A, VPIN_A), "reserved"),
                ("play %s %s" % (BASE_A, VPIN_A), "reserved"),
                ("va http://vendor-a.example/repo %s" % VPIN_A, "base"),
                ("va ftp://vendor-a.example/repo %s" % VPIN_A, "base"),
                ("va https://vendor-a.example/repo?x=1 %s" % VPIN_A, "base"),
                ("va https://vendor-a.example/repo?fingerprint=%s %s" % (VPIN_A, VPIN_A), "base"),
                ("va https://vendor-a.example/repo#f %s" % VPIN_A, "base"),
                ("va https://u@vendor-a.example/repo %s" % VPIN_A, "base"),
                ("va https://vendor-a.example:8443/repo %s" % VPIN_A, "base"),
                ("va https://Vendor-A.example/repo %s" % VPIN_A, "base"),
                ("va https://vendor-a.example %s" % VPIN_A, "base"),
                ("va https://vendor-a.example/ %s" % VPIN_A, "base"),
                ("va https://vendor-a.example/a/../repo %s" % VPIN_A, "base"),
                ("va https://vendor-a.example/repo// %s" % VPIN_A, "base"),
                ("va https:///repo %s" % VPIN_A, "base"),
                ("va %s %s" % (BASE_A, VPIN_A.upper()), "pin"),
                ("va %s %s" % (BASE_A, VPIN_A[:63]), "pin"),
                ("va %s %s" % (BASE_A, _colon(VPIN_A)), "pin"),
                ("va %s %s" % (BASE_A, PIN), "F-Droid main")):
            with self.subTest(line=line):
                self.fetched = []
                self.fatal([line], why)

    def test_duplicate_id_is_fatal(self):
        self.fatal(["va %s %s" % (BASE_A, VPIN_A), "va %s %s" % (BASE_B, VPIN_B)], "duplicate id va")

    def test_a_bad_last_line_stops_the_earlier_good_ones_too(self):
        self.fatal(["va %s %s" % (BASE_A, VPIN_A), "vb http://x.example/repo %s" % VPIN_B], "base")

    def test_missing_list_is_fatal(self):
        sys.argv = ["trim-fdroid-index.py", os.path.join(self.root, "o.json"),
                    "--vendors", os.path.join(self.root, "absent.txt")]
        with contextlib.redirect_stderr(io.StringIO()):
            code = _exits(T.main)
        self.assertIn("FATAL cannot read the vendor repository list", code or "")
        self.assertEqual(self.fetched, [])

    def test_default_is_the_shipped_list_beside_the_script(self):
        self.assertEqual(T.VENDORS_DEFAULT, os.path.join(os.path.dirname(os.path.abspath(SCRIPT)),
                                                         "fdroid-vendor-repos.txt"))

    def test_shipped_list_parses_and_every_entry_has_its_two_reads(self):
        with open(SHIPPED) as f:
            text = f.read()
        got = T.parse_vendors(SHIPPED)
        self.assertEqual(provenance_problems(text), [])
        for vid, base, pin in got:
            self.assertNotEqual(pin, PIN, vid)
        if got:
            self.assertEqual(got[0][0], "bitwarden")
            self.assertEqual(got[0][1], "https://mobileapp.bitwarden.com/fdroid/repo")

    def test_provenance_check_refuses_a_bare_or_weak_entry(self):
        line = "va %s %s" % (BASE_A, VPIN_A)
        good = ("# va\n#   read 1, 2026-12-02T20:34:37Z: %s/entry.jar\n"
                "#   read 2, 2026-12-02T20:34:45Z: https://other.example/download/\n%s\n" % (BASE_A, line))
        self.assertEqual(provenance_problems(good), [])
        for bad in ("# header\n\n" + line + "\n",
                    good.replace("https://other.example/download/", "https://apps.vendor-a.example/help/"),
                    good.replace("2026-12-02T20:34:45Z", "2026-12-02"),
                    good.replace("2026-12-02T20:34:37Z: ", ""),
                    good.replace(BASE_A + "/entry.jar", "https://apps.vendor-a.example/elsewhere/entry.jar"),
                    good.replace(VPIN_A, PIN)):
            with self.subTest(bad=bad):
                self.assertNotEqual(provenance_problems(bad), [])


SHIPPED = os.path.join(HERE, "fdroid-vendor-repos.txt")       # the real list, also under --mutate
_UTC = re.compile(r"\b\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\b")


def provenance_problems(text):
    """Every data line of a vendor list needs, in the comment block directly above it: its own <base>/entry.jar URL
    and a second https URL on a different host, each on a line with its own UTC read time; and a pin that is not
    F-Droid main's. Returns the problems (empty when every line has them)."""
    problems, block = [], []
    for line in text.splitlines():
        t = line.strip()
        if t.startswith("#"):
            block.append(t)
            continue
        if not t:
            block = []
            continue
        f = t.split()
        if len(f) != 3:
            problems.append("not three fields: %s" % t)
            block = []
            continue
        vid, base, pin = f
        host = urllib.parse.urlparse(base).hostname
        jar_read = other_read = False
        for c in block:
            if not _UTC.search(c):
                continue
            for u in re.findall(r"https://[^\s\"'()]+", c):
                if u == base.rstrip("/") + "/entry.jar":
                    jar_read = True
                elif urllib.parse.urlparse(u).hostname not in (None, host):
                    other_read = True
        if not jar_read:
            problems.append("%s: no timed read of %s/entry.jar above it" % (vid, base))
        if not other_read:
            problems.append("%s: no timed read on a second host above it" % vid)
        if pin == PIN:
            problems.append("%s: pinned to F-Droid main's certificate" % vid)
        block = []
    return problems


class V2Refusal(Repos):
    def check_refused(self, lines, vid, why):
        es = self.ok_run(lines)
        self.assertIn("vendor %s: REFUSED %s" % (vid, why), self.err.getvalue())
        self.assertFalse([p for p, e in es.items() if e["source"] == vid], "a refused vendor's apps shipped")
        self.assertEqual(es["m.only"]["source"], "fdroid")
        self.assertEqual(es["x.y"]["source"], "fdroid")
        return es

    def good(self):
        self.repo(BASE_A, VPIN_A, {"a.good": _pkg(name="a.good_1.apk")})
        return "va %s %s" % (BASE_A, VPIN_A)

    def test_wrong_fingerprint_refused_and_the_good_vendor_after_it_kept(self):
        self.repo(BASE_B, "00" * 32, {"b.app": _pkg(name="b.app_1.apk")})
        es = self.check_refused(["vb %s %s" % (BASE_B, VPIN_B), self.good()], "vb",
                                "certificate is not the pinned one")
        self.assertEqual(es["a.good"]["source"], "va")

    def test_a_vendor_signed_by_mains_certificate_is_refused(self):
        self.repo(BASE_B, PIN, {"b.app": _pkg(name="b.app_1.apk")})
        self.check_refused(["vb %s %s" % (BASE_B, VPIN_B)], "vb", "certificate is not the pinned one")

    def test_index_sha256_mismatch_refused(self):
        self.repo(BASE_B, VPIN_B, {"b.app": _pkg(name="b.app_1.apk")}, sha="0" * 64)
        es = self.check_refused([self.good(), "vb %s %s" % (BASE_B, VPIN_B)], "vb",
                                "index sha256 does not match entry.json")
        self.assertIn("a.good", es)

    def test_unsigned_refused(self):
        self.repo(BASE_B, VPIN_B, {"b.app": _pkg(name="b.app_1.apk")}, unsigned=True)
        self.check_refused(["vb %s %s" % (BASE_B, VPIN_B)], "vb", "entry.jar signature did not verify")

    def test_fetch_error_refused(self):
        self.repo(BASE_B, VPIN_B, {"b.app": _pkg(name="b.app_1.apk")}, down=True)
        self.check_refused(["vb %s %s" % (BASE_B, VPIN_B)], "vb", "fetch failed")

    def test_truncated_download_refused_and_the_good_vendor_after_it_kept(self):
        for part in ("entry", "index"):
            with self.subTest(part=part):
                self.repo(BASE_B, VPIN_B, {"b.app": _pkg(name="b.app_1.apk")}, truncate=part)
                es = self.check_refused(["vb %s %s" % (BASE_B, VPIN_B), self.good()], "vb",
                                        "fetch failed (IncompleteRead)")
                self.assertEqual(es["a.good"]["source"], "va")
                self.assertTrue(os.path.exists(self.out), "the merged index was not written")

    def test_malformed_signed_indexes_refused(self):
        bad_versions = _pkg(name="b.bad_1.apk")
        bad_versions["versions"] = [bad_versions["versions"]["h"]]
        for raw in (json.dumps({"packages": [1, 2]}).encode(),
                    json.dumps({"packages": {"b.str": "x"}}).encode(),
                    _ix({"b.list": bad_versions}),
                    _ix({"b.app": _pkg(name="b.app_1.apk"), "b.later": "not a dict"}),
                    _ix({"b.app": _pkg(name="b.app_1.apk"), "b.bad": bad_versions}),
                    b"[]", b"not json"):
            with self.subTest(raw=raw[:60]):
                self.repo(BASE_B, VPIN_B, raw=raw)
                es = self.check_refused(["vb %s %s" % (BASE_B, VPIN_B)], "vb", "malformed")
                self.assertNotIn("b.app", es)

    def test_mains_own_pin_failure_stays_fatal(self):
        self.repos[T.FDROID]["fp"] = VPIN_A
        self.repo(BASE_A, VPIN_A, {"a.good": _pkg(name="a.good_1.apk")})
        code = self.run_main(["va %s %s" % (BASE_A, VPIN_A)])
        self.assertIn("!= pinned", code or "")


class V3Age(Repos):
    def run_aged(self, days):
        self.repo(BASE_A, VPIN_A, {"a.app": _pkg(name="a.app_1.apk")}, age_days=days)
        return self.ok_run(["va %s %s" % (BASE_A, VPIN_A)])

    def test_91_days_old_skipped(self):
        es = self.run_aged(91)
        self.assertNotIn("a.app", es)
        self.assertIn("vendor va: index 91 days old, skipped", self.err.getvalue())
        self.assertIn("m.only", es)

    def test_89_days_old_kept(self):
        self.assertEqual(self.run_aged(89)["a.app"]["source"], "va")
        self.assertNotIn("skipped\n", self.err.getvalue())

    def test_exactly_90_days_kept(self):
        self.assertIn("a.app", self.run_aged(90))

    def test_no_timestamp_refused(self):
        self.repo(BASE_A, VPIN_A, {"a.app": _pkg(name="a.app_1.apk")})
        self.repos[BASE_A]["ts"] = 0
        es = self.ok_run(["va %s %s" % (BASE_A, VPIN_A)])
        self.assertNotIn("a.app", es)
        self.assertIn("vendor va: REFUSED entry.json has no timestamp", self.err.getvalue())


class V4Merge(Repos):
    def test_main_wins_a_duplicate_and_the_earlier_vendor_wins_between_vendors(self):
        self.repo(BASE_A, VPIN_A, {"x.y": _pkg(name="x.y_9.apk", signer="ee" * 32),
                                   "s.hared": _pkg(name="s.hared_1.apk", signer="aa" * 32)})
        self.repo(BASE_B, VPIN_B, {"s.hared": _pkg(name="s.hared_2.apk", signer="bb" * 32),
                                   "b.only": _pkg(name="b.only_1.apk")})
        es = self.ok_run(["va %s %s" % (BASE_A, VPIN_A), "vb %s %s" % (BASE_B, VPIN_B)])
        self.assertEqual(es["x.y"]["source"], "fdroid")
        self.assertEqual(es["x.y"]["apks"][0]["url"], T.FDROID + "/x.y_1.apk")
        self.assertEqual(es["x.y"]["signingCert"], SIGNER.lower())
        self.assertEqual(es["s.hared"]["source"], "va")
        self.assertEqual(es["s.hared"]["signingCert"], "aa" * 32)
        self.assertEqual(es["b.only"]["source"], "vb")
        with open(self.out) as f:
            pkgs = [e["pkg"] for e in json.load(f)["entries"]]
        self.assertEqual(pkgs, sorted(set(pkgs)))
        err = self.err.getvalue()
        self.assertIn("va apps=1 dupmain=1 dupvendor=0 skipped=0", err)
        self.assertIn("vb apps=1 dupmain=0 dupvendor=1 skipped=0", err)

    def test_a_refused_vendor_reserves_no_package_name(self):
        self.repo(BASE_A, "00" * 32, {"s.hared": _pkg(name="s.hared_1.apk")})
        self.repo(BASE_B, VPIN_B, {"s.hared": _pkg(name="s.hared_2.apk")})
        es = self.ok_run(["va %s %s" % (BASE_A, VPIN_A), "vb %s %s" % (BASE_B, VPIN_B)])
        self.assertEqual(es["s.hared"]["source"], "vb")

    def test_output_shape_and_stamp_unchanged(self):
        self.repo(BASE_A, VPIN_A, {"a.app": _pkg(name="a.app_1.apk")}, age_days=3)
        self.ok_run(["va %s %s" % (BASE_A, VPIN_A)])
        with open(self.out) as f:
            cat = json.load(f)
        self.assertEqual(sorted(cat), ["entries", "generated", "ring", "schema"])
        self.assertEqual((cat["schema"], cat["ring"]), (1, "stable"))
        self.assertEqual(cat["generated"], (NOW * 1000 - DAY_MS) // 1000)     # main's stamp, not the vendor's


class V5VendorEntry(Repos):
    def test_vendor_entry_carries_its_source_signer_and_its_own_icon(self):
        self.repo(BASE_C, VPIN_C, {"c.app": _pkg(name="/c.app_1.apk", signer="CC" * 32, icon="/c.app/icon.png"),
                                   "c.out": _pkg(name="../../evil.apk"),
                                   "c.up": _pkg(name="../c.up_1.apk")})
        es = self.ok_run(["vc %s %s" % (BASE_C, VPIN_C)])
        self.assertEqual(es["c.app"], {
            "pkg": "c.app", "versionCode": 1, "versionName": "1.0", "label": "Ab", "category": "Tools",
            "description": "sum", "sizeBytes": 9, "source": "vc", "signingCert": "cc" * 32,
            "iconRef": BASE_C + "/c.app/icon.png", "minSdk": 21, "nativecode": [], "antiFeatures": [],
            "apks": [{"name": "base.apk", "url": BASE_C + "/c.app_1.apk", "sha256": SHA, "size": 9}]})
        self.assertNotIn("c.out", es)
        self.assertNotIn("c.up", es)
        self.assertIn("vc apps=1 dupmain=0 dupvendor=0 skipped=2", self.err.getvalue())

    def test_trim_entry_base_check(self):
        for n in ("../../evil.apk", "../x.apk", "a/../../x.apk", "x.apk?y", "x.apk#y", "a\\b.apk"):
            self.assertEqual(T.trim_entry("a.b", _pkg(name=n), "arm64-v8a", base=BASE_C, source="vc")[1],
                             "badurl", n)
        e, why = T.trim_entry("a.b", _pkg(), "arm64-v8a", base=BASE_C, source="vc")
        self.assertIsNone(why)
        self.assertEqual((e["source"], e["apks"][0]["url"]), ("vc", BASE_C + "/a.b_1.apk"))

    def test_vendor_icon_stays_under_its_own_base(self):
        e, _ = T.trim_entry("a.b", _pkg(icon="/a.b/en-US/icon.png"), "arm64-v8a", base=BASE_C, source="vc")
        self.assertEqual(e["iconRef"], BASE_C + "/a.b/en-US/icon.png")
        for icon in ("/../x.png", "/../../evil/x.png", "/a/../../x.png", "/x.png?a", "/x.png#a", "/a\\b.png"):
            e, why = T.trim_entry("a.b", _pkg(icon=icon), "arm64-v8a", base=BASE_C, source="vc")
            self.assertIsNone(why, icon)
            self.assertEqual(e["iconRef"], "", icon)

    def test_under_base(self):
        self.assertTrue(T.under_base(BASE_C + "/x.apk", BASE_C))
        self.assertTrue(T.under_base(BASE_C + "/x.apk", BASE_C + "/"))
        for u in (BASE_C + "2/x.apk", "https://vendor-c.example/fdroid/x.apk", "http://vendor-c.example/fdroid/repo/x",
                  "https://evil.example/fdroid/repo/x.apk", "https://vendor-c.example.evil/fdroid/repo/x.apk",
                  BASE_C + "/../x.apk", BASE_C + "/x.apk?a", BASE_C + "/x.apk#a", BASE_C + "/x;p"):
            self.assertFalse(T.under_base(u, BASE_C), u)
        self.assertTrue(T.under_repo(T.FDROID + "/a.apk"))
        self.assertFalse(T.under_repo(BASE_C + "/a.apk"))


class V7Stamp(Repos):
    """NWP-20261214-07: the stamp moves with the content and never backwards (THE STAMP in the trim's header)."""
    MAIN_S = (NOW * 1000 - DAY_MS) // 1000                  # main's fixture stamp: one day old
    VA = "va %s %s" % (BASE_A, VPIN_A)

    def setUp(self):
        super().setUp()
        self.repo(BASE_A, VPIN_A, {"a.app": _pkg(name="a.app_1.apk")})
        self.prevf = os.path.join(self.root, "prev.json")

    def stamp(self, lines, extra):
        code = self.run_main(lines, extra)
        self.assertIsNone(code, self.err.getvalue())
        with open(self.out) as f:
            return json.load(f)["generated"]

    def write_prev(self, lines, gen):
        """The index a run over these vendor lines writes, re-stamped gen, as the previous index."""
        self.stamp(lines, ())
        with open(self.out) as f:
            cat = json.load(f)
        cat["generated"] = gen
        with open(self.prevf, "w") as f:
            json.dump(cat, f)

    def test_no_prev_is_mains_stamp(self):
        self.assertEqual(self.stamp([self.VA], ()), self.MAIN_S)

    def test_unchanged_older_prev_takes_mains(self):
        self.write_prev([self.VA], self.MAIN_S - 500)
        self.assertEqual(self.stamp([self.VA], ["--prev", self.prevf]), self.MAIN_S)
        self.assertIn("entries unchanged", self.err.getvalue())

    def test_unchanged_never_goes_back(self):
        self.write_prev([self.VA], self.MAIN_S + 500)       # an earlier run moved it past main's
        self.assertEqual(self.stamp([self.VA], ["--prev", self.prevf]), self.MAIN_S + 500)

    def test_vendor_added_with_mains_stamp_unmoved_is_the_publish_time(self):
        self.write_prev([], self.MAIN_S)                    # the bug: main has not published since
        self.assertEqual(self.stamp([self.VA], ["--prev", self.prevf]), NOW)
        self.assertIn("the publish time", self.err.getvalue())

    def test_vendor_removed_moves_too(self):
        self.write_prev([self.VA], self.MAIN_S)
        self.assertEqual(self.stamp([], ["--prev", self.prevf]), NOW)

    def test_changed_with_newer_main_takes_mains(self):
        self.write_prev([], self.MAIN_S - 500)
        self.assertEqual(self.stamp([self.VA], ["--prev", self.prevf]), self.MAIN_S)

    def test_changed_after_a_clock_ahead_prev_is_prev_plus_one(self):
        self.write_prev([], NOW + 100)
        self.assertEqual(self.stamp([self.VA], ["--prev", self.prevf]), NOW + 101)

    def test_prev_is_the_output_itself(self):
        self.stamp([], ())                                  # last publish, written where this run writes
        self.assertEqual(self.stamp([self.VA], ["--prev", self.out]), NOW)

    def test_bad_prev_falls_back_to_mains(self):
        missing = os.path.join(self.root, "absent.json")
        self.assertEqual(self.stamp([self.VA], ["--prev", missing]), self.MAIN_S)
        self.assertIn("no previous index", self.err.getvalue())
        with open(self.prevf, "w") as f:
            f.write("{not json")
        self.assertEqual(self.stamp([self.VA], ["--prev", self.prevf]), self.MAIN_S)
        self.assertIn("previous index unreadable", self.err.getvalue())
        for gen in (NOW + 86401, True, "1", 0, None):
            self.write_prev([], gen)
            self.assertEqual(self.stamp([self.VA], ["--prev", self.prevf]), self.MAIN_S, repr(gen))
            self.assertIn("ignored", self.err.getvalue())


class V6CurateCatalog(unittest.TestCase):
    """curate-catalog.py loads this script and calls verify_entry_jar(jar) with no pin: that must stay main's."""

    def test_curate_loads_the_module_and_verifies_through_the_default_pin(self):
        path = os.path.join(os.path.dirname(os.path.abspath(SCRIPT)), "curate-catalog.py")
        if not os.path.exists(path):
            path = os.path.join(HERE, "curate-catalog.py")
        old = os.environ.get("NOWHERE_TRIM_SCRIPT")
        os.environ["NOWHERE_TRIM_SCRIPT"] = SCRIPT
        try:
            spec = importlib.util.spec_from_file_location("curate_under_trim_test", path)
            C = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(C)
            t = C._trim()
        finally:
            if old is None:
                os.environ.pop("NOWHERE_TRIM_SCRIPT", None)
            else:
                os.environ["NOWHERE_TRIM_SCRIPT"] = old
        self.assertEqual(t.FDROID_REPO_CERT_SHA256, PIN)
        real = t._sh
        try:
            t._sh = _jar_ok(PIN)
            self.assertIsNone(_exits(lambda: t.verify_entry_jar("x.jar")))
            t._sh = _jar_ok(VPIN_A)
            self.assertIn("!= pinned", _exits(lambda: t.verify_entry_jar("x.jar")) or "")
            self.assertIsNone(_exits(lambda: t.verify_entry_jar("x.jar", pin=VPIN_A)))
        finally:
            t._sh = real


# name, source fragment, replacement. Each must apply (the fragment must exist) and be convicted.
MUTANTS = [
    ("under_base is startswith", None, None),
    ("normpath comparison removed",
     '    return u.path.startswith(prefix) and posixpath.normpath(u.path).startswith(prefix) \\\n'
     '        and posixpath.normpath(u.path) == u.path\n',
     '    return u.path.startswith(prefix)\n'),
    ("signer length check removed", "if len(signer) != 64:", "if False:"),
    ("fingerprint comparison removed", "if got != pin:", "if False:"),
    ("index sha256 comparison removed", "if got != idx_sha:", "if False:"),
    ("T1: main's cachedir back to the shared temp dir", "cachedir = tempfile.mkdtemp()", "cachedir = tempfile.gettempdir()"),
    ("T2: rmtree removed", "        shutil.rmtree(cachedir, ignore_errors=True)\n", "        pass\n"),
    ("M1: apk suffix check removed", '    if name and not re.split("[?#]", name)[0].lower().endswith(".apk"):', "    if False:"),
    ("M2: multi-file key check removed", "    if any(v.get(k) for k in NOT_SINGLE_APK_KEYS):", "    if False:"),
    ("M3: guard returns the entry anyway", 'return None, "notsingleapk"', "pass"),
    ("M4: guard also refuses on releaseChannels", 'NOT_SINGLE_APK_KEYS = ("splits",',
     'NOT_SINGLE_APK_KEYS = ("releaseChannels", "splits",'),
    ("T3: index opened a second time for json.load", "    return json.loads(data), int(entry.get(\"timestamp\") or 0)\n",
     "    with open(index_json, \"rb\") as f2:\n        return json.load(f2), int(entry.get(\"timestamp\") or 0)\n"),
    # NWP-20261223-10: vendor repositories.
    ("VM1 (V2): the vendor pin compared to main's pin",
     'base=base, pin=pin, name="vendor-" + vid)', 'base=base, pin=FDROID_REPO_CERT_SHA256, name="vendor-" + vid)'),
    ("VM2 (V2): a pin failure exits the whole run",
     "    except SystemExit as e:\n        return _refused(vid, _exit_reason(e))\n",
     "    except SystemExit as e:\n        raise\n"),
    ("VM3 (V3): the 90-day test removed", "    if age_s > VENDOR_MAX_AGE_DAYS * 86400:", "    if False:"),
    ("VM4 (V4): a vendor entry overwrites main's",
     '            if e["pkg"] in main_pkgs:\n                n["dupmain"] += 1\n',
     '            if e["pkg"] in main_pkgs:\n                entries[:] = [x for x in entries if x["pkg"] != e["pkg"]] + [e]\n'),
    ("VM5 (V5): the vendor source written as fdroid",
     "trim_entry(pkg, po, abi, base=base, source=vid)", 'trim_entry(pkg, po, abi, base=base, source="fdroid")'),
    ("VM6 (V5): the base check skipped for vendor urls",
     "    if not under_base(url, base):", "    if base == FDROID and not under_base(url, base):"),
    ("VM7 (V1): the reserved-id check removed", "        if vid in VENDOR_RESERVED_IDS:", "        if False:"),
    ("VM8 (V2): a truncated vendor download escapes the refusal",
     "    except (OSError, http.client.HTTPException) as e:", "    except OSError as e:"),
    # NWP-20261214-04: vendor icons.
    ("VM9 (V5): a vendor entry's icon dropped again",
     '    ic = meta.get("icon")  ', '    ic = meta.get("icon") if base == FDROID else None  '),
    ("VM10 (V5): a vendor icon put under F-Droid main's base", "            iconRef = base + nm ",
     "            iconRef = FDROID + nm "),
    ("VM11 (V5): the icon base check skipped", "            if not under_base(iconRef, base):",
     "            if False:"),
    # NWP-20261214-07: the stamp.
    ("SV1 (V7): unchanged entries drop back to main's stamp",
     'return max(source_s, pg), "entries unchanged"', 'return source_s, "entries unchanged"'),
    ("SV2 (V7): changed entries keep main's stamp", "    return max(int(now), pg + 1), ", "    return source_s, "),
    ("SV3 (V7): the far-future guard removed", " or pg > now + 86400:", ":"),
    ("SV4 (V7): the entries never compared", 'if prev.get("entries") == entries:', "if True:"),
    ("SV5 (V7): --prev parsed and dropped", "            prev_path = args.pop(0)", "            args.pop(0)"),
    ("SV6 (V7): no +1 past a clock-ahead stamp", "max(int(now), pg + 1)", "max(int(now), pg)"),
    ("SV7 (V7): the previous index read after the output is written",
     "    generated, why = stamp(source_s, entries, prev_path, now)",
     "    open(out, 'w').write('{}')\n    generated, why = stamp(source_s, entries, prev_path, now)"),
]


def mutate():
    with open(SCRIPT) as f:
        src = f.read()
    bad = 0
    with tempfile.TemporaryDirectory(dir=ROOT) as d:
        for name, old, new in MUTANTS:
            if old is None:
                a = src.index("def under_base(url, base):")
                b = src.index("def under_repo(url):")
                m = (src[:a] + 'def under_base(url, base):\n    return url.startswith(base + "/")\n\n\n' + src[b:])
            else:
                if src.count(old) != 1:
                    print("MUTANT DID NOT APPLY: %s" % name)
                    bad += 1
                    continue
                m = src.replace(old, new)
            p = os.path.join(d, "mut.py")
            with open(p, "w") as f:
                f.write(m)
            r = subprocess.run([sys.executable, "-I", os.path.abspath(__file__)], capture_output=True, text=True,
                               env=dict(os.environ, TRIM_SCRIPT=p, TMPDIR=d))
            if r.returncode == 0:
                print("SURVIVED: %s" % name)
                bad += 1
            else:
                print("convicted: %s" % name)
    return 1 if bad else 0


if __name__ == "__main__":
    if "--mutate" in sys.argv[1:]:
        sys.exit(mutate())
    unittest.main()
