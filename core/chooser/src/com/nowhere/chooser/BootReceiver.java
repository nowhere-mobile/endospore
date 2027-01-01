package com.nowhere.chooser;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/**
 * Launches the blind-login chooser once the device finishes booting -- the login front door.
 *
 * Safe by construction: a fresh boot lands on the gate with an EMPTY roaming tmpfs -- there is no
 * auto-restore (the Arc-1 baked-identity baseline is gone), and launcher3 stays a fallback home, so a
 * failure here can't bootloop or strand the device. The restore happens only on an explicit blind login.
 */
public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        // USER-0 ONLY (#50/#96 root cause, proven on FP3 2026-07-03): Android delivers BOOT_COMPLETED to a
        // user EVERY time it is started+unlocked -- so this fired INSIDE the roamed user on every login and
        // cold-resume (am_proc_start: [11,...,broadcast,{...BootReceiver}]) and launched the chooser's login
        // form over the session's launcher for ~1.5s (THE resume/login "gate flash"). The gate is user 0's
        // front door; in any other user this receiver must do nothing.
        if (android.os.UserHandle.myUserId() != 0) return;
        if (Intent.ACTION_BOOT_COMPLETED.equals(intent.getAction())) {
            final Context app = context.getApplicationContext();
            // Bring the gate up IMMEDIATELY -- never wait on the wipe (no home-flash, and no ANR if it stalls).
            // NO_ANIMATION + bring-to-front: come up at once over launcher3 (shown at boot_completed).
            Intent i = new Intent(app, ChooserActivity.class);
            i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK
                    | Intent.FLAG_ACTIVITY_NO_ANIMATION
                    | Intent.FLAG_ACTIVITY_REORDER_TO_FRONT);
            app.startActivity(i);
            // BOOT SCREEN (2026-07-13): SystemUI does a one-shot goToSleep a few seconds into boot (the kiosk
            // disables the keyguard, so nothing holds the display awake), dozing the screen and leaving this
            // freshly launched gate behind a BLACK screen until a power press. Wake it after that sleep so boot
            // lands on a visible gate. (Persistent process -> the delayed wake survives this receiver returning.)
            ChooserActivity.scheduleBootWake(app);
            // NWP-20260824-03: an alarm does not survive a reboot, so re-arm the OTA wake here. NowhereApp
            // also arms on process birth; both are idempotent and either alone is sufficient.
            try { OtaWakeReceiver.arm(app); }
            catch (Throwable t) { android.util.Log.w("NowhereChooser", "boot: ota wake arm", t); }
            // Wipe leftover roamed users OFF the main thread (#47): the wipe makes BLOCKING daemon socket calls
            // (cleanUserStorage -> pollDaemon, up to 5s each), and running them inline on this receiver's main
            // thread froze the gate into a 5s ANR ("nowhere isn't responding") whenever the daemon was slow to
            // answer right after boot. goAsync keeps the process alive until the background wipe finishes; the
            // gate's onResume orphan-sweep (#73) is a second net if the process dies mid-wipe.
            final PendingResult pr = goAsync();
            new Thread(() -> {
                try {
                    // DIA-20260807-09: Bluetooth FIRST, and unconditionally. Until now the only boot-time BT
                    // clear was a side effect of removeUser below -- so it ran late (the gate is already
                    // drawing, the radio already live) and only if a leftover user existed. Neither holds
                    // after a battery death. Cheap when there is nothing to do: the adapter is usually off
                    // this early, so no stack toggle is needed.
                    ChooserActivity.btWipe();
                    // DIA-20260807-15: and the device locale, for the same reason and the same case -- after
                    // a battery death no reap ever ran, so the gate would come up in the departed language.
                    ChooserActivity.revertDeviceLocale();
                    // DIA-20260815-12 (#110): and the user-switch session messages, for the same reason and
                    // one more. They live on user 0's DO admin in /data/system/device_policies.xml, which is
                    // OUTSIDE every user -- and wipeLeftoverRoamedUsers below works by removing a USER, so it
                    // has never reached them. Historically the welcome carried the profile NAME, which then
                    // survived power-off, the boot-wipe and every reap, and was readable on any boot with no
                    // credential. The messages are nameless as of this change, so this clear is what heals a
                    // device that is ALREADY carrying one; without it only a factory reset would.
                    clearSessionMessages(app);
                    wipeLeftoverRoamedUsers(app); // P2: amnesiac-on-(unclean)-power-off + free the tight 4-user cap
                    // #135 B5: telephony amnesia backstop -- erase any SMS/MMS or CallLog row the framework wrote
                    // that outlived a reboot (user 0 keeps no telephony history); TelScrub.sms spares raw rows still in
                    // flight or undelivered (NWP-20260927-10) until 24 h after the gate first saw them
                    // (NWP-20261108-10). The su:s0 janitor (nowhere_gate.sh), run earlier at
                    // sys.boot_completed, leaves raw alone -- it can hold this boot's undelivered texts -- and VACUUMs.
                    TelScrub.all(app);
                    // DIA-20260816-04 (amnesia audit fixes 4-7): LAST, and that ordering is the point.
                    // wipeLeftoverRoamedUsers above calls removeUser, and removeUser MINTS dropbox entries
                    // naming the slot it just erased -- the audit measured all 1,000 entries landing at
                    // 39-54s uptime, i.e. the wipe generating the very records this sweep removes. Running
                    // the sweep before the removals would delete the old ones and leave the fresh ones.
                    ChooserActivity.bootSweep();
                } finally {
                    pr.finish();
                }
            }, "nowhere-boot-wipe").start();
        }
    }

    /**
     * P2 (DIA-20260625-12, docs/resumable-session.md): on every boot, crypto-shred any leftover roamed user.
     *
     * With the resumable model the roamed user is NON-ephemeral, so a clean logoff removes it but an UNCLEAN
     * power-off (battery death) — or a cold-locked idle session that was never logged off — leaves its encrypted
     * /data on disk across the reboot. This restores the amnesiac "nothing physically kept" guarantee for the
     * OFF state, and, just as importantly, frees the device's tight max-users cap (1 system + only 3 secondary
     * here): leftover non-ephemeral users otherwise pile up and break sign-in (createAndManageUser fails).
     *
     * A fresh boot never has a LIVE roamed session — the gate is the boot state and the .roamsession marker
     * lives in the power-off-cleared tmpfs — so every leftover device-owner-managed secondary user is removed here.
     * SUPERSEDED (NWP-20270107-26): that sentence holds for a power-on only. When Android restarts without a
     * power-off, BOOT_COMPLETED comes again while the login daemon runs on, and it may still save, sign out or
     * cold-lock a user listed here. The wipe asks the daemon first; see the comment above wipeLeftoverRoamedUsers.
     * SUPERSEDED (NWP-20261014-22): the clause "can't race a login (none has happened yet)" was wrong. The gate is
     * HOME and accepts a sign-in while this thread runs, so a user a sign-in has created, or is creating, can be
     * listed here. The wipe skips a user while ChooserActivity.isLoginInProgress() and any uid in
     * ChooserActivity.sCreatedThisBoot, leaving it to the #73 parked sweep, and cleans a user's storage only after
     * removeUser was accepted. The store still holds each profile's
     * last-sealed state, so the next login restores it; only post-last-sync changes from an unclean shutdown
     * are lost, which is the amnesiac contract.
     */
    /**
     * DIA-20260815-12 (#110): clear the user-switch session messages on every boot, unconditionally.
     *
     * These are DO policy state on user 0, not per-user state, so nothing in the reap or the boot-wipe has
     * ever touched them — only a factory reset did. That mattered because the welcome string used to embed
     * the profile name ("Welcome back, <name> · last active <rel>"), giving a seized handset a plaintext
     * identity that outlived every wipe. Combined with a name+passphrase-derived value elsewhere on disk it
     * also completed an offline passphrase oracle (see docs/amnesia-poweroff-audit.md).
     *
     * Unconditional and cheap: user 0 has no session worth a custom message at boot, so clearing is always
     * correct. Best-effort by design — a failure here must never block the wipes that follow.
     */
    private void clearSessionMessages(Context context) {
        try {
            android.app.admin.DevicePolicyManager dpm = (android.app.admin.DevicePolicyManager)
                    context.getSystemService(Context.DEVICE_POLICY_SERVICE);
            if (dpm == null || !dpm.isDeviceOwnerApp(context.getPackageName())) return;
            android.content.ComponentName admin = new android.content.ComponentName(context, AdminReceiver.class);
            dpm.setStartUserSessionMessage(admin, null);
            dpm.setEndUserSessionMessage(admin, null);
            android.util.Log.i("NowhereChooser", "boot-wipe: cleared session messages (#110)");
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "clearSessionMessages", t);
        }
    }

    /**
     * The boot wipe; what it is for stands above clearSessionMessages. NWP-20270107-26: after an Android restart
     * without a power-off the login daemon may still serve a leftover user, and the person may just have resumed one.
     * So, behind the two sign-in skips, each user goes through these steps, in this order:
     *   a. While a RESUME runs, claim the user's cold lock. The RESUME holds the daemon's session lock, so the claim
     *      waits for its end, 15 s at most. After a wrong entry the claim answers OK and the parked session is given
     *      up, as at every reboot: whoever types wrong entries must not hold the wipe off.
     *   b. Leave a user that a resume holds, unless a claim for this user answered OK. After an OK no resume of this
     *      user can land any more, so the wipe goes on although the gate's own flag may stay up for a moment. Without
     *      an OK the session may be a live one again. This look comes before the question, because a CLAIM-LEFTOVER
     *      made after the resume landed would hold back that session's saves and its sign-out for three minutes.
     *   c. Ask CLAIM-LEFTOVER (the replies: ColdWipeGate). It comes before d: with QUEUED and BUSY the user stays, and
     *      its cold lock has to stay with it.
     *   d. Claim the cold lock, whatever it answers: that gives the lock up and drops the session's wallet (decided
     *      2026-10-20, docs/product-decisions.md, "a cold-lock wipe removes the wiped session's wallet at once").
     *   e. Look for a resume once more: the question can wait 10 s for a save, long enough for a resume to land.
     *   f. Remove the user, and withdraw the gate's offer to resume it.
     * A user that b, c or e leaves is the parked sweep's (ChooserActivity.reapOrphanSecondaryUsers), which begins when
     * the gate starts: it asks on, or keeps the cold-locked one for its owner.
     */
    private void wipeLeftoverRoamedUsers(Context context) {
        try {
            android.app.admin.DevicePolicyManager dpm = (android.app.admin.DevicePolicyManager)
                    context.getSystemService(Context.DEVICE_POLICY_SERVICE);
            if (dpm == null || !dpm.isDeviceOwnerApp(context.getPackageName())) return;
            android.content.ComponentName admin = new android.content.ComponentName(context, AdminReceiver.class);
            for (android.os.UserHandle uh : dpm.getSecondaryUsers(admin)) {
                int uid = uh.getIdentifier();
                if (ChooserActivity.isLoginInProgress()) {
                    android.util.Log.i("NowhereChooser", "boot-wipe: skip user " + uid + " -- a sign-in is in progress; the #73 parked sweep retries");
                    continue;
                }
                if (ChooserActivity.sCreatedThisBoot.contains(uid)) {
                    android.util.Log.i("NowhereChooser", "boot-wipe: skip user " + uid + " -- created by a sign-in this boot; the #73 parked sweep retries");
                    continue;
                }
                // a: a RESUME that runs holds the daemon's session lock; the claim waits for its end.
                boolean lockClaimed = ChooserActivity.isResumeInProgress()
                        && ColdWipeGate.claimed(ChooserActivity.claimParkedForWipe(uid));
                // b: a resume may have made this a live session again.
                if (!lockClaimed && ChooserActivity.resumeHolds(uid)) {
                    android.util.Log.i("NowhereChooser", "boot-wipe: skip user " + uid + " -- a resume runs or has landed (NWP-20270107-26)");
                    continue;
                }
                // c: does the daemon still serve this user?
                String reply = ChooserActivity.claimLeftover(uid);
                if (!ColdWipeGate.bootWipeMayRemove(reply)) {
                    android.util.Log.i("NowhereChooser", "boot-wipe: skip user " + uid + " -- the daemon answered " + reply + "; the #73 parked sweep asks on (NWP-20270107-26)");
                    continue;
                }
                // d: give up its cold lock and drop its wallet, whatever the claim answers.
                if (ColdWipeGate.claimed(ChooserActivity.claimParkedForWipe(uid))) lockClaimed = true;
                // e: a resume can have landed while c waited for a save.
                if (!lockClaimed && ChooserActivity.resumeHolds(uid)) {
                    android.util.Log.i("NowhereChooser", "boot-wipe: skip user " + uid + " -- a resume landed during the question (NWP-20270107-26)");
                    continue;
                }
                // f: the removal.
                boolean ok = dpm.removeUser(admin, uh);
                android.util.Log.i("NowhereChooser", "boot-wipe: removeUser " + uid + " ok=" + ok);
                if (ok) ChooserActivity.withdrawResumeOffer(uid); // the gate may show "Welcome back" for this user
                if (ok) ChooserActivity.noteLeftoverRemoved(uid);
                // removeUser leaves /data/system_ce/<uid> behind; rm it so a reused uid can't inherit the stale,
                // key-mismatched CE and crash system_server on unlock (DIA-20260625-13). Only after an accepted
                // removal: cleanstorage rm's the FBE trees without checking the user is gone (NWP-20261011-38).
                if (ok) ChooserActivity.cleanUserStorage(uid);
                else android.util.Log.w("NowhereChooser", "boot-wipe: removeUser " + uid + " refused -- storage NOT cleaned");
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "boot-wipe", t);
        }
    }
}
