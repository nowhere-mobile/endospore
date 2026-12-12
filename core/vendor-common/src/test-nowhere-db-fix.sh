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
# NWP-20261224-01 adds sms-rows, the read half of convergence slice 4's SMS and MMS base table (same section 5.3;
# identity in section 6.3). Its output is the contract CV4b's agent parses and CV4d's roamd helper pipes, so S1-S9
# pin it byte for byte against AOSP-shaped sms, pdu, addr and part tables: S1 two SMS and two MMS (a TAB, LF and NUL
# body, a NULL address, an empty body, a NULL m_id) and `end 4`; S2 addr tokens sorted by their bytes whatever the
# insert order, `.` for no addr and no text; S3 text parts in seq then _id order, a NULL text `-`, the smil part not
# counted as media, one image counted; S4 `?` for a non-integer date, `-` for a NULL msg_box; S5 a missing table
# (sms, part, addr) or column (seen, m_id, seq): exit 6, empty stdout, one stderr line; S6 exit 3 on a missing file
# (not created), exit 2 on no path or an extra argument; S7 the db's bytes unchanged by every run; S8 a row only in
# a copied -wal, with a db-alone control; S9 a step error ("integer overflow", from a `pdu` VIEW whose second row's
# date is abs(-9223372036854775808)) after rows were printed: those rows, no `end`, exit 6. Each mutant Nn Sm must
# be convicted by a FAIL line of case Sm.
# NWP-20261224-05 adds contacts-rows, convergence slice 5's contacts read tool (docs/multi-device-convergence.md
# section 8), pinned byte for byte on an AOSP-shaped contacts2.db: P1 two local raw contacts in _id order (`-` for the
# one with no id row) and a synced one only counted, `end 2 1`; P2 `+` for two id rows (and `-`, `x`, `?`); P3 rows
# and bytes without the id row (a blob data15 counts its bytes); P4 account_type set with a NULL name is synced; P5
# no `data` table or no `version` column: exit 6, empty stdout, one stderr line; P6 exit 3 on a missing file, exit 2
# on no path or an extra argument; P7 a -wal row read, with a db-alone control, and the db's bytes unchanged. Each
# mutant Kn names the case Pm that must convict it.
# NWP-20261227-03 adds contacts-rows' d lines (docs/multi-device-convergence.md section 8.2), the data rows two phones
# can compare: P8 a contact's phone, email and mimetype-less rows as d lines sorted by bytes, no d line for the private
# id row, an id-only contact or a synced one; P9 one contact in two dbs whose provider-local values all differ (the
# raw contact and data _id, version, data_version, is_primary, mimetype_id, the group and photo file ids) and whose
# data rows are inserted in reverse order prints identical d lines; P10 a group-membership row prints no d line (rows
# still counts it); P11 a photo row prints data14 as `-` and data15 as stored. The tool sorts the d lines in C.
# Mutants: K6 the id-row exclusion removed (P8); K7 the sort removed, K8 data._id printed for data1 (P9); K9 the
# group-membership exclusion removed (P10); K10 the photo's data14 printed (P11).
# NWP-20261224-06 adds calendar-rows, convergence slice 5's calendar read tool (docs/multi-device-convergence.md
# section 8): E1 a LOCAL calendar's two events (one with a NULL uid2445) and a synced calendar's event, only counted:
# `end 2 1`; E2 reminders and attendees inserted out of order print sorted by bytes (two attendees of one name, so
# the emails decide), and an event with none prints `.` twice; E3 a description holding a TAB and an LF stays one hex
# field, a NULL dtend prints `-`, a text dtstart `?`; E4 account_type `local` (lower case) and NULL are synced; E5 no
# `Reminders` table or no `uid2445` column: exit 6, empty stdout, one stderr line; E6 exit 3 on a missing file, 2 on
# no path or an extra argument; E7 the db's bytes unchanged, and an event only in a copied -wal is read; E8 `Events`
# as a VIEW whose second row raises "integer overflow" while it is stepped: the first line, no `end`, exit 6. Each
# mutant Ln names the case Em that must convict it.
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
elif kind.startswith("sms"):
    # sms-rows (NWP-20261224-01): AOSP-shaped `sms`, `pdu`, `addr` and `part`, the identity columns among unrelated
    # ones. smswal <path> <dir: the db and its -wal> <dir: the db alone>.
    if kind == "smswal":
        c.execute("PRAGMA journal_mode=WAL")
        c.execute("PRAGMA wal_autocheckpoint=0")
    sms_cols = ["_id INTEGER PRIMARY KEY", "thread_id INTEGER", "address TEXT", "person INTEGER", "date INTEGER",
                "date_sent INTEGER DEFAULT 0", "protocol INTEGER", "read INTEGER DEFAULT 0", "status INTEGER DEFAULT -1",
                "type INTEGER", "reply_path_present INTEGER", "subject TEXT", "body TEXT", "service_center TEXT",
                "locked INTEGER DEFAULT 0", "sub_id INTEGER DEFAULT -1", "error_code INTEGER DEFAULT 0",
                "creator TEXT", "seen INTEGER DEFAULT 0"]
    pdu_cols = ["_id INTEGER PRIMARY KEY AUTOINCREMENT", "thread_id INTEGER", "date INTEGER",
                "date_sent INTEGER DEFAULT 0", "msg_box INTEGER", "read INTEGER DEFAULT 0", "m_id TEXT", "sub TEXT",
                "sub_cs INTEGER", "ct_t TEXT", "m_type INTEGER", "m_size INTEGER", "tr_id TEXT",
                "locked INTEGER DEFAULT 0", "sub_id INTEGER DEFAULT -1", "seen INTEGER DEFAULT 0", "creator TEXT",
                "text_only INTEGER DEFAULT 0"]
    addr_cols = ["_id INTEGER PRIMARY KEY", "msg_id INTEGER", "contact_id INTEGER", "address TEXT", "type INTEGER",
                 "charset INTEGER"]
    part_cols = ["_id INTEGER PRIMARY KEY AUTOINCREMENT", "mid INTEGER", "seq INTEGER DEFAULT 0", "ct TEXT",
                 "name TEXT", "chset INTEGER", "cd TEXT", "fn TEXT", "cid TEXT", "cl TEXT", "_data TEXT", "text TEXT"]
    drop = {"smsnoseen": ("sms", "seen INTEGER DEFAULT 0"), "smsnomid": ("pdu", "m_id TEXT"),
            "smsnoseq": ("part", "seq INTEGER DEFAULT 0")}.get(kind)
    tables = {"sms": sms_cols, "pdu": pdu_cols, "addr": addr_cols, "part": part_cols}
    if drop:
        tables[drop[0]] = [x for x in tables[drop[0]] if x != drop[1]]
    skip = {"smsnosms": "sms", "smsnopart": "part", "smsnoaddr": "addr"}.get(kind)
    for name, cols in tables.items():
        if name == skip:
            continue
        if name == "pdu" and kind == "sms9":
            # S9: `pdu` is a VIEW over pdu_t; its date is abs(date), and the second row stores the int64 minimum,
            # so SQLite raises "integer overflow" while stepping to that row, after the first row was returned.
            c.execute("CREATE TABLE pdu_t (%s)" % ", ".join(cols))
            c.execute("CREATE VIEW pdu AS SELECT _id, m_id, msg_box, abs(date) AS date, date_sent, read, seen, "
                      "locked, sub FROM pdu_t")
            continue
        c.execute("CREATE TABLE %s (%s)" % (name, ", ".join(cols)))
    if skip != "addr":
        c.execute("CREATE INDEX addr_msg ON addr(msg_id)")
    if skip != "part":
        c.execute("CREATE INDEX part_mid ON part(mid)")
    def sms(i, ty, ad, dt, ds, body, rd, sn, lk):
        c.execute("INSERT INTO sms(_id, thread_id, type, address, date, date_sent, body, read, seen, locked, "
                  "service_center, creator) VALUES (?,7,?,?,?,?,?,?,?,?,'+15550000','com.example.planted')",
                  (i, ty, ad, dt, ds, body, rd, sn, lk))
    def pdu(i, mid, box, dt, ds, rd, sn, lk, table="pdu"):
        c.execute("INSERT INTO %s(_id, thread_id, m_id, msg_box, date, date_sent, read, seen, locked, sub, m_type) "
                  "VALUES (?,7,?,?,?,?,?,?,?,'Planted subject',132)" % table, (i, mid, box, dt, ds, rd, sn, lk))
    def addr(mid, ty, ad):
        c.execute("INSERT INTO addr(msg_id, contact_id, type, address, charset) VALUES (?,0,?,?,106)", (mid, ty, ad))
    def part(mid, seq, ct, text):
        c.execute("INSERT INTO part(mid, seq, ct, name, _data, text) VALUES (?,?,?,'planted.bin',"
                  "'/data/user_de/0/com.android.providers.telephony/app_parts/PART_9',?)", (mid, seq, ct, text))
    if kind in ("sms1", "smsnopart", "smsnoaddr", "smsnoseq", "smsnomid"):
        sms(1, 1, "+15550101", 1700000000001, 1700000000000, "a\tb\nc\x00d", 1, 1, 0)
        sms(2, 2, None, 1700000000002, 0, "", 0, 0, 1)
        if kind != "smsnomid":
            pdu(1, "mid-1@x", 1, 1700000001, 1700000000, 1, 1, 0)
            pdu(2, None, 2, 1700000002, 0, 0, 0, 0)
        if kind == "sms1":
            addr(1, 137, "+15550101")
            part(1, -1, "application/smil", "<smil/>")
            part(1, 0, "text/plain", "hi")
            addr(2, 151, "+15550102")
            part(2, 0, "text/plain", "yo")
    elif kind == "sms2":
        pdu(1, "m2", 1, 5, 0, 1, 1, 0)
        addr(1, 151, "+15550199")  # inserted out of their byte order: 151:..99, 137:..01, 151:..00
        addr(1, 137, "+15550101")
        addr(1, 151, "+15550100")
        pdu(2, "m3", 1, 6, 0, 1, 1, 0)  # no addr row, no part row
        addr(99, 130, "+15550999")  # another message's row: never in pdu 1 or 2
    elif kind == "sms3":
        pdu(1, "m3", 1, 5, 0, 1, 1, 0)
        part(1, 2, "text/plain", "c")         # _id 1
        part(1, -1, "application/smil", "s")  # _id 2: neither a text nor media
        part(1, 1, "image/jpeg", None)        # _id 3: the one media part
        part(1, 0, "text/plain", "a")         # _id 4
        part(1, 0, "text/plain", None)        # _id 5: same seq as _id 4, so after it; NULL text prints -
        pdu(2, "m4", 1, 6, 0, 1, 1, 0)
        part(2, 0, "Text/Plain", "z")         # not exactly text/plain: media, not a text
        part(2, 1, None, None)                # a NULL ct is neither: media
    elif kind == "sms4":
        sms(1, 1, "+1", "yesterday", 2.5, "b", 1, None, b"\x01")
        pdu(1, "m4", None, "x", 0, 1, 1, 0)
        addr(1, None, "+1")
        addr(1, "to", "+2")
    elif kind == "sms9":
        sms(1, 1, "+1", 5, 0, "b", 1, 1, 0)
        pdu(1, "1", 1, 5, 0, 0, 0, 0, table="pdu_t")
        pdu(2, "2", 1, -9223372036854775808, 0, 0, 0, 0, table="pdu_t")
    elif kind == "smswal":
        c.commit()
        c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        sms(9, 1, "+1", 9000, 0, "w", 1, 1, 0)  # in the -wal only
        c.commit()
        # Copied while this connection is open, so its close cannot checkpoint the row into the db first (S8).
        shutil.copy(path, posixpath.join(sys.argv[3], "mmssms.db"))
        shutil.copy(path + "-wal", posixpath.join(sys.argv[3], "mmssms.db-wal"))
        shutil.copy(path, posixpath.join(sys.argv[4], "mmssms.db"))
elif kind in ("cr1", "cr2", "cr3", "cr4", "crnodata", "crnover", "crwal"):
    # contacts-rows (NWP-20261224-05): AOSP-shaped contacts2.db, the columns it reads among unrelated ones.
    if kind == "crwal":  # crwal <path> <dir: the db and its -wal> <dir: the db alone>
        c.execute("PRAGMA journal_mode=WAL")
        c.execute("PRAGMA wal_autocheckpoint=0")
    c.execute("CREATE TABLE accounts (_id INTEGER PRIMARY KEY AUTOINCREMENT, account_name TEXT, account_type TEXT, "
              "data_set TEXT)")
    c.execute("CREATE TABLE raw_contacts (_id INTEGER PRIMARY KEY AUTOINCREMENT, account_id INTEGER REFERENCES "
              "accounts(_id), sourceid TEXT, backup_id TEXT, raw_contact_is_read_only INTEGER NOT NULL DEFAULT 0, "
              + ("" if kind == "crnover" else "version INTEGER NOT NULL DEFAULT 1, ") +
              "dirty INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0, contact_id INTEGER, "
              "display_name TEXT, sync1 TEXT)")
    c.execute("CREATE TABLE mimetypes (_id INTEGER PRIMARY KEY AUTOINCREMENT, mimetype TEXT NOT NULL)")
    if kind != "crnodata":
        c.execute("CREATE TABLE data (_id INTEGER PRIMARY KEY AUTOINCREMENT, package_id INTEGER, mimetype_id INTEGER "
                  "NOT NULL, raw_contact_id INTEGER NOT NULL, hash_id TEXT, is_read_only INTEGER NOT NULL DEFAULT 0, "
                  "is_primary INTEGER NOT NULL DEFAULT 0, is_super_primary INTEGER NOT NULL DEFAULT 0, data_version "
                  "INTEGER NOT NULL DEFAULT 0, " + ", ".join("data%d TEXT" % i for i in range(1, 16)) +
                  ", data_sync1 TEXT, data_sync2 TEXT, data_sync3 TEXT, data_sync4 TEXT, carrier_presence INTEGER)")
    # The private type is NOT the first mimetype row, so an id read by position would be wrong.
    mt = {}
    for m in ("vnd.android.cursor.item/name", "vnd.android.cursor.item/phone_v2", "vnd.android.cursor.item/vnd.nowhere.id"):
        mt[m] = c.execute("INSERT INTO mimetypes(mimetype) VALUES (?)", (m,)).lastrowid
    NAME, PHONE, NID = mt["vnd.android.cursor.item/name"], mt["vnd.android.cursor.item/phone_v2"], mt["vnd.android.cursor.item/vnd.nowhere.id"]
    def acct(i, name, typ):
        c.execute("INSERT INTO accounts(_id, account_name, account_type) VALUES (?,?,?)", (i, name, typ))
    def raw(i, a, version=1, deleted=0):
        if kind == "crnover":
            c.execute("INSERT INTO raw_contacts(_id, account_id, deleted, display_name) VALUES (?,?,?,'Planted Name')", (i, a, deleted))
        else:
            c.execute("INSERT INTO raw_contacts(_id, account_id, version, deleted, display_name) VALUES (?,?,?,?,'Planted Name')",
                      (i, a, version, deleted))
    def data(r, m, d1=None, d2=None, d3=None, d15=None):
        if kind == "crnodata":
            return
        c.execute("INSERT INTO data(mimetype_id, raw_contact_id, data1, data2, data3, data15, data_sync1) "
                  "VALUES (?,?,?,?,?,?,'sync-planted')", (m, r, d1, d2, d3, d15))
    if kind in ("cr1", "crnodata", "crnover"):
        acct(1, None, None)                        # the AOSP local account
        acct(2, "u@example.com", "com.google")     # a synced account
        raw(5, 1, 1, 1)                            # inserted out of _id order
        raw(4, 2, 7, 0)
        raw(3, 1, 2, 0)
        data(4, NID, "synced-id")                  # the synced row's id and name are never printed
        data(4, NAME, "Synced Planted")
        data(3, NID, "n3")
        data(3, NAME, "B")                         # 28 + 1 bytes
    elif kind == "cr2":
        acct(1, None, None)
        raw(1, 1); raw(2, 1); raw(3, 1, "v")       # a text version stays text: ?
        data(1, NID, "n1"); data(1, NID, "n1")     # two id rows, the same id: still +
        data(2, NID, None)                         # one id row, data1 NULL: -
        data(3, NID, "")                           # one id row, data1 empty: x
    elif kind == "cr3":
        acct(1, None, None)
        raw(1, 1, 4, 0)
        data(1, NID, "nid-3")                      # not counted in rows or bytes
        data(1, NAME, "A", None, "\u00e9")        # 28 + 1 + 2 (two UTF-8 bytes)
        data(1, PHONE, "12", 2, None, b"\x00\xff")  # 32 + 2 + 1 (the integer 2 as text) + 2 (a blob)
    elif kind == "cr4":
        acct(1, None, "com.example.sync")          # account_type set, account_name NULL: synced
        acct(2, None, None)
        raw(1, 1); raw(2, 2)
        raw(3, 9)                                  # an account that does not exist: synced, never local
        data(1, NAME, "S")
    else:  # crwal
        acct(1, None, None)
        c.commit()
        c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        raw(1, 1, 3, 0)                            # in the -wal only
        data(1, NID, "w")
        c.commit()
        shutil.copy(path, posixpath.join(sys.argv[3], "contacts2.db"))
        shutil.copy(path + "-wal", posixpath.join(sys.argv[3], "contacts2.db-wal"))
        shutil.copy(path, posixpath.join(sys.argv[4], "contacts2.db"))
elif kind in ("cr8", "cr9a", "cr9b"):
    # contacts-rows' d lines (NWP-20261227-03). cr8: two local raw contacts and a synced one. cr9a and cr9b: ONE contact
    # held by two phones, every provider-local value different (raw_contacts._id and version, data._id, data_version,
    # is_primary, mimetype_id, the groups row id, the photo file id) and the data rows inserted in reverse order.
    c.execute("CREATE TABLE accounts (_id INTEGER PRIMARY KEY AUTOINCREMENT, account_name TEXT, account_type TEXT, "
              "data_set TEXT)")
    c.execute("CREATE TABLE raw_contacts (_id INTEGER PRIMARY KEY AUTOINCREMENT, account_id INTEGER, sourceid TEXT, "
              "version INTEGER NOT NULL DEFAULT 1, dirty INTEGER NOT NULL DEFAULT 0, deleted INTEGER NOT NULL DEFAULT 0, "
              "contact_id INTEGER, display_name TEXT)")
    c.execute("CREATE TABLE mimetypes (_id INTEGER PRIMARY KEY AUTOINCREMENT, mimetype TEXT NOT NULL)")
    c.execute("CREATE TABLE data (_id INTEGER PRIMARY KEY AUTOINCREMENT, package_id INTEGER, mimetype_id INTEGER "
              "NOT NULL, raw_contact_id INTEGER NOT NULL, hash_id TEXT, is_read_only INTEGER NOT NULL DEFAULT 0, "
              "is_primary INTEGER NOT NULL DEFAULT 0, is_super_primary INTEGER NOT NULL DEFAULT 0, data_version "
              "INTEGER NOT NULL DEFAULT 0, " + ", ".join("data%d TEXT" % i for i in range(1, 16)) +
              ", data_sync1 TEXT, data_sync2 TEXT, data_sync3 TEXT, data_sync4 TEXT, carrier_presence INTEGER)")
    MIMES = ["vnd.android.cursor.item/name", "vnd.android.cursor.item/phone_v2", "vnd.android.cursor.item/vnd.nowhere.id",
             "vnd.android.cursor.item/email_v2", "vnd.android.cursor.item/group_membership",
             "vnd.android.cursor.item/photo"]
    if kind == "cr9b":
        c.execute("INSERT INTO mimetypes(mimetype) VALUES ('vnd.example.filler')")
        MIMES = MIMES[::-1]
    mt = {m: c.execute("INSERT INTO mimetypes(mimetype) VALUES (?)", (m,)).lastrowid for m in MIMES}
    c.execute("INSERT INTO accounts(_id, account_name, account_type) VALUES (1, NULL, NULL)")
    c.execute("INSERT INTO accounts(_id, account_name, account_type) VALUES (2, 'u@example.com', 'com.google')")
    def raw(i, a, version):
        c.execute("INSERT INTO raw_contacts(_id, account_id, version, deleted, display_name) VALUES (?,?,?,0,'Planted')",
                  (i, a, version))
    def data(i, r, m, dv, prim, **f):
        cols = ["_id", "mimetype_id", "raw_contact_id", "data_version", "is_primary", "data_sync1"] + list(f)
        vals = [i, mt.get(m, 999), r, dv, prim, "sync-planted"] + list(f.values())
        c.execute("INSERT INTO data(%s) VALUES (%s)" % (", ".join(cols), ",".join("?" * len(cols))), vals)
    if kind == "cr8":
        raw(2, 1, 3)
        data(1, 2, "vnd.android.cursor.item/vnd.nowhere.id", 0, 0, data1="n2")
        data(2, 2, "vnd.android.cursor.item/phone_v2", 0, 0, data1="555", data2=2, data3="")
        data(3, 2, "vnd.android.cursor.item/email_v2", 0, 0, data1="a@b", data2=1)  # after phone; sorts before it
        data(4, 2, "no-such-mimetype", 0, 0, data1="o")                             # no mimetypes row: `-`
        raw(3, 1, 1)
        data(5, 3, "vnd.android.cursor.item/vnd.nowhere.id", 0, 0, data1="n3")      # the id row alone: no d line
        raw(4, 2, 1)
        data(6, 4, "vnd.android.cursor.item/vnd.nowhere.id", 0, 0, data1="synced-id")
        data(7, 4, "vnd.android.cursor.item/phone_v2", 0, 0, data1="999")          # synced: never printed
    else:
        b = kind == "cr9b"
        rid = 12 if b else 7
        raw(rid, 1, 9 if b else 2)
        rows = [("vnd.android.cursor.item/vnd.nowhere.id", dict(data1="n9")),
                ("vnd.android.cursor.item/name", dict(data1="Ann", data2="Ann")),
                ("vnd.android.cursor.item/phone_v2", dict(data1="555", data2=2)),
                ("vnd.android.cursor.item/group_membership", dict(data1=33 if b else 11)),
                ("vnd.android.cursor.item/photo", dict(data14=44 if b else 21, data15=b"\x89PNG"))]
        if b:
            rows = rows[::-1]
        for k, (m, f) in enumerate(rows):
            data((100 if b else 1) + k, rid, m, 5 if b else 0, 1 if b else 0, **f)
elif kind in ("cal1", "cal2", "cal3", "cal4", "calnorem", "calnouid", "calwal", "calview"):
    # calendar-rows (NWP-20261224-06): AOSP-shaped Calendars, Events, Reminders and Attendees, the read columns among
    # unrelated ones. calwal <path> <dir: the db and its -wal> <dir: the db alone>, as rowswal.
    if kind == "calwal":
        c.execute("PRAGMA journal_mode=WAL")
        c.execute("PRAGMA wal_autocheckpoint=0")
    c.execute("CREATE TABLE Calendars (_id INTEGER PRIMARY KEY, account_name TEXT, account_type TEXT, _sync_id TEXT, "
              "name TEXT, calendar_displayName TEXT, calendar_color INTEGER, visible INTEGER NOT NULL DEFAULT 1, "
              "sync_events INTEGER NOT NULL DEFAULT 0, ownerAccount TEXT)")
    ev_cols = ("_id INTEGER PRIMARY KEY AUTOINCREMENT, _sync_id TEXT, dirty INTEGER, lastSynced INTEGER DEFAULT 0, "
               "calendar_id INTEGER NOT NULL, title TEXT, eventLocation TEXT, description TEXT, eventColor INTEGER, "
               "eventStatus INTEGER, selfAttendeeStatus INTEGER NOT NULL DEFAULT 0, dtstart INTEGER, dtend INTEGER, "
               "eventTimezone TEXT, duration TEXT, allDay INTEGER NOT NULL DEFAULT 0, accessLevel INTEGER NOT NULL "
               "DEFAULT 0, availability INTEGER NOT NULL DEFAULT 0, hasAlarm INTEGER NOT NULL DEFAULT 0, rrule TEXT, "
               "rdate TEXT, exrule TEXT, exdate TEXT, original_id INTEGER, deleted INTEGER NOT NULL DEFAULT 0, "
               "eventEndTimezone TEXT, organizer TEXT" + ("" if kind == "calnouid" else ", uid2445 TEXT"))
    if kind == "calview":
        # Events is a VIEW whose dtstart is abs() of the stored one: the second row's abs(-9223372036854775808)
        # raises "integer overflow" while it is stepped, after the first row was returned (E8).
        c.execute("CREATE TABLE EventsRaw (%s)" % ev_cols)
        c.execute("CREATE VIEW Events AS SELECT _id, calendar_id, title, eventLocation, description, abs(dtstart) AS "
                  "dtstart, dtend, eventTimezone, duration, allDay, accessLevel, availability, rrule, rdate, exrule, "
                  "exdate, deleted, eventEndTimezone, uid2445 FROM EventsRaw")
        evt = "EventsRaw"
    else:
        c.execute("CREATE TABLE Events (%s)" % ev_cols)
        evt = "Events"
    if kind != "calnorem":
        c.execute("CREATE TABLE Reminders (_id INTEGER PRIMARY KEY, event_id INTEGER, minutes INTEGER, "
                  "method INTEGER NOT NULL DEFAULT 0)")
        c.execute("CREATE INDEX remindersEventIdIndex ON Reminders (event_id)")
    c.execute("CREATE TABLE Attendees (_id INTEGER PRIMARY KEY, event_id INTEGER, attendeeName TEXT, attendeeEmail "
              "TEXT, attendeeStatus INTEGER, attendeeRelationship INTEGER, attendeeType INTEGER, attendeeIdentity "
              "TEXT, attendeeIdNamespace TEXT)")
    c.execute("CREATE INDEX attendeesEventIdIndex ON Attendees (event_id)")
    def cal(i, atype, aname="Imported"):
        c.execute("INSERT INTO Calendars(_id, account_name, account_type, name, calendar_displayName, ownerAccount) "
                  "VALUES (?,?,?,?,?,?)", (i, aname, atype, aname, aname, aname))
    # ev(_id, calendar_id, uid2445, deleted, title, eventLocation, description, dtstart, dtend, duration,
    #    eventTimezone, eventEndTimezone, allDay, rrule, rdate, exrule, exdate, availability, accessLevel)
    def ev(*r):
        c.execute("INSERT INTO %s(_id, calendar_id, uid2445, deleted, title, eventLocation, description, dtstart, "
                  "dtend, duration, eventTimezone, eventEndTimezone, allDay, rrule, rdate, exrule, exdate, "
                  "availability, accessLevel, organizer, eventStatus) VALUES (%s, 'planted@example.com', 1)"
                  % (evt, ",".join("?" * len(r))), r)
    def rem(e, m, meth):
        c.execute("INSERT INTO Reminders(event_id, minutes, method) VALUES (?,?,?)", (e, m, meth))
    def att(e, email, name, rel, typ, st):
        c.execute("INSERT INTO Attendees(event_id, attendeeEmail, attendeeName, attendeeRelationship, attendeeType, "
                  "attendeeStatus, attendeeIdentity) VALUES (?,?,?,?,?,?,'id')", (e, email, name, rel, typ, st))
    if kind in ("cal1", "calnorem", "calnouid"):
        cal(1, "LOCAL")
        cal(2, "com.google", "planted@example.com")
        if kind == "calnouid":
            c.execute("INSERT INTO Events(_id, calendar_id, title) VALUES (1, 1, 'Lunch')")
        else:
            ev(1, 1, "u1@nowhere", 0, "Lunch", "Cafe", "", 1700000000000, 1700003600000, None, "UTC", None, 0, None,
               None, None, None, 0, 0)
            ev(2, 2, "sync@example.com", 0, "Synced Secret", "Office", "planted", 1700000000000, 1700003600000, None,
               "UTC", None, 0, None, None, None, None, 0, 0)
            ev(3, 1, None, 1, "Run", None, None, 1700000000000, None, "PT1H", "Europe/Berlin", "Europe/Berlin", 1,
               "FREQ=DAILY", None, None, "20231115T000000Z", 1, 2)
        if kind == "cal1":
            att(2, "boss@example.com", "Boss", 2, 1, 1)  # a synced event's attendee: never printed
            rem(2, 15, 1)
    elif kind == "cal2":
        cal(1, "LOCAL")
        ev(1, 1, "u2@nowhere", 0, "Meeting", None, None, 1, 2, None, "UTC", None, 0, None, None, None, None, 0, 0)
        ev(2, 1, "u3@nowhere", 0, "Alone", None, None, 3, 4, None, "UTC", None, 0, None, None, None, None, 0, 0)
        # Inserted out of byte order; by bytes "10:1" sorts before "5:1", and with one name the emails decide.
        rem(1, 5, 1)
        rem(1, 10, 1)
        att(1, "zed@example.com", "Same", 1, 1, 0)
        att(1, "amy@example.com", "Same", 2, 1, 1)
    elif kind == "cal3":
        cal(1, "LOCAL")
        ev(1, 1, "u4@nowhere", 0, "T", None, "a\tb\nc", "soon", None, None, None, None, 0, None, None, None, None, 0,
           0)
    elif kind == "cal4":
        cal(1, "LOCAL")
        cal(2, "local", "lower")
        cal(3, None, "nulltype")
        ev(1, 2, "u5@nowhere", 0, "Lower", None, None, 1, 2, None, None, None, 0, None, None, None, None, 0, 0)
        ev(2, 3, "u6@nowhere", 0, "Null", None, None, 1, 2, None, None, None, 0, None, None, None, None, 0, 0)
    elif kind == "calview":
        cal(1, "LOCAL")
        ev(1, 1, "u7@nowhere", 0, "First", None, None, 5, 6, None, None, None, 0, None, None, None, None, 0, 0)
        ev(2, 1, "u8@nowhere", 0, "Second", None, None, -9223372036854775808, 6, None, None, None, 0, None, None,
           None, None, 0, 0)
    else:  # calwal
        cal(1, "LOCAL")
        c.commit()
        c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        ev(9, 1, "u9@nowhere", 0, "Wal", None, None, 7, 8, None, None, None, 0, None, None, None, None, 0, 0)
        c.commit()
        shutil.copy(path, posixpath.join(sys.argv[3], "calendar.db"))
        shutil.copy(path + "-wal", posixpath.join(sys.argv[3], "calendar.db-wal"))
        shutil.copy(path, posixpath.join(sys.argv[4], "calendar.db"))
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
  sms_case "$T" "$d"
  contacts_case "$T" "$d"
  cal_case "$T" "$d"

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

# sms_case <tool> <dir>: sms-rows (NWP-20261224-01), S1-S9. Output is captured in files and compared byte for byte
# with cmp against the expected lines written out here.
sms_case() {
  local T="$1" d="$2" rc g b f
  echo "== sms-rows =="
  fx sms1 "$d/s1.db"; fx sms2 "$d/s2.db"; fx sms3 "$d/s3.db"; fx sms4 "$d/s4.db"; fx sms9 "$d/s9.db"
  for f in smsnosms smsnopart smsnoaddr smsnoseq smsnomid smsnoseen; do fx "$f" "$d/$f.db"; done

  printf 's\t1\t2b3135353530313031\t1700000000001\t1700000000000\t6109620a630064\t1\t1\t0\n' > "$d/s1.want"
  printf 's\t2\t-\t1700000000002\t0\tx\t0\t0\t1\n' >> "$d/s1.want"
  printf 'm\t6d69642d314078\t1\t1700000001\t1700000000\t1\t1\t0\t137:2b3135353530313031\t6869\t0\n' >> "$d/s1.want"
  printf 'm\t-\t2\t1700000002\t0\t0\t0\t0\t151:2b3135353530313032\t796f\t0\nend 4\n' >> "$d/s1.want"
  "$T" sms-rows "$d/s1.db" > "$d/s1.out" 2>/dev/null; rc=$?
  cmp -s "$d/s1.out" "$d/s1.want" && ok "S1 two SMS then two MMS: address, body and m_id as hex (TAB/LF/NUL body one field, NULL -, empty x), then end 4" ||
    no "S1 two SMS then two MMS: address, body and m_id as hex (TAB/LF/NUL body one field, NULL -, empty x), then end 4 (exit $rc, got '$(head -c 600 "$d/s1.out" | tr '\t\n\0' '>/@')')"
  eq "S1 exits 0" "$rc" 0

  printf 'm\t6d32\t1\t5\t0\t1\t1\t0\t137:2b3135353530313031,151:2b3135353530313030,151:2b3135353530313939\t.\t0\n' > "$d/s2.want"
  printf 'm\t6d33\t1\t6\t0\t1\t1\t0\t.\t.\t0\nend 2\n' >> "$d/s2.want"
  "$T" sms-rows "$d/s2.db" > "$d/s2.out" 2>/dev/null; rc=$?
  cmp -s "$d/s2.out" "$d/s2.want" && ok "S2 addr tokens sorted by their bytes whatever the insert order; no addr and no text print . and ." ||
    no "S2 addr tokens sorted by their bytes whatever the insert order; no addr and no text print . and . (exit $rc, got '$(head -c 600 "$d/s2.out" | tr '\t\n' '>/')')"

  printf 'm\t6d33\t1\t5\t0\t1\t1\t0\t.\t61,-,63\t1\n' > "$d/s3.want"
  printf 'm\t6d34\t1\t6\t0\t1\t1\t0\t.\t.\t2\nend 2\n' >> "$d/s3.want"
  "$T" sms-rows "$d/s3.db" > "$d/s3.out" 2>/dev/null; rc=$?
  cmp -s "$d/s3.out" "$d/s3.want" && ok "S3 text parts in seq then _id order, NULL text -, smil not media, one image media 1; Text/Plain and NULL ct are media" ||
    no "S3 text parts in seq then _id order, NULL text -, smil not media, one image media 1; Text/Plain and NULL ct are media (exit $rc, got '$(head -c 600 "$d/s3.out" | tr '\t\n' '>/')')"

  printf 's\t1\t2b31\t?\t?\t62\t1\t-\t?\nm\t6d34\t-\t?\t0\t1\t1\t0\t-:2b31,?:2b32\t.\t0\nend 2\n' > "$d/s4.want"
  "$T" sms-rows "$d/s4.db" > "$d/s4.out" 2>/dev/null; rc=$?
  cmp -s "$d/s4.out" "$d/s4.want" && ok "S4 a text or real date prints ?, a NULL msg_box -, a NULL or text addr type -: or ?:" ||
    no "S4 a text or real date prints ?, a NULL msg_box -, a NULL or text addr type -: or ?: (exit $rc, got '$(head -c 600 "$d/s4.out" | tr '\t\n' '>/')')"

  for f in smsnosms smsnopart smsnoaddr smsnoseq smsnomid smsnoseen; do
    "$T" sms-rows "$d/$f.db" > "$d/s5.out" 2> "$d/s5.err"; rc=$?
    eq "S5 $f: exit 6 and empty stdout" "$rc $(wc -c < "$d/s5.out" | tr -d ' ')" "6 0"
    case "$(wc -l < "$d/s5.err" | tr -d ' ') $(head -c 10 "$d/s5.err")" in
      "1 sms-rows: ") [ -z "$(tail -c1 "$d/s5.err")" ] && ok "S5 $f: one stderr line 'sms-rows: <error>' ending in LF" || no "S5 $f: stderr unterminated" ;;
      *) no "S5 $f: one stderr line 'sms-rows: <error>' ending in LF (got '$(tr '\n' '/' < "$d/s5.err")')" ;;
    esac
  done

  "$T" sms-rows "$d/sgone.db" >/dev/null 2>&1; rc=$?
  eq "S6 missing file: exits 3 and is not created" "$rc $([ -e "$d/sgone.db" ] && echo created || echo absent)" "3 absent"
  "$T" sms-rows "$d/s1.db" >/dev/null 2>&1; g=$?
  "$T" sms-rows >/dev/null 2>&1; b=$?; eq "S6 no path exits 2 where a valid path exits 0" "$g $b" "0 2"
  "$T" sms-rows "$d/s1.db" x >/dev/null 2>&1; b=$?; eq "S6 an extra argument exits 2 where a valid path exits 0" "$g $b" "0 2"

  # S7: fresh rollback-journal fixtures, so the first run of any build is the one measured.
  for f in sms1 sms3 smsnopart sms9; do
    fx "$f" "$d/s7-$f.db"
    [ -s "$d/s7-$f.db" ] && ok "S7 control: $f exists and is non-empty" || no "S7 control: $f is missing or empty"
  done
  s7_run "$T" 0 "$d/s7-sms1.db"
  s7_run "$T" 0 "$d/s7-sms3.db"
  s7_run "$T" 6 "$d/s7-smsnopart.db"
  s7_run "$T" 6 "$d/s7-sms9.db"
  s7_run "$T" 2 "$d/s7-sms1.db" x
  s7_run "$T" 0 "$d/s7-sms1.db"

  mkdir -p "$d/sw" "$d/swa"
  fx smswal "$d/sw.db" "$d/sw" "$d/swa"
  printf 's\t1\t2b31\t9000\t0\t77\t1\t1\t0\nend 1\n' > "$d/s8.want"
  "$T" sms-rows "$d/sw/mmssms.db" > "$d/s8.out" 2>/dev/null; rc=$?
  cmp -s "$d/s8.out" "$d/s8.want" && ok "S8 a row only in the copied -wal is printed, then end 1" ||
    no "S8 a row only in the copied -wal is printed, then end 1 (exit $rc, got '$(tr '\t\n' '>/' < "$d/s8.out")')"
  "$T" sms-rows "$d/swa/mmssms.db" > "$d/s8a.out" 2>/dev/null; rc=$?
  eq "S8 control: the db copied alone prints end 0 alone" "$rc $(tr '\n' '/' < "$d/s8a.out")" "0 end 0/"

  printf 's\t1\t2b31\t5\t0\t62\t1\t1\t0\nm\t31\t1\t5\t0\t0\t0\t0\t.\t.\t0\n' > "$d/s9.want"
  "$T" sms-rows "$d/s9.db" > "$d/s9.out" 2> "$d/s9.err"; rc=$?
  cmp -s "$d/s9.out" "$d/s9.want" && ok "S9 a step error after the first MMS: the rows before it, and no end line" ||
    no "S9 a step error after the first MMS: the rows before it, and no end line (exit $rc, got '$(tr '\t\n' '>/' < "$d/s9.out")')"
  eq "S9 exits 6" "$rc" 6
  case "$(wc -l < "$d/s9.err" | tr -d ' ') $(head -c 10 "$d/s9.err")" in
    "1 sms-rows: ") [ -z "$(tail -c1 "$d/s9.err")" ] && ok "S9 one stderr line 'sms-rows: <error>' ending in LF" || no "S9 stderr unterminated" ;;
    *) no "S9 one stderr line 'sms-rows: <error>' ending in LF (got '$(tr '\n' '/' < "$d/s9.err")')" ;;
  esac
}

# s7_run <tool> <want exit> <db> [extra arg]: `sms-rows <db> [extra]`; the db's sha256 is the same after the run.
s7_run() {
  local T="$1" want="$2" db="$3" before after rc
  shift 3
  before="$(sha256sum < "$db")"
  "$T" sms-rows "$db" "$@" >/dev/null 2>&1; rc=$?
  after="$(sha256sum < "$db")"
  eq "S7 sms-rows $(basename "$db")${1:+ $1}: exit $want and the db bytes are unchanged" \
     "$rc $([ "$before" = "$after" ] && echo unchanged || echo changed)" "$want unchanged"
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

# wl <field>...: one expected output line, the fields joined by TAB, then LF.
wl() { local IFS=$'\t'; printf '%s\n' "$*"; }
# hx <text>: the text's bytes as lower-case hex, as the tool prints a field.
hx() { printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }

# contacts_case <tool> <dir>: contacts-rows (NWP-20261224-05), P1-P11 (P8-P11: the d lines, NWP-20261227-03). Output is compared byte for byte with cmp.
contacts_case() {
  local T="$1" d="$2" rc g b f before after
  echo "== contacts-rows =="
  fx cr1 "$d/p1.db"; fx cr2 "$d/p2.db"; fx cr3 "$d/p3.db"; fx cr4 "$d/p4.db"
  fx crnodata "$d/p5a.db"; fx crnover "$d/p5b.db"

  printf 'c\t6e33\t2\t0\t1\t29\nd\t%s\t42\t-\t-\t-\t-\t-\t-\t-\t-\t-\t-\t-\t-\t-\t-\nc\t-\t1\t1\t0\t0\nend 2 1\n' \
    "$(hx vnd.android.cursor.item/name)" > "$d/p1.want"
  "$T" contacts-rows "$d/p1.db" > "$d/p1.out" 2>/dev/null; rc=$?
  cmp -s "$d/p1.out" "$d/p1.want" && ok "P1 two local raw contacts in _id order (- for no id row), the synced one only counted: end 2 1" ||
    no "P1 two local raw contacts in _id order (- for no id row), the synced one only counted: end 2 1 (exit $rc, got '$(head -c 400 "$d/p1.out" | tr '\t\n' '>/')')"
  eq "P1 exits 0" "$rc" 0

  printf 'c\t+\t1\t0\t0\t0\nc\t-\t1\t0\t0\t0\nc\tx\t?\t0\t0\t0\nend 3 0\n' > "$d/p2.want"
  "$T" contacts-rows "$d/p2.db" > "$d/p2.out" 2>/dev/null; rc=$?
  cmp -s "$d/p2.out" "$d/p2.want" && ok "P2 two id rows print +, a NULL id -, an empty id x, a text version ?" ||
    no "P2 two id rows print +, a NULL id -, an empty id x, a text version ? (exit $rc, got '$(tr '\t\n' '>/' < "$d/p2.out")')"

  { printf 'c\t6e69642d33\t4\t0\t2\t68\n'
    wl d "$(hx vnd.android.cursor.item/name)" 41 - c3a9 - - - - - - - - - - - -
    wl d "$(hx vnd.android.cursor.item/phone_v2)" 3132 32 - - - - - - - - - - - - 00ff
    printf 'end 1 0\n'; } > "$d/p3.want"
  "$T" contacts-rows "$d/p3.db" > "$d/p3.out" 2>/dev/null; rc=$?
  cmp -s "$d/p3.out" "$d/p3.want" && ok "P3 a name and a phone row: rows 2, bytes 68 (mimetypes, UTF-8, an integer, a blob data15; the id row not counted)" ||
    no "P3 a name and a phone row: rows 2, bytes 68 (exit $rc, got '$(tr '\t\n' '>/' < "$d/p3.out")')"

  printf 'c\t-\t1\t0\t0\t0\nend 1 2\n' > "$d/p4.want"
  "$T" contacts-rows "$d/p4.db" > "$d/p4.out" 2>/dev/null; rc=$?
  cmp -s "$d/p4.out" "$d/p4.want" && ok "P4 account_type set with a NULL name, and a missing account, are synced: end 1 2" ||
    no "P4 account_type set with a NULL name, and a missing account, are synced: end 1 2 (exit $rc, got '$(tr '\t\n' '>/' < "$d/p4.out")')"

  for f in p5a p5b; do
    "$T" contacts-rows "$d/$f.db" > "$d/p5.out" 2> "$d/p5.err"; rc=$?
    eq "P5 $f: exit 6 and empty stdout" "$rc $(wc -c < "$d/p5.out" | tr -d ' ')" "6 0"
    case "$(wc -l < "$d/p5.err" | tr -d ' ') $(head -c 15 "$d/p5.err")" in
      "1 contacts-rows: ") [ -z "$(tail -c1 "$d/p5.err")" ] && ok "P5 $f: one stderr line 'contacts-rows: <error>' ending in LF" || no "P5 $f: stderr unterminated" ;;
      *) no "P5 $f: one stderr line 'contacts-rows: <error>' ending in LF (got '$(tr '\n' '/' < "$d/p5.err")')" ;;
    esac
  done

  "$T" contacts-rows "$d/pgone.db" >/dev/null 2>&1; rc=$?
  eq "P6 missing file: exits 3 and is not created" "$rc $([ -e "$d/pgone.db" ] && echo created || echo absent)" "3 absent"
  "$T" contacts-rows "$d/p1.db" >/dev/null 2>&1; g=$?
  "$T" contacts-rows >/dev/null 2>&1; b=$?; eq "P6 no path exits 2 where a valid path exits 0" "$g $b" "0 2"
  "$T" contacts-rows "$d/p1.db" x >/dev/null 2>&1; b=$?; eq "P6 an extra argument exits 2 where a valid path exits 0" "$g $b" "0 2"

  mkdir -p "$d/pw" "$d/pwa"
  fx crwal "$d/pw.db" "$d/pw" "$d/pwa"
  printf 'c\t77\t3\t0\t0\t0\nend 1 0\n' > "$d/p7.want"
  "$T" contacts-rows "$d/pw/contacts2.db" > "$d/p7.out" 2>/dev/null; rc=$?
  cmp -s "$d/p7.out" "$d/p7.want" && ok "P7 a raw contact only in the copied -wal is printed, then end 1 0" ||
    no "P7 a raw contact only in the copied -wal is printed, then end 1 0 (exit $rc, got '$(tr '\t\n' '>/' < "$d/p7.out")')"
  "$T" contacts-rows "$d/pwa/contacts2.db" > "$d/p7a.out" 2>/dev/null; rc=$?
  eq "P7 control: the db copied alone prints end 0 0 alone" "$rc $(tr '\n' '/' < "$d/p7a.out")" "0 end 0 0/"

  # P8-P11 (NWP-20261227-03): the d lines.
  fx cr8 "$d/p8.db"
  { wl c 6e32 3 0 3 73
    wl d - 6f - - - - - - - - - - - - - -
    wl d "$(hx vnd.android.cursor.item/email_v2)" 614062 31 - - - - - - - - - - - - -
    wl d "$(hx vnd.android.cursor.item/phone_v2)" 353535 32 x - - - - - - - - - - - -
    wl c 6e33 1 0 0 0
    printf 'end 2 1\n'; } > "$d/p8.want"
  "$T" contacts-rows "$d/p8.db" > "$d/p8.out" 2>/dev/null; rc=$?
  cmp -s "$d/p8.out" "$d/p8.want" && ok "P8 a contact's data rows as d lines sorted by bytes (a missing mimetype -, an empty field x), an id-only contact and a synced one print none" ||
    no "P8 a contact's data rows as d lines sorted by bytes (exit $rc, got '$(tr '\t\n' '>/' < "$d/p8.out")')"
  case "$(cat "$d/p8.out")" in
    *"$(hx vnd.android.cursor.item/vnd.nowhere.id)"*) no "P8 the private id row printed as a d line" ;;
    *) ok "P8 the private id row prints no d line" ;;
  esac

  fx cr9a "$d/p9a.db"; fx cr9b "$d/p9b.db"
  "$T" contacts-rows "$d/p9a.db" > "$d/p9a.out" 2>/dev/null
  "$T" contacts-rows "$d/p9b.db" > "$d/p9b.out" 2>/dev/null
  grep '^d' "$d/p9a.out" > "$d/p9a.d"; grep '^d' "$d/p9b.out" > "$d/p9b.d"
  { wl d "$(hx vnd.android.cursor.item/name)" 416e6e 416e6e - - - - - - - - - - - - -
    wl d "$(hx vnd.android.cursor.item/phone_v2)" 353535 32 - - - - - - - - - - - - -
    wl d "$(hx vnd.android.cursor.item/photo)" - - - - - - - - - - - - - - 89504e47; } > "$d/p9.want"
  cmp -s "$d/p9a.d" "$d/p9.want" && cmp -s "$d/p9b.d" "$d/p9.want" &&
    ok "P9 one contact on two phones (other _id, raw_contact_id, version, data_version, mimetype_id, group and photo ids, insertion order): identical d lines, sorted" ||
    no "P9 one contact on two phones: identical sorted d lines (got '$(tr '\t\n' '>/' < "$d/p9a.d")' and '$(tr '\t\n' '>/' < "$d/p9b.d")')"
  eq "P9 the two phones' c lines: one nid, versions 2 and 9" "$(sed -n 1p "$d/p9a.out" | cut -f2,3) $(sed -n 1p "$d/p9b.out" | cut -f2,3)" \
    "$(printf '6e39\t2 6e39\t9')"
  case "$(cat "$d/p9a.out" "$d/p9b.out")" in
    *"$(hx vnd.android.cursor.item/group_membership)"*) no "P10 a group-membership row printed as a d line" ;;
    *) ok "P10 a group-membership row prints no d line (rows still counts it: 4)" ;;
  esac
  eq "P10 rows counts the group row" "$(sed -n 1p "$d/p9a.out" | cut -f5)" 4
  eq "P11 a photo row prints data14 as - and keeps data15" \
    "$(grep "^d	$(hx vnd.android.cursor.item/photo)	" "$d/p9a.out" | cut -f16,17)" "$(printf -- '-\t89504e47')"

  # P7: fresh rollback-journal fixtures, so the first run of any build is the one measured.
  for f in cr1 cr2 cr3 cr4 crnodata cr8 cr9a; do
    fx "$f" "$d/p7-$f.db"
    before="$(sha256sum < "$d/p7-$f.db")"
    "$T" contacts-rows "$d/p7-$f.db" >/dev/null 2>&1; rc=$?
    after="$(sha256sum < "$d/p7-$f.db")"
    eq "P7 contacts-rows $f: exit $([ "$f" = crnodata ] && echo 6 || echo 0) and the db bytes are unchanged" \
       "$rc $([ "$before" = "$after" ] && echo unchanged || echo changed)" "$([ "$f" = crnodata ] && echo 6 || echo 0) unchanged"
  done
}


# cal_case <tool> <dir>: calendar-rows (NWP-20261224-06), E1-E8. Output is captured in files and compared byte for
# byte with cmp, as rows_case does.
cal_case() {
  local T="$1" d="$2" rc g b f
  echo "== calendar-rows =="
  fx cal1 "$d/e1.db"; fx cal2 "$d/e2.db"; fx cal3 "$d/e3.db"; fx cal4 "$d/e4.db"
  fx calnorem "$d/e5r.db"; fx calnouid "$d/e5u.db"; fx calview "$d/e8.db"

  { wl e 7531406e6f7768657265 0 4c756e6368 43616665 x 1700000000000 1700003600000 - 555443 - 0 - - - - 0 0 . .
    wl e - 1 52756e - - 1700000000000 - 50543148 4575726f70652f4265726c696e 4575726f70652f4265726c696e 1 \
       465245513d4441494c59 - - 3230323331313135543030303030305a 1 2 . .
    echo "end 2 1"; } > "$d/e1.want"
  "$T" calendar-rows "$d/e1.db" > "$d/e1.out" 2>/dev/null; rc=$?
  cmp -s "$d/e1.out" "$d/e1.want" && ok "E1 the LOCAL calendar's two events (one with no uid2445) in _id order, the synced event only counted: end 2 1" ||
    no "E1 the LOCAL calendar's two events (one with no uid2445) in _id order, the synced event only counted: end 2 1 (exit $rc, got '$(head -c 600 "$d/e1.out" | tr '\t\n' '>/')')"
  eq "E1 exits 0" "$rc" 0

  { wl e 7532406e6f7768657265 0 4d656574696e67 - - 1 2 - 555443 - 0 - - - - 0 0 10:1,5:1 \
       616d79406578616d706c652e636f6d:53616d65:2:1:1,7a6564406578616d706c652e636f6d:53616d65:1:1:0
    wl e 7533406e6f7768657265 0 416c6f6e65 - - 3 4 - 555443 - 0 - - - - 0 0 . .
    echo "end 2 0"; } > "$d/e2.want"
  "$T" calendar-rows "$d/e2.db" > "$d/e2.out" 2>/dev/null; rc=$?
  cmp -s "$d/e2.out" "$d/e2.want" && ok "E2 reminders and attendees inserted out of order print sorted by bytes; an event with none prints . twice" ||
    no "E2 reminders and attendees inserted out of order print sorted by bytes; an event with none prints . twice (exit $rc, got '$(head -c 600 "$d/e2.out" | tr '\t\n' '>/')')"

  { wl e 7534406e6f7768657265 0 54 - 6109620a63 '?' - - - - 0 - - - - 0 0 . .
    echo "end 1 0"; } > "$d/e3.want"
  "$T" calendar-rows "$d/e3.db" > "$d/e3.out" 2>/dev/null; rc=$?
  cmp -s "$d/e3.out" "$d/e3.want" && ok "E3 a description holding a TAB and an LF is one hex field, a NULL dtend prints -, a text dtstart prints ?" ||
    no "E3 a description holding a TAB and an LF is one hex field, a NULL dtend prints -, a text dtstart prints ? (exit $rc, got '$(tr '\t\n' '>/' < "$d/e3.out")')"

  "$T" calendar-rows "$d/e4.db" > "$d/e4.out" 2>/dev/null; rc=$?
  eq "E4 account_type 'local' (lower case) and NULL are synced, not local: end 0 2 alone" "$rc $(tr '\n' '/' < "$d/e4.out")" "0 end 0 2/"

  for f in e5r e5u; do
    "$T" calendar-rows "$d/$f.db" > "$d/e5.out" 2> "$d/e5.err"; rc=$?
    eq "E5 $f: exit 6 and empty stdout" "$rc $(wc -c < "$d/e5.out" | tr -d ' ')" "6 0"
    case "$(wc -l < "$d/e5.err" | tr -d ' ') $(head -c 15 "$d/e5.err")" in
      "1 calendar-rows: ") [ -z "$(tail -c1 "$d/e5.err")" ] && ok "E5 $f: one stderr line 'calendar-rows: <error>' ending in LF" || no "E5 $f: stderr unterminated" ;;
      *) no "E5 $f: one stderr line 'calendar-rows: <error>' ending in LF (got '$(tr '\n' '/' < "$d/e5.err")')" ;;
    esac
  done

  "$T" calendar-rows "$d/egone.db" >/dev/null 2>&1; rc=$?
  eq "E6 missing file: exits 3 and is not created" "$rc $([ -e "$d/egone.db" ] && echo created || echo absent)" "3 absent"
  "$T" calendar-rows "$d/e1.db" >/dev/null 2>&1; g=$?
  "$T" calendar-rows >/dev/null 2>&1; b=$?; eq "E6 no path exits 2 where a valid path exits 0" "$g $b" "0 2"
  "$T" calendar-rows "$d/e1.db" x >/dev/null 2>&1; b=$?; eq "E6 an extra argument exits 2 where a valid path exits 0" "$g $b" "0 2"

  # E7: a fresh rollback-journal fixture, so the first run of any build is the one measured.
  fx cal1 "$d/e7.db"
  [ -s "$d/e7.db" ] && ok "E7 control: the calendar db exists and is non-empty" || no "E7 control: the calendar db is missing or empty"
  g="$(sha256sum < "$d/e7.db")"
  "$T" calendar-rows "$d/e7.db" >/dev/null 2>&1; rc=$?
  b="$(sha256sum < "$d/e7.db")"
  eq "E7 calendar-rows exits 0 and the db bytes are unchanged" "$rc $([ "$g" = "$b" ] && echo unchanged || echo changed)" "0 unchanged"
  mkdir -p "$d/ew" "$d/ewa"
  fx calwal "$d/ew.db" "$d/ew" "$d/ewa"
  { wl e 7539406e6f7768657265 0 57616c - - 7 8 - - - 0 - - - - 0 0 . .
    echo "end 1 0"; } > "$d/e7w.want"
  "$T" calendar-rows "$d/ew/calendar.db" > "$d/e7w.out" 2>/dev/null; rc=$?
  cmp -s "$d/e7w.out" "$d/e7w.want" && ok "E7 an event only in the copied -wal is printed, then end 1 0" ||
    no "E7 an event only in the copied -wal is printed, then end 1 0 (exit $rc, got '$(tr '\t\n' '>/' < "$d/e7w.out")')"
  "$T" calendar-rows "$d/ewa/calendar.db" > "$d/e7a.out" 2>/dev/null; rc=$?
  eq "E7 control: the db copied alone prints end 0 0 alone" "$rc $(tr '\n' '/' < "$d/e7a.out")" "0 end 0 0/"

  wl e 7537406e6f7768657265 0 4669727374 - - 5 6 - - - 0 - - - - 0 0 . . > "$d/e8.want"
  "$T" calendar-rows "$d/e8.db" > "$d/e8.out" 2> "$d/e8.err"; rc=$?
  cmp -s "$d/e8.out" "$d/e8.want" && ok "E8 a step error after the first event: that event's line and no end line" ||
    no "E8 a step error after the first event: that event's line and no end line (exit $rc, got '$(tr '\t\n' '>/' < "$d/e8.out")')"
  case "$rc $(wc -l < "$d/e8.err" | tr -d ' ') $(head -c 15 "$d/e8.err")" in
    "6 1 calendar-rows: ") ok "E8 exits 6 with one stderr line 'calendar-rows: <error>'" ;;
    *) no "E8 exits 6 with one stderr line 'calendar-rows: <error>' (exit $rc, got '$(tr '\n' '/' < "$d/e8.err")')" ;;
  esac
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
    "N1 S2 sms-rows addr tokens not sorted|if (addrs->n > 1) qsort(addrs->v, addrs->n, sizeof(*addrs->v), tok_cmp); /* sms-rows addr sort */|(void)tok_cmp;"
    "N2 S3 sms-rows text parts in _id order only|ORDER BY seq, _id;|ORDER BY _id;"
    "N3 S3 sms-rows smil part counted as media|ct NOT IN ('text/plain', 'application/smil')|ct NOT IN ('text/plain')"
    "N4 S9 sms-rows end printed after a step error|fprintf(stderr, \"sms-rows: %s\\n\", err); /* sms-rows error */|printf(\"end %llu\\n\", rows); fprintf(stderr, \"sms-rows: %s\\n\", err);"
    "N5 S1 sms-rows address printed raw, not hex|put_hex_field(s, 1); /* sms address */|fputs(sqlite3_column_text(s, 1) ? (const char *)sqlite3_column_text(s, 1) : \"\", stdout);"
    "N6 S1 sms-rows NULL m_id printed as x|put_hex_field(p, 1); /* pdu m_id */|if (sqlite3_column_type(p, 1) == SQLITE_NULL) fputs(\"x\", stdout); else put_hex_field(p, 1);"
    "K1 P1 contacts-rows prints synced rows|\"FROM raw_contacts r WHERE \" NW_LOCAL \" ORDER BY r._id;\"|\"FROM raw_contacts r WHERE 1 OR \" NW_LOCAL \" ORDER BY r._id;\""
    "K2 P3 contacts-rows counts the private row in rows|\"(SELECT COUNT(*) FROM data d WHERE d.raw_contact_id = r._id AND NOT \" NW_IS_ID \"), \"|\"(SELECT COUNT(*) FROM data d WHERE d.raw_contact_id = r._id), \""
    "K3 P2 contacts-rows reads two id rows as the first|if (ids == 1)|if (ids >= 1)"
    "K4 P4 contacts-rows decides local by account_name NULL|a.account_type IS NULL)\"|a.account_name IS NULL)\""
    "K5 P1 contacts-rows end without the synced count|printf(\"end %llu %lld\\n\", rows, synced);|printf(\"end %llu\\n\", rows); (void)synced;"
    "K6 P8 contacts-rows prints the private id row as a d line|\"WHERE d.raw_contact_id = ?1 AND NOT \" NW_IS_ID \" \"|\"WHERE d.raw_contact_id = ?1 \""
    "K7 P9 contacts-rows d lines not sorted|if (dl.n > 1) qsort(dl.v, dl.n, sizeof(*dl.v), cmp_bytes);|(void)dl.n;"
    "K8 P9 contacts-rows prints data._id|\"SELECT m.mimetype, d.data1, d.data2,|\"SELECT m.mimetype, d._id, d.data2,"
    "K9 P10 contacts-rows prints group-membership rows|\"AND m.mimetype IS NOT 'vnd.android.cursor.item/group_membership';\"|\";\""
    "K10 P11 contacts-rows prints a photo's data14|\"CASE WHEN m.mimetype = 'vnd.android.cursor.item/photo' THEN NULL ELSE d.data14 END, d.data15 \"|\"d.data14, d.data15 \""
    "L1 E1 calendar-rows prints synced events|WHERE \" CAL_LOCAL \" ORDER BY e._id;\"|ORDER BY e._id;\""
    "L2 E2 calendar-rows reminders not sorted|if (rl.n > 1) qsort(rl.v, rl.n, sizeof(*rl.v), cmp_bytes);|(void)cmp_bytes;"
    "L3 E2 calendar-rows attendees sorted by name only|static int cmp_bytes(const void *a, const void *b) {|static int cmp_name(const void *a, const void *b) { const char *x = strchr(*(char *const *)a, ':') + 1, *y = strchr(*(char *const *)b, ':') + 1; size_t lx = strcspn(x, \":\"), ly = strcspn(y, \":\"); int r = strncmp(x, y, lx < ly ? lx : ly); return r ? r : (lx > ly) - (lx < ly); } static int cmp_bytes(const void *a, const void *b) {|qsort(al.v, al.n, sizeof(*al.v), cmp_bytes);|qsort(al.v, al.n, sizeof(*al.v), cmp_name);"
    "L4 E4 calendar-rows LOCAL matched case-insensitively|#define CAL_LOCAL \"c.account_type = 'LOCAL' COLLATE BINARY\"|#define CAL_LOCAL \"c.account_type = 'LOCAL' COLLATE NOCASE\""
    "L5 E8 calendar-rows end printed after a step error|fprintf(stderr, \"calendar-rows: %s\\n\", sqlite3_errmsg(db)); /* calendar-rows events step */|printf(\"end %llu 0\\n\", rows); fprintf(stderr, \"calendar-rows: %s\\n\", sqlite3_errmsg(db));"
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
    # A mutant named `Qn Rm ...` (calllog-rows), `Nn Sm ...` (sms-rows), `Kn Pm ...` (contacts-rows) or `Ln Em ...`
    # (calendar-rows) is convicted only by a FAIL line of case Rm, Sm, Pm or Em, never by an unrelated failure.
    case_id=""
    if [[ "$name" =~ ^[QNKL][0-9]+\ ([RSPE][0-9]+)\  ]]; then case_id="${BASH_REMATCH[1]}"; fi
    if [ "$FAIL" -gt "$b0" ] && { [ -z "$case_id" ] || grep -q "^  FAIL  $case_id " "$W/mut.log"; }; then
      echo "  convicted: $name"; CONVICTED=$((CONVICTED+1))
    elif [ "$FAIL" -gt "$b0" ]; then echo "  NOT CONVICTED BY $case_id: $name"; MFAIL=$((MFAIL+1))
    else echo "  SURVIVED: $name"; MFAIL=$((MFAIL+1)); fi
  done
  echo "mutants convicted: $CONVICTED of ${#mutants[@]}"
  [ "$MFAIL" -eq 0 ] || exit 1
fi
echo "OK"
