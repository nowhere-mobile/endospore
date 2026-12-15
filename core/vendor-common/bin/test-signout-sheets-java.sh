#!/usr/bin/env bash
# test-signout-sheets-java.sh [--mutate] -- the sign-out group's confirmations on the shared bottom sheet, run under
# javac (NWP-20261206-10; docs/backlog.md, "Popups are plain dialogs: the choice pickers and the confirmations move to
# one bottom-sheet design", slice 3 part 1).
#
# WHY THIS IS COMMITTED. The update card's "Sign out and install?" and the held apps' "Release ...?" are routine sheets
# now. SignOutSheets builds their models, and OtaUpdate gives the install sheet its context and lines. Both are pure
# java.util, so this suite compiles them with PopupSheet and the cases. The cases hold the words, the tone, the buttons
# and their styles, and that OtaUpdate.installConfirm is still today's text byte for byte. Source pins (comments
# stripped) hold the two ProfileActivity methods:
#   S1 confirmSignOutAndInstall and confirmRelease hold no AlertDialog.Builder;
#   S2 confirmSignOutAndInstall shows SignOutSheets.install(local), the OTA-AFTER-LOGOFF thread in slot 0, slot 1 null;
#   S3 confirmRelease shows SignOutSheets.release(what, all), AppHeld.release(this, pkg) in slot 0, slot 1 null.
#
# NWP-20261229-23 (docs/product-decisions.md 2026-11-18, "logging off cuts the phone line", rule 2): a Log off tapped
# during a call asks first. The cases hold SignOutSheets.endCall() (a warning: "Stay on the call" green, "End call and
# log off" red-outlined, no violations) and askBeforeLogoff (only TRUE asks; FALSE and a failed check, null, proceed).
# The pins hold the tap:
#   S4 both Log off buttons call logoffTapped(), and no Log off button calls doLogoff() directly;
#   S5 logoffTapped reads isInCall in a try whose catch leaves the value null, decides by askBeforeLogoff, signs out at
#      once when it does not ask, else shows SignOutSheets.endCall() with slot 0 null ("Stay on the call" changes
#      nothing) and, in slot 1, the endCall() try/catch and only then doLogoff();
#   S6 every log line in logoffTapped is one literal: never a number, a profile or an exception.
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below;
# the version is printed first so the log proves which compiler ran.
#
#   bash test-signout-sheets-java.sh            # the cases + the pins
#   bash test-signout-sheets-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
POPUP="$SRC/PopupSheet.java"
OTA="$SRC/OtaUpdate.java"
SHEETS="$SRC/SignOutSheets.java"
PA="$SRC/ProfileActivity.java"
CASES="$root/core/chooser/tests/signout-sheets/SignOutSheetsCases.java"
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite does not skip: install a JDK or run it on the" \
       "build VM." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
for f in "$CASES" "$PA" "$POPUP"; do
  [ -f "$f" ] || { echo "FAIL: missing $f" >&2; exit 2; }
done

# suite <OtaUpdate.java> <SignOutSheets.java> -> 0 pass, 1 a case failed or a class is missing (the only codes that
# convict a mutant), 3 it did not compile.
suite() {
  local ota="$1" sheets="$2" d out rc
  [ -f "$ota" ] || { echo "  FAIL  OtaUpdate.java does not exist" >&2; return 1; }
  [ -f "$sheets" ] || { echo "  FAIL  SignOutSheets.java does not exist" >&2; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$POPUP" "$d/src/com/nowhere/chooser/PopupSheet.java"
  cp "$ota" "$d/src/com/nowhere/chooser/OtaUpdate.java"
  cp "$sheets" "$d/src/com/nowhere/chooser/SignOutSheets.java"
  cp "$CASES" "$d/src/com/nowhere/chooser/SignOutSheetsCases.java"
  if ! "$JAVAC" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then rm -rf "$d"; return 3; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.SignOutSheetsCases 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  echo "  FAIL  SignOutSheetsCases" >&2
  return 1
}

# code <file> -> the file without comment lines and trailing // comments.
code() { sed -E -e '/^[[:space:]]*(\/\/|\*|\/\*)/d' -e 's/[[:space:]]+\/\/[[:space:]].*$//' "$1"; }
# meth <code file> <name> -> the method's lines, from its 4-space declaration to its 4-space closing brace.
meth() {
  awk -v n="$2" '$0 ~ ("^    [a-zA-Z].* " n "\\(") && !f { f = 1 } f { print } f && /^    }$/ { exit }' "$1"
}
# has <text> <fixed string> -> 0 when the text holds it.
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }
# after <text> <first> <then> -> 0 when <then> occurs after the first <first>.
after() { case "$1" in *"$2"*"$3"*) return 0 ;; esac; return 1; }

# pins <ProfileActivity.java> -> 0 when every pin holds, 1 (with each reason) when not.
pins() {
  local paf bad=0 b m open
  paf=$(mktemp -p "$W") || return 1
  code "$1" > "$paf"

  for m in confirmSignOutAndInstall confirmRelease; do
    b=$(meth "$paf" "$m")
    [ -n "$b" ] || { echo "  FAIL  S1 $m( not found" >&2; bad=1; continue; }
    has "$b" "AlertDialog.Builder" && { echo "  FAIL  S1 $m holds an AlertDialog.Builder" >&2; bad=1; }
  done

  b=$(meth "$paf" confirmSignOutAndInstall)
  open='SheetDialog.confirm(this, SignOutSheets.install(local), new Runnable[] { () -> new Thread(() -> {'
  has "$b" "$open" \
    || { echo "  FAIL  S2 confirmSignOutAndInstall does not show SignOutSheets.install(local) with a thread in slot 0" >&2; bad=1; }
  after "$b" "$open" 'OTA-AFTER-LOGOFF\n1 ' \
    || { echo "  FAIL  S2 confirmSignOutAndInstall's slot 0 does not record OTA-AFTER-LOGOFF" >&2; bad=1; }
  after "$b" "$open" 'doLogoffForInstall();' \
    || { echo "  FAIL  S2 confirmSignOutAndInstall's slot 0 does not call doLogoffForInstall()" >&2; bad=1; }
  after "$b" 'doLogoffForInstall();' '}, "nowhere-signout-install").start(), null }, null);' \
    || { echo "  FAIL  S2 confirmSignOutAndInstall's slot 1 (Not now) is not null" >&2; bad=1; }

  b=$(meth "$paf" confirmRelease)
  open='SheetDialog.confirm(this, SignOutSheets.release(what, all), new Runnable[] { () -> {'
  has "$b" "$open" \
    || { echo "  FAIL  S3 confirmRelease does not show SignOutSheets.release(what, all) with an action in slot 0" >&2; bad=1; }
  after "$b" "$open" 'AppHeld.release(this, pkg);' \
    || { echo "  FAIL  S3 confirmRelease's slot 0 does not call AppHeld.release(this, pkg)" >&2; bad=1; }
  after "$b" 'AppHeld.release(this, pkg);' '}, null }, null);' \
    || { echo "  FAIL  S3 confirmRelease's slot 1 (Keep holding) is not null" >&2; bad=1; }

  # S4: the code with its lines joined, so a call split over two lines reads as one.
  local flat
  flat=$(tr '\n' ' ' < "$paf" | tr -s ' ')
  has "$flat" 'sessionButton(part == SessionTab.Part.LOG_OFF_MORE ? "Log off…" : "Log off", false, () -> logoffTapped())' \
    || { echo "  FAIL  S4 the full-width Log off button does not call logoffTapped()" >&2; bad=1; }
  has "$flat" 'actions.addView(sessionButton("Log off", false, () -> logoffTapped()), olp);' \
    || { echo "  FAIL  S4 the Log off button beside Lock does not call logoffTapped()" >&2; bad=1; }
  if printf '%s\n' "$flat" | grep -qE 'sessionButton\([^;]*"Log off[^;]*doLogoff'; then
    echo "  FAIL  S4 a Log off button calls doLogoff directly" >&2; bad=1
  fi

  # S5: logoffTapped.
  local slot pre post
  b=$(meth "$paf" logoffTapped)
  [ -n "$b" ] || { echo "  FAIL  S5 logoffTapped( not found" >&2; bad=1; }
  has "$b" 'Boolean inCall = null;' || { echo "  FAIL  S5 logoffTapped does not start from inCall = null" >&2; bad=1; }
  has "$b" $'try {\n            android.telecom.TelecomManager tm = getSystemService(android.telecom.TelecomManager.class);\n            if (tm != null) inCall = tm.isInCall();\n        } catch (Throwable t) {\n            inCall = null;\n        }' \
    || { echo "  FAIL  S5 logoffTapped does not read isInCall in a try whose catch leaves inCall null" >&2; bad=1; }
  if has "$b" 'inCall = true' || has "$b" 'inCall = Boolean.TRUE'; then
    echo "  FAIL  S5 logoffTapped sets inCall TRUE itself" >&2; bad=1
  fi
  has "$b" $'if (!SignOutSheets.askBeforeLogoff(inCall)) {\n            doLogoff();\n            return;\n        }' \
    || { echo "  FAIL  S5 logoffTapped does not decide by SignOutSheets.askBeforeLogoff and sign out at once" >&2; bad=1; }
  open='SheetDialog.confirm(this, SignOutSheets.endCall(), new Runnable[] { null, () -> {'
  if ! has "$b" "$open"; then
    echo "  FAIL  S5 logoffTapped does not show SignOutSheets.endCall() with slot 0 null and an action in slot 1" >&2; bad=1
  else
    slot=${b#*"$open"}
    pre=${slot%%"} catch (Throwable t) {"*}
    post=${slot#*"} catch (Throwable t) {"}
    if [ "$pre" = "$slot" ] || ! has "$pre" $'try {\n' || ! has "$pre" 'tm.endCall();'; then
      echo "  FAIL  S5 logoffTapped's slot 1 does not end the call in its own try/catch" >&2; bad=1
    fi
    has "$pre" 'doLogoff' && { echo "  FAIL  S5 logoffTapped's slot 1 signs out before the endCall try/catch" >&2; bad=1; }
    after "$post" 'doLogoff();' '} }, null);' \
      || { echo "  FAIL  S5 logoffTapped's slot 1 does not call doLogoff() after the endCall try/catch" >&2; bad=1; }
  fi

  # S6: every log line in logoffTapped is Log.x("NowhereChooser", "<one literal>");
  local logs
  logs=$(printf '%s\n' "$b" | grep -E 'Log\.[a-z]\(')
  [ -n "$logs" ] || { echo "  FAIL  S6 logoffTapped has no log line" >&2; bad=1; }
  if printf '%s\n' "$logs" | grep -vqE '^ *Log\.[diwe]\("NowhereChooser", "[^"]*"\);$'; then
    echo "  FAIL  S6 a log line in logoffTapped is not one literal" >&2; bad=1
  fi
  [ "$bad" -eq 0 ]
}

# check_all <OtaUpdate.java> <SignOutSheets.java> <ProfileActivity.java> -> 0 when the cases and every pin pass, 1 when
# one fails, 3 when the classes did not compile.
check_all() {
  local rc
  suite "$1" "$2"; rc=$?
  [ "$rc" -eq 3 ] && return 3
  pins "$3" || rc=1
  return "$rc"
}

echo "== SignOutSheets, OtaUpdate, PopupSheet"
check_all "$OTA" "$SHEETS" "$PA"; rc=$?
[ "$rc" -eq 0 ] || { echo "FAILED"; exit 1; }
echo "ok: cases + pins S1-S6"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its own assertion -- a mutant that does not compile or does not apply proves nothing)"
mut() { # mut <label> <ota|sheets|pa> <the assertion that must convict it> <perl-expr>
  local d c rc orig out
  d=$(mktemp -d -p "$W") || return 1
  case "$2" in ota) orig="$OTA" ;; sheets) orig="$SHEETS" ;; *) orig="$PA" ;; esac
  c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$4" "$c"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$2" in
    ota) out=$(check_all "$c" "$SHEETS" "$PA" 2>&1); rc=$? ;;
    sheets) out=$(check_all "$OTA" "$c" "$PA" 2>&1); rc=$? ;;
    *) out=$(pins "$c" 2>&1); rc=$? ;;
  esac
  rm -rf "$d"
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
  case "$out" in
    *"FAIL  $3"*) echo "  convicted $1 -- FAIL  $3"; return 0 ;;
  esac
  echo "  WRONG     $1 -- it failed, but not on '$3':"; printf '%s\n' "$out" | grep -F FAIL | head -3
  return 1
}
fails=0
mut "M1 the two install contexts swapped"     ota    "install(false) context"     's/\? ("You.ll be signed out first\. This[^"]*")\n(\s+): ("You.ll be signed out first, and[^"]*")/? $3\n$2: $1/' || fails=$((fails+1))
mut "M2 an install line dropped"              sheets "install(false) lines"       's/OtaUpdate\.installLines\(\)\)/OtaUpdate.installLines().subList(0, 1))/' || fails=$((fails+1))
mut "M3 \"Sign out & install\" on the button" sheets "install(false) buttons"     's/INSTALL = "Sign out and install";/INSTALL = "Sign out & install";/' || fails=$((fails+1))
mut "M4 Not now is the green button"          sheets "install(false) buttons"     's/NOT_NOW, PopupSheet\.Style\.OUTLINED/NOT_NOW, PopupSheet.Style.GREEN_FILLED/' || fails=$((fails+1))
mut "M5 \"them\" for one app"                 sheets "release one context"        's/all \? ALL : ONE/ALL/' || fails=$((fails+1))
mut "M6 Release outlined"                     sheets "release one buttons"        's/\(RELEASE, PopupSheet\.Style\.GREEN_FILLED\)/(RELEASE, PopupSheet.Style.OUTLINED)/' || fails=$((fails+1))
mut "M7 the install thread in slot 1"         pa     "S2 confirmSignOutAndInstall does not show" 's/new Runnable\[\] \{ \(\) -> new Thread\(/new Runnable[] { null, () -> new Thread(/; s/"nowhere-signout-install"\)\.start\(\), null \}, null\);/"nowhere-signout-install").start() }, null);/' || fails=$((fails+1))
mut "M8 AppHeld.release in slot 1"            pa     "S3 confirmRelease does not show" 's/(release\(what, all\), new Runnable\[\] \{ )(\(\) -> \{.*?\n        \}), null \}, null\);/$1null, $2 }, null);/s' || fails=$((fails+1))
mut "M9 a builder back in confirmRelease"     pa     "S1 confirmRelease holds"    's/(private void confirmRelease\([^\n]*\{\n)/$1        new android.app.AlertDialog.Builder(this).show();\n/' || fails=$((fails+1))
mut "M10 endCall's two button styles swapped" sheets "endCall buttons"   's/STAY_ON_CALL, PopupSheet\.Style\.GREEN_FILLED/STAY_ON_CALL, PopupSheet.Style.RED_OUTLINED/; s/END_AND_LOG_OFF, PopupSheet\.Style\.RED_OUTLINED/END_AND_LOG_OFF, PopupSheet.Style.GREEN_FILLED/' || fails=$((fails+1))
mut "M11 \"&\" in End call and log off"     sheets "endCall no violations" 's/END_AND_LOG_OFF = "End call and log off";/END_AND_LOG_OFF = "End call & log off";/' || fails=$((fails+1))
mut "M12 a failed check asks"               sheets "askBeforeLogoff null" 's/return Boolean\.TRUE\.equals\(inCall\);/return inCall == null || inCall;/' || fails=$((fails+1))
mut "M13 Log off beside Lock back to doLogoff" pa   "S4 the Log off button beside Lock" 's/sessionButton\("Log off", false, \(\) -> logoffTapped\(\)\)/sessionButton("Log off", false, () -> doLogoff())/' || fails=$((fails+1))
mut "M14 the end-and-log-off action in slot 0" pa   "S5 logoffTapped does not show" 's/endCall\(\), new Runnable\[\] \{ null, \(\) -> \{/endCall(), new Runnable[] { () -> {/; s/            doLogoff\(\);\n        \} \}, null\);/            doLogoff();\n        }, null }, null);/' || fails=$((fails+1))
mut "M15 doLogoff() before the endCall try"  pa     "S5 logoffTapped's slot 1 signs out before" 's/(\n            try \{\n                android\.telecom\.TelecomManager tm = getSystemService\(android\.telecom\.TelecomManager\.class\);\n                if \(tm != null\) tm\.endCall\(\);.*?\n            \}\n)            doLogoff\(\);\n/\n            doLogoff();$1/s' || fails=$((fails+1))
mut "M16 the call check's catch says in a call" pa  "S5 logoffTapped does not read isInCall" 's/(if \(tm != null\) inCall = tm\.isInCall\(\);\n        \} catch \(Throwable t\) \{\n            )inCall = null;/${1}inCall = Boolean.TRUE;/' || fails=$((fails+1))
mut "M17 a log line names the exception"    pa     "S6 a log line in logoffTapped" 's/"logoff: ending the call failed -- signing out \(NWP-20261229-23\)"\)/"logoff: ending the call failed -- signing out (NWP-20261229-23) " + t)/' || fails=$((fails+1))
# The control: a comment-only change (text that would break S4-S6 if it were code) must PASS.
ctl() {
  local d c out rc
  d=$(mktemp -d -p "$W") || return 1
  c="$d/ProfileActivity.java"
  cp "$PA" "$c"
  perl -0pi -e 's/(    private void logoffTapped\(\) \{\n)/$1        \/\/ doLogoff(); inCall = Boolean.TRUE; Log.i("NowhereChooser", "x" + t);\n/' "$c"
  if cmp -s "$PA" "$c"; then echo "  INERT     C1 the comment-only control changed nothing"; rm -rf "$d"; return 1; fi
  out=$(pins "$c" 2>&1); rc=$?
  rm -rf "$d"
  [ "$rc" -eq 0 ] && { echo "  passed    C1 a comment-only change in logoffTapped (control)"; return 0; }
  echo "  FAILED    C1 the comment-only control failed:"; printf '%s\n' "$out" | grep -F FAIL | head -3
  return 1
}
ctl || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all 17 mutations convicted, the control passed" || { echo "== $fails mutation(s) not convicted or control failed"; exit 1; }
