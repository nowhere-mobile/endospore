#!/usr/bin/env bash
# test-nowhere-seed-home.sh [--mutate] -- compiles core/vendor-common/src/nowhere_seed_home.c on the host and RUNS it
# against real SQLite (NWP-20261015-26).
#
# WHY THIS IS COMMITTED. nowhere_seed_home writes page 2 of every fresh Endospore profile's launcher as root and had
# never been executed off the device. Pinned here: the exit-code contract (0 seeded / skipped, 3, 4, 5, 6), the
# empty-workspace guard, the profile serial read from the HOTSEAT rows, the one-transaction rule (a failing row
# mid-file commits nothing), the "no rows -> rollback, exit 0, empty stdout" path, the descriptor parser (an EMPTY
# numeric field and a sixth field are malformed), and that every committed Endospore default-home descriptor seeds
# with zero malformed lines.
#
# The two shortcut modes (NWP-20261217-08, option (a) of docs/product-decisions.md 2026-11-22): save-shortcuts writes
# only the listed owners' itemType=6 desktop/hotseat rows as v1 lines (S1; a look-alike package and an app row are
# controls), a folder's row as ONE v2 line with its folder's id and cell, and counts a row whose folder is missing, not
# a folder or not on the home screen as nofolder (S2, NWP-20261230-23), hex-encodes a hard title so it round-trips into put-shortcuts byte for byte (S3), writes
# nothing to the db (S4) and leaves a WAL db with no -wal or -shm (S5); put-shortcuts inserts with the hotseat serial
# (P1), only P's lines (P2), counts dup (P3), occupied (P4, a hotseat row never occupies a desktop cell) and malformed
# (P5, a NUL byte in a field included) lines, commits nothing when a row fails (P6) and exits 5 with no hotseat row
# (P7); a v2 line goes into its folder (F1), onto the folder's old cell when the folder is gone (F2) unless that cell
# is taken (F3), after the folder's last rank when its rank is taken (F4), a v2 line of the wrong shape is malformed
# (F5) and a v1 line still round-trips byte for byte (F6); neither prints a package, title, intent or folder id (N1). A tagged mutant ([S1] ...) is convicted only by a FAIL of its own case.
#
# The app-icon count (NWP-20270107-09, docs/product-decisions.md 2026-12-23): save-apps lists each app's icons on the
# desktop, the dock and in a folder on either, sorted, with a count (A1); shortcuts, folders and widgets are not counted
# (A2); a row with no folder on the home screen is nofolder and an intent with no usable package badrow, neither listed
# (A3); the component names the app, the package token only without one (A4); a WAL db is read whole, its -wal included,
# and left with no -wal or -shm, and no row changes (A5); 4096 packages pass and 4097 are exit 4, any failure keeps the
# older <out> and leaves no .tmp (A6); the exit codes of a missing db, a db with no favorites and a wrong call, and an
# empty home (A7); <out> is 0600 and no package, title, intent or path, the tool's own included, reaches stdout or
# stderr (A8).
#
# Same toolchain checks as test-nowhere-db-fix.sh (NWP-20261015-23): no skip arm -- a host without cc, python3 or the
# SQLite headers FAILS (exit 2). Fixtures are built with python3's sqlite3 module.
#
#   bash test-nowhere-seed-home.sh            # the invariants
#   bash test-nowhere-seed-home.sh --mutate   # ... plus mutants of the C file that must each be CONVICTED
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/nowhere_seed_home.c"
ROOT="$(cd "$HERE/../../.." && pwd)"
[ -f "$SRC" ] || { echo "no nowhere_seed_home.c beside: $HERE" >&2; exit 2; }
command -v cc >/dev/null 2>&1 || { echo "FAIL: no C compiler (cc) on this host -- the suite did NOT run" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 on this host -- the suite did NOT run" >&2; exit 2; }
cc --version | head -1
python3 -c 'import sqlite3; print("python sqlite3 module: SQLite", sqlite3.sqlite_version)' || exit 2

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

build() { # $1=source $2=output
  cc -O2 -Wall -Werror "$1" -o "$2" -lsqlite3 2> "$W/cc.err" || { cat "$W/cc.err" >&2; return 1; }
}
build "$SRC" "$W/real" || { echo "FAIL: nowhere_seed_home.c does not build here (missing sqlite3.h / libsqlite3?) -- the suite did NOT run" >&2; exit 2; }

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
eq(){ if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (want '$3', got '$2')"; fi; }

# fixture.py <db> <kind> [serial]: kind = empty (hotseat only) | populated (a desktop item too) | nohotseat |
# check (a CHECK on cellX < 5 so a row can fail mid-file) | noserial_desk (serial only on a DESKTOP row, which
# is populated, so use `deskonly` to make a hotseat-free, desktop-free db whose only row is elsewhere).
cat > "$W/fixture.py" <<'PY'
import sqlite3, sys
path, kind = sys.argv[1], sys.argv[2]
serial = int(sys.argv[3]) if len(sys.argv) > 3 else 7
c = sqlite3.connect(path)
chk = ", CHECK (cellX < 5)" if kind == "check" else ""
c.execute("CREATE TABLE favorites (_id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL DEFAULT '', "
          "intent TEXT, container INTEGER, screen INTEGER, cellX INTEGER NOT NULL, cellY INTEGER, spanX INTEGER, "
          "spanY INTEGER, itemType INTEGER, profileId INTEGER, restored INTEGER" + chk + ")")
def row(container, screen, x, y, prof):
    c.execute("INSERT INTO favorites(title,intent,container,screen,cellX,cellY,spanX,spanY,itemType,profileId,restored) "
              "VALUES ('','dock',?,?,?,?,1,1,0,?,0)", (container, screen, x, y, prof))
if kind != "nohotseat":
    row(-101, 0, 0, 0, serial)
    row(-101, 1, 1, 0, serial + 100)   # a second hotseat row with ANOTHER serial: the first one wins
if kind == "populated":
    row(-100, 0, 2, 2, serial)
if kind == "deskonly":
    c.execute("DELETE FROM favorites")
    row(-102, 0, 0, 0, 55)             # a folder row: neither desktop nor hotseat
c.commit()
PY
fixture() { python3 "$W/fixture.py" "$@" || { echo "fixture failed: $*" >&2; exit 2; }; }
q() { python3 -c 'import sqlite3,sys; print(sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchall())' "$1" "$2"; }

# sfixture.py <db> <kind> (NWP-20261217-08): Launcher3's favorites columns plus rank. kind = full (two listed owners'
# deep-shortcut rows on the desktop and the hotseat, an unlisted owner's, a look-alike package's, one in a desktop folder
# (_id 3, screen 0, cell 3,0), one whose container is an app row, and itemType=0 app rows of the same package) | wal
# (full, in WAL mode, closed cleanly) | folders (the hotseat app rows, a desktop folder, a hotseat folder, a folder
# inside a folder, and one listed shortcut in each plus one in a missing container) | folder (empty plus the desktop
# folder, _id 3) | folderrank (folder plus two rows in it, ranks 1 and 3) | folderrankmax (folder plus rows in it at
# ranks 0, 1 and 2147483647) | notfolder (empty plus an app row as _id 3)
# | empty (the hotseat app rows only)
# | occupied (empty plus rows filling three of the cells the full rows use) | check (empty, with CHECK (cellX < 2)) |
# nohotseat (no -101 row at all) | notable (no favorites table).
# For save-apps (NWP-20270107-09): apps (the hotseat rows plus icons on the desktop and in a desktop and a dock folder, in
# an order that is not the sorted one) | appskinds (the hotseat rows plus rows that are not app icons, each with an intent
# that names an app) | appsbad (one good icon, five rows with no folder on the home screen, two in ignored containers,
# eight intents with no usable package) | appstoken (component and package tokens that disagree) | appsmany <n> (n
# packages, one icon each, highest first, no hotseat row).
cat > "$W/sfixture.py" <<'PY'
import sqlite3, sys
path, kind = sys.argv[1], sys.argv[2]
c = sqlite3.connect(path)
if kind == "wal":
    c.execute("PRAGMA journal_mode=WAL")
if kind == "notable":
    c.execute("CREATE TABLE other (x INTEGER)"); c.commit(); c.close(); sys.exit(0)
chk = ", CHECK (cellX < 2)" if kind == "check" else ""
c.execute("CREATE TABLE favorites (_id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT, intent TEXT, container INTEGER, "
          "screen INTEGER, cellX INTEGER, cellY INTEGER, spanX INTEGER, spanY INTEGER, itemType INTEGER, "
          "appWidgetId INTEGER NOT NULL DEFAULT -1, iconPackage TEXT, iconResource TEXT, icon BLOB, "
          "appWidgetProvider TEXT, modified INTEGER NOT NULL DEFAULT 0, restored INTEGER NOT NULL DEFAULT 0, "
          "profileId INTEGER DEFAULT 0, rank INTEGER NOT NULL DEFAULT 0, options INTEGER NOT NULL DEFAULT 0, "
          "appWidgetSource INTEGER NOT NULL DEFAULT -1" + chk + ")")
def app(container, screen, x, y, pkg, prof):
    c.execute("INSERT INTO favorites(title,intent,container,screen,cellX,cellY,spanX,spanY,itemType,profileId) "
              "VALUES ('',?,?,?,?,?,1,1,0,?)",
              ("#Intent;action=android.intent.action.MAIN;category=android.intent.category.LAUNCHER;"
               "launchFlags=0x10200000;component=%s/.Main;end" % pkg, container, screen, x, y, prof))
def deep(pkg, sid):
    return ("#Intent;action=android.intent.action.MAIN;category=com.android.launcher3.DEEP_SHORTCUT;"
            "package=%s;component=%s/.Main;S.shortcut_id=%s;end" % (pkg, pkg, sid))
def sc(container, screen, x, y, sx, sy, rank, title, intent):
    c.execute("INSERT INTO favorites(title,intent,container,screen,cellX,cellY,spanX,spanY,rank,itemType,profileId) "
              "VALUES (?,?,?,?,?,?,?,?,?,6,7)", (title, intent, container, screen, x, y, sx, sy, rank))
def folder(container, screen, x, y):
    cur = c.execute("INSERT INTO favorites(title,intent,container,screen,cellX,cellY,spanX,spanY,itemType,profileId) "
                    "VALUES ('Box',NULL,?,?,?,?,1,1,2,7)", (container, screen, x, y))
    return cur.lastrowid
def raw(container, x, intent, itemtype=0):
    c.execute("INSERT INTO favorites(title,intent,container,screen,cellX,cellY,spanX,spanY,itemType,profileId) "
              "VALUES ('Label',?,?,0,?,0,1,1,?,7)", (intent, container, x, itemtype))
if kind == "appsmany":
    for i in reversed(range(int(sys.argv[3]))):
        raw(-100, i, "#Intent;component=many.p%d/.Main;end" % i)
if kind not in ("nohotseat", "appsmany"):
    app(-101, 0, 0, 0, "org.example.browser", 7)         # the serial: the FIRST hotseat row, an itemType=0 app row
    app(-101, 1, 1, 0, "com.example.mail", 107)
if kind in ("full", "wal", "folder", "folderrank"):
    assert folder(-100, 0, 3, 0) == 3                    # a desktop folder: _id 3 in every kind that has one
if kind == "notfolder":
    app(-100, 1, 0, 0, "com.example.mail", 7)            # _id 3 is an app row, not a folder
if kind == "folderrankmax":
    assert folder(-100, 0, 3, 0) == 3
    sc(3, 0, 0, 0, 1, 1, 0, "Zero", deep("com.example.mail", "zero-0"))
    sc(3, 0, 1, 0, 1, 1, 1, "Same", deep("com.example.mail", "same-1"))
    sc(3, 0, 2, 0, 1, 1, 2147483647, "Top", deep("com.example.mail", "top-max"))
if kind == "folderrank":
    sc(3, 0, 0, 0, 1, 1, 1, "Same", deep("com.example.mail", "same-1"))
    sc(3, 0, 1, 0, 1, 1, 3, "Last", deep("com.example.mail", "last-3"))
if kind == "folders":
    fd = folder(-100, 0, 3, 0)
    fh = folder(-101, 4, 4, 0)                           # a folder on the dock
    fn = folder(fd, 0, 0, 0)                             # a folder inside a folder: not on the home screen
    sc(fd, 0, 0, 0, 1, 1, 0, "InDesk", deep("org.example.browser", "desk-f"))
    sc(fh, 0, 1, 0, 1, 1, 2, "InDock", deep("org.example.browser", "dock-f"))
    sc(fn, 0, 0, 0, 1, 1, 0, "InNest", deep("org.example.browser", "nest-f"))
    sc(999, 0, 0, 0, 1, 1, 0, "InGone", deep("org.example.browser", "gone-f"))
if kind in ("full", "wal"):
    sc(-100, 0, 1, 1, 1, 1, 0, "Bank", deep("org.example.browser", "bank-1"))
    sc(-101, 2, 2, 0, 1, 1, 2, "News", deep("com.example.reader", "news-2"))
    sc(-100, 0, 2, 2, 1, 1, 0, "Elsewhere", deep("net.example.other", "other-3"))
    sc(-100, 1, 0, 0, 1, 1, 0, "Lookalike", deep("org.example.browser.beta", "beta-4"))
    sc(3, 0, 0, 0, 1, 1, 1, "Foldered", deep("org.example.browser", "folder-5"))
    sc(1, 0, 0, 0, 1, 1, 0, "Apped", deep("org.example.browser", "apped-8"))   # container = an app row's _id
    app(-100, 3, 0, 0, "org.example.browser", 7)          # the browser's own app icon on the desktop
    sc(-100, 1, 2, 3, 2, 1, 0, "Tab\there\nné ☃", deep("org.example.browser", "odd-6"))
    sc(-100, 2, 0, 0, 1, 1, 0, "", deep("org.example.browser", "empty-7"))
if kind == "apps":
    app(-100, 0, 1, 1, "net.example.zed", 7)
    fd = folder(-100, 0, 3, 0)
    fh = folder(-101, 4, 4, 0)
    app(fd, 0, 0, 0, "org.example.browser", 7)           # the browser again, in a folder on the desktop
    app(fh, 0, 0, 0, "com.example.mail2", 7)             # in a folder on the dock; its name starts with another's
    app(fh, 0, 1, 0, "com.example.Zoo", 7)               # by bytes 'Z' sorts before 'm'
if kind == "appskinds":
    fd = folder(-100, 0, 3, 0)
    sc(-100, 0, 1, 1, 1, 1, 0, "Bank", deep("org.example.browser", "bank-1"))
    sc(fd, 0, 0, 0, 1, 1, 0, "Foldered", deep("net.example.only6", "only-6"))
    for t in (1, 2, 4, 5):                               # an old shortcut, a folder, a widget, a custom widget
        raw(-100, t, "#Intent;component=net.example.kind%d/.Main;end" % t, t)
if kind == "appsbad":
    fd = folder(-100, 0, 3, 0)
    fn = folder(fd, 0, 0, 0)                             # a folder inside a folder
    fx = folder(-102, 0, 0, 0)                           # a folder in a container that is not the home screen
    app(999, 0, 0, 0, "net.example.gone", 7)             # no such row
    app(1, 0, 0, 0, "net.example.inapp", 7)              # an app row's _id
    app(fn, 0, 0, 0, "net.example.nested", 7)
    app(fx, 0, 0, 0, "net.example.away", 7)
    raw(998, 0, "#Intent;end")                           # no folder and no package: nofolder only
    app(-102, 0, 0, 0, "net.example.ignored", 7)
    app(0, 0, 0, 0, "net.example.ignored", 7)
    raw(-100, 1, "#Intent;action=android.intent.action.MAIN;end")
    raw(-100, 2, None)
    raw(-100, 3, "#Intent;component=nodot/.Main;end")
    raw(-100, 4, "#Intent;package=nodot;end")
    raw(-100, 5, "#Intent;package=net.example.fallback;component=nodot/.Main;end")   # never the package instead
    raw(-100, 6, "#Intent;component=net.example.noslash;end")
    raw(-100, 7, "#Intent;component=net.example.open/.Main")
    raw(-100, 8, "#Intent;component=net.example.nul\0x/.Main;end")
if kind == "appstoken":
    raw(-100, 1, "#Intent;package=net.example.token;component=net.example.comp/net.example.other.Main;end")
    raw(-100, 2, "#Intent;package=net.example.alone;end")
    raw(-100, 3, "#Intent;component=net.example.first/.Main;SEL;component=net.example.second/.Main;end")
    raw(-100, 4, "#Intent;package=net.example.pfirst;SEL;package=net.example.psecond;end")
if kind == "occupied":
    app(-100, 0, 1, 1, "com.example.mail", 7)            # on Bank's cell
    app(-100, 1, 3, 3, "com.example.mail", 7)            # on the right half of odd-6's 2x1 cell
    app(-100, 1, 4, 3, "com.example.mail", 7)            # beside it, overlapping nothing
    app(-101, 2, 0, 0, "com.example.mail", 7)            # hotseat screen 2: News's slot; same screen/cell as empty-7
    app(12, 2, 0, 0, "com.example.mail", 7)              # in a folder, at empty-7's coordinates
c.commit()
c.close()
PY
sfixture() { python3 "$W/sfixture.py" "$@" || { echo "sfixture failed: $*" >&2; exit 2; }; }
# n1 <log> <cmd...>: runs one new-mode invocation, appends its stdout and stderr to <log> for the N1 scan; rc in $RC,
# stdout in $OUT.
# stderr alone is also appended to <log>.se, for the N1 folder-id scan (stdout's counts are numbers too).
n1() { local log="$1"; shift; OUT="$("$@" 2>"$log.err")"; RC=$?; { printf '%s\n' "$OUT"; cat "$log.err"; } >> "$log"; cat "$log.err" >> "$log.se"; }

run_suite() { # $1=binary
  local T="$1" db out err rc d
  d="$W/case"; rm -rf "$d"; mkdir -p "$d"
  db="$d/launcher.db"

  # ---- seeding -------------------------------------------------------------------------------------------------
  printf '# header\n\n1|0|0|app.one|app.one.Main\n 1|1|0|app.two|app.two.Main\n1|2|3|app.three|app.three.Main\n' > "$d/desc"
  fixture "$db" empty 7
  out="$("$T" "$db" "$d/desc" 2>"$d/err")"; rc=$?
  eq "empty workspace: exit 0" "$rc" 0
  eq "empty workspace: stdout is 'seeded 3'" "$out" "seeded 3"
  eq "empty workspace: stderr is empty" "$(cat "$d/err")" ""
  eq "three rows at container -100" "$(q "$db" 'SELECT count(*) FROM favorites WHERE container=-100')" "[(3,)]"
  eq "rows carry the FIRST hotseat row's profileId" "$(q "$db" 'SELECT DISTINCT profileId FROM favorites WHERE container=-100')" "[(7,)]"
  eq "rows carry the screen/cell and span 1x1, itemType 0, restored 0" \
     "$(q "$db" 'SELECT screen,cellX,cellY,spanX,spanY,itemType,restored FROM favorites WHERE container=-100 ORDER BY _id')" \
     "[(1, 0, 0, 1, 1, 0, 0), (1, 1, 0, 1, 1, 0, 0), (1, 2, 3, 1, 1, 0, 0)]"
  eq "the exact intent string" "$(q "$db" "SELECT intent FROM favorites WHERE cellX=2 AND container=-100")" \
     "[('#Intent;action=android.intent.action.MAIN;category=android.intent.category.LAUNCHER;launchFlags=0x10200000;component=app.three/app.three.Main;end',)]"
  eq "the hotseat rows are untouched" "$(q "$db" 'SELECT count(*) FROM favorites WHERE container=-101')" "[(2,)]"

  fixture "$d/p.db" populated 7
  out="$("$T" "$d/p.db" "$d/desc" 2>"$d/err")"; rc=$?
  eq "populated workspace: exit 0" "$rc" 0
  eq "populated workspace: skip line" "$out" "skip: workspace already has 1 item(s)"
  eq "populated workspace: no rows added" "$(q "$d/p.db" 'SELECT count(*) FROM favorites')" "[(3,)]"

  # ---- the exit-code contract ------------------------------------------------------------------------------------
  fixture "$d/n.db" nohotseat
  "$T" "$d/n.db" "$d/desc" >"$d/out" 2>"$d/err"; rc=$?
  eq "no hotseat: exit 5" "$rc" 5
  eq "no hotseat: no stdout" "$(cat "$d/out")" ""
  fixture "$d/o.db" deskonly
  "$T" "$d/o.db" "$d/desc" >/dev/null 2>&1; rc=$?
  eq "a serial only on a non-hotseat row: exit 5" "$rc" 5
  fixture "$d/m.db" empty 7
  "$T" "$d/m.db" "$d/none" >/dev/null 2>&1; rc=$?
  eq "missing descriptor: exit 4" "$rc" 4
  eq "missing descriptor: nothing written" "$(q "$d/m.db" 'SELECT count(*) FROM favorites WHERE container=-100')" "[(0,)]"
  "$T" "$d/nodir/launcher.db" "$d/desc" >/dev/null 2>&1; rc=$?
  eq "db inside a directory that does not exist: exit 3" "$rc" 3
  "$T" "$d/missing.db" "$d/desc" >/dev/null 2>&1; rc=$?
  eq "missing launcher.db in an existing dir: exit 3" "$rc" 3
  [ ! -e "$d/missing.db" ] && ok "... and no db file was created" \
                           || no "... a stray db file was created for the missing launcher.db"
  "$T" >/dev/null 2>&1; rc=$?
  eq "no arguments: exit 2" "$rc" 2
  "$T" a b c >/dev/null 2>&1; rc=$?
  eq "three arguments: exit 2" "$rc" 2

  # ---- the descriptor parser ---------------------------------------------------------------------------------------
  printf '# only a comment\n||1|p|c\n\n' > "$d/dead"
  fixture "$d/z.db" empty 7
  out="$("$T" "$d/z.db" "$d/dead" 2>"$d/err")"; rc=$?
  eq "no usable line: exit 0" "$rc" 0
  eq "no usable line: empty stdout" "$out" ""
  eq "no usable line: stderr says so, with the malformed count" "$(cat "$d/err")" "seed-home: descriptor yielded no rows (1 malformed)"
  eq "no usable line: nothing committed" "$(q "$d/z.db" 'SELECT count(*) FROM favorites')" "[(2,)]"

  printf '1|0|0|app.good|app.good.Main\n1|bad|0|app.bad|app.bad.Main\n' > "$d/mix"
  fixture "$d/x.db" empty 7
  out="$("$T" "$d/x.db" "$d/mix" 2>"$d/err")"; rc=$?
  eq "one good + one malformed: exit 0" "$rc" 0
  eq "one good + one malformed: stdout 'seeded 1' only" "$out" "seeded 1"
  eq "one good + one malformed: the count is on stderr" "$(cat "$d/err")" "seed-home: 1 malformed line(s) skipped"

  local line
  for line in '||1|p|c' '1||2|p|c' '1|2||p|c' '1|2|3|p|c|x' '1|2|3|p|c|' '1|2|p|c' '-1|0|0|p|c' '1|x|0|p|c'; do
    printf '%s\n' "$line" > "$d/one"
    rm -f "$d/l.db"; fixture "$d/l.db" empty 7
    out="$("$T" "$d/l.db" "$d/one" 2>"$d/err")"; rc=$?
    eq "'$line' is malformed (exit 0, empty stdout)" "$rc/$out" "0/"
    eq "'$line' commits no row" "$(q "$d/l.db" 'SELECT count(*) FROM favorites WHERE container=-100')" "[(0,)]"
    eq "'$line' is counted in stderr" "$(cat "$d/err")" "seed-home: descriptor yielded no rows (1 malformed)"
  done

  # ---- one transaction ---------------------------------------------------------------------------------------------
  printf '1|0|0|app.a|app.a.M\n1|1|0|app.b|app.b.M\n1|9|0|app.c|app.c.M\n1|2|0|app.d|app.d.M\n' > "$d/tx"
  fixture "$d/c.db" check 7
  "$T" "$d/c.db" "$d/tx" >"$d/out" 2>"$d/err"; rc=$?
  eq "a row violating a CHECK mid-file: exit 6" "$rc" 6
  eq "... no stdout" "$(cat "$d/out")" ""
  eq "... ZERO rows committed" "$(q "$d/c.db" 'SELECT count(*) FROM favorites WHERE container=-100')" "[(0,)]"

  # ---- every committed Endospore descriptor ------------------------------------------------------------------------
  local f dev n
  n=0
  for f in "$ROOT"/editions/endospore/devices/*/vendor/etc/default-home; do
    [ -f "$f" ] || continue
    n=$((n+1)); dev="$(basename "$(dirname "$(dirname "$(dirname "$f")")")")"
    rm -f "$d/r.db"; fixture "$d/r.db" empty 7
    out="$("$T" "$d/r.db" "$f" 2>"$d/err")"; rc=$?
    eq "[$dev] default-home exits 0" "$rc" 0
    eq "[$dev] default-home reports no malformed line" "$(cat "$d/err")" ""
    case "$out" in "seeded "[1-9]*) ok "[$dev] default-home seeds rows ($out)" ;; *) no "[$dev] default-home seeded nothing ('$out')" ;; esac
    eq "[$dev] every seeded row is on screen 1 or later" "$(q "$d/r.db" 'SELECT count(*) FROM favorites WHERE container=-100 AND screen<1')" "[(0,)]"
  done
  eq "fourteen committed default-home descriptors found" "$n" 14

  shortcut_cases "$T"
  app_cases "$T"
}

shortcut_cases() { # $1=binary (NWP-20261217-08: save-shortcuts / put-shortcuts)
  local T="$1" d log src out rows s c i
  d="$W/sc"; rm -rf "$d"; mkdir -p "$d"
  log="$d/n1.log"; : > "$log"; : > "$log.se"
  printf 'org.example.browser\ncom.example.reader\nnot a package\n..bad\n' > "$d/owners"
  src="$d/launcher.db"; sfixture "$src" full

  # ---- S1, S2: what save writes ------------------------------------------------------------------------------------
  eq "S1 control: the fixture holds the unlisted and look-alike owners' deep shortcuts" \
     "$(q "$src" "SELECT count(*) FROM favorites WHERE itemType=6 AND (intent LIKE '%package=net.example.other;%' OR intent LIKE '%package=org.example.browser.beta;%')")" "[(2,)]"
  n1 "$log" "$T" save-shortcuts "$src" "$d/owners" "$d/out"
  eq "S1 save: exit 0" "$RC" 0
  eq "S1 save: stdout counts (5 saved, 1 of them in a folder, 2 bad owner lines, 1 not in a folder)" "$OUT" "saved 5 infolder 1 badowner 2 nofolder 1"
  eq "S1 save: the lines' owners, versions and containers, in _id order" "$(cut -f1-3 "$d/out" | tr '\t\n' ' |')" \
     "org.example.browser v1 -100|com.example.reader v1 -101|org.example.browser v2 3|org.example.browser v1 -100|org.example.browser v1 -100|"
  eq "S1 save: <out> is mode 0600" "$(stat -c %a "$d/out")" "600"
  eq "S1 save: the first line, byte for byte" "$(head -1 "$d/out")" \
     "$(python3 -c 'import sys; t=b"Bank"; i=b"#Intent;action=android.intent.action.MAIN;category=com.android.launcher3.DEEP_SHORTCUT;package=org.example.browser;component=org.example.browser/.Main;S.shortcut_id=bank-1;end"; sys.stdout.write("org.example.browser\tv1\t-100\t0\t1\t1\t1\t1\t0\t%s\t%s" % (t.hex(), i.hex()))')"
  eq "S1 save: the hotseat line keeps its screen, cell and rank" "$(sed -n 2p "$d/out" | cut -f3-9 | tr '\t' ' ')" "-101 2 2 0 1 1 2"
  eq "S1 save: an empty title is an empty field" "$(sed -n 5p "$d/out" | cut -f10)" ""
  eq "S1 save: no .tmp is left beside <out>" "$(ls "$d" | grep -c 'out\.tmp')" "0"
  eq "S2 save: the folder row is ONE v2 line, byte for byte (its folder's id, then the folder's own cell)" \
     "$(awk -F'\t' '$2 == "v2"' "$d/out")" \
     "$(python3 -c 'import sys; t=b"Foldered"; i=b"#Intent;action=android.intent.action.MAIN;category=com.android.launcher3.DEEP_SHORTCUT;package=org.example.browser;component=org.example.browser/.Main;S.shortcut_id=folder-5;end"; sys.stdout.write("org.example.browser\tv2\t3\t0\t0\t0\t1\t1\t1\t%s\t%s\t-100\t0\t3\t0" % (t.hex(), i.hex()))')"
  eq "S2 save: every v1 line has 11 fields and a home-screen container" \
     "$(awk -F'\t' '$2 == "v1" && (NF != 11 || ($3 != -100 && $3 != -101))' "$d/out" | wc -l)" "0"
  eq "S2 save: the row in an app row's container is not written" "$(grep -c "$(printf '%s' Apped | od -An -tx1 | tr -d ' \n')" "$d/out")" "0"
  # the v1 lines alone, for the cases written before v2 (S3, P1-P6)
  awk -F'\t' '$2 == "v1"' "$d/out" > "$d/v1"
  sfixture "$d/fs.db" folders
  n1 "$log" "$T" save-shortcuts "$d/fs.db" "$d/owners" "$d/fout"
  eq "S2 save: a desktop and a dock folder saved; a missing and a nested folder counted nofolder" \
     "$RC/$OUT" "0/saved 2 infolder 2 badowner 2 nofolder 2"
  eq "S2 save: the dock folder's line carries -101 and its slot" "$(grep "$(printf InDock | od -An -tx1 | tr -d ' \n')" "$d/fout" | cut -f2,12-15 | tr '\t' ' ')" "v2 -101 4 4 0"

  # ---- S3: a hard title round-trips save -> put byte for byte ------------------------------------------------------
  eq "S3 save: the hard title's field is lower-case hex" "$(sed -n 4p "$d/out" | cut -f10)" \
     "$(python3 -c 'import sys; sys.stdout.write("Tab\there\nné ☃".encode().hex())')"
  sfixture "$d/to.db" empty
  n1 "$log" "$T" put-shortcuts "$d/to.db" org.example.browser "$d/v1"
  eq "S3 put: exit 0, 3 put" "$RC/$OUT" "0/put 3 dup 0 occupied 0 malformed 0"
  s="SELECT hex(title),hex(intent),container,screen,cellX,cellY,spanX,spanY,rank FROM favorites WHERE itemType=6 AND container IN (-100,-101) AND intent LIKE '%package=org.example.browser;%' ORDER BY _id"
  eq "S3 round trip: title, intent and geometry identical" "$(q "$d/to.db" "$s")" "$(q "$src" "$s")"

  # ---- S4: save writes nothing (rollback journal) ------------------------------------------------------------------
  c="$(sha256sum < "$src")"
  n1 "$log" "$T" save-shortcuts "$src" "$d/owners" "$d/out2"
  eq "S4 save twice: same stdout" "$OUT" "saved 5 infolder 1 badowner 2 nofolder 1"
  eq "S4 save: the db file's bytes are unchanged" "$(sha256sum < "$src")" "$c"
  eq "S4 save: no journal left beside the db" "$(ls "$d" | grep -c 'launcher\.db-')" "0"

  # ---- S5: a WAL-mode db is left with no -wal and no -shm ----------------------------------------------------------
  mkdir -p "$d/wal"; sfixture "$d/wal/launcher.db" wal
  eq "S5 control: the fixture is in WAL mode" "$(q "$d/wal/launcher.db" 'PRAGMA journal_mode')" "[('wal',)]"
  rm -f "$d/wal/launcher.db-wal" "$d/wal/launcher.db-shm"   # the PRAGMA's own read just made them; the fixture closed clean
  c="$(q "$d/wal/launcher.db" 'SELECT * FROM favorites ORDER BY _id')"
  n1 "$log" "$T" save-shortcuts "$d/wal/launcher.db" "$d/owners" "$d/out3"
  eq "S5 save on WAL: exit 0 and the same counts" "$RC/$OUT" "0/saved 5 infolder 1 badowner 2 nofolder 1"
  eq "S5 save on WAL: no launcher.db-wal or -shm left" "$(ls "$d/wal" | tr '\n' ' ')" "launcher.db "
  eq "S5 save on WAL: the rows are unchanged" "$(q "$d/wal/launcher.db" 'SELECT * FROM favorites ORDER BY _id')" "$c"
  rm -f "$d/wal/launcher.db-wal" "$d/wal/launcher.db-shm"

  # ---- save's exit codes ---------------------------------------------------------------------------------------------
  cp "$d/out" "$d/keep"
  n1 "$log" "$T" save-shortcuts "$d/missing.db" "$d/owners" "$d/keep"
  eq "save: missing db -> exit 3, no stdout" "$RC/$OUT" "3/"
  [ ! -e "$d/missing.db" ] && ok "save: ... and no db file was created" || no "save: a db file was created"
  n1 "$log" "$T" save-shortcuts "$src" "$d/none" "$d/keep"
  eq "save: missing owners -> exit 4" "$RC/$OUT" "4/"
  eq "save: ... and the previous <out> is kept" "$(cmp -s "$d/out" "$d/keep" && echo same)" "same"
  n1 "$log" "$T" save-shortcuts "$src" "$d/owners" "$d/nodir/out"
  eq "save: <out> in a missing dir -> exit 4" "$RC/$OUT" "4/"
  sfixture "$d/nt.db" notable
  n1 "$log" "$T" save-shortcuts "$d/nt.db" "$d/owners" "$d/keep"
  eq "save: no favorites table -> exit 6, <out> kept, no .tmp" "$RC/$OUT/$(cmp -s "$d/out" "$d/keep" && echo same)/$(ls "$d" | grep -c 'keep\.tmp')" "6//same/0"
  python3 -c 'import sys; sys.stdout.write("".join("a.p%d\n" % i for i in range(4096)))' > "$d/o4096"
  n1 "$log" "$T" save-shortcuts "$src" "$d/o4096" "$d/o1"
  eq "save: 4096 owners is the cap, accepted" "$RC/$OUT" "0/saved 0 infolder 0 badowner 0 nofolder 0"
  eq "save: ... an empty capture is an empty 0600 file" "$(wc -c < "$d/o1")/$(stat -c %a "$d/o1")" "0/600"
  printf 'org.example.browser\n' >> "$d/o4096"
  n1 "$log" "$T" save-shortcuts "$src" "$d/o4096" "$d/keep"
  eq "save: 4097 owners -> exit 4, <out> kept" "$RC/$OUT/$(cmp -s "$d/out" "$d/keep" && echo same)" "4//same"

  # ---- P1, P2, P3: put -------------------------------------------------------------------------------------------------
  sfixture "$d/p.db" empty
  n1 "$log" "$T" put-shortcuts "$d/p.db" org.example.browser "$d/v1"
  eq "P1 put: exit 0, 3 put" "$RC/$OUT" "0/put 3 dup 0 occupied 0 malformed 0"
  eq "P1 put: itemType 6, the FIRST hotseat row's serial, restored 0" \
     "$(q "$d/p.db" 'SELECT DISTINCT itemType,profileId,restored FROM favorites WHERE itemType=6')" "[(6, 7, 0)]"
  eq "P2 put: only P's lines (3 rows, all of P)" \
     "$(q "$d/p.db" "SELECT count(*), sum(intent LIKE '%;package=org.example.browser;%') FROM favorites WHERE itemType=6")" "[(3, 3)]"
  n1 "$log" "$T" put-shortcuts "$d/p.db" com.example.reader "$d/v1"
  eq "P2 put: the other owner's hotseat line, on its own" "$RC/$OUT" "0/put 1 dup 0 occupied 0 malformed 0"
  eq "P2 put: ... at its hotseat slot and rank" "$(q "$d/p.db" "SELECT container,screen,cellX,rank FROM favorites WHERE intent LIKE '%news-2%'")" "[(-101, 2, 2, 2)]"
  n1 "$log" "$T" put-shortcuts "$d/p.db" org.example.browser "$d/v1"
  eq "P3 put again: put 0 dup 3" "$RC/$OUT" "0/put 0 dup 3 occupied 0 malformed 0"
  eq "P3 put again: still 4 shortcut rows" "$(q "$d/p.db" 'SELECT count(*) FROM favorites WHERE itemType=6')" "[(4,)]"

  # ---- P4: occupied cells --------------------------------------------------------------------------------------------
  sfixture "$d/oc.db" occupied
  n1 "$log" "$T" put-shortcuts "$d/oc.db" org.example.browser "$d/v1"
  eq "P4 put: two desktop cells taken (one by a 2x1 overlap), empty-7 inserted beside a hotseat row at its coordinates" \
     "$RC/$OUT" "0/put 1 dup 0 occupied 2 malformed 0"
  eq "P4 put: the inserted row is empty-7" "$(q "$d/oc.db" "SELECT screen,cellX,cellY FROM favorites WHERE itemType=6")" "[(2, 0, 0)]"
  n1 "$log" "$T" put-shortcuts "$d/oc.db" com.example.reader "$d/v1"
  eq "P4 put: a hotseat slot taken on the same screen" "$RC/$OUT" "0/put 0 dup 0 occupied 1 malformed 0"

  # ---- P5: malformed lines -------------------------------------------------------------------------------------------
  python3 - "$d/out" "$d/bad" <<'PY'
import sys
good = open(sys.argv[1]).read().split("\n")[0].split("\t")
def L(f): return "\t".join(f)
def w(i, v): f = list(good); f[i] = v; return L(f)
other = good[10].replace("6f72672e6578616d706c652e62726f77736572", "6e65742e6578616d706c652e6f74686572")  # package=net.example.other
lines = [
    L(good[:10]),                 # 10 fields
    L(good + ["x"]),              # 12 fields
    w(1, "v2"),                   # version
    w(9, "abc"),                  # odd hex
    w(9, "4A"),                   # upper-case hex
    w(9, "zz"),                   # not hex
    w(10, ""),                    # empty intent
    w(3, "x"),                    # screen not a number
    w(3, ""),                     # screen empty
    w(3, "99999999999999999999"), # overflow
    w(2, "-102"),                 # not desktop/hotseat
    w(2, "12"),                   # a folder
    w(6, "0"),                    # span 0
    w(4, "-1"),                   # negative cell
    w(10, other),                 # an intent naming another package
    "org.example.browser",        # one field
    w(9, "41\x00zz"),             # an embedded NUL hides bad hex from strlen (RF-001)
    w(10, good[10] + "\x00zz"),   # the same in the intent
    w(1, "v1\x00x"),              # ... in the version
    w(3, good[3] + "\x00x"),      # ... in a number
    w(0, "org.example.browser\x00x"),  # a NUL in the owner field: another owner's line, not counted
    w(0, "com.example.reader"),   # another owner's line: ignored, not counted
    w(4, "5"),                    # the good line moved to a free cell: inserted
]
open(sys.argv[2], "w").write("\n".join(lines) + "\n")
PY
  sfixture "$d/m.db" empty
  n1 "$log" "$T" put-shortcuts "$d/m.db" org.example.browser "$d/bad"
  eq "P5 put: 20 malformed counted (4 hold a NUL), the other owners' lines not, the good line put" "$RC/$OUT" "0/put 1 dup 0 occupied 0 malformed 20"
  eq "P5 put: one shortcut row" "$(q "$d/m.db" 'SELECT count(*) FROM favorites WHERE itemType=6')" "[(1,)]"

  # ---- P6, P7 and put's exit codes -----------------------------------------------------------------------------------
  sfixture "$d/ck.db" check
  n1 "$log" "$T" put-shortcuts "$d/ck.db" org.example.browser "$d/v1"
  eq "P6 put: a CHECK failing the second row -> exit 6, no stdout" "$RC/$OUT" "6/"
  eq "P6 put: ... nothing committed" "$(q "$d/ck.db" 'SELECT count(*) FROM favorites WHERE itemType=6')" "[(0,)]"
  sfixture "$d/nh.db" nohotseat
  n1 "$log" "$T" put-shortcuts "$d/nh.db" org.example.browser "$d/out"
  eq "P7 put: no -101 row -> exit 5, no stdout" "$RC/$OUT" "5/"
  eq "P7 put: ... nothing inserted" "$(q "$d/nh.db" 'SELECT count(*) FROM favorites')" "[(0,)]"
  n1 "$log" "$T" put-shortcuts "$d/m.db" org.example.browser "$d/none"
  eq "put: missing rows -> exit 4" "$RC/$OUT" "4/"
  n1 "$log" "$T" put-shortcuts "$d/missing.db" org.example.browser "$d/out"
  eq "put: missing db -> exit 3, none created" "$RC/$OUT/$([ -e "$d/missing.db" ] && echo made)" "3//"
  n1 "$log" "$T" put-shortcuts "$d/nt.db" org.example.browser "$d/out"
  eq "put: no favorites table -> exit 6" "$RC/$OUT" "6/"
  n1 "$log" "$T" put-shortcuts "$d/m.db" "not;a package" "$d/out"
  eq "put: an owner that is not a package name -> exit 2" "$RC/$OUT" "2/"
  n1 "$log" "$T" put-shortcuts "$d/m.db" org.example.browser
  eq "put with one argument short -> exit 2" "$RC" 2
  n1 "$log" "$T" save-shortcuts "$src" "$d/owners" "$d/out" extra
  eq "save with one argument extra -> exit 2" "$RC" 2
  n1 "$log" "$T" shortcuts "$src" "$d/owners" "$d/out"
  eq "an unknown mode word -> exit 2" "$RC" 2

  # ---- F1-F6: a folder row put back (NWP-20261230-23) -----------------------------------------------------------------
  awk -F'\t' '$2 == "v2"' "$d/out" > "$d/v2"
  s="SELECT container,screen,cellX,cellY,spanX,spanY,rank,itemType,profileId,restored FROM favorites WHERE intent LIKE '%folder-5%'"
  sfixture "$d/f1.db" folder
  n1 "$log" "$T" put-shortcuts "$d/f1.db" org.example.browser "$d/v2"
  eq "F1 put: a v2 line into its existing folder" "$RC/$OUT" "0/put 1 dup 0 occupied 0 malformed 0"
  eq "F1 put: container = the folder's id, the saved cell, span and rank" "$(q "$d/f1.db" "$s")" "[(3, 0, 0, 0, 1, 1, 1, 6, 7, 0)]"
  sfixture "$d/f1n.db" notfolder
  n1 "$log" "$T" put-shortcuts "$d/f1n.db" org.example.browser "$d/v2"
  eq "F1 put: an _id that is not a folder (itemType=0) is no folder: nothing lands in it" \
     "$RC/$OUT/$(q "$d/f1n.db" "SELECT count(*) FROM favorites WHERE container=3")" "0/put 1 dup 0 occupied 0 malformed 0/[(0,)]"

  sfixture "$d/f2.db" folder
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("DELETE FROM favorites WHERE _id=3"); c.commit()' "$d/f2.db"
  n1 "$log" "$T" put-shortcuts "$d/f2.db" org.example.browser "$d/v2"
  eq "F2 put: the folder gone -> put 1" "$RC/$OUT" "0/put 1 dup 0 occupied 0 malformed 0"
  eq "F2 put: on the folder's old desktop cell, 1x1, rank 0" "$(q "$d/f2.db" "$s")" "[(-100, 0, 3, 0, 1, 1, 0, 6, 7, 0)]"
  sfixture "$d/f2h.db" empty
  n1 "$log" "$T" put-shortcuts "$d/f2h.db" org.example.browser "$d/fout"
  eq "F2 put: the save's two folder lines, both folders gone" "$RC/$OUT" "0/put 2 dup 0 occupied 0 malformed 0"
  eq "F2 put: a dock folder gone -> its dock slot; a desktop folder gone -> its desktop cell" \
     "$(q "$d/f2h.db" "SELECT container,screen,cellX,cellY,spanX,spanY,rank FROM favorites WHERE itemType=6 ORDER BY _id")" \
     "[(-100, 0, 3, 0, 1, 1, 0), (-101, 4, 4, 0, 1, 1, 0)]"

  sfixture "$d/f3.db" folder
  python3 -c 'import sqlite3,sys; c=sqlite3.connect(sys.argv[1]); c.execute("UPDATE favorites SET itemType=0 WHERE _id=3"); c.commit()' "$d/f3.db"
  n1 "$log" "$T" put-shortcuts "$d/f3.db" org.example.browser "$d/v2"
  eq "F3 put: the folder gone and its cell taken -> occupied 1" "$RC/$OUT" "0/put 0 dup 0 occupied 1 malformed 0"
  eq "F3 put: nothing inserted" "$(q "$d/f3.db" 'SELECT count(*) FROM favorites WHERE itemType=6')" "[(0,)]"

  sfixture "$d/f4.db" folderrank
  n1 "$log" "$T" put-shortcuts "$d/f4.db" org.example.browser "$d/v2"
  eq "F4 put: rank 1 taken in the folder -> still put, never occupied" "$RC/$OUT" "0/put 1 dup 0 occupied 0 malformed 0"
  eq "F4 put: ... at max(rank in the folder)+1" "$(q "$d/f4.db" "SELECT container,rank FROM favorites WHERE intent LIKE '%folder-5%'")" "[(3, 4)]"
  sfixture "$d/f4m.db" folderrankmax
  n1 "$log" "$T" put-shortcuts "$d/f4m.db" org.example.browser "$d/v2"
  eq "F4 put: max rank 2147483647 in the folder -> still put, never occupied" "$RC/$OUT" "0/put 1 dup 0 occupied 0 malformed 0"
  eq "F4 put: ... at the lowest free rank, no rank shared" \
     "$(q "$d/f4m.db" "SELECT rank FROM favorites WHERE intent LIKE '%folder-5%'")/$(q "$d/f4m.db" "SELECT count(*) FROM (SELECT rank FROM favorites WHERE container=3 GROUP BY rank HAVING count(*) > 1)")" \
     "[(2,)]/[(0,)]"

  python3 - "$d/v2" "$d/f5" <<'PY'
import sys
good = open(sys.argv[1]).read().split("\n")[0].split("\t")
def L(f): return "\t".join(f)
def w(i, v): f = list(good); f[i] = v; return L(f)
lines = [
    L(good[:14]),                 # 14 fields
    L(good + ["0"]),              # 16 fields
    w(11, "-102"),                # folder container not desktop/hotseat
    w(11, "-99"),                 # ... nor this
    w(2, "0"),                    # folder id 0
    w(2, "-100"),                 # a home-screen container as the folder id
    w(1, "v1"),                   # a v1 tag on 15 fields
    w(14, "-1"),                  # negative folder cell
]
open(sys.argv[2], "w").write("\n".join(lines) + "\n")
PY
  sfixture "$d/f5.db" folder
  n1 "$log" "$T" put-shortcuts "$d/f5.db" org.example.browser "$d/f5"
  eq "F5 put: 14 or 16 fields, a folder container -102 or -99, a folder id 0 or -100, v1 on 15 fields, a negative folder cell: all malformed" \
     "$RC/$OUT" "0/put 0 dup 0 occupied 0 malformed 8"
  eq "F5 put: nothing inserted" "$(q "$d/f5.db" 'SELECT count(*) FROM favorites WHERE itemType=6')" "[(0,)]"

  # F6: a v1 line as the tool before NWP-20261230-23 wrote it goes in and comes out byte for byte.
  python3 -c 'import sys; t=b"Bank"; i=b"#Intent;action=android.intent.action.MAIN;category=com.android.launcher3.DEEP_SHORTCUT;package=org.example.browser;component=org.example.browser/.Main;S.shortcut_id=bank-1;end"; sys.stdout.write("org.example.browser\tv1\t-100\t0\t1\t1\t1\t1\t0\t%s\t%s\n" % (t.hex(), i.hex()))' > "$d/f6"
  sfixture "$d/f6.db" empty
  n1 "$log" "$T" put-shortcuts "$d/f6.db" org.example.browser "$d/f6"
  eq "F6 put: the old v1 line is put" "$RC/$OUT" "0/put 1 dup 0 occupied 0 malformed 0"
  printf 'org.example.browser\n' > "$d/f6.own"
  n1 "$log" "$T" save-shortcuts "$d/f6.db" "$d/f6.own" "$d/f6.out"
  eq "F6 save: one v1 line, no folder" "$RC/$OUT" "0/saved 1 infolder 0 badowner 0 nofolder 0"
  eq "F6 round trip: the v1 line byte for byte" "$(cmp -s "$d/f6" "$d/f6.out" && echo same)" "same"

  # ---- N1: no package, title, intent or folder id on stdout or stderr ------------------------------------------------
  eq "N1 control: the scanned output is not empty" "$( [ -s "$log" ] && echo yes)" "yes"
  for s in org.example.browser com.example.reader net.example.other Bank News Lookalike Foldered Apped InDock "Tab" \
           "S.shortcut_id" "#Intent" "DEEP_SHORTCUT" "$d" "no such" "table"; do
    i="$(grep -cF -- "$s" "$log")"
    eq "N1 no '$s' on stdout or stderr" "$i" "0"
  done
  eq "N1 control: stderr was captured" "$( [ -s "$log.se" ] && echo yes)" "yes"
  # the folder ids of the fixtures (3, and the folders kind's 3, 4 and 5) never appear on stderr as a number
  eq "N1 no folder id on stderr" "$(grep -cwE -e '3' -e '4' -e '5' -e '999' "$log.se")" "0"
}

app_cases() { # $1=binary (NWP-20270107-09: save-apps)
  local T="$1" d log c s u
  d="$W/ap"; rm -rf "$d"; mkdir -p "$d/wal"
  log="$d/a8.log"; : > "$log"; : > "$log.se"

  # ---- A1: the list ----------------------------------------------------------------------------------------------------
  sfixture "$d/a1.db" apps
  n1 "$log" "$T" save-apps "$d/a1.db" "$d/out"
  eq "A1 desktop, dock and both folders: exit 0 and the counts" "$RC/$OUT" "0/apps 6 packages 5 nofolder 0 badrow 0"
  printf 'com.example.Zoo\t1\ncom.example.mail\t1\ncom.example.mail2\t1\nnet.example.zed\t1\norg.example.browser\t2\n' > "$d/want"
  eq "A1 <out> byte for byte: sorted by bytes, two icons of one app as 2" "$(cmp "$d/want" "$d/out" 2>&1 && echo same)" "same"

  # ---- A2: only itemType=0 ---------------------------------------------------------------------------------------------
  sfixture "$d/a2.db" appskinds
  n1 "$log" "$T" save-apps "$d/a2.db" "$d/o2"
  eq "A2 shortcuts, folders and widgets are not counted" "$RC/$OUT/$(tr '\t\n' ' |' < "$d/o2")" \
     "0/apps 2 packages 2 nofolder 0 badrow 0/com.example.mail 1|org.example.browser 1|"

  # ---- A3: nofolder and badrow -----------------------------------------------------------------------------------------
  sfixture "$d/a3.db" appsbad
  n1 "$log" "$T" save-apps "$d/a3.db" "$d/o3"
  eq "A3 five rows with no folder, eight with no usable package, two ignored containers" "$RC/$OUT" \
     "0/apps 2 packages 2 nofolder 5 badrow 8"
  eq "A3 none of them is listed" "$(tr '\t\n' ' |' < "$d/o3")" "com.example.mail 1|org.example.browser 1|"

  # ---- A4: which token names the app -----------------------------------------------------------------------------------
  sfixture "$d/a4.db" appstoken
  n1 "$log" "$T" save-apps "$d/a4.db" "$d/o4"
  eq "A4 the component wins, a package token alone is read, the first token of each kind counts" \
     "$RC/$(tr '\t\n' ' |' < "$d/o4")" \
     "0/com.example.mail 1|net.example.alone 1|net.example.comp 1|net.example.first 1|net.example.pfirst 1|org.example.browser 1|"

  # ---- A5: nothing is written to the db --------------------------------------------------------------------------------
  c="$(sha256sum < "$d/a1.db")"
  n1 "$log" "$T" save-apps "$d/a1.db" "$d/o5"
  eq "A5 rollback journal: the db file's bytes are unchanged, no journal left" \
     "$RC/$(sha256sum < "$d/a1.db")/$(ls "$d" | grep -c 'a1\.db-')" "0/$c/0"
  # A WAL db as a killed launcher leaves it: one icon is in the -wal only (copied while the writer is still open).
  sfixture "$d/w.db" wal
  python3 - "$d/w.db" "$d/wal/launcher.db" <<'PY'
import shutil, sqlite3, sys
src, dst = sys.argv[1:3]
c = sqlite3.connect(src)
c.execute("PRAGMA wal_autocheckpoint=0")
c.execute("INSERT INTO favorites(title,intent,container,screen,cellX,cellY,spanX,spanY,itemType,profileId) "
          "VALUES ('','#Intent;component=net.example.inwal/.Main;end',-100,4,0,0,1,1,0,7)")
c.commit()
shutil.copy(src, dst); shutil.copy(src + "-wal", dst + "-wal")
PY
  eq "A5 control: the fixture has a -wal that holds the last icon" \
     "$(grep -c net.example.inwal "$d/wal/launcher.db")/$(grep -ac net.example.inwal "$d/wal/launcher.db-wal")" "0/1"
  c="$(q "$d/w.db" 'SELECT * FROM favorites ORDER BY _id')"
  n1 "$log" "$T" save-apps "$d/wal/launcher.db" "$d/o6"
  eq "A5 WAL: read whole, the icon in the -wal included" "$RC/$OUT/$(tr '\t\n' ' |' < "$d/o6")" \
     "0/apps 4 packages 3 nofolder 0 badrow 0/com.example.mail 1|net.example.inwal 1|org.example.browser 2|"
  eq "A5 WAL: no -wal or -shm left" "$(ls "$d/wal" | tr '\n' ' ')" "launcher.db "
  eq "A5 WAL: every row is as it was" "$(q "$d/wal/launcher.db" 'SELECT * FROM favorites ORDER BY _id')" "$c"

  # ---- A6: the cap, and a failure keeps the older <out> ----------------------------------------------------------------
  sfixture "$d/m1.db" appsmany 4096
  n1 "$log" "$T" save-apps "$d/m1.db" "$d/o7"
  eq "A6 4096 packages pass" "$RC/$OUT/$(wc -l < "$d/o7")" "0/apps 4096 packages 4096 nofolder 0 badrow 0/4096"
  eq "A6 ... sorted by bytes" "$(LC_ALL=C sort -c "$d/o7" 2>&1 && echo sorted)" "sorted"
  cp "$d/want" "$d/keep"
  sfixture "$d/m2.db" appsmany 4097
  n1 "$log" "$T" save-apps "$d/m2.db" "$d/keep"
  eq "A6 4097 packages: exit 4, no stdout, the older <out> kept" "$RC/$OUT/$(cmp "$d/want" "$d/keep" 2>&1 && echo same)" "4//same"
  n1 "$log" "$T" save-apps "$d/a1.db" "$d/nodir/out"
  eq "A6 <out> in a missing dir: exit 4" "$RC/$OUT" "4/"
  mkdir "$d/isdir"
  n1 "$log" "$T" save-apps "$d/a1.db" "$d/isdir"
  eq "A6 <out> that cannot be renamed onto: exit 4" "$RC/$OUT" "4/"
  printf 'victim\n' > "$d/victim"; ln -s "$d/victim" "$d/o8.tmp"
  n1 "$log" "$T" save-apps "$d/a1.db" "$d/o8"
  eq "A6 a link planted at <out>.tmp is replaced, never followed" \
     "$RC/$(cat "$d/victim")/$(cmp "$d/want" "$d/o8" 2>&1 && echo same)" "0/victim/same"

  # ---- A7: the other exit codes ----------------------------------------------------------------------------------------
  n1 "$log" "$T" save-apps "$d/missing.db" "$d/keep"
  eq "A7 a missing db: exit 3, no stdout, none created" "$RC/$OUT/$([ -e "$d/missing.db" ] && echo made)" "3//"
  sfixture "$d/nt.db" notable
  n1 "$log" "$T" save-apps "$d/nt.db" "$d/keep"
  eq "A7 no favorites table: exit 6, no stdout" "$RC/$OUT" "6/"
  eq "A7 ... the older <out> is kept by both" "$(cmp "$d/want" "$d/keep" 2>&1 && echo same)" "same"
  # Both usage errors go through n1, so A8 scans them too; $T is an absolute path, which argv[0] would print.
  u="usage: nowhere_seed_home save-apps <launcher.db> <out>"
  n1 "$log" "$T" save-apps "$d/a1.db" "$d/keep" extra
  eq "A7 save-apps with three more arguments: exit 2, no stdout, the fixed usage line" "$RC/$OUT/$(cat "$log.err")" "2//$u"
  n1 "$log" "$T" save-app "$d/a1.db" "$d/keep"
  eq "A7 another first word with two more arguments: exit 2, no stdout, the fixed usage line" "$RC/$OUT/$(cat "$log.err")" "2//$u"
  eq "A7 ... the older <out> is kept by both usage errors" "$(cmp "$d/want" "$d/keep" 2>&1 && echo same)" "same"
  sfixture "$d/e.db" nohotseat
  cp "$d/want" "$d/o9"
  n1 "$log" "$T" save-apps "$d/e.db" "$d/o9"
  eq "A7 an empty home: exit 0, an empty <out> in place of the older one" "$RC/$OUT/$(wc -c < "$d/o9")" \
     "0/apps 0 packages 0 nofolder 0 badrow 0/0"
  eq "A6 no .tmp is left by any of these runs" "$(ls "$d" | grep -c '\.tmp$')" "0"

  # ---- A8: the mode, and no names --------------------------------------------------------------------------------------
  eq "A8 <out> is mode 0600" "$(stat -c %a "$d/out" "$d/o9" 2>/dev/null | tr '\n' ' ')" "600 600 "
  eq "A8 control: stdout and stderr were captured" "$( [ -s "$log" ] && [ -s "$log.se" ] && echo yes)" "yes"
  for s in com.example net.example org.example many.p nodot Bank Foldered Box Label "S.shortcut_id" "#Intent" ".Main" \
           "component=" "$d" "$T" "no such" "table"; do
    eq "A8 no '$s' on stdout or stderr" "$(grep -cF -- "$s" "$log")" "0"
  done
}

echo "== the real tool =="
run_suite "$W/real"
echo
echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1

if [ "$MUTATE" = yes ]; then
  echo "== mutants =="
  cat > "$W/mutate.py" <<'PY'
import sys
src, dst, old, new = sys.argv[1:5]
t = open(src).read()
if t.count(old) < 1:
    sys.exit("mutant did not apply: %r" % old)
open(dst, "w").write(t.replace(old, new, 1))
PY
  # ROLLBACK -> COMMIT on rows==0 alone is an EQUIVALENT mutant (no statement ran in the transaction, so both leave
  # the file identical); the regression worth convicting is the path falling through to COMMIT + "seeded 0".
  mutants=(
    "empty-field check removed@@if (!*fields[0] || !*fields[1] || !*fields[2]) { bad++; continue; }@@"
    "sixth field tolerated@@if (n != 5) { bad++; continue; }@@if (n < 5) { bad++; continue; }"
    "rows==0 falls through to COMMIT and 'seeded 0'@@if (rows == 0) {@@if (0) {"
    "serial read from container -100@@WHERE container=-101 LIMIT 1;@@WHERE container=-100 LIMIT 1;"
    "empty-workspace guard removed@@if (ndesk != 0) {@@if (0) {"
    "open reverted to plain sqlite3_open@@sqlite3_open_v2(dbpath, &db, SQLITE_OPEN_READWRITE, NULL)@@sqlite3_open(dbpath, &db)"
    "open flags widened with SQLITE_OPEN_CREATE@@SQLITE_OPEN_READWRITE, NULL)@@SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL)"
    "rollback on a failed insert replaced by commit@@sqlite3_finalize(st);
            sqlite3_exec(db, \"ROLLBACK\", NULL, NULL, NULL);@@sqlite3_finalize(st);
            sqlite3_exec(db, \"COMMIT\", NULL, NULL, NULL);"

    # NWP-20261217-08: each is convicted only by a FAIL of the case in its [tag].
    "save without the owners filter [S1]@@        if (!listed) continue;
@@"
    # NWP-20261230-23: the folder rows.
    "save drops folder rows again [S2]@@        if (container > 0) {
            sqlite3_bind_int64(fst@@        if (container > 0) { infolder++; continue; }
        if (0) {
            sqlite3_bind_int64(fst"
    "put skips the folder existence check [F1]@@int exists = has_row(sts[S_FOLDER], &dberr);@@int exists = 1; has_row(sts[S_FOLDER], &dberr);"
    "the folder fallback inserts with the folder id [F2]@@v[0] = fv[0]; v[1] = fv[1];@@v[1] = fv[1];"
    "the folder fallback skips the occupied check [F3]@@v[4] = 1; v[5] = 1; v[6] = 0;@@v[4] = 1; v[5] = 1; v[6] = 0; infold = 1;"
    "no rank bump in the folder [F4]@@if (samerank) {@@if (0 && samerank) {"
    "a rank past the int limit clamps to it [F4]@@                        v[6] = fr;
@@                        v[6] = MAX_COORD;
"
    "v2 accepts more than 15 fields [F5]@@else if (nf == 15 && strcmp@@else if (nf >= 15 && strcmp"
    "save prints the folder id on stderr [N1]@@        if (v2) infolder++;
@@        if (v2) { infolder++; fprintf(stderr, \"%lld\\n\", container); }
"
    "title not hex-encoded [S3]@@if (hex_put(o, title, tlen) != 0) werr = 1;@@if (fwrite(title, 1, tlen, o) != tlen) werr = 1;"
    "put uses profileId 0 [P1]@@sqlite3_bind_int64(ins, 10, serial);@@sqlite3_bind_int64(ins, 10, 0 * serial);"
    "put without the occupancy check [P4]@@if (taken) { occ++; continue; }@@if (taken && 0) { occ++; continue; }"
    "put commits row by row [P6]@@        nput++;
@@        nput++; sqlite3_exec(db, \"COMMIT; BEGIN IMMEDIATE\", NULL, NULL, NULL);
"
    "save prints the package to stderr [N1]@@        saved++;
@@        saved++; fprintf(stderr, \"%.*s\\n\", (int)plen, pkg);
"
    "save opens with SQLITE_OPEN_READONLY [S5]@@sqlite3_open_v2(dbp, &db, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
        fprintf(stderr, \"save-shortcuts@@sqlite3_open_v2(dbp, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        fprintf(stderr, \"save-shortcuts"
    "a hotseat row occupies a desktop cell [P4]@@WHERE container=-100 AND screen=?1@@WHERE container IN (-100,-101) AND screen=?1"
    "put measures fields with strlen, not their byte length [P5]@@if (hasnul || n > MAX_ROW_LINE@@if (n > MAX_ROW_LINE"
    "owner matched as a substring [S1]@@if (olen[i] == plen && memcmp(owners[i], pkg, plen) == 0)@@if (olen[i] <= plen && memcmp(owners[i], pkg, olen[i]) == 0)"

    # NWP-20270107-09: save-apps. Every anchor occurs only in its own functions.
    "save-apps does not look a folder up [A1]@@        if (where > 0) {@@        if (where > 0) { nofolder++; continue; }
        if (0) {"
    "save-apps writes one line per row [A1]@@        int at = 0;@@        int at = napps;"
    "save-apps does not sort [A1]@@    qsort(apps,@@    if (0) qsort(apps,"
    "save-apps counts itemType 6 [A2]@@WHERE itemType=0;\"@@WHERE itemType IN (0,6);\""
    "save-apps lists a row with no folder [A3]@@if (!athome) { nofolder++; continue; }@@if (!athome) nofolder++;"
    "save-apps ignores the component [A4]@@    int got = first_value(in, n, \";component=\", pkg, plen);@@    int got = 0;"
    "save-apps opens with SQLITE_OPEN_READONLY [A5]@@    int rc = sqlite3_open_v2(dbp, &db, SQLITE_OPEN_READWRITE, NULL);@@    int rc = sqlite3_open_v2(dbp, &db, SQLITE_OPEN_READONLY, NULL);"
    "save-apps caps one package early [A6]@@if (napps == MAX_OWNERS) {@@if (napps == MAX_OWNERS - 1) {"
    "save-apps prints the package on stderr [A8]@@        listed++;
@@        listed++; fprintf(stderr, \"%.*s\\n\", (int)plen, pkg);
"
    "save-apps' usage line prints argv[0] [A8]@@\"usage: nowhere_seed_home save-apps <launcher.db> <out>\\n\");@@\"usage: %s save-apps <launcher.db> <out>\\n\", argv[0]);"
  )
  CONVICTED=0; MFAIL=0
  for m in "${mutants[@]}"; do
    name="${m%%@@*}"; rest="${m#*@@}"; old="${rest%%@@*}"; new="${rest#*@@}"
    if ! python3 "$W/mutate.py" "$SRC" "$W/mut.c" "$old" "$new"; then no "mutant '$name' did not apply"; MFAIL=$((MFAIL+1)); continue; fi
    if ! build "$W/mut.c" "$W/mut"; then no "mutant '$name' does not compile"; MFAIL=$((MFAIL+1)); continue; fi
    b0=$FAIL
    run_suite "$W/mut" >"$W/mut.log" 2>&1
    tag=""; case "$name" in *"["*"]") tag="${name##*[}"; tag="${tag%]}" ;; esac
    if [ "$FAIL" -gt "$b0" ] && { [ -z "$tag" ] || grep -q "^  FAIL  $tag " "$W/mut.log"; }; then
      echo "  convicted: $name"; CONVICTED=$((CONVICTED+1))
    else echo "  SURVIVED: $name"; MFAIL=$((MFAIL+1)); fi
  done
  echo "mutants convicted: $CONVICTED of ${#mutants[@]}"
  [ "$MFAIL" -eq 0 ] || exit 1
fi
echo "OK"
