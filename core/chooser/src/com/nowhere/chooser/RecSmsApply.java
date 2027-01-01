package com.nowhere.chooser;

import android.app.AppOpsManager;
import android.content.ContentResolver;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.provider.Telephony;
import java.util.Collections;

/** NWP-20261228-07 (convergence slice 4, the chooser's SMS half; docs/multi-device-convergence.md 6.3 "Who does
 *  what"): at sign-in, after TelIngest has delivered this session's sealed texts and RecCallApply has applied the call
 *  plan, apply the SMS plan the agent serves at GET-REC-TEXT-PLAN to this roamed user's Messages, through the Telephony
 *  provider -- never a write to mmssms.db. RecCallApply's twin. The agent decides (it merges the #rec text records of
 *  every handset and answers NONE when no plan exists: the plan file exists only after a NOWHERE_CONVERGE=1 sign-in, so
 *  on measure or off nothing is written here); this class only carries out the ops, in the order deletes, flags (read,
 *  seen, locked), inserts, then reports the counts with REC-TEXT-PLAN-DONE. It never asks for the mms plan: an MMS
 *  insert needs TelIngest's parts path, a later slice.
 *
 *  Runs IN the roamed user (CredentialService's non-live telingest start). ensureSmsWrite and ensureSmsRead give the
 *  chooser the write op and READ_SMS, so a query is authoritative. An insert is verified first: a text already in
 *  Messages is not inserted again, and a look-up that did not complete is a failure, never "absent". Nothing retries: a
 *  failed op is counted, and the agent's next plan carries it again.
 *
 *  WHAT COUNTS AS DONE: as RecCallApply (RecWrite), for the ops that read and write Messages. A text stored but not
 *  shown to this session (the provider can hide a row that names no SIM) is inserted, not failed and not in the fifth
 *  count: the plan is done, so it is not written twice, and the agent does not take it for a row of this phone. The one
 *  log line holds the five counts only -- never an address, a body, a time or an exception message (a provider's message
 *  can quote the selection). */
final class RecSmsApply {
    private RecSmsApply() {}

    static void run(Context ctx) {
        RecSmsPlan.Plan plan = RecSmsPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-TEXT-PLAN\nsms\n", 10_000));
        if (plan == null) return;
        TelIngest.ensureSmsWrite(ctx);
        TelIngest.ensureSmsRead(ctx);
        ContentResolver cr = ctx.getContentResolver();
        Uri uri = Telephony.Sms.CONTENT_URI;
        long ins = 0, del = 0, flg = 0, failed = 0, seen = 0;
        if (!RecWrite.allowed(ctx, AppOpsManager.OPSTR_READ_SMS, AppOpsManager.OPSTR_WRITE_SMS)) {
            failed = plan.deletes.size() + plan.flags.size() + plan.inserts.size();
            plan = new RecSmsPlan.Plan(Collections.emptyList(), Collections.emptyList(), Collections.emptyList());
        }
        for (RecSmsPlan.Op o : plan.deletes) {
            try {
                int n = cr.delete(uri, RecSmsPlan.where(o), RecSmsPlan.args(o));
                if (n > 0) del += n; else if (!Boolean.FALSE.equals(present(cr, uri, o))
                        || !RecWrite.allowed(ctx, AppOpsManager.OPSTR_READ_SMS, AppOpsManager.OPSTR_WRITE_SMS)) failed++;
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecSmsPlan.Op o : plan.flags) {
            try {
                ContentValues v = new ContentValues();
                putInt(v, Telephony.Sms.READ, o.read);
                putInt(v, Telephony.Sms.SEEN, o.seen);
                putInt(v, Telephony.Sms.LOCKED, o.locked);
                flg += cr.update(uri, v, RecSmsPlan.where(o), RecSmsPlan.args(o));
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecSmsPlan.Op o : plan.inserts) {
            try {
                Boolean present = present(cr, uri, o);
                if (present == null) { failed++; continue; }
                if (present) continue;
                ContentValues v = new ContentValues();
                putInt(v, Telephony.Sms.TYPE, o.type);
                v.put(Telephony.Sms.ADDRESS, RecSmsPlan.text(o.address));
                putInt(v, Telephony.Sms.DATE, o.date);
                putInt(v, Telephony.Sms.DATE_SENT, o.dateSent);
                v.put(Telephony.Sms.BODY, RecSmsPlan.text(o.body));
                putInt(v, Telephony.Sms.READ, o.read);
                putInt(v, Telephony.Sms.SEEN, o.seen);
                putInt(v, Telephony.Sms.LOCKED, o.locked);
                if (RecWrite.row(cr.insert(uri, v))) ins++; else failed++;
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecSmsPlan.Op o : plan.inserts) if (Boolean.TRUE.equals(present(cr, uri, o))) seen++;
        DaemonSocket.roundTrip("REC-TEXT-PLAN-DONE\nsms\t" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\t" + seen + "\n", 10_000);
        android.util.Log.i("NowhereChooser", "rec sms plan: inserted " + ins + ", deleted " + del + ", flagged " + flg
                + ", failed " + failed + ", seen " + seen);
    }

    /** TRUE a row with the op's five identity fields is in Messages, FALSE the query completed with none, null the
     *  look-up did not complete (no cursor, or a throw while the provider churns at sign-in). */
    private static Boolean present(ContentResolver cr, Uri uri, RecSmsPlan.Op o) {
        try (Cursor c = cr.query(uri, new String[]{ Telephony.Sms._ID }, RecSmsPlan.where(o), RecSmsPlan.args(o),
                null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }

    /** Put an integer field: its value as a long, or its decimal text when it is past a long's range; a NULL field
     *  (`-`) as NULL. The insert keeps NULL too, so the stored row matches the identity where() looks it up by. */
    private static void putInt(ContentValues v, String col, String field) {
        String s = RecSmsPlan.nul(field);
        if (s == null) {
            v.putNull(col);
            return;
        }
        try {
            v.put(col, Long.parseLong(s));
        } catch (NumberFormatException e) {
            v.put(col, s);
        }
    }
}
