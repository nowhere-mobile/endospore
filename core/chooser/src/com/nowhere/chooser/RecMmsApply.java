package com.nowhere.chooser;

import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.provider.Telephony;

/** NWP-20261229-07 (convergence slice 4, the chooser's MMS half; docs/multi-device-convergence.md 6.3 "Who does
 *  what"): at sign-in, right after RecSmsApply, apply the MMS plan the agent serves at GET-REC-TEXT-PLAN for the kind
 *  mms to this roamed user's Messages, through the Telephony provider -- never a write to mmssms.db. RecSmsApply's
 *  twin. The agent decides (the plan file exists only after a NOWHERE_CONVERGE=1 sign-in, so on measure or off nothing
 *  is written here); this class only carries out the ops, in the order deletes, flags (read, seen, locked), inserts,
 *  then reports the counts with REC-TEXT-PLAN-DONE.
 *
 *  v1 carries text-only MMS only: the agent's mms.set holds out a media MMS, so an insert whose media field is not `0`
 *  is skipped and counted failed (its part files are v2, after a part-bytes measurement).
 *
 *  A delete removes the pdu row; the provider removes its addr and part rows with it. A delete whose m_id is NULL
 *  matches by msg_box, date and date_sent only (the fallback identity's addr rows and text parts are not columns of
 *  the pdu table), so it is counted first, and more than one match is skipped and counted failed. An insert is
 *  verified first: an MMS already in Messages is not inserted again, and a look-up that did not complete is a failure,
 *  never "absent". It writes the pdu row, then its addr rows, then one text/plain part a text through
 *  TelIngest.insertMmsPart (a NULL text is written empty and then set back to NULL). A failed addr or part write
 *  deletes the pdu row again and counts a failure. Nothing retries: the agent's next plan carries a failed op again.
 *  The one log line holds the four counts only -- never an address, a text, an id or an exception message. */
final class RecMmsApply {
    private RecMmsApply() {}

    static void run(Context ctx) {
        RecMmsPlan.Plan plan = RecMmsPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-TEXT-PLAN\nmms\n", 10_000));
        if (plan == null) return;
        TelIngest.ensureSmsWrite(ctx);
        TelIngest.ensureSmsRead(ctx);
        ContentResolver cr = ctx.getContentResolver();
        Uri uri = Telephony.Mms.CONTENT_URI;
        long ins = 0, del = 0, flg = 0, failed = 0;
        for (RecMmsPlan.Op o : plan.deletes) {
            try {
                if (RecMmsPlan.text(o.mId) == null) {
                    int n = count(cr, uri, o);
                    if (n < 0 || n > 1) { failed++; continue; }
                    if (n == 0) continue;
                }
                del += cr.delete(uri, RecMmsPlan.where(o), RecMmsPlan.args(o));
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecMmsPlan.Op o : plan.flags) {
            try {
                ContentValues v = new ContentValues();
                putInt(v, "read", o.read);
                putInt(v, "seen", o.seen);
                putInt(v, "locked", o.locked);
                flg += cr.update(uri, v, RecMmsPlan.where(o), RecMmsPlan.args(o));
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecMmsPlan.Op o : plan.inserts) {
            Uri made = null;
            try {
                if (!"0".equals(o.media)) { failed++; continue; }
                Boolean present = present(cr, uri, o);
                if (present == null) { failed++; continue; }
                if (present) continue;
                made = cr.insert(uri, pdu(ctx, o));
                if (made == null) { failed++; continue; }
                if (children(ctx, cr, ContentUris.parseId(made), o)) { ins++; made = null; continue; }
                failed++;
            } catch (Throwable t) {
                failed++;
            } finally {
                if (made != null) drop(cr, made);
            }
        }
        DaemonSocket.roundTrip("REC-TEXT-PLAN-DONE\nmms\t" + ins + "\t" + del + "\t" + flg + "\t" + failed + "\n", 10_000);
        android.util.Log.i("NowhereChooser", "rec mms plan: inserted " + ins + ", deleted " + del + ", flagged " + flg
                + ", failed " + failed);
    }

    /** The pdu row of an insert: the seven scalar wire columns as they are (NULL stays NULL, so the stored row matches
     *  where()), and what TelIngest.deliverMms sets for a text-only MMS: m_type RETRIEVE_CONF, multipart/related,
     *  text_only 1. The thread is the one of its correspondents (FROM for the inbox, else TO and CC); no subject, no
     *  subscription and no new message id are invented. */
    private static ContentValues pdu(Context ctx, RecMmsPlan.Op o) {
        ContentValues v = new ContentValues();
        v.put("m_id", RecMmsPlan.text(o.mId));
        putInt(v, "msg_box", o.msgBox);
        putInt(v, "date", o.date);
        putInt(v, "date_sent", o.dateSent);
        putInt(v, "read", o.read);
        putInt(v, "seen", o.seen);
        putInt(v, "locked", o.locked);
        v.put("m_type", 132);   // PduHeaders.MESSAGE_TYPE_RETRIEVE_CONF, as deliverMms
        v.put("ct_t", "application/vnd.wap.multipart.related");
        v.put("text_only", 1);
        java.util.HashSet<String> recips = new java.util.HashSet<>();
        boolean inbox = "1".equals(o.msgBox);
        for (RecMmsPlan.Addr a : RecMmsPlan.addrs(o.addrs)) {
            boolean mine = inbox ? "137".equals(a.type) : "151".equals(a.type) || "130".equals(a.type);
            if (mine && a.address != null && !a.address.isEmpty() && !"insert-address-token".equals(a.address)) {
                recips.add(a.address);
            }
        }
        if (!recips.isEmpty()) {
            try {
                long thread = Telephony.Threads.getOrCreateThreadId(ctx, recips);
                if (thread > 0) v.put("thread_id", thread);
            } catch (Throwable ignore) {} // as deliverMms: the row is still written, outside a thread
        }
        return v;
    }

    /** Write an inserted pdu's addr rows (charset 106, UTF-8) and its text parts; false at the first that fails. */
    private static boolean children(Context ctx, ContentResolver cr, long id, RecMmsPlan.Op o) {
        Uri addrUri = Uri.parse("content://mms/" + id + "/addr");
        for (RecMmsPlan.Addr a : RecMmsPlan.addrs(o.addrs)) {
            ContentValues v = new ContentValues();
            v.put("address", a.address);
            putInt(v, "type", a.type);
            v.put("charset", 106);
            if (cr.insert(addrUri, v) == null) return false;
        }
        java.util.List<String> texts = RecMmsPlan.texts(o.texts);
        for (int k = 0; k < texts.size(); k++) {
            String t = texts.get(k);
            byte[] bytes = t == null ? new byte[0] : t.getBytes(java.nio.charset.StandardCharsets.UTF_8);
            if (!TelIngest.insertMmsPart(ctx, id, k, "text/plain", "", bytes, TelSub.NO_SUB)) return false;
            if (t == null && !nullText(cr, id, k)) return false;
        }
        return true;
    }

    /** Set part seq k of pdu id back to a NULL text (insertMmsPart wrote it empty); true when exactly one row moved. */
    private static boolean nullText(ContentResolver cr, long id, int k) {
        ContentValues v = new ContentValues();
        v.putNull("text");
        return cr.update(Uri.parse("content://mms/" + id + "/part"), v, "seq=?", new String[]{ String.valueOf(k) }) == 1;
    }

    /** Delete an inserted pdu row again (the provider removes its addr and part rows with it). */
    private static void drop(ContentResolver cr, Uri made) {
        try { cr.delete(made, null, null); } catch (Throwable ignore) {}
    }

    /** TRUE a row with the op's selection is in Messages, FALSE the query completed with none, null the look-up did
     *  not complete (no cursor, or a throw while the provider churns at sign-in). */
    private static Boolean present(ContentResolver cr, Uri uri, RecMmsPlan.Op o) {
        try (Cursor c = cr.query(uri, new String[]{ Telephony.Mms._ID }, RecMmsPlan.where(o), RecMmsPlan.args(o),
                null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }

    /** How many rows the op's selection matches, or -1 when the query did not complete. */
    private static int count(ContentResolver cr, Uri uri, RecMmsPlan.Op o) {
        try (Cursor c = cr.query(uri, new String[]{ Telephony.Mms._ID }, RecMmsPlan.where(o), RecMmsPlan.args(o),
                null)) {
            return c == null ? -1 : c.getCount();
        } catch (Throwable t) {
            return -1;
        }
    }

    /** Put an integer field: its value as a long, or its decimal text when it is past a long's range; a NULL field
     *  (`-`) as NULL. */
    private static void putInt(ContentValues v, String col, String field) {
        String s = RecMmsPlan.nul(field);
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
