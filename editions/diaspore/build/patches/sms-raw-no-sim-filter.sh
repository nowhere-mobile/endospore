#!/usr/bin/env bash
# sms-raw-no-sim-filter.sh <build-tree-root> -- NWP-20260929-02, rev 3 NWP-20261123-27. Framework patch to
# TelephonyProvider, BOTH editions.
#
# WHY. SmsProvider filters every query to the SIMs associated with the calling user, and the `raw` table -- the
# framework's own multipart reassembly buffer -- is no exception. The phone process queries `raw` as user 0, and
# with enforce_subscription_user_filter off (both trees build it off) user 0's list is the SIMs linked to user 0,
# or the unlinked ones only when none is. The #176 outbound lock (core/chooser, lockOwnerSimsToBound) links the SIM
# a signed-in profile does not own to user 0; reclaimSimsToGate never clears a user-0 link, and the framework keeps
# a removed SIM's link. While any SIM is linked, every multi-part SMS and MMS notice on an unlinked SIM is stored in
# `raw` and never reassembled; the duplicate check and the unlock and day-in-service scans cannot see its rows
# either. Our subscription-user-filter.sh exempts user 0 only on the path getActiveSubscriptionInfoList takes, not
# this one. docs/backlog.md, "While one SIM is linked to the gate user, the phone never reassembles ...".
# The gate's raw scrub (core/chooser TelScrub.rawSegmentAge, NWP-20261108-10) reads `raw` as the chooser on user 0.
# Filtered, it never sees a segment on a SIM hidden from user 0, so that segment's cleartext has no bound. Decision
# h49 #6 (docs/product-decisions.md, 2026-10-31) widens the scope by that one app: docs/backlog.md, "A multipart
# segment whose siblings never arrive keeps its cleartext on user 0, across power-offs, until the framework ...".
# WHAT. In SmsProvider's query, `raw` is not filtered by SIM links when the caller is the phone or the system
# (TelephonyPermissions.isSystemOrPhone), and from rev 3 when the caller is the gate app: its uid is on user 0, the
# uid's only package is exactly com.nowhere.chooser, and checkSignatures(uid, SYSTEM_UID) is SIGNATURE_MATCH (the
# platform key). Any exception keeps the filter. Every other caller, and every other table, is filtered as before. Not
# canReadRawTable's wider set: LineageOS has no such gate, so any app holding READ_SMS on user 0 would see every
# SIM's in-flight segments. ONE anchor, byte-identical in the GrapheneOS tree (queryInternal) and the LineageOS
# tree (query).
# SECOND HALF (NWP-20261224-34). Android 17 QPR2 puts the same SIM links on the raw table's WRITES. An insert is refused
# when its SIM is not user 0's, so while any SIM is linked to user 0 every text and MMS notice on another SIM is
# refused before it is stored (the insert returns null, and the framework reports a failure to the network). A delete
# marks or removes only the caller's own SIMs' rows, and only for the phone or the system, so the gate's 24-hour raw
# scrub removes nothing. On such a tree (SmsProvider has isCallerSystemOrPhone) the insert of a raw row skips the SIM
# check, both raw deletes skip the SIM filter, and raw/permanentDelete, the one URI the scrub uses, is open to the gate
# app under the query's own test. All three stay closed to every other caller by upstream's own caller check.
# This half has its own marker and is applied, skipped or refused on its own; an older tree has nothing to patch.
# ARTIFACT. TelephonyProvider.apk -> /system/priv-app -> reflash `system`.
# VERIFY. The literals "Nowhere: raw query not filtered by SIM links" and, from rev 3, "Nowhere: raw query not
# filtered for the gate app (h49 #6)" in the built APK's classes.dex, with the control "raw/permanentDelete" (present
# in every build). On a device, `setprop log.tag.SmsProvider VERBOSE` prints the first at the next inbound text and
# the second at the gate's raw scrub. The "ok" this script's run prints in the build log is NOT evidence.
# A tree that carries rev 2 exits 3: revert SmsProvider.java with the printed command, then re-run.
# Endospore: run by editions/endospore/build/build-device.sh (GOS_MANDATED_PATCHES). Diaspore: run by
# editions/diaspore/build/apply-patches.sh.
# Register: docs/framework-patches.md. Suite: editions/diaspore/build/test-sms-raw-no-sim-filter.sh.
# Exit: 0 applied, or already applied; 1 usage, missing file, or failed self-check; 2 anchor drift;
#       3 an older or partial copy of this patch is present (prints the revert command).
set -euo pipefail
T="${1:?usage: sms-raw-no-sim-filter.sh <build-tree-root>}"
PROJ="$T/packages/providers/TelephonyProvider"
REL=src/com/android/providers/telephony/SmsProvider.java
F="$PROJ/$REL"
[ -f "$F" ] || { echo "[sms-raw-no-sim-filter] MISSING $F"; exit 1; }

python3 - "$F" "git -C $PROJ checkout -- $REL" <<'PY'
import os, shutil, sys

path, revert = sys.argv[1], sys.argv[2]
TAG = "[sms-raw-no-sim-filter]"
REV = "3"
MARK = "Nowhere (sms-raw-no-sim-filter rev "
VAR = "nowhereRawUnfiltered"

# Pristine upstream text: GrapheneOS SmsProvider.queryInternal, LineageOS SmsProvider.query.
ANCHOR = """\
        if (qb.getTables().equals(smsTable)) {
            if (selectionBySubIds == null && selectionByEmergencyNumbers == null) {
                // No subscriptions associated with user
                // and no emergency numbers return empty cursor.
                return emptyCursor;
            }
        } else {
            if (selectionBySubIds == null) {
                // No subscriptions associated with user return empty cursor.
                return emptyCursor;
            }
        }
"""

NEW = """\
        // Nowhere (sms-raw-no-sim-filter rev """ + REV + """, NWP-20260929-02, NWP-20261123-27): the raw
        // table is not filtered by SIM links for the phone, the system and the gate's own app. It is
        // the framework's multipart reassembly buffer, and the phone process queries it as user 0.
        // While any SIM is linked to user 0, user 0's view hides every unlinked SIM, so its
        // reassembly, duplicate check and undelivered-message scans cannot see that SIM's rows for as
        // long as it stays hidden. The gate's raw scrub (h49 #6) has the same blind spot. The gate app
        // is the uid on user 0 whose only package is com.nowhere.chooser, signed with the platform key.
        // Any exception keeps the filter. Every other caller, and every other table, is filtered as before.
        final boolean nowhereSystemOrPhone =
                com.android.internal.telephony.TelephonyPermissions.isSystemOrPhone(callingUid);
        boolean nowhereGateApp = false;
        if (match == SMS_RAW_MESSAGE && !nowhereSystemOrPhone
                && android.os.UserHandle.getUserId(callingUid) == android.os.UserHandle.USER_SYSTEM) {
            try {
                final android.content.pm.PackageManager nowherePm = getContext().getPackageManager();
                final String[] nowherePkgs = nowherePm.getPackagesForUid(callingUid);
                nowhereGateApp = nowherePkgs != null && nowherePkgs.length == 1
                        && "com.nowhere.chooser".equals(nowherePkgs[0])
                        && nowherePm.checkSignatures(callingUid, android.os.Process.SYSTEM_UID)
                                == android.content.pm.PackageManager.SIGNATURE_MATCH;
            } catch (Exception e) {
                nowhereGateApp = false;
            }
        }
        final boolean nowhereRawUnfiltered = match == SMS_RAW_MESSAGE
                && (nowhereSystemOrPhone || nowhereGateApp);
        if (nowhereRawUnfiltered) {
            selectionBySubIds = null;
            if (Log.isLoggable(TAG, Log.VERBOSE)) {
                if (nowhereGateApp) {
                    Log.v(TAG, "Nowhere: raw query not filtered for the gate app (h49 #6)");
                } else {
                    Log.v(TAG, "Nowhere: raw query not filtered by SIM links (NWP-20260929-02)");
                }
            }
        }
        if (qb.getTables().equals(smsTable)) {
            if (selectionBySubIds == null && selectionByEmergencyNumbers == null) {
                // No subscriptions associated with user
                // and no emergency numbers return empty cursor.
                return emptyCursor;
            }
        } else if (!nowhereRawUnfiltered) {
            if (selectionBySubIds == null) {
                // No subscriptions associated with user return empty cursor.
                return emptyCursor;
            }
        }
"""

WMARK = "Nowhere (sms-raw writes, NWP-20261224-34)"
WTREE = "    protected boolean isCallerSystemOrPhone(int uid) {\n"
FILTER = """\
                final long rawToken = Binder.clearCallingIdentity();
                String rawFilter = null;
                try {
                    rawFilter = ProviderUtil.getSelectionBySubIds(getContext(),
                            callerUserHandle, TABLE_RAW);
                } finally {
                    Binder.restoreCallingIdentity(rawToken);
                }
                if (rawFilter == null) {
                    return 0;
                }
                where = DatabaseUtils.concatenateWhere(where, rawFilter);
"""
WRITES = [  # what, how often, upstream text, ours
    ("the SIM check of an insert", 1, """\
        if (subId != SubscriptionManager.INVALID_SUBSCRIPTION_ID
                && !TelephonyPermissions.checkSubscriptionAssociatedWithUser(getContext(),
                subId, callerUserHandle, address)) {
            Log.w(TAG, "insertInner: subscription check failed for table "
""".rstrip("\n"), """\
        // """ + WMARK + """: a raw row is stored whatever its SIM is linked to.
        // Upstream lets only the phone and the system insert here (above); a refusal loses the text.
        if (match == SMS_RAW_MESSAGE && Log.isLoggable(TAG, Log.VERBOSE)) {
            Log.v(TAG, "Nowhere: raw insert not checked against SIM links (NWP-20261224-34)");
        }
        if (match != SMS_RAW_MESSAGE && subId != SubscriptionManager.INVALID_SUBSCRIPTION_ID
                && !TelephonyPermissions.checkSubscriptionAssociatedWithUser(getContext(),
                subId, callerUserHandle, address)) {
            Log.w(TAG, "insertInner: subscription check failed for table "
""".rstrip("\n")),
    ("the SIM filter of a raw delete", 2, FILTER, """\
                // Nowhere: not filtered by SIM links; the caller is checked above.
"""),
    ("the caller check of a permanent delete", 1, """\
                if (!isCallerSystemOrPhone(callerUid)) {
                    Log.w(TAG, "deleteInternal: raw table permanent deletion rejected""", """\
                if (!isCallerSystemOrPhone(callerUid) && !nowhereIsGateApp(callerUid)) {
                    Log.w(TAG, "deleteInternal: raw table permanent deletion rejected"""),
    ("the helper's place", 1, "    @VisibleForTesting\n" + WTREE, """\
    /** Nowhere: the gate's own app, by the same test the raw query uses. Any exception says no. */
    private boolean nowhereIsGateApp(int uid) {
        if (android.os.UserHandle.getUserId(uid) != android.os.UserHandle.USER_SYSTEM) return false;
        try {
            final android.content.pm.PackageManager pm = getContext().getPackageManager();
            final String[] pkgs = pm.getPackagesForUid(uid);
            return pkgs != null && pkgs.length == 1 && "com.nowhere.chooser".equals(pkgs[0])
                    && pm.checkSignatures(uid, android.os.Process.SYSTEM_UID)
                            == android.content.pm.PackageManager.SIGNATURE_MATCH;
        } catch (Exception e) {
            return false;
        }
    }

    @VisibleForTesting
""" + WTREE),
]

def put(out, good):
    tmp = path + ".nowhere-tmp"
    with open(tmp, "w", encoding="utf-8", newline="") as f:
        f.write(out)
    with open(tmp, encoding="utf-8", newline="") as f:
        chk = f.read()
    if not good(chk):
        os.remove(tmp)
        print(TAG, "self-check failed -- file left untouched")
        sys.exit(1)
    shutil.copymode(path, tmp)
    os.replace(tmp, path)

def plan(s):
    """The text with the raw writes unfiltered; None when this tree does not filter them."""
    if s.count(WTREE) == 0 and "rawFilter" not in s:
        return None
    for what, n, a, _ in WRITES:
        if s.count(a) != n:
            print(TAG, "WRITES ANCHOR %s matched %d times (want %d) -- upstream changed? aborting" % (what, s.count(a), n))
            sys.exit(2)
    for _, _, a, b in WRITES:
        s = s.replace(a, b)
    return s

def writes(s):
    if s.count(WMARK) == 1 and all(s.count(b) == n for _, n, _, b in WRITES) and "rawFilter" not in s:
        print(TAG, "raw writes already applied -- skipped")
        return
    if s.count(WMARK) or "nowhereIsGateApp" in s:
        print(TAG, "an older or partial copy of the raw-writes half is in", path, "-- refusing to apply over it")
        print(TAG, "revert, then re-run:", revert)
        sys.exit(3)
    out = plan(s)
    if out is None:
        return
    put(out, lambda c: c == out)
    print(TAG, "patched SmsProvider insert and delete: raw not held to SIM links (Android 17 QPR2)")

with open(path, encoding="utf-8", newline="") as f:
    s = f.read()

if s.count(MARK) or s.count(VAR):
    if s.count(NEW) == 1 and s.count(MARK) == 1 and s.count(VAR) == NEW.count(VAR):
        print(TAG, "already applied (rev " + REV + ") -- skipped")
        writes(s)
        sys.exit(0)
    print(TAG, "an older or partial copy of this patch is in", path, "-- refusing to apply over it")
    print(TAG, "revert, then re-run:", revert)
    sys.exit(3)

n = s.count(ANCHOR)
if n != 1:
    print(TAG, "PATCH ANCHOR matched %d times (want 1) -- upstream changed? aborting" % n)
    sys.exit(2)

if s.count(WMARK) or "nowhereIsGateApp" in s:
    print(TAG, "an older or partial copy of this patch is in", path, "-- refusing to apply over it")
    print(TAG, "revert, then re-run:", revert)
    sys.exit(3)
plan(s)  # exits before anything is written when the second half's anchors have moved
out = s.replace(ANCHOR, NEW, 1)
put(out, lambda c: c.count(NEW) == 1 and c.count(ANCHOR) == 0 and c.count(MARK) == 1
    and c.count(VAR) == NEW.count(VAR) and len(c) == len(s) - len(ANCHOR) + len(NEW))
print(TAG, "patched SmsProvider query: raw not filtered by SIM links for the phone/system and the gate app (rev " + REV + ")")
writes(out)
PY
