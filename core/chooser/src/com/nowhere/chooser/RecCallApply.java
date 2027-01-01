package com.nowhere.chooser;

import android.app.AppOpsManager;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.provider.CallLog;
import java.util.Collections;

/** NWP-20261225-05 (convergence slice 3, chooser half; docs/multi-device-convergence.md 6.3 "Who does what"): at
 *  sign-in, after TelIngest has delivered this session's sealed calls, apply the call plan the agent serves at
 *  GET-REC-PLAN to this roamed user's call log, through the provider -- never a write to its database. The agent
 *  decides (it merges the #rec call records of every handset and answers NONE when convergence is off); this class
 *  only carries out the ops, in the order deletes, read flags, inserts, then reports the counts with REC-PLAN-DONE.
 *
 *  Runs IN the roamed user (CredentialService's non-live telingest start), so a query works and is authoritative once
 *  ensureCallLogGrant holds READ_CALL_LOG. An insert is verified first: a call already in the log (TelIngest may have
 *  just inserted it) is not inserted again, and a look-up that did not complete is a failure, never "absent". Nothing
 *  retries: a failed op is counted, and the agent's next plan carries it again.
 *
 *  WHAT COUNTS AS DONE (RecWrite). In a session whose profile owns no SIM of this phone Android refuses the call log
 *  to every app without an error, so when either op is refused nothing is tried and every op is counted failed; an
 *  insert counts only when its answer names a row; a delete that moved nothing is failed unless a look-up finds the row
 *  gone and the ops are still allowed after it. The fifth count is how many of the plan's inserts a look-up finds after
 *  the pass: the agent takes them for rows of this phone only when that is all of them. A flag update that moved nothing
 *  is not counted: the merged set holds the flags whatever this phone stored. The one log line holds the five counts only
 *  -- never a number, a time or an exception message (a provider's message can quote the selection). */
final class RecCallApply {
    private RecCallApply() {}

    static void run(Context ctx) {
        RecCallPlan.Plan plan = RecCallPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-PLAN\n", 10_000));
        if (plan == null) return;
        TelIngest.ensureCallLogGrant(ctx);
        ContentResolver cr = ctx.getContentResolver();
        Uri uri = CallLog.Calls.CONTENT_URI;
        long ins = 0, del = 0, flg = 0, failed = 0, seen = 0;
        if (!RecWrite.allowed(ctx, AppOpsManager.OPSTR_READ_CALL_LOG, AppOpsManager.OPSTR_WRITE_CALL_LOG)) {
            failed = plan.deletes.size() + plan.flags.size() + plan.inserts.size();
            plan = new RecCallPlan.Plan(Collections.emptyList(), Collections.emptyList(), Collections.emptyList());
        }
        for (RecCallPlan.Op o : plan.deletes) {
            try {
                int n = cr.delete(uri, RecCallPlan.where(o), RecCallPlan.args(o));
                if (n > 0) del += n; else if (!Boolean.FALSE.equals(present(cr, uri, o))
                        || !RecWrite.allowed(ctx, AppOpsManager.OPSTR_READ_CALL_LOG, AppOpsManager.OPSTR_WRITE_CALL_LOG)) failed++;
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
                if (RecWrite.row(cr.insert(uri, v))) ins++; else failed++;
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecCallPlan.Op o : plan.inserts) if (Boolean.TRUE.equals(present(cr, uri, o))) seen++;
        DaemonSocket.roundTrip("REC-PLAN-DONE\n" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\t" + seen + "\n", 10_000);
        android.util.Log.i("NowhereChooser", "rec call plan: inserted " + ins + ", deleted " + del + ", flagged " + flg
                + ", failed " + failed + ", seen " + seen);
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
