#!/usr/bin/env python3
"""The Release Desk: docs/release-desk.md §7 stage 4 (NWP-20261202-24) and stage 5 (NWP-20261205-04).

A page on the build host, behind `tailscale serve`, where the operator follows a release the maintainer opened:

  release_desk.py open <BN> <verified-commit> <dev>[:<out>]...   the maintainer, in a shell on the build host
  release_desk.py serve --name <tailnet name> [--port 8770 | --socket PATH] [--idle 900]

`serve` runs as the signing user, started by systemd socket activation (nowhere-release-desk.socket), and exits after
--idle seconds with no request and no child. It shows each release's preflight (`sign-release.sh --preflight-only`),
its verify (`verify-release.sh`), and its installer manifests. It hands the manifests to the Manifest Signer and places
a returned signature only after three checks of its own (§5.4): the phone's own `ota-release-check`, the webfactory
zip's size and sha256 against the manifest, and the manifest on disk against the bytes it handed out.

The Desk listens in one of two ways (NWP-20261205-06). A Unix socket (the shipped unit's
%t/nowhere-release-desk.sock, or --socket PATH) marks the server `private`: only the signing user and root can connect,
and the Host must be the tailnet name (or `localhost` with the tailnet name in X-Forwarded-Host, which is what
`tailscale serve` sends to a unix: target). A loopback TCP port (--port, or a TCP socket from systemd) is not private: it
serves the read-only Desk of stage 4, and stage 5's Sign is refused there.

Stage 5 (§4.3 item 3): a release page that is ready to sign shows one passphrase field and a Sign button. Sign starts
`sign-release.sh <BN> <commit> <dev>[:<out>]...` as the Desk's own child (sitting-guard.sh allows its ancestors) in a
pseudo-terminal with echo off, and writes the passphrase to it ONCE, after the script's prompt. The passphrase is held
only in memory between the button press and that write: never on argv or in the child's environment (`password` and
`PW` are removed from it), never in a file, a URL, a log line or a reply. Sign is refused unless the server is marked
private (`server.private is True`, the Unix socket above; README "Known limits / The socket"): over loopback TCP every
Desk answers 403. A failed device offers Retry this device, which reruns the script for that device alone.

The Desk runs ONE child at a time (§4.2): a preflight, a verify, the agent's signature check or a signing session,
which holds the lock until the script ends. A second request while one runs is answered 409 "busy", EXCEPT that a
signature placement waits for the signature placement before it (up to SIG_QUEUE_WAIT seconds, on SIG_LOCK), and the
page sends a drop's files one after another. A signature that arrives while a preflight, a verify or a signing session
runs is still answered 409 "busy" at once.

Stage 6, §9.5 slice 5 (NWP-20261217-30): after a Verify in which every device passes, the Desk writes the release's
SBOM with ci/gen-sbom.py, still under CHILD_LOCK. It reads the version and source commit out of each signed
target-files zip, requires the ENDOSPORE_REPO checkout at that commit and unmodified, and never rewrites an SBOM that
is already there (README "Verify writes the SBOM").

Stage 6, §9.5 slice 3 (NWP-20261224-14): the release page's Checkout section puts ENDOSPORE_REPO, the Desk's own
linked worktree and never the main clone, at the release's commit: fetch, checkout --detach, then
verified-commit-guard.sh from that commit, under CHILD_LOCK. Any failure, or a modified tracked file, is a refusal
(put_checkout; README "The release checkout").

Stage 6, §9.5 slice 4 (NWP-20261225-21): the release page's Build button queues each device not built. A tick (each
release-page GET and each pass of the serve loop) moves the queue one step under CHILD_LOCK, taken without waiting: it
puts the checkout at the release's commit, then starts build-device.sh <dev> <BN> as the transient user unit
nowhere-build-<BN>-<dev> (systemd-run --user, VARIANT=user, the record's out dir, never --release), one device at a time
across the Desk. A device reads built only when its unit has ended and its output holds the three self-assert lines with
the Desk's own values and its BUILD DONE line. Sign, Preflight, Verify and Checkout wait while a build is pending
(README "Build the devices").

Public checks (NWP-20261217-29, docs/release-desk.md §9.4 check 6): per device with a placed .sig, the release page runs
runbook §7's four fetches against NOWHERE_DESK_INSTALLER_BASE and compares the edge's manifest and .sig byte for byte
with the bytes the Desk handed out and placed. No redirect is followed and no edge body is kept.

The Open form, §9.5 slice 2 (NWP-20261224-13): the maintainer's login sees a form on the first page that takes the
build number, the devices and the verified commit typed in full (40 hex). POST /api/open checks the commit is on
origin/main after a fetch, shows the values back, and writes the record only on confirmation, through the same
write_release as `open` in a shell.

The canary passed (NWP-20261225-22, docs/release-desk.md §9.2 step 6, §9.5 slice 8 part 1): after the canary's OTA is
published, the maintainer's form writes editions/endospore/canary-pass/<version> in the Desk's checkout at the release's
commit, the three lines canary-guard.sh reads. The version is the canary's signed build's; an existing pass is never
overwritten (README "The canary passed").

The canary's OTA (NWP-20261224-15, docs/release-desk.md §9.2 step 5, §9.5 slice 7): the one release device that
canary-guard.sh's CANARY_DEVICES names, after its Verify pass and its placed .sig, is published by e4-ota-publish.sh with
a fixed argv (the stable ring, no flag) and the store conf NOWHERE_OTA_STORE_CONF names, which only the children source.
The Desk then reads the store's marker back. A published canary is never published again (README "Publish the OTA").

The installer (NWP-20261225-24, docs/release-desk.md §9.2 step 8, §9.5 slice 10): per device, the release page sends the
signed manifest, its .sig and (for a storefront-hosted image) the webfactory zip over ssh to the beta storefront's
publish-only forced command (NOWHERE_DESK_INSTALLER_SSH and NOWHERE_DESK_INSTALLER_KEY). Only after the zip matches the
signed pin and the manifest is the one the Desk handed out; the canary only after its OTA is published on this Desk, a
fleet device only after canary-pass/<version>. A dl release sends no zip. A published installer is never published
again (README "Publish the installer").

Stdlib only. Pinned by test_release_desk.py (--mutate).
"""

import base64
import datetime
import getpass
import hashlib
import html
import json
import os
import re
import select
import shutil
import signal
import socket
import socketserver
import stat
import subprocess
import sys
import tempfile
import termios
import threading
import time
import urllib.error
import urllib.request
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urljoin, urlsplit

PORT = 8770
IDLE = 900
CHILD_TIMEOUT = 3600   # a preflight reads every target-files zip
AGENT_TIMEOUT = 60
BODY_MAX = 4096
MANIFEST_MAX = 1 << 20
BN_RE = re.compile(r"[0-9]{10}")
DEV_RE = re.compile(r"[a-z0-9]+")
COMMIT_RE = re.compile(r"[0-9a-f]{7,40}")
SIG_RE = re.compile(r"[A-Za-z0-9_-]{1,200}={0,2}")
VERSION_RE = re.compile(r"[0-9]+(\.[0-9]+){1,3}")
SHA_RE = re.compile(r"[0-9a-f]{64}")
LOGIN_RE = re.compile(r"[\x21-\x7e]{1,256}")
LINE_RE = re.compile(r"PREFLIGHT\t(OK|FAIL|WARN)\t(-|[a-z0-9]+)\t([a-z0-9-]+)\t(.*)")
SIGFILE_RE = r"^([a-z0-9]+)-manifest-([0-9]{10})\.json\.sig$"
SIGN_TIMEOUT_PER_DEVICE = 7200   # a signing session may run this long per device before its group is sent TERM
SIGN_KILL_GRACE = 60             # after TERM, the seconds before KILL
PASS_MAX = 1024                  # UTF-8 bytes; a canonical-mode pty line holds 4095
PASS_BAD_RE = re.compile(r"[\x00-\x1f\x7f]")   # a canonical-mode pty acts on ^C, ^U, ^D, erase and LF
# The literals of sign-release.sh the Desk parses. test_parsed_strings_are_in_sign_release pins each one.
SIGN_PROMPT = "passphrase for the release keys"
SIGN_WRONG = "the passphrase does not open"
SIGN_FINALIZE = ": finalize"
SIGN_DONE = "RELEASE DONE"
SIGN_FAILED = "FAILED"
SIGN_SIGNED = "signed"

# One plain sentence per check id of `sign-release.sh --preflight-only` (M04a). Draft words for Chester.
# An id not listed here shows the script's own text.
CHECK_WORDS = {
    "commit": "The release's commit is not a commit the build host's code has. Ask the maintainer.",
    "ota-conf": "The build host has no store settings for the update check. Ask the maintainer.",
    "image": "A device's build is missing. Ask the maintainer to build it first.",
    "build-number": "A device's build carries a different build number. Ask the maintainer to rebuild it.",
    "build-type": "A device's build is a test build, not a release build. Ask the maintainer to rebuild it.",
    "os-ref": "A device's build is for another device. Ask the maintainer to rebuild it.",
    "source-commit": "The build host's copy of the code is not at the release's commit. Ask the maintainer.",
    "patch-markers": "A device's build is missing a system change it must carry. Ask the maintainer.",
    "ring": "A device's build does not carry its release settings. Ask the maintainer.",
    "keys": "A device's signing keys are missing or incomplete. Ask the maintainer. Do not make new keys.",
    "signer-key": "The signing key check failed. Ask the maintainer.",
    "support": "A device is past its GrapheneOS support. Ask the maintainer.",
    "ota-stamp": "The version number is not above the one phones already run. Ask the maintainer.",
    "tmpdir": "The build host does not have enough free disk space to sign. Ask the maintainer.",
    "stale-keys": "A signing session ended without removing its keys. Ask the maintainer to remove them.",
    "upstream-gate": "GrapheneOS changed its signing scripts. Ask the maintainer to check them before signing.",
    "session": "Another program of the signing user is running. Close it, or ask the maintainer.",
    # The Desk's own line, not the script's (NWP-20261220-27): agent_fresh() over the host agent.
    "agent": "The Desk's copy of the phone's signature check is older than this release's code. Ask the maintainer "
             "to rebuild it.",
}
UNREADABLE = "The preflight's output could not be read."

# The SBOM step of Verify (docs/release-desk.md §9.2 step 3, §9.4 check 9, NWP-20261217-30). Each refusal is one of
# these fixed reasons, or gen-sbom's own first REFUSED line.
SBOM_REASONS = {
    "artifact": "artifact unreadable",
    "versions": "versions differ",
    "version": "version not X.Y.Z",
    "commits": "source commits differ",
    "head": "checkout not at the source commit",
    "modified": "checkout modified",
    "timeout": "gen-sbom ran past its time limit",
    "no start": "gen-sbom did not start",
    "no file": "gen-sbom wrote no file",
}
SBOM_VERSION_RE = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")   # gen-sbom.py's own --version rule
SOURCE_COMMIT_RE = re.compile(r"[0-9a-f]{40}")
GIT_TIMEOUT = 60

CHILD_LOCK = threading.Lock()   # ONE child at a time across the Desk (§4.2)
SIG_LOCK = threading.Lock()     # signature placements queue behind each other on this, then take CHILD_LOCK
SIG_QUEUE_WAIT = 600            # seconds: five signatures, each an agent check bounded by AGENT_TIMEOUT plus a
                                # webfactory sha256
ACTIVE_BN = None                # the release a signing session runs for; written only by the session, under the lock

# Draft words for Chester. Every word stage 5 adds to the page and its replies.
DESK_WORDS = {
    "header": "Follow a release, sign its device images, and place its manifest signatures.",
    "sign heading": "Sign the device images",
    "field": "Passphrase for the release keys",
    "sign": "Sign",
    "retry": "Retry this device",
    "not open": "Signing opens when the preflight is ready. The Desk must be on its private socket.",
    "waiting": "waiting",
    "signing": "signing",
    "signed": "signed",
    "failed": "failed",
    "result running": "The signing session runs. This page reloads every 10 seconds.",
    "result signed": "Every device is signed.",
    "result some failed": "Some devices failed. Use Retry this device.",
    "result wrong passphrase": "The passphrase does not open the keys. Nothing was signed. Try again.",
    "result refused before the prompt": "The signing script refused to start. Nothing was signed. Read the details.",
    "result timed out": "The signing session ran too long. The Desk stopped it. The keys were removed.",
    "result ended without a result": "The signing session ended without a result. Ask the maintainer.",
    "started": "The signing session started.",
    "times head": ("Device", "State", "Started (UTC)", "Ended (UTC)", "Took"),
    "session times": "Session started %s, ended %s, took %s.",
    "session running": "Session started %s, still signing.",
    "still signing": "signing…",
    "not private": "The Desk is not on its private socket. It cannot sign.",
    "run the preflight first": "Run the preflight first.",
    "bad request": "Type the passphrase. Do not use control characters.",
    "busy": "The Desk is busy with another task. Try again later.",
    "this device has not failed": "This device has not failed.",
    "use Retry this device": "A device is already signed. Use Retry this device for each failed device.",
    # the public checks, NWP-20261217-29
    "public heading": "Public checks",
    "public run": "Run the public checks",
    "public after sig": "after its signature is placed",
    "no installer base": "The installer address is not set. Ask the maintainer to set NOWHERE_DESK_INSTALLER_BASE.",
    "no signature placed": "Place this device's signature first.",
    "public a": "The public manifest names this build.",
    "public b": "The public manifest signature is there.",
    "public c": "The public image has the size the signed manifest pins.",
    "public d": "The public manifest and signature are the exact files the Desk gave out and placed.",
    # the suggested work ID, NWP-20270107-05: the Desk's refusal, and the page's words when the answer is lost
    "suggest read": "The Desk could not read the work IDs in use. Type the work ID.",
}


class UsageError(Exception):
    pass


class Refused(Exception):
    def __init__(self, reason, detail=""):
        Exception.__init__(self, reason)
        self.reason = reason
        self.detail = detail


# ---- paths -----------------------------------------------------------------------------------------------------------

def state_dir():
    d = os.environ.get("NOWHERE_DESK_STATE") or os.path.expanduser("~/.local/state/nowhere-release-desk")
    os.makedirs(d, mode=0o700, exist_ok=True)
    st = os.stat(d)
    if st.st_uid != os.getuid():
        raise SystemExit("release-desk: %s is not owned by this user" % d)
    if st.st_mode & 0o777 != 0o700:
        os.chmod(d, 0o700)
    return d


def sub(*parts):
    p = os.path.join(state_dir(), *parts)
    os.makedirs(os.path.dirname(p), mode=0o700, exist_ok=True)
    return p


def tree():
    return os.environ.get("ENDOSPORE_TREE") or "/mnt/build/graphene/grapheneos-2026121600"


def repo():
    return os.environ.get("ENDOSPORE_REPO") or "/mnt/build/nowhere-phone"


def agent_path():
    return os.environ.get("NOWHERE_AGENT") or "/tmp/agent_host"


def maintainer_login():
    """The maintainer's Tailscale login, from NOWHERE_DESK_MAINTAINER in the Desk's env file (docs/release-desk.md
    §9.3, §9.6 Q2). None when it is unset, empty or not a login. Read on every call: an env edit takes effect at the
    Desk's restart, and a test can set it."""
    v = (os.environ.get("NOWHERE_DESK_MAINTAINER") or "").strip()
    return v if LOGIN_RE.fullmatch(v) else None


def is_maintainer(login):
    """True only when the maintainer is named and login is that login EXACTLY: no case folding, no prefix, no domain
    match. The gate refuses the maintainer's acts with it, and the forms of those acts hide themselves with it."""
    m = maintainer_login()
    return m is not None and login == m


# The maintainer's acts (docs/release-desk.md §9.2): step 1 opens a release, step 6 records the canary pass, step 11
# opens the marker bump PR with the work ID the maintainer keeps or edits (§9.6 Q10, NWP-20261224-16); the Desk
# suggests that ID, on a route of its own (NWP-20270107-05). The gate answers 403 to every other login on these, and to
# every login while NOWHERE_DESK_MAINTAINER is unset, before any handler reads the body. A maintainer-only handler is
# added ONLY behind a row of this table.
MAINTAINER_ROUTES = (
    ("POST", r"/api/open"),
    ("POST", r"/api/release/([0-9]{10})/canary-pass"),
    ("POST", r"/api/release/([0-9]{10})/bump"),
    ("POST", r"/api/release/([0-9]{10})/bump/suggest"),
)


def maintainer_route(method, path):
    """-> (True, the build number or None) when method and path are a maintainer act, else (False, None)."""
    for meth, pattern in MAINTAINER_ROUTES:
        m = re.fullmatch(pattern, path)
        if meth == method and m:
            return True, (m.group(1) if m.groups() else None)
    return False, None


def rel_dir(bn, dev):
    return os.path.join(tree(), "releases", bn, "release-%s-%s" % (dev, bn))


def manifest_path(bn, dev):
    return os.path.join(rel_dir(bn, dev), "%s-manifest-%s.json" % (dev, bn))


def sig_path(bn, dev):
    return manifest_path(bn, dev) + ".sig"


def webfactory_path(bn, dev):
    return os.path.join(rel_dir(bn, dev), "%s-webfactory-%s.zip" % (dev, bn))


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_utc(v):
    """A utc_now() stamp -> datetime, or None for anything else."""
    try:
        return datetime.datetime.strptime(v, "%Y-%m-%dT%H:%M:%SZ")
    except (TypeError, ValueError):
        return None


def took(start, end):
    """'Xm Ys' from start to end (two utc_now() stamps), or '' when either is missing or end is before start."""
    a, b = parse_utc(start), parse_utc(end)
    if a is None or b is None or b < a:
        return ""
    secs = int((b - a).total_seconds())
    return "%dm %ds" % (secs // 60, secs % 60)


def write_atomic(path, data, mode=0o600):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(dir=d, prefix="." + os.path.basename(path) + ".")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def read_json(path):
    try:
        with open(path, "rb") as f:
            return json.loads(f.read().decode("utf-8"))
    except (OSError, ValueError):
        return None


def log_action(login, action, bn, device, result):
    """Append one line to log.jsonl. Only these six short fields: never a manifest's or a signature's bytes, and
    never a child's output."""
    line = json.dumps({"utc": utc_now(), "login": str(login), "action": str(action), "bn": str(bn),
                       "device": str(device), "result": str(result)}, sort_keys=False) + "\n"
    fd = os.open(sub("log.jsonl"), os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        os.write(fd, line.encode("utf-8"))
    finally:
        os.close(fd)


# ---- open (the maintainer, in a shell) -------------------------------------------------------------------------------

def parse_open_args(argv):
    """-> (bn, commit, [(dev, out or None)]). The checks and words of sign-release.sh's own usage."""
    if len(argv) < 3:
        raise UsageError("name the build number, the verified commit and at least one device")
    bn, commit, rest = argv[0], argv[1], argv[2:]
    if not BN_RE.fullmatch(bn):
        raise UsageError("build number '%s' is not 10 digits" % bn)
    if not COMMIT_RE.fullmatch(commit):
        raise UsageError("commit '%s' is not 7-40 lowercase hex" % commit)
    devs = []
    for a in rest:
        d, out = a, None
        if ":" in a:
            d, out = a.split(":", 1)
            if not out:
                raise UsageError("device '%s' names an empty out dir" % d)
        if not DEV_RE.fullmatch(d):
            raise UsageError("bad device '%s' -- use lowercase alphanumerics" % d)
        if any(d == e for e, _ in devs):
            raise UsageError("device '%s' is named twice" % d)
        devs.append((d, out))
    return bn, commit, devs


def release_is_open(bn):
    """True when bn already has a release record. The one predicate for "already open", in the shell and the form."""
    return os.path.exists(sub("releases", bn + ".json"))


def write_release(bn, commit, devs, who):
    """Write the release record of a parsed open (bn, commit, [(dev, out or None)]) and log it. -> the record.
    Both the shell (`release_desk.py open`) and the maintainer's Open form (POST /api/open) write through this one
    function, so the record has one shape. Raises Refused("already open") when bn has a record: nothing is
    overwritten."""
    if release_is_open(bn):
        raise Refused("already open")
    rec = {"bn": bn, "commit": commit,
           "devices": [dict({"device": d}, **({"out": o} if o is not None else {})) for d, o in devs],
           "opened_utc": utc_now(), "opened_by": who}
    write_atomic(sub("releases", bn + ".json"), (json.dumps(rec, indent=1) + "\n").encode("utf-8"))
    log_action(who, "open", bn, ",".join(d for d, _ in devs), "opened")
    return rec


def cmd_open(argv):
    try:
        bn, commit, devs = parse_open_args(argv)
    except UsageError as e:
        sys.stderr.write("usage: release_desk.py open <BN> <verified-commit> <dev>[:<out-dir>]...\n    %s\n" % e)
        return 2
    try:
        write_release(bn, commit, devs, "shell:" + getpass.getuser())
    except Refused:
        sys.stderr.write("release_desk.py: release %s is already open\n" % bn)
        return 1
    print("release %s opened: %s at %s" % (bn, " ".join(d for d, _ in devs), commit))
    return 0


# The words of the maintainer's Open form and of POST /api/open (docs/release-desk.md §9.4 Open, §9.5 slice 2,
# NWP-20261224-13). Draft words for Chester. parse_open_args' own words are not copied here: a reply carries them as
# they are.
OPEN_WORDS = {
    "heading": "Open a release",
    "help": "Open a release after you verify its commit. Type the commit in full, from the place where you verified "
            "it. The Desk checks that the commit is on origin/main. Then it shows the values for you to confirm.",
    "bn label": "Build number",
    "devices label": "Devices",
    "devices help": "Put a space between two devices. To name a build output, add a colon and the output folder, "
                    "for example: lynx tokay:out-tokay",
    "commit label": "Verified commit, typed in full (40 characters)",
    "out": "output folder",
    "check": "Check",
    "checking": "The Desk checks the commit against origin/main.",
    "check these": "Check these values. If they are correct, open the release.",
    "open": "Open this release",
    "opening": "The Desk opens the release.",
    "bad request": "The request is not complete. Fill in every field.",
    "full commit": "Type the commit in full: 40 lowercase hex characters.",
    "already open": "This release is already open. Nothing was changed.",
    "busy": "The Desk is busy with another task. Try again later.",
    "fetch failed": "fetch failed. Nothing was opened.",
    "not on main": "This commit is not on origin/main after a fetch.",
    "network": "The Desk did not answer. Nothing was opened. Try again.",
    "unsure": "The Desk did not answer. The release can be open now. Reload this page and look for it in the "
              "release list before you try again.",
}


def open_from_form(login, req):
    """POST /api/open, for the maintainer (the gate's MAINTAINER_ROUTES row refused every other login). req is the
    checked body {bn, devices, commit, confirm}. -> (status, reply).

    The checks run in this order, on every request, the confirming one too: parse_open_args, the full commit, the
    record, then under CHILD_LOCK a fetch of origin and the commit's ancestry to refs/remotes/origin/main. The fetch is
    a check, never a source: nothing is read from the checkout's HEAD. confirm false writes nothing; confirm true opens
    what the request names. The Desk keeps no pending state between the two."""
    def refuse(status, key, bn="-", reason=None):
        log_action(login, "open", bn, "-", "refused: " + key)
        return status, {"error": key, "reason": reason or OPEN_WORDS[key]}

    try:
        bn, commit, devs = parse_open_args([req["bn"], req["commit"]] + req["devices"].split())
    except UsageError as e:
        return refuse(400, "usage", reason=str(e))
    if not SOURCE_COMMIT_RE.fullmatch(commit):
        return refuse(400, "full commit", bn)
    if release_is_open(bn):
        return refuse(409, "already open", bn)
    if not CHILD_LOCK.acquire(blocking=False):
        return refuse(409, "busy", bn)
    try:
        if git_out("fetch", "-q", "origin") is None:
            return refuse(400, "fetch failed", bn)
        if git_out("merge-base", "--is-ancestor", commit, "refs/remotes/origin/main") is None:
            return refuse(400, "not on main", bn)
        shown = [dict({"device": d}, **({"out": o} if o is not None else {})) for d, o in devs]
        if req["confirm"] is not True:
            return 200, {"confirm": {"bn": bn, "commit": commit, "devices": shown}}
        try:
            write_release(bn, commit, devs, "desk:" + login)
        except Refused:
            return refuse(409, "already open", bn)
        return 200, {"opened": bn}
    finally:
        CHILD_LOCK.release()


def load_release(bn):
    if not BN_RE.fullmatch(bn or ""):
        return None
    rec = read_json(os.path.join(state_dir(), "releases", bn + ".json"))
    if not isinstance(rec, dict) or rec.get("bn") != bn:
        return None
    return rec


def release_devices(rec):
    return [d["device"] for d in rec.get("devices", [])]


def list_releases():
    d = os.path.join(state_dir(), "releases")
    try:
        names = sorted(os.listdir(d), reverse=True)
    except OSError:
        return []
    out = []
    for n in names:
        if n.endswith(".json"):
            rec = load_release(n[:-5])
            if rec is not None:
                out.append(rec)
    return out


# ---- children and their output ---------------------------------------------------------------------------------------

def parse_preflight(rc, text):
    """Pins M04a's grammar. -> {ready, readable, lines, last, rc}."""
    lines, readable, last, fail = [], True, None, False
    raw = text.splitlines()
    for i, ln in enumerate(raw):
        m = LINE_RE.fullmatch(ln)
        if m:
            level, dev, check, txt = m.groups()
            fail = fail or level == "FAIL"
            lines.append({"level": level, "device": dev, "check": check, "text": txt,
                          "words": CHECK_WORDS.get(check, "")})
            continue
        if i == len(raw) - 1 and (ln == "PREFLIGHT\tPASS" or re.fullmatch(r"PREFLIGHT\tREFUSED\t[0-9]+", ln)):
            last = "PASS" if ln.endswith("PASS") else "REFUSED"
            continue
        readable = False
    if last is None:
        readable = False
    ready = rc == 0 and readable and last == "PASS" and not fail
    return {"ready": ready, "readable": readable and rc == 0, "lines": lines, "last": last, "rc": rc}


def parse_verify(rc, text, devices):
    """-> {dev: "pass"|"fail"}. A device passes only when rc is 0 and its block has an ok line and no FAIL line."""
    blocks, cur = {}, None
    for ln in text.splitlines():
        m = re.fullmatch(r"== ([a-z0-9]+) ==", ln)
        if m:
            cur = m.group(1)
            blocks.setdefault(cur, [])
        elif cur is not None:
            blocks[cur].append(ln)
    res = {}
    for d in devices:
        b = blocks.get(d)
        ok = b is not None and any(x.startswith("    ok    ") for x in b)
        bad = b is None or any(x.startswith("    FAIL  ") for x in b)
        res[d] = "pass" if rc == 0 and ok and not bad else "fail"
    return res


def run_child(argv, env, out_path, err_path):
    """Run one child of the Desk, stdin /dev/null. -> rc (-9 when it ran past CHILD_TIMEOUT and was killed)."""
    with open(out_path, "wb") as out, open(err_path, "wb") as err:
        p = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=out, stderr=err, env=env)
        try:
            return p.wait(timeout=CHILD_TIMEOUT)
        except subprocess.TimeoutExpired:
            p.kill()
            p.wait()
            return -9


def read_text(path, cap=1 << 20):
    try:
        with open(path, "rb") as f:
            return f.read(cap).decode("utf-8", "replace")
    except OSError:
        return ""


def preflight(login, rec):
    bn = rec["bn"]
    argv = ["bash", os.path.join(repo(), "editions/endospore/build/sign-release.sh"), "--preflight-only", bn,
            rec["commit"]]
    argv += [d["device"] + (":" + d["out"] if d.get("out") else "") for d in rec["devices"]]
    out, err = sub("results", bn, "preflight.stdout"), sub("results", bn, "preflight.stderr")
    rc = run_child(argv, child_env(), out, err)
    res = parse_preflight(rc, read_text(out))
    fresh = agent_fresh()
    res["lines"].append({"level": "OK" if fresh == "fresh" else "FAIL", "device": "-", "check": "agent",
                         "text": "host agent " + ("freshness unknown" if fresh == "unknown" else fresh),
                         "words": CHECK_WORDS["agent"]})
    if fresh != "fresh":
        res["ready"] = False
    res.update({"utc": utc_now(), "login": login})
    write_atomic(sub("results", bn, "preflight.json"), json.dumps(res).encode("utf-8"))
    log_action(login, "preflight", bn, "-", "ready" if res["ready"] else ("not ready" if res["readable"] else "red"))
    return res


def verify(login, rec):
    bn, devs = rec["bn"], release_devices(rec)
    argv = ["bash", os.path.join(repo(), "editions/endospore/build/verify-release.sh"), bn] + devs
    env = child_env()
    env["TREE"] = tree()
    out, err = sub("results", bn, "verify.stdout"), sub("results", bn, "verify.stderr")
    rc = run_child(argv, env, out, err)
    res = {"devices": parse_verify(rc, read_text(out), devs), "rc": rc, "utc": utc_now(), "login": login}
    log_action(login, "verify", bn, "-", " ".join("%s:%s" % kv for kv in sorted(res["devices"].items())))
    res["sbom"] = sbom(login, rec, res["devices"])
    write_atomic(sub("results", bn, "verify.json"), json.dumps(res).encode("utf-8"))
    return res


# ---- the SBOM (§9.2 step 3, §9.4 check 9) ----------------------------------------------------------------------------

def sbom_path(bn, version):
    return os.path.join(tree(), "releases", bn, "nowhere-phone-%s-%s.spdx.json" % (version, bn))


def read_artifact(bn, dev):
    """-> (version, source commit), each stripped, from the device's SIGNED target-files zip."""
    with zipfile.ZipFile(os.path.join(rel_dir(bn, dev), "%s-target_files.zip" % dev)) as z:
        return (z.read("SYSTEM/etc/nowhere-ota-version").decode("utf-8").strip(),
                z.read("SYSTEM/etc/nowhere/source-commit").decode("utf-8").strip())


def git_out(*args):
    """`git -C <repo> args`, bounded. -> its stdout, or None when it did not run or exited non-zero."""
    try:
        p = subprocess.run(["git", "-C", repo()] + list(args), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, env=child_env(), timeout=GIT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None


def first_refused(path):
    for ln in read_text(path).splitlines():
        if ln.startswith("gen-sbom: REFUSED"):
            return ln.strip()
    return ""


def sbom(login, rec, devices):
    """Verify's SBOM step, under the CHILD_LOCK the handler holds. -> {result, file, reason}; logged, never its
    output. The output of an earlier attempt is removed first, so Details never shows an old refusal."""
    bn = rec["bn"]
    out, err = sub("results", bn, "sbom.stdout"), sub("results", bn, "sbom.stderr")
    for p in (out, err):
        try:
            os.unlink(p)
        except FileNotFoundError:
            pass
    res = sbom_step(rec, devices, out, err)
    log_action(login, "sbom", bn, "-", res["result"])
    return res


def sbom_step(rec, devices, out, err):
    bn, devs = rec["bn"], release_devices(rec)

    def no(why):
        return {"result": "not written", "file": "", "reason": SBOM_REASONS.get(why, why)}

    if not devs or any(devices.get(d) != "pass" for d in devs):
        return {"result": "skipped", "file": "", "reason": ""}
    arts = []
    for d in devs:
        try:
            arts.append(read_artifact(bn, d))
        except (OSError, KeyError, ValueError, EOFError, RuntimeError, zipfile.BadZipFile):
            return no("artifact")
    version, src = arts[0]
    if len(set(v for v, _ in arts)) != 1:
        return no("versions")
    if not SBOM_VERSION_RE.fullmatch(version):
        return no("version")
    if len(set(c for _, c in arts)) != 1 or not SOURCE_COMMIT_RE.fullmatch(src):
        return no("commits")
    # runbook §3's "from a checkout at the verified commit", made a check
    head = (git_out("rev-parse", "HEAD") or "").strip()
    if head != src:
        return no("head")
    if not head.startswith(rec["commit"]):
        return no("head")
    status = git_out("status", "--porcelain", "--untracked-files=no")
    if status is None or status.strip():
        return no("modified")
    path = sbom_path(bn, version)
    if os.path.exists(path):   # never rewritten: the file records `created`
        return {"result": "already written", "file": os.path.basename(path), "reason": ""}
    argv = ["python3", "-I", os.path.join(repo(), "ci/gen-sbom.py"), "--repo", repo(), "--version", version,
            "--build", bn, "--created", utc_now(), "-o", path]
    try:
        rc = run_child(argv, child_env(), out, err)
    except OSError:
        return no("no start")
    if rc == 0 and os.path.isfile(path):
        return {"result": "written", "file": os.path.basename(path), "reason": ""}
    return no(first_refused(err) or ("timeout" if rc == -9 else "no file"))


# ---- the release checkout (§9.3 option (b), §9.4 check 1, §9.5 slice 3, NWP-20261224-14) -----------------------------

# Draft words for Chester. Every word the Checkout section adds to the page and its replies. A short commit in the
# record is refused with PUB_WORDS["commit"].
CHECKOUT_WORDS = {
    "heading": "Checkout",
    "button": "Put the checkout at this release's commit",
    "never": "The checkout is not yet at this release's commit. Put it there before a build.",
    "ok": "The checkout is at %s since %s.",
    "refused": "Refused at %s: %s",
    "not worktree": ("The Desk's checkout is not its own release worktree. The Desk does not move the main clone. "
                     "Ask the maintainer."),
    "modified": "A tracked file in the Desk's checkout is modified. The Desk did not move the checkout. Ask the "
                "maintainer.",
    "fetch": "The Desk could not fetch the code. Try again later, or ask the maintainer.",
    "checkout": "The Desk could not put the checkout at the release's commit. Ask the maintainer.",
    "guard": "The commit check did not pass. Ask the maintainer.",
}
GUARD_REL = "editions/endospore/build/verified-commit-guard.sh"


def git_dir_of(flag):
    """`git rev-parse <flag>` in repo() as a real absolute path, or None."""
    v = git_out("rev-parse", flag)
    v = v.strip() if v is not None else ""
    return os.path.realpath(os.path.join(repo(), v)) if v else None


def put_checkout(login, rec):
    """Put the Desk's release worktree (repo(), ENDOSPORE_REPO) at the release's commit: fetch, detach, then
    verified-commit-guard.sh from that commit. -> {result, head, reason, utc, login}, written to
    results/<BN>/checkout.json (the guard's one line at most, never more of a child's output) and logged.

    The caller holds CHILD_LOCK for the whole call. Slice 4 (Build) calls this before EVERY build, under that lock,
    and builds only on "ok". Each refusal is a fixed word and comes before HEAD or a tracked file moves, except a
    guard refusal (its own first line), which can leave HEAD at the commit. Untracked files (a canary-pass file) are
    kept: checkout --detach leaves them. Preflight, sign, verify and the SBOM step keep reading repo(), which is
    this worktree."""
    commit = rec.get("commit") if isinstance(rec.get("commit"), str) else ""
    reason, ok = checkout_step(commit)
    head = "" if reason == PUB_WORDS["commit"] else (git_out("rev-parse", "HEAD") or "").strip()
    res = {"result": "ok" if ok else "refused", "head": head, "reason": reason, "utc": utc_now(), "login": login}
    write_atomic(sub("results", rec["bn"], "checkout.json"), json.dumps(res).encode("utf-8"))
    log_action(login, "checkout", rec["bn"], "-", res["result"])
    return res


def checkout_step(commit):
    """The steps of put_checkout, in order. -> (reason, ok): the guard's success line, or the refusal."""
    w = CHECKOUT_WORDS
    if not SOURCE_COMMIT_RE.fullmatch(commit):
        return PUB_WORDS["commit"], False
    gd, cd = git_dir_of("--git-dir"), git_dir_of("--git-common-dir")
    if gd is None or cd is None or gd == cd:   # a main clone: §9.3 option (a) was rejected
        return w["not worktree"], False
    dirty = git_out("status", "--porcelain", "--untracked-files=no")
    if dirty is None or dirty.strip():   # checkout --detach would carry the edits along
        return w["modified"], False
    if git_out("fetch", "-q", "origin") is None:
        return w["fetch"], False
    if git_out("checkout", "-q", "--detach", commit) is None:
        return w["checkout"], False
    try:
        p = subprocess.run(["sh", os.path.join(repo(), GUARD_REL), repo(), commit], stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=child_env(), timeout=GIT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return w["guard"], False
    out = p.stdout.decode("utf-8", "replace").splitlines()
    err = [ln.strip() for ln in p.stderr.decode("utf-8", "replace").splitlines() if ln.strip()]
    if p.returncode != 0:
        return (err[0] if err else w["guard"]), False
    return (out[0].strip() if out else ""), True


def checkout_section(bn):
    e, w = html.escape, CHECKOUT_WORDS
    b = ["<h2>%s</h2><p><button onclick=\"run('/api/release/%s/checkout')\">%s</button></p>" % (
        e(w["heading"]), bn, e(w["button"]))]
    co = read_json(os.path.join(state_dir(), "results", bn, "checkout.json"))
    if not isinstance(co, dict):
        b.append("<p>%s</p>" % e(w["never"]))
    elif co.get("result") == "ok":
        b.append("<p class=ok>%s</p><p class=small>%s</p>" % (
            e(w["ok"] % (co.get("head", ""), co.get("utc", ""))), e(str(co.get("reason", "")))))
    else:
        b.append("<p class=fail>%s</p>" % e(w["refused"] % (co.get("utc", ""), co.get("reason", ""))))
    return "".join(b)


# ---- building the devices (§9.2 step 2, §9.3 "Running a build", §9.4 checks 1-3, §9.5 slice 4, NWP-20261225-21) ------

# Draft words for Chester. Every word the Build section adds to the page and its replies.
BUILD_WORDS = {
    "heading": "Build",
    "button": "Build the devices",
    "rebuild": "Rebuild this device",
    "queued": "queued",
    "building": "building",
    "built": "built",
    "failed": "failed",
    "never": "No device is built yet. The Desk builds one device at a time.",
    "running": "A build runs. This page reloads every 10 seconds.",
    "head": ("Device", "State", "Unit", "Started (UTC)", "Ended (UTC)", "Took", "Self-check lines"),
    "bn": "built build_number.txt = %s",
    "osref": "image os-ref = %s",
    "imgbn": "image build number = %s",
    "missing": "(the line is missing)",
    "no done": "The build did not end with its BUILD DONE line.",
    "failed line": "The build printed a FAILED line.",
    "bad lines": "A self-check line is red.",
    "not started": "the build did not start",
    "checkout": "The Desk could not put the checkout at the release's commit.",
    "pending": "A build is pending. Wait for it to finish.",
    "signed": "A device of this release is signed, or a signing session runs. A new build would orphan the "
              "signatures. Ask the maintainer.",
    "not failed": "This device has not failed.",
    "all built": "Every device of this release is built.",
    "unknown device": "This device is not in the release.",
}
BUILD_SCRIPT = "editions/endospore/build/build-device.sh"
BUILD_KEYS = ("bn", "osref", "imgbn")
BUILD_LINES = (("bn", re.compile(r"\s*built build_number\.txt\s*=\s*(.*?)\s*")),
               ("osref", re.compile(r"\s*image os-ref\s*=\s*(.*?)\s*\(want ([^)]*)\)\s*")),
               ("imgbn", re.compile(r"\s*image build number\s*=\s*(.*?)\s*\(want ([^)]*)\)\s*")))
BUILD_ENDED = ("inactive", "failed")   # every other ActiveState, or no answer, keeps a device "building"


def build_unit(bn, dev):
    return "nowhere-build-%s-%s" % (bn, dev)


def build_path(bn):
    return sub("results", bn, "build.json")


def build_out_path(bn, dev):
    return sub("results", bn, "build-%s.out" % dev)


def load_build(bn):
    """results/<BN>/build.json's devices: {dev: {state, unit, login, queued_utc, started_utc, ended_utc, checks,
    reason}}, or {}."""
    rec = read_json(os.path.join(state_dir(), "results", bn, "build.json"))
    devs = rec.get("devices") if isinstance(rec, dict) else None
    return {d: e for d, e in devs.items() if isinstance(e, dict)} if isinstance(devs, dict) else {}


def save_build(bn, devs):
    write_atomic(build_path(bn), (json.dumps({"devices": devs}, indent=1) + "\n").encode("utf-8"))


def build_pending_in(bn):
    return any(e.get("state") in ("queued", "building") for e in load_build(bn).values())


def build_pending():
    """True while any device of any open release is queued or building. Sign, Preflight, Verify and Checkout wait
    on it, and the Desk does not exit on idle while it holds."""
    return any(build_pending_in(rec["bn"]) for rec in list_releases())


def build_argv(rec, dev):
    """The transient user unit that builds one device (§9.3 "Running a build"). A user unit gets the user manager's
    environment, never the Desk's: only these values reach it, and never --release (the build is kind dev to
    ring-for-build.sh, as runbook §1's command is)."""
    bn = rec["bn"]
    out = next((d.get("out") for d in rec["devices"] if d["device"] == dev), None) or "out-" + dev
    argv = ["systemd-run", "--user", "--unit=" + build_unit(bn, dev), "--collect",
            "-p", "StandardOutput=truncate:" + build_out_path(bn, dev),
            "--working-directory=" + repo(), "--setenv=VARIANT=user", "--setenv=OUT_DIR=" + out,
            "--setenv=ENDOSPORE_REPO=" + repo()]
    if os.environ.get("ENDOSPORE_TREE"):
        argv.append("--setenv=ENDOSPORE_TREE=" + os.environ["ENDOSPORE_TREE"])
    return argv + ["bash", os.path.join(repo(), BUILD_SCRIPT), dev, bn]


def unit_state(unit):
    """The unit's ActiveState, or None when systemctl gave no answer (which never reads as ended)."""
    rc, text = run_bounded(["systemctl", "--user", "show", "-p", "ActiveState", "--value", unit], child_env(),
                           GIT_TIMEOUT)
    return text.strip() if rc == 0 else None


def parse_build(path, bn, dev):
    """Read a build's whole output. -> (checks, done, failed). checks holds a key for each self-assert line found:
    True only when every copy of it holds the Desk's own expectation (<BN>, os-<dev>, <BN>), never the "want" the
    script printed. done: this device's BUILD DONE line. failed: any `FAILED:` line."""
    want = {"bn": bn, "osref": "os-" + dev, "imgbn": bn}
    done_re = re.compile(r"== \[[^\]]*\] %s BUILD DONE \(no --release\)\.\s*" % re.escape(dev))
    checks, done, failed = {}, False, False
    try:
        with open(path, "rb") as f:
            for raw in f:
                ln = raw.decode("utf-8", "replace").rstrip("\r\n")
                if "FAILED:" in ln:
                    failed = True
                if done_re.fullmatch(ln):
                    done = True
                for key, rx in BUILD_LINES:
                    m = rx.fullmatch(ln)
                    if m:
                        ok = m.group(1) == want[key]
                        checks[key] = ok and checks.get(key, True)
    except OSError:
        pass
    return checks, done, failed


def build_end(rec, devs, dev, state, reason, checks=None):
    e = devs[dev]
    e.update({"state": state, "ended_utc": utc_now(), "reason": reason})
    if checks is not None:
        e["checks"] = checks
    save_build(rec["bn"], devs)
    log_action(e.get("login") or "-", "build", rec["bn"], dev, state if state == "built" else "failed: " + reason)


def build_finish(rec, devs, dev):
    """A "building" device: nothing while its unit runs; once it has ended, built or failed from its output."""
    if unit_state(build_unit(rec["bn"], dev)) not in BUILD_ENDED:
        return
    checks, done, failed = parse_build(build_out_path(rec["bn"], dev), rec["bn"], dev)
    ok = all(checks.get(k) is True for k in BUILD_KEYS) and done and not failed
    w = BUILD_WORDS
    reason = "" if ok else w["failed line"] if failed else w["bad lines"] if not all(
        checks.get(k) is True for k in BUILD_KEYS) else w["no done"]
    build_end(rec, devs, dev, "built" if ok else "failed", reason, checks)


def build_start(rec, devs, dev):
    """Start one queued device: the checkout at the release's commit first (§9.4 check 1), then its unit."""
    bn, e = rec["bn"], devs[dev]
    login = e.get("login") or "-"
    co = put_checkout(login, rec)
    if co.get("result") != "ok" or co.get("head") != rec["commit"]:
        return build_end(rec, devs, dev, "failed", co.get("reason") or BUILD_WORDS["checkout"])
    unit = build_unit(bn, dev)
    run_bounded(["systemctl", "--user", "reset-failed", unit], child_env(), GIT_TIMEOUT)   # a failed unit stays loaded
    try:
        os.unlink(build_out_path(bn, dev))   # an earlier run's output must never read as this run's
    except FileNotFoundError:
        pass
    e.update({"state": "building", "unit": unit, "started_utc": utc_now(), "ended_utc": None, "checks": {},
              "reason": ""})
    save_build(bn, devs)
    rc, _ = run_bounded(build_argv(rec, dev), child_env(), GIT_TIMEOUT)
    if rc == -9:   # no answer in time: the unit may run; the next tick reads its state
        return log_action(login, "build", bn, dev, "started (systemd-run timed out)")
    if rc != 0:
        return build_end(rec, devs, dev, "failed", BUILD_WORDS["not started"])
    log_action(login, "build", bn, dev, "started")


def build_step():
    """One step of the queue across every open release: finish the building device, or start the oldest queued one."""
    recs, queued, building = {}, [], []
    for rec in list_releases():
        bn, order = rec["bn"], release_devices(rec)
        recs[bn] = rec
        devs = load_build(bn)
        for dev in order:
            st = (devs.get(dev) or {}).get("state")
            if st == "building":
                building.append((bn, dev))
            elif st == "queued":
                queued.append((str(devs[dev].get("queued_utc") or ""), bn, order.index(dev), dev))
    for bn, dev in building:
        build_finish(recs[bn], load_build(bn), dev)
    if building:
        return   # one device at a time across the Desk (§9.4 check 3)
    if queued:
        _, bn, _, dev = min(queued)
        build_start(recs[bn], load_build(bn), dev)


def build_tick():
    """Run build_step under CHILD_LOCK, taken WITHOUT waiting: busy, it does nothing. The build is not a child of the
    Desk (§9.3): the lock is held only for the step."""
    if not CHILD_LOCK.acquire(blocking=False):
        return
    try:
        build_step()
    except Exception as ex:  # noqa: BLE001 -- a page or the watch loop must not die of a tick
        sys.stderr.write("release_desk.py: build tick: %s\n" % ex)
    finally:
        CHILD_LOCK.release()


def queue_build(login, rec, device):
    """POST /api/release/<BN>/build (device None: every device not built) or .../build/<dev> (one FAILED device).
    -> (status, reply). Every refusal queues nothing."""
    bn, order, w = rec["bn"], release_devices(rec), BUILD_WORDS
    what = device or ",".join(order)
    if device is not None and device not in order:
        return 404, {"error": w["unknown device"]}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "build", bn, what, "busy")
        return 409, {"error": "busy"}
    try:
        devs = load_build(bn)
        signed = ((load_sign(bn) or {}).get("devices") or {})
        if ACTIVE_BN is not None or any(signed.get(d) == "signed" for d in order):
            refusal = w["signed"]
        elif any((devs.get(d) or {}).get("state") in ("queued", "building") for d in order):
            refusal = w["pending"]
        elif device is not None and (devs.get(device) or {}).get("state") != "failed":
            refusal = w["not failed"]
        else:
            targets = [device] if device is not None else [
                d for d in order if (devs.get(d) or {}).get("state") != "built"]
            refusal = None if targets else w["all built"]
        if refusal:
            log_action(login, "build", bn, what, "refused: " + refusal)
            return 409, {"error": refusal}
        now = utc_now()
        for d in targets:
            devs[d] = {"state": "queued", "unit": build_unit(bn, d), "login": login, "queued_utc": now,
                       "started_utc": None, "ended_utc": None, "checks": {}, "reason": ""}
        save_build(bn, devs)
        log_action(login, "build", bn, ",".join(targets), "queued")
        return 202, {"result": "queued", "devices": targets}
    finally:
        CHILD_LOCK.release()


def read_tail(path, cap=1 << 20):
    """The last cap bytes of path: a build's self-check lines are at its end."""
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - cap))
            return f.read().decode("utf-8", "replace")
    except OSError:
        return ""


def build_section(rec):
    e, w, bn = html.escape, BUILD_WORDS, rec["bn"]
    devs = load_build(bn)
    b = ["<h2>%s</h2><p><button onclick=\"run('/api/release/%s/build')\">%s</button></p>" % (
        e(w["heading"]), bn, e(w["button"]))]
    if not devs:
        b.append("<p>%s</p>" % e(w["never"]))
        return "".join(b)
    if build_pending_in(bn):
        b.append("<p>%s</p>" % e(w["running"]))
    b.append("<table><tr>%s</tr>" % "".join("<th>%s</th>" % e(h) for h in w["head"]))
    want = {"bn": bn, "osref": "os-%s", "imgbn": bn}
    for dev in release_devices(rec):
        d = devs.get(dev)
        if d is None:
            continue
        st = str(d.get("state", ""))
        cls = {"built": "ok", "failed": "fail"}.get(st, "")
        checks = d.get("checks") if isinstance(d.get("checks"), dict) else {}
        lines = []
        for k in BUILD_KEYS:
            good = checks.get(k) is True
            text = w[k] % (want[k] % dev if k == "osref" else want[k])
            if k not in checks:
                text += " " + w["missing"]
            lines.append("<div class=%s>%s %s</div>" % ("ok" if good else "fail", "&#10003;" if good else "&#10007;",
                                                         e(text)))
        extra = ""
        if d.get("reason"):
            extra += "<div class=fail>%s</div>" % e(str(d["reason"]))
        if os.path.exists(os.path.join(state_dir(), "results", bn, "build-%s.out" % dev)):
            extra += "<div><a href=\"/release/%s/details/build-%s\">Details</a></div>" % (bn, dev)
        if st == "failed":
            extra += "<div><button onclick=\"run('/api/release/%s/build/%s')\">%s</button></div>" % (
                bn, dev, e(w["rebuild"]))
        b.append("<tr><td>%s</td><td class=%s>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s%s</td></tr>"
                 % (e(dev), cls or "small", e(w[st] if st in ("queued", "building", "built", "failed") else st),
                    e(str(d.get("unit", ""))), e(str(d.get("started_utc") or "")), e(str(d.get("ended_utc") or "")),
                    e(took(d.get("started_utc"), d.get("ended_utc"))), "".join(lines), extra))
    b.append("</table>")
    return "".join(b)


# ---- signing (§4.3 item 3) -------------------------------------------------------------------------------------------

def sign_path(bn):
    return sub("results", bn, "sign.json")


def sign_out_path(bn):
    return sub("results", bn, "sign.out")


def load_sign(bn):
    """results/<BN>/sign.json, or None. A "running" record while this process runs no session for the release was left
    by a Desk that died mid-session: it reads as "ended without a result", its unfinished devices as failed."""
    rec = read_json(os.path.join(state_dir(), "results", bn, "sign.json"))
    if not isinstance(rec, dict) or not isinstance(rec.get("devices"), dict):
        return None
    if rec.get("result") == "running" and ACTIVE_BN != bn:
        rec["result"] = "ended without a result"
        for d in rec.get("session") or []:
            if rec["devices"].get(d) in ("waiting", "signing"):
                rec["devices"][d] = "failed"
    return rec


def valid_passphrase(v):
    """A non-empty string of at most PASS_MAX UTF-8 bytes with no C0 control and no DEL. An empty passphrase must
    never reach the script (an empty-but-defined password makes decrypt-keys prompt per key on /dev/tty)."""
    try:
        return (isinstance(v, str) and len(v) > 0 and len(v.encode("utf-8")) <= PASS_MAX
                and not PASS_BAD_RE.search(v))
    except UnicodeEncodeError:
        return False


def child_env():
    """The Desk's environment minus `password` and `PW`: the passphrase reaches the script only through the pty. Minus
    an inherited PUBLISH_TOKEN and PUBLISH_REPLACE_HISTORY too: step 10's token reaches its two --push children only.
    Minus the Gitea bot's token (GITEA_TOKEN_NAME): only gitea_call() reads it, and no child ever inherits it."""
    return {k: v for k, v in os.environ.items() if k not in ("password", "PW", GITEA_TOKEN_NAME) + PUB_TOKEN_NAMES}


def sign_argv(rec, devs):
    """`setsid --ctty` makes the pty the child's controlling terminal (sign-release.sh's `set -m` needs one, as tmux
    gives it today) and execs in place: bash stays a direct child of the Desk, never a double fork."""
    argv = ["setsid", "--ctty", "bash", os.path.join(repo(), "editions/endospore/build/sign-release.sh"), rec["bn"],
            rec["commit"]]
    return argv + [d["device"] + (":" + d["out"] if d.get("out") else "") for d in rec["devices"]
                   if d["device"] in devs]


SIGN_LINES = (
    (re.compile(r"== ([a-z0-9]+)%s( .*)?" % re.escape(SIGN_FINALIZE)), "signing"),
    (re.compile(r"== ([a-z0-9]+) %s( .*)?" % re.escape(SIGN_DONE)), "signed"),
    (re.compile(r"sign-release: ([a-z0-9]+) %s( .*)?" % SIGN_FAILED), "failed"),
    (re.compile(r"  ([a-z0-9]+) %s" % SIGN_SIGNED), "signed"),
    (re.compile(r"  ([a-z0-9]+) %s" % SIGN_FAILED), "failed"),
)


def parse_sign_line(line, devs, st, now=None):
    """One line of the script's output. -> True when a device of this session changed state. A device's first
    "signing" stamps its start and its "signed" or "failed" stamps its end, in st["times"] (shown on the page)."""
    if SIGN_WRONG in line:
        st["wrong"] = True
    for rx, state in SIGN_LINES:
        m = rx.fullmatch(line)
        if m and m.group(1) in devs and st["devices"].get(m.group(1)) != state:
            st["devices"][m.group(1)] = state
            t = st.setdefault("times", {}).setdefault(m.group(1), {})
            stamp = now or utc_now()
            if state == "signing":
                t.setdefault("start", stamp)
            else:
                t["end"] = stamp
            return True
    return False


def save_sign(bn, st):
    rec = {k: v for k, v in st.items() if k != "wrong"}
    write_atomic(sign_path(bn), (json.dumps(rec, indent=1) + "\n").encode("utf-8"))


def restore_devices(st, devs, prev):
    """A session that signed nothing leaves each of its devices as it found them: a refused or wrong-passphrase Retry
    keeps the device failed, so Retry this device stays on the page."""
    for d in devs:
        st["devices"][d] = prev[d]  # restore: nothing was signed


def stop_group(p, sig):
    try:
        os.killpg(p.pid, sig)
    except ProcessLookupError:
        pass


def write_out(fd, chunk):
    """One chunk of the script's output into sign.out. A failed write (a full disk) ends the session."""
    os.write(fd, chunk)


def reap(p, m):
    """Ends a child the session gives up on and waits for it to exit: TERM to its group (sign-release.sh's TERM trap
    sweeps the key dirs), SIGN_KILL_GRACE seconds draining the pty so the trap's output never blocks it, then KILL.
    The session releases CHILD_LOCK only after this returns, so no second child starts during that cleanup."""
    if p.poll() is not None:
        return
    stop_group(p, signal.SIGTERM)
    end = time.monotonic() + SIGN_KILL_GRACE
    while p.poll() is None and time.monotonic() < end:
        if m is None:
            select.select([], [], [], 0.1)
            continue
        try:
            if select.select([m], [], [], 0.1)[0] and not os.read(m, 65536):
                m = None   # EOF: nothing more to drain
        except (OSError, ValueError):
            m = None
    if p.poll() is None:
        stop_group(p, signal.SIGKILL)
        p.wait()


def run_session(login, rec, devs, prev, box, st):
    """The signing session's thread. It holds CHILD_LOCK (taken by begin_sign) and releases it LAST. `box` is a
    one-element list holding the passphrase: it is written to the pty once, after the prompt, and the list is then
    emptied. It is never stored anywhere else."""
    global ACTIVE_BN
    bn = rec["bn"]
    m = s = out = p = None
    written = timed_out = False
    st["wrong"] = False
    result, logged = None, None
    try:
        m, s = os.openpty()
        attrs = termios.tcgetattr(s)
        attrs[3] &= ~(termios.ECHO | termios.ECHONL)
        termios.tcsetattr(s, termios.TCSANOW, attrs)
        out = os.open(sign_out_path(bn), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        os.fchmod(out, 0o600)
        try:
            p = subprocess.Popen(sign_argv(rec, devs), stdin=s, stdout=s, stderr=s, env=child_env(), close_fds=True)
        except OSError:
            p = None
        os.close(s)
        s = None
        if p is None:
            box.clear()
            result, logged = "ended without a result", "could not start"
            restore_devices(st, devs, prev)
            return
        deadline = time.monotonic() + SIGN_TIMEOUT_PER_DEVICE * len(devs)
        kill_at = None
        tail, part = b"", b""
        while True:
            now = time.monotonic()
            if not timed_out and now >= deadline:
                timed_out = True
                os.killpg(p.pid, signal.SIGTERM)
                kill_at = now + SIGN_KILL_GRACE
            if kill_at is not None and now >= kill_at:
                stop_group(p, signal.SIGKILL)
                kill_at = None
            until = kill_at if kill_at is not None else (deadline if not timed_out else now + 1)
            r, _, _ = select.select([m], [], [], max(0.0, min(1.0, until - now)))
            if not r:
                if p.poll() is not None:
                    break   # an orphan holding the slave must not hold the session
                continue
            try:
                chunk = os.read(m, 65536)
            except OSError:
                chunk = b""
            if not chunk:
                break
            write_out(out, chunk)
            if box:
                tail = (tail + chunk)[-4096:]
                if SIGN_PROMPT.encode("utf-8") in tail:
                    os.write(m, box[0].encode("utf-8") + b"\n")
                    box.clear()
                    written = True
            lines = (part + chunk).split(b"\n")
            part = lines.pop()
            changed = False
            for ln in lines:
                changed = parse_sign_line(ln.decode("utf-8", "replace").rstrip("\r"), devs, st) or changed
            if changed:
                save_sign(bn, st)
        if part:
            parse_sign_line(part.decode("utf-8", "replace").rstrip("\r"), devs, st)
        try:
            st["rc"] = p.wait(timeout=SIGN_KILL_GRACE)
        except subprocess.TimeoutExpired:
            stop_group(p, signal.SIGKILL)
            st["rc"] = p.wait()
        if not written:
            result = "timed out" if timed_out else "refused before the prompt"
            restore_devices(st, devs, prev)
        elif st["wrong"]:
            result = "wrong passphrase"
            restore_devices(st, devs, prev)
        else:
            for d in devs:
                if st["devices"].get(d) in ("waiting", "signing"):
                    st["devices"][d] = "failed"
            if timed_out:
                result = "timed out"
            elif st["rc"] == 0 and all(v == "signed" for v in st["devices"].values()):
                result = "signed"
            else:
                result = "some failed"
    except Exception:
        result, logged = "ended without a result", "error"
        for d in devs:
            if st["devices"].get(d) in ("waiting", "signing"):
                st["devices"][d] = "failed"
    finally:
        box.clear()
        if p is not None:
            reap(p, m)
        for fd in (m, s, out):
            if fd is not None:
                try:
                    os.close(fd)
                except OSError:
                    pass
        try:
            st["result"] = result or "ended without a result"
            st["ended_utc"] = utc_now()
            save_sign(bn, st)
            log_action(login, "sign", bn, ",".join(devs), logged or st["result"])
        finally:
            ACTIVE_BN = None
            CHILD_LOCK.release()


def begin_sign(login, rec, passphrase, device):
    """POST /api/release/<BN>/sign after the handler's checks. -> (status, reply). Starts the session thread, which
    then owns CHILD_LOCK; every refusal here releases it and starts nothing."""
    global ACTIVE_BN
    bn = rec["bn"]
    devs = [device] if device is not None else release_devices(rec)
    what = ",".join(devs)
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "sign", bn, what, "busy")
        return 409, {"error": "busy"}
    started = False
    try:
        if build_pending():   # a build would move the images under the session (§9.4 check 3)
            refusal = BUILD_WORDS["pending"]
        elif (read_json(os.path.join(state_dir(), "results", bn, "preflight.json")) or {}).get("ready") is not True:
            refusal = "run the preflight first"
        else:
            cur = (load_sign(bn) or {}).get("devices") or {}
            if device is not None and cur.get(device) != "failed":
                refusal = "this device has not failed"
            elif device is None and any(cur.get(d) == "signed" for d in release_devices(rec)):
                refusal = "use Retry this device"
            else:
                refusal = None
        if refusal:
            log_action(login, "sign", bn, what, "refused: " + refusal)
            return 409, {"error": refusal}
        prev = {d: cur.get(d, "waiting") for d in devs}
        devices = dict(cur) if device is not None else {}
        for d in release_devices(rec):
            devices.setdefault(d, "waiting")
        for d in devs:
            devices[d] = "waiting"
        times = dict((load_sign(bn) or {}).get("times") or {}) if device is not None else {}
        for d in devs:
            times.pop(d, None)   # a retried device's times are its new run's
        st = {"result": "running", "devices": devices, "session": devs, "prev": prev, "rc": None, "login": login,
              "started_utc": utc_now(), "ended_utc": None, "times": times}
        ACTIVE_BN = bn
        save_sign(bn, st)
        log_action(login, "sign", bn, what, "started")
        threading.Thread(target=run_session, args=(login, rec, devs, prev, [passphrase], st), daemon=True).start()
        started = True
        return 202, {"result": "started"}
    finally:
        if not started:
            ACTIVE_BN = None
            CHILD_LOCK.release()


def release_state(rec):
    """The release's one state word, for the index, its page and the signing gates.

    A release reads "done" only once step 11's marker bump PR exists (docs/release-desk.md §9.2, §9.5 slice 14,
    NWP-20261226-11): this release's own results/<BN>/bump.json is a dict whose result is opened, reused or already
    bumped (origin/main's marker is already past this version, so step 11's work is done). Every .sig placed without
    that record reads "manifests signed"; a refused bump, or a missing, unreadable or non-dict record, reads the same.
    The PR's existence is enough for step 10 too: bump_body writes "It worked" for each push half that succeeded and
    "Not run yet" for each that did not, so the PR names step 10's state either way. Step 10 alone changes nothing."""
    bn, devs = rec["bn"], release_devices(rec)
    pf = read_json(os.path.join(state_dir(), "results", bn, "preflight.json")) or {}
    vf = read_json(os.path.join(state_dir(), "results", bn, "verify.json")) or {}
    verified = bool(devs) and all((vf.get("devices") or {}).get(d) == "pass" for d in devs)
    if verified:
        sigs = [os.path.isfile(sig_path(bn, d)) for d in devs]
        mans = [os.path.isfile(manifest_path(bn, d)) for d in devs]
        if all(sigs):
            bumped = read_json(os.path.join(state_dir(), "results", bn, "bump.json"))
            if isinstance(bumped, dict) and bumped.get("result") in ("opened", "reused", "already bumped"):
                return "done"
            return "manifests signed"
        if any(m and not s for m, s in zip(mans, sigs)):
            return "waiting for manifest signatures"
        return "verified"
    if ACTIVE_BN == bn:
        return "signing"
    if devs and all(((load_sign(bn) or {}).get("devices") or {}).get(d) == "signed" for d in devs):
        return "signed"
    if pf.get("ready") is True:
        return "ready to sign"
    return "waiting for preflight"


# ---- manifests out, signatures in (§5.4) -----------------------------------------------------------------------------

def read_manifest(bn, dev):
    try:
        with open(manifest_path(bn, dev), "rb") as f:
            data = f.read(MANIFEST_MAX + 1)
    except OSError:
        return None
    return data if 0 < len(data) <= MANIFEST_MAX else None


def record_handout(login, bn, dev, data, how):
    """The ONLY writer of handouts/<BN>/<dev>: the sha256 of the exact bytes that left the Desk for signing."""
    write_atomic(sub("handouts", bn, dev), hashlib.sha256(data).hexdigest().encode("ascii"))
    log_action(login, "handout", bn, dev, how)


def handout(login):
    """GET /api/manifests: every open release's device manifest that is on disk and has no .sig yet."""
    out = []
    for rec in list_releases():
        bn = rec["bn"]
        for dev in release_devices(rec):
            if os.path.exists(sig_path(bn, dev)):
                continue
            data = read_manifest(bn, dev)
            if data is None:
                continue
            record_handout(login, bn, dev, data, "listed")
            out.append({"bn": bn, "device": dev, "name": "%s-manifest-%s.json" % (dev, bn),
                        "manifest": base64.b64encode(data).decode("ascii"),
                        "sha256": hashlib.sha256(data).hexdigest()})
    return out


def manifest_download(login, bn, dev):
    """GET /release/<BN>/manifest/<dev>, the Signer's drag-and-drop mode. Reads the file ONCE, records the hash of
    those bytes and returns them. None when the release or device is unknown, the manifest is absent, or it is
    already signed."""
    rec = load_release(bn)
    if rec is None or not DEV_RE.fullmatch(dev) or dev not in release_devices(rec):
        return None
    if os.path.exists(sig_path(bn, dev)):
        return None
    data = read_manifest(bn, dev)
    if data is None:
        return None
    record_handout(login, bn, dev, data, "downloaded")
    return data


def file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(1 << 20)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def check_handout(bn, dev, data):
    want = read_text(os.path.join(state_dir(), "handouts", bn, dev)).strip()
    if not want:
        raise Refused("manifest was never handed out")
    if data is None or hashlib.sha256(data).hexdigest() != want:
        raise Refused("manifest changed after it was handed out")


def manifest_fields(data):
    try:
        m = json.loads(data.decode("utf-8"))
        version = m["ota"]["version"]
        size = m["images"][0]["size"]
        sha = m["images"][0]["sha256"]
    except (ValueError, KeyError, IndexError, TypeError, AttributeError):
        raise Refused("manifest fields unreadable")
    if not (isinstance(version, str) and VERSION_RE.fullmatch(version) and type(size) is int and size >= 0
            and isinstance(sha, str) and SHA_RE.fullmatch(sha)):
        raise Refused("manifest fields unreadable")
    return version, size, sha


def check_webfactory(bn, dev, size, sha):
    p = webfactory_path(bn, dev)
    try:
        ok = os.stat(p).st_size == size and file_sha256(p) == sha
    except OSError:
        ok = False
    if not ok:
        raise Refused("webfactory zip does not match the manifest")


def agent_fresh():
    """Is the host agent built from this checkout's core/agent? -> "fresh" | "stale" | "unknown" (NWP-20261220-27).
    check-agent-fresh.sh decides: exit 0 fresh, exit 1 stale. Any other exit, a timeout or a script that does not
    start is "unknown", and "unknown" is never "fresh". Its output is discarded: it names paths, and the Desk's log
    carries only the fixed word its callers write."""
    argv = ["bash", os.path.join(repo(), "editions/endospore/build/check-agent-fresh.sh"), agent_path()]
    try:
        rc = subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            env=child_env(), timeout=10).returncode
    except (OSError, subprocess.SubprocessError):
        return "unknown"
    if rc == 0:
        return "fresh"
    if rc == 1:
        return "stale"
    return "unknown"


def check_agent(bn, dev, data, sig, version, sdir):
    """The phone's own check: `<agent> ota-release-check <manifest> <sig> <dev> <version> <ota-mandatory file>`, run
    on a private copy of exactly the bytes checked above. -> the agent's first output line."""
    agent = agent_path()
    if not (os.path.isfile(agent) and os.access(agent, os.X_OK)):
        raise Refused("agent missing")
    fresh = agent_fresh()
    if fresh != "fresh":
        raise Refused("agent stale" if fresh == "stale" else "agent freshness unknown")
    man, sg = os.path.join(sdir, "manifest.json"), os.path.join(sdir, "manifest.json.sig")
    with open(man, "wb") as f:
        f.write(data)
    with open(sg, "w") as f:
        f.write(sig)
    mand = os.path.join(repo(), "editions/endospore/ota-mandatory", version)
    p = subprocess.Popen([agent, "ota-release-check", man, sg, dev, version, mand], stdin=subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=child_env())
    try:
        out, _ = p.communicate(timeout=AGENT_TIMEOUT)
    except subprocess.TimeoutExpired:
        p.kill()
        out, _ = p.communicate()
    rc = p.returncode
    first = (out.decode("utf-8", "replace").splitlines() or [""])[0][:300]
    write_atomic(sub("sigs", bn, dev + ".out"), out[:65536])
    if rc != 0:
        raise Refused("signature does not pass the phone's check", first)
    return first


def place_signature(login, bn, dev, sig):
    """§5.4. -> (http status, reply). Every refusal is named in the reply and the log; nothing is written for it."""
    rec = load_release(bn)
    if rec is None or dev not in release_devices(rec):
        return 404, {"result": "refused", "reason": "unknown release or device"}
    # Lock order is always SIG_LOCK then CHILD_LOCK; nothing else takes SIG_LOCK. Only signatures queue, and only
    # behind signatures: anything else holding CHILD_LOCK still answers this one 409 at once.
    if not SIG_LOCK.acquire(timeout=SIG_QUEUE_WAIT):
        log_action(login, "signature", bn, dev, "busy")
        return 409, {"error": "busy"}
    try:
        return place_signature_locked(login, bn, dev, sig)
    finally:
        SIG_LOCK.release()


def place_signature_locked(login, bn, dev, sig):
    """place_signature under SIG_LOCK: CHILD_LOCK, then the three checks of §5.4 and the write."""
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "signature", bn, dev, "busy")
        return 409, {"error": "busy"}
    sdir = None
    try:
        sdir = tempfile.mkdtemp(dir=os.path.dirname(sub("tmp", "x")))
        data = read_manifest(bn, dev)
        check_handout(bn, dev, data)
        version, size, sha = manifest_fields(data)
        check_webfactory(bn, dev, size, sha)
        check_agent(bn, dev, data, sig, version, sdir)
        sp = sig_path(bn, dev)
        if os.path.exists(sp):
            if read_text(sp).strip() == sig.strip():
                return done(login, bn, dev, 200, "already placed")
            raise Refused("a different signature is already placed")
        # The fixed reference is the bytes the agent checked, never the handout record: a GET during the check
        # can record a new hash for a changed manifest, and A's signature must not land beside B.
        if read_manifest(bn, dev) != data:
            raise Refused("manifest changed after it was handed out")
        fd, tmp = tempfile.mkstemp(dir=rel_dir(bn, dev), prefix=".%s.sig." % os.path.basename(manifest_path(bn, dev)))
        try:
            with os.fdopen(fd, "w") as f:
                f.write(sig)
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp, 0o644)
            os.replace(tmp, sp)
        except BaseException:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
        return done(login, bn, dev, 200, "placed")
    except Refused as r:
        reply = {"result": "refused", "reason": r.reason}
        if r.detail:
            reply["detail"] = r.detail
        log_action(login, "signature", bn, dev, "refused: " + r.reason)
        write_atomic(sub("sigs", bn, dev + ".json"),
                     json.dumps({"utc": utc_now(), "login": login, "result": "refused: " + r.reason}).encode())
        return 422, reply
    finally:
        if sdir:
            for n in os.listdir(sdir):
                os.unlink(os.path.join(sdir, n))
            os.rmdir(sdir)
        CHILD_LOCK.release()


def done(login, bn, dev, status, result):
    log_action(login, "signature", bn, dev, result)
    write_atomic(sub("sigs", bn, dev + ".json"),
                 json.dumps({"utc": utc_now(), "login": login, "result": result}).encode())
    return status, {"result": result}


# ---- public checks (runbook §7; docs/release-desk.md §9.4 check 6, §9.5 slice 11; NWP-20261217-29) ----------------
#
# The four fetches of runbook §7, made by the Desk from the build host against the public installer edge, per device
# with a placed .sig. The edge's manifest and .sig are compared byte for byte with the files on disk and with the hash
# of the bytes the Desk handed out, so the chain from §5.4 to the edge is closed by one program. Nothing here sends a
# cache-busting query: the check is what the edge serves. A remote body never reaches a reply, a file or the log.

INSTALLER_BASE_RE = re.compile(r"https://[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*")
IMAGE_PATH_RE = re.compile(r"[A-Za-z0-9._/-]+")
FETCH_TIMEOUT = 30
SIG_MAX = 4096
REDIRECT_URL_MAX = 512
PUBLIC_IDS = ("a", "b", "c", "d")


def installer_base():
    """NOWHERE_DESK_INSTALLER_BASE, exactly https://<lowercase host>: no path, query, fragment, port or userinfo,
    no space and no trailing slash. -> the base, or None (unset or anything else)."""
    v = os.environ.get("NOWHERE_DESK_INSTALLER_BASE")
    if v is None or not INSTALLER_BASE_RE.fullmatch(v):
        return None
    return v


def image_path_ok(dev, path):
    prefix = "/install/endospore/%s/" % dev
    return (isinstance(path, str) and len(path) > len(prefix) and path.startswith(prefix)
            and IMAGE_PATH_RE.fullmatch(path) is not None and ".." not in path and "//" not in path
            and "?" not in path and "#" not in path and ":" not in path)


# NWP-20261219-04: a manifest made since then names its image on the public R2 bucket nowhere-dl, absolute:
# https://dl.nowhere.mobile/endospore/<device>/<OTA version>/<device>-webfactory-<BN>.zip (docs/product-decisions.md,
# 2026-11-13). The host is dl.nowhere.mobile or NOWHERE_DL_BASE's (https://<host> only, as make-web-package.sh takes
# it); no port, userinfo, query or fragment, and the device's own prefix and file name.
DL_HOST_DEFAULT = "dl.nowhere.mobile"
DL_URL_RE = re.compile(r"https://([a-z0-9.-]+)/endospore/([a-z0-9]+)/[0-9]+\.[0-9]+\.[0-9]+/([a-z0-9]+)-webfactory-[0-9]{10}\.zip")


def dl_host():
    v = os.environ.get("NOWHERE_DL_BASE", "https://" + DL_HOST_DEFAULT)
    return v[len("https://"):] if INSTALLER_BASE_RE.fullmatch(v) else DL_HOST_DEFAULT


def dl_url_ok(dev, url):
    m = DL_URL_RE.fullmatch(url) if isinstance(url, str) else None
    return (m is not None and m.group(1) in (DL_HOST_DEFAULT, dl_host())
            and m.group(2) == dev and m.group(3) == dev)


def public_urls(base, dev, manifest):
    """Pure. -> (manifest URL, .sig URL, image URL or None). `manifest` is the SIGNED manifest on disk, parsed. Its
    images[0].url is either an absolute dl URL (dl_url_ok), HEADed as it is, or a storefront path under
    /install/endospore/<dev>/ with no "..", "//", "?", "#" or scheme in it, HEADed as base + path; else None. The
    manifest and its .sig are always on the storefront base."""
    man = "%s/install/endospore/%s/manifest.json" % (base, dev)
    try:
        path = manifest["images"][0]["url"]
    except (KeyError, IndexError, TypeError):
        path = None
    img = None
    if image_path_ok(dev, path):
        img = base + path
    elif dl_url_ok(dev, path):
        img = path
    return man, man + ".sig", img


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuse every redirect: urllib then raises the 3xx as an HTTPError and never requests the Location."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def fetch(method, url, cap):
    """The one network call of the public checks; tests replace it. -> (status, headers with lowercase names, body of
    at most `cap` bytes). A 3xx is returned as itself, never followed. Raises OSError (URLError, a timeout) or
    http.client.HTTPException when there is no answer."""
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    req = urllib.request.Request(url, method=method, headers={"User-Agent": "nowhere-release-desk"})
    try:
        r = opener.open(req, timeout=FETCH_TIMEOUT)
    except urllib.error.HTTPError as e:
        r = e
    try:
        status = r.code
        headers = dict((k.lower(), v) for k, v in (r.headers.items() if r.headers is not None else ()))
        body = b""
        if method != "HEAD" and cap > 0 and r.fp is not None:
            body = r.read(cap) or b""
        return status, headers, body[:cap]
    finally:
        r.close()


def public_get(method, url, cap):
    """fetch() judged for HTTP 200. -> (body or None, headers, failure (reason, url) or None). A GET reads one byte
    past `cap`, so a body longer than its cap fails here: a capped prefix is never compared as if it were the body."""
    try:
        status, headers, body = fetch(method, url, cap + 1 if cap > 0 else 0)
    except Exception:  # noqa: BLE001 -- any failure to get an answer is one fixed reason; no exception text is kept
        return None, {}, ("no answer", url)
    if 300 <= status < 400:
        loc = str(headers.get("location", ""))[:REDIRECT_URL_MAX]
        return None, headers, ("redirect refused", "%s -> %s" % (url, urljoin(url, loc)))
    if status != 200:
        return None, headers, ("not HTTP 200", url)
    if len(body) > cap:
        return None, headers, ("edge body is over its cap", url)
    return body, headers, None


def check(cid, failure=None):
    if failure is None:
        return {"id": cid, "ok": True, "reason": "ok", "url": ""}
    return {"id": cid, "ok": False, "reason": failure[0], "url": failure[1]}


def read_bytes(path, cap):
    try:
        with open(path, "rb") as f:
            return f.read(cap + 1)
    except OSError:
        return None


def run_public_checks(bn, dev, base):
    """The four checks for one device, each judged on its own. -> [check a, b, c, d]. The caller holds CHILD_LOCK."""
    disk_man = read_manifest(bn, dev)
    disk_sig = read_bytes(sig_path(bn, dev), SIG_MAX)
    want = read_text(os.path.join(state_dir(), "handouts", bn, dev)).strip()
    try:
        signed = json.loads(disk_man.decode("utf-8"))
    except (AttributeError, ValueError):
        signed = None
    man_url, sig_url, img_url = public_urls(base, dev, signed)

    # a. GET manifest.json: 200, and its "build" is this release.
    em_body, em_headers, fail = public_get("GET", man_url, MANIFEST_MAX)
    if fail is None:
        try:
            em = json.loads(em_body.decode("utf-8"))
        except ValueError:
            em = None
        if not isinstance(em, dict) or em.get("build") != bn:
            fail = ("build is not this release", man_url)
    a = check("a", fail)

    # b. GET manifest.json.sig: 200.
    es_body, es_headers, fail = public_get("GET", sig_url, SIG_MAX)
    b = check("b", fail)

    # c. HEAD the SIGNED manifest's image URL: 200, Content-Length == the SIGNED images[0].size. The edge manifest
    # is never read here.
    try:
        size = signed["images"][0]["size"]
        if type(size) is not int or size < 0:
            size = None
    except (KeyError, IndexError, TypeError):
        size = None
    if size is None:
        c = check("c", ("signed manifest unreadable", ""))
    elif img_url is None:
        raw = signed["images"][0].get("url")
        c = check("c", ("image URL not on the installer path", (raw if raw.startswith("https://") else base + raw)
                        [:REDIRECT_URL_MAX] if isinstance(raw, str) else ""))
    else:
        _, ih, fail = public_get("HEAD", img_url, 0)
        if fail is None:
            try:
                clen = int(ih.get("content-length", ""))
            except ValueError:
                clen = None
            if clen != size:
                fail = ("Content-Length is not the signed size", img_url)
        c = check("c", fail)

    # d. The edge's bytes are the Desk's bytes: the manifest equals the one on disk and its sha256 is the handout
    # record; the .sig equals the placed file. Byte for byte, nothing stripped.
    fail = None
    if em_body is None:
        fail = ("edge manifest not fetched", man_url)
    elif disk_man is None:
        fail = ("manifest on disk unreadable", man_url)
    elif em_headers.get("content-length") not in (None, str(len(em_body))):
        fail = ("edge manifest is not the manifest on disk", man_url)
    elif em_body != disk_man:
        fail = ("edge manifest is not the manifest on disk", man_url)
    elif not want:
        fail = ("manifest was never handed out", man_url)
    elif hashlib.sha256(em_body).hexdigest() != want:
        fail = ("edge manifest is not the manifest handed out", man_url)
    elif es_body is None:
        fail = ("edge signature not fetched", sig_url)
    elif disk_sig is None or len(disk_sig) > SIG_MAX:
        fail = ("placed signature unreadable", sig_url)
    elif es_body != disk_sig:
        fail = ("edge signature is not the placed signature", sig_url)
    d = check("d", fail)
    return [a, b, c, d]


def sig_placed(bn, dev):
    return os.path.isfile(sig_path(bn, dev))


def public_check(login, bn, dev):
    """POST /api/release/<BN>/public/<dev>. -> (http status, reply). The reply and the result file hold only the four
    check lines; the log holds pass or fail and the failed ids."""
    rec = load_release(bn)
    if rec is None or dev not in release_devices(rec):
        return 404, {"error": "unknown release or device"}
    base = installer_base()
    if base is None:
        log_action(login, "public", bn, dev, "refused: no installer base")
        return 409, {"error": "no installer base"}
    if not sig_placed(bn, dev):
        log_action(login, "public", bn, dev, "refused: no signature placed")
        return 409, {"error": "no signature placed"}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "public", bn, dev, "busy")
        return 409, {"error": "busy"}
    try:
        if not sig_placed(bn, dev):
            log_action(login, "public", bn, dev, "refused: no signature placed")
            return 409, {"error": "no signature placed"}
        checks = run_public_checks(bn, dev, base)
        res = {"utc": utc_now(), "login": login, "checks": checks}
        write_atomic(sub("results", bn, "public-%s.json" % dev), (json.dumps(res, indent=1) + "\n").encode("utf-8"))
        failed = [x["id"] for x in checks if not x["ok"]]
        log_action(login, "public", bn, dev, "fail " + ",".join(failed) if failed else "pass")
        if all(public_passed(bn, d) for d in release_devices(rec)):
            try:
                pub_identity(rec, keep=True)   # step 10 reads it if releases/<BN> is gone later
            except Refused:
                pass
        return 200, res
    finally:
        CHILD_LOCK.release()


# ---- source and images (§9.2 step 10, §9.5 slice 12, NWP-20261219-03) -----------------------------------------------
#
# Runbook §8b and §8c on the Desk. One child at a time under CHILD_LOCK (§4.2): a fetch, a DETACHED worktree of the
# release's commit under the state dir, then the CHECKOUT's ci/publish-source.sh and ci/publish-images.sh run in it,
# dry first, --push second. The GitHub token (§9.6 Q7 (a)) is held only in memory: it reaches the two --push children
# as PUBLISH_TOKEN in their environment and nothing else; their output is captured in memory and the token is cut out
# of it before it is written or shown. The worktree is removed after every run.

PUB_REMOTE = "https://github.com/nowhere-mobile/endospore.git"
PUB_REPO = "nowhere-mobile/endospore"
PUB_TIMEOUT = 4 * 3600          # a push uploads every zip of the release
PUB_HISTORY_PAGES = 30          # main's history, 100 commits a page; more refuses as incomplete
TOKEN_RE = re.compile(r"[A-Za-z0-9_-]{1,255}")   # the character set publish-images.sh itself accepts
MARKER_PATH = "core/vendor-common/etc/nowhere-ota-version"
PUB_TOKEN_NAMES = ("PUBLISH_TOKEN", "PUBLISH_REPLACE_HISTORY")   # never inherited by any child of the Desk
ACTIVE_PUB = None               # the release a publication session runs for; written only under CHILD_LOCK

PUB_WORDS = {
    "heading": "Source and images",
    "dry": "Run the dry runs",
    "push": "Push",
    "field": "GitHub token",
    "hidden": "The dry runs open when every check below holds.",
    "source-only": ("This release's images dir is gone from the build host. Push publishes the source only. "
                    "A source-only push is allowed: runbook §8b comes before §8c."),
    "running": "The Desk is running the dry runs or the push. This page reloads every 10 seconds.",
    "commit": "The release record does not name a full 40-character commit. Ask the maintainer to open it again.",
    "public": "A device has no public-check pass on this Desk: %s. Run the public checks first.",
    "canary": "No canary-pass file for %s in this checkout or in origin/main. The maintainer records the canary first.",
    "artifact": "The signed build of %s cannot be read, and the Desk holds no earlier reading of it.",
    "versions": "The signed builds carry different versions.",
    "artifact-commit": "A signed build was made from %s, not from the release's commit.",
    "fetch": "git fetch failed. Nothing was run.",
    "worktree": "The Desk could not make a worktree at the release's commit.",
    "head": "The worktree is not at the release's commit. Nothing was run.",
    "marker": "The commit's OTA marker is %s, not %s, the version of the signed build. Nothing was pushed.",
    "history": "The Desk could not read all of GitHub main's history. Try again later.",
    "ambiguous": "GitHub main holds %d snapshots of this version and commit. Ask the maintainer.",
    "conflict": "GitHub main holds a %s snapshot of another commit. Ask the maintainer.",
    "newer": ("GitHub main holds %s, a newer release, and no snapshot of %s. A push now puts an older source over "
              "a newer one. Nothing was run."),
    "order": ("Publish the sources in version order, the oldest first: the Desk never puts an older source over a "
              "newer one. The images of a release publish while GitHub main holds its source snapshot, at the head "
              "or behind a newer one."),
    "guard": "Another program of the signing user runs. End it and stop act_runner, then push again.",
    "no dry run": "Run the dry runs first.",
    "dry not clean": "The last dry run is not clean. Read it, fix the cause, and run it again.",
    "stale": "The last dry run was for another commit, version, images dir or script. Run it again.",
    "bad request": "Type the token. It holds only letters, digits, - and _.",
    "not private": "The Desk is not on its private socket. It cannot take a token.",
    "busy": "The Desk is busy with another task. Try again later.",
    "cleanup": "The Desk could not remove its worktree. Ask the maintainer.",
    "error": "The run ended without a result. Ask the maintainer.",
    "more": "+%d more",
}
PUB_PLACES_MAX = 20             # places drawn under one "!!" header of the source dry run; the record keeps them all


def pub_path(bn):
    return sub("results", bn, "publish.json")


def pub_out_path(bn, kind):
    return sub("results", bn, "publish-%s.out" % kind)


def identity_path(bn):
    return sub("results", bn, "identity.json")


def releases_dir(bn):
    return os.path.join(tree(), "releases", bn)


def public_passed(bn, dev):
    r = read_json(os.path.join(state_dir(), "results", bn, "public-%s.json" % dev))
    if not isinstance(r, dict) or not isinstance(r.get("checks"), list):
        return False
    got = {x.get("id"): x.get("ok") for x in r["checks"] if isinstance(x, dict)}
    return all(got.get(c) is True for c in PUBLIC_IDS)


def pub_identity(rec, keep=False):
    """-> (version, commit, from) read from every device's SIGNED target-files zip (`from` "artifacts"), or, when the
    release's dir is gone, from the reading the Desk kept while it was there (`from` "kept"). Raises Refused. A kept
    reading is never used while the artifacts exist: they are read again and must agree."""
    bn, devs = rec["bn"], release_devices(rec)
    kept = read_json(os.path.join(state_dir(), "results", bn, "identity.json"))
    arts, missing = [], []
    for d in devs:
        try:
            arts.append(read_artifact(bn, d))
        except (OSError, KeyError, ValueError, EOFError, RuntimeError, zipfile.BadZipFile):
            missing.append(d)
    if missing:
        if (os.path.isdir(releases_dir(bn)) or not isinstance(kept, dict) or kept.get("devices") != devs
                or kept.get("commit") != rec["commit"]):
            raise Refused(PUB_WORDS["artifact"] % ", ".join(missing))
        return kept["version"], kept["commit"], "kept"
    if len(set(v for v, _ in arts)) != 1 or not SBOM_VERSION_RE.fullmatch(arts[0][0]):
        raise Refused(PUB_WORDS["versions"])
    for _, c in arts:
        if c != rec["commit"]:
            raise Refused(PUB_WORDS["artifact-commit"] % c[:12])
    version = arts[0][0]
    if keep:
        write_atomic(identity_path(bn), json.dumps({"bn": bn, "devices": devs, "version": version,
                                                    "commit": rec["commit"], "utc": utc_now()}).encode("utf-8"))
    return version, rec["commit"], "artifacts"


CANARY_SEEN = set()             # versions whose canary-pass file an origin/main lookup found; read when the lock is busy


def canary_pass(version, locked=False):
    """The canary-pass file, in the checkout or in origin/main: step 10's (pub_prereq's) stand-in for "every device's
    OTA is published". Step 7 (the fleet OTA publish, fleet_local) does NOT use it: it reads the pass file in the
    checkout only, where canary-guard.sh reads it, so an origin/main hit here can never open a fleet publish the script
    then refuses. Replacing this check with every device's Desk OTA record (§9.5 rows 7 and 12) is a follow-on, named
    in docs/backlog.md. The origin/main lookup starts git, so it
    runs only under CHILD_LOCK (§4.2): the caller's (`locked`), or one the page takes without waiting. While another
    child holds the lock, a page or a POST starts nothing: it reads an earlier lookup's pass, or refuses as busy."""
    rel = "editions/endospore/canary-pass/" + version
    if os.path.isfile(os.path.join(repo(), rel)):
        return True
    if not locked:
        if not CHILD_LOCK.acquire(blocking=False):
            if version in CANARY_SEEN:
                return True
            raise Refused(PUB_WORDS["busy"])
    try:
        seen = git_out("cat-file", "-e", "refs/remotes/origin/main:" + rel) is not None
    finally:
        if not locked:
            CHILD_LOCK.release()
    if seen:
        CANARY_SEEN.add(version)
    else:
        CANARY_SEEN.discard(version)
    return seen


def pub_prereq(rec, keep=False, locked=False):
    """The one predicate for step 10, used by the page and by every POST. -> (version, commit, from). Raises Refused.
    It reads the canary-pass file, not "OTA published": the fleet publish (step 7, fleet_local) reads the same pass
    file as step 6's gate, and replacing it here with every device's Desk OTA record (§9.5 rows 7 and 12) is a
    follow-on, named in docs/backlog.md. It also reads the record's full commit, every device's public-check pass on
    this Desk, and the version of the signed build, never a typed one. `locked`: the caller holds CHILD_LOCK."""
    bn, devs = rec["bn"], release_devices(rec)
    if not SOURCE_COMMIT_RE.fullmatch(rec.get("commit") or ""):
        raise Refused(PUB_WORDS["commit"])
    failed = [d for d in devs if not public_passed(bn, d)]
    if not devs or failed:
        raise Refused(PUB_WORDS["public"] % ", ".join(failed or ["-"]))
    version, commit, how = pub_identity(rec, keep)
    if not canary_pass(version, locked):
        raise Refused(PUB_WORDS["canary"] % version)
    return version, commit, how


def gh_history():
    """GitHub main of the public repo, unauthenticated: -> [(sha, first line of the message)]. Tests replace it. Raises
    Refused when a page cannot be read or the history is longer than PUB_HISTORY_PAGES pages."""
    out = []
    for page_n in range(1, PUB_HISTORY_PAGES + 1):
        url = "https://api.github.com/repos/%s/commits?sha=main&per_page=100&page=%d" % (PUB_REPO, page_n)
        try:
            status, _, body = fetch("GET", url, 8 << 20)
            rows = json.loads(body.decode("utf-8")) if status == 200 else None
        except Exception:  # noqa: BLE001 -- no answer is one fixed refusal
            rows = None
        if not isinstance(rows, list):
            raise Refused(PUB_WORDS["history"])
        for r in rows:
            try:
                out.append((r["sha"], r["commit"]["message"].split("\n", 1)[0]))
            except (KeyError, TypeError, AttributeError):
                raise Refused(PUB_WORDS["history"])
        if len(rows) < 100:
            return out
    raise Refused(PUB_WORDS["history"])


SNAP_RE = re.compile(r"Publish endospore ([0-9]+)\.([0-9]+)\.([0-9]+) \(source: nowhere-phone@[0-9a-f]{12}\)")


def snapshot(version, commit):
    """-> the sha of GitHub main's ONE snapshot of this version and commit, or None when main has none. gh_history() is
    newest first, so its first row is main's head. The snapshot is looked for anywhere in main's history, so a rerun
    after a newer release finds it, and its images then publish on it: ci/publish-images.sh (its `snapshot` mode)
    also reads main's whole history since NWP-20261219-03, not only the head. Raises Refused:
      "ambiguous" when main holds two snapshots of this version and commit;
      "conflict" when main holds a snapshot of this version from another commit, with or without this commit's;
      "newer" when main has no snapshot of this version and its head is a newer version's: a source push now would
        put an older tree on main over a newer one. So sources publish in version order (the page says so)."""
    want = "Publish endospore %s (source: nowhere-phone@%s)" % (version, commit[:12])
    hist = gh_history()
    hits, other = [], False
    for sha, first in hist:
        if first == want:
            hits.append(sha)
        elif first.startswith("Publish endospore %s (source: " % version):
            other = True
    if len(hits) > 1:
        raise Refused(PUB_WORDS["ambiguous"] % len(hits))
    if other:
        # A snapshot of this version from another commit, beside this commit's or alone: ci/publish-images.sh counts
        # every snapshot of the version on every page and refuses two, so the Desk refuses first, before a source
        # push or an images run could target a commit the record does not name (RF-005).
        raise Refused(PUB_WORDS["conflict"] % version)
    head = SNAP_RE.fullmatch(hist[0][1]) if hist else None
    if hits:
        return hits[0]
    if head and tuple(int(x) for x in head.groups()) > tuple(int(x) for x in version.split(".")):
        raise Refused(PUB_WORDS["newer"] % ("%s.%s.%s" % head.groups(), version))
    return None


def pub_env(token=None):
    """child_env() without any inherited PUBLISH_TOKEN or PUBLISH_REPLACE_HISTORY; the token only when given."""
    env = {k: v for k, v in child_env().items() if k not in PUB_TOKEN_NAMES}
    if token is not None:
        env["PUBLISH_TOKEN"] = token
    return env


def run_pub(argv, cwd, env, secret=None, on_line=None):
    """One publication child, its own process group, stdin /dev/null, stdout and stderr captured together in memory.
    -> (rc, text). The token is cut out of the text before anything else sees it. rc -9: killed at PUB_TIMEOUT.
    on_line (NWP-20261223-17): called with each output line as the child writes it, the token already cut out, for a
    page that shows progress. The text returned is the same with or without it, and what on_line raises is dropped."""
    try:
        p = subprocess.Popen(argv, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, start_new_session=True)
    except OSError:
        return 127, "the Desk could not start %s\n" % os.path.basename(argv[1] if len(argv) > 1 else argv[0])
    pump = None
    if on_line is not None:
        pump = threading.Thread(target=pump_lines, args=(p.stdout, on_line, secret), daemon=True)
        pump.chunks = []
        pump.start()
    try:
        if pump is None:
            data, _ = p.communicate(timeout=PUB_TIMEOUT)
        else:
            p.wait(timeout=PUB_TIMEOUT)
        rc = p.returncode
    except subprocess.TimeoutExpired:
        stop_group(p, signal.SIGKILL)
        if pump is None:
            data, _ = p.communicate()
        else:
            p.wait()
        rc = -9
    if pump is not None:
        pump.join(PUMP_JOIN)        # the child is gone; a grandchild that kept the pipe open does not hold the Desk
        data = b"".join(pump.chunks)
    if secret:
        data = data.replace(secret.encode("utf-8"), b"[token]")
    return rc, data[-(1 << 20):].decode("utf-8", "replace")


PUMP_JOIN = 30                  # seconds run_pub waits for the output's end after the child itself has ended


def pump_lines(pipe, on_line, secret):
    """run_pub's reader thread: every line of the child's output, kept for run_pub and shown to on_line."""
    me = threading.current_thread()
    for raw in pipe:
        me.chunks.append(raw)
        try:
            if secret:
                raw = raw.replace(secret.encode("utf-8"), b"[token]")
            on_line(raw.decode("utf-8", "replace").rstrip("\r\n"))
        except Exception:  # noqa: BLE001 -- progress is a courtesy; it never changes the run
            pass


def git_wt(wt, *args):
    try:
        p = subprocess.run(["git", "-C", wt] + list(args), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL, env=pub_env(), timeout=GIT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None


def check_marker(wt, version):
    """Runbook §8b's marker check: the worktree commit's OTA marker is the signed build's version. Raises Refused."""
    got = (git_wt(wt, "show", "HEAD:" + MARKER_PATH) or "").strip()
    if got != version:
        raise Refused(PUB_WORDS["marker"] % (got or "missing", version))


def worktree_path(bn):
    """A new, unused path under <state>/worktrees for this run's worktree."""
    d = os.path.join(state_dir(), "worktrees")
    os.makedirs(d, mode=0o700, exist_ok=True)
    wt = tempfile.mkdtemp(dir=d, prefix=bn + ".")
    os.rmdir(wt)
    return wt


def make_worktree(wt, commit):
    """git fetch, then a DETACHED worktree of commit at wt, whose HEAD must be commit. Raises Refused; the caller
    removes wt in every case."""
    if git_out("fetch", "-q", "origin") is None:
        raise Refused(PUB_WORDS["fetch"])
    if git_out("worktree", "add", "-q", "--detach", wt, commit) is None:
        raise Refused(PUB_WORDS["worktree"])
    if (git_wt(wt, "rev-parse", "HEAD") or "").strip() != commit:
        raise Refused(PUB_WORDS["head"])


def drop_worktree(wt):
    """git worktree remove --force, then prune. -> True when the worktree is gone."""
    if wt is None:
        return True
    git_out("worktree", "remove", "--force", wt)
    git_out("worktree", "prune")
    if os.path.exists(wt):
        shutil.rmtree(wt, ignore_errors=True)
        git_out("worktree", "prune")
    return not os.path.exists(wt)


def script_ids():
    """The sha256 of the checkout's two publication scripts and their policy files: a dry run counts only for them."""
    out = {}
    for rel in ("ci/publish-source.sh", "ci/publish-images.sh", "ci/publish-docs.tsv", "ci/publish-held.tsv"):
        p = os.path.join(repo(), rel)
        out[rel] = file_sha256(p) if os.path.isfile(p) else ""
    return out


def source_argv(push):
    return ["bash", os.path.join(repo(), "ci/publish-source.sh"), "endospore"] + (["--push"] if push else [])


def images_argv(version, bn, push, r2=False, root=None):
    """ci/publish-images.sh's argv: the dry run (neither flag), --push (step 10) or --r2 (the R2 half only, before the
    installers, NWP-20261227-20). Never both. root is the tree the script is read from: the checkout by default (step
    10 runs the checkout's scripts), the release commit's worktree for the R2 upload."""
    if push and r2:
        raise ValueError("push and r2 are two modes")
    return ["bash", os.path.join(root or repo(), "ci/publish-images.sh"), "endospore", version,
            releases_dir(bn)] + (["--push"] if push else ["--r2"] if r2 else [])


PUB_DOCS_RE = re.compile(r"\[publish\] docs: published [0-9]+, held back [0-9]+, unclassified ([0-9]+); links OK")


def parse_source_dry(rc, text):
    """Runbook §8b's dry-run reading. -> {clean, docs, scan, blocks, refusal, flagged}. flagged: one
    {head, places} per "[publish] !!" line, in order; its places are the lines directly under it that are indented by
    exactly four spaces (a file:line, a file or an archive entry, never the matched text). They never decide clean."""
    lines = text.splitlines()
    docs = [m.group(1) for m in (PUB_DOCS_RE.fullmatch(l) for l in lines) if m]
    blocks = [l for l in lines if l.startswith("[publish] !!")]
    aborts = [l for l in lines if l.startswith("[publish] ABORT")]
    scan = "[publish] secret-scan: clean" in lines
    clean = rc == 0 and docs == ["0"] and scan and not blocks and not aborts
    flagged, places = [], None
    for l in lines:
        if l.startswith("[publish] !!"):
            places = []
            flagged.append({"head": l, "places": places})
        elif places is not None and re.match(r" {4}\S", l):
            places.append(l[4:].rstrip())
        else:
            places = None
    refusal = ""
    if not clean:
        refusal = (blocks + aborts + [""])[0] or ("exit code %d" % rc if rc else "the dry run's lines are missing")
    return {"clean": clean, "docs": docs[0] if docs else "", "scan": scan, "blocks": blocks, "refusal": refusal,
            "flagged": flagged}


def image_names(rec, version):
    bn = rec["bn"]
    zips = ["%s-%s-%s.zip" % (d, k, bn) for d in release_devices(rec) for k in ("factory", "ota_update", "webfactory")]
    return zips, "endospore-%s-%s-SHA256SUMS.txt" % (version, bn)


def pinned_webfactory(bn, dev):
    """-> the webfactory sha256 the device's signed manifest pins, or None when the manifest is missing or malformed."""
    try:
        pin = json.loads(read_manifest(bn, dev).decode("utf-8"))["images"][0]["sha256"]
    except (AttributeError, ValueError, KeyError, IndexError, TypeError):
        return None
    return pin if isinstance(pin, str) and re.fullmatch(r"[0-9a-f]{64}", pin) else None


IMG_ASSET_RE = re.compile(r"\[images\] asset (\S+) ([0-9]+) bytes")
IMG_ROUTE_RE = re.compile(r"\[images\] route (\S+) (github|r2 \S+)")
IMG_SHA_RE = re.compile(r"\[images\] sha256 (\S+) ([0-9a-f]{64})")
IMG_SUM_RE = re.compile(r"([0-9a-f]{64})  (\S+)")
IMG_MANIFEST_RE = re.compile(r"\[images\] manifest (\S+) matched (dl|legacy)")
IMG_READY_RE = re.compile(r"\[images\] readiness (\S+) (blocked|unverified)(:.*)?")


def parse_images_dry(rc, text, rec, version):
    """Runbook §8c's dry-run reading, for both shapes of ci/publish-images.sh's report. The checkpoint's (legacy):
    `asset <name> <n> bytes` lines and the sha256sum lines. NOWHERE-2144's (revised, chosen when any route, sha256 or
    readiness line appears): per zip an asset, a route (github, or r2 <key>) and a sha256 line, a matched manifest line
    per webfactory, and for the checksum file an asset and a github route, no hash. Every expected name exactly once,
    nothing else; any `readiness ... blocked` line is unclean, and so is a device whose signed manifest pins no readable
    webfactory sha256. -> {clean, assets, refusal}."""
    bn = rec["bn"]
    zips, sums = image_names(rec, version)
    lines = text.splitlines()
    revised = any(IMG_ROUTE_RE.fullmatch(l) or IMG_SHA_RE.fullmatch(l) or IMG_READY_RE.fullmatch(l) for l in lines)
    assets, routes, shas, mans, problems, blocked = {}, {}, {}, {}, [], []

    def once(table, name, value, what):
        if name in table:
            problems.append("%s %s is listed twice" % (what, name))
        table[name] = value

    for l in lines:
        m = IMG_ASSET_RE.fullmatch(l)
        if m:
            once(assets, m.group(1), int(m.group(2)), "asset")
            continue
        m = IMG_ROUTE_RE.fullmatch(l)
        if m:
            once(routes, m.group(1), m.group(2), "route")
            continue
        m = IMG_SHA_RE.fullmatch(l) or (None if revised else IMG_SUM_RE.fullmatch(l))
        if m:
            name, sha = (m.group(1), m.group(2)) if l.startswith("[images]") else (m.group(2), m.group(1))
            once(shas, name, sha, "sha256 of")
            continue
        m = IMG_MANIFEST_RE.fullmatch(l)
        if m:
            once(mans, m.group(1), m.group(2), "manifest of")
            continue
        m = IMG_READY_RE.fullmatch(l)
        if m and m.group(2) == "blocked":
            blocked.append(l)
    for name in sorted(set(assets) - set(zips) - {sums}):
        problems.append("asset %s is not one of this release's" % name)
    for name in zips + [sums]:
        if name not in assets:
            problems.append("no asset line for " + name)
    for name in zips:
        if name not in shas:
            problems.append("no sha256 for " + name)
        if revised and name not in routes:
            problems.append("no route for " + name)
    if revised and routes.get(sums) != "github":
        problems.append("no github route for " + sums)
    for d in release_devices(rec):
        wf = "%s-webfactory-%s.zip" % (d, bn)
        if revised and wf not in mans:
            problems.append("no matched manifest for " + wf)
        pin = pinned_webfactory(bn, d)
        if pin is None:
            problems.append("no readable signed manifest for " + wf)
        elif wf in shas and shas[wf] != pin:
            problems.append("%s is not the zip the signed manifest pins" % wf)
    refusals = [l for l in lines if l.startswith("[images] ") and not (
        IMG_ASSET_RE.fullmatch(l) or IMG_ROUTE_RE.fullmatch(l) or IMG_SHA_RE.fullmatch(l)
        or IMG_MANIFEST_RE.fullmatch(l) or IMG_READY_RE.fullmatch(l) or l.startswith("[images] dry run: "))]
    clean = rc == 0 and not problems and not blocked
    refusal = ""
    if not clean:
        refusal = (blocked + refusals + problems + [""])[0] or "exit code %d" % rc
    rows = [{"name": n, "bytes": assets.get(n), "sha256": shas.get(n, ""), "route": routes.get(n, "")}
            for n in zips + [sums] if n in assets]
    return {"clean": clean, "revised": revised, "assets": rows, "refusal": refusal}


def load_pub(bn):
    rec = read_json(os.path.join(state_dir(), "results", bn, "publish.json"))
    if not isinstance(rec, dict):
        return {}
    for k in ("dry", "push"):
        if isinstance(rec.get(k), dict) and rec[k].get("result") == "running" and ACTIVE_PUB != bn:
            rec[k]["result"] = "error"
    return rec


def save_pub(bn, rec):
    write_atomic(pub_path(bn), (json.dumps(rec, indent=1) + "\n").encode("utf-8"))


def dry_ok(rec, d, version, commit, snap):
    """Push's gate on the last dry run. -> None, or the refusal key. The source half must be clean unless GitHub main
    already holds this release's snapshot; the images half must be clean unless the images dir is gone."""
    if not isinstance(d, dict) or d.get("result") != "done":
        return "no dry run"
    if (d.get("commit"), d.get("version"), d.get("dir"), d.get("devices"), d.get("images_present"),
            d.get("scripts")) != (commit, version, releases_dir(rec["bn"]), release_devices(rec),
                                  os.path.isdir(releases_dir(rec["bn"])), script_ids()):
        return "stale"
    src = (d.get("source") or {}).get("clean") is True
    img = (d.get("images") or {}).get("clean") is True
    if not (src or snap) or not (img or not d.get("images_present")):
        return "dry not clean"
    return None


def pub_session(login, rec, push, box, st):
    """The thread of a dry run (push False) or a push (push True). It holds CHILD_LOCK, taken by begin_pub, and
    releases it LAST, after the worktree is removed. `box` holds the token for a push; it is emptied at the end."""
    global ACTIVE_PUB
    bn = rec["bn"]
    kind = "push" if push else "dry"
    wt, out = None, []
    try:
        version, commit, how = pub_prereq(rec, keep=True, locked=True)
        st.update({"version": version, "commit": commit, "identity": how, "dir": releases_dir(bn),
                   "devices": release_devices(rec), "images_present": os.path.isdir(releases_dir(bn)),
                   "scripts": script_ids()})
        snap = snapshot(version, commit)
        st["snapshot"] = snap or ""
        if push:
            why = dry_ok(rec, load_pub(bn).get("dry"), version, commit, snap)
            if why:
                raise Refused(PUB_WORDS[why])
        wt = worktree_path(bn)
        make_worktree(wt, commit)
        check_marker(wt, version)
        if not push:
            rc, text = run_pub(source_argv(False), wt, dict(pub_env(), PUBLISH_VERSION=version))
            out.append(text)
            st["source"] = dict(parse_source_dry(rc, text), rc=rc)
            if st["images_present"]:
                rc, text = run_pub(images_argv(version, bn, False), wt, pub_env())
                out.append(text)
                st["images"] = dict(parse_images_dry(rc, text, rec, version), rc=rc)
            st["result"] = "done"
            return
        g = [os.path.join(repo(), "editions/endospore/build/sitting-guard.sh"), str(os.getpid())]
        grc, gtext = run_pub(["sh"] + g, wt, pub_env())
        out.append(gtext)
        if grc != 0:
            raise Refused(PUB_WORDS["guard"], gtext)
        if snap:
            st["source"] = {"ok": True, "line": "source already published", "snapshot": snap}
        else:
            check_marker(wt, version)
            env = dict(pub_env(box[0]), PUBLISH_VERSION=version, PUB_REMOTE=PUB_REMOTE)
            rc, text = run_pub(source_argv(True), wt, env, box[0])
            env = None
            out.append(text)
            want = "[publish] pushed endospore %s to %s (main)" % (version, PUB_REMOTE)
            line = next((l for l in text.splitlines() if l in (want, "[publish] no change since last publish")), "")
            st["source"] = {"ok": rc == 0 and bool(line), "line": line, "rc": rc}
            if not st["source"]["ok"]:
                st["result"] = "source push failed"
                return
        if not st["images_present"]:
            st["images"] = {"ok": False, "line": "", "skipped": True}
            st["result"] = "source only"
            return
        check_marker(wt, version)
        rc, text = run_pub(images_argv(version, bn, True), wt, pub_env(box[0]), box[0])
        out.append(text)
        rx = re.compile(r"\[images\] (published|already published) endospore %s build %s: [0-9]+ assets (to|at) "
                        r"(https://github\.com/\S+)" % (re.escape(version), bn))
        hit = next((m for m in (rx.fullmatch(l) for l in text.splitlines()) if m), None)
        st["images"] = {"ok": rc == 0 and hit is not None, "line": hit.group(0) if hit else "", "rc": rc,
                        "url": hit.group(3) if hit else ""}
        st["result"] = "published" if st["images"]["ok"] else "images push failed"
    except Refused as r:
        st["result"], st["refusal"] = "refused", r.reason
        if r.detail and r.detail not in out:
            out.append(r.detail)
    except Exception:  # noqa: BLE001 -- recorded as one fixed result; no exception text is kept
        st["result"] = "error"
    finally:
        tok = box[0] if box else None
        box.clear()
        try:
            if not drop_worktree(wt):
                st["result"], st["refusal"] = "refused", PUB_WORDS["cleanup"]
            text = "\n".join(out)
            if tok:
                text = text.replace(tok, "[token]")
            write_atomic(pub_out_path(bn, kind), text.encode("utf-8"))
            st["ended_utc"] = utc_now()
            whole = load_pub(bn)
            whole[kind] = st
            save_pub(bn, whole)
            log_action(login, "publish-" + kind, bn, "-", st["result"])
        finally:
            tok = None
            ACTIVE_PUB = None
            CHILD_LOCK.release()


def begin_pub(login, rec, push, token=None):
    """POST /api/release/<BN>/publish/(dry|push). -> (status, reply). Refusals that need no child come back at once;
    the rest is recorded by the session."""
    global ACTIVE_PUB
    bn = rec["bn"]
    kind = "push" if push else "dry"
    try:
        version, commit, _ = pub_prereq(rec)
        if push:
            dry = load_pub(bn).get("dry")
            why = dry_ok(rec, dry, version, commit, (dry or {}).get("snapshot") or None)
            if why:
                raise Refused(PUB_WORDS[why])   # the session checks again, against GitHub main as it is then
    except Refused as r:
        log_action(login, "publish-" + kind, bn, "-", "refused")
        return 409, {"error": r.reason}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "publish-" + kind, bn, "-", "busy")
        return 409, {"error": "busy"}
    try:
        ACTIVE_PUB = bn
        st = {"result": "running", "login": login, "started_utc": utc_now(), "ended_utc": None}
        whole = load_pub(bn)
        whole[kind] = st
        save_pub(bn, whole)
        log_action(login, "publish-" + kind, bn, "-", "started")
        threading.Thread(target=pub_session, args=(login, rec, push, [token] if push else [], st),
                         daemon=True).start()
    except BaseException:
        ACTIVE_PUB = None
        CHILD_LOCK.release()
        raise
    return 202, {"result": "started"}


def pub_open(rec):
    """-> (version, how, None) when step 10 may run, else (None, None, the reason)."""
    try:
        version, _, how = pub_prereq(rec)
    except Refused as r:
        return None, None, r.reason
    return version, how, None


def pub_section(rec, private):
    bn = rec["bn"]
    e = html.escape
    b = ["<h2>%s</h2>" % e(PUB_WORDS["heading"])]
    version, how, why = pub_open(rec)
    if why:
        b.append("<p class=small>%s</p><p class=fail>%s</p>" % (e(PUB_WORDS["hidden"]), e(why)))
        return "".join(b)
    pr = load_pub(bn)
    dry, push = pr.get("dry") or {}, pr.get("push") or {}
    present = os.path.isdir(releases_dir(bn))
    b.append("<p>Version %s, commit %s.</p>" % (e(version), e(rec["commit"])))
    b.append("<p class=small>%s</p>" % e(PUB_WORDS["order"]))
    if not present:
        b.append("<p class=warn>%s</p>" % e(PUB_WORDS["source-only"]))
    if ACTIVE_PUB == bn:
        b.append("<p>%s</p>" % e(PUB_WORDS["running"]))
    b.append("<p><button onclick=\"run('/api/release/%s/publish/dry')\">%s</button></p>" % (bn, e(PUB_WORDS["dry"])))
    for label, st in (("Dry run", dry), ("Push", push)):
        if not st:
            continue
        times = "started %s, ended %s, took %s" % (st.get("started_utc") or "-", st.get("ended_utc") or "-",
                                                   took(st.get("started_utc"), st.get("ended_utc")) or "-")
        b.append("<p>%s: <b>%s</b> <span class=small>%s</span></p>" % (e(label), e(str(st.get("result"))), e(times)))
        if st.get("refusal"):
            b.append("<p class=fail>%s</p>" % e(str(st["refusal"])))
    src, img = dry.get("source") or {}, dry.get("images") or {}
    if src:
        b.append("<p>Source: %s</p>" % ("<span class=ok>clean: unclassified 0; links OK; secret-scan: clean</span>"
                                        if src.get("clean") else "<span class=fail>%s</span>" % e(src.get("refusal", ""))))
    if src and not src.get("clean"):
        flagged = src.get("flagged")   # a record an older Desk stored has none
        for f in flagged if isinstance(flagged, list) else []:
            head, places = (f.get("head"), f.get("places")) if isinstance(f, dict) else (None, None)
            if not (isinstance(head, str) and isinstance(places, list) and places
                    and all(isinstance(p, str) for p in places)):
                continue
            rows = [e(p) for p in places[:PUB_PLACES_MAX]]
            if len(places) > PUB_PLACES_MAX:
                rows.append(e(PUB_WORDS["more"] % (len(places) - PUB_PLACES_MAX)))
            b.append("<p class=small>%s</p><ul>%s</ul>" % (
                e(head), "".join("<li class=small>%s</li>" % r for r in rows)))
    if dry.get("snapshot"):
        b.append("<p>GitHub main already holds this snapshot, %s: source already published.</p>" % e(dry["snapshot"]))
    if img:
        b.append("<p>Images: %s</p><table>" % ("<span class=ok>clean</span>" if img.get("clean")
                                               else "<span class=fail>%s</span>" % e(img.get("refusal", ""))))
        for a in img.get("assets") or []:
            b.append("<tr><td>%s</td><td>%s bytes</td><td class=small>%s</td><td>%s</td></tr>" % (
                e(a["name"]), e(str(a["bytes"])), e(a["sha256"]), e(a["route"])))
        b.append("</table>")
    for half in ("source", "images"):
        line = (push.get(half) or {}).get("line")
        if line:
            b.append("<p class=ok>It worked: %s</p>" % e(line))
    if dry or push:
        b.append("<p><a href=\"/release/%s/details/publish-dry\">Details of the dry run</a>%s</p>" % (
            bn, " <a href=\"/release/%s/details/publish-push\">Details of the push</a>" % bn if push else ""))
    if private and dry_ok(rec, dry, version, rec["commit"], dry.get("snapshot") or None) is None:
        b.append("<p><label>%s <input type=password autocomplete=off id=gt></label> "
                 "<button onclick=\"pubpush()\">%s</button></p>" % (e(PUB_WORDS["field"]), e(PUB_WORDS["push"])))
    return "".join(b)


# ---- the images to R2, before the installers (§9.2 step 7b, NWP-20261227-20) -----------------------------------------
#
# A dl manifest's installer points at dl.nowhere.mobile, and publish-installer.sh refuses it until the webfactory is on
# R2 ("... answered 404, not 200 -- upload it first"). Step 10's push uploads to R2 too, but it comes after the
# installers and the public checks. So this step runs the release commit's ci/publish-images.sh --r2 (the R2 half only,
# no GitHub token, never an overwrite), after the same images dry run step 10 parses, and records results/<BN>/r2.json;
# installer_check opens a dl installer only once that record holds the device's webfactory key.

ACTIVE_R2 = None                # the release an R2 upload session runs for; written only under CHILD_LOCK

R2_WORDS = {
    "heading": "Upload the images to R2",
    "button": "Upload the images to R2",
    "retry": "Retry the upload",
    "running": "The Desk is uploading the images to R2. This page reloads every 10 seconds.",
    "phase check": "Step 1 of 2: checking the images before the upload. Nothing is sent yet.",
    "phase upload": "Step 2 of 2: uploading.",
    "count": "%d of %d files are on R2",
    "now": "Uploading now: %s",
    "not yet": "The images are not on R2 yet. Upload the images to R2 first.",
    "sig": "Place every device's .sig before you upload the images to R2.",
    "dry not clean": "The images dry run did not pass:",
    "result uploaded": "The images are on R2.",
    "result refused": "The Desk refused the upload. Nothing was uploaded.",
    "result failed": "The upload failed. Read Details.",
    "result error": "The run ended without a result. Ask the maintainer.",
}

# ci/publish-images.sh's documented output lines (its header). A `[images] ` line that is none of these is a refusal.
R2_DONE_RE = re.compile(r"\[images\] r2 (verified|already in R2) (\S+) (\S+)")
IMG_PROGRESS_RES = (
    IMG_ASSET_RE, IMG_ROUTE_RE, IMG_SHA_RE, IMG_MANIFEST_RE, R2_DONE_RE,
    re.compile(r"\[images\] curl \S+ signer python"),
    re.compile(r"\[images\] readiness \S+ (ready|blocked|unverified)(: .*)?"),
    re.compile(r"\[images\] dry run: [0-9]+ assets for endospore \S+ build [0-9]{10}; nothing sent"),
    re.compile(r"\[images\] r2 uploading \S+ \S+"),
    re.compile(r"\[images\] r2 published endospore \S+ build [0-9]{10}: [0-9]+ objects"),
    re.compile(r"\[images\] created the draft release v\S+"),
    re.compile(r"\[images\] wrote the R2 links into the text of the draft v\S+"),
    re.compile(r"\[images\] uploading \S+ \([0-9]+ bytes\)"),
    re.compile(r"\[images\] \S+ is already there"),
    re.compile(r"\[images\] (published|already published) endospore \S+ build [0-9]{10}: [0-9]+ assets (to|at) \S+"),
)


# What a running upload has reached, for the page (NWP-20261223-17): {BN: {phase, want, sizes, done, now, now_utc}}. Kept in
# memory only, replaced whole by the session thread and dropped when the session ends; the record of a run is still
# r2.json and r2.out, written at its end. It is read from ci/publish-images.sh's documented lines and from nothing else:
# `asset <name> <bytes>` (the dry run), `r2 uploading <name> <key>`, `r2 verified` and `r2 already in R2`.
R2_PROGRESS = {}
R2_START_RE = re.compile(r"\[images\] r2 uploading (\S+) (\S+)")


def r2_track(prog, line):
    """-> the progress after one output line. prog["want"]: the names of this release's R2 objects; a line that names
    any other file changes nothing."""
    want = prog.get("want") or []
    m = IMG_ASSET_RE.fullmatch(line)
    if m and m.group(1) in want:
        return dict(prog, sizes=dict(prog.get("sizes") or {}, **{m.group(1): int(m.group(2))}))
    m = R2_START_RE.fullmatch(line)
    if m and m.group(1) in want:
        return dict(prog, now=m.group(1), now_utc=utc_now())
    m = R2_DONE_RE.fullmatch(line)
    if m and m.group(2) in want:
        done = sorted(set(prog.get("done") or []) | {m.group(2)})
        return dict(prog, done=done, now=None, now_utc=None)
    return prog


def gb(n):
    return "%.1f GB" % (n / 1e9)


def r2_progress_lines(prog):
    """-> the page's lines for a running upload: the step, then for the upload how many files are on R2 (and how many
    bytes of the total, when the dry run gave every size) and the file being sent with how long it has taken."""
    if not prog:
        return []
    if prog.get("phase") != "upload":
        return [R2_WORDS["phase check"]]
    want = prog.get("want") or []
    sizes, done = prog.get("sizes") or {}, [n for n in prog.get("done") or [] if n in want]
    count = R2_WORDS["count"] % (len(done), len(want))
    if all(n in sizes for n in want):
        count += " (%s of %s)" % (gb(sum(sizes[n] for n in done)), gb(sum(sizes[n] for n in want)))
    out = [R2_WORDS["phase upload"] + " " + count + "."]
    now = prog.get("now")
    if now in want:
        line = R2_WORDS["now"] % now
        if now in sizes:
            line += " (%s)" % gb(sizes[now])
        since = took(prog.get("now_utc"), utc_now())
        out.append(line + (", for %s." % since if since else "."))
    return out


def r2_path(bn):
    return sub("results", bn, "r2.json")


def r2_out_path(bn):
    return sub("results", bn, "r2.out")


def load_r2(bn):
    """results/<BN>/r2.json, or {}. A "running" record with no live session for it reads as "error"."""
    r = read_json(os.path.join(state_dir(), "results", bn, "r2.json"))
    if not isinstance(r, dict):
        return {}
    if r.get("result") == "running" and ACTIVE_R2 != bn:
        r["result"] = "error"
    return r


def save_r2(bn, st):
    write_atomic(r2_path(bn), (json.dumps(st, indent=1) + "\n").encode("utf-8"))


def r2_sigs_placed(rec):
    devs = release_devices(rec)
    return bool(devs) and all(sig_placed(rec["bn"], d) for d in devs)


def r2_keys(rec, version):
    """-> {zip name: R2 key} of every device's factory and webfactory zip: the objects ci/publish-images.sh --r2 owns."""
    bn = rec["bn"]
    return {"%s-%s-%s.zip" % (d, k, bn): "endospore/%s/%s/%s-%s-%s.zip" % (d, version, d, k, bn)
            for d in release_devices(rec) for k in ("factory", "webfactory")}


def r2_uploaded(bn, version, dev):
    """installer_check's R2 gate for a dl manifest: an "uploaded" record of this build and version that holds the
    device's webfactory key."""
    r = load_r2(bn)
    key = "endospore/%s/%s/%s-webfactory-%s.zip" % (dev, version, dev, bn)
    return (r.get("result") == "uploaded" and r.get("bn") == bn and r.get("version") == version
            and isinstance(r.get("objects"), list) and key in r["objects"])


def parse_r2(rc, text, rec, version):
    """ci/publish-images.sh --r2's report. "uploaded" only on rc 0, exactly one `r2 verified` or `r2 already in R2` line
    for every expected zip at its own key, nothing else, and the `r2 published` line for this version and build.
    -> {result, objects, line, refusal, rc}."""
    bn = rec["bn"]
    want = r2_keys(rec, version)
    lines = text.splitlines()
    got, problems = {}, []
    for l in lines:
        m = R2_DONE_RE.fullmatch(l)
        if not m:
            continue
        name, key = m.group(2), m.group(3)
        if want.get(name) != key:
            problems.append("%s at %s is not one of this release's objects" % (name, key))
        elif name in got:
            problems.append("%s is reported twice" % name)
        got[name] = key
    missing = [n for n in sorted(want) if n not in got]
    problems += ["no r2 verified line for " + n for n in missing]
    summary = "[images] r2 published endospore %s build %s: %d objects" % (version, bn, len(want))
    if summary not in lines:
        problems.append("no line: " + summary)
    res = {"rc": rc, "line": summary if summary in lines else ""}
    if rc == 0 and not problems:
        res.update(result="uploaded", objects=[want[n] for n in sorted(want)])
        return res
    refusals = [l for l in lines if l.startswith("[images] ") and not any(r.fullmatch(l) for r in IMG_PROGRESS_RES)]
    res.update(result="failed", objects=[],
               refusal=(refusals + [""])[0] or ("exit code %d" % rc if rc else problems[0]))
    return res


def r2_session(login, rec, st):
    """The thread of one R2 upload. It holds CHILD_LOCK, taken by begin_r2, and releases it LAST, after the worktree is
    removed and the record written. The upload runs only after a clean images dry run of the same worktree."""
    global ACTIVE_R2
    bn = rec["bn"]
    wt, out = None, []
    try:
        if not SOURCE_COMMIT_RE.fullmatch(rec.get("commit") or ""):
            raise Refused(PUB_WORDS["commit"])
        if not r2_sigs_placed(rec):
            raise Refused(R2_WORDS["sig"])
        version, commit, _ = pub_identity(rec)
        st.update({"version": version, "commit": commit, "devices": release_devices(rec)})
        wt = worktree_path(bn)
        make_worktree(wt, commit)
        check_marker(wt, version)

        def seen(line):
            R2_PROGRESS[bn] = r2_track(R2_PROGRESS.get(bn) or {}, line)

        R2_PROGRESS[bn] = {"phase": "check", "want": sorted(r2_keys(rec, version))}
        rc, text = run_pub(images_argv(version, bn, False, root=wt), wt, pub_env(), on_line=seen)
        out.append(text)
        dry = parse_images_dry(rc, text, rec, version)
        st["dry"] = {"clean": dry["clean"], "rc": rc}
        if not dry["clean"]:
            raise Refused("%s %s" % (R2_WORDS["dry not clean"], dry["refusal"]))
        R2_PROGRESS[bn] = dict(R2_PROGRESS.get(bn) or {}, phase="upload")
        rc, text = run_pub(images_argv(version, bn, False, r2=True, root=wt), wt, pub_env(), on_line=seen)
        out.append(text)
        st.update(parse_r2(rc, text, rec, version))
    except Refused as r:
        st["result"], st["refusal"] = "refused", r.reason
        if r.detail and r.detail not in out:
            out.append(r.detail)
    except Exception:  # noqa: BLE001 -- recorded as one fixed result; no exception text is kept
        st["result"] = "error"
    finally:
        try:
            dropped = drop_worktree(wt)
            if not dropped:
                st["result"], st["refusal"] = "refused", PUB_WORDS["cleanup"]
                st["objects"] = []
            write_atomic(r2_out_path(bn), "\n".join(out).encode("utf-8"))
            st["ended_utc"] = utc_now()
            save_r2(bn, st)
            log_action(login, "r2-upload", bn, "-", st["result"])
        finally:
            R2_PROGRESS.pop(bn, None)
            ACTIVE_R2 = None
            CHILD_LOCK.release()


def begin_r2(login, rec):
    """POST /api/release/<BN>/r2, no body. -> (status, reply). Every .sig placed, then CHILD_LOCK without waiting,
    then the session thread, which checks everything again under the lock."""
    global ACTIVE_R2
    bn = rec["bn"]
    if not r2_sigs_placed(rec):
        log_action(login, "r2-upload", bn, "-", "refused")
        return 409, {"error": R2_WORDS["sig"]}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "r2-upload", bn, "-", "busy")
        return 409, {"error": "busy"}
    try:
        ACTIVE_R2 = bn
        st = {"result": "running", "login": login, "bn": bn, "started_utc": utc_now(), "ended_utc": None}
        save_r2(bn, st)
        threading.Thread(target=r2_session, args=(login, rec, st), daemon=True).start()
    except BaseException:
        ACTIVE_R2 = None
        CHILD_LOCK.release()
        raise
    return 202, {"result": "started"}


def r2_section(rec):
    """§9.2 step 7b, before the installers: the last upload's result, its objects, and its button. It starts no
    child."""
    bn = rec["bn"]
    e = html.escape
    b = ["<h2>%s</h2>" % e(R2_WORDS["heading"])]
    st = load_r2(bn)
    res = st.get("result")
    if ACTIVE_R2 == bn:
        b.append("<p>%s</p>" % e(R2_WORDS["running"]))
        for line in r2_progress_lines(R2_PROGRESS.get(bn)):
            b.append("<p>%s</p>" % e(line))
        since = took(st.get("started_utc"), utc_now())
        if since:
            b.append("<p class=small>started %s, running for %s</p>" % (e(str(st.get("started_utc"))), e(since)))
    elif st:
        times = "started %s, ended %s, took %s" % (st.get("started_utc") or "-", st.get("ended_utc") or "-",
                                                   took(st.get("started_utc"), st.get("ended_utc")) or "-")
        b.append("<p><b class=%s>%s</b> <span class=small>%s</span></p>" % (
            "ok" if res == "uploaded" else "fail", e(R2_WORDS.get("result " + str(res), str(res))), e(times)))
        if st.get("refusal"):
            b.append("<p class=fail>%s</p>" % e(str(st["refusal"])))
        if res == "uploaded":
            b.append("<ul>%s</ul>" % "".join("<li class=small>%s</li>" % e(str(k)) for k in st.get("objects") or []))
    if os.path.exists(os.path.join(state_dir(), "results", bn, "r2.out")):
        b.append("<p><a href=\"/release/%s/details/r2\">Details</a></p>" % bn)
    if res not in ("uploaded", "running"):
        if not r2_sigs_placed(rec):
            b.append("<p class=small>%s</p>" % e(R2_WORDS["sig"]))
        else:
            label = R2_WORDS["retry"] if res in ("refused", "failed", "error") else R2_WORDS["button"]
            b.append("<p><button onclick=\"run('/api/release/%s/r2')\">%s</button></p>" % (bn, e(label)))
    return "".join(b)


# ---- the canary's OTA (§9.2 step 5, §9.5 slice 7, NWP-20261224-15) ---------------------------------------------------
# ---- and the fleet's (§9.2 step 7, §9.5 slice 8 part 2, NWP-20261225-23): the same argv, session and record ---------
# ---- one press publishes the whole fleet, one device after another (NWP-20270107-17): fleet_session -----------------

OTA_TIMEOUT = 2 * 3600          # a publish pushes the whole payload to the store; then its process group is killed
OTA_SCRIPT = "editions/endospore/build/e4-ota-publish.sh"
CANARY_GUARD = "editions/endospore/build/canary-guard.sh"
CANARY_LINE_RE = re.compile(r'CANARY_DEVICES="([a-z0-9 ]*)"')
# The marker read: the store conf is sourced by the child shell only, never opened by the Desk (§9.3, §9.6 Q5).
OTA_READ_SH = ('. "$1" && export S3_ENDPOINT S3_REGION S3_BUCKET S3_ACCESS_KEY S3_SECRET_KEY && '
               'exec "$2" ota-check s3')
MARK_UPDATE_RE = re.compile(r"ota-check: UPDATE -> ([0-9]+\.[0-9]+(\.[0-9]+)?)")
MARK_UPTODATE_RE = re.compile(r"ota-check: UPTODATE \(latest ([0-9]+\.[0-9]+(\.[0-9]+)?)\)")
MARK_ABSENT = "ota-check: no published OS version"
ACTIVE_OTA = None               # (BN, device) of the publish session that runs; written only under CHILD_LOCK
DEV_PHONE = "lynx"              # runbook §5: the lynx dev phone is read over adb before lynx's fleet publish

OTA_WORDS = {
    "heading": "Publish the OTA: the canary",
    "guard": "The Desk cannot read CANARY_DEVICES in canary-guard.sh. Nothing can be published from here.",
    "no canary": "None of this release's devices is the canary (%s). Ask the maintainer.",
    "two canaries": "This release holds more than one canary device (%s). Ask the maintainer.",
    "canary": "The canary is %s, from canary-guard.sh.",
    "verify": "The canary did not pass Verify. Run Verify first.",
    "sig": "The canary's installer manifest has no placed .sig. Step 4 comes before step 5.",
    "conf": "NOWHERE_OTA_STORE_CONF does not name a file. Set it in the Desk's env file and restart the Desk.",
    "zip": "The canary's OTA zip is not on the build host: %s.",
    "version": "The canary's signed build cannot be read, or its version is not N.N.N.",
    "stale": "The host agent is stale, or its freshness is unknown. Rebuild it, then publish.",
    "published": "The canary's OTA is published. The Desk never publishes it again.",
    "button": "Publish the canary's OTA",
    "retry": "Retry the publish",
    "busy": "The Desk is busy with another task. Try again later.",
    "running": "The Desk is publishing the canary's OTA. This page reloads every 10 seconds.",
    "result running": "Running",
    "result published": "Published",
    "result refused": "The script refused. Nothing was published.",
    "result failed": "The publish failed. Read Details.",
    "result error": "The run ended without a result. Ask the maintainer.",
    "timeout": "The publish ran past 2 hours. The Desk stopped it.",
    "no sig line": "no signed manifest: an ordinary release",
    "refuse notes missing": "The release has no OTA notes in the checkout. The maintainer adds them.",
    "refuse notes invalid": "The release's OTA notes are not valid. The maintainer corrects them.",
    "refuse notes changed": "The notes changed after this build. The image must be built again.",
    "refuse notes chain": ("The previous version has no published notes. The maintainer publishes them first: the "
                           "notes-only publish, docs/release-desk.md §9.2. The Desk has no --first-notes."),
    "refuse notes store": "The store did not answer for the previous version's notes. Retry.",
    "refuse mandatory": "This version is mandatory and its installer manifest has no .sig. Place the .sig first.",
    "refuse signed": "The signed installer manifest does not pass the phone's own check. Ask the maintainer.",
    "refuse image": "The version is not the version baked into the image. Ask the maintainer.",
    "refuse later": ("The stable ring already offers a later version. A rollback needs --force, which is not on the "
                     "Desk. Ask the maintainer."),
    "refuse ring": "The Desk could not read the stable ring's marker. Nothing was written. Retry.",
    "refuse agent": "The host agent is stale. Rebuild it, then retry.",
    "refuse canary": "canary-guard.sh refused this device. Ask the maintainer.",
    "refuse other": "The script refused. Read Details.",
    "marker reads": "The store's marker reads %s (read %s).",
    "marker absent": "The store holds no marker for this device (read %s).",
    "marker unreadable": "The Desk could not read the store's marker (read %s).",
    "marker not yet": "Read it again in a few minutes; never publish again to make it take.",
    "marker equal": "The marker is the version of this release.",
    "phones": "Phones see it within 15 minutes of %s.",
    "read again": "Read the marker again",
    "not published": "The OTA of %s is not published.",
    # the fleet (§9.2 step 7)
    "fleet heading": "Publish the OTA: the fleet",
    "fleet none": "This release has no device other than the canary.",
    "fleet waiting": ("Waiting for the canary's smoke pass: %s is not in the Desk's checkout. canary-guard.sh reads it "
                      "there."),
    "fleet published": "The OTA of %s is published. The Desk never publishes it again.",
    "fleet verify": "%s did not pass Verify. Run Verify first.",
    "fleet sig": "The installer manifest of %s has no placed .sig. Step 4 comes before step 7.",
    "fleet zip": "The OTA zip of %s is not on the build host: %s.",
    "fleet version": "The signed build of %s cannot be read, or it is not %s, the canary's version.",
    "fleet ready": "%s is ready to publish.",
    "fleet button": "Publish the OTA of %s",
    "fleet running": "The Desk is publishing the OTA of %s. This page reloads every 10 seconds.",
    "fleet all": "Publish the fleet: %s",
    "fleet one press": "One press publishes them one after another. It stops at the first that does not end published.",
    "other release": ("The Desk is publishing the OTA of %s for release %s. Reload this page when it has ended: no "
                      "publish is offered until then."),
    "dev phone": ("Before lynx: read the lynx dev phone over adb (build, baked version, /data/nowhere/ota-auto), then "
                  "adb kill-server (runbook §5)."),
}

# The first `refusing:` / `REFUSING:` line of e4-ota-publish.sh (or of a guard it runs), with its indented next lines,
# -> its words. First match wins.
OTA_REFUSALS = (
    ("has no published notes", "refuse notes chain"),
    ("no OTA notes for", "refuse notes missing"),
    ("are not valid", "refuse notes invalid"),
    ("baked notes", "refuse notes changed"),
    ("notes from the store", "refuse notes store"),
    ("but there is no signed manifest", "refuse mandatory"),
    ("signed manifest for", "refuse signed"),
    ("but this image bakes", "refuse image"),
    ("target_files.zip not found", "refuse image"),
    ("already offers", "refuse later"),
    ("could not read the", "refuse ring"),
    ("is STALE", "refuse agent"),
    ("has no canary pass", "refuse canary"),
)


def canary_devices():
    """The words of canary-guard.sh's `CANARY_DEVICES="..."` line, read as text: never sourced, never run. [] when the
    script cannot be read or holds no such line, and then the step stays closed."""
    try:
        with open(os.path.join(repo(), CANARY_GUARD), "rb") as f:
            text = f.read(1 << 16).decode("utf-8", "replace")
    except OSError:
        return []
    for ln in text.splitlines():
        m = CANARY_LINE_RE.fullmatch(ln.strip())
        if m:
            return m.group(1).split()
    return []


def release_canary(rec):
    """-> the ONE release device canary-guard.sh names. Raises Refused for none or two."""
    canaries = canary_devices()
    if not canaries:
        raise Refused(OTA_WORDS["guard"])
    hits = [d for d in release_devices(rec) if d in canaries]
    if not hits:
        raise Refused(OTA_WORDS["no canary"] % ", ".join(canaries))
    if hits[1:]:
        raise Refused(OTA_WORDS["two canaries"] % ", ".join(hits))
    return hits[0]


def ota_path(bn, dev):
    return sub("results", bn, "ota-%s.json" % dev)


def ota_out_path(bn, dev):
    return sub("results", bn, "ota-%s.out" % dev)


def ota_zip(bn, dev):
    return os.path.join(rel_dir(bn, dev), "%s-ota_update-%s.zip" % (dev, bn))


def ota_conf():
    """The path in NOWHERE_OTA_STORE_CONF, or None when it names no file. The Desk never opens it."""
    p = os.environ.get("NOWHERE_OTA_STORE_CONF") or ""
    return p if p and os.path.isfile(p) else None


def load_ota(bn, dev):
    """results/<BN>/ota-<dev>.json, or {}. A "running" record with no live session for it reads as "error"."""
    r = read_json(os.path.join(state_dir(), "results", bn, "ota-%s.json" % dev))
    if not isinstance(r, dict):
        return {}
    if r.get("result") == "running" and ACTIVE_OTA != (bn, dev):
        r["result"] = "error"
    return r


def save_ota(bn, dev, st):
    write_atomic(ota_path(bn, dev), (json.dumps(st, indent=1) + "\n").encode("utf-8"))


def verify_passed(bn, dev):
    vf = read_json(os.path.join(state_dir(), "results", bn, "verify.json"))
    return isinstance(vf, dict) and isinstance(vf.get("devices"), dict) and vf["devices"].get(dev) == "pass"


def ota_local(rec):
    """The page's predicate for the canary's publish: no child, no lock. -> (dev, version, zip). Raises Refused."""
    bn = rec["bn"]
    dev = release_canary(rec)
    if load_ota(bn, dev).get("result") == "published":
        raise Refused(OTA_WORDS["published"])
    if not verify_passed(bn, dev):
        raise Refused(OTA_WORDS["verify"])
    if not sig_placed(bn, dev):
        raise Refused(OTA_WORDS["sig"])
    if ota_conf() is None:
        raise Refused(OTA_WORDS["conf"])
    zp = ota_zip(bn, dev)
    if not os.path.isfile(zp):
        raise Refused(OTA_WORDS["zip"] % os.path.basename(zp))
    try:
        version = read_artifact(bn, dev)[0]
    except (OSError, KeyError, ValueError, EOFError, RuntimeError, zipfile.BadZipFile):
        version = ""
    if not SBOM_VERSION_RE.fullmatch(version):
        raise Refused(OTA_WORDS["version"])
    return dev, version, zp


def signed_version(bn, dev):
    """The version in dev's SIGNED target-files, or "" when it cannot be read or is not N.N.N."""
    try:
        v = read_artifact(bn, dev)[0]
    except (OSError, KeyError, ValueError, EOFError, RuntimeError, zipfile.BadZipFile):
        return ""
    return v if SBOM_VERSION_RE.fullmatch(v) else ""


def fleet_local(rec, dev):
    """The page's predicate for a fleet device's publish (§9.2 step 7): no child, no lock. -> (dev, version, zip).
    Raises Refused. Step 6's gate is the canary-pass file of the canary's signed version IN THE DESK'S CHECKOUT, the
    one canary-guard.sh (run by e4-ota-publish.sh from this checkout) reads. Never canary_pass(): its origin/main arm
    would open a button the script then refuses. The pass file's contents stay canary-guard.sh's to judge."""
    bn = rec["bn"]
    canary = release_canary(rec)
    if load_ota(bn, dev).get("result") == "published":
        raise Refused(OTA_WORDS["fleet published"] % dev)
    version = signed_version(bn, canary)
    if not version:
        raise Refused(OTA_WORDS["version"])
    if not os.path.isfile(os.path.join(repo(), PASS_DIR + version)):
        raise Refused(OTA_WORDS["fleet waiting"] % (PASS_DIR + version))
    if not verify_passed(bn, dev):
        raise Refused(OTA_WORDS["fleet verify"] % dev)
    if not sig_placed(bn, dev):
        raise Refused(OTA_WORDS["fleet sig"] % dev)
    if ota_conf() is None:
        raise Refused(OTA_WORDS["conf"])
    zp = ota_zip(bn, dev)
    if not os.path.isfile(zp):
        raise Refused(OTA_WORDS["fleet zip"] % (dev, os.path.basename(zp)))
    if signed_version(bn, dev) != version:
        raise Refused(OTA_WORDS["fleet version"] % (dev, version))
    return dev, version, zp


def fleet_todo(rec):
    """The fleet devices with no "published" record, in the release's order: what one press publishes. File tests only,
    no child and no lock. Raises Refused: no fleet, nothing left, or the words of the first one left that is not ready
    (then nothing is offered for the whole fleet; each ready device keeps its own button)."""
    canary = release_canary(rec)
    fleet = [d for d in release_devices(rec) if d != canary]
    if not fleet:
        raise Refused(OTA_WORDS["fleet none"])
    todo = [d for d in fleet if load_ota(rec["bn"], d).get("result") != "published"]
    if not todo:
        raise Refused(OTA_WORDS["fleet published"] % ", ".join(fleet))
    for d in todo:
        fleet_local(rec, d)
    return todo


def ota_ready(rec, dev):
    """dev's page predicate: ota_local for the canary, fleet_local for any other release device. -> (dev, version,
    zip). Raises Refused."""
    return ota_local(rec) if dev == release_canary(rec) else fleet_local(rec, dev)


def ota_prereq(rec, dev=None):
    """The full predicate, under CHILD_LOCK only: dev's page predicate (the canary's when dev is None) and a fresh host
    agent. -> (dev, version, zip)."""
    dev, version, zp = ota_local(rec) if dev is None else ota_ready(rec, dev)
    if agent_fresh() != "fresh":
        raise Refused(OTA_WORDS["stale"])
    return dev, version, zp


def ota_argv(dev, zp, version, conf):
    """e4-ota-publish.sh's fixed argv: the stable ring, no other flag, ever (§9.6 Q8)."""
    return ["bash", os.path.join(repo(), OTA_SCRIPT), "--device", dev, zp, version, conf, agent_path()]


def run_bounded(argv, env, timeout):
    """One child, its own process group, stdin /dev/null, stdout and stderr together. -> (rc, text). rc -9: it ran past
    timeout and its group was killed."""
    try:
        p = subprocess.Popen(argv, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, start_new_session=True)
    except OSError:
        return 127, "the Desk could not start %s\n" % os.path.basename(argv[1] if len(argv) > 1 else argv[0])
    try:
        data, _ = p.communicate(timeout=timeout)
        rc = p.returncode
    except subprocess.TimeoutExpired:
        stop_group(p, signal.SIGKILL)
        data, _ = p.communicate()
        rc = -9
    return rc, data[-(1 << 20):].decode("utf-8", "replace")


def parse_ota(rc, text, dev, version, zp):
    """e4-ota-publish.sh's output -> {result, lines, refusal, raw}. "published" only on rc 0 AND its own published
    line for this zip, this device and this version on the stable ring."""
    want = re.compile(r"\[e4-ota-publish\] published %s as os-%s, version %s on the 'stable' ring "
                      r"\(ref ota/%s/version, was \S+\)" % (re.escape(os.path.basename(zp)), re.escape(dev),
                                                            re.escape(version), re.escape(dev)))
    lines, refused, hit, block, inblock = [], "", "", [], False
    for ln in text.splitlines():
        s = ln.strip()
        # The script indents a refusal's next lines (the mandatory refusal names the missing .sig on its second line),
        # so the words are chosen from the whole block; "raw" stays the first line.
        if inblock and s and ln[:1] in (" ", "\t"):
            block.append(s)
            continue
        inblock = False
        if want.fullmatch(s):
            hit = s
        elif (s.startswith("[e4-ota-publish] device ") or s.startswith("ota-notes-put: ")
              or s.startswith("ota-release-put: ") or s.startswith("ota-mark: ")):
            lines.append(s)
        elif s.startswith("[e4-ota-publish] no signed manifest at "):
            lines.append(OTA_WORDS["no sig line"])
        elif not refused and (s.startswith("refusing:") or s.startswith("REFUSING:")):
            refused, block, inblock = s, [s], True
    if hit:
        lines.append(hit)
    res = {"lines": lines, "rc": rc}
    if rc == 0 and hit:
        res["result"] = "published"
    elif refused:
        res["result"] = "refused"
        res["raw"] = refused
        whole = " ".join(block)
        key = next((k for needle, k in OTA_REFUSALS if needle in whole), "refuse other")
        res["refusal"] = OTA_WORDS[key]
    else:
        res["result"] = "failed"
        if rc == -9:
            res["refusal"] = OTA_WORDS["timeout"]
    return res


def parse_marker(rc, text):
    """read_ring's three outcomes (e4-ota-publish.sh): a version only from rc 0 + the UPDATE line or rc 1 + the
    UPTODATE line; absent only from rc 3 + its exact line; anything else unreadable. -> (outcome, version)."""
    rx = {0: MARK_UPDATE_RE, 1: MARK_UPTODATE_RE}.get(rc)
    lines = text.splitlines()
    if rx is not None:
        hits = [m.group(1) for m in (rx.fullmatch(l) for l in lines) if m]
        if hits:
            return "version", hits[-1]
    if rc == 3 and MARK_ABSENT in lines:
        return "absent", None
    return "unreadable", None


def read_marker(dev):
    """The store's marker for dev, read under the caller's CHILD_LOCK, bounded by AGENT_TIMEOUT. -> {result, version,
    utc}. The child's output is parsed and dropped: the record keeps only the outcome."""
    conf = ota_conf()
    if conf is None:
        return {"result": "unreadable", "version": None, "utc": utc_now()}
    env = dict(child_env(), NOWHERE_OTA_VERSION_REF="ota/%s/version" % dev)
    rc, text = run_bounded(["bash", "-c", OTA_READ_SH, "_", conf, agent_path()], env, AGENT_TIMEOUT)
    outcome, v = parse_marker(rc, text)
    return {"result": outcome, "version": v, "utc": utc_now()}


def ota_record(login, dev, version, zp):
    """A new "running" record of dev's publish."""
    return {"result": "running", "login": login, "device": dev, "version": version, "zip": zp,
            "started_utc": utc_now(), "ended_utc": None}


def ota_publish_one(login, rec, dev, version, zp, st):
    """One device's publish, under the caller's CHILD_LOCK: the child, its record, its log line. After a published run
    it reads the store's marker back. -> the record's result. The caller owns ACTIVE_OTA and CHILD_LOCK."""
    bn = rec["bn"]
    text = ""
    try:
        conf = ota_conf()
        if conf is None:
            raise Refused(OTA_WORDS["conf"])
        ota_env = child_env()  # OTA publish entry environment
        rc, text = run_bounded(ota_argv(dev, zp, version, conf), ota_env, OTA_TIMEOUT)
        st.update(parse_ota(rc, text, dev, version, zp))
        if st["result"] == "published":
            # The publish is saved BEFORE the marker is read: a restart or a failure during the read-back must
            # never leave a "running" or "error" record that would offer the publish again (never republish).
            st["published_utc"] = st["ended_utc"] = utc_now()
            write_atomic(ota_out_path(bn, dev), text.encode("utf-8"))
            save_ota(bn, dev, st)
            try:
                st["marker"] = read_marker(dev)
            except Exception:  # noqa: BLE001 -- the marker alone reads unreadable; the publish stands
                st["marker"] = {"result": "unreadable", "version": None, "utc": utc_now()}
    except Refused as r:
        st["result"], st["refusal"] = "refused", r.reason
    except Exception:  # noqa: BLE001 -- recorded as one fixed result; no exception text is kept
        if st.get("result") != "published":
            st["result"] = "error"
    finally:
        write_atomic(ota_out_path(bn, dev), text.encode("utf-8"))
        st["ended_utc"] = utc_now()
        save_ota(bn, dev, st)
        log_action(login, "ota-publish", bn, dev, st["result"])
    return st["result"]


def ota_session(login, rec, dev, version, zp, st):
    """The publish thread of one device. It holds CHILD_LOCK, taken by begin_ota, and releases it LAST, after the
    record is written."""
    global ACTIVE_OTA
    try:
        ota_publish_one(login, rec, dev, version, zp, st)
    finally:
        ACTIVE_OTA = None
        CHILD_LOCK.release()


def fleet_session(login, rec, todo, version, zp, st):
    """The one thread of a fleet run. It holds CHILD_LOCK, taken by begin_fleet, from the first device to the last and
    releases it LAST. todo[0] is checked and its record is running; each later device is checked again right before its
    own publish. The run stops at the first device that does not end published: those after it get no record and no
    child. Nothing is retried."""
    global ACTIVE_OTA
    bn = rec["bn"]
    try:
        result = ota_publish_one(login, rec, todo[0], version, zp, st)
        for dev in todo[1:]:
            if result != "published":
                break
            # Moved to the next device, never None in between: the page would stop reloading.
            ACTIVE_OTA = (bn, dev)
            try:
                _, version, zp = ota_prereq(rec, dev)
            except Refused as r:
                st = ota_record(login, dev, version, ota_zip(bn, dev))
                st["result"], st["refusal"], st["ended_utc"] = "refused", r.reason, utc_now()
                write_atomic(ota_out_path(bn, dev), b"")   # no child ran: an earlier run's output is not this one's
                save_ota(bn, dev, st)
                log_action(login, "ota-publish", bn, dev, "refused")
                break
            st = ota_record(login, dev, version, zp)
            save_ota(bn, dev, st)
            log_action(login, "ota-publish", bn, dev, "started")
            result = ota_publish_one(login, rec, dev, version, zp, st)
    finally:
        ACTIVE_OTA = None
        CHILD_LOCK.release()


def begin_ota(login, rec, dev):
    """POST /api/release/<BN>/ota/<dev>/publish, for the canary (step 5) or a fleet device (step 7). -> (status,
    reply). The page's checks first, then CHILD_LOCK without waiting, then the same checks and the agent's freshness
    under the lock, then the session thread. Both run the one fixed argv: no flag, ever (§9.6 Q8)."""
    global ACTIVE_OTA
    bn = rec["bn"]
    try:
        ota_ready(rec, dev)
    except Refused as r:
        log_action(login, "ota-publish", bn, dev, "refused")
        return 409, {"error": r.reason}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "ota-publish", bn, dev, "busy")
        return 409, {"error": "busy"}
    try:
        try:
            _, version, zp = ota_prereq(rec, dev)
        except Refused as r:
            # Logged under the lock: if the log write raises, the arm below makes the one release.
            log_action(login, "ota-publish", bn, dev, "refused")
            CHILD_LOCK.release()
            return 409, {"error": r.reason}
        ACTIVE_OTA = (bn, dev)
        st = ota_record(login, dev, version, zp)
        save_ota(bn, dev, st)
        log_action(login, "ota-publish", bn, dev, "started")
        threading.Thread(target=ota_session, args=(login, rec, dev, version, zp, st), daemon=True).start()
    except BaseException:
        ACTIVE_OTA = None
        CHILD_LOCK.release()
        raise
    return 202, {"result": "started"}


def begin_fleet(login, rec):
    """POST /api/release/<BN>/fleet/publish: every fleet device not published yet, one after another (step 7).
    -> (status, reply). fleet_todo first, then CHILD_LOCK without waiting, then fleet_todo again and the first device's
    full predicate under the lock, then the run's one thread. The canary's publish and its pass stay their own
    presses."""
    global ACTIVE_OTA
    bn = rec["bn"]
    try:
        fleet_todo(rec)
    except Refused as r:
        log_action(login, "fleet-publish", bn, "-", "refused")
        return 409, {"error": r.reason}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "fleet-publish", bn, "-", "busy")
        return 409, {"error": "busy"}
    try:
        try:
            todo = fleet_todo(rec)
            dev, version, zp = ota_prereq(rec, todo[0])
        except Refused as r:
            # Logged under the lock: if the log write raises, the arm below makes the one release.
            log_action(login, "fleet-publish", bn, "-", "refused")
            CHILD_LOCK.release()
            return 409, {"error": r.reason}
        ACTIVE_OTA = (bn, dev)
        st = ota_record(login, dev, version, zp)
        save_ota(bn, dev, st)
        log_action(login, "ota-publish", bn, dev, "started")
        threading.Thread(target=fleet_session, args=(login, rec, todo, version, zp, st), daemon=True).start()
    except BaseException:
        ACTIVE_OTA = None
        CHILD_LOCK.release()
        raise
    return 202, {"result": "started"}


def ota_readback(login, rec, dev):
    """POST /api/release/<BN>/ota/<dev>/readback: the marker read again, after a published run only. Under CHILD_LOCK,
    bounded by AGENT_TIMEOUT. -> (status, reply). It never publishes."""
    bn = rec["bn"]
    st = load_ota(bn, dev)
    if st.get("result") != "published":
        return 409, {"error": OTA_WORDS["not published"] % dev}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "ota-readback", bn, dev, "busy")
        return 409, {"error": "busy"}
    try:
        st = load_ota(bn, dev)
        st["marker"] = read_marker(dev)
        save_ota(bn, dev, st)
    finally:
        CHILD_LOCK.release()
    log_action(login, "ota-readback", bn, dev, st["marker"]["result"])
    return 200, {"result": st["marker"]["result"], "version": st["marker"]["version"]}


def ota_section(rec):
    """§9.2 steps 5 and 7, after Manifests: the canary, then the fleet. It starts no child and takes no lock: ota_local
    and fleet_local only (the fleet's pass gate is a file test in the checkout). While an OTA publishes, for this
    release or another, it offers no publish: CHILD_LOCK would refuse the press as busy."""
    e = html.escape
    b = ["<h2>%s</h2>" % e(OTA_WORDS["heading"])]
    active = ACTIVE_OTA
    if active is not None and active[0] != rec["bn"]:
        b.append("<p>%s</p>" % e(OTA_WORDS["other release"] % (active[1], active[0])))
    try:
        canary = release_canary(rec)
    except Refused as r:
        b.append("<p class=fail>%s</p>" % e(r.reason))
        return "".join(b)
    b.append("<p>%s</p>" % e(OTA_WORDS["canary"] % canary))
    b.append(ota_block(rec, canary, False))
    b.append("<h2>%s</h2>" % e(OTA_WORDS["fleet heading"]))
    fleet = [d for d in release_devices(rec) if d != canary]
    if not fleet:
        b.append("<p>%s</p>" % e(OTA_WORDS["fleet none"]))
    b.append(fleet_button(rec))
    for d in fleet:
        b.append("<h3>%s</h3>" % e(d))
        b.append(ota_block(rec, d, True))
    return "".join(b)


def fleet_button(rec):
    """The fleet's one button, when nothing publishes and two or more devices are left, all ready; else "". One device
    left has its own button."""
    if ACTIVE_OTA is not None:
        return ""
    try:
        todo = fleet_todo(rec)
    except Refused:
        return ""   # each device's block says its own words
    if len(todo) < 2:
        return ""
    e = html.escape
    note = " <span class=warn>%s</span>" % e(OTA_WORDS["dev phone"]) if DEV_PHONE in todo else ""
    return "<p><button onclick=\"run('/api/release/%s/fleet/publish')\">%s</button> %s%s</p>" % (
        rec["bn"], e(OTA_WORDS["fleet all"] % ", ".join(todo)), e(OTA_WORDS["fleet one press"]), note)


def ota_block(rec, dev, fleet):
    """One device's publish: its record, its marker read-back and its one button. `fleet`: a step 7 device, judged by
    fleet_local; else the canary, judged by ota_local."""
    bn = rec["bn"]
    e = html.escape
    b = ["<div id=\"ota-%s\">" % e(dev)]
    st = load_ota(bn, dev)
    res = st.get("result")
    if ACTIVE_OTA == (bn, dev):
        b.append("<p>%s</p>" % e(OTA_WORDS["fleet running"] % dev if fleet else OTA_WORDS["running"]))
    if st:
        times = "started %s, ended %s, took %s" % (st.get("started_utc") or "-", st.get("ended_utc") or "-",
                                                   took(st.get("started_utc"), st.get("ended_utc")) or "-")
        b.append("<p>%s %s: <b class=%s>%s</b> <span class=small>%s</span></p>" % (
            e(str(st.get("device", dev))), e(str(st.get("version", ""))), "ok" if res == "published" else "fail",
            e(OTA_WORDS.get("result " + str(res), str(res))), e(times)))
        for ln in st.get("lines") or []:
            b.append("<p class=small>%s</p>" % e(str(ln)))
        if st.get("refusal"):
            b.append("<p class=fail>%s</p>" % e(str(st["refusal"])))
        if os.path.exists(os.path.join(state_dir(), "results", bn, "ota-%s.out" % dev)):
            b.append("<p><a href=\"/release/%s/details/ota-%s\">Details</a></p>" % (bn, dev))
    if res == "published":
        mk = st.get("marker") or {}
        when = str(mk.get("utc") or "-")
        if mk.get("result") == "version":
            b.append("<p>%s</p>" % e(OTA_WORDS["marker reads"] % (mk.get("version"), when)))
        elif mk.get("result") == "absent":
            b.append("<p class=fail>%s</p>" % e(OTA_WORDS["marker absent"] % when))
        else:
            b.append("<p class=fail>%s</p>" % e(OTA_WORDS["marker unreadable"] % when))
        if mk.get("result") == "version" and mk.get("version") == st.get("version"):
            b.append("<p class=ok>%s</p>" % e(OTA_WORDS["marker equal"]))
        else:
            b.append("<p class=warn>%s</p>" % e(OTA_WORDS["marker not yet"]))
        b.append("<p>%s</p>" % e(OTA_WORDS["phones"] % (st.get("published_utc") or st.get("ended_utc") or "-")))
        b.append("<p><button onclick=\"run('/api/release/%s/ota/%s/readback')\">%s</button></p>" % (
            bn, dev, e(OTA_WORDS["read again"])))
    elif res != "running":
        try:
            fleet_local(rec, dev) if fleet else ota_local(rec)
        except Refused as r:
            b.append("<p class=fail>%s</p>" % e(r.reason))
        else:
            if fleet:
                b.append("<p>%s</p>" % e(OTA_WORDS["fleet ready"] % dev))
            if res in ("refused", "failed", "error"):
                label = OTA_WORDS["retry"]
            else:
                label = OTA_WORDS["fleet button"] % dev if fleet else OTA_WORDS["button"]
            note = ""
            if fleet and dev == DEV_PHONE:
                note = " <span class=warn>%s</span>" % e(OTA_WORDS["dev phone"])
            if ACTIVE_OTA is None:   # while any OTA publishes, a press would be refused as busy
                b.append("<p><button onclick=\"run('/api/release/%s/ota/%s/publish')\">%s</button>%s</p>" % (
                    bn, dev, e(label), note))
    b.append("</div>")
    return "".join(b)



# ---- the canary passed (§9.2 step 6, §9.5 slice 8 part 1, NWP-20261225-22) ------------------------------------------
#
# The maintainer records the canary's smoke pass on the page. The Desk writes editions/endospore/canary-pass/<version>
# in its own checkout (repo(), the linked worktree at the release's commit, §9.3 "The checkout"), the same three lines
# the operator wrote by hand before: canary-guard.sh reads that file at the fleet publish. The file stays untracked;
# the bump PR (§9.5 slice 13) commits it and then removes the checkout's copy. The version comes from the canary's
# SIGNED target-files, never from the request. An existing pass is never overwritten.

# ## New words (NWP-20261225-22): every word the canary-passed form adds to the page, its replies and its record.
PASS_FORM_WORDS = {
    "heading": "The canary passed",
    "help": ("When the canary's smoke test passes, record it here. The Desk writes the canary-pass file for the "
             "release's version in its checkout. canary-guard.sh reads that file when the fleet publishes."),
    "build label": "The canary's build number",
    "date label": "The day the smoke test passed (UTC)",
    "button": "Record the canary's smoke pass",
    "recording": "The Desk records the canary's smoke pass.",
    "recorded": "The canary's smoke pass is recorded for %s:",
    "waiting": "Waiting for the maintainer to record the canary's smoke pass.",
    "after publish": "The form opens after the canary's OTA is published.",
    "bad request": "Type the build number (10 digits) and the date as YYYY-MM-DD.",
    "busy": "The Desk is busy with another task. Try again later.",
    "not published": "The canary's OTA is not published. Step 5 comes before step 6. Nothing was written.",
    "build": "The build number is not this release's build number. Nothing was written.",
    "version": "The canary's signed build cannot be read, or its version is not N.N.N. Nothing was written.",
    "published utc": "The canary's OTA record has no publish time. Nothing was written.",
    "future": "The date is after today (UTC). Nothing was written.",
    "before publish": "The date is before the day the canary's OTA was published (UTC). Nothing was written.",
    "head": "The Desk's checkout is not at the release's commit. Put the checkout first. Nothing was written.",
    "no dir": "The Desk's checkout has no editions/endospore/canary-pass directory. Nothing was written.",
    "different": "a different pass is already recorded for %s",
    "error": "The Desk could not write the canary-pass file. Ask the maintainer.",
    "already recorded": "already recorded",
    "network": "The Desk did not answer. Reload this page before you try again.",
}
PASS_DATE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")


def pass_date(v):
    """-> the datetime.date of v when v is exactly YYYY-MM-DD and a real day, else None. No other spelling."""
    if not isinstance(v, str) or not PASS_DATE_RE.fullmatch(v):
        return None
    try:
        d = datetime.date.fromisoformat(v)
    except ValueError:
        return None
    return d if d.isoformat() == v else None


def pass_bytes(canary, build, date):
    """The three lines canary-guard.sh reads (editions/endospore/canary-pass/README)."""
    return ("canary %s\nbuild %s\nsmoke pass %s\n" % (canary, build, date)).encode("ascii")


def pass_record_path(bn):
    return sub("results", bn, "canary-pass.json")


def read_pass(path):
    """-> the bytes of the regular file at path (never through a symlink), at most PASS_FILE_MAX + 1, or None."""
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            return None
        return os.read(fd, PASS_FILE_MAX + 1)
    except OSError:
        return None
    finally:
        os.close(fd)


def write_pass(path, data):
    """Create path with data, mode 0644, only when no file is there. -> "recorded", or "already recorded" when the
    same bytes are there. Raises Refused when anything else is there: it is never overwritten."""
    try:
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644)
    except FileExistsError:
        if read_pass(path) == data:
            return "already recorded"
        raise Refused(PASS_FORM_WORDS["different"] % os.path.basename(path))
    try:
        try:
            os.fchmod(fd, 0o644)   # a repo file the bump PR commits, whatever the Desk's umask
            view = memoryview(data)
            while view:
                view = view[os.write(fd, view):]
            os.fsync(fd)
        finally:
            os.close(fd)
    except BaseException:
        os.unlink(path)   # only the file this call created: a half-written pass is never a pass
        raise
    return "recorded"


def pass_step(rec, req, res):
    """The canary pass, under CHILD_LOCK. req is the checked body {build, date}. Fills res; raises Refused."""
    bn = rec["bn"]
    canary = release_canary(rec)
    res["canary"] = canary
    st = load_ota(bn, canary)
    if st.get("result") != "published":
        raise Refused(PASS_FORM_WORDS["not published"])
    if req["build"] != bn:
        raise Refused(PASS_FORM_WORDS["build"])
    try:
        version = read_artifact(bn, canary)[0]
    except (OSError, KeyError, ValueError, EOFError, RuntimeError, zipfile.BadZipFile):
        version = ""
    if not isinstance(version, str) or not SBOM_VERSION_RE.fullmatch(version):
        raise Refused(PASS_FORM_WORDS["version"])
    res["version"] = version
    published = parse_utc(st.get("published_utc"))
    if published is None:
        raise Refused(PASS_FORM_WORDS["published utc"])
    day = pass_date(req["date"])
    if day > datetime.datetime.now(datetime.timezone.utc).date():
        raise Refused(PASS_FORM_WORDS["future"])
    if day < published.date():
        raise Refused(PASS_FORM_WORDS["before publish"])
    head = git_out("rev-parse", "HEAD")
    if head is None or head.strip() != rec["commit"]:
        raise Refused(PASS_FORM_WORDS["head"])
    d = os.path.join(repo(), PASS_DIR)
    if os.path.islink(d.rstrip("/")) or not os.path.isdir(d):
        raise Refused(PASS_FORM_WORDS["no dir"])
    res["result"] = write_pass(os.path.join(d, version), pass_bytes(canary, bn, req["date"]))


def record_pass(login, rec, req):
    """POST /api/release/<BN>/canary-pass after the gate and the body check. -> (status, reply). Holds CHILD_LOCK
    throughout, taken without waiting: it starts git, and one child at a time runs on the Desk (§4.2). A refusal
    writes no file: only a pass that is written, or found the same, is recorded in results/<BN>/canary-pass.json."""
    bn = rec["bn"]
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "canary-pass", bn, "-", "busy")
        return 409, {"error": "busy", "reason": PASS_FORM_WORDS["busy"]}
    res = {"result": "refused", "version": "", "canary": "-"}
    try:
        try:
            pass_step(rec, req, res)
        except Refused as r:
            res["result"], res["reason"] = "refused", r.reason
        except OSError:
            res["result"], res["reason"] = "refused", PASS_FORM_WORDS["error"]
        if res["result"] != "refused":
            write_atomic(pass_record_path(bn), (json.dumps({
                "result": res["result"], "version": res["version"], "canary": res["canary"], "build": req["build"],
                "date": req["date"], "utc": utc_now(), "login": login}, indent=1) + "\n").encode("utf-8"))
        log_action(login, "canary-pass", bn, res["canary"], res["result"])
    finally:
        CHILD_LOCK.release()
    if res["result"] == "refused":
        return 409, {"result": "refused", "reason": res["reason"]}
    return 200, {"result": res["result"], "version": res["version"]}


def recorded_pass(bn, canary):
    """The page's read: (version, the pass file's text) from the Desk's checkout, or None. No child, no lock."""
    try:
        signed = read_artifact(bn, canary)[0]
    except (OSError, KeyError, ValueError, EOFError, RuntimeError, zipfile.BadZipFile):
        return None
    if not SBOM_VERSION_RE.fullmatch(signed):
        return None
    data = read_pass(os.path.join(repo(), PASS_DIR, signed))
    if data is None or len(data) > PASS_FILE_MAX:
        return None
    return signed, data.decode("utf-8", "replace")


def pass_section(rec, login):
    """§9.2 step 6, after the canary's OTA. Every login sees the recorded pass, or the waiting line; the maintainer
    sees the form once the canary's OTA record is published. It starts no child and takes no lock."""
    bn = rec["bn"]
    e = html.escape
    b = ["<h2>%s</h2>" % e(PASS_FORM_WORDS["heading"])]
    try:
        canary = release_canary(rec)
    except Refused as r:
        b.append("<p class=fail>%s</p>" % e(r.reason))
        return "".join(b)
    got = recorded_pass(bn, canary)
    if got is not None:
        b.append("<p class=ok>%s</p><pre id=cp-lines>%s</pre>" % (e(PASS_FORM_WORDS["recorded"] % got[0]),
                                                                   e(got[1])))
        return "".join(b)
    b.append("<p>%s</p>" % e(PASS_FORM_WORDS["waiting"]))
    published = load_ota(bn, canary).get("result") == "published"
    form = is_maintainer(login) and published
    if not form:
        if is_maintainer(login):
            b.append("<p class=small>%s</p>" % e(PASS_FORM_WORDS["after publish"]))
        return "".join(b)
    b.append("<p class=small>%s</p><form id=cpf onsubmit=\"return false\"><table>"
             "<tr><td><label for=cp-build>%s</label></td><td><input id=cp-build inputmode=numeric maxlength=10 "
             "size=12 autocomplete=off value=\"%s\"></td></tr>"
             "<tr><td><label for=cp-date>%s</label></td><td><input id=cp-date type=date autocomplete=off value=\"\">"
             "</td></tr></table><button type=button onclick=\"cpass()\">%s</button></form><p id=cp-msg></p>"
             "<script>var CP=%s;\nfunction cpass(){var b=document.querySelectorAll('#cpf button');"
             "for(var i=0;i<b.length;i++)b[i].disabled=true;var m=document.getElementById('cp-msg');"
             "m.textContent=CP['recording'];var q={build:document.getElementById('cp-build').value.trim(),"
             "date:document.getElementById('cp-date').value.trim()};"
             "fetch('/api'+location.pathname+'/canary-pass',{method:'POST',headers:{'Content-Type':"
             "'application/json'},body:JSON.stringify(q)}).then(function(r){return r.json().then(function(j){"
             "if(r.status==200){location.reload();return;}m.textContent=j.reason||j.error;"
             "for(var i=0;i<b.length;i++)b[i].disabled=false;});}).catch(function(){m.textContent=CP['network'];"
             "for(var i=0;i<b.length;i++)b[i].disabled=false;});}</script>" % (
                 e(PASS_FORM_WORDS["help"]), e(PASS_FORM_WORDS["build label"]), bn, e(PASS_FORM_WORDS["date label"]),
                 e(PASS_FORM_WORDS["button"]), json.dumps(PASS_FORM_WORDS).replace("<", "\\u003c")))
    return "".join(b)

# ---- the installer (§9.2 step 8, §9.5 slice 10, NWP-20261225-24) ---------------------------------------------------
#
# The Desk publishes each device's installer to the beta storefront box through the publish-only forced command of
# nowhere-cloud deploy/nowhere-publish-installer-shell (§9.3 "A path to the storefront box", option (a); nowhere-cloud
# deploy/installer-deploy.md §3c). The remote command is `publish-installer endospore <dev> <m> <s> <z|->` and stdin
# carries the manifest, the .sig and the zip, exactly those byte counts. A dl-hosted release sends no zip (`-`).
# The key file is NOWHERE_DESK_INSTALLER_KEY: only ssh opens it, never the Desk. `-F /dev/null` keeps a user ssh config
# (SendEnv, another key, another host) out of the command. FORCE=1 is not on the Desk (§9.4): no argv carries it, and
# the wrapper gives the publisher PATH and LANG only.

INSTALLER_TIMEOUT = 3600        # one publish, the zip included; then the ssh child's process group is killed
INSTALLER_CHUNK = 1 << 20       # the zip is written to ssh's stdin in reads of at most this many bytes
INSTALLER_OUT_MAX = 1 << 20     # the last bytes of the child's output that the Desk keeps
INSTALLER_SSH_RE = re.compile(r"root@[a-z0-9.-]+")
INSTALLER_SAME_VERSION = "is already published with a different zip"
ACTIVE_INSTALLER = None         # (BN, device) of the installer session that runs; written only under CHILD_LOCK

INSTALLER_WORDS = {
    "heading": "Publish the installer",
    "no ssh": ("NOWHERE_DESK_INSTALLER_SSH is not root@<host> (the host in lowercase letters, digits, dots and "
               "hyphens). Set it in the Desk's env file and restart the Desk. Nothing can be published from here."),
    "no key": ("NOWHERE_DESK_INSTALLER_KEY does not name a file. Set it in the Desk's env file and restart the "
               "Desk. Nothing can be published from here."),
    "sig": "The installer manifest has no placed .sig. Place the .sig first.",
    "sig unreadable": "The placed .sig cannot be read, or it is too large.",
    "manifest": "The installer manifest cannot be read.",
    "handout": "The installer manifest is not the one the Desk gave out for signing. Ask the maintainer.",
    "fields": "The installer manifest's version, image size or image sha256 cannot be read.",
    "version": "The signed build's version is not the manifest's version %s. Ask the maintainer.",
    "canary ota": "%s is the canary. Its installer waits for its OTA, published on this Desk.",
    "fleet": "This device waits for the canary pass of %s (canary-pass/%s).",
    "url": "The manifest's image URL is not a dl URL or a storefront path of this device. Ask the maintainer.",
    "pin": "The webfactory zip does not match the size and sha256 in the signed manifest.",
    "published": "The installer is published. The Desk never publishes it again.",
    "button": "Publish the installer",
    "retry": "Retry the publish",
    "running": "The Desk is publishing an installer. This page reloads every 10 seconds.",
    "result running": "Running",
    "result published": "Published",
    "result refused": "The storefront refused. Nothing was published.",
    "result failed": "The publish failed. Read Details.",
    "result error": "The run ended without a result. Ask the maintainer.",
    "rc 100": ("The storefront refused the command: its forced command is not installed, or it is not this "
               "version. Ask Chester (nowhere-cloud deploy/installer-deploy.md §3c)."),
    "rc 101": "The storefront received less or more than the Desk declared. Retry.",
    "rc 102": "Another publish runs on the storefront. Retry later.",
    "rc 255": "ssh could not connect to the storefront, or the storefront's host key is unknown. Ask the maintainer.",
    "same version": ("This version is already published with a different zip. Rebuild under a new build number. "
                     "FORCE=1 is not on the Desk."),
    "refuse other": "publish-installer.sh refused. Read Details.",
    "no ok line": "The run ended without the publisher's OK line. Nothing is taken as published. Read Details.",
    "send": "The Desk could not send every byte to ssh. Retry.",
    "timeout": "The publish ran past 1 hour. The Desk stopped it.",
    "start": "The Desk could not start ssh.",
}


def installer_settings():
    """-> (root@<host>, key path) from the Desk's env file. Raises Refused when either is missing. The key is a file
    the Desk only names on ssh's argv: it never opens it."""
    target = os.environ.get("NOWHERE_DESK_INSTALLER_SSH") or ""
    if not INSTALLER_SSH_RE.fullmatch(target):
        raise Refused(INSTALLER_WORDS["no ssh"])
    key = os.environ.get("NOWHERE_DESK_INSTALLER_KEY") or ""
    if not key or not os.path.isfile(key):
        raise Refused(INSTALLER_WORDS["no key"])
    return target, key


def installer_path(bn, dev):
    return sub("results", bn, "installer-%s.json" % dev)


def installer_out_path(bn, dev):
    return sub("results", bn, "installer-%s.out" % dev)


def load_installer(bn, dev):
    """results/<BN>/installer-<dev>.json, or {}. A "running" record with no live session for it reads as "error"."""
    r = read_json(os.path.join(state_dir(), "results", bn, "installer-%s.json" % dev))
    if not isinstance(r, dict):
        return {}
    if r.get("result") == "running" and ACTIVE_INSTALLER != (bn, dev):
        r["result"] = "error"
    return r


def save_installer(bn, dev, st):
    write_atomic(installer_path(bn, dev), (json.dumps(st, indent=1) + "\n").encode("utf-8"))


def installer_check(rec, dev, locked=False, quick=False):
    """The checks of §9.4 checks 4 and 5 before an installer leaves the Desk. -> (version, manifest bytes, .sig bytes,
    zip path or None for a dl release). Raises Refused. A dl release also waits for its webfactory on R2 (r2_uploaded,
    NWP-20261227-20); a storefront release does not. `locked`: the caller holds CHILD_LOCK (canary_pass then runs
    its git lookup without taking it). `quick`: the page's view, which compares the zip's size and skips its sha256;
    every POST runs the full check."""
    bn = rec["bn"]
    if not sig_placed(bn, dev):
        raise Refused(INSTALLER_WORDS["sig"])
    sig = read_bytes(sig_path(bn, dev), SIG_MAX)
    if not sig or len(sig) > SIG_MAX:
        raise Refused(INSTALLER_WORDS["sig unreadable"])
    data = read_manifest(bn, dev)
    if data is None:
        raise Refused(INSTALLER_WORDS["manifest"])
    try:
        check_handout(bn, dev, data)
        version, size, sha = manifest_fields(data)
    except Refused as r:
        raise Refused(INSTALLER_WORDS["fields" if r.reason == "manifest fields unreadable" else "handout"])
    try:
        built = read_artifact(bn, dev)[0]
    except (OSError, KeyError, ValueError, EOFError, RuntimeError, zipfile.BadZipFile):
        built = ""
    if built != version:
        raise Refused(INSTALLER_WORDS["version"] % version)
    canary = release_canary(rec)
    if dev == canary:
        if load_ota(bn, dev).get("result") != "published":
            raise Refused(INSTALLER_WORDS["canary ota"] % dev)
    elif not canary_pass(version, locked):
        raise Refused(INSTALLER_WORDS["fleet"] % (version, version))
    url = json.loads(data.decode("utf-8"))["images"][0].get("url")
    if dl_url_ok(dev, url):
        zp = None
    elif image_path_ok(dev, url):
        zp = webfactory_path(bn, dev)
    else:
        raise Refused(INSTALLER_WORDS["url"])
    if zp is not None and size < 1:
        raise Refused(INSTALLER_WORDS["pin"])
    try:
        if quick:
            if os.stat(webfactory_path(bn, dev)).st_size != size:
                raise Refused("")
        else:
            check_webfactory(bn, dev, size, sha)
    except (Refused, OSError):
        raise Refused(INSTALLER_WORDS["pin"])
    if zp is None and not r2_uploaded(bn, version, dev):
        raise Refused(R2_WORDS["not yet"])   # publish-installer.sh refuses a dl manifest until its zip is on R2
    if load_installer(bn, dev).get("result") == "published":
        raise Refused(INSTALLER_WORDS["published"])
    return version, data, sig, zp


def installer_local(rec, dev):
    """The full predicate without the lock (its canary-pass lookup takes CHILD_LOCK without waiting, or reads an earlier
    lookup). -> (version, manifest bytes, .sig bytes, zip path or None). Raises Refused."""
    return installer_check(rec, dev)


def installer_argv(target, key, dev, m, s, z):
    """The one ssh command line. z is the zip's byte count, or None for a dl release (`-`)."""
    return ["ssh", "-F", "/dev/null", "-i", key, "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=30", "-T", target,
            "publish-installer endospore %s %d %d %s" % (dev, m, s, "-" if z is None else "%d" % z)]


def fd_sha256(fd):
    h = hashlib.sha256()
    while True:
        b = os.read(fd, INSTALLER_CHUNK)
        if not b:
            return h.hexdigest()
        h.update(b)


def write_all(fd, data):
    view = memoryview(data)
    while view:
        view = view[os.write(fd, view):]


def run_installer(argv, env, parts, zfd, zsize, timeout):
    """ssh in its own process group. A writer thread sends the parts, then zsize bytes of zfd in INSTALLER_CHUNK reads,
    then closes stdin; this thread reads stdout and stderr together, so a full pipe on either side never deadlocks.
    -> (rc, text, send error). rc -9: it ran past timeout and its group was killed."""
    try:
        p = subprocess.Popen(argv, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, start_new_session=True)
    except OSError:
        return 127, "", INSTALLER_WORDS["start"]
    err = []

    def writer():
        out = p.stdin.fileno()
        try:
            for b in parts:
                write_all(out, b)
            left = zsize if zfd is not None else 0
            while left > 0:
                b = os.read(zfd, min(INSTALLER_CHUNK, left))
                if not b:
                    err.append("short")
                    break
                write_all(out, b)
                left -= len(b)
        except OSError:
            err.append("pipe")
        finally:
            try:
                p.stdin.close()
            except OSError:
                pass

    w = threading.Thread(target=writer, daemon=True)
    w.start()
    buf = bytearray()
    rfd = p.stdout.fileno()
    deadline = time.monotonic() + timeout
    killed = False
    try:
        while True:
            left = deadline - time.monotonic()
            if left <= 0 and not killed:
                stop_group(p, signal.SIGKILL)
                killed, deadline = True, time.monotonic() + 30
                continue
            if left <= 0:
                break   # killed and still no EOF after 30 s: the output stops here
            if not select.select([rfd], [], [], min(left, 1.0))[0]:
                continue
            b = os.read(rfd, 65536)
            if not b:
                break
            buf += b
            if len(buf) > INSTALLER_OUT_MAX:
                del buf[:len(buf) - INSTALLER_OUT_MAX]
    finally:
        try:
            p.wait(timeout=max(deadline - time.monotonic(), 0.1))
        except subprocess.TimeoutExpired:
            stop_group(p, signal.SIGKILL)
            killed = True
            p.wait()
        p.stdout.close()
        w.join(30)
    if w.is_alive() and not err:
        err.append("writer")
    return (-9 if killed else p.returncode), buf.decode("utf-8", "replace"), (INSTALLER_WORDS["send"] if err else None)


def parse_installer(rc, text, dev, bn, send_err=None):
    """The forced command's output -> {result, lines, refusal, raw, rc}. "published" only on rc 0 AND the publisher's
    exact OK line for this device and this build, and every byte sent."""
    ok = "publish: OK -- endospore/%s build %s is live and verified at the origin" % (dev, bn)
    lines, first, hit = [], "", False
    for ln in text.splitlines():
        s = ln.rstrip()
        if s.startswith("publish: "):
            lines.append(s)
            first = first or s
            hit = hit or s == ok
        elif s.startswith("  image ") or s.startswith("  served "):
            lines.append(s)
    res = {"lines": lines, "rc": rc}
    if rc == 0 and hit and send_err is None:
        res["result"] = "published"
        return res
    if rc in (100, 101, 102, 255):
        res["result"] = "refused" if rc in (100, 102) else "failed"
        res["refusal"] = INSTALLER_WORDS["rc %d" % rc]
    elif INSTALLER_SAME_VERSION in text:
        res["result"], res["refusal"] = "refused", INSTALLER_WORDS["same version"]
    elif rc == -9:
        res["result"], res["refusal"] = "failed", INSTALLER_WORDS["timeout"]
    elif send_err is not None:
        res["result"], res["refusal"] = "failed", send_err
    elif rc != 0 and "upload it first" in text:
        res["result"], res["refusal"] = "refused", R2_WORDS["not yet"]
    elif rc != 0 and first:
        res["result"], res["refusal"] = "refused", INSTALLER_WORDS["refuse other"]
    elif rc == 0:
        res["result"], res["refusal"] = "failed", INSTALLER_WORDS["no ok line"]
    else:
        res["result"] = "failed"
    if first and res["result"] != "published":
        res["raw"] = first
    return res


def installer_session(login, rec, dev, target, key, data, sig, zp, st):
    """The publish thread. It holds CHILD_LOCK, taken by begin_installer, and releases it LAST, after the record is
    written. The zip is opened ONCE: its fstat size and its sha256 are checked on that fd, which is then rewound and
    sent, so the bytes sent are the bytes checked."""
    global ACTIVE_INSTALLER
    bn = rec["bn"]
    text, zfd = "", None
    try:
        _, size, sha = manifest_fields(data)
        if zp is not None:
            zfd = os.open(zp, os.O_RDONLY)
            if os.fstat(zfd).st_size != size or fd_sha256(zfd) != sha:
                raise Refused(INSTALLER_WORDS["pin"])
            os.lseek(zfd, 0, os.SEEK_SET)
        argv = installer_argv(target, key, dev, len(data), len(sig), size if zp is not None else None)
        rc, text, send_err = run_installer(argv, child_env(), (data, sig), zfd, size, INSTALLER_TIMEOUT)
        st.update(parse_installer(rc, text, dev, bn, send_err))
        if st["result"] == "published":
            st["published_utc"] = utc_now()
    except Refused as r:
        st["result"], st["refusal"] = "refused", r.reason
    except Exception:  # noqa: BLE001 -- recorded as one fixed result; no exception text is kept
        st["result"] = "error"
    finally:
        try:
            if zfd is not None:
                os.close(zfd)
            write_atomic(installer_out_path(bn, dev), text.encode("utf-8"))
            st["ended_utc"] = utc_now()
            save_installer(bn, dev, st)
            log_action(login, "installer-publish", bn, dev, st["result"])
        finally:
            ACTIVE_INSTALLER = None
            CHILD_LOCK.release()


def begin_installer(login, rec, dev):
    """POST /api/release/<BN>/installer/<dev>/publish. -> (status, reply). The settings and the checks, then CHILD_LOCK
    without waiting, then every check again under the lock, then the session thread."""
    global ACTIVE_INSTALLER
    bn = rec["bn"]
    try:
        installer_settings()
        installer_local(rec, dev)
    except Refused as r:
        log_action(login, "installer-publish", bn, dev, "refused")
        return 409, {"error": r.reason}
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "installer-publish", bn, dev, "busy")
        return 409, {"error": "busy"}
    try:
        try:
            target, key = installer_settings()
            version, data, sig, zp = installer_check(rec, dev, locked=True)
        except Refused as r:
            CHILD_LOCK.release()
            log_action(login, "installer-publish", bn, dev, "refused")
            return 409, {"error": r.reason}
        ACTIVE_INSTALLER = (bn, dev)
        st = {"result": "running", "login": login, "device": dev, "version": version,
              "hosted": "storefront" if zp is not None else "dl", "started_utc": utc_now(), "ended_utc": None}
        save_installer(bn, dev, st)
        log_action(login, "installer-publish", bn, dev, "started")
        threading.Thread(target=installer_session, args=(login, rec, dev, target, key, data, sig, zp, st),
                         daemon=True).start()
    except BaseException:
        ACTIVE_INSTALLER = None
        CHILD_LOCK.release()
        raise
    return 202, {"result": "started"}


def installer_section(rec):
    """§9.2 step 8, after the OTA sections and before Public checks: per device its state, the gate it waits on, and
    its button. It starts no child: installer_check(quick=True) only."""
    bn = rec["bn"]
    e = html.escape
    b = ["<h2>%s</h2>" % e(INSTALLER_WORDS["heading"])]
    try:
        installer_settings()
    except Refused as r:
        b.append("<p class=fail>%s</p>" % e(r.reason))
        return "".join(b)
    if (ACTIVE_INSTALLER or ("",))[0] == bn:
        b.append("<p>%s</p>" % e(INSTALLER_WORDS["running"]))
    b.append("<table>")
    for dev in release_devices(rec):
        st = load_installer(bn, dev)
        res = st.get("result")
        cell = []
        if st:
            times = "started %s, ended %s, took %s" % (st.get("started_utc") or "-", st.get("ended_utc") or "-",
                                                       took(st.get("started_utc"), st.get("ended_utc")) or "-")
            cell.append("<b class=%s>%s</b> <span class=small>%s</span>" % (
                "ok" if res == "published" else "fail", e(INSTALLER_WORDS.get("result " + str(res), str(res))),
                e(times)))
            for ln in st.get("lines") or []:
                cell.append("<div class=small>%s</div>" % e(str(ln)))
            if st.get("refusal"):
                cell.append("<div class=fail>%s</div>" % e(str(st["refusal"])))
            if os.path.exists(os.path.join(state_dir(), "results", bn, "installer-%s.out" % dev)):
                cell.append("<div><a href=\"/release/%s/details/installer-%s\">Details</a></div>" % (bn, dev))
        if res not in ("published", "running"):
            try:
                installer_check(rec, dev, quick=True)
                label = INSTALLER_WORDS["retry"] if res in ("refused", "failed", "error") else INSTALLER_WORDS["button"]
                cell.append("<button onclick=\"run('/api/release/%s/installer/%s/publish')\">%s</button>" % (
                    bn, dev, e(label)))
            except Refused as r:
                cell.append("<div class=small>%s</div>" % e(r.reason))
        b.append("<tr><td>%s</td><td>%s</td></tr>" % (e(dev), "".join(cell)))
    b.append("</table>")
    return "".join(b)


# ---- the marker bump PR (§9.2 step 11, §9.5 slice 13, NWP-20261224-16) ----------------------------------------------
#
# Runbook §8: right after a release, a PR raises MARKER_PATH to the next version and commits the release's
# canary-pass file. The Desk suggests the work ID and shows the branch and the title it gives; the maintainer keeps or
# edits it (§9.6 Q10, NWP-20270107-05). The Desk opens the PR through the Gitea API with the bot
# account's token from its env file (§9.3 "A Gitea token, for step 11", option (b): write to nowhere-phone only, no
# merge to main). The Desk writes the branch with ONE contents-API commit and never runs `git push`: a push would put
# the token on a child's argv or in its environment. child_env() strips GITEA_TOKEN_NAME, and only gitea_call() reads
# it. A branch that exists is reused only when it holds exactly the two files; it is never forced.

GITEA_TOKEN_NAME = "NOWHERE_DESK_GITEA_TOKEN"
GITEA_API_RE = re.compile(r"(https://[a-z0-9.-]+(:[0-9]{1,5})?|http://127\.0\.0\.1:[0-9]{1,5})(/[A-Za-z0-9._~-]+)*"
                          r"/api/v1")   # http only for 127.0.0.1, which the tests use
GITEA_REPO_RE = re.compile(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}")
GITEA_PATH_RE = re.compile(r"/[A-Za-z0-9._~/-]*(\?[A-Za-z0-9._~=&-]*)?")
GITEA_TIMEOUT = 30
GITEA_MAX = 4 << 20             # bytes of one API answer; a longer one reads as no answer
GITEA_PR_PAGES = 10             # open PRs, 50 a page
WORK_ID_RE = re.compile(r"NWP-[0-9]{8}-[0-9]{2}")
PASS_DIR = "editions/endospore/canary-pass/"
PASS_FILE_MAX = 4096

# ## New words (NWP-20261224-16): every word the bump PR adds to the page, its replies, its record and its PR.
BUMP_WORDS = {
    "heading": "The marker bump PR",
    "field": "Work ID",
    "open": "Open the bump PR",
    # the suggestion (NWP-20270107-05); its other refusal is DESK_WORDS["suggest read"], which the page's script has
    "suggest": "Suggest a work ID",
    "branch line": "Branch:",
    "title line": "PR title:",
    "suggest none": "No work ID of today is free. Type the work ID.",
    "hidden": "The bump PR opens when the checks of the source and images step hold.",
    "maintainer only": "Only the maintainer opens the bump PR.",
    "bad request": "Type the work ID, for example NWP-20261224-16.",
    "settings": ("The Gitea settings in the Desk's env file are missing or wrong: NOWHERE_DESK_GITEA_API, "
                 "NOWHERE_DESK_GITEA_REPO and NOWHERE_DESK_GITEA_TOKEN. Ask the maintainer."),
    "fetch": "git fetch failed. Nothing was written.",
    "marker": "The OTA marker on origin/main cannot be read. Nothing was written.",
    "already bumped": "already bumped: %s",
    "lower": ("The OTA marker on origin/main is %s, lower than %s, the version of the signed build. "
              "Nothing was written."),
    "pass": "The canary-pass file for %s cannot be read. Nothing was written.",
    "other content": "a branch of that name holds other content",
    "api": "The Gitea API did not give the expected answer. Try again later.",
    "error": "The bump ended without a result. Ask the maintainer.",
    "opened": "The bump PR is open:",
    "reused": "The bump PR was already open:",
    "no link": "The PR exists, but its address is not on the Gitea host. Look for the branch on Gitea.",
    "pass removed": "The Desk removed the untracked canary-pass file from the checkout.",
    "pass kept": "The canary-pass file is tracked in the checkout. The Desk did not touch it.",
    "step 10": "Step 10, beside this PR (runbook §8b and §8c):",
    "it worked": "It worked: %s",
    "not run": "Not run yet: %s",
    "source": "the source push (runbook §8b)",
    "images": "the images push (runbook §8c)",
    "canary": "The canary pass, %s:",
    "opened by": "The Release Desk opened this PR for release %s.",
    "worklog": "The worklog row is the assistant's (docs/release-desk.md §9.6 Q10).",
    "why api": ("The Desk made this branch through the Gitea contents API, not with a git push. "
                "A git push gives the bot's token to a child process, on its argv or in its environment. "
                "Through the API, only the Desk itself holds the token."),
}


def gitea_settings():
    """-> (API base, owner/name) when all three settings are present and well formed, else None. The token is checked
    for shape only: it is never returned, and only gitea_call() reads it."""
    api = os.environ.get("NOWHERE_DESK_GITEA_API") or ""
    name = os.environ.get("NOWHERE_DESK_GITEA_REPO") or ""
    if (GITEA_API_RE.fullmatch(api) is None or GITEA_REPO_RE.fullmatch(name) is None
            or TOKEN_RE.fullmatch(os.environ.get(GITEA_TOKEN_NAME) or "") is None):
        return None
    return api, name


def gitea_call(method, path, body):
    """One call to the Gitea API at NOWHERE_DESK_GITEA_API; tests replace it. path is relative to the API base.
    -> (status, the answer's JSON or None). Header `Authorization: token <t>`, no proxy, no redirect followed (a 3xx
    comes back as its status), at most GITEA_TIMEOUT seconds and GITEA_MAX bytes. Raises Refused with fixed words when
    there is no answer: never the exception's text or the answer's body."""
    cfg = gitea_settings()
    if cfg is None or GITEA_PATH_RE.fullmatch(path) is None or ".." in path:
        raise Refused(BUMP_WORDS["settings"])
    data = None if body is None else json.dumps(body).encode("utf-8")
    req = urllib.request.Request(cfg[0] + path, data=data, method=method, headers={
        "User-Agent": "nowhere-release-desk", "Accept": "application/json",
        "Authorization": "token " + os.environ.get(GITEA_TOKEN_NAME, "")})
    if data is not None:
        req.add_header("Content-Type", "application/json")
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    status, raw = None, b""
    try:
        try:
            r = opener.open(req, timeout=GITEA_TIMEOUT)
        except urllib.error.HTTPError as ex:
            r = ex
        try:
            status = r.code
            raw = (r.read(GITEA_MAX + 1) or b"") if r.fp is not None else b""
        finally:
            r.close()
    except Exception:  # noqa: BLE001 -- no answer is one fixed refusal; no exception text is kept
        status = None
    finally:
        req = None   # the Request holds the token header
    if status is None or len(raw) > GITEA_MAX:
        raise Refused(BUMP_WORDS["api"])
    try:
        return status, (json.loads(raw.decode("utf-8")) if raw else None)
    except (ValueError, UnicodeDecodeError):
        return status, None


def bump_path(bn):
    return sub("results", bn, "bump.json")


def vtuple(v):
    return tuple(int(x) for x in v.split("."))


def pr_url_ok(url, api):
    """True when url is an http(s) address on the API base's own origin (scheme, host and port), with no user part."""
    if not isinstance(url, str) or len(url) > 512 or re.search(r"[\x00-\x20\x7f\"'<>\\]", url):
        return False
    try:
        a, u = urlsplit(api), urlsplit(url)
        return ((u.scheme, u.hostname, u.port) == (a.scheme, a.hostname, a.port) and u.username is None
                and u.password is None)
    except ValueError:
        return False


def branch_file(name, branch, path):
    """-> the bytes of path on branch, or None when the branch has no such file. Raises Refused."""
    st, obj = gitea_call("GET", "/repos/%s/contents/%s?ref=%s" % (name, path, branch), None)
    if st == 404:
        return None
    try:
        if st == 200 and obj.get("encoding") == "base64":
            return base64.b64decode(obj["content"])
    except (AttributeError, KeyError, TypeError, ValueError):
        pass
    raise Refused(BUMP_WORDS["api"])


def branch_holds(name, branch, files):
    """-> True when the branch exists and holds exactly these bytes at these paths, False when it does not exist.
    Raises Refused when it exists with other content (it is never forced) or when the API does not answer."""
    st, _ = gitea_call("GET", "/repos/%s/branches/%s" % (name, branch), None)
    if st == 404:
        return False
    if st != 200:
        raise Refused(BUMP_WORDS["api"])
    for path, data in files.items():
        if branch_file(name, branch, path) != data:
            raise Refused(BUMP_WORDS["other content"])
    return True


def find_pr(name, branch):
    """-> the open PR whose head is branch and whose base is main, or None. Raises Refused."""
    for page_n in range(1, GITEA_PR_PAGES + 1):
        st, rows = gitea_call("GET", "/repos/%s/pulls?state=open&limit=50&page=%d" % (name, page_n), None)
        if st != 200 or not isinstance(rows, list):
            raise Refused(BUMP_WORDS["api"])
        for p in rows:
            try:
                if p["head"]["ref"] == branch and p["base"]["ref"] == "main":
                    return p
            except (KeyError, TypeError):
                raise Refused(BUMP_WORDS["api"])
        if len(rows) < 50:
            return None
    raise Refused(BUMP_WORDS["api"])


def bump_body(bn, version, pass_rel, pass_bytes):
    """Runbook §8's description: step 10's It-worked lines (or which half has not run), the pass file's lines, why the
    branch came through the contents API and not a git push, and Q10's sentence. Only a push half that succeeded
    counts; a dry run never does."""
    push = load_pub(bn).get("push") or {}
    out = [BUMP_WORDS["opened by"] % bn, "", BUMP_WORDS["step 10"], ""]
    for half in ("source", "images"):
        h = push.get(half) if isinstance(push.get(half), dict) else {}
        line = h.get("line") if h.get("ok") is True and isinstance(h.get("line"), str) else ""
        out.append("- " + (BUMP_WORDS["it worked"] % line if line else BUMP_WORDS["not run"] % BUMP_WORDS[half]))
    out += ["", BUMP_WORDS["canary"] % ("`%s`" % pass_rel), ""]
    out += ["    " + l for l in pass_bytes.decode("utf-8", "replace").splitlines()]
    out += ["", BUMP_WORDS["why api"], "", BUMP_WORDS["worklog"]]
    return "\n".join(out) + "\n"


def tracked_rc(rel):
    """`git ls-files --error-unmatch` of rel in the checkout: 0 tracked, 1 untracked, anything else (or None)
    unknown."""
    try:
        p = subprocess.run(["git", "-C", repo(), "ls-files", "--error-unmatch", "--", rel], stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=child_env(), timeout=GIT_TIMEOUT)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return p.returncode


def drop_pass(rel):
    """After the PR exists: remove the checkout's pass file only when git says it is untracked. -> "removed", "kept"
    or "" (no file). A tracked file, or an unknown answer, keeps it."""
    p = os.path.join(repo(), rel)
    if not os.path.isfile(p):
        return ""
    rc = tracked_rc(rel)
    if rc == 1:
        os.unlink(p)
        return "removed"
    return "kept"


def bump_names(work_id, version):
    """-> (the next version, the branch, the PR's title) of the bump after version. With work_id "" the last two are the
    tails the page puts after the typed work ID, so the page and the PR follow one rule."""
    a, b, c = vtuple(version)
    nxt = "%d.%d.%d" % (a, b, c + 1)
    return (nxt, "%s-ota-marker-%s" % (work_id.lower(), nxt),
            "%s: bump the OTA marker to %s after %s" % (work_id, nxt, version))


def bump_step(rec, work_id, res):
    """The bump, under CHILD_LOCK. Fills res; raises Refused."""
    bn = rec["bn"]
    version, _, _ = pub_prereq(rec, locked=True)
    cfg = gitea_settings()
    if cfg is None:
        raise Refused(BUMP_WORDS["settings"])
    api, name = cfg
    if git_out("fetch", "-q", "origin") is None:
        raise Refused(BUMP_WORDS["fetch"])
    main = "refs/remotes/origin/main:"
    marker = (git_out("show", main + MARKER_PATH) or "").strip()
    blob = (git_out("rev-parse", main + MARKER_PATH) or "").strip()
    if not SBOM_VERSION_RE.fullmatch(marker) or not re.fullmatch(r"[0-9a-f]{40}([0-9a-f]{24})?", blob):
        raise Refused(BUMP_WORDS["marker"])
    have, want = vtuple(marker), vtuple(version)
    if have > want:
        res["result"], res["reason"] = "already bumped", BUMP_WORDS["already bumped"] % marker
        return
    if have < want:
        raise Refused(BUMP_WORDS["lower"] % (marker, version))
    nxt, branch, subject = bump_names(work_id, version)
    res.update(branch=branch, next=nxt)
    rel = PASS_DIR + version
    on_main = git_out("show", main + rel)
    if on_main is not None:
        pass_bytes = on_main.encode("utf-8")
    else:
        try:
            with open(os.path.join(repo(), rel), "rb") as f:
                pass_bytes = f.read(PASS_FILE_MAX + 1)
        except OSError:
            pass_bytes = b""
    if not pass_bytes or len(pass_bytes) > PASS_FILE_MAX:
        raise Refused(BUMP_WORDS["pass"] % version)
    files = {MARKER_PATH: (nxt + "\n").encode("utf-8"), rel: pass_bytes}
    if not branch_holds(name, branch, files):
        ops = [{"operation": "update", "path": MARKER_PATH, "sha": blob,
                "content": base64.b64encode(files[MARKER_PATH]).decode("ascii")}]
        if on_main is None:
            ops.append({"operation": "create", "path": rel, "content": base64.b64encode(pass_bytes).decode("ascii")})
        st, _ = gitea_call("POST", "/repos/%s/contents" % name,
                           {"branch": "main", "new_branch": branch, "message": subject, "files": ops})
        if st != 201 and not branch_holds(name, branch, files):   # another call made it first: judge its content
            raise Refused(BUMP_WORDS["api"])
    pr = find_pr(name, branch)
    res["result"] = "reused" if pr is not None else "opened"
    if pr is None:
        st, pr = gitea_call("POST", "/repos/%s/pulls" % name, {"base": "main", "head": branch, "title": subject,
                                                               "body": bump_body(bn, version, rel, pass_bytes)})
        if st != 201 or not isinstance(pr, dict):
            pr = find_pr(name, branch)   # another call opened it first
            res["result"] = "reused"
            if pr is None:
                raise Refused(BUMP_WORDS["api"])
    url = pr.get("html_url") if isinstance(pr, dict) else None
    res["url"] = url if pr_url_ok(url, api) else ""
    res["pass"] = drop_pass(rel)


def open_bump_pr(login, rec, work_id):
    """POST /api/release/<BN>/bump after the gate and the body check. -> (status, reply). Holds CHILD_LOCK throughout:
    it starts git, and one child at a time runs on the Desk (§4.2)."""
    bn = rec["bn"]
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "bump", bn, "-", "busy")
        return 409, {"error": "busy"}
    res = {"result": "refused", "branch": "", "next": "", "url": "", "utc": "", "login": login}
    try:
        try:
            bump_step(rec, work_id, res)
        except Refused as r:
            res["result"], res["reason"] = "refused", r.reason
        except Exception:  # noqa: BLE001 -- recorded as one fixed result; no exception text is kept
            res["result"], res["reason"] = "refused", BUMP_WORDS["error"]
        res["utc"] = utc_now()
        write_atomic(bump_path(bn), (json.dumps(res, indent=1) + "\n").encode("utf-8"))
        log_action(login, "bump", bn, "-", res["result"])
    finally:
        CHILD_LOCK.release()
    reply = {k: res[k] for k in ("result", "branch", "next", "url", "reason") if res.get(k)}
    return (409 if res["result"] == "refused" else 200), reply


SUGGEST_READS = (("fetch", "-q", "origin"), ("show", "refs/remotes/origin/main:worklog.md"),
                 ("log", "--format=%s", "--remotes=origin"), ("ls-remote", "--heads", "origin"))


def next_work_id(rec):
    """The work ID to suggest, under CHILD_LOCK: one more than the highest of today's UTC date in origin/main's worklog,
    the commit subjects of origin's branches and the branch names on the remote. Never a gap below the highest: somebody
    can hold that ID and not have pushed it. An ID that is nowhere on the remote is not seen, so the field stays
    editable. Raises Refused; a read that fails, or that cannot be a whole answer, never counts as nothing taken."""
    pub_prereq(rec, locked=True)
    texts = []
    for args in SUGGEST_READS:
        text = git_out(*args)
        if text is None:
            raise Refused(DESK_WORDS["suggest read"])
        texts.append(text)
    _, worklog, subjects, heads = texts
    if (not worklog.strip() or not subjects.strip()
            or not any(l.split("\t")[-1] == "refs/heads/main" for l in heads.splitlines())):
        raise Refused(DESK_WORDS["suggest read"])
    today = utc_now()[:10].replace("-", "")
    rx = re.compile(r"(?<![A-Za-z0-9])NWP-%s-([0-9]{2})(?![A-Za-z0-9])" % today, re.IGNORECASE)
    n = 1 + max([int(x) for x in rx.findall("\n".join((worklog, subjects, heads)))], default=0)
    if n > 99:
        raise Refused(BUMP_WORDS["suggest none"])
    return "NWP-%s-%02d" % (today, n)


def suggest_work_id(login, rec):
    """POST /api/release/<BN>/bump/suggest after the gate. -> (status, reply). It starts git, so it holds CHILD_LOCK,
    taken without waiting. It writes no record and calls no Gitea API."""
    bn = rec["bn"]
    if not CHILD_LOCK.acquire(blocking=False):
        log_action(login, "bump-suggest", bn, "-", "busy")
        return 409, {"error": "busy"}
    try:
        try:
            status, reply = 200, {"work_id": next_work_id(rec)}
        except Refused as r:
            status, reply = 409, {"error": r.reason}
        except Exception:  # noqa: BLE001 -- one fixed refusal; no exception text is kept
            status, reply = 409, {"error": DESK_WORDS["suggest read"]}
        log_action(login, "bump-suggest", bn, "-", "suggested" if status == 200 else "refused")
    finally:
        CHILD_LOCK.release()
    return status, reply


def suggest_asks(bn, last):
    """True when the page asks for the suggestion by itself as it loads: the release's last push is published, its bump
    is not made, and no child runs. The request holds CHILD_LOCK for some seconds, and before the push a press on the
    push button would then read busy."""
    pushed = (load_pub(bn).get("push") or {}).get("result") == "published"
    bumped = isinstance(last, dict) and last.get("result") in ("opened", "reused", "already bumped")
    return pushed and not bumped and not CHILD_LOCK.locked()


def bump_section(rec, login):
    """After Source and images: the last bump's result (its PR link, or the refusal), then the form, for the
    maintainer only and only when step 10's checks hold."""
    bn = rec["bn"]
    e = html.escape
    b = ["<h2>%s</h2>" % e(BUMP_WORDS["heading"])]
    last = read_json(os.path.join(state_dir(), "results", bn, "bump.json"))
    if isinstance(last, dict):
        r = str(last.get("result", ""))
        if r in ("opened", "reused"):
            url = last.get("url")
            if isinstance(url, str) and url:
                b.append("<p class=ok>%s <a href=\"%s\">%s</a></p>" % (e(BUMP_WORDS[r]), e(url), e(url)))
            else:
                b.append("<p class=warn>%s</p>" % e(BUMP_WORDS["no link"]))
            b.append("<p class=small>%s, marker %s, %s</p>" % (
                e(str(last.get("branch", ""))), e(str(last.get("next", ""))), e(str(last.get("utc", "")))))
            if last.get("pass") in ("removed", "kept"):
                b.append("<p class=small>%s</p>" % e(BUMP_WORDS["pass " + last["pass"]]))
        else:
            b.append("<p class=%s>%s <span class=small>%s</span></p>" % (
                "warn" if r == "already bumped" else "fail", e(str(last.get("reason", r))),
                e(str(last.get("utc", "")))))
    version, _, why = pub_open(rec)
    if why:
        b.append("<p class=small>%s</p>" % e(BUMP_WORDS["hidden"]))
    elif is_maintainer(login):
        _, branch, title = bump_names("", version)
        b.append("<p id=bumpf><label>%s <input id=wid autocomplete=off size=18 data-branch=\"%s\" data-title=\"%s\"%s>"
                 "</label> <button onclick=\"wsuggest()\">%s</button> <button onclick=\"bumppr()\">%s</button></p>" % (
                     e(BUMP_WORDS["field"]), e(branch), e(title), " data-ask" if suggest_asks(bn, last) else "",
                     e(BUMP_WORDS["suggest"]), e(BUMP_WORDS["open"])))
        b.append("<p class=small>%s <span id=w-branch></span><br>%s <span id=w-title></span></p>" % (
            e(BUMP_WORDS["branch line"]), e(BUMP_WORDS["title line"])))
    else:
        b.append("<p class=small>%s</p>" % e(BUMP_WORDS["maintainer only"]))
    return "".join(b)


# ---- pages -----------------------------------------------------------------------------------------------------------

STYLE = """body{font:15px/1.4 system-ui,sans-serif;margin:2em;max-width:60em;color:#222}
h1{font-size:1.3em}h2{font-size:1.1em;margin-top:1.5em}table{border-collapse:collapse}
td,th{padding:.2em .6em;text-align:left;vertical-align:top}.ok{color:#1a7f37}.warn{color:#9a6700}
.fail{color:#cf222e}.small{font-size:.85em;color:#555}#drop{border:2px dashed #888;padding:1.5em;margin-top:1em}
button{font-size:1em;padding:.3em .8em}"""

SCRIPT = """function run(u){var b=document.querySelectorAll('button');for(var i=0;i<b.length;i++)b[i].disabled=true;
document.getElementById('msg').textContent='Running. This can take some minutes.';
fetch(u,{method:'POST'}).then(function(r){return r.json().then(function(j){
if(r.status==409){document.getElementById('msg').textContent=j.error=='busy'?
'The Desk is busy with another check. Try again later.':(W[j.error]||j.error);
for(var i=0;i<b.length;i++)b[i].disabled=false;}else{location.reload();}});});}
var dz=document.getElementById('drop');
if(dz){dz.addEventListener('dragover',function(e){e.preventDefault();});
dz.addEventListener('drop',function(e){e.preventDefault();var fs=e.dataTransfer.files;var q=Promise.resolve();
for(var i=0;i<fs.length;i++)(function(f){var out=document.getElementById('dropout');var li=document.createElement('li');
out.appendChild(li);var m=f.name.match(/%s/);
if(!m){li.textContent=f.name+': not a Manifest Signer .sig file';return;}
q=q.then(function(){return f.text().then(function(t){return fetch('/api/signatures',{method:'POST',
headers:{'Content-Type':'application/json'},body:JSON.stringify({bn:m[2],device:m[1],sig:t.trim()})});})
.then(function(r){return r.json();}).then(function(j){
li.textContent=f.name+': '+(j.result=='refused'?'refused: '+j.reason:(j.result||j.error));});})
.catch(function(){});})(fs[i]);});}
function sign(d){var f=document.getElementById(d?'pp-'+d:'pp');var q={passphrase:f.value};f.value='';
if(d)q.device=d;var b=document.querySelectorAll('button');for(var i=0;i<b.length;i++)b[i].disabled=true;
fetch('/api'+location.pathname+'/sign',{method:'POST',headers:{'Content-Type':'application/json'},
body:JSON.stringify(q)}).then(function(r){q=null;return r.json().then(function(j){
if(r.status==202){location.reload();return;}
document.getElementById('msg').textContent=W[j.error]||j.error;for(var i=0;i<b.length;i++)b[i].disabled=false;});});}
function bumppr(){var f=document.getElementById('wid');var q={work_id:f.value.trim()};
var b=document.querySelectorAll('button');for(var i=0;i<b.length;i++)b[i].disabled=true;
fetch('/api'+location.pathname+'/bump',{method:'POST',headers:{'Content-Type':'application/json'},
body:JSON.stringify(q)}).then(function(r){return r.json().then(function(j){
if(r.status==200||j.result=='refused'){location.reload();return;}
document.getElementById('msg').textContent=W[j.error]||j.error;for(var i=0;i<b.length;i++)b[i].disabled=false;});});}
function wlines(){var f=document.getElementById('wid');var v=f.value.trim();var ok=/^NWP-[0-9]{8}-[0-9]{2}$/.test(v);
document.getElementById('w-branch').textContent=ok?v.toLowerCase()+f.dataset.branch:'';
document.getElementById('w-title').textContent=ok?v+f.dataset.title:'';}
function wsuggest(){var f=document.getElementById('wid');var m=document.getElementById('msg');
var b=document.querySelectorAll('#bumpf button');var on=function(){for(var i=0;i<b.length;i++)b[i].disabled=false;};
for(var i=0;i<b.length;i++)b[i].disabled=true;
fetch('/api'+location.pathname+'/bump/suggest',{method:'POST'}).then(function(r){return r.json().then(function(j){
if(r.status==200){if(f.value===''){f.value=j.work_id;wlines();}m.textContent='';}
else m.textContent=W[j.error]||j.error;on();});})
.catch(function(){m.textContent=W['suggest read'];on();});}
function pubpush(){var f=document.getElementById('gt');var q={token:f.value};f.value='';
var b=document.querySelectorAll('button');for(var i=0;i<b.length;i++)b[i].disabled=true;
fetch('/api'+location.pathname+'/publish/push',{method:'POST',headers:{'Content-Type':'application/json'},
body:JSON.stringify(q)}).then(function(r){q=null;return r.json().then(function(j){
if(r.status==202){location.reload();return;}
document.getElementById('msg').textContent=W[j.error]||j.error;for(var i=0;i<b.length;i++)b[i].disabled=false;});});}
var OP=null;
function omsg(t){document.getElementById('o-msg').textContent=t;}
function obtn(on){var b=document.querySelectorAll('#openf button,#o-confirm button');
for(var i=0;i<b.length;i++)b[i].disabled=!on;}
function odrop(){OP=null;document.getElementById('o-confirm').hidden=true;}
function opost(q){return fetch('/api/open',{method:'POST',headers:{'Content-Type':'application/json'},
body:JSON.stringify(q)}).then(function(r){return r.json().then(function(j){return [r.status,j];});});}
function ofail(j){obtn(true);omsg(j.reason||O[j.error]||j.error);}
function ocheck(){odrop();var v=function(i){return document.getElementById(i).value.trim();};
var q={bn:v('o-bn'),devices:v('o-dev'),commit:v('o-commit'),confirm:false};obtn(false);omsg(O['checking']);
opost(q).then(function(a){var j=a[1];if(a[0]!=200||!j.confirm){ofail(j);return;}OP=j.confirm;
var t=document.getElementById('o-values');t.textContent='';
var rows=[[O['bn label'],OP.bn],[O['commit label'],OP.commit],[O['devices label'],OP.devices.map(function(d){
return d.device+(d.out?' ('+O['out']+' '+d.out+')':'');}).join(', ')]];
rows.forEach(function(r){var tr=document.createElement('tr');r.forEach(function(x){var td=document.createElement('td');
td.textContent=x;tr.appendChild(td);});t.appendChild(tr);});
document.getElementById('o-confirm').hidden=false;obtn(true);omsg(O['check these']);})
.catch(function(){obtn(true);omsg(O['network']);});}
function oconfirm(){if(!OP)return;var q={bn:OP.bn,commit:OP.commit,devices:OP.devices.map(function(d){
return d.device+(d.out?':'+d.out:'');}).join(' '),confirm:true};obtn(false);omsg(O['opening']);
opost(q).then(function(a){var j=a[1];if(a[0]==200&&j.opened){location.href='/release/'+j.opened;return;}
odrop();ofail(j);}).catch(function(){odrop();obtn(true);omsg(O['unsure']);});}
var of=document.getElementById('openf');if(of)of.addEventListener('input',odrop);
var wf=document.getElementById('wid');if(wf&&wf.dataset){wf.addEventListener('input',wlines);wlines();
if(wf.dataset.ask!==undefined)wsuggest();}
""" % SIGFILE_RE


def page(title, body, script=True, refresh=False):
    words = json.dumps(DESK_WORDS).replace("<", "\\u003c")
    s = "<script>%s\nvar W=%s;</script>" % (SCRIPT, words) if script else ""
    r = "<meta http-equiv=refresh content=10>" if refresh else ""
    return ("<!doctype html><html><head><meta charset=utf-8>%s<title>%s</title><style>%s</style></head><body>"
            "<h1>Nowhere Release Desk</h1><p class=small>%s</p>%s%s"
            "</body></html>" % (r, html.escape(title), STYLE, html.escape(DESK_WORDS["header"]), body, s)
            ).encode("utf-8")


def open_section():
    """The maintainer's Open form (docs/release-desk.md §9.4 Open). index_page renders it only for the maintainer."""
    e = html.escape
    return ("<h2>%s</h2><p class=small>%s</p>"
            "<form id=openf onsubmit=\"return false\"><table>"
            "<tr><td><label for=o-bn>%s</label></td><td><input id=o-bn inputmode=numeric maxlength=10 size=12 "
            "autocomplete=off></td></tr>"
            "<tr><td><label for=o-dev>%s</label></td><td><input id=o-dev size=40 autocomplete=off>"
            "<div class=small>%s</div></td></tr>"
            "<tr><td><label for=o-commit>%s</label></td><td><input id=o-commit size=42 maxlength=40 "
            "autocomplete=off spellcheck=false></td></tr>"
            "</table><button type=button onclick=\"ocheck()\">%s</button></form>"
            "<div id=o-confirm hidden><table id=o-values></table>"
            "<button type=button onclick=\"oconfirm()\">%s</button></div>"
            "<p id=o-msg></p><script>var O=%s;</script>" % (
                e(OPEN_WORDS["heading"]), e(OPEN_WORDS["help"]), e(OPEN_WORDS["bn label"]),
                e(OPEN_WORDS["devices label"]), e(OPEN_WORDS["devices help"]), e(OPEN_WORDS["commit label"]),
                e(OPEN_WORDS["check"]), e(OPEN_WORDS["open"]), json.dumps(OPEN_WORDS).replace("<", "\\u003c")))


def index_page(login):
    rows = []
    for rec in list_releases():
        bn = rec["bn"]
        rows.append("<tr><td><a href=\"/release/%s\">%s</a></td><td>%s</td><td>commit %s</td><td>%s</td></tr>" % (
            bn, bn, html.escape(", ".join(release_devices(rec))), html.escape(rec["commit"][:7]),
            html.escape(release_state(rec))))
    body = "<h2>Releases</h2>"
    body += "<table>%s</table>" % "".join(rows) if rows else "<p>No release is open. The maintainer opens one.</p>"
    if is_maintainer(login):
        return page("Releases", open_section() + body)
    return page("Releases", body, script=False)


def sign_open(private, rec):
    """The one predicate for the passphrase field: the Desk is on its private socket and the release is ready."""
    return private is True and release_state(rec) == "ready to sign"


def sign_section(rec, private):
    bn = rec["bn"]
    e = html.escape
    sg = load_sign(bn) or {}
    states = sg.get("devices") or {}
    is_open = sign_open(private, rec)
    b = ["<h2>%s</h2>" % e(DESK_WORDS["sign heading"])]
    if sg:
        b.append("<p>%s</p>" % e(DESK_WORDS.get("result " + str(sg.get("result")), str(sg.get("result")))))
    if sg.get("started_utc"):
        if sg.get("ended_utc"):
            b.append("<p class=small>%s</p>" % e(DESK_WORDS["session times"] % (
                sg["started_utc"], sg["ended_utc"], took(sg["started_utc"], sg["ended_utc"]) or "-")))
        else:
            b.append("<p class=small>%s</p>" % e(DESK_WORDS["session running"] % sg["started_utc"]))
    times = sg.get("times") or {}
    b.append("<table><tr>%s<td></td></tr>" % "".join("<th>%s</th>" % e(h) for h in DESK_WORDS["times head"]))
    for dev in release_devices(rec):
        ds = states.get(dev, "waiting")
        t = times.get(dev) or {}
        start, end = t.get("start") or "", t.get("end") or ""
        if ds == "signing" and start:
            end_cell, took_cell = DESK_WORDS["still signing"], ""
        else:
            end_cell, took_cell = end, took(start, end)
        cls = {"signed": "ok", "failed": "fail"}.get(ds, "")
        retry = ""
        if is_open and ds == "failed":
            retry = (" <input type=password autocomplete=off id=pp-%s aria-label=\"%s\"> "
                     "<button onclick=\"sign('%s')\">%s</button>") % (dev, e(DESK_WORDS["field"]), dev,
                                                                    e(DESK_WORDS["retry"]))
        b.append("<tr><td>%s</td><td class=%s>%s</td><td>%s</td><td>%s</td><td>%s</td><td>%s</td></tr>" % (
            e(dev), cls or "small", e(DESK_WORDS.get(ds, ds)), e(start or "-"), e(end_cell or "-"),
            e(took_cell or "-"), retry))
    b.append("</table>")
    if sg:
        b.append("<p><a href=\"/release/%s/details/sign\">Details</a></p>" % bn)
    if is_open and not any(states.get(d) == "signed" for d in release_devices(rec)):
        b.append("<p><label>%s <input type=password autocomplete=off id=pp></label> "
                 "<button onclick=\"sign('')\">%s</button></p>" % (e(DESK_WORDS["field"]), e(DESK_WORDS["sign"])))
    elif not is_open and release_state(rec) in ("waiting for preflight", "ready to sign"):
        b.append("<p class=small>%s</p>" % e(DESK_WORDS["not open"]))
    return "".join(b)


def public_section(rec):
    """Runbook §7's four checks per device, after Manifests. A device without a placed .sig waits for it."""
    bn = rec["bn"]
    e = html.escape
    b = ["<h2>%s</h2>" % e(DESK_WORDS["public heading"])]
    if installer_base() is None:
        b.append("<p class=fail>%s</p>" % e(DESK_WORDS["no installer base"]))
    b.append("<table>")
    for dev in release_devices(rec):
        if not sig_placed(bn, dev):
            b.append("<tr><td>%s</td><td class=small>%s</td></tr>" % (e(dev), e(DESK_WORDS["public after sig"])))
            continue
        b.append("<tr><td>%s</td><td><button onclick=\"run('/api/release/%s/public/%s')\">%s</button></td></tr>" % (
            e(dev), bn, dev, e(DESK_WORDS["public run"])))
        last = read_json(os.path.join(state_dir(), "results", bn, "public-%s.json" % dev))
        if not isinstance(last, dict) or not isinstance(last.get("checks"), list):
            continue
        b.append("<tr><td></td><td class=small>Last run %s</td></tr>" % e(str(last.get("utc", ""))))
        for x in last["checks"]:
            if not isinstance(x, dict):
                continue
            ok = x.get("ok") is True
            words = DESK_WORDS.get("public " + str(x.get("id")), str(x.get("id")))
            more = "" if ok else " %s <span class=small>%s</span>" % (e(str(x.get("reason", ""))),
                                                                     e(str(x.get("url", ""))))
            b.append("<tr class=%s><td>%s</td><td>%s%s</td></tr>" % (
                "ok" if ok else "fail", "&#10003;" if ok else "&#10007;", e(words), more))
    b.append("</table>")
    return "".join(b)


def run_live(rec):
    """True while anything runs for this release: a signing session, a dry run or push, a build, an OTA publish, an
    installer publish or an R2 upload. It reads files and variables only: no child, no lock."""
    bn = rec["bn"]
    return (release_state(rec) == "signing" or ACTIVE_PUB == bn or build_pending_in(bn)
            or (ACTIVE_OTA or ("",))[0] == bn or (ACTIVE_INSTALLER or ("",))[0] == bn or ACTIVE_R2 == bn)


def release_page(rec, private, login):
    # Asked before the first section and again after the last (NWP-20270107-10). A run that ends while the page is drawn
    # leaves sections that say it runs, so the page must load once more; one that starts is seen by the second read.
    live = run_live(rec)
    bn = rec["bn"]
    e = html.escape
    pf = read_json(os.path.join(state_dir(), "results", bn, "preflight.json"))
    vf = read_json(os.path.join(state_dir(), "results", bn, "verify.json"))
    state = release_state(rec)
    b = ["<p><a href=\"/\">All releases</a></p>",
         "<h2>Release %s</h2><p>Commit %s, opened by %s. State: <b>%s</b>.</p>" % (
             bn, e(rec["commit"]), e(rec.get("opened_by", "")), e(state)),
         "<p id=msg></p>", checkout_section(bn), build_section(rec),
         "<h2>Preflight</h2><p><button onclick=\"run('/api/release/%s/preflight')\">Run the preflight</button></p>" % bn]
    if pf:
        if not pf.get("readable"):
            b.append("<p class=fail>%s (exit code %s)</p>" % (UNREADABLE, e(str(pf.get("rc")))))
        b.append("<p>Last run %s: %s</p>" % (e(pf.get("utc", "")),
                                                "ready to sign" if pf.get("ready") else "<span class=fail>not ready</span>"))
        b.append("<table>")
        for ln in pf.get("lines", []):
            cls = {"OK": "ok", "WARN": "warn"}.get(ln["level"], "fail")
            mark = {"OK": "&#10003;", "WARN": "!"}.get(ln["level"], "&#10007;")
            words = ln.get("words") if ln["level"] != "OK" else ""
            b.append("<tr class=%s><td>%s</td><td>%s</td><td>%s</td><td>%s<div class=small>%s</div></td></tr>" % (
                cls, mark, e("" if ln["device"] == "-" else ln["device"]), e(ln["check"]), e(words or ""),
                e(ln["text"])))
        b.append("</table><p><a href=\"/release/%s/details/preflight\">Details</a></p>" % bn)
    b.append(sign_section(rec, private))
    b.append("<h2>Verify</h2><p><button onclick=\"run('/api/release/%s/verify')\">Run verify</button></p>" % bn)
    if vf:
        b.append("<p>Last run %s: %s <a href=\"/release/%s/details/verify\">Details</a></p>" % (
            e(vf.get("utc", "")), " ".join("%s <span class=%s>%s</span>" % (
                e(d), "ok" if r == "pass" else "fail", r) for d, r in sorted((vf.get("devices") or {}).items())), bn))
        sb = vf.get("sbom") if isinstance(vf.get("sbom"), dict) else {}
        line = {"written": "SBOM written: %s", "already written": "SBOM already written: %s"}.get(sb.get("result"))
        if line:
            line = "<p>%s" % (line % e(str(sb.get("file", ""))))
        elif sb.get("result") == "not written":
            line = "<p><span class=fail>SBOM not written: %s</span>" % e(str(sb.get("reason", "")))
        if line:
            if os.path.exists(os.path.join(state_dir(), "results", bn, "sbom.stderr")):
                line += " <a href=\"/release/%s/details/sbom\">Details</a>" % bn
            b.append(line + "</p>")
    b.append("<h2>Manifests</h2><table>")
    for dev in release_devices(rec):
        name = "%s-manifest-%s.json" % (dev, bn)
        last = read_json(os.path.join(state_dir(), "sigs", bn, dev + ".json")) or {}
        det = ""
        if os.path.exists(os.path.join(state_dir(), "sigs", bn, dev + ".out")):
            det = " <a href=\"/release/%s/details/sig-%s\">Details</a>" % (bn, dev)
        if os.path.exists(sig_path(bn, dev)):
            st = "<span class=ok>placed</span>"
        elif not os.path.exists(manifest_path(bn, dev)):
            st = "not built yet"
        else:
            st = "waiting for a signature <a href=\"/release/%s/manifest/%s\" download>Download for the Signer</a>" % (
                bn, dev)
            if str(last.get("result", "")).startswith("refused"):
                st = "<span class=fail>%s</span>, %s" % (e(last["result"]), st)
        b.append("<tr><td>%s</td><td>%s%s</td></tr>" % (e(name), st, det))
    b.append("</table><div id=drop>Drop the Manifest Signer's .sig files here.</div><ul id=dropout></ul>")
    b.append(ota_section(rec))
    b.append(pass_section(rec, login))
    b.append(r2_section(rec))
    b.append(installer_section(rec))
    b.append(public_section(rec))
    b.append(pub_section(rec, private))
    b.append(bump_section(rec, login))
    return page("Release " + bn, "".join(b), refresh=run_live(rec) or live)


# ---- the server ------------------------------------------------------------------------------------------------------

class Desk(ThreadingHTTPServer):
    daemon_threads = True

    def server_bind(self):
        # HTTPServer.server_bind asks DNS for this host's full name (socket.getfqdn), which the Desk never uses.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def process_request_thread(self, request, client_address):
        with self.act_lock:
            self.inflight += 1
            self.last_activity = time.monotonic()
        try:
            ThreadingHTTPServer.process_request_thread(self, request, client_address)
        finally:
            with self.act_lock:
                self.inflight -= 1
                self.last_activity = time.monotonic()


class UnsafeSocketPath(Exception):
    pass


class UnixDesk(Desk):
    """The Desk on an AF_UNIX socket: a systemd fd or `serve --socket PATH`. server_address is the path."""
    address_family = socket.AF_UNIX
    owned = None  # (st_dev, st_ino) of a socket file this Desk bound itself; None for a systemd fd

    def server_bind(self):
        # The same no-DNS rule as Desk.server_bind.
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address, None

    def server_close(self):
        Desk.server_close(self)
        if self.owned is None:
            return
        try:
            st = os.lstat(self.server_address)
        except FileNotFoundError:
            return
        if (st.st_dev, st.st_ino) == self.owned:
            os.unlink(self.server_address)
        self.owned = None


def idle_expired(desk, now):
    with desk.act_lock:
        quiet = desk.inflight == 0 and not CHILD_LOCK.locked() and now - desk.last_activity >= desk.idle
    return quiet and not build_pending()   # a queue to drive keeps the Desk up


def systemd_fd(env, pid):
    """3 when systemd passed this process exactly one listening socket, else None."""
    if env.get("LISTEN_PID") == str(pid) and env.get("LISTEN_FDS") == "1":
        return 3
    return None


def unix_server(path):
    """Bind the Desk at path, private: the directory is this user's and closed to group and other, the socket 0600."""
    d = os.path.dirname(os.path.abspath(path))
    st = os.stat(d)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077:
        raise UnsafeSocketPath("%s is not a directory of this user closed to group and other" % d)
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        pass
    else:
        if not stat.S_ISSOCK(st.st_mode) or st.st_uid != os.getuid():
            raise UnsafeSocketPath("%s exists and is not a socket of this user" % path)
        os.unlink(path)
    old = os.umask(0o177)
    try:
        desk = UnixDesk(path, Handler)
    finally:
        os.umask(old)
    st = os.lstat(path)
    desk.owned = (st.st_dev, st.st_ino)
    return desk


def make_server(name, port, idle, fd=None, path=None):
    if fd is not None:
        sock = socket.socket(fileno=fd)
        if sock.family == socket.AF_UNIX:
            desk = UnixDesk(sock.getsockname(), Handler, bind_and_activate=False)
        else:
            desk = Desk(sock.getsockname()[:2], Handler, bind_and_activate=False)
        desk.socket.close()
        desk.socket = sock
    elif path is not None:
        desk = unix_server(path)
    else:
        desk = Desk(("127.0.0.1", port), Handler)
    # private: only the signing user and root can connect (an AF_UNIX socket). Stage 5's Sign requires it.
    desk.private = desk.socket.family == socket.AF_UNIX
    desk.name = name.strip().lower()
    desk.port = None if desk.private else desk.server_address[1]
    desk.idle = idle
    desk.inflight = 0
    desk.act_lock = threading.Lock()
    desk.last_activity = time.monotonic()
    return desk


class Handler(BaseHTTPRequestHandler):
    server_version = "nowhere-release-desk"
    sys_version = ""

    def log_message(self, *a):  # quiet: the Desk's own log is log.jsonl
        pass

    def login(self):
        return self.headers.get("Tailscale-User-Login", "")

    def own_origin(self, host):
        return "https://" + host if host == self.server.name else "http://" + host

    def gate(self, path):
        """Login header, then Host, then (POST except /api/signatures) Origin, then the maintainer's acts
        (MAINTAINER_ROUTES). -> True when the request may go on.

        The Host is the tailnet name; only a TCP Desk also accepts 127.0.0.1:<port>. The sign route is never
        exempt: it is not a CORS route."""
        if not LOGIN_RE.fullmatch(self.login()):
            return self.deny("no Tailscale login")
        host = (self.headers.get("Host") or "").strip().lower()
        if self.server.private and host == "localhost":
            # `tailscale serve` to a unix: target sends `Host: localhost` and the name the browser used in
            # X-Forwarded-Host (Tailscale 1.104.5 on the build host, 2026-11-17, NWP-20261116-60). Only the signing
            # user and root can reach the private socket, the same trust the login header already rests on; a TCP
            # Desk never reads this header.
            host = (self.headers.get("X-Forwarded-Host") or "").strip().lower()
        loopback = not self.server.private and host == "127.0.0.1:%d" % self.server.port
        if host != self.server.name and not loopback:
            return self.deny("wrong host")
        if self.command == "POST" and path != "/api/signatures":
            if self.headers.get("Origin") != self.own_origin(host):
                return self.deny("cross-origin request")
        act, bn = maintainer_route(self.command, path)
        if act and not is_maintainer(self.login()):
            log_action(self.login(), "maintainer-only", bn or "-", "-", "refused")
            return self.deny("maintainer only")
        return True

    def deny(self, why):
        self.reply(403, json.dumps({"error": why}).encode(), "application/json")
        return False

    def cors(self):
        self.send_header("Access-Control-Allow-Origin", "null")

    def reply(self, status, body, ctype, cors=False, extra=()):
        self.send_response(status)
        if cors:
            self.cors()
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if ctype.startswith("text/html"):
            self.send_header("Content-Security-Policy", "default-src 'none'; script-src 'unsafe-inline'; "
                             "style-src 'unsafe-inline'; connect-src 'self'")
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def json(self, status, obj, cors=False):
        self.reply(status, json.dumps(obj).encode("utf-8"), "application/json", cors=cors)

    def do_OPTIONS(self):
        path = urlsplit(self.path).path
        if not self.gate(path):
            return
        if path in ("/api/manifests", "/api/signatures"):
            self.send_response(204)
            self.cors()
            self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
            self.send_header("Access-Control-Allow-Headers", "Content-Type")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.json(404, {"error": "not found"})

    def do_GET(self):
        path = urlsplit(self.path).path
        if not self.gate(path):
            return
        if path == "/":
            return self.reply(200, index_page(self.login()), "text/html; charset=utf-8")
        if path == "/api/manifests":
            return self.json(200, handout(self.login()), cors=True)
        m = re.fullmatch(r"/release/([0-9]{10})", path)
        if m:
            rec = load_release(m.group(1))
            if rec is None:
                return self.json(404, {"error": "unknown release"})
            build_tick()
            return self.reply(200, release_page(rec, getattr(self.server, "private", False) is True, self.login()),
                              "text/html; charset=utf-8")
        m = re.fullmatch(r"/release/([0-9]{10})/manifest/([a-z0-9]+)", path)
        if m:
            bn, dev = m.groups()
            data = manifest_download(self.login(), bn, dev)
            if data is None:
                return self.json(404, {"error": "no manifest waiting for a signature"})
            return self.reply(200, data, "application/json", extra=[
                ("Content-Disposition", "attachment; filename=\"%s-manifest-%s.json\"" % (dev, bn))])
        m = re.fullmatch(r"/api/release/([0-9]{10})/sign", path)
        if m:
            sg = load_sign(m.group(1)) if load_release(m.group(1)) is not None else None
            if sg is None:
                return self.json(404, {"error": "no signing session"})
            return self.json(200, sg)
        m = re.fullmatch(r"/release/([0-9]{10})/details/(preflight|verify|sbom|sign|publish-dry|publish-push|r2|"
                         r"sig-[a-z0-9]+|ota-[a-z0-9]+|build-[a-z0-9]+|installer-[a-z0-9]+)", path)
        if m and load_release(m.group(1)) is not None:
            bn, kind = m.groups()
            d = os.path.join(state_dir(), "results", bn)
            if kind == "preflight":
                text = read_text(os.path.join(d, "preflight.stderr"))
            elif kind == "verify":
                text = read_text(os.path.join(d, "verify.stdout")) + read_text(os.path.join(d, "verify.stderr"))
            elif kind == "sbom":
                text = read_text(os.path.join(d, "sbom.stderr"))
            elif kind == "sign":
                text = read_text(os.path.join(d, "sign.out"))
            elif kind.startswith("build-"):
                if kind[6:] not in release_devices(load_release(bn)):
                    return self.json(404, {"error": "not found"})
                text = read_tail(os.path.join(d, kind + ".out"))
            elif kind == "r2" or kind.startswith(("publish-", "ota-", "installer-")):
                text = read_text(os.path.join(d, kind + ".out"))
            else:
                text = read_text(os.path.join(state_dir(), "sigs", bn, kind[4:] + ".out"))
            return self.reply(200, text.encode("utf-8"), "text/plain; charset=utf-8")
        self.json(404, {"error": "not found"})

    def do_POST(self):
        path = urlsplit(self.path).path
        if not self.gate(path):
            return
        if path == "/api/signatures":
            return self.signatures()
        if path == "/api/open":
            return self.open_release()
        m = re.fullmatch(r"/api/release/([0-9]{10})/sign", path)
        if m:
            return self.sign(m.group(1))
        m = re.fullmatch(r"/api/release/([0-9]{10})/publish/(dry|push)", path)
        if m:
            return self.publish(m.group(1), m.group(2) == "push")
        m = re.fullmatch(r"/api/release/([0-9]{10})/ota/([a-z0-9]+)/(publish|readback)", path)
        if m:
            return self.ota(*m.groups())
        m = re.fullmatch(r"/api/release/([0-9]{10})/fleet/publish", path)
        if m:
            return self.fleet(m.group(1))
        m = re.fullmatch(r"/api/release/([0-9]{10})/installer/([a-z0-9]+)/publish", path)
        if m:
            return self.installer(*m.groups())
        m = re.fullmatch(r"/api/release/([0-9]{10})/r2", path)
        if m:
            return self.r2_upload(m.group(1))
        m = re.fullmatch(r"/api/release/([0-9]{10})/bump", path)
        if m:
            return self.bump_pr(m.group(1))
        m = re.fullmatch(r"/api/release/([0-9]{10})/bump/suggest", path)
        if m:
            return self.bump_suggest(m.group(1))
        m = re.fullmatch(r"/api/release/([0-9]{10})/canary-pass", path)
        if m:
            return self.canary_pass(m.group(1))
        m = re.fullmatch(r"/api/release/([0-9]{10})/public/([a-z0-9]+)", path)
        if m:
            self.drain()
            status, reply = public_check(self.login(), m.group(1), m.group(2))
            return self.json(status, reply)
        m = re.fullmatch(r"/api/release/([0-9]{10})/checkout", path)
        if m:
            return self.checkout(m.group(1))
        m = re.fullmatch(r"/api/release/([0-9]{10})/build(?:/([a-z0-9]+))?", path)
        if m:
            return self.build(*m.groups())
        m = re.fullmatch(r"/api/release/([0-9]{10})/(preflight|verify)", path)
        if not m:
            return self.json(404, {"error": "not found"})
        self.drain()
        rec = load_release(m.group(1))
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        login = self.login()
        if not CHILD_LOCK.acquire(blocking=False):
            log_action(login, m.group(2), rec["bn"], "-", "busy")
            return self.json(409, {"error": "busy"})
        try:
            if build_pending():   # a preflight or a verify reads the images a build writes
                log_action(login, m.group(2), rec["bn"], "-", "refused: " + BUILD_WORDS["pending"])
                return self.json(409, {"error": BUILD_WORDS["pending"]})
            res = preflight(login, rec) if m.group(2) == "preflight" else verify(login, rec)
        finally:
            CHILD_LOCK.release()
        self.json(200, res)

    def checkout(self, bn):
        """POST /api/release/<BN>/checkout, no body: put_checkout under CHILD_LOCK, taken without waiting."""
        self.drain()
        rec = load_release(bn)
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        login = self.login()
        if not CHILD_LOCK.acquire(blocking=False):   # the checkout moves the tree a child reads
            log_action(login, "checkout", bn, "-", "busy")
            return self.json(409, {"error": "busy"})
        try:
            if build_pending():   # the checkout would move the tree under a running build
                log_action(login, "checkout", bn, "-", "refused: " + BUILD_WORDS["pending"])
                return self.json(409, {"error": BUILD_WORDS["pending"]})
            res = put_checkout(login, rec)
        finally:
            CHILD_LOCK.release()
        self.json(200, res)

    def build(self, bn, dev):
        """POST /api/release/<BN>/build or /api/release/<BN>/build/<dev> (Rebuild this device), no body: queue_build.
        The build itself starts at the next tick (a page GET or the watch loop), never in this request."""
        self.drain()
        rec = load_release(bn)
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        status, reply = queue_build(self.login(), rec, dev)
        self.json(status, reply)

    def drain(self):
        try:
            n = int(self.headers.get("Content-Length") or 0)
        except ValueError:
            n = 0
        if 0 < n <= BODY_MAX:
            self.rfile.read(n)

    def open_release(self):
        """POST /api/open, {"bn": s, "devices": "dev[:out] ...", "commit": s, "confirm": bool}: the maintainer's Open
        form (docs/release-desk.md §9.4 Open). The gate has already answered 403 to every other login, before this
        reads the body. The body is bounded by BODY_MAX, as sign()'s is."""
        login = self.login()
        cl = self.headers.get("Content-Length")
        if cl is None:
            return self.json(411, {"error": "length required"})
        try:
            n = int(cl)
        except ValueError:
            n = -1
        if n < 0 or n > BODY_MAX:
            return self.json(413, {"error": "body too large"})
        try:
            req = json.loads(self.rfile.read(n).decode("utf-8"))
            good = (isinstance(req, dict) and set(req) == {"bn", "devices", "commit", "confirm"}
                    and all(isinstance(req[k], str) for k in ("bn", "devices", "commit"))
                    and isinstance(req["confirm"], bool))
        except (ValueError, UnicodeDecodeError):
            good = False
        if not good:
            log_action(login, "open", "-", "-", "refused: bad request")
            return self.json(400, {"error": "bad request", "reason": OPEN_WORDS["bad request"]})
        status, reply = open_from_form(login, req)
        self.json(status, reply)

    def sign(self, bn):
        """POST /api/release/<BN>/sign, {"passphrase": s} or {"passphrase": s, "device": d} (Retry this device). The
        body is never echoed in a reply or a log, and the passphrase is never stored: begin_sign hands it to the
        session thread, which writes it to the pty once."""
        login = self.login()
        if getattr(self.server, "private", False) is not True:
            self.drain()
            log_action(login, "sign", bn, "-", "refused: not private")
            return self.json(403, {"error": "not private"})
        rec = load_release(bn)
        if rec is None:
            self.drain()
            return self.json(404, {"error": "unknown release"})
        cl = self.headers.get("Content-Length")
        if cl is None:
            return self.json(411, {"error": "length required"})
        try:
            n = int(cl)
        except ValueError:
            n = -1
        if n < 0 or n > BODY_MAX:
            return self.json(413, {"error": "body too large"})
        try:
            req = json.loads(self.rfile.read(n).decode("utf-8"))
            good = (isinstance(req, dict) and set(req) <= {"passphrase", "device"}
                    and valid_passphrase(req.get("passphrase"))
                    and ("device" not in req or (isinstance(req["device"], str)
                                                 and DEV_RE.fullmatch(req["device"]) is not None)))
        except (ValueError, UnicodeDecodeError):
            req, good = None, False
        if not good:
            req = None
            log_action(login, "sign", bn, "-", "refused: bad request")
            return self.json(400, {"error": "bad request"})
        device = req.get("device")
        if device is not None and device not in release_devices(rec):
            req = None
            return self.json(404, {"error": "unknown device"})
        status, reply = begin_sign(login, rec, req.pop("passphrase"), device)
        req = None
        self.json(status, reply)

    def publish(self, bn, push):
        """POST /api/release/<BN>/publish/dry (no body) or /publish/push, {"token": t}. The token is checked for
        shape, handed to begin_pub and dropped here; it is never echoed, logged or stored."""
        login = self.login()
        rec = load_release(bn)
        if not push:
            self.drain()
            if rec is None:
                return self.json(404, {"error": "unknown release"})
            status, reply = begin_pub(login, rec, False)
            return self.json(status, reply)
        if getattr(self.server, "private", None) is not True:
            self.drain()
            log_action(login, "publish-push", bn, "-", "refused: not private")
            return self.json(403, {"error": PUB_WORDS["not private"]})
        if rec is None:
            self.drain()
            return self.json(404, {"error": "unknown release"})
        cl = self.headers.get("Content-Length")
        try:
            n = int(cl if cl is not None else -1)
        except ValueError:
            n = -1
        if n < 0 or n > BODY_MAX:
            return self.json(413, {"error": "body too large"})
        try:
            req = json.loads(self.rfile.read(n).decode("utf-8"))
            good = (isinstance(req, dict) and set(req) == {"token"} and isinstance(req["token"], str)
                    and TOKEN_RE.fullmatch(req["token"]) is not None)
        except (ValueError, UnicodeDecodeError):
            req, good = None, False
        if not good:
            req = None
            log_action(login, "publish-push", bn, "-", "refused: bad request")
            return self.json(400, {"error": PUB_WORDS["bad request"]})
        status, reply = begin_pub(login, rec, True, req.pop("token"))
        req = None
        self.json(status, reply)

    def ota(self, bn, dev, kind):
        """POST /api/release/<BN>/ota/<dev>/publish or /readback, no body. Any body is drained and never read."""
        self.drain()
        rec = load_release(bn)
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        if dev not in release_devices(rec):
            return self.json(404, {"error": "unknown device"})
        if kind == "publish":
            status, reply = begin_ota(self.login(), rec, dev)
        else:
            status, reply = ota_readback(self.login(), rec, dev)
        self.json(status, reply)

    def fleet(self, bn):
        """POST /api/release/<BN>/fleet/publish, no body: the operator's one press. Any body is drained and never
        read."""
        self.drain()
        rec = load_release(bn)
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        status, reply = begin_fleet(self.login(), rec)
        self.json(status, reply)

    def installer(self, bn, dev):
        """POST /api/release/<BN>/installer/<dev>/publish, no body. Any body is drained and never read."""
        self.drain()
        rec = load_release(bn)
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        if dev not in release_devices(rec):
            return self.json(404, {"error": "unknown device"})
        status, reply = begin_installer(self.login(), rec, dev)
        self.json(status, reply)

    def r2_upload(self, bn):
        """POST /api/release/<BN>/r2, no body: the operator's upload of the images to R2. Any body is drained and never
        read; nothing on the page reaches the argv."""
        self.drain()
        rec = load_release(bn)
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        status, reply = begin_r2(self.login(), rec)
        self.json(status, reply)

    def bump_pr(self, bn):
        """POST /api/release/<BN>/bump, {"work_id": "NWP-YYYYMMDD-NN"}. The gate let only the maintainer this far
        (MAINTAINER_ROUTES); the body is read here, bounded by BODY_MAX."""
        login = self.login()
        rec = load_release(bn)
        if rec is None:
            self.drain()
            return self.json(404, {"error": "unknown release"})
        cl = self.headers.get("Content-Length")
        try:
            n = int(cl if cl is not None else -1)
        except ValueError:
            n = -1
        if n < 0 or n > BODY_MAX:
            return self.json(413, {"error": "body too large"})
        try:
            req = json.loads(self.rfile.read(n).decode("utf-8"))
            good = (isinstance(req, dict) and set(req) == {"work_id"} and isinstance(req["work_id"], str)
                    and WORK_ID_RE.fullmatch(req["work_id"]) is not None)
        except (ValueError, UnicodeDecodeError):
            req, good = None, False
        if not good:
            log_action(login, "bump", bn, "-", "refused: bad request")
            return self.json(400, {"error": BUMP_WORDS["bad request"]})
        status, reply = open_bump_pr(login, rec, req["work_id"])
        self.json(status, reply)

    def bump_suggest(self, bn):
        """POST /api/release/<BN>/bump/suggest, no body: the next free work ID of today, for the maintainer only
        (MAINTAINER_ROUTES). Any body is drained and never read."""
        self.drain()
        rec = load_release(bn)
        if rec is None:
            return self.json(404, {"error": "unknown release"})
        status, reply = suggest_work_id(self.login(), rec)
        self.json(status, reply)

    def canary_pass(self, bn):
        """POST /api/release/<BN>/canary-pass, {"build": "<10 digits>", "date": "YYYY-MM-DD"}. The gate let only the
        maintainer this far (MAINTAINER_ROUTES); the body is read here, bounded by BODY_MAX, and never echoed."""
        login = self.login()
        rec = load_release(bn)
        if rec is None:
            self.drain()
            return self.json(404, {"error": "unknown release"})
        cl = self.headers.get("Content-Length")
        try:
            n = int(cl if cl is not None else -1)
        except ValueError:
            n = -1
        good = False
        if 0 <= n <= BODY_MAX:
            try:
                req = json.loads(self.rfile.read(n).decode("utf-8"))
                good = (isinstance(req, dict) and set(req) == {"build", "date"} and isinstance(req["build"], str)
                        and BN_RE.fullmatch(req["build"]) is not None and pass_date(req["date"]) is not None)
            except (ValueError, UnicodeDecodeError):
                good = False
        if not good:
            log_action(login, "canary-pass", bn, "-", "refused: bad request")
            return self.json(400, {"error": "bad request", "reason": PASS_FORM_WORDS["bad request"]})
        status, reply = record_pass(login, rec, req)
        self.json(status, reply)

    def signatures(self):
        cl = self.headers.get("Content-Length")
        if cl is None:
            return self.json(411, {"result": "refused", "reason": "length required"}, cors=True)
        try:
            n = int(cl)
        except ValueError:
            n = -1
        if n < 0 or n > BODY_MAX:
            return self.json(413, {"result": "refused", "reason": "body too large"}, cors=True)
        try:
            req = json.loads(self.rfile.read(n).decode("utf-8"))
            bn, dev, sig = req["bn"], req["device"], req["sig"]
            good = (isinstance(bn, str) and BN_RE.fullmatch(bn) and isinstance(dev, str) and DEV_RE.fullmatch(dev)
                    and isinstance(sig, str) and len(sig) <= 200 and SIG_RE.fullmatch(sig))
        except (ValueError, KeyError, TypeError, UnicodeDecodeError):
            good = False
        if not good:
            return self.json(400, {"result": "refused", "reason": "bad request"}, cors=True)
        status, reply = place_signature(self.login(), bn, dev, sig)
        self.json(status, reply, cors=True)


def cmd_serve(argv):
    name, port, idle, path, port_given = None, PORT, IDLE, None, False
    i = 0
    try:
        while i < len(argv):
            if argv[i] == "--name":
                name = argv[i + 1]
            elif argv[i] == "--port":
                port, port_given = int(argv[i + 1]), True
            elif argv[i] == "--socket":
                path = argv[i + 1]
            elif argv[i] == "--idle":
                idle = int(argv[i + 1])
            else:
                raise ValueError(argv[i])
            i += 2
        if port_given and path is not None:
            raise ValueError("--port and --socket")
    except (IndexError, ValueError):
        sys.stderr.write("usage: release_desk.py serve --name <tailnet name> [--port %d | --socket PATH] [--idle %d]\n"
                         % (PORT, IDLE))
        return 2
    if not name or not name.strip():
        sys.stderr.write("release_desk.py serve: --name is empty\n")
        return 2
    state_dir()
    if maintainer_login() is None:
        sys.stderr.write("release_desk.py serve: NOWHERE_DESK_MAINTAINER is not set: the maintainer's forms answer "
                         "403 to every login\n")
    try:
        desk = make_server(name, port, idle, systemd_fd(os.environ, os.getpid()), path=path)
    except (UnsafeSocketPath, OSError) as ex:
        sys.stderr.write("release_desk.py serve: %s\n" % ex)
        return 2

    def watch():
        while True:
            build_tick()   # the queue moves with no page open (§9.3 "Running a build")
            if idle_expired(desk, time.monotonic()):
                break
            time.sleep(min(5, max(idle, 1)))
        desk.shutdown()

    threading.Thread(target=watch, daemon=True).start()
    try:
        desk.serve_forever()
    finally:
        desk.server_close()
    return 0


def main(argv):
    if argv[:1] == ["open"]:
        return cmd_open(argv[1:])
    if argv[:1] == ["serve"]:
        return cmd_serve(argv[1:])
    sys.stderr.write(__doc__.split("\n\n")[1] + "\n")
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
