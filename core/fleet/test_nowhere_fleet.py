"""Tests of nowhere-fleet.py, the fleet owner's offline enrolment tool (NWP-20261228-20).

ci.yml runs it directly (python3 core/fleet/test_nowhere_fleet.py) and through test-nowhere-fleet.sh, which sets
TMPDIR to its own temporary root. Either way setUpModule makes one temporary root and tearDownModule removes it.
NOWHERE_FLEET_TOOL names the tool under test (the mutation pass of test-nowhere-fleet.sh points it at broken copies).

Every key is made at run time from an RFC 8032 section 7.1 test seed: the root is TEST 1, the fleet owner TEST 2 and
the settings key TEST 3's public key. Nothing key-shaped is committed. The expected BODY is built here from the
offsets of docs/fleet-signed-objects.md 3.2 with struct.pack, and every signature is checked with openssl, never
with the tool's own code.
"""
import ast
import base64
import datetime
import hashlib
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.environ.get("NOWHERE_FLEET_TOOL", os.path.join(HERE, "nowhere-fleet.py"))

RFC8032_TEST1_SEED = "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60"
RFC8032_TEST2_SEED = "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb"
RFC8032_TEST3_SEED = "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7"
# The public keys RFC 8032 section 7.1 gives for those seeds: a check that the key files below are the right ones.
RFC8032_TEST1_PUB = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
RFC8032_TEST2_PUB = "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"
RFC8032_TEST3_PUB = "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025"

PKCS8_ED25519_PREFIX = bytes.fromhex("302e020100300506032b657004220420")
SPKI_ED25519_PREFIX = bytes.fromhex("302a300506032b6570032100")

ER_LABEL = b"nowhere-fleet-er-v1|"
CERT_LABEL = b"nowhere-fleet-cert-v1|"
KID_LABEL = b"nowhere-fleet-kid-v1|"

UNIT_HEX = "000102030405060708090a0b0c0d0e0f"
EPOCH_DAY_20261228 = 2553  # days from 2020-01-01 to 2026-12-28
SRC = "https://fleet.example/u"
NAME = "Unit 7"

W = None
KEYS = {}


def ossl(args, data=None):
    r = subprocess.run(["openssl"] + args, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if r.returncode != 0:
        raise AssertionError("openssl %s failed: %s" % (args[0], r.stderr.decode(errors="replace")))
    return r.stdout


def key_from_seed(seed_hex, label):
    der = os.path.join(W, label + ".der")
    pem = os.path.join(W, label + ".pem")
    with open(der, "wb") as f:
        f.write(PKCS8_ED25519_PREFIX + bytes.fromhex(seed_hex))
    ossl(["pkey", "-inform", "DER", "-in", der, "-out", pem])
    os.unlink(der)
    os.chmod(pem, 0o600)
    return pem


def raw_pub(pem):
    der = ossl(["pkey", "-in", pem, "-pubout", "-outform", "DER"])
    assert der[:12] == SPKI_ED25519_PREFIX
    return der[12:]


def sign(pem, msg):
    path = tempfile.mkstemp(dir=W)[1]
    with open(path, "wb") as f:
        f.write(msg)
    sig = ossl(["pkeyutl", "-sign", "-inkey", pem, "-rawin", "-in", path])
    os.unlink(path)
    return sig


def openssl_verifies(pub, msg, sig):
    d = tempfile.mkdtemp(dir=W)
    der, pubpem, m, s = (os.path.join(d, n) for n in ("k.der", "k.pem", "m", "s"))
    with open(der, "wb") as f:
        f.write(SPKI_ED25519_PREFIX + pub)
    ossl(["pkey", "-pubin", "-inform", "DER", "-in", der, "-out", pubpem])
    with open(m, "wb") as f:
        f.write(msg)
    with open(s, "wb") as f:
        f.write(sig)
    r = subprocess.run(["openssl", "pkeyutl", "-verify", "-pubin", "-inkey", pubpem, "-rawin", "-in", m,
                        "-sigfile", s], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    return r.returncode == 0


def make_foc(fo_pub, root="root", root_id=1, month=83, magic=b"NWFC", ver=1, cflags=0):
    """docs/fleet-signed-objects.md 3.1: 44 bytes, then Ed25519(root, "nowhere-fleet-cert-v1|" || those 44)."""
    head = struct.pack(">4sBBBB32sHH", magic, ver, cflags, root_id, 0, fo_pub, month, 0)
    assert len(head) == 44
    return head + sign(KEYS[root], CERT_LABEL + head)


def write_file(data, name=None):
    path = os.path.join(W, name) if name else tempfile.mkstemp(dir=W)[1]
    with open(path, "wb") as f:
        f.write(data)
    return path


def run_tool(args, umask=0o000):
    return subprocess.run([sys.executable, TOOL] + args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                          preexec_fn=lambda: os.umask(umask))


def snapshot(d):
    if not os.path.lexists(d):
        return None
    out = {}
    for n in sorted(os.listdir(d)):
        p = os.path.join(d, n)
        if os.path.islink(p):
            out[n] = ("link", os.readlink(p))
        else:
            with open(p, "rb") as f:
                out[n] = (f.read(), os.stat(p).st_mode)
    return out


def b64u_decode(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def parse_payload(line):
    m = re.fullmatch(r"NWE1\.([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)\n", line)
    assert m, "not an NWE1 line: %r" % line[:12]
    return b64u_decode(m.group(1)), b64u_decode(m.group(2))


def expected_body(foc, unit, set_pub, seed, epoch_day, days, hours, src, name):
    body = struct.pack(">BBBB108s16s32s32sHHHBB96s32s", 1, 0, 0, 0, foc, unit, set_pub, seed, epoch_day, days,
                       hours, len(src), len(name), src, name)
    assert len(body) == 328
    return body


def setUpModule():
    global W
    W = tempfile.mkdtemp(prefix="fleet-test-")
    KEYS["root"] = key_from_seed(RFC8032_TEST1_SEED, "root")
    KEYS["fo"] = key_from_seed(RFC8032_TEST2_SEED, "fo")
    KEYS["set"] = key_from_seed(RFC8032_TEST3_SEED, "set")
    for label, want in (("root", RFC8032_TEST1_PUB), ("fo", RFC8032_TEST2_PUB), ("set", RFC8032_TEST3_PUB)):
        assert raw_pub(KEYS[label]).hex() == want, label


def tearDownModule():
    shutil.rmtree(W, ignore_errors=True)


class Base(unittest.TestCase):
    def setUp(self):
        self.root_pub = raw_pub(KEYS["root"])
        self.fo_pub = raw_pub(KEYS["fo"])
        self.set_pub = raw_pub(KEYS["set"])
        self.foc = make_foc(self.fo_pub)
        self.cert = write_file(self.foc)
        self.out = tempfile.mkdtemp(dir=W)

    def b64(self, raw):
        return base64.b64encode(raw).decode()

    def enrol_args(self, **kw):
        a = {"--key": KEYS["fo"], "--cert": self.cert, "--root-pub": self.b64(self.root_pub), "--src": SRC,
             "--ceiling-days": "365", "--ceiling-runtime-h": "8760", "--out": self.out}
        a.update(kw)
        args = ["enrol"]
        for k, v in a.items():
            if v is not None:
                args += [k, v]
        return args


class T1Golden(Base):
    def test_t1_golden(self):
        seed = bytes([0x5A]) * 32
        seedf = write_file(seed)
        r = run_tool(self.enrol_args(**{"--unit": UNIT_HEX, "--unlock-seed": seedf, "--epoch-day": "2026-12-28",
                                        "--name": NAME, "--set-pub": self.b64(self.set_pub)}))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((datetime.date(2026, 12, 28) - datetime.date(2020, 1, 1)).days, EPOCH_DAY_20261228)
        self.assertEqual(sorted(os.listdir(self.out)), [UNIT_HEX + ".nwe1"])
        with open(os.path.join(self.out, UNIT_HEX + ".nwe1")) as f:
            line = f.read()
        body, sig = parse_payload(line)
        want = expected_body(self.foc, bytes.fromhex(UNIT_HEX), self.set_pub, seed, EPOCH_DAY_20261228, 365, 8760,
                             SRC.encode(), NAME.encode())
        self.assertEqual(body.hex(), want.hex())
        self.assertEqual(len(sig), 64)
        self.assertTrue(openssl_verifies(self.fo_pub, ER_LABEL + body, sig), "ER_SIG does not verify under openssl")
        self.assertEqual(line, GOLDEN_NWE1)
        self.assertEqual(r.stdout.decode().splitlines(), [
            "unit " + UNIT_HEX,
            "fleet owner key id " + hashlib.sha256(KID_LABEL + self.fo_pub).digest()[:8].hex(),
            "settings key id " + hashlib.sha256(KID_LABEL + self.set_pub).digest()[:8].hex(),
            "ceilings 365 days, 8760 h",
            "name 6 bytes",
            "wrote " + os.path.join(self.out, UNIT_HEX + ".nwe1"),
            "The name is shown on the phone until re-enrolment. Name the device, never a person.",
        ])


class T2Refusals(Base):
    def refused(self, label, args, why):
        """The tool exits 1, names the cause (why) on stderr, and leaves --out as it was."""
        before = snapshot(self.out)
        r = run_tool(args)
        with self.subTest(label):
            self.assertEqual(r.returncode, 1, "%s: rc=%d %s" % (label, r.returncode, r.stderr))
            self.assertTrue(r.stderr.startswith(b"refused: "), label)
            self.assertIn(why, r.stderr.decode(), label)
            self.assertEqual(snapshot(self.out), before, "%s: --out changed" % label)

    def test_t2_refusals(self):
        u = {"--unit": UNIT_HEX}
        seed31 = write_file(bytes(31))
        other_root = self.b64(self.set_pub)
        flipped = bytearray(self.foc)
        flipped[40] ^= 0x01
        cases = [
            ("wrong root key", {"--root-pub": other_root}, "signature does not verify against --root-pub"),
            ("a flipped FOC bit", {"--cert": write_file(bytes(flipped))}, "signature does not verify"),
            ("an FOC for another key", {"--cert": write_file(make_foc(self.set_pub))}, "certifies another key"),
            ("ROOT_ID 2", {"--cert": write_file(make_foc(self.fo_pub, root_id=2))}, "ROOT_ID"),
            ("a 107-byte FOC", {"--cert": write_file(self.foc[:107])}, "not 108 bytes"),
            ("MAGIC NWFD", {"--cert": write_file(make_foc(self.fo_pub, magic=b"NWFD"))}, "MAGIC"),
            ("VER 2", {"--cert": write_file(make_foc(self.fo_pub, ver=2))}, "VER"),
            ("CFLAGS 1", {"--cert": write_file(make_foc(self.fo_pub, cflags=1))}, "critical flag"),
            ("a 33-character name", {"--name": "N" * 33}, "--name is longer than 32 bytes"),
            ("a name with a tab", {"--name": "Unit\t7"}, "--name holds a byte"),
            ("a name with a non-ASCII letter", {"--name": "Unit \u00e9"}, "--name holds a byte"),
            ("http://", {"--src": "http://fleet.example/u"}, "https://"),
            ("a 97-character SRC", {"--src": "https://" + "a" * 89}, "--src is not 1 to 96 bytes"),
            ("a SRC with a DEL byte", {"--src": "https://fleet.example/u\x7f"}, "--src holds a byte"),
            ("ceiling days 0", {"--ceiling-days": "0"}, "--ceiling-days"),
            ("ceiling days 366", {"--ceiling-days": "366"}, "--ceiling-days"),
            ("ceiling runtime 0", {"--ceiling-runtime-h": "0"}, "--ceiling-runtime-h"),
            ("ceiling runtime 8761", {"--ceiling-runtime-h": "8761"}, "--ceiling-runtime-h"),
            ("epoch day 2020-01-01", {"--epoch-day": "2020-01-01"}, "--epoch-day"),
            ("epoch day 2200-01-01", {"--epoch-day": "2200-01-01"}, "--epoch-day"),
            ("a 31-byte seed file", {"--unlock-seed": seed31}, "--unlock-seed is not exactly 32 bytes"),
            ("a 31-byte root key", {"--root-pub": self.b64(self.root_pub[:31])}, "--root-pub"),
            ("a 31-hex-digit unit", {"--unit": UNIT_HEX[:31]}, "--unit"),
        ]
        for label, kw, why in cases:
            args = dict(u)
            args.update(kw)
            self.refused(label, self.enrol_args(**args), why)

        self.refused("a root key that is not base64", self.enrol_args(**{"--root-pub": "%%%"}), "--root-pub")

        # The outputs already there: a .nwe1, a .seed, and a dangling link where the .nwe1 goes.
        nwe1 = os.path.join(self.out, UNIT_HEX + ".nwe1")
        with open(nwe1, "wb") as f:
            f.write(b"an earlier payload\n")
        self.refused("an existing .nwe1", self.enrol_args(**u), "never overwrites")
        self.refused("an existing .nwe1 with --unlock-seed",
                     self.enrol_args(**dict(u, **{"--unlock-seed": write_file(bytes(32))})), "never overwrites")
        os.unlink(nwe1)
        with open(os.path.join(self.out, UNIT_HEX + ".seed"), "wb") as f:
            f.write(bytes(32))
        self.refused("an existing .seed", self.enrol_args(**u), "never overwrites")
        os.unlink(os.path.join(self.out, UNIT_HEX + ".seed"))
        os.symlink(os.path.join(W, "nowhere"), nwe1)
        self.refused("a dangling link at the .nwe1", self.enrol_args(**u), "never overwrites")


class T3Secrets(Base):
    def test_t3_seed_mode_and_quiet_output(self):
        name = "Bench Tablet 42"
        r = run_tool(self.enrol_args(**{"--unit": UNIT_HEX, "--name": name}), umask=0o000)
        self.assertEqual(r.returncode, 0, r.stderr)
        seedf = os.path.join(self.out, UNIT_HEX + ".seed")
        self.assertEqual(os.stat(seedf).st_mode & 0o777, 0o600)
        nwe1 = os.path.join(self.out, UNIT_HEX + ".nwe1")
        self.assertEqual(os.stat(nwe1).st_mode & 0o777, 0o600, "the payload carries the seed")
        with open(seedf, "rb") as f:
            seed = f.read()
        self.assertEqual(len(seed), 32)
        with open(KEYS["fo"]) as f:
            pem_body = [ln for ln in f.read().splitlines() if ln and not ln.startswith("-")]
        printed = (r.stdout + r.stderr).decode()
        forbidden = {
            "seed hex": seed.hex(), "seed HEX": seed.hex().upper(),
            "seed base64": base64.b64encode(seed).decode(),
            "seed base64url": base64.urlsafe_b64encode(seed).decode().rstrip("="),
            "name": name,
        }
        for i, ln in enumerate(pem_body):
            forbidden["PEM body line %d" % i] = ln
        for label, text in forbidden.items():
            self.assertNotIn(text, printed, label)
        self.assertIn("wrote " + seedf, printed)

    def test_t3_payload_mode_under_umask_022(self):
        # The payload's BODY[160:192] is the unlock seed: it is 0600 under the common umask too, with a new seed
        # and with an escrowed one (RF-001).
        r = run_tool(self.enrol_args(**{"--unit": UNIT_HEX}), umask=0o022)
        self.assertEqual(r.returncode, 0, r.stderr)
        for ext in (".nwe1", ".seed"):
            path = os.path.join(self.out, UNIT_HEX + ext)
            self.assertEqual(os.stat(path).st_mode & 0o777, 0o600, ext)
        seedf = os.path.join(self.out, UNIT_HEX + ".seed")
        other = "0f0e0d0c0b0a09080706050403020100"
        r = run_tool(self.enrol_args(**{"--unit": other, "--unlock-seed": seedf}), umask=0o022)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.lexists(os.path.join(self.out, other + ".seed")))
        path = os.path.join(self.out, other + ".nwe1")
        self.assertEqual(os.stat(path).st_mode & 0o777, 0o600, "the re-issued payload")


class T4Keygen(Base):
    def test_t4_keygen(self):
        key = os.path.join(self.out, "fleet-owner.key")
        r = run_tool(["keygen", key], umask=0o000)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(os.stat(key).st_mode & 0o777, 0o600)
        pub = raw_pub(key)
        lines = r.stdout.decode().splitlines()
        self.assertIn("public key " + base64.b64encode(pub).decode(), lines)
        self.assertIn("key id " + hashlib.sha256(b"nowhere-fleet-kid-v1|" + pub).digest()[:8].hex(), lines)
        p = run_tool(["pubkey", key])
        self.assertEqual(p.returncode, 0)
        self.assertEqual(p.stdout.decode().splitlines(), lines[-2:])

        with open(key, "rb") as f:
            before = f.read()
        again = run_tool(["keygen", key])
        self.assertEqual(again.returncode, 1, "keygen overwrote an existing key")
        with open(key, "rb") as f:
            self.assertEqual(f.read(), before, "keygen changed an existing key")
        link = os.path.join(self.out, "dangling.key")
        os.symlink(os.path.join(W, "nowhere-key"), link)
        self.assertEqual(run_tool(["keygen", link]).returncode, 1, "keygen followed a dangling link")
        self.assertFalse(os.path.lexists(os.path.join(W, "nowhere-key")))


class T5Defaults(Base):
    def test_t5_defaults(self):
        r = run_tool(self.enrol_args(**{"--unit": UNIT_HEX}))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn(b"Name the device", r.stdout)
        self.assertIn(b"name 0 bytes", r.stdout)
        with open(os.path.join(self.out, UNIT_HEX + ".nwe1")) as f:
            body, sig = parse_payload(f.read())
        with open(os.path.join(self.out, UNIT_HEX + ".seed"), "rb") as f:
            seed = f.read()
        self.assertEqual(body[199], 0, "NAME_LEN")
        self.assertEqual(body[296:328], bytes(32), "NAME")
        self.assertEqual(body[128:160], self.fo_pub, "SET_PUB defaults to FO_PUB")
        self.assertEqual(body[160:192], seed, "UNLOCK_SEED is the escrowed seed")
        self.assertTrue(openssl_verifies(self.fo_pub, ER_LABEL + body, sig))

    def test_t5_reissue_with_the_escrowed_seed(self):
        seed = bytes(range(100, 132))
        seedf = os.path.join(self.out, UNIT_HEX + ".seed")
        with open(seedf, "wb") as f:
            f.write(seed)
        r = run_tool(self.enrol_args(**{"--unit": UNIT_HEX, "--unlock-seed": seedf}))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(sorted(os.listdir(self.out)), [UNIT_HEX + ".nwe1", UNIT_HEX + ".seed"])
        with open(seedf, "rb") as f:
            self.assertEqual(f.read(), seed)
        with open(os.path.join(self.out, UNIT_HEX + ".nwe1")) as f:
            body, _ = parse_payload(f.read())
        self.assertEqual(body[112:128].hex(), UNIT_HEX)
        self.assertEqual(body[160:192], seed)

    def test_t5_random_unit(self):
        r = run_tool(self.enrol_args())
        self.assertEqual(r.returncode, 0, r.stderr)
        names = sorted(os.listdir(self.out))
        self.assertEqual(len(names), 2)
        self.assertRegex(names[0], r"^[0-9a-f]{32}\.nwe1$")
        self.assertEqual(names[1], names[0][:32] + ".seed")


class T6Offline(unittest.TestCase):
    def test_t6_no_network_import(self):
        with open(TOOL) as f:
            tree = ast.parse(f.read())
        banned = {"socket", "urllib", "http", "ssl", "requests", "importlib"}
        roots = set()
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                roots.update(a.name.split(".")[0] for a in node.names)
            elif isinstance(node, ast.ImportFrom):
                roots.add((node.module or "").split(".")[0])
            elif isinstance(node, ast.Name) and node.id == "__import__":
                roots.add("__import__")
        self.assertEqual(roots & (banned | {"__import__"}), set())
        self.assertIn("subprocess", roots)


# T1's whole payload line. Ed25519 is deterministic, so the same inputs always give these bytes. It is cut into
# 40-character pieces so that no line holds a long base64 run (ci/publish-source.sh's scan reads the zero padding
# after "Q" as an adb key).
GOLDEN_NWE1 = (
    "NWE1.AQAAAE5XRkMBAAEAPUAXw-hDiVqStwqnTRt"
    "-vJyYLM8uxJaMwM1V8Sr0ZgwAUwAAC47sFmaOEHJ"
    "HkmmkLm82l8iWJJTSw3ZMXcI7PjB0m6zjugFcD-f"
    "kqpbsppLFmGvxRdXIyjKXXUWDfuYJ4GRqAQABAgM"
    "EBQYHCAkKCwwNDg_8Uc2OYhiho42kftACMPBYCBb"
    "tE7ozA6xd65EVSJCAJVpaWlpaWlpaWlpaWlpaWlp"
    "aWlpaWlpaWlpaWlpaWlpaCfkBbSI4FwZodHRwczo"
    "vL2ZsZWV0LmV4YW1wbGUvdQAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB"
    "Vbml0IDcAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
    "AAA.8VD-QVRyedMvh3OjFEtRqa-24dunM-4Vv1mt"
    "pdyorbN_otTMGPvt3ykuLyrRrG92gqze8zLbfkSk"
    "emLjOxYEBg"
    "\n"
)

if __name__ == "__main__":
    unittest.main()
