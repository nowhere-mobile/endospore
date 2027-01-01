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
# Which handler runs: with status_bar_event_forwarding_modernization AND scene_container off, the legacy
# PhoneStatusBarViewTouchHandler. Android 17 QPR2 turns both on for device builds (read on grapheneos-2026121600,
# 2026-12-25): the legacy handler is then never created, and the status bar's Compose root (StatusBarRoot.kt) forwards
# the drag to the shade window. NWP-20261224-34 puts the same gesture there: on a tree whose StatusBarRoot.kt has
# forwardVerticalDragAndSwipeToShadeRootView, a modifier in front of it takes the pull when the shade is disabled and
# the current user is 0, and sends the same broadcasts and log lines under the tag StatusBarRoot. Both files are
# patched on such a tree; an older tree has only the legacy half.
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
ROOT="$TREE/frameworks/base/packages/SystemUI/src/com/android/systemui/statusbar/pipeline/shared/ui/composable/StatusBarRoot.kt"
compose_half() {
  if [ ! -f "$ROOT" ] || ! grep -q "forwardVerticalDragAndSwipeToShadeRootView" "$ROOT"; then return 0; fi
  if grep -q "NWP-20261224-34" "$ROOT"; then echo "StatusBarRoot already applied (no change)"; return 0; fi
  python3 - "$ROOT" <<'PY'
import os, shutil, sys
root = sys.argv[1]
s = open(root).read()
edits = [
 ("factory parameter",
  '    private val shadeWindowRootView: WindowRootView,\n) {\n',
  '    private val shadeWindowRootView: WindowRootView,\n'
  '    @DisplayAware\n'
  '    private val nowhereDisableFlags:\n'
  '        com.android.systemui.statusbar.disableflags.domain.interactor.DisableFlagsInteractor,\n'
  ') {\n'),
 ("StatusBarRoot call",
  '                                shadeWindowRootView = shadeWindowRootView,\n',
  '                                shadeWindowRootView = shadeWindowRootView,\n'
  '                                nowhereShadeDisabled = {\n'
  '                                    !nowhereDisableFlags.disableFlags.value.isShadeEnabled()\n'
  '                                },\n'),
 ("StatusBarRoot parameter",
  '    shadeWindowRootView: WindowRootView,\n    statusBarViewModelFactory: HomeStatusBarViewModelFactory,\n',
  '    shadeWindowRootView: WindowRootView,\n    nowhereShadeDisabled: () -> Boolean,\n'
  '    statusBarViewModelFactory: HomeStatusBarViewModelFactory,\n'),
 ("desktop status bar modifier",
  '                modifier.forwardVerticalDragAndSwipeToShadeRootView(\n',
  '                modifier.nowhereGatePull(parent.context, touchSlop, nowhereShadeDisabled)\n'
  '                    .forwardVerticalDragAndSwipeToShadeRootView(\n'),
 ("status bar modifier",
  '                    Modifier.forwardVerticalDragAndSwipeToShadeRootView(\n',
  '                    Modifier.nowhereGatePull(parent.context, touchSlop, nowhereShadeDisabled)\n'
  '                        .forwardVerticalDragAndSwipeToShadeRootView(\n'),
 ("helper's place",
  '/** Helper to dispatch a copy of the MotionEvent and consume all PointerChanges. */\n',
  '''/**
 * Nowhere (NWP-20261224-34; the gesture of NWP-20261215-04): at the gate the chooser disables the system shade
 * (DISABLE_EXPAND), and a pull on the status bar went nowhere. In user 0 only, this takes the pull before anything
 * else sees it and streams it to the chooser: start past the touch slop, a move at most every 16 ms, then end (with
 * the velocity) or cancel. The gate's own shade follows the finger and settles by its own drag rules.
 */
private fun Modifier.nowhereGatePull(
    context: Context,
    touchSlop: Float,
    shadeDisabled: () -> Boolean,
): Modifier =
    pointerInput(Unit) {
        awaitEachGesture {
            awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            val down = currentEvent.motionEvent
            if (
                down == null ||
                    !shadeDisabled() ||
                    android.app.ActivityManager.getCurrentUser() != 0
            ) {
                return@awaitEachGesture
            }
            val downY = down.rawY
            val pull = down.downTime
            var seq = 0
            var started = false
            var ended = false
            var lastMove = 0L
            fun send(phase: String, dy: Float, vy: Float) {
                try {
                    seq++
                    val i =
                        android.content.Intent("com.nowhere.chooser.action.GATE_SHADE_PULL")
                            .setPackage("com.nowhere.chooser")
                            .addFlags(android.content.Intent.FLAG_RECEIVER_FOREGROUND)
                            .putExtra("phase", phase)
                            .putExtra("dy", dy)
                            .putExtra("vy", vy)
                            .putExtra("pull", pull)
                            .putExtra("seq", seq)
                    context.sendBroadcastAsUser(i, android.os.UserHandle.SYSTEM)
                    if (phase != "move") {
                        android.util.Log.i(
                            "StatusBarRoot",
                            "Nowhere: gate shade pull " + phase + " sent (NWP-20261215-04)",
                        )
                    }
                } catch (e: Exception) {
                    android.util.Log.w(
                        "StatusBarRoot",
                        "Nowhere: gate shade pull not sent: " + e.javaClass.simpleName,
                    )
                }
            }
            val vt = android.view.VelocityTracker.obtain()
            try {
                vt.addMovement(down)
                while (true) {
                    val event = awaitPointerEvent(pass = PointerEventPass.Initial)
                    // null when the gesture was taken away (a cancel): the finally below says so
                    val m = event.motionEvent
                    val up = event.changes.none { it.pressed }
                    if (m != null) {
                        vt.addMovement(m)
                        val dy = m.rawY - downY
                        if (up) {
                            if (started && m.actionMasked == MotionEvent.ACTION_UP) {
                                vt.computeCurrentVelocity(1000)
                                send("end", dy, vt.yVelocity)
                                ended = true
                            }
                        } else {
                            if (!started && dy > touchSlop) {
                                started = true
                                send("start", dy, 0f)
                            }
                            if (started && m.eventTime - lastMove >= 16L) {
                                lastMove = m.eventTime
                                send("move", dy, 0f)
                            }
                        }
                    }
                    if (started) event.changes.forEach { it.consume() }
                    if (up) break
                }
            } finally {
                if (started && !ended) send("cancel", 0f, 0f)
                vt.recycle()
            }
        }
    }

/** Helper to dispatch a copy of the MotionEvent and consume all PointerChanges. */
'''),
]
for name, a, _ in edits:
    n = s.count(a)
    if n != 1:
        sys.exit("anchor %s found %d times, want 1 -- StatusBarRoot changed, re-check the patch" % (name, n))
if not os.path.exists(root + ".diaspore-orig"):
    shutil.copyfile(root, root + ".diaspore-orig")
for _, a, b in edits:
    s = s.replace(a, b, 1)
open(root, "w").write(s)
print("patched StatusBarRoot: a status bar pull at the gate streams to the gate's shade (QPR2 status bar)")
PY
}
if grep -q "NWP-20261215-04" "$F"; then echo "already applied (no change)"; compose_half; exit; fi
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
compose_half
echo "applied NWP-20261215-04 systemui-gate-shade-pull"
