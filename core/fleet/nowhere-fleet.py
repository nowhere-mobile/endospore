#!/usr/bin/env python3
# nowhere-fleet.py -- the fleet owner's public signing tool (NWP-20261228-20).
#
# WHAT IT IS. A fleet owner runs this tool on their own computer. It signs the enrolment record (ER) that marks one
# phone as a device of their fleet, and writes the NWE1 payload that the fleet owner shows as a QR code at intake.
# It is offline: it opens no network connection, and it sends nothing to Nowhere. Nowhere never sees an ER.
#
# THE DECISIONS. docs/product-decisions.md 2026-12-07 ("fleet work starts in full; ... the signing tools are split
# by who runs them"): the fleet owner's tools are public in this repo, beside the code that verifies what they sign,
# so a fleet owner can read that they never contact us. docs/product-decisions.md 2026-12-10 ("the fleet's signed
# objects take the byte formats docs/fleet-signed-objects.md proposes"), answers 3 (SET_PUB defaults to FO_PUB),
# 5 (the key id), 7 (the transparency-log proof), 8 (the NWE1. prefix), 10 (the day) and 11 (the device name).
#
# THE FORMATS. docs/fleet-signed-objects.md section 2 (common rules), 3.1 (the fleet-owner certificate, FOC: an input
# to this tool), 3.2 (the ER BODY, 328 bytes, and ER_SIG = Ed25519(FO_PUB, "nowhere-fleet-er-v1|" || BODY)) and 6
# (the device name must not name a person). The shape follows docs/fleet-lock-design.md section 8 stage 4 and
# core/vendor-common/prebuilts/sign-catalog.sh.
#
# THE PAYLOAD. "NWE1." + base64url(BODY) + "." + base64url(ER_SIG), base64url without padding, one line. The
# transparency-log proof joins the payload once the log is designed (answer 7); this tool does not write it yet.
#
# Usage:
#   nowhere-fleet.py keygen KEYFILE     a new Ed25519 key (PEM, mode 0600); prints its public key and key id
#   nowhere-fleet.py pubkey KEYFILE     prints the public key and key id of KEYFILE
#   nowhere-fleet.py enrol --key KEYFILE --cert FOC --root-pub B64 --src URL --ceiling-days N
#                          --ceiling-runtime-h N --out DIR [--name TEXT] [--set-pub B64] [--epoch-day YYYY-MM-DD]
#                          [--unit HEX32] [--unlock-seed FILE]
#       writes DIR/<unit hex>.nwe1 and, unless --unlock-seed names the unit's escrowed seed, DIR/<unit hex>.seed.
#       Both files are mode 0600: the ER BODY carries the unlock seed (bytes 160..191), so the payload is as secret
#       as the seed file. The fleet owner escrows the seed: it makes the unit's unlock codes. --unlock-seed re-issues
#       a unit's ER with the seed it already has.
#
# Needs Python 3 (standard library only) and the openssl command line, 1.1.1 or later. A refusal exits 1 and
# writes nothing. The tool never prints the unlock seed, the private key or the device name.
import argparse
import base64
import datetime
import hashlib
import os
import re
import struct
import subprocess
import sys
import tempfile

ER_LABEL = b"nowhere-fleet-er-v1|"
CERT_LABEL = b"nowhere-fleet-cert-v1|"
KID_LABEL = b"nowhere-fleet-kid-v1|"
PAYLOAD_PREFIX = "NWE1."

FOC_LEN = 108
BODY_LEN = 328
BVER = 1
SRC_MAX = 96
NAME_MAX = 32
CEILING_DAYS_MAX = 365
CEILING_RUNTIME_H_MAX = 8760
EPOCH_DAY_MAX = 65535
EPOCH_ORIGIN = datetime.date(2020, 1, 1)

# The DER SubjectPublicKeyInfo prefix of a raw 32-byte Ed25519 public key, as in sign-catalog.sh.
ED25519_SPKI_PREFIX = bytes.fromhex("302a300506032b6570032100")

NAME_NOTICE = "The name is shown on the phone until re-enrolment. Name the device, never a person."


class Refused(Exception):
    pass


# Every file the tool writes is new. It refuses an existing path, a dangling symbolic link too, and O_EXCL closes
# the window between that check and the write.
_NEW_FILE = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)


def _taken(path):
    return os.path.lexists(path)


def _write_new(path, data, private):
    """Write data to a new file. A private file is created under umask 077 and set to 0600."""
    if private:
        old_umask = os.umask(0o077)
    try:
        fd = os.open(path, _NEW_FILE, 0o600 if private else 0o644)
    except OSError:
        raise Refused("could not create %s as a new file" % path)
    finally:
        if private:
            os.umask(old_umask)
    try:
        if private:
            os.fchmod(fd, 0o600)
        view = memoryview(data)
        while view:
            view = view[os.write(fd, view):]
        os.fsync(fd)
    except OSError:
        os.close(fd)
        os.unlink(path)
        raise Refused("could not write %s" % path)
    os.close(fd)


def _openssl(args, data=None):
    """Run openssl without a shell. Its output is captured and never printed."""
    try:
        return subprocess.run(["openssl"] + args, input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except OSError:
        raise Refused("openssl was not found")


def _check_openssl():
    r = _openssl(["version"])
    m = re.match(rb"OpenSSL (\d+)\.(\d+)\.(\d+)", r.stdout)
    if r.returncode != 0 or not m or tuple(int(x) for x in m.groups()) < (1, 1, 1):
        raise Refused("openssl 1.1.1 or later is required")


def _kid(pub):
    return hashlib.sha256(KID_LABEL + pub).digest()[:8]


def _key_pub(keyfile, what):
    """The raw 32-byte public key of an Ed25519 private key file."""
    r = _openssl(["pkey", "-in", keyfile, "-pubout", "-outform", "DER", "-passin", "pass:"])
    der = r.stdout
    if r.returncode != 0 or len(der) != 44 or not der.startswith(ED25519_SPKI_PREFIX):
        raise Refused("%s is not an unencrypted Ed25519 private key that openssl can read" % what)
    return der[12:]


def _b64_pub(text, flag):
    try:
        raw = base64.b64decode(text.encode("ascii"), validate=True)
    except (ValueError, UnicodeEncodeError):
        raise Refused("%s is not standard base64" % flag)
    if len(raw) != 32:
        raise Refused("%s is not a 32-byte public key" % flag)
    return raw


def _verify(pub, message, sig, workdir):
    """Verify an Ed25519 signature with openssl, through a DER key rebuilt from the raw 32 public bytes."""
    der = os.path.join(workdir, "verify.der")
    msg = os.path.join(workdir, "verify.msg")
    sigf = os.path.join(workdir, "verify.sig")
    for path, data in ((der, ED25519_SPKI_PREFIX + pub), (msg, message), (sigf, sig)):
        with open(path, "wb") as f:
            f.write(data)
    r = _openssl(["pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", der, "-rawin", "-in", msg,
                  "-sigfile", sigf])
    for path in (der, msg, sigf):
        os.unlink(path)
    return r.returncode == 0


def _sign(keyfile, message, workdir):
    msg = os.path.join(workdir, "sign.msg")
    with open(msg, "wb") as f:
        f.write(message)
    r = _openssl(["pkeyutl", "-sign", "-inkey", keyfile, "-passin", "pass:", "-rawin", "-in", msg])
    os.unlink(msg)
    if r.returncode != 0 or len(r.stdout) != 64:
        raise Refused("openssl could not sign with --key")
    return r.stdout


def _printable(text):
    return all(0x20 <= c <= 0x7E for c in text)


def _b64u(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def _check_foc(foc, root_pub, fo_pub, workdir):
    """docs/fleet-signed-objects.md 3.1, as the chooser checks it before it writes an ER (3.2, check 4)."""
    if len(foc) != FOC_LEN:
        raise Refused("the certificate is not %d bytes" % FOC_LEN)
    if foc[0:4] != b"NWFC":
        raise Refused("the certificate's MAGIC is not NWFC")
    if foc[4] != 1:
        raise Refused("the certificate's VER is not 1")
    if foc[5] != 0:
        raise Refused("the certificate sets a critical flag")
    if foc[6] not in (0, 1):
        raise Refused("the certificate's ROOT_ID is not 0 or 1")
    if not _verify(root_pub, CERT_LABEL + foc[:44], foc[44:], workdir):
        raise Refused("the certificate's signature does not verify against --root-pub")
    if foc[8:40] != fo_pub:
        raise Refused("the certificate certifies another key, not the key in --key")


def _int_in(text, flag, top):
    if not re.fullmatch(r"[0-9]{1,6}", text) or not 1 <= int(text) <= top:
        raise Refused("%s is not a whole number from 1 to %d" % (flag, top))
    return int(text)


def _epoch_day(text):
    if text is None:
        day = datetime.datetime.now(datetime.timezone.utc).date()
    else:
        m = re.fullmatch(r"([0-9]{4})-([0-9]{2})-([0-9]{2})", text)
        try:
            day = datetime.date(*(int(x) for x in m.groups())) if m else None
        except ValueError:
            day = None
        if day is None:
            raise Refused("--epoch-day is not a date YYYY-MM-DD")
    n = (day - EPOCH_ORIGIN).days
    if not 1 <= n <= EPOCH_DAY_MAX:
        raise Refused("--epoch-day is not 1 to %d days after 2020-01-01" % EPOCH_DAY_MAX)
    return n


def build_body(foc, unit, set_pub, seed, epoch_day, ceiling_days, ceiling_h, src, name):
    """The ER BODY of docs/fleet-signed-objects.md 3.2, 328 bytes, big-endian, text zero-padded."""
    body = bytearray(BODY_LEN)
    body[0] = BVER  # CFLAGS (1), AFLAGS (2) and RSVD (3) stay 0
    body[4:112] = foc
    body[112:128] = unit
    body[128:160] = set_pub
    body[160:192] = seed
    struct.pack_into(">H", body, 192, epoch_day)
    struct.pack_into(">HH", body, 194, ceiling_days, ceiling_h)
    body[198] = len(src)
    body[199] = len(name)
    body[200:200 + len(src)] = src
    body[296:296 + len(name)] = name
    if len(body) != BODY_LEN:
        raise Refused("internal error: the body is not %d bytes" % BODY_LEN)
    return bytes(body)


def cmd_keygen(a):
    _check_openssl()
    if _taken(a.keyfile):
        raise Refused("%s exists; the tool never overwrites a file" % a.keyfile)
    r = _openssl(["genpkey", "-algorithm", "ed25519"])
    if r.returncode != 0 or not r.stdout:
        raise Refused("openssl could not make an Ed25519 key")
    _write_new(a.keyfile, r.stdout, private=True)
    print("wrote %s (keep it secret)" % a.keyfile)
    _print_pub(_key_pub(a.keyfile, "KEYFILE"))


def cmd_pubkey(a):
    _check_openssl()
    _print_pub(_key_pub(a.keyfile, "KEYFILE"))


def _print_pub(pub):
    print("public key %s" % base64.b64encode(pub).decode("ascii"))
    print("key id %s" % _kid(pub).hex())


def cmd_enrol(a):
    _check_openssl()
    fo_pub = _key_pub(a.key, "--key")
    root_pub = _b64_pub(a.root_pub, "--root-pub")
    set_pub = _b64_pub(a.set_pub, "--set-pub") if a.set_pub is not None else fo_pub

    src = os.fsencode(a.src)
    if not 1 <= len(src) <= SRC_MAX:
        raise Refused("--src is not 1 to %d bytes" % SRC_MAX)
    if not _printable(src):
        raise Refused("--src holds a byte that is not printable ASCII")
    if not src.startswith(b"https://"):
        raise Refused("--src does not start with https://")
    name = os.fsencode(a.name) if a.name is not None else b""
    if len(name) > NAME_MAX:
        raise Refused("--name is longer than %d bytes" % NAME_MAX)
    if not _printable(name):
        raise Refused("--name holds a byte that is not printable ASCII")

    ceiling_days = _int_in(a.ceiling_days, "--ceiling-days", CEILING_DAYS_MAX)
    ceiling_h = _int_in(a.ceiling_runtime_h, "--ceiling-runtime-h", CEILING_RUNTIME_H_MAX)
    epoch_day = _epoch_day(a.epoch_day)

    if a.unit is not None:
        if not re.fullmatch(r"[0-9a-fA-F]{32}", a.unit):
            raise Refused("--unit is not 32 hex digits")
        unit = bytes.fromhex(a.unit)
    else:
        unit = os.urandom(16)
    if a.unlock_seed is not None:
        try:
            with open(a.unlock_seed, "rb") as f:
                seed = f.read(33)
        except OSError:
            raise Refused("could not read --unlock-seed")
        if len(seed) != 32:
            raise Refused("--unlock-seed is not exactly 32 bytes")
    else:
        seed = os.urandom(32)

    try:
        with open(a.cert, "rb") as f:
            foc = f.read(FOC_LEN + 1)
    except OSError:
        raise Refused("could not read --cert")

    if os.path.lexists(a.out) and not os.path.isdir(a.out):
        raise Refused("--out is not a directory")
    nwe1_path = os.path.join(a.out, unit.hex() + ".nwe1")
    seed_path = os.path.join(a.out, unit.hex() + ".seed")
    if _taken(nwe1_path):
        raise Refused("%s exists; the tool never overwrites a file" % nwe1_path)
    if a.unlock_seed is None and _taken(seed_path):
        raise Refused("%s exists; the tool never overwrites a file" % seed_path)

    # The work directory is 0700 (mkdtemp) and holds the signed message, which carries the seed, only while openssl
    # reads it.
    with tempfile.TemporaryDirectory(prefix="nowhere-fleet-") as workdir:
        _check_foc(foc, root_pub, fo_pub, workdir)
        body = build_body(foc, unit, set_pub, seed, epoch_day, ceiling_days, ceiling_h, src, name)
        sig = _sign(a.key, ER_LABEL + body, workdir)
        if not _verify(fo_pub, ER_LABEL + body, sig, workdir):
            raise Refused("the new signature does not verify against the certificate's key")

    line = (PAYLOAD_PREFIX + _b64u(body) + "." + _b64u(sig) + "\n").encode("ascii")
    os.makedirs(a.out, exist_ok=True)
    written = []
    if a.unlock_seed is None:
        _write_new(seed_path, seed, private=True)
        written.append(seed_path)
    try:
        # The payload holds the seed in BODY[160:192]: it is a private file too (RF-001).
        _write_new(nwe1_path, line, private=True)
    except Refused:
        for path in written:
            os.unlink(path)
        raise
    written.insert(0, nwe1_path)

    print("unit %s" % unit.hex())
    print("fleet owner key id %s" % _kid(fo_pub).hex())
    print("settings key id %s" % _kid(set_pub).hex())
    print("ceilings %d days, %d h" % (ceiling_days, ceiling_h))
    print("name %d bytes" % len(name))
    for path in written:
        print("wrote %s" % path)
    if a.name is not None:
        print(NAME_NOTICE)


def main(argv):
    p = argparse.ArgumentParser(prog="nowhere-fleet.py", description="The fleet owner's offline signing tool.")
    sub = p.add_subparsers(dest="verb", required=True)
    k = sub.add_parser("keygen", help="make a new Ed25519 key")
    k.add_argument("keyfile")
    k.set_defaults(run=cmd_keygen)
    k = sub.add_parser("pubkey", help="print a key's public key and key id")
    k.add_argument("keyfile")
    k.set_defaults(run=cmd_pubkey)
    e = sub.add_parser("enrol", help="sign an enrolment record and write its NWE1 payload")
    e.add_argument("--key", required=True)
    e.add_argument("--cert", required=True)
    e.add_argument("--root-pub", required=True)
    e.add_argument("--src", required=True)
    e.add_argument("--ceiling-days", required=True)
    e.add_argument("--ceiling-runtime-h", required=True)
    e.add_argument("--out", required=True)
    e.add_argument("--name")
    e.add_argument("--set-pub")
    e.add_argument("--epoch-day")
    e.add_argument("--unit")
    e.add_argument("--unlock-seed")
    e.set_defaults(run=cmd_enrol)
    a = p.parse_args(argv)
    try:
        a.run(a)
    except Refused as err:
        print("refused: %s" % err, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
