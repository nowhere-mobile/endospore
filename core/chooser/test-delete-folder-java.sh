#!/usr/bin/env bash
# test-delete-folder-java.sh [--mutate] -- NWP-20261218-14: "Delete from store" on each folder row of "What's using
# your space" (docs/product-decisions.md 2026-11-01, h51 #4; backlog row ""What's using your space" should name the
# RECLAIMABLE store-backed categories and evict them in-session ..."). Compiles and EXECUTES DeleteFolderPlan against
# the cases below (parked data and files changed since the last save are never in the set, the confirmation's size is
# the set's bytes, an empty set offers no Delete, a malformed reply is no plan, the decided words), then source checks
# that ProfileActivity's folder row offers Delete from store apart from Free on this phone, names plan.bytes, and
# rescans only the plan's paths afterwards (no MediaStore delete, no whole-volume scan).
#
# It needs a JDK, and it FAILS when there is none. javac/java come from PATH, then the build VM's prebuilt JDK 21.
#
# --mutate re-runs the suite against broken copies; each must be CONVICTED by the check named beside it. A mutant
# that does not apply (INERT) or fails another check (WRONG-CHECK) counts as a failure, never a pass.
set -uo pipefail
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-delete-folder-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'
command -v perl >/dev/null 2>&1 || { echo "test-delete-folder-java: FAIL -- the source checks need perl; this suite did NOT run" >&2; exit 2; }
SRCDIR="$ROOT/core/chooser/src/com/nowhere/chooser"
DP="$SRCDIR/DeleteFolderPlan.java"
PA="$SRCDIR/ProfileActivity.java"

TEST="$W/DeleteFolderPlanTest.java"
cat > "$TEST" <<'JAVA'
package com.nowhere.chooser;

/** NWP-20261218-14: DeleteFolderPlan's cases. Each failing check prints "FAIL <id>: ..." and the run exits 1. */
public final class DeleteFolderPlanTest {
    private static int fails = 0;

    private static void check(boolean ok, String id, String what) {
        if (!ok) {
            System.out.println("FAIL " + id + ": " + what);
            fails++;
        }
    }

    private static String hex(String s) {
        StringBuilder b = new StringBuilder();
        for (byte x : s.getBytes(java.nio.charset.StandardCharsets.UTF_8)) b.append(String.format("%02x", x & 0xff));
        return b.toString();
    }

    private static final String TOK = "ab".repeat(32);

    private static String reply(String... rows) {
        StringBuilder b = new StringBuilder("OK " + TOK + " " + rows.length + "\n");
        for (String r : rows) b.append(r).append('\n');
        return b.toString();
    }

    public static void main(String[] a) {
        String r = reply(hex("Download/a.bin") + " 100 0 0", hex("Download/sub/b.bin") + " 57 0 0",
                hex("Download/.nowhere-odhold/p/c") + " 2000 1 0", hex("Download/touched") + " 1000 0 1",
                hex("Download/both") + " 7 1 1");
        DeleteFolderPlan p = DeleteFolderPlan.parse(r);
        check(p != null, "P0", "a well-formed reply has a plan");
        if (p != null) {
            check(p.count == 2, "P1", "parked and changed-since-save files are left out of the set (count " + p.count + ")");
            check(p.bytes == 157, "P2", "the confirmation's size is the set's bytes (" + p.bytes + ")");
            check(p.kept == 3, "P3", "three files are kept (" + p.kept + ")");
            check(p.offer(), "P4", "a set with files offers Delete");
            check(TOK.equals(p.token), "P5", "the token is the reply's");
            check(("DELETE-MEDIA-FOLDER\napply\nDownload\n" + TOK + "\n").equals(p.applyRequest("Download")), "P6",
                    "the apply request carries the folder and the token on their own lines");
            check(java.util.Arrays.asList("/s/Download/a.bin", "/s/Download/sub/b.bin").equals(
                    java.util.Arrays.asList(p.scanPaths("/s"))), "P7",
                    "the rescan names exactly the set's paths, never a parked or changed file (" + p.rels + ")");
        }
        DeleteFolderPlan parked = DeleteFolderPlan.parse(reply(hex("Download/.nowhere-odhold/p/c") + " 2000 1 0"));
        check(parked != null && parked.count == 0 && parked.bytes == 0, "X1", "parked data is never in the set");
        DeleteFolderPlan changed = DeleteFolderPlan.parse(reply(hex("Download/t") + " 1000 0 1"));
        check(changed != null && changed.count == 0 && changed.bytes == 0, "X2", "a file changed since the save is never in the set");
        check(parked != null && !parked.offer() && changed != null && !changed.offer(), "E1", "an empty set offers no Delete");
        check(parked != null && parked.scanPaths("/s").length == 0 && changed != null
                && changed.scanPaths("/s").length == 0, "X3", "a parked or changed file is never rescanned");
        DeleteFolderPlan none = DeleteFolderPlan.parse(reply());
        check(none != null && !none.offer(), "E2", "a folder with no store files offers no Delete");
        DeleteFolderPlan zero = DeleteFolderPlan.parse(reply(hex("Download/z") + " 0 0 0"));
        check(zero != null && zero.offer() && zero.bytes == 0, "E3", "a zero-byte saved file is still in the set");

        // Malformed replies are no plan: a partial reply can never enable Delete.
        check(DeleteFolderPlan.parse(null) == null, "M1", "null");
        check(DeleteFolderPlan.parse("ERR-HEAD\n") == null, "M2", "an error token");
        check(DeleteFolderPlan.parse("OK " + TOK + " 2\n" + hex("a") + " 1 0 0\n") == null, "M3", "a short list");
        check(DeleteFolderPlan.parse(reply(hex("a") + " 1 0 0", hex("a") + " 1 0 0")) == null, "M4", "a duplicate path");
        check(DeleteFolderPlan.parse(reply(hex("a") + " -1 0 0")) == null, "M5", "a negative size");
        check(DeleteFolderPlan.parse(reply(hex("a") + " 1 2 0")) == null, "M6", "a bad flag");
        check(DeleteFolderPlan.parse(reply(hex("a") + " 1 0 0 x")) == null, "M7", "an extra field");
        check(DeleteFolderPlan.parse("OK short 0\n") == null, "M8", "a bad token");
        check(DeleteFolderPlan.parse(reply(hex("a") + " 999999999999999999 0 0", hex("b") + " 999999999999999999 0 0",
                hex("c") + " 999999999999999999 0 0", hex("d") + " 999999999999999999 0 0",
                hex("e") + " 999999999999999999 0 0", hex("f") + " 999999999999999999 0 0",
                hex("g") + " 999999999999999999 0 0", hex("h") + " 999999999999999999 0 0",
                hex("i") + " 999999999999999999 0 0", hex("j") + " 999999999999999999 0 0")) == null, "M9", "a size overflow");

        // The decided confirmation (h51 #4), drafted words.
        check("Delete Download from your store?".equals(DeleteFolderPlan.title("Download")), "W1", "the title");
        check(("Its 373 MB of files are removed from this phone and every other phone when you next save. This cannot "
                + "be undone. What your plan counts then takes a few days to drop, because recent backups are kept for "
                + "a while.").equals(DeleteFolderPlan.body("373 MB")), "W2", "the body");
        check("Delete".equals(DeleteFolderPlan.DELETE) && "Cancel".equals(DeleteFolderPlan.CANCEL), "W3", "the buttons");
        check(DeleteFolderPlan.rowOffer(1, true) && !DeleteFolderPlan.rowOffer(0, true) && !DeleteFolderPlan.rowOffer(5, false),
                "W4", "the row offers Delete from store only for measured store bytes");
        check(DeleteFolderPlan.deleted("OK 2 1 0") == 2 && DeleteFolderPlan.deleted("ERR-PLAN") == -1
                && DeleteFolderPlan.deleted("OK 2 1") == -1, "W5", "the apply reply parse");
        check(DeleteFolderPlan.CHANGED.equals(DeleteFolderPlan.applyMessage("ERR-PLAN", 3)), "W6", "a changed plan's message");
        if (fails == 0) System.out.println("delete-folder-plan: all cases pass");
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

# body <file> <signature>: the method from its signature to its closing brace.
body() {
  awk -v sig="$2" '
    !on && index($0, sig) { on=1; depth=0 }
    on { print; n=gsub(/\{/,"{"); c=gsub(/\}/,"}"); depth+=n-c; if (depth==0 && n+c>0) exit }
  ' "$1"
}
has() { perl -0e 'exit(($ARGV[0] =~ /$ARGV[1]/s) ? 0 : 1)' -- "$1" "$2"; }

# check <DeleteFolderPlan.java> <ProfileActivity.java>: the cases, then the source checks.
check() {
  local dp=$1 pa=$2 out d rb db
  d=$(mktemp -d -p "$W") || return 1
  mkdir -p "$d/src/com/nowhere/chooser" "$d/cls"
  cp "$dp" "$d/src/com/nowhere/chooser/DeleteFolderPlan.java"
  cp "$TEST" "$d/src/com/nowhere/chooser/DeleteFolderPlanTest.java"
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -d "$d/cls" "$d"/src/com/nowhere/chooser/*.java 2>&1); then
    echo "FAIL c0: DeleteFolderPlan does not compile"; head -5 <<<"$out"; return 1
  fi
  "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/cls" com.nowhere.chooser.DeleteFolderPlanTest || return 1
  rb=$(body "$pa" "private LinearLayout storageFolderRow(")
  # (s1) Delete from store is offered on its own, never behind Free on this phone's early return
  has "$rb" 'if \(DeleteFolderPlan\.rowOffer\(f\.store, si\.foldersMeasured\)\) addDeleteFolderLink\(row, f, list, device\);\s*if \(!StorageFolders\.freeOffer\(f\.name, f\.store, si\.foldersMeasured\)\) return row;' \
    || { echo "FAIL s1: storageFolderRow does not offer Delete from store on its own"; return 1; }
  db=$(body "$pa" "private void addDeleteFolderLink(")
  # (s2) the confirmation's size is the plan's set, not the row's store figure
  has "$db" 'DeleteFolderPlan\.body\(humanBytes\(plan\.bytes\)\)' \
    || { echo "FAIL s2: the confirmation does not name the plan's bytes"; return 1; }
  # (s3) an empty or unread plan opens no confirmation
  has "$db" 'if \(plan == null \|\| !plan\.offer\(\)\) \{.*?return;\s*\}\s*PopupSheet\.Confirm' \
    || { echo "FAIL s3: an empty plan can open the confirmation"; return 1; }
  # (s4) the query and the apply run off the UI thread, the apply with the plan's token
  has "$db" 'new Thread\(\(\) -> \{\s*final DeleteFolderPlan plan = DeleteFolderPlan\.parse\(\s*sendDaemonMulti\(DeleteFolderPlan\.queryRequest\(f\.name\)\)\);' \
    || { echo "FAIL s4: the plan is not asked for off the UI thread"; return 1; }
  has "$db" 'new Thread\(\(\) -> \{\s*final String r = sendDaemon\(plan\.applyRequest\(f\.name\)\)\.trim\(\);' \
    || { echo "FAIL s4: the apply does not send the plan's token off the UI thread"; return 1; }
  # (s6) MediaStore forgets the removed files by a rescan of the plan's set (MediaScanReceiver's call), never by a
  # MediaStore delete or a whole-volume scan from the chooser (RF-005: the device owner gets no storage permission)
  has "$db" 'MediaScannerConnection\.scanFile\(this, plan\.scanPaths\(' \
    || { echo "FAIL s6: the delete is not followed by a rescan of the plan's paths"; return 1; }
  if has "$db" 'scan_volume|getContentResolver\(\)\.delete|MediaStore\.createDeleteRequest'; then
    echo "FAIL s6: addDeleteFolderLink deletes through MediaStore or scans the whole volume"; return 1; fi
  # (s5) nothing here logs a folder or file name
  if has "$db" 'Log\.\w+\([^;]*(f\.name|plan\.|\br\b)'; then echo "FAIL s5: addDeleteFolderLink logs the folder or the plan"; return 1; fi
  return 0
}

if ! check "$DP" "$PA"; then echo "test-delete-folder-java: FAIL"; exit 1; fi
echo "test-delete-folder-java: OK"
[ "$MUTATE" = yes ] || exit 0

fails=0
mut() { # mut <file: dp|pa> <label> <the check id that must convict> <perl regex> <replacement>
  local which=$1 label=$2 want=$3 m out dp=$DP pa=$PA
  m=$(mktemp -p "$W" mut.XXXXXX) || exit 2
  if [ "$which" = dp ]; then cp "$DP" "$m"; dp=$m; else cp "$PA" "$m"; pa=$m; fi
  if ! PAT=$4 REP=$5 perl -0pi -e 'BEGIN{$n=0} $n += s/$ENV{PAT}/$ENV{REP}/s; END{exit($n==1?0:1)}' "$m"; then
    echo "  INERT       $label -- the mutation did not apply"; fails=$((fails+1)); return
  fi
  out=$(check "$dp" "$pa" 2>&1)
  if grep -q -- "^FAIL $want:" <<<"$out"; then
    echo "  convicted   $label by $want"
  elif grep -q -- '^FAIL' <<<"$out"; then
    echo "  WRONG-CHECK $label -- $(grep -- '^FAIL' <<<"$out" | head -1)"; fails=$((fails+1))
  else
    echo "  SURVIVED    $label"; fails=$((fails+1))
  fi
}
mut dp "D1 parked data included in the set" X1 'if \(parked == 1 \|\| unsaved == 1\) \{' 'if (unsaved == 1) {'
mut dp "D2 changed-since-save included in the set" X2 'if \(parked == 1 \|\| unsaved == 1\) \{' 'if (parked == 1) {'
mut dp "D3 the size off by one byte a file" P2 'bytes \+= b;' 'bytes += b + 1;'
mut dp "D4 an empty set offers Delete" E1 'return count > 0;' 'return true;'
mut pa "D5 the confirmation names the row's store figure" s2 'DeleteFolderPlan\.body\(humanBytes\(plan\.bytes\)\)' 'DeleteFolderPlan.body(humanBytes(f.store))'
mut pa "D6 Delete hidden behind Free on this phone" s1 '(\s*if \(DeleteFolderPlan\.rowOffer[^\n]*)\n(\s*if \(!StorageFolders\.freeOffer[^\n]*)' '\n        if (!StorageFolders.freeOffer(f.name, f.store, si.foldersMeasured)) return row;\n        if (DeleteFolderPlan.rowOffer(f.store, si.foldersMeasured)) addDeleteFolderLink(row, f, list, device);'
mut pa "D7 an empty plan opens the confirmation" s3 'if \(plan == null \|\| !plan\.offer\(\)\) \{' 'if (plan == null) {'
mut pa "D9 the folder in a log line" s5 'Log\.w\("NowhereChooser", "delete-folder rescan: " \+ e' 'Log.w("NowhereChooser", "delete-folder rescan: " + f.name + e'
mut dp "D10 a kept file in the rescan" P7 'kept\+\+;' 'rels.add(new String(unhex(f[0]), StandardCharsets.UTF_8)); kept++;'
mut pa "D11 no rescan after the delete" s6 'android\.media\.MediaScannerConnection\.scanFile\(this, plan\.scanPaths\(' 'java.util.Objects.requireNonNull(plan.scanPaths('
mut dp "D8 a partial list is a plan" M3 'n != end - 1\) return null;' 'n < end - 1) return null;'
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
