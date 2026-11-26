#!/usr/bin/env bash
# test-nowhere-db-fix.sh [--mutate] -- compiles core/vendor-common/src/nowhere_db_fix.c on the host and RUNS it
# (NWP-20261015-23).
#
# WHY THIS IS COMMITTED. nowhere_db_fix is the only thing between a `user` build (no sqlite3 binary) and the four
# repairs sqlite3 used to do -- launcher-relabel, launcher-widgets, mms-remap, telscrub -- plus #743's
# accounts-count seal guard and accounts-google arrival record, and it runs as root from roamd and the gate. Every
# other suite that mentions it substitutes a stub or pins the call text; nothing executed it off the device. This
# one builds the real C file with `cc -O2 -Wall -Werror ... -lsqlite3` and pins what the callers rely on: exit codes
# 0/2/3/6, accounts-count's `-1` versus `0`, accounts-google's type filter, `_id` order and `?` for a name that could split a line,
# ident_ok refusing non-identifier table names, telscrub continuing past a missing legacy table,
# and the gate's secure-erase claim measured on FILE BYTES (a sentinel planted in sms.body and the FTS `words`
# table must be absent from the db -- and the -wal -- after the scrub, with a control finding it before), in
# rollback-journal mode AND in WAL mode, and exec_fmt refusing a statement too long for its buffer.
# NWP-20261208-07 deleted media-remap and media-insert (docs/product-decisions.md, 2026-11-10: nothing in a sign-in
# writes MediaProvider's database). N1 pins that both names now exit 2 and leave a MediaProvider-shaped file
# byte-identical.
# NWP-20261206-21 adds calllog-ended-after, the sign-out seal's evidence counter: the strict > on date plus duration
# seconds (C1, C2), a NULL duration taken as 0 (C1), a row only in a copied -wal with a db-alone control (C3), -1 and
# exit 6 without a `calls` table (C4), exit 3 on a missing file (C5), digits-only <ms> (C6), the row count unchanged
# (C7) and one line of output (C8).
# NWP-20261217-04 adds calllog-rows, the read half of convergence slice 3's call-log base table
# (docs/multi-device-convergence.md section 5.3): its output is a contract CV3b's roamd helper reads, so R1-R8 pin it
# byte for byte. R1 three rows in _id order (the fixture carries a covering index, so an unordered scan returns
# another order) and `end 3`; R2 the number as hex (NULL `-`, empty `x`, a TAB, LF or NUL inside cannot split a line,
# six fields on every row line); R3 `-` for NULL and `?` for a text, real or blob value in an integer field; R4 a row
# only in a copied -wal, with a db-alone control; R5 no `calls` table or no `is_read` column: exit 6, empty stdout,
# one stderr line; R6 exit 3 on a missing file (not created), exit 2 on no path or an extra argument; R7 the db's
# bytes unchanged by every run (rollback-journal fixtures only: closing the last connection checkpoints a -wal into
# its db, which is why roamd runs the verb on a copy); R8 a negative date keeps its `-`. Each mutant Qn names the
# case that must convict it, and the mutant loop requires a FAIL line of that case.
#
# No skip arm: a host without a compiler or the SQLite headers FAILS (exit 2). Fixtures are built with python3's
# sqlite3 module. The gate's table lists are extracted from nowhere_gate.sh by anchor, not retyped.
#
#   bash test-nowhere-db-fix.sh            # the invariants
#   bash test-nowhere-db-fix.sh --mutate   # ... plus mutants of the C file that must each be CONVICTED
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/nowhere_db_fix.c"
GATE="$HERE/../bin/nowhere_gate.sh"
[ -f "$SRC" ] || { echo "no nowhere_db_fix.c beside: $HERE" >&2; exit 2; }
[ -f "$GATE" ] || { echo "no bin/nowhere_gate.sh beside: $HERE" >&2; exit 2; }
command -v cc >/dev/null 2>&1 || { echo "FAIL: no C compiler (cc) on this host -- the suite did NOT run" >&2; exit 2; }
command -v python3 >/dev/null 2>&1 || { echo "FAIL: no python3 on this host -- the suite did NOT run" >&2; exit 2; }
cc --version | head -1
python3 -c 'import sqlite3; print("python sqlite3 module: SQLite", sqlite3.sqlite_version)' || exit 2

W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT

build() { # $1=source $2=output
  cc -O2 -Wall -Werror "$1" -o "$2" -lsqlite3 2> "$W/cc.err" || { cat "$W/cc.err" >&2; return 1; }
}
build "$SRC" "$W/real" || { echo "FAIL: nowhere_db_fix.c does not build here (missing sqlite3.h / libsqlite3?) -- the suite did NOT run" >&2; exit 2; }

# The gate's own table lists, by anchor: the scrub_db call for a db, plus its continuation lines, minus the first
# two words (scrub_db and the path).
gate_tables() { # $1=db basename
  awk -v pat="databases/$1\"" '
    index($0, "scrub_db \"") && index($0, pat) { on = 1 }
    on { line = $0; sub(/^[ \t]+/, "", line); cont = (line ~ /\\$/); sub(/[ \t]*\\$/, "", line); acc = acc " " line; if (!cont) { print acc; exit } }' "$GATE" |
    awk '{ for (i = 3; i <= NF; i++) printf "%s ", $i; print "" }'
}
MMS_TABLES="$(gate_tables mmssms.db)"
ANA_TABLES="$(gate_tables telephony_analytics.db)"
for t in sms pdu part addr canonical_addresses threads pending_msgs sr_pending attachments drm words; do
  case " $MMS_TABLES" in *" $t "*) ;; *) echo "FAIL: gate table list for mmssms.db lacks $t (got: $MMS_TABLES)" >&2; exit 2 ;; esac
done
[ -n "$ANA_TABLES" ] || { echo "FAIL: no table list for telephony_analytics.db in the gate" >&2; exit 2; }

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
eq(){ if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (want '$3', got '$2')"; fi; }

SENT="NWSENTINEL-9f3a71c2e84b"
cat > "$W/fixture.py" <<'PY'
import posixpath, shutil, sqlite3, sys
kind, path = sys.argv[1], sys.argv[2]
wal = len(sys.argv) > 3 and sys.argv[3] == "wal"
c = sqlite3.connect(path)
if wal:
    c.execute("PRAGMA journal_mode=WAL")
if kind == "launcher":
    c.execute("CREATE TABLE favorites (_id INTEGER PRIMARY KEY, itemType INTEGER, profileId INTEGER, restored INTEGER DEFAULT 0)")
    for i, (t, p) in enumerate([(0, 7), (4, 7), (4, 3), (0, 3), (1, 9)]):
        c.execute("INSERT INTO favorites(itemType, profileId) VALUES (?,?)", (t, p))
elif kind == "mms":
    sent = sys.argv[4] if len(sys.argv) > 4 else "x"
    c.execute("CREATE TABLE sms (_id INTEGER PRIMARY KEY, address TEXT, body TEXT)")
    c.execute("CREATE TABLE pdu (_id INTEGER PRIMARY KEY, sub TEXT)")
    c.execute("CREATE TABLE part (_id INTEGER PRIMARY KEY, _data TEXT)")
    c.execute("CREATE TABLE addr (_id INTEGER PRIMARY KEY, address TEXT)")
    c.execute("CREATE TABLE canonical_addresses (_id INTEGER PRIMARY KEY, address TEXT)")
    c.execute("CREATE TABLE threads (_id INTEGER PRIMARY KEY, snippet TEXT)")
    c.execute("CREATE TABLE pending_msgs (_id INTEGER PRIMARY KEY, err INTEGER)")
    c.execute("CREATE TABLE sr_pending (_id INTEGER PRIMARY KEY, x INTEGER)")
    c.execute("CREATE VIRTUAL TABLE words USING FTS3(index_text, source_id, table_to_use)")
    for i in range(40):
        c.execute("INSERT INTO sms(address, body) VALUES (?,?)", ("+1555000%04d" % i, "hello %d %s %s" % (i, sent, "pad" * 20)))
        c.execute("INSERT INTO words(index_text, source_id, table_to_use) VALUES (?,?,1)", ("hello %d %s" % (i, sent), i))
    c.execute("INSERT INTO pdu(sub) VALUES ('s')")
    c.execute("INSERT INTO threads(snippet) VALUES (?)", (sent,))
    for p in ("/data/user_de/0/com.android.providers.telephony/app_parts/PART_1",
              "/data/user_de/100/com.android.providers.telephony/app_parts/PART_2",
              "/data/user_de/10/com.android.providers.telephony/app_parts/PART_3",
              "/data/user_de/0/com.example/x"):
        c.execute("INSERT INTO part(_data) VALUES (?)", (p,))
elif kind == "acct1":
    c.execute("CREATE TABLE accounts (_id INTEGER PRIMARY KEY, name TEXT)")
    c.execute("INSERT INTO accounts(name) VALUES ('a')")
elif kind == "acct0":
    c.execute("CREATE TABLE accounts (_id INTEGER PRIMARY KEY, name TEXT)")
elif kind in ("acctg", "acctg0", "acctgodd"):
    c.execute("CREATE TABLE accounts (_id INTEGER PRIMARY KEY, name TEXT, type TEXT)")
    rows = {
        "acctg": [(7, "zeta.planted@example.com", "com.google"), (2, "work@example.org", "com.example.exchange"),
                  (4, "alpha.planted@example.com", "com.google")],
        "acctg0": [],
        "acctgodd": [(1, "a\nb", "com.google"), (2, "", "com.google"), (3, None, "com.google"),
                     (4, "del\x7fx", "com.google"), (5, "tab\tx", "com.google"),
                     (6, "jos\u00e9@example.com", "com.google"), (7, "other\nname", "com.example.exchange")],
    }[kind]
    for r in rows:
        c.execute("INSERT INTO accounts(_id, name, type) VALUES (?,?,?)", r)
elif kind == "mpshape":
    # MediaProvider's `files`, cut to _data and _user_id: what the deleted media ops read (NWP-20261208-07, N1).
    c.execute("CREATE TABLE files (_id INTEGER PRIMARY KEY, _data TEXT, _user_id INTEGER)")
    c.execute("INSERT INTO files(_data, _user_id) VALUES ('/storage/emulated/10/DCIM/a.jpg', 10)")
elif kind == "notable":
    c.execute("CREATE TABLE other (x INTEGER)")
elif kind in ("calllog", "calllogwal"):  # calllogwal <path> <dir: the db and its -wal> <dir: the db alone>
    if kind == "calllogwal":
        c.execute("PRAGMA journal_mode=WAL")
        c.execute("PRAGMA wal_autocheckpoint=0")
    c.execute("CREATE TABLE calls (_id INTEGER PRIMARY KEY, number TEXT, date INTEGER, duration INTEGER)")
    rows = [(1000, 5), (2000, 4)]  # both end at 6000
    if kind == "calllog":
        rows += [(7000, 0), (3000, 10), (8000, None)]  # end at 7000, 13000 and (no duration) 8000
    for dt, du in rows:
        c.execute("INSERT INTO calls(number, date, duration) VALUES ('+15550100', ?, ?)", (dt, du))
    if kind == "calllogwal":
        c.commit()
        c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        c.execute("INSERT INTO calls(number, date, duration) VALUES ('+15550100', 9000, 1)")  # in the -wal only
        c.commit()
        # What roamd hands the tool (the db and its -wal) and the control (the db alone), copied while this
        # connection is still open, so its close cannot checkpoint the row into the db first.
        shutil.copy(path, posixpath.join(sys.argv[3], "calllog.db"))
        shutil.copy(path + "-wal", posixpath.join(sys.argv[3], "calllog.db-wal"))
        shutil.copy(path, posixpath.join(sys.argv[4], "calllog.db"))
elif kind in ("rows1", "rows2", "rows3", "rows8", "rowswal", "rowsnoisread"):
    # calllog-rows (NWP-20261217-04): AOSP-shaped `calls`, the six columns among unrelated ones.
    isread = "" if kind == "rowsnoisread" else ", is_read INTEGER"
    if kind == "rowswal":  # rowswal <path> <dir: the db and its -wal> <dir: the db alone>
        c.execute("PRAGMA journal_mode=WAL")
        c.execute("PRAGMA wal_autocheckpoint=0")
    c.execute("CREATE TABLE calls (_id INTEGER PRIMARY KEY AUTOINCREMENT, number TEXT, presentation INTEGER NOT NULL "
              "DEFAULT 1, date INTEGER, duration INTEGER, data_usage INTEGER, type INTEGER, features INTEGER NOT NULL "
              "DEFAULT 0, subscription_id TEXT, new INTEGER, name TEXT, numbertype INTEGER, countryiso TEXT, "
              "voicemail_uri TEXT" + isread + ", geocoded_location TEXT, normalized_number TEXT)")
    cols = "_id, number, date, duration, type, new" + ("" if kind == "rowsnoisread" else ", is_read")
    def put(*r):
        r = r if kind != "rowsnoisread" else r[:-1]
        c.execute("INSERT INTO calls(%s, name, countryiso) VALUES (%s, 'Planted Name', 'US')" % (cols, ",".join("?" * len(r))), r)
    if kind in ("rows1", "rowsnoisread"):
        # A covering index in number order, and rows inserted in neither _id nor number order: a scan without
        # ORDER BY _id walks the index (+1.., +2.., +3..), so R1 sees any other order.
        c.execute("CREATE INDEX calls_identity ON calls(number, date, duration, type, new%s)" % ("" if kind == "rowsnoisread" else ", is_read"))
        put(30, "+25550130", 1700000000030, 30, 3, 0, 1)
        put(10, "+35550110", 1700000000010, 10, 1, 1, 0)
        put(20, "+15550120", 1700000000020, 0, 2, 0, 1)
    elif kind == "rows2":
        put(1, None, 1, 2, 1, 0, 1)
        put(2, "", 1, 2, 1, 0, 1)
        put(3, b"+1\t5\x005", 1, 2, 1, 0, 1)  # a blob holding a TAB and a NUL
        put(4, "+1\n2", 1, 2, 1, 0, 1)       # text holding an LF
    elif kind == "rows3":
        put(1, "+1", 5, None, "incoming", None, None)  # text in an INTEGER column stays text
        put(2, "+1", 5, 2.5, 1, b"\x00", 1)            # a real and a blob
    elif kind == "rows8":
        put(1, "+1", -5, 0, 1, 0, 1)
        put(2, "+1", -9223372036854775808, 0, 1, 0, 1)
    else:  # rowswal
        c.commit()
        c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        put(7, "+1", 9000, 1, 2, 1, 0)  # in the -wal only
        c.commit()
        # Copied while this connection is open, so its close cannot checkpoint the row into the db first (C3).
        shutil.copy(path, posixpath.join(sys.argv[3], "calllog.db"))
        shutil.copy(path + "-wal", posixpath.join(sys.argv[3], "calllog.db-wal"))
        shutil.copy(path, posixpath.join(sys.argv[4], "calllog.db"))
elif kind == "calllognotable":
    c.execute("CREATE TABLE other (x INTEGER)")
elif kind == "analytics":
    c.execute("CREATE TABLE SmsMmsDataLogs (d TEXT, n INTEGER)")
    c.execute("CREATE TABLE ServiceStateLogs (d TEXT, n INTEGER)")
    c.execute("INSERT INTO SmsMmsDataLogs VALUES ('2026-07-31', 1)")
    c.execute("INSERT INTO ServiceStateLogs VALUES ('2026-07-31', 1)")
c.commit()
c.close()
PY
# Holds a second connection open on a db until told to stop, so the tool's close is NOT the last one.
cat > "$W/holder.py" <<'PY'
import sqlite3, sys, os, time
c = sqlite3.connect(sys.argv[1])
c.execute("SELECT count(*) FROM sqlite_master").fetchall()
open(sys.argv[2], "w").close()
for _ in range(600):
    if os.path.exists(sys.argv[3]):
        break
    time.sleep(0.1)
c.close()
PY
fx() { python3 "$W/fixture.py" "$@"; }
q() { python3 -c 'import sqlite3,sys; print(ascii(sqlite3.connect(sys.argv[1]).execute(sys.argv[2]).fetchall()))' "$1" "$2"; }

# run_suite <tool>: every assertion, against one built binary. Used for the real tool and, with the verdict
# inverted, for each mutant.
run_suite() {
  local T="$1" d out rc n r0 r1 r2 r3 g b v
  d="$W/run.$$.$RANDOM"; mkdir -p "$d"

  echo "== usage and identifier checks =="
  "$T" >/dev/null 2>&1; eq "no args exits 2" "$?" 2
  "$T" launcher-relabel "$d/none.db" >/dev/null 2>&1; eq "launcher-relabel missing serial exits 2" "$?" 2
  "$T" launcher-relabel "$d/none.db" abc >/dev/null 2>&1; eq "launcher-relabel non-numeric serial exits 2" "$?" 2
  "$T" accounts-count a b >/dev/null 2>&1; eq "accounts-count extra arg exits 2" "$?" 2
  "$T" telscrub "$d/none.db" >/dev/null 2>&1; eq "telscrub with no table exits 2" "$?" 2
  "$T" bogus-op x >/dev/null 2>&1; eq "unknown op exits 2" "$?" 2
  fx mms "$d/id.db" x
  "$T" telscrub "$d/id.db" 'sms; DROP TABLE x' >/dev/null 2>&1; eq "table 'sms; DROP TABLE x' exits 2" "$?" 2
  "$T" telscrub "$d/id.db" 1abc >/dev/null 2>&1; eq "table '1abc' exits 2" "$?" 2
  "$T" telscrub "$d/id.db" sms 'a"b' >/dev/null 2>&1; eq "a bad name after a good one exits 2" "$?" 2
  eq "refused names left the db untouched" "$(q "$d/id.db" 'SELECT count(*) FROM sms')" "[(40,)]"
  "$T" telscrub "$d/missing.db" sms >/dev/null 2>&1; eq "telscrub on a missing file exits 3" "$?" 3
  [ ! -e "$d/missing.db" ] && ok "telscrub did not create the missing file" || no "telscrub created the missing file"

  echo "== launcher =="
  fx launcher "$d/l.db"
  out="$("$T" launcher-relabel "$d/l.db" 42)"; rc=$?
  eq "launcher-relabel exits 0" "$rc" 0
  eq "launcher-relabel prints the row count" "$out" 5
  eq "launcher-relabel set every profileId" "$(q "$d/l.db" 'SELECT DISTINCT profileId FROM favorites')" "[(42,)]"
  out="$("$T" launcher-widgets "$d/l.db")"; rc=$?
  eq "launcher-widgets exits 0" "$rc" 0
  eq "launcher-widgets prints only the widget rows" "$out" 2
  eq "launcher-widgets restored=15 on itemType 4 only" "$(q "$d/l.db" 'SELECT itemType, restored FROM favorites ORDER BY _id')" "[(0, 0), (4, 15), (4, 15), (0, 0), (1, 0)]"
  "$T" launcher-relabel "$d/none.db" 1 >/dev/null 2>&1; eq "launcher-relabel on a missing file exits 3" "$?" 3
  [ ! -e "$d/none.db" ] && ok "launcher-relabel did not create the missing file" || no "launcher-relabel created the missing file"
  fx notable "$d/nl.db"
  "$T" launcher-relabel "$d/nl.db" 1 >/dev/null 2>&1; eq "launcher-relabel without a favorites table exits 6" "$?" 6

  echo "== mms-remap =="
  fx mms "$d/m.db" x
  out="$("$T" mms-remap "$d/m.db" 10)"; rc=$?
  eq "mms-remap exits 0" "$rc" 0
  eq "mms-remap prints the changed-row count" "$out" 2
  eq "mms-remap repoints user 0 and user 100 paths, leaves 10/ and non-telephony alone" \
     "$(q "$d/m.db" 'SELECT _data FROM part ORDER BY _id')" \
     "[('/data/user_de/10/com.android.providers.telephony/app_parts/PART_1',), ('/data/user_de/10/com.android.providers.telephony/app_parts/PART_2',), ('/data/user_de/10/com.android.providers.telephony/app_parts/PART_3',), ('/data/user_de/0/com.example/x',)]"
  out="$("$T" mms-remap "$d/m.db" 10)"; eq "mms-remap is idempotent (second run changes 0)" "$out" 0
  "$T" mms-remap "$d/m.db" ten >/dev/null 2>&1; eq "mms-remap non-numeric uid exits 2" "$?" 2

  echo "== N1 removed media ops refuse =="
  fx mpshape "$d/mp.db"; printf 'x\0' > "$d/mp.rows"; cp "$d/mp.db" "$d/mp.orig"
  "$T" media-remap "$d/mp.db" 13 >/dev/null 2>&1; eq "N1 media-remap exits 2" "$?" 2
  cmp -s "$d/mp.db" "$d/mp.orig" && ok "N1 media-remap left the db byte-identical" || no "N1 media-remap changed the db"
  "$T" media-insert "$d/mp.db" 13 "$d/mp.rows" >/dev/null 2>&1; eq "N1 media-insert exits 2" "$?" 2
  cmp -s "$d/mp.db" "$d/mp.orig" && ok "N1 media-insert left the db byte-identical" || no "N1 media-insert changed the db"

  echo "== accounts-count =="
  fx acct1 "$d/a1.db"; fx acct0 "$d/a0.db"; fx notable "$d/an.db"
  out="$("$T" accounts-count "$d/a1.db")"; rc=$?; eq "one account: prints 1" "$out" 1; eq "one account: exits 0" "$rc" 0
  out="$("$T" accounts-count "$d/a0.db")"; rc=$?; eq "no accounts: prints 0" "$out" 0; eq "no accounts: exits 0" "$rc" 0
  out="$("$T" accounts-count "$d/an.db" 2>/dev/null)"; rc=$?
  eq "no accounts table: prints -1 (not 0)" "$out" -1; eq "no accounts table: exits 6" "$rc" 6
  eq "the roamd parse (tr -cd '0-9-') keeps the -1" "$(printf '%s\n' "$out" | tr -cd '0-9-')" -1
  "$T" accounts-count "$d/gone.db" >/dev/null 2>&1; eq "missing file exits 3" "$?" 3
  [ ! -e "$d/gone.db" ] && ok "accounts-count did not create the missing file" || no "accounts-count created the missing file"
  eq "accounts-count never wrote the db" "$(q "$d/a1.db" 'SELECT count(*) FROM accounts')" "[(1,)]"

  echo "== accounts-google =="
  fx acctg "$d/g1.db"; fx acctg0 "$d/g0.db"; fx acctgodd "$d/godd.db"
  out="$("$T" accounts-google "$d/g1.db")"; rc=$?
  eq "accounts-google: every type counted, Google names in _id order" "$out" "$(printf '3\nalpha.planted@example.com\nzeta.planted@example.com')"
  eq "accounts-google: exits 0" "$rc" 0
  out="$("$T" accounts-google "$d/g0.db")"; rc=$?; eq "accounts-google: no rows prints 0 alone" "$out" 0; eq "accounts-google: no rows exits 0" "$rc" 0
  out="$("$T" accounts-google "$d/godd.db")"; rc=$?
  eq "accounts-google: newline, empty, NULL, DEL and tab names print ?, UTF-8 passes" "$out" "$(printf '7\n?\n?\n?\n?\n?\njos\303\251@example.com')"
  eq "accounts-google: odd names exit 0" "$rc" 0
  out="$("$T" accounts-google "$d/a1.db" 2>/dev/null)"; rc=$?
  eq "accounts-google: no type column prints -1 alone" "$out" -1; eq "accounts-google: no type column exits 6" "$rc" 6
  out="$("$T" accounts-google "$d/an.db" 2>"$d/g.err")"; rc=$?
  eq "accounts-google: no accounts table prints -1 alone" "$out" -1; eq "accounts-google: no accounts table exits 6" "$rc" 6
  [ -s "$d/g.err" ] && [ -z "$(tail -c1 "$d/g.err")" ] && ok "accounts-google: stderr names the error and ends with a newline" || no "accounts-google: stderr empty or unterminated"
  "$T" accounts-google "$d/gone.db" >/dev/null 2>&1; eq "accounts-google: missing file exits 3" "$?" 3
  [ ! -e "$d/gone.db" ] && ok "accounts-google did not create the missing file" || no "accounts-google created the missing file"
  "$T" accounts-google "$d/g1.db" extra >/dev/null 2>&1; eq "accounts-google: extra arg exits 2" "$?" 2
  eq "accounts-google never wrote the db" "$(q "$d/g1.db" 'SELECT count(*) FROM accounts')" "[(3,)]"

  echo "== calllog-ended-after =="
  fx calllog "$d/cl.db"
  out="$("$T" calllog-ended-after "$d/cl.db" 6000)"; r1=$?
  eq "C1 ms=6000: the rows ending 7000, 8000 (NULL duration) and 13000, not the two ending at 6000" "$out $r1" "3 0"
  out="$("$T" calllog-ended-after "$d/cl.db" 0)"; r2=$?; eq "C2 ms=0 counts all five" "$out $r2" "5 0"
  out="$("$T" calllog-ended-after "$d/cl.db" 13000)"; r3=$?; eq "C2 ms=13000 counts none" "$out $r3" "0 0"
  mkdir -p "$d/clw" "$d/clwa"
  fx calllogwal "$d/clw.db" "$d/clw" "$d/clwa"
  out="$("$T" calllog-ended-after "$d/clw/calllog.db" 6000)"; r0=$?
  eq "C3 a row only in the copied -wal is counted" "$out $r0" "1 0"
  out="$("$T" calllog-ended-after "$d/clwa/calllog.db" 6000)"; rc=$?
  eq "C3 control: the db copied alone counts 0" "$out $rc" "0 0"
  fx calllognotable "$d/cln.db"
  out="$("$T" calllog-ended-after "$d/cln.db" 6000 2>"$d/cl.err")"; rc=$?
  eq "C4 no calls table: prints -1, exits 6" "$out $rc" "-1 6"
  case "$(head -c 21 "$d/cl.err")" in
    "calllog-ended-after: ") [ -z "$(tail -c1 "$d/cl.err")" ] && ok "C4 stderr names the op's error and ends with a newline" || no "C4 stderr unterminated" ;;
    *) no "C4 stderr does not name the op's error" ;;
  esac
  "$T" calllog-ended-after "$d/clgone.db" 6000 >/dev/null 2>&1; rc=$?
  eq "C5 missing file: exits 3 and is not created" "$rc $([ -e "$d/clgone.db" ] && echo created || echo absent)" "3 absent"
  "$T" calllog-ended-after "$d/cl.db" 5 >/dev/null 2>&1; g=$?
  for v in 12a -5 +5 ' 5' ''; do
    "$T" calllog-ended-after "$d/cl.db" "$v" >/dev/null 2>&1; b=$?
    eq "C6 ms '$v' exits 2 where '5' exits 0" "$g $b" "0 2"
  done
  "$T" calllog-ended-after "$d/cl.db" >/dev/null 2>&1; b=$?; eq "C6 no <ms> exits 2 where '5' exits 0" "$g $b" "0 2"
  "$T" calllog-ended-after "$d/cl.db" 5 x >/dev/null 2>&1; b=$?; eq "C6 an extra argument exits 2 where '5' exits 0" "$g $b" "0 2"
  eq "C7 every run on the db exited 0 and calls still holds its 5 rows" "$r1 $r2 $r3 $g $(q "$d/cl.db" 'SELECT count(*) FROM calls')" "0 0 0 0 [(5,)]"
  eq "C7 the WAL copy's run exited 0 and the copy still holds its 3 rows" "$r0 $(q "$d/clw/calllog.db" 'SELECT count(*) FROM calls')" "0 [(3,)]"
  "$T" calllog-ended-after "$d/cl.db" 6000 >"$d/cl.out" 2>/dev/null; rc=$?
  out="$(cat "$d/cl.out")"
  case "$rc $(wc -l < "$d/cl.out" | tr -d ' ') $out" in
    "0 1 "*[!0-9]*|"0 1 ") no "C8 output is one line of digits (got '$out')" ;;
    "0 1 "*) ok "C8 output is one line of digits" ;;
    *) no "C8 output is one line of digits (exit $rc, got '$out')" ;;
  esac
  "$T" calllog-ended-after "$d/cln.db" 6000 >"$d/cl.out" 2>/dev/null; rc=$?
  eq "C8 an unreadable db prints one line, -1, which the roamd parse (tr -cd '0-9-') keeps" "$rc $(wc -l < "$d/cl.out" | tr -d ' ') $(tr -cd '0-9-' < "$d/cl.out")" "6 1 -1"

  rows_case "$T" "$d"

  echo "== telscrub: the gate's table list, rollback-journal mode =="
  scrub_case "$T" "$d" delete
  echo "== telscrub: the gate's table list, WAL mode (second connection held open) =="
  scrub_case "$T" "$d" wal

  echo "== exec_fmt: a statement too long for its buffer =="
  fx mms "$d/long.db" x
  out="$("$T" telscrub "$d/long.db" "$(printf 'a%.0s' $(seq 600))" 2>"$d/long.err")"; rc=$?
  eq "a 600-character table name: telscrub skips it and exits 0" "$rc" 0
  eq "a 600-character table name: nothing cleared" "$out" 0
  case "$(cat "$d/long.err")" in
    *"nowhere_db_fix: aaa"*": statement too long"*) ok "a cut statement is refused, not run" ;;
    *) no "a cut statement is refused, not run (stderr did not say 'statement too long')" ;;
  esac

  echo "== telscrub: the analytics list =="
  fx analytics "$d/an2.db"
  # shellcheck disable=SC2086
  out="$("$T" telscrub "$d/an2.db" $ANA_TABLES)"; rc=$?
  eq "analytics telscrub exits 0 past the missing CallDataLogs" "$rc" 0
  eq "analytics telscrub prints the cleared count" "$out" 2
  eq "analytics tables are empty" "$(q "$d/an2.db" 'SELECT (SELECT count(*) FROM SmsMmsDataLogs)+(SELECT count(*) FROM ServiceStateLogs)')" "[(0,)]"
  rm -rf "$d"
}

# rows_case <tool> <dir>: calllog-rows (NWP-20261217-04), R1-R8. Output is captured in files and compared byte for
# byte with cmp: a shell variable would drop a NUL and the trailing LF.
rows_case() {
  local T="$1" d="$2" rc g b f nf before after
  echo "== calllog-rows =="
  fx rows1 "$d/r1.db"; fx rows2 "$d/r2.db"; fx rows3 "$d/r3.db"; fx rows8 "$d/r8.db"
  fx rowsnoisread "$d/rni.db"; fx calllognotable "$d/rnt.db"

  printf '2b3335353530313130\t1700000000010\t10\t1\t1\t0\n2b3135353530313230\t1700000000020\t0\t2\t0\t1\n2b3235353530313330\t1700000000030\t30\t3\t0\t1\nend 3\n' > "$d/r1.want"
  "$T" calllog-rows "$d/r1.db" > "$d/r1.out" 2>/dev/null; rc=$?
  cmp -s "$d/r1.out" "$d/r1.want" && ok "R1 three rows in _id order, number as hex, decimals, then end 3" ||
    no "R1 three rows in _id order, number as hex, decimals, then end 3 (got '$(head -c 400 "$d/r1.out" | tr '\t\n' '>/')')"
  eq "R1 exits 0" "$rc" 0

  printf -- '-\t1\t2\t1\t0\t1\nx\t1\t2\t1\t0\t1\n2b3109350035\t1\t2\t1\t0\t1\n2b310a32\t1\t2\t1\t0\t1\nend 4\n' > "$d/r2.want"
  "$T" calllog-rows "$d/r2.db" > "$d/r2.out" 2>/dev/null; rc=$?
  cmp -s "$d/r2.out" "$d/r2.want" && ok "R2 NULL number prints -, empty prints x, TAB/NUL blob and LF text print as one hex field" ||
    no "R2 NULL number prints -, empty prints x, TAB/NUL blob and LF text print as one hex field (exit $rc, got '$(head -c 400 "$d/r2.out" | tr '\t\n\0' '>/@')')"
  nf="$(awk -F '\t' '$0 !~ /^end [0-9]+$/ && NF != 6 { bad++ } END { print NR, bad + 0 }' "$d/r2.out")"
  eq "R2 five lines, and every row line has exactly six fields" "$rc $nf" "0 5 0"

  printf '2b31\t5\t-\t?\t-\t-\n2b31\t5\t?\t1\t?\t1\nend 2\n' > "$d/r3.want"
  "$T" calllog-rows "$d/r3.db" > "$d/r3.out" 2>/dev/null; rc=$?
  cmp -s "$d/r3.out" "$d/r3.want" && ok "R3 NULL duration/new/is_read print -, a text type, a real duration and a blob new print ?" ||
    no "R3 NULL duration/new/is_read print -, a text type, a real duration and a blob new print ? (exit $rc, got '$(tr '\t\n' '>/' < "$d/r3.out")')"

  mkdir -p "$d/rw" "$d/rwa"
  fx rowswal "$d/rw.db" "$d/rw" "$d/rwa"
  printf '2b31\t9000\t1\t2\t1\t0\nend 1\n' > "$d/r4.want"
  "$T" calllog-rows "$d/rw/calllog.db" > "$d/r4.out" 2>/dev/null; rc=$?
  cmp -s "$d/r4.out" "$d/r4.want" && ok "R4 a row only in the copied -wal is printed, then end 1" ||
    no "R4 a row only in the copied -wal is printed, then end 1 (exit $rc, got '$(tr '\t\n' '>/' < "$d/r4.out")')"
  "$T" calllog-rows "$d/rwa/calllog.db" > "$d/r4a.out" 2>/dev/null; rc=$?
  eq "R4 control: the db copied alone prints end 0 alone" "$rc $(tr '\n' '/' < "$d/r4a.out")" "0 end 0/"

  for f in rnt rni; do
    "$T" calllog-rows "$d/$f.db" > "$d/r5.out" 2> "$d/r5.err"; rc=$?
    eq "R5 $f: exit 6 and empty stdout" "$rc $(wc -c < "$d/r5.out" | tr -d ' ')" "6 0"
    case "$(wc -l < "$d/r5.err" | tr -d ' ') $(head -c 14 "$d/r5.err")" in
      "1 calllog-rows: ") [ -z "$(tail -c1 "$d/r5.err")" ] && ok "R5 $f: one stderr line 'calllog-rows: <error>' ending in LF" || no "R5 $f: stderr unterminated" ;;
      *) no "R5 $f: one stderr line 'calllog-rows: <error>' ending in LF (got '$(tr '\n' '/' < "$d/r5.err")')" ;;
    esac
  done

  "$T" calllog-rows "$d/rgone.db" >/dev/null 2>&1; rc=$?
  eq "R6 missing file: exits 3 and is not created" "$rc $([ -e "$d/rgone.db" ] && echo created || echo absent)" "3 absent"
  "$T" calllog-rows "$d/r1.db" >/dev/null 2>&1; g=$?
  "$T" calllog-rows >/dev/null 2>&1; b=$?; eq "R6 no path exits 2 where a valid path exits 0" "$g $b" "0 2"
  "$T" calllog-rows "$d/r1.db" x >/dev/null 2>&1; b=$?; eq "R6 an extra argument exits 2 where a valid path exits 0" "$g $b" "0 2"

  printf '2b31\t-5\t0\t1\t0\t1\n2b31\t-9223372036854775808\t0\t1\t0\t1\nend 2\n' > "$d/r8.want"
  "$T" calllog-rows "$d/r8.db" > "$d/r8.out" 2>/dev/null; rc=$?
  cmp -s "$d/r8.out" "$d/r8.want" && ok "R8 a negative date keeps its - (and the int64 minimum prints whole)" ||
    no "R8 a negative date keeps its - (exit $rc, got '$(tr '\t\n' '>/' < "$d/r8.out")')"

  # R7: fresh rollback-journal fixtures, so the first run of any build is the one measured.
  for f in rows1 rows2 rows3 rows8 rowsnoisread calllognotable; do
    fx "$f" "$d/r7-$f.db"
    [ -s "$d/r7-$f.db" ] && ok "R7 control: $f exists and is non-empty" || no "R7 control: $f is missing or empty"
  done
  r7_run "$T" 0 "$d/r7-rows1.db"
  r7_run "$T" 0 "$d/r7-rows2.db"
  r7_run "$T" 0 "$d/r7-rows3.db"
  r7_run "$T" 0 "$d/r7-rows8.db"
  r7_run "$T" 6 "$d/r7-rowsnoisread.db"
  r7_run "$T" 6 "$d/r7-calllognotable.db"
  r7_run "$T" 2 "$d/r7-rows1.db" x
  r7_run "$T" 0 "$d/r7-rows1.db"
}

# r7_run <tool> <want exit> <db> [extra arg]: `calllog-rows <db> [extra]`; the db's sha256 is the same after the run.
r7_run() {
  local T="$1" want="$2" db="$3" before after rc
  shift 3
  before="$(sha256sum < "$db")"
  "$T" calllog-rows "$db" "$@" >/dev/null 2>&1; rc=$?
  after="$(sha256sum < "$db")"
  eq "R7 calllog-rows $(basename "$db")${1:+ $1}: exit $want and the db bytes are unchanged" \
     "$rc $([ "$before" = "$after" ] && echo unchanged || echo changed)" "$want unchanged"
}

# scrub_case <tool> <dir> <delete|wal>
scrub_case() {
  local T="$1" d="$2" mode="$3" db hp out rc
  db="$d/s-$mode.db"
  if [ "$mode" = wal ]; then fx mms "$db" wal "$SENT"; else fx mms "$db" delete "$SENT"; fi
  eq "[$mode] fixture has no attachments/drm table" "$(q "$db" "SELECT count(*) FROM sqlite_master WHERE name IN ('attachments','drm')")" "[(0,)]"
  n="$(cat "$db" "$db-wal" 2>/dev/null | grep -a -c "$SENT")"
  [ "$n" -gt 0 ] && ok "[$mode] control: the sentinel is in the db bytes BEFORE the scrub" || no "[$mode] control: sentinel not found before the scrub"
  if [ "$mode" = wal ]; then
    rm -f "$d/ready" "$d/stop"
    python3 "$W/holder.py" "$db" "$d/ready" "$d/stop" & hp=$!
    for _ in $(seq 100); do [ -e "$d/ready" ] && break; sleep 0.1; done
    [ -e "$d/ready" ] && ok "[wal] the second connection is open" || no "[wal] the holder never opened"
  fi
  # shellcheck disable=SC2086
  out="$("$T" telscrub "$db" $MMS_TABLES)"; rc=$?
  eq "[$mode] telscrub exits 0 (skips the missing attachments/drm)" "$rc" 0
  eq "[$mode] telscrub prints the cleared count (9 of 11)" "$out" 9
  eq "[$mode] the content tables are empty" "$(q "$db" 'SELECT (SELECT count(*) FROM sms)+(SELECT count(*) FROM part)+(SELECT count(*) FROM threads)+(SELECT count(*) FROM pdu)+(SELECT count(*) FROM words)')" "[(0,)]"
  if [ "$mode" = wal ]; then
    [ -e "$db-wal" ] && ok "[wal] control: the -wal file still exists when its bytes are read" || no "[wal] control: -wal is gone -- the -wal half of the byte check is vacuous"
  fi
  n="$(cat "$db" "$db-wal" 2>/dev/null | grep -a -c "$SENT")"
  # The byte check alone cannot convict a missing VACUUM on a SQLite built with SQLITE_SECURE_DELETE (which zeroes
  # freed pages itself), so also pin what VACUUM guarantees on any build: no free pages are left in the file.
  eq "[$mode] no free pages remain (VACUUM ran)" "$(q "$db" 'PRAGMA freelist_count')" "[(0,)]"
  eq "[$mode] the sentinel is absent from the db$([ "$mode" = wal ] && echo ' and -wal') bytes" "$n" 0
  if [ "$mode" = wal ]; then touch "$d/stop"; wait "$hp"; fi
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
# mutate.py <src> <dst> <old1> <new1> [<old2> <new2> ...]: every pair must apply (first match replaced).
src, dst, pairs = sys.argv[1], sys.argv[2], sys.argv[3:]
if not pairs or len(pairs) % 2:
    sys.exit("mutant needs old/new pairs")
t = open(src).read()
for old, new in zip(pairs[0::2], pairs[1::2]):
    if t.count(old) < 1:
        sys.exit("mutant did not apply: %r" % old)
    t = t.replace(old, new, 1)
open(dst, "w").write(t)
PY
  mutants=(
    "ident_ok always true|static int ident_ok(const char *s) {|static int ident_ok(const char *s) { return 1;"
    "VACUUM removed|\"VACUUM;\"|\"SELECT 1;\""
    "accounts-count prints 0 on prepare failure|printf(\"-1\\n\");|printf(\"0\\n\");"
    "accounts-google type filter dropped|WHERE type = 'com.google' ORDER BY _id;|ORDER BY _id;"
    "accounts-google line 1 counts only Google rows|SELECT COUNT(*) AS total FROM accounts;|SELECT COUNT(*) AS total FROM accounts WHERE type = 'com.google';"
    "accounts-google ? substitution removed|static int acct_name_printable(const unsigned char *s, int n) {|static int acct_name_printable(const unsigned char *s, int n) { return 1;"
    "launcher-widgets WHERE dropped|SET restored=15 WHERE itemType=4;|SET restored=15;"
    "WAL checkpoint removed|if (sqlite3_wal_checkpoint_v2(|if (0 && sqlite3_wal_checkpoint_v2("
    "exec_fmt cut-statement check off|if ((size_t)n >= sizeof(sql)) {|if ((size_t)n >= sizeof(sql) * 2) {"
    "N1 media-remap arm restored|    if (strcmp(op, \"telscrub\") == 0) {|    if (strcmp(op, \"media-remap\") == 0) { return 0; } if (strcmp(op, \"telscrub\") == 0) {"
    "C1 calllog-ended-after strict > made >=|> ?1;|>= ?1;"
    "C1 calllog-ended-after duration dropped|date + COALESCE(duration, 0) * 1000 > ?1|date + 0 * COALESCE(duration, 0) > ?1"
    "C1 calllog-ended-after duration taken as ms|COALESCE(duration, 0) * 1000|COALESCE(duration, 0) * 1"
    "C1 calllog-ended-after NULL duration not taken as 0|COALESCE(duration, 0)|duration"
    "C4 calllog-ended-after prints 0 on prepare failure|printf(\"-1\\n\"); /* calllog-ended-after */|printf(\"0\\n\"); /* calllog-ended-after */"
    "C6 calllog-ended-after digit check disabled|if (!isdigit((unsigned char)*p)) goto usage;|if (0) goto usage;"
    "Q1 R1 calllog-rows not ordered by _id|FROM calls ORDER BY _id;\"|FROM calls;\""
    "Q2 R2 calllog-rows number printed raw, not hex|printf(\"%02x\", b[i]);|fputc(b[i], stdout);"
    "Q3 R2 calllog-rows NULL number printed as x|fputs(\"-\", stdout); /* NULL number */|fputs(\"x\", stdout); /* NULL number */"
    "Q4 R3 calllog-rows text type coerced to 0|default: fputs(\"?\", stdout); break; /* not an integer */|default: printf(\"%lld\", (long long)sqlite3_column_int64(st, col)); break;"
    "Q5 R1 calllog-rows no end line|printf(\"end %llu\\n\", rows);|(void)rows;"
    "Q6 R5 calllog-rows prepare failure prints end 0|fprintf(stderr, \"calllog-rows: %s\\n\", sqlite3_errmsg(db)); /* calllog-rows prepare */|printf(\"end 0\\n\"); fprintf(stderr, \"calllog-rows: %s\\n\", sqlite3_errmsg(db));"
    "Q7 R7 calllog-rows writes PRAGMA user_version=1 after the open|if (sqlite3_prepare_v2(db, \"SELECT number, date|sqlite3_exec(db, \"PRAGMA user_version=1;\", NULL, NULL, NULL); if (sqlite3_prepare_v2(db, \"SELECT number, date"
    "telscrub aborts on the first failed DELETE|if (exec_fmt(db, argv[i], \"DELETE FROM \\\"%s\\\";\", argv[i]) == 0) cleared++;|if (exec_fmt(db, argv[i], \"DELETE FROM \\\"%s\\\";\", argv[i]) != 0) { sqlite3_close(db); return 6; } else cleared++;"
  )
  CONVICTED=0; MFAIL=0
  for m in "${mutants[@]}"; do
    # name|old1|new1[|old2|new2...]: a mutant may need more than one replacement.
    IFS='|' read -r -a parts <<< "$m"
    name="${parts[0]}"
    if ! python3 "$W/mutate.py" "$SRC" "$W/mut.c" "${parts[@]:1}"; then no "mutant '$name' did not apply"; MFAIL=$((MFAIL+1)); continue; fi
    if ! build "$W/mut.c" "$W/mut"; then no "mutant '$name' does not compile"; MFAIL=$((MFAIL+1)); continue; fi
    b0=$FAIL
    run_suite "$W/mut" >"$W/mut.log" 2>&1
    # A mutant named `Qn Rm ...` is convicted only by a FAIL line of case Rm, never by an unrelated failure.
    case_id=""
    if [[ "$name" =~ ^Q[0-9]+\ (R[0-9]+)\  ]]; then case_id="${BASH_REMATCH[1]}"; fi
    if [ "$FAIL" -gt "$b0" ] && { [ -z "$case_id" ] || grep -q "^  FAIL  $case_id " "$W/mut.log"; }; then
      echo "  convicted: $name"; CONVICTED=$((CONVICTED+1))
    elif [ "$FAIL" -gt "$b0" ]; then echo "  NOT CONVICTED BY $case_id: $name"; MFAIL=$((MFAIL+1))
    else echo "  SURVIVED: $name"; MFAIL=$((MFAIL+1)); fi
  done
  echo "mutants convicted: $CONVICTED of ${#mutants[@]}"
  [ "$MFAIL" -eq 0 ] || exit 1
fi
echo "OK"
