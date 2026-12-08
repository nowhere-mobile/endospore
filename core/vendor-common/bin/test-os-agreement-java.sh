#!/usr/bin/env bash
# test-os-agreement-java.sh [--mutate] -- the first-boot OS agreement screen, its DRAFT text and its one gate, under
# javac (NWP-20261114-11).
#
# WHY THIS IS COMMITTED. docs/product-decisions.md (2026-10-24) builds the first-boot OS agreement screen now, with
# DRAFT text, on beta-ring images only, behind one gate whose flip waits for counsel. OsAgreement.java holds the gate
# (PRODUCTION_APPROVED, false), shouldShow(<GET-OS-AGREEMENT reply>), canContinue and the text; it is pure java,
# compiled as-is with OsAgreementCases by core/chooser/tests/os-agreement/run.sh. The cases check the gate is off, only
# an exact "draft" reply shows the screen, setup goes on only with both confirmations, the text is never styled as a
# licence and keeps to docs/privacy-claims.md §3, and the lost-passphrase acknowledgement names the passphrase, "no one"
# and Nowhere. The PINS below check the ChooserActivity wiring the cases cannot see: the first-run thread passes
# shouldShow of a GET-OS-AGREEMENT reply (and the marker) to launchFirstRun; launchFirstRun(true) shows the screen with
# the welcome as its next step, and launchFirstRun(false) is the welcome as before; the screen adds DRAFT_MARK while
# showsDraftMark(), builds two separate CheckBoxes, enables its one button only through canContinue on every toggle,
# writes the marker before it goes on, and has no other way out.
#
# Since NWP-20261202-23 (docs/product-decisions.md, 2026-11-10, item 2) Create asks for the same lost-passphrase
# acknowledgement behind the same one gate. The cases check createStep, createAckShown and createAckText. Pins C1-C6
# check the create form: C1 readCreateAckGate reads GET-OS-AGREEMENT once, never stores null and sets the box only
# through createAckShown; C2 the box is built unticked and hidden after the Play switch; C3 setCreateMode shows it
# through createAckShown, unticks it and re-reads the gate at every entry; C4 the Create click asks createStep after the
# passphrase match and before create(n, p), and the WAIT and ASK branches return; C5 lockGateForm locks the box and
# clearSignInFields unticks it; C6 no code ticks the box.
#
# Since NWP-20261204-09 (docs/product-decisions.md, 2026-11-10, "three answers to harvest 63", answer 2) Profile's save
# ceremony asks for the same acknowledgement behind the same one gate, before PROMOTE2 is sent. The cases check
# saveStep (createStep's rule), saveAckShown and the two save refusal lines. Pins S1-S5 check ProfileActivity: S1
# readSaveAckGate reads GET-OS-AGREEMENT once through DaemonSocket.roundTrip, never stores null and sets the box only
# through saveAckShown; S2 showSaveCeremony resets the reply to null at entry and builds the box unticked and hidden
# before the Save button; S3 the Save click asks saveStep after the match and empty checks and before sendPromote(pw),
# and the WAIT and ASK branches return; S4 only sendPromote sets the save pass, so the add-credits detour sends only a
# pass that passed the check; S5 no code ticks, logs or records the box.
#
# Since NWP-20261221-02 (docs/product-decisions.md, 2026-12-01, "every legal-acceptance screen is built now with DRAFT
# words behind its gate ...") Create also shows the OS agreement's text (createAgreeText: the DRAFT mark, TITLE and
# BODY) and its own tick (AGREE) above the acknowledgement, behind the same one gate, and createStep asks until BOTH are
# ticked. The cases check createStep(reply, agreed, acknowledged), saveStep (createStep with agreed=true) and
# createAgreeText. Pins A1-A5 check the create form: A1 the text and the agreement box are built unticked and GONE
# after the Play switch and before the acknowledgement box is added; A2 every createAckBox.setVisibility line has a
# createAgreeText and a createAgreeBox twin through createAckShown, and setCreateMode unticks the agreement box; A3 the
# Create click passes the agreement box's own tick to createStep before create(n, p); A4 lockGateForm locks the
# agreement box and clearSignInFields unticks it; A5 no code ticks it. Pins R1-R2 check the rings: R1 rings/beta.conf
# and rings/beta-setup.conf each hold exactly one line NOWHERE_OS_AGREEMENT=draft; R2 no other file under
# core/vendor-common/etc and nothing under editions/ sets the key on an uncommented line, so a prod/stable build (no
# ring) bakes nothing.
#
# Since NWP-20261224-12 (docs/backlog.md, "First boot flashes "Set a device passphrase" for a moment before the OS
# agreement") a phone with no owner secret and first run not done shows a plain cover until the GET-STORE answer
# chooses. FirstBootScreen.java (pure java) is compiled by run.sh beside OsAgreement.java; the cases check atStart and
# afterStore for every input. Pin P1 checks the startup thread: it sends GET-STORE once, calls
# FirstBootScreen.afterStore with that answer, reads GET-OS-AGREEMENT only for FIRST_RUN, and posts one runOnUiThread
# whose FIRST_RUN arm calls launchFirstRun(agreement), STORE_HINT arm showStoreHint() and ENROL arm the enrol form, and
# which clears firstBootCover. Mutants M1-M56.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below.
#
#   bash test-os-agreement-java.sh            # the cases and the pins
#   bash test-os-agreement-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRCDIR="$root/core/chooser/src/com/nowhere/chooser"
ACT="$SRCDIR/ChooserActivity.java"
CLS="$SRCDIR/OsAgreement.java"
FBS="$SRCDIR/FirstBootScreen.java"
PA="$SRCDIR/ProfileActivity.java"
RUN="$root/core/chooser/tests/os-agreement/run.sh"
ETC="$root/core/vendor-common/etc"
EDS="$root/editions"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
command -v perl >/dev/null 2>&1 || { echo "FAIL: this suite needs perl" >&2; exit 2; }

# body <file> <signature-substring> -> the member from its signature line to the brace that closes it
body() {
  awk -v sig="$2" '
    !on && index($0, sig) { on=1; depth=0 }
    on { print; n=gsub(/\{/,"{"); c=gsub(/\}/,"}"); depth+=n-c; if (depth==0 && n+c>0) exit }
  ' "$1"
}

# line_of <text> <fixed-string> -> "<count> <first line number>" of the lines holding the string (the string goes
# through the environment: awk -v would turn its \n into a newline)
line_of() {
  printf '%s\n' "$1" | S="$2" awk 'index($0, ENVIRON["S"]) { n++; if (!first) first=NR } END { print n+0, first+0 }'
}

# one <text> <fixed-string> <pin> -> the line number of the one line holding the string, or a PIN failure (rc 1)
one() {
  local n l
  read -r n l <<<"$(line_of "$1" "$2")"
  [ "$n" = 1 ] || { echo "  PIN $3 $n lines hold: $2 -- want 1" >&2; return 1; }
  echo "$l"
}

# none <text> <fixed-string> <pin> -> rc 1 when any line holds the string
none() {
  local n l
  read -r n l <<<"$(line_of "$1" "$2")"
  [ "$n" = 0 ] || { echo "  PIN $3 $n lines hold: $2 -- want 0" >&2; return 1; }
}

# suite <ChooserActivity.java> <OsAgreement.java> <ProfileActivity.java> <core/vendor-common/etc> <editions>
# -> 0 pass, 1 a case or a pin failed, 2 a source is missing, 3 the class did not compile. Only 1 convicts a mutant.
suite() {
  local f="$1" cls="$2" pa="$3" etc="$4" eds="$5" rc src b lstore lhint lag lui lif lels lm lmark ladd lbody ltitle lg lok len lend lclick lchk
  local lset lnext n lbuild laddb lstep lcreate lwait lask lmatch lplay span
  local pasrc lreset lmenu lchkd lgone lsave lempty lsen lpro lw la le nall npw nnull lgo k
  local ltxt ltadd lagb lagadd lackb lv nv ring hits lthr ltend lnone lfr lhs lenr lclr th
  [ -f "$f" ] || { echo "  FAIL missing $f" >&2; return 2; }
  [ -f "$cls" ] || { echo "  FAIL missing $cls" >&2; return 2; }
  [ -f "$(dirname "$cls")/FirstBootScreen.java" ] || { echo "  FAIL missing FirstBootScreen.java beside $cls" >&2; return 2; }
  [ -f "$pa" ] || { echo "  FAIL missing $pa" >&2; return 2; }
  [ -f "$RUN" ] || { echo "  FAIL missing $RUN" >&2; return 2; }
  [ -d "$etc/rings" ] || { echo "  FAIL missing $etc/rings" >&2; return 2; }
  [ -d "$eds" ] || { echo "  FAIL missing $eds" >&2; return 2; }
  TMPDIR="$W" JAVAC="$JAVAC" JAVA="$JAVA" bash "$RUN" "$cls"; rc=$?
  case "$rc" in 0) ;; 1) return 1 ;; 3) echo "  FAIL the class did not compile" >&2; return 3 ;; *) return 2 ;; esac

  src=$(grep -v '^[[:space:]]*//' "$f")

  # P1 the startup thread (NWP-20261224-12): it sends GET-STORE once and gives the answer to FirstBootScreen.afterStore
  # on the next line; only the FIRST_RUN answer reads the ring signal, given to shouldShow and ANDed with the marker;
  # then one runOnUiThread: FIRST_RUN -> launchFirstRun(agreement), STORE_HINT -> showStoreHint(), ENROL -> the enrol
  # form, and the cover flag cleared. Scoped to the thread: the store settings screen sends GET-STORE too.
  lstore=$(one "$src" 'final boolean configuredNo = sendDaemonLines("GET-STORE\n").contains("configured=no");' P1) || return 1
  lthr=$(printf '%s\n' "$src" | sed -n "$((lstore - 1))p")
  case "$lthr" in *'new Thread(() -> {'*) ;; *) echo "  PIN P1 the line before the GET-STORE send is not new Thread(() -> {: $lthr" >&2; return 1 ;; esac
  ltend=$(printf '%s\n' "$src" | awk -v s="$lstore" 'NR > s && index($0, "}).start();") { print NR; exit }')
  [ -n "$ltend" ] || { echo "  PIN P1 no }).start(); after the GET-STORE send at $lstore" >&2; return 1; }
  th=$(printf '%s\n' "$src" | sed -n "${lstore},${ltend}p")
  read -r n _ <<<"$(line_of "$th" 'GET-STORE')"
  [ "$n" = 1 ] || { echo "  PIN P1 the startup thread sends GET-STORE on $n lines, want 1" >&2; return 1; }
  lnext=$(one "$th" 'final int next = FirstBootScreen.afterStore(configuredNo, firstRunDone(), ownerSecretSet(), firstBootCover);' P1) || return 1
  lag=$(one "$th" 'final boolean agreement = next == FirstBootScreen.FIRST_RUN' P1) || return 1
  lhint=$(one "$th" '&& OsAgreement.shouldShow(sendDaemon("GET-OS-AGREEMENT\n")) && !osAgreementAccepted();' P1) || return 1
  lnone=$(one "$th" 'if (next == FirstBootScreen.NONE) return;' P1) || return 1
  lui=$(one "$th" 'runOnUiThread(' P1) || return 1
  lfr=$(one "$th" 'if (next == FirstBootScreen.FIRST_RUN) launchFirstRun(agreement);' P1) || return 1
  lhs=$(one "$th" 'else if (next == FirstBootScreen.STORE_HINT) showStoreHint();' P1) || return 1
  lenr=$(one "$th" 'else if (next == FirstBootScreen.ENROL) {' P1) || return 1
  lset=$(one "$th" 'setContentView(buildOwnerEnrollScreen(false));' P1) || return 1
  lclr=$(one "$th" 'firstBootCover = false;' P1) || return 1
  [ "$lnext" = 2 ] && [ "$lag" -gt "$lnext" ] && [ "$lhint" = $((lag + 1)) ] && [ "$lnone" -gt "$lhint" ] \
    && [ "$lui" -gt "$lnone" ] && [ "$lfr" = $((lui + 1)) ] && [ "$lhs" = $((lfr + 1)) ] && [ "$lenr" = $((lhs + 1)) ] \
    && [ "$lset" -gt "$lenr" ] && [ "$lset" -le $((lenr + 2)) ] && [ "$lclr" -gt "$lset" ] || {
    echo "  PIN P1 order: afterStore at $lnext, agreement at $lag/$lhint, NONE at $lnone, runOnUiThread at $lui," \
      "FIRST_RUN at $lfr, STORE_HINT at $lhs, ENROL at $lenr/$lset, cleared at $lclr" >&2; return 1; }
  read -r n _ <<<"$(line_of "$th" 'setContentView(')"
  [ "$n" = 1 ] || { echo "  PIN P1 $n lines of the thread call setContentView(, want 1 (the ENROL arm)" >&2; return 1; }
  read -r n _ <<<"$(line_of "$src" 'GET-OS-AGREEMENT')"
  [ "$n" = 2 ] || { echo "  PIN P1 $n lines name GET-OS-AGREEMENT, want 2 (the first-run read and C1's)" >&2; return 1; }
  none "$src" 'launchFirstRun()' P1 || return 1

  # P2 launchFirstRun: the agreement branch shows the screen with the welcome as its next step; the other branch is
  # today's welcome, byte for byte.
  b=$(body "$f" 'private void launchFirstRun(boolean agreement) {')
  [ -n "$b" ] || { echo "  PIN P2 no launchFirstRun(boolean agreement) in $f" >&2; return 1; }
  lif=$(one "$b" '        if (agreement) setContentView(buildOsAgreementScreen(() -> setContentView(buildFirstRunWelcome())));' P2) || return 1
  lels=$(one "$b" '        else setContentView(buildFirstRunWelcome());' P2) || return 1
  [ "$lels" = $((lif + 1)) ] || { echo "  PIN P2 the else at $lels does not follow the agreement branch at $lif" >&2; return 1; }
  read -r n _ <<<"$(line_of "$b" 'setContentView(')"
  [ "$n" = 2 ] || { echo "  PIN P2 $n lines call setContentView( in launchFirstRun, want 2" >&2; return 1; }

  # The screen, without its comment lines.
  b=$(body "$f" 'private View buildOsAgreementScreen(Runnable next) {')
  [ -n "$b" ] || { echo "  PIN P3 no buildOsAgreementScreen(Runnable next) in $f" >&2; return 1; }
  b=$(printf '%s\n' "$b" | grep -v '^[[:space:]]*//')

  # P3 the DRAFT mark: set and added inside `if (OsAgreement.showsDraftMark()) {`, before the title and the body.
  lm=$(one "$b" 'if (OsAgreement.showsDraftMark()) {' P3) || return 1
  read -r n _ <<<"$(line_of "$b" 'showsDraftMark()')"
  [ "$n" = 1 ] || { echo "  PIN P3 $n lines name showsDraftMark() in the screen, want 1" >&2; return 1; }
  lmark=$(one "$b" 'mark.setText(OsAgreement.DRAFT_MARK);' P3) || return 1
  read -r n _ <<<"$(line_of "$b" 'DRAFT_MARK')"
  [ "$n" = 1 ] || { echo "  PIN P3 $n lines name DRAFT_MARK in the screen, want 1" >&2; return 1; }
  ladd=$(one "$b" 'll.addView(mark, ' P3) || return 1
  ltitle=$(one "$b" 't.setText(OsAgreement.TITLE);' P3) || return 1
  lbody=$(one "$b" 'body.setText(OsAgreement.BODY);' P3) || return 1
  [ "$lmark" -gt "$lm" ] && [ "$lmark" -le $((lm + 3)) ] && [ "$ladd" -gt "$lmark" ] && [ "$ladd" -lt "$ltitle" ] \
    && [ "$ltitle" -lt "$lbody" ] || {
    echo "  PIN P3 order: showsDraftMark at $lm, mark at $lmark, added at $ladd, title at $ltitle, body at $lbody" >&2
    return 1; }
  one "$b" 'll.addView(t, ' P3 >/dev/null || return 1
  one "$b" 'll.addView(body, ' P3 >/dev/null || return 1

  # P4 two separate confirmations: two CheckBoxes, each with its own text and its own addView, after the body.
  read -r n _ <<<"$(line_of "$b" 'android.widget.CheckBox(')"
  [ "$n" = 2 ] || { echo "  PIN P4 $n lines build an android.widget.CheckBox, want 2" >&2; return 1; }
  one "$b" 'final android.widget.CheckBox agree = new android.widget.CheckBox(this);' P4 >/dev/null || return 1
  one "$b" 'final android.widget.CheckBox ack = new android.widget.CheckBox(this);' P4 >/dev/null || return 1
  one "$b" '        agree.setText(OsAgreement.AGREE);' P4 >/dev/null || return 1
  one "$b" '        ack.setText(OsAgreement.ACK);' P4 >/dev/null || return 1
  read -r n _ <<<"$(line_of "$b" 'OsAgreement.ACK')"
  [ "$n" = 1 ] || { echo "  PIN P4 $n lines name OsAgreement.ACK in the screen, want 1" >&2; return 1; }
  read -r n _ <<<"$(line_of "$b" 'OsAgreement.AGREE')"
  [ "$n" = 1 ] || { echo "  PIN P4 $n lines name OsAgreement.AGREE in the screen, want 1" >&2; return 1; }
  lag=$(one "$b" 'll.addView(agree, ' P4) || return 1
  lui=$(one "$b" 'll.addView(ack, ' P4) || return 1
  [ "$lbody" -lt "$lag" ] && [ "$lag" -lt "$lui" ] || {
    echo "  PIN P4 order: body at $lbody, agree added at $lag, ack added at $lui" >&2; return 1; }

  # P5 the one button: enabled only through canContinue(agree, ack), re-checked on every toggle of either box and
  # once at build; the click re-checks, writes the marker, then goes on.
  lg=$(one "$b" 'final Runnable gate = () -> {' P5) || return 1
  lok=$(one "$b" 'boolean ok = OsAgreement.canContinue(agree.isChecked(), ack.isChecked());' P5) || return 1
  len=$(one "$b" 'accept.setEnabled(' P5) || return 1
  lend=$(printf '%s\n' "$b" | awk -v g="$lg" 'NR > g && /^[[:space:]]*};[[:space:]]*$/ { print NR; exit }')
  [ -n "$lend" ] && [ "$lok" -gt "$lg" ] && [ "$len" -gt "$lok" ] && [ "$len" -lt "$lend" ] || {
    echo "  PIN P5 gate at $lg, canContinue at $lok, setEnabled at $len, gate ends at ${lend:-?}" >&2; return 1; }
  one "$b" 'accept.setEnabled(ok);' P5 >/dev/null || return 1
  one "$b" 'agree.setOnCheckedChangeListener((b, c) -> gate.run());' P5 >/dev/null || return 1
  one "$b" 'ack.setOnCheckedChangeListener((b, c) -> gate.run());' P5 >/dev/null || return 1
  n=$(printf '%s\n' "$b" | grep -cE '^[[:space:]]*gate\.run\(\);[[:space:]]*$' || true)
  [ "$n" = 1 ] || { echo "  PIN P5 $n plain gate.run(); lines, want 1" >&2; return 1; }
  lclick=$(one "$b" 'accept.setOnClickListener(v -> {' P5) || return 1
  lchk=$(one "$b" 'if (!OsAgreement.canContinue(agree.isChecked(), ack.isChecked())) return;' P5) || return 1
  lset=$(one "$b" 'setOsAgreementAccepted();' P5) || return 1
  lnext=$(one "$b" 'next.run();' P5) || return 1
  [ "$lchk" = $((lclick + 1)) ] && [ "$lset" = $((lchk + 1)) ] && [ "$lnext" = $((lset + 1)) ] || {
    echo "  PIN P5 click at $lclick: re-check at $lchk, marker at $lset, next at $lnext -- want each on the next line" >&2
    return 1; }
  one "$b" 'll.addView(accept, ' P5 >/dev/null || return 1

  # P6 no way past it: one click listener, no Skip or Back, no other first-run step.
  read -r n _ <<<"$(line_of "$b" 'setOnClickListener(')"
  [ "$n" = 1 ] || { echo "  PIN P6 $n setOnClickListener( in the screen, want 1" >&2; return 1; }
  for n in Skip skip Back showFirstRunOwner showFirstRunWifi finishFirstRun buildFirstRunWelcome setContentView; do
    none "$b" "$n" P6 || return 1
  done
  read -r n _ <<<"$(line_of "$src" 'setOsAgreementAccepted();')"
  [ "$n" = 1 ] || { echo "  PIN P6 $n calls of setOsAgreementAccepted(); in $f, want 1" >&2; return 1; }

  # P7 the marker: the accepted VERSION and its time in the gate's prefs; the read compares with VERSION.
  b=$(body "$f" 'private void setOsAgreementAccepted() {')
  [ -n "$b" ] || { echo "  PIN P7 no setOsAgreementAccepted() in $f" >&2; return 1; }
  for n in 'getSharedPreferences("nowhere_gate", MODE_PRIVATE).edit()' \
           '.putString("os_agreement_accepted", OsAgreement.VERSION)' \
           '.putLong("os_agreement_accepted_at", System.currentTimeMillis()).apply();'; do
    one "$b" "$n" P7 >/dev/null || return 1
  done
  b=$(body "$f" 'private boolean osAgreementAccepted() {')
  [ -n "$b" ] || { echo "  PIN P7 no osAgreementAccepted() in $f" >&2; return 1; }
  one "$b" 'return OsAgreement.VERSION.equals(getSharedPreferences("nowhere_gate", MODE_PRIVATE)' P7 >/dev/null || return 1
  one "$b" '.getString("os_agreement_accepted", null));' P7 >/dev/null || return 1

  # C1 readCreateAckGate (NWP-20261202-23): one read of the gate, any failure stored as "", never null; the box's
  # visibility only through createAckShown.
  b=$(body "$f" 'private void readCreateAckGate() {')
  [ -n "$b" ] || { echo "  PIN C1 no readCreateAckGate() in $f" >&2; return 1; }
  b=$(printf '%s\n' "$b" | grep -v '^[[:space:]]*//')
  one "$b" 'try { r = DaemonSocket.roundTrip("GET-OS-AGREEMENT\n", 5000); } catch (Throwable t) { r = ""; }' C1 >/dev/null || return 1
  read -r n _ <<<"$(line_of "$b" 'GET-OS-AGREEMENT')"
  [ "$n" = 1 ] || { echo "  PIN C1 $n lines name GET-OS-AGREEMENT in readCreateAckGate, want 1" >&2; return 1; }
  one "$b" 'createAckReply = r == null ? "" : r;' C1 >/dev/null || return 1
  read -r n _ <<<"$(line_of "$b" 'createAckReply =')"
  [ "$n" = 1 ] || { echo "  PIN C1 $n lines assign createAckReply in readCreateAckGate, want 1" >&2; return 1; }
  read -r n _ <<<"$(line_of "$b" 'setVisibility(')"
  [ "$n" = 3 ] || { echo "  PIN C1 $n setVisibility( lines in readCreateAckGate, want 3 (the text and both boxes)" >&2; return 1; }
  one "$b" 'createAckBox.setVisibility(OsAgreement.createAckShown(createAckReply, createMode) ? View.VISIBLE : View.GONE);' C1 >/dev/null || return 1
  none "$src" 'createAckReply = null' C1 || return 1

  # C2 the box: built after the Play switch, unticked and hidden, added once, the gate read once at build.
  lplay=$(one "$src" 'll.addView(playAtCreateSw, playLp);' C2) || return 1
  lbuild=$(one "$src" 'createAckBox = new android.widget.CheckBox(this);' C2) || return 1
  one "$src" 'createAckBox.setText(OsAgreement.createAckText());' C2 >/dev/null || return 1
  laddb=$(one "$src" 'll.addView(createAckBox, ackLp);' C2) || return 1
  [ "$lplay" -lt "$lbuild" ] && [ "$lbuild" -lt "$laddb" ] || {
    echo "  PIN C2 order: Play switch added at $lplay, box built at $lbuild, box added at $laddb" >&2; return 1; }
  span=$(printf '%s\n' "$src" | sed -n "${lbuild},$((laddb + 1))p")
  one "$span" '        createAckBox.setChecked(false);' C2 >/dev/null || return 1
  one "$span" '        createAckBox.setVisibility(View.GONE);' C2 >/dev/null || return 1
  n=$(printf '%s\n' "$span" | grep -cE '^[[:space:]]*readCreateAckGate\(\);[[:space:]]*$' || true)
  [ "$n" = 1 ] || { echo "  PIN C2 $n gate reads right after the box is added, want 1" >&2; return 1; }
  n=$(printf '%s\n' "$src" | grep -c 'readCreateAckGate();' || true)
  [ "$n" = 3 ] || { echo "  PIN C2 $n lines call readCreateAckGate();, want 3 (build, setCreateMode, WAIT)" >&2; return 1; }

  # C3 setCreateMode: the six lines, byte for byte, right after the Play switch's untick (since NWP-20261221-02 the
  # agreement text and box come first, each through createAckShown, and the agreement box is unticked too).
  b=$(body "$f" 'private void setCreateMode(boolean on) {')
  [ -n "$b" ] || { echo "  PIN C3 no setCreateMode(boolean on) in $f" >&2; return 1; }
  lplay=$(one "$b" '        playAtCreateSw.setChecked(false);' C3) || return 1
  ltxt=$(one "$b" '        createAgreeText.setVisibility(OsAgreement.createAckShown(createAckReply, createMode) ? View.VISIBLE : View.GONE); // NWP-20261221-02' C3) || return 1
  lagb=$(one "$b" '        createAgreeBox.setVisibility(OsAgreement.createAckShown(createAckReply, createMode) ? View.VISIBLE : View.GONE); // NWP-20261221-02' C3) || return 1
  lstep=$(one "$b" '        createAckBox.setVisibility(OsAgreement.createAckShown(createAckReply, createMode) ? View.VISIBLE : View.GONE); // NWP-20261202-23' C3) || return 1
  lgo=$(one "$b" '        createAgreeBox.setChecked(false); // NWP-20261221-02: unticked every time' C3) || return 1
  lwait=$(one "$b" '        createAckBox.setChecked(false); // NWP-20261202-23: unticked every time' C3) || return 1
  lask=$(one "$b" '        if (createMode) readCreateAckGate(); // NWP-20261202-23: re-read at every entry' C3) || return 1
  [ "$ltxt" = $((lplay + 1)) ] && [ "$lagb" = $((lplay + 2)) ] && [ "$lstep" = $((lplay + 3)) ] \
    && [ "$lgo" = $((lplay + 4)) ] && [ "$lwait" = $((lplay + 5)) ] && [ "$lask" = $((lplay + 6)) ] || {
    echo "  PIN C3 order: Play untick at $lplay, text at $ltxt, agree box at $lagb, ack box at $lstep," \
      "agree untick at $lgo, ack untick at $lwait, re-read at $lask" >&2; return 1; }

  # C4 the Create click: createStep after the passphrase match and before create(n, p); WAIT and ASK both return.
  b=$(body "$f" 'btn.setOnClickListener(v -> {')
  [ -n "$b" ] || { echo "  PIN C4 no Unlock click in $f" >&2; return 1; }
  b=$(printf '%s\n' "$b" | grep -v '^[[:space:]]*//')
  lmatch=$(one "$b" 'result.setText("passphrases don'"'"'t match"); return;' C4) || return 1
  lstep=$(one "$b" 'final int ackStep = OsAgreement.createStep(createAckReply, createAgreeBox != null && createAgreeBox.isChecked(),' C4) || return 1
  lgo=$(one "$b" '        createAckBox != null && createAckBox.isChecked());' C4) || return 1
  [ "$lgo" = $((lstep + 1)) ] || { echo "  PIN C4 the acknowledgement tick at $lgo does not follow createStep at $lstep" >&2; return 1; }
  lcreate=$(one "$b" 'create(n, p);' C4) || return 1
  one "$b" 'if (ackStep == OsAgreement.CREATE_WAIT) {' C4 >/dev/null || return 1
  one "$b" 'if (ackStep == OsAgreement.CREATE_ASK) {' C4 >/dev/null || return 1
  lwait=$(one "$b" 'result.setText(OsAgreement.CREATE_WAIT_TEXT); readCreateAckGate(); return;' C4) || return 1
  lask=$(one "$b" 'result.setText(OsAgreement.CREATE_BOTH_NEED); return;' C4) || return 1
  [ "$lmatch" -lt "$lstep" ] && [ "$lstep" -lt "$lwait" ] && [ "$lwait" -lt "$lask" ] && [ "$lask" -lt "$lcreate" ] || {
    echo "  PIN C4 order: match at $lmatch, createStep at $lstep, WAIT at $lwait, ASK at $lask, create at $lcreate" >&2
    return 1; }

  # C5 lockGateForm locks the box; clearSignInFields unticks it.
  b=$(body "$f" 'private void lockGateForm(boolean lock) {')
  one "$b" 'addPhoneLink, playAtCreateSw, createAgreeBox, createAckBox};' C5 >/dev/null || return 1
  b=$(body "$f" 'private void clearSignInFields() {')
  one "$b" '        if (createAckBox != null) createAckBox.setChecked(false); // NWP-20261202-23' C5 >/dev/null || return 1

  # C6 no code ticks the box: every setChecked on it passes false.
  none "$src" 'createAckBox.setChecked(true)' C6 || return 1
  n=$(printf '%s\n' "$src" | grep -cE 'createAckBox\.setChecked\([^f]' || true)
  [ "$n" = 0 ] || { echo "  PIN C6 $n lines call createAckBox.setChecked( with an argument other than false" >&2; return 1; }

  # A1 the agreement at Create (NWP-20261221-02): the text and its own box, built after the Play switch and before the
  # acknowledgement box is added, unticked and GONE, each added once.
  lplay=$(one "$src" 'll.addView(playAtCreateSw, playLp);' A1) || return 1
  ltxt=$(one "$src" 'createAgreeText = new TextView(this);' A1) || return 1
  one "$src" 'createAgreeText.setText(OsAgreement.createAgreeText());' A1 >/dev/null || return 1
  one "$src" 'createAgreeText.setTextColor(MUTED);' A1 >/dev/null || return 1
  ltadd=$(one "$src" 'll.addView(createAgreeText, ' A1) || return 1
  lagb=$(one "$src" 'createAgreeBox = new android.widget.CheckBox(this);' A1) || return 1
  one "$src" 'createAgreeBox.setText(OsAgreement.AGREE);' A1 >/dev/null || return 1
  lagadd=$(one "$src" 'll.addView(createAgreeBox, ' A1) || return 1
  lackb=$(one "$src" 'createAckBox = new android.widget.CheckBox(this);' A1) || return 1
  laddb=$(one "$src" 'll.addView(createAckBox, ackLp);' A1) || return 1
  [ "$lplay" -lt "$ltxt" ] && [ "$ltxt" -lt "$ltadd" ] && [ "$ltadd" -lt "$lagb" ] && [ "$lagb" -lt "$lagadd" ] \
    && [ "$lagadd" -lt "$lackb" ] && [ "$lackb" -lt "$laddb" ] || {
    echo "  PIN A1 order: Play at $lplay, text at $ltxt (added $ltadd), agree box at $lagb (added $lagadd)," \
      "ack box at $lackb (added $laddb)" >&2; return 1; }
  span=$(printf '%s\n' "$src" | sed -n "${ltxt},${ltadd}p")
  one "$span" '        createAgreeText.setVisibility(View.GONE);' A1 >/dev/null || return 1
  span=$(printf '%s\n' "$src" | sed -n "${lagb},${lagadd}p")
  one "$span" '        createAgreeBox.setChecked(false);' A1 >/dev/null || return 1
  one "$span" '        createAgreeBox.setVisibility(View.GONE);' A1 >/dev/null || return 1

  # A2 one rule for the three controls: every createAckBox.setVisibility line has a createAgreeText and a
  # createAgreeBox twin through createAckShown (readCreateAckGate, setCreateMode, the ASK branch), and nothing else
  # sets their visibility.
  read -r n _ <<<"$(line_of "$src" 'createAckBox.setVisibility(')"
  for k in createAgreeText createAgreeBox; do
    read -r nv _ <<<"$(line_of "$src" "$k.setVisibility(")"
    [ "$nv" = "$n" ] || { echo "  PIN A2 $nv $k.setVisibility( lines, want $n (one per createAckBox line)" >&2; return 1; }
    read -r lv _ <<<"$(line_of "$src" "$k.setVisibility(OsAgreement.createAckShown(createAckReply, createMode) ? View.VISIBLE : View.GONE);")"
    [ "$lv" = 2 ] || { echo "  PIN A2 $lv $k lines through createAckShown, want 2 (readCreateAckGate, setCreateMode)" >&2; return 1; }
  done
  b=$(body "$f" 'private void readCreateAckGate() {')
  for k in createAgreeText createAgreeBox; do
    one "$b" "$k.setVisibility(OsAgreement.createAckShown(createAckReply, createMode) ? View.VISIBLE : View.GONE);" A2 >/dev/null || return 1
  done
  b=$(body "$f" 'btn.setOnClickListener(v -> {')
  b=$(printf '%s\n' "$b" | grep -v '^[[:space:]]*//')
  la=$(one "$b" 'if (ackStep == OsAgreement.CREATE_ASK) {' A2) || return 1
  span=$(printf '%s\n' "$b" | sed -n "$((la + 1)),$((la + 3))p")
  for k in createAgreeText createAgreeBox createAckBox; do
    one "$span" "$k.setVisibility(View.VISIBLE);" A2 >/dev/null || return 1
  done
  b=$(body "$f" 'private void setCreateMode(boolean on) {')
  one "$b" '        createAgreeBox.setChecked(false); // NWP-20261221-02: unticked every time' A2 >/dev/null || return 1

  # A3 the Create click passes the agreement box's own tick to createStep (pinned in C4, before create(n, p)); no other
  # createStep call in the gate.
  read -r n _ <<<"$(line_of "$src" 'OsAgreement.createStep(')"
  [ "$n" = 1 ] || { echo "  PIN A3 $n lines call OsAgreement.createStep(, want 1" >&2; return 1; }
  one "$src" 'OsAgreement.createStep(createAckReply, createAgreeBox != null && createAgreeBox.isChecked(),' A3 >/dev/null || return 1

  # A4 lockGateForm locks the agreement box (C5 pins the array); clearSignInFields unticks it.
  b=$(body "$f" 'private void lockGateForm(boolean lock) {')
  one "$b" 'createAgreeBox' A4 >/dev/null || return 1
  b=$(body "$f" 'private void clearSignInFields() {')
  one "$b" '        if (createAgreeBox != null) createAgreeBox.setChecked(false); // NWP-20261221-02' A4 >/dev/null || return 1

  # A5 no code ticks the agreement box: every setChecked on it passes false; nothing logs or stores it.
  n=$(printf '%s\n' "$src" | grep -cE 'createAgreeBox\.setChecked\([^f]' || true)
  [ "$n" = 0 ] || { echo "  PIN A5 $n lines call createAgreeBox.setChecked( with an argument other than false" >&2; return 1; }
  n=$(printf '%s\n' "$src" | perl -ne 'print if /\bLog\.|putBoolean|sendDaemon/ && /createAgree/' | wc -l)
  [ "$n" = 0 ] || { echo "  PIN A5 $n Log, putBoolean or sendDaemon lines name the agreement controls" >&2; return 1; }

  # R1 both beta rings bake the value: exactly one line NOWHERE_OS_AGREEMENT=draft each, and no other assignment.
  for ring in beta.conf beta-setup.conf; do
    [ -f "$etc/rings/$ring" ] || { echo "  PIN R1 no $etc/rings/$ring" >&2; return 1; }
    n=$(grep -cx 'NOWHERE_OS_AGREEMENT=draft' "$etc/rings/$ring" || true)
    [ "$n" = 1 ] || { echo "  PIN R1 $ring holds $n lines NOWHERE_OS_AGREEMENT=draft, want 1" >&2; return 1; }
    n=$(grep -cE '^[[:space:]]*(export[[:space:]]+)?NOWHERE_OS_AGREEMENT[[:space:]]*=' "$etc/rings/$ring" || true)
    [ "$n" = 1 ] || { echo "  PIN R1 $ring sets NOWHERE_OS_AGREEMENT on $n lines, want 1" >&2; return 1; }
  done

  # R2 no prod/stable path bakes it: no other file under core/vendor-common/etc and nothing under editions/ sets the key
  # on an uncommented line (nowhere.conf.example's "#NOWHERE_OS_AGREEMENT=draft" is a comment).
  hits=$(grep -rlE '^[[:space:]]*(export[[:space:]]+)?NOWHERE_OS_AGREEMENT[[:space:]]*=' "$etc" "$eds" 2>/dev/null \
    | grep -vxF -e "$etc/rings/beta.conf" -e "$etc/rings/beta-setup.conf" || true)
  [ -z "$hits" ] || { echo "  PIN R2 these files set NOWHERE_OS_AGREEMENT outside the beta rings: $hits" >&2; return 1; }

  # Profile's save ceremony (NWP-20261204-09), in ProfileActivity without its comment lines.
  pasrc=$(grep -v '^[[:space:]]*//' "$pa")

  # S1 readSaveAckGate: one read of the gate through roundTrip (5 s), any failure stored as "", never null; the box's
  # visibility only through saveAckShown; ProfileActivity names the verb on that one line.
  b=$(body "$pa" 'private void readSaveAckGate(final android.widget.CheckBox box) {')
  [ -n "$b" ] || { echo "  PIN S1 no readSaveAckGate(final android.widget.CheckBox box) in $pa" >&2; return 1; }
  b=$(printf '%s\n' "$b" | grep -v '^[[:space:]]*//')
  one "$b" 'try { r = DaemonSocket.roundTrip("GET-OS-AGREEMENT\n", 5000); } catch (Throwable t) { r = ""; }' S1 >/dev/null || return 1
  one "$b" 'saveAckReply = r == null ? "" : r;' S1 >/dev/null || return 1
  read -r n _ <<<"$(line_of "$b" 'saveAckReply =')"
  [ "$n" = 1 ] || { echo "  PIN S1 $n lines assign saveAckReply in readSaveAckGate, want 1" >&2; return 1; }
  read -r n _ <<<"$(line_of "$b" 'setVisibility(')"
  [ "$n" = 1 ] || { echo "  PIN S1 $n setVisibility( lines in readSaveAckGate, want 1" >&2; return 1; }
  one "$b" 'box.setVisibility(OsAgreement.saveAckShown(saveAckReply) ? View.VISIBLE : View.GONE)' S1 >/dev/null || return 1
  one "$b" '}, "nowhere-saveack").start();' S1 >/dev/null || return 1
  none "$b" 'Log.' S1 || return 1
  none "$b" 'sendDaemon' S1 || return 1
  read -r n _ <<<"$(line_of "$pasrc" 'GET-OS-AGREEMENT')"
  [ "$n" = 1 ] || { echo "  PIN S1 $n lines name GET-OS-AGREEMENT in $pa, want 1" >&2; return 1; }
  read -r n _ <<<"$(line_of "$pasrc" 'saveAckReply =')"
  [ "$n" = 2 ] || { echo "  PIN S1 $n lines assign saveAckReply in $pa, want 2 (the reset and the read)" >&2; return 1; }
  read -r n _ <<<"$(line_of "$pasrc" 'saveAckReply = null')"
  [ "$n" = 1 ] || { echo "  PIN S1 $n lines set saveAckReply to null in $pa, want 1 (the reset)" >&2; return 1; }

  # S2 showSaveCeremony: the reply reset to null before the screen is built; the box built after the hint, unticked
  # and hidden, added before the Save button, and the gate read on the next line.
  b=$(body "$pa" 'private void showSaveCeremony() {')
  [ -n "$b" ] || { echo "  PIN S2 no showSaveCeremony() in $pa" >&2; return 1; }
  b=$(printf '%s\n' "$b" | grep -v '^[[:space:]]*//')
  lreset=$(one "$b" 'saveAckReply = null;' S2) || return 1
  lmenu=$(one "$b" 'LinearLayout ll = menuScreen("Save to your store",' S2) || return 1
  lhint=$(one "$b" 'll.addView(hint, hlp);' S2) || return 1
  lbuild=$(one "$b" 'final android.widget.CheckBox ack = new android.widget.CheckBox(this);' S2) || return 1
  read -r n _ <<<"$(line_of "$b" 'android.widget.CheckBox(')"
  [ "$n" = 1 ] || { echo "  PIN S2 $n lines build a CheckBox in showSaveCeremony, want 1" >&2; return 1; }
  one "$b" 'ack.setText(OsAgreement.createAckText());' S2 >/dev/null || return 1
  lchkd=$(one "$b" 'ack.setChecked(false);' S2) || return 1
  lgone=$(one "$b" 'ack.setVisibility(View.GONE);' S2) || return 1
  ladd=$(one "$b" 'll.addView(ack, ' S2) || return 1
  lsave=$(one "$b" 'final Button save = accentBtn("Save");' S2) || return 1
  [ "$lreset" -lt "$lmenu" ] && [ "$lhint" -lt "$lbuild" ] && [ "$lbuild" -lt "$lchkd" ] && [ "$lchkd" -lt "$ladd" ] \
    && [ "$lbuild" -lt "$lgone" ] && [ "$lgone" -lt "$ladd" ] && [ "$ladd" -lt "$lsave" ] || {
    echo "  PIN S2 order: reset at $lreset, menu at $lmenu, hint at $lhint, box at $lbuild, untick at $lchkd," \
      "hidden at $lgone, added at $ladd, Save at $lsave" >&2; return 1; }
  span=$(printf '%s\n' "$b" | sed -n "$((ladd + 1))p")
  [[ "$span" =~ ^[[:space:]]*readSaveAckGate\(ack\)\;[[:space:]]*$ ]] || {
    echo "  PIN S2 the line after the box is added is not readSaveAckGate(ack);" >&2; return 1; }
  n=$(printf '%s\n' "$b" | grep -cE '^[[:space:]]*readSaveAckGate\(ack\);[[:space:]]*$' || true)
  [ "$n" = 2 ] || { echo "  PIN S2 $n readSaveAckGate(ack); lines in showSaveCeremony, want 2 (build, WAIT)" >&2; return 1; }

  # S3 the Save click: saveStep after the match and empty checks, before the button is disabled and sendPromote(pw);
  # the WAIT and ASK branches each end in return.
  lmatch=$(one "$b" 'hint.setText("• passphrases don'"'"'t match");' S3) || return 1
  lempty=$(one "$b" 'hint.setText("• type a passphrase (or generate one)");' S3) || return 1
  lstep=$(one "$b" 'final int ackStep = OsAgreement.saveStep(saveAckReply, ack.isChecked());' S3) || return 1
  lw=$(one "$b" 'if (ackStep == OsAgreement.CREATE_WAIT) {' S3) || return 1
  la=$(one "$b" 'if (ackStep == OsAgreement.CREATE_ASK) {' S3) || return 1
  lsen=$(one "$b" 'save.setEnabled(false);' S3) || return 1
  lpro=$(one "$b" 'sendPromote(pw);' S3) || return 1
  [ "$lmatch" -lt "$lempty" ] && [ "$lempty" -lt "$lstep" ] && [ "$lstep" -lt "$lw" ] && [ "$lw" -lt "$la" ] \
    && [ "$la" -lt "$lsen" ] && [ "$lsen" -lt "$lpro" ] || {
    echo "  PIN S3 order: match at $lmatch, empty at $lempty, saveStep at $lstep, WAIT at $lw, ASK at $la," \
      "disable at $lsen, sendPromote at $lpro" >&2; return 1; }
  for k in "$lw" "$la"; do
    le=$(printf '%s\n' "$b" | awk -v g="$k" 'NR > g && /^[[:space:]]*}[[:space:]]*$/ { print NR; exit }')
    [ -n "$le" ] && [ "$le" -lt "$lsen" ] || { echo "  PIN S3 the branch at $k does not close before $lsen" >&2; return 1; }
    span=$(printf '%s\n' "$b" | sed -n "$((le - 1))p")
    [[ "$span" =~ ^[[:space:]]*return\;[[:space:]]*$ ]] || {
      echo "  PIN S3 the branch at $k does not end in return;" >&2; return 1; }
    span=$(printf '%s\n' "$b" | sed -n "${k},${le}p")
    if [ "$k" = "$lw" ]; then
      one "$span" 'hint.setText(OsAgreement.SAVE_WAIT_TEXT);' S3 >/dev/null || return 1
      one "$span" 'readSaveAckGate(ack);' S3 >/dev/null || return 1
    else
      one "$span" 'ack.setVisibility(View.VISIBLE);' S3 >/dev/null || return 1
      one "$span" 'hint.setText(OsAgreement.SAVE_ACK_NEED);' S3 >/dev/null || return 1
    fi
  done

  # S4 one save pass: only sendPromote sets pendingSavePass to a pass (every other write clears it), sendPromote has one
  # call site, and the two PROMOTE2 sends are sendPromote's and the add-credits detour's pendingSavePass.
  read -r npw _ <<<"$(line_of "$pasrc" 'pendingSavePass = pw;')"
  [ "$npw" = 1 ] || { echo "  PIN S4 $npw lines hold pendingSavePass = pw;, want 1" >&2; return 1; }
  read -r nall _ <<<"$(line_of "$pasrc" 'pendingSavePass =')"
  read -r nnull _ <<<"$(line_of "$pasrc" 'pendingSavePass = null;')"
  [ "$nall" = $((npw + nnull)) ] || {
    echo "  PIN S4 $nall lines assign pendingSavePass, want $((npw + nnull)) (pw once, every other null)" >&2; return 1; }
  b=$(body "$pa" 'private void sendPromote(final String pw) {')
  one "$b" 'pendingSavePass = pw;' S4 >/dev/null || return 1
  read -r nall _ <<<"$(line_of "$pasrc" 'sendPromote(')"
  read -r n _ <<<"$(line_of "$pasrc" 'private void sendPromote(')"
  [ $((nall - n)) = 1 ] || { echo "  PIN S4 $((nall - n)) call sites of sendPromote(, want 1" >&2; return 1; }
  one "$pasrc" 'final String sp = pendingSavePass;' S4 >/dev/null || return 1
  read -r n _ <<<"$(line_of "$pasrc" '"PROMOTE2\n"')"
  [ "$n" = 2 ] || { echo "  PIN S4 $n lines send PROMOTE2, want 2 (sendPromote and the add-credits detour)" >&2; return 1; }
  one "$pasrc" 'sendDaemon("PROMOTE2\n" + pw + "\n")' S4 >/dev/null || return 1
  one "$pasrc" 'sendDaemon("PROMOTE2\n" + sp + "\n")' S4 >/dev/null || return 1

  # S5 no code ticks, logs or records the box.
  b=$( { body "$pa" 'private void showSaveCeremony() {'; body "$pa" 'private void readSaveAckGate(final android.widget.CheckBox box) {'; } )
  none "$b" 'ack.setChecked(true)' S5 || return 1
  n=$(printf '%s\n' "$b" | grep -cE '(ack|box)\.setChecked\([^f]' || true)
  [ "$n" = 0 ] || { echo "  PIN S5 $n lines tick the save box with an argument other than false" >&2; return 1; }
  n=$(printf '%s\n' "$pasrc" | perl -ne 'print if /\bLog\./ && /\back\b|saveAck/' | wc -l)
  [ "$n" = 0 ] || { echo "  PIN S5 $n Log lines name the save box or its reply" >&2; return 1; }
  n=$(printf '%s\n' "$pasrc" | perl -ne 'print if /putBoolean/ && /\back\b|saveAck/' | wc -l)
  [ "$n" = 0 ] || { echo "  PIN S5 $n putBoolean lines name the save box or its reply" >&2; return 1; }
  echo "  pins ok"
  return 0
}

echo "== $ACT"
echo "== $PA"
echo "== $ETC/rings, $EDS"
suite "$ACT" "$CLS" "$PA" "$ETC" "$EDS" || { echo "FAILED"; exit 1; }
[ "$MUTATE" = yes ] || exit 0

echo "== mutations (each must be CONVICTED by a case or a pin: rc 1 only)"
fails=0
# mut <label> <target: cls|fbs|act|pa|beta|example> <perl-expr> (fbs: FirstBootScreen.java)
# beta and example mutate a copy of core/vendor-common/etc (rings/beta.conf, nowhere.conf.example), so a ring pin reads
# the mutated copy and never the tree.
mut() {
  local label="$1" target="$2" expr="$3" d rc a c p e t fb
  d=$(mktemp -d -p "$W"); a="$d/ChooserActivity.java"; c="$d/OsAgreement.java"; p="$d/ProfileActivity.java"; e="$d/etc"
  fb="$d/FirstBootScreen.java"
  cp "$ACT" "$a"; cp "$CLS" "$c"; cp "$FBS" "$fb"; cp "$PA" "$p"; cp -R "$ETC" "$e"
  case "$target" in
    cls) t="$c" ;;
    fbs) t="$fb" ;;
    act) t="$a" ;;
    pa) t="$p" ;;
    beta) t="$e/rings/beta.conf" ;;
    example) t="$e/nowhere.conf.example" ;;
    *) echo "  BAD TARGET $target $label"; fails=$((fails+1)); return ;;
  esac
  perl -0pi -e "$expr" "$t"
  case "$target" in
    cls) cmp -s "$t" "$CLS" ;;
    fbs) cmp -s "$t" "$FBS" ;;
    act) cmp -s "$t" "$ACT" ;;
    pa) cmp -s "$t" "$PA" ;;
    beta) cmp -s "$t" "$ETC/rings/beta.conf" ;;
    example) cmp -s "$t" "$ETC/nowhere.conf.example" ;;
  esac && { echo "  INERT     $label"; fails=$((fails+1)); return; }
  suite "$a" "$c" "$p" "$e" "$EDS" >/dev/null 2>"$d/err"; rc=$?
  if [ "$rc" = 1 ]; then echo "  CONVICTED $label"
  else echo "  SURVIVED  $label (rc $rc)"; sed 's/^/      /' "$d/err" | head -5; fails=$((fails+1)); fi
}
mut 'M1 PRODUCTION_APPROVED is true' cls 's/PRODUCTION_APPROVED = false;/PRODUCTION_APPROVED = true;/'
mut 'M2 shouldShow ignores the reply' cls 's/return PRODUCTION_APPROVED \|\| \(daemonReply != null && "draft"\.equals\(daemonReply\.trim\(\)\)\);/return true;/'
mut 'M3 canContinue drops the acknowledgement' cls 's/return accepted && acknowledged;/return accepted;/'
mut 'M4 the acknowledgement merged into the agreement checkbox' act 's/final android\.widget\.CheckBox ack = new android\.widget\.CheckBox\(this\);/final android.widget.CheckBox ack = agree;/; s/agree\.setText\(OsAgreement\.AGREE\);/agree.setText(OsAgreement.AGREE + " " + OsAgreement.ACK);/; s/\n[ \t]*ack\.setText\(OsAgreement\.ACK\);//; s/\n[ \t]*ll\.addView\(ack, kLp\);//'
mut 'M5 the DRAFT mark not added' act 's/\n[ \t]*ll\.addView\(mark, mLp\);//'
mut 'M6 BODY gains "End User License"' cls 's/(static final String BODY_FROM =\n[ \t]*"These terms)/$1 (the End User License)/'
mut 'M7 launchFirstRun(true) goes straight to the welcome' act 's/setContentView\(buildOsAgreementScreen\(\(\) -> setContentView\(buildFirstRunWelcome\(\)\)\)\);/setContentView(buildFirstRunWelcome());/'
mut 'M8 shouldShow takes "draft" as a prefix' cls 's/"draft"\.equals\(daemonReply\.trim\(\)\)/daemonReply.trim().startsWith("draft")/'
mut 'M9 shouldShow does not trim the reply' cls 's/"draft"\.equals\(daemonReply\.trim\(\)\)/"draft".equals(daemonReply)/'
mut 'M10 the first-run thread passes true' act 's/\n[ \t]*&& OsAgreement\.shouldShow\(sendDaemon\("GET-OS-AGREEMENT\\n"\)\) && !osAgreementAccepted\(\);/;/'
mut 'M11 the button always enabled' act 's/accept\.setEnabled\(ok\);/accept.setEnabled(true);/'
mut 'M12 ACK does not name Nowhere' cls 's/ Not nowhere, and not anyone else\./ Not anyone else./'
mut 'M13 accept does not write the marker' act 's/\n[ \t]*setOsAgreementAccepted\(\);//'
mut 'M14 a Skip control goes past the screen' act 's/(\n([ \t]*)ll\.addView\(accept, new LinearLayout\.LayoutParams\(MATCH, WRAP\)\);)/$1\n$2TextView skip = new TextView(this);\n$2skip.setText("Skip");\n$2skip.setOnClickListener(v -> next.run());\n$2ll.addView(skip);/'
mut 'M15 BODY says nothing of yours stays on the phone' cls 's/Your profiles are not kept on this phone\./Nothing of yours stays on this phone./'
mut 'M16 the DRAFT mark only with the gate on' act 's/if \(OsAgreement\.showsDraftMark\(\)\) \{/if (!OsAgreement.showsDraftMark()) {/'
mut 'M17 the thread ignores the accepted marker' act 's/ && !osAgreementAccepted\(\);/;/'
mut 'M18 ticking the acknowledgement does not re-check' act 's/ack\.setOnCheckedChangeListener\(\(b, c\) -> gate\.run\(\)\);/ack.setOnCheckedChangeListener((b, c) -> { });/'
mut 'M19 the click does not re-check' act 's/\n[ \t]*if \(!OsAgreement\.canContinue\(agree\.isChecked\(\), ack\.isChecked\(\)\)\) return;//'
mut 'M20 the marker records no time' act 's/\n[ \t]*\.putLong\("os_agreement_accepted_at", System\.currentTimeMillis\(\)\)\.apply\(\);/.apply();/'
mut 'M21 the gate enables on the agreement alone' act 's/boolean ok = OsAgreement\.canContinue\(agree\.isChecked\(\), ack\.isChecked\(\)\);/boolean ok = agree.isChecked();/'
mut 'M22 createStep lets an unticked draft go (case createStep draft, neither ticked)' cls 's/return shouldShow\(gateReply\) \? \(agreed && acknowledged \? CREATE_GO : CREATE_ASK\) : CREATE_GO;/return CREATE_GO;/'
mut 'M23 an unread gate goes (case createStep(null, false, false) is CREATE_WAIT)' cls 's/: CREATE_WAIT;/: CREATE_GO;/'
mut 'M24 createAckShown ignores createMode (case createAckShown off create mode)' cls 's/return createMode && shouldShow\(gateReply\);/return shouldShow(gateReply);/'
mut 'M25 setCreateMode drops the untick (pin C3)' act 's/\n[ \t]*createAckBox\.setChecked\(false\); \/\/ NWP-20261202-23: unticked every time//'
mut 'M26 the ASK branch does not return (pin C4)' act 's/result\.setText\(OsAgreement\.CREATE_BOTH_NEED\); return;/result.setText(OsAgreement.CREATE_BOTH_NEED);/'
mut 'M27 create(n, p) moved above the createStep line (pin C4)' act 's/\n[ \t]*create\(n, p\);//; s/(\n[ \t]*final int ackStep = )/\n                create(n, p);$1/'
mut 'M28 lockGateForm drops the box (pin C5)' act 's/addPhoneLink, playAtCreateSw, createAgreeBox, createAckBox\}/addPhoneLink, playAtCreateSw, createAgreeBox}/'
mut 'M29 clearSignInFields drops the untick (pin C5)' act 's/\n[ \t]*if \(createAckBox != null\) createAckBox\.setChecked\(false\); \/\/ NWP-20261202-23//'
mut 'M30 readCreateAckGate stores a null reply (pin C1)' act 's/createAckReply = r == null \? "" : r;/createAckReply = r;/'
mut 'M31 createAckText drops the DRAFT mark (case createAckText holds DRAFT_MARK)' cls 's/return showsDraftMark\(\) \? ACK \+ "\\n" \+ DRAFT_MARK : ACK;/return ACK;/'
mut 'M32 setCreateMode drops the re-read (pin C2 call count; C3 also holds it)' act 's/\n[ \t]*if \(createMode\) readCreateAckGate\(\); \/\/ NWP-20261202-23: re-read at every entry//'
mut 'M33 saveStep always goes (case saveStep("draft", false) is CREATE_ASK)' cls 's/return createStep\(gateReply, true, acknowledged\);/return CREATE_GO;/'
mut 'M34 an unread gate goes at Save (case saveStep(null, false) is CREATE_WAIT)' cls 's/(static int saveStep\(String gateReply, boolean acknowledged\) \{\n)/$1        if (gateReply == null) return CREATE_GO;\n/'
mut 'M35 saveAckShown always true (case saveAckShown("off") is false)' cls 's/(static boolean saveAckShown\(String gateReply\) \{\n\s*)return shouldShow\(gateReply\);/$1return true;/'
mut 'M36 the saveStep line removed (pin S3)' pa 's/\n[ \t]*final int ackStep = OsAgreement\.saveStep\(saveAckReply, ack\.isChecked\(\)\);//'
mut 'M37 the ASK branch does not return (pin S3)' pa 's/(if \(ackStep == OsAgreement\.CREATE_ASK\) \{.*?)\n[ \t]*return;/$1/s'
mut 'M38 sendPromote(pw) moved above the saveStep line (pin S3)' pa 's/\n[ \t]*sendPromote\(pw\);//; s/(\n[ \t]*final int ackStep = OsAgreement\.saveStep)/\n            sendPromote(pw);$1/'
mut 'M39 showSaveCeremony does not reset the reply (pin S1 assign count; S2 also holds it)' pa 's/\n[ \t]*saveAckReply = null; \/\/ NWP-20261204-09[^\n]*//'
mut 'M40 readSaveAckGate stores a null reply (pin S1)' pa 's/saveAckReply = r == null \? "" : r;/saveAckReply = r;/'
mut 'M41 the box built ticked (pin S2)' pa 's/ack\.setChecked\(false\);/ack.setChecked(true);/'
mut 'M42 a second pendingSavePass set in showSaveCeremony (pin S4)' pa 's/(\n([ \t]*)save\.setEnabled\(false\);)/\n$2pendingSavePass = passF.getText().toString();$1/'
mut 'M43 SAVE_ACK_NEED gains "&" (case SAVE_ACK_NEED holds no "&")' cls 's/(SAVE_ACK_NEED = "tick the box)/$1 \&/'
mut 'M44 createStep ignores agreed (case createStep draft, only the acknowledgement)' cls 's/\? \(agreed && acknowledged \? CREATE_GO : CREATE_ASK\)/? (acknowledged ? CREATE_GO : CREATE_ASK)/g'
mut 'M45 saveStep passes false for agreed (case saveStep("draft", true) is CREATE_GO)' cls 's/return createStep\(gateReply, true, acknowledged\);/return createStep(gateReply, false, acknowledged);/'
mut 'M46 createAgreeText drops DRAFT_MARK (case createAgreeText starts with DRAFT_MARK)' cls 's/return showsDraftMark\(\) \? DRAFT_MARK \+ "\\n\\n" \+ text : text;/return text;/'
mut 'M47 setCreateMode stops unticking the agreement box (pin C3; A2 also holds it)' act 's/\n[ \t]*createAgreeBox\.setChecked\(false\); \/\/ NWP-20261221-02: unticked every time//'
mut 'M48 the Create click passes true for agreed (pin C4; A3 also holds it)' act 's/OsAgreement\.createStep\(createAckReply, createAgreeBox != null && createAgreeBox\.isChecked\(\),/OsAgreement.createStep(createAckReply, true,/'
mut 'M49 lockGateForm drops the agreement box (pin C5; A4 also holds it)' act 's/addPhoneLink, playAtCreateSw, createAgreeBox, createAckBox\}/addPhoneLink, playAtCreateSw, createAckBox}/'
mut 'M50 rings/beta.conf loses its NOWHERE_OS_AGREEMENT=draft line (pin R1)' beta 's/^NOWHERE_OS_AGREEMENT=draft\n//m'
mut 'M51 nowhere.conf.example sets NOWHERE_OS_AGREEMENT=draft uncommented (pin R2)' example 's/^#NOWHERE_OS_AGREEMENT=draft$/#NOWHERE_OS_AGREEMENT=draft\nNOWHERE_OS_AGREEMENT=draft/m'
mut 'M52 atStart returns COVER with first run done (case atStart, first run done)' fbs 's/return firstRunDone \? ENROL : COVER;/return COVER;/'
mut 'M53 afterStore returns NONE for a baked store under the cover (case: the P0 case)' fbs 's/return coverUp && !secretSet \? ENROL : NONE;/return NONE;/'
mut 'M54 afterStore returns FIRST_RUN with first run done (case afterStore, first run done)' fbs 's/return firstRunDone \? STORE_HINT : FIRST_RUN;/return FIRST_RUN;/'
mut 'M55 the ENROL arm removed from the thread (pin P1)' act 's/\n[ \t]*else if \(next == FirstBootScreen\.ENROL\) \{.*?\n[ \t]*\}//s'
mut 'M56 the ring signal read on every store answer (pin P1)' act 's/final boolean agreement = next == FirstBootScreen\.FIRST_RUN\n[ \t]*&& /final boolean agreement = /'
[ "$fails" = 0 ] || { echo "FAILED: $fails mutant(s) not convicted"; exit 1; }
echo "all mutants convicted"
