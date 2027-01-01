#!/usr/bin/env python3
"""Pins release_desk.py, the Release Desk (docs/release-desk.md §7 stage 4, NWP-20261202-24; stage 5,
NWP-20261205-04: the passphrase field, the signing session, Retry this device; and the private socket,
NWP-20261205-06; and the maintainer's acts, NWP-20261217-27; and the Open form, NWP-20261224-13; and the release checkout, NWP-20261224-14, over a
local origin.git, a main clone and its linked worktree holding the REAL verified-commit-guard.sh; and the builds,
NWP-20261225-21, with systemd-run and systemctl stubbed first on PATH; and the installer
publish, NWP-20261225-24, through a stub `ssh` first on PATH).

    python3 editions/endospore/release-desk/test_release_desk.py            the suite
    python3 editions/endospore/release-desk/test_release_desk.py --mutate   every broken copy must be convicted

The real handler runs in a thread, on 127.0.0.1 and on a Unix socket, against a fixture tree with stub sign-release.sh, verify-release.sh
and agent. The agent stub accepts only the fixture's good signature over the fixture's manifest and records its argv.
Every file lives under ONE temp root, removed on every exit (a pass, a failure, --mutate). No test sleeps: a wait
for a stub child to start is a FIFO select, and a signing session's end is CHILD_LOCK.acquire, both bounded by
START_WAIT (60 s), which only a failure reaches; one progress poll is bounded at 5 s. START_WAIT is not tight on
purpose: under a full 10-lane box run every process start in the chain (the request, the stub's start, the Desk's
TERM) is slow, and a 10 s bound failed a passing test there. The stubs' own waits end at 90 s (START_WAIT + 30 s), so
a slow test never finds a stub child gone early. A wait for a child that a request holds open ends at once when the
request has answered (wait_started). A wait on a signing session, for its child's start byte or for its end, can still
cost a full START_WAIT. A --mutate copy runs the whole suite and is bounded at 300 s (CHILD_TIMEOUT); a conviction
slower than half of that, than SLOW_FACTOR times the pass's baseline and than SLOW_PEER times the pass's median
conviction fails the pass, once every copy is judged (slow_conviction, slow_lines).

The sign stub never writes the passphrase: only its sha256, whether stdin is a tty, whether /dev/tty opens, its
environment's names and its ancestor chain. A test session runs only when the test marks the server private.
"""

import base64
import contextlib
import datetime
import errno
import io
import hashlib
from html import escape as html_escape
import http.client
import http.server
import importlib.util
import json
import re
import os
import select
import shutil
import signal
import socket
import stat
import statistics
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
DESK_PATH = os.environ.get("RELEASE_DESK_PATH") or os.path.join(HERE, "release_desk.py")
# The real ci/ scripts, read as data. A self-mutant copy of this file runs from under ROOT, so it is told the repo.
REPO_ROOT = os.environ.get("RELEASE_DESK_REPO_ROOT") or os.path.abspath(os.path.join(HERE, "..", "..", ".."))
FRESH_SCRIPT = os.path.join(REPO_ROOT, "editions/endospore/build/check-agent-fresh.sh")   # run as is, never a stub
ROOT = tempfile.mkdtemp(prefix="rdt.")  # short: a --mutate child's AF_UNIX socket path must fit in 107 bytes
tempfile.tempdir = ROOT
os.environ["TMPDIR"] = ROOT


# ---- termination cleanup (NWP-20261227-18) ----
# `timeout` and the runner stop a run with SIGTERM, and Python then exits without running main()'s finally, so ROOT
# stayed behind. SIGTERM, SIGHUP and SIGINT now kill every live copy's process group (a copy's own temp root is under
# this ROOT) and raise Terminated in the main thread. Terminated is a KeyboardInterrupt, so unittest lets it through
# and main() removes ROOT. SIGKILL cannot be caught.
class Terminated(KeyboardInterrupt):
    def __init__(self, signum):
        super().__init__(signum)
        self.signum = signum


LIVE = set()                 # the Popen of every live copy
LIVE_LOCK = threading.RLock()   # re-entrant: the handler can interrupt the main thread while it holds the lock
STOPPING = []                # set once by the handler: run_copy then starts nothing


def kill_copies():
    with LIVE_LOCK:
        STOPPING.append(True)
        for p in list(LIVE):
            with contextlib.suppress(OSError):
                os.killpg(p.pid, signal.SIGKILL)


def on_terminate(signum, frame):
    kill_copies()
    raise Terminated(signum)


for _sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGINT):
    signal.signal(_sig, on_terminate)

# ---- isolation sentinels (NWP-20261227-18) ----
# Desk state falls back to ~/.local/state/nowhere-release-desk when NOWHERE_DESK_STATE is unset, so a worker that
# wrote after a test restored its environment once wrote the build host's real audit log and results/. The invoking
# state dir is only READ here (never created, never written): its fixture-login log lines and its results/ and sigs/
# entries for a fixture BN are counted, and the guard in main() fails the run when they grow. Then HOME becomes an
# empty dir and NOWHERE_DESK_STATE a path that is never created, so any write that escapes a test lands where the
# guard sees it. Every tearDown restores BASE_ENV (these sentinels); children inherit them, so a --mutate copy
# guards its parent's sentinels and the parent guards the real dir.
FIXTURE_BNS = ("2026112001", "2026112002")   # BN and BN2 below
FIXTURE_LOGIN_RE = re.compile(r"@example\.(com|org|net|invalid)$")   # the reserved names every fixture login uses
INVOKING_HOME = os.environ.get("HOME") or os.path.expanduser("~")
INVOKING_STATE = os.environ.get("NOWHERE_DESK_STATE") or os.path.join(
    INVOKING_HOME, ".local", "state", "nowhere-release-desk")
SENTINEL_HOME = os.path.join(ROOT, "home")
SENTINEL_STATE = os.path.join(ROOT, "no-state")


def state_snapshot(d):
    """READ-ONLY. -> (fixture-login log lines, set of results/ and sigs/ paths for a fixture BN), or a string naming
    what could not be read. A missing dir or file is an empty snapshot; any other read error is never one."""
    lines, paths = 0, set()
    try:
        try:
            with open(os.path.join(d, "log.jsonl"), "rb") as f:
                for raw in f:
                    try:
                        login = json.loads(raw).get("login", "")
                    except (ValueError, AttributeError):
                        continue
                    if isinstance(login, str) and FIXTURE_LOGIN_RE.search(login):
                        lines += 1
        except FileNotFoundError:
            pass
        for top in ("results", "sigs"):
            for bn in FIXTURE_BNS:
                base = os.path.join(d, top, bn)
                if not os.path.lexists(base):
                    continue
                paths.add(top + "/" + bn)
                for dirpath, dirs, files in os.walk(base, onerror=_raise):
                    for e in dirs + files:
                        paths.add(os.path.relpath(os.path.join(dirpath, e), d))
    except OSError as ex:
        return "cannot be read (%s)" % type(ex).__name__
    return lines, paths


def _raise(ex):
    raise ex


INVOKING_SNAPSHOT = state_snapshot(INVOKING_STATE)
os.mkdir(SENTINEL_HOME, 0o700)
os.environ["HOME"] = SENTINEL_HOME
os.environ["NOWHERE_DESK_STATE"] = SENTINEL_STATE
BASE_ENV = dict(os.environ)

try:
    _spec = importlib.util.spec_from_file_location("release_desk", DESK_PATH)
    desk = importlib.util.module_from_spec(_spec)
    _spec.loader.exec_module(desk)
except BaseException:
    shutil.rmtree(ROOT, ignore_errors=True)
    raise

NAME = "desk.example.ts.net"
LOGIN = "chester@example.com"
OTHER = LOGIN.replace("chester", "operator")   # a second fixture login: never the maintainer
GOOD = {"Host": NAME, "Tailscale-User-Login": LOGIN, "Origin": "https://" + NAME}
BN = "2026112001"
COMMIT = "3f2a9c1d"
VERSION = "0.5.60"
GOOD_SIG = "R" * 86
EDGE = "https://installer.example"   # the public checks' fixture installer base (a reserved name)
MARKER = "zz-manifest-marker-1773"

PASS = "corr3ct horse-\u00e9 battery"
PASS_SHA = hashlib.sha256(PASS.encode("utf-8")).hexdigest()

# The bound on every wait for a stub child to start (a FIFO select) and for a signing session to end. Only a failure
# reaches it, so it is set well past any start a loaded box can delay: a 10 s bound failed a passing test under a full
# 10-lane run. Every stub wait that a passing test ends runs 1800 x 0.05 s = 90 s, START_WAIT + 30 s, so a slow test
# never finds the child gone before it asserts.
START_WAIT = 60
STUB_WAIT = 90   # the stubs' 1800 x 0.05 s waits, in seconds

SIGN_STUB = r"""#!/bin/bash
if [ "$1" = --preflight-only ]; then
printf '%s\n' "$*" > "$FIX/sign.argv"
cat "$FIX/pf.stdout"
cat "$FIX/pf.stderr" >&2
if [ -e "$FIX/block" ]; then
  exec 3<>"$FIX/started.fifo"; printf x >&3
  i=0; while [ ! -e "$FIX/release" ] && [ $i -lt 1800 ]; do sleep 0.05; i=$((i+1)); done
  [ -e "$FIX/release" ] || exit 3
fi
exit "$(cat "$FIX/pf.rc")"
fi
printf '%s\n' "$*" > "$FIX/sign.argv"
compgen -e | sort > "$FIX/sign.env"
if [ -t 0 ]; then echo yes > "$FIX/sign.tty"; else echo no > "$FIX/sign.tty"; fi
if ( exec 9</dev/tty ) 2>/dev/null; then echo yes > "$FIX/sign.ctty"; else echo no > "$FIX/sign.ctty"; fi
p=$$; : > "$FIX/sign.chain"
# the parent pid is the 2nd field after the LAST ") ": a process name may hold spaces (a CI runner's does)
while [ "$p" -gt 1 ]; do echo "$p" >> "$FIX/sign.chain"; p=$(sed 's/.*) //' "/proc/$p/stat" | cut -d' ' -f2); done
mode=$(cat "$FIX/sign.mode")
shift 2
if [ "$mode" = refuse ]; then
  echo "REFUSING: lynx: keys: a key is missing" >&2
  echo "REFUSING: tokay: ring: no ring conf" >&2
  echo "sign-release: preflight refused (2 check(s)) -- nothing was signed" >&2
  X=""; IFS= read -rs -t 1 X; echo "${#X}" > "$FIX/sign.late"
  exit 1
fi
if [ "$mode" = slowterm ]; then
  if [ -e "$FIX/startdelay" ]; then sleep "$(cat "$FIX/startdelay")"; fi
  trap 'exec 3<>"$FIX/started.fifo"; printf x >&3
    i=0; while [ ! -e "$FIX/release" ] && [ $i -lt 1800 ]; do sleep 0.05; i=$((i+1)); done
    echo t > "$FIX/termed"; exit 143' TERM
fi
printf 'passphrase for the release keys (one prompt for %d device(s)): ' "$#" >&2
PW=""
if [ "$mode" = echo ]; then IFS= read -r -t 10 PW; else IFS= read -rs -t 10 PW; fi
echo >&2
printf '%s' "$PW" | sha256sum | cut -d' ' -f1 >> "$FIX/sign.got"
Y=""; IFS= read -rs -t 0.3 Y; [ -n "$Y" ] && echo extra >> "$FIX/sign.got"
unset PW Y
case "$mode" in
  happy|echo)
    for a in "$@"; do d=${a%%:*}; echo "== $d: finalize (BUILD_DATETIME 1) =="; echo "== $d RELEASE DONE -- /x =="; done
    for a in "$@"; do echo "  ${a%%:*} signed"; done
    exit 0 ;;
  wrong)
    echo "the passphrase does not open /x/keys/lynx/releasekey.pk8 -- nothing was signed" >&2
    exit 1 ;;
  partial)
    echo "== lynx: finalize (BUILD_DATETIME 1) =="; echo "== lynx RELEASE DONE -- /x =="
    echo "== tokay: finalize (BUILD_DATETIME 1) =="
    echo "sign-release: tokay FAILED (exit 1); the next device runs" >&2
    exec 3<>"$FIX/started.fifo"; printf x >&3
    i=0; while [ ! -e "$FIX/release" ] && [ $i -lt 1800 ]; do sleep 0.05; i=$((i+1)); done
    echo "  lynx signed"; echo "  tokay FAILED"
    exit 1 ;;
  bothfail)
    for a in "$@"; do d=${a%%:*}; echo "== $d: finalize (BUILD_DATETIME 1) =="; echo "sign-release: $d FAILED (exit 1)" >&2; done
    for a in "$@"; do echo "  ${a%%:*} FAILED"; done
    exit 1 ;;
  slowterm)
    i=0; while [ $i -lt 1800 ]; do sleep 0.05; i=$((i+1)); done
    exit 3 ;;
  block)
    trap 'echo t > "$FIX/termed"; exit 143' TERM
    echo "== ${1%%:*}: finalize (BUILD_DATETIME 1) =="
    i=0; while [ ! -e "$FIX/release" ] && [ $i -lt 1800 ]; do sleep 0.05; i=$((i+1)); done
    exit 3 ;;
esac
exit 9
"""

VERIFY_STUB = r"""#!/bin/bash
printf '%s\n' "$*" > "$FIX/verify.argv"
printf '%s\n' "$TREE" > "$FIX/verify.tree"
cat "$FIX/vf.stdout"
exit "$(cat "$FIX/vf.rc")"
"""

AGENT_STUB = r"""#!/bin/bash
if [ "$1" = ota-check ]; then
  printf '%s %s\n' "$NOWHERE_OTA_VERSION_REF" "${S3_SECRET_KEY:+secret-exported}" >> "$FIX/mark.calls"
  m=$(cat "$FIX/marker")
  case "$m" in
    absent) echo "ota-check: no published OS version"; exit 3 ;;
    unreadable) echo "ota-check: s3: 403 Forbidden"; exit 2 ;;
    *) echo "ota-check: UPDATE -> $m"; exit 0 ;;
  esac
fi
( IFS=$'\x1f'; printf '%s\n' "$*" ) >> "$FIX/agent.argv"
if [ -e "$FIX/agentblock" ]; then
  ok=1; [ "$(cat "$3")" = "$(cat "$FIX/good.sig")" ] && cmp -s "$2" "$FIX/good.manifest" || ok=0
  exec 3<>"$FIX/agent.fifo"; printf x >&3
  i=0; while [ ! -e "$FIX/agentgo" ] && [ $i -lt 1800 ]; do sleep 0.05; i=$((i+1)); done
  [ -e "$FIX/agentgo" ] && [ $ok = 1 ] && { echo "ota-release-check: ok"; exit 0; }
  exit 1
fi
if [ "$(cat "$3")" = "$(cat "$FIX/good.sig")" ] && cmp -s "$2" "$FIX/good.manifest"; then
  echo "ota-release-check: $4 $5 severity - published 2026-11-20 due-if-seen-today -"; exit 0
fi
echo "ota-release-check: $2: the release signature does not verify"; exit 1
"""

# The canary's OTA (NWP-20261224-15). The stub e4-ota-publish.sh records its argv (fields split by \x1f), its
# environment's NAMES, each call and its device in $FIX/ota.order, then prints the lines of $FIX/ota.mode.<dev>, or of
# $FIX/ota.mode when the device has none. It never prints the store conf.
OTA_STUB = r"""#!/bin/bash
( IFS=$'\x1f'; printf '%s\n' "$*" ) > "$FIX/ota.argv"
compgen -e | sort > "$FIX/ota.env"
echo x >> "$FIX/ota.calls"
echo $$ > "$FIX/ota.pid"
dev=$2; zip=$3; ver=$4; base=$(basename "$zip")
echo "$dev" >> "$FIX/ota.order"
modef=$FIX/ota.mode; [ -e "$modef.$dev" ] && modef=$modef.$dev
mode=$(cat "$modef")
if [ "$mode" = block ] || [ "$mode" = hang ]; then
  exec 3<>"$FIX/ota.fifo"; printf x >&3
  i=0; while [ ! -e "$FIX/release" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
  [ "$mode" = hang ] && exit 7
  mode=happy
fi
case "$mode" in
  happy|noline|nosig)
    echo "[e4-ota-publish] device $dev (payload ref os-$dev, marker ota/$dev/version); publishing $ver to the 'stable' ring"
    echo "ota-notes-put: ota/notes/$dev/$ver = 0123456789ab (3 point(s))"
    if [ "$mode" = nosig ]; then
      echo "[e4-ota-publish] no signed manifest at /x/$dev-manifest.json.sig -- an ordinary release, so phones read it as not mandatory"
    else
      echo "ota-release-put: ota/release/$dev/$ver = abcdef012345"
    fi
    echo "ota-mark: ota/$dev/version = $ver"
    [ "$mode" = noline ] || echo "[e4-ota-publish] published $base as os-$dev, version $ver on the 'stable' ring (ref ota/$dev/version, was 0.5.59)"
    exit 0 ;;
  refuse-notes)
    echo "refusing: no OTA notes for $ver at core/vendor-common/etc/ota-notes/$ver"
    echo "          (draft them from the merged PRs, Chester edits; format in that directory's README)"
    exit 2 ;;
  refuse-chain)
    echo "[e4-ota-publish] device $dev (payload ref os-$dev, marker ota/$dev/version); publishing $ver to the 'stable' ring"
    echo "refusing: 0.5.60 (this release's previous) has no published notes for $dev, so the chain would break."
    echo "          Publish that version's notes first, or pass --first-notes if $ver genuinely starts the chain."
    exit 2 ;;
  refuse-mandatory)
    echo "[e4-ota-publish] device $dev (payload ref os-$dev, marker ota/$dev/version); publishing $ver to the 'stable' ring"
    echo "refusing: $ver is flagged required (editions/endospore/ota-mandatory/$ver),"
    echo "          but there is no signed manifest at /x/$dev-manifest.json.sig. Copy the .sig the operator machine produced back"
    echo "          beside the manifest: without it no phone would ever learn this update is required."
    exit 2 ;;
  fail)
    echo "[e4-ota-publish] device $dev (payload ref os-$dev, marker ota/$dev/version); publishing $ver to the 'stable' ring"
    echo "push: the store answered 500"
    exit 1 ;;
esac
exit 9
"""
# The storefront's forced command (NWP-20261225-24), reached through a stub `ssh` first on PATH. It records its argv
# (fields split by \x1f), its environment's NAMES, its stdin, each call and its pid, then answers as $FIX/ssh.mode says.
INSTALLER_SSH_STUB = r"""#!/bin/bash
( IFS=$'\x1f'; printf '%s\n' "$*" ) > "$FIX/ssh.argv"
compgen -e | sort > "$FIX/ssh.env"
echo x >> "$FIX/ssh.calls"
echo $$ > "$FIX/ssh.pid"
cat > "$FIX/ssh.stdin"
cmd="${@: -1}"; set -- $cmd; dev=$3
mode=$(cat "$FIX/ssh.mode")
case "$mode" in
  ok|ok-without-line)
    echo "publish: endospore/$dev build=BNX (storefront-hosted) -> /srv/x/$dev"
    echo "  image    10 bytes  0123  /install/endospore/$dev/x/img/factory.zip"
    echo "other noise"
    echo "  served manifest build : BNX  (want BNX)"
    [ "$mode" = ok ] && echo "publish: OK -- endospore/$dev build BNX is live and verified at the origin"
    echo "publish: NOTE <b>cached</b>"
    exit 0 ;;
  100) echo "nowhere-publish-installer-shell: denied: 'x'" >&2; exit 100 ;;
  101) echo "nowhere-publish-installer-shell: bad input" >&2; exit 101 ;;
  102) echo "nowhere-publish-installer-shell: busy" >&2; exit 102 ;;
  255) echo "ssh: connect to host store.example port 22: Connection refused" >&2; exit 255 ;;
  same-version)
    echo "publish: version 0.5.60 is already published with a different zip (a vs b); the edge caches that URL immutable for a year, so republishing under the same version would serve the old bytes -- rebuild under a new build number, or set FORCE=1 and purge the CDN URL" >&2
    exit 1 ;;
  die) echo "publish: lynx-manifest.json names build 2026112000, not BNX" >&2; exit 1 ;;
  hang)
    i=0; while [ ! -e "$FIX/release" ] && [ $i -lt 1800 ]; do sleep 0.05; i=$((i+1)); done
    exit 7 ;;
esac
exit 9
""".replace("BNX", BN)
OTA_SECRET = "zz-store-secret-5519"   # the fixture store conf's S3_SECRET_KEY: it must never leave the conf's child
OTA_VERSION = "0.5.61"                # the canary's signed build


# The stub ci/gen-sbom.py of the fixture's git repo. It records its argv and whether python3 ran it isolated (-I),
# then acts on $FIX/gensbom.mode: "ok" writes the -o file, "refuse" prints two REFUSED lines and exits 1.
GENSBOM_STUB = r"""import json, os, sys
fix = os.environ["FIX"]
with open(os.path.join(fix, "gensbom.calls"), "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "isolated": sys.flags.isolated}) + "\n")
mode = open(os.path.join(fix, "gensbom.mode")).read().strip()
if mode == "refuse":
    sys.stderr.write("gen-sbom: reading core/agent/go.mod\n")
    sys.stderr.write("gen-sbom: REFUSED -- core/agent/go.mod: example.org/m v1.0.0 has no row\n")
    sys.stderr.write("gen-sbom: REFUSED -- default-apps.manifest: a second refusal\n")
    sys.exit(1)
with open(sys.argv[sys.argv.index("-o") + 1], "w") as f:
    f.write('{"spdxVersion": "SPDX-2.3"}\n')
"""
BN2 = "2026112002"
assert {BN, BN2} <= set(FIXTURE_BNS)   # the guard counts the invoking dir's entries for every fixture BN
SBOM_VERSION = "0.5.61"   # the signed artifacts' version; the fixture's manifests say VERSION
GIT_ENV = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
GIT_ID = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]


def write(path, data, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb" if isinstance(data, bytes) else "w") as f:
        f.write(data)
    if mode is not None:
        os.chmod(path, mode)


def read(path, mode="r"):
    with open(path, mode) as f:
        return f.read()


def sock_dir():
    """A 0700 directory under ROOT, short enough for an AF_UNIX path even inside a --mutate child."""
    d = tempfile.mkdtemp(dir=ROOT, prefix="s")
    os.chmod(d, 0o700)
    return d


def sock_path(d):
    p = os.path.join(d, "d.sock")
    assert len(p.encode()) <= 107, "TMPDIR is too long for an AF_UNIX socket path: " + p
    return p


def restore_base_env():
    os.environ.clear()
    os.environ.update(BASE_ENV)


class UnixConnection(http.client.HTTPConnection):
    def __init__(self, path):
        http.client.HTTPConnection.__init__(self, "localhost", timeout=30)
        self.unix_path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.unix_path)


class DeskTest(unittest.TestCase):
    def setUp(self):
        self.fix = tempfile.mkdtemp(dir=ROOT)
        f = self.fix
        self.repo, self.tree, self.state = f + "/repo", f + "/tree", f + "/state"
        self.agent = f + "/agent"
        b = self.repo + "/editions/endospore/build"
        write(b + "/sign-release.sh", SIGN_STUB, 0o755)
        write(b + "/verify-release.sh", VERIFY_STUB, 0o755)
        os.makedirs(self.repo + "/editions/endospore/ota-mandatory")
        write(self.agent, AGENT_STUB, 0o755)
        # The REAL check-agent-fresh.sh (NWP-20261220-27), over a fixture core/agent older than the stub agent: it
        # resolves core/agent from its own path, so the fixture repo's copy reads the fixture's source.
        shutil.copyfile(FRESH_SCRIPT, b + "/check-agent-fresh.sh")
        self.assertEqual(read(b + "/check-agent-fresh.sh", "rb"), read(FRESH_SCRIPT, "rb"))
        self.now = int(time.time())
        os.utime(self.agent, (self.now, self.now))
        self.age("core/agent/main.go", -60)
        write(f + "/good.sig", GOOD_SIG)
        self.devs = ["lynx", "tokay"]
        for d in self.devs:
            zip_bytes = os.urandom(4096)
            write(self.webfactory(d), zip_bytes)
            write(self.manifest(d), self.manifest_bytes(zip_bytes, dev=d))
        write(f + "/good.manifest", read(self.manifest("lynx"), "rb"))
        write(f + "/pf.stdout", "")
        write(f + "/pf.stderr", "the script's own words\n")
        write(f + "/pf.rc", "0")
        write(f + "/vf.stdout", "")
        write(f + "/vf.rc", "0")
        write(f + "/sign.mode", "happy")
        os.environ.pop("NOWHERE_DESK_MAINTAINER", None)   # each maintainer test names its own
        os.environ.pop("NOWHERE_AGENT_SRC", None)   # it would override the script's own core/agent
        os.environ.update({"NOWHERE_DESK_STATE": self.state, "ENDOSPORE_TREE": self.tree,
                           "ENDOSPORE_REPO": self.repo, "NOWHERE_AGENT": self.agent, "FIX": f})
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(desk.cmd_open([BN, COMMIT, "lynx", "tokay:out-x"]), 0)
        self.srv = desk.make_server(NAME, 0, 900)
        self.port = self.srv.server_address[1]
        self.thr = threading.Thread(target=self.srv.serve_forever, args=(0.05,), daemon=True)
        self.thr.start()
        self.replies = []

    def tearDown(self):
        try:
            write(self.fix + "/release", "")
            self.wait_session()
            self.srv.shutdown()
            self.srv.server_close()
        finally:
            restore_base_env()   # the sentinels, even when wait_session fails: never the invoking environment

    # ---- fixture helpers ----
    def rel(self, d):
        return "%s/releases/%s/release-%s-%s" % (self.tree, BN, d, BN)

    def manifest(self, d):
        return "%s/%s-manifest-%s.json" % (self.rel(d), d, BN)

    def sig(self, d):
        return self.manifest(d) + ".sig"

    def webfactory(self, d):
        return "%s/%s-webfactory-%s.zip" % (self.rel(d), d, BN)

    @staticmethod
    def manifest_bytes(zip_bytes, extra="", dev="lynx", url=None):
        m = {"edition": "endospore", "build": BN, "notes": MARKER,
             "images": [{"partition": "factory", "size": len(zip_bytes),
                         "sha256": hashlib.sha256(zip_bytes).hexdigest(),
                         "url": url or "/install/endospore/%s/%s/img/factory.zip" % (dev, VERSION)}],
             "ota": {"version": VERSION, "severity": "ordinary"}}
        return (json.dumps(m, indent=1) + extra + "\n").encode()

    def req(self, method, path, headers=None, body=None, conn=None):
        c = conn() if conn else http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        h = dict(GOOD if headers is None else headers)
        if isinstance(body, (dict, list)):
            body = json.dumps(body).encode()
            h.setdefault("Content-Type", "application/json")
        c.putrequest(method, path, skip_host=True, skip_accept_encoding=True)
        for k, v in h.items():
            c.putheader(k, v)
        if body is not None or method == "POST":
            c.putheader("Content-Length", str(len(body or b"")))
        c.endheaders(body)
        r = c.getresponse()
        data = r.read()
        c.close()
        return r.status, dict((k.lower(), v) for k, v in r.getheaders()), data

    def post_sig(self, sig=GOOD_SIG, dev="lynx", headers=None):
        st, h, d = self.req("POST", "/api/signatures", headers, {"bn": BN, "device": dev, "sig": sig})
        return st, json.loads(d)

    def pf(self, stdout, rc=0):
        write(self.fix + "/pf.stdout", stdout)
        write(self.fix + "/pf.rc", str(rc))
        st, _, d = self.req("POST", "/api/release/%s/preflight" % BN)
        self.assertEqual(st, 200, d)
        return json.loads(d)

    def page(self):
        st, _, d = self.req("GET", "/release/" + BN)
        self.assertEqual(st, 200)
        return d.decode()

    def rstate(self):
        rec = desk.load_release(BN)
        return desk.release_state(rec)

    def age(self, rel, delta):
        """Write the fixture repo's file rel when it is absent, and set its mtime delta seconds from the agent's."""
        p = self.repo + "/" + rel
        if not os.path.exists(p):
            write(p, "package main\n")
        os.utime(p, (self.now + delta, self.now + delta))

    def agent_calls(self):
        p = self.fix + "/agent.argv"
        return read(p).splitlines() if os.path.exists(p) else []

    def log(self):
        return [json.loads(l) for l in read(self.state + "/log.jsonl").splitlines()]

    def verify_all_pass(self):
        write(self.fix + "/vf.stdout", "head\n== lynx ==\n    ok    a\n== tokay ==\n    ok    b\n")
        st, _, d = self.req("POST", "/api/release/%s/verify" % BN)
        self.assertEqual(json.loads(d)["devices"], {"lynx": "pass", "tokay": "pass"})

    ALL_OK = "PREFLIGHT\tOK\t-\tcommit\tcommit found\nPREFLIGHT\tOK\tlynx\tsource-commit\tat 3f2a9c1\n" \
             "PREFLIGHT\tOK\ttokay\tkeys\tkeys complete\n"

    # ---- the gate ----
    def test_no_login_header_is_403(self):
        h = dict(GOOD)
        del h["Tailscale-User-Login"]
        self.assertEqual(self.req("GET", "/", h)[0], 403)
        self.assertEqual(self.req("GET", "/")[0], 200)

    def test_wrong_host_is_403(self):
        self.assertEqual(self.req("GET", "/", dict(GOOD, Host="evil.example"))[0], 403)
        self.assertEqual(self.req("GET", "/", dict(GOOD, Host="127.0.0.1:%d" % self.port))[0], 200)

    def test_cross_origin_post_to_preflight_is_403(self):
        p = "/api/release/%s/preflight" % BN
        self.assertEqual(self.req("POST", p, dict(GOOD, Origin="https://evil.example"))[0], 403)
        h = dict(GOOD)
        del h["Origin"]
        self.assertEqual(self.req("POST", p, h)[0], 403)
        self.assertFalse(os.path.exists(self.fix + "/sign.argv"))

    def test_open_refusals(self):
        for argv in (["202611200", COMMIT, "lynx"], ["2026112099", COMMIT, "Lynx"],
                     ["2026112099", COMMIT, "lynx", "lynx"], ["2026112099", COMMIT, "lynx:"],
                     ["2026112099", "xyz", "lynx"], ["2026112099", "abcdef", "lynx"],
                     ["2026112099", "a" * 41, "lynx"], ["2026112099", COMMIT]):
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(desk.cmd_open(argv), 2, argv)
        self.assertEqual(os.listdir(self.state + "/releases"), [BN + ".json"])
        with contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(desk.cmd_open([BN, COMMIT, "lynx"]), 1)
        rec = json.loads(read(self.state + "/releases/%s.json" % BN))
        self.assertEqual(rec["devices"], [{"device": "lynx"}, {"device": "tokay", "out": "out-x"}])
        self.assertEqual(os.stat(self.state).st_mode & 0o777, 0o700)

    # ---- preflight ----
    def test_preflight_all_ok_is_ready(self):
        r = self.pf(self.ALL_OK + "PREFLIGHT\tPASS\n")
        self.assertTrue(r["ready"])
        self.assertEqual(self.rstate(), "ready to sign")
        self.assertEqual(read(self.fix + "/sign.argv").strip(), "--preflight-only %s %s lynx tokay:out-x" % (BN, COMMIT))

    def test_rc0_with_one_fail_line_is_not_ready(self):
        r = self.pf(self.ALL_OK + "PREFLIGHT\tFAIL\tlynx\tsource-commit\tHEAD is 9b10e44\nPREFLIGHT\tPASS\n")
        self.assertFalse(r["ready"])
        self.assertEqual(self.rstate(), "waiting for preflight")
        self.assertIn(desk.CHECK_WORDS["source-commit"].replace("'", "&#x27;"), self.page())

    def test_warn_is_not_red(self):
        r = self.pf(self.ALL_OK + "PREFLIGHT\tWARN\ttokay\ttmpdir\t21 GiB free\nPREFLIGHT\tPASS\n")
        self.assertTrue(r["ready"])
        self.assertIn("<tr class=warn>", self.page())

    def test_garbled_line_is_red(self):
        r = self.pf(self.ALL_OK + "PREFLIGHT OK lynx keys spaces-not-tabs\nPREFLIGHT\tPASS\n")
        self.assertFalse(r["ready"])
        self.assertFalse(r["readable"])
        self.assertIn("could not be read", self.page())
        r = self.pf(self.ALL_OK)
        self.assertFalse(r["ready"])
        self.assertFalse(r["readable"])

    def test_rc1_is_red(self):
        r = self.pf(self.ALL_OK + "PREFLIGHT\tPASS\n", rc=1)
        self.assertFalse(r["ready"])
        self.assertFalse(r["readable"])
        self.assertIn("could not be read", self.page())

    def test_unknown_id_shows_script_text(self):
        self.pf(self.ALL_OK + "PREFLIGHT\tFAIL\t-\tnewcheck\tthe new check says no\nPREFLIGHT\tREFUSED\t1\n", rc=1)
        self.assertIn("the new check says no", self.page())

    # ---- the wait for a stub child's start byte (NWP-20270106-08) ----
    def wait_started(self, fd, threads, what, said, replies, wait=START_WAIT):
        """Read the start byte a stub child writes to the FIFO fd while threads, all started, run the requests that
        start it. A request that has answered can no longer start the child, so once every thread has ended an empty
        FIFO fails at once; otherwise the wait fails at its bound. what and said name the child and the replies."""
        deadline = time.monotonic() + wait
        while True:
            # read BEFORE the look at the FIFO: a child that started just before its request answered still counts
            ended = not any(t.is_alive() for t in threads)
            left = max(0.0, deadline - time.monotonic())
            if select.select([fd], [], [], 0 if ended else min(0.05, left))[0]:
                break
            if ended:
                self.fail("%s did not start and its request has answered (%s: %r)" % (what, said, replies))
            if not left:
                self.fail("%s did not start within %g s (%s: %r)" % (what, wait, said, replies))
        self.assertEqual(os.read(fd, 1), b"x")

    def start_fifo(self):
        """-> (path, read end) of a FIFO that no stub writes to; the read end is closed after the test."""
        fifo = self.fix + "/helper.fifo"
        os.mkfifo(fifo)
        fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
        self.addCleanup(os.close, fd)
        return fifo, fd

    def test_a_wait_ends_when_its_request_has_answered(self):
        _, fd = self.start_fifo()
        t = threading.Thread(target=lambda: None)
        t.start()
        t.join()
        with self.assertRaises(self.failureException) as c:
            self.wait_started(fd, [t], "the child", "reply", [403], wait=1)
        self.assertEqual(str(c.exception), "the child did not start and its request has answered (reply: [403])")

    def test_a_wait_returns_on_the_start_byte(self):
        fifo, fd = self.start_fifo()
        go = threading.Event()

        def request():
            write(fifo, "x")
            go.wait(START_WAIT)
        t = threading.Thread(target=request)
        t.start()
        try:
            self.wait_started(fd, [t], "the child", "reply", [])   # the request still runs
        finally:
            go.set()
            t.join()
        # the byte is already there and the request has ended: that is a start, not an answer without one
        t = threading.Thread(target=write, args=(fifo, "x"))
        t.start()
        t.join()
        self.wait_started(fd, [t], "the child", "reply", [])

    def test_a_wait_with_a_live_request_runs_to_its_bound(self):
        _, fd = self.start_fifo()
        go = threading.Event()
        live = threading.Thread(target=go.wait, args=(START_WAIT,))
        ended = threading.Thread(target=lambda: None)
        for t in (live, ended):
            t.start()
        ended.join()
        t0 = time.monotonic()
        try:
            with self.assertRaises(self.failureException) as c:
                self.wait_started(fd, [ended, live], "the child", "reply", [], wait=0.5)
            waited = time.monotonic() - t0
        finally:
            go.set()
            live.join()
        self.assertGreaterEqual(waited, 0.5)
        self.assertEqual(str(c.exception), "the child did not start within 0.5 s (reply: [])")

    def test_second_child_is_409(self):
        self.req("GET", "/api/manifests")
        fifo = self.fix + "/started.fifo"
        os.mkfifo(fifo)
        write(self.fix + "/block", "")
        write(self.fix + "/pf.stdout", self.ALL_OK + "PREFLIGHT\tPASS\n")
        fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
        first = []
        t = threading.Thread(target=lambda: first.append(self.req("POST", "/api/release/%s/preflight" % BN)))
        try:
            t.start()
            self.wait_started(fd, [t], "the preflight child", "first reply", first)
            st, _, d = self.req("POST", "/api/release/%s/verify" % BN)
            self.assertEqual((st, json.loads(d)), (409, {"error": "busy"}))
            self.assertEqual(self.post_sig()[0], 409)
            self.assertFalse(os.path.exists(self.sig("lynx")))
        finally:
            write(self.fix + "/release", "")
            os.close(fd)
            t.join(30)
        self.assertFalse(t.is_alive())
        self.assertEqual(first[0][0], 200)

    # ---- verify ----
    def test_verify_parse_both_ways(self):
        self.verify_all_pass()
        self.assertEqual(read(self.fix + "/verify.tree").strip(), self.tree)
        self.assertEqual(read(self.fix + "/verify.argv").strip(), "%s lynx tokay" % BN)
        write(self.fix + "/vf.stdout", "== lynx ==\n    ok    a\n== tokay ==\n    ok    b\n    FAIL  c\n")
        write(self.fix + "/vf.rc", "1")
        st, _, d = self.req("POST", "/api/release/%s/verify" % BN)
        self.assertEqual(json.loads(d)["devices"], {"lynx": "fail", "tokay": "fail"})
        self.assertEqual(desk.parse_verify(0, "== lynx ==\n    ok    a\n== tokay ==\n    ok    b\n    FAIL  c\n",
                                           ["lynx", "tokay"]), {"lynx": "pass", "tokay": "fail"})
        self.assertEqual(desk.parse_verify(0, "== lynx ==\n    ok    a\n== tokay ==\nnothing\n", ["lynx", "tokay"]),
                         {"lynx": "pass", "tokay": "fail"})

    # ---- the SBOM (§9.2 step 3, §9.4 check 9, NWP-20261217-30) ----
    def git(self, *args):
        return subprocess.run(["git", "-C", self.repo] + GIT_ID + list(args), check=True, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL).stdout.decode().strip()

    def sbom_fixture(self, commit=None, versions=None, sources=None):
        """The fixture's repo as a git repo with the stub gen-sbom.py, at one commit; a second release BN2 opened at
        that HEAD (or `commit`); and per device a signed target_files.zip holding the version and source commit.
        -> HEAD."""
        os.environ.update(GIT_ENV)
        write(self.repo + "/ci/gen-sbom.py", GENSBOM_STUB)
        write(self.repo + "/tracked.txt", "one\n")
        write(self.fix + "/gensbom.mode", "ok")
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "fixture")
        head = self.git("rev-parse", "HEAD")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(desk.cmd_open([BN2, commit or head[:12], "lynx", "tokay"]), 0)
        for i, d in enumerate(self.devs):
            self.target_files(d, (versions or [SBOM_VERSION] * 2)[i], (sources or [head] * 2)[i])
        return head

    def target_files(self, d, version, source):
        p = "%s/releases/%s/release-%s-%s/%s-target_files.zip" % (self.tree, BN2, d, BN2, d)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with zipfile.ZipFile(p, "w") as z:
            z.writestr("SYSTEM/build.prop", "ro.build.version.incremental=%s\n" % BN2)
            if version is not None:
                z.writestr("SYSTEM/etc/nowhere-ota-version", version + "\n")
            z.writestr("SYSTEM/etc/nowhere/source-commit", source + "\n")

    def sbom_file(self, version=SBOM_VERSION):
        return "%s/releases/%s/nowhere-phone-%s-%s.spdx.json" % (self.tree, BN2, version, BN2)

    def gensbom_calls(self):
        p = self.fix + "/gensbom.calls"
        return [json.loads(l) for l in read(p).splitlines()] if os.path.exists(p) else []

    def verify2(self, out="== lynx ==\n    ok    a\n== tokay ==\n    ok    b\n", rc=0):
        write(self.fix + "/vf.stdout", out)
        write(self.fix + "/vf.rc", str(rc))
        st, _, d = self.req("POST", "/api/release/%s/verify" % BN2)
        self.assertEqual(st, 200, d)
        res = json.loads(d)
        self.assertEqual(desk.read_json(self.state + "/results/%s/verify.json" % BN2)["sbom"], res["sbom"])
        return res

    def page2(self):
        st, _, d = self.req("GET", "/release/" + BN2)
        self.assertEqual(st, 200)
        return d.decode()

    def assert_sbom_refused(self, res, reason):
        self.assertEqual(res["sbom"], {"result": "not written", "file": "", "reason": reason})
        self.assertEqual(self.gensbom_calls(), [])
        self.assertFalse(os.path.exists(self.sbom_file()))
        self.assertIn("SBOM not written: " + reason, self.page2())

    def test_sbom_written_when_every_device_passes(self):
        head = self.sbom_fixture()
        write(self.repo + "/untracked.txt", "an untracked file is not a modified checkout\n")
        res = self.verify2()
        self.assertEqual(res["devices"], {"lynx": "pass", "tokay": "pass"})
        name = os.path.basename(self.sbom_file())
        self.assertEqual(res["sbom"], {"result": "written", "file": name, "reason": ""})
        self.assertTrue(os.path.isfile(self.sbom_file()))
        calls = self.gensbom_calls()
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0]["isolated"], 1, "python3 runs gen-sbom.py without -I")
        a = calls[0]["argv"]
        self.assertEqual(a[:8], ["--repo", self.repo, "--version", SBOM_VERSION, "--build", BN2, "--created", a[7]])
        self.assertRegex(a[7], r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")
        self.assertEqual(a[8:], ["-o", self.sbom_file()])
        self.assertNotIn(VERSION, a)   # the artifact's version, not the manifests' or the checkout's
        page = self.page2()
        self.assertIn("SBOM written: " + name, page)
        self.assertIn("/release/%s/details/sbom" % BN2, page)
        self.assertIn(("sbom", BN2, "written"), [(l["action"], l["bn"], l["result"]) for l in self.log()])
        self.assertEqual(self.git("rev-parse", "HEAD"), head)

    def test_sbom_skipped_when_a_device_fails(self):
        self.sbom_fixture()
        res = self.verify2("== lynx ==\n    ok    a\n== tokay ==\n    ok    b\n    FAIL  c\n", 1)
        self.assertEqual(res["devices"], {"lynx": "fail", "tokay": "fail"})
        self.assertEqual(res["sbom"], {"result": "skipped", "file": "", "reason": ""})
        self.assertEqual(self.gensbom_calls(), [], "gen-sbom ran after a failed device")
        self.assertFalse(os.path.exists(self.sbom_file()))
        self.assertNotIn("SBOM", self.page2())
        self.assertIn(("sbom", BN2, "skipped"), [(l["action"], l["bn"], l["result"]) for l in self.log()])

    def test_sbom_versions_differ(self):
        self.sbom_fixture(versions=[SBOM_VERSION, "0.5.62"])
        self.assert_sbom_refused(self.verify2(), "versions differ")
        self.assertFalse(os.path.exists(self.sbom_file("0.5.62")))

    def test_sbom_artifact_and_version_refusals(self):
        head = self.sbom_fixture(versions=[SBOM_VERSION, None])
        self.assert_sbom_refused(self.verify2(), "artifact unreadable")
        os.unlink("%s/releases/%s/release-tokay-%s/tokay-target_files.zip" % (self.tree, BN2, BN2))
        self.assert_sbom_refused(self.verify2(), "artifact unreadable")
        write("%s/releases/%s/release-tokay-%s/tokay-target_files.zip" % (self.tree, BN2, BN2), b"not a zip")
        self.assert_sbom_refused(self.verify2(), "artifact unreadable")
        for d in self.devs:
            self.target_files(d, "0.5.61.1", head)
        self.assert_sbom_refused(self.verify2(), "version not X.Y.Z")
        self.target_files("tokay", SBOM_VERSION, "b" * 40)
        self.target_files("lynx", SBOM_VERSION, head)
        self.assert_sbom_refused(self.verify2(), "source commits differ")
        for d in self.devs:
            self.target_files(d, SBOM_VERSION, head[:12])
        self.assert_sbom_refused(self.verify2(), "source commits differ")

    def test_sbom_head_not_the_source_commit(self):
        head = self.sbom_fixture(sources=["a" * 40] * 2)
        self.assertNotEqual(head, "a" * 40)
        self.assert_sbom_refused(self.verify2(), "checkout not at the source commit")

    def test_sbom_head_not_the_release_commit(self):
        self.sbom_fixture(commit="0123abcd")
        self.assert_sbom_refused(self.verify2(), "checkout not at the source commit")

    def test_sbom_modified_checkout(self):
        self.sbom_fixture()
        write(self.repo + "/tracked.txt", "two\n")
        self.assert_sbom_refused(self.verify2(), "checkout modified")

    def test_sbom_existing_is_kept(self):
        self.sbom_fixture()
        write(self.sbom_file(), b"the bytes of an earlier SBOM\n")
        res = self.verify2()
        self.assertEqual(res["sbom"], {"result": "already written", "file": os.path.basename(self.sbom_file()),
                                       "reason": ""})
        self.assertEqual(read(self.sbom_file(), "rb"), b"the bytes of an earlier SBOM\n")
        self.assertEqual(self.gensbom_calls(), [], "gen-sbom ran over an existing SBOM")
        self.assertIn("SBOM already written: " + os.path.basename(self.sbom_file()), self.page2())

    def test_sbom_gen_refusal(self):
        self.sbom_fixture()
        write(self.fix + "/gensbom.mode", "refuse")
        line = "gen-sbom: REFUSED -- core/agent/go.mod: example.org/m v1.0.0 has no row"
        res = self.verify2()
        self.assertEqual(res["sbom"], {"result": "not written", "file": "", "reason": line})
        self.assertFalse(os.path.exists(self.sbom_file()))
        page = self.page2()
        self.assertIn("SBOM not written: " + line, page)
        self.assertIn("/release/%s/details/sbom" % BN2, page)
        st, _, d = self.req("GET", "/release/%s/details/sbom" % BN2)
        self.assertEqual(st, 200)
        self.assertIn("a second refusal", d.decode())
        self.assertNotIn(line, read(self.state + "/log.jsonl"))
        # a later attempt that does not run gen-sbom leaves no Details of the old refusal
        write(self.repo + "/tracked.txt", "two\n")
        self.assertEqual(self.verify2()["sbom"]["reason"], "checkout modified")
        self.assertNotIn("/details/sbom", self.page2())

    def test_sbom_older_verify_record_renders(self):
        self.sbom_fixture()
        write(self.state + "/results/%s/verify.json" % BN2,
              json.dumps({"devices": {"lynx": "pass", "tokay": "pass"}, "rc": 0, "utc": "x", "login": LOGIN}))
        page = self.page2()
        self.assertIn("lynx <span class=ok>pass</span>", page)
        self.assertNotIn("SBOM", page)

    def test_real_gen_sbom_declares_the_flags_the_desk_passes(self):
        real = os.path.join(REPO_ROOT, "ci", "gen-sbom.py")
        p = subprocess.run([sys.executable, "-I", real, "--help"], stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual(p.returncode, 0, p.stderr)
        usage = p.stdout.decode()
        for flag in ("--repo", "--version", "--build", "--created", "-o"):
            self.assertRegex(usage, r"(^|[\s\[])%s[\s\]]" % flag, flag)
        src = read(DESK_PATH)
        for flag in ('"--repo"', '"--version"', '"--build"', '"--created"', '"-o"'):
            self.assertIn(flag, src)

    # ---- CORS ----
    def test_cors_null_on_two_routes_and_absent_elsewhere(self):
        for m, p in (("GET", "/api/manifests"), ("OPTIONS", "/api/manifests"), ("OPTIONS", "/api/signatures")):
            self.assertEqual(self.req(m, p)[1].get("access-control-allow-origin"), "null", (m, p))
        st, h, _ = self.req("POST", "/api/signatures", dict(GOOD, Origin="null"), {"bn": BN, "device": "lynx",
                                                                                  "sig": GOOD_SIG})
        self.assertEqual(h.get("access-control-allow-origin"), "null")
        for m, p in (("GET", "/"), ("GET", "/release/" + BN), ("POST", "/api/release/%s/preflight" % BN),
                     ("GET", "/nothing"), ("OPTIONS", "/")):
            self.assertNotIn("access-control-allow-origin", self.req(m, p)[1], (m, p))

    # ---- signatures ----
    def test_good_sig_is_placed_with_ota_mandatory_path(self):
        self.verify_all_pass()
        st, _, d = self.req("GET", "/api/manifests")
        items = {i["device"]: i for i in json.loads(d)}
        self.assertEqual(sorted(items), ["lynx", "tokay"])
        man = read(self.manifest("lynx"), "rb")
        self.assertEqual(base64.b64decode(items["lynx"]["manifest"]), man)
        self.assertEqual(items["lynx"]["sha256"], hashlib.sha256(man).hexdigest())
        self.assertEqual(items["lynx"]["name"], "lynx-manifest-%s.json" % BN)
        self.assertEqual(self.post_sig(), (200, {"result": "placed"}))
        self.assertEqual(read(self.sig("lynx")), GOOD_SIG)
        argv = self.agent_calls()[-1].split("\x1f")
        self.assertEqual(len(argv), 6, argv)
        self.assertEqual(argv[0], "ota-release-check")
        self.assertEqual(argv[3:], ["lynx", VERSION, self.repo + "/editions/endospore/ota-mandatory/" + VERSION])
        st, _, d = self.req("GET", "/api/manifests")
        self.assertEqual([i["device"] for i in json.loads(d)], ["tokay"])
        self.assertEqual(self.post_sig(), (200, {"result": "already placed"}))
        self.assertEqual(self.rstate(), "waiting for manifest signatures")
        write(self.sig("tokay"), "x")
        self.assertEqual(self.rstate(), "manifests signed")   # done only once the bump PR exists (NWP-20261226-11)

    # ---- done only after the bump PR (§9.2 steps 10 and 11, §9.5 slice 14, NWP-20261226-11) ----
    def all_signed(self):
        self.verify_all_pass()
        for d in ("lynx", "tokay"):
            write(self.sig(d), "x")

    def index_state(self, bn):
        st, _, d = self.req("GET", "/")
        self.assertEqual(st, 200)
        m = re.search(r'<a href="/release/%s">%s</a></td><td>[^<]*</td><td>[^<]*</td><td>([^<]*)</td></tr>' % (bn, bn),
                      d.decode())
        self.assertTrue(m, d)
        return m.group(1)

    def test_state_done_only_after_the_bump(self):
        self.all_signed()
        self.assertEqual(self.rstate(), "manifests signed")
        cases = ((json.dumps({"result": "refused", "reason": "x"}).encode(), "manifests signed"),
                 (b"{not json", "manifests signed"),
                 (b"\xff\xfe", "manifests signed"),
                 (json.dumps(["opened"]).encode(), "manifests signed"),
                 (json.dumps("opened").encode(), "manifests signed"),
                 (json.dumps({"url": "x"}).encode(), "manifests signed"),
                 (json.dumps({"result": "opened"}).encode(), "done"),
                 (json.dumps({"result": "reused"}).encode(), "done"),
                 (json.dumps({"result": "already bumped"}).encode(), "done"))
        for data, want in cases:
            with self.subTest(bump=data):
                desk.write_atomic(desk.bump_path(BN), data)
                self.assertEqual(self.rstate(), want)
        os.unlink(desk.bump_path(BN))
        self.assertEqual(self.rstate(), "manifests signed")
        # the release's own page and the index show the state word, escaped, before and after
        self.assertIn("State: <b>manifests signed</b>.", self.page())
        self.assertEqual(self.index_state(BN), "manifests signed")
        desk.write_atomic(desk.bump_path(BN), json.dumps({"result": "opened"}).encode())
        self.assertIn("State: <b>done</b>.", self.page())
        self.assertEqual(self.index_state(BN), "done")
        # a real bump through the fake Gitea writes the record that makes the release done
        bn, v = self.bump_fixture()
        write(self.state + "/results/%s/verify.json" % bn, json.dumps({"devices": {d: "pass" for d in self.devs}}))
        for d in self.devs:
            write("%s/releases/%s/release-%s-%s/%s-manifest-%s.json.sig" % (self.tree, bn, d, bn, d, bn), "x")
        self.assertEqual(desk.release_state(desk.load_release(bn)), "manifests signed")
        st, j = self.bump_post(bn)
        self.assertEqual((st, j["result"]), (200, "opened"), j)
        self.assertEqual(desk.release_state(desk.load_release(bn)), "done")
        self.assertIn("State: <b>done</b>.", self.page_of(bn))

    def test_bump_record_of_another_release_does_not_count(self):
        self.all_signed()
        desk.write_atomic(desk.bump_path(BN2), json.dumps({"result": "opened"}).encode())
        self.assertEqual(self.rstate(), "manifests signed")
        self.assertEqual(self.index_state(BN), "manifests signed")

    def assert_refused(self, reply, words):
        st, j = reply
        self.assertEqual(st, 422, j)
        self.assertEqual(j["result"], "refused")
        self.assertIn(words, j["reason"])
        self.assertFalse(os.path.exists(self.sig("lynx")))
        self.assertEqual([n for n in os.listdir(self.rel("lynx")) if n.startswith(".")], [])

    def test_agent_refusal_writes_nothing(self):
        self.req("GET", "/api/manifests")
        self.assert_refused(self.post_sig("B" * 86), "phone's check")
        self.assertIn("refused: signature does not pass the phone's check", [l["result"] for l in self.log()])

    def test_no_child_inherits_the_gitea_token(self):
        # RF-001 (NWP-20261224-16): the preflight, verify and signature-check children start with child_env(), so
        # the Gitea bot's token in the Desk's env file reaches none of them. The spy is on Popen, which run() uses.
        tok = "gitea_SENTINEL_" + "Zq9" * 10
        os.environ[desk.GITEA_TOKEN_NAME] = tok
        seen, real = [], subprocess.Popen

        def spy(*a, **k):
            seen.append((list(a[0] if a else k["args"]), k.get("env")))
            return real(*a, **k)

        subprocess.Popen = spy
        try:
            self.pf(self.ALL_OK)
            self.verify_all_pass()
            self.req("GET", "/api/manifests")
            st, j = self.post_sig()
        finally:
            subprocess.Popen = real
        self.assertEqual(st, 200, j)
        argv0 = [os.path.basename(a[0]) if a[0] != "bash" else os.path.basename(a[1]) for a, _ in seen]
        for want in ("sign-release.sh", "verify-release.sh", os.path.basename(self.agent)):
            self.assertIn(want, argv0, "the spy saw no %s child" % want)
        for argv, env in seen:
            self.assertIsNotNone(env, "a child inherits the Desk's whole environment: %s" % argv)
            self.assertFalse(desk.GITEA_TOKEN_NAME in env, "the token's name reached %s" % argv)
            self.assertFalse(tok in " ".join(env.values()), "the token reached %s" % argv)
            self.assertNotIn(tok, " ".join(argv))

    def test_manifest_changed_after_handout_is_refused(self):
        self.req("GET", "/api/manifests")
        write(self.manifest("lynx"), self.manifest_bytes(read(self.webfactory("lynx"), "rb"), " "))
        write(self.fix + "/good.manifest", read(self.manifest("lynx"), "rb"))
        self.assert_refused(self.post_sig(), "changed after it was handed out")
        self.assertEqual(self.agent_calls(), [])

    def test_manifest_replaced_and_handed_out_during_the_agent_check_is_refused(self):
        # RF-001: A is handed out, the agent accepts A's signature, and meanwhile B replaces A on disk and a GET
        # records B's hash. The signature must be checked against the bytes the agent saw, so it is refused.
        self.req("GET", "/api/manifests")
        fifo = self.fix + "/agent.fifo"
        os.mkfifo(fifo)
        write(self.fix + "/agentblock", "")
        fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
        first = []
        t = threading.Thread(target=lambda: first.append(self.post_sig()))
        try:
            t.start()
            self.wait_started(fd, [t], "the agent check", "reply", first)
            write(self.manifest("lynx"), self.manifest_bytes(read(self.webfactory("lynx"), "rb"), " "))
            st, _, d = self.req("GET", "/api/manifests")
            self.assertIn("lynx", [i["device"] for i in json.loads(d)])
        finally:
            write(self.fix + "/agentgo", "")
            os.close(fd)
            t.join(30)
        self.assertFalse(t.is_alive())
        self.assert_refused(first[0], "changed after it was handed out")

    # ---- several signatures at once (NWP-20261211-23) ----
    BN2 = "2026112002"
    DEVS2 = ["lynx", "tokay", "comet", "caiman", "komodo"]

    def open_bn2(self):
        """BN2 with five devices whose webfactory zips share one byte string, so their five manifests are identical.
        good.manifest is that manifest, and every one of them is handed out."""
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(desk.cmd_open([self.BN2, COMMIT] + self.DEVS2), 0)
        zip_bytes = os.urandom(4096)
        man = self.manifest_bytes(zip_bytes)
        for d in self.DEVS2:
            write(desk.webfactory_path(self.BN2, d), zip_bytes)
            write(desk.manifest_path(self.BN2, d), man)
        write(self.fix + "/good.manifest", man)
        st, _, d = self.req("GET", "/api/manifests")
        self.assertEqual(sorted(i["device"] for i in json.loads(d) if i["bn"] == self.BN2), sorted(self.DEVS2))

    def post_sig2(self, dev):
        st, _, d = self.req("POST", "/api/signatures", None, {"bn": self.BN2, "device": dev, "sig": GOOD_SIG})
        return st, json.loads(d)

    def hold_agent(self):
        """The agent stub holds every check until agentgo exists; -> the read end of the FIFO it signals on."""
        fifo = self.fix + "/agent.fifo"
        os.mkfifo(fifo)
        write(self.fix + "/agentblock", "")
        return os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)

    def wait_agent(self, fd, threads, replies):
        self.wait_started(fd, threads, "the agent check", "replies", replies)

    def test_five_signatures_from_one_drop_are_all_placed(self):
        self.open_bn2()
        fd = self.hold_agent()
        replies = {}
        ts = [threading.Thread(target=lambda d=d: replies.__setitem__(d, self.post_sig2(d))) for d in self.DEVS2]
        try:
            for t in ts:
                t.start()
            self.wait_agent(fd, ts, replies)
            # One signature is in the agent check and the four others wait for it: not one is answered busy.
            self.wait_for(lambda: self.srv.inflight == 5)
            self.assertEqual(replies, {})
        finally:
            write(self.fix + "/agentgo", "")
            os.close(fd)
            for t in ts:
                t.join(30)
        self.assertEqual([t.is_alive() for t in ts], [False] * 5)
        self.assertEqual(replies, dict((d, (200, {"result": "placed"})) for d in self.DEVS2))
        for d in self.DEVS2:
            self.assertEqual(read(desk.sig_path(self.BN2, d)), GOOD_SIG)
        self.assertEqual(len(self.agent_calls()), 5)
        self.assertNotIn("busy", [l["result"] for l in self.log()])

    def test_signature_queue_wait_is_bounded(self):
        self.open_bn2()
        old = desk.SIG_QUEUE_WAIT
        desk.SIG_QUEUE_WAIT = 0.3
        fd = self.hold_agent()
        first, second = [], []
        t = threading.Thread(target=lambda: first.append(self.post_sig2("lynx")))
        t2 = threading.Thread(target=lambda: second.append(self.post_sig2("tokay")))
        try:
            t.start()
            self.wait_agent(fd, [t], first)
            t0 = time.monotonic()
            t2.start()
            t2.join(5)
            waited = time.monotonic() - t0
            self.assertFalse(t2.is_alive(), "the queued signature did not answer within 5 s")
            # It queued for SIG_QUEUE_WAIT before it gave up: busy at once would be the pre-queue Desk.
            self.assertGreaterEqual(waited, 0.25)
            self.assertEqual(second, [(409, {"error": "busy"})])
            self.assertFalse(os.path.exists(desk.sig_path(self.BN2, "tokay")))
        finally:
            desk.SIG_QUEUE_WAIT = old
            write(self.fix + "/agentgo", "")
            os.close(fd)
            t.join(30)
            t2.join(30)
        self.assertFalse(t.is_alive())
        self.assertEqual(first, [(200, {"result": "placed"})])
        self.assertEqual(len(self.agent_calls()), 1)

    def test_drop_handler_sends_one_after_another(self):
        # The page's JS is not executed here (no JS engine in CI): this pins its shape, and the server queue above is
        # the behaviour. One drop is ONE promise chain, so its files reach /api/signatures one after another.
        js = desk.SCRIPT
        start = js.index("dz.addEventListener('drop',")
        end = js.index("\nfunction sign(", start)
        drop = js[start:end]
        self.assertEqual(js.count("fetch('/api/signatures'"), 1)
        chain = drop.find("q=q.then(")
        self.assertGreaterEqual(chain, 0, drop)
        self.assertGreater(drop.find("fetch('/api/signatures'"), chain, drop)
        self.assertIn(".catch(function(){})", drop[chain:])
        self.assertIn("var q=Promise.resolve();", drop[:drop.index("for(var i=0;")])

    def test_never_handed_out_is_refused(self):
        self.assert_refused(self.post_sig(), "never handed out")
        self.assertEqual(self.agent_calls(), [])

    def test_webfactory_size_mismatch_is_refused(self):
        self.req("GET", "/api/manifests")
        zp = self.webfactory("lynx")
        orig = read(zp, "rb")
        write(zp, orig + b"!")
        self.assert_refused(self.post_sig(), "webfactory")
        write(zp, bytes([orig[0] ^ 1]) + orig[1:])
        self.assert_refused(self.post_sig(), "webfactory")
        self.assertEqual(self.agent_calls(), [])

    def test_different_existing_sig_is_refused(self):
        st, _, d = self.req("GET", "/api/manifests")
        self.assertIn("lynx", [i["device"] for i in json.loads(d)])
        write(self.sig("lynx"), "OTHER")
        st, j = self.post_sig()
        self.assertEqual(st, 422, j)
        self.assertEqual(j["reason"], "a different signature is already placed")
        self.assertEqual(len(self.agent_calls()), 1)
        self.assertEqual(read(self.sig("lynx")), "OTHER")

    def test_missing_agent_refuses(self):
        os.environ["NOWHERE_AGENT"] = self.fix + "/no-such-agent"
        self.req("GET", "/api/manifests")
        self.assert_refused(self.post_sig(), "agent missing")

    # ---- the host agent's freshness (NWP-20261220-27) ----
    def assert_agent_refused(self, words):
        """A signature refused for the host agent itself: the agent never runs and nothing is written for it."""
        self.req("GET", "/api/manifests")
        self.assert_refused(self.post_sig(), words)
        self.assertEqual(self.agent_calls(), [])
        self.assertFalse(os.path.exists(self.state + "/sigs/%s/lynx.out" % BN))
        self.assertIn("refused: " + words, [l["result"] for l in self.log()])
        self.assertNotIn(self.fix, read(self.state + "/log.jsonl"))

    def test_fresh_agent_signs(self):
        self.age("core/agent/third_party/x/old.go", -1)
        self.age("core/agent/go.sum", -1)
        self.age("core/agent/README.md", 60)   # a newer non-source file does not count
        self.req("GET", "/api/manifests")
        st, j = self.post_sig()
        self.assertEqual(st, 200, j)
        self.assertEqual(len(self.agent_calls()), 1)

    def test_stale_go_agent_refuses(self):
        self.age("core/agent/third_party/x/new.go", 60)
        self.assert_agent_refused("agent stale")

    def test_stale_sum_agent_refuses(self):
        self.age("core/agent/go.sum", 60)
        self.assert_agent_refused("agent stale")

    def test_unknown_agent_refuses(self):
        shutil.rmtree(self.repo + "/core/agent")
        self.assert_agent_refused("agent freshness unknown")

    def test_missing_fresh_script_is_unknown(self):
        os.remove(self.repo + "/editions/endospore/build/check-agent-fresh.sh")
        self.assertEqual(desk.agent_fresh(), "unknown")
        self.assert_agent_refused("agent freshness unknown")

    def test_other_exit_and_timeout_are_unknown(self):
        write(self.repo + "/editions/endospore/build/check-agent-fresh.sh", "exit 3\n", 0o755)
        self.assertEqual(desk.agent_fresh(), "unknown")
        real = desk.subprocess.run

        def slow(*a, **k):
            raise subprocess.TimeoutExpired(a[0], k.get("timeout"))
        desk.subprocess.run = slow
        try:
            self.assertEqual(desk.agent_fresh(), "unknown")
        finally:
            desk.subprocess.run = real

    def agent_line(self, level, text):
        return {"level": level, "device": "-", "check": "agent", "text": text, "words": desk.CHECK_WORDS["agent"]}

    def stored_preflight(self):
        return json.loads(read(self.state + "/results/%s/preflight.json" % BN))

    def last_preflight_log(self):
        return [l["result"] for l in self.log() if l["action"] == "preflight"][-1]

    def test_preflight_stale_agent(self):
        self.age("core/agent/main.go", 60)
        r = self.pf(self.ALL_OK + "PREFLIGHT\tPASS\n")
        self.assertFalse(r["ready"])
        self.assertTrue(r["readable"])
        self.assertEqual(r["lines"][-1], self.agent_line("FAIL", "host agent stale"))
        self.assertFalse(self.stored_preflight()["ready"])
        self.assertEqual(self.stored_preflight()["lines"][-1], self.agent_line("FAIL", "host agent stale"))
        self.assertEqual(self.last_preflight_log(), "not ready")
        self.assertEqual(self.rstate(), "waiting for preflight")
        self.assertIn(html_escape(desk.CHECK_WORDS["agent"]), self.page())
        self.assertNotIn(self.fix, read(self.state + "/log.jsonl"))

    def test_preflight_fresh_agent(self):
        r = self.pf(self.ALL_OK + "PREFLIGHT\tPASS\n")
        self.assertTrue(r["ready"])
        self.assertEqual(r["lines"][-1], self.agent_line("OK", "host agent fresh"))
        self.assertEqual(self.stored_preflight()["lines"][-1], self.agent_line("OK", "host agent fresh"))
        self.assertEqual(self.last_preflight_log(), "ready")
        self.assertIn("<tr class=ok><td>&#10003;</td><td></td><td>agent</td>", self.page())
        r = self.pf(self.ALL_OK + "PREFLIGHT\tFAIL\tlynx\tkeys\tkeys missing\nPREFLIGHT\tREFUSED\t1\n", rc=1)
        self.assertFalse(r["ready"])
        self.assertEqual(r["lines"][-1], self.agent_line("OK", "host agent fresh"))

    def test_preflight_unknown_agent(self):
        shutil.rmtree(self.repo + "/core/agent")
        r = self.pf(self.ALL_OK + "PREFLIGHT\tPASS\n")
        self.assertFalse(r["ready"])
        self.assertTrue(r["readable"])
        self.assertEqual(r["lines"][-1], self.agent_line("FAIL", "host agent freshness unknown"))
        self.assertFalse(self.stored_preflight()["ready"])
        self.assertEqual(self.last_preflight_log(), "not ready")
        r = self.pf(self.ALL_OK)   # unreadable output stays unreadable beside the Desk's own line
        self.assertFalse(r["readable"])
        self.assertEqual(r["lines"][-1], self.agent_line("FAIL", "host agent freshness unknown"))
        self.assertEqual(self.last_preflight_log(), "red")

    def test_mandatory_without_file_is_left_to_the_agent(self):
        # The Desk passes the ota-mandatory path even when no file is committed: the agent then refuses a
        # mandatory manifest, as e4-ota-publish.sh relies on.
        self.req("GET", "/api/manifests")
        self.post_sig()
        self.assertFalse(os.path.exists(self.repo + "/editions/endospore/ota-mandatory/" + VERSION))
        self.assertTrue(self.agent_calls()[-1].endswith("/ota-mandatory/" + VERSION))

    def test_log_has_login_and_no_manifest_bytes(self):
        self.req("GET", "/api/manifests")
        self.post_sig()
        text = read(self.state + "/log.jsonl")
        lines = self.log()
        for l in lines:
            self.assertEqual(sorted(l), ["action", "bn", "device", "login", "result", "utc"])
        self.assertIn({"login": LOGIN, "action": "signature", "bn": BN, "device": "lynx", "result": "placed"},
                      [{k: v for k, v in l.items() if k != "utc"} for l in lines])
        man = read(self.manifest("lynx"), "rb")
        for secret in (MARKER, GOOD_SIG, hashlib.sha256(man).hexdigest(),
                       hashlib.sha256(read(self.webfactory("lynx"), "rb")).hexdigest(),
                       base64.b64encode(man).decode()[:40]):
            self.assertNotIn(secret, text)

    # ---- signing (stage 5) ----
    def mode(self, m):
        write(self.fix + "/sign.mode", m)

    def ready(self):
        self.assertTrue(self.pf(self.ALL_OK + "PREFLIGHT\tPASS\n")["ready"])

    def sign(self, body=None, headers=None, device=None):
        if body is None:
            body = {"passphrase": PASS}
            if device is not None:
                body["device"] = device
        st, _, d = self.req("POST", "/api/release/%s/sign" % BN, headers, body)
        self.replies.append(d)
        return st, json.loads(d)

    def wait_session(self):
        self.assertTrue(desk.CHILD_LOCK.acquire(timeout=START_WAIT),
                        "the signing session did not end within %d s" % START_WAIT)
        desk.CHILD_LOCK.release()

    def wait_lock_free(self, what):
        """Wait until no handler holds CHILD_LOCK, bounded by START_WAIT (only a failure reaches it). A preflight,
        verify or checkout handler sends its pending-build 409 BEFORE its `finally` releases CHILD_LOCK, so the
        test's next act could meet the lock still held. Under a HeldLock (test_build_pending_refuses_the_other_acts)
        this also opens its gate, so the handler's held release goes on, and closes the gate again after."""
        gate = getattr(desk.CHILD_LOCK, "gate", None)
        if gate is not None:
            gate.set()
        try:
            self.assertTrue(desk.CHILD_LOCK.acquire(timeout=START_WAIT),
                            "%s: CHILD_LOCK still held after %d s" % (what, START_WAIT))
            desk.CHILD_LOCK.release()
        finally:
            if gate is not None:
                gate.clear()

    def sign_rec(self):
        st, _, d = self.req("GET", "/api/release/%s/sign" % BN)
        self.replies.append(d)
        self.assertEqual(st, 200, d)
        return json.loads(d)

    def signed_session(self, device=None):
        st, j = self.sign(device=device)
        self.assertEqual((st, j), (202, {"result": "started"}))
        self.wait_session()
        return self.sign_rec()

    def fixfile(self, name):
        p = self.fix + "/" + name
        return read(p) if os.path.exists(p) else None

    def full_sign_argv(self):
        a = self.fixfile("sign.argv")
        return None if a is None or a.startswith("--preflight-only") else a.strip()

    def test_sign_happy_two_devices(self):
        self.srv.private = True
        self.ready()
        self.assertEqual(self.rstate(), "ready to sign")
        rec = self.signed_session()
        self.assertEqual(self.fixfile("sign.got"), PASS_SHA + "\n")
        self.assertEqual(self.fixfile("sign.tty"), "yes\n")
        self.assertEqual(self.fixfile("sign.ctty"), "yes\n")
        self.assertIn(str(os.getpid()), self.fixfile("sign.chain").split())
        self.assertEqual(self.full_sign_argv(), "%s %s lynx tokay:out-x" % (BN, COMMIT))
        self.assertEqual(rec["devices"], {"lynx": "signed", "tokay": "signed"})
        self.assertEqual(rec["result"], "signed")
        self.assertEqual(rec["session"], ["lynx", "tokay"])
        self.assertEqual(self.rstate(), "signed")
        self.assertEqual(os.stat(self.state + "/results/%s/sign.out" % BN).st_mode & 0o777, 0o600)
        self.assertEqual(os.stat(self.state + "/results/%s/sign.json" % BN).st_mode & 0o777, 0o600)
        self.assertIn(("sign", "lynx,tokay", "signed"), [(l["action"], l["device"], l["result"]) for l in self.log()])

    def test_output_never_holds_passphrase(self):
        self.srv.private = True
        self.ready()
        self.mode("echo")
        self.signed_session()
        self.assertEqual(self.fixfile("sign.got"), PASS_SHA + "\n")
        out = read(self.state + "/results/%s/sign.out" % BN, "rb")
        self.assertIn(b"passphrase for the release keys", out)
        self.assertNotIn(PASS.encode("utf-8"), out)

    def test_refused_before_prompt_never_gets_passphrase(self):
        self.srv.private = True
        self.ready()
        self.mode("refuse")
        rec = self.signed_session()
        self.assertEqual(self.fixfile("sign.late"), "0\n")
        self.assertIsNone(self.fixfile("sign.got"))
        self.assertEqual(rec["result"], "refused before the prompt")
        self.assertEqual(rec["devices"], {"lynx": "waiting", "tokay": "waiting"})
        self.assertEqual(self.rstate(), "ready to sign")
        self.assertIn("preflight refused", self.req("GET", "/release/%s/details/sign" % BN)[2].decode())

    def test_child_env_and_argv_clean(self):
        self.srv.private = True
        self.ready()
        os.environ["password"] = "x-pw"
        os.environ["PW"] = "x-pw2"
        self.signed_session()
        names = self.fixfile("sign.env").split()
        self.assertIn("FIX", names)
        self.assertNotIn("password", names)
        self.assertNotIn("PW", names)
        argv = self.fixfile("sign.argv")
        self.assertNotIn(PASS, argv)
        self.assertNotIn("--preflight-only", argv)

    def test_empty_and_control_passphrase_refused(self):
        self.srv.private = True
        self.ready()
        for body in ({"passphrase": ""}, {"passphrase": "a\nb"}, {"passphrase": "a\x03b"}, {"passphrase": "a\x15b"},
                     {"passphrase": "a\x04b"}, {"passphrase": "a\x7fb"}, {"passphrase": "a" * 1025},
                     {"passphrase": "\u00e9" * 513}, {"passphrase": 5}, {"device": "lynx"}, ["x"],
                     {"passphrase": PASS, "other": 1}, {"passphrase": PASS, "device": "Lynx"}):
            st, j = self.sign(body)
            self.assertEqual((st, j), (400, {"error": "bad request"}), body)
        self.assertIsNone(self.full_sign_argv())
        self.assertFalse(desk.CHILD_LOCK.locked())
        self.assertNotIn("sign.json", os.listdir(self.state + "/results/" + BN))

    def test_sign_needs_ready_preflight(self):
        self.srv.private = True
        self.assertEqual(self.sign(), (409, {"error": "run the preflight first"}))
        self.pf(self.ALL_OK + "PREFLIGHT\tFAIL\tlynx\tkeys\tmissing\nPREFLIGHT\tPASS\n")
        self.assertEqual(self.sign(), (409, {"error": "run the preflight first"}))
        self.assertIsNone(self.full_sign_argv())
        self.assertFalse(desk.CHILD_LOCK.locked())

    def test_sign_refused_when_not_private(self):
        self.ready()
        self.assertEqual(self.sign(), (403, {"error": "not private"}))
        self.assertIsNone(self.full_sign_argv())
        self.assertFalse(desk.CHILD_LOCK.locked())

    def test_cross_origin_sign_is_403(self):
        self.srv.private = True
        self.ready()
        self.assertEqual(self.sign(headers=dict(GOOD, Origin="https://evil.example"))[0], 403)
        self.assertEqual(self.sign(headers=dict(GOOD, Origin="null"))[0], 403)
        h = dict(GOOD)
        del h["Origin"]
        self.assertEqual(self.sign(headers=h)[0], 403)
        self.assertIsNone(self.full_sign_argv())
        self.assertNotIn("access-control-allow-origin", self.req("OPTIONS", "/api/release/%s/sign" % BN)[1])
        self.assertEqual(self.signed_session()["result"], "signed")   # the same request with its own Origin signs

    def partial_session(self, during):
        """Start a `partial` session and run `during` while the stub blocks, after lynx signed and tokay failed."""
        fifo = self.fix + "/started.fifo"
        if os.path.exists(fifo):
            os.unlink(fifo)
        os.mkfifo(fifo)
        if os.path.exists(self.fix + "/release"):
            os.unlink(self.fix + "/release")
        self.mode("partial")
        fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
        try:
            self.assertEqual(self.sign(), (202, {"result": "started"}))
            r, _, _ = select.select([fd], [], [], START_WAIT)
            if not r:
                self.fail("the signing child did not reach the block within %d s" % START_WAIT)
            self.assertEqual(os.read(fd, 1), b"x")
            during()
        finally:
            write(self.fix + "/release", "")
            os.close(fd)
        self.wait_session()
        return self.sign_rec()

    def test_second_child_while_signing_is_409(self):
        self.srv.private = True
        self.ready()
        self.req("GET", "/api/manifests")

        def during():
            self.assertEqual(self.rstate(), "signing")
            self.assertEqual(self.sign(), (409, {"error": "busy"}))
            st, _, d = self.req("POST", "/api/release/%s/preflight" % BN)
            self.assertEqual((st, json.loads(d)), (409, {"error": "busy"}))
            st, _, d = self.req("POST", "/api/release/%s/verify" % BN)
            self.assertEqual((st, json.loads(d)), (409, {"error": "busy"}))
            self.assertEqual(self.post_sig()[0], 409)
            self.assertIn("<meta http-equiv=refresh", self.page())
        self.partial_session(during)
        self.assertFalse(desk.CHILD_LOCK.locked())
        self.assertNotEqual(self.rstate(), "signing")

    def test_wrong_passphrase_result(self):
        self.srv.private = True
        self.ready()
        self.mode("wrong")
        rec = self.signed_session()
        self.assertEqual(rec["result"], "wrong passphrase")
        self.assertEqual(rec["devices"], {"lynx": "waiting", "tokay": "waiting"})
        self.assertEqual(self.rstate(), "ready to sign")
        page = self.page()
        self.assertIn("type=password", page)
        self.assertIn(desk.DESK_WORDS["result wrong passphrase"], page)

    def test_retry_one_device_argv(self):
        self.srv.private = True
        self.ready()
        seen = []
        self.partial_session(lambda: self.wait_for(
            lambda: seen.append(self.sign_rec()["devices"]) or seen[-1] == {"lynx": "signed", "tokay": "failed"}))
        rec = self.sign_rec()
        self.assertEqual(rec["result"], "some failed")
        self.assertEqual(rec["devices"], {"lynx": "signed", "tokay": "failed"})
        self.assertEqual(self.sign(), (409, {"error": "use Retry this device"}))
        self.assertEqual(self.sign(device="lynx"), (409, {"error": "this device has not failed"}))
        self.assertEqual(self.sign(device="nosuch"), (404, {"error": "unknown device"}))
        page = self.page()
        self.assertIn("sign('tokay')", page)
        self.assertNotIn("sign('lynx')", page)
        self.assertNotIn("id=pp>", page)
        # a Retry that meets a wrong passphrase leaves tokay failed, so Retry stays possible
        self.mode("wrong")
        rec = self.signed_session("tokay")
        self.assertEqual(rec["result"], "wrong passphrase")
        self.assertEqual(rec["devices"]["tokay"], "failed")
        self.assertEqual(rec["devices"]["lynx"], "signed")
        self.assertIn("sign('tokay')", self.page())
        self.assertEqual(self.rstate(), "ready to sign")
        # so does a Retry the script refuses before its prompt
        self.mode("refuse")
        rec = self.signed_session("tokay")
        self.assertEqual(rec["result"], "refused before the prompt")
        self.assertEqual(rec["devices"]["tokay"], "failed")
        self.assertEqual(self.fixfile("sign.late"), "0\n")
        self.assertIn("sign('tokay')", self.page())
        self.mode("happy")
        rec = self.signed_session("tokay")
        self.assertEqual(self.full_sign_argv(), "%s %s tokay:out-x" % (BN, COMMIT))
        self.assertEqual(rec["devices"], {"lynx": "signed", "tokay": "signed"})
        self.assertEqual(rec["session"], ["tokay"])
        self.assertEqual(rec["result"], "signed")
        self.assertEqual(self.rstate(), "signed")
        self.assertNotIn("type=password", self.page())

    def wait_for(self, pred):
        """The one progress poll: 5 s, well inside the partial stub's 20 s block, so its summary never answers it."""
        end = time.monotonic() + 5
        while time.monotonic() < end:
            if pred():
                return
            select.select([], [], [], 0.02)
        self.fail("the condition did not hold within 5 s")

    def test_timeout_terms_the_group(self):
        self.srv.private = True
        self.ready()
        self.mode("block")
        old = desk.SIGN_TIMEOUT_PER_DEVICE
        desk.SIGN_TIMEOUT_PER_DEVICE = 0.5
        try:
            rec = self.signed_session()
        finally:
            desk.SIGN_TIMEOUT_PER_DEVICE = old
        self.assertEqual(self.fixfile("termed"), "t\n")
        self.assertEqual(rec["result"], "timed out")
        self.assertEqual(rec["devices"], {"lynx": "failed", "tokay": "failed"})
        self.assertNotIn("signed", rec["devices"].values())

    def test_output_error_holds_the_lock_until_the_child_exits(self):
        """RF-001: sign.out cannot be written (a full disk). The session TERMs the child and keeps CHILD_LOCK while the
        child's TERM trap runs (the real script sweeps its key dirs there): a second Sign is busy until it exits."""
        self.output_error_session()

    @unittest.skipIf(os.environ.get("RELEASE_DESK_PATH"), "costs 11 s; a --mutate copy does not need it")
    def test_output_error_holds_the_lock_when_the_child_starts_slowly(self):
        """The test above on a loaded box: the child starts 11 s late, before it sets its TERM trap. A bound of 10 s on
        the trap's start failed here (seen in a full box run); START_WAIT does not. The plain run always runs it."""
        self.output_error_session(startdelay=11)

    def output_error_session(self, startdelay=None):
        self.srv.private = True
        self.ready()
        self.mode("slowterm")
        if startdelay is not None:
            write(self.fix + "/startdelay", str(startdelay))
        fifo = self.fix + "/started.fifo"
        os.mkfifo(fifo)
        fd = os.open(fifo, os.O_RDONLY | os.O_NONBLOCK)
        old = desk.write_out
        old_grace = desk.SIGN_KILL_GRACE

        def full(_fd, _chunk):
            raise OSError(28, "No space left on device")
        desk.write_out = full
        # reap() reads SIGN_KILL_GRACE when it TERMs: above the trap's own wait, it never KILLs the trap while this
        # test still asserts, however late the TERM comes.
        desk.SIGN_KILL_GRACE = STUB_WAIT + 30
        try:
            try:
                self.assertEqual(self.sign(), (202, {"result": "started"}))
                r, _, _ = select.select([fd], [], [], START_WAIT)
                if not r:
                    self.fail("the child's TERM trap did not start within %d s" % START_WAIT)
                self.assertEqual(os.read(fd, 1), b"x")
                self.assertIsNone(self.fixfile("termed"))
                self.assertTrue(desk.CHILD_LOCK.locked())
                self.assertEqual(self.sign(), (409, {"error": "busy"}))
                self.assertEqual(self.rstate(), "signing")
            finally:
                write(self.fix + "/release", "")
                os.close(fd)
                desk.write_out = old
            self.wait_session()
        finally:
            desk.SIGN_KILL_GRACE = old_grace
        self.assertEqual(self.fixfile("termed"), "t\n")
        rec = self.sign_rec()
        self.assertEqual(rec["result"], "ended without a result")
        self.assertEqual(rec["devices"], {"lynx": "failed", "tokay": "failed"})
        self.assertIn(("sign", "lynx,tokay", "error"), [(l["action"], l["device"], l["result"]) for l in self.log()])

    def test_retry_of_one_of_two_failed_devices_is_not_signed(self):
        """RF-002: lynx and tokay both fail; a Retry signs tokay. The release is not signed while lynx stays failed."""
        self.srv.private = True
        self.ready()
        self.mode("bothfail")
        rec = self.signed_session()
        self.assertEqual((rec["result"], rec["devices"]), ("some failed", {"lynx": "failed", "tokay": "failed"}))
        self.mode("happy")
        rec = self.signed_session("tokay")
        self.assertEqual(rec["devices"], {"lynx": "failed", "tokay": "signed"})
        self.assertEqual(rec["result"], "some failed")
        page = self.page()
        self.assertNotIn("<p>%s</p>" % desk.DESK_WORDS["result signed"], page)
        self.assertIn("<p>%s</p>" % desk.DESK_WORDS["result some failed"], page)
        self.assertIn("sign('lynx')", page)
        self.assertEqual(self.rstate(), "ready to sign")
        rec = self.signed_session("lynx")
        self.assertEqual((rec["result"], rec["devices"]), ("signed", {"lynx": "signed", "tokay": "signed"}))
        self.assertIn("<p>%s</p>" % desk.DESK_WORDS["result signed"], self.page())
        self.assertEqual(self.rstate(), "signed")

    def test_no_secret_anywhere(self):
        self.srv.private = True
        self.ready()
        self.mode("wrong")
        self.signed_session()
        self.partial_session(lambda: None)
        self.mode("echo")
        self.signed_session("tokay")
        for p in ("/", "/release/" + BN, "/api/release/%s/sign" % BN, "/release/%s/details/sign" % BN):
            self.replies.append(self.req("GET", p)[2])
        # the raw bytes, and the ASCII head that survives json.dumps's \u escape of the non-ASCII char
        secrets = (PASS.encode("utf-8"), PASS.split("-")[0].encode("ascii"))
        for d in self.replies:
            for secret in secrets:
                self.assertNotIn(secret, d)
        for top in (self.state, self.fix):
            for dirpath, _, files in os.walk(top):
                for n in files:
                    p = os.path.join(dirpath, n)
                    if os.path.isfile(p):
                        for secret in secrets:
                            self.assertNotIn(secret, read(p, "rb"), p)
        signs = [l for l in self.log() if l["action"] == "sign"]
        self.assertGreaterEqual(len(signs), 6)
        for l in signs:
            self.assertEqual(sorted(l), ["action", "bn", "device", "login", "result", "utc"])

    def test_password_field_only_when_ready(self):
        for p in ("/", "/release/" + BN):
            self.assertNotIn("type=password", self.req("GET", p)[2].decode(), p)
        self.ready()
        self.assertNotIn("type=password", self.page())   # loopback TCP: never private
        self.srv.private = True
        self.pf(self.ALL_OK + "PREFLIGHT\tFAIL\tlynx\tkeys\tmissing\nPREFLIGHT\tPASS\n")
        self.assertNotIn("type=password", self.page())
        self.assertNotIn("type=password", self.req("GET", "/")[2].decode())
        self.ready()
        page = self.page()
        self.assertIn("<input type=password autocomplete=off id=pp>", page)
        self.assertIn(">%s</button>" % desk.DESK_WORDS["sign"], page)
        self.assertNotIn("type=password", self.req("GET", "/")[2].decode())
        self.assertNotIn("Read only", page)

        def during():
            self.assertNotIn("type=password", self.page())
        self.partial_session(during)

    # NWP-20261126-22: each device's signing start, end and duration, and the session's, on the release page.
    def test_took_is_minutes_and_seconds(self):
        self.assertEqual(desk.took("2026-11-26T01:00:00Z", "2026-11-26T01:12:05Z"), "12m 5s")
        self.assertEqual(desk.took("2026-11-26T01:00:00Z", "2026-11-26T03:00:59Z"), "120m 59s")
        self.assertEqual(desk.took("2026-11-26T01:00:00Z", "2026-11-26T01:00:00Z"), "0m 0s")
        self.assertEqual(desk.took("2026-11-26T01:12:05Z", "2026-11-26T01:00:00Z"), "")   # end before start
        self.assertEqual(desk.took("2026-11-26T01:00:00Z", None), "")
        self.assertEqual(desk.took("", "2026-11-26T01:00:00Z"), "")

    def test_sign_lines_stamp_start_and_end(self):
        st = {"devices": {"lynx": "waiting", "tokay": "waiting"}}
        a, b = "2026-11-26T01:00:00Z", "2026-11-26T01:11:30Z"
        self.assertTrue(desk.parse_sign_line("== lynx" + desk.SIGN_FINALIZE, ["lynx", "tokay"], st, now=a))
        self.assertEqual(st["times"]["lynx"], {"start": a})
        self.assertTrue(desk.parse_sign_line("== lynx " + desk.SIGN_DONE, ["lynx", "tokay"], st, now=b))
        self.assertEqual(st["times"]["lynx"], {"start": a, "end": b})
        self.assertNotIn("tokay", st["times"])
        self.assertTrue(desk.parse_sign_line("sign-release: tokay " + desk.SIGN_FAILED, ["lynx", "tokay"], st, now=b))
        self.assertEqual(st["times"]["tokay"], {"end": b})

    def test_sign_lines_of_devices_signed_at_once(self):
        """NWP-20261224-40: sign-release.sh signs up to four devices at once, so their lines interleave."""
        devs = ["husky", "lynx", "tokay"]
        st = {"devices": dict.fromkeys(devs, "waiting")}
        for line in ("sign-release: 3 device(s), 3 at once; each one's full output is in /r/sign-<device>.log",
                     "== lynx: finalize (BUILD_DATETIME 1) ==", "== lynx: generate-release ==",
                     "== husky: finalize (BUILD_DATETIME 1) ==", "== tokay: finalize (BUILD_DATETIME 1) =="):
            desk.parse_sign_line(line, devs, st, now="a")
        self.assertEqual(st["devices"], dict.fromkeys(devs, "signing"))
        for line in ("== tokay RELEASE DONE -- /r ==", "== husky: make-web-package ==",
                     "sign-release: lynx FAILED (exit 1); the other devices go on. The end of /r/sign-lynx.log:",
                     "    lynx |   husky FAILED", "sign-release: lynx ended after 3 min"):
            desk.parse_sign_line(line, devs, st, now="b")
        self.assertEqual(st["devices"], {"husky": "signing", "lynx": "failed", "tokay": "signed"})

    def write_sign_rec(self, rec):
        write(self.state + "/results/%s/sign.json" % BN, json.dumps(rec))

    def test_sign_section_shows_each_devices_times(self):
        a, b, c = "2026-11-26T01:00:00Z", "2026-11-26T01:11:30Z", "2026-11-26T01:22:00Z"
        self.write_sign_rec({"result": "signed", "devices": {"lynx": "signed", "tokay": "signed"},
                             "session": ["lynx", "tokay"], "started_utc": a, "ended_utc": c,
                             "times": {"lynx": {"start": a, "end": b}, "tokay": {"start": b, "end": c}}})
        page = self.page()
        for h in desk.DESK_WORDS["times head"]:
            self.assertIn("<th>%s</th>" % h, page)
        self.assertIn("<td>%s</td><td>%s</td><td>11m 30s</td>" % (a, b), page)
        self.assertIn("<td>%s</td><td>%s</td><td>10m 30s</td>" % (b, c), page)
        self.assertIn(desk.DESK_WORDS["session times"] % (a, c, "22m 0s"), page)

    def test_sign_section_device_still_signing(self):
        a = "2026-11-26T01:00:00Z"
        self.write_sign_rec({"result": "running", "devices": {"lynx": "signing", "tokay": "waiting"},
                             "session": ["lynx", "tokay"], "started_utc": a, "ended_utc": None,
                             "times": {"lynx": {"start": a}}})
        desk.ACTIVE_BN = BN
        try:
            page = self.page()
        finally:
            desk.ACTIVE_BN = None
        self.assertIn("<td>%s</td><td>%s</td><td>-</td>" % (a, html_escape(desk.DESK_WORDS["still signing"])), page)
        self.assertIn(html_escape(desk.DESK_WORDS["session running"] % a), page)
        self.assertIn("<td>-</td><td>-</td><td>-</td>", page)   # tokay, not started

    def test_signed_session_records_device_times(self):
        self.srv.private = True
        self.ready()
        rec = self.signed_session()
        for d in ("lynx", "tokay"):
            t = rec["times"][d]
            self.assertIsNotNone(desk.parse_utc(t["start"]), d)
            self.assertIsNotNone(desk.parse_utc(t["end"]), d)
            self.assertNotEqual(desk.took(t["start"], t["end"]), "", d)

    def test_parsed_strings_are_in_sign_release(self):
        text = read(os.path.join(REPO_ROOT, "editions", "endospore", "build", "sign-release.sh"))
        for lit in (desk.SIGN_PROMPT, desk.SIGN_WRONG, desk.SIGN_FINALIZE, desk.SIGN_DONE, desk.SIGN_FAILED,
                    desk.SIGN_SIGNED, "IFS= read -rs PW", 'say "== $DEV: finalize', 'say "== $DEV RELEASE DONE',
                    'echo "sign-release: $DEV FAILED', 'echo "  $DEV signed"', 'echo "  $DEV FAILED"',
                    "trap 'sweep 129 HUP' HUP", "trap 'sweep 143 TERM' TERM"):
            self.assertIn(lit, text, lit)

    def test_body_limits(self):
        self.req("GET", "/api/manifests")
        st, _, _ = self.req("POST", "/api/signatures", body=b"{" + b" " * 4999 + b"}")
        self.assertEqual(st, 413)
        self.assertEqual(self.post_sig("A" * 201)[0], 400)
        self.assertEqual(self.post_sig("A b")[0], 400)
        self.assertFalse(os.path.exists(self.sig("lynx")))

    def test_page_download_then_dropped_sig_is_placed(self):
        href = "/release/%s/manifest/lynx" % BN
        self.assertIn('href="%s"' % href, self.page())
        st, h, d = self.req("GET", href)
        self.assertEqual(st, 200)
        self.assertEqual(d, read(self.manifest("lynx"), "rb"))
        self.assertIn("lynx-manifest-%s.json" % BN, h["content-disposition"])
        self.assertNotIn("access-control-allow-origin", h)
        self.assertIn(("handout", "downloaded"), [(l["action"], l["result"]) for l in self.log()])
        self.assertEqual(self.post_sig(headers=GOOD), (200, {"result": "placed"}))
        self.assertNotIn('href="%s"' % href, self.page())
        self.assertEqual(self.req("GET", href)[0], 404)
        self.assertEqual(self.req("GET", "/release/%s/manifest/nosuchdev" % BN)[0], 404)

    # ---- serving ----
    def test_systemd_fd(self):
        self.assertEqual(desk.systemd_fd({"LISTEN_PID": "42", "LISTEN_FDS": "1"}, 42), 3)
        self.assertIsNone(desk.systemd_fd({"LISTEN_PID": "43", "LISTEN_FDS": "1"}, 42))
        self.assertIsNone(desk.systemd_fd({"LISTEN_PID": "42", "LISTEN_FDS": "2"}, 42))
        self.assertIsNone(desk.systemd_fd({}, 42))

    def test_idle_expired(self):
        now = self.srv.last_activity
        self.assertFalse(desk.idle_expired(self.srv, now + 1))
        self.assertTrue(desk.idle_expired(self.srv, now + 900))
        with desk.CHILD_LOCK:
            self.assertFalse(desk.idle_expired(self.srv, now + 900))

    def test_listens_on_loopback_only(self):
        self.assertEqual(self.srv.server_address[0], "127.0.0.1")

    def start(self, srv):
        """Serve srv in a thread until the test ends."""
        threading.Thread(target=srv.serve_forever, args=(0.05,), daemon=True).start()
        self.addCleanup(srv.server_close)
        self.addCleanup(srv.shutdown)
        return srv

    def test_tcp_is_not_private(self):
        self.assertIs(self.srv.private, False)

    def test_unix_socket_serves_and_is_private(self):
        p = sock_path(sock_dir())
        srv = self.start(desk.make_server(NAME, None, 900, path=p))
        self.assertIs(srv.private, True)
        self.assertIsNone(srv.port)
        self.assertEqual(stat.S_IMODE(os.lstat(p).st_mode), 0o600)
        st, _, d = self.req("GET", "/", conn=lambda: UnixConnection(p))
        self.assertEqual(st, 200, d)
        srv.shutdown()
        srv.server_close()
        self.assertFalse(os.path.lexists(p))

    def test_unix_host_must_be_the_name(self):
        p = sock_path(sock_dir())
        self.start(desk.make_server(NAME, None, 900, path=p))

        def c():
            return UnixConnection(p)
        self.assertEqual(self.req("GET", "/", dict(GOOD, Host="127.0.0.1:8770"), conn=c)[0], 403)
        self.assertEqual(self.req("GET", "/", dict(GOOD, Host="127.0.0.1:%d" % self.port), conn=c)[0], 403)
        self.assertEqual(self.req("GET", "/", GOOD, conn=c)[0], 200)

    def test_unix_forwarded_host(self):
        # tailscale serve's unix: proxy sends Host: localhost and the tailnet name in X-Forwarded-Host (NWP-20261116-60).
        p = sock_path(sock_dir())
        self.start(desk.make_server(NAME, None, 900, path=p))

        def c():
            return UnixConnection(p)
        fwd = dict(GOOD, Host="localhost")
        fwd["X-Forwarded-Host"] = NAME
        self.assertEqual(self.req("GET", "/", fwd, conn=c)[0], 200)
        self.assertEqual(self.req("POST", "/api/release/%s/preflight" % BN, fwd, conn=c)[0], 200)
        self.assertEqual(self.req("GET", "/", dict(GOOD, Host="localhost"), conn=c)[0], 403)
        self.assertEqual(self.req("GET", "/", dict(fwd, **{"X-Forwarded-Host": "evil.example"}), conn=c)[0], 403)
        self.assertEqual(self.req("GET", "/", GOOD, conn=c)[0], 200)

    def test_tcp_ignores_forwarded_host(self):
        fwd = dict(GOOD, Host="localhost")
        fwd["X-Forwarded-Host"] = NAME
        self.assertEqual(self.req("GET", "/", fwd)[0], 403)

    def test_systemd_unix_fd(self):
        p = sock_path(sock_dir())
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.bind(p)
        s.listen()
        srv = self.start(desk.make_server(NAME, None, 900, fd=s.detach()))
        self.assertIs(srv.private, True)
        self.assertEqual(srv.server_address, p)
        self.assertIsNone(srv.port)
        self.assertEqual(self.req("GET", "/", conn=lambda: UnixConnection(p))[0], 200)
        t = socket.socket()
        t.bind(("127.0.0.1", 0))
        t.listen()
        port = t.getsockname()[1]
        srv2 = self.start(desk.make_server(NAME, None, 900, fd=t.detach()))
        self.assertIs(srv2.private, False)
        self.assertEqual(srv2.port, port)

    def test_socket_path_refusals(self):
        d = sock_dir()
        os.chmod(d, 0o770)
        p = sock_path(d)
        with self.assertRaises(desk.UnsafeSocketPath):
            self.start(desk.make_server(NAME, None, 900, path=p))
        self.assertFalse(os.path.lexists(p))
        os.chmod(d, 0o700)
        write(p, "not a socket\n")
        with self.assertRaises(desk.UnsafeSocketPath):
            self.start(desk.make_server(NAME, None, 900, path=p))
        self.assertEqual(read(p), "not a socket\n")

    def test_serve_refuses_port_and_socket_together(self):
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(desk.cmd_serve(["--name", NAME, "--port", "1", "--socket", "x"]), 2)
        self.assertIn("--socket PATH", err.getvalue())

    # ---- the maintainer's acts, docs/release-desk.md §9.3 and §9.5 slice 1, NWP-20261217-27 ----
    OPEN = "/api/open"
    CANARY = "/api/release/%s/canary-pass" % BN
    ACT_BODY = {"commit": MARKER}   # a body the gate must never read or log

    def as_login(self, login):
        return dict(GOOD, **{"Tailscale-User-Login": login})

    def act(self, path, login, method="POST"):
        st, _, d = self.req(method, path, self.as_login(login), self.ACT_BODY if method == "POST" else None)
        return st, json.loads(d)

    def refusals(self):
        p = self.state + "/log.jsonl"
        return [l for l in self.log() if l["action"] == "maintainer-only"] if os.path.exists(p) else []

    def assert_refused_once(self, path, bn, login=OTHER):
        before = len(self.refusals())
        self.assertEqual(self.act(path, login), (403, {"error": "maintainer only"}))
        new = self.refusals()[before:]
        self.assertEqual([(l["login"], l["bn"], l["device"], l["result"]) for l in new], [(login, bn, "-", "refused")])
        self.assertNotIn(MARKER, read(self.state + "/log.jsonl"))

    def test_open_is_maintainer_only(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        self.assert_refused_once(self.OPEN, "-")

    def test_canary_pass_is_maintainer_only(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        self.assert_refused_once(self.CANARY, BN)

    def test_the_maintainer_passes_the_gate(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        # OPEN has its handler since NWP-20261224-13: an empty body and the act body are bad requests there.
        st, _, d = self.req("POST", self.OPEN, self.as_login(LOGIN))
        self.assertEqual((st, json.loads(d)["error"]), (400, "bad request"))
        self.assertEqual(self.act(self.OPEN, LOGIN)[0], 400)
        # CANARY has its handler since NWP-20261225-22: the act body is a bad request there.
        st, j = self.act(self.CANARY, LOGIN)
        self.assertEqual((st, j["error"]), (400, "bad request"))
        self.assertEqual(self.refusals(), [])

    def test_unset_maintainer_refuses_every_login(self):
        for value in (None, "", "   ", "two words"):
            if value is None:
                os.environ.pop("NOWHERE_DESK_MAINTAINER", None)
            else:
                os.environ["NOWHERE_DESK_MAINTAINER"] = value
            self.assertIsNone(desk.maintainer_login(), value)
            self.assertFalse(desk.is_maintainer(LOGIN), value)
            self.assert_refused_once(self.OPEN, "-", LOGIN)
            self.assert_refused_once(self.CANARY, BN, LOGIN)

    def test_maintainer_login_is_read_per_call_and_stripped(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = "  %s \n" % LOGIN
        self.assertEqual(desk.maintainer_login(), LOGIN)
        self.assertTrue(desk.is_maintainer(LOGIN))
        os.environ["NOWHERE_DESK_MAINTAINER"] = OTHER
        self.assertEqual(desk.maintainer_login(), OTHER)
        self.assertFalse(desk.is_maintainer(LOGIN))
        self.assertEqual(self.act(self.OPEN, OTHER)[1]["error"], "bad request")

    def test_near_logins_are_refused(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        for login in (LOGIN + "x", LOGIN[:-1], LOGIN.upper(), LOGIN.split("@")[0]):
            self.assertFalse(desk.is_maintainer(login), login)
            self.assert_refused_once(self.OPEN, "-", login)
            self.assert_refused_once(self.CANARY, BN, login)

    def test_only_post_on_the_exact_paths_is_an_act(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        for login in (LOGIN, OTHER):
            for path in (self.OPEN, self.CANARY):
                self.assertEqual(self.act(path, login, "GET"), (404, {"error": "not found"}), (login, path))
            for path in (self.OPEN + "/x", "/api/release/202611200/canary-pass", self.CANARY + "/x"):
                self.assertEqual(self.act(path, login), (404, {"error": "not found"}), (login, path))
        self.assertEqual(self.refusals(), [])

    def test_the_maintainer_check_comes_after_login_host_and_origin(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        h = self.as_login(OTHER)
        for bad, why in ((dict(h, Origin="https://evil.example"), "cross-origin request"),
                         (dict(h, Host="evil.example"), "wrong host")):
            st, _, d = self.req("POST", self.OPEN, bad, self.ACT_BODY)
            self.assertEqual((st, json.loads(d)), (403, {"error": why}))
        self.assertEqual(self.refusals(), [])

    def test_refused_before_any_body_read(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN

        class NoRead(object):
            def __getattr__(self, name):
                raise AssertionError("the gate read the body (%s)" % name)

        h = desk.Handler.__new__(desk.Handler)
        h.server, h.command, h.path, h.request_version = self.srv, "POST", self.OPEN, "HTTP/1.1"
        h.requestline, h.client_address = "POST %s HTTP/1.1" % self.OPEN, ("127.0.0.1", 0)
        h.headers = dict(self.as_login(OTHER), **{"Content-Length": "40"})
        h.rfile, h.wfile = NoRead(), io.BytesIO()
        h.do_POST()
        out = h.wfile.getvalue()
        self.assertEqual(out.split(b"\r\n", 1)[0].split(b" ")[1], b"403", out[:40])
        self.assertTrue(out.endswith(b'{"error": "maintainer only"}'), out[-60:])

    def test_existing_posts_unchanged_for_other_logins(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        h = self.as_login(OTHER)
        write(self.fix + "/pf.stdout", self.ALL_OK + "PREFLIGHT\tOK\t-\tend\tPASS\n")
        st, _, d = self.req("POST", "/api/release/%s/preflight" % BN, h)
        self.assertEqual(st, 200, d)
        self.assertIn("ready", json.loads(d))
        st, _, d = self.req("POST", "/api/release/%s/verify" % BN, h)
        self.assertEqual(st, 200, d)
        self.assertIn("devices", json.loads(d))
        st, d = self.post_sig("!", headers=h)
        self.assertEqual((st, d), (400, {"result": "refused", "reason": "bad request"}))
        st, _, d = self.req("POST", "/api/release/%s/sign" % BN, h, {"passphrase": PASS})
        self.assertEqual((st, json.loads(d)), (403, {"error": "not private"}))
        self.assertEqual(self.refusals(), [])

    def serve_stderr(self, value):
        if value is None:
            os.environ.pop("NOWHERE_DESK_MAINTAINER", None)
        else:
            os.environ["NOWHERE_DESK_MAINTAINER"] = value
        with contextlib.redirect_stderr(io.StringIO()) as err:
            self.assertEqual(desk.cmd_serve(["--name", NAME, "--port", "0", "--idle", "0"]), 0)
        return err.getvalue()

    def test_serve_says_when_the_maintainer_is_not_set(self):
        line = ("release_desk.py serve: NOWHERE_DESK_MAINTAINER is not set: the maintainer's forms answer 403 to "
                "every login\n")
        self.assertEqual(self.serve_stderr(None), line)
        self.assertEqual(self.serve_stderr(""), line)
        self.assertEqual(self.serve_stderr("two words"), line)
        self.assertEqual(self.serve_stderr(LOGIN), "")

    # ---- the Open form, docs/release-desk.md §9.4 Open, §9.5 slice 2, NWP-20261224-13 ----
    BN3 = "2026122401"
    DEVS3 = "lynx tokay:out-tokay"

    def open_fixture(self):
        """The fixture repo as a git repo with a bare origin.git. self.on_main is on origin/main; self.local_only is a
        later commit only the checkout has, and the checkout's HEAD. The maintainer is LOGIN."""
        os.environ.update(GIT_ENV)
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        write(self.repo + "/tracked.txt", "one\n")
        self.git("init", "-q", "-b", "main")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "on main")
        self.on_main = self.git("rev-parse", "HEAD")
        subprocess.run(["git", "clone", "-q", "--bare", self.repo, self.fix + "/origin.git"], check=True,
                       stderr=subprocess.DEVNULL)
        self.git("remote", "add", "origin", self.fix + "/origin.git")
        self.git("fetch", "-q", "origin")
        write(self.repo + "/tracked.txt", "two\n")
        self.git("commit", "-q", "-a", "-m", "local only")
        self.local_only = self.git("rev-parse", "HEAD")

    def open_post(self, commit=None, bn=None, devices=None, confirm=False, login=LOGIN, body=None):
        if body is None:
            body = {"bn": bn or self.BN3, "devices": self.DEVS3 if devices is None else devices,
                    "commit": commit or self.on_main, "confirm": confirm}
        st, _, d = self.req("POST", "/api/open", self.as_login(login), body)
        return st, json.loads(d)

    def rec3(self):
        return self.state + "/releases/%s.json" % self.BN3

    def open_logs(self, bn=None):
        return [l for l in self.log() if l["action"] == "open" and l["bn"] == (bn or self.BN3)]

    def assert_open_refused(self, reply, status, error, reason=None):
        self.assertEqual(reply[0], status, reply)
        self.assertEqual(reply[1], {"error": error, "reason": reason or desk.OPEN_WORDS[error]})
        self.assertFalse(os.path.exists(self.rec3()))
        self.assertEqual([l for l in self.open_logs() if l["result"] == "opened"], [])

    def test_open_preview_and_confirm(self):
        self.open_fixture()
        shown = {"bn": self.BN3, "commit": self.on_main,
                 "devices": [{"device": "lynx"}, {"device": "tokay", "out": "out-tokay"}]}
        self.assertEqual(self.open_post(), (200, {"confirm": shown}))
        self.assertFalse(os.path.exists(self.rec3()))
        self.assertEqual(self.open_logs(), [])
        old = desk.utc_now
        desk.utc_now = lambda: "2026-12-24T09:00:00Z"
        self.addCleanup(setattr, desk, "utc_now", old)
        self.assertEqual(self.open_post(confirm=True), (200, {"opened": self.BN3}))
        form = json.loads(read(self.rec3()))
        self.assertEqual([(l["login"], l["device"], l["result"]) for l in self.open_logs()],
                         [("desk:" + LOGIN, "lynx,tokay", "opened")])
        os.unlink(self.rec3())
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(desk.cmd_open([self.BN3, self.on_main, "lynx", "tokay:out-tokay"]), 0)
        shell = json.loads(read(self.rec3()))
        self.assertTrue(shell["opened_by"].startswith("shell:"), shell)
        self.assertEqual(form, dict(shell, opened_by="desk:" + LOGIN))

    def test_open_confirm_has_no_pending_state(self):
        self.open_fixture()
        self.assertEqual(self.open_post()[0], 200)
        # The confirming request is checked again: the local-only commit is refused, though the preview was not.
        self.assert_open_refused(self.open_post(self.local_only, confirm=True), 400, "not on main")
        # A confirmation nothing was shown for opens what it names, after the same checks.
        self.assertEqual(self.open_post(devices="lynx", confirm=True), (200, {"opened": self.BN3}))
        self.assertEqual(json.loads(read(self.rec3()))["devices"], [{"device": "lynx"}])

    def test_open_requires_full_commit(self):
        self.open_fixture()
        for confirm in (False, True):
            self.assert_open_refused(self.open_post(self.on_main[:12], confirm=confirm), 400, "full commit")

    def test_open_requires_origin_main(self):
        self.open_fixture()
        for commit in (self.local_only, "0" * 40):
            for confirm in (False, True):
                r = self.open_post(commit, confirm=confirm)
                self.assert_open_refused(r, 400, "not on main")
                self.assertEqual(r[1]["reason"], "This commit is not on origin/main after a fetch.")

    def test_open_requires_fetch(self):
        self.open_fixture()
        shutil.rmtree(self.fix + "/origin.git")   # origin is gone; the remote-tracking ref is still there
        for confirm in (False, True):
            r = self.open_post(confirm=confirm)
            self.assert_open_refused(r, 400, "fetch failed")
            self.assertEqual(r[1]["reason"], "fetch failed. Nothing was opened.")

    def test_open_preserves_existing_release(self):
        self.open_fixture()
        p = self.state + "/releases/%s.json" % BN
        before = read(p, "rb")
        for confirm in (False, True):
            st, reply = self.open_post(bn=BN, confirm=confirm)
            self.assertEqual((st, reply), (409, {"error": "already open", "reason": desk.OPEN_WORDS["already open"]}))
        with self.assertRaises(desk.Refused):
            desk.write_release(BN, self.on_main, [("lynx", None)], "desk:" + LOGIN)
        self.assertEqual(read(p, "rb"), before)
        self.assertEqual([l for l in self.open_logs(BN) if l["result"] == "opened"], [self.open_logs(BN)[0]])

    def test_open_argument_errors(self):
        self.open_fixture()
        for kw, words in (({"bn": "202612240"}, "build number '202612240' is not 10 digits"),
                          ({"devices": "lynx lynx"}, "device 'lynx' is named twice"),
                          ({"devices": "lynx:"}, "device 'lynx' names an empty out dir"),
                          ({"devices": "Lynx"}, "bad device 'Lynx' -- use lowercase alphanumerics"),
                          ({"devices": "  "}, "name the build number, the verified commit and at least one device"),
                          ({"commit": "xyz"}, "commit 'xyz' is not 7-40 lowercase hex")):
            self.assert_open_refused(self.open_post(confirm=True, **kw), 400, "usage", words)

    def test_open_body_contract(self):
        self.open_fixture()
        good = {"bn": self.BN3, "devices": "lynx", "commit": self.on_main, "confirm": True}
        for body in (b"", b"{", b"\xff", b"[]", json.dumps(dict(good, extra=1)).encode(),
                     json.dumps({k: v for k, v in good.items() if k != "confirm"}).encode(),
                     json.dumps(dict(good, confirm="true")).encode(), json.dumps(dict(good, confirm=1)).encode(),
                     json.dumps(dict(good, devices=["lynx"])).encode(), json.dumps(dict(good, bn=2026122401)).encode()):
            self.assert_open_refused(self.open_post(body=body), 400, "bad request")
        st, _, d = self.req("POST", "/api/open", self.as_login(LOGIN), b" " * (desk.BODY_MAX + 1))
        self.assertEqual((st, json.loads(d)), (413, {"error": "body too large"}))
        self.assertFalse(os.path.exists(self.rec3()))

    def test_open_busy(self):
        self.open_fixture()
        os.unlink(self.repo + "/.git/FETCH_HEAD")   # the fixture's own fetch
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            for confirm in (False, True):
                self.assert_open_refused(self.open_post(confirm=confirm), 409, "busy")
        finally:
            desk.CHILD_LOCK.release()
        self.assertFalse(os.path.exists(self.repo + "/.git/FETCH_HEAD"))   # no git ran while the lock was held
        self.assertEqual(self.open_post(confirm=True), (200, {"opened": self.BN3}))

    def oconfirm_js(self):
        js = desk.SCRIPT
        start = js.index("function oconfirm(")
        return js[start:js.index("\n", js.index("catch(", start))]

    def test_open_lost_answer_on_confirm(self):
        # The confirming POST can open the release and lose its answer on the way back. The page must not say that
        # nothing was opened: it says the release can be open and sends the maintainer to the release list.
        self.assertNotIn("Nothing was opened", desk.OPEN_WORDS["unsure"])
        self.assertIn("release list", desk.OPEN_WORDS["unsure"])
        conf = self.oconfirm_js()
        self.assertIn(".catch(function(){odrop();obtn(true);omsg(O['unsure']);});}", conf)
        self.assertNotIn("O['network']", conf)
        # The check writes nothing, so its own lost answer may still say "Nothing was opened".
        js = desk.SCRIPT
        check = js[js.index("function ocheck("):js.index("function oconfirm(")]
        self.assertIn(".catch(function(){obtn(true);omsg(O['network']);});}", check)
        # The recovery the words name: the release is in the list, and a second confirmation changes nothing.
        self.open_fixture()
        self.assertEqual(self.open_post(confirm=True), (200, {"opened": self.BN3}))   # its answer is lost
        before = read(self.rec3(), "rb")
        self.assertIn("<a href=\"/release/%s\">" % self.BN3, self.index(LOGIN))
        for confirm in (True, False):
            st, reply = self.open_post(confirm=confirm)
            self.assertEqual((st, reply), (409, {"error": "already open", "reason": desk.OPEN_WORDS["already open"]}))
        self.assertEqual(read(self.rec3(), "rb"), before)
        self.assertEqual([l["result"] for l in self.open_logs()], ["opened", "refused: already open",
                                                                    "refused: already open"])

    @unittest.skipUnless(shutil.which("node"), "no node: test_open_lost_answer_on_confirm pins the script's text")
    def test_open_lost_answer_in_the_page(self):
        # Runs the page's own SCRIPT in node with a stub DOM. The check's answer is the Desk's real reply; the
        # confirming request reaches the Desk (posted here) and then its answer is lost (the stub fetch rejects).
        self.open_fixture()
        st, preview = self.open_post()
        self.assertEqual(st, 200)
        harness = """
var E={};function el(id){if(!E[id])E[id]={id:id,value:'',textContent:'',hidden:true,disabled:false,
appendChild:function(){},addEventListener:function(){}};return E[id];}
var document={getElementById:el,querySelectorAll:function(){return [];},
createElement:function(){return el('x'+Math.random());}};
var location={pathname:'/',href:'/'};var sent=null;var PREVIEW=%s;
function fetch(u,o){var q=JSON.parse(o.body);if(!q.confirm)return Promise.resolve({status:200,
json:function(){return Promise.resolve(PREVIEW);}});sent=q;return Promise.reject(new TypeError('lost'));}
%s
var O=%s;
el('o-bn').value=%s;el('o-dev').value=%s;el('o-commit').value=%s;
function step(n,f){if(n==0){f();return;}setImmediate(function(){step(n-1,f);});}
ocheck();step(20,function(){var shown=E['o-msg'].textContent;oconfirm();step(20,function(){
process.stdout.write(JSON.stringify({shown:shown,sent:sent,msg:E['o-msg'].textContent,
confirmHidden:E['o-confirm'].hidden,op:OP}));});});
""" % (json.dumps(preview), desk.SCRIPT, json.dumps(desk.OPEN_WORDS), json.dumps(self.BN3),
               json.dumps(self.DEVS3), json.dumps(self.on_main))
        p = subprocess.run(["node", "-"], input=harness.encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           timeout=30)
        self.assertEqual(p.returncode, 0, p.stderr.decode())
        out = json.loads(p.stdout)
        self.assertEqual(out["shown"], desk.OPEN_WORDS["check these"])
        self.assertEqual(out["sent"], {"bn": self.BN3, "commit": self.on_main, "devices": self.DEVS3,
                                       "confirm": True})
        self.assertEqual(self.open_post(**{k: v for k, v in out["sent"].items() if k != "bn"}),
                         (200, {"opened": self.BN3}))   # the request took effect; only its answer was lost
        self.assertTrue(os.path.exists(self.rec3()))
        self.assertEqual(out["msg"], desk.OPEN_WORDS["unsure"])
        self.assertTrue(out["confirmHidden"])
        self.assertIsNone(out["op"])

    def index(self, login):
        st, _, d = self.req("GET", "/", self.as_login(login))
        self.assertEqual(st, 200)
        return d.decode()

    def test_open_form_visibility(self):
        form = ("<h2>%s</h2>" % desk.OPEN_WORDS["heading"], "id=openf", "id=o-commit", "oconfirm()")
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        page = self.index(LOGIN)
        for f in form:
            self.assertIn(f, page)
        self.assertIn("confirm:false", page)
        self.assertIn("confirm:true", page)
        self.assertIn(">%s</button>" % html_escape(desk.OPEN_WORDS["open"]), page)
        self.assertIn("<a href=\"/release/%s\">" % BN, page)
        for login, maint in ((OTHER, LOGIN), (LOGIN, None), (LOGIN, "")):
            if maint is None:
                os.environ.pop("NOWHERE_DESK_MAINTAINER", None)
            else:
                os.environ["NOWHERE_DESK_MAINTAINER"] = maint
            page = self.index(login)
            for f in form:
                self.assertNotIn(f, page, (login, maint))
            self.assertNotIn("<script>", page)
            self.assertIn("<a href=\"/release/%s\">" % BN, page)


    # ---- public checks (runbook §7; §9.4 check 6, §9.5 slice 11; NWP-20261217-29) ----
    def placed(self, dev="lynx"):
        """The device's manifest handed out and its .sig placed, as the Desk leaves them."""
        desk.record_handout(LOGIN, BN, dev, read(self.manifest(dev), "rb"), "listed")
        write(self.sig(dev), GOOD_SIG)

    def edge(self, over=None, dev="lynx"):
        """A fake edge keyed by (method, URL) serving exactly the files on disk; `over` replaces routes. Every call is
        recorded in self.calls."""
        man, sig = read(self.manifest(dev), "rb"), read(self.sig(dev), "rb")
        img = json.loads(man)["images"][0]
        iurl = img["url"] if img["url"].startswith("https://") else EDGE + img["url"]
        self.routes = {("GET", self.murl(dev)): (200, {}, man), ("GET", self.murl(dev) + ".sig"): (200, {}, sig),
                       ("HEAD", iurl): (200, {"content-length": str(img["size"])}, b"")}
        self.routes.update(over or {})
        self.calls = []

        def fake(method, url, cap):
            self.calls.append((method, url, cap))
            st, h, body = self.routes.get((method, url), (404, {}, b"not here"))
            return st, dict(h), body[:cap]

        old = desk.fetch
        desk.fetch = fake
        self.addCleanup(setattr, desk, "fetch", old)
        os.environ["NOWHERE_DESK_INSTALLER_BASE"] = EDGE

    @staticmethod
    def murl(dev="lynx"):
        return "%s/install/endospore/%s/manifest.json" % (EDGE, dev)

    def img_url(self, dev="lynx"):
        return EDGE + json.loads(read(self.manifest(dev), "rb"))["images"][0]["url"]

    def public(self, dev="lynx", headers=None):
        st, _, d = self.req("POST", "/api/release/%s/public/%s" % (BN, dev), headers)
        self.replies.append(d)
        return st, json.loads(d)

    def checks(self, dev="lynx"):
        st, j = self.public(dev)
        self.assertEqual(st, 200, j)
        self.assertEqual([c["id"] for c in j["checks"]], ["a", "b", "c", "d"])
        return {c["id"]: c for c in j["checks"]}

    def oks(self, c):
        return "".join(k for k in "abcd" if c[k]["ok"])

    def test_public_all_four_pass(self):
        self.placed()
        self.edge()
        c = self.checks()
        self.assertEqual(self.oks(c), "abcd", c)
        self.assertEqual(self.calls, [("GET", self.murl(), desk.MANIFEST_MAX + 1), ("GET", self.murl() + ".sig", 4097),
                                      ("HEAD", self.img_url(), 0)])
        self.assertEqual(self.img_url(), EDGE + "/install/endospore/lynx/%s/img/factory.zip" % VERSION)
        for _, u, _ in self.calls:
            self.assertNotIn("?", u)
        saved = json.loads(read(self.state + "/results/%s/public-lynx.json" % BN))
        self.assertEqual(saved["checks"], [c[k] for k in "abcd"])
        self.assertEqual(saved["login"], LOGIN)
        last = self.log()[-1]
        self.assertEqual({k: v for k, v in last.items() if k != "utc"},
                         {"login": LOGIN, "action": "public", "bn": BN, "device": "lynx", "result": "pass"})
        pg = self.page()
        self.assertLess(pg.index("<h2>Manifests</h2>"), pg.index("<h2>Public checks</h2>"))
        self.assertIn("run('/api/release/%s/public/lynx')" % BN, pg)
        self.assertNotIn("/public/tokay", pg)
        self.assertIn("after its signature is placed", pg)
        self.assertEqual(pg.count("<tr class=ok><td>&#10003;</td>"), 4)
        self.assertEqual(self.rstate(), "waiting for preflight")

    def test_public_build_mismatch_fails_a(self):
        self.placed()
        other = read(self.manifest("lynx"), "rb").replace(('"build": "%s"' % BN).encode(), b'"build": "2026112002"')
        self.edge({("GET", self.murl()): (200, {}, other)})
        c = self.checks()
        self.assertFalse(c["a"]["ok"])
        self.assertEqual((c["a"]["reason"], c["a"]["url"]), ("build is not this release", self.murl()))
        self.assertEqual(self.oks(c), "bc")
        self.assertEqual(self.log()[-1]["result"], "fail a,d")
        pg = self.page()
        self.assertIn("build is not this release", pg)
        self.assertIn(self.murl(), pg)

    def test_public_sig_404_fails_b(self):
        self.placed()
        self.edge({("GET", self.murl() + ".sig"): (404, {}, b"")})
        c = self.checks()
        self.assertEqual((c["b"]["reason"], c["b"]["url"]), ("not HTTP 200", self.murl() + ".sig"))
        self.assertEqual(self.oks(c), "ac")

    def test_public_content_length_off_by_one_fails_c(self):
        self.placed()
        size = json.loads(read(self.manifest("lynx"), "rb"))["images"][0]["size"]
        self.edge({("HEAD", self.img_url()): (200, {"content-length": str(size + 1)}, b"")})
        c = self.checks()
        self.assertEqual((c["c"]["reason"], c["c"]["url"]), ("Content-Length is not the signed size", self.img_url()))
        self.assertEqual(self.oks(c), "abd")

    def test_public_edge_size_only_differs_c_passes_d_fails(self):
        self.placed()
        m = json.loads(read(self.manifest("lynx"), "rb"))
        m["images"][0]["size"] += 1
        self.edge({("GET", self.murl()): (200, {}, (json.dumps(m, indent=1) + "\n").encode())})
        c = self.checks()
        self.assertTrue(c["c"]["ok"], c["c"])
        self.assertTrue(c["a"]["ok"], c["a"])
        self.assertEqual((c["d"]["reason"], c["d"]["url"]), ("edge manifest is not the manifest on disk", self.murl()))

    def test_public_disk_rewritten_after_handout_fails_d(self):
        self.placed()
        self.edge()   # the edge serves the handed-out bytes
        write(self.manifest("lynx"), self.manifest_bytes(read(self.webfactory("lynx"), "rb"), " "))
        c = self.checks()
        self.assertFalse(c["d"]["ok"], c["d"])
        self.assertEqual(c["d"]["url"], self.murl())
        self.assertEqual(self.oks(c), "abc")

    def test_public_edge_sig_different_fails_d(self):
        self.placed()
        self.edge({("GET", self.murl() + ".sig"): (200, {}, (GOOD_SIG + "\n").encode())})
        c = self.checks()
        self.assertEqual((c["d"]["reason"], c["d"]["url"]),
                         ("edge signature is not the placed signature", self.murl() + ".sig"))
        self.assertEqual(self.oks(c), "abc")

    def test_public_handout_not_disk_fails_d(self):
        self.placed()
        write(self.state + "/handouts/%s/lynx" % BN, hashlib.sha256(b"other bytes").hexdigest())
        self.edge()
        c = self.checks()
        self.assertEqual(c["d"]["reason"], "edge manifest is not the manifest handed out")
        self.assertEqual(self.oks(c), "abc")
        os.unlink(self.state + "/handouts/%s/lynx" % BN)
        c = self.checks()
        self.assertEqual(c["d"]["reason"], "manifest was never handed out")

    def test_public_redirect_fails_naming_both(self):
        self.placed()
        self.edge({("GET", self.murl()): (301, {"location": "/elsewhere/manifest.json"}, b"")})
        c = self.checks()
        self.assertEqual(c["a"]["reason"], "redirect refused")
        self.assertEqual(c["a"]["url"], "%s -> %s/elsewhere/manifest.json" % (self.murl(), EDGE))
        self.assertEqual(self.oks(c), "bc")
        self.assertNotIn(("GET", EDGE + "/elsewhere/manifest.json", desk.MANIFEST_MAX + 1), self.calls)

    def test_public_edge_body_past_a_full_size_manifest_fails(self):
        # RF-001: a disk manifest of exactly MANIFEST_MAX bytes; the edge serves it plus a suffix and no
        # Content-Length. The capped prefix equals the disk bytes, so only the over-cap read can catch it.
        man = read(self.manifest("lynx"), "rb")
        full = man + b" " * (desk.MANIFEST_MAX - len(man))
        write(self.manifest("lynx"), full)
        self.placed()
        self.edge({("GET", self.murl()): (200, {}, full + b"WRONG-EDGE-SUFFIX")})
        c = self.checks()
        self.assertEqual((c["a"]["reason"], c["a"]["url"]), ("edge body is over its cap", self.murl()))
        self.assertEqual((c["d"]["reason"], c["d"]["url"]), ("edge manifest not fetched", self.murl()))
        self.assertEqual(self.oks(c), "bc")
        self.edge()   # the same full-size manifest, served exactly, passes all four
        self.assertEqual(self.oks(self.checks()), "abcd")
        sig = read(self.sig("lynx"), "rb")
        self.edge({("GET", self.murl() + ".sig"): (200, {}, sig + b"\n" * (4097 - len(sig)))})
        c = self.checks()
        self.assertEqual((c["b"]["reason"], c["b"]["url"]), ("edge body is over its cap", self.murl() + ".sig"))
        self.assertEqual(self.oks(c), "ac")

    def test_public_base_refusals(self):
        self.placed()
        self.edge()
        for base in (None, "http://installer.example", "https://installer.example/x", "https://installer.example:8443",
                     "https://Installer.example", "https://u@installer.example", "https://installer.example/",
                     "https://installer.example?q", "https://installer.example#f", " https://installer.example",
                     "https://installer.example\n", "", "https://"):
            if base is None:
                os.environ.pop("NOWHERE_DESK_INSTALLER_BASE", None)
            else:
                os.environ["NOWHERE_DESK_INSTALLER_BASE"] = base
            self.assertEqual(self.public(), (409, {"error": "no installer base"}), repr(base))
            self.assertIsNone(desk.installer_base(), repr(base))
        self.assertEqual(self.calls, [])
        not_set = "<p class=fail>%s</p>" % html_escape(desk.DESK_WORDS["no installer base"])
        self.assertIn(not_set, self.page())
        os.environ["NOWHERE_DESK_INSTALLER_BASE"] = EDGE
        self.assertEqual(desk.installer_base(), EDGE)
        self.assertNotIn(not_set, self.page())

    def test_public_image_url_outside_the_path_is_never_fetched(self):
        zip_bytes = read(self.webfactory("lynx"), "rb")
        for url in ("/install/endospore/tokay/%s/img/factory.zip" % VERSION, "/install/endospore/lynx/../x.zip",
                    "/install/endospore/lynx//x.zip", "/install/endospore/lynx/x.zip?a", "/install/endospore/lynx/x#a",
                    "https://evil.example/install/endospore/lynx/x.zip", "/install/endospore/lynx/", "/elsewhere",
                    "/install/endospore/lynx/a:b"):
            write(self.manifest("lynx"), self.manifest_bytes(zip_bytes, url=url))
            self.placed()
            self.edge()
            c = self.checks()
            self.assertEqual(c["c"]["reason"], "image URL not on the installer path", url)
            self.assertEqual([m for m, _, _ in self.calls], ["GET", "GET"], url)
            self.assertEqual(self.oks(c), "abd", url)
            self.assertIsNone(desk.public_urls(EDGE, "lynx", json.loads(read(self.manifest("lynx"), "rb")))[2])
        self.assertEqual(desk.public_urls(EDGE, "lynx", {"images": [{"url": "/install/endospore/lynx/1/img/f.zip"}]}),
                         (self.murl(), self.murl() + ".sig", EDGE + "/install/endospore/lynx/1/img/f.zip"))

    def test_public_dl_url_is_headed_directly(self):
        # NWP-20261219-04: a new manifest's image is on dl.nowhere.mobile; the Desk HEADs that URL as it is, and keeps
        # the manifest and .sig checks on the storefront.
        zip_bytes = read(self.webfactory("lynx"), "rb")
        url = "https://dl.nowhere.mobile/endospore/lynx/0.5.63/lynx-webfactory-%s.zip" % BN
        write(self.manifest("lynx"), self.manifest_bytes(zip_bytes, url=url))
        self.placed()
        self.edge()
        c = self.checks()
        self.assertEqual(self.oks(c), "abcd")
        self.assertEqual([(m, u) for m, u, _ in self.calls], [("GET", self.murl()), ("GET", self.murl() + ".sig"),
                                                              ("HEAD", url)])
        self.assertEqual(desk.public_urls(EDGE, "lynx", {"images": [{"url": url}]})[2], url)
        os.environ["NOWHERE_DL_BASE"] = "https://dl.example.org"
        self.addCleanup(os.environ.pop, "NOWHERE_DL_BASE", None)
        other = url.replace("dl.nowhere.mobile", "dl.example.org")
        self.assertEqual(desk.public_urls(EDGE, "lynx", {"images": [{"url": other}]})[2], other)
        self.assertEqual(desk.public_urls(EDGE, "lynx", {"images": [{"url": url}]})[2], url)

    def test_public_dl_url_outside_its_device_is_never_fetched(self):
        zip_bytes = read(self.webfactory("lynx"), "rb")
        good = "https://dl.nowhere.mobile/endospore/lynx/0.5.63/lynx-webfactory-%s.zip" % BN
        for url in (good.replace("/lynx/", "/tegu/"), good.replace("lynx-web", "tegu-web"),
                    good.replace("dl.nowhere.mobile", "evil.example"), good + "?a", good + "#a",
                    good.replace("dl.nowhere.mobile", "dl.nowhere.mobile:8443"),
                    good.replace("https://", "https://u@"), good.replace("https://", "http://"),
                    good.replace("/endospore/", "/diaspore/"), good.replace("0.5.63", "0.5.63/.."),
                    good.replace("webfactory", "factory")):
            write(self.manifest("lynx"), self.manifest_bytes(zip_bytes, url=url))
            self.placed()
            self.edge()
            c = self.checks()
            self.assertEqual(c["c"]["reason"], "image URL not on the installer path", url)
            self.assertEqual([m for m, _, _ in self.calls], ["GET", "GET"], url)
            self.assertIsNone(desk.public_urls(EDGE, "lynx", {"images": [{"url": url}]})[2], url)

    def test_public_no_sig_is_409_and_fetches_nothing(self):
        desk.record_handout(LOGIN, BN, "lynx", read(self.manifest("lynx"), "rb"), "listed")
        write(self.sig("lynx"), GOOD_SIG)
        self.edge()
        os.unlink(self.sig("lynx"))
        self.assertEqual(self.public(), (409, {"error": "no signature placed"}))
        self.assertEqual(self.calls, [])
        self.assertFalse(os.path.exists(self.state + "/results/%s/public-lynx.json" % BN))

    def test_public_busy_is_409(self):
        self.placed()
        self.edge()
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertEqual(self.public(), (409, {"error": "busy"}))
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(self.calls, [])
        self.assertEqual(self.oks(self.checks()), "abcd")

    def test_public_unknown_and_cross_origin(self):
        self.placed()
        self.edge()
        self.assertEqual(self.public("pixel")[0], 404)
        st, _, _ = self.req("POST", "/api/release/2026112099/public/lynx")
        self.assertEqual(st, 404)
        self.assertEqual(self.public(headers=dict(GOOD, Origin="https://evil.example"))[0], 403)
        self.assertEqual(self.calls, [])

    def test_public_log_and_reply_carry_no_body(self):
        self.placed()
        body = b"EDGE-BODY-SENTINEL-4711"
        self.edge({("GET", self.murl() + ".sig"): (200, {}, body),
                     ("GET", self.murl()): (200, {}, read(self.manifest("lynx"), "rb") + body)})
        c = self.checks()
        self.assertEqual(self.oks(c), "bc")
        text = read(self.state + "/log.jsonl") + read(self.state + "/results/%s/public-lynx.json" % BN)
        text += b"".join(self.replies).decode() + self.page()
        for secret in (body.decode(), MARKER, GOOD_SIG):
            self.assertNotIn(secret, text)

    def test_public_real_fetch_refuses_redirect_and_caps(self):
        seen = []

        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def answer(self, body):
                seen.append((self.command, self.path))
                if self.path.endswith("/manifest.json"):
                    self.send_response(301)
                    self.send_header("Location", "/second")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                if self.command != "HEAD":
                    self.wfile.write(body)

            def do_GET(self):
                self.answer(b"B" * 10000)

            def do_HEAD(self):
                self.answer(b"B" * 10000)

        srv = http.server.HTTPServer(("127.0.0.1", 0), H)
        t = threading.Thread(target=srv.serve_forever, args=(0.05,), daemon=True)
        t.start()
        try:
            base = "http://127.0.0.1:%d" % srv.server_address[1]
            st, h, body = desk.fetch("GET", base + "/big", 100)
            self.assertEqual((st, len(body)), (200, 100))
            st, h, body = desk.fetch("HEAD", base + "/big", 0)
            self.assertEqual((st, h.get("content-length"), body), (200, "10000", b""))
            self.placed()
            c = {x["id"]: x for x in desk.run_public_checks(BN, "lynx", base)}
            man = base + "/install/endospore/lynx/manifest.json"
            self.assertEqual((c["a"]["ok"], c["a"]["reason"]), (False, "redirect refused"))
            self.assertEqual(c["a"]["url"], "%s -> %s/second" % (man, base))
            self.assertNotIn(("GET", "/second"), seen)
            self.assertIn(("GET", "/install/endospore/lynx/manifest.json"), seen)
        finally:
            srv.shutdown()
            srv.server_close()
            t.join(10)

# (name, exact old text in release_desk.py, new text, the test that must convict it)
    # ---- source and images (§9.2 step 10, NWP-20261219-03) ----
    # Two releases of one repo: OLD (0.5.61) and NEW (0.5.62), each at its own full commit, each device with a signed
    # target_files, a webfactory its manifest pins, and a public-check pass. The checkout's two publication scripts and
    # sitting-guard.sh are stubs: each records one tab-separated line in $FIX/pub.calls (its kind, dry or push, the
    # sha256 of PUBLISH_TOKEN or -, the cwd, PUBLISH_VERSION, PUB_REMOTE, argv), prints $FIX/<kind>.<mode>.out and
    # exits $FIX/<kind>.<mode>.rc (mode dry, push, or r2 for --r2). GitHub main's history is self.history, newest first, kept in $FIX/history.tsv
    # (desk.gh_history is replaced). Like the real scripts, a source push that prints its "pushed" line puts the
    # snapshot at main's head, and an images push refuses a version with no snapshot anywhere in main's history, with
    # the real script's words (test_publish_image_script_history_contract pins that rule in ci/publish-images.sh).
    PUB_STUB = r"""#!/bin/bash
k=%s; m=dry; for a in "$@"; do [ "$a" = --push ] && m=push; [ "$a" = --r2 ] && m=r2; done
t=-; [ -n "${PUBLISH_TOKEN+x}" ] && t=$(printf %%s "$PUBLISH_TOKEN" | sha256sum | cut -c1-64)
printf '%%s\t%%s\t%%s\t%%s\t%%s\t%%s\t%%s\n' "$k" "$m" "$t" "$(pwd)" "${PUBLISH_VERSION-}" "${PUB_REMOTE-}" "$*" >> "$FIX/pub.calls"
if [ "$k$m" = imgpush ]; then
  if ! cut -f 2 "$FIX/history.tsv" | grep -q "^Publish endospore $2 (source: nowhere-phone@"; then
    echo "[images] main of the public repo holds no $2 source snapshot: publish the source first (§8b)"; exit 1
  fi
fi
cat "$FIX/$k.$m.out"
[ -e "$FIX/echo-token" ] && echo "leak ${PUBLISH_TOKEN-}" >&2
rc="$(cat "$FIX/$k.$m.rc")"
if [ "$k$m$rc" = srcpush0 ] && grep -q '^\[publish\] pushed ' "$FIX/$k.$m.out"; then
  { printf '%%s\tPublish endospore %%s (source: nowhere-phone@%%s)\n' "$(printf %%s "$PUBLISH_VERSION" | sha1sum | cut -c1-40)" \
      "$PUBLISH_VERSION" "$(git rev-parse HEAD | cut -c1-12)"; cat "$FIX/history.tsv"; } > "$FIX/history.new"
  mv "$FIX/history.new" "$FIX/history.tsv"
fi
exit "$rc"
"""

    @property
    def history(self):
        return [tuple(l.split("\t", 1)) for l in read(self.fix + "/history.tsv").splitlines()]

    @history.setter
    def history(self, rows):
        write(self.fix + "/history.tsv", "".join("%s\t%s\n" % r for r in rows))
    OLD, NEW = ("2026112204", "0.5.61"), ("2026112502", "0.5.62")

    def pub_fixture(self):
        os.environ.update(GIT_ENV)
        desk.CANARY_SEEN.clear()
        r = self.repo
        write(r + "/ci/publish-source.sh", self.PUB_STUB % "src", 0o755)
        write(r + "/ci/publish-images.sh", self.PUB_STUB % "img", 0o755)
        write(r + "/editions/endospore/build/sitting-guard.sh", self.PUB_STUB.replace("#!/bin/bash", "") % "guard",
              0o755)
        write(r + "/ci/publish-docs.tsv", "docs/a.md\tpublic\n")
        write(r + "/ci/publish-held.tsv", "")
        self.git("init", "-q")
        self.commits = {}
        for bn, v in (self.OLD, self.NEW):
            write(r + "/core/vendor-common/etc/nowhere-ota-version", v + "\n")
            self.git("add", "-A")
            self.git("commit", "-q", "-m", "release " + v)
            self.commits[bn] = self.git("rev-parse", "HEAD")
        subprocess.run(["git", "clone", "-q", "--bare", r, self.fix + "/origin.git"], check=True,
                       stderr=subprocess.DEVNULL)
        self.git("remote", "add", "origin", self.fix + "/origin.git")
        for bn, v in (self.OLD, self.NEW):
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(desk.cmd_open([bn, self.commits[bn], "lynx", "tokay"]), 0)
            write(r + "/editions/endospore/canary-pass/" + v, "canary\n")
            for d in self.devs:
                self.pub_artifacts(bn, d, v, self.commits[bn])
                write(self.state + "/results/%s/public-%s.json" % (bn, d), json.dumps(
                    {"utc": "x", "login": LOGIN, "checks": [{"id": c, "ok": True} for c in "abcd"]}))
        for kind in ("src", "img", "guard"):
            for m in ("dry", "push", "r2"):
                write("%s/%s.%s.out" % (self.fix, kind, m), "")
                write("%s/%s.%s.rc" % (self.fix, kind, m), "0")
        self.history = []
        old = desk.gh_history
        desk.gh_history = lambda: list(self.history)
        self.addCleanup(setattr, desk, "gh_history", old)

    def pub_artifacts(self, bn, d, version, source):
        rd = "%s/releases/%s/release-%s-%s" % (self.tree, bn, d, bn)
        with zipfile.ZipFile("%s/%s-target_files.zip" % (rd, d) if os.path.isdir(rd) else self._mk(rd, d), "w") as z:
            z.writestr("SYSTEM/etc/nowhere-ota-version", version + "\n")
            z.writestr("SYSTEM/etc/nowhere/source-commit", source + "\n")
        wf = os.urandom(512)
        write("%s/%s-webfactory-%s.zip" % (rd, d, bn), wf)
        write("%s/%s-manifest-%s.json" % (rd, d, bn), json.dumps(
            {"build": bn, "images": [{"sha256": hashlib.sha256(wf).hexdigest(), "size": len(wf)}]}))

    @staticmethod
    def _mk(rd, d):
        os.makedirs(rd, exist_ok=True)
        return "%s/%s-target_files.zip" % (rd, d)

    def wf_sha(self, bn, d):
        return hashlib.sha256(read("%s/releases/%s/release-%s-%s/%s-webfactory-%s.zip" % (
            self.tree, bn, d, bn, d, bn), "rb")).hexdigest()

    SRC_CLEAN = ("[publish] edition=endospore  src=nowhere-phone@x  version=v\n"
                 "[publish] docs: published 40, held back 9, unclassified 0; links OK\n"
                 "[publish] secret-scan: clean\n[publish] DRY-RUN -- no push.\n")

    def img_report(self, bn, v, revised=False, drop=(), routes=None, extra=""):
        """The images dry run's report for bn. drop: lines to leave out, by a substring."""
        out, sums = [], []
        for d in self.devs:
            for k in ("factory", "ota_update", "webfactory"):
                n = "%s-%s-%s.zip" % (d, k, bn)
                sha = self.wf_sha(bn, d) if k == "webfactory" else hashlib.sha256(n.encode()).hexdigest()
                out.append("[images] asset %s 512 bytes" % n)
                if revised:
                    out.append("[images] route %s %s" % (n, (routes or {}).get(n, "github")))
                    out.append("[images] sha256 %s %s" % (n, sha))
                    if k == "webfactory":
                        out.append("[images] manifest %s matched dl" % n)
                sums.append("%s  %s" % (sha, n))
        s = "endospore-%s-%s-SHA256SUMS.txt" % (v, bn)
        out.append("[images] asset %s 300 bytes" % s)
        if revised:
            out.append("[images] route %s github" % s)
            out.append("[images] readiness r2-credentials unverified: the dry run reads no credentials")
        else:
            out += sorted(sums)
        out.append("[images] dry run: 7 assets for endospore %s build %s; nothing sent" % (v, bn))
        return "\n".join(l for l in out if not any(x in l for x in drop)) + "\n" + extra

    def pub_outputs(self, bn, v, src=None, img=None):
        write(self.fix + "/src.dry.out", self.SRC_CLEAN if src is None else src)
        write(self.fix + "/img.dry.out", self.img_report(bn, v) if img is None else img)
        write(self.fix + "/src.push.out", "[publish] pushed endospore %s to %s (main)\n" % (v, desk.PUB_REMOTE))
        write(self.fix + "/img.push.out", "[images] published endospore %s build %s: 7 assets to "
                                          "https://github.com/nowhere-mobile/endospore/releases/tag/v%s\n" % (v, bn, v))
        write(self.fix + "/guard.dry.out", "sitting-guard: no other process of uid 1\n")

    def snap(self, bn, v):
        return ("%040x" % int(bn), "Publish endospore %s (source: nowhere-phone@%s)" % (v, self.commits[bn][:12]))

    def pub_post(self, bn, kind, body=None):
        st, _, d = self.req("POST", "/api/release/%s/publish/%s" % (bn, kind), None, body)
        self.replies.append(d)
        if st == 202:
            self.wait_session()
        return st, json.loads(d)

    def pub_rec(self, bn):
        return desk.read_json(self.state + "/results/%s/publish.json" % bn) or {}

    def pub_calls(self):
        p = self.fix + "/pub.calls"
        return [l.split("\t") for l in read(p).splitlines()] if os.path.exists(p) else []

    def page_of(self, bn):
        st, _, d = self.req("GET", "/release/" + bn)
        self.assertEqual(st, 200)
        self.replies.append(d)
        return d.decode()

    def assert_no_worktree(self):
        d = self.state + "/worktrees"
        self.assertEqual(os.listdir(d) if os.path.isdir(d) else [], [], "a worktree was left behind")
        wl = self.git("worktree", "list", "--porcelain")
        self.assertEqual(wl.count("worktree "), 1, wl)

    TOKEN = "ghp_SENTINEL" + "Q7a" * 10
    TOKEN_SHA = hashlib.sha256(TOKEN.encode()).hexdigest()

    def dry_then_push(self, bn, v):
        self.srv.private = True
        self.pub_outputs(bn, v)
        st, j = self.pub_post(bn, "dry")
        self.assertEqual((st, j), (202, {"result": "started"}))
        self.assertEqual(self.pub_rec(bn)["dry"]["result"], "done", self.pub_rec(bn))
        return self.pub_post(bn, "push", {"token": self.TOKEN})

    def test_publish_happy_new_release(self):
        self.pub_fixture()
        bn, v = self.NEW
        before = desk.release_state(desk.load_release(bn))
        self.srv.private = True
        self.pub_outputs(bn, v)
        pg = self.page_of(bn)
        self.assertIn("run('/api/release/%s/publish/dry')" % bn, pg)
        self.assertNotIn("id=gt", pg, "Push shows before a dry run")
        self.assertEqual(self.pub_post(bn, "dry")[0], 202)
        dry = self.pub_rec(bn)["dry"]
        self.assertTrue(dry["source"]["clean"] and dry["images"]["clean"], dry)
        self.assertEqual((dry["commit"], dry["version"]), (self.commits[bn], v))
        self.assertEqual(len(dry["images"]["assets"]), 7)
        pg = self.page_of(bn)
        self.assertIn("id=gt", pg)
        self.assertIn(self.wf_sha(bn, "lynx"), pg)
        st, j = self.pub_post(bn, "push", {"token": self.TOKEN})
        self.assertEqual(st, 202, j)
        push = self.pub_rec(bn)["push"]
        self.assertEqual(push["result"], "published", push)
        self.assertEqual(push["source"]["line"], "[publish] pushed endospore %s to %s (main)" % (v, desk.PUB_REMOTE))
        self.assertEqual(push["images"]["url"], "https://github.com/nowhere-mobile/endospore/releases/tag/v" + v)
        self.assertTrue(push["started_utc"] and push["ended_utc"])
        calls = self.pub_calls()
        self.assertEqual([(c[0], c[1]) for c in calls],
                         [("src", "dry"), ("img", "dry"), ("guard", "dry"), ("src", "push"), ("img", "push")])
        self.assertEqual(calls[0][4], v, "the source dry run's PUBLISH_VERSION")
        self.assertEqual(calls[3][4:6], [v, desk.PUB_REMOTE])
        self.assertEqual(calls[4][6], "endospore %s %s/releases/%s --push" % (v, self.tree, bn))
        self.assertTrue(calls[3][3].startswith(self.state + "/worktrees/"), calls[3][3])
        self.assertEqual(calls[2][6], str(os.getpid()), "the guard is given the Desk's own pid")
        pg = self.page_of(bn)
        self.assertIn("It worked: [images] published endospore " + v, pg)
        self.assertIn("took", pg)
        self.assertEqual(desk.release_state(desk.load_release(bn)), before, "step 10 changed what release_state reads")
        self.assert_no_worktree()

    def test_publish_token_boundary(self):
        self.pub_fixture()
        os.environ["PUBLISH_TOKEN"] = "inherited-" + self.TOKEN
        os.environ["PUBLISH_REPLACE_HISTORY"] = "1"
        write(self.fix + "/echo-token", "")
        bn, v = self.NEW
        self.assertEqual(self.dry_then_push(bn, v)[0], 202)
        self.assertEqual(self.pub_rec(bn)["push"]["result"], "published", self.pub_rec(bn))
        for c in self.pub_calls():
            self.assertEqual(c[2], self.TOKEN_SHA if c[1] == "push" and c[0] != "guard" else "-",
                             "PUBLISH_TOKEN reached %s %s" % (c[0], c[1]))
        for top, _, files in os.walk(self.state):
            for f in files:
                self.assertNotIn(self.TOKEN.encode(), read(os.path.join(top, f), "rb"), "the token is in " + f)
        for kind in ("publish-dry", "publish-push"):
            st, _, d = self.req("GET", "/release/%s/details/%s" % (bn, kind))
            self.replies.append(d)
        self.assertIn(b"leak [token]", self.replies[-1])
        self.page_of(bn)
        self.replies.append(json.dumps(self.pub_post(bn, "push", {"token": self.TOKEN + "!"})[1]).encode())
        for d in self.replies:
            self.assertNotIn(self.TOKEN.encode(), d)

    def test_publish_token_argv(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.dry_then_push(bn, v)
        calls = self.pub_calls()
        self.assertEqual(len(calls), 5)
        for c in calls:
            self.assertNotIn(self.TOKEN, "\t".join(c))

    def test_publish_clean_dry_required(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.srv.private = True
        self.assertEqual(self.pub_post(bn, "push", {"token": self.TOKEN}), (409, {"error": desk.PUB_WORDS["no dry run"]}))
        cases = [("src", self.SRC_CLEAN + "[publish] !! potential secrets at 1 place(s) -- REVIEW\n"),
                 ("src", self.SRC_CLEAN.replace("unclassified 0", "unclassified 1")),
                 ("img", self.img_report(bn, v, drop=("tokay-ota_update-%s.zip 512" % bn,)))]
        for half, text in cases:
            self.pub_outputs(bn, v, **{half: text})
            self.assertEqual(self.pub_post(bn, "dry")[0], 202)
            self.assertFalse(self.pub_rec(bn)["dry"][{"src": "source", "img": "images"}[half]]["clean"])
            self.assertNotIn("id=gt", self.page_of(bn))
            self.assertEqual(self.pub_post(bn, "push", {"token": self.TOKEN}),
                             (409, {"error": desk.PUB_WORDS["dry not clean"]}), text)
        self.assertEqual([c[1] for c in self.pub_calls()], ["dry"] * 6, "a push ran without a clean dry run")

    DOCS_HEAD = "[publish] !! 2 file(s) under docs/ with no row in ci/publish-docs.tsv -- not classified:"
    SCAN_HEAD = "[publish] !! potential secrets at 3 place(s) -- REVIEW before publishing (file:line):"

    def flagged_dry(self, text):
        """One dry run whose source half prints text. -> (the stored source record, the page after its Source line)."""
        bn, v = self.NEW
        self.pub_outputs(bn, v, src=text)
        self.assertEqual(self.pub_post(bn, "dry")[0], 202)
        page = self.page_of(bn)
        self.assertEqual(page.count("<p>Source: "), 1)
        return self.pub_rec(bn)["dry"]["source"], page.split("<p>Source: ", 1)[1].split("</p>", 1)[1]

    def test_publish_flagged_places(self):
        self.pub_fixture()
        docs = ["docs/new-a.md", "docs/new-b.md"]
        hits = ["core/a.go:12", "core/b.txt:7 (email address)", "core/c.zip!inner/d.key"]
        src, after = self.flagged_dry("\n".join(
            [self.DOCS_HEAD] + ["    " + p for p in docs]
            + ["[publish] docs: published 40, held back 9, unclassified 2; links OK", self.SCAN_HEAD]
            + ["    " + p for p in hits]
            + ["[publish] export tree: 3 file(s)", "    export-one.md", "    export-two.md", ""]))
        self.assertEqual(src["flagged"], [{"head": self.DOCS_HEAD, "places": docs},
                                          {"head": self.SCAN_HEAD, "places": hits}])
        self.assertIs(src["clean"], False)
        want = [self.DOCS_HEAD] + docs + [self.SCAN_HEAD] + hits
        for private in (False, True):   # a login that may only read sees the same lists
            self.srv.private = private
            page = self.page_of(self.NEW[0])
            after = page.split("<p>Source: ", 1)[1].split("</p>", 1)[1]
            at = [after.find(desk.html.escape(w)) for w in want]
            self.assertNotIn(-1, at, "a place or its header is not on the page")
            self.assertEqual(at, sorted(at), "a place is not under its own header")
            self.assertNotIn("export", after.split("<p>Images: ")[0])
            self.assertIn("Details of the dry run", after)
            self.assertNotIn("id=gt", page)
            self.assertNotIn("pubpush()\"", page)

    def test_publish_flagged_escape_and_cap(self):
        self.pub_fixture()
        odd = 'docs/<b>&"x".md'
        twenty, more = ["core/t%02d.go:1" % i for i in range(20)], ["core/m%02d.go:1" % i for i in range(21)]
        heads = ["[publish] !! <one>:", "[publish] !! two:", "[publish] !! three:"]
        src, after = self.flagged_dry("".join(
            "%s\n%s" % (h, "".join("    %s\n" % p for p in ps)) for h, ps in zip(heads, ([odd], twenty, more))))
        self.assertEqual([f["places"] for f in src["flagged"]], [[odd], twenty, more])
        self.assertIn("docs/&lt;b&gt;&amp;&quot;x&quot;.md", after)
        self.assertIn("[publish] !! &lt;one&gt;:", after)
        self.assertNotIn("<b>&", after)
        self.assertNotIn("<one>", after)
        second, third = after.split(heads[1], 1)[1].split(heads[2], 1)
        self.assertEqual(re.findall(r"core/t[0-9]+\.go:1", second), twenty)
        self.assertNotIn(" more<", second)
        self.assertEqual(re.findall(r"core/m[0-9]+\.go:1", third), more[:20])
        self.assertEqual(re.findall(r"\+[0-9]+ more", third), ["+1 more"])

    def test_publish_flagged_old_record(self):
        self.pub_fixture()
        bn = self.NEW[0]
        self.flagged_dry(self.SCAN_HEAD + "\n    core/a.go:12\n")
        rec = self.pub_rec(bn)
        self.assertEqual(rec["dry"]["source"].pop("flagged")[0]["places"], ["core/a.go:12"])
        good = {"head": "[publish] !! kept:", "places": ["core/kept.go:3"]}
        for flagged in (None, "core/a.go:12", 7, {"head": "x"},
                        ["core/a.go:12", {"places": ["core/a.go:12"]}, {"head": 1, "places": ["core/a.go:12"]},
                         {"head": "h", "places": "core/a.go:12"}, {"head": "h", "places": ["core/a.go:12", 1]},
                         {"head": "h"}, good]):
            if flagged is not None:   # None: the record of a Desk before the field
                rec["dry"]["source"]["flagged"] = flagged
            write(self.state + "/results/%s/publish.json" % bn, json.dumps(rec))
            page = self.page_of(bn)
            self.assertIn("<p>Source: <span class=fail>%s</span></p>" % desk.html.escape(self.SCAN_HEAD), page)
            self.assertNotIn("core/a.go:12", page, flagged)
            self.assertEqual("core/kept.go:3" in page, isinstance(flagged, list), flagged)

    def test_publish_flagged_parser(self):
        def flagged(*lines):
            return [(f["head"], f["places"]) for f in desk.parse_source_dry(0, "\n".join(lines))["flagged"]]
        a, b = "[publish] !! a:", "[publish] !! b:"
        self.assertEqual(flagged(a, b, "    x:1 \t", "    x:1"), [(a, []), (b, ["x:1", "x:1"])])
        for end in ("     deeper", "   shallow", "    \ttab", "", "    ", "[publish] ABORT: stop"):
            self.assertEqual(flagged(a, "    x:1", end, "    y:2"), [(a, ["x:1"])], repr(end))
        for text in (self.SRC_CLEAN, "    x:1\n" + self.SRC_CLEAN + "    y:2\n"):
            r = desk.parse_source_dry(0, text)
            self.assertEqual((r["clean"], r["flagged"], r["blocks"], r["refusal"]), (True, [], [], ""))
        r = desk.parse_source_dry(1, self.SRC_CLEAN + "[publish] ABORT: stop\n" + a + "\n    x:1\n")
        self.assertEqual((r["clean"], r["docs"], r["scan"], r["blocks"], r["refusal"]), (False, "0", True, [a], a))

    def test_publish_commit_binding(self):
        self.pub_fixture()
        bn, v = self.NEW
        for d in self.devs:
            self.pub_artifacts(bn, d, v, self.commits[self.OLD[0]])
        self.pub_outputs(bn, v)
        st, j = self.pub_post(bn, "dry")
        self.assertEqual(st, 409, j)
        self.assertIn("not from the release's commit", j["error"])
        self.assertIn("not from the release", self.page_of(bn))
        self.assertEqual(self.pub_calls(), [])

    def test_publish_marker_binding(self):
        self.pub_fixture()
        bn, v = self.OLD
        for d in self.devs:
            self.pub_artifacts(bn, d, self.NEW[1], self.commits[bn])
        write(self.repo + "/editions/endospore/canary-pass/" + self.NEW[1], "canary\n")
        self.pub_outputs(bn, self.NEW[1])
        self.assertEqual(self.pub_post(bn, "dry")[0], 202)
        rec = self.pub_rec(bn)["dry"]
        self.assertEqual(rec["result"], "refused", rec)
        self.assertEqual(rec["refusal"], desk.PUB_WORDS["marker"] % (v, self.NEW[1]))
        self.assertEqual(self.pub_calls(), [])
        self.assert_no_worktree()

    def test_publish_sitting_guard(self):
        self.pub_fixture()
        bn, v = self.NEW
        write(self.fix + "/guard.dry.rc", "1")
        self.pub_outputs(bn, v)
        write(self.fix + "/guard.dry.out", "pid 4242 act_runner\nend these (an agent session included) and run again\n")
        self.srv.private = True
        self.pub_post(bn, "dry")
        self.assertEqual(self.pub_post(bn, "push", {"token": self.TOKEN})[0], 202)
        push = self.pub_rec(bn)["push"]
        self.assertEqual((push["result"], push["refusal"]), ("refused", desk.PUB_WORDS["guard"]), push)
        self.assertEqual([(c[0], c[1]) for c in self.pub_calls()], [("src", "dry"), ("img", "dry"), ("guard", "dry")])
        st, _, d = self.req("GET", "/release/%s/details/publish-push" % bn)
        self.assertIn(b"pid 4242 act_runner", d)
        self.assertIn(html_escape(desk.PUB_WORDS["guard"]), self.page_of(bn))
        self.assert_no_worktree()

    # NWP-20270107-10: the page's reload tag, when what runs changes between the first section and the last.
    RELOAD_TAG = "<meta http-equiv=refresh content=10>"

    def run_kinds(self):
        """-> [(kind, start, end)]: the six kinds of run, set and cleared by hand for BN."""
        def var(name, value):
            self.addCleanup(setattr, desk, name, None)
            return name, lambda: setattr(desk, name, value), lambda: setattr(desk, name, None)

        def build(state):
            return lambda: desk.save_build(BN, {"lynx": {"state": state}})
        # The GET's own tick would start the queued device.
        self.addCleanup(setattr, desk, "build_tick", desk.build_tick)
        desk.build_tick = lambda: None
        return [var("ACTIVE_BN", BN), var("ACTIVE_PUB", BN), ("build", build("queued"), build("failed")),
                var("ACTIVE_OTA", (BN, "lynx")), var("ACTIVE_INSTALLER", (BN, "lynx")), var("ACTIVE_R2", BN)]

    def before_the_last_section(self, act):
        """act() runs while a page is drawn, just before bump_section, its last section."""
        real = desk.bump_section
        self.addCleanup(setattr, desk, "bump_section", real)

        def wrapped(*a):
            act()
            return real(*a)
        desk.bump_section = wrapped

    def test_reload_tag_when_a_run_ends_while_the_page_is_drawn(self):
        now = []
        self.before_the_last_section(lambda: now[0]())
        for kind, start, end in self.run_kinds():
            with self.subTest(kind):
                now[:] = [end]
                start()
                self.assertIn(self.RELOAD_TAG, self.page(), "a page drawn while the run ended never reloads")
                self.assertNotIn(self.RELOAD_TAG, self.page(), "the page reloads with nothing running")

    def test_reload_tag_when_a_run_starts_while_the_page_is_drawn(self):
        now = []
        self.before_the_last_section(lambda: now[0]())
        for kind, start, end in self.run_kinds():
            with self.subTest(kind):
                now[:] = [start]
                try:
                    self.assertIn(self.RELOAD_TAG, self.page(), "a page drawn while the run started never reloads")
                finally:
                    end()

    def test_reload_tag_absent_when_nothing_runs(self):
        self.assertNotIn(self.RELOAD_TAG, self.page())

    def test_reload_shows_a_refused_push(self):
        self.pub_fixture()
        bn, v = self.NEW
        write(self.fix + "/guard.dry.rc", "1")
        self.pub_outputs(bn, v)
        self.srv.private = True
        self.assertEqual(self.pub_post(bn, "dry")[0], 202)
        self.assertNotIn(self.RELOAD_TAG, self.page_of(bn))
        go, ended = threading.Event(), []

        def held():
            go.wait(START_WAIT)
            return list(self.history)

        def finish():   # the push ends here: its record is saved before CHILD_LOCK is released
            go.set()
            ended.append(desk.CHILD_LOCK.acquire(timeout=START_WAIT))
            if ended[-1]:
                desk.CHILD_LOCK.release()
        desk.gh_history = held   # pub_fixture restores it
        self.before_the_last_section(finish)
        try:
            st, _, d = self.req("POST", "/api/release/%s/publish/push" % bn, None, {"token": self.TOKEN})
            self.assertEqual(st, 202, d)
            pg = self.page_of(bn)
        finally:
            go.set()
        self.assertEqual(ended, [True], "the push did not end while the page was drawn")
        self.assertIn(html_escape(desk.PUB_WORDS["running"]), pg)
        self.assertIn(self.RELOAD_TAG, pg, "the page says the push runs and never reloads")
        pg = self.page_of(bn)
        self.assertIn(html_escape(desk.PUB_WORDS["guard"]), pg)
        self.assertNotIn(html_escape(desk.PUB_WORDS["running"]), pg)
        self.assertNotIn(self.RELOAD_TAG, pg)

    def test_publish_public_gate(self):
        self.pub_fixture()
        bn, v = self.NEW
        p = self.state + "/results/%s/public-tokay.json" % bn
        rec = json.loads(read(p))
        rec["checks"][2]["ok"] = False
        write(p, json.dumps(rec))
        pg = self.page_of(bn)
        self.assertNotIn("/publish/dry", pg)
        self.assertIn(html_escape(desk.PUB_WORDS["public"] % "tokay"), pg)
        self.assertEqual(self.pub_post(bn, "dry"), (409, {"error": desk.PUB_WORDS["public"] % "tokay"}))
        os.unlink(p)
        self.assertEqual(self.pub_post(bn, "dry")[0], 409)
        self.assertEqual(self.pub_calls(), [])

    def test_publish_canary_gate(self):
        self.pub_fixture()
        bn, v = self.NEW
        os.unlink(self.repo + "/editions/endospore/canary-pass/" + v)
        pg = self.page_of(bn)
        self.assertNotIn("/publish/dry", pg)
        self.assertIn(html_escape(desk.PUB_WORDS["canary"] % v), pg)
        self.assertEqual(self.pub_post(bn, "dry"), (409, {"error": desk.PUB_WORDS["canary"] % v}))
        self.assertEqual(self.pub_calls(), [])
        # the file on origin/main alone opens the step
        o = self.fix + "/o2"
        subprocess.run(["git", "clone", "-q", self.fix + "/origin.git", o], check=True, stderr=subprocess.DEVNULL)
        write(o + "/editions/endospore/canary-pass/" + v, "canary\n")
        for a in (["add", "-A"], ["commit", "-q", "-m", "canary"], ["push", "-q", "origin", "HEAD:main"]):
            subprocess.run(["git", "-C", o] + GIT_ID + a, check=True, stderr=subprocess.DEVNULL)
        self.git("fetch", "-q", "origin")
        self.assertIn("/publish/dry", self.page_of(bn))

    def canary_on_origin_only(self, v):
        os.unlink(self.repo + "/editions/endospore/canary-pass/" + v)
        o = self.fix + "/o3"
        subprocess.run(["git", "clone", "-q", self.fix + "/origin.git", o], check=True, stderr=subprocess.DEVNULL)
        write(o + "/editions/endospore/canary-pass/" + v, "canary\n")
        for a in (["add", "-A"], ["commit", "-q", "-m", "canary"], ["push", "-q", "origin", "HEAD:main"]):
            subprocess.run(["git", "-C", o] + GIT_ID + a, check=True, stderr=subprocess.DEVNULL)
        self.git("fetch", "-q", "origin")

    def test_publish_canary_lookup_waits_for_the_lock(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.canary_on_origin_only(v)
        self.pub_outputs(bn, v)
        calls, real = [], desk.git_out

        def spy(*a):
            calls.append((desk.CHILD_LOCK.locked(), a))
            return real(*a)
        desk.git_out = spy
        self.addCleanup(setattr, desk, "git_out", real)
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            pg = self.page_of(bn)
            st, j = self.pub_post(bn, "dry")
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(calls, [], "git started while another child held CHILD_LOCK")
        self.assertNotIn("/publish/dry", pg)
        self.assertIn(html_escape(desk.PUB_WORDS["busy"]), pg)
        self.assertEqual(st, 409, j)
        self.assertEqual(self.pub_calls(), [])
        self.assertIn("/publish/dry", self.page_of(bn))
        self.assertTrue(calls and all(held for held, _ in calls), calls)
        # an earlier lookup's pass is read while the lock is busy; no git starts
        del calls[:]
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            pg = self.page_of(bn)
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(calls, [])
        self.assertIn("/publish/dry", pg)

    def test_publish_manifest_pin_required(self):
        self.pub_fixture()
        bn, v = self.NEW
        rec = desk.load_release(bn)
        man = "%s/releases/%s/release-tokay-%s/tokay-manifest-%s.json" % (self.tree, bn, bn, bn)
        good = read(man)
        for bad in (None, "{not json", json.dumps({"build": bn, "images": []}),
                    json.dumps({"build": bn, "images": [{"sha256": "x" * 64}]})):
            if bad is None:
                os.unlink(man)
            else:
                write(man, bad)
            for revised in (False, True):
                res = desk.parse_images_dry(0, self.img_report(bn, v, revised), rec, v)
                self.assertFalse(res["clean"], (bad, revised))
                self.assertIn("no readable signed manifest for tokay-webfactory-%s.zip" % bn, res["refusal"])
        write(man, good)
        self.assertTrue(desk.parse_images_dry(0, self.img_report(bn, v), rec, v)["clean"])

    def test_publish_source_failure_stops_images(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.pub_outputs(bn, v)
        write(self.fix + "/src.push.rc", "1")
        write(self.fix + "/src.push.out", "[publish] ABORT: the push was refused\n")
        self.assertEqual(self.dry_then_push(bn, v)[0], 202)
        push = self.pub_rec(bn)["push"]
        self.assertEqual(push["result"], "source push failed", push)
        self.assertNotIn(("img", "push"), [(c[0], c[1]) for c in self.pub_calls()])
        self.assert_no_worktree()
        # exit 0 without the "It worked when" line is no success either
        write(self.fix + "/src.push.rc", "0")
        write(self.fix + "/src.push.out", "[publish] PUB_REMOTE: x\n")
        self.pub_post(bn, "push", {"token": self.TOKEN})
        self.assertEqual(self.pub_rec(bn)["push"]["result"], "source push failed")

    def test_publish_older_release(self):
        """0.5.61 then 0.5.62, in version order, from main at 0.5.60: each publishes its source and its images exactly
        as the newest does. After 0.5.62 moves main's head, 0.5.61 still works: its snapshot is found behind the head,
        the source half reads "already published" and runs no source push, its images retry on that snapshot, and
        with its releases dir gone the run is source-only."""
        self.pub_fixture()
        bn, v = self.OLD
        self.history = [("6" * 40, "Publish endospore 0.5.60 (source: nowhere-phone@%s)" % ("6" * 12))]
        self.pub_outputs(bn, v)
        self.assertEqual(self.dry_then_push(bn, v)[0], 202)
        push = self.pub_rec(bn)["push"]
        self.assertEqual(push["result"], "published", push)
        self.assertEqual(push["source"]["line"], "[publish] pushed endospore %s to %s (main)" % (v, desk.PUB_REMOTE))
        self.assertEqual(push["images"]["url"], "https://github.com/nowhere-mobile/endospore/releases/tag/v" + v)
        calls = self.pub_calls()
        self.assertEqual([(c[0], c[1]) for c in calls],
                         [("src", "dry"), ("img", "dry"), ("guard", "dry"), ("src", "push"), ("img", "push")])
        self.assertEqual(calls[0][4], v)
        self.assertEqual(calls[4][6], "endospore %s %s/releases/%s --push" % (v, self.tree, bn))
        self.assertIn(html_escape(desk.PUB_WORDS["order"]), self.page_of(bn))
        self.assertEqual(self.pub_rec(self.NEW[0]), {}, "the newer release was touched")
        self.assert_no_worktree()
        # then the newer release, on top of it
        nbn, nv = self.NEW
        self.assertEqual(self.dry_then_push(nbn, nv)[0], 202)
        self.assertEqual(self.pub_rec(nbn)["push"]["result"], "published", self.pub_rec(nbn))
        self.assertEqual([h[1].split(" (")[0] for h in self.history],
                         ["Publish endospore " + x for x in (nv, v, "0.5.60")])
        old_snap = self.history[1][0]
        # an image retry of the older one now, behind main's head: no source push, the images push runs on its snapshot
        self.pub_outputs(bn, v)
        write(self.fix + "/img.push.out", "[images] already published endospore %s build %s: 7 assets at "
                                          "https://github.com/nowhere-mobile/endospore/releases/tag/v%s\n" % (v, bn, v))
        n = len(self.pub_calls())
        self.assertEqual(self.pub_post(bn, "dry")[0], 202)
        self.assertEqual(self.pub_post(bn, "push", {"token": self.TOKEN})[0], 202)
        rec = self.pub_rec(bn)
        self.assertEqual((rec["dry"]["result"], rec["dry"]["snapshot"]), ("done", old_snap), rec["dry"])
        self.assertEqual(rec["push"]["result"], "published", rec["push"])
        self.assertEqual(rec["push"]["source"]["line"], "source already published")
        self.assertTrue(rec["push"]["images"]["line"].startswith("[images] already published endospore " + v),
                        rec["push"])
        self.assertEqual([(c[0], c[1]) for c in self.pub_calls()[n:]],
                         [("src", "dry"), ("img", "dry"), ("guard", "dry"), ("img", "push")])
        self.assertEqual(self.history[0][1].split(" (")[0], "Publish endospore " + nv, "main's head moved back")
        self.assertIn("source already published", self.page_of(bn))
        self.assert_no_worktree()
        # and source-only, its releases dir gone: no source push, no images child, said on the page
        shutil.rmtree("%s/releases/%s" % (self.tree, bn))
        n = len(self.pub_calls())
        self.assertEqual(self.pub_post(bn, "dry")[0], 202)
        self.assertEqual(self.pub_rec(bn)["dry"]["result"], "done", self.pub_rec(bn))
        self.assertEqual(self.pub_post(bn, "push", {"token": self.TOKEN})[0], 202)
        rec = self.pub_rec(bn)
        self.assertEqual(rec["push"]["result"], "source only", rec["push"])
        self.assertEqual(rec["push"]["source"]["line"], "source already published")
        self.assertEqual([(c[0], c[1]) for c in self.pub_calls()[n:]], [("src", "dry"), ("guard", "dry")])
        self.assertIn(html_escape(desk.PUB_WORDS["source-only"]), self.page_of(bn))
        self.assert_no_worktree()

    def test_publish_older_source_over_newer(self):
        """main at 0.5.62 and no 0.5.61 snapshot: the 0.5.61 dry run and push are refused, and nothing runs."""
        self.pub_fixture()
        nbn, nv = self.NEW
        self.pub_outputs(nbn, nv)
        self.history = [self.snap(nbn, nv)]
        bn, v = self.OLD
        self.srv.private = True
        self.pub_outputs(bn, v)
        self.pub_post(bn, "dry")
        dry = self.pub_rec(bn)["dry"]
        self.assertEqual((dry["result"], dry["refusal"]), ("refused", desk.PUB_WORDS["newer"] % (nv, v)), dry)
        self.assertEqual(self.pub_calls(), [])
        self.assertNotIn("id=gt", self.page_of(bn))
        self.assertEqual(self.pub_post(bn, "push", {"token": self.TOKEN})[0], 409)
        self.assertEqual(self.pub_calls(), [])
        self.assert_no_worktree()

    def test_publish_image_script_history_contract(self):
        """The rule the Desk's snapshot lookup and the images stub mirror, read from ci/publish-images.sh itself: its
        `snapshot` mode takes this version's ONE snapshot anywhere on a page of main's history (an older release
        behind a newer head included), asks for the next page when a full page holds none, and refuses none or two."""
        src = read(os.path.join(REPO_ROOT, "ci", "publish-images.sh"))
        m = re.search(r"^def snapshot\(version\):\n(?:    .*\n|\n)+?(?=\S)", src, re.M)
        self.assertIsNotNone(m, "ci/publish-images.sh has no snapshot(version) helper")
        self.assertTrue('"$API/repos/$REPO/commits?sha=main&per_page=100&page=$page"' in src,
                        "ci/publish-images.sh does not read main's history page by page")

        class Fail(Exception):
            pass

        def fail(msg):
            raise Fail(msg)

        def row(i, v):
            return {"sha": "%040x" % i, "commit": {"message": "Publish endospore %s (source: nowhere-phone@%s)\n" % (
                v, "b" * 12)}}
        # The caller counts the snapshots of every page, and only then refuses none or two (RF-005): a hit on a full
        # page still asks for the next page.
        for line in ('if [ "${#SNAPS[@]}" -ge 2 ]; then\n  refuse "main of the public repo holds ${#SNAPS[@]} $VERSION '
                     'source snapshots; the maintainer picks one"',
                     '[ "${#SNAPS[@]}" -eq 1 ] || refuse "main of the public repo holds no $VERSION source snapshot',
                     '  [ "$last" = more ] || break\n'):
            self.assertIn(line, src, "ci/publish-images.sh does not count the snapshots of every page")
        one = "%040x" % 1
        for rows, got_want in (([row(2, "0.5.62"), row(1, "0.5.61")], one + "\nend"),
                               ([row(1, "0.5.61")], one + "\nend"),
                               ([row(2, "0.5.62"), row(3, "0.5.60")], "end"),
                               ([row(i, "0.5.62") for i in range(100)], "more"),
                               ([row(1, "0.5.61")] + [row(i, "0.5.62") for i in range(2, 101)], one + "\nmore"),
                               ([row(1, "0.5.61"), row(2, "0.5.61")], one + "\n%040x\nend" % 2)):
            ns = {"re": re, "fail": fail, "load": lambda _t, r=rows: r}
            exec(m.group(0), ns)
            with contextlib.redirect_stdout(io.StringIO()) as out:
                try:
                    ns["snapshot"]("0.5.61")
                    got = out.getvalue().strip()
                except Fail as f:
                    got = str(f)
            self.assertEqual(got, got_want, [r["commit"]["message"] for r in rows][:3])

    def test_publish_snapshot_ambiguous(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.history = [self.snap(bn, v), ("2" * 40, self.snap(bn, v)[1])]
        self.pub_outputs(bn, v)
        self.pub_post(bn, "dry")
        dry = self.pub_rec(bn)["dry"]
        self.assertEqual((dry["result"], dry["refusal"]), ("refused", desk.PUB_WORDS["ambiguous"] % 2))
        self.assertEqual(self.pub_calls(), [])

    def test_publish_snapshot_conflict_and_unreadable_history(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.history = [("3" * 40, "Publish endospore %s (source: nowhere-phone@%s)" % (v, "0" * 12))]
        self.pub_outputs(bn, v)
        self.pub_post(bn, "dry")
        self.assertEqual(self.pub_rec(bn)["dry"]["refusal"], desk.PUB_WORDS["conflict"] % v)

        # RF-005: this commit's snapshot on page 2 of main's history and another commit's snapshot of the version on
        # page 1. ci/publish-images.sh refuses two snapshots of the version; the Desk refuses before it, so a skipped
        # source push never leaves the images to target the other commit.
        self.history = ([("f" * 40, "Publish endospore 0.5.99 (source: nowhere-phone@%s)" % ("f" * 12)),
                         ("2" * 40, "Publish endospore %s (source: nowhere-phone@%s)" % (v, "0" * 12))]
                        + [("%040x" % i, "Publish endospore 0.5.%d (source: nowhere-phone@%s)" % (70 + i, "e" * 12))
                           for i in range(1, 99)] + [self.snap(bn, v)])
        self.assertGreater(len(self.history), 100)
        self.pub_post(bn, "dry")
        self.assertEqual(self.pub_rec(bn)["dry"]["refusal"], desk.PUB_WORDS["conflict"] % v,
                         "the Desk accepted a snapshot beside another commit's snapshot of the version")
        self.assertEqual(self.pub_calls(), [])

        def broken():
            raise desk.Refused(desk.PUB_WORDS["history"])
        desk.gh_history = broken
        self.pub_post(bn, "dry")
        self.assertEqual(self.pub_rec(bn)["dry"]["refusal"], desk.PUB_WORDS["history"])
        self.assertEqual(self.pub_calls(), [])

    def test_publish_existing_snapshot_source_failure(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.history = [self.snap(bn, v)]
        self.srv.private = True
        self.pub_outputs(bn, v, src="[publish] ABORT: a doc has no row\n")
        write(self.fix + "/src.dry.rc", "1")
        self.pub_post(bn, "dry")
        self.assertIn("id=gt", self.page_of(bn))
        self.pub_post(bn, "push", {"token": self.TOKEN})
        self.assertEqual(self.pub_rec(bn)["push"]["result"], "published")
        self.assertNotIn(("src", "push"), [(c[0], c[1]) for c in self.pub_calls()])

    def test_publish_source_only_when_images_dir_gone(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.pub_outputs(bn, v)
        self.srv.private = True
        self.pub_post(bn, "dry")
        shutil.rmtree("%s/releases/%s" % (self.tree, bn))
        pg = self.page_of(bn)
        self.assertIn(html_escape(desk.PUB_WORDS["source-only"]), pg)
        self.assertNotIn("id=gt", pg, "a dry run with the images dir present counts after it is gone")
        self.pub_post(bn, "dry")
        dry = self.pub_rec(bn)["dry"]
        self.assertEqual((dry["result"], dry["identity"], dry["images_present"]), ("done", "kept", False), dry)
        self.assertIn("id=gt", self.page_of(bn))
        self.pub_post(bn, "push", {"token": self.TOKEN})
        push = self.pub_rec(bn)["push"]
        self.assertEqual(push["result"], "source only", push)
        self.assertEqual([(c[0], c[1]) for c in self.pub_calls()],
                         [("src", "dry"), ("img", "dry"), ("src", "dry"), ("guard", "dry"), ("src", "push")])
        # no kept reading: refused
        os.unlink(self.state + "/results/%s/identity.json" % bn)
        self.assertEqual(self.pub_post(bn, "dry")[0], 409)

    def test_publish_cleanup_on_failure(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.pub_outputs(bn, v)
        write(self.fix + "/src.dry.rc", "1")
        write(self.fix + "/img.dry.rc", "1")
        self.pub_post(bn, "dry")
        self.assertEqual(self.pub_rec(bn)["dry"]["result"], "done")
        self.assert_no_worktree()

    def test_publish_push_refusals(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.pub_outputs(bn, v)
        self.pub_post(bn, "dry")
        self.assertEqual(self.pub_post(bn, "push", {"token": self.TOKEN})[0], 403, "a TCP Desk took a token")
        self.srv.private = True
        for body in ({"token": ""}, {"token": "a b"}, {"token": self.TOKEN, "x": 1}, {"tok": self.TOKEN}):
            self.assertEqual(self.pub_post(bn, "push", body)[0], 400, body)
        self.assertEqual([c[1] for c in self.pub_calls()], ["dry", "dry"])

    def test_publish_images_report_shapes(self):
        self.pub_fixture()
        bn, v = self.NEW
        rec = desk.load_release(bn)

        def parse(text, rc=0):
            return desk.parse_images_dry(rc, text, rec, v)
        self.assertTrue(parse(self.img_report(bn, v))["clean"], parse(self.img_report(bn, v)))
        routes = {"lynx-factory-%s.zip" % bn: "r2 endospore/lynx/x.zip", "tokay-webfactory-%s.zip" % bn: "r2 k"}
        res = parse(self.img_report(bn, v, revised=True, routes=routes))
        self.assertTrue(res["clean"], res)
        self.assertTrue(res["revised"])
        self.assertEqual(len(res["assets"]), 7)
        # NWP-20261224-61: an OTA zip too large for GitHub is routed to R2 in the dry run. It changes neither the
        # report's verdict nor the objects the "Upload the images to R2" step waits for, which --r2 alone sends.
        big = "lynx-ota_update-%s.zip" % bn
        res = parse(self.img_report(bn, v, revised=True, routes={big: "r2 endospore/lynx/%s/%s" % (v, big)}))
        self.assertTrue(res["clean"], res)
        self.assertNotIn(big, desk.r2_keys(rec, v))
        self.assertFalse(parse(self.img_report(bn, v), rc=1)["clean"])
        self.assertFalse(parse(self.img_report(bn, v, extra="[images] asset other.zip 1 bytes\n"))["clean"])
        self.assertFalse(parse(self.img_report(bn, v, extra=self.img_report(bn, v)))["clean"], "a twice-listed asset")
        for drop in ("route lynx-ota", "sha256 tokay-factory", "manifest lynx-webfactory"):
            self.assertFalse(parse(self.img_report(bn, v, revised=True, drop=(drop,)))["clean"], drop)
        write("%s/releases/%s/release-lynx-%s/lynx-webfactory-%s.zip" % (self.tree, bn, bn, bn), b"changed")
        self.assertFalse(parse(self.img_report(bn, v).replace(self.wf_sha(bn, "lynx"), "a" * 64))["clean"])

    def test_publish_image_blocked(self):
        self.pub_fixture()
        bn, v = self.NEW
        res = desk.parse_images_dry(0, self.img_report(bn, v, revised=True, extra=(
            "[images] readiness r2-bucket blocked: the bucket is not public\n")), desk.load_release(bn), v)
        self.assertFalse(res["clean"])
        self.assertIn("blocked", res["refusal"])

    def test_publish_checksum_asset_required(self):
        self.pub_fixture()
        bn, v = self.NEW
        rec = desk.load_release(bn)
        s = "endospore-%s-%s-SHA256SUMS.txt" % (v, bn)
        for revised in (False, True):
            self.assertFalse(desk.parse_images_dry(0, self.img_report(bn, v, revised, drop=("asset " + s,)), rec, v)
                             ["clean"], revised)

    def test_publish_checksum_route_required(self):
        self.pub_fixture()
        bn, v = self.NEW
        s = "endospore-%s-%s-SHA256SUMS.txt" % (v, bn)
        res = desk.parse_images_dry(0, self.img_report(bn, v, True, drop=("route " + s,)), desk.load_release(bn), v)
        self.assertFalse(res["clean"])
        self.assertIn("no github route for " + s, res["refusal"])

    # ---- the release checkout (§9.3 option (b), §9.4 check 1, §9.5 slice 3, NWP-20261224-14) ----
    GUARD_SCRIPT = os.path.join(REPO_ROOT, "editions/endospore/build/verified-commit-guard.sh")   # run as is

    def co_fixture(self):
        """A bare origin.git with two commits on main, a main clone of it, and a linked worktree of that clone at the
        FIRST commit, which is ENDOSPORE_REPO. Both commits hold the stub scripts setUp wrote and the REAL
        verified-commit-guard.sh. -> (first, second); self.main is the main clone, self.wt the worktree."""
        os.environ.update(GIT_ENV)
        r, g = self.repo, self.repo + "/editions/endospore/build/verified-commit-guard.sh"
        shutil.copyfile(self.GUARD_SCRIPT, g)
        os.chmod(g, 0o755)
        self.assertEqual(read(g, "rb"), read(self.GUARD_SCRIPT, "rb"))
        write(r + "/tracked.txt", "one\n")
        write(r + "/kept.txt", "kept\n")
        self.git("init", "-q", "-b", "main")
        commits = []
        for n in ("one", "two"):
            write(r + "/tracked.txt", n + "\n")
            self.git("add", "-A")
            self.git("commit", "-q", "-m", n)
            commits.append(self.git("rev-parse", "HEAD"))
        subprocess.run(["git", "clone", "-q", "--bare", r, self.fix + "/origin.git"], check=True,
                       stderr=subprocess.DEVNULL)
        self.main, self.wt = self.fix + "/main", self.fix + "/wt"
        subprocess.run(["git", "clone", "-q", self.fix + "/origin.git", self.main], check=True,
                       stderr=subprocess.DEVNULL)
        self.co_git(self.main, "worktree", "add", "-q", "--detach", self.wt, commits[0])
        self.assertEqual(read(self.wt + "/editions/endospore/build/verified-commit-guard.sh", "rb"),
                         read(self.GUARD_SCRIPT, "rb"))
        os.environ["ENDOSPORE_REPO"] = self.wt
        return commits

    @staticmethod
    def co_git(d, *args):
        return subprocess.run(["git", "-C", d] + GIT_ID + list(args), check=True, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL).stdout.decode().strip()

    def co_push(self, guard):
        """A third commit on origin.git's main whose verified-commit-guard.sh is `guard`. -> its commit."""
        o = tempfile.mkdtemp(dir=self.fix)
        subprocess.run(["git", "clone", "-q", self.fix + "/origin.git", o], check=True, stderr=subprocess.DEVNULL)
        write(o + "/editions/endospore/build/verified-commit-guard.sh", guard, 0o755)
        for a in (["add", "-A"], ["commit", "-q", "-m", "guard"], ["push", "-q", "origin", "HEAD:main"]):
            self.co_git(o, *a)
        return self.co_git(o, "rev-parse", "HEAD")

    def co_open(self, commit):
        write(self.state + "/releases/%s.json" % BN2, json.dumps(
            {"bn": BN2, "commit": commit, "devices": [{"device": "lynx"}], "opened_utc": "x", "opened_by": LOGIN}))

    def co_put(self, commit):
        self.co_open(commit)
        st, _, d = self.req("POST", "/api/release/%s/checkout" % BN2)
        self.assertEqual(st, 200, d)
        res = json.loads(d)
        self.assertEqual(sorted(res), ["head", "login", "reason", "result", "utc"])
        self.assertEqual(res["login"], LOGIN)
        self.assertEqual(desk.read_json(self.state + "/results/%s/checkout.json" % BN2), res)
        last = self.log()[-1]
        self.assertEqual((last["action"], last["bn"], last["device"], last["result"]),
                         ("checkout", BN2, "-", res["result"]))
        return res

    def co_refused(self, commit, words, d=None):
        """A put that must be refused with `words` and move nothing: HEAD of d (the worktree) and its tracked files."""
        d = d or self.wt
        head, status = self.co_git(d, "rev-parse", "HEAD"), self.co_git(d, "status", "--porcelain")
        res = self.co_put(commit)
        self.assertEqual((res["result"], res["reason"]), ("refused", words))
        self.assertEqual(self.co_git(d, "rev-parse", "HEAD"), head)
        self.assertEqual(self.co_git(d, "status", "--porcelain"), status)
        return res

    def test_checkout_put_at_the_release_commit(self):
        one, two = self.co_fixture()
        write(self.wt + "/editions/endospore/canary-pass/9.9.9", "canary\n")   # untracked: kept on purpose
        res = self.co_put(two)
        self.assertEqual((res["result"], res["head"]), ("ok", two))
        self.assertEqual(res["reason"], "verified commit %s is HEAD, tree clean" % two)
        self.assertEqual(self.co_git(self.wt, "rev-parse", "HEAD"), two)
        self.assertEqual(read(self.wt + "/tracked.txt"), "two\n")
        self.assertEqual(read(self.wt + "/editions/endospore/canary-pass/9.9.9"), "canary\n")
        self.assertEqual(self.co_git(self.main, "rev-parse", "HEAD"), two)   # the main clone's own HEAD
        self.assertEqual(self.co_git(self.main, "symbolic-ref", "HEAD"), "refs/heads/main")
        self.assertEqual(desk.repo(), self.wt)
        res = self.co_put(one)   # and back: a put is not a one-way move
        self.assertEqual((res["result"], res["head"]), ("ok", one))

    def test_checkout_refuses_the_main_clone(self):
        one, _ = self.co_fixture()
        os.environ["ENDOSPORE_REPO"] = self.main
        self.co_refused(one, desk.CHECKOUT_WORDS["not worktree"], self.main)
        self.assertEqual(self.co_git(self.main, "symbolic-ref", "HEAD"), "refs/heads/main")
        os.environ["ENDOSPORE_REPO"] = self.fix + "/no-such-dir"
        res = self.co_put(one)
        self.assertEqual((res["result"], res["reason"]), ("refused", desk.CHECKOUT_WORDS["not worktree"]))

    def test_checkout_refuses_a_modified_tracked_file(self):
        _, two = self.co_fixture()
        write(self.wt + "/kept.txt", "an edit\n")   # the same in both commits: a checkout would carry it
        calls = []
        old = desk.git_out
        desk.git_out = lambda *a: calls.append(a) or old(*a)
        self.addCleanup(setattr, desk, "git_out", old)
        self.co_refused(two, desk.CHECKOUT_WORDS["modified"])
        self.assertEqual(read(self.wt + "/kept.txt"), "an edit\n")
        self.assertNotIn("fetch", [a[0] for a in calls])

    def test_checkout_refuses_a_commit_origin_lacks(self):
        self.co_fixture()
        self.co_refused("ab" * 20, desk.CHECKOUT_WORDS["checkout"])

    def test_checkout_refuses_a_short_commit_before_any_git(self):
        _, two = self.co_fixture()
        calls = []
        old = desk.git_out
        desk.git_out = lambda *a: calls.append(a) or old(*a)
        self.addCleanup(setattr, desk, "git_out", old)
        res = self.co_refused(two[:12], desk.PUB_WORDS["commit"])
        self.assertEqual((calls, res["head"]), ([], ""))

    def test_checkout_busy_is_409(self):
        one, two = self.co_fixture()
        self.co_open(two)
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            st, _, d = self.req("POST", "/api/release/%s/checkout" % BN2)
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual((st, json.loads(d)), (409, {"error": "busy"}))
        self.assertFalse(os.path.exists(self.state + "/results/%s/checkout.json" % BN2))
        self.assertEqual(self.co_git(self.wt, "rev-parse", "HEAD"), one)
        self.assertEqual(self.log()[-1]["result"], "busy")
        st, _, d = self.req("POST", "/api/release/%s/checkout" % "2026112099")
        self.assertEqual(st, 404)

    def test_checkout_guard_refusal_is_never_ok(self):
        self.co_fixture()
        for rc in (1, 2):
            line = "REFUSING --release: <b>fixture %d</b>" % rc
            c = self.co_push("#!/bin/sh\necho 'verified commit x is HEAD, tree clean'\necho '%s' >&2\n"
                             "echo 'second line' >&2\nexit %d\n" % (line, rc))
            res = self.co_put(c)
            self.assertEqual((res["result"], res["reason"], res["head"]), ("refused", line, c))
            self.assertIn(html_escape("<b>fixture %d</b>" % rc), self.page2())
            self.assertNotIn("<b>fixture", self.page2())
        c = self.co_push("#!/bin/sh\nexit 1\n")   # no words of its own: the Desk's
        res = self.co_put(c)
        self.assertEqual((res["result"], res["reason"]), ("refused", desk.CHECKOUT_WORDS["guard"]))

    def test_checkout_section_on_the_page(self):
        _, two = self.co_fixture()
        self.co_open(two)
        pg = self.page2()
        w = desk.CHECKOUT_WORDS
        self.assertIn("run('/api/release/%s/checkout')" % BN2, pg)
        self.assertIn(html_escape(w["button"]), pg)
        self.assertIn(html_escape(w["never"]), pg)
        self.assertLess(pg.index("<h2>%s</h2>" % html_escape(w["heading"])), pg.index("<h2>Preflight</h2>"))
        res = self.co_put(two)
        pg = self.page2()
        self.assertIn(html_escape(w["ok"] % (two, res["utc"])), pg)
        self.assertIn(html_escape(res["reason"]), pg)
        self.assertNotIn(html_escape(w["never"]), pg)
        write(self.wt + "/kept.txt", "an edit\n")
        res = self.co_put(two)
        self.assertIn(html_escape(w["refused"] % (res["utc"], w["modified"])), self.page2())

    # ---- building the devices (§9.2 step 2, §9.3 "Running a build", §9.5 slice 4, NWP-20261225-21) ----
    # systemd-run and systemctl are stubs first on PATH: no test reaches systemd or runs build-device.sh.
    SDRUN_STUB = r"""
import json, os, subprocess, sys
fix = os.environ["FIX"]
unit = [a for a in sys.argv[1:] if a.startswith("--unit=")][0][len("--unit="):]
head = subprocess.run(["git", "-C", os.environ["ENDOSPORE_REPO"], "rev-parse", "HEAD"], stdout=subprocess.PIPE,
                      stderr=subprocess.DEVNULL).stdout.decode().strip()
with open(fix + "/sdrun.calls", "a") as f:
    f.write(json.dumps({"argv": sys.argv[1:], "env": sorted(os.environ), "head": head}) + "\n")
with open(fix + "/order", "a") as f:
    f.write("systemd-run " + unit + "\n")
rc = int(open(fix + "/sdrun.rc").read()) if os.path.exists(fix + "/sdrun.rc") else 0
if rc == 0:
    open(fix + "/units/" + unit, "w").write("active\n")
sys.exit(rc)
"""
    SYSTEMCTL_STUB = r"""
import os, sys
fix, a = os.environ["FIX"], sys.argv[1:]
if a[:2] == ["--user", "show"] and a[2:5] == ["-p", "ActiveState", "--value"]:
    p = fix + "/units/" + a[5]
    print(open(p).read().strip() if os.path.exists(p) else "inactive")
elif a[:2] == ["--user", "reset-failed"]:
    with open(fix + "/order", "a") as f:
        f.write("reset-failed " + a[2] + "\n")
else:
    sys.exit(2)
"""

    def bd_fixture(self):
        """co_fixture, BN (lynx and tokay:out-x) at the SECOND commit, and the two stubs first on PATH. -> (one, two)."""
        one, two = self.co_fixture()
        rec = desk.load_release(BN)
        rec["commit"] = two
        write(self.state + "/releases/%s.json" % BN, json.dumps(rec))
        b = tempfile.mkdtemp(dir=self.fix)
        for name, body in (("systemd-run", self.SDRUN_STUB), ("systemctl", self.SYSTEMCTL_STUB)):
            write(b + "/" + name, "#!" + sys.executable + "\n" + body, 0o755)
        os.environ["PATH"] = b + os.pathsep + os.environ.get("PATH", "")   # tearDown restores os.environ
        os.makedirs(self.fix + "/units")
        return one, two

    def bd_post(self, dev=None, bn=BN):
        st, _, d = self.req("POST", "/api/release/%s/build%s" % (bn, "/" + dev if dev else ""))
        return st, json.loads(d)

    def bd(self, bn=BN):
        return desk.load_build(bn)

    def bd_calls(self):
        return [json.loads(l) for l in (self.fixfile("sdrun.calls") or "").splitlines()]

    def bd_out(self, dev, bn=BN):
        return self.state + "/results/%s/build-%s.out" % (bn, dev)

    def bd_unit(self, dev, bn=BN):
        return "nowhere-build-%s-%s" % (bn, dev)

    @staticmethod
    def bd_text(dev, bn=BN, osref=None, drop=(), failed=False, done_dev=None):
        """build-device.sh's own lines, as it prints them; osref sets the os-ref AND the printed want."""
        o = osref or "os-" + dev
        lines = [("head", "== [12:00:00] %s BN=%s OUT_DIR=out ring=beta (record) release=0 ==" % (dev, bn)),
                 ("bn", "   built build_number.txt = %s" % bn),
                 ("osref", "   image os-ref           = %s  (want %s)" % (o, o)),
                 ("imgbn", "   image build number     = %s  (want %s)" % (bn, bn))]
        if failed:
            lines.append(("failed", "== [12:00:01] FAILED: a framework patch's artifact literal is missing =="))
        lines.append(("done", "== [12:00:02] %s BUILD DONE (no --release)." % (done_dev or dev)))
        return "".join(t + "\n" for k, t in lines if k not in drop)

    def bd_end(self, dev, text, bn=BN, active=False):
        """The unit's output is text; the unit ends unless active."""
        write(self.bd_out(dev, bn), text)
        if not active:
            os.unlink(self.fix + "/units/" + self.bd_unit(dev, bn))

    def test_build_starts_one_unit_at_the_commit(self):
        one, two = self.bd_fixture()
        os.environ.update({"NOWHERE_RING": "beta-setup", "PUBLISH_TOKEN": "tok-never-passed"})
        self.co_open(two)   # a second release, BN2 (lynx): the queue is one device at a time across the Desk
        self.assertEqual(self.co_git(self.wt, "rev-parse", "HEAD"), one)
        self.assertEqual(self.bd_post(), (202, {"result": "queued", "devices": ["lynx", "tokay"]}))
        self.assertEqual(self.bd_post(bn=BN2), (202, {"result": "queued", "devices": ["lynx"]}))
        self.assertEqual({d: e["state"] for d, e in self.bd().items()}, {"lynx": "queued", "tokay": "queued"})
        self.assertEqual(self.bd_calls(), [])   # a POST only queues
        self.page()   # a page GET ticks
        calls = self.bd_calls()
        self.assertEqual(len(calls), 1)
        unit = self.bd_unit("lynx")
        self.assertEqual(calls[0]["argv"], [
            "--user", "--unit=" + unit, "--collect", "-p", "StandardOutput=truncate:" + self.bd_out("lynx"),
            "--working-directory=" + self.wt, "--setenv=VARIANT=user", "--setenv=OUT_DIR=out-lynx",
            "--setenv=ENDOSPORE_REPO=" + self.wt, "--setenv=ENDOSPORE_TREE=" + self.tree,
            "bash", self.wt + "/editions/endospore/build/build-device.sh", "lynx", BN])
        self.assertEqual(calls[0]["head"], two)   # the checkout was put at the commit before the call
        self.assertFalse([a for a in calls[0]["argv"] if "--release" in a or "NOWHERE_RING" in a or "tok-" in a])
        self.assertNotIn("PUBLISH_TOKEN", calls[0]["env"])
        self.assertEqual(self.fixfile("order").splitlines(), ["reset-failed " + unit, "systemd-run " + unit])
        e = self.bd()["lynx"]
        self.assertEqual((e["state"], e["unit"], e["login"]), ("building", unit, LOGIN))
        self.assertTrue(e["started_utc"])
        for _ in range(3):   # lynx's unit is active: nothing else starts, in this release or another
            desk.build_tick()
            self.page2()
        self.assertEqual(len(self.bd_calls()), 1)
        self.assertEqual((self.bd()["tokay"]["state"], self.bd(BN2)["lynx"]["state"]), ("queued", "queued"))
        for state in ("activating", "deactivating", "reloading"):
            write(self.fix + "/units/" + unit, state + "\n")
            write(self.bd_out("lynx"), self.bd_text("lynx"))
            desk.build_tick()
            self.assertEqual((self.bd()["lynx"]["state"], len(self.bd_calls())), ("building", 1), state)

    def test_build_reads_built_from_the_three_lines(self):
        _, two = self.bd_fixture()
        self.bd_post()
        desk.build_tick()
        self.bd_end("lynx", self.bd_text("lynx"))
        desk.build_tick()
        e = self.bd()["lynx"]
        self.assertEqual((e["state"], e["checks"], e["reason"]), ("built", {"bn": True, "osref": True, "imgbn": True},
                                                                  ""))
        self.assertTrue(e["ended_utc"])
        pg = self.page()   # this GET's tick starts tokay
        for k, v in (("bn", BN), ("osref", "os-lynx"), ("imgbn", BN)):
            self.assertIn("<div class=ok>&#10003; %s</div>" % html_escape(desk.BUILD_WORDS[k] % v), pg)
        calls = self.bd_calls()
        self.assertEqual(len(calls), 2)
        self.assertIn("--setenv=OUT_DIR=out-x", calls[1]["argv"])
        self.assertEqual(calls[1]["argv"][-2:], ["tokay", BN])
        os.environ.pop("ENDOSPORE_TREE")   # set only when the Desk's env sets it
        self.bd_end("tokay", self.bd_text("tokay", failed=True))
        desk.build_tick()
        self.assertEqual(self.bd_post("tokay"), (202, {"result": "queued", "devices": ["tokay"]}))
        desk.build_tick()
        self.assertFalse([a for a in self.bd_calls()[2]["argv"] if a.startswith("--setenv=ENDOSPORE_TREE")])
        self.assertEqual(self.bd()["lynx"]["state"], "built")
        self.assertEqual(self.log()[-1]["action"], "build")

    def test_build_bad_output_is_never_built(self):
        _, two = self.bd_fixture()
        self.co_open(two)   # BN2: lynx alone
        cases = [("os-ref of another device", self.bd_text("lynx", BN2, osref="os-tokay"), {"osref": False}),
                 ("no image build number line", self.bd_text("lynx", BN2, drop=("imgbn",)), {"imgbn": None}),
                 ("a FAILED line", self.bd_text("lynx", BN2, failed=True), {}),
                 ("another device's BUILD DONE", self.bd_text("lynx", BN2, done_dev="tokay"), {}),
                 ("no BUILD DONE", self.bd_text("lynx", BN2, drop=("done",)), {}),
                 ("two build_number.txt lines", self.bd_text("lynx", BN2) + "   built build_number.txt = 1\n",
                  {"bn": False})]
        self.assertEqual(self.bd_post(bn=BN2)[0], 202)
        for why, text, checks in cases:
            desk.build_tick()
            self.assertEqual(self.bd(BN2)["lynx"]["state"], "building", why)
            self.bd_end("lynx", text, BN2)
            desk.build_tick()
            e = self.bd(BN2)["lynx"]
            self.assertEqual(e["state"], "failed", why)
            self.assertTrue(e["reason"], why)
            for k, v in checks.items():
                self.assertEqual(e["checks"].get(k), v, why)
            pg = self.page2()
            if "osref" in checks:
                self.assertIn("<div class=fail>&#10007; %s</div>" % html_escape(desk.BUILD_WORDS["osref"] % "os-lynx"),
                              pg)
            if "imgbn" in checks:
                self.assertIn("<div class=fail>&#10007; %s %s</div>" % (
                    html_escape(desk.BUILD_WORDS["imgbn"] % BN2), html_escape(desk.BUILD_WORDS["missing"])), pg)
            self.assertEqual(self.bd_post("lynx", BN2)[0], 202)
        desk.build_tick()
        self.bd_end("lynx", self.bd_text("lynx", BN2), BN2, active=True)   # a good output, its unit still active
        for _ in range(3):
            desk.build_tick()
        self.assertEqual(self.bd(BN2)["lynx"]["state"], "building")
        os.unlink(self.fix + "/units/" + self.bd_unit("lynx", BN2))
        desk.build_tick()
        self.assertEqual(self.bd(BN2)["lynx"]["state"], "built")

    def test_build_checkout_refused_fails_the_device(self):
        one, _ = self.bd_fixture()
        write(self.wt + "/kept.txt", "an edit\n")
        self.bd_post()
        desk.build_tick()
        e = self.bd()["lynx"]
        self.assertEqual((e["state"], e["reason"]), ("failed", desk.CHECKOUT_WORDS["modified"]))
        self.assertEqual(self.bd()["tokay"]["state"], "queued")
        self.assertEqual((self.bd_calls(), self.fixfile("order")), ([], None))
        self.assertEqual(self.co_git(self.wt, "rev-parse", "HEAD"), one)
        self.assertIn(html_escape(desk.CHECKOUT_WORDS["modified"]), self.page())

    def test_build_systemd_run_failure_fails_the_device(self):
        self.bd_fixture()
        write(self.fix + "/sdrun.rc", "1")
        self.bd_post()
        desk.build_tick()
        e = self.bd()["lynx"]
        self.assertEqual((e["state"], e["reason"]), ("failed", desk.BUILD_WORDS["not started"]))
        self.assertEqual(len(self.bd_calls()), 1)
        self.assertEqual(self.log()[-1]["result"], "failed: " + desk.BUILD_WORDS["not started"])

    def test_build_rebuild_only_a_failed_device(self):
        self.bd_fixture()
        write(self.fix + "/sdrun.rc", "1")
        self.bd_post()
        desk.build_tick()
        desk.build_tick()
        self.assertEqual({d: e["state"] for d, e in self.bd().items()}, {"lynx": "failed", "tokay": "failed"})
        os.unlink(self.fix + "/sdrun.rc")
        write(self.bd_out("lynx"), self.bd_text("lynx"))   # an earlier run's output never reads as the new run's
        self.assertEqual(self.bd_post("lynx"), (202, {"result": "queued", "devices": ["lynx"]}))
        self.assertEqual(self.bd_post("tokay"), (409, {"error": desk.BUILD_WORDS["pending"]}))
        self.assertEqual(self.bd_post(), (409, {"error": desk.BUILD_WORDS["pending"]}))
        write(self.fix + "/order", "")
        desk.build_tick()
        unit = self.bd_unit("lynx")
        self.assertEqual(self.fixfile("order").splitlines(), ["reset-failed " + unit, "systemd-run " + unit])
        self.assertFalse(os.path.exists(self.bd_out("lynx")))
        os.unlink(self.fix + "/units/" + unit)   # the unit ends with no output
        desk.build_tick()
        self.assertEqual(self.bd()["lynx"]["state"], "failed")
        self.assertEqual(self.bd_post("lynx")[0], 202)
        desk.build_tick()
        self.bd_end("lynx", self.bd_text("lynx"))
        desk.build_tick()
        self.assertEqual(self.bd()["lynx"]["state"], "built")
        self.assertEqual(self.bd_post("lynx"), (409, {"error": desk.BUILD_WORDS["not failed"]}))
        self.assertEqual(self.bd_post("zz9")[0], 404)
        self.assertEqual(self.bd_post("tokay"), (202, {"result": "queued", "devices": ["tokay"]}))
        self.assertEqual(self.bd()["lynx"]["state"], "built")

    def test_build_pending_refuses_the_other_acts(self):
        _, two = self.bd_fixture()
        self.co_open(two)
        self.pf(self.ALL_OK + "PREFLIGHT\tPASS\n")
        os.unlink(self.fix + "/sign.argv")
        self.assertEqual(self.bd_post(bn=BN2)[0], 202)   # pending in ANOTHER release

        class HeldLock:
            """CHILD_LOCK for this test: while `holding`, a release on any thread but the test's waits for `gate`
            (wait_lock_free opens it). So a refusing handler keeps the lock after its 409 until the test says so:
            the worst ordering of a loaded box, every run. Holding stays on only across requests refused with the
            pending word: a handler that releases BEFORE it replies would hold its reply past req's socket timeout."""

            def __init__(self, real):
                self.real, self.owner = real, threading.get_ident()
                self.holding, self.gate = True, threading.Event()

            def acquire(self, blocking=True, timeout=-1):
                return self.real.acquire(blocking, timeout)

            def locked(self):
                return self.real.locked()

            def release(self):
                if self.holding and threading.get_ident() != self.owner:
                    self.gate.wait(START_WAIT)
                self.real.release()

            def __enter__(self):
                return self.real.__enter__()

            def __exit__(self, *exc):
                self.release()

        real = desk.CHILD_LOCK
        held = desk.CHILD_LOCK = HeldLock(real)

        def unhold():   # idempotent: never strands a handler held at its release (the gate stays open)
            held.holding = False
            held.gate.set()
            desk.CHILD_LOCK = real   # the same lock a handler still holding it releases through `held`

        self.addCleanup(unhold)
        try:
            word = {"error": desk.BUILD_WORDS["pending"]}
            for act in ("preflight", "verify", "checkout"):
                st, _, d = self.req("POST", "/api/release/%s/%s" % (BN, act))
                self.assertEqual((st, json.loads(d)), (409, word), act)
                self.wait_lock_free(act)
            self.assertFalse(os.path.exists(self.fix + "/sign.argv"))
            self.assertFalse(os.path.exists(self.fix + "/verify.argv"))
            self.assertFalse(os.path.exists(self.state + "/results/%s/checkout.json" % BN))
            self.wait_lock_free("before begin_sign")
            self.assertEqual(desk.begin_sign(LOGIN, desk.load_release(BN), PASS, None), (409, word))
            self.wait_lock_free("before CHILD_LOCK.locked")
            self.assertFalse(desk.CHILD_LOCK.locked())
            self.assertIsNone(self.fixfile("sign.got"))
            self.assertIsNone(desk.load_sign(BN))
            self.wait_lock_free("before the first build_tick")
            desk.build_tick()   # building is pending too
            self.assertEqual(self.bd(BN2)["lynx"]["state"], "building")
            st, _, d = self.req("POST", "/api/release/%s/checkout" % BN)
            self.assertEqual((st, json.loads(d)), (409, word))
            self.wait_lock_free("checkout while building")
            self.bd_end("lynx", "", BN2)
            self.wait_lock_free("before the second build_tick")
            desk.build_tick()
            held.holding = False   # this checkout answers 200: its handler releases before it replies
            st, _, d = self.req("POST", "/api/release/%s/checkout" % BN)
            self.assertEqual((st, json.loads(d)["result"]), (200, "ok"))
        finally:
            unhold()   # before tearDown's wait_session, which a held handler would stall for START_WAIT

    def test_build_keeps_the_desk_up(self):
        self.bd_fixture()
        later = time.monotonic() + 10 ** 6
        self.assertTrue(desk.idle_expired(self.srv, later))
        self.assertEqual(desk.queue_build(LOGIN, desk.load_release(BN), None)[0], 202)
        self.assertFalse(desk.idle_expired(self.srv, later))
        desk.build_tick()
        self.assertFalse(desk.idle_expired(self.srv, later))
        self.bd_end("lynx", self.bd_text("lynx"))
        desk.build_tick()
        desk.build_tick()
        self.assertFalse(desk.idle_expired(self.srv, later))   # tokay builds
        self.bd_end("tokay", self.bd_text("tokay"))
        desk.build_tick()
        self.assertEqual({d: e["state"] for d, e in self.bd().items()}, {"lynx": "built", "tokay": "built"})
        self.assertTrue(desk.idle_expired(self.srv, later))

    def test_build_refused_after_signing(self):
        self.bd_fixture()
        write(self.state + "/results/%s/sign.json" % BN, json.dumps(
            {"result": "some failed", "devices": {"lynx": "failed", "tokay": "signed"}}))
        word = {"error": desk.BUILD_WORDS["signed"]}
        self.assertEqual(self.bd_post(), (409, word))
        self.assertFalse(os.path.exists(self.state + "/results/%s/build.json" % BN))
        os.unlink(self.state + "/results/%s/sign.json" % BN)
        desk.ACTIVE_BN = BN2   # a signing session runs, for any release
        try:
            self.assertEqual(self.bd_post(), (409, word))
        finally:
            desk.ACTIVE_BN = None
        self.assertEqual(self.bd(), {})
        self.assertEqual(self.bd_post()[0], 202)
        self.assertEqual(self.bd_post(), (409, {"error": desk.BUILD_WORDS["pending"]}))

    def test_build_section_on_the_page(self):
        self.bd_fixture()
        w = desk.BUILD_WORDS
        pg = self.page()
        self.assertIn("run('/api/release/%s/build')" % BN, pg)
        self.assertIn(html_escape(w["button"]), pg)
        self.assertIn(html_escape(w["never"]), pg)
        self.assertNotIn("http-equiv=refresh", pg)
        h = pg.index("<h2>%s</h2>" % html_escape(w["heading"]))
        self.assertLess(pg.index("<h2>%s</h2>" % html_escape(desk.CHECKOUT_WORDS["heading"])), h)
        self.assertLess(h, pg.index("<h2>Preflight</h2>"))
        self.bd_post()
        pg = self.page()   # ticks: lynx building
        self.assertIn("http-equiv=refresh", pg)
        self.assertIn(html_escape(self.bd_unit("lynx")), pg)
        self.assertIn(html_escape(w["running"]), pg)
        self.bd_end("lynx", self.bd_text("lynx", osref="os-tokay") + "<b>raw</b>\n")
        desk.build_tick()
        write(self.fix + "/sdrun.rc", "1")
        pg = self.page()   # tokay does not start: failed
        self.assertNotIn("http-equiv=refresh", pg)
        self.assertIn("run('/api/release/%s/build/lynx')" % BN, pg)
        self.assertIn(html_escape(w["rebuild"]), pg)
        self.assertIn("<a href=\"/release/%s/details/build-lynx\">Details</a>" % BN, pg)
        self.assertIn(self.bd()["lynx"]["started_utc"], pg)
        st, h, d = self.req("GET", "/release/%s/details/build-lynx" % BN)
        self.assertEqual((st, h["content-type"]), (200, "text/plain; charset=utf-8"))
        self.assertIn(b"image os-ref           = os-tokay", d)
        self.assertNotIn("<b>raw</b>", pg)
        self.assertEqual(self.req("GET", "/release/%s/details/build-zz9" % BN)[0], 404)

    # ---- the canary's OTA (§9.2 step 5, §9.5 slice 7, NWP-20261224-15) ----
    def ota_fixture(self, mode="happy", marker=OTA_VERSION):
        """lynx is the canary (canary-guard.sh read as text), verify passed, lynx's .sig placed, its OTA zip and a
        signed target_files.zip of OTA_VERSION beside it, a store conf whose secret is OTA_SECRET, a fresh agent."""
        b = self.repo + "/editions/endospore/build"
        write(b + "/canary-guard.sh", '#!/bin/sh\n# the fixture guard\nCANARY_DEVICES="lynx"\nexit 9\n', 0o755)
        write(b + "/e4-ota-publish.sh", OTA_STUB, 0o755)
        self.conf = self.fix + "/store.conf"
        write(self.conf, "S3_ENDPOINT=https://store.invalid\nS3_REGION=auto\nS3_BUCKET=b\nS3_ACCESS_KEY=a\n"
                         "S3_SECRET_KEY=%s\n" % OTA_SECRET, 0o600)
        os.environ["NOWHERE_OTA_STORE_CONF"] = self.conf
        self.verify_all_pass()
        write(self.sig("lynx"), GOOD_SIG)
        self.otazip = "%s/lynx-ota_update-%s.zip" % (self.rel("lynx"), BN)
        write(self.otazip, b"PK-ota")
        with zipfile.ZipFile("%s/lynx-target_files.zip" % self.rel("lynx"), "w") as z:
            z.writestr("SYSTEM/etc/nowhere-ota-version", OTA_VERSION + "\n")
            z.writestr("SYSTEM/etc/nowhere/source-commit", COMMIT + "\n")
        write(self.fix + "/ota.mode", mode)
        write(self.fix + "/marker", marker)

    def ota_post(self, kind="publish", dev="lynx"):
        st, _, d = self.req("POST", "/api/release/%s/ota/%s/%s" % (BN, dev, kind))
        self.replies.append(d)
        return st, json.loads(d)

    def ota_rec(self):
        return desk.read_json(self.state + "/results/%s/ota-lynx.json" % BN)

    def ota_calls(self):
        return len(self.fixfile("ota.calls") or "")

    def ota_published(self):
        st, j = self.ota_post()
        self.assertEqual((st, j), (202, {"result": "started"}))
        self.wait_session()
        return self.ota_rec()

    def assert_ota_refused(self, words, page=True):
        st, j = self.ota_post()
        self.assertEqual((st, j), (409, {"error": words}))
        self.assertEqual(self.ota_calls(), 0)
        self.assertIsNone(self.ota_rec())
        if page:   # a stale agent is found only under the lock: the page offers Publish before freshness is known
            self.assertNotIn("Publish the canary", self.page())

    def test_ota_happy(self):
        self.ota_fixture()
        page = self.page()
        self.assertIn(desk.OTA_WORDS["canary"] % "lynx", page)
        self.assertIn("/api/release/%s/ota/lynx/publish" % BN, page)
        rec = self.ota_published()
        self.assertEqual(self.fixfile("ota.argv").rstrip("\n").split("\x1f"), [
            "--device", "lynx", self.otazip, OTA_VERSION, self.conf, self.agent])
        for flag in ("--force", "--ring", "--beta", "--without-canary", "--first-notes", "--stable-current"):
            self.assertNotIn(flag, self.fixfile("ota.argv"))
        self.assertEqual(self.ota_calls(), 2)   # one call: "x\n"
        self.assertEqual(rec["result"], "published")
        self.assertEqual(rec["version"], OTA_VERSION)
        self.assertEqual(rec["marker"]["result"], "version")
        self.assertEqual(rec["marker"]["version"], OTA_VERSION)
        self.assertEqual(self.fixfile("mark.calls"), "ota/lynx/version secret-exported\n")
        page = self.page()
        for line in ("ota-notes-put: ota/notes/lynx/%s = 0123456789ab (3 point(s))" % OTA_VERSION,
                     "ota-release-put: ota/release/lynx/%s = abcdef012345" % OTA_VERSION,
                     "ota-mark: ota/lynx/version = %s" % OTA_VERSION,
                     "[e4-ota-publish] published lynx-ota_update-%s.zip as os-lynx, version %s on the 'stable' ring "
                     "(ref ota/lynx/version, was 0.5.59)" % (BN, OTA_VERSION)):
            self.assertIn(html_escape(line), page)
        self.assertIn(html_escape(desk.OTA_WORDS["marker reads"] % (OTA_VERSION, rec["marker"]["utc"])), page)
        self.assertIn(html_escape(desk.OTA_WORDS["marker equal"]), page)
        self.assertNotIn(html_escape(desk.OTA_WORDS["marker not yet"]), page)
        self.assertIn(html_escape(desk.OTA_WORDS["phones"] % rec["published_utc"]), page)
        self.assertIn("/release/%s/details/ota-lynx" % BN, page)
        st, _, d = self.req("GET", "/release/%s/details/ota-lynx" % BN)
        self.assertEqual(st, 200)
        self.assertIn("ota-mark: ota/lynx/version", d.decode())
        self.assertIn("published", [l["result"] for l in self.log() if l["action"] == "ota-publish"])
        # an ordinary release: no .sig line from the script, its words instead
        os.remove(self.state + "/results/%s/ota-lynx.json" % BN)
        write(self.fix + "/ota.mode", "nosig")
        self.ota_published()
        self.assertIn(html_escape(desk.OTA_WORDS["no sig line"]), self.page())

    def test_ota_secret_boundary(self):
        self.fleet_fixture()
        real = desk.subprocess.Popen
        seen, argvs = {}, []

        def spy(argv, *a, **k):
            argvs.append(list(argv))
            kind = None
            if len(argv) > 1 and argv[1].endswith("/e4-ota-publish.sh"):
                kind = "e4"
            elif argv[:3] == ["bash", "-c", desk.OTA_READ_SH]:
                kind = "marker"
            if kind:
                env = k.get("env") or {}
                seen[kind] = seen.get(kind, 0) + sum(OTA_SECRET in str(v) for v in env.values())
            return real(argv, *a, **k)
        desk.subprocess.Popen = spy
        argv_files = []
        try:
            self.ota_published()
            argv_files.append(self.fixfile("ota.argv"))
            self.assertEqual(self.ota_post("readback")[0], 200)
            self.assertEqual(self.fleet_published()["result"], "published")   # the fleet's publish, NWP-20261225-23
            argv_files.append(self.fixfile("ota.argv"))
            self.assertEqual(self.ota_post("readback", dev="tokay")[0], 200)
        finally:
            desk.subprocess.Popen = real
        self.assertEqual(seen, {"e4": 0, "marker": 0})
        self.assertIn("NOWHERE_OTA_STORE_CONF", self.fixfile("ota.env"))
        self.assertEqual([a.split("\x1f")[1] for a in argv_files], ["lynx", "tokay"])
        for a in argv_files + [" ".join(v) for v in argvs]:
            self.assertNotIn(OTA_SECRET, a)
        texts = [self.page(), read(self.state + "/log.jsonl")] + [r.decode() for r in self.replies]
        for top, _, files in os.walk(self.state):
            texts += [read(os.path.join(top, n), "rb").decode("utf-8", "replace") for n in files]
        for t in texts:
            self.assertNotIn(OTA_SECRET, t)

    def test_ota_signature_required(self):
        self.ota_fixture()
        os.remove(self.sig("lynx"))
        self.assert_ota_refused(desk.OTA_WORDS["sig"])
        self.assertIn(html_escape(desk.OTA_WORDS["sig"]), self.page())

    def test_ota_canary_only(self):
        self.ota_fixture()
        write(self.sig("tokay"), GOOD_SIG)
        # a fleet device is refused for want of the canary's pass (step 7), never taken as the canary
        st, j = self.ota_post(dev="tokay")
        self.assertEqual((st, j), (409, {"error": self.fleet_waiting()}))
        self.assertEqual(self.ota_calls(), 0)
        self.assertEqual(self.ota_post(dev="husky"), (404, {"error": "unknown device"}))
        g = self.repo + "/editions/endospore/build/canary-guard.sh"
        for line, words in (('CANARY_DEVICES="frankel"', desk.OTA_WORDS["no canary"] % "frankel"),
                            ('CANARY_DEVICES="tokay lynx"', desk.OTA_WORDS["two canaries"] % "lynx, tokay"),
                            ("CANARY_DEVICES=lynx", desk.OTA_WORDS["guard"])):
            write(g, "#!/bin/sh\n%s\n" % line)
            self.assertEqual(desk.canary_devices(), line.split('"')[1].split() if '"' in line else [])
            self.assert_ota_refused(words)
            self.assertIn(html_escape(words), self.page())
        os.remove(g)
        self.assertEqual(desk.canary_devices(), [])
        self.assert_ota_refused(desk.OTA_WORDS["guard"])

    def test_ota_prerequisites(self):
        self.ota_fixture()
        real = desk.agent_fresh
        calls = []

        def fresh():
            calls.append(desk.CHILD_LOCK.locked())
            return real()
        desk.agent_fresh = fresh
        self.addCleanup(setattr, desk, "agent_fresh", real)
        self.page()
        self.page()
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertIn("/api/release/%s/ota/lynx/publish" % BN, self.page())
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(calls, [])   # no page starts the freshness child
        self.age("core/agent/go.sum", 60)
        self.assert_ota_refused(desk.OTA_WORDS["stale"], page=False)
        self.assertEqual(calls, [True])
        self.age("core/agent/go.sum", -60)
        os.environ.pop("NOWHERE_OTA_STORE_CONF")
        self.assert_ota_refused(desk.OTA_WORDS["conf"])
        os.environ["NOWHERE_OTA_STORE_CONF"] = self.fix + "/no-such.conf"
        self.assert_ota_refused(desk.OTA_WORDS["conf"])
        os.environ["NOWHERE_OTA_STORE_CONF"] = self.conf
        os.rename(self.otazip, self.otazip + ".x")
        self.assert_ota_refused(desk.OTA_WORDS["zip"] % os.path.basename(self.otazip))
        os.rename(self.otazip + ".x", self.otazip)
        write(self.fix + "/vf.stdout", "== lynx ==\n    FAIL  a\n== tokay ==\n    ok    b\n")
        self.req("POST", "/api/release/%s/verify" % BN)
        self.assert_ota_refused(desk.OTA_WORDS["verify"])
        self.verify_all_pass()
        self.assertEqual(calls, [True])
        self.assertEqual(self.ota_published()["result"], "published")
        self.assertEqual(calls, [True, True])

    def test_ota_refusal_words(self):
        self.ota_fixture("refuse-chain")
        rec = self.ota_published()
        self.assertEqual(rec["result"], "refused")
        self.assertEqual(rec["refusal"], desk.OTA_WORDS["refuse notes chain"])
        page = self.page()
        self.assertIn(html_escape(desk.OTA_WORDS["refuse notes chain"]), page)
        self.assertIn(html_escape(desk.OTA_WORDS["retry"]), page)
        _, _, d = self.req("GET", "/release/%s/details/ota-lynx" % BN)
        self.assertIn("refusing: 0.5.60 (this release's previous) has no published notes for lynx", d.decode())
        self.assertIsNone(self.fixfile("mark.calls"))
        write(self.fix + "/ota.mode", "refuse-notes")
        self.assertEqual(self.ota_published()["refusal"], desk.OTA_WORDS["refuse notes missing"])
        self.assertEqual(self.ota_calls(), 4)   # Retry reran the same command
        for line, key in (("REFUSING: /tmp/agent_host is STALE. Rebuild it, then re-run:", "refuse agent"),
                          ("refusing: 'stable' already offers 0.5.62; publishing 0.5.61 would move it back.",
                           "refuse later"),
                          ("refusing: could not read the 'stable' ring (ota/lynx/version, agent exit 2) -- retry",
                           "refuse ring"),
                          ("refusing: publishing '0.5.61' but this image bakes '0.5.60' (from x).", "refuse image")):
            self.assertEqual(desk.parse_ota(2, "a\n" + line + "\nb\n", "lynx", OTA_VERSION, self.otazip)["refusal"],
                             desk.OTA_WORDS[key], line)
        r = desk.parse_ota(2, "          but there is no signed manifest at x.sig. Copy\nrefusing: x\n", "lynx",
                           OTA_VERSION, self.otazip)
        self.assertEqual(r["raw"], "refusing: x")
        # e4-ota-publish.sh's mandatory refusal: the missing .sig is named on its SECOND line.
        write(self.fix + "/ota.mode", "refuse-mandatory")
        rec = self.ota_published()
        self.assertEqual(rec["refusal"], desk.OTA_WORDS["refuse mandatory"])
        self.assertEqual(rec["raw"], "refusing: %s is flagged required (editions/endospore/ota-mandatory/%s),"
                         % (OTA_VERSION, OTA_VERSION))
        self.assertIn(html_escape(desk.OTA_WORDS["refuse mandatory"]), self.page())
        # A following line that is not indented is not part of the refusal.
        r = desk.parse_ota(2, "refusing: x\nbut there is no signed manifest at y\n", "lynx", OTA_VERSION, self.otazip)
        self.assertEqual(r["refusal"], desk.OTA_WORDS["refuse other"])

    def test_ota_failed_and_timeout(self):
        self.ota_fixture("fail")
        rec = self.ota_published()
        self.assertEqual(rec["result"], "failed")
        self.assertIn(html_escape(desk.OTA_WORDS["retry"]), self.page())
        old = desk.OTA_TIMEOUT
        desk.OTA_TIMEOUT = 0.5
        self.addCleanup(setattr, desk, "OTA_TIMEOUT", old)
        os.mkfifo(self.fix + "/ota.fifo")
        fd = os.open(self.fix + "/ota.fifo", os.O_RDONLY | os.O_NONBLOCK)
        self.addCleanup(os.close, fd)
        write(self.fix + "/ota.mode", "hang")
        rec = self.ota_published()
        self.assertEqual((rec["result"], rec["rc"], rec["refusal"]), ("failed", -9, desk.OTA_WORDS["timeout"]))
        with self.assertRaises(ProcessLookupError):
            os.kill(int(self.fixfile("ota.pid")), 0)

    def test_ota_success_line_required(self):
        self.ota_fixture("noline")
        rec = self.ota_published()
        self.assertEqual(rec["result"], "failed")
        self.assertNotIn("marker", rec)
        self.assertIsNone(self.fixfile("mark.calls"))
        self.assertEqual(desk.parse_ota(1, read(self.fix + "/ota.argv"), "lynx", OTA_VERSION, self.otazip)["result"],
                         "failed")
        other = ("[e4-ota-publish] published lynx-ota_update-%s.zip as os-lynx, version 0.5.62 on the 'stable' ring "
                 "(ref ota/lynx/version, was 0.5.59)" % BN)
        self.assertEqual(desk.parse_ota(0, other, "lynx", OTA_VERSION, self.otazip)["result"], "failed")
        self.assertEqual(desk.parse_ota(0, other.replace("'stable'", "'beta'"), "lynx", "0.5.62", self.otazip)
                         ["result"], "failed")

    def test_ota_never_republish(self):
        self.ota_fixture()
        self.ota_published()
        self.assertEqual(self.ota_post(), (409, {"error": desk.OTA_WORDS["published"]}))
        self.assertEqual(self.ota_calls(), 2)
        self.assertNotIn("/api/release/%s/ota/lynx/publish" % BN, self.page())
        write(self.fix + "/marker", "absent")
        self.assertEqual(self.ota_post("readback"), (200, {"result": "absent", "version": None}))
        self.assertEqual(self.ota_post(), (409, {"error": desk.OTA_WORDS["published"]}))
        self.assertEqual(self.ota_calls(), 2)

    def test_ota_marker_pending(self):
        self.ota_fixture(marker="0.5.60")
        rec = self.ota_published()
        self.assertEqual(rec["marker"]["version"], "0.5.60")
        page = self.page()
        self.assertIn(html_escape(desk.OTA_WORDS["marker reads"] % ("0.5.60", rec["marker"]["utc"])), page)
        self.assertIn(html_escape(desk.OTA_WORDS["marker not yet"]), page)
        self.assertNotIn(html_escape(desk.OTA_WORDS["marker equal"]), page)
        self.assertIn("/api/release/%s/ota/lynx/readback" % BN, page)
        self.assertIn(html_escape(desk.OTA_WORDS["read again"]), page)
        write(self.fix + "/marker", OTA_VERSION)
        self.assertEqual(self.ota_post("readback"), (200, {"result": "version", "version": OTA_VERSION}))
        page = self.page()
        self.assertIn(html_escape(desk.OTA_WORDS["marker equal"]), page)
        self.assertNotIn(html_escape(desk.OTA_WORDS["marker not yet"]), page)
        self.assertEqual(self.ota_calls(), 2)
        write(self.fix + "/marker", "unreadable")
        self.assertEqual(self.ota_post("readback"), (200, {"result": "unreadable", "version": None}))
        page = self.page()
        self.assertIn(html_escape(desk.OTA_WORDS["marker unreadable"] % self.ota_rec()["marker"]["utc"]), page)
        self.assertIn(html_escape(desk.OTA_WORDS["marker not yet"]), page)
        self.assertEqual(self.ota_rec()["result"], "published")

    def test_ota_marker_grammar(self):
        p = desk.parse_marker
        self.assertEqual(p(0, "x\nota-check: UPDATE -> 0.5.61\n"), ("version", "0.5.61"))
        self.assertEqual(p(1, "ota-check: UPTODATE (latest 0.5.61)\n"), ("version", "0.5.61"))
        self.assertEqual(p(3, "ota-check: no published OS version\n"), ("absent", None))
        for rc, text in ((1, "ota-check: UPDATE -> 0.5.61\n"), (0, "ota-check: UPTODATE (latest 0.5.61)\n"),
                         (0, "ota-check: no published OS version\n"), (3, "ota-check: UPDATE -> 0.5.61\n"),
                         (2, "ota-check: UPDATE -> 0.5.61\n"), (0, "ota-check: UPDATE -> 0.5.61 x\n"), (0, "")):
            self.assertEqual(p(rc, text), ("unreadable", None), (rc, text))
        self.ota_fixture()
        st, j = self.ota_post("readback")
        self.assertEqual((st, j), (409, {"error": desk.OTA_WORDS["not published"] % "lynx"}))
        self.assertIsNone(self.fixfile("mark.calls"))

    def test_ota_busy(self):
        self.ota_fixture()
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertEqual(self.ota_post(), (409, {"error": "busy"}))
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(self.ota_calls(), 0)
        os.mkfifo(self.fix + "/ota.fifo")
        fd = os.open(self.fix + "/ota.fifo", os.O_RDONLY | os.O_NONBLOCK)
        write(self.fix + "/ota.mode", "block")
        try:
            self.assertEqual(self.ota_post(), (202, {"result": "started"}))
            r, _, _ = select.select([fd], [], [], 10)
            if not r:
                self.fail("the publish child did not start within 10 s")
            page = self.page()
            self.assertIn(html_escape(desk.OTA_WORDS["running"]), page)
            self.assertIn("http-equiv=refresh", page)
            self.assertEqual(self.ota_rec()["result"], "running")
            self.assertEqual(self.ota_post(), (409, {"error": "busy"}))
            self.assertEqual(self.req("POST", "/api/release/%s/verify" % BN)[0], 409)
        finally:
            write(self.fix + "/release", "")
            os.close(fd)
        self.wait_session()
        self.assertEqual(self.ota_rec()["result"], "published")
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertEqual(self.ota_post("readback"), (409, {"error": "busy"}))
        finally:
            desk.CHILD_LOCK.release()

    def test_ota_abandoned_running(self):
        self.ota_fixture()
        write(self.state + "/results/%s/ota-lynx.json" % BN, json.dumps(
            {"result": "running", "device": "lynx", "version": OTA_VERSION, "started_utc": "x"}))
        self.assertEqual(desk.load_ota(BN, "lynx")["result"], "error")
        page = self.page()
        self.assertIn(html_escape(desk.OTA_WORDS["result error"]), page)
        self.assertIn(html_escape(desk.OTA_WORDS["retry"]), page)
        self.assertEqual(self.ota_published()["result"], "published")

    def test_ota_restart_during_readback(self):
        """A Desk restart while the marker is read: the record on disk already says published, so no publish again."""
        self.ota_fixture()
        real, seen = desk.read_marker, {}

        def snap(dev):
            with open(self.state + "/results/%s/ota-lynx.json" % BN, encoding="utf-8") as f:
                seen["rec"] = f.read()
            return real(dev)
        desk.read_marker = snap
        try:
            self.ota_published()
        finally:
            desk.read_marker = real
        self.assertEqual(json.loads(seen["rec"])["result"], "published")
        write(self.state + "/results/%s/ota-lynx.json" % BN, seen["rec"])   # the record a restart finds
        self.assertEqual(desk.load_ota(BN, "lynx")["result"], "published")
        self.assertEqual(self.ota_post(), (409, {"error": desk.OTA_WORDS["published"]}))
        self.assertEqual(self.ota_calls(), 2)
        self.assertNotIn("/api/release/%s/ota/lynx/publish" % BN, self.page())

    def test_ota_readback_exception_keeps_published(self):
        self.ota_fixture()
        real = desk.read_marker

        def boom(dev):
            raise RuntimeError("read-back failed")
        desk.read_marker = boom
        try:
            rec = self.ota_published()
        finally:
            desk.read_marker = real
        self.assertEqual(rec["result"], "published")
        self.assertEqual(rec["marker"]["result"], "unreadable")
        self.assertEqual(self.ota_post(), (409, {"error": desk.OTA_WORDS["published"]}))
        self.assertEqual(self.ota_calls(), 2)
        self.assertIn("/api/release/%s/ota/lynx/readback" % BN, self.page())

    # ---- the canary passed (§9.2 step 6, §9.5 slice 8 part 1, NWP-20261225-22) ----
    CANARY_GUARD_SCRIPT = os.path.join(REPO_ROOT, "editions/endospore/build/canary-guard.sh")   # copied, two lines set

    @staticmethod
    def utc_day(delta=0):
        return (datetime.datetime.now(datetime.timezone.utc).date() + datetime.timedelta(days=delta)).isoformat()

    def cp_fixture(self):
        """ota_fixture (lynx the canary, its signed build OTA_VERSION) committed by co_fixture with a canary-pass
        directory; the worktree and the release BN both at the SECOND commit; lynx's OTA record "published"
        yesterday (UTC); the maintainer named. -> (first, second)."""
        self.ota_fixture()
        write(self.repo + "/editions/endospore/canary-pass/README", "the format\n")
        one, two = self.co_fixture()
        self.co_git(self.wt, "checkout", "-q", "--detach", two)
        p = self.state + "/releases/%s.json" % BN
        rec = json.loads(read(p))
        rec["commit"] = two
        write(p, json.dumps(rec))
        self.cp_dir = self.wt + "/editions/endospore/canary-pass"
        self.cp_file = self.cp_dir + "/" + OTA_VERSION
        self.cp_published()
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        return one, two

    def cp_published(self, result="published", day=-1):
        write(self.state + "/results/%s/ota-lynx.json" % BN, json.dumps(
            {"result": result, "device": "lynx", "version": OTA_VERSION,
             "published_utc": self.utc_day(day) + "T23:59:59Z", "started_utc": "x", "ended_utc": "x"}))

    def cp_post(self, body, login=LOGIN):
        st, _, d = self.req("POST", self.CANARY, self.as_login(login), body)
        return st, json.loads(d)

    def cp_rec(self):
        return desk.read_json(self.state + "/results/%s/canary-pass.json" % BN)

    def cp_page(self, login=LOGIN):
        st, _, d = self.req("GET", "/release/" + BN, self.as_login(login))
        self.assertEqual(st, 200)
        return d.decode()

    def cp_lines(self, date):
        return ("canary lynx\nbuild %s\nsmoke pass %s\n" % (BN, date)).encode()

    def assert_cp_refused(self, body, words):
        rec = self.cp_rec()
        self.assertEqual(self.cp_post(body), (409, {"result": "refused", "reason": words}))
        self.assertFalse(os.path.lexists(self.cp_file))
        self.assertEqual(self.cp_rec(), rec)
        self.assertEqual(self.log()[-1]["result"], "refused")

    def test_pass_writes_guard_file(self):
        self.cp_fixture()
        day = self.utc_day(-1)   # the publish day itself
        self.assertEqual(self.cp_post({"build": BN, "date": day}), (200, {"result": "recorded", "version": OTA_VERSION}))
        self.assertEqual(read(self.cp_file, "rb"), self.cp_lines(day))
        self.assertEqual(stat.S_IMODE(os.lstat(self.cp_file).st_mode), 0o644)
        rec = self.cp_rec()
        self.assertEqual(sorted(rec), ["build", "canary", "date", "login", "result", "utc", "version"])
        self.assertEqual((rec["result"], rec["version"], rec["canary"], rec["build"], rec["date"], rec["login"]),
                         ("recorded", OTA_VERSION, "lynx", BN, day, LOGIN))
        last = self.log()[-1]
        self.assertEqual((last["login"], last["action"], last["bn"], last["device"], last["result"]),
                         (LOGIN, "canary-pass", BN, "lynx", "recorded"))
        self.assertEqual(self.co_git(self.wt, "status", "--porcelain"), "?? editions/endospore/canary-pass/" + OTA_VERSION)
        # The REAL canary-guard.sh reads the file: only its two device lists are set to the fixture's canary.
        src = read(self.CANARY_GUARD_SCRIPT)
        cp = re.sub(r'(?m)^CANARY_DEVICES="[^"\n]*"$', 'CANARY_DEVICES="lynx"', src)
        cp = re.sub(r'(?m)^PASS_CANARIES="[^"\n]*"$', 'PASS_CANARIES="lynx"', cp)
        a, b = src.splitlines(), cp.splitlines()
        self.assertEqual(len(a), len(b))
        self.assertEqual(sum(1 for x, y in zip(a, b) if x != y), 2)
        guard = os.path.join(tempfile.mkdtemp(dir=self.fix), "canary-guard.sh")
        write(guard, cp)
        p = subprocess.run(["sh", guard, "tokay", OTA_VERSION], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           env=dict(os.environ, NOWHERE_CANARY_PASS_DIR=self.cp_dir), timeout=30)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("tokay %s follows canary lynx build %s, smoke passed %s" % (OTA_VERSION, BN, day),
                      p.stdout.decode())

    def test_pass_existing_file(self):
        self.cp_fixture()
        day = self.utc_day()
        self.assertEqual(self.cp_post({"build": BN, "date": day})[0], 200)
        before = os.lstat(self.cp_file)
        self.assertEqual(self.cp_post({"build": BN, "date": day}),
                         (200, {"result": "already recorded", "version": OTA_VERSION}))
        after = os.lstat(self.cp_file)
        self.assertEqual((after.st_ino, after.st_mtime_ns, after.st_mode), (before.st_ino, before.st_mtime_ns,
                                                                           before.st_mode))
        self.assertEqual(read(self.cp_file, "rb"), self.cp_lines(day))
        self.assertEqual(self.cp_rec()["result"], "already recorded")
        self.assertEqual(self.log()[-1]["result"], "already recorded")

    def test_pass_different_file(self):
        self.cp_fixture()
        first, other = self.utc_day(-1), self.utc_day()
        self.assertEqual(self.cp_post({"build": BN, "date": first})[0], 200)
        rec = self.cp_rec()
        words = desk.PASS_FORM_WORDS["different"] % OTA_VERSION
        self.assertEqual(words, "a different pass is already recorded for " + OTA_VERSION)
        self.assertEqual(self.cp_post({"build": BN, "date": other}), (409, {"result": "refused", "reason": words}))
        self.assertEqual(read(self.cp_file, "rb"), self.cp_lines(first))
        self.assertEqual(self.cp_rec(), rec)
        # A pass the operator wrote by hand, and a symlink to the very same bytes: neither is replaced.
        hand = b"canary frankel\nbuild 2026112502\nsmoke pass 2026-11-26\n"
        write(self.cp_file, hand)
        self.assertEqual(self.cp_post({"build": BN, "date": first}), (409, {"result": "refused", "reason": words}))
        self.assertEqual(read(self.cp_file, "rb"), hand)
        os.unlink(self.cp_file)
        target = os.path.join(self.fix, "elsewhere")
        write(target, self.cp_lines(first))
        os.symlink(target, self.cp_file)
        self.assertEqual(self.cp_post({"build": BN, "date": first}), (409, {"result": "refused", "reason": words}))
        self.assertTrue(os.path.islink(self.cp_file))
        self.assertEqual(read(target, "rb"), self.cp_lines(first))

    def test_pass_requires_published(self):
        self.cp_fixture()
        body = {"build": BN, "date": self.utc_day()}
        for result in ("refused", "failed", "running"):
            self.cp_published(result)
            self.assert_cp_refused(body, desk.PASS_FORM_WORDS["not published"])
        os.unlink(self.state + "/results/%s/ota-lynx.json" % BN)
        self.assert_cp_refused(body, desk.PASS_FORM_WORDS["not published"])
        self.assertIsNone(self.cp_rec())
        write(self.state + "/results/%s/ota-lynx.json" % BN, json.dumps({"result": "published"}))
        self.assert_cp_refused(body, desk.PASS_FORM_WORDS["published utc"])

    def test_pass_dates(self):
        self.cp_fixture()
        self.assert_cp_refused({"build": BN, "date": self.utc_day(1)}, desk.PASS_FORM_WORDS["future"])
        self.assert_cp_refused({"build": BN, "date": self.utc_day(-2)}, desk.PASS_FORM_WORDS["before publish"])
        for bad in ("2026-02-30", "2026-1-05", "20260105", "2026-01-05 ", "2026-W01-1", "2026-01-05T00:00"):
            self.assertEqual(self.cp_post({"build": BN, "date": bad})[0], 400, bad)
        self.assertFalse(os.path.lexists(self.cp_file))
        self.assertIsNone(self.cp_rec())

    def test_pass_bad_request(self):
        self.cp_fixture()
        day = self.utc_day()
        for body in ({"build": BN}, {"date": day}, {"build": BN, "date": day, "version": OTA_VERSION},
                     {"build": int(BN), "date": day}, {"build": BN[:-1], "date": day}, {"build": BN, "date": None},
                     [BN, day], b"{not json", b"\xff\xfe", b""):
            before = len(self.log())
            st, j = self.cp_post(body)
            self.assertEqual((st, j), (400, {"error": "bad request", "reason": desk.PASS_FORM_WORDS["bad request"]}),
                             body)
            self.assertEqual([l["result"] for l in self.log()[before:]], ["refused: bad request"])
        self.assertNotIn(OTA_VERSION, read(self.state + "/log.jsonl"))
        self.assertFalse(os.path.lexists(self.cp_file))
        self.assertIsNone(self.cp_rec())
        st, _, d = self.req("POST", "/api/release/2026112099/canary-pass", self.as_login(LOGIN),
                            {"build": BN, "date": day})
        self.assertEqual(st, 404, d)

    def test_pass_build_must_be_this_release(self):
        self.cp_fixture()
        self.assert_cp_refused({"build": BN2, "date": self.utc_day()}, desk.PASS_FORM_WORDS["build"])

    def test_pass_requires_release_head(self):
        one, _ = self.cp_fixture()
        self.co_git(self.wt, "checkout", "-q", "--detach", one)
        self.assert_cp_refused({"build": BN, "date": self.utc_day()}, desk.PASS_FORM_WORDS["head"])

    def test_pass_missing_directory(self):
        self.cp_fixture()
        shutil.rmtree(self.cp_dir)
        self.assert_cp_refused({"build": BN, "date": self.utc_day()}, desk.PASS_FORM_WORDS["no dir"])
        self.assertFalse(os.path.lexists(self.cp_dir))

    def test_pass_other_login_refused_before_the_body(self):
        self.cp_fixture()
        st, j = self.cp_post({"build": BN, "date": self.utc_day()}, OTHER)
        self.assertEqual((st, j), (403, {"error": "maintainer only"}))
        self.assertFalse(os.path.lexists(self.cp_file))

    def test_pass_page(self):
        self.cp_fixture()
        w, e = desk.PASS_FORM_WORDS, html_escape
        form = "onclick=\"cpass()\""
        os.unlink(self.state + "/results/%s/ota-lynx.json" % BN)
        pg = self.cp_page()
        self.assertIn("<h2>%s</h2>" % e(w["heading"]), pg)
        self.assertIn(e(w["waiting"]), pg)
        self.assertIn(e(w["after publish"]), pg)
        self.assertNotIn(form, pg)
        self.cp_published()
        pg = self.cp_page()
        self.assertIn(form, pg)
        self.assertIn("id=cp-build inputmode=numeric maxlength=10 size=12 autocomplete=off value=\"%s\"" % BN, pg)
        self.assertIn("id=cp-date type=date autocomplete=off value=\"\"", pg)
        self.assertLess(pg.index("<h2>%s</h2>" % e(desk.OTA_WORDS["heading"])), pg.index("<h2>%s</h2>" % e(w["heading"])))
        self.assertLess(pg.index("<h2>%s</h2>" % e(w["heading"])), pg.index("<h2>%s</h2>" % e(desk.DESK_WORDS["public heading"])))
        other = self.cp_page(OTHER)
        self.assertIn(e(w["waiting"]), other)
        self.assertNotIn(form, other)
        self.assertNotIn("id=cp-build", other)
        day = self.utc_day()
        self.assertEqual(self.cp_post({"build": BN, "date": day})[0], 200)
        for login in (LOGIN, OTHER):
            pg = self.cp_page(login)
            self.assertIn(e(w["recorded"] % OTA_VERSION), pg)
            self.assertIn("<pre id=cp-lines>%s</pre>" % e(self.cp_lines(day).decode()), pg)
            self.assertNotIn(e(w["waiting"]), pg)
            self.assertNotIn(form, pg)

    def test_pass_busy(self):
        self.cp_fixture()
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            st, j = self.cp_post({"build": BN, "date": self.utc_day()})
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual((st, j["error"]), (409, "busy"))
        self.assertFalse(os.path.lexists(self.cp_file))
        self.assertIsNone(self.cp_rec())
        self.assertEqual(self.log()[-1]["result"], "busy")

    # ---- the fleet's OTA (§9.2 step 7, §9.5 slice 8 part 2, NWP-20261225-23) ----
    def fleet_fixture(self, mode="happy", passed=True, version=OTA_VERSION):
        """ota_fixture (lynx the canary, both devices passed Verify) and tokay beside it: its .sig, its OTA zip and a
        signed target_files.zip of `version`. `passed`: the canary-pass file of OTA_VERSION in the Desk's checkout."""
        self.ota_fixture(mode)
        write(self.sig("tokay"), GOOD_SIG)
        self.tokayzip = "%s/tokay-ota_update-%s.zip" % (self.rel("tokay"), BN)
        write(self.tokayzip, b"PK-ota-tokay")
        self.signed_target("tokay", version)
        if passed:
            write(self.pass_file(), "lynx %s smoke pass\n" % OTA_VERSION)

    def signed_target(self, dev, version):
        with zipfile.ZipFile("%s/%s-target_files.zip" % (self.rel(dev), dev), "w") as z:
            z.writestr("SYSTEM/etc/nowhere-ota-version", version + "\n")
            z.writestr("SYSTEM/etc/nowhere/source-commit", COMMIT + "\n")

    def pass_file(self):
        return self.repo + "/editions/endospore/canary-pass/" + OTA_VERSION

    @staticmethod
    def fleet_waiting():
        return desk.OTA_WORDS["fleet waiting"] % ("editions/endospore/canary-pass/" + OTA_VERSION)

    def fleet_rec(self, dev="tokay"):
        return desk.read_json(self.state + "/results/%s/ota-%s.json" % (BN, dev))

    def fleet_published(self, dev="tokay"):
        st, j = self.ota_post(dev=dev)
        self.assertEqual((st, j), (202, {"result": "started"}))
        self.wait_session()
        return self.fleet_rec(dev)

    def assert_fleet_refused(self, words, calls=0, page=True):
        """tokay's publish refused with `words` before any child; its record unwritten; no tokay button."""
        st, j = self.ota_post(dev="tokay")
        self.assertEqual((st, j), (409, {"error": words}))
        self.assertEqual(self.ota_calls(), calls)
        self.assertIsNone(self.fleet_rec())
        if page:
            pg = self.page()
            self.assertNotIn("/api/release/%s/ota/tokay/publish" % BN, pg)
            self.assertIn(html_escape(words), pg)

    def test_ota_fleet_waits_for_the_pass(self):
        self.fleet_fixture(passed=False)
        self.assert_fleet_refused(self.fleet_waiting())
        pg = self.page()
        self.assertIn("<h2>%s</h2>" % html_escape(desk.OTA_WORDS["fleet heading"]), pg)
        self.assertLess(pg.index("<h2>%s</h2>" % html_escape(desk.OTA_WORDS["heading"])),
                        pg.index("<h2>%s</h2>" % html_escape(desk.OTA_WORDS["fleet heading"])))
        self.assertIn("/api/release/%s/ota/lynx/publish" % BN, pg)   # the canary's step is not gated on its pass
        self.assertIsNone(self.fixfile("mark.calls"))

    def test_ota_fleet_happy(self):
        self.fleet_fixture()
        pg = self.page()
        self.assertIn("/api/release/%s/ota/tokay/publish" % BN, pg)
        self.assertIn(html_escape(desk.OTA_WORDS["fleet button"] % "tokay"), pg)
        self.assertIn(html_escape(desk.OTA_WORDS["fleet ready"] % "tokay"), pg)
        self.assertNotIn(html_escape(desk.OTA_WORDS["dev phone"]), pg)   # lynx is the canary here, not the fleet
        real, argvs = desk.subprocess.Popen, []

        def spy(argv, *a, **k):
            argvs.append(list(argv))
            return real(argv, *a, **k)
        desk.subprocess.Popen = spy
        try:
            rec = self.fleet_published()
        finally:
            desk.subprocess.Popen = real
        e4 = [a for a in argvs if len(a) > 1 and a[1].endswith("/e4-ota-publish.sh")]
        self.assertEqual(e4, [["bash", self.repo + "/editions/endospore/build/e4-ota-publish.sh", "--device", "tokay",
                               self.tokayzip, OTA_VERSION, self.conf, self.agent]])
        self.assertEqual(self.fixfile("ota.argv").rstrip("\n").split("\x1f"), [
            "--device", "tokay", self.tokayzip, OTA_VERSION, self.conf, self.agent])
        self.assertEqual(self.ota_calls(), 2)
        self.assertEqual((rec["result"], rec["device"], rec["version"]), ("published", "tokay", OTA_VERSION))
        self.assertEqual(rec["marker"]["result"], "version")
        self.assertEqual(rec["marker"]["version"], OTA_VERSION)
        self.assertEqual(self.fixfile("mark.calls"), "ota/tokay/version secret-exported\n")
        self.assertIsNone(self.fleet_rec("lynx"))   # its own record; the canary's is untouched
        pg = self.page()
        for line in ("ota-notes-put: ota/notes/tokay/%s = 0123456789ab (3 point(s))" % OTA_VERSION,
                     "ota-mark: ota/tokay/version = %s" % OTA_VERSION,
                     "[e4-ota-publish] published tokay-ota_update-%s.zip as os-tokay, version %s on the 'stable' "
                     "ring (ref ota/tokay/version, was 0.5.59)" % (BN, OTA_VERSION)):
            self.assertIn(html_escape(line), pg)
        self.assertIn(html_escape(desk.OTA_WORDS["marker reads"] % (OTA_VERSION, rec["marker"]["utc"])), pg)
        self.assertIn(html_escape(desk.OTA_WORDS["phones"] % rec["published_utc"]), pg)
        self.assertIn("/api/release/%s/ota/tokay/readback" % BN, pg)
        self.assertNotIn("/api/release/%s/ota/tokay/publish" % BN, pg)
        self.assertIn("/api/release/%s/ota/lynx/publish" % BN, pg)
        st, _, d = self.req("GET", "/release/%s/details/ota-tokay" % BN)
        self.assertEqual(st, 200)
        self.assertIn("ota-mark: ota/tokay/version", d.decode())
        self.assertIn(("ota-publish", "tokay", "published"),
                      [(l["action"], l["device"], l["result"]) for l in self.log()])

    def test_ota_fleet_pass_on_origin_only(self):
        """The pass file committed on origin/main but absent from the checkout: canary-guard.sh, run from the checkout,
        would refuse, so the Desk does not open the publish."""
        self.fleet_fixture()
        os.environ.update(GIT_ENV)
        desk.CANARY_SEEN.clear()
        self.addCleanup(desk.CANARY_SEEN.clear)
        self.git("init", "-q")
        self.git("add", "-A")
        self.git("commit", "-q", "-m", "fixture")
        subprocess.run(["git", "clone", "-q", "--bare", self.repo, self.fix + "/origin.git"], check=True,
                       stderr=subprocess.DEVNULL)
        self.git("remote", "add", "origin", self.fix + "/origin.git")
        self.canary_on_origin_only(OTA_VERSION)
        self.assertFalse(os.path.exists(self.pass_file()))
        self.assertTrue(desk.canary_pass(OTA_VERSION))   # the fixture's origin/main does hold it
        desk.CANARY_SEEN.clear()
        self.assert_fleet_refused(self.fleet_waiting())

    def test_ota_fleet_never_republish(self):
        self.fleet_fixture()
        self.assertEqual(self.ota_post("readback", dev="tokay"),
                         (409, {"error": desk.OTA_WORDS["not published"] % "tokay"}))
        self.fleet_published()
        self.assertEqual(self.ota_post(dev="tokay"), (409, {"error": desk.OTA_WORDS["fleet published"] % "tokay"}))
        self.assertEqual(self.ota_calls(), 2)
        self.assertNotIn("/api/release/%s/ota/tokay/publish" % BN, self.page())
        write(self.fix + "/marker", "absent")
        self.assertEqual(self.ota_post("readback", dev="tokay"), (200, {"result": "absent", "version": None}))
        self.assertEqual(self.fixfile("mark.calls"), "ota/tokay/version secret-exported\n" * 2)
        self.assertEqual(self.ota_post(dev="tokay"), (409, {"error": desk.OTA_WORDS["fleet published"] % "tokay"}))
        self.assertEqual(self.ota_calls(), 2)
        self.assertIsNone(self.fleet_rec("lynx"))

    def test_ota_fleet_prerequisites(self):
        self.fleet_fixture(version="0.5.60")
        self.assert_fleet_refused(desk.OTA_WORDS["fleet version"] % ("tokay", OTA_VERSION))
        os.remove("%s/tokay-target_files.zip" % self.rel("tokay"))
        self.assert_fleet_refused(desk.OTA_WORDS["fleet version"] % ("tokay", OTA_VERSION))
        self.signed_target("tokay", OTA_VERSION)
        os.remove(self.sig("tokay"))
        self.assert_fleet_refused(desk.OTA_WORDS["fleet sig"] % "tokay")
        write(self.sig("tokay"), GOOD_SIG)
        write(self.fix + "/vf.stdout", "== lynx ==\n    ok    a\n== tokay ==\n    FAIL  b\n")
        self.req("POST", "/api/release/%s/verify" % BN)
        self.assert_fleet_refused(desk.OTA_WORDS["fleet verify"] % "tokay")
        self.verify_all_pass()
        os.rename(self.tokayzip, self.tokayzip + ".x")
        self.assert_fleet_refused(desk.OTA_WORDS["fleet zip"] % ("tokay", os.path.basename(self.tokayzip)))
        os.rename(self.tokayzip + ".x", self.tokayzip)
        os.environ.pop("NOWHERE_OTA_STORE_CONF")
        self.assert_fleet_refused(desk.OTA_WORDS["conf"])
        os.environ["NOWHERE_OTA_STORE_CONF"] = self.conf
        self.signed_target("lynx", "0.5")   # the canary's version cannot be read: no pass file can be named
        self.assert_fleet_refused(desk.OTA_WORDS["version"])
        self.signed_target("lynx", OTA_VERSION)
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assert_fleet_refused("busy", page=False)
        finally:
            desk.CHILD_LOCK.release()
        real = desk.agent_fresh
        calls = []

        def fresh():
            calls.append(desk.CHILD_LOCK.locked())
            return real()
        desk.agent_fresh = fresh
        self.addCleanup(setattr, desk, "agent_fresh", real)
        self.assertIn("/api/release/%s/ota/tokay/publish" % BN, self.page())
        self.assertEqual(calls, [])   # no page starts the freshness child
        self.age("core/agent/go.sum", 60)
        self.assert_fleet_refused(desk.OTA_WORDS["stale"], page=False)
        self.assertEqual(calls, [True])
        self.age("core/agent/go.sum", -60)
        self.assertEqual(self.fleet_published()["result"], "published")
        self.assertEqual(calls, [True, True])

    def test_ota_fleet_retry_and_running(self):
        self.fleet_fixture("refuse-notes")
        rec = self.fleet_published()
        self.assertEqual((rec["result"], rec["refusal"]), ("refused", desk.OTA_WORDS["refuse notes missing"]))
        pg = self.page()
        self.assertIn(html_escape(desk.OTA_WORDS["refuse notes missing"]), pg)
        self.assertIn("<button onclick=\"run('/api/release/%s/ota/tokay/publish')\">%s</button>"
                      % (BN, html_escape(desk.OTA_WORDS["retry"])), pg)
        self.assertIn("/release/%s/details/ota-tokay" % BN, pg)
        self.assertIsNone(self.fixfile("mark.calls"))
        os.mkfifo(self.fix + "/ota.fifo")
        fd = os.open(self.fix + "/ota.fifo", os.O_RDONLY | os.O_NONBLOCK)
        write(self.fix + "/ota.mode", "block")
        try:
            self.assertEqual(self.ota_post(dev="tokay"), (202, {"result": "started"}))
            r, _, _ = select.select([fd], [], [], 10)
            if not r:
                self.fail("the publish child did not start within 10 s")
            pg = self.page()
            self.assertIn(html_escape(desk.OTA_WORDS["fleet running"] % "tokay"), pg)
            self.assertNotIn(html_escape(desk.OTA_WORDS["running"]), pg)
            self.assertEqual(self.fleet_rec()["result"], "running")
            self.assertEqual(self.ota_post(dev="lynx"), (409, {"error": "busy"}))
        finally:
            write(self.fix + "/release", "")
            os.close(fd)
        self.wait_session()
        self.assertEqual(self.fleet_rec()["result"], "published")
        self.assertEqual(self.ota_calls(), 4)   # Retry reran the same command
        self.assertIsNone(self.fleet_rec("lynx"))

    def test_ota_fleet_dev_phone_reminder(self):
        self.fleet_fixture()
        words = html_escape(desk.OTA_WORDS["dev phone"])
        self.assertNotIn(words, self.page())   # lynx is the canary: its step 5 button carries no reminder
        # tokay the canary, lynx a fleet device; both ready
        write(self.repo + "/editions/endospore/build/canary-guard.sh", '#!/bin/sh\nCANARY_DEVICES="tokay"\nexit 9\n')
        pg = self.page()
        self.assertIn(html_escape(desk.OTA_WORDS["canary"] % "tokay"), pg)
        self.assertIn("<button onclick=\"run('/api/release/%s/ota/tokay/publish')\">%s</button></p>"
                      % (BN, html_escape(desk.OTA_WORDS["button"])), pg)
        self.assertIn("<button onclick=\"run('/api/release/%s/ota/lynx/publish')\">%s</button> <span class=warn>%s"
                      "</span></p>" % (BN, html_escape(desk.OTA_WORDS["fleet button"] % "lynx"), words), pg)
        self.assertEqual(pg.count(words), 1)

    # ---- one press publishes the fleet (§9.2 step 7, NWP-20270107-17) ----
    RUN = ["tokay", "frankel", "blazer"]   # the fleet in the release's order, which is not the alphabet's

    def run_fixture(self, passed=True):
        """lynx the canary, second in a release of four; the fleet is RUN. Every device has its .sig, its OTA zip and a
        signed target_files.zip of OTA_VERSION, and passed Verify."""
        self.fleet_fixture(passed=passed)
        for d in ("frankel", "blazer"):
            zip_bytes = os.urandom(64)
            write(self.webfactory(d), zip_bytes)
            write(self.manifest(d), self.manifest_bytes(zip_bytes, dev=d))
            write(self.sig(d), GOOD_SIG)
            write("%s/%s-ota_update-%s.zip" % (self.rel(d), d, BN), b"PK-ota-" + d.encode())
            self.signed_target(d, OTA_VERSION)
        order = ["tokay", "lynx", "frankel", "blazer"]
        p = self.state + "/releases/%s.json" % BN
        write(p, json.dumps(dict(json.loads(read(p)), devices=[{"device": d} for d in order])))
        p = self.state + "/results/%s/verify.json" % BN
        write(p, json.dumps(dict(json.loads(read(p)), devices={d: "pass" for d in order})))

    def run_post(self, bn=BN, body=None):
        st, _, d = self.req("POST", "/api/release/%s/fleet/publish" % bn, body=body)
        self.replies.append(d)
        return st, json.loads(d)

    def run_order(self):
        return (self.fixfile("ota.order") or "").split()

    def run_log(self):
        return [(l["device"], l["result"]) for l in self.log() if l["action"] == "fleet-publish"]

    def run_button(self, devs):
        return "<button onclick=\"run('/api/release/%s/fleet/publish')\">%s</button> %s" % (
            BN, html_escape(desk.OTA_WORDS["fleet all"] % ", ".join(devs)),
            html_escape(desk.OTA_WORDS["fleet one press"]))

    @staticmethod
    def publish_buttons(pg):
        """The OTA publish buttons on the page: each device's own, and "fleet" for the one press."""
        return [a or b for a, b in re.findall(r"run\('/api/release/[0-9]+/(?:ota/([a-z0-9]+)|(fleet))/publish'\)", pg)]

    def test_fleet_run_publishes_in_order(self):
        self.run_fixture()
        real, checks = desk.agent_fresh, []

        def fresh():
            checks.append((desk.CHILD_LOCK.locked(), desk.ACTIVE_OTA))
            return real()
        desk.agent_fresh = fresh
        self.addCleanup(setattr, desk, "agent_fresh", real)
        pg = self.page()
        self.assertEqual(self.publish_buttons(pg), ["lynx", "fleet"] + self.RUN)
        self.assertIn(self.run_button(self.RUN) + "</p>", pg)   # lynx is not among them: no dev-phone reminder
        self.assertLess(pg.index("<h2>%s</h2>" % html_escape(desk.OTA_WORDS["fleet heading"])),
                        pg.index(self.run_button(self.RUN)))
        self.assertLess(pg.index(self.run_button(self.RUN)), pg.index("<h3>tokay</h3>"))
        self.assertEqual(self.run_post(body=b"--force"), (202, {"result": "started"}))   # the body is never read
        self.wait_session()
        self.assertEqual(self.run_order(), self.RUN)
        # The first check is begin_fleet's, before the session is active; from then on it always names the device.
        self.assertEqual(checks, [(True, None), (True, (BN, "frankel")), (True, (BN, "blazer"))])
        self.assertIsNone(desk.ACTIVE_OTA)
        for d in self.RUN:
            rec = self.fleet_rec(d)
            self.assertEqual((rec["result"], rec["device"], rec["version"]), ("published", d, OTA_VERSION))
            self.assertEqual((rec["marker"]["result"], rec["marker"]["version"]), ("version", OTA_VERSION))
        self.assertEqual(self.fixfile("mark.calls"),
                         "".join("ota/%s/version secret-exported\n" % d for d in self.RUN))
        self.assertEqual(self.fixfile("ota.argv").rstrip("\n").split("\x1f"), [
            "--device", "blazer", "%s/blazer-ota_update-%s.zip" % (self.rel("blazer"), BN), OTA_VERSION, self.conf,
            self.agent])
        self.assertEqual([(l["device"], l["result"]) for l in self.log() if l["action"] == "ota-publish"],
                         [(d, r) for d in self.RUN for r in ("started", "published")])
        self.assertEqual(self.run_log(), [])
        self.assertIsNone(self.fleet_rec("lynx"))   # the canary's publish stays its own press
        self.assertEqual(self.publish_buttons(self.page()), ["lynx"])

    def test_fleet_run_stops_at_the_first_failure(self):
        self.run_fixture()
        write(self.fix + "/ota.mode.frankel", "fail")
        self.assertEqual(self.run_post()[0], 202)
        self.wait_session()
        self.assertEqual(self.run_order(), ["tokay", "frankel"])
        self.assertEqual(self.fleet_rec("tokay")["result"], "published")
        self.assertEqual(self.fleet_rec("frankel")["result"], "failed")
        self.assertIsNone(self.fleet_rec("blazer"))
        self.assertIsNone(desk.ACTIVE_OTA)
        self.assertFalse(desk.CHILD_LOCK.locked())
        pg = self.page()
        self.assertEqual(self.publish_buttons(pg), ["lynx", "fleet", "frankel", "blazer"])
        self.assertIn(self.run_button(["frankel", "blazer"]), pg)
        write(self.fix + "/ota.mode.frankel", "happy")
        self.assertEqual(self.run_post(), (202, {"result": "started"}))
        self.wait_session()
        self.assertEqual(self.run_order(), ["tokay", "frankel", "frankel", "blazer"])
        self.assertEqual([self.fleet_rec(d)["result"] for d in self.RUN], ["published"] * 3)

    def hold(self, dev):
        """dev's publish child blocks on the FIFO. -> (wait until it is held, let it go)."""
        os.mkfifo(self.fix + "/ota.fifo")
        fd = os.open(self.fix + "/ota.fifo", os.O_RDONLY | os.O_NONBLOCK)
        self.addCleanup(os.close, fd)
        write(self.fix + "/ota.mode." + dev, "block")

        def held():
            if not select.select([fd], [], [], 10)[0]:
                self.fail("the publish child of %s did not start within 10 s" % dev)
        return held, lambda: write(self.fix + "/release", "")

    def test_fleet_run_checks_each_device_again(self):
        self.run_fixture()
        held, let_go = self.hold("frankel")
        try:
            self.assertEqual(self.run_post()[0], 202)
            held()
            os.remove(self.sig("blazer"))   # it was there at the press
        finally:
            let_go()
        self.wait_session()
        self.assertEqual(self.run_order(), ["tokay", "frankel"])
        self.assertEqual(self.fleet_rec("frankel")["result"], "published")
        rec = self.fleet_rec("blazer")
        words = desk.OTA_WORDS["fleet sig"] % "blazer"
        self.assertEqual((rec["result"], rec["refusal"], rec["device"]), ("refused", words, "blazer"))
        self.assertIsNotNone(rec["ended_utc"])
        self.assertIsNone(desk.ACTIVE_OTA)
        last = self.log()[-1]
        self.assertEqual((last["action"], last["device"], last["result"]), ("ota-publish", "blazer", "refused"))
        self.assertIn(html_escape(words), self.page())

    def test_fleet_run_refusals_publish_nothing(self):
        self.run_fixture()

        def refused(words, result="refused"):
            before = [self.fleet_rec(d) for d in self.RUN]
            self.assertEqual(self.run_post(), (409, {"error": words}))
            self.wait_session()
            self.assertEqual(self.run_log()[-1], ("-", result))
            self.assertEqual(self.run_order(), [])
            self.assertEqual([self.fleet_rec(d) for d in self.RUN], before)
        os.remove(self.sig("frankel"))
        refused(desk.OTA_WORDS["fleet sig"] % "frankel")
        # not one press while a device is not ready; each ready device keeps its own button
        self.assertEqual(self.publish_buttons(self.page()), ["lynx", "tokay", "blazer"])
        write(self.sig("frankel"), GOOD_SIG)
        os.remove(self.pass_file())
        refused(self.fleet_waiting())
        self.assertEqual(self.publish_buttons(self.page()), ["lynx"])
        write(self.pass_file(), "lynx %s smoke pass\n" % OTA_VERSION)
        self.age("core/agent/go.sum", 60)
        refused(desk.OTA_WORDS["stale"])
        self.age("core/agent/go.sum", -60)
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertEqual(self.run_post(), (409, {"error": "busy"}))
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(self.run_log()[-1], ("-", "busy"))
        self.assertEqual(self.run_post(bn=BN2), (404, {"error": "unknown release"}))
        for d in self.RUN:
            self.assertEqual(self.publish_buttons(self.page())[:2], ["lynx", "fleet"] if d != "blazer" else
                             ["lynx", "blazer"])   # one device left: its own button is enough
            write(self.state + "/results/%s/ota-%s.json" % (BN, d), json.dumps(
                {"result": "published", "device": d, "version": OTA_VERSION}))
        refused(desk.OTA_WORDS["fleet published"] % ", ".join(self.RUN))
        self.assertEqual(self.publish_buttons(self.page()), ["lynx"])
        p = self.state + "/releases/%s.json" % BN
        write(p, json.dumps(dict(json.loads(read(p)), devices=[{"device": "lynx"}])))
        refused(desk.OTA_WORDS["fleet none"])

    def test_fleet_run_refusal_log_failure_releases_once(self):
        """The check under the lock refuses and the log write fails: the lock is held through the write and released
        once. Released before it, another request takes the lock and the error arm frees that request's lock."""
        self.run_fixture()
        self.age("core/agent/go.sum", 60)   # refused by the check under the lock, not by the one before it
        rec, real = desk.load_release(BN), desk.log_action
        self.addCleanup(setattr, desk, "log_action", real)
        for begin in (lambda: desk.begin_fleet("op", rec), lambda: desk.begin_ota("op", rec, "tokay")):
            taken = []

            def full_disk(*_a):
                taken.append(desk.CHILD_LOCK.acquire(blocking=False))   # the other request, at the worst moment
                raise OSError(errno.ENOSPC, "no space")
            desk.log_action = full_disk
            with self.assertRaises(OSError):
                begin()
            desk.log_action = real
            self.assertEqual(taken, [False])
            self.assertFalse(desk.CHILD_LOCK.locked())
            self.assertIsNone(desk.ACTIVE_OTA)
        self.assertEqual(self.run_order(), [])

    def test_fleet_run_page_while_one_runs(self):
        self.run_fixture()
        held, let_go = self.hold("tokay")
        try:
            self.assertEqual(self.run_post()[0], 202)
            held()
            pg = self.page()
            self.assertEqual(self.publish_buttons(pg), [])
            self.assertIn(html_escape(desk.OTA_WORDS["fleet running"] % "tokay"), pg)
            self.assertIn("http-equiv=refresh", pg)
            self.assertNotIn("for release %s" % BN, pg)   # the line below is for another release's run
            self.assertEqual(self.fleet_rec("tokay")["result"], "running")
            self.assertEqual(self.ota_post(dev="frankel"), (409, {"error": "busy"}))
            self.assertEqual(self.run_post(), (409, {"error": "busy"}))
            write(self.fix + "/ota.mode.frankel", "fail")
        finally:
            let_go()
        self.wait_session()
        self.assertEqual(self.publish_buttons(self.page()), ["lynx", "fleet", "frankel", "blazer"])
        desk.ACTIVE_OTA = (BN2, "lynx")
        try:
            pg = self.page()
        finally:
            desk.ACTIVE_OTA = None
        line = "<h2>%s</h2><p>%s</p>" % (html_escape(desk.OTA_WORDS["heading"]),
                                         html_escape(desk.OTA_WORDS["other release"] % ("lynx", BN2)))
        self.assertEqual((pg.count(line), pg.count("for release %s" % BN2)), (1, 1))
        self.assertEqual(self.publish_buttons(pg), [])
        self.assertIn("/api/release/%s/ota/tokay/readback" % BN, pg)   # the marker can still be read again
        # tokay the canary, lynx in the fleet: the one press carries the dev-phone reminder too
        os.remove(self.state + "/results/%s/ota-tokay.json" % BN)
        write(self.repo + "/editions/endospore/build/canary-guard.sh", '#!/bin/sh\nCANARY_DEVICES="tokay"\nexit 9\n')
        self.assertIn(self.run_button(["lynx", "frankel", "blazer"]) + " <span class=warn>%s</span></p>"
                      % html_escape(desk.OTA_WORDS["dev phone"]), self.page())

    # ---- the installer (§9.2 step 8, §9.5 slice 10, NWP-20261225-24) ----
    # lynx is the canary with a published Desk OTA record, tokay a fleet device. Each has its manifest handed out, its
    # .sig placed, its webfactory zip at the signed pin and a signed target-files zip at VERSION. A stub `ssh` first on
    # PATH stands in for the storefront's forced command (INSTALLER_SSH_STUB).
    INST_SSH = "root@store.example"

    def inst_fixture(self, lynx_url=None, ota=True, canary_pass=False, r2=True):
        b = self.repo + "/editions/endospore/build"
        write(b + "/canary-guard.sh", '#!/bin/sh\n# the fixture guard\nCANARY_DEVICES="lynx"\nexit 9\n', 0o755)
        bindir = self.fix + "/bin"
        write(bindir + "/ssh", INSTALLER_SSH_STUB, 0o755)
        os.environ["PATH"] = bindir + os.pathsep + os.environ.get("PATH", "")   # tearDown restores the environment
        self.inst_key = self.fix + "/installer.key"
        write(self.inst_key, "not a key: the Desk never opens it\n", 0o600)
        os.environ.update({"NOWHERE_DESK_INSTALLER_SSH": self.INST_SSH, "NOWHERE_DESK_INSTALLER_KEY": self.inst_key})
        self.inst_zip = {"lynx": os.urandom((3 << 19) + 7)}   # 1.5 MiB + 7: the zip is sent in more than one read
        write(self.webfactory("lynx"), self.inst_zip["lynx"])
        write(self.manifest("lynx"), self.manifest_bytes(self.inst_zip["lynx"], dev="lynx", url=lynx_url))
        self.inst_zip["tokay"] = read(self.webfactory("tokay"), "rb")
        for d in self.devs:
            with zipfile.ZipFile("%s/%s-target_files.zip" % (self.rel(d), d), "w") as z:
                z.writestr("SYSTEM/etc/nowhere-ota-version", VERSION + "\n")
                z.writestr("SYSTEM/etc/nowhere/source-commit", COMMIT + "\n")
        self.req("GET", "/api/manifests")   # the hand-out of both manifests
        for d in self.devs:
            write(self.sig(d), GOOD_SIG)
        if ota:
            write(self.state + "/results/%s/ota-lynx.json" % BN, json.dumps({"result": "published"}))
        if canary_pass:
            write(self.repo + "/editions/endospore/canary-pass/" + VERSION, "canary\n")
        if r2:
            self.inst_r2()   # a dl installer waits for the R2 upload (NWP-20261227-20); a storefront path ignores it
        write(self.fix + "/ssh.mode", "ok")

    def inst_r2(self, **over):
        """An "uploaded" results/<BN>/r2.json for both devices at VERSION; `over` replaces its fields."""
        objs = ["endospore/%s/%s/%s-%s-%s.zip" % (d, VERSION, d, k, BN) for d in self.devs
                for k in ("factory", "webfactory")]
        r = dict({"result": "uploaded", "bn": BN, "version": VERSION, "objects": objs}, **over)
        write(self.state + "/results/%s/r2.json" % BN, json.dumps(r))

    def inst_post(self, dev="lynx"):
        st, _, d = self.req("POST", "/api/release/%s/installer/%s/publish" % (BN, dev))
        self.replies.append(d)
        return st, json.loads(d)

    def inst_rec(self, dev="lynx"):
        return desk.read_json(self.state + "/results/%s/installer-%s.json" % (BN, dev))

    def inst_calls(self):
        return len(self.fixfile("ssh.calls") or "") // 2

    def inst_run(self, dev="lynx"):
        self.assertEqual(self.inst_post(dev), (202, {"result": "started"}))
        self.wait_session()
        return self.inst_rec(dev)

    def assert_inst_refused(self, words, dev="lynx"):
        self.assertEqual(self.inst_post(dev), (409, {"error": words}))
        self.assertEqual(self.inst_calls(), 0)
        self.assertIsNone(self.inst_rec(dev))

    def test_installer_storefront(self):
        self.inst_fixture()
        os.environ["FORCE"] = "1"
        page = self.page()
        self.assertIn(html_escape(desk.INSTALLER_WORDS["heading"]), page)
        self.assertLess(page.index(html_escape(desk.INSTALLER_WORDS["heading"])),
                        page.index(html_escape(desk.DESK_WORDS["public heading"])))
        self.assertIn("/api/release/%s/installer/lynx/publish" % BN, page)
        man = read(self.manifest("lynx"), "rb")
        z = self.inst_zip["lynx"]
        rec = self.inst_run()
        self.assertEqual(self.fixfile("ssh.argv").rstrip("\n").split("\x1f"), [
            "-F", "/dev/null", "-i", self.inst_key, "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=30", "-T", self.INST_SSH,
            "publish-installer endospore lynx %d %d %d" % (len(man), len(GOOD_SIG), len(z))])
        self.assertNotIn("FORCE", self.fixfile("ssh.argv"))
        self.assertEqual(read(self.fix + "/ssh.stdin", "rb"), man + GOOD_SIG.encode() + z)
        self.assertEqual(rec["result"], "published")
        self.assertEqual(rec["hosted"], "storefront")
        self.assertEqual(self.inst_calls(), 1)
        ok = "publish: OK -- endospore/lynx build %s is live and verified at the origin" % BN
        self.assertIn(ok, rec["lines"])
        self.assertIn("  served manifest build : %s  (want %s)" % (BN, BN), rec["lines"])
        self.assertNotIn("other noise", " ".join(rec["lines"]))
        page = self.page()
        self.assertIn(html_escape(desk.INSTALLER_WORDS["result published"]), page)
        self.assertIn(html_escape(ok), page)
        self.assertIn(html_escape("publish: NOTE <b>cached</b>"), page)
        self.assertNotIn("<b>cached</b>", page)
        self.assertNotIn("/api/release/%s/installer/lynx/publish" % BN, page)
        st, _, d = self.req("GET", "/release/%s/details/installer-lynx" % BN)
        self.assertEqual(st, 200)
        self.assertIn("other noise", d.decode())

    def test_installer_dl(self):
        url = "https://dl.nowhere.mobile/endospore/lynx/%s/lynx-webfactory-%s.zip" % (VERSION, BN)
        self.inst_fixture(lynx_url=url)
        man = read(self.manifest("lynx"), "rb")
        rec = self.inst_run()
        argv = self.fixfile("ssh.argv").rstrip("\n").split("\x1f")
        self.assertEqual(argv[-1], "publish-installer endospore lynx %d %d -" % (len(man), len(GOOD_SIG)))
        self.assertEqual(read(self.fix + "/ssh.stdin", "rb"), man + GOOD_SIG.encode())
        self.assertEqual((rec["result"], rec["hosted"]), ("published", "dl"))

    def test_installer_dl_pin(self):
        """A dl release sends no zip, and its zip is still checked against the signed pin."""
        url = "https://dl.nowhere.mobile/endospore/lynx/%s/lynx-webfactory-%s.zip" % (VERSION, BN)
        self.inst_fixture(lynx_url=url)
        z = bytearray(self.inst_zip["lynx"])
        z[5] ^= 1
        write(self.webfactory("lynx"), bytes(z))
        self.assert_inst_refused(desk.INSTALLER_WORDS["pin"])

    def test_installer_fleet_gate(self):
        self.inst_fixture()
        words = desk.INSTALLER_WORDS["fleet"] % (VERSION, VERSION)
        self.assert_inst_refused(words, "tokay")
        self.assertIn(html_escape(words), self.page())
        self.assertNotIn("/api/release/%s/installer/tokay/publish" % BN, self.page())
        write(self.repo + "/editions/endospore/canary-pass/" + VERSION, "canary\n")
        self.assertIn("/api/release/%s/installer/tokay/publish" % BN, self.page())
        rec = self.inst_run("tokay")
        self.assertEqual(rec["result"], "published")
        self.assertEqual(read(self.fix + "/ssh.stdin", "rb"),
                         read(self.manifest("tokay"), "rb") + GOOD_SIG.encode() + self.inst_zip["tokay"])

    def test_installer_canary_gate(self):
        self.inst_fixture(ota=False, canary_pass=True)
        words = desk.INSTALLER_WORDS["canary ota"] % "lynx"
        self.assert_inst_refused(words)
        self.assertIn(html_escape(words), self.page())
        write(self.state + "/results/%s/ota-lynx.json" % BN, json.dumps({"result": "failed"}))
        self.assert_inst_refused(words)
        write(self.state + "/results/%s/ota-lynx.json" % BN, json.dumps({"result": "published"}))
        self.assertEqual(self.inst_run()["result"], "published")

    def test_installer_local_guards(self):
        self.inst_fixture(canary_pass=True)
        w = desk.INSTALLER_WORDS
        z = bytearray(self.inst_zip["lynx"])
        z[-1] ^= 1
        write(self.webfactory("lynx"), bytes(z))   # one byte off the pin, the same size
        self.assert_inst_refused(w["pin"])
        write(self.webfactory("lynx"), self.inst_zip["lynx"])
        man = read(self.manifest("lynx"), "rb")
        write(self.manifest("lynx"), man + b" ")
        self.assert_inst_refused(w["handout"])
        write(self.manifest("lynx"), man)
        os.unlink(self.sig("lynx"))
        self.assert_inst_refused(w["sig"])
        self.assertIn(html_escape(w["sig"]), self.page())
        write(self.sig("lynx"), GOOD_SIG)
        with zipfile.ZipFile("%s/lynx-target_files.zip" % self.rel("lynx"), "w") as zf:
            zf.writestr("SYSTEM/etc/nowhere-ota-version", "0.5.99\n")
            zf.writestr("SYSTEM/etc/nowhere/source-commit", COMMIT + "\n")
        self.assert_inst_refused(w["version"] % VERSION)
        with zipfile.ZipFile("%s/lynx-target_files.zip" % self.rel("lynx"), "w") as zf:
            zf.writestr("SYSTEM/etc/nowhere-ota-version", VERSION + "\n")
            zf.writestr("SYSTEM/etc/nowhere/source-commit", COMMIT + "\n")
        other = self.manifest_bytes(self.inst_zip["lynx"], dev="lynx",
                                    url="/install/endospore/tokay/%s/img/factory.zip" % VERSION)
        write(self.manifest("lynx"), other)
        desk.record_handout(LOGIN, BN, "lynx", other, "listed")
        self.assert_inst_refused(w["url"])
        self.assertEqual(self.inst_post("nodevice"), (404, {"error": "unknown device"}))
        st, _, _ = self.req("POST", "/api/release/2026112099/installer/lynx/publish")
        self.assertEqual(st, 404)
        self.assertEqual(self.inst_calls(), 0)

    def test_installer_results(self):
        self.inst_fixture()
        w = desk.INSTALLER_WORDS
        for mode, result, words in (("100", "refused", w["rc 100"]), ("101", "failed", w["rc 101"]),
                                    ("102", "refused", w["rc 102"]), ("255", "failed", w["rc 255"]),
                                    ("same-version", "refused", w["same version"]),
                                    ("die", "refused", w["refuse other"])):
            write(self.fix + "/ssh.mode", mode)
            rec = self.inst_run()
            self.assertEqual((rec["result"], rec["refusal"]), (result, words), mode)
            self.assertNotEqual(rec["result"], "published")
            page = self.page()
            self.assertIn(html_escape(words), page)
            self.assertIn(html_escape(w["retry"]), page)
        self.assertEqual(rec["raw"], "publish: lynx-manifest.json names build 2026112000, not %s" % BN)
        self.assertIn("FORCE=1 is not on the Desk", w["same version"])

    def test_installer_success_line(self):
        self.inst_fixture()
        write(self.fix + "/ssh.mode", "ok-without-line")
        rec = self.inst_run()
        self.assertEqual((rec["result"], rec["refusal"]), ("failed", desk.INSTALLER_WORDS["no ok line"]))
        p = desk.parse_installer
        ok = "publish: OK -- endospore/lynx build %s is live and verified at the origin\n" % BN
        self.assertEqual(p(0, ok, "lynx", BN)["result"], "published")
        self.assertEqual(p(1, ok, "lynx", BN)["result"], "refused")
        self.assertEqual(p(0, ok.replace("lynx", "tokay"), "lynx", BN)["result"], "failed")
        self.assertEqual(p(0, ok.replace(BN, "2026112000"), "lynx", BN)["result"], "failed")
        self.assertEqual(p(0, "x" + ok, "lynx", BN)["result"], "failed")
        self.assertEqual(p(0, ok, "lynx", BN, desk.INSTALLER_WORDS["send"])["result"], "failed")

    def test_installer_timeout(self):
        self.inst_fixture()
        old = desk.INSTALLER_TIMEOUT
        desk.INSTALLER_TIMEOUT = 0.5
        self.addCleanup(setattr, desk, "INSTALLER_TIMEOUT", old)
        write(self.fix + "/ssh.mode", "hang")
        rec = self.inst_run()
        self.assertEqual((rec["result"], rec["rc"], rec["refusal"]), ("failed", -9, desk.INSTALLER_WORDS["timeout"]))
        with self.assertRaises(ProcessLookupError):
            os.kill(int(self.fixfile("ssh.pid")), 0)

    def test_installer_republish(self):
        self.inst_fixture()
        self.assertEqual(self.inst_run()["result"], "published")
        self.assertEqual(self.inst_post(), (409, {"error": desk.INSTALLER_WORDS["published"]}))
        self.assertEqual(self.inst_calls(), 1)

    def test_installer_busy(self):
        self.inst_fixture()
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertEqual(self.inst_post(), (409, {"error": "busy"}))
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(self.inst_calls(), 0)
        self.assertIsNone(self.inst_rec())

    def test_installer_abandoned_running(self):
        self.inst_fixture()
        write(self.state + "/results/%s/installer-lynx.json" % BN, json.dumps(
            {"result": "running", "device": "lynx", "started_utc": "x"}))
        self.assertEqual(desk.load_installer(BN, "lynx")["result"], "error")
        page = self.page()
        self.assertIn(html_escape(desk.INSTALLER_WORDS["result error"]), page)
        self.assertIn(html_escape(desk.INSTALLER_WORDS["retry"]), page)
        self.assertEqual(self.inst_run()["result"], "published")

    def test_installer_settings(self):
        self.inst_fixture()
        w = desk.INSTALLER_WORDS
        for name, value, words in (("NOWHERE_DESK_INSTALLER_SSH", None, w["no ssh"]),
                                   ("NOWHERE_DESK_INSTALLER_SSH", "store.example", w["no ssh"]),
                                   ("NOWHERE_DESK_INSTALLER_SSH", "root@Store.example", w["no ssh"]),
                                   ("NOWHERE_DESK_INSTALLER_SSH", "root@store.example -oProxyCommand=x", w["no ssh"]),
                                   ("NOWHERE_DESK_INSTALLER_KEY", None, w["no key"]),
                                   ("NOWHERE_DESK_INSTALLER_KEY", self.fix + "/absent.key", w["no key"])):
            saved = os.environ.get(name)
            if value is None:
                os.environ.pop(name, None)
            else:
                os.environ[name] = value
            page = self.page()
            self.assertIn(html_escape(words), page)
            self.assertNotIn("/installer/lynx/publish", page)
            self.assert_inst_refused(words)
            os.environ[name] = saved

    # ---- the images to R2, before the installers (§9.2 step 7b, NWP-20261227-20) ----
    # pub_fixture's NEW release with every .sig placed, a clean images dry run in $FIX/img.dry.out and the --r2 report
    # of r2_report in $FIX/img.r2.out. The stub publish-images.sh records each call in $FIX/pub.calls (mode r2 for --r2).
    def r2_keys(self, bn, v):
        return [("%s-%s-%s.zip" % (d, k, bn), "endospore/%s/%s/%s-%s-%s.zip" % (d, v, d, k, bn))
                for d in self.devs for k in ("factory", "webfactory")]

    def r2_report(self, bn, v, drop=(), extra=""):
        out = ["[images] curl 8.5.0 signer python"]
        out += ["[images] readiness %s ready: ok" % r for r in ("env-file", "endpoint", "bucket", "dl", "cors")]
        for name, key in self.r2_keys(bn, v):
            out += ["[images] r2 uploading %s %s" % (name, key), "[images] r2 verified %s %s" % (name, key)]
        out.append("[images] r2 published endospore %s build %s: 4 objects" % (v, bn))
        return "\n".join(l for l in out if not any(x in l for x in drop)) + "\n" + extra

    def r2_ready(self, bn, v, sigs=("lynx", "tokay")):
        for d in sigs:
            write("%s/releases/%s/release-%s-%s/%s-manifest-%s.json.sig" % (self.tree, bn, d, bn, d, bn), GOOD_SIG)
        write(self.fix + "/img.dry.out", self.img_report(bn, v))
        write(self.fix + "/img.r2.out", self.r2_report(bn, v))

    def r2_post(self, bn):
        st, _, d = self.req("POST", "/api/release/%s/r2" % bn)
        self.replies.append(d)
        if st == 202:
            self.wait_session()
        return st, json.loads(d)

    def r2_rec(self, bn):
        return desk.read_json(self.state + "/results/%s/r2.json" % bn)

    def r2_log(self, bn):
        p = self.state + "/log.jsonl"
        rows = [json.loads(l) for l in read(p).splitlines()] if os.path.exists(p) else []
        return [r["result"] for r in rows if r["action"] == "r2-upload" and r["bn"] == bn]

    def test_r2_upload_happy(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        os.environ["PUBLISH_TOKEN"] = "inherited-" + self.TOKEN
        pg = self.page_of(bn)
        self.assertIn(html_escape(desk.R2_WORDS["heading"]), pg)
        self.assertIn("run('/api/release/%s/r2')" % bn, pg)
        self.assertLess(pg.index(html_escape(desk.R2_WORDS["heading"])),
                        pg.index(html_escape(desk.INSTALLER_WORDS["heading"])))
        self.assertEqual(self.r2_post(bn), (202, {"result": "started"}))
        rec = self.r2_rec(bn)
        self.assertEqual(rec["result"], "uploaded", rec)
        self.assertEqual(rec["objects"], sorted(k for _, k in self.r2_keys(bn, v)))
        self.assertEqual((rec["bn"], rec["version"], rec["commit"]), (bn, v, self.commits[bn]))
        self.assertTrue(rec["started_utc"] and rec["ended_utc"])
        calls = self.pub_calls()
        self.assertEqual([(c[0], c[1]) for c in calls], [("img", "dry"), ("img", "r2")])
        self.assertEqual(calls[0][6], "endospore %s %s/releases/%s" % (v, self.tree, bn))
        self.assertEqual(calls[1][6], "endospore %s %s/releases/%s --r2" % (v, self.tree, bn))
        for c in calls:
            self.assertEqual(c[2], "-", "PUBLISH_TOKEN reached the upload")
            self.assertTrue(c[3].startswith(self.state + "/worktrees/"), c[3])
        self.assertEqual(calls[0][3], calls[1][3], "the dry run and the upload ran in one worktree")
        self.assert_no_worktree()
        self.assertEqual(self.r2_log(bn), ["uploaded"])
        self.assertTrue(desk.r2_uploaded(bn, v, "tokay"))
        pg = self.page_of(bn)
        self.assertIn(html_escape(desk.R2_WORDS["result uploaded"]), pg)
        self.assertIn("endospore/lynx/%s/lynx-webfactory-%s.zip" % (v, bn), pg)
        self.assertNotIn("run('/api/release/%s/r2')" % bn, pg)
        st, _, d = self.req("GET", "/release/%s/details/r2" % bn)
        self.assertEqual(st, 200)
        self.assertIn("r2 published endospore %s build %s" % (v, bn), d.decode())

    def test_r2_runs_the_release_commits_script(self):
        """The dry run and the upload run ci/publish-images.sh from the release commit's worktree, never the checkout's
        (RF-001): here the checkout's copy differs from the commit's and only records that it ran."""
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        ran = self.fix + "/checkout-script.ran"
        write(self.repo + "/ci/publish-images.sh",
              '#!/bin/bash\necho "$*" >> "$FIX/checkout-script.ran"\necho "[images] CHECKOUT SCRIPT"\nexit 0\n', 0o755)
        self.assertEqual(self.r2_post(bn), (202, {"result": "started"}))
        self.assertFalse(os.path.exists(ran), "the checkout's script ran: " + (read(ran) if os.path.exists(ran) else ""))
        self.assertEqual([(c[0], c[1]) for c in self.pub_calls()], [("img", "dry"), ("img", "r2")])
        self.assertEqual(self.r2_rec(bn)["result"], "uploaded")
        self.assert_no_worktree()

    def test_r2_dry_not_clean_uploads_nothing(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        blocked = "[images] readiness cors blocked: the preflight answered 403"
        write(self.fix + "/img.dry.out", self.img_report(bn, v, revised=True, extra=blocked + "\n"))
        self.assertEqual(self.r2_post(bn)[0], 202)
        rec = self.r2_rec(bn)
        self.assertEqual((rec["result"], rec.get("refusal")),
                         ("refused", desk.R2_WORDS["dry not clean"] + " " + blocked))
        self.assertEqual([(c[0], c[1]) for c in self.pub_calls()], [("img", "dry")], "--r2 ran after an unclean dry run")
        self.assertFalse(desk.r2_uploaded(bn, v, "lynx"))
        self.assert_no_worktree()
        pg = self.page_of(bn)
        self.assertIn(html_escape(desk.R2_WORDS["result refused"]), pg)
        self.assertIn(html_escape(blocked), pg)
        self.assertIn(html_escape(desk.R2_WORDS["retry"]), pg)

    def test_r2_missing_object_line_is_failed(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        write(self.fix + "/img.r2.out", self.r2_report(bn, v, drop=("verified tokay-webfactory",)))
        self.assertEqual(self.r2_post(bn)[0], 202)
        rec = self.r2_rec(bn)
        self.assertEqual((rec["result"], rec["objects"]), ("failed", []), rec)
        self.assertIn("tokay-webfactory-%s.zip" % bn, rec["refusal"])
        self.assertFalse(desk.r2_uploaded(bn, v, "lynx"))
        self.assertEqual(self.r2_log(bn), ["failed"])
        p = lambda rc, text: desk.parse_r2(rc, text, desk.load_release(bn), v)   # noqa: E731
        good = self.r2_report(bn, v)
        self.assertEqual(p(0, good)["result"], "uploaded")
        self.assertEqual(p(1, good)["result"], "failed")
        self.assertEqual(p(0, good.replace(" r2 verified ", " r2 uploading "))["result"], "failed")
        first = "[images] r2 verified lynx-factory-%s.zip" % bn
        self.assertEqual(p(0, good + [l for l in good.splitlines() if l.startswith(first)][0] + "\n")["result"],
                         "failed", "a twice-reported object")
        self.assertEqual(p(0, good.replace("endospore/lynx/%s/lynx-factory" % v, "endospore/lynx/0.5.1/lynx-factory"))
                         ["result"], "failed", "an object at another key")
        self.assertEqual(p(0, good.replace("build %s: 4 objects" % bn, "build %s: 4 objects" % self.OLD[0]))["result"],
                         "failed", "the summary of another build")
        refusal = "[images] R2 is not ready (cors); nothing sent"
        res = p(1, self.r2_report(bn, v, drop=("r2 ",), extra=refusal + "\n"))
        self.assertEqual((res["result"], res["refusal"]), ("failed", refusal))
        self.assertEqual(p(3, "")["refusal"], "exit code 3")

    def test_r2_waits_for_every_sig(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v, sigs=("lynx",))
        pg = self.page_of(bn)
        self.assertIn(html_escape(desk.R2_WORDS["sig"]), pg)
        self.assertNotIn("run('/api/release/%s/r2')" % bn, pg)
        self.assertEqual(self.r2_post(bn), (409, {"error": desk.R2_WORDS["sig"]}))
        self.assertEqual(self.pub_calls(), [])
        self.assertIsNone(self.r2_rec(bn))
        self.r2_ready(bn, v)
        self.assertIn("run('/api/release/%s/r2')" % bn, self.page_of(bn))

    def test_r2_busy(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertEqual(self.r2_post(bn), (409, {"error": "busy"}))
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(self.pub_calls(), [])
        self.assertIsNone(self.r2_rec(bn))
        self.assertEqual(self.r2_log(bn), ["busy"])
        st, _, _ = self.req("POST", "/api/release/%s/r2" % bn, dict(GOOD, Origin="https://evil.example"))
        self.assertEqual(st, 403)
        st, _, _ = self.req("POST", "/api/release/2026112099/r2")
        self.assertEqual(st, 404)
        self.assertEqual(self.pub_calls(), [])

    # ---- the upload's progress on the page (NWP-20261223-17) ----
    def test_r2_track_reads_the_scripts_lines(self):
        p = {"phase": "upload", "want": ["a.zip", "b.zip"]}
        p = desk.r2_track(p, "[images] asset a.zip 2000000000 bytes")
        p = desk.r2_track(p, "[images] asset other.zip 5 bytes")
        self.assertEqual(p["sizes"], {"a.zip": 2000000000})
        p = desk.r2_track(p, "[images] asset b.zip 1000000000 bytes")
        p = desk.r2_track(p, "[images] r2 uploading a.zip k/a.zip")
        self.assertEqual(p["now"], "a.zip")
        self.assertIsNotNone(desk.parse_utc(p["now_utc"]))
        self.assertEqual(desk.r2_track(p, "[images] r2 uploading other.zip k/other.zip"), p)
        p = desk.r2_track(p, "[images] r2 verified a.zip k/a.zip")
        self.assertEqual((p["done"], p["now"], p["now_utc"]), (["a.zip"], None, None))
        p = desk.r2_track(p, "[images] r2 uploading b.zip k/b.zip")
        p = desk.r2_track(p, "[images] r2 already in R2 b.zip k/b.zip")
        self.assertEqual((p["done"], p["now"]), (["a.zip", "b.zip"], None))
        for line in ("[images] r2 verified other.zip k/other.zip", "x [images] r2 verified a.zip k/a.zip",
                     "[images] r2 verified a.zip k/a.zip and more", "", "[images] r2 published endospore 1.2.3"):
            self.assertEqual(desk.r2_track(p, line), p, line)
        self.assertEqual(p["sizes"], {"a.zip": 2000000000, "b.zip": 1000000000})

    def test_r2_progress_lines(self):
        w = desk.R2_WORDS
        self.assertEqual(desk.r2_progress_lines(None), [])
        self.assertEqual(desk.r2_progress_lines({}), [])
        self.assertEqual(desk.r2_progress_lines({"phase": "check", "want": ["a.zip"]}), [w["phase check"]])
        p = {"phase": "upload", "want": ["a.zip", "b.zip"], "sizes": {"a.zip": 2000000000, "b.zip": 1000000000},
             "done": ["a.zip"], "now": "b.zip", "now_utc": desk.utc_now()}
        lines = desk.r2_progress_lines(p)
        self.assertEqual(lines[0], w["phase upload"] + " 1 of 2 files are on R2 (2.0 GB of 3.0 GB).")
        self.assertRegex(lines[1], r"^Uploading now: b\.zip \(1\.0 GB\), for 0m [0-9]s\.$")
        self.assertEqual(len(lines), 2)
        del p["sizes"]["b.zip"]             # one size unknown: no byte totals, and the file without its size
        lines = desk.r2_progress_lines(p)
        self.assertEqual(lines[0], w["phase upload"] + " 1 of 2 files are on R2.")
        self.assertRegex(lines[1], r"^Uploading now: b\.zip, for 0m [0-9]s\.$")
        p.update(now=None, now_utc=None)    # between two files
        self.assertEqual(desk.r2_progress_lines(p), [w["phase upload"] + " 1 of 2 files are on R2."])
        p.update(done=["a.zip", "other.zip"], now="other.zip", now_utc=desk.utc_now())   # a file that is not ours
        self.assertEqual(desk.r2_progress_lines(p), [w["phase upload"] + " 1 of 2 files are on R2."])

    def test_r2_page_shows_progress_while_it_runs(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        names = sorted(n for n, _ in self.r2_keys(bn, v))
        desk.save_r2(bn, {"result": "running", "login": "t", "bn": bn, "started_utc": desk.utc_now(),
                          "ended_utc": None})
        desk.ACTIVE_R2 = bn
        desk.R2_PROGRESS[bn] = {"phase": "check", "want": names}
        try:
            pg = self.page_of(bn)
            self.assertIn(html_escape(desk.R2_WORDS["running"]), pg)
            self.assertIn(html_escape(desk.R2_WORDS["phase check"]), pg)
            self.assertNotIn("files are on R2", pg)
            self.assertIn("http-equiv=refresh", pg)
            desk.R2_PROGRESS[bn] = {"phase": "upload", "want": names, "sizes": {n: 1500000000 for n in names},
                                    "done": names[:1], "now": names[1], "now_utc": desk.utc_now()}
            pg = self.page_of(bn)
            self.assertIn(html_escape(desk.R2_WORDS["phase upload"] + " 1 of 4 files are on R2 (1.5 GB of 6.0 GB)."), pg)
            self.assertIn(html_escape("Uploading now: %s (1.5 GB), for 0m " % names[1]), pg)
            self.assertRegex(pg, r"running for 0m [0-9]s")
            self.assertNotIn(html_escape(desk.R2_WORDS["phase check"]), pg)
        finally:
            desk.ACTIVE_R2 = None
            desk.R2_PROGRESS.pop(bn, None)
        pg = self.page_of(bn)               # no session: the abandoned record reads as an error, with no progress
        self.assertNotIn("files are on R2", pg)
        self.assertNotIn(html_escape(desk.R2_WORDS["running"]), pg)

    def test_r2_session_feeds_and_clears_progress(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        names = sorted(n for n, _ in self.r2_keys(bn, v))
        snaps, real = [], desk.r2_track

        def spy(prog, line):
            r = real(prog, line)
            snaps.append(r)
            return r

        desk.r2_track = spy
        try:
            self.assertEqual(self.r2_post(bn), (202, {"result": "started"}))
        finally:
            desk.r2_track = real
        self.assertEqual(self.r2_rec(bn)["result"], "uploaded")
        self.assertEqual((snaps[0]["phase"], snaps[0]["want"]), ("check", names))
        last = snaps[-1]
        self.assertEqual((last["phase"], last["done"], last["now"]), ("upload", names, None))
        self.assertEqual(last["sizes"], {n: 512 for n in names})
        self.assertTrue(any(s.get("now") == names[0] for s in snaps), "no line named the first file as in flight")
        self.assertNotIn(bn, desk.R2_PROGRESS)
        st, _, d = self.req("GET", "/release/%s/details/r2" % bn)
        self.assertEqual(st, 200)
        self.assertIn("[images] r2 verified %s " % names[-1], d.decode())
        self.assertNotIn("files are on R2", self.page_of(bn))

    def test_r2_refused_run_clears_progress(self):
        self.pub_fixture()
        bn, v = self.NEW
        self.r2_ready(bn, v)
        write(self.fix + "/img.dry.out", self.img_report(bn, v, drop=("lynx-factory",)))
        self.assertEqual(self.r2_post(bn), (202, {"result": "started"}))
        self.assertEqual(self.r2_rec(bn)["result"], "refused")
        self.assertNotIn(bn, desk.R2_PROGRESS)

    def test_run_pub_on_line(self):
        sh = "echo one; echo tok-SECRET two >&2; printf three"
        plain = desk.run_pub(["bash", "-c", sh], self.fix, dict(os.environ), "SECRET")
        self.assertEqual(plain, (0, "one\ntok-[token] two\nthree"))
        got = []
        self.assertEqual(desk.run_pub(["bash", "-c", sh], self.fix, dict(os.environ), "SECRET", got.append), plain)
        self.assertEqual(got, ["one", "tok-[token] two", "three"])
        self.assertEqual(desk.run_pub(["bash", "-c", sh], self.fix, dict(os.environ), "SECRET", lambda l: 1 // 0),
                         plain)
        got = []
        self.assertEqual(desk.run_pub(["bash", "-c", "echo x; exit 3"], self.fix, dict(os.environ), None, got.append),
                         (3, "x\n"))
        self.assertEqual(got, ["x"])
        saved = desk.PUB_TIMEOUT
        desk.PUB_TIMEOUT = 1
        try:
            got = []
            rc, text = desk.run_pub(["bash", "-c", "echo before; exec sleep 90"], self.fix, dict(os.environ), None,
                                    got.append)
        finally:
            desk.PUB_TIMEOUT = saved
        self.assertEqual((rc, text, got), (-9, "before\n", ["before"]))

    def test_installer_dl_waits_for_r2(self):
        url = "https://dl.nowhere.mobile/endospore/lynx/%s/lynx-webfactory-%s.zip" % (VERSION, BN)
        self.inst_fixture(lynx_url=url, r2=False)
        words = desk.R2_WORDS["not yet"]
        page = self.page()
        self.assertIn(html_escape(words), page)
        self.assertNotIn("/api/release/%s/installer/lynx/publish" % BN, page)
        self.assert_inst_refused(words)
        key = "endospore/lynx/%s/lynx-webfactory-%s.zip" % (VERSION, BN)
        for over in ({"bn": BN2}, {"version": "0.5.59"}, {"result": "failed"}, {"result": "running"},
                     {"objects": []}, {"objects": key},
                     {"objects": [key.replace("lynx", "tokay")]}):
            self.inst_r2(**over)
            self.assertNotIn("/api/release/%s/installer/lynx/publish" % BN, self.page(), over)
            self.assert_inst_refused(words)
        self.inst_r2()
        self.assertIn("/api/release/%s/installer/lynx/publish" % BN, self.page())
        self.assertEqual(self.inst_run()["result"], "published")

    def test_installer_storefront_path_not_gated(self):
        self.inst_fixture(r2=False)
        self.assertIsNone(desk.read_json(self.state + "/results/%s/r2.json" % BN))
        self.assertIn("/api/release/%s/installer/lynx/publish" % BN, self.page())
        rec = self.inst_run()
        self.assertEqual((rec["result"], rec["hosted"]), ("published", "storefront"))

    def test_installer_upload_it_first_words(self):
        line = ("publish: HEAD https://dl.nowhere.mobile/endospore/lynx/x/lynx-webfactory-%s.zip answered 404, not "
                "200 -- upload it first (nowhere-phone ci/publish-images.sh --r2); nothing was changed") % BN
        res = desk.parse_installer(1, line + "\n", "lynx", BN)
        self.assertEqual((res["result"], res["refusal"], res["raw"]), ("refused", desk.R2_WORDS["not yet"], line))

    # ---- the marker bump PR (§9.2 step 11, §9.5 slice 13, NWP-20261224-16) ----
    # pub_fixture's NEW release (0.5.62) with origin/main at its commit (marker 0.5.62) and a valid three-line pass file
    # in the checkout, untracked. desk.gitea_call is a FakeGitea: branches with their files, open PRs, every call.
    GITEA_API = "https://git.example/api/v1"
    GITEA_REPO = "owner/phone"
    GITEA_TOKEN = "gitea" + "S3NT1NEL" * 5
    PASS_LINES = "canary frankel\nbuild 2026112502\nsmoke pass 2026-11-26\n"
    WID = "NWP-20261224-16"
    BUMP_BRANCH = "nwp-20261224-16-ota-marker-0.5.63"
    SRC_LINE = "[publish] pushed endospore 0.5.62 to https://github.com/nowhere-mobile/endospore.git (main)"
    IMG_LINE = ("[images] published endospore 0.5.62 build 2026112502: 7 assets to "
                "https://github.com/nowhere-mobile/endospore/releases/tag/v0.5.62")

    class FakeGitea(object):
        def __init__(self, name, origin, main_files):
            self.name, self.origin, self.main = name, origin, dict(main_files)
            self.branches, self.prs, self.calls = {}, [], []

        def __call__(self, method, path, body):
            self.calls.append((method, path, json.loads(json.dumps(body))))
            pre = "/repos/%s/" % self.name
            if not path.startswith(pre):
                raise AssertionError("a call outside the repo: " + path)
            rest = path[len(pre):]
            if method == "GET" and rest.startswith("branches/"):
                return (200, {"name": rest[9:]}) if rest[9:] in self.branches else (404, {"message": "not found"})
            if method == "GET" and rest.startswith("contents/"):
                p, ref = rest[9:].split("?ref=")
                data = self.branches.get(ref, {}).get(p)
                if data is None:
                    return 404, {"message": "not found"}
                return 200, {"encoding": "base64", "content": base64.b64encode(data).decode()}
            if method == "POST" and rest == "contents":
                files = dict(self.main)
                for f in body["files"]:
                    files[f["path"]] = base64.b64decode(f["content"])
                self.branches[body["new_branch"]] = files
                return 201, {"commit": {"sha": "c" * 40}}
            if method == "GET" and rest.startswith("pulls?"):
                page_n = int(rest.rsplit("page=", 1)[1])
                return 200, [p for p in self.prs if p["state"] == "open"] if page_n == 1 else []
            if method == "POST" and rest == "pulls":
                n = len(self.prs) + 1
                pr = {"number": n, "state": "open", "html_url": "%s/%s/pulls/%d" % (self.origin, self.name, n),
                      "head": {"ref": body["head"]}, "base": {"ref": body["base"]}, "title": body["title"],
                      "body": body["body"]}
                self.prs.append(pr)
                return 201, pr
            raise AssertionError("an unexpected call: %s %s" % (method, path))

    def bump_fixture(self):
        self.pub_fixture()
        bn, v = self.NEW
        os.environ.update({"NOWHERE_DESK_MAINTAINER": LOGIN, "NOWHERE_DESK_GITEA_API": self.GITEA_API,
                           "NOWHERE_DESK_GITEA_REPO": self.GITEA_REPO, "NOWHERE_DESK_GITEA_TOKEN": self.GITEA_TOKEN})
        self.pass_file = self.repo + "/editions/endospore/canary-pass/" + v
        write(self.pass_file, self.PASS_LINES)
        self.git("push", "-q", "origin", "HEAD:main")
        self.git("fetch", "-q", "origin")
        self.gitea = self.FakeGitea(self.GITEA_REPO, "https://git.example", {desk.MARKER_PATH: (v + "\n").encode()})
        old = desk.gitea_call
        desk.gitea_call = self.gitea
        self.addCleanup(setattr, desk, "gitea_call", old)
        return bn, v

    def bump_post(self, bn, body=None, login=LOGIN):
        st, _, d = self.req("POST", "/api/release/%s/bump" % bn, self.as_login(login),
                            {"work_id": self.WID} if body is None else body)
        self.replies.append(d)
        return st, json.loads(d)

    def bump_rec(self, bn):
        return desk.read_json(self.state + "/results/%s/bump.json" % bn)

    def posts(self):
        return [c for c in self.gitea.calls if c[0] == "POST"]

    def main_marker(self, v):
        """origin/main's marker becomes v, in a commit of its own."""
        write(self.repo + "/" + desk.MARKER_PATH, v + "\n")
        self.git("add", desk.MARKER_PATH)
        self.git("commit", "-q", "-m", "marker " + v)
        self.git("push", "-q", "-f", "origin", "HEAD:main")

    def test_bump_happy(self):
        bn, v = self.bump_fixture()
        desk.save_pub(bn, {"push": {"result": "published", "source": {"ok": True, "line": self.SRC_LINE},
                                    "images": {"ok": True, "line": self.IMG_LINE}}})
        blob = self.git("rev-parse", "origin/main:" + desk.MARKER_PATH)
        self.assertIn("onclick=\"bumppr()\"", self.page_of(bn))
        st, _, d = self.req("GET", "/release/" + bn, self.as_login(OTHER))
        self.assertNotIn("onclick=\"bumppr()\"", d.decode(), "the form shows to a login that is not the maintainer's")
        self.assertIn(html_escape(desk.BUMP_WORDS["maintainer only"]), d.decode())
        st, j = self.bump_post(bn)
        self.assertEqual(st, 200, j)
        self.assertEqual((j["result"], j["branch"], j["next"]), ("opened", self.BUMP_BRANCH, "0.5.63"))
        subject = "NWP-20261224-16: bump the OTA marker to 0.5.63 after 0.5.62"
        posts = self.posts()
        self.assertEqual([c[1] for c in posts], ["/repos/owner/phone/contents", "/repos/owner/phone/pulls"])
        body = posts[0][2]
        self.assertEqual((body["branch"], body["new_branch"], body["message"]), ("main", self.BUMP_BRANCH, subject))
        files = {f["path"]: f for f in body["files"]}
        rel = "editions/endospore/canary-pass/" + v
        self.assertEqual(sorted(files), sorted([desk.MARKER_PATH, rel]))
        self.assertEqual((files[desk.MARKER_PATH]["operation"], files[desk.MARKER_PATH]["sha"]), ("update", blob))
        self.assertEqual(base64.b64decode(files[desk.MARKER_PATH]["content"]), b"0.5.63\n")
        self.assertEqual(files[rel]["operation"], "create")
        self.assertEqual(base64.b64decode(files[rel]["content"]), self.PASS_LINES.encode())
        pr = posts[1][2]
        self.assertEqual((pr["base"], pr["head"], pr["title"]), ("main", self.BUMP_BRANCH, subject))
        self.assertIn("It worked: " + self.SRC_LINE, pr["body"])
        self.assertIn("It worked: " + self.IMG_LINE, pr["body"])
        self.assertNotIn("Not run yet", pr["body"])
        for line in self.PASS_LINES.splitlines():
            self.assertIn("    " + line + "\n", pr["body"])
        self.assertIn("The worklog row is the assistant's (docs/release-desk.md §9.6 Q10).", pr["body"])
        self.assertIn("\n" + desk.BUMP_WORDS["why api"] + "\n", pr["body"])   # RF-002
        self.assertIn("Gitea contents API, not with a git push", desk.BUMP_WORDS["why api"])
        rec = self.bump_rec(bn)
        url = "https://git.example/owner/phone/pulls/1"
        self.assertEqual({k: rec[k] for k in ("result", "branch", "next", "url", "login", "pass")},
                         {"result": "opened", "branch": self.BUMP_BRANCH, "next": "0.5.63", "url": url,
                          "login": LOGIN, "pass": "removed"})
        self.assertTrue(rec["utc"])
        self.assertFalse(os.path.exists(self.pass_file), "the untracked pass file was left in the checkout")
        self.assertIn("<a href=\"%s\">" % url, self.page_of(bn))
        self.assertEqual([(l["action"], l["result"]) for l in self.log() if l["action"] == "bump"],
                         [("bump", "opened")])

    def test_bump_missing_push_half(self):
        bn, v = self.bump_fixture()
        desk.save_pub(bn, {"dry": {"result": "done", "images": {"clean": True, "ok": True, "line": "dry"}},
                           "push": {"result": "images push failed", "source": {"ok": True, "line": self.SRC_LINE},
                                    "images": {"ok": False, "line": "", "rc": 1}}})
        self.assertEqual(self.bump_post(bn)[0], 200)
        body = self.posts()[1][2]["body"]
        self.assertIn("It worked: " + self.SRC_LINE, body)
        self.assertIn("Not run yet: " + desk.BUMP_WORDS["images"], body)
        self.assertNotIn("Not run yet: " + desk.BUMP_WORDS["source"], body)
        rel = "editions/endospore/canary-pass/" + v
        os.unlink(desk.pub_path(bn))
        for whole in ({}, {"dry": {"result": "done", "source": {"ok": True, "line": "dry"}}}):
            desk.save_pub(bn, whole)
            body = desk.bump_body(bn, v, rel, self.PASS_LINES.encode())
            for half in ("source", "images"):
                self.assertIn("Not run yet: " + desk.BUMP_WORDS[half], body, whole)
            self.assertNotIn("It worked", body)

    def test_bump_maintainer_gate(self):
        os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
        old = desk.gitea_call
        desk.gitea_call = lambda *a: self.fail("the gate let a call through")
        self.addCleanup(setattr, desk, "gitea_call", old)
        path = "/api/release/%s/bump" % BN
        self.assert_refused_once(path, BN)

        class NoRead(object):
            def __getattr__(self, name):
                raise AssertionError("the gate read the body (%s)" % name)

        h = desk.Handler.__new__(desk.Handler)
        h.server, h.command, h.path, h.request_version = self.srv, "POST", path, "HTTP/1.1"
        h.requestline, h.client_address = "POST %s HTTP/1.1" % path, ("127.0.0.1", 0)
        h.headers = dict(self.as_login(OTHER), **{"Content-Length": "40"})
        h.rfile, h.wfile = NoRead(), io.BytesIO()
        h.do_POST()
        out = h.wfile.getvalue()
        self.assertEqual(out.split(b"\r\n", 1)[0].split(b" ")[1], b"403", out[:40])
        self.assertFalse(os.path.exists(self.state + "/results/%s/bump.json" % BN))

    def test_bump_bad_work_id(self):
        bn, v = self.bump_fixture()
        for bad in ("", "nwp-20261224-16", "NWP-2026122-16", "NWP-20261224-16\n", "NWP-20261224-16 x",
                    "../NWP-20261224-16", 2026122416, None):
            st, j = self.bump_post(bn, {"work_id": bad})
            self.assertEqual((st, j), (400, {"error": desk.BUMP_WORDS["bad request"]}), repr(bad))
        self.assertEqual(self.bump_post(bn, {"work_id": self.WID, "x": 1})[0], 400)
        self.assertEqual(self.gitea.calls, [])
        self.assertIsNone(self.bump_rec(bn))
        self.assertTrue(os.path.exists(self.pass_file))

    def test_bump_busy(self):
        bn, v = self.bump_fixture()
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertEqual(self.bump_post(bn), (409, {"error": "busy"}))
        finally:
            desk.CHILD_LOCK.release()
        self.assertEqual(self.gitea.calls, [])

    def test_bump_branch_reuse(self):
        bn, v = self.bump_fixture()
        rel = "editions/endospore/canary-pass/" + v
        self.gitea.branches[self.BUMP_BRANCH] = {desk.MARKER_PATH: b"0.5.63\n", rel: self.PASS_LINES.encode()}
        st, j = self.bump_post(bn)
        self.assertEqual((st, j["result"]), (200, "opened"), j)
        self.assertEqual([c[1] for c in self.posts()], ["/repos/owner/phone/pulls"], "a second commit was made")

    def test_bump_branch_conflict(self):
        bn, v = self.bump_fixture()
        rel = "editions/endospore/canary-pass/" + v
        for other in ({desk.MARKER_PATH: b"0.5.64\n", rel: self.PASS_LINES.encode()},
                      {desk.MARKER_PATH: b"0.5.63\n", rel: b"canary husky\n"},
                      {desk.MARKER_PATH: b"0.5.63\n"}):
            self.gitea.branches[self.BUMP_BRANCH] = other
            self.gitea.calls = []
            st, j = self.bump_post(bn)
            self.assertEqual((st, j["result"], j["reason"]),
                             (409, "refused", "a branch of that name holds other content"))
            self.assertEqual(self.posts(), [], "the Desk wrote over a branch of other content")
            self.assertEqual(self.gitea.branches[self.BUMP_BRANCH], other)
            self.assertTrue(os.path.exists(self.pass_file))
            self.assertEqual(self.bump_rec(bn)["result"], "refused")
        self.assertIn("a branch of that name holds other content", self.page_of(bn))

    def test_bump_pr_reuse(self):
        bn, v = self.bump_fixture()
        rel = "editions/endospore/canary-pass/" + v
        self.gitea.branches[self.BUMP_BRANCH] = {desk.MARKER_PATH: b"0.5.63\n", rel: self.PASS_LINES.encode()}
        url = "https://git.example/owner/phone/pulls/7"
        self.gitea.prs = [{"number": 3, "state": "open", "html_url": "https://git.example/owner/phone/pulls/3",
                           "head": {"ref": self.BUMP_BRANCH}, "base": {"ref": "release"}},
                          {"number": 7, "state": "open", "html_url": url, "head": {"ref": self.BUMP_BRANCH},
                           "base": {"ref": "main"}}]
        st, j = self.bump_post(bn)
        self.assertEqual((st, j["result"], j["url"]), (200, "reused", url), j)
        self.assertEqual(self.posts(), [], "a second PR was opened")
        self.assertFalse(os.path.exists(self.pass_file))
        # an address off the API's origin is not recorded
        self.gitea.prs[1]["html_url"] = "https://evil.example/owner/phone/pulls/7"
        write(self.pass_file, self.PASS_LINES)
        st, j = self.bump_post(bn)
        self.assertEqual((st, j["result"], "url" in j), (200, "reused", False), j)
        self.assertEqual(self.bump_rec(bn)["url"], "")
        self.assertIn(html_escape(desk.BUMP_WORDS["no link"]), self.page_of(bn))
        for bad in ("http://git.example/x", "https://git.example:444/x", "https://u@git.example/x", "javascript:x",
                    "https://git.example/a b", None):
            self.assertFalse(desk.pr_url_ok(bad, self.GITEA_API), bad)
        self.assertTrue(desk.pr_url_ok(url, self.GITEA_API))

    def test_bump_already_bumped(self):
        bn, v = self.bump_fixture()
        self.main_marker("0.5.63")
        st, j = self.bump_post(bn)
        self.assertEqual((st, j["result"], j["reason"]), (200, "already bumped", "already bumped: 0.5.63"), j)
        self.assertEqual(self.gitea.calls, [])
        self.assertTrue(os.path.exists(self.pass_file))
        self.main_marker("0.5.61")
        st, j = self.bump_post(bn)
        self.assertEqual((st, j["reason"]), (409, desk.BUMP_WORDS["lower"] % ("0.5.61", v)), j)
        self.assertEqual(self.gitea.calls, [])

    def test_bump_tracked_pass(self):
        bn, v = self.bump_fixture()
        self.git("add", self.pass_file)
        self.git("commit", "-q", "-m", "pass")
        st, j = self.bump_post(bn)
        self.assertEqual((st, j["result"]), (200, "opened"), j)
        self.assertEqual(read(self.pass_file), self.PASS_LINES, "a tracked pass file was touched")
        self.assertEqual(self.bump_rec(bn)["pass"], "kept")
        self.assertEqual(self.git("status", "--porcelain", "--", self.pass_file), "")

    def test_bump_settings_required(self):
        bn, v = self.bump_fixture()
        for k, bad in (("NOWHERE_DESK_GITEA_API", "http://git.example/api/v1"),
                       ("NOWHERE_DESK_GITEA_API", "https://git.example/api/v2"),
                       ("NOWHERE_DESK_GITEA_API", "https://user@git.example/api/v1"),
                       ("NOWHERE_DESK_GITEA_REPO", "owner/../x"), ("NOWHERE_DESK_GITEA_REPO", "owner"),
                       ("NOWHERE_DESK_GITEA_TOKEN", ""), ("NOWHERE_DESK_GITEA_TOKEN", "a b")):
            good = os.environ[k]
            os.environ[k] = bad
            st, j = self.bump_post(bn)
            os.environ[k] = good
            self.assertEqual((st, j["reason"]), (409, desk.BUMP_WORDS["settings"]), (k, bad))
        self.assertEqual(self.gitea.calls, [])

    def test_bump_token_absent(self):
        bn, v = self.bump_fixture()
        tok = self.GITEA_TOKEN
        seen, real = [], subprocess.run

        def spy(*a, **k):
            seen.append((list(a[0] if a else k["args"]), k.get("env")))
            return real(*a, **k)

        subprocess.run = spy
        try:
            st, j = self.bump_post(bn)
        finally:
            subprocess.run = real
        self.assertEqual((st, j["result"]), (200, "opened"), j)
        self.assertGreaterEqual(len(seen), 4, "the spy saw no git child")
        for argv, env in seen:
            self.assertIsNotNone(env, "a child inherits the Desk's whole environment: %s" % argv)
            self.assertFalse(desk.GITEA_TOKEN_NAME in env, "the token's name reached %s" % argv)
            self.assertFalse(tok in " ".join(env.values()), "the token reached %s" % argv)
            self.assertNotIn(tok, " ".join(argv))
        self.assertNotIn(desk.GITEA_TOKEN_NAME, desk.child_env())
        self.assertNotIn(tok, json.dumps(self.gitea.calls))
        self.page_of(bn)
        for top, _, names in os.walk(self.state):
            for f in names:
                self.assertNotIn(tok.encode(), read(os.path.join(top, f), "rb"), "the token is in " + f)
        for d in self.replies:
            self.assertNotIn(tok.encode(), d)

    def test_bump_gitea_transport(self):
        seen = []

        class H(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def answer(self):
                n = int(self.headers.get("Content-Length") or 0)
                seen.append((self.command, self.path, self.headers.get("Authorization"),
                             self.headers.get("Content-Type"), self.rfile.read(n) if n else b""))
                if self.path.endswith("/redir"):
                    self.send_response(302)
                    self.send_header("Location", "/api/v1/second")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                body = b'{"ok": true}'
                self.send_response(201 if self.command == "POST" else 200)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            do_GET = do_POST = answer

        srv = http.server.HTTPServer(("127.0.0.1", 0), H)
        t = threading.Thread(target=srv.serve_forever, args=(0.05,), daemon=True)
        t.start()
        try:
            os.environ.update({"NOWHERE_DESK_GITEA_API": "http://127.0.0.1:%d/api/v1" % srv.server_address[1],
                               "NOWHERE_DESK_GITEA_REPO": self.GITEA_REPO,
                               "NOWHERE_DESK_GITEA_TOKEN": self.GITEA_TOKEN})
            self.assertEqual(desk.gitea_call("GET", "/repos/owner/phone/branches/b", None), (200, {"ok": True}))
            self.assertEqual(desk.gitea_call("POST", "/repos/owner/phone/pulls", {"a": 1}), (201, {"ok": True}))
            self.assertEqual(desk.gitea_call("GET", "/redir", None)[0], 302)
            self.assertEqual([s[:3] for s in seen], [
                ("GET", "/api/v1/repos/owner/phone/branches/b", "token " + self.GITEA_TOKEN),
                ("POST", "/api/v1/repos/owner/phone/pulls", "token " + self.GITEA_TOKEN),
                ("GET", "/api/v1/redir", "token " + self.GITEA_TOKEN)], "a redirect was followed")
            self.assertEqual(seen[1][3:], ("application/json", b'{"a": 1}'))
            with self.assertRaises(desk.Refused):
                desk.gitea_call("GET", "/../x", None)
            os.environ["NOWHERE_DESK_GITEA_API"] = "http://example.invalid:%d/api/v1" % srv.server_address[1]
            with self.assertRaises(desk.Refused):
                desk.gitea_call("GET", "/x", None)
            self.assertEqual(len(seen), 3)
        finally:
            srv.shutdown()
            srv.server_close()
            t.join(10)

    # ---- the suggested work ID (NWP-20270107-05) ----
    SUG_DAY = "20261224"

    def sug_fixture(self):
        """bump_fixture, a worklog.md on origin/main with no ID of SUG_DAY, and the Desk's clock on SUG_DAY."""
        bn, v = self.bump_fixture()
        old = desk.utc_now
        desk.utc_now = lambda: "2026-12-24T23:59:59Z"
        self.addCleanup(setattr, desk, "utc_now", old)
        self.sug_worklog("")
        return bn, v

    def sug_worklog(self, text):
        """origin/main's worklog.md becomes a heading and text, in a commit of its own whose subject names no ID."""
        write(self.repo + "/worklog.md", "# Work log\n%s\n" % text)
        self.git("add", "worklog.md")
        self.git("commit", "-q", "--allow-empty", "-m", "the worklog")
        self.git("push", "-q", "-f", "origin", "HEAD:main")

    @contextlib.contextmanager
    def sug_branch(self, name, subject="a change"):
        """While it runs, the remote has branch name, one commit ahead of main with that subject."""
        c = self.git("commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", subject)
        self.git("push", "-q", "origin", "%s:refs/heads/%s" % (c, name))
        try:
            yield
        finally:
            self.git("push", "-q", "origin", "--delete", name)

    def suggest(self, bn, login=LOGIN):
        st, _, d = self.req("POST", "/api/release/%s/bump/suggest" % bn, self.as_login(login))
        self.replies.append(d)
        return st, json.loads(d)

    def assert_suggests(self, bn, nn, why):
        self.assertEqual(self.suggest(bn), (200, {"work_id": "NWP-%s-%s" % (self.SUG_DAY, nn)}), why)

    def test_bump_suggest_next_free(self):
        bn, v = self.sug_fixture()
        d = self.SUG_DAY
        self.assert_suggests(bn, "01", "nothing is taken today")
        with self.sug_branch("nwp-%s-04-a-topic" % d):
            self.assert_suggests(bn, "05", "an ID in a branch name only")
        for subject in ("NWP-%s-06: a change" % d, "Merge 'nwp-%s-06-a-topic'" % d):
            with self.sug_branch("topic", subject):
                self.assert_suggests(bn, "07", "an ID in a commit subject only: " + subject)
        for text in ("| NWP-%s-08 | a row |" % d, "nwp-%s-08" % d, "_NWP-%s-08_" % d):
            self.sug_worklog(text)
            self.assert_suggests(bn, "09", "an ID in the worklog only: " + text)
        # all three sources, the highest in each in turn; 01 to 10 stay a gap
        for w, c, b in ((11, 12, 14), (11, 14, 12), (14, 12, 11)):
            self.sug_worklog("NWP-%s-%02d" % (d, w))
            with self.sug_branch("nwp-%s-%02d-x" % (d, b), "NWP-%s-%02d: x" % (d, c)):
                self.assert_suggests(bn, "15", (w, c, b))
        self.sug_worklog("NWP-20261223-31 NWP-20261225-32 NWC-%s-33 NWP-%s-340 XNWP-%s-35 NWP-%s-36a 1NWP-%s-37"
                         % ((d,) * 5))
        with self.sug_branch("nwp-20261223-41-x", "NWC-%s-42: x, NWP-%s-430" % (d, d)):
            self.assert_suggests(bn, "01", "an ID that is not one of today's counted")
        self.sug_worklog("NWP-%s-98" % d)
        self.assert_suggests(bn, "99", "98 is taken")
        self.sug_worklog("NWP-%s-99" % d)
        self.assertEqual(self.suggest(bn), (409, {"error": desk.BUMP_WORDS["suggest none"]}))
        self.assertEqual([l["result"] for l in self.log() if l["action"] == "bump-suggest"][-2:],
                         ["suggested", "refused"])

    def test_bump_suggest_failed_read(self):
        bn, v = self.sug_fixture()
        self.assert_suggests(bn, "01", "every read answers")
        words = (409, {"error": "The Desk could not read the work IDs in use. Type the work ID."})
        real = desk.git_out
        self.addCleanup(setattr, desk, "git_out", real)
        sha = "a" * 40
        for verb, answer in (("fetch", None), ("show", None), ("log", None), ("ls-remote", None),
                             ("show", "\n"), ("log", "\n"), ("ls-remote", ""),
                             ("ls-remote", "%s\trefs/heads/topic\n" % sha),
                             ("ls-remote", "%s\trefs/heads/x/refs/heads/main\n%s\trefs/heads/main2\n" % (sha, sha))):
            hit = []

            def fake(*args):
                if args[0] == verb:
                    hit.append(args)
                    return answer
                return real(*args)

            desk.git_out = fake
            self.assertEqual(self.suggest(bn), words, (verb, answer))
            self.assertEqual(len(hit), 1, (verb, answer))
        desk.git_out = real
        self.git("remote", "set-url", "origin", self.fix + "/no-such.git")
        self.assertEqual(self.suggest(bn), words, "a remote that does not answer")

        def broken(*args):
            raise RuntimeError("a private word")

        desk.git_out = broken
        self.assertEqual(self.suggest(bn), words)
        # step 10's own refusal keeps its words
        os.unlink(self.state + "/results/%s/public-lynx.json" % bn)
        self.assertEqual(self.suggest(bn), (409, {"error": desk.PUB_WORDS["public"] % "lynx"}))

    def test_bump_suggest_gate(self):
        bn, v = self.sug_fixture()
        path = "/api/release/%s/bump/suggest" % bn
        seen, real = [], subprocess.run

        def spy(*a, **k):
            seen.append((list(a[0] if a else k["args"]), k.get("env")))
            return real(*a, **k)

        subprocess.run = spy
        try:
            self.assert_refused_once(path, bn)
            os.environ.pop("NOWHERE_DESK_MAINTAINER")
            self.assert_refused_once(path, bn, LOGIN)
            os.environ["NOWHERE_DESK_MAINTAINER"] = LOGIN
            self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
            try:
                self.assertEqual(self.suggest(bn), (409, {"error": "busy"}))
            finally:
                desk.CHILD_LOCK.release()
            self.assertEqual(self.suggest("2020010100"), (404, {"error": "unknown release"}))
            self.assertEqual(seen, [], "a refused request started a child")
            self.assert_suggests(bn, "01", "the maintainer")
        finally:
            subprocess.run = real
        self.assertFalse(desk.CHILD_LOCK.locked())
        self.assertGreaterEqual(len(seen), 4, "the spy saw no git child")
        for argv, env in seen:
            self.assertIsNotNone(env, "a child inherits the Desk's whole environment: %s" % argv)
            self.assertNotIn(desk.GITEA_TOKEN_NAME, env)
            self.assertFalse(self.GITEA_TOKEN in " ".join(list(env.values()) + argv), "the token reached a child")
        self.assertEqual(self.gitea.calls, [])
        self.assertIsNone(self.bump_rec(bn))
        self.assertEqual([(l["login"], l["bn"], l["result"]) for l in self.log() if l["action"] == "bump-suggest"],
                         [(LOGIN, bn, "busy"), (LOGIN, bn, "suggested")])

    def sug_input(self, page):
        """The work ID field's attributes in a release page, as the browser reads them."""
        import html.parser
        got = []

        class P(html.parser.HTMLParser):
            def handle_starttag(self, tag, attrs):
                if tag == "input" and dict(attrs).get("id") == "wid":
                    got.append(dict(attrs))

        P().feed(page)
        self.assertEqual(len(got), 1)
        return got[0]

    def test_bump_suggest_names_are_the_prs(self):
        bn, v = self.sug_fixture()
        page = self.page_of(bn)
        f = self.sug_input(page)
        self.assertIn("onclick=\"wsuggest()\">Suggest a work ID</button>", page)
        self.assertIn("Branch: <span id=w-branch></span>", page)
        self.assertIn("PR title: <span id=w-title></span>", page)
        wid = self.suggest(bn)[1]["work_id"]
        self.assertEqual(self.bump_post(bn, {"work_id": wid})[0], 200)
        commit, pr = [c[2] for c in self.posts()]
        self.assertEqual((wid.lower() + f["data-branch"], wid + f["data-title"]), (pr["head"], pr["title"]))
        self.assertEqual((commit["new_branch"], commit["message"]), (pr["head"], pr["title"]))
        self.assertEqual((pr["head"], pr["title"]), ("nwp-20261224-01-ota-marker-0.5.63",
                                                     "NWP-20261224-01: bump the OTA marker to 0.5.63 after 0.5.62"))
        self.assertEqual(desk.bump_names("NWP-20261224-01", "1.2.9")[0], "1.2.10")

    def test_bump_suggest_asks_by_itself(self):
        bn, v = self.sug_fixture()
        done = {"push": {"result": "published"}}
        bump = self.state + "/results/%s/bump.json" % bn

        def asks():
            return "data-ask" in self.sug_input(self.page_of(bn))

        desk.save_pub(bn, done)
        self.assertTrue(asks())
        for other in ({}, {"dry": {"result": "published"}}, {"push": {"result": "images push failed"}},
                      {"push": {"result": "refused"}}):
            desk.save_pub(bn, other)
            self.assertFalse(asks(), other)
        desk.save_pub(bn, done)
        for result, want in (("opened", False), ("reused", False), ("already bumped", False), ("refused", True)):
            write(bump, json.dumps({"result": result}))
            self.assertIs(asks(), want, result)
        os.unlink(bump)
        self.assertTrue(desk.CHILD_LOCK.acquire(blocking=False))
        try:
            self.assertFalse(asks(), "the page asks while a child runs")
        finally:
            desk.CHILD_LOCK.release()
        self.assertTrue(asks())
        st, _, d = self.req("GET", "/release/" + bn, self.as_login(OTHER))
        self.assertEqual(st, 200)
        for word in ("id=wid", "data-ask", "onclick=\"wsuggest()\""):
            self.assertNotIn(word, d.decode(), "the form shows to a login that is not the maintainer's")

    @unittest.skipUnless(shutil.which("node"), "no node: test_bump_suggest_names_are_the_prs pins the form's tails")
    def test_bump_suggest_in_the_page(self):
        # Runs the page's own SCRIPT in node with a stub DOM: the form's real attributes, W set after SCRIPT as page()
        # does, and a stub fetch whose answer comes when the case calls answer().
        bn, v = self.sug_fixture()
        attrs = self.sug_input(self.page_of(bn))
        tails = {"branch": attrs["data-branch"], "title": attrs["data-title"]}
        harness = """
var C=%s;var E={};function el(id){if(!E[id])E[id]={id:id,value:'',textContent:'',on:{},
addEventListener:function(n,f){this.on[n]=f;}};return E[id];}
var form=[{disabled:false},{disabled:false}];var other={disabled:false};var sent=[];var reloads=0;var answer=null;
var document={getElementById:function(i){return ['wid','w-branch','w-title','msg'].indexOf(i)<0?null:el(i);},
querySelectorAll:function(s){return s=='#bumpf button'?form:form.concat([other]);}};
var location={pathname:'/release/1',reload:function(){reloads++;}};
function fetch(u,o){sent.push([o.method,u]);return new Promise(function(ok,no){answer=function(a){
if(a===null)no(new TypeError('lost'));else ok({status:a[0],json:function(){return Promise.resolve(a[1]);}});};});}
el('wid').dataset=C.data;el('wid').value=C.start;
%s
var W=%s;
function tick(n,f){if(n==0){f();return;}setImmediate(function(){tick(n-1,f);});}
function shot(){return {value:el('wid').value,branch:el('w-branch').textContent,title:el('w-title').textContent,
msg:el('msg').textContent,form:form.map(function(b){return b.disabled;}),other:other.disabled,sent:sent.length};}
function type(t){el('wid').value=t;el('wid').on.input();}
var out=[shot()];if(C.press)wsuggest();out.push(shot());
if(C.typed!==null)type(C.typed);if(answer)answer(C.answer);
tick(10,function(){out.push(shot());if(C.edit!==null){type(C.edit);out.push(shot());}
process.stdout.write(JSON.stringify({out:out,sent:sent,reloads:reloads}));});
"""

        def run(answer, start="", ask=False, press=True, typed=None, edit=None):
            case = {"data": dict(tails, **({"ask": ""} if ask else {})), "start": start, "press": press,
                    "typed": typed, "answer": answer, "edit": edit}
            text = harness % (json.dumps(case), desk.SCRIPT, json.dumps(desk.DESK_WORDS))
            p = subprocess.run(["node", "-"], input=text.encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               timeout=30)
            self.assertEqual(p.returncode, 0, p.stderr.decode())
            j = json.loads(p.stdout)
            self.assertEqual(j["reloads"], 0, "the suggestion reloaded the page")
            for s in j["out"]:
                self.assertFalse(s["other"], "a button outside the form was disabled")
            self.assertEqual(j["out"][2]["form"], [False, False], "the form's buttons stay disabled")
            return j

        def lines(wid):
            return wid.lower() + tails["branch"], wid + tails["title"]

        def got(s):
            return s["value"], (s["branch"], s["title"]), s["msg"]

        a, b = "NWP-20261224-07", "NWP-20261224-31"
        good = [200, {"work_id": a}]
        j = run(good, edit=b)
        self.assertEqual(j["sent"], [["POST", "/api/release/1/bump/suggest"]])
        self.assertEqual(j["out"][1]["form"], [True, True])
        self.assertEqual(got(j["out"][2]), (a, lines(a), ""))
        self.assertEqual(got(j["out"][3]), (b, lines(b), ""), "the lines do not follow an edit")
        for bad in ("", "NWP-20261224-3", "NWP-20261224-311", "nwp-20261224-31", "x " + b):
            self.assertEqual(got(run(good, edit=bad)["out"][3]), (bad, ("", ""), ""), bad)
        # a typed field is kept, whether it was typed before the press or while the request ran
        self.assertEqual(got(run(good, start=b)["out"][2]), (b, lines(b), ""))
        self.assertEqual(got(run(good, typed=b)["out"][2]), (b, lines(b), ""))
        # a refusal's words; the busy word is the page's; an answer that is lost
        none = desk.BUMP_WORDS["suggest none"]
        for answer, words in (([409, {"error": none}], none), ([409, {"error": "busy"}], desk.DESK_WORDS["busy"]),
                              (None, desk.DESK_WORDS["suggest read"])):
            self.assertEqual(got(run(answer)["out"][2]), ("", ("", ""), words))
        # by itself as the page loads, once, only with data-ask
        j = run(good, ask=True, press=False)
        self.assertEqual((j["out"][0]["sent"], len(j["sent"]), j["out"][2]["value"]), (1, 1, a))
        self.assertEqual(run(good, press=False)["sent"], [])

    def test_state_stays_in_the_temp_root(self):
        """NWP-20261227-18: a signing session's last writes (sign.json, its log line) land before the worker lets go
        of CHILD_LOCK, so nothing it writes outlives the test's environment. Restore the sentinels as tearDown does,
        join the session's threads, and nothing may appear at the sentinel state path or in the sentinel HOME."""
        self.srv.private = True
        self.ready()
        before = set(threading.enumerate())
        st, j = self.sign()
        self.assertEqual((st, j), (202, {"result": "started"}))
        self.wait_session()
        workers = [t for t in threading.enumerate() if t not in before]
        restore_base_env()
        self.assertEqual(join_threads(workers), [], "a Desk worker still runs %d s after its session" % START_WAIT)
        self.assertFalse(os.path.lexists(SENTINEL_STATE), "Desk state written after the test restored its env")
        self.assertEqual(os.listdir(SENTINEL_HOME), [])


class JudgeOrderTest(unittest.TestCase):
    """NWP-20261227-18: judge_in_order and the MUTJOBS reader. No Desk, no server, no copy."""

    def run_judges(self, items, judge, jobs):
        out = []
        bad = judge_in_order(items, judge, jobs, out.append)
        return bad, out

    def test_verdicts_print_in_declaration_order(self):
        names = ["m%d" % i for i in range(6)]
        done = []
        lock = threading.Lock()
        gates = {n: threading.Event() for n in names}
        gates[names[-1]].set()

        def judge(name):
            # each judge waits for the one declared after it, so they finish in reverse, whatever the load
            self.assertTrue(gates[name].wait(START_WAIT))
            time.sleep(0.01 * (6 - names.index(name)))
            with lock:
                done.append(name)
            i = names.index(name)
            if i:
                gates[names[i - 1]].set()
            return "convicted: %s" % name, True

        bad, out = self.run_judges(names, judge, 6)
        self.assertEqual(done, names[::-1])
        self.assertEqual((bad, out), (0, ["convicted: %s" % n for n in names]))

    def test_at_most_jobs_at_once(self):
        lock = threading.Lock()
        live, peak = [0], [0]

        def judge(name):
            with lock:
                live[0] += 1
                peak[0] = max(peak[0], live[0])
            time.sleep(0.05)
            with lock:
                live[0] -= 1
            return "convicted: %s" % name, True

        bad, out = self.run_judges(["m%d" % i for i in range(9)], judge, 3)
        self.assertEqual((bad, len(out)), (0, 9))
        self.assertEqual(peak[0], 3)

    def test_jobs_one_runs_one_after_another(self):
        events = []

        def judge(name):
            events.append(("start", name))
            time.sleep(0.02)
            events.append(("end", name))
            return "convicted: %s" % name, True

        names = ["m%d" % i for i in range(4)]
        bad, out = self.run_judges(names, judge, 1)
        self.assertEqual(events, [(e, n) for n in names for e in ("start", "end")])
        self.assertEqual((bad, out), (0, ["convicted: %s" % n for n in names]))

    def test_a_judge_that_leaves_no_verdict_is_a_failure(self):
        def judge(name):
            if name == "raises":
                raise RuntimeError("the judge broke")
            if name == "nothing":
                return None
            if name == "empty":
                return "", True
            if name == "blank":
                return " \n", True
            return "convicted: %s" % name, True

        bad, out = self.run_judges(["a", "raises", "nothing", "empty", "blank", "b"], judge, 2)
        self.assertEqual(out, ["convicted: a", "FAILED: mutant raises: the judge left no verdict",
                               "FAILED: mutant nothing: the judge left no verdict",
                               "FAILED: mutant empty: the judge left no verdict",
                               "FAILED: mutant blank: the judge left no verdict", "convicted: b"])
        self.assertEqual(bad, 4)

    def test_a_terminated_run_leaves_no_temp_root(self):
        # The run is stopped as `timeout` stops it: SIGTERM while a copy runs. Its temp root and the copy must go.
        d = tempfile.mkdtemp()
        tmp = os.path.join(d, "tmp")
        os.mkdir(tmp)
        pidfile = os.path.join(d, "copy.pid")
        sleeper = os.path.join(d, "sleeper.py")
        write(sleeper, "import os, time\nopen(%r, 'w').write(str(os.getpid()))\ntime.sleep(%d)\n"
              % (pidfile, START_WAIT))
        driver = os.path.join(d, "driver.py")
        write(driver, "import importlib.util, sys\n"
              "spec = importlib.util.spec_from_file_location('suite', %r)\n"
              "m = importlib.util.module_from_spec(spec)\nspec.loader.exec_module(m)\n"
              "m.mutate = lambda: m.run_copy(m.DESK_PATH, %r)[0] or 0\n"
              "sys.argv = ['suite', '--mutate']\nsys.exit(m.main())\n" % (os.path.abspath(__file__), sleeper))
        env = dict(os.environ, TMPDIR=tmp, RELEASE_DESK_PATH=DESK_PATH, RELEASE_DESK_REPO_ROOT=REPO_ROOT)
        p = subprocess.Popen([sys.executable, driver], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             start_new_session=True)
        try:
            deadline = time.monotonic() + START_WAIT
            while not os.path.exists(pidfile) or not read(pidfile):
                self.assertIsNone(p.poll(), "the driver ended before its copy started")
                self.assertLess(time.monotonic(), deadline, "the copy never started")
                time.sleep(0.05)
            copy = int(read(pidfile))
            p.send_signal(signal.SIGTERM)
            out, _ = p.communicate(timeout=START_WAIT)
        finally:
            if p.poll() is None:
                os.killpg(p.pid, signal.SIGKILL)
                p.communicate()
        self.assertEqual(p.returncode, 128 + signal.SIGTERM, out.decode("utf-8", "replace"))
        self.assertEqual(os.listdir(tmp), [])
        deadline = time.monotonic() + START_WAIT
        while True:
            try:
                os.kill(copy, 0)
            except ProcessLookupError:
                break
            self.assertLess(time.monotonic(), deadline, "the copy outlived the terminated run")
            time.sleep(0.05)

    def test_a_survivor_is_a_failure(self):
        bad, out = self.run_judges(["a"], lambda n: ("FAILED: mutant %r survived" % n, False), 1)
        self.assertEqual((bad, out), (1, ["FAILED: mutant 'a' survived"]))

    def test_a_slow_conviction_fails_the_pass(self):
        # NWP-20270106-08: over half the limit AND over SLOW_FACTOR baselines; exactly at a bound is not slow.
        # NWP-20261224-66: AND over SLOW_PEER medians, the load the copies of one pass share.
        for secs, baseline, median, slow in ((151, 35, 40, True), (150, 35, 40, False), (151, 60, 40, False),
                                             (240, 60, 40, False), (241, 60, 40, True), (263, 45, 50, True),
                                             (209, 49, 161, False), (200, 45, 100, False), (201, 45, 100, True)):
            self.assertIs(slow_conviction(secs, baseline, median), slow, (secs, baseline, median))
        self.assertEqual(slow_lines([("B", 263), ("A", 200), ("C", 50), ("D", 48), ("E", 52)], 45),
                         ["FAILED: %s was convicted in %d s, more than half the 300 s limit (baseline 45 s, median copy "
                          "52 s): bound the wait its copy runs out" % c for c in (("A", 200), ("B", 263))])
        self.assertEqual(slow_lines([("A", 209), ("B", 161), ("C", 150)], 49), [])
        self.assertEqual(slow_lines([], 49), [])
        real = globals()["run_copy"]
        self.addCleanup(globals().__setitem__, "run_copy", real)

        def verdict(rc, out, secs):
            took = []
            globals()["run_copy"] = lambda path, suite, env: (rc, out)
            clock = iter([1000.0, 1000.0 + secs]).__next__
            return copy_judge("Z9 a copy", "/nowhere", "test_z", took=took, clock=clock)(), took

        failed = "FAIL: test_z (suite.DeskTest)"
        self.assertEqual(verdict(1, failed, 151),
                         (("convicted: Z9 a copy (by test_z, 151 s)", True), [("Z9 a copy", 151.0)]))
        self.assertEqual(verdict(None, "", 300), (("FAILED: Z9 a copy hung past 300 s", False), []))
        self.assertEqual(verdict(0, "OK", 200),
                         (("FAILED: mutant 'Z9 a copy' survived (test_z did not fail, 200 s)\nOK", False), []))

    def test_a_slow_conviction_is_counted_and_printed(self):
        real = globals()["slow_lines"]
        self.addCleanup(globals().__setitem__, "slow_lines", real)
        globals()["slow_lines"] = lambda took, baseline: ["FAILED: %s %d %d" % (n, s, baseline) for n, s in took]
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(report_slow([("A", 7), ("B", 8)], 5), 2)
        self.assertEqual(out.getvalue(), "FAILED: A 7 5\nFAILED: B 8 5\n")

    def test_mutjobs(self):
        for v in ("", "0", "01", "x", "-1", "+2", " 2", "2 ", "1.0", "\u0663"):
            self.assertEqual(mutjobs({"MUTJOBS": v}), (None, "MUTJOBS must be a positive integer, not '%s'" % v), v)
        self.assertEqual(mutjobs({}), (1, None))
        self.assertEqual(mutjobs({"MUTJOBS": "1"}), (1, None))
        self.assertEqual(mutjobs({"MUTJOBS": "8"}), (8, None))
        self.assertEqual(mutjobs({"MUTJOBS": "16"}), (16, None))


# NWP-20261227-18: the leak's shape. The sign worker lets go of CHILD_LOCK, so the test's wait_session returns and the
# test restores its environment, and only then writes its record and its log line. S1 runs against this copy too.
SIGN_LATE_WRITE = "the sign worker writes after releasing CHILD_LOCK"
SIGN_LATE_OLD = ('            save_sign(bn, st)\n            log_action(login, "sign", bn, ",".join(devs), logged or st["result"])\n'
                 '        finally:\n            ACTIVE_BN = None\n            CHILD_LOCK.release()\n')
SIGN_LATE_NEW = ('            ACTIVE_BN = None\n            CHILD_LOCK.release()\n            time.sleep(1)\n'
                 '            save_sign(bn, st)\n            log_action(login, "sign", bn, ",".join(devs), logged or st["result"])\n'
                 '        finally:\n            pass\n')


MUTANTS = [
    ("dl URL refused", "elif dl_url_ok(dev, path):", "elif False:", "test_public_dl_url_is_headed_directly"),
    ("dl URL behind the storefront base", "        img = path\n", "        img = base + path\n",
     "test_public_dl_url_is_headed_directly"),
    ("dl URL NOWHERE_DL_BASE ignored", "m.group(1) in (DL_HOST_DEFAULT, dl_host())", "m.group(1) == DL_HOST_DEFAULT",
     "test_public_dl_url_is_headed_directly"),
    ("dl URL any host", "m.group(1) in (DL_HOST_DEFAULT, dl_host())", "True",
     "test_public_dl_url_outside_its_device_is_never_fetched"),
    ("dl URL any device", "\n            and m.group(2) == dev and m.group(3) == dev)", ")",
     "test_public_dl_url_outside_its_device_is_never_fetched"),
    ("dl URL with a query", "m = DL_URL_RE.fullmatch(url)", "m = DL_URL_RE.match(url)",
     "test_public_dl_url_outside_its_device_is_never_fetched"),
    ("storefront path refused", "    if image_path_ok(dev, path):\n        img = base + path",
     "    if False:\n        img = base + path", "test_public_image_url_outside_the_path_is_never_fetched"),
    ("login check removed", "if not LOGIN_RE.fullmatch(self.login()):", "if False:",
     "test_no_login_header_is_403"),
    ("Host check removed", "if host != self.server.name and not loopback:", "if False:",
     "test_wrong_host_is_403"),
    ("Origin check removed", 'if self.headers.get("Origin") != self.own_origin(host):', "if False:",
     "test_cross_origin_post_to_preflight_is_403"),
    ("CORS *", 'self.send_header("Access-Control-Allow-Origin", "null")',
     'self.send_header("Access-Control-Allow-Origin", "*")', "test_cors_null_on_two_routes_and_absent_elsewhere"),
    ("NWP-20261220-27 freshness check skipped in check_agent",
     '    if fresh != "fresh":\n        raise Refused("agent stale"', '    if False:\n        raise Refused("agent stale"',
     "test_stale_go_agent_refuses"),
    ("NWP-20261220-27 check-agent-fresh exit 2 read as fresh", "    if rc == 0:\n        return \"fresh\"",
     "    if rc in (0, 2):\n        return \"fresh\"", "test_unknown_agent_refuses"),
    ("NWP-20261220-27 check-agent-fresh exit 1 read as fresh", "    if rc == 0:\n        return \"fresh\"",
     "    if rc in (0, 1):\n        return \"fresh\"", "test_stale_sum_agent_refuses"),
    ("NWP-20261220-27 preflight agent line appended, ready left alone",
     '    if fresh != "fresh":\n        res["ready"] = False', '    if False:\n        res["ready"] = False',
     "test_preflight_stale_agent"),
    ("agent check skipped", "    if rc != 0:\n        raise Refused(\"signature does not pass",
     "    if False:\n        raise Refused(\"signature does not pass", "test_agent_refusal_writes_nothing"),
    ("webfactory check skipped", "ok = os.stat(p).st_size == size and file_sha256(p) == sha", "ok = True",
     "test_webfactory_size_mismatch_is_refused"),
    ("handout hash skipped", "if data is None or hashlib.sha256(data).hexdigest() != want:", "if False:",
     "test_manifest_changed_after_handout_is_refused"),
    ("final check against the mutable handout", "if read_manifest(bn, dev) != data:",
     "if check_handout(bn, dev, read_manifest(bn, dev)):",
     "test_manifest_replaced_and_handed_out_during_the_agent_check_is_refused"),
    ("ready from rc alone", 'ready = rc == 0 and readable and last == "PASS" and not fail', "ready = rc == 0",
     "test_rc0_with_one_fail_line_is_not_ready"),
    ("existing .sig overwritten", 'raise Refused("a different signature is already placed")', "pass",
     "test_different_existing_sig_is_refused"),
    ("lock removed", "if not CHILD_LOCK.acquire(blocking=False):\n            log_action(login, m.group(2)",
     "if CHILD_LOCK.acquire(blocking=False) and False:\n            log_action(login, m.group(2)",
     "test_second_child_is_409"),
    ("download skips the handout", 'record_handout(login, bn, dev, data, "downloaded")', "pass",
     "test_page_download_then_dropped_sig_is_placed"),
    ("--preflight-only dropped", '"--preflight-only", bn,', "bn,", "test_preflight_all_ok_is_ready"),
    ("ota-mandatory argument dropped", "dev, version, mand], stdin", "dev, version], stdin",
     "test_good_sig_is_placed_with_ota_mandatory_path"),
    ("verify FAIL line ignored", 'bad = b is None or any(x.startswith("    FAIL  ") for x in b)', "bad = b is None",
     "test_verify_parse_both_ways"),
    ("bind to every address", 'desk = Desk(("127.0.0.1", port), Handler)', 'desk = Desk(("", port), Handler)',
     "test_listens_on_loopback_only"),
    # stage 5, NWP-20261205-04
    ("S1 ECHO not cleared", "attrs[3] &= ~(termios.ECHO | termios.ECHONL)", "pass",
     "test_output_never_holds_passphrase"),
    ("S2 passphrase written without waiting for the prompt", 'if SIGN_PROMPT.encode("utf-8") in tail:', "if True:",
     "test_refused_before_prompt_never_gets_passphrase"),
    ("S3 password left in the child env", 'if k not in ("password", "PW", GITEA_TOKEN_NAME) + PUB_TOKEN_NAMES}', "}",
     "test_child_env_and_argv_clean"),
    ("S4 empty passphrase accepted", "isinstance(v, str) and len(v) > 0 and", "isinstance(v, str) and",
     "test_empty_and_control_passphrase_refused"),
    ("S4b control characters accepted", "\n                and not PASS_BAD_RE.search(v))", ")",
     "test_empty_and_control_passphrase_refused"),
    ("S5 ready check dropped", '"preflight.json")) or {}).get("ready") is not True:', '"preflight.json")) or {}) and False:',
     "test_sign_needs_ready_preflight"),
    ("S6 private check dropped", 'if getattr(self.server, "private", False) is not True:\n            self.drain()',
     "if False:\n            self.drain()", "test_sign_refused_when_not_private"),
    ("S7 sign route exempt from the Origin gate", 'if self.command == "POST" and path != "/api/signatures":',
     'if self.command == "POST" and path != "/api/signatures" and not path.endswith("/sign"):',
     "test_cross_origin_sign_is_403"),
    ("S8 lock not taken by Sign", 'if not CHILD_LOCK.acquire(blocking=False):\n        log_action(login, "sign"',
     'if False:\n        log_action(login, "sign"', "test_second_child_while_signing_is_409"),
    ("S9 the timeout kill removed", "os.killpg(p.pid, signal.SIGTERM)", "pass", "test_timeout_terms_the_group"),
    ("S10 Retry signs every device", "p = subprocess.Popen(sign_argv(rec, devs),",
     "p = subprocess.Popen(sign_argv(rec, release_devices(rec)),", "test_retry_one_device_argv"),
    ("S11 the FAILED line ignored", '(re.compile(r"sign-release: ([a-z0-9]+) %s( .*)?" % SIGN_FAILED), "failed"),', "",
     "test_retry_one_device_argv"),
    ("S12 the field rendered when not ready", 'return private is True and release_state(rec) == "ready to sign"',
     "return private is True", "test_password_field_only_when_ready"),
    ("S13 the passphrase in the log result", 'log_action(login, "sign", bn, what, "started")',
     'log_action(login, "sign", bn, what, "started " + passphrase)', "test_no_secret_anywhere"),
    ("S14 a refused or wrong Retry resets the device to waiting", "st[\"devices\"][d] = prev[d]  # restore",
     "st[\"devices\"][d] = \"waiting\"  # restore", "test_retry_one_device_argv"),
    ("S15 the lock released before the child exits", "        if p is not None:\n            reap(p, m)\n",
     "        if p is not None:\n            stop_group(p, signal.SIGTERM)\n",
     "test_output_error_holds_the_lock_until_the_child_exits"),
    ("S16 a Retry's success judged on its own devices", 'all(v == "signed" for v in st["devices"].values())',
     'all(st["devices"].get(d) == "signed" for d in devs)', "test_retry_of_one_of_two_failed_devices_is_not_signed"),
    # the private socket, NWP-20261205-06
    ("U1 private for every family", "desk.private = desk.socket.family == socket.AF_UNIX", "desk.private = True",
     "test_tcp_is_not_private"),
    ("U2 socket umask dropped", "old = os.umask(0o177)", "old = os.umask(0)",
     "test_unix_socket_serves_and_is_private"),
    ("U3 loopback Host on a private Desk", "loopback = not self.server.private and host ==",
     'loopback = host.startswith("127.0.0.1:") or not self.server.private and host ==',
     "test_unix_host_must_be_the_name"),
    ("U4 regular file unlinked", "if not stat.S_ISSOCK(st.st_mode) or st.st_uid != os.getuid():",
     "if st.st_uid != os.getuid():", "test_socket_path_refusals"),
    ("U5 AF_UNIX fd read as AF_INET", "if sock.family == socket.AF_UNIX:", "if False:", "test_systemd_unix_fd"),
    ("F1 forwarded host read on a TCP Desk", 'if self.server.private and host == "localhost":',
     'if host == "localhost":', "test_tcp_ignores_forwarded_host"),
    ("F2 forwarded host read whatever the Host", 'if self.server.private and host == "localhost":',
     "if self.server.private:", "test_unix_forwarded_host"),
    ("F3 forwarded host not read", 'if self.server.private and host == "localhost":', "if False:",
     "test_unix_forwarded_host"),
    # several signatures at once, NWP-20261211-23
    ("Q1 signatures do not queue", "SIG_LOCK.acquire(timeout=SIG_QUEUE_WAIT)", "SIG_LOCK.acquire(blocking=False)",
     "test_five_signatures_from_one_drop_are_all_placed"),
    ("Q2 the signature queue is unbounded", "SIG_LOCK.acquire(timeout=SIG_QUEUE_WAIT)", "SIG_LOCK.acquire()",
     "test_signature_queue_wait_is_bounded"),
    ("Q3 a signature waits for any child", 'if not CHILD_LOCK.acquire(blocking=False):\n        log_action(login, "signature"',
     'if not CHILD_LOCK.acquire(timeout=SIG_QUEUE_WAIT):\n        log_action(login, "signature"',
     "test_second_child_is_409"),
    ("Q4 the drop's files sent at once", "q=q.then(", "q.then(", "test_drop_handler_sends_one_after_another"),
    # the maintainer's acts, NWP-20261217-27
    ("M1 the maintainer guard removed from the gate", "if act and not is_maintainer(self.login()):", "if False:",
     "test_open_is_maintainer_only"),
    ("M2 a login that starts with the maintainer's passes", "return m is not None and login == m",
     "return m is not None and login.startswith(m)", "test_near_logins_are_refused"),
    ("M3 unset maintainer allows every login", "return m is not None and login == m", "return m is None or login == m",
     "test_unset_maintainer_refuses_every_login"),
    ("M4 the canary-pass row dropped", '    ("POST", r"/api/release/([0-9]{10})/canary-pass"),\n', "",
     "test_canary_pass_is_maintainer_only"),
    # the Open form, NWP-20261224-13
    ("O1 the shell's short commit accepted by the form", "    if not SOURCE_COMMIT_RE.fullmatch(commit):\n        return refuse(",
     "    if not COMMIT_RE.fullmatch(commit):\n        return refuse(", "test_open_requires_full_commit"),
    ("O2 the origin/main check removed",
     'if git_out("merge-base", "--is-ancestor", commit, "refs/remotes/origin/main") is None:', "if False:",
     "test_open_requires_origin_main"),
    ("O3 a fetch failure ignored", 'if git_out("fetch", "-q", "origin") is None:\n            return refuse(',
     'if git_out("fetch", "-q", "origin") is None and False:\n            return refuse(', "test_open_requires_fetch"),
    ("O4 confirm ignored: the first POST opens", 'if req["confirm"] is not True:', "if False:",
     "test_open_preview_and_confirm"),
    ("O5 an open release overwritten", '    return os.path.exists(sub("releases", bn + ".json"))', "    return False",
     "test_open_preserves_existing_release"),
    ("O7 a lost confirmation answer said to open nothing",
     ".catch(function(){odrop();obtn(true);omsg(O['unsure']);});}",
     ".catch(function(){obtn(true);omsg(O['network']);});}", "test_open_lost_answer_on_confirm"),
    ("O6 the form shown to every login", "    if is_maintainer(login):\n        return page(", "    if True:\n        return page(",
     "test_open_form_visibility"),
    ("M5 the guard on every POST", "if act and not is_maintainer(self.login()):",
     'if (act or self.command == "POST") and not is_maintainer(self.login()):',
     "test_existing_posts_unchanged_for_other_logins"),
    # the SBOM, NWP-20261217-30
    ("B1 the SBOM after a failed device", 'if not devs or any(devices.get(d) != "pass" for d in devs):',
     "if not devs:", "test_sbom_skipped_when_a_device_fails"),
    ("B2 the first device's version taken without comparing", "if len(set(v for v, _ in arts)) != 1:", "if False:",
     "test_sbom_versions_differ"),
    ("B3 the HEAD check dropped", "if head != src:", "if False:", "test_sbom_head_not_the_source_commit"),
    ("B4 the porcelain check dropped", "if status is None or status.strip():", "if status is None:",
     "test_sbom_modified_checkout"),
    ("B5 an existing SBOM rewritten", "if os.path.exists(path):   # never rewritten", "if False:   # never rewritten",
     "test_sbom_existing_is_kept"),
    ("B6 -I dropped", '["python3", "-I", ', '["python3", ', "test_sbom_written_when_every_device_passes"),
    # the public checks, NWP-20261217-29
    ("P1 the build comparison removed", 'if not isinstance(em, dict) or em.get("build") != bn:',
     "if not isinstance(em, dict):", "test_public_build_mismatch_fails_a"),
    ("P2 Content-Length against the edge manifest's size", "if clen != size:",
     'if clen != json.loads(em_body.decode("utf-8"))["images"][0]["size"]:',
     "test_public_edge_size_only_differs_c_passes_d_fails"),
    ("P3 the manifest byte comparison removed", "elif em_body != disk_man:", "elif False:",
     "test_public_disk_rewritten_after_handout_fails_d"),
    ("P4 the .sig comparison removed", "elif es_body != disk_sig:", "elif False:",
     "test_public_edge_sig_different_fails_d"),
    ("P5 redirects followed", "headers, newurl):\n        return None",
     "headers, newurl):\n        return urllib.request.HTTPRedirectHandler.redirect_request("
     "self, req, fp, code, msg, headers, newurl)", "test_public_real_fetch_refuses_redirect_and_caps"),
    ("P6 http:// accepted as the installer base", 'INSTALLER_BASE_RE = re.compile(r"https://',
     'INSTALLER_BASE_RE = re.compile(r"https?://', "test_public_base_refusals"),
    ("P7 the .sig-placed precondition removed", "def sig_placed(bn, dev):\n    return os.path.isfile(",
     "def sig_placed(bn, dev):\n    return True or os.path.isfile(", "test_public_no_sig_is_409_and_fetches_nothing"),
    ("T1 the duration's seconds not taken modulo 60", 'return "%dm %ds" % (secs // 60, secs % 60)',
     'return "%dm %ds" % (secs // 60, secs)', "test_took_is_minutes_and_seconds"),
    ("T2 an end before the start accepted", "if a is None or b is None or b < a:", "if a is None or b is None:",
     "test_took_is_minutes_and_seconds"),
    ("T3 the end time never recorded", '                t["end"] = stamp', "                pass",
     "test_sign_lines_stamp_start_and_end"),
    ("T4 start and end swapped on the page", 'e(start or "-"), e(end_cell or "-")', 'e(end_cell or "-"), e(start or "-")',
     "test_sign_section_shows_each_devices_times"),
    ("P8 a capped prefix judged as the edge body", "fetch(method, url, cap + 1 if cap > 0 else 0)",
     "fetch(method, url, cap)", "test_public_edge_body_past_a_full_size_manifest_fails"),
    # step 10, source and images (NWP-20261219-03)
    ("PUB1 the token written to the state file",
     'st = {"result": "running", "login": login, "started_utc": utc_now(), "ended_utc": None}',
     'st = {"result": "running", "login": login, "started_utc": utc_now(), "ended_utc": None, "t": token}',
     "test_publish_token_boundary"),
    ("PUB2 the token passed in argv", "rc, text = run_pub(source_argv(True), wt, env, box[0])",
     "rc, text = run_pub(source_argv(True) + [box[0]], wt, env, box[0])", "test_publish_token_argv"),
    ("PUB3 the clean dry-run check removed", 'if not (src or snap) or not (img or not d.get("images_present")):',
     "if False:", "test_publish_clean_dry_required"),
    ("PUB4 the signed build's commit not checked", '        if c != rec["commit"]:', "        if False:",
     "test_publish_commit_binding"),
    ("PUB5 the marker check removed", "    if got != version:\n        raise Refused(PUB_WORDS[\"marker\"]",
     "    if False:\n        raise Refused(PUB_WORDS[\"marker\"]", "test_publish_marker_binding"),
    ("PUB6 the sitting guard skipped", "        if grc != 0:", "        if False:", "test_publish_sitting_guard"),
    ("PUB7 the public-check gate removed", "failed = [d for d in devs if not public_passed(bn, d)]", "failed = []",
     "test_publish_public_gate"),
    ("PUB8 the canary gate removed", "    if not canary_pass(version, locked):", "    if False:", "test_publish_canary_gate"),
    ("PUB9 the images push after a failed source push", 'st["result"] = "source push failed"\n                return',
     'st["result"] = "source push failed"', "test_publish_source_failure_stops_images"),
    ("PUB10 the snapshot only at main's head", "for sha, first in hist:", "for sha, first in hist[:1]:",
     "test_publish_older_release"),
    ("PUB11 the first of two snapshots taken", "    if len(hits) > 1:", "    if False:",
     "test_publish_snapshot_ambiguous"),
    ("PUB18 a snapshot behind main's head refused", "    if hits:\n        return hits[0]\n",
     "    if hits and hits[0] != hist[0][0]:\n        raise Refused(PUB_WORDS[\"conflict\"] % version)\n"
     "    if hits:\n        return hits[0]\n", "test_publish_older_release"),
    ("PUB19 an older source pushed over a newer main",
     "    if head and tuple(int(x) for x in head.groups()) > tuple(int(x) for x in version.split(\".\")):",
     "    if False:", "test_publish_older_source_over_newer"),
    ("PUB20 another commit's snapshot ignored beside this commit's", "    if other:\n", "    if other and not hits:\n",
     "test_publish_snapshot_conflict_and_unreadable_history"),
    ("PUB12 the worktree left after a run", "if not drop_worktree(wt):", "if not True:",
     "test_publish_cleanup_on_failure"),
    ("PUB13 a blocked readiness line ignored", "clean = rc == 0 and not problems and not blocked",
     "clean = rc == 0 and not problems", "test_publish_image_blocked"),
    ("PUB14 the checksum file's route not required", 'if revised and routes.get(sums) != "github":', "if False:",
     "test_publish_checksum_route_required"),
    ("PUB16 the canary lookup starts git while another child runs",
     "    if not locked:\n        if not CHILD_LOCK.acquire(blocking=False):",
     "    if False:\n        if not CHILD_LOCK.acquire(blocking=False):", "test_publish_canary_lookup_waits_for_the_lock"),
    ("PUB17 a dry run passes without a signed manifest pin", "        if pin is None:\n            problems.append(",
     "        if False:\n            problems.append(", "test_publish_manifest_pin_required"),
    ("NWP-20261224-14 checkout moves a main clone",
     "    if gd is None or cd is None or gd == cd:   # a main clone", "    if False:   # a main clone",
     "test_checkout_refuses_the_main_clone"),
    ("NWP-20261224-14 checkout carries a modified tracked file",
     "    if dirty is None or dirty.strip():   # checkout --detach", "    if False:   # checkout --detach",
     "test_checkout_refuses_a_modified_tracked_file"),
    ("NWP-20261224-14 checkout ignores the guard's exit code", "    if p.returncode != 0:\n        return (err[0]",
     "    if False:\n        return (err[0]", "test_checkout_guard_refusal_is_never_ok"),
    ("NWP-20261224-14 checkout takes a short commit",
     "    if not SOURCE_COMMIT_RE.fullmatch(commit):\n        return PUB_WORDS[\"commit\"], False",
     "    if False:\n        return PUB_WORDS[\"commit\"], False",
     "test_checkout_refuses_a_short_commit_before_any_git"),
    ("NWP-20261224-14 checkout runs without CHILD_LOCK",
     "        if not CHILD_LOCK.acquire(blocking=False):   # the checkout moves",
     "        if False:   # the checkout moves", "test_checkout_busy_is_409"),
    ("PUB15 the checksum file's asset line not required", "    for name in zips + [sums]:\n        if name not in assets:",
     "    for name in zips:\n        if name not in assets:", "test_publish_checksum_asset_required"),
    ("OTA1 the canary's .sig not required",
     '    if not sig_placed(bn, dev):\n        raise Refused(OTA_WORDS["sig"])',
     '    if False:\n        raise Refused(OTA_WORDS["sig"])', "test_ota_signature_required"),
    ("OTA2 any release device taken as the canary",
     "    return ota_local(rec) if dev == release_canary(rec) else fleet_local(rec, dev)",
     "    return ota_local(rec)", "test_ota_canary_only"),
    ("OTA3 --without-canary on the publish argv", "version, conf, agent_path()]",
     "version, conf, agent_path(), \"--without-canary\"]", "test_ota_happy"),
    ("OTA4 published read from rc alone", '    if rc == 0 and hit:\n        res["result"] = "published"',
     '    if rc == 0:\n        res["result"] = "published"', "test_ota_success_line_required"),
    ("OTA5 a published canary published again",
     '    if load_ota(bn, dev).get("result") == "published":\n        raise Refused(OTA_WORDS["published"])',
     '    if False:\n        raise Refused(OTA_WORDS["published"])', "test_ota_never_republish"),
    ("OTA6 the marker read-back comparison inverted", 'mk.get("version") == st.get("version"):',
     'mk.get("version") != st.get("version"):', "test_ota_marker_pending"),
    ("OTA7 the store conf's contents in the publish child's env",
     "    ota_env = child_env()  # OTA publish entry environment",
     '    ota_env = dict(child_env(), NOWHERE_OTA_STORE_CONF=open(conf, encoding="utf-8").read())'
     '  # OTA publish entry environment', "test_ota_secret_boundary"),
    ("OTA8 a refusal's indented next lines not read", '        if inblock and s and ln[:1] in (" ", "\\t"):',
     '        if False:', "test_ota_refusal_words"),
    ("OTA9 the publish saved only after the marker read-back",
     '            write_atomic(ota_out_path(bn, dev), text.encode("utf-8"))\n            save_ota(bn, dev, st)\n'
     '            try:\n                st["marker"] = read_marker(dev)',
     '            try:\n                st["marker"] = read_marker(dev)', "test_ota_restart_during_readback"),
    ("OTA10 a read-back exception turns the publish into an error",
     '            except Exception:  # noqa: BLE001 -- the marker alone reads unreadable; the publish stands\n'
     '                st["marker"]',
     '            except Exception:  # noqa: BLE001 -- the marker alone reads unreadable; the publish stands\n'
     '                raise\n                st["marker"]', "test_ota_readback_exception_keeps_published"),
    # step 7, the fleet's OTA (NWP-20261225-23)
    ("FLEET1 the pass gate removed from fleet_local",
     "    if not os.path.isfile(os.path.join(repo(), PASS_DIR + version)):\n",
     "    if False:\n", "test_ota_fleet_waits_for_the_pass"),
    ("FLEET2 the pass gate answered by canary_pass() (origin/main too)",
     "    if not os.path.isfile(os.path.join(repo(), PASS_DIR + version)):\n",
     "    if not canary_pass(version):\n", "test_ota_fleet_pass_on_origin_only"),
    ("FLEET3 the fleet device's version not checked against the canary's",
     "    if signed_version(bn, dev) != version:\n", "    if False:\n", "test_ota_fleet_prerequisites"),
    ("FLEET4 a published fleet device published again",
     '    if load_ota(bn, dev).get("result") == "published":\n'
     '        raise Refused(OTA_WORDS["fleet published"] % dev)',
     '    if False:\n        raise Refused(OTA_WORDS["fleet published"] % dev)', "test_ota_fleet_never_republish"),
    ("FLEET5 --without-canary appended for a fleet device",
     "run_bounded(ota_argv(dev, zp, version, conf), ota_env, OTA_TIMEOUT)",
     'run_bounded(ota_argv(dev, zp, version, conf) + ([] if dev == release_canary(rec) else ["--without-canary"]), '
     'ota_env, OTA_TIMEOUT)', "test_ota_fleet_happy"),
    ("FLEET6 the lynx dev-phone reminder shown on every device", "            if fleet and dev == DEV_PHONE:",
     "            if True:", "test_ota_fleet_dev_phone_reminder"),
    # one press publishes the fleet (NWP-20270107-17)
    ("RUN1 the fleet run goes on after a device that did not end published",
     '            if result != "published":\n                break\n', "",
     "test_fleet_run_stops_at_the_first_failure"),
    ("RUN2 a later device published without its second check",
     "            ACTIVE_OTA = (bn, dev)\n            try:\n                _, version, zp = ota_prereq(rec, dev)\n",
     "            ACTIVE_OTA = (bn, dev)\n            try:\n                zp = ota_zip(bn, dev)\n",
     "test_fleet_run_checks_each_device_again"),
    ("RUN3 a device's publish button offered while one publishes",
     "            if ACTIVE_OTA is None:   # while any OTA publishes", "            if True:   # while any OTA publishes",
     "test_fleet_run_page_while_one_runs"),
    ("RUN4 the published devices kept in the run",
     'todo = [d for d in fleet if load_ota(rec["bn"], d).get("result") != "published"]', "todo = list(fleet)",
     "test_fleet_run_stops_at_the_first_failure"),
    ("RUN5 the active session cleared between two devices",
     "            ACTIVE_OTA = (bn, dev)\n            try:\n                _, version, zp = ota_prereq(rec, dev)\n",
     "            ACTIVE_OTA = None\n            try:\n                _, version, zp = ota_prereq(rec, dev)\n"
     "                ACTIVE_OTA = (bn, dev)\n", "test_fleet_run_publishes_in_order"),
    ("RUN6 fleet_todo does not ask fleet_local", "    for d in todo:\n        fleet_local(rec, d)\n", "",
     "test_fleet_run_refusals_publish_nothing"),
    ("RUN7 the fleet's refusal logged after the lock is released",
     '            log_action(login, "fleet-publish", bn, "-", "refused")\n'
     '            CHILD_LOCK.release()\n',
     '            CHILD_LOCK.release()\n'
     '            log_action(login, "fleet-publish", bn, "-", "refused")\n',
     "test_fleet_run_refusal_log_failure_releases_once"),
    ("RUN8 a device's refusal logged after the lock is released",
     '            log_action(login, "ota-publish", bn, dev, "refused")\n'
     '            CHILD_LOCK.release()\n',
     '            CHILD_LOCK.release()\n'
     '            log_action(login, "ota-publish", bn, dev, "refused")\n',
     "test_fleet_run_refusal_log_failure_releases_once"),
    # step 11, the marker bump PR (NWP-20261224-16)
    ("BUMP1 the bump row dropped from MAINTAINER_ROUTES", '    ("POST", r"/api/release/([0-9]{10})/bump"),\n', "",
     "test_bump_maintainer_gate"),
    ("BUMP2 the Gitea token not stripped from child_env", '("password", "PW", GITEA_TOKEN_NAME)', '("password", "PW")',
     "test_bump_token_absent"),
    ("BUMP3 the existing branch's content not checked", "        if branch_file(name, branch, path) != data:",
     "        if False:", "test_bump_branch_conflict"),
    ("BUMP4 a tracked pass file removed", "    if rc == 1:\n        os.unlink(p)", "    if True:\n        os.unlink(p)",
     "test_bump_tracked_pass"),
    ("BUMP5 the already-bumped check removed", "    if have > want:", "    if False:", "test_bump_already_bumped"),
    ("BUMP6 any text taken as a work ID", 'WORK_ID_RE = re.compile(r"NWP-[0-9]{8}-[0-9]{2}")',
     'WORK_ID_RE = re.compile(r"[\\s\\S]*")', "test_bump_bad_work_id"),
    ("BUMP7 the signature-check child given the Desk's whole environment",
     "stderr=subprocess.STDOUT, env=child_env())\n    try:\n        out, _ = p.communicate(timeout=AGENT_TIMEOUT)",
     "stderr=subprocess.STDOUT)\n    try:\n        out, _ = p.communicate(timeout=AGENT_TIMEOUT)",
     "test_no_child_inherits_the_gitea_token"),
    ("BUMP8 the contents-API sentence dropped from the PR body",
     '["", BUMP_WORDS["why api"], "", BUMP_WORDS["worklog"]]', '["", BUMP_WORDS["worklog"]]', "test_bump_happy"),
    # the suggested work ID (NWP-20270107-05)
    ("SUG1 the worklog left out of the taken IDs", '"\\n".join((worklog, subjects, heads))',
     '"\\n".join((subjects, heads))', "test_bump_suggest_next_free"),
    ("SUG2 the commit subjects left out of the taken IDs", '"\\n".join((worklog, subjects, heads))',
     '"\\n".join((worklog, heads))', "test_bump_suggest_next_free"),
    ("SUG3 the branch names left out of the taken IDs", '"\\n".join((worklog, subjects, heads))',
     '"\\n".join((worklog, subjects))', "test_bump_suggest_next_free"),
    ("SUG4 a failed read taken as nothing taken", "        text = git_out(*args)\n",
     '        text = git_out(*args) or ""\n', "test_bump_suggest_failed_read"),
    ("SUG5 the page's title tail is not the PR's", '        _, branch, title = bump_names("", version)\n',
     '        _, branch, title = bump_names("", version)\n        title = title.replace(" after ", " from ")\n',
     "test_bump_suggest_names_are_the_prs"),
    ("SUG6 the page asks by itself while a child runs", "return pushed and not bumped and not CHILD_LOCK.locked()",
     "return pushed and not bumped", "test_bump_suggest_asks_by_itself"),
    ("SUG7 the suggestion's row dropped from MAINTAINER_ROUTES",
     '    ("POST", r"/api/release/([0-9]{10})/bump/suggest"),\n', "", "test_bump_suggest_gate"),
    # step 2, the builds (NWP-20261225-21)
    ("BUILD1 the checkout's result not required before systemd-run",
     '    if co.get("result") != "ok" or co.get("head") != rec["commit"]:', "    if False:",
     "test_build_checkout_refused_fails_the_device"),
    ("BUILD2 --release appended to the unit's argv", 'BUILD_SCRIPT), dev, bn]', 'BUILD_SCRIPT), dev, bn, "--release"]',
     "test_build_starts_one_unit_at_the_commit"),
    ("BUILD3 the one-at-a-time check removed", "        return   # one device at a time across the Desk",
     "        pass   # one device at a time across the Desk", "test_build_starts_one_unit_at_the_commit"),
    ("BUILD4 built read from the unit's end alone",
     "    ok = all(checks.get(k) is True for k in BUILD_KEYS) and done and not failed", "    ok = True",
     "test_build_bad_output_is_never_built"),
    ("BUILD5 the os-ref compared with the script's printed want", "                        ok = m.group(1) == want[key]",
     '                        ok = m.group(1) == (m.group(2) if key == "osref" else want[key])',
     "test_build_bad_output_is_never_built"),
    ("BUILD6 Checkout allowed during a build",
     "            if build_pending():   # the checkout would move the tree under a running build",
     "            if False:", "test_build_pending_refuses_the_other_acts"),
    ("BUILD7 Sign allowed during a build", "        if build_pending():   # a build would move the images under the",
     "        if False:   #", "test_build_pending_refuses_the_other_acts"),
    ("BUILD8 idle_expired ignoring a pending build", "    return quiet and not build_pending()", "    return quiet",
     "test_build_keeps_the_desk_up"),
    ("BUILD9 Preflight and Verify allowed during a build",
     "            if build_pending():   # a preflight or a verify reads", "            if False:   #",
     "test_build_pending_refuses_the_other_acts"),
    ("BUILD10 a build allowed after a device is signed",
     '        if ACTIVE_BN is not None or any(signed.get(d) == "signed" for d in order):', "        if False:",
     "test_build_refused_after_signing"),
    ("BUILD11 Rebuild this device on a device that has not failed",
     '        elif device is not None and (devs.get(device) or {}).get("state") != "failed":', "        elif False:",
     "test_build_rebuild_only_a_failed_device"),
    ("BUILD12 a device read as ended while its unit is active",
     "    if unit_state(build_unit(rec[\"bn\"], dev)) not in BUILD_ENDED:", "    if False:",
     "test_build_starts_one_unit_at_the_commit"),
    ("BUILD13 an earlier run's output kept at a start", "        os.unlink(build_out_path(bn, dev))   # an earlier",
     "        pass   # an earlier", "test_build_rebuild_only_a_failed_device"),
    ("NWP-20261225-22 CP1 the canary pass without a published canary",
     'if st.get("result") != "published":\n        raise Refused(PASS_FORM_WORDS["not published"])',
     'if False:\n        raise Refused(PASS_FORM_WORDS["not published"])', "test_pass_requires_published"),
    ("NWP-20261225-22 CP2 a smoke pass dated after today",
     '    if day > datetime.datetime.now(datetime.timezone.utc).date():\n        raise Refused(PASS_FORM_WORDS["future"])\n',
     "", "test_pass_dates"),
    ("NWP-20261225-22 CP3 a different pass overwritten", "os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW",
     "os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW", "test_pass_different_file"),
    ("NWP-20261225-22 CP4 the checkout's HEAD not compared with the release's commit",
     'if head is None or head.strip() != rec["commit"]:', "if False:", "test_pass_requires_release_head"),
    ("NWP-20261225-22 CP5 the form shown to every login", "    form = is_maintainer(login) and published\n",
     "    form = published\n", "test_pass_page"),
    ("NWP-20261225-22 CP6 the version read from a typed body key", "        version = read_artifact(bn, canary)[0]\n",
     '        version = req.get("version", "")\n', "test_pass_writes_guard_file"),
    ("NWP-20261225-22 CP7 a smoke pass dated before the canary's publish", "    if day < published.date():\n",
     "    if False:\n", "test_pass_dates"),
    ("NWP-20261225-22 CP8 another release's build number written", '    if req["build"] != bn:\n', "    if False:\n",
     "test_pass_build_must_be_this_release"),
    ("NWP-20261225-22 CP9 the canary-pass directory not required",
     '    if os.path.islink(d.rstrip("/")) or not os.path.isdir(d):\n', "    if False:\n",
     "test_pass_missing_directory"),
    ("INST1 the installer's pin check removed", "        else:\n            check_webfactory(bn, dev, size, sha)",
     "        else:\n            pass", "test_installer_local_guards"),
    ("INST2 the fleet installer's canary-pass gate removed", "    elif not canary_pass(version, locked):",
     "    elif False:", "test_installer_fleet_gate"),
    ("INST3 the canary installer's published-OTA gate removed",
     'if load_ota(bn, dev).get("result") != "published":\n            raise Refused(INSTALLER_WORDS',
     'if False:\n            raise Refused(INSTALLER_WORDS', "test_installer_canary_gate"),
    ("INST4 the installer published read from rc alone", "    if rc == 0 and hit and send_err is None:",
     "    if rc == 0:", "test_installer_success_line"),
    ("INST5 -F /dev/null dropped from the ssh argv", '["ssh", "-F", "/dev/null", "-i", key,', '["ssh", "-i", key,',
     "test_installer_storefront"),
    ("INST6 a dl release sends the zip", "    if dl_url_ok(dev, url):\n        zp = None",
     "    if dl_url_ok(dev, url):\n        zp = webfactory_path(bn, dev)", "test_installer_dl"),
    ("INST7 a published installer published again",
     'if load_installer(bn, dev).get("result") == "published":\n        raise',
     'if False:\n        raise', "test_installer_republish"),
    ("NWP-20261226-11 done from the .sig alone",
     '            if isinstance(bumped, dict) and bumped.get("result") in ("opened", "reused", "already bumped"):\n',
     "            if True:\n", "test_state_done_only_after_the_bump"),
    ("NWP-20261226-11 a refused bump reads done", 'in ("opened", "reused", "already bumped"):\n                return "done"',
     'in ("opened", "reused", "already bumped", "refused"):\n                return "done"',
     "test_state_done_only_after_the_bump"),
    ("NWP-20261226-11 the bump read from a fixed BN",
     '            bumped = read_json(os.path.join(state_dir(), "results", bn, "bump.json"))\n',
     '            bumped = read_json(os.path.join(state_dir(), "results", "%s", "bump.json"))\n' % BN2,
     "test_bump_record_of_another_release_does_not_count"),
    (SIGN_LATE_WRITE, SIGN_LATE_OLD, SIGN_LATE_NEW, "test_state_stays_in_the_temp_root"),
    ("R2 gate removed", "    if zp is None and not r2_uploaded(bn, version, dev):", "    if False:",
     "test_installer_dl_waits_for_r2"),
    ("--r2 without the dry run", '        if not dry["clean"]:\n', "        if False:\n",
     "test_r2_dry_not_clean_uploads_nothing"),
    ("one object line is enough", "missing = [n for n in sorted(want) if n not in got]",
     "missing = [] if got else sorted(want)", "test_r2_missing_object_line_is_failed"),
    # the upload's progress (NWP-20261223-17)
    ("a finished file never counted", 'done = sorted(set(prog.get("done") or []) | {m.group(2)})',
     'done = sorted(set(prog.get("done") or []))', "test_r2_track_reads_the_scripts_lines"),
    ("another release's file counted", "    if m and m.group(2) in want:\n        done =",
     "    if m:\n        done =", "test_r2_track_reads_the_scripts_lines"),
    ("the file in flight kept after it is done", "return dict(prog, done=done, now=None, now_utc=None)",
     "return dict(prog, done=done)", "test_r2_track_reads_the_scripts_lines"),
    ("byte totals shown with a size missing", "    if all(n in sizes for n in want):", "    if sizes:",
     "test_r2_progress_lines"),
    ("the check step shown as the upload", '    if prog.get("phase") != "upload":', '    if prog.get("phase") == "none":',
     "test_r2_progress_lines"),
    ("the session never enters the upload step", 'R2_PROGRESS[bn] = dict(R2_PROGRESS.get(bn) or {}, phase="upload")',
     "pass", "test_r2_session_feeds_and_clears_progress"),
    ("progress left behind after the session", "            R2_PROGRESS.pop(bn, None)\n", "",
     "test_r2_session_feeds_and_clears_progress"),
    ("the page never shows the progress", "        for line in r2_progress_lines(R2_PROGRESS.get(bn)):",
     "        for line in []:", "test_r2_page_shows_progress_while_it_runs"),
    ("the token reaches the progress callback", '                raw = raw.replace(secret.encode("utf-8"), b"[token]")',
     "                pass", "test_run_pub_on_line"),
    ("a raising callback ends the reader", "        except Exception:  # noqa: BLE001 -- progress is a courtesy",
     "        except KeyError:  # noqa: BLE001 -- progress is a courtesy", "test_run_pub_on_line"),
    ("an r2 record of another BN counts", 'r.get("result") == "uploaded" and r.get("bn") == bn and ',
     'r.get("result") == "uploaded" and ', "test_installer_dl_waits_for_r2"),
    ("the checkout's script runs the R2 upload", "images_argv(version, bn, False, r2=True, root=wt)",
     "images_argv(version, bn, False, r2=True)", "test_r2_runs_the_release_commits_script"),
    ("LIVE1 only the last read", "refresh=run_live(rec) or live)", "refresh=run_live(rec))",
     "test_reload_tag_when_a_run_ends_while_the_page_is_drawn"),
    ("LIVE2 only the first read", "refresh=run_live(rec) or live)", "refresh=live)",
     "test_reload_tag_when_a_run_starts_while_the_page_is_drawn"),
    ("LIVE3 the R2 upload left out", '(ACTIVE_INSTALLER or ("",))[0] == bn or ACTIVE_R2 == bn)',
     '(ACTIVE_INSTALLER or ("",))[0] == bn)', "test_reload_tag_when_a_run_ends_while_the_page_is_drawn"),

    ("PUB21 a place block does not stop at a line without the indent",
     "        else:\n            places = None\n", "        else:\n            pass\n", "test_publish_flagged_places"),
    ("PUB22 the places not escaped", "rows = [e(p) for p in places[:PUB_PLACES_MAX]]",
     "rows = [p for p in places[:PUB_PLACES_MAX]]", "test_publish_flagged_escape_and_cap"),
    ("PUB23 the places cap ignored", "for p in places[:PUB_PLACES_MAX]]", "for p in places]",
     "test_publish_flagged_escape_and_cap"),
    ("PUB24 the count of places not drawn is one too many", "(len(places) - PUB_PLACES_MAX)",
     "(len(places) - PUB_PLACES_MAX + 1)", "test_publish_flagged_escape_and_cap"),
    ("PUB25 an older record's missing or malformed places read as a list",
     "for f in flagged if isinstance(flagged, list) else []:", "for f in flagged:", "test_publish_flagged_old_record"),
    ("PUB26 places taken from lines under no header", "        elif places is not None and re.match(r\" {4}\\S\", l):\n",
     "        elif re.match(r\" {4}\\S\", l):\n            if places is None:\n                places = []\n"
     "                flagged.append({\"head\": \"\", \"places\": places})\n", "test_publish_flagged_parser"),
]
# A copy runs the WHOLE suite (no failfast). A request that has answered ends its wait for a stub child at once
# (wait_started). A wait on a signing session still runs the full START_WAIT when the copy breaks it (S9: the session
# never ends; S15: the child's TERM trap never starts), so two such waits in one copy cost 120 s: at a 120 s bound a
# convicted mutant read as "hung". 300 s keeps that a conviction, and a real hang is still killed and FAILED.
# A conviction over SLOW_LIMIT has too little margin left under load, so it fails the pass by name (NWP-20270106-08).
# A slow box is not a slow copy: the conviction must also take more than SLOW_FACTOR times the pass's own baseline.
# That baseline is timed alone, before the copies start, so on a box that got busy since, ordinary copies pass that
# bound too (NWP-20261224-66: 209 s against a baseline of 49 s, where the median copy took 161 s). The copies of one
# pass share its load, so the conviction must also take more than SLOW_PEER times their median. On a box so loaded
# that the median is over SLOW_LIMIT no copy can be told slow; CHILD_TIMEOUT is then the only bound.
CHILD_TIMEOUT = 300
SLOW_LIMIT = CHILD_TIMEOUT / 2
SLOW_FACTOR = 4
SLOW_PEER = 2


def run_copy(path, suite=None, env=None):
    """Run a suite (this file, or a self-mutant copy of it) against the Desk at path in its own session.
    env: extra variables, a None value unsets one. -> (rc, output); rc None when it hung and was killed."""
    e = dict(os.environ, RELEASE_DESK_PATH=path, RELEASE_DESK_REPO_ROOT=REPO_ROOT)
    for k, v in (env or {}).items():
        if v is None:
            e.pop(k, None)
        else:
            e[k] = v
    with LIVE_LOCK:
        if STOPPING:
            return None, "the run was terminated before this copy started"
        p = subprocess.Popen([sys.executable, suite or os.path.abspath(__file__)], env=e, stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, start_new_session=True)
        LIVE.add(p)
    try:
        out, _ = p.communicate(timeout=CHILD_TIMEOUT)
        return p.returncode, out.decode("utf-8", "replace")
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
        out, _ = p.communicate()
        return None, out.decode("utf-8", "replace")
    finally:
        with LIVE_LOCK:
            LIVE.discard(p)


def mutjobs(environ):
    """MUTJOBS, read as ci/mutjobs.sh reads it, except that an empty value is refused. -> (jobs, None) or
    (None, the refusal line)."""
    v = environ.get("MUTJOBS")
    if v is None:
        return 1, None
    if not re.fullmatch(r"[1-9][0-9]*", v, re.ASCII):
        return None, "MUTJOBS must be a positive integer, not '%s'" % v
    return int(v), None


def judge_in_order(items, judge, jobs, emit):
    """Judge every item, at most jobs at once, and emit each verdict line in the items' order as soon as every
    earlier one is out. judge(item) -> (line, convicted). A judge that raised, returned an empty line or returned
    anything else left no verdict, which is a failure. -> the number of items not convicted."""
    import concurrent.futures
    bad = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=jobs) as ex:
        futs = [ex.submit(judge, it) for it in items]
        names = dict(zip(futs, items))
        order = futs
        try:
            for f in order:
                try:
                    v = f.result()
                except Exception:
                    v = None
                if not (isinstance(v, tuple) and len(v) == 2 and isinstance(v[0], str) and v[0].strip()
                        and isinstance(v[1], bool)):
                    emit("FAILED: mutant %s: the judge left no verdict" % (names[f],))
                    bad += 1
                    continue
                emit(v[0])
                if not v[1]:
                    bad += 1
        except BaseException:
            ex.shutdown(wait=True, cancel_futures=True)   # a terminated run starts no queued judge
            raise
    return bad


def join_threads(threads, wait=START_WAIT):
    """Join threads under one deadline. -> the ones still alive at it."""
    deadline = time.monotonic() + wait
    for t in threads:
        t.join(max(0.0, deadline - time.monotonic()))
    return [t for t in threads if t.is_alive()]


GUARD_FAIL = "FAIL: test_state_stays_in_the_temp_root (isolation guard): "


def isolation_guard():
    """After every test: no Desk state outside ROOT. Joins every live worker thread first (bounded START_WAIT), then
    fails when the sentinel HOME holds anything, the sentinel state path exists, or the invoking state dir gained a
    fixture-login log line or a fixture-BN entry. A live Desk's own writes there are not a failure. Names paths
    relative to their dir, never a file's content. -> 0 or 1."""
    me = threading.current_thread()
    alive = join_threads([t for t in threading.enumerate() if t is not me and t is not threading.main_thread()])
    found = []
    if alive:
        found.append("%d worker thread(s) still running after %d s" % (len(alive), START_WAIT))
    home = sorted(os.path.relpath(os.path.join(dp, e), SENTINEL_HOME)
                  for dp, ds, fs in os.walk(SENTINEL_HOME) for e in ds + fs)
    if home:
        found.append("the sentinel HOME holds " + ", ".join(home[:8]))
    if os.path.lexists(SENTINEL_STATE):
        st = sorted(os.path.relpath(os.path.join(dp, e), SENTINEL_STATE)
                    for dp, ds, fs in os.walk(SENTINEL_STATE) for e in ds + fs)
        found.append("the sentinel state dir exists (%s)" % (", ".join(st[:8]) or "empty"))
    now = state_snapshot(INVOKING_STATE)
    if isinstance(now, str) or isinstance(INVOKING_SNAPSHOT, str):
        found.append("the invoking state dir " + (now if isinstance(now, str) else INVOKING_SNAPSHOT))
    else:
        if now[0] > INVOKING_SNAPSHOT[0]:
            found.append("the invoking state dir gained %d fixture-login line(s) in log.jsonl"
                         % (now[0] - INVOKING_SNAPSHOT[0]))
        new = sorted(now[1] - INVOKING_SNAPSHOT[1])
        if new:
            found.append("the invoking state dir gained " + ", ".join(new[:8]))
    if found:
        print(GUARD_FAIL + "; ".join(found), flush=True)
        return 1
    print("isolation guard: ok", flush=True)
    return 0


def slow_conviction(secs, baseline, median):
    """True when a conviction took more than SLOW_LIMIT, more than SLOW_FACTOR times the pass's baseline (the
    unmutated suite's seconds) and more than SLOW_PEER times the median of the pass's convictions."""
    return secs > SLOW_LIMIT and secs > SLOW_FACTOR * baseline and secs > SLOW_PEER * median


def slow_lines(took, baseline):
    """The FAILED lines of the slow convictions in took, a list of (name, seconds), in name order."""
    if not took:
        return []
    median = statistics.median(secs for _, secs in took)
    return ["FAILED: %s was convicted in %.0f s, more than half the %d s limit (baseline %.0f s, median copy %.0f s): "
            "bound the wait its copy runs out" % (name, secs, CHILD_TIMEOUT, baseline, median)
            for name, secs in sorted(took) if slow_conviction(secs, baseline, median)]


def copy_judge(name, path, test, suite=None, env=None, by=None, took=None, clock=time.monotonic):
    """A judge for one broken copy: convicted when the copy fails and its output holds the convicting line (by,
    else test's FAIL or ERROR line). A conviction's (name, seconds) goes to took, for slow_lines."""
    def judge():
        t = clock()
        rc, out = run_copy(path, suite, env)
        secs = clock() - t
        if rc is None:
            return "FAILED: %s hung past %d s" % (name, CHILD_TIMEOUT), False
        if rc != 0 and (by in out if by else ("FAIL: %s " % test in out or "ERROR: %s " % test in out)):
            if took is not None:
                took.append((name, secs))
            return "convicted: %s (by %s, %.0f s)" % (name, test, secs), True
        return ("FAILED: mutant %r survived (%s did not fail, %.0f s)\n%s" % (name, test, secs, out[-2000:]),
                False)
    return judge


def report_slow(took, baseline):
    """Print the slow convictions of a finished pass; how many there are."""
    lines = slow_lines(took, baseline)
    for line in lines:
        print(line, flush=True)
    return len(lines)


# Self-mutants: copies of THIS file, judged by the same collector. S1 removes the sentinels and runs against the
# SIGN_LATE_WRITE Desk with HOME a probe dir under ROOT holding a fixture record and NOWHERE_DESK_STATE unset, so
# only the guard's invoking-dir arm can convict it, without touching the real dir. J1, J2 and J3 break the collector;
# T1 stops catching SIGTERM, so a terminated run leaves its temp root. L1 accepts a slow conviction. L2 lets a wait
# for a stub child run to its bound after its request has answered. L3 leaves out the median of the pass; L4 and L5
# lose a slow conviction on its way to the verdict.
SELF_MUTANTS = [
    ("S1 the sentinels removed",
     '\nos.environ["HOME"] = SENTINEL_HOME\nos.environ["NOWHERE_DESK_STATE"] = SENTINEL_STATE\n', "\n",
     "isolation guard"),
    ("J1 verdicts in completion order", "        order = futs\n",
     "        order = concurrent.futures.as_completed(futs)\n", "test_verdicts_print_in_declaration_order"),
    ("J2 a judge that raised counts as convicted", "                except Exception:\n                    v = None\n",
     "                except Exception:\n                    v = (\"convicted: %s\" % (names[f],), True)\n",
     "test_a_judge_that_leaves_no_verdict_is_a_failure"),
    ("J3 an empty verdict counts", " and v[0].strip()\n", "\n",
     "test_a_judge_that_leaves_no_verdict_is_a_failure"),
    ("T1 SIGTERM not caught", "    signal.signal(_sig, on_terminate)\n", "    pass\n",
     "test_a_terminated_run_leaves_no_temp_root"),
    ("L1 a slow conviction accepted", "for name, secs in sorted(took) if slow_conviction(secs, baseline, median)]\n",
     "for name, secs in sorted(took) if False]\n", "test_a_slow_conviction_fails_the_pass"),
    ("L3 the load the copies share ignored", " and secs > SLOW_PEER * median\n", "\n",
     "test_a_slow_conviction_fails_the_pass"),
    ("L4 a slow conviction printed but not counted", "    return len(lines)\n", "    return 0\n",
     "test_a_slow_conviction_is_counted_and_printed"),
    ("L5 a conviction's time not kept", "                took.append((name, secs))\n", "                pass\n",
     "test_a_slow_conviction_fails_the_pass"),
    ("L2 a wait goes on after its request has answered", "            if ended:\n", "            if False:\n",
     "test_a_wait_ends_when_its_request_has_answered"),
]


def mutate():
    jobs, refused = mutjobs(os.environ)
    if refused:
        print(refused)
        return 2
    src = read(DESK_PATH)
    me = read(os.path.abspath(__file__))
    t = time.monotonic()
    rc, out = run_copy(DESK_PATH)
    baseline = time.monotonic() - t
    if rc != 0:
        print("FAILED: the unmutated suite does not pass (%.0f s):\n%s" % (baseline, out))
        return 1
    print("baseline: passes (%.0f s)" % baseline, flush=True)
    items, judges, copies, took = [], {}, {}, []
    for name, old, new, test in MUTANTS:
        items.append(name)
        n = src.count(old)
        if n != 1:
            judges[name] = (lambda line: lambda: (line, False))(
                "FAILED: mutant %r: its text is found %d times, not once" % (name, n))
            continue
        path = os.path.join(tempfile.mkdtemp(dir=ROOT), "release_desk.py")
        write(path, src.replace(old, new))
        copies[name] = path
        judges[name] = copy_judge(name, path, test, took=took)
    for name, old, new, test in SELF_MUTANTS:
        items.append(name)
        n = me.count(old)
        late = copies.get(SIGN_LATE_WRITE)
        if n != 1 or (name.startswith("S1 ") and late is None):
            judges[name] = (lambda line: lambda: (line, False))(
                "FAILED: mutant %r: its text is found %d times, not once" % (name, n) if n != 1 else
                "FAILED: mutant %r: needs the %r copy" % (name, SIGN_LATE_WRITE))
            continue
        d = tempfile.mkdtemp(dir=ROOT)
        suite = os.path.join(d, "test_release_desk.py")
        write(suite, me.replace(old, new))
        if name.startswith("S1 "):
            probe = os.path.join(d, "home")
            write(os.path.join(probe, ".local/state/nowhere-release-desk/results", BN, "seed.json"), "{}\n")
            judges[name] = copy_judge(name, late, test, suite, {"HOME": probe, "NOWHERE_DESK_STATE": None},
                                      by=GUARD_FAIL, took=took)
        else:
            judges[name] = copy_judge(name, DESK_PATH, test, suite, took=took)
    bad = judge_in_order(items, lambda name: judges[name](), jobs, lambda line: print(line, flush=True))
    bad += report_slow(took, baseline)
    print("all %d mutants convicted" % len(items) if not bad else "%d mutant(s) not convicted" % bad)
    return 1 if bad else 0


def main():
    try:
        if "--mutate" in sys.argv[1:]:
            rc = mutate()
            if rc == 2:
                return rc
        else:
            r = unittest.main(argv=[sys.argv[0]], exit=False, verbosity=1).result
            rc = 0 if r.wasSuccessful() else 1
        return max(rc, isolation_guard())
    except Terminated as t:
        print("terminated by signal %d: the copies are killed and the temp root is removed" % t.signum, flush=True)
        return 128 + t.signum
    finally:
        shutil.rmtree(ROOT, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
