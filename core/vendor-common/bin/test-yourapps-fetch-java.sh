#!/usr/bin/env bash
# test-yourapps-fetch-java.sh [--mutate] -- a tap on a Your apps icon with no code asks with the size, then fetches,
# run under javac (NWP-20261205-12); every other icon opens its app, offers the keep-mode picker or says why
# (NWP-20261213-07).
#
# WHY THIS IS COMMITTED. The backlog row "Tapping an app that is not on the phone in Your apps does not fetch it"
# (DECIDED UNBUILT 2026-11-06; the row is the record): Chester, '"Your Apps", can we make tapping on an icon of an app
# will materialize it if not already installed?', and "lets follow the same style as play setup". So the tap sizes the
# app (APP-FETCH-SIZE), asks in dn-1023 #5's question (PlayFetchAskActivity), and on Download starts UnarchiveService
# as StoreService.materializeOwn does.
# NWP-20261213-07 (the backlog row "An app's icon in Profile › Your apps does nothing when tapped unless the app is
# kept, not on the phone and still has its placeholder ..."; decision docs/product-decisions.md 2026-11-20): EVERY icon
# acts on a tap, through YourAppsFetch.tapAction -- an installed app opens (whatever its mode), a kept On-demand or
# Auto app with no code asks and fetches with or without its placeholder, an Off app gets the keep-mode picker, and
# the rest say why in one line (CANT_OPEN, CANT_FETCH). Which rows fetch is YourAppsFetch.fetchable, this screen's own
# rule: it needs no placeholder, so it is no longer nApps' StoreService.mayMaterializeOwn (which stays unchanged).
# YourAppsFetch (tapAction, fetchable, the reasons, sizeSet, message) and PlayFetchAsk.CONFIRMED (the one-shot mark
# that keeps materializeLocked from asking twice) are pure and compiled here with their cases (T1-T16 every tapAction
# input against a written table, F1-F5 fetchable, W1 the reasons, C1-C6, K1-K7). Source checks pin the wiring the
# cases cannot see:
#   S1 one icon listener for every row, yourAppsTap(pkg, chip::performClick), set after the chip and outside the
#      keepRowFetch guard (ICON_DESC only inside it); keepRowFetch filled through YourAppsFetch.fetchable on the list
#      thread, with no mayMaterializeOwn( or archivedHere( left there;
#   S2 yourAppsTap: one tapAction( before any branch; TAP_OPEN starts the launch intent, CANT_OPEN on a failure;
#      TAP_FETCH in order the size, the ask, YES, the fetchable re-check, the mark, the one start (EXTRA_PKG only);
#      TAP_OFFER_KEEP runs offerKeep; TAP_CANT_OPEN and TAP_CANT_FETCH toast their constant; no log line names pkg;
#   S3 materializeLocked takes the mark only for a tap (`!quiet`) and skips the ask on it;
#   S4 the activity's sheet body reads EXTRA_PLAY, default true (the Play setup's words);
#   S5 one asker never ends another's question (dismiss(t) by token, the LIVE token).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS. javac comes from PATH, else from the build host's JDK below;
# the version is printed first so the log proves which compiler ran.
#
#   bash test-yourapps-fetch-java.sh            # the cases + the source check
#   bash test-yourapps-fetch-java.sh --mutate   # ... plus broken copies that must each FAIL
set -uo pipefail

MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) echo "usage: $0 [--mutate]" >&2; exit 2 ;; esac; done

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
SRC="$root/core/chooser/src/com/nowhere/chooser"
YAF="$SRC/YourAppsFetch.java"
PFA="$SRC/PlayFetchAsk.java"
PA="$SRC/ProfileActivity.java"
UNA="$SRC/UnarchiveService.java"
ACT="$SRC/PlayFetchAskActivity.java"
CASES="$root/core/chooser/tests/yourapps-fetch/YourAppsFetchCases.java"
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
[ -f "$CASES" ] || { echo "FAIL: missing $CASES" >&2; exit 2; }
[ -f "$PFA" ] && [ -f "$PA" ] && [ -f "$UNA" ] && [ -f "$ACT" ] || {
  echo "FAIL: missing PlayFetchAsk.java, ProfileActivity.java, UnarchiveService.java or PlayFetchAskActivity.java" >&2; exit 2; }

# suite <YourAppsFetch.java> <PlayFetchAsk.java> -> 0 pass, 1 a case failed or YourAppsFetch is missing (the only
# codes that convict a mutant), 3 the classes or the cases did not compile.
suite() {
  local yaf="$1" pfa="$2" d out rc
  [ -f "$yaf" ] || { echo "  FAIL  YourAppsFetch.java does not exist (the tap is not built)" >&2; return 1; }
  d=$(mktemp -d -p "$W") || return 3
  mkdir -p "$d/src/com/nowhere/chooser"
  cp "$yaf" "$d/src/com/nowhere/chooser/YourAppsFetch.java"
  cp "$pfa" "$d/src/com/nowhere/chooser/PlayFetchAsk.java"
  cp "$SRC/PopupSheet.java" "$d/src/com/nowhere/chooser/PopupSheet.java" # PlayFetchAsk.sheet's model (NWP-20261217-26)
  cp "$CASES" "$d/src/com/nowhere/chooser/YourAppsFetchCases.java"
  if ! "$JAVAC" -encoding UTF-8 -d "$d/out" "$d"/src/com/nowhere/chooser/*.java; then rm -rf "$d"; return 3; fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -cp "$d/out" com.nowhere.chooser.YourAppsFetchCases 2>&1); rc=$?
  echo "$out"
  rm -rf "$d"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

# meth <file> <declaration text> -> the method's code lines, from the 4-space line holding the declaration text to
# its 4-space closing brace. Comment lines (//, *, /*) are dropped and a trailing ` // ...` is cut, so a comment
# never counts as code.
meth() {
  awk -v n="$2" 'index($0, n) && /^    [@a-zA-Z]/ && !f { f = 1 } f { print } f && /^    }$/ { exit }' "$1" |
    awk '/^ *(\/\/|\*|\/\*)/ { next } { sub(/[ \t]+\/\/.*$/, ""); print }'
}

# listthread <ProfileActivity.java> -> showYourApps' list thread: from its `new Thread(` to `ll.removeView(spin);`.
listthread() {
  meth "$1" " showYourApps(" | awk 'index($0, "new Thread(") && !f { f = 1 } f { print } f && index($0, "ll.removeView(spin);") { exit }'
}

# sources <ProfileActivity.java> <UnarchiveService.java> <PlayFetchAskActivity.java> -> 0 when every wiring rule
# holds, 1 (with the reason) when not.
sources() {
  local pa="$1" una="$2" act="$3" kr tap lt ml oc a5 a4 dm sh r
  kr=$(meth "$pa" " appKeepRow(")
  tap=$(meth "$pa" " yourAppsTap(")
  lt=$(listthread "$pa")
  ml=$(meth "$una" " materializeLocked(")
  oc=$(meth "$act" " onCreate(")
  a5=$(meth "$act" "static PlayFetchAsk.Reply ask(Context ctx, String pkg, long bytes, boolean play, long waitMs)")
  a4=$(meth "$act" "static PlayFetchAsk.Reply ask(Context ctx, String pkg, long bytes, long waitMs)")
  dm=$(meth "$act" "static void dismiss(long t)")
  sh=$(meth "$act" "static boolean showing()")
  [ -n "$kr" ] || { echo "  FAIL  S1 ProfileActivity: appKeepRow not found" >&2; return 1; }
  [ -n "$tap" ] || { echo "  FAIL  S2 ProfileActivity: yourAppsTap not found" >&2; return 1; }
  [ -n "$lt" ] || { echo "  FAIL  S1 ProfileActivity: showYourApps' list thread not found" >&2; return 1; }
  [ -n "$ml" ] || { echo "  FAIL  S3 UnarchiveService: materializeLocked not found" >&2; return 1; }
  [ -n "$oc" ] && [ -n "$a5" ] && [ -n "$a4" ] || { echo "  FAIL  S4 PlayFetchAskActivity: onCreate or an ask overload not found" >&2; return 1; }
  # S1a: one icon listener in appKeepRow, yourAppsTap(pkg, chip::performClick), after the chip is made and NOT inside
  # the `if (keepRowFetch.contains(pkg)) {` guard; ICON_DESC appears only inside that guard.
  r=$(printf '%s\n' "$kr" | awk '
    index($0, "if (keepRowFetch.contains(pkg)) {") && !g { g = NR }
    g && !c && NR > g && /^        }/ { c = NR }
    index($0, "final TextView chip = new TextView(this);") && !ch { ch = NR }
    index($0, "icon.setOnClickListener(") { n++; l = NR; if (index($0, "yourAppsTap(pkg, chip::performClick)")) y = 1 }
    index($0, "YourAppsFetch.ICON_DESC") { d++; if (g && NR > g && (!c || NR < c)) di++ }
    END { if (n == 1 && y && g && c && ch && ch < l && !(g < l && l < c) && d >= 1 && d == di) print "ok"
          else print "bad: listeners=" n+0 " calls-yourAppsTap(pkg, chip::performClick)=" y+0 " guard=" g+0 "-" c+0 " chip=" ch+0 " listener=" l+0 " icon-desc=" d+0 " in-guard=" di+0 }')
  [ "$r" = ok ] || { echo "  FAIL  S1a appKeepRow: $r (want one icon.setOnClickListener(v -> yourAppsTap(pkg, chip::performClick)) after the chip, outside \`if (keepRowFetch.contains(pkg)) {\`, and ICON_DESC only inside it)" >&2; return 1; }
  # S1b: no PM or keep-set read for it on the UI thread.
  r=$(printf '%s\n' "$kr" | awk 'index($0, "mayMaterializeOwn(") || index($0, "deferredKeepSet(") { c++ } END { print c+0 }')
  [ "$r" = 0 ] || { echo "  FAIL  S1b appKeepRow reads mayMaterializeOwn( or deferredKeepSet( on the UI thread ($r line(s))" >&2; return 1; }
  # S1c: the list thread clears keepRowFetch, reads the keep-set once before the loop, and adds only under
  # YourAppsFetch.fetchable( -- no mayMaterializeOwn( or archivedHere( left in it (no placeholder is needed).
  r=$(printf '%s\n' "$lt" | awk '
    index($0, "keepRowFetch.clear();") && !cl { cl = NR }
    index($0, "deferredKeepSet(this)") { k++; kl = NR }
    index($0, "mayMaterializeOwn(") || index($0, "archivedHere(") { old++ }
    index($0, "keepRowFetch.add(") { a++; al = NR; if (index($0, "YourAppsFetch.fetchable(")) g = 1
          else if (index(prev, "YourAppsFetch.fetchable(") && prev ~ /^ *if \(/) g = 1 }
    { prev = $0 }
    END { if (cl && k == 1 && a == 1 && g && !old && cl < kl && kl < al) print "ok"
          else print "bad: clear=" cl+0 " keep-set-reads=" k+0 " adds=" a+0 " guarded=" g+0 " mayMaterializeOwn/archivedHere=" old+0 }')
  [ "$r" = ok ] || { echo "  FAIL  S1c showYourApps list thread: $r (want keepRowFetch.clear(); one deferredKeepSet(this); one keepRowFetch.add( under \`if (YourAppsFetch.fetchable(\`; no mayMaterializeOwn( or archivedHere()" >&2; return 1; }
  # S2: yourAppsTap reads, then calls tapAction ONCE before any branch, and each branch does its one thing. The
  # branch of a line is the last `case YourAppsFetch.TAP_<X>:` above it.
  r=$(printf '%s\n' "$tap" | awk '
    index($0, "mayMaterializeOwn(") { mm++ }
    index($0, "getLaunchIntentForPackage(pkg)") && !gl { gl = NR }
    index($0, "YourAppsFetch.tapAction(") { ta++; tal = NR; if (index($0, "launch != null")) tln = 1 }
    match($0, /case YourAppsFetch\.TAP_[A-Z_]+:/) { b = substr($0, RSTART + 23, RLENGTH - 24); if (!fb) fb = NR }
    /^ *default:/ { b = "DEFAULT" }
    index($0, "Log.") && index($0, "pkg") { lp++ }
    b == "OPEN" && index($0, "startActivity(") && index($0, "FLAG_ACTIVITY_NEW_TASK") { os++ }
    b == "OPEN" && index($0, "noticeSheet(PopupSheet.Tone.WARNING, ") && index($0, "YourAppsFetch.CANT_OPEN") { ot++ }
    b == "OFFER_KEEP" && index($0, "offerKeep.run()") { ok++ }
    b == "CANT_OPEN" && index($0, "noticeSheet(PopupSheet.Tone.WARNING, ") && index($0, "YourAppsFetch.CANT_OPEN") { co++ }
    b == "CANT_FETCH" && index($0, "noticeSheet(PopupSheet.Tone.WARNING, ") && index($0, "YourAppsFetch.CANT_FETCH") { cf++ }
    b == "FETCH" && index($0, "noticeSheet(PopupSheet.Tone.WARNING, ") && index($0, "\"Couldn'"'"'t start the download.\"") { sd++ }
    index($0, "Toast") { tt++ }
    index($0, "\"APP-FETCH-SIZE\\n\"") && !s { s = NR; sb = b }
    index($0, "PlayFetchAskActivity.ask(") { k++; kl = NR; kb = b; if (index($0, ", play, ")) kp = 1 }
    index($0, "== PlayFetchAsk.Reply.YES") && !y { y = NR; yb = b }
    index($0, "YourAppsFetch.fetchable(") { fr++; frl = NR; frb = b }
    index($0, "CONFIRMED.mark(") { mk++; mkl = NR; mkb = b }
    index($0, "startForegroundService(") { f++; fl = NR; fb2 = b }
    fl && !fe { st = st $0; if (index($0, ";")) fe = NR }
    index($0, "KEEP_ROW_WRITES") { kw++ }
    END { ex = index(st, "UnarchiveService.EXTRA_PKG") && !index(st, "EXTRA_ID")
          head = ta == 1 && tln && gl && gl < tal && fb && tal < fb
          fetch = sb == "FETCH" && kb == "FETCH" && yb == "FETCH" && frb == "FETCH" && mkb == "FETCH" && fb2 == "FETCH" \
                  && k == 1 && kp && fr == 1 && mk == 1 && f == 1 && ex && !kw \
                  && s < kl && kl < y && y < frl && frl < mkl && mkl < fl
          if (head && fetch && os == 1 && ot == 1 && ok == 1 && co == 1 && cf == 1 && sd == 1 && !tt && !mm && !lp) print "ok"
          else print "bad: tapAction=" ta+0 "@" tal+0 " launch-read=" gl+0 " hasLaunch-arg=" tln+0 " first-case=" fb+0 \
                     " size=" s+0 " ask=" k+0 "@" kl+0 " play=" kp+0 " yes=" y+0 " recheck=" fr+0 "@" frl+0 \
                     " mark=" mk+0 "@" mkl+0 " start=" f+0 "@" fl+0 " extra-pkg=" ex+0 " fetch-branch=" (sb kb yb frb mkb fb2) \
                     " keep-row-writes=" kw+0 " open-start=" os+0 " open-fail-sheet=" ot+0 " offer-keep=" ok+0 \
                     " cant-open-sheet=" co+0 " cant-fetch-sheet=" cf+0 " download-fail-sheet=" sd+0 " toasts=" tt+0 " mayMaterializeOwn=" mm+0 " log-names-pkg=" lp+0 }')
  [ "$r" = ok ] || { echo "  FAIL  S2 yourAppsTap: $r (want getLaunchIntentForPackage(pkg) < one tapAction(..., launch != null, ...) < the first case; TAP_OPEN startActivity(... FLAG_ACTIVITY_NEW_TASK) and a CANT_OPEN WARNING sheet; TAP_FETCH APP-FETCH-SIZE < ask(..., play, ...) < == YES < fetchable( < CONFIRMED.mark( < the one startForegroundService(... EXTRA_PKG, no EXTRA_ID ...), a failed start a WARNING sheet; TAP_OFFER_KEEP offerKeep.run(); TAP_CANT_OPEN / TAP_CANT_FETCH a WARNING sheet of their constant; no Toast; no mayMaterializeOwn(, no Log line naming pkg)" >&2; return 1; }
  # S3: materializeLocked takes the mark once, only for a tap, before the ask; the ask's if begins `!asked &&`.
  r=$(printf '%s\n' "$ml" | awk '
    index($0, "PlayFetchAsk.CONFIRMED.take(") { t++; tl = NR; if (index($0, "!quiet && PlayFetchAsk.CONFIRMED.take(")) q = 1 }
    index($0, "PlayFetchAsk.needsAsk(") && !n { n = NR; l = $0; sub(/^ +/, "", l); if (index(l, "if (!asked && PlayFetchAsk.needsAsk(quiet, deps,") == 1) b = 1 }
    END { if (t == 1 && q && n && tl < n && b) print "ok"
          else print "bad: take=" t+0 "@" tl+0 " under-!quiet=" q+0 " needsAsk=" n+0 " if-!asked=" b+0 }')
  [ "$r" = ok ] || { echo "  FAIL  S3 materializeLocked: $r (want \`!quiet && PlayFetchAsk.CONFIRMED.take(\` once, before \`if (!asked && PlayFetchAsk.needsAsk(quiet, deps,\`)" >&2; return 1; }
  # S4: the body reads EXTRA_PLAY with default true; the 5-argument ask puts it; the 4-argument one passes true.
  r=$(printf '%s\n' "$oc" | awk 'index($0, "String body = ") && index($0, "getBooleanExtra(EXTRA_PLAY, true)") && index($0, "PlayFetchAsk.message(bytes)") && index($0, "YourAppsFetch.message(bytes, false)") { c++ } END { print c+0 }')
  [ "$r" = 1 ] || { echo "  FAIL  S4 onCreate: the sheet's body line (String body = ) does not read getBooleanExtra(EXTRA_PLAY, true) into PlayFetchAsk.message(bytes) / YourAppsFetch.message(bytes, false) ($r)" >&2; return 1; }
  r=$(printf '%s\n' "$a5" | awk 'index($0, ".putExtra(EXTRA_PLAY, play)") { c++ } END { print c+0 }')
  [ "$r" = 1 ] || { echo "  FAIL  S4 ask(..., play, waitMs) does not put EXTRA_PLAY ($r)" >&2; return 1; }
  r=$(printf '%s\n' "$a4" | awk 'index($0, "return ask(ctx, pkg, bytes, true, waitMs);") { c++ } END { print c+0 }')
  [ "$r" = 1 ] || { echo "  FAIL  S4 ask(ctx, pkg, bytes, waitMs) does not delegate with play = true ($r)" >&2; return 1; }
  # S5a: no no-argument dismiss; dismiss(long t) finishes only the question of its own token.
  r=$(awk '!/^ *(\/\/|\*|\/\*)/ && index($0, "static void dismiss()") { c++ } END { print c+0 }' "$act")
  [ "$r" = 0 ] || { echo "  FAIL  S5a PlayFetchAskActivity still has a no-argument dismiss()" >&2; return 1; }
  r=$(printf '%s\n' "$dm" | awk 'index($0, "finish") { f++; if (index($0, "a.token == t")) g++ } END { print f+0 " " g+0 }')
  [ "$r" = "1 1" ] || { echo "  FAIL  S5a dismiss(long t): a finish not under \`a.token == t\` (finish lines, guarded: $r)" >&2; return 1; }
  # S5b: the TIMEOUT dismisses this ask's question only.
  r=$(printf '%s\n' "$a5" | awk 'index($0, "if (r == PlayFetchAsk.Reply.TIMEOUT) dismiss(t);") { t++ } index($0, "dismiss()") { b++ } END { print t+0 " " b+0 }')
  [ "$r" = "1 0" ] || { echo "  FAIL  S5b ask: want \`if (r == PlayFetchAsk.Reply.TIMEOUT) dismiss(t);\` once and no dismiss() (got $r)" >&2; return 1; }
  # S5c: ASKER.open() and LIVE.set( under one lock; LIVE.compareAndSet(t, 0) in a finally.
  r=$(printf '%s\n' "$a5" | awk '
    index($0, "synchronized (PlayFetchAskActivity.class) {") && !s { s = NR }
    s && !c && NR > s && /^        }$/ { c = NR }
    index($0, "PlayFetchAsk.ASKER.open()") { o = NR }
    index($0, "LIVE.set(") { l = NR }
    index($0, "} finally {") { fi = NR }
    index($0, "LIVE.compareAndSet(t, 0)") { cs = NR }
    END { if (s && s < o && o < c && s < l && l < c && fi && fi < cs) print "ok"
          else print "bad: lock=" s+0 "-" c+0 " open=" o+0 " live-set=" l+0 " finally=" fi+0 " live-clear=" cs+0 }')
  [ "$r" = ok ] || { echo "  FAIL  S5c ask: $r (want ASKER.open() and LIVE.set( in one synchronized block, LIVE.compareAndSet(t, 0) in a finally)" >&2; return 1; }
  # S5d: showing() also reads the live token.
  r=$(printf '%s\n' "$sh" | awk 'index($0, "return current != null || LIVE.get() != 0;") { c++ } END { print c+0 }')
  [ "$r" = 1 ] || { echo "  FAIL  S5d showing() does not return \`current != null || LIVE.get() != 0\` ($r)" >&2; return 1; }
  # S5e: a stale question never shows; an older one is finished only for another token.
  r=$(printf '%s\n' "$oc" | awk '
    index($0, "token = in != null") && !tk { tk = NR }
    index($0, "if (token != LIVE.get()) { finish(); return; }") && !st { st = NR }
    index($0, "SheetDialog.confirmHeld(") && !sc { sc = NR }
    index($0, "prev.finish()") { p++; if (index($0, "prev.token != token")) pg++ }
    END { if (tk && tk < st && st < sc && p == 1 && pg == 1) print "ok"
          else print "bad: token=" tk+0 " stale-check=" st+0 " confirmHeld=" sc+0 " prev.finish=" p+0 " guarded=" pg+0 }')
  [ "$r" = ok ] || { echo "  FAIL  S5e onCreate: $r (want the token read < \`if (token != LIVE.get()) { finish(); return; }\` < SheetDialog.confirmHeld(, and prev.finish() only under prev.token != token)" >&2; return 1; }
  return 0
}

echo "== $YAF"
ok=yes
suite "$YAF" "$PFA" || ok=no
sources "$PA" "$UNA" "$ACT" || ok=no
[ "$ok" = yes ] || { echo "FAILED"; exit 1; }
echo "ok: cases + source check"
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED -- a mutant that does not compile or does not apply proves nothing)"
mut() { # mut <label> <file: yaf|pfa|pa|una|act> <perl-expr> <the assertion that must convict it, e.g. S2 or T>
  local d c rc orig out why
  d=$(mktemp -d -p "$W") || return 1
  case "$2" in
    yaf) orig="$YAF" ;; pfa) orig="$PFA" ;; pa) orig="$PA" ;; una) orig="$UNA" ;; *) orig="$ACT" ;;
  esac
  c="$d/$(basename "$orig")"
  cp "$orig" "$c"
  if ! perl -0pi -e "$3" "$c"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if cmp -s "$orig" "$c"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  case "$2" in
    yaf) out=$(suite "$c" "$PFA" 2>&1); rc=$? ;;
    pfa) out=$(suite "$YAF" "$c" 2>&1); rc=$? ;;
    pa) out=$(sources "$c" "$UNA" "$ACT" 2>&1); rc=$? ;;
    una) out=$(sources "$PA" "$c" "$ACT" 2>&1); rc=$? ;;
    *) out=$(sources "$PA" "$UNA" "$c" 2>&1); rc=$? ;;
  esac
  rm -rf "$d"
  why=$(printf '%s\n' "$out" | awk '/FAIL/ { sub(/^ +/, ""); print; exit }')
  case "$rc" in
    0) echo "  SURVIVED  $1"; return 1 ;;
    1) case "$why" in
         "FAIL  $4"*) echo "  convicted $1 -- $why"; return 0 ;;
         *) echo "  WRONG     $1 -- convicted by another assertion than $4: $why"; return 1 ;;
       esac ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile (rc=$rc)"; return 1 ;;
  esac
}
fails=0
mut "X1 keepRowFetch filled without the fetchable test"  pa  's/\n *if \(YourAppsFetch\.fetchable\(UnarchiveService\.hasInstalledCode\(this, p\)[^\n]*//' S1c || fails=$((fails+1))
mut "X2 sizeSet keeps a dep with code"                  yaf 's/d != null && !hasCode\.test\(d\)/d != null/' C1 || fails=$((fails+1))
mut "X3 message(-1, false) returns PlayFetchAsk.UNKNOWN" yaf 's/return playStack \? PlayFetchAsk\.UNKNOWN : UNKNOWN_APP;/return PlayFetchAsk.UNKNOWN;/' C5 || fails=$((fails+1))
mut "X4 take does not remove the mark"                  pfa 's/Long t = marks\.remove\(pkg\);/Long t = marks.get(pkg);/' K2 || fails=$((fails+1))
mut "X5 take ignores CONFIRM_MS"                        pfa 's/ && now - t <= CONFIRM_MS;/;/' K4 || fails=$((fails+1))
mut "X6 materializeLocked takes CONFIRMED for quiet too" una 's/boolean asked = !quiet && /boolean asked = /' S3 || fails=$((fails+1))
mut "X7 !asked dropped from the ask's if"               una 's/if \(!asked && PlayFetchAsk\.needsAsk\(/if (PlayFetchAsk.needsAsk(/' S3 || fails=$((fails+1))
mut "X8 yourAppsTap marks before the ask's reply"       pa  's/(\n *PlayFetchAsk\.Reply reply = PlayFetchAskActivity\.ask\([^\n]*)(.*?)(\n *PlayFetchAsk\.CONFIRMED\.mark\([^\n]*)/$3$1$2/s' S2 || fails=$((fails+1))
mut "X9 the EXTRA_PLAY default flipped to false"        act 's/getBooleanExtra\(EXTRA_PLAY, true\)/getBooleanExtra(EXTRA_PLAY, false)/' S4 || fails=$((fails+1))
mut "X10 the icon listener removed"                     pa  's/\n *icon\.setOnClickListener\(v -> yourAppsTap\(pkg, chip::performClick\)\);[^\n]*//' S1a || fails=$((fails+1))
mut "X11 dismiss(t) finishes without the token test"    act 's/if \(a != null && a\.token == t\)/if (a != null)/' S5a || fails=$((fails+1))
mut "X12 showing() ignores the live token"              act 's/return current != null \|\| LIVE\.get\(\) != 0;/return current != null;/' S5d || fails=$((fails+1))
mut "X13 onCreate shows a stale question"               act 's/\n *if \(token != LIVE\.get\(\)\) \{ finish\(\); return; \}//' S5e || fails=$((fails+1))
mut "X14 tapAction opens with no launch intent"         yaf 's/return hasLaunch \? TAP_OPEN : TAP_CANT_OPEN;/return TAP_OPEN;/' T || fails=$((fails+1))
mut "X15 the Off test before the code test"             yaf 's/(\n *if \(hasCode\) return [^\n]*)(.*?)(\n *if \(!kept\) return TAP_OFFER_KEEP;)/$3$1$2/s' T || fails=$((fails+1))
mut "X16 the list thread needs a placeholder again"     pa  's/if \(YourAppsFetch\.fetchable\(UnarchiveService\.hasInstalledCode\(this, p\), kept\.contains\(p\)\)\)/if (StoreService.mayMaterializeOwn(UnarchiveService.hasInstalledCode(this, p), archivedHere(this, p), kept.contains(p)))/' S1c || fails=$((fails+1))
mut "X17 an Off app with no code says CANT_FETCH"       yaf 's/if \(!kept\) return TAP_OFFER_KEEP;/if (!kept) return TAP_CANT_FETCH;/' T || fails=$((fails+1))
mut "X18 TAP_OPEN does not start the app"               pa  's/\n *app\.startActivity\(open\.addFlags\(Intent\.FLAG_ACTIVITY_NEW_TASK\)\);//' S2 || fails=$((fails+1))
mut "X19 TAP_CANT_OPEN shows no sheet"                  pa  's/(case YourAppsFetch\.TAP_CANT_OPEN:)\n *main\.post\([^;]*;/$1/' S2 || fails=$((fails+1))
mut "X20 TAP_OFFER_KEEP does not run offerKeep"         pa  's/\n *main\.post\(\(\) -> offerKeep\.run\(\)\);//' S2 || fails=$((fails+1))
mut "X21 fetchable ignores hasCode"                     yaf 's/return !hasCode && deferredKept;/return deferredKept;/' F || fails=$((fails+1))
mut "X22 the after-YES re-check removed"                pa  's/\n *if \(!YourAppsFetch\.fetchable\([^;]*;//' S2 || fails=$((fails+1))
mut "X23 the icon listener inside the keepRowFetch guard" pa 's/(\n *if \(keepRowFetch\.contains\(pkg\)\) \{)(.*?)(\n *icon\.setOnClickListener\(v -> yourAppsTap\(pkg, chip::performClick\)\);[^\n]*)/$1$3$2/s' S1a || fails=$((fails+1))
mut "X24 TAP_CANT_FETCH (a failure) at ROUTINE tone"      pa  's/noticeSheet\(PopupSheet\.Tone\.WARNING, YourAppsFetch\.CANT_FETCH\)/noticeSheet(PopupSheet.Tone.ROUTINE, YourAppsFetch.CANT_FETCH)/' S2 || fails=$((fails+1))
mut "X25 a failed download start toasted again"         pa  's/main\.post\(\(\) -> noticeSheet\(PopupSheet\.Tone\.WARNING, ("Couldn.t start the download\.")\)\);/main.post(() -> android.widget.Toast.makeText(app, $1, android.widget.Toast.LENGTH_SHORT).show());/' S2 || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
