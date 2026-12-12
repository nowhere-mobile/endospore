#!/usr/bin/env bash
# test-rec-mint-java.sh [<chooser src dir>] [--mutate] -- the session mints the missing contact ids and event UIDs
# (NWP-20261228-09; convergence slice 5; docs/multi-device-convergence.md 8.1 "Minting as built").
#
# WHY A NEW SUITE. No suite compiles a contact or event canonical form: test-rec-call-plan-java.sh is the call plan's
# parser. A value minted wrongly is permanent: it is stored once in the provider, and two phones that mint one record
# differently hold it twice after the merge.
#
# RecMint.java is pure (java.* only), so it is compiled and RUN under javac with the cases below:
#   K1 the same data rows in two orders give one nid; reminders and attendees in two orders give one UID
#   K2 one changed field gives a different nid and a different UID
#   K3 a group-membership row and a photo row's data14 change nothing; nor does a private id row
#   K4 two identical records get k 0 and 1, and different values
#   K5 a record identical to one whose k=0 value this phone already holds gets k 1
#   K6 NULL differs from empty (frame, nid and UID)
#   K7 pinned vectors: one contact (photo data15 the raw bytes ff 00) and one event, the exact preimage bytes too
#   K8 sorting: rows and child entries are sorted by their whole framed bytes, unsigned; five reminders and two
#      attendees never share an encoding
# RecMintApply.java and CredentialService.java need the Android SDK, so their wiring is checked in the source:
#   K9  run() reads GET-REC-MINT and returns on any other reply before any provider work; user 0 returns
#   K10 a contact that already has an id row is skipped, at the read and again before the insert (so an edit after
#       minting is never re-minted); only account_type NULL, deleted 0 raw contacts are read
#   K11 only LOCAL calendars' events; an exception (ORIGINAL_ID set) is counted and never minted
#   K12 the cells are read by type: getType, then getBlob for a BLOB
#   K13 CredentialService runs RecMintApply.run only in the non-live telingest branch, after RecCallApply.run
#
#   bash test-rec-mint-java.sh            # the cases
#   bash test-rec-mint-java.sh --mutate   # ... plus six mutants that must each be CONVICTED
#
# The case run is bounded by `timeout`. javac/java come from PATH, then the build VM's prebuilt JDK 21. Without a JDK the suite FAILS (exit 2).
#
# Exit: 0 pass, 1 a check failed, 2 setup (no file, no JDK, no perl).
set -uo pipefail

MUTATE=no; SRC=""
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) SRC="$a" ;; esac; done
SRC="${SRC:-$(dirname "$0")/src/com/nowhere/chooser}"
MINT="$SRC/RecMint.java"
APPLY="$SRC/RecMintApply.java"
CRED="$SRC/CredentialService.java"
for f in "$MINT" "$APPLY" "$CRED"; do [ -f "$f" ] || { echo "no such file: $f" >&2; exit 2; }; done
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-rec-mint-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
command -v perl >/dev/null 2>&1 || { echo "test-rec-mint-java: FAIL -- no perl; this suite did NOT run" >&2; exit 2; }

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

# --- K1-K8: RecMint under javac ----------------------------------------------------------------------------------
echo "== RecMint.java under javac =="
J=$(mktemp -d -p "$W")
mkdir -p "$J/src" "$J/out"
cp "$MINT" "$J/src/RecMint.java"
cat > "$J/src/Cases.java" <<'EOF'
package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

public class Cases {
    static int fails = 0;

    static void check(String label, boolean cond) {
        if (cond) System.out.println("ok " + label);
        else { System.out.println("FAIL " + label); fails++; }
    }

    static byte[] u(String s) { return s == null ? null : s.getBytes(StandardCharsets.UTF_8); }

    /** A data row: the mimetype, then data1.. as given, the rest NULL. */
    static byte[][] row(String mime, String... data) {
        byte[][] r = new byte[16][];
        r[0] = u(mime);
        for (int i = 0; i < data.length; i++) r[1 + i] = u(data[i]);
        return r;
    }

    static List<byte[][]> L(byte[][]... rs) { return new ArrayList<>(Arrays.asList(rs)); }

    /** The seventeen event fields: uid2445 NULL, deleted 0, the title, then NULL. */
    static byte[][] ev(String title) {
        byte[][] f = new byte[17][];
        f[1] = u("0");
        f[2] = u(title);
        return f;
    }

    static byte[][] rem(String min, String method) { return new byte[][]{u(min), u(method)}; }

    static byte[][] att(String email, String name, String rel, String type, String status) {
        return new byte[][]{u(email), u(name), u(rel), u(type), u(status)};
    }

    static String hex(byte[] b) {
        StringBuilder sb = new StringBuilder();
        for (byte x : b) sb.append(String.format("%02x", x & 0xff));
        return sb.toString();
    }

    public static void main(String[] a) {
        byte[][] name = row("vnd.android.cursor.item/name", "Ada Lovelace", "Ada", "Lovelace");
        byte[][] phone = row("vnd.android.cursor.item/phone_v2", "+15550100", "2");
        byte[][] mail = row("vnd.android.cursor.item/email_v2", "ada@example.invalid", "1");

        // K1
        check("K1 the same rows in two orders give one nid",
                RecMint.contactNid(L(name, phone, mail), 0).equals(RecMint.contactNid(L(mail, name, phone), 0)));
        List<byte[][]> r1 = L(rem("10", "1"), rem("60", "1")), r2 = L(rem("60", "1"), rem("10", "1"));
        List<byte[][]> a1 = L(att("a@x.invalid", null, "1", "1", "0"), att("b@x.invalid", "B", "1", "1", "0"));
        List<byte[][]> a2 = L(a1.get(1), a1.get(0));
        check("K1 reminders and attendees in two orders give one UID",
                RecMint.eventUid(ev("t"), r1, a1, 0).equals(RecMint.eventUid(ev("t"), r2, a2, 0)));

        // K2
        byte[][] phone2 = row("vnd.android.cursor.item/phone_v2", "+15550101", "2");
        check("K2 one changed field gives a different nid",
                !RecMint.contactNid(L(name, phone), 0).equals(RecMint.contactNid(L(name, phone2), 0)));
        check("K2 one changed field gives a different UID",
                !RecMint.eventUid(ev("t"), r1, a1, 0).equals(RecMint.eventUid(ev("u"), r1, a1, 0)));

        // K3
        byte[][] group = row("vnd.android.cursor.item/group_membership", "7");
        byte[][] photoA = row("vnd.android.cursor.item/photo"), photoB = row("vnd.android.cursor.item/photo");
        photoA[14] = u("41"); photoB[14] = u("99"); photoA[15] = new byte[]{1, 2}; photoB[15] = new byte[]{1, 2};
        String base = RecMint.contactNid(L(name, phone, photoA), 0);
        check("K3 a group-membership row changes nothing",
                base.equals(RecMint.contactNid(L(name, group, phone, photoA), 0)));
        check("K3 a photo row's data14 changes nothing", base.equals(RecMint.contactNid(L(name, phone, photoB), 0)));
        check("K3 a private id row changes nothing",
                base.equals(RecMint.contactNid(L(row(RecMint.ID_MIME, "00ff"), name, phone, photoA), 0)));
        byte[][] photoC = photoA.clone(); photoC[15] = new byte[]{1, 3};
        check("K3 a photo's data15 (the thumbnail) does count", !base.equals(RecMint.contactNid(L(name, phone, photoC), 0)));

        // K4
        byte[] c = RecMint.contactCanon(L(name, phone));
        int[] ks = RecMint.assign(Arrays.asList(c, c.clone()), Collections.emptySet(), RecMint::nidOf);
        check("K4 two identical records get k 0 and 1", (ks[0] == 0 && ks[1] == 1) || (ks[0] == 1 && ks[1] == 0));
        check("K4 two identical records get different values", !RecMint.nidOf(c, ks[0]).equals(RecMint.nidOf(c, ks[1])));
        int[] ksl = RecMint.assign(Arrays.asList(c, RecMint.contactCanon(L(mail)), c.clone()));
        check("K4 the list-only assign gives 0, 0, 1", ksl[0] == 0 && ksl[1] == 0 && ksl[2] == 1);
        byte[] ec = RecMint.eventCanon(ev("t"), r1, a1);
        int[] eks = RecMint.assign(Arrays.asList(ec, ec.clone()), Collections.emptySet(), RecMint::uidOf);
        check("K4 two identical events get different UIDs", !RecMint.uidOf(ec, eks[0]).equals(RecMint.uidOf(ec, eks[1])));

        // K5
        Set<String> held = new HashSet<>(Collections.singleton(RecMint.nidOf(c, 0)));
        int[] kh = RecMint.assign(Collections.singletonList(c), held, RecMint::nidOf);
        check("K5 a record whose k=0 value this phone holds gets k 1", kh[0] == 1);
        int[] kh2 = RecMint.assign(Arrays.asList(c, c.clone()), held, RecMint::nidOf);
        check("K5 two such records get k 1 and 2", Math.min(kh2[0], kh2[1]) == 1 && Math.max(kh2[0], kh2[1]) == 2);
        Set<String> heldE = new HashSet<>(Collections.singleton(RecMint.uidOf(ec, 0)));
        check("K5 an event whose k=0 UID this phone holds gets k 1",
                RecMint.assign(Collections.singletonList(ec), heldE, RecMint::uidOf)[0] == 1);

        // K6
        check("K6 frame(NULL) is FFFFFFFF, frame(empty) is 00000000",
                hex(RecMint.frame((byte[]) null)).equals("ffffffff") && hex(RecMint.frame(new byte[0])).equals("00000000"));
        check("K6 a NULL field and an empty one give different nids",
                !RecMint.contactNid(L(row("m", (String) null)), 0).equals(RecMint.contactNid(L(row("m", "")), 0)));
        byte[][] e0 = ev("t"), e1 = ev("t");
        e1[0] = new byte[0];
        check("K6 a NULL UID and an empty one give different UIDs",
                !RecMint.eventUid(e0, null, null, 0).equals(RecMint.eventUid(e1, null, null, 0)));

        // K7
        byte[][] photo = row("vnd.android.cursor.item/photo");
        photo[15] = new byte[]{(byte) 0xff, 0x00};
        StringBuilder pre = new StringBuilder("0000001d" + hex(u("vnd.android.cursor.item/photo")));
        for (int i = 0; i < 14; i++) pre.append("ffffffff");
        pre.append("00000002ff00");
        check("K7 the contact preimage bytes", hex(RecMint.contactCanon(L(photo))).equals(pre.toString()));
        check("K7 the pinned contact vector",
                "c6f94438f57ad338781bc9c24dbf2a49".equals(RecMint.contactNid(L(photo), 0)));
        byte[][] meet = ev("meeting");
        List<byte[][]> vr = L(rem("10", "1")), va = L(att("a@example.invalid", null, "1", "1", "0"));
        StringBuilder epre = new StringBuilder("ffffffff" + "0000000130" + "00000007" + hex(u("meeting")));
        for (int i = 0; i < 14; i++) epre.append("ffffffff");
        epre.append("0000000131" + "000000023130" + "0000000131");
        epre.append("0000000131" + "00000011" + hex(u("a@example.invalid")) + "ffffffff" + "0000000131" + "0000000131"
                + "0000000130");
        check("K7 the event preimage bytes", hex(RecMint.eventCanon(meet, vr, va)).equals(epre.toString()));
        check("K7 the pinned event vector", "nowhere-4f222420868e59fe6872f52e109c2f4c@nowhere.invalid"
                .equals(RecMint.eventUid(meet, vr, va, 0)));

        // K8
        // data1 c2 80 sorts after 7a 7a unsigned (before it signed); a data2 of 00000001.. sorts before a NULL one
        byte[][] hi = row("vnd.android.cursor.item/note", "\u0080"), lo = row("vnd.android.cursor.item/note", "zz");
        byte[][] d2 = row("vnd.android.cursor.item/note", "zz", "a");
        String sorted = hex(RecMint.frame(d2)) + hex(RecMint.frame(lo)) + hex(RecMint.frame(hi));
        check("K8 rows are sorted by their whole framed bytes, unsigned",
                hex(RecMint.contactCanon(L(hi, d2, lo))).equals(sorted)
                        && hex(RecMint.contactCanon(L(lo, hi, d2))).equals(sorted));
        check("K8 a shorter equal prefix sorts first", RecMint.compare(new byte[]{1}, new byte[]{1, 0}) < 0
                && RecMint.compare(new byte[]{(byte) 0x80}, new byte[]{0x7f}) > 0);
        List<byte[][]> five = new ArrayList<>();
        for (int i = 0; i < 5; i++) five.add(rem(Integer.toString(i), "1"));
        List<byte[][]> two = L(att("0", "1", "1", "2", "1"), att("3", "1", "4", "1", "1"));
        check("K8 five reminders and two attendees never share an encoding",
                !Arrays.equals(RecMint.eventCanon(ev("t"), five, null), RecMint.eventCanon(ev("t"), null, two)));
        StringBuilder rs = new StringBuilder();
        for (byte[][] r : L(rem("10", "1"), rem("5", "1"), rem("10", "0"))) rs.append(hex(RecMint.frame(r))).append(' ');
        String[] parts = rs.toString().trim().split(" ");
        Arrays.sort(parts);
        check("K8 reminders are sorted by their framed bytes",
                hex(RecMint.eventCanon(ev("t"), L(rem("10", "1"), rem("5", "1"), rem("10", "0")), null))
                        .contains("0000000133" + String.join("", parts)));

        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$J/out" "$J/src/RecMint.java" "$J/src/Cases.java" 2>"$J/javac.err"; then
  no "K0 RecMint.java and its cases did not compile: $(head -3 "$J/javac.err" | tr '\n' ' ')"
else
  # a bound: a broken assign() can loop for ever, and a hang must read as a failure, never as a stall
  OUT=$(timeout 120 "$JAVA" -Djava.io.tmpdir="$W" -cp "$J/out" com.nowhere.chooser.Cases 2>&1); RC=$?
  while IFS= read -r l; do
    case "$l" in
      "ok "*) ok "${l#ok }" ;;
      "FAIL "*) no "${l#FAIL }" ;;
      "") ;;
      *) no "K0 unexpected output: $l" ;;
    esac
  done <<< "$OUT"
  if [ "$RC" != 0 ] && [ "$FAIL" = 0 ]; then no "K0 the case run exited $RC with no failed case"; fi
fi

# --- K9-K13: the wiring, in the source ---------------------------------------------------------------------------
echo "== K9-K13 RecMintApply.java and CredentialService.java wiring =="
# body <file> <signature fragment>: the method's lines, from its one signature line to its closing "    }".
body(){
  [ "$(grep -cF -- "$2" "$1")" = 1 ] || { echo "<signature not exactly once: $2>"; return; }
  awk -v sig="$2" 'index($0, sig) { on = 1; print; next } on { print } on && /^    }$/ { exit }' "$1"
}
# bline <text> <exact line>: the line number of the one line in the block that is exactly this text, or 0.
bline(){ local n; n=$(printf '%s\n' "$1" | grep -nxF -- "$2" | cut -d: -f1); [ "$(printf '%s\n' "$n" | grep -c .)" = 1 ] && echo "$n" || echo 0; }
# inorder <what> <n1> <n2> ...: ok when every number is > 0 and each is less than the next.
inorder(){
  local what=$1 prev=0 k; shift
  for k in "$@"; do
    if [ "$k" -le 0 ] || [ "$k" -le "$prev" ]; then no "$what (lines: $*)"; return; fi
    prev=$k
  done
  ok "$what"
}
RUN=$(body "$APPLY" "    static void run(Context ctx) {")
r_get=$(bline "$RUN" '        String reply = DaemonSocket.roundTrip("GET-REC-MINT\n", 10_000);')
r_none=$(bline "$RUN" '            return; // NONE, no answer or a reply this reader does not know: nothing is written')
r_u0=$(bline "$RUN" '        if (android.os.UserHandle.myUserId() == 0) return;')
r_cr=$(bline "$RUN" '        ContentResolver cr = ctx.getContentResolver();')
inorder "K9 run() reads GET-REC-MINT, returns on any other reply and for user 0, before any provider work" \
        "$r_get" "$r_none" "$r_u0" "$r_cr"
n_ok=$(printf '%s\n' "$RUN" | grep -c '"OK contact event"\|"OK contact"\|"OK event"')
if [ "$n_ok" = 3 ]; then ok "K9 only the three OK replies mint"; else no "K9 the replies that mint are not exactly the three OK lines ($n_ok)"; fi

MC=$(body "$APPLY" "    private static void mintContacts(ContentResolver cr, Counts n) {")
m_read=$(bline "$MC" '                if (hasIdRow(rows)) { n.skipped++; continue; }')
m_assign=$(bline "$MC" '        int[] ks = RecMint.assign(canons, held, RecMint::nidOf);')
m_re=$(bline "$MC" '                if (hasIdRow(now)) { n.skipped++; continue; }')
m_ins=$(bline "$MC" '                if (cr.insert(ContactsContract.Data.CONTENT_URI, v) != null) n.minted++; else n.failed++;')
inorder "K10 a contact with an id row is skipped at the read and again before the insert (no re-mint after an edit)" \
        "$m_read" "$m_assign" "$m_re" "$m_ins"
m_local=$(bline "$MC" '                    ContactsContract.RawContacts.ACCOUNT_TYPE + " IS NULL AND " + ContactsContract.RawContacts.DELETED')
m_held=$(bline "$MC" '                while (c.moveToNext()) if (!c.isNull(0)) held.add(c.getString(0));')
inorder "K10 the held id rows, then only account_type NULL, deleted 0 raw contacts, are read" "$m_held" "$m_local" "$m_read"
HID=$(body "$APPLY" "    private static boolean hasIdRow(List<byte[][]> rows) {")
if [ "$(bline "$HID" '        for (byte[][] r : rows) if (java.util.Arrays.equals(r[0], id)) return true;')" != 0 ]; then
  ok "K10 hasIdRow is any row of the private MIME type"
else no "K10 hasIdRow is not any row of the private MIME type"; fi

ME=$(body "$APPLY" "    private static void mintEvents(ContentResolver cr, Counts n) {")
e_sel=$(bline "$ME" '                    CalendarContract.Events.ACCOUNT_TYPE + "=?", new String[]{CalendarContract.ACCOUNT_TYPE_LOCAL},')
e_loc=$(bline "$ME" '                    if (!CalendarContract.ACCOUNT_TYPE_LOCAL.equals(c.getString(nf + 1))) continue;')
e_exc=$(bline "$ME" '                    if (!c.isNull(nf + 2)) { n.exception++; continue; }')
e_add=$(bline "$ME" '                    fields.add(f);')
e_upd=$(bline "$ME" '                if (cr.update(u, v, null, null) > 0) n.minted++; else n.skipped++;')
inorder "K11 only LOCAL calendars' events; an exception is counted and never minted" \
        "$e_sel" "$e_loc" "$e_exc" "$e_add" "$e_upd"
SU=$(body "$APPLY" "    private static Boolean stillUnminted(ContentResolver cr, Uri u) {")
if [ "$(bline "$SU" '            return (uid == null || uid.isEmpty()) && !c.isNull(1) && c.getLong(1) == 0 && c.isNull(2);')" != 0 ]; then
  ok "K11 the re-read before the update refuses a UID, a deleted event and an exception"
else no "K11 the re-read before the update does not refuse a UID, a deleted event and an exception"; fi

CELL=$(body "$APPLY" "    private static byte[] cell(Cursor c, int i) {")
k_t=$(bline "$CELL" '        switch (c.getType(i)) {')
k_n=$(bline "$CELL" '                return null;')
k_b=$(bline "$CELL" '                return c.getBlob(i);')
k_s=$(bline "$CELL" '                return RecMint.utf8(c.getString(i));')
inorder "K12 cell() reads by getType: NULL null, BLOB getBlob, else the string's UTF-8" "$k_t" "$k_n" "$k_b" "$k_s"
RD=$(body "$APPLY" "    private static List<byte[][]> readDataRows(ContentResolver cr, long rawId) {")
if [ "$(bline "$RD" '                for (int i = 0; i < DATA_COLS.length; i++) r[i] = cell(c, i);')" != 0 ]; then
  ok "K12 every data-row cell (MIMETYPE, DATA1..DATA15) is read through cell()"
else no "K12 the data-row reader does not read every cell through cell()"; fi
cols=$(grep -c '"data1", "data2", "data3", "data4",$' "$APPLY"); cols2=$(grep -c '"data5", "data6", "data7", "data8", "data9", "data10", "data11", "data12", "data13", "data14", "data15"};$' "$APPLY")
if [ "$cols" = 1 ] && [ "$cols2" = 1 ]; then ok "K12 DATA_COLS is MIMETYPE then data1..data15"; else no "K12 DATA_COLS is not MIMETYPE then data1..data15"; fi
LOGS=$(grep -F 'android.util.Log' "$APPLY")
if [ "$LOGS" = '        android.util.Log.i("NowhereChooser", log.toString());' ]; then
  ok "K12 RecMintApply logs one line"
else no "K12 RecMintApply logs something other than its one counts line"; fi

TEL=$(awk '/intent.getBooleanExtra\("telingest", false\)\) \{$/ { on = 1 } on { print } on && /return START_NOT_STICKY;/ { exit }' "$CRED")
c_try=$(bline "$TEL" '                try {')
c_call=$(bline "$TEL" '                    if (!live) RecCallApply.run(this);')
c_mint=$(bline "$TEL" '                    if (!live) RecMintApply.run(this);')
c_fin=$(bline "$TEL" '                } finally { finishUnit(); }')
inorder "K13 CredentialService runs RecMintApply.run only when not live, after RecCallApply.run, inside the try" \
        "$c_try" "$c_call" "$c_mint" "$c_fin"
n_mint=$(grep -c 'RecMintApply\.run(' "$CRED")
if [ "$n_mint" = 1 ]; then ok "K13 CredentialService calls RecMintApply.run once"; else no "K13 CredentialService calls RecMintApply.run on $n_mint lines, not 1"; fi

# --- mutations ---------------------------------------------------------------------------------------------------
if [ "$MUTATE" = yes ]; then
  echo
  echo "== mutations (each MUST be convicted) =="
  M=$(mktemp -d -p "$W")
  # mutate <label> <file name in SRC> <perl program> <text of the FAIL line that must convict it>
  mutate(){
    local rc out f
    rm -rf "$M/src"; mkdir -p "$M/src"
    for f in RecMint.java RecMintApply.java CredentialService.java; do cp "$SRC/$f" "$M/src/$f"; done
    if ! perl -0pe "$3" "$SRC/$2" > "$M/src/$2" 2>"$M/err"; then no "MUTATION BROKEN (perl): $1"; return; fi
    if cmp -s "$SRC/$2" "$M/src/$2"; then no "MUTATION INERT: $1"; return; fi
    out=$(bash "$0" "$M/src" 2>&1); rc=$?
    case "$rc" in
      0) no "NOT CONVICTED: $1 -- suite passes on broken code" ;;
      1)
        if [[ "$out" == *"  FAIL  $4"* ]]; then ok "convicted: $1"
        else no "WRONG CHECK: $1 -- failed, but not on: $4"; fi ;;
      *) no "MUTATION BROKEN (suite exited $rc, not a failed check): $1" ;;
    esac
  }
  mutate "R1 the sort removed" RecMint.java \
         's/\n        Collections\.sort\(enc, RecMint::compare\);//' 'K1 the same rows in two orders give one nid'
  mutate "R2 k ignored (every record gets k 0)" RecMint.java \
         's/            ks\[i\] = k;/            ks[i] = 0;/' 'K4 two identical records get different values'
  mutate "R3 the held-value check removed (k counts only this run)" RecMint.java \
         's/while \(held\.contains\(v\) \|\| taken\.contains\(v\)\)/while (taken.contains(v))/' \
         'K5 a record whose k=0 value this phone holds gets k 1'
  mutate "R4 NULL framed as empty" RecMint.java \
         's/long len = b == null \? 0xFFFFFFFFL : b\.length;/long len = b == null ? 0 : b.length;/' \
         'K6 a NULL field and an empty one give different nids'
  mutate "R5 the id-row check removed" RecMintApply.java \
         's/\n                if \(hasIdRow\(now\)\) \{ n\.skipped\+\+; continue; \}//' \
         'K10 a contact with an id row is skipped at the read and again before the insert'
  mutate "R6 the exception skip removed" RecMintApply.java \
         's/\n                    if \(!c\.isNull\(nf \+ 2\)\) \{ n\.exception\+\+; continue; \}//' \
         'K11 only LOCAL calendars'"'"' events; an exception is counted and never minted'
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
