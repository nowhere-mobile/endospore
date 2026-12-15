#!/bin/bash
# NWP-20261206-30, NWP-20261215-04 -- a pull-down on the status bar at the gate moves the gate's own shade with the finger.
#
# WHAT IT FIXES. The gate (user 0, ChooserActivity in Lock Task) disables the system shade with
# StatusBarManager.DISABLE_EXPAND, by design: the gate has its own shade (GateShade, NWP-20261224-07) and the system
# one must never open over it. SystemUI then drops every touch on the status bar: PhoneStatusBarViewController's
# PhoneStatusBarViewTouchHandler.onTouchEvent returns false at `if (!centralSurfaces.commandQueuePanelsEnabled)`.
# The status bar's window takes every touch in its strip, so the chooser never sees a pull that starts there, and a
# pull from the very top of the screen -- what an Android user does to open a shade -- did nothing (Chester on lynx
# 2026120604, 2026-12-06: "android users will be used to swiping from the top of the screen - is there anyway for
# something similar to that to work?").
#
# WHAT IT DOES. In that disabled branch, in user 0 only, the status bar keeps the gesture and streams it to the chooser
# as explicit broadcasts (com.nowhere.chooser.action.GATE_SHADE_PULL, package com.nowhere.chooser, user 0), so the
# gate's shade follows the finger (NWP-20261215-04; Chester, 2026-12-15: "option 1, make it follow the finger"). Past
# the touch slop it sends phase=start, then phase=move at most once per 16 ms, then phase=end on the release or
# phase=cancel; each carries dy (the finger's travel from the down, px), vy (the release's velocity, px/s, on end),
# pull (the gesture's down time, its id) and seq (1, 2, ... within the pull). It logs `Nowhere: gate shade pull <phase>
# sent (NWP-20261215-04)` for start, end and cancel, never per move. The chooser's GateShadePullReceiver (exported only
# behind android.permission.STATUS_BAR_SERVICE, a signature permission SystemUI holds) moves the gate's shade by the
# band drag's own rules (GateShade.dragTranslation, releaseOpens) when the gate is the foreground screen and its own
# layout is shown, so a short brush on the status bar settles closed. The system shade stays disabled; nothing changes
# in a session (any user other than 0), where the system shade works as before.
#
# HISTORY. NWP-20261206-30 sent ONE broadcast per pull, past the touch slop, logging `Nowhere: gate shade pull sent
# (NWP-20261206-30)`, and the gate slid its shade fully open. A built SystemUI.apk must not hold that line's
# `gate shade pull sent (NWP-20261206-30)` (patch-markers.tsv).
# Chester, 2026-12-15, of the shade coming down "now and then": a brush at the top edge was enough. This version
# replaces that one: on a tree that carries it, the pristine copy (<file>.diaspore-orig, written by either version) is
# restored first. A chooser older than NWP-20261215-04 reads the stream's first broadcast as a whole pull and opens.
#
# WHY A FRAMEWORK PATCH. The touch never reaches an app: the status bar's window is SystemUI's, and SystemUI drops the
# gesture before anything else can see it. An app cannot draw a touchable window over the status bar.
#
# Which handler runs: the legacy PhoneStatusBarViewTouchHandler. Its replacement is behind
# status_bar_event_forwarding_modernization AND scene_container, both ENABLED only in the tree's trunk_staging release
# config, not the release config the device builds use (read on grapheneos-2026110200, 2026-12-06). A tree where both
# are on routes the status bar elsewhere: the log line above is then absent on a pull, and the register's verify says so.
#
# Tree-agnostic in intent (the class is AOSP's); anchors read on GrapheneOS 2026110200. Run once on the build tree
# before `m`. Endospore: editions/endospore/build/build-device.sh (GOS_MANDATED_PATCHES). Diaspore:
# editions/diaspore/build/apply-patches.sh. Rebuilds SystemUI (an APK in /system_ext): a `system_ext` reflash, not just
# `system`. Idempotent (NWP-20261215-04 is its marker); each anchor must occur exactly once, else it refuses and changes
# nothing. A pristine copy is kept as <file>.diaspore-orig, written only after both anchors are found. Over the older
# NWP-20261206-30 version it restores that copy first, and refuses when the copy is missing.
#
# Usage: systemui-gate-shade-pull.sh [TREE]   (default: /mnt/build/lineage)
set -euo pipefail
TREE="${1:-/mnt/build/lineage}"
F="$TREE/frameworks/base/packages/SystemUI/src/com/android/systemui/statusbar/phone/PhoneStatusBarViewController.kt"
[ -f "$F" ] || { echo "not found: $F" >&2; exit 1; }
if grep -q "NWP-20261215-04" "$F"; then echo "already applied (no change)"; exit 0; fi
if grep -q "NWP-20261206-30" "$F"; then
  # the older one-broadcast version: back to the pristine copy, then this version
  [ -f "$F.diaspore-orig" ] || { echo "NWP-20261206-30 is applied but $F.diaspore-orig is missing -- revert the file by hand (git -C <tree>/frameworks/base checkout -- ${F#$TREE/frameworks/base/}) and re-run" >&2; exit 1; }
  cp "$F.diaspore-orig" "$F"
  echo "restored the pristine PhoneStatusBarViewController over NWP-20261206-30"
fi
python3 - "$F" <<'PY'
import shutil, sys
f = sys.argv[1]
s = open(f).read()
field = '        private val cachedEvents = mutableListOf<MotionEvent>()\n'
gate = ('            // If panels aren\'t enabled, ignore the gesture and don\'t pass it down to the\n'
        '            // panel view.\n'
        '            if (!centralSurfaces.commandQueuePanelsEnabled) {\n')
for name, a in (("cachedEvents field", field), ("panels-disabled branch", gate)):
    if s.count(a) != 1:
        sys.exit("anchor %s found %d times, want 1 -- PhoneStatusBarViewController changed, re-check the patch" % (name, s.count(a)))
helper = (field +
    '\n'
    '        // Nowhere (NWP-20261215-04): at the gate the chooser disables the system shade (DISABLE_EXPAND), so a\n'
    '        // pull on the status bar was dropped below. In user 0 only, the status bar keeps the gesture and streams it\n'
    '        // to the chooser: start past the touch slop, a move at most every 16 ms, then end (with the velocity) or\n'
    '        // cancel. The gate\'s own shade follows the finger and settles by its own drag rules.\n'
    '        private var nowhereDownY = -1f\n'
    '        private var nowhereStarted = false\n'
    '        private var nowherePull = 0L\n'
    '        private var nowhereSeq = 0\n'
    '        private var nowhereLastMove = 0L\n'
    '        private var nowhereVt: android.view.VelocityTracker? = null\n'
    '\n'
    '        private fun nowhereSend(phase: String, dy: Float, vy: Float) {\n'
    '            try {\n'
    '                nowhereSeq++\n'
    '                val i = android.content.Intent("com.nowhere.chooser.action.GATE_SHADE_PULL")\n'
    '                    .setPackage("com.nowhere.chooser")\n'
    '                    .addFlags(android.content.Intent.FLAG_RECEIVER_FOREGROUND)\n'
    '                    .putExtra("phase", phase)\n'
    '                    .putExtra("dy", dy)\n'
    '                    .putExtra("vy", vy)\n'
    '                    .putExtra("pull", nowherePull)\n'
    '                    .putExtra("seq", nowhereSeq)\n'
    '                mView.context.sendBroadcastAsUser(i, android.os.UserHandle.SYSTEM)\n'
    '                if (phase != "move") Log.i(TAG, "Nowhere: gate shade pull " + phase + " sent (NWP-20261215-04)")\n'
    '            } catch (e: Exception) {\n'
    '                Log.w(TAG, "Nowhere: gate shade pull not sent: " + e.javaClass.simpleName)\n'
    '            }\n'
    '        }\n'
    '\n'
    '        private fun nowhereEnd() {\n'
    '            nowhereDownY = -1f\n'
    '            nowhereStarted = false\n'
    '            nowhereVt?.recycle()\n'
    '            nowhereVt = null\n'
    '        }\n'
    '\n'
    '        private fun nowhereGatePull(event: MotionEvent): Boolean {\n'
    '            if (android.app.ActivityManager.getCurrentUser() != 0) return false\n'
    '            when (event.actionMasked) {\n'
    '                MotionEvent.ACTION_DOWN -> {\n'
    '                    nowhereEnd()\n'
    '                    nowhereDownY = event.rawY\n'
    '                    nowherePull = event.downTime\n'
    '                    nowhereSeq = 0\n'
    '                    nowhereVt = android.view.VelocityTracker.obtain()\n'
    '                    nowhereVt?.addMovement(event)\n'
    '                }\n'
    '                MotionEvent.ACTION_MOVE -> {\n'
    '                    if (nowhereDownY < 0f) return true\n'
    '                    nowhereVt?.addMovement(event)\n'
    '                    val dy = event.rawY - nowhereDownY\n'
    '                    if (!nowhereStarted) {\n'
    '                        if (dy <= touchSlop) return true\n'
    '                        nowhereStarted = true\n'
    '                        nowhereSend("start", dy, 0f)\n'
    '                    }\n'
    '                    if (event.eventTime - nowhereLastMove >= 16L) {\n'
    '                        nowhereLastMove = event.eventTime\n'
    '                        nowhereSend("move", dy, 0f)\n'
    '                    }\n'
    '                }\n'
    '                MotionEvent.ACTION_UP -> {\n'
    '                    if (nowhereStarted) {\n'
    '                        nowhereVt?.addMovement(event)\n'
    '                        nowhereVt?.computeCurrentVelocity(1000)\n'
    '                        nowhereSend("end", event.rawY - nowhereDownY, nowhereVt?.yVelocity ?: 0f)\n'
    '                    }\n'
    '                    nowhereEnd()\n'
    '                }\n'
    '                MotionEvent.ACTION_CANCEL -> {\n'
    '                    if (nowhereStarted) nowhereSend("cancel", 0f, 0f)\n'
    '                    nowhereEnd()\n'
    '                }\n'
    '            }\n'
    '            return true\n'
    '        }\n')
hook = (gate +
    '                // Nowhere (NWP-20261215-04, replacing NWP-20261206-30): at the gate, a pull moves the gate\'s own shade\n'
    '                // instead. The older id stays in this line so the older script reads the file as patched.\n'
    '                if (nowhereGatePull(event)) return true\n')
import os
if not os.path.exists(f + ".diaspore-orig"):
    shutil.copyfile(f, f + ".diaspore-orig")
s = s.replace(field, helper, 1).replace(gate, hook, 1)
open(f, "w").write(s)
print("patched PhoneStatusBarViewController: a status bar pull at the gate streams to the gate's shade")
PY
echo "applied NWP-20261215-04 systemui-gate-shade-pull"
