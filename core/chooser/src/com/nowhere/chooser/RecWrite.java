package com.nowhere.chooser;

import android.app.AppOpsManager;
import android.content.ContentUris;
import android.content.Context;
import android.net.Uri;

/** What an answer of the call-log or the Telephony provider proves, for the classes that apply the agent's
 *  merge plans (RecCallApply, RecSmsApply).
 *
 *  WHY. A session whose profile owns no SIM of this phone runs under no_outgoing_calls and no_sms (#158,
 *  ChooserActivity.blockOutboundTelephony). With them Android refuses the app-ops that read and write the call log and
 *  Messages to EVERY app of that user, system apps too, and a refused caller gets no exception: a query answers an
 *  EMPTY cursor, an insert the table's uri with /0 at its end, a delete or an update 0. Read as an ordinary answer that
 *  is "not there yet, now inserted". The agent then took calls and texts that were never written for rows of this phone,
 *  found them gone at the next save and recorded them as deleted, for every phone of the profile (2026-12-25).
 *
 *  So: a plan is applied only while the ops are allowed (allowed), an insert counts only when its answer names a row
 *  (row), and the DONE line says how many of the plan's rows a look-up found afterwards.
 *
 *  That fifth count needs the agent's half, a later slice of the same series. An agent without it refuses the line with
 *  ERR (recWireCounts) and keeps the plan and the base: nothing is recorded as deleted, and the next plan starts over. */
final class RecWrite {
    private RecWrite() {}

    /** Whether Android lets this process use every one of these ops in this user now. An op that cannot be checked reads
     *  as refused: a refused pass is counted failed and comes back with the next plan, while a pass whose look-ups are
     *  refused and whose writes are not would insert every row a second time. */
    static boolean allowed(Context ctx, String... ops) {
        try {
            AppOpsManager ao = ctx.getSystemService(AppOpsManager.class);
            if (ao == null) return false;
            for (String op : ops) {
                int m = ao.unsafeCheckOpNoThrow(op, android.os.Process.myUid(), ctx.getPackageName());
                if (m == AppOpsManager.MODE_IGNORED || m == AppOpsManager.MODE_ERRORED) return false;
            }
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    /** Whether an insert's answer names a row: a uri that ends in an id above 0. A refused insert ends in /0. */
    static boolean row(Uri u) {
        if (u == null) return false;
        try {
            return ContentUris.parseId(u) > 0;
        } catch (RuntimeException e) {
            return false; // the last path segment is no number
        }
    }
}
