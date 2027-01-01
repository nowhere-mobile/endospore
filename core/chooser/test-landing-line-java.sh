#!/usr/bin/env bash
# test-landing-line-java.sh [--mutate] -- NWP-20261122-15, NWP-20261126-05, NWP-20261130-09,
# NWP-20261201-32, NWP-20261203-28, NWP-20261216-12: the sign-in's Auto sweep shows ONE dismissible checklist card, once per sign-in, when it has apps to fetch, and it lists Play services.
#
# WHY. The switch-landing sweep materialises quietly, so a sign-in with 40 Auto apps pending landed on an empty-looking
# home for most of an hour with only a shade notification. DECIDED 2026-11-01 (h50 #5, docs/product-decisions.md
# "twenty-two answers to harvests 50, 51 and 52 ..."): one dismissible notice when the user lands, once per sign-in and
# only when the Auto sweep has apps to fetch. The first build was a bare WRAP_CONTENT dialog that shrank to its text
# and clipped its own second sentence (husky 0.5.52). DECIDED 2026-11-03 ("the Auto sweep's landing notice is a
# checklist card, and Profile Help's cards show where to tap", option D): a rounded card 85 % of the screen wide in the
# gate's look, titled "Your apps are coming back" (approved 2026-11-17, NWP-20261116-48; was "Welcome back"); up to 4
# apps one row each ticking off live, "You can keep using the phone." and "Got it"; from 5 a headline count, a bar, 3 rows
# and "+<n> more" opening Your apps; it closes a few seconds after the sweep ends. The other words are drafts for
# Chester. NWP-20261130-09 (Chester, 2026-11-06): the sweep fetches Play services as a dep of the first app that needs
# it, for minutes and outside its work list, so the card read as if nothing installed.
#
# WHAT RUNS. LandingLine and AppDeps (pure Java) are compiled with tests/landing-line/LandingLineCases.java and RUN: show()
# (C1-C7: landing with 1 and 12 to fetch, nothing to fetch, not landing, a resume, another serial, no serial);
# headline() and more() verbatim; the constants verbatim; widthPx(1080) == 918; rows()/moreCount() for 1, 4, 5 and 50
# apps, with landed apps making the rows advance and 2 rows near the end; LandingLine.Sweep, the in-process record the
# card reads (C26-C32): with no window rows (-1, -1) a failed app keeps its row and counts in "+<n> more" (RF-001), outcomes and the end recorded
# before the card reads are all there and a recreated card reads them again (RF-002), another sweep's calls change
# nothing, and an unknown sweep reads as ended so its card closes; cardPkgs() through the real AppDeps rule (C33-C41,
# C47): Play on, ordered first, Play off, code already there, GSF separate and absent, keep-set order, a client that still
# demands gms, plain apps; Sweep.depLanded (C42-C45): the tick, a failed dep, an earlier failed outcome, the from-5 rows;
# depLabel (C46); Sweep.keepLabel (C48-C52, NWP-20261201-31): a landing and a recreated card keep the first name, a new
# sweep forgets it, another sweep or index stores nothing, a null read stores nothing; NWP-20261201-34 (h62 #3), the
# rolling window and the installing row through LandingLine.Sweep (W1-W7): one ready, one installing, one coming back,
# moving up as each app lands; a failed app; a dep and the return to its app; a failed dep; the end; another sweep's id;
# a card of up to 4 apps and the state words.
# WHAT IS PINNED BY ANCHOR (the activities and the service cannot be compiled off the build host), on comment-stripped
# sources: (P1) sweepAuto reads and removes LANDING and calls LandingLine.show(landing, work.size(), ...) after the
# AutoSweepNet.mayFetch block and before qEnqueue(queued); (P2) the stamp is written before startActivity, which starts
# LandingNoticeActivity with FLAG_ACTIVITY_NEW_TASK, the count, EXTRA_PKGS from `cardRows` (LandingLine.cardPkgs, built
# after the stamp) and EXTRA_SWEEP, the id LandingLine.Sweep.begin(cardRows) gave between the stamp and the start, inside
# a try whose catch (Throwable) logs; (P3) LANDING.set(!byHand); is the file's one LANDING.set outside sweepAutoJoined, after the netRekick
# block and before the presence snapshot and `try { sweepAutoJoined(byHand); }`; (P4) the netRekick block holds no LANDING.set; (P5) the sweepAuto
# signature and its two call sites (sweepAutoJoined since NWP-20261126-04) are unchanged, byte for byte; (P6) the manifest declares LandingNoticeActivity
# exported="false" and excludeFromRecents="true"; (P7) the stamp is "landing-line-shown" under getNoBackupFilesDir()
# and the serial is getSerialNumberForUser(Process.myUserHandle()), negative or a throw read as null; (P8) the card
# sets its window width with getWindow().setLayout(LandingLine.widthPx(...)) after setContentView, shows TITLE, KEEP
# and GOT_IT, builds its ProgressBar only in the from-5 arm, registers ACTION_APP and ACTION_SWEEP_DONE
# (RECEIVER_NOT_EXPORTED), ends onCreate by registering and THEN reading the record (sync()), re-reads it on each
# broadcast, draws its rows and count from the landed flags and never a settled set, unregisters in onDestroy and finishes CLOSE_AFTER_MS
# after its sweep ends; (P9) sweepAuto records each outcome in LandingLine.Sweep and then sends ACTION_APP once per
# outcome, package-local, after the SweepOutcome.request round trip, never in the RETRY arm, in a try that logs, and
# records the end just before ACTION_SWEEP_DONE; (P10) the "+<n> more" row starts ProfileActivity with EXTRA_OPEN = OPEN_YOUR_APPS and
# FLAG_ACTIVITY_NEW_TASK, then finishes; (P11) ProfileActivity calls showYourApps() under that extra, removes it
# first, from the first drawn menu and from onNewIntent; (P12) cardDepLanded(dep) runs in materializeLocked's dep loop
# after the `if (!dok)` abort and just before qFinish(dep), and first in pendingDeps' AUTO_WHOLE and AUTO_RESTORE_ONLY
# branches, and it records in LandingLine.Sweep.depLanded before one package-local ACTION_APP in a try that logs; (P13) the
# card's label() falls to LandingLine.depLabel after the archived read; (P14) LandingLine's names and words equal
# ProfileActivity's, and the list reads ProfileActivity.appDeps and hasInstalledCode, as pendingDeps does; (P15) sync()
# holds no labels[ and label() assigns labels[i] once, through LandingLine.Sweep.keepLabel, after the depLabel line; (P16,
# NWP-20261201-32) a tap outside leaves the card up: onCreate holds one call that turns off the dialog theme's close on
# an outside touch, after super.onCreate(b); and before the first finish();, and the card holds no
# setFinishOnTouchOutside(true), onBackPressed, getOnBackInvokedDispatcher, onTouchEvent, ACTION_OUTSIDE or
# FLAG_WATCH_OUTSIDE_TOUCH (a touch-outside path that finishes, or a swallowed Back). The auto-close pin of the backlog
# row "The landing card drops an app the moment it lands and shows no installing state" is P8's closeSoon and sync
# anchors, with M19 and M28. (P17) the work
# loop calls cardStarted(card, pkg) right after `String pkg = work.get(i);`, before the MAT_LOCK.lock() before
# materializeAndInstall, and (NWP-20261210-25) once more after it; (P18) the dep loop calls cardDepStarted(dep)
# between qStart(dep) and materializeMember(dep); (P19)
# both helpers record in LandingLine.Sweep first, then send one package-local ACTION_STARTED with no extras, in a try that
# logs a fixed line; (P20) the card registers ACTION_STARTED, sync() reads the installing and last-landed rows before it
# draws, render() gives them to rows and moreCount, and paintRow takes its words from LandingLine.state;
# (P21, NWP-20261203-28, docs/product-decisions.md 2026-11-12 "the Auto sweep's landing card has "Got it" at every size")
# both card sizes end with one filled Got it from the one helper addGotIt, above Pause/Stop, the from-5 card's after
# "+<n> more"; its click only finishes the card and names no SweepHold, tap*, broadcast, service or activity start.
# (P22, NWP-20261208-31) no string literal in the comment-stripped LandingLine.java equals "Welcome back" or starts
# with "Welcome": the card never greets, and the switch overlay owns the phrase.
# (P23, NWP-20261216-12) every construction of the "+<n> more" row calls setDefaultFocusHighlightEnabled(false) once
# before card.addView(moreRow), and nothing turns it on; (P24) the row is never made non-focusable, so a keyboard and
# TalkBack still reach it (its click listener is P10's). M94-M96 name the pin that must fail, and the helper checks it.
# NWP-20261218-16 (backlog "Stop on the Auto sweep's card disables Stop and Pause but leaves the card up"): the sweep
# stops after the app in flight, so the card stays up after a Stop tap. LandingStoppingCases (generated below, compiled
# with LandingLine) runs S1-S9: "Stopping after <app>…" after a tap with an app in flight (S1), "Stopping…" without one
# (S2), STOPPED_LINE replaces it at the close (S3), the name outlives the app's outcome (S4), the tap does not end the
# sweep and the close does, so the card still closes (S5), a normal end and a drop clear it (S6), id 0, another sweep,
# an ended, waiting or paused sweep record nothing (S7), a new begin, a pause and a resume forget it (S8). (P25) pins
# the card: tapStop calls SweepHold.stop(), then Sweep.requestStop with label() of the installing row (the name the row
# already shows), then sync(), and logs nothing; render() lets the stopping line replace the held line before either
# card size draws it, and keeps both hold buttons inert while it shows. M97-M110 name the case or pin that convicts them.
# NWP-20261223-14 (backlog "Pause on the Auto sweep's card, notification and Your apps row says nothing until the app in
# flight finishes ..."; docs/product-decisions.md 2026-12-02 "a paused Auto sweep keeps Stop"): LandingLineCases runs
# PS1-PS9, the stopping cases for a Pause: "Pausing after <app>…" and "Pausing…", the guards (id 0, another, ended,
# waiting, paused, stopping), and the clears (pause, stop, end, drop, resume, a new begin); PS10 is inFlightLabel, the
# kept name of the installing row. (P26) pins the card: tapPause records requestPause with label() of the installing
# row after SweepHold.pause and before holdButtonsInert(), then sync(); render() lets the pausing line replace the held
# line and keeps both buttons inert while the sweep's record holds it, so a re-render and a card reopened from the
# notification stay inert; Stop is enabled on !ended && !waiting; tapStop's paused arm calls SweepHold.stop() and
# LandingLine.Sweep.stop(sweep), with no requestStop, and tells Your apps. P25 reads the running Stop after that arm.
# M111-M125 name the case or pin that convicts them.
# NWP-20261227-30 (backlog "A sign-in's Auto sweep ran but its landing card never appeared"): every landing-card
# decision sends one LANDING-CARD note, which core/agent/landing_card.go writes to login.log. C1-C8 run why() (null
# exactly where show() is true, else not-landing, no-apps, no-serial, stamp-equal, in that order); C9 compares
# LandingLine.CARD_CODES with landing_card.go's landingCardCodes, in order. P27 pins each note in its branch: "held"
# in the held return on LANDING read and not removed, "resumed" after the Resume arm on any pass, "adopted",
# "started" after the startActivity then the 10 s not-drawn check against LandingNoticeActivity.createdFor, why() or
# "wifi-wait" (the Q042 gate's flag) on the landing pass, "failed" in the catch, the waiting card's three, and the
# card's first start setting createdFor and sending "drawn" on its own thread, never on a reopen. L1-L7 convict them.
# N0-N5 (RF-001) RUN landingCardNote, lifted as written, against the real DaemonSocket.java over a stub LocalSocket: a
# connect that never returns, and a slow connect then a slow reply, each hold the caller at most NOTE_CAP_MS (2 s).
# L8 (the send on the caller's thread, the old shape: 8 s) and L9 (within with no cap) convict them.
# NWP-20261230-26 (docs/product-decisions.md 2026-12-12 "show an estimated time left for the Auto sweep, sign-out and
# sign-in, from the profile's own past timings"; backlog "Show an estimated time left for the Auto sweep, sign-out and
# sign-in, from this profile's own past timings", the sweep slice), its rule replaced by NWP-20270107-08
# (docs/product-decisions.md 2026-12-24 "a time left has to be a range a person can plan by"; backlog "The Auto sweep's
# time left is too wide to plan by: every app counts the same ..."): SweepEstimate (pure Java) is compiled with
# tests/landing-line/SweepEstimateCases.java and RUN: E1 the store: `<device> <app> <ms>`, the app a hash word, the
# newest time per app and phone, 300 lines per phone and 900 in all, malformed lines dropped, another phone's not read;
# E2 the range over the stored times of the apps left: still while none runs, less the running app's time so far while
# one does, null with no app left; E3 an app without a time adds M/2 and 2 x M, M the lower middle, the floor last; E4 the
# gate: at most 3/8 of the total without a time, and a number once shown stays, also over a Resume, whose M counts the
# card's landed apps; E5 OVERRUN past the running app's own high end and at least 60 s past its time, gone at its end;
# E6 the wait to the card's next look; E7 the published record is read only for its own sweep; E8 line(), both ends to
# the nearest minute or hour. (P28) pins the
# service and the card: the times file is new File(getFilesDir(), "nowhere-app-times") in sweepAuto (not
# getNoBackupFilesDir, not nowhere-prefs, and no other source names it, so no gate screen reads it; no source but the
# sweep, the card and RestorePhase.java reads SweepEstimate; RestorePhase.java
# (NWP-20270103-09) only its line and OVERRUN for the sign-in's restore line), no source names nowhere-timings, the file
# before it; read once before the Resume arm, whose plan takes the card's rows and which
# publishes it with none running, then calls tellCard(), before its note; an app's time starts in
# materializeAndInstall, right after `matRan = true;` and only under matHoldable, at the sweep's first hold of MAT_LOCK
# for it (a busy retry keeps it), and that start publishes the estimate with the app running, then calls tellCard(); the
# time ends where appMs is read and is stored under SweepOutcome.INSTALLED after the request's round trip; then the
# estimate for the apps after it is published, none running, before LandingLine.Sweep.outcome, and the RETRY arm
# does none of it; the estimate is published in the adopted-card branch (after card = waitCard, before Sweep.go
# and tellCard, so test-landing-waiting-java.sh M10 still finds go(waitCard) then tellCard) and in the begin
# branch (after Sweep.begin, before startActivity); the file is rewritten through a temp file and a rename, no log line
# names an app or a time, and the sweep's end logs only how many of its apps had a time. The card adds one estimate line
# in each size, under the title or the headline, INVISIBLE and never GONE, hidden while waiting, paused, pausing,
# stopping or ended; sync() paints it after render(), the close check and the media row, and each paint replaces the one
# pending look, with SweepEstimate's words and wait. E1-E50 convict them.
# The merger's full javac / `m NowhereChooser` covers UnarchiveService, LandingNoticeActivity and ProfileActivity.
#
# What this does NOT prove: the card on a handset in both looks (sign-ins with 2 and with 12 Auto apps pending: the
# width, the rows ticking off, the bar, "+<n> more" opening Your apps, the close after the sweep) stays the merger's
# device follow-up, and so does a sign-in with Google Play On that shows Play services from the first second, and a
# handset sweep that installs Play Store and shows one name on its row throughout, and a tap
# outside the card on a handset during a sweep, which must leave the card up, and a sign-in with 5 or more Auto apps
# pending where Got it is tapped mid-sweep and the progress notification keeps counting, and (NWP-20261218-16) a lynx
# sign-in where Stop is tapped mid-sweep: the card says "Stopping after <app>…", then "Stopped. ..." and closes, and
# (NWP-20261223-14) a long install paused from the card, then the card reopened from the notification, both buttons
# inert with "Pausing after <app>…", and a paused card stopped with its Stop, and (NWP-20261230-26) a user-build
# sign-in with 5 or more Auto apps, the second or later on that phone, that shows the range on the card from the start and
# ends inside it, and "Taking longer than usual" on an overrun (NWP-20270107-08).
#
#   bash test-landing-line-java.sh              # the cases and the pins
#   bash test-landing-line-java.sh --mutate     # ... plus mutants that must each CONVICT the suite
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$HERE/src/com/nowhere/chooser"
MUTATE=0
for a in "$@"; do
  if [ "$a" = "--mutate" ]; then MUTATE=1; fi
done

VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-landing-line-java: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2; trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

LL="$SRC/LandingLine.java"; US="$SRC/UnarchiveService.java"; LA="$SRC/LandingNoticeActivity.java"; AD="$SRC/AppDeps.java"
PA="$SRC/ProfileActivity.java"; MF="$HERE/AndroidManifest.xml"; CASES="$HERE/tests/landing-line/LandingLineCases.java"
# NWP-20261230-26: SweepEstimate.java and its cases. SEF is the copy cases() compiles; a mutant sets its own.
SE="$SRC/SweepEstimate.java"; SECASES="$HERE/tests/landing-line/SweepEstimateCases.java"; SEF="$SE"
export LL_SRCDIR="$SRC"
for f in "$CASES" "$SECASES" "$US" "$MF" "$PA" "$AD"; do
  if [ ! -f "$f" ]; then echo "test-landing-line-java: FAIL -- $f is missing"; exit 2; fi
done

# NWP-20261227-30: core/agent/landing_card.go's landingCardCodes, in order, space-joined. LandingLineCases C9 compares
# LandingLine.CARD_CODES with it; an array that is not read passes nothing, and C9 fails.
GOCARD="$HERE/../agent/landing_card.go"
GOCODES=$(python3 - "$GOCARD" <<'PY'
import re, sys
try:
    s = open(sys.argv[1], encoding='utf-8').read()
except OSError:
    sys.exit(0)
m = re.search(r'var landingCardCodes = \[\.\.\.\]string\{(.*?)\n\}', s, re.S)
if m:
    print(' '.join(re.findall(r'"([^"]*)"', m.group(1))))
PY
)

# NWP-20261218-16: the stopping cases, generated inside $W and compiled with LandingLine.java next to LandingLineCases.
STOPDIR=$(mktemp -d -p "$W") || exit 2
STOPCASES="$STOPDIR/LandingStoppingCases.java"
cat >"$STOPCASES" <<'JAVA'
package com.nowhere.chooser;

/** NWP-20261218-16: the card's stopping line, from a Stop tap until the sweep stops (test-landing-line-java.sh). */
public class LandingStoppingCases {
    static int fails = 0;

    static void eq(String what, String got, String want) {
        boolean same = want == null ? got == null : want.equals(got);
        if (same) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": got " + (got == null ? "null" : "\"" + got + "\"")
                + ", want " + (want == null ? "null" : "\"" + want + "\""));
    }

    static void is(String what, boolean got, boolean want) {
        if (got == want) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": got " + got + ", want " + want);
    }

    public static void main(String[] a) {
        String[] rows = {"p.one", "p.two", "p.three"};

        // S1 an app in flight: the line names it, as the card shows it.
        long s1 = LandingLine.Sweep.begin(rows);
        LandingLine.Sweep.started(s1, "p.two");
        eq("S1 no stopping line before the tap", LandingLine.Sweep.stoppingLine(s1), null);
        is("S1 the tap is recorded", LandingLine.Sweep.requestStop(s1, "Two Maps"), true);
        eq("S1 the line names the app in flight", LandingLine.Sweep.stoppingLine(s1), "Stopping after Two Maps…");
        eq("S1 stoppingLine words", LandingLine.stoppingLine("Two Maps"), "Stopping after Two Maps…");

        // S4 the app's outcome ends its row's installing state; the line keeps the name until the sweep stops.
        LandingLine.Sweep.outcome(s1, "p.two", true);
        eq("S4 the name outlives the app's outcome", LandingLine.Sweep.stoppingLine(s1), "Stopping after Two Maps…");

        // S5 the tap does not end the sweep: the card stays up until the service stops it.
        is("S5 the tap does not end the sweep", LandingLine.Sweep.done(s1), false);
        is("S5 the tap is not the stop", LandingLine.Sweep.stopped(s1), false);

        // S3 the close: STOPPED_LINE replaces the stopping line, and the sweep reads ended, so the card closes.
        LandingLine.Sweep.stop(s1);
        eq("S3 the close clears the stopping line", LandingLine.Sweep.stoppingLine(s1), null);
        is("S3 the close reads stopped", LandingLine.Sweep.stopped(s1), true);
        eq("S3 the card's line at the close is STOPPED_LINE", LandingLine.heldLine(false, true, 1, 3),
                "Stopped. The rest install when you tap them.");
        is("S5 the close ends the sweep, so the card closes", LandingLine.Sweep.done(s1), true);

        // S2 no app in flight.
        long s2 = LandingLine.Sweep.begin(rows);
        is("S2 the tap is recorded", LandingLine.Sweep.requestStop(s2, null), true);
        eq("S2 no app in flight: Stopping…", LandingLine.Sweep.stoppingLine(s2), "Stopping…");
        eq("S2 an empty name: Stopping…", LandingLine.stoppingLine(""), "Stopping…");
        eq("S2 the STOPPING word", LandingLine.STOPPING, "Stopping…");

        // S6 a pass that finished every app ends the card: the line goes. A dropped card has none either.
        LandingLine.Sweep.end(s2);
        eq("S6 a normal end clears the stopping line", LandingLine.Sweep.stoppingLine(s2), null);
        long s6 = LandingLine.Sweep.beginWaiting(rows);
        LandingLine.Sweep.go(s6);
        LandingLine.Sweep.requestStop(s6, "One");
        LandingLine.Sweep.drop(s6);
        eq("S6 a drop clears the stopping line", LandingLine.Sweep.stoppingLine(s6), null);

        // S7 the guards: nothing is recorded for id 0, another sweep, an ended, a waiting or a paused sweep.
        long s7 = LandingLine.Sweep.begin(rows);
        is("S7 id 0 records nothing", LandingLine.Sweep.requestStop(0, "One"), false);
        is("S7 another sweep records nothing", LandingLine.Sweep.requestStop(s7 + 1, "One"), false);
        eq("S7 the recorded sweep has no line", LandingLine.Sweep.stoppingLine(s7), null);
        eq("S7 id 0 reads no line", LandingLine.Sweep.stoppingLine(0), null);
        LandingLine.Sweep.end(s7);
        is("S7 an ended sweep records nothing", LandingLine.Sweep.requestStop(s7, "One"), false);
        eq("S7 an ended sweep has no line", LandingLine.Sweep.stoppingLine(s7), null);
        long s7w = LandingLine.Sweep.beginWaiting(rows);
        is("S7 a waiting sweep records nothing", LandingLine.Sweep.requestStop(s7w, "One"), false);
        eq("S7 a waiting sweep has no line", LandingLine.Sweep.stoppingLine(s7w), null);
        long s7p = LandingLine.Sweep.begin(rows);
        LandingLine.Sweep.pause(s7p);
        is("S7 a paused sweep records nothing", LandingLine.Sweep.requestStop(s7p, "One"), false);
        eq("S7 a paused sweep has no line", LandingLine.Sweep.stoppingLine(s7p), null);

        // S8 nothing carries over: a new begin, a pause and a resume forget the tap.
        long s8 = LandingLine.Sweep.begin(rows);
        LandingLine.Sweep.requestStop(s8, "One");
        long s8n = LandingLine.Sweep.begin(rows);
        eq("S8 a new sweep has no stopping line", LandingLine.Sweep.stoppingLine(s8n), null);
        LandingLine.Sweep.requestStop(s8n, "One");
        LandingLine.Sweep.pause(s8n);
        eq("S8 a pause clears the stopping line", LandingLine.Sweep.stoppingLine(s8n), null);
        long s8r = LandingLine.Sweep.begin(rows);
        LandingLine.Sweep.requestStop(s8r, "One");
        LandingLine.Sweep.resume(s8r);
        eq("S8 a resume clears the stopping line", LandingLine.Sweep.stoppingLine(s8r), null);

        // S9 another sweep's id reads no line while the recorded sweep is stopping.
        long s9 = LandingLine.Sweep.begin(rows);
        LandingLine.Sweep.requestStop(s9, "One");
        eq("S9 another sweep reads no line", LandingLine.Sweep.stoppingLine(s9 + 1), null);

        System.out.println(fails == 0 ? "ok S1-S9 the stopping line" : "FAIL " + fails + " stopping case(s)");
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

# NWP-20261227-30 (RF-001): landingCardNote RUN against the real DaemonSocket.java over a stub LocalSocket, generated
# inside $W. The method and procSecs are lifted from UnarchiveService.java as written. N1 a prompt reply: the request
# bytes; N2 a connect that never returns: back by NOTE_CAP_MS (DaemonSocket.connect alone waits 8 s); N3 a slow
# connect then a slow reply, 1.5 s each: back by NOTE_CAP_MS; N4 a refused connect: no throw; N5 procSecs clamps.
NOTEDIR=$(mktemp -d -p "$W") || exit 2
mkdir -p "$NOTEDIR/android/net" "$NOTEDIR/android/util" "$NOTEDIR/android/os" || exit 2
cat >"$NOTEDIR/android/net/LocalSocketAddress.java" <<'JAVA'
package android.net;

public class LocalSocketAddress {
    public enum Namespace { ABSTRACT, RESERVED, FILESYSTEM }
    public LocalSocketAddress(String name, Namespace namespace) {}
}
JAVA
cat >"$NOTEDIR/android/net/LocalSocket.java" <<'JAVA'
package android.net;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.SocketTimeoutException;
import java.util.concurrent.CountDownLatch;

/** Test stub: connect() as {@link #mode} says; the reply "OK\n" comes {@link #replyMs} after the first read, or
 *  SocketTimeoutException at the read timeout, as a real socket does. {@link #sent} holds the last request. */
public class LocalSocket {
    public enum Mode { INSTANT, BLOCK, LATE, THROW }
    public static volatile Mode mode = Mode.INSTANT;
    public static volatile long connectMs;
    public static volatile long replyMs;
    public static volatile String sent = "";
    public static final CountDownLatch NEVER = new CountDownLatch(1);

    private volatile int soMs;
    private final ByteArrayOutputStream out = new ByteArrayOutputStream();

    static void sleep(long ms) {
        long end = System.nanoTime() + ms * 1_000_000L;
        for (long left; (left = end - System.nanoTime()) > 0; ) {
            try { Thread.sleep(Math.max(1L, left / 1_000_000L)); } catch (InterruptedException ignore) {}
        }
    }

    public void connect(LocalSocketAddress a) throws IOException {
        switch (mode) {
            case BLOCK:
                for (;;) { try { NEVER.await(); return; } catch (InterruptedException ignore) {} }
            case LATE: sleep(connectMs); return;
            case THROW: throw new IOException("connect refused");
            default: return;
        }
    }

    public void setSoTimeout(int ms) { soMs = ms; }

    public OutputStream getOutputStream() {
        return new OutputStream() {
            @Override public void write(int b) { out.write(b); }
            @Override public void flush() { sent = out.toString(java.nio.charset.StandardCharsets.UTF_8); }
        };
    }

    public InputStream getInputStream() {
        final byte[] reply = "OK\n".getBytes(java.nio.charset.StandardCharsets.UTF_8);
        return new InputStream() {
            int at = 0;
            @Override public int read() throws IOException {
                if (at == 0) {
                    if (soMs > 0 && replyMs > soMs) { sleep(soMs); throw new SocketTimeoutException("read timed out"); }
                    sleep(replyMs);
                }
                return at < reply.length ? reply[at++] : -1;
            }
            @Override public int available() { return at == 0 ? 0 : reply.length - at; }
        };
    }

    public void close() {}
}
JAVA
cat >"$NOTEDIR/android/util/Log.java" <<'JAVA'
package android.util;

public final class Log {
    public static int w(String t, String m) { return 0; }
    public static int e(String t, String m) { return 0; }
}
JAVA
cat >"$NOTEDIR/android/os/SystemClock.java" <<'JAVA'
package android.os;

public final class SystemClock {
    public static volatile long now = 100_000L;
    public static long elapsedRealtime() { return now; }
}
JAVA
cat >"$NOTEDIR/android/os/Process.java" <<'JAVA'
package android.os;

public final class Process {
    public static volatile long start = 40_000L;
    public static long getStartElapsedRealtime() { return start; }
}
JAVA
cat >"$NOTEDIR/LandingNoteCases.java" <<'JAVA'
package com.nowhere.chooser;

import android.net.LocalSocket;

/** NWP-20261227-30 (RF-001): landingCardNote's wait, run (test-landing-line-java.sh). Each call runs on a watched
 *  daemon thread, so a note that never returns fails its case instead of hanging the suite. */
public class LandingNoteCases {
    static int fails = 0;
    static final long SLACK_MS = 600L;

    static void ok(String what, boolean good, String detail) {
        if (good) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": " + detail);
    }

    /** Runs one note; returns the ms the caller was held, or -1 when it was still held at the watch's end. */
    static long held(String code, int rows) {
        final Throwable[] thrown = {null};
        Thread t = new Thread(() -> {
            try { LandingNoteHost.landingCardNote(code, rows); } catch (Throwable e) { thrown[0] = e; }
        }, "landing-note-case");
        t.setDaemon(true);
        long t0 = System.nanoTime();
        t.start();
        try { t.join(LandingLine.NOTE_CAP_MS + 3_000L); } catch (InterruptedException e) { return -1; }
        if (t.isAlive()) return -1;
        if (thrown[0] != null) { fails++; System.out.println("FAIL " + code + " threw " + thrown[0]); }
        return (System.nanoTime() - t0) / 1_000_000L;
    }

    static void bounded(String what, long ms) {
        long cap = LandingLine.NOTE_CAP_MS + SLACK_MS;
        ok(what, ms >= 0 && ms <= cap, ms < 0 ? "still held after " + (LandingLine.NOTE_CAP_MS + 3_000L) + " ms"
                : "held " + ms + " ms; the cap is " + LandingLine.NOTE_CAP_MS + " ms (+" + SLACK_MS + " ms slack)");
    }

    public static void main(String[] a) {
        ok("N0 NOTE_CAP_MS is 2000", LandingLine.NOTE_CAP_MS == 2_000L, "it is " + LandingLine.NOTE_CAP_MS);

        LocalSocket.mode = LocalSocket.Mode.INSTANT; LocalSocket.replyMs = 0;
        long n1 = held("held", 3);
        ok("N1 a prompt reply returns at once", n1 >= 0 && n1 < 1_000L, "held " + n1 + " ms");
        ok("N1 the request is LANDING-CARD, the code, the rows and the seconds",
                "LANDING-CARD\nheld 3 60\n".equals(LocalSocket.sent), "sent \"" + LocalSocket.sent + "\"");

        LocalSocket.mode = LocalSocket.Mode.BLOCK;
        bounded("N2 a connect that never returns holds the caller at most NOTE_CAP_MS", held("started", 4));

        LocalSocket.mode = LocalSocket.Mode.LATE; LocalSocket.connectMs = 1_500L; LocalSocket.replyMs = 1_500L;
        bounded("N3 a slow connect then a slow reply hold the caller at most NOTE_CAP_MS", held("drawn", 4));

        LocalSocket.mode = LocalSocket.Mode.THROW; LocalSocket.replyMs = 0;
        long n4 = held("failed", 1);
        ok("N4 a refused connect returns, and does not throw", n4 >= 0 && n4 < 1_000L, "held " + n4 + " ms");

        LocalSocket.mode = LocalSocket.Mode.INSTANT; LocalSocket.sent = "";
        android.os.SystemClock.now = 1_000_000_000L; android.os.Process.start = 0L;
        held("resumed", 0);
        ok("N5 procSecs clamps to 86400", "LANDING-CARD\nresumed 0 86400\n".equals(LocalSocket.sent),
                "sent \"" + LocalSocket.sent + "\"");
        android.os.SystemClock.now = 1_000L; android.os.Process.start = 5_000L; LocalSocket.sent = "";
        held("resumed", 0);
        ok("N5 procSecs clamps to 0", "LANDING-CARD\nresumed 0 0\n".equals(LocalSocket.sent),
                "sent \"" + LocalSocket.sent + "\"");

        System.out.println(fails == 0 ? "ok N0-N5 the landing-card note's wait" : "FAIL " + fails + " note case(s)");
        System.exit(fails == 0 ? 0 : 1);
    }
}
JAVA

notes() { # notes <UnarchiveService.java> <LandingLine.java> [quiet]: 0 pass, 1 a case failed, 2 extract or compile
  local us=$1 ll=$2 quiet=${3:-} d out rc=0
  d=$(mktemp -d -p "$W") || return 2
  if ! python3 - "$us" "$d/LandingNoteHost.java" <<'PY'
import io, sys
s = io.open(sys.argv[1], encoding='utf-8').read()
def method(sig):
    i = s.find(sig)
    if i < 0 or s.count(sig) != 1:
        sys.exit('no one %s in UnarchiveService.java' % sig)
    j = s.index('{', i); depth = 0
    for k in range(j, len(s)):
        depth += {'{': 1, '}': -1}.get(s[k], 0)
        if depth == 0:
            return s[i:k + 1]
    sys.exit('%s has no end' % sig)
body = method('static void landingCardNote(String code, int rows) {') + '\n\n    ' + method('private static long procSecs() {')
io.open(sys.argv[2], 'w', encoding='utf-8').write(
    'package com.nowhere.chooser;\n\nfinal class LandingNoteHost {\n    ' + body + '\n}\n')
PY
  then rm -rf "$d"; return 2; fi
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$d" "$ll" "$AD" "$SRC/DaemonSocket.java" \
      "$d/LandingNoteHost.java" "$NOTEDIR/LandingNoteCases.java" "$NOTEDIR"/android/*/*.java 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$d"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$d" \
    com.nowhere.chooser.LandingNoteCases 2>&1) || rc=1
  [ -z "$quiet" ] && printf '%s\n' "$out"
  rm -rf "$d"
  return "$rc"
}

cases() { # cases <LandingLine.java> [quiet]: 0 pass, 1 a case failed, 2 did not compile
  local ll=$1 quiet=${2:-} cls out rc=0
  cls=$(mktemp -d -p "$W") || return 2
  if [ ! -f "$ll" ]; then
    [ -z "$quiet" ] && echo "FAIL $ll is missing"
    rm -rf "$cls"; return 1
  fi
  if [ ! -f "$SEF" ]; then
    [ -z "$quiet" ] && echo "FAIL $SEF is missing"
    rm -rf "$cls"; return 1
  fi
  if ! out=$("$JAVAC" -J-Djava.io.tmpdir="$W" -encoding UTF-8 -d "$cls" "$ll" "$AD" "$CASES" "$STOPCASES" "$SEF" \
      "$SECASES" 2>&1); then
    [ -z "$quiet" ] && printf '%s\n' "$out"
    rm -rf "$cls"; return 2
  fi
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -Dnowhere.landingCodes="$GOCODES" \
    -cp "$cls" com.nowhere.chooser.LandingLineCases 2>&1) || rc=$?
  [ -z "$quiet" ] && printf '%s\n' "$out"
  # NWP-20261218-16: the stopping cases; a failure here fails the run as a LandingLineCases failure does.
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.LandingStoppingCases 2>&1) || rc=1
  [ -z "$quiet" ] && printf '%s\n' "$out"
  # NWP-20261230-26: the estimate cases.
  out=$("$JAVA" -Djava.io.tmpdir="$W" -Dfile.encoding=UTF-8 -Dstdout.encoding=UTF-8 -cp "$cls" \
    com.nowhere.chooser.SweepEstimateCases 2>&1) || rc=1
  [ -z "$quiet" ] && printf '%s\n' "$out"
  rm -rf "$cls"
  [ "$rc" -eq 0 ] && return 0
  return 1
}

pins() { # pins <UnarchiveService.java> <AndroidManifest.xml> <LandingNoticeActivity.java> <ProfileActivity.java>
  #        <LandingLine.java>: 0 hold, 1 failed, 2 extract
  python3 - "$1" "$2" "$3" "$4" "$5" <<'PY'
import io, os, re, sys
us_path, mf_path, la_path, pa_path, ll_path = sys.argv[1:6]
raw = io.open(us_path, encoding='utf-8').read()

def strip(s):
    """Drop // and /* */ comments; string literals are kept."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c == '"':
            j = i + 1
            while j < n and s[j] != '"':
                j += 2 if s[j] == '\\' else 1
            out.append(s[i:j + 1]); i = j + 1
        elif s.startswith('//', i):
            j = s.find('\n', i); i = n if j < 0 else j
        elif s.startswith('/*', i):
            j = s.find('*/', i + 2); i = n if j < 0 else j + 2
        else:
            out.append(c); i += 1
    return ''.join(out)

src = strip(raw)

def block(s, at):
    """The text from the first '{' at or after index `at` to its matching '}'; (start, end) in s."""
    j = s.find('{', at)
    if j < 0:
        print("EXTRACTION FAILED: no '{' after index %d" % at); sys.exit(2)
    d = 0
    for k in range(j, len(s)):
        if s[k] == '{': d += 1
        elif s[k] == '}':
            d -= 1
            if d == 0: return j, k + 1
    print("EXTRACTION FAILED: unbalanced braces after index %d" % at); sys.exit(2)

def one(s, sig, what):
    n = s.count(sig)
    if n != 1:
        print("EXTRACTION FAILED: %r occurs %d times in %s" % (sig, n, what)); sys.exit(2)
    return s.index(sig)

bad = []

# P5 the signature and the call sites, byte for byte, in the raw file. NWP-20261201-13: sweepAutoJoined(false) twice,
# the network re-kick's and the card's Resume's.
for t, want in (('    private void sweepAuto(boolean byHand) {\n', 1), ('try { sweepAutoJoined(byHand); }', 1),
                ('try { sweepAutoJoined(false); }', 2)):
    if raw.count(t) != want:
        bad.append('(P5) %r occurs %d times in UnarchiveService.java, not %d' % (t.strip(), raw.count(t), want))
if bad:
    for b in bad: print('PIN FAILED: ' + b)
    sys.exit(1)

sa0, sa1 = block(src, one(src, 'private void sweepAuto(boolean byHand) {', 'UnarchiveService.java'))
sweep = src[sa0:sa1]

# P1 the read, the remove and the show sit after the network gate and before qEnqueue(queued)
g = one(sweep, 'if (!work.isEmpty() && !AutoSweepNet.mayFetch(', 'sweepAuto')
_, gend = block(sweep, g)
q = one(sweep, 'qEnqueue(queued);', 'sweepAuto')
for t in ('Boolean.TRUE.equals(LANDING.get())', 'LANDING.remove();', 'LandingLine.show(landing, work.size(), '):
    i = sweep.find(t)
    if i < 0 or sweep.count(t) != 1 or not (gend <= i < q):
        bad.append('(P1) %r is not in sweepAuto once, after the mayFetch block and before qEnqueue(queued)' % t)
if not (sweep.find('LANDING.get()') < sweep.find('LANDING.remove();') < sweep.find('LandingLine.show(')):
    bad.append('(P1) sweepAuto does not read LANDING, remove it, then ask LandingLine.show, in that order')

# P2 the stamp before the start, both in one try whose catch (Throwable) logs
wr = sweep.find('StoreInstaller.writeAtomic(stamp, serial);')
st = sweep.find('startActivity(')
if wr < 0 or st < 0 or sweep.count('startActivity(') != 1 or not (wr < st):
    bad.append('(P2) the stamp is not written (StoreInstaller.writeAtomic(stamp, serial)) before the one startActivity')
else:
    stmt = sweep[st:sweep.find(';', st)]
    if 'LandingNoticeActivity.class' not in stmt or 'Intent.FLAG_ACTIVITY_NEW_TASK' not in stmt \
            or 'LandingNoticeActivity.EXTRA_COUNT, cardRows.length' not in stmt:
        bad.append('(P2) startActivity does not start LandingNoticeActivity with FLAG_ACTIVITY_NEW_TASK and the count')
    if 'LandingNoticeActivity.EXTRA_PKGS, cardRows' not in stmt:
        bad.append('(P2) startActivity does not give LandingNoticeActivity EXTRA_PKGS from cardRows')
    cr = sweep.find('String[] cardRows = LandingLine.cardPkgs(work, ')
    bg = sweep.find('card = LandingLine.Sweep.begin(cardRows);')
    if sweep.count('String[] cardRows = LandingLine.cardPkgs(') != 1 or not (wr < cr < bg):
        bad.append('(P2) cardRows is not built once (LandingLine.cardPkgs) between the stamp and begin')
    if sweep.count('LandingLine.Sweep.begin(') != 1 or not (wr < bg < st) or 'long card = 0;' not in sweep:
        bad.append('(P2) the card sweep is not begun once (card = LandingLine.Sweep.begin(cardRows)) between the stamp '
                   'and the start, from long card = 0')
    if 'LandingNoticeActivity.EXTRA_SWEEP, card' not in stmt:
        bad.append('(P2) startActivity does not give LandingNoticeActivity its sweep id (EXTRA_SWEEP, card)')
    ls = sweep.find('LandingLine.show(')
    tr = sweep.rfind('try {', 0, ls)
    if tr < 0 or tr < gend:
        bad.append('(P2) LandingLine.show is not inside a try after the mayFetch block')
    else:
        t0, t1 = block(sweep, tr)
        if not (t0 < wr < t1 and t0 < st < t1) or not re.match(r'\s*catch \(Throwable \w+\) \{\s*android\.util\.Log\.w\(',
                                                               sweep[t1:]):
            bad.append('(P2) the stamp write and the start are not in one try whose catch (Throwable) logs')

# P3 the one LANDING.set, on the switch-landing path. NWP-20261126-04: sweepAutoJoined sets it again for each pass from
# the start's own landing bit, so its body is left out of the count.
j0, j1 = block(src, one(src, 'private void sweepAutoJoined(boolean byHand) {', 'UnarchiveService.java'))
outj = src[:j0] + src[j1:]
if outj.count('LANDING.set(') != 1 or outj.count('LANDING.set(!byHand);') != 1:
    bad.append('(P3) outside sweepAutoJoined, LANDING.set( occurs %d times and LANDING.set(!byHand); %d times; want each once'
               % (outj.count('LANDING.set('), outj.count('LANDING.set(!byHand);')))
nr = one(src, 'if (netRekick) {', 'UnarchiveService.java')
n0, n1 = block(src, nr)
ls_ = src.find('LANDING.set(!byHand);')
snap = src.find('StoreInstaller.snapshotAppSeen(', n1)
call = src.find('try { sweepAutoJoined(byHand); }')
nb = src[n0:n1]
if 'return;' not in nb:
    bad.append('(P3) the netRekick block has no return;')
# NWP-20261201-13: only the card's Resume block (it returns, and sets no LANDING) may sit between.
between = n1
if src[n1:ls_].lstrip().startswith('if (resumeSweep) {'):
    rb0, between = block(src, src.index('if (resumeSweep) {', n1))
    if 'return;' not in src[rb0:between] or 'LANDING.' in src[rb0:between]:
        bad.append('(P3) the resumeSweep block does not return, or touches LANDING')
if not (n1 <= ls_ < snap < call) or src[between:ls_].strip() != '':
    bad.append('(P3) LANDING.set(!byHand); is not the first statement after the netRekick block, before the presence '
               'snapshot and try { sweepAutoJoined(byHand); }')

# P4 the network re-kick sets nothing
if 'LANDING' in nb:
    bad.append('(P4) the netRekick block touches LANDING')

# P7 the stamp file and the serial
if sweep.count('new File(getNoBackupFilesDir(), "landing-line-shown")') != 1:
    bad.append('(P7) the stamp is not new File(getNoBackupFilesDir(), "landing-line-shown") in sweepAuto')
if 'readLandingStamp(stamp)' not in sweep or 'landingSerial()' not in sweep:
    bad.append('(P7) sweepAuto does not give LandingLine.show readLandingStamp(stamp) and landingSerial()')
if 'private static final ThreadLocal<Boolean> LANDING = new ThreadLocal<>();' not in src:
    bad.append('(P7) the LANDING field is not a private static final ThreadLocal<Boolean>')
s0, s1 = block(src, one(src, 'private String landingSerial() {', 'UnarchiveService.java'))
ser = src[s0:s1]
if 'getSerialNumberForUser(android.os.Process.myUserHandle())' not in ser or not re.search(r'< 0 \? null', ser) \
        or not re.search(r'catch \(Throwable \w+\) \{[^}]*return null;', ser):
    bad.append('(P7) landingSerial does not read getSerialNumberForUser(Process.myUserHandle()), negative or a throw null')

# P6 the manifest entry
mf = re.sub(r'<!--.*?-->', '', io.open(mf_path, encoding='utf-8').read(), flags=re.S)
acts = re.findall(r'<activity\s[^>]*android:name="\.LandingNoticeActivity"[^>]*>', mf)
if len(acts) != 1:
    bad.append('(P6) the manifest declares .LandingNoticeActivity %d times, not once' % len(acts))
elif 'android:exported="false"' not in acts[0] or 'android:excludeFromRecents="true"' not in acts[0]:
    bad.append('(P6) .LandingNoticeActivity is not exported="false" and excludeFromRecents="true"')

# P9 one ACTION_APP per outcome: after the SweepOutcome round trip, never in the RETRY arm, package-local, in a try
loop = sweep[one(sweep, 'for (int i = 0; i < work.size(); i++) {', 'sweepAuto'):]
lo0, lo1 = block(loop, 0)
loop = loop[lo0:lo1]
bc = 'sendBroadcast(new Intent(LandingNoticeActivity.ACTION_APP)'
if sweep.count(bc) != 1 or loop.count(bc) != 1:
    bad.append('(P9) %r occurs %d times in sweepAuto and %d in its work loop; want once in the loop'
               % (bc, sweep.count(bc), loop.count(bc)))
else:
    b9 = loop.index(bc)
    st9 = loop[b9:loop.find(';', b9)]
    for t in ('.setPackage(getPackageName())', 'LandingNoticeActivity.EXTRA_PKG, pkg', 'LandingNoticeActivity.EXTRA_OK, ok'):
        if t not in st9:
            bad.append('(P9) the ACTION_APP broadcast does not carry %s' % t)
    rt = loop.find('if (req != null) DaemonSocket.roundTrip(req, 5000);')
    if rt < 0 or not rt < b9:
        bad.append('(P9) the ACTION_APP broadcast does not come after the SweepOutcome.request round trip')
    r0, r1 = block(loop, one(loop, 'if (step == SweepBusy.Step.RETRY) {', 'the work loop'))
    if r0 < b9 < r1:
        bad.append('(P9) the ACTION_APP broadcast is inside the SweepBusy RETRY arm')
    tr9 = loop.rfind('try {', 0, b9)
    if tr9 < 0:
        bad.append('(P9) the ACTION_APP broadcast is not in a try')
    else:
        t90, t91 = block(loop, tr9)
        if not (t90 < b9 < t91) or loop[t90 + 1:b9].strip() != '' or not re.match(
                r'\s*catch \(Throwable \w+\) \{ android\.util\.Log\.w\(', loop[t91:]):
            bad.append('(P9) the ACTION_APP broadcast is not alone in a try whose catch (Throwable) logs')
        rc9 = 'LandingLine.Sweep.outcome(card, pkg, ok);'
        if sweep.count(rc9) != 1 or loop.count(rc9) != 1 or not (rt < loop.find(rc9) < tr9) \
                or loop[loop.find(rc9) + len(rc9):tr9].strip() != '':
            bad.append('(P9) %s is not in the work loop once, after the round trip and just before the broadcast try' % rc9)
    sd9 = 'sendBroadcast(new Intent(ACTION_SWEEP_DONE)'
    en9 = 'LandingLine.Sweep.end(card);'
    if sweep.count(en9) != 1 or sweep.count(sd9) != 1 or not (0 <= sweep.find(en9) < sweep.find(sd9)) \
            or not re.fullmatch(r'\s*try \{ ', sweep[sweep.find(en9) + len(en9):sweep.find(sd9)]):
        bad.append('(P9) %s is not recorded once, just before the ACTION_SWEEP_DONE broadcast' % en9)

# P8 the card
if not os.path.isfile(la_path):
    bad.append('(P8) LandingNoticeActivity.java is missing')
else:
    la = strip(io.open(la_path, encoding='utf-8').read())
    sl = 'getWindow().setLayout(LandingLine.widthPx('
    if la.count(sl) != 1 or la.find('setContentView(') < 0 or not la.find('setContentView(') < la.find(sl):
        bad.append('(P8) LandingNoticeActivity does not call %s once, after setContentView' % sl)
    for t in ('LandingLine.TITLE', 'LandingLine.GOT_IT', 'LandingLine.KEEP', 'LandingLine.headline(', 'LandingLine.rows(',
              'LandingLine.moreCount(', 'LandingLine.more(', 'getStringArrayExtra(EXTRA_PKGS)'):
        if t not in la:
            bad.append('(P8) LandingNoticeActivity does not use %s' % t)
    if 'gotIt.setOnClickListener(v -> finish());' not in la:
        bad.append('(P8) the GOT_IT button does not finish the card')
    # The bar is built only in the from-5 arm: the one `new ProgressBar(` is inside the else of if (!LandingLine.big(
    if la.count('if (!LandingLine.big(') != 1:
        bad.append('(P8) if (!LandingLine.big( occurs %d times, not once' % la.count('if (!LandingLine.big('))
    else:
        a8 = la.index('if (!LandingLine.big(')
        _, i1 = block(la, a8)
        rest = la[i1:]
        if not rest.lstrip().startswith('else'):
            bad.append('(P8) the LandingLine.big if has no else arm')
        else:
            e0, e1 = block(la, i1 + rest.index('else'))
            k = la.find('new ProgressBar(')
            if la.count('new ProgressBar(') != 1 or not (e0 < k < e1):
                bad.append('(P8) new ProgressBar( occurs %d times, or not inside the else arm of if (!LandingLine.big('
                           % la.count('new ProgressBar('))
    if len(re.findall(r'(?<!un)registerReceiver\(', la)) != 1 or 'Context.RECEIVER_NOT_EXPORTED' not in la \
            or 'new IntentFilter(ACTION_APP)' not in la or 'f.addAction(UnarchiveService.ACTION_SWEEP_DONE);' not in la:
        bad.append('(P8) the card does not register one RECEIVER_NOT_EXPORTED receiver for ACTION_APP and ACTION_SWEEP_DONE')
    od = la.find('protected void onDestroy() {')
    if od < 0:
        bad.append('(P8) the card has no onDestroy')
    else:
        d0, d1 = block(la, od)
        if 'unregisterReceiver(receiver)' not in la[d0:d1]:
            bad.append('(P8) onDestroy does not unregister the receiver')
    cs = la.find('private void closeSoon() {')
    sy8 = la.find('private void sync() {')
    if cs < 0 or sy8 < 0 or la.count('private void sync() {') != 1:
        bad.append('(P8) the card has no closeSoon() or no one sync()')
    else:
        c0, c1 = block(la, cs)
        y0, y1 = block(la, sy8)
        yb = la[y0:y1]
        if 'postDelayed(this::finish, LandingLine.CLOSE_AFTER_MS);' not in la[c0:c1] \
                or 'if (LandingLine.Sweep.done(sweep)) closeSoon();' not in yb:
            bad.append('(P8) sync() does not finish the card CLOSE_AFTER_MS after its sweep ended (closeSoon)')
        if 'LandingLine.Sweep.landed(sweep)' not in yb or 'landed = l;' not in yb:
            bad.append('(P8) sync() does not take the landed flags from LandingLine.Sweep.landed(sweep)')
    # RF-002: the receiver re-reads the record on both actions; onCreate registers it FIRST and reads the record AFTER
    if not re.search(r'if \(ACTION_APP\.equals\(a\) \|\| ACTION_STARTED\.equals\(a\) \|\| UnarchiveService\.ACTION_SWEEP_DONE\.equals\(a\)\) sync\(\);', la):
        bad.append('(P8) the receiver does not call sync() on ACTION_APP, ACTION_STARTED and ACTION_SWEEP_DONE')
    if 'sweep = getIntent().getLongExtra(EXTRA_SWEEP, 0L);' not in la:
        bad.append('(P8) the card does not read its sweep id (EXTRA_SWEEP)')
    oc = la.find('protected void onCreate(Bundle b) {')
    if oc < 0:
        bad.append('(P8) the card has no onCreate')
    else:
        o0, o1 = block(la, oc)
        ob = la[o0:o1]
        rr = ob.find('registerReceiver(receiver, f, Context.RECEIVER_NOT_EXPORTED);')
        if rr < 0 or not re.fullmatch(r'registerReceiver\(receiver, f, Context\.RECEIVER_NOT_EXPORTED\);\s*sync\(\);\s*\}',
                                      ob[rr:]):
            bad.append('(P8) onCreate does not end by registering the receiver, then sync()')
        # NWP-20261211-20: the reopen arm reads which sweep is current and its rows before the receiver; those are fixed
        # for the sweep and are no outcome, so each is allowed once, by its exact text. Every outcome is read by sync().
        pre = ob[:max(rr, 0)]
        for allowed in ('LandingLine.reopen(LandingLine.Sweep.current(), up)', 'LandingLine.Sweep.pkgs(open)'):
            if pre.count(allowed) == 1:
                pre = pre.replace(allowed, '')
        if 'LandingLine.Sweep.' in pre:
            bad.append('(P8) onCreate reads LandingLine.Sweep before it registers the receiver')
    # RF-001: the rows and the count follow landed only; a failed app is not landed
    if 'LandingLine.rows(pkgs, landed, installing, lastLanded)' not in la \
            or 'LandingLine.moreCount(pkgs, landed, installing, lastLanded)' not in la \
            or re.search(r'\bsettled\b', la):
        bad.append('(P8) render() does not give LandingLine.rows and moreCount the landed flags (or keeps a settled set)')
    if re.search(r'ScrollView|LockTask', la):
        bad.append('(P8) LandingNoticeActivity scrolls or holds a lock task')
    # P16 (NWP-20261201-32): a tap outside leaves the card up; the dialog theme's default finishes it. Back still closes it.
    if oc >= 0:
        ot = 'setFinishOnTouchOutside(false);'
        s15, c15, f15 = ob.find('super.onCreate(b);'), ob.find(ot), ob.find('finish();')
        if ob.count(ot) != 1 or not 0 <= s15 < c15 < f15:
            bad.append('(P16) onCreate does not hold one %s after super.onCreate(b); and before the first finish();' % ot)
    if re.search(r'setFinishOnTouchOutside\(true\)|onBackPressed|getOnBackInvokedDispatcher|onTouchEvent'
                 r'|ACTION_OUTSIDE|FLAG_WATCH_OUTSIDE_TOUCH', la):
        bad.append('(P16) the card has a path that finishes on an outside touch, or it swallows Back')
    if 'GradientDrawable' not in la or 'setCornerRadius(' not in la:
        bad.append('(P8) the card is not a rounded GradientDrawable')
    if 'getArchivedPackage(' not in la:
        bad.append('(P8) the card does not read the archived placeholder label')
    if 'GatePalette.forLook(' not in la or 'Theme_Material_Light_Dialog_NoActionBar' not in la:
        bad.append('(P8) LandingNoticeActivity does not take the gate look as MaterializingActivity does')

    # P10 the "+<n> more" row opens Your apps, then finishes
    mr = la.find('moreRow.setOnClickListener(')
    if mr < 0:
        bad.append('(P10) the more row has no click listener')
    else:
        m0, m1 = block(la, mr)
        body = la[m0:m1]
        sa = body.find('startActivity(')
        stmt = body[sa:body.find(';', sa)] if sa >= 0 else ''
        if body.count('startActivity(') != 1 or 'new Intent(this, ProfileActivity.class)' not in stmt \
                or '.putExtra(LandingLine.EXTRA_OPEN, LandingLine.OPEN_YOUR_APPS)' not in stmt \
                or 'Intent.FLAG_ACTIVITY_NEW_TASK' not in stmt:
            bad.append('(P10) the more row does not start ProfileActivity with EXTRA_OPEN = OPEN_YOUR_APPS and NEW_TASK')
        elif body.find('finish();', sa) < 0:
            bad.append('(P10) the more row does not finish the card after it opens Your apps')
    if 'moreRow.setText(LandingLine.more(' not in la:
        bad.append('(P10) the more row does not show LandingLine.more')

    # P23 (NWP-20261216-12) every construction of the "+<n> more" row turns off its default focus highlight before the
    # row joins the card: the card opens outside touch mode, so the first focusable view drew a gray band until the
    # first app landed. P24: the row stays focusable for a keyboard and TalkBack (its click listener is P10's).
    hl = 'moreRow.setDefaultFocusHighlightEnabled(false);'
    built = [m.start() for m in re.finditer(r'moreRow\s*=\s*new TextView\(', la)]
    if not built:
        bad.append('(P23) the card never builds the more row')
    for at in built:
        add = la.find('card.addView(moreRow);', at)
        nxt = la.find('moreRow = new TextView(', at + 1)
        end = add if add >= 0 else len(la)
        if nxt >= 0: end = min(end, nxt)
        if la[at:end].count(hl) != 1 or add < 0:
            bad.append('(P23) a more row is not given %s once, before card.addView(moreRow);' % hl)
    if re.search(r'moreRow\.setDefaultFocusHighlightEnabled\((?!false\))', la):
        bad.append('(P23) the more row turns its default focus highlight on')
    if re.search(r'moreRow\.setFocusable\(\s*(false|View\.NOT_FOCUSABLE)\s*\)', la):
        bad.append('(P24) the more row is made non-focusable')

# P11 ProfileActivity honours the extra once, from the first menu and from onNewIntent
if not os.path.isfile(pa_path):
    bad.append('(P11) ProfileActivity.java is missing')
else:
    pa = strip(io.open(pa_path, encoding='utf-8').read())
    h = pa.find('private void openYourAppsIfAsked() {')
    if h < 0 or pa.count('private void openYourAppsIfAsked() {') != 1:
        bad.append('(P11) ProfileActivity has no one openYourAppsIfAsked()')
    else:
        h0, h1 = block(pa, h)
        hb = pa[h0:h1]
        rx, sy = hb.find('removeExtra(LandingLine.EXTRA_OPEN)'), hb.find('showYourApps();')
        if 'LandingLine.OPEN_YOUR_APPS.equals(' not in hb or 'getStringExtra(LandingLine.EXTRA_OPEN)' not in hb \
                or rx < 0 or sy < 0 or not rx < sy:
            bad.append('(P11) openYourAppsIfAsked does not check EXTRA_OPEN = OPEN_YOUR_APPS, remove it, then showYourApps()')
        pr0, pr1 = block(pa, one(pa, 'private void probeSession() {', 'ProfileActivity.java'))
        pb = pa[pr0:pr1]
        ck = pb.find('sessionType = "CHECKING";')
        if ck < 0 or pb.find('openYourAppsIfAsked();', ck) < 0 or pb.count('openYourAppsIfAsked();') != 1:
            bad.append('(P11) probeSession does not call openYourAppsIfAsked() once, after the first menu is drawn')
        else:
            sc = pb.find('showConfirm();', ck)
            if not (0 <= sc < pb.find('openYourAppsIfAsked();', ck)):
                bad.append('(P11) probeSession calls openYourAppsIfAsked() before showConfirm()')
        ni0, ni1 = block(pa, one(pa, 'protected void onNewIntent(Intent intent) {', 'ProfileActivity.java'))
        nb_ = pa[ni0:ni1]
        ag = nb_.find('if (AutoLogoffGate.honoured(')
        if ag < 0:
            bad.append('(P11) onNewIntent has no AutoLogoffGate block')
        else:
            _, ag1 = block(nb_, ag)
            if nb_.count('openYourAppsIfAsked();') != 1 or nb_.find('openYourAppsIfAsked();') < ag1:
                bad.append('(P11) onNewIntent does not call openYourAppsIfAsked() once, after the AutoLogoffGate block')

# P12 a dep's tick: after the abort and before qFinish in the dep loop, first in both pendingDeps branches that find code
ml0, ml1 = block(src, one(src, 'private boolean materializeLocked(String pkg, boolean quiet) {', 'UnarchiveService.java'))
ml = src[ml0:ml1]
dl0, dl1 = block(ml, one(ml, 'for (String dep : deps) {', 'materializeLocked'))
dl = ml[dl0:dl1]
tk = 'cardDepLanded(dep);'
_, ab1 = block(dl, one(dl, 'if (!dok) {', 'the dep loop'))
if dl.count(tk) != 1 or not re.match(r'\s*cardDepLanded\(dep\);\s*qFinish\(dep\);', dl[ab1:]):
    bad.append('(P12) the dep loop does not call %s once, after the if (!dok) block and just before qFinish(dep);' % tk)
pd0, pd1 = block(src, one(src, 'private java.util.List<String> pendingDeps(', 'UnarchiveService.java'))
pd = src[pd0:pd1]
for arm in ('AUTO_WHOLE', 'AUTO_RESTORE_ONLY'):
    a0, a1 = block(pd, one(pd, 'if (action == %s) {' % arm, 'pendingDeps'))
    if not pd[a0 + 1:a1].lstrip().startswith(tk) or pd[a0:a1].count(tk) != 1 or 'continue;' not in pd[a0:a1]:
        bad.append('(P12) the pendingDeps %s branch does not start with %s' % (arm, tk))
if pd.count(tk) != 2:
    bad.append('(P12) pendingDeps calls %s %d times, not twice' % (tk, pd.count(tk)))
h0, h1 = block(src, one(src, 'private void cardDepLanded(String dep) {', 'UnarchiveService.java'))
hl = src[h0:h1]
rec = hl.find('if (!LandingLine.Sweep.depLanded(dep)) return;')
snd = hl.find('sendBroadcast(new Intent(LandingNoticeActivity.ACTION_APP)')
if rec < 0 or snd < 0 or not rec < snd or hl.count('sendBroadcast(') != 1:
    bad.append('(P12) cardDepLanded does not record in LandingLine.Sweep.depLanded first and then send one ACTION_APP')
else:
    st12 = hl[snd:hl.find(';', snd)]
    for t in ('.setPackage(getPackageName())', 'LandingNoticeActivity.EXTRA_PKG, dep', 'LandingNoticeActivity.EXTRA_OK, true'):
        if t not in st12:
            bad.append('(P12) the dep ACTION_APP broadcast does not carry %s' % t)
    tr12 = hl.find('try {')
    if tr12 < 0 or not rec < tr12 < snd or hl[tr12 + 5:snd].strip() != '':
        bad.append('(P12) the dep ACTION_APP broadcast is not alone in a try')
    else:
        _, t12 = block(hl, tr12)
        if not re.match(r'\s*catch \(Throwable \w+\) \{ android\.util\.Log\.w\(', hl[t12:]):
            bad.append('(P12) the dep ACTION_APP broadcast is not in a try whose catch (Throwable) logs')

# P13 the card names a provider: after the archived read, before the package name
if os.path.isfile(la_path):
    la13 = strip(io.open(la_path, encoding='utf-8').read())
    l0, l1 = block(la13, one(la13, 'private String label(int i) {', 'LandingNoticeActivity.java'))
    lb = la13[l0:l1]
    ga, dl13, fin = lb.find('getArchivedPackage('), lb.find('if (got == null) got = LandingLine.depLabel(pkg);'), lb.find('labels[i] = LandingLine.Sweep.keepLabel(')
    if not (0 <= ga < dl13 < fin):
        bad.append('(P13) label() does not fall to LandingLine.depLabel(pkg) after the archived read and before the package name')

# P15 a row keeps one name: sync() never touches a name, and label() stores it once, through keepLabel, after the last read
if os.path.isfile(la_path):
    la15 = strip(io.open(la_path, encoding='utf-8').read())
    y0, y1 = block(la15, one(la15, 'private void sync() {', 'LandingNoticeActivity.java'))
    if 'labels[' in la15[y0:y1]:
        bad.append('(P15) sync() touches labels[, so a landing can rename a row')
    l0, l1 = block(la15, one(la15, 'private String label(int i) {', 'LandingNoticeActivity.java'))
    lb15 = la15[l0:l1]
    dl15 = lb15.find('if (got == null) got = LandingLine.depLabel(pkg);')
    as15 = [m.start() for m in re.finditer(r'labels\[i\]\s*=(?!=)', lb15)]
    if len(as15) != 1 or not lb15.startswith('labels[i] = LandingLine.Sweep.keepLabel(sweep, i, ', as15[0]) \
            or not 0 <= dl15 < as15[0]:
        bad.append('(P15) label() does not assign labels[i] once, through LandingLine.Sweep.keepLabel, after the depLabel line')

# P14 the names and words equal ProfileActivity's, and the list reads what pendingDeps reads
ll14 = strip(io.open(ll_path, encoding='utf-8').read())
pa14 = strip(io.open(pa_path, encoding='utf-8').read()) if os.path.isfile(pa_path) else ''
for ln, pn in (('GMS', 'GMS_PKG'), ('GSF', 'GSF_PKG')):
    n1 = re.search(r'static final String %s = "([^"]*)";' % ln, ll14)
    n2 = re.search(r'static final String %s = "([^"]*)";' % pn, pa14)
    if not n1 or not n2 or n1.group(1) != n2.group(1):
        bad.append('(P14) LandingLine.%s does not equal ProfileActivity.%s' % (ln, pn))
    w1 = re.search(r'if \(%s\.equals\(pkg\)\)\s*return "([^"]*)";' % ln, ll14)
    w2 = re.search(r'if \(%s\.equals\(pkg\)\)\s*return "([^"]*)";' % pn, pa14)
    if not w1 or not w2 or w1.group(1) != w2.group(1):
        bad.append("(P14) LandingLine.depLabel's word for %s does not equal ProfileActivity.keptLabel's" % ln)
# P22 (NWP-20261208-31): the card never greets; "Welcome back" belongs to the switch overlay alone
for lit22 in re.findall(r'"((?:[^"\\]|\\.)*)"', ll14):
    if lit22 == 'Welcome back' or lit22.startswith('Welcome'):
        bad.append('(P22) LandingLine.java holds the string literal "%s": the card must not greet' % lit22)
if 'LandingLine.cardPkgs(work, p -> ProfileActivity.appDeps(this, p), p -> hasInstalledCode(p));' not in sweep:
    bad.append('(P14) sweepAuto does not build the card list from ProfileActivity.appDeps and hasInstalledCode')
if 'ProfileActivity.appDeps(this, pkg)' not in pd or 'hasInstalledCode(dep)' not in pd:
    bad.append('(P14) pendingDeps no longer reads ProfileActivity.appDeps and hasInstalledCode, so the row can disagree')

# P17 the sweep marks an app installing right after it picks it, before it waits for the lock. NWP-20261210-25: it
# marks it again once it holds the lock (test-landing-tap-row-java.sh P3 pins where); the first call stays first.
lc = 'cardStarted(card, pkg);'
if sweep.count(lc) != 2 or loop.count(lc) != 2 \
        or not re.search(r'String pkg = work\.get\(i\);\s*cardStarted\(card, pkg\);', loop):
    bad.append('(P17) cardStarted(card, pkg); does not follow String pkg = work.get(i); in the work loop, with two calls there')
elif not (loop.find(lc) < loop.find('MAT_LOCK.lock();') < loop.find('materializeAndInstall(pkg, true)')):
    bad.append('(P17) cardStarted is not before the MAT_LOCK.lock() before materializeAndInstall')

# P18 a dep's start, between its queue start and its fetch
if dl.count('cardDepStarted(dep);') != 1 \
        or not re.search(r'qStart\(dep\);\s*cardDepStarted\(dep\);\s*boolean dok = materializeMember\(dep\);', dl):
    bad.append('(P18) cardDepStarted(dep); is not once between qStart(dep); and materializeMember(dep)')
if src.count('cardDepStarted(') != 2 or src.count('cardStarted(') != 3:
    bad.append('(P18) cardStarted is not declared once and called twice, or cardDepStarted not declared once and called once')

# P19 both helpers record first, then send one package-local ACTION_STARTED with no extras, in a try that logs a fixed line
send18 = 'sendBroadcast(new Intent(LandingNoticeActivity.ACTION_STARTED).setPackage(getPackageName()));'
for sig, rec18, what in (('private void cardStarted(long card, String pkg) {', 'if (!LandingLine.Sweep.startedBehind(card, pkg, named)) return;', 'cardStarted'),
                         ('private void cardDepStarted(String dep) {', 'if (!LandingLine.Sweep.depStarted(dep)) return;', 'cardDepStarted')):
    if src.count(sig) != 1:
        bad.append('(P19) %s does not occur once in UnarchiveService.java' % what)
        continue
    b0, b1 = block(src, src.index(sig))
    hb18 = src[b0:b1]
    r18, s18 = hb18.find(rec18), hb18.find(send18)
    if r18 < 0 or s18 < 0 or not r18 < s18 or hb18.count('sendBroadcast(') != 1 or 'putExtra' in hb18:
        bad.append('(P19) %s does not record first, then send one ACTION_STARTED with no extras' % what)
        continue
    t18 = hb18.find('try {')
    if t18 < 0 or not r18 < t18 < s18 or hb18[t18 + 5:s18].strip() != '':
        bad.append('(P19) the %s broadcast is not alone in a try' % what)
        continue
    _, e18 = block(hb18, t18)
    if not re.match(r'\s*catch \(Throwable \w+\) \{ android\.util\.Log\.w\("NowhereChooser", "[^"]*", \w+\); \}', hb18[e18:]):
        bad.append('(P19) the %s try does not log a fixed line in catch (Throwable)' % what)

# P20 the card hears the start, reads the rows before it draws, gives them to the window, and paints the three states
if os.path.isfile(la_path):
    la19 = strip(io.open(la_path, encoding='utf-8').read())
    for t in ('static final String ACTION_STARTED = "com.nowhere.chooser.action.LANDING_STARTED";',
              'f.addAction(ACTION_STARTED);', 'LandingLine.rows(pkgs, landed, installing, lastLanded)',
              'LandingLine.moreCount(pkgs, landed, installing, lastLanded)'):
        if t not in la19:
            bad.append('(P20) LandingNoticeActivity does not hold %s' % t)
    y190, y191 = block(la19, one(la19, 'private void sync() {', 'LandingNoticeActivity.java'))
    sy19 = la19[y190:y191]
    rd19 = sy19.find('render();')
    for t in ('installing = LandingLine.Sweep.installing(sweep);', 'lastLanded = LandingLine.Sweep.lastLanded(sweep);'):
        if not (0 <= sy19.find(t) < rd19):
            bad.append('(P20) sync() does not read %s before render()' % t)
    p190, p191 = block(la19, one(la19, 'private void paintRow(int slot, int i, boolean waiting) {', 'LandingNoticeActivity.java'))
    pr19 = la19[p190:p191]
    for t in ('LandingLine.state(landed[i], i == installing, waiting)', 'landed[i] ? look.accent : i == installing ? look.ink : look.muted'):
        if t not in pr19:
            bad.append('(P20) paintRow does not hold %s' % t)

# P21 (NWP-20261203-28, docs/product-decisions.md 2026-11-12 "the Auto sweep's landing card has "Got it" at every size"):
# one helper builds the filled Got it; both arms call it just before addHoldRow, the from-5 arm after "+<n> more"; its
# click only finishes the card. Never one() here: it exits 2, and a mutant that exits 2 is a failure, not a conviction.
if os.path.isfile(la_path):
    la21 = strip(io.open(la_path, encoding='utf-8').read())
    sig21 = 'private void addGotIt(LinearLayout card) {'
    call21 = 'addGotIt(card);'
    if la21.count(sig21) != 1:
        bad.append('(P21) %s is declared %d times, not once' % (sig21, la21.count(sig21)))
    else:
        g0, g1 = block(la21, la21.index(sig21))
        gb = la21[g0:g1]
        for t in ('gotIt.setText(LandingLine.GOT_IT);', 'gotIt.setAllCaps(false);', 'gotIt.setTextColor(look.onAccent);',
                  'fill.setColor(look.accent);', 'fill.setCornerRadius(dp(12));', 'gotIt.setBackground(fill);',
                  'LinearLayout.LayoutParams.MATCH_PARENT', 'lp.topMargin = dp(20);', 'card.addView(gotIt, lp);'):
            if t not in gb:
                bad.append('(P21) addGotIt does not hold %s' % t)
        if gb.count('gotIt.setOnClickListener(v -> finish());') != 1 or gb.count('setOnClickListener(') != 1:
            bad.append('(P21) addGotIt does not set one click listener, v -> finish()')
        for t in ('SweepHold', 'tapPause', 'tapStop', 'tapResume', 'sendBroadcast', 'startService',
                  'startForegroundService', 'startActivity'):
            if t in gb:
                bad.append('(P21) addGotIt names %s: closing the card must not touch the sweep' % t)
    oc = la21.find('protected void onCreate(Bundle b) {')
    if oc < 0:
        bad.append('(P21) LandingNoticeActivity has no onCreate')
    else:
        o0, o1 = block(la21, oc)
        ob = la21[o0:o1]
        if la21.count(call21) != 2 or ob.count(call21) != 2:
            bad.append('(P21) %s occurs %d times in the file and %d in onCreate, not 2 and 2'
                       % (call21, la21.count(call21), ob.count(call21)))
        bi = ob.find('if (!LandingLine.big(n)) {')
        if bi < 0:
            bad.append('(P21) onCreate has no if (!LandingLine.big(n)) {')
        else:
            s0, s1 = block(ob, bi)
            rest = ob[s1:]
            if not rest.lstrip().startswith('else'):
                bad.append('(P21) the LandingLine.big if has no else arm')
            else:
                e0, e1 = block(ob, s1 + rest.index('else'))
                sa, ea = ob[s0:s1], ob[e0:e1]
                if sa.count(call21) != 1 or not (0 <= sa.find('holdLine = keep;') < sa.find(call21)
                                                 < sa.find('addHoldRow(card);')):
                    bad.append('(P21) the small arm does not call %s once, after KEEP and before addHoldRow' % call21)
                if ea.count(call21) != 1 or not (0 <= ea.find('card.addView(moreRow);') < ea.find(call21)
                                                 < ea.find('addHoldRow(card);')):
                    bad.append('(P21) the from-5 arm does not call %s once, after "+<n> more" and before addHoldRow'
                               % call21)

# P25 (NWP-20261218-16, backlog "Stop on the Auto sweep's card disables Stop and Pause but leaves the card up"): the Stop
# tap records the stopping line with the name the installing row already shows, then draws it at once; render() lets it
# replace the held line before either card size draws the line, and keeps both hold buttons inert while it shows. The
# name is never logged. Never one() here: it exits 2, and a mutant that exits 2 is a failure, not a conviction.
if os.path.isfile(la_path):
    la25 = strip(io.open(la_path, encoding='utf-8').read())
    sig25 = 'private void tapStop() {'
    if la25.count(sig25) != 1:
        bad.append('(P25) %s is declared %d times, not once' % (sig25, la25.count(sig25)))
    else:
        t0, t1 = block(la25, la25.index(sig25))
        ts = la25[t0:t1]
        # NWP-20261223-14: a paused sweep's Stop is its own arm (P26). P25 reads the running sweep's Stop after it.
        pa25 = ts.find('if (LandingLine.Sweep.paused(sweep)) {')
        if pa25 >= 0:
            ts = ts[block(ts, pa25)[1]:]
        hs = ts.find('SweepHold.stop();')
        ins = ts.find('int now = LandingLine.Sweep.installing(sweep);')
        rq = ts.find('LandingLine.Sweep.requestStop(sweep, now >= 0 && now < pkgs.length ? label(now) : null);')
        sy = ts.find('sync();')
        if not (0 <= hs < ins < rq < sy):
            bad.append('(P25) tapStop does not call SweepHold.stop(), read the installing row, record requestStop with '
                       'label() of it, then sync(), in that order')
        if ts.count('requestStop(') != 1:
            bad.append('(P25) tapStop records the stop %d times, not once' % ts.count('requestStop('))
        for t in ('Log.', 'getPackageManager', 'System.out', 'printStackTrace'):
            if t in ts:
                bad.append('(P25) tapStop holds %s: the name comes from label() and is never logged' % t)
    rd25 = la25.find('private void render() {')
    if rd25 < 0:
        bad.append('(P25) LandingNoticeActivity has no render()')
    else:
        r0, r1 = block(la25, rd25)
        rs = la25[r0:r1]
        hl = rs.find('String line = LandingLine.heldLine(')
        gs = rs.find('String stopping = LandingLine.Sweep.stoppingLine(sweep);')
        ov = rs.find('if (stopping != null) line = stopping;')
        b2 = rs.find('setHoldButton(stopBtn, ')
        ib = rs.find('if (stopping != null) holdButtonsInert();')
        sm = rs.find('holdLine.setText(line != null ? line : LandingLine.KEEP);')
        bg = rs.find('if (line != null) headline.setText(line);')
        if not (0 <= hl < gs < ov < sm and ov < bg):
            bad.append('(P25) render() does not let the stopping line replace the held line before both card sizes '
                       'draw it')
        if not (0 <= b2 < ib < sm):
            bad.append('(P25) render() does not keep both hold buttons inert while the stopping line shows')
        if rs.count('stopping') != 5:
            bad.append('(P25) render() names stopping %d times, not 5' % rs.count('stopping'))

# P26 (NWP-20261223-14, backlog "Pause on the Auto sweep's card, notification and Your apps row says nothing until the
# app in flight finishes ..."; docs/product-decisions.md 2026-12-02 "a paused Auto sweep keeps Stop"): the Pause tap
# records the pausing line on the sweep with the name the installing row shows, after SweepHold.pause and before the
# buttons go inert, and draws it at once; render() lets the pausing line replace the held line before either card size
# draws it and keeps both buttons inert while it shows, read from the sweep, so a re-render and a reopened card keep
# them inert; Stop is enabled on !ended && !waiting (a paused card keeps it); tapStop returns only on an ended sweep, and
# its paused arm calls SweepHold.stop() and LandingLine.Sweep.stop(sweep) with no requestStop, tells Your apps
# (package-local ACTION_SWEEP_STATE), turns the buttons inert and syncs. Nothing logs the name.
if os.path.isfile(la_path):
    la26 = strip(io.open(la_path, encoding='utf-8').read())
    sig26 = 'private void tapPause() {'
    if la26.count(sig26) != 1:
        bad.append('(P26) %s is declared %d times, not once' % (sig26, la26.count(sig26)))
    else:
        p0, p1 = block(la26, la26.index(sig26))
        tp = la26[p0:p1]
        hp = tp.find('SweepHold.pause(sweep);')
        ins = tp.find('int now = LandingLine.Sweep.installing(sweep);')
        rq = tp.find('LandingLine.Sweep.requestPause(sweep, now >= 0 && now < pkgs.length ? label(now) : null);')
        ib = tp.find('holdButtonsInert();')
        sy = tp.find('sync();')
        if not (0 <= hp < ins < rq < ib < sy):
            bad.append('(P26) tapPause does not call SweepHold.pause(sweep), read the installing row, record requestPause '
                       'with label() of it, turn the buttons inert, then sync(), in that order')
        if tp.count('requestPause(') != 1:
            bad.append('(P26) tapPause records the pause %d times, not once' % tp.count('requestPause('))
        for t in ('Log.', 'getPackageManager', 'System.out', 'printStackTrace'):
            if t in tp:
                bad.append('(P26) tapPause holds %s: the name comes from label() and is never logged' % t)
    rd26 = la26.find('private void render() {')
    if rd26 < 0:
        bad.append('(P26) LandingNoticeActivity has no render()')
    else:
        r0, r1 = block(la26, rd26)
        rs = la26[r0:r1]
        hl = rs.find('String line = LandingLine.heldLine(')
        gp = rs.find('String pausing = LandingLine.Sweep.pausingLine(sweep);')
        ov = rs.find('if (pausing != null) line = pausing;')
        b2 = rs.find('setHoldButton(stopBtn, ')
        ib = rs.find('if (pausing != null) holdButtonsInert();')
        sm = rs.find('holdLine.setText(line != null ? line : LandingLine.KEEP);')
        bg = rs.find('if (line != null) headline.setText(line);')
        if not (0 <= hl < gp < ov < sm and ov < bg):
            bad.append('(P26) render() does not let the pausing line replace the held line before both card sizes draw it')
        if not (0 <= b2 < ib < sm):
            bad.append('(P26) render() does not keep both hold buttons inert while the pausing line shows')
        if rs.count('pausing') != 5:
            bad.append('(P26) render() names pausing %d times, not 5' % rs.count('pausing'))
        if rs.count('setHoldButton(stopBtn, !ended && !waiting);') != 1 or rs.count('setHoldButton(stopBtn, ') != 1:
            bad.append('(P26) render() does not enable Stop on !ended && !waiting: a paused card keeps Stop')
    sig26s = 'private void tapStop() {'
    if la26.count(sig26s) == 1:
        s0, s1 = block(la26, la26.index(sig26s))
        st = la26[s0:s1]
        g = st.find('if (LandingLine.Sweep.done(sweep)) return;')
        if g < 0 or 'paused(sweep)) return;' in st:
            bad.append('(P26) tapStop does not return on an ended sweep alone: a paused card\'s Stop must act')
        pa = st.find('if (LandingLine.Sweep.paused(sweep)) {')
        if pa < 0 or pa < g:
            bad.append('(P26) tapStop has no paused arm after its ended guard')
        else:
            a0, a1 = block(st, pa)
            arm = st[a0:a1]
            h = arm.find('SweepHold.stop();')
            l = arm.find('LandingLine.Sweep.stop(sweep);')
            b = arm.find('sendBroadcast(new Intent(UnarchiveService.ACTION_SWEEP_STATE).setPackage(getPackageName()));')
            i = arm.find('holdButtonsInert();')
            y = arm.find('sync();')
            r = arm.find('return;')
            if not (0 <= h < l < b < i < y < r):
                bad.append('(P26) tapStop\'s paused arm does not call SweepHold.stop(), LandingLine.Sweep.stop(sweep), tell '
                           'Your apps, turn the buttons inert, sync() and return, in that order')
            if 'requestStop(' in arm or arm.count('sendBroadcast(') != 1:
                bad.append('(P26) tapStop\'s paused arm records a stop request or sends more than one broadcast')

# P27 (NWP-20261227-30, backlog "A sign-in's Auto sweep ran but its landing card never appeared"): each landing-card
# decision sends one LANDING-CARD note in its own branch, and the card's first start records createdFor and "drawn".
def note(c):
    return 'landingCardNote("%s"' % c
ll27 = strip(io.open(ll_path, encoding='utf-8').read()) if os.path.isfile(ll_path) else ''
m27 = re.search(r'static final String\[\] CARD_CODES = \{(.*?)\};', ll27, re.S)
codes27 = re.findall(r'"([^"]*)"', m27.group(1)) if m27 else []
if not codes27:
    bad.append('(P27) LandingLine has no CARD_CODES array')
for c in ('held', 'resumed', 'adopted', 'started', 'failed'):
    if sweep.count(note(c)) != 1:
        bad.append('(P27) sweepAuto sends %s %d times, not once' % (note(c), sweep.count(note(c))))
# held: inside the held return, before its return, on LANDING read but not removed
hi = sweep.find('if (!byHand && SweepHold.held()) {')
if hi < 0:
    bad.append('(P27) sweepAuto has no held return')
else:
    h0, h1 = block(sweep, hi)
    hb = sweep[h0:h1]
    if not (0 <= hb.find('LANDING.get()') < hb.find(note('held')) < hb.find('return;')) or 'LANDING.remove' in hb \
            or not re.search(r'if \(\w+ != null && \w+\) landingCardNote\("held", 0\);', hb):
        bad.append('(P27) the held return does not send "held" before its return, only when LANDING is true, without removing it')
# the landing value is kept before the Resume arm; "resumed" is sent inside it
lp = sweep.find('final boolean landingPass = landing;')
ri = sweep.find('if (resumed != 0L) {')
if not (0 <= sweep.find('LANDING.remove();') < lp < sweep.find('long resumed = SweepHold.takeResumed();') < ri):
    bad.append('(P27) final boolean landingPass = landing; is not kept after LANDING.remove() and before the Resume arm')
else:
    r0, r1 = block(sweep, ri)
    rn = sweep[r1:].lstrip()
    if not rn.startswith('if (resumed != 0L) {'):
        bad.append('(P27) the Resume arm is not followed by its "resumed" note')
    else:
        n0, n1 = block(sweep, r1)
        if note('resumed') not in sweep[n0:n1] or 'landingPass' in sweep[n0:n1]:
            bad.append('(P27) the Resume arm does not send "resumed" whatever the pass')
sh27 = sweep.find('if (LandingLine.show(landing, work.size(), shownFor, serial)) {')
if sh27 < 0 or 'String shownFor = readLandingStamp(stamp);' not in sweep:
    bad.append('(P27) show() and why() do not read one shownFor = readLandingStamp(stamp)')
else:
    b0, b1 = block(sweep, sh27)
    shb = sweep[b0:b1]
    go = shb.find('LandingLine.Sweep.go(waitCard);')
    el = shb.find('else {', go)
    if not (0 <= go < shb.find(note('adopted')) < el):
        bad.append('(P27) the adopt path does not send "adopted"')
    st = shb.find('startActivity(')
    se = shb.find(';', st)
    sn = shb.find(note('started'))
    dc = shb.find('landingCardDrawnCheck(card, cardRows.length);')
    if not (0 <= el < st < se < sn < dc) or 'landingCardNote("started", cardRows.length);' not in shb:
        bad.append('(P27) "started" is not sent after the startActivity statement, then landingCardDrawnCheck(card, cardRows.length)')
    tail = sweep[b1:].lstrip()
    if tail.startswith('else if (waitCard != 0L) {'):
        e0, e1 = block(sweep, b1)
        after = sweep[e1:]
        why = 'String why = LandingLine.why(landing, work.size(), shownFor, serial);'
        wn = 'if (landingPass && why != null) landingCardNote(wifiWait ? "wifi-wait" : why, work.size());'
        cat = after.find('catch (Throwable')
        if not (0 <= after.find(why) < after.find(wn) < cat):
            bad.append('(P27) the try does not send why() (or "wifi-wait") on the landing pass after the show chain')
        else:
            c0, c1 = block(after, cat)
            if 'if (landingPass) landingCardNote("failed", noteRows);' not in after[c0:c1]:
                bad.append('(P27) the card block\'s catch does not send "failed" on the landing pass')
# wifi-wait: the flag is set only inside the Q042 gate block
g27 = sweep.find('if (!work.isEmpty() && !AutoSweepNet.mayFetch(')
if g27 >= 0:
    gb0, gb1 = block(sweep, g27)
    if 'boolean wifiWait = false;' not in sweep[:g27] or sweep.count('wifiWait = true;') != 1 \
            or 'wifiWait = true;' not in sweep[gb0:gb1]:
        bad.append('(P27) the "wifi-wait" flag is not set once, inside the Q042 gate block')
# showWaitingCard: refused, gone, started after its start
wi = src.find('private void showWaitingCard(long ticket) {')
if wi >= 0:
    w0, w1 = block(src, wi)
    wc27 = src[w0:w1]
    for c, at in (('waiting-refused', 'if (w == 0L) {'), ('waiting-gone', 'if (LandingLine.Sweep.gone(w)) {')):
        a = wc27.find(at)
        if a < 0:
            bad.append('(P27) showWaitingCard has no %s' % at)
            continue
        a0, a1 = block(wc27, a)
        ab = wc27[a0:a1]
        if not (0 <= ab.find(note(c)) < ab.find('return;')):
            bad.append('(P27) showWaitingCard does not send "%s" in %s before its return' % (c, at))
    st = wc27.find('startActivity(')
    if not (0 <= st < wc27.find(';', st) < wc27.find(note('waiting-started'))):
        bad.append('(P27) showWaitingCard does not send "waiting-started" after its startActivity')
# the helpers
for sig, wants in (
        ('static void landingCardNote(String code, int rows) {',
         ('final long secs = procSecs();',
          'LandingLine.within(LandingLine.NOTE_CAP_MS, () -> DaemonSocket.roundTrip(',
          '"LANDING-CARD\\n" + code + " " + rows + " " + secs + "\\n", (int) LandingLine.NOTE_CAP_MS));',
          'catch (Throwable')),
        ('private static long procSecs() {',
         ('android.os.SystemClock.elapsedRealtime() - android.os.Process.getStartElapsedRealtime()', '86400L')),
        ('private static void landingCardDrawnCheck(long card, int rows) {',
         ('Thread.sleep(LandingLine.DRAWN_CHECK_MS);',
          'if (LandingNoticeActivity.createdFor != card) landingCardNote("not-drawn", rows);'))):
    i = src.find(sig)
    if i < 0 or src.count(sig) != 1:
        bad.append('(P27) UnarchiveService has no one %s' % sig)
        continue
    f0, f1 = block(src, i)
    for t in wants:
        if t not in src[f0:f1]:
            bad.append('(P27) %s does not hold %s' % (sig, t))
# every code is in CARD_CODES, and every code is sent somewhere (why() returns four of them)
la27 = strip(io.open(la_path, encoding='utf-8').read()) if os.path.isfile(la_path) else ''
sent = set(re.findall(r'landingCardNote\("([^"]+)"', src + la27)) | {'wifi-wait'}
wi27 = ll27.find('static String why(')
whys = set(re.findall(r'return "([^"]+)";', ll27[wi27:block(ll27, wi27)[1]])) if wi27 >= 0 else set()
if codes27 and (sent | whys) != set(codes27):
    bad.append('(P27) the codes sent %s are not CARD_CODES %s' % (sorted(sent | whys), sorted(codes27)))
# LandingNoticeActivity: createdFor and "drawn" on a first start only
if 'static volatile long createdFor;' not in la27 or len(re.findall(r'\bcreatedFor = ', la27)) != 1:
    bad.append('(P27) LandingNoticeActivity does not declare static volatile long createdFor and set it once')
ri27 = la27.find('if (getIntent() != null && getIntent().getBooleanExtra(EXTRA_REOPEN, false)) {')
if ri27 < 0:
    bad.append('(P27) LandingNoticeActivity.onCreate has no EXTRA_REOPEN arm')
else:
    q0, q1 = block(la27, ri27)
    rest = la27[q1:].lstrip()
    if 'createdFor' in la27[q0:q1] or 'landingCardNote' in la27[q0:q1] or not rest.startswith('else {'):
        bad.append('(P27) the reopen arm sets createdFor or sends a note, or has no else')
    else:
        e0, e1 = block(la27, q1)
        eb = la27[e0:e1]
        sw = eb.find('sweep = getIntent().getLongExtra(EXTRA_SWEEP, 0L);')
        cf = eb.find('createdFor = sweep;')
        dn = eb.find('UnarchiveService.landingCardNote("drawn", ')
        if not (0 <= sw < cf < dn) or 'new Thread(' not in eb[cf:dn]:
            bad.append('(P27) the first start does not set createdFor = sweep, then send "drawn" on a new Thread')

# P28 (NWP-20261230-26, NWP-20270107-08) the Auto sweep's estimate: the times file, an app's time, the publications, the
# card.
fl28 = 'new File(getFilesDir(), "nowhere-app-times")'
if 'nowhere-timings' in src:
    bad.append('(P28) UnarchiveService.java names nowhere-timings: that file is no longer read, written or deleted')
if src.count('"nowhere-app-times"') != 1 or sweep.count(fl28) != 1:
    bad.append('(P28) the history is not %s, once, in sweepAuto (never getNoBackupFilesDir or nowhere-prefs)' % fl28)
sd28 = os.environ.get('LL_SRCDIR', '')
for fn in (sorted(os.listdir(sd28)) if os.path.isdir(sd28) else []):
    if not fn.endswith('.java') or fn == 'UnarchiveService.java':
        continue
    o28 = strip(io.open(os.path.join(sd28, fn), encoding='utf-8').read())
    if 'nowhere-timings' in o28 or 'nowhere-app-times' in o28:
        bad.append('(P28) %s names a sweep times file: only the sweep reads it' % fn)
    if fn not in ('LandingNoticeActivity.java', 'SweepEstimate.java', 'RestorePhase.java') and 'SweepEstimate.' in o28:
        bad.append('(P28) %s reads SweepEstimate: only the sweep and its card do' % fn)
    # NWP-20270103-09: RestorePhase.signinEstLine reuses the words only (line and OVERRUN) for the sign-in's restore
    # line; its range comes from the agent's SIGNINEST line, never from the sweep's history.
    if fn == 'RestorePhase.java' and re.sub(r'SweepEstimate\.(?:line\(|OVERRUN\b)', '', o28).count('SweepEstimate.'):
        bad.append('(P28) RestorePhase.java reads SweepEstimate beyond its words (line, OVERRUN)')
rd28 = 'String timings = readSweepTimings(timingFile);'
if src.count('readSweepTimings(') != 2 or sweep.count(rd28) != 1 \
        or not (0 <= sweep.find(rd28) < sweep.find('long resumed = SweepHold.takeResumed();')):
    bad.append('(P28) sweepAuto does not read the history once (%s) before the Resume arm' % rd28)
pl28 = 'SweepEstimate.Plan plan = SweepEstimate.plan(timings, timingDevice, work, null);'
rs28 = 'long resumed = SweepHold.takeResumed();'
if sweep.count('SweepEstimate.plan(') != 2 or not (0 <= sweep.find(rd28) < sweep.find(pl28) < sweep.find(rs28)):
    bad.append('(P28) sweepAuto does not make its plan from the text read (%s) before the Resume arm, and once in it' % pl28)
idle28 = 'SweepEstimate.NONE_RUNS'
pubh28 = 'publishEstimate(card, plan, 0, %s);' % idle28
ra28 = sweep.find('if (resumed != 0L) {', sweep.find('landing = false;'))
if ra28 < 0:
    bad.append('(P28) no second Resume block in sweepAuto')
else:
    r0, r1 = block(sweep, ra28)
    if not re.search(r'String\[\] resumedRows = LandingLine\.Sweep\.pkgs\(card\);.*?'
                     r'plan = SweepEstimate\.plan\(timings, timingDevice, work, resumedRows\);\s*' + re.escape(pubh28) + r'\s*tellCard\(\);\s*landingCardNote\(', sweep[r0:r1], re.S):
        bad.append("(P28) a Resume does not make its plan with the card's rows, publish it with none running, then tellCard(), "
                   'before the note that can wait on the daemon')
am28 = 'long appMs = android.os.SystemClock.elapsedRealtime() - appT0;'
hm28 = 'long heldMs = pass.start == 0L ? 0L : android.os.SystemClock.elapsedRealtime() - pass.start;'
rq28 = 'String req = SweepOutcome.request(i + 1, work.size(), end, appMs);'
rt28 = 'if (req != null) DaemonSocket.roundTrip(req, 5000);'
rec28 = ('if (SweepOutcome.INSTALLED.equals(end)) timings = recordSweepTiming(timingFile, timings, timingDevice, pkg, '
         'heldMs);')
pub28 = 'publishEstimate(card, plan, i + 1, %s);' % idle28
oc28 = 'LandingLine.Sweep.outcome(card, pkg, ok);'
if src.count('recordSweepTiming(') != 2 or loop.count(rec28) != 1 or loop.count(pub28) != 1:
    bad.append('(P28) the work loop does not record once (%s) and publish once (%s)' % (rec28, pub28))
else:
    order28 = [loop.find(x) for x in (am28, hm28, rq28, rt28, rec28, pub28, oc28)]
    if order28[0] < 0 or order28 != sorted(set(order28)):
        bad.append('(P28) the loop does not measure appMs and heldMs, send appMs in SweepOutcome.request, round-trip it, '
                   'record the installed app, publish, then LandingLine.Sweep.outcome, in that order')
rr0, rr1 = block(loop, one(loop, 'if (step == SweepBusy.Step.RETRY) {', 'the work loop'))
if re.search(r'recordSweepTiming\(|publishEstimate\(|SweepEstimate\.|sweepHeld\(|\bpass\.', loop[rr0:rr1]):
    bad.append("(P28) the RETRY arm records a timing, publishes an estimate or touches the app's start")
if sweep.count('publishEstimate(') != 4 or src.count('SweepEstimate.publish(') != 1:
    bad.append('(P28) the sweep does not publish at the Resume, the adopted card, the begin and an app end, once each')
# An app's time starts at the sweep's first hold of MAT_LOCK for it.
nw28 = 'final SweepPass pass = new SweepPass(plan, card);'
st28 = 'sweepPass = pass;'
if not (0 <= sweep.find(nw28) < sweep.find(st28) < sweep.find('for (int i = 0; i < work.size(); i++) {')) \
        or not re.search(r'sweepPass = pass;\s*try \{\s*for \(int i = 0; i < work\.size\(\); i\+\+\) \{', sweep) \
        or not re.search(r'\}\s*\} finally \{ sweepPass = null; \}\s*queued\.removeAll\(work\);', sweep) or len(re.findall(r'\bsweepPass = ', src)) != 2:
    bad.append("(P28) the pass's state is not set before the work loop and cleared in the loop's finally")
if not re.search(r'if \(busyTries == 0\) appT0 = [^;]*;\s*if \(busyTries == 0\) \{ pass\.index = i; pass\.start = 0L; \}', loop) \
        or len(re.findall(r'\.start = ', src)) != 2 or len(re.findall(r'\.index = ', src)) != 1:
    bad.append("(P28) the pass does not move to a new app beside appT0, on its first try only")
if not re.search(r'\n[ \t]*matRan = true;[ \t]*\n[ \t]*if \(matHoldable\) sweepHeld\(\);[ \t]*\n', src) or src.count('sweepHeld();') != 1:
    bad.append('(P28) materializeAndInstall does not call sweepHeld() under matHoldable, once, right after matRan = true;')
if not re.search(r'private void sweepHeld\(\) \{\s*SweepPass p = sweepPass;\s*if \(p == null \|\| p\.start != 0L\) return;\s*'
                 r'p\.start = android\.os\.SystemClock\.elapsedRealtime\(\);\s*'
                 r'publishEstimate\(p\.card, p\.plan, p\.index, p\.start\);\s*tellCard\(\);\s*\}', src):
    bad.append('(P28) sweepHeld does not keep a set start, else set it, publish the app as running, then tellCard()')
sh28 = sweep.find('if (LandingLine.show(landing, work.size(), shownFor, serial)) {')
if sh28 < 0:
    bad.append('(P28) no LandingLine.show block in sweepAuto')
else:
    h0, h1 = block(sweep, sh28)
    sb = sweep[h0:h1]
    cw = sb.find('card = waitCard;')
    go = sb.find('LandingLine.Sweep.go(waitCard);')
    tc = sb.find('tellCard();', max(go, 0))
    el = sb.find('else {', max(go, 0))
    pa_ = sb.find(pubh28, max(cw, 0))
    if not (0 <= cw < pa_ < go < tc < el):
        bad.append('(P28) the adopted-card branch does not publish the estimate after card = waitCard and before Sweep.go')
    bg = sb.find('card = LandingLine.Sweep.begin(cardRows);')
    pb = sb.find(pubh28, max(bg, 0))
    st_ = sb.find('startActivity(', max(bg, 0))
    if not (0 <= el < bg < pb < st_):
        bad.append('(P28) the begin branch does not publish the estimate after Sweep.begin and before startActivity')
for sig, wants in (('private static String recordSweepTiming(File f, String text, String device, String pkg, long ms) {',
                    ('SweepEstimate.record(text, device, pkg, ms)', '".tmp"', 'java.nio.file.Files.move(', 'ATOMIC_MOVE',
                     'tmp.delete();', 'return next;')),
                   ('private static void publishEstimate(long card, SweepEstimate.Plan plan, int from, long startAt) {',
                    ('if (card == 0L) return;', 'SweepEstimate.publish(card, plan, from, startAt);'))):
    name28 = sig.split('(')[0].split()[-1]
    if src.count(sig) != 1:
        bad.append('(P28) no one %s' % name28)
        continue
    f0, f1 = block(src, src.index(sig))
    fb = src[f0:f1]
    for w in wants:
        if w not in fb:
            bad.append('(P28) %s does not hold %s' % (name28, w))
    for lg in re.findall(r'Log\.\w\([^;]*;', fb):
        if not re.fullmatch(r'Log\.\w\("NowhereChooser", "[^"]*"\);', lg):
            bad.append('(P28) %s logs more than a fixed line: %s' % (name28, lg))
end28 = 'android.util.Log.i("NowhereChooser", "#130 sweep: " + plan.timed() + " app(s) had a stored time for this phone");'
if sweep.count(end28) != 1 or sweep.count('plan.timed()') != 1:
    bad.append('(P28) the sweep does not log how many of its apps had a time once, and only that')
if os.path.isfile(la_path):
    la28 = strip(io.open(la_path, encoding='utf-8').read())
    if re.search(r'estimate\.setVisibility\(View\.GONE\)', la28) or la28.count('estimate.setVisibility(View.INVISIBLE);') != 2:
        bad.append('(P28) the estimate line is not INVISIBLE (never GONE) at its slot and when hidden')
    sm = la28.find('if (!LandingLine.big(n)) {')
    if la28.count('addEstimate(card);') != 2 or sm < 0 \
            or not re.match(r'\s*addEstimate\(card\);', la28[sm + len('if (!LandingLine.big(n)) {'):]) \
            or not re.search(r'card\.addView\(headline\);\s*addEstimate\(card\);', la28):
        bad.append('(P28) the card does not add one estimate line under the title (to 4) and one under the headline (from 5)')
    if la28.count('private void paintEstimate() {') != 1:
        bad.append('(P28) the card has no one paintEstimate()')
    else:
        e0, e1 = block(la28, la28.index('private void paintEstimate() {'))
        eb = la28[e0:e1]
        for w in ('SweepEstimate.current(sweep)', 'estimate.setText(SweepEstimate.text(e, now));',
                  '!LandingLine.Sweep.done(sweep)',
                  '!LandingLine.Sweep.waiting(sweep)', '!LandingLine.Sweep.paused(sweep)',
                  'LandingLine.Sweep.stoppingLine(sweep) == null', 'LandingLine.Sweep.pausingLine(sweep) == null'):
            if w not in eb:
                bad.append('(P28) paintEstimate does not hold %s' % w)
        rm28 = eb.find('handler.removeCallbacks(overrunCheck);')
        if not (0 <= rm28 < eb.find('if (!show) {')) or not re.search(r'long next = SweepEstimate\.nextCheck\(e, now\);\s*'
                r'if \(next > 0L\) handler\.postDelayed\(overrunCheck, next\);\s*\Z', eb.rstrip().rstrip('}')):
            bad.append('(P28) a paint does not replace the one pending look with the next one SweepEstimate gives')
    if la28.count('handler.postDelayed(overrunCheck, ') != 1 or len(re.findall(r'postDelayed\(', la28)) != 2 \
            or re.search(r'\b(postAtTime|scheduleAtFixedRate|Timer|CountDownTimer)\b', la28):
        bad.append("(P28) the card does not hold exactly one postDelayed for the next look beside closeSoon's")
    sy0, sy1 = block(la28, one(la28, 'private void sync() {', 'LandingNoticeActivity.java'))
    if not re.search(r'render\(\);\s*if \(LandingLine\.Sweep\.done\(sweep\)\) closeSoon\(\);\s*showMedia\(\);\s*paintEstimate\(\);', la28[sy0:sy1]):
        bad.append('(P28) sync() does not paint the estimate after render(), the close check and the media row')

for b in bad: print('PIN FAILED: ' + b)
if not bad: print('ok P1-P28 the LANDING flag, the sweepAuto block, the stamp, the manifest entry, the per-app broadcast, '
                  'the card, the Your apps hook, the Play services row, the kept row names, the outside tap, the installing state, the Got it at every size and a title that does not greet, a more row with no focus band, '
                  'the stopping line, the pausing line with Stop on a paused card, the landing-card notes, and the sweep estimate')
sys.exit(1 if bad else 0)
PY
}

suite() { # suite <LandingLine.java> <UnarchiveService.java> <AndroidManifest.xml> <LandingNoticeActivity.java>
  #         <ProfileActivity.java> [quiet]
  local ll=$1 us=$2 mf=$3 la=$4 pa=$5 quiet=${6:-} rc=0 prc=0 pout
  cases "$ll" "$quiet" || rc=$?
  [ "$rc" -eq 2 ] && return 2
  if [ -z "$quiet" ]; then # NWP-20261227-30 (RF-001): the note's wait; a mutant runs it only through notemutant
    notes "$us" "$ll" || rc=$?
    [ "$rc" -eq 2 ] && return 2
  fi
  pout=$(pins "$us" "$mf" "$la" "$pa" "$ll" 2>&1) || prc=$?
  [ -z "$quiet" ] && [ -n "$pout" ] && printf '%s\n' "$pout"
  [ "$prc" -eq 2 ] && return 2
  if [ "$rc" -ne 0 ] || [ "$prc" -ne 0 ]; then return 1; fi
  return 0
}

suite "$LL" "$US" "$MF" "$LA" "$PA"; rc=$?
if [ "$rc" -ne 0 ]; then echo "test-landing-line-java: FAIL (rc $rc)"; exit 1; fi
echo "test-landing-line-java: cases and pins pass"
[ "$MUTATE" -eq 1 ] || exit 0

fails=0
mutant() { # mutant <name> <which: ll|us|mf|la|pa> <python-regex> <replacement> [<pin tag, e.g. P23>]
  # With a tag, the mutant counts as convicted only when that pin is the one that fails.
  local name=$1 which=$2 pat=$3 rep=$4 tag=${5:-} d src orig mll mus mmf mla mpa mse rc=0 pout
  d=$(mktemp -d -p "$W") || return 1
  mll="$d/LandingLine.java"; mus="$d/UnarchiveService.java"; mmf="$d/AndroidManifest.xml"
  mla="$d/LandingNoticeActivity.java"; mpa="$d/ProfileActivity.java"; mse="$d/SweepEstimate.java"
  cp "$LL" "$mll"; cp "$US" "$mus"; cp "$MF" "$mmf"; cp "$LA" "$mla"; cp "$PA" "$mpa"; cp "$SE" "$mse"
  local SEF="$mse" # NWP-20261230-26: cases() compiles this copy
  case "$which" in
    ll) src=$mll; orig=$LL ;;
    us) src=$mus; orig=$US ;;
    mf) src=$mmf; orig=$MF ;;
    la) src=$mla; orig=$LA ;;
    pa) src=$mpa; orig=$PA ;;
    se) src=$mse; orig=$SE ;;
    *) echo "  $name: ⚠ unknown file '$which'"; fails=$((fails + 1)); rm -rf "$d"; return ;;
  esac
  python3 - "$src" "$pat" "$rep" <<'PY'
import io, re, sys
p, pat, rep = sys.argv[1:4]
s = io.open(p, encoding='utf-8').read()
io.open(p, 'w', encoding='utf-8').write(re.sub(pat, rep, s, count=1, flags=re.S))
PY
  if cmp -s "$src" "$orig"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  suite "$mll" "$mus" "$mmf" "$mla" "$mpa" quiet; rc=$?
  if [ "$rc" -eq 1 ] && [ -n "$tag" ]; then
    pout=$(pins "$mus" "$mmf" "$mla" "$mpa" "$mll" 2>&1)
    case "$pout" in
      *"PIN FAILED: ($tag)"*) ;;
      *) echo "  $name: ⚠ FAILED, BUT NOT ON ($tag)"; fails=$((fails + 1)); rm -rf "$d"; return ;;
    esac
  fi
  if [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE/EXTRACT"; fails=$((fails + 1)); fi
  rm -rf "$d"
}

echo "mutants:"
mutant "M1 show ignores landing" ll 'return landing && toFetch > 0' 'return toFetch > 0'
mutant "M2 show ignores the stamp" ll ' && !thisSignIn\.equals\(shownFor\);' ';'
mutant "M3 toFetch >= 0" ll 'toFetch > 0' 'toFetch >= 0'
mutant "M4 the netRekick block sets LANDING" us '(\n(\s*)try \{ sweepAutoJoined\(false\); \})' '\n\2LANDING.set(true);\1'
mutant "M5 the switch-landing set is LANDING.set(true)" us 'LANDING\.set\(!byHand\);' 'LANDING.set(true);'
mutant "M6 the stamp written after the start" us '(\n[^\n]*StoreInstaller\.writeAtomic\(stamp, serial\);[^\n]*)(\n[^\n]*String\[\] cardRows = .*?\n[^\n]*card = LandingLine\.Sweep\.begin\([^\n]*\n.*?startActivity\(.*?\)\);)' '\2\1'
mutant "M7 the manifest entry removed" mf '\n[^\n]*<activity android:name="\.LandingNoticeActivity".*?/>' ''
mutant "M8 rows shows 4 rows at total 5" ll 'ROWS_BIG = 3;' 'ROWS_BIG = 4;'
mutant "M9 rows ignores landed" ll 'if \(!landed\[i\] && i != installing\) pick\[k\+\+\] = i;' 'if (i != installing) pick[k++] = i;'
mutant "M10 moreCount counts landed apps" ll 'if \(!landed\[i\]\) left\+\+;' 'if (true) left++;'
mutant "M11 headline never says All" ll 'if \(landed == total\) return' 'if (false) return'
mutant "M12 widthPx returns the screen width" ll 'return Math\.round\(screenPx \* WIDTH_SHARE\);' 'return screenPx;'
mutant "M13 the setLayout call dropped" la '\n[^\n]*getWindow\(\)\.setLayout\(LandingLine\.widthPx\([^;]*;' ''
mutant "M14 the ACTION_APP broadcast moved into the RETRY arm" us '(\n[^\n]*i--;\n[^\n]*continue;)(.*?)(\n[^\n]*try \{\n[^\n]*sendBroadcast\(new Intent\(LandingNoticeActivity\.ACTION_APP\).*?\n[^\n]*\} catch \(Throwable t\) \{[^\n]*)' '\3\1\2'
mutant "M15 the +more row opens nothing" la '\n[^\n]*startActivity\(new Intent\(this, ProfileActivity\.class\)[^;]*;' ''
mutant "M16 ProfileActivity ignores the extra" pa '(private void openYourAppsIfAsked\(\) \{.*?)\n[^\n]*showYourApps\(\);' '\1'
mutant "M17 the first menu never honours the extra" pa '(\n[^\n]*showConfirm\(\);)\n[^\n]*openYourAppsIfAsked\(\);' '\1'
mutant "M18 the bar built outside the from-5 arm" la '(\n[^\n]*if \(!LandingLine\.big\(n\)\) \{)(.*?)(\n[^\n]*bar = new ProgressBar\(this, null, android\.R\.attr\.progressBarStyleHorizontal\);)' '\3\1\2'
mutant "M19 the card never closes after the sweep" la '\n[^\n]*handler\.postDelayed\(this::finish, LandingLine\.CLOSE_AFTER_MS\);' ''
mutant "M20 the start carries no work list" us '\n[^\n]*\.putExtra\(LandingNoticeActivity\.EXTRA_PKGS, cardRows\)' ''
mutant "M21 a failed outcome lands the app" ll 'landed\[i\] = ok;' 'landed[i] = true;'
mutant "M22 Sweep.done ignores the end" ll 'return sweep == 0 \|\| sweep != id \|\| done;' 'return sweep == 0 || sweep != id;'
mutant "M23 the card rows follow a settled set" la 'LandingLine\.rows\(pkgs, landed, installing, lastLanded\)' 'LandingLine.rows(pkgs, settled, installing, lastLanded)'
mutant "M24 the card count follows a settled set" la 'LandingLine\.moreCount\(pkgs, landed, installing, lastLanded\)' 'LandingLine.moreCount(pkgs, settled, installing, lastLanded)'
mutant "M25 the card reads the record before it registers" la '(\n[^\n]*registerReceiver\(receiver, f, Context\.RECEIVER_NOT_EXPORTED\);)(\n[^\n]*// AFTER[^\n]*)?\n([^\n]*sync\(\);)' '\n\3\1'
mutant "M26 the card never reads the record at start" la '(\n[^\n]*registerReceiver\(receiver, f, Context\.RECEIVER_NOT_EXPORTED\);)(\n[^\n]*// AFTER[^\n]*)?\n[^\n]*sync\(\);' '\1'
mutant "M27 the receiver ignores ACTION_SWEEP_DONE" la ' \|\| UnarchiveService\.ACTION_SWEEP_DONE\.equals\(a\)\) sync\(\);' ') sync();'
mutant "M28 sync never closes the card" la '\n[^\n]*if \(LandingLine\.Sweep\.done\(sweep\)\) closeSoon\(\);' ''
mutant "M29 the service broadcasts before it records" us '(\n[^\n]*LandingLine\.Sweep\.outcome\(card, pkg, ok\);)(\n[^\n]*try \{\n[^\n]*sendBroadcast\(new Intent\(LandingNoticeActivity\.ACTION_APP\).*?\n[^\n]*\} catch \(Throwable t\) \{[^\n]*)' '\2\1'
mutant "M30 the end is never recorded" us '\n[^\n]*LandingLine\.Sweep\.end\(card\);[^\n]*' ''
mutant "M31 the start carries no sweep id" us '\n[^\n]*\.putExtra\(LandingNoticeActivity\.EXTRA_SWEEP, card\)\);' ');'
# NWP-20261130-09. Each names the assertion that convicts it.
mutant "M32 no services row (C33)" ll 'new String\[\] \{GMS, GSF\}' 'new String[] {GSF}'
mutant "M33 the rows after the work list (C34)" ll '(List<String> out = new ArrayList<>\(\);)(.*?)\n[^\n]*out\.addAll\(work\);' '\1\n        out.addAll(work);\2'
mutant "M34 the list ignores hasCode (C36)" ll 'work\.contains\(dep\) \|\| hasCode\.test\(dep\)' 'work.contains(dep)'
mutant "M35 the list ignores depsOf (C35, C41)" ll 'if \(depsOf\.apply\(p\)\.contains\(dep\)\) \{' 'if (true) {'
mutant "M36 no GSF row (C37)" ll 'new String\[\] \{GMS, GSF\}' 'new String[] {GMS}'
mutant "M37 gsf before gms (C37, C39)" ll 'new String\[\] \{GMS, GSF\}' 'new String[] {GSF, GMS}'
mutant "M38 depLanded lands nothing (C42)" ll '(settled\[i\] = true;)\n[^\n]*landed\[i\] = true;' '\1'
mutant "M39 depLanded stops at a settled row (C44)" ll '!pkg\.equals\(pkgs\[i\]\) \|\| landed\[i\]' '!pkg.equals(pkgs[i]) || settled[i] || landed[i]'
mutant "M40 depLanded leaves the row unsettled (C44)" ll '\n[^\n]*settled\[i\] = true;(\n[^\n]*landed\[i\] = true;)' '\1'
mutant "M41 depLabel gives no name (C46)" ll 'if \(GMS\.equals\(pkg\)\) return "Google Play services";' 'if (GMS.equals(pkg)) return null;'
mutant "M42 the card starts with the work list (P2)" us 'EXTRA_PKGS, cardRows' 'EXTRA_PKGS, work.toArray(new String[0])'
mutant "M43 begin takes the work list (P2)" us 'Sweep\.begin\(cardRows\)' 'Sweep.begin(work.toArray(new String[0]))'
mutant "M44 the list built before the stamp (P2)" us '(\n[^\n]*StoreInstaller\.writeAtomic\(stamp, serial\);)(\n[^\n]*String\[\] cardRows = [^\n]*)' '\2\1'
mutant "M45 no tick after a dep install (P12)" us '\n[^\n]*cardDepLanded\(dep\);(\n[^\n]*qFinish\(dep\);)' '\1'
mutant "M46 the tick before the abort (P12)" us '(\n[^\n]*if \(!dok\) \{.*?)\n[^\n]*cardDepLanded\(dep\);' '\n            cardDepLanded(dep);\1'
mutant "M47 no tick in the WHOLE branch (P12)" us '(if \(action == AUTO_WHOLE\) \{)\n[^\n]*cardDepLanded\(dep\);[^\n]*' '\1'
mutant "M48 no tick in the RESTORE_ONLY branch (P12)" us '(if \(action == AUTO_RESTORE_ONLY\) \{)\n[^\n]*cardDepLanded\(dep\);[^\n]*' '\1'
mutant "M49 the helper does not broadcast (P12)" us '\n[^\n]*sendBroadcast\(new Intent\(LandingNoticeActivity\.ACTION_APP\)\.setPackage\(getPackageName\(\)\)\n[^\n]*EXTRA_PKG, dep\)[^\n]*' ''
mutant "M50 the card has no depLabel (P13)" la '\n[^\n]*if \(got == null\) got = LandingLine\.depLabel\(pkg\);' ''
mutant "M51 the label drifts from Your apps (C46, P14)" ll 'return "Google Play services";' 'return "Play Services";'
mutant "M52 gms in the work list gets a second row (C47)" ll 'if \(work\.contains\(dep\) \|\| hasCode' 'if (hasCode'
mutant "M53 the helper broadcasts for a package with no row (P12)" us 'if \(!LandingLine\.Sweep\.depLanded\(dep\)\) return;' 'LandingLine.Sweep.depLanded(dep);'
mutant "M54 the helper broadcast is not package-local (P12)" us '(ACTION_APP\))\.setPackage\(getPackageName\(\)\)(\n[^\n]*EXTRA_PKG, dep\))' '\1\2'
mutant "M55 the list reads another dep source (P14)" us 'p -> ProfileActivity\.appDeps\(this, p\)' 'p -> ProfileActivity.groupDeps(this, p)'
mutant "M56 ProfileActivity's word for gms drifts from the card's (P14)" pa 'return "Google Play services";' 'return "Play services";'
# NWP-20261201-31. Each names the assertion that convicts it.
mutant "M57 sync clears a landed row's name again (P15)" la '(\n[^\n]*landed = l;)' '\n            for (int i = 0; i < l.length; i++) { if (l[i] != landed[i]) labels[i] = null; }\1'
mutant "M58 keepLabel keeps the last read (C48)" ll 'if \(labels\[i\] == null\) labels\[i\] = read;' 'if (read != null) labels[i] = read;'
mutant "M59 begin keeps the old labels array (C50)" ll 'labels = new String\[pkgs\.length\];' 'labels = labels.length == pkgs.length ? labels : new String[pkgs.length];'
mutant "M60 label bypasses keepLabel (P15)" la 'LandingLine\.Sweep\.keepLabel\(sweep, i, (got != null \? got : pkg)\);' '\1;'
mutant "M61 keepLabel ignores the sweep id (C51)" ll 'if \(sweep == id && sweep != 0 && 0 <= i' 'if (0 <= i'
mutant "M62 keepLabel drops its index guard (C51)" ll ' && 0 <= i && i < labels\.length\) \{' ') {'
# NWP-20261201-32. Each names the assertion that convicts it.
mutant "M63 the outside-tap call removed (P16)" la '\n[^\n]*setFinishOnTouchOutside\(false\);' ''
mutant "M64 the outside-tap call passes true (P16)" la 'setFinishOnTouchOutside\(false\)' 'setFinishOnTouchOutside(true)'
mutant "M65 the outside-tap call moved below setContentView (P16)" la '(\n[^\n]*setFinishOnTouchOutside\(false\);)(.*?\n[^\n]*setContentView\(card\);)' '\2\1'
mutant "M66 Back swallowed (P16)" la '(public class LandingNoticeActivity extends Activity \{)' '\1\n    @Override public void onBackPressed() {}'
# NWP-20261201-34. Each names the assertion that convicts it.
mutant "M67 window drops lastLanded (W1)" ll '\n[^\n]*if \(lastLanded >= 0 && lastLanded < total && landed\[lastLanded\]\) pick\[k\+\+\] = lastLanded;' ''
mutant "M68 installing placed after a coming row (W1)" ll 'if \(inRange && !landed\[installing\]\) pick\[k\+\+\] = installing;' 'if (inRange && !landed[installing]) { for (int c = installing + 1; c < total; c++) if (!landed[c]) { pick[k++] = c; break; } pick[k++] = installing; }'
mutant "M69 started ignores the sweep id (W6)" ll 'if \(sweep != id \|\| done \|\| pkg == null\) return false;' 'if (done || pkg == null) return false;'
mutant "M70 depStarted ignores done (W5)" ll 'if \(pkg == null \|\| done\) return false;' 'if (pkg == null) return false;'
mutant "M71 depLanded leaves installing on the dep (W3)" ll '\n[^\n]*if \(i == installing\) \{\n[^\n]*installing = resume;\n[^\n]*resume = -1;\n[^\n]*\}' ''
mutant "M72 outcome never sets lastLanded (W1)" ll '\n[^\n]*if \(ok\) lastLanded = i;' ''
mutant "M73 depLanded never sets lastLanded (W3)" ll '(landed\[i\] = true;)\n[^\n]*lastLanded = i;' '\1'
mutant "M74 moreCount counts the ready row (W1)" ll 'if \(!landed\[r\]\) left--;' 'left--;'
mutant "M75 state says coming back for installing (W7)" ll 'if \(installing\) return INSTALLING;' 'if (installing) return CLOCK + " " + COMING;'
mutant "M76 end keeps installing (W5)" ll '(done = true;)\n[^\n]*installing = -1;\n[^\n]*resume = -1;' '\1'
mutant "M77 cardStarted call removed (P17)" us '\n[^\n]*cardStarted\(card, pkg\);[^\n]*' ''
mutant "M78 cardStarted moved after materializeAndInstall (P17)" us '(\n[^\n]*cardStarted\(card, pkg\);[^\n]*)(.*?finally \{ matHoldable = false; MAT_LOCK\.unlock\(\); \})' '\2\1'
mutant "M79 cardDepStarted removed (P18)" us '\n[^\n]*cardDepStarted\(dep\);' ''
mutant "M80 ACTION_STARTED not registered (P20)" la '\n[^\n]*f\.addAction\(ACTION_STARTED\);' ''
mutant "M81 paintRow ignores installing (P20)" la 'LandingLine\.state\(landed\[i\], i == installing, waiting\)' 'LandingLine.state(landed[i], false, waiting)'
mutant "M82 cardDepStarted records nothing (P19)" us 'if \(!LandingLine\.Sweep\.depStarted\(dep\)\) return;' ''
mutant "M83 the started broadcast is not package-local (P19)" us '(ACTION_STARTED\))\.setPackage\(getPackageName\(\)\)' '\1'
mutant "M84 begin keeps the old rows (W6)" ll '\n[^\n]*installing = resume = lastLanded = -1;' ''
mutant "M85 sync reads the rows after it draws (P20)" la '(\n[^\n]*installing = LandingLine\.Sweep\.installing\(sweep\);\n[^\n]*lastLanded = LandingLine\.Sweep\.lastLanded\(sweep\);)(\n[^\n]*render\(\);)' '\2\1'
mutant "M86 the from-5 card has no Got it (P21)" la '(card\.addView\(moreRow\);)\n[ \t]*addGotIt\(card\);' '\1'
mutant "M87 the small card has no Got it (P21)" la '(holdLine = keep;\n)\s*addGotIt\(card\);' '\1'
mutant "M88 Got it also pauses the sweep (P21)" la '(gotIt\.setOnClickListener\(v -> finish\(\)\);)' '\1\n        gotIt.setOnClickListener(v -> { SweepHold.pause(sweep); finish(); });'
mutant "M89 Got it stops the sweep instead of closing the card (P21)" la 'gotIt\.setOnClickListener\(v -> finish\(\)\);' 'gotIt.setOnClickListener(v -> tapStop());'
mutant "M90 the from-5 Got it is below Pause and Stop (P21)" la '(card\.addView\(moreRow\);\n)([ \t]*addGotIt\(card\);\n)([ \t]*addHoldRow\(card\);\n)' '\1\3\2'
mutant "M91 Got it is not filled with the accent (P21)" la 'fill\.setColor\(look\.accent\);' 'fill.setColor(look.bg);'
mutant "M92 TITLE back to \"Welcome back\" (C13, P22)" ll 'static final String TITLE = "Your apps are coming back";' 'static final String TITLE = "Welcome back";'
mutant "M93 TITLE with a trailing period (C13)" ll 'static final String TITLE = "Your apps are coming back";' 'static final String TITLE = "Your apps are coming back.";'
# NWP-20261216-12. Each names the assertion that convicts it, and the helper checks that pin is the one that fails.
mutant "M94 the more row's focus highlight call removed (P23)" la '\n[^\n]*moreRow\.setDefaultFocusHighlightEnabled\(false\);' '' P23
mutant "M95 the more row made non-focusable (P24)" la '(\n([ \t]*)moreRow\.setDefaultFocusHighlightEnabled\(false\);)' '\1\n\2moreRow.setFocusable(false);' P24
mutant "M96 the more row's focus highlight call passes true (P23)" la 'moreRow\.setDefaultFocusHighlightEnabled\(false\)' 'moreRow.setDefaultFocusHighlightEnabled(true)' P23
# NWP-20261218-16: the stopping line. Each names the case or pin that convicts it; a pin tag is checked by the helper.
mutant "M97 no stopping line (S1, S2)" ll 'return sweep == id && sweep != 0 && stopping \? LandingLine\.stoppingLine\(stoppingApp\) : null;' 'return null;'
mutant "M98 the line is kept after the close (S3)" ll '(stopped = true;\n[^\n]*paused = false;\n[^\n]*done = true;)\n[^\n]*stopping = false;' '\1'
mutant "M99 the label missing from the line (S1)" ll 'return "Stopping after " \+ app \+ "…";' 'return STOPPING;'
mutant "M100 the tap records no label (S1)" ll 'stoppingApp = app;' 'stoppingApp = null;'
mutant "M101 the tap ends the sweep, so the card closes before it stops (S5)" ll '(stopping = true;\n[^\n]*stoppingApp = app;)' '\1\n            done = true;'
mutant "M102 a normal end keeps the line (S6)" ll '(resume = -1;\n[^\n]*)stopping = false;(\n[^\n]*stoppingApp = null;\n[^\n]*pausing = false;\n[^\n]*pausingApp = null;\n        \}\n\n        /\*\* NWP-20261201-13: the sweep held)' '\1\2'
mutant "M103 the tap ignores the guards (S7)" ll 'if \(sweep == 0 \|\| sweep != id \|\| done \|\| waiting \|\| paused\) return false;' 'if (sweep == 0) return false;'
mutant "M104 a new begin keeps the old tap (S8)" ll '(stopped = false;\n[^\n]*)stopping = false;(\n[^\n]*stoppingApp = null;\n[^\n]*pausing = false;\n[^\n]*pausingApp = null;\n[^\n]*installing = resume = lastLanded = -1;)' '\1\2'
mutant "M105 tapStop records no stop (P25)" la '\n[^\n]*LandingLine\.Sweep\.requestStop\(sweep, [^\n]*' '' P25
mutant "M106 tapStop records no label (P25)" la 'requestStop\(sweep, now >= 0 && now < pkgs\.length \? label\(now\) : null\)' 'requestStop(sweep, null)' P25
mutant "M107 render never shows the stopping line (P25)" la '\n[^\n]*if \(stopping != null\) line = stopping;' '' P25
mutant "M108 render enables the buttons while stopping (P25)" la '\n[^\n]*if \(stopping != null\) holdButtonsInert\(\);' '' P25
mutant "M109 tapStop logs the name (P25)" la '(\n([ \t]*)holdButtonsInert\(\);\n[ \t]*sync\(\);\n    \}\n\n    private void tapResume)' '\n\2android.util.Log.i("NowhereChooser", "stop " + label(now));\1' P25
mutant "M110 tapStop never draws the line at once (P25)" la '(holdButtonsInert\(\);)\n[ \t]*sync\(\);(\n    \}\n\n    private void tapResume)' '\1\2' P25
# NWP-20261223-14: the pausing line and Stop on a paused card. Each names the case or pin that convicts it.
mutant "M111 requestPause records nothing (PS1, PS2)" ll '(static synchronized boolean requestPause\(long sweep, String app\) \{\n[^\n]*\n)[^\n]*pausing = true;\n' '\1'
mutant "M112 pause() leaves the pausing record (PS3)" ll '(paused = true;\n[^\n]*stopped = false;\n[^\n]*done = false;\n[^\n]*stopping = false;\n[^\n]*stoppingApp = null;)\n[^\n]*pausing = false;' '\1'
mutant "M113 stop() leaves the pausing record (PS6)" ll '(stopped = true;\n[^\n]*paused = false;\n[^\n]*done = true;\n[^\n]*stopping = false;\n[^\n]*stoppingApp = null;)\n[^\n]*pausing = false;' '\1'
mutant "M114 a new begin keeps the pausing record (PS8)" ll '(stoppingApp = null;)\n[^\n]*pausing = false;(\n[^\n]*pausingApp = null;\n[^\n]*installing = resume = lastLanded = -1;)' '\1\2'
mutant "M115 requestPause ignores a stop already asked for (PS7)" ll ' \|\| paused \|\| stopping\) return false;' ' || paused) return false;'
mutant "M116 inFlightLabel ignores the sweep id (PS10)" ll 'if \(sweep != id \|\| sweep == 0 \|\| installing < 0' 'if (installing < 0'
mutant "M117 render drops the pausing inert (P26)" la '\n[^\n]*if \(pausing != null\) holdButtonsInert\(\);' '' P26
mutant "M118 render never shows the pausing line (P26)" la '\n[^\n]*if \(pausing != null\) line = pausing;' '' P26
mutant "M119 tapPause skips requestPause (P26)" la '\n[^\n]*LandingLine\.Sweep\.requestPause\(sweep, [^\n]*' '' P26
mutant "M120 tapPause never draws the line at once (P26)" la '(private void tapPause\(\) \{.*?holdButtonsInert\(\);)\n[ \t]*sync\(\);' '\1' P26
mutant "M121 Stop enable restored to !paused (P26)" la 'setHoldButton\(stopBtn, !ended && !waiting\);' 'setHoldButton(stopBtn, !ended && !paused && !waiting);' P26
mutant "M122 tapStop returns on paused (P26)" la 'if \(LandingLine\.Sweep\.done\(sweep\)\) return;(\n\s*if \(LandingLine\.Sweep\.paused\(sweep\)\) \{)' 'if (LandingLine.Sweep.done(sweep) || LandingLine.Sweep.paused(sweep)) return;\1' P26
mutant "M123 the paused arm skips LandingLine.Sweep.stop (P26)" la '\n[^\n]*LandingLine\.Sweep\.stop\(sweep\);' '' P26
mutant "M124 the paused arm records a stop request (P26)" la '(\n([ \t]*)LandingLine\.Sweep\.stop\(sweep\);)' '\1\n\2LandingLine.Sweep.requestStop(sweep, null);' P26
mutant "M125 the paused arm does not tell Your apps (P26)" la '\n[^\n]*sendBroadcast\(new Intent\(UnarchiveService\.ACTION_SWEEP_STATE\)[^\n]*' '' P26
# NWP-20261227-30: the landing-card notes. Each names the case or pin that convicts it.
mutant "L1 \"started\" sent before the startActivity (P27)" us '(\n[^\n]*card = LandingLine\.Sweep\.begin\(cardRows\);)(.*?\.putExtra\(LandingNoticeActivity\.EXTRA_SWEEP, card\)\);)(\n[^\n]*landingCardNote\("started", cardRows\.length\);)' '\1\3\2' P27
mutant "L2 why() checks no-serial before no-apps (C8)" ll '(\n[^\n]*if \(toFetch <= 0\) return "no-apps";)(\n[^\n]*if \(thisSignIn == null\) return "no-serial";)' '\2\1'
mutant "L3 the not-drawn check compares up, not createdFor (P27)" us 'if \(LandingNoticeActivity\.createdFor != card\)' 'if (LandingNoticeActivity.up != card)' P27
mutant "L4 createdFor set on the reopen path (P27)" la '(\n([ \t]*)sweep = open;)' '\1\n\2createdFor = open;' P27
mutant "L5 the Java codes drift from landing_card.go's (C9)" ll '"no-serial", "stamp-equal", "drawn"' '"no-serial", "drawn", "stamp-equal"'
mutant "L6 the held note sent whether or not the pass is the landing one (P27)" us 'if \((\w+) != null && \1\) landingCardNote\("held", 0\);' 'landingCardNote("held", 0);' P27
mutant "L7 the wifi-wait flag never set (P27)" us '\n[ \t]*wifiWait = true;' '' P27
# NWP-20261230-26: the Auto sweep's estimate. Each names the case or pin that convicts it.
mutant "E1 the shared spread gone (E2)" se 'shared \* shared \+ ' ''
mutant "E2 the spread of each app gone (E2)" se ' \+ OWN_SPREAD_SQUARED \* squares' ''
mutant "E3 overrun at high, not past it (E5)" se 'return now - estAt > high;' 'return now - estAt >= high;'
mutant "E4 another phone's time read (E1, E4)" se 'if \(s\.device\.equals\(device\)\) out\.put' 'out.put'
mutant "E5 the per-phone cap gone (E1)" se '\n[^\n]*if \(n >= PER_DEVICE\) continue;' ''
mutant "E6 if (ok) records again (P28)" us 'if \(SweepOutcome\.INSTALLED\.equals\(end\)\) timings = ' 'if (ok) timings = ' P28
mutant "E7 the estimate line GONE, not INVISIBLE (P28)" la 'estimate\.setVisibility\(View\.INVISIBLE\);' 'estimate.setVisibility(View.GONE);' P28
mutant "E8 the record call removed (P28)" us '\n[^\n]*timings = recordSweepTiming\([^\n]*' '' P28
mutant "E9 the adopted-card branch publishes nothing (P28)" us '(card = waitCard;[^\n]*)\n[^\n]*publishEstimate\([^\n]*' '\1' P28
mutant "E10 the begin branch publishes nothing (P28)" us '(card = LandingLine\.Sweep\.begin\(cardRows\);)\n[^\n]*publishEstimate\([^\n]*' '\1' P28
mutant "E11 the RETRY arm records a timing (P28)" us '(\n([ \t]*)i--;\n[ \t]*continue;)' '\n\2timings = recordSweepTiming(timingFile, timings, timingDevice, pkg, 1L);\1' P28
mutant "E12 the estimate published after the outcome (P28)" us '(\n[^\n]*publishEstimate\(card, plan, i \+ 1, SweepEstimate\.NONE_RUNS\);)(.*?\n[^\n]*LandingLine\.Sweep\.outcome\(card, pkg, ok\);)' '\2\1' P28
mutant "E13 the times under getNoBackupFilesDir (P28)" us 'new File\(getFilesDir\(\), "nowhere-app-times"\)' 'new File(getNoBackupFilesDir(), "nowhere-app-times")' P28
mutant "E14 a second postDelayed for the look (P28)" la '(\n[^\n]*handler\.postDelayed\(overrunCheck, [^\n]*)' '\n        handler.postDelayed(overrunCheck, 1000L);\1' P28
mutant "E15 the range words with a hyphen (E8)" se '" \+ lo \+ "–" \+ hiMin' '" + lo + "-" + hiMin'
# NWP-20270107-08: the rule per app.
mutant "E16 the high end one spread above, not 1.15 (E2)" se 'HIGH_SPREADS = 1\.15;' 'HIGH_SPREADS = 1.0;'
mutant "E17 the running app whole in the sum (E2)" se 'sum \+= Math\.max\(0L, own\[i\] - t\);' 'sum += own[i];'
mutant "E18 the running app takes time off the others (E2)" se 'sum \+= Math\.max\(0L, own\[i\] - t\);' 'sum += own[i] - t;'
mutant "E19 the running app's time taken off under the root (E2)" se 'squares \+= \(double\) own\[i\] \* own\[i\];' 'squares += (double) Math.max(0L, own[i] - t) * Math.max(0L, own[i] - t);'
mutant "E20 M/2 and 2 x M swapped (E3)" se 'NEW_APP_LOW = 0\.5;(.*?)NEW_APP_HIGH = 2\.0;' 'NEW_APP_LOW = 2.0;\1NEW_APP_HIGH = 0.5;'
mutant "E21 the upper of two middle times (E3)" se 'sorted\.get\(\(sorted\.size\(\) - 1\) / 2\)' 'sorted.get(sorted.size() / 2)'
mutant "E22 the floor before the apps without a time (E3)" se 'double low = sum - spread \+ newLow;' 'double low = Math.max(0.0, sum - spread) + newLow;'
mutant "E23 the gate at 1/2, not 3/8 (E4)" se 'NEW_APPS_SHARE = 3\.0 / 8\.0;' 'NEW_APPS_SHARE = 1.0 / 2.0;'
mutant "E24 a shown number hidden again (E4)" se 'if \(sweep == shown \|\| enough' 'if (enough'
mutant "E25 a Resume hides it (E4)" se '(static Plan plan\([^\n]*\{)' '\1\n        shown = 0;'
mutant "E26 a Resume's M from its work list alone (E4)" se '\n[^\n]*if \(cardRows != null\) all\.addAll\([^\n]*' ''
mutant "E27 the Resume's plan without the card's rows (P28)" us 'work, resumedRows\);' 'work, null);' P28
mutant "E28 the range counts on with none running (E2)" se 'return runs\(\) \? Math\.max\(0L, now - startAt\) : 0L;' 'return Math.max(0L, now - startAt);'
mutant "E29 no 60 s at least past the app's time (E5)" se 'Math\.max\(alone, usual \+ OVERRUN_LEAST_MS - 1\)' 'alone'
mutant "E30 OVERRUN kept after the app's end (E5)" se 'if \(e\.runs\(\) && overrun\(' 'if (overrun('
mutant "E31 the next look only at the limit (E6)" se 'Math\.min\(REPAINT_MS, toLimit\)' 'toLimit'
mutant "E32 the next look never at the limit (E6)" se 'Math\.min\(REPAINT_MS, toLimit\)' 'REPAINT_MS'
mutant "E33 the high minute rounded up (E8)" se 'long hiMin = \(high \+ MINUTE_MS / 2\)' 'long hiMin = (high + MINUTE_MS - 1)'
mutant "E34 the high hour rounded up (E8)" se 'long hi = \(high \+ HOUR_MS / 2\)' 'long hi = (high + HOUR_MS - 1)'
mutant "E35 two lines for one app (E1)" se '\n[^\n]*if \(!seen\.add\([^\n]*' ''
mutant "E36 the cap over all phones gone (E1)" se ' && kept\.size\(\) < MAX_LINES' ''
mutant "E37 the plain package name stored (E1)" se 'String app = app\(pkg\);(.*?)if \(valid\(device, app, ms\)\)' 'String app = pkg;\1if (valid(device, "00000000", ms))'
mutant "E38 the time from appT0 (P28)" us 'elapsedRealtime\(\) - pass\.start;' 'elapsedRealtime() - appT0;' P28
mutant "E39 a retry restarts the time in sweepHeld (P28)" us 'if \(p == null \|\| p\.start != 0L\) return;' 'if (p == null) return;' P28
mutant "E40 a retry clears the start in the loop (P28)" us 'if \(busyTries == 0\) \{ pass\.index = i; pass\.start = 0L; \}' 'pass.index = i; pass.start = 0L;' P28
mutant "E41 the start not published (P28)" us '\n[^\n]*publishEstimate\(p\.card, p\.plan, p\.index, p\.start\);' '' P28
mutant "E42 the card not told of the start (P28)" us '(publishEstimate\(p\.card, p\.plan, p\.index, p\.start\);)\n[^\n]*tellCard\(\);' '\1' P28
mutant "E43 a tap's own install starts the app's time (P28)" us 'if \(matHoldable\) sweepHeld\(\);' 'sweepHeld();' P28
mutant "E44 the RETRY arm publishes (P28)" us '(\n([ \t]*)i--;\n[ \t]*continue;)' '\n\2publishEstimate(card, plan, i, SweepEstimate.NONE_RUNS);\1' P28
mutant "E45 the old file read again (P28)" us '"nowhere-app-times"' '"nowhere-timings"' P28
mutant "E46 a paint leaves the pending look (P28)" la '\n[^\n]*handler\.removeCallbacks\(overrunCheck\);' '' P28
mutant "E47 an app without a time never overruns by its own range (E5)" se 'range\(new long\[\] \{own\[0\]\}, middle, 0L\)\[1\]' '0L'
mutant "E48 a Resume publishes nothing (P28)" us '(work, resumedRows\);)\n[^\n]*publishEstimate\([^\n]*' '\1' P28
mutant "E49 the card not told of a Resume's estimate (P28)" us '(work, resumedRows\);\n[^\n]*publishEstimate\([^\n]*)\n[^\n]*tellCard\(\);' '\1' P28
mutant "E50 the card told before a Resume's estimate (P28)" us '(work, resumedRows\);)(\n[^\n]*publishEstimate\([^\n]*)(\n[^\n]*tellCard\(\);)' '\1\3\2' P28
# NWP-20261227-30 (RF-001): the note's wait. notes() alone convicts these (N2, N3), so they skip the rest of the suite.
notemutant() { # notemutant <name> <which: ll|us> <python-regex> <replacement>
  local name=$1 which=$2 pat=$3 rep=$4 d src orig mll mus rc=0
  d=$(mktemp -d -p "$W") || return 1
  mll="$d/LandingLine.java"; mus="$d/UnarchiveService.java"
  cp "$LL" "$mll"; cp "$US" "$mus"
  case "$which" in
    ll) src=$mll; orig=$LL ;;
    us) src=$mus; orig=$US ;;
    *) echo "  $name: ⚠ unknown file '$which'"; fails=$((fails + 1)); rm -rf "$d"; return ;;
  esac
  python3 - "$src" "$pat" "$rep" <<'PY'
import io, re, sys
p, pat, rep = sys.argv[1:4]
s = io.open(p, encoding='utf-8').read()
io.open(p, 'w', encoding='utf-8').write(re.sub(pat, rep, s, count=1, flags=re.S))
PY
  if cmp -s "$src" "$orig"; then
    echo "  $name: ⚠ NOT APPLIED"; fails=$((fails + 1)); rm -rf "$d"; return
  fi
  notes "$mus" "$mll" quiet; rc=$?
  if [ "$rc" -eq 1 ]; then echo "  $name: convicted"
  elif [ "$rc" -eq 0 ]; then echo "  $name: ⚠ SURVIVED"; fails=$((fails + 1))
  else echo "  $name: ⚠ DID NOT COMPILE/EXTRACT"; fails=$((fails + 1)); fi
  rm -rf "$d"
}
notemutant "L8 the note sends on the caller's thread, bounded by the socket alone (N2, N3)" us 'LandingLine\.within\(LandingLine\.NOTE_CAP_MS, \(\) -> (DaemonSocket\.roundTrip\([^;]*\))\);' '\1;'
notemutant "L9 within waits for the send with no cap (N2, N3)" ll 'return done\.await\(Math\.max\(0L, capMs\), java\.util\.concurrent\.TimeUnit\.MILLISECONDS\);' 'done.await(); return true;'
if [ "$fails" -ne 0 ]; then echo "test-landing-line-java: FAIL -- $fails mutant(s) not convicted"; exit 1; fi
echo "test-landing-line-java: all mutants convicted"
