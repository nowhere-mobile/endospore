#!/bin/bash
# NWP-20261206-30 -- a pull-down on the status bar at the gate opens the gate's own shade.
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
# WHAT IT DOES. In that disabled branch, in user 0 only, the status bar keeps the gesture: on a downward move past the
# touch slop it sends the chooser ONE explicit broadcast (com.nowhere.chooser.action.GATE_SHADE_PULL, package
# com.nowhere.chooser, user 0) per pull, and logs `Nowhere: gate shade pull sent (NWP-20261206-30)`. The chooser's
# GateShadePullReceiver (exported only behind android.permission.STATUS_BAR_SERVICE, a signature permission SystemUI
# holds) opens the gate's shade when the gate is the foreground screen and its own layout is shown
# (GateShade.pullOpens, then openGateShade's own guard). The shade slides open; it does not follow the finger from the
# status bar (a later slice would have to stream the drag). The system shade stays disabled; nothing changes in a
# session (any user other than 0), where the system shade works as before.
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
# `system`. Idempotent (the work id is its marker); each anchor must occur exactly once, else it refuses and changes
# nothing. A pristine copy is kept as <file>.diaspore-orig, written only after both anchors are found.
#
# Usage: systemui-gate-shade-pull.sh [TREE]   (default: /mnt/build/lineage)
set -euo pipefail
TREE="${1:-/mnt/build/lineage}"
F="$TREE/frameworks/base/packages/SystemUI/src/com/android/systemui/statusbar/phone/PhoneStatusBarViewController.kt"
[ -f "$F" ] || { echo "not found: $F" >&2; exit 1; }
if grep -q "NWP-20261206-30" "$F"; then echo "already applied (no change)"; exit 0; fi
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
    '        // Nowhere (NWP-20261206-30): at the gate the chooser disables the system shade (DISABLE_EXPAND), so a\n'
    '        // pull on the status bar was dropped below. In user 0 only, a downward pull past the touch slop sends the\n'
    '        // chooser one broadcast per pull, and the gate opens its own shade. The status bar keeps the gesture.\n'
    '        private var nowhereDownY = -1f\n'
    '        private var nowhereSent = false\n'
    '\n'
    '        private fun nowhereGatePull(event: MotionEvent): Boolean {\n'
    '            if (android.app.ActivityManager.getCurrentUser() != 0) return false\n'
    '            when (event.actionMasked) {\n'
    '                MotionEvent.ACTION_DOWN -> {\n'
    '                    nowhereDownY = event.rawY\n'
    '                    nowhereSent = false\n'
    '                }\n'
    '                MotionEvent.ACTION_MOVE -> {\n'
    '                    if (nowhereDownY >= 0f && !nowhereSent && event.rawY - nowhereDownY > touchSlop) {\n'
    '                        nowhereSent = true\n'
    '                        try {\n'
    '                            val i = android.content.Intent("com.nowhere.chooser.action.GATE_SHADE_PULL")\n'
    '                                .setPackage("com.nowhere.chooser")\n'
    '                                .addFlags(android.content.Intent.FLAG_RECEIVER_FOREGROUND)\n'
    '                            mView.context.sendBroadcastAsUser(i, android.os.UserHandle.SYSTEM)\n'
    '                            Log.i(TAG, "Nowhere: gate shade pull sent (NWP-20261206-30)")\n'
    '                        } catch (e: Exception) {\n'
    '                            Log.w(TAG, "Nowhere: gate shade pull not sent: " + e.javaClass.simpleName)\n'
    '                        }\n'
    '                    }\n'
    '                }\n'
    '                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {\n'
    '                    nowhereDownY = -1f\n'
    '                }\n'
    '            }\n'
    '            return true\n'
    '        }\n')
hook = (gate +
    '                // Nowhere (NWP-20261206-30): at the gate, a pull opens the gate\'s own shade instead.\n'
    '                if (nowhereGatePull(event)) return true\n')
shutil.copyfile(f, f + ".diaspore-orig")
s = s.replace(field, helper, 1).replace(gate, hook, 1)
open(f, "w").write(s)
print("patched PhoneStatusBarViewController: a status bar pull at the gate opens the gate's shade")
PY
echo "applied NWP-20261206-30 systemui-gate-shade-pull"
