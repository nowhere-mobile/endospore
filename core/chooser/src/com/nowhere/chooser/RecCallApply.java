package com.nowhere.chooser;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.provider.CallLog;

/** NWP-20261225-05 (convergence slice 3, chooser half; docs/multi-device-convergence.md 6.3 "Who does what"): at
 *  sign-in, after TelIngest has delivered this session's sealed calls, apply the call plan the agent serves at
 *  GET-REC-PLAN to this roamed user's call log, through the provider -- never a write to its database. The agent
 *  decides (it merges the #rec call records of every handset and answers NONE when convergence is off); this class
 *  only carries out the ops, in the order deletes, read flags, inserts, then reports the counts with REC-PLAN-DONE.
 *
 *  Runs IN the roamed user (CredentialService's non-live telingest start), so a query works and is authoritative once
 *  ensureCallLogGrant holds READ_CALL_LOG. An insert is verified first: a call already in the log (TelIngest may have
 *  just inserted it) is not inserted again, and a look-up that did not complete is a failure, never "absent". Nothing
 *  retries: a failed op is counted, and the agent's next plan carries it again. The one log line holds the four
 *  counts only -- never a number, a time or an exception message (a provider's message can quote the selection). */
final class RecCallApply {
    private RecCallApply() {}

    static void run(Context ctx) {
        RecCallPlan.Plan plan = RecCallPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-PLAN\n", 10_000));
        if (plan == null) return;
        TelIngest.ensureCallLogGrant(ctx);
        ContentResolver cr = ctx.getContentResolver();
        Uri uri = CallLog.Calls.CONTENT_URI;
        long ins = 0, del = 0, flg = 0, failed = 0;
        for (RecCallPlan.Op o : plan.deletes) {
            try {
                del += cr.delete(uri, RecCallPlan.where(o), RecCallPlan.args(o));
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecCallPlan.Op o : plan.flags) {
            try {
                ContentValues v = new ContentValues();
                putInt(v, CallLog.Calls.NEW, o.isNew, true);
                putInt(v, CallLog.Calls.IS_READ, o.isRead, true);
                flg += cr.update(uri, v, RecCallPlan.where(o), RecCallPlan.args(o));
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecCallPlan.Op o : plan.inserts) {
            try {
                Boolean present = present(cr, uri, o);
                if (present == null) { failed++; continue; }
                if (present) continue;
                ContentValues v = new ContentValues();
                String number = RecCallPlan.number(o.number);
                if (number != null) v.put(CallLog.Calls.NUMBER, number);
                putInt(v, CallLog.Calls.DATE, o.date, false);
                putInt(v, CallLog.Calls.DURATION, o.duration, false);
                putInt(v, CallLog.Calls.TYPE, o.type, false);
                putInt(v, CallLog.Calls.NEW, o.isNew, false);
                putInt(v, CallLog.Calls.IS_READ, o.isRead, false);
                if (cr.insert(uri, v) != null) ins++; else failed++;
            } catch (Throwable t) {
                failed++;
            }
        }
        DaemonSocket.roundTrip("REC-PLAN-DONE\n" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\n", 10_000);
        android.util.Log.i("NowhereChooser", "rec call plan: inserted " + ins + ", deleted " + del + ", flagged " + flg
                + ", failed " + failed);
    }

    /** TRUE a row with the op's four identity fields is in the log, FALSE the query completed with none, null the
     *  look-up did not complete (no cursor, or a throw while the provider churns at sign-in). */
    private static Boolean present(ContentResolver cr, Uri uri, RecCallPlan.Op o) {
        try (Cursor c = cr.query(uri, new String[]{ CallLog.Calls._ID }, RecCallPlan.where(o), RecCallPlan.args(o),
                null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }

    /** Put an integer field: its value as a long, or its decimal text when it is past a long's range. A NULL field
     *  (`-`) is put as NULL when `keepNull` (a flag update writes what the plan says), else left out (an insert). */
    private static void putInt(ContentValues v, String col, String field, boolean keepNull) {
        String s = RecCallPlan.nul(field);
        if (s == null) {
            if (keepNull) v.putNull(col);
            return;
        }
        try {
            v.put(col, Long.parseLong(s));
        } catch (NumberFormatException e) {
            v.put(col, s);
        }
    }
}
