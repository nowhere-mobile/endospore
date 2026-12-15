package com.nowhere.chooser;

import android.content.ContentProviderOperation;
import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.provider.ContactsContract;

import java.util.ArrayList;
import java.util.List;

/** NWP-20261229-05 (convergence slice 5, the chooser's contact half; docs/multi-device-convergence.md 8 and 10 row 5):
 *  at sign-in, after RecMintApply has given this session's local contacts their Nowhere ids, apply the contact plan the
 *  agent serves at GET-REC-RECORD-PLAN to this roamed user's contacts, through ContactsContract -- never a write to
 *  contacts2.db. RecSmsApply's twin. The agent decides (it merges the #rec contact records of every handset and answers
 *  NONE when no plan exists: the plan exists only after a NOWHERE_CONVERGE=1 sign-in, so on measure or off nothing is
 *  written here); this class only carries out the ops, in the order deletes, replaces, inserts, then reports the counts
 *  with REC-RECORD-PLAN-DONE. It never asks for the event plan.
 *
 *  A record is found by its id row (RecContactPlan.ID_MIME, DATA1 the nid's text) on a raw contact whose ACCOUNT_TYPE
 *  is NULL and DELETED 0 (synced-account records are not merged, 8.3). A look-up that does not complete, or that finds
 *  two such contacts, is a failure, never "absent". d deletes the contact (an absent one is already gone). r reads the
 *  contact's rows other than the id and group-membership rows, and one applyBatch deletes each row no record row
 *  matches and inserts each record row no kept row matches (RecContactPlan.diff), so an unchanged row -- a photo above
 *  all, which the provider re-encodes when it is given one -- is never rewritten; an absent contact is a failure. i
 *  skips a nid this phone already holds, else one applyBatch inserts a raw contact with no account, its id row and its
 *  rows. Each op is in its own try; nothing retries: a failed op is counted, and the agent's next plan carries it
 *  again. The one log line holds the four counts only -- never a name, a number, an id or an exception message. */
final class RecContactApply {
    private RecContactApply() {}

    private static final String[] DATA_COLS = {ContactsContract.Data.MIMETYPE, "data1", "data2", "data3", "data4",
            "data5", "data6", "data7", "data8", "data9", "data10", "data11", "data12", "data13", "data14", "data15"};

    /** A local data row: its provider row id and its sixteen cells. */
    private static final class Row {
        final long id;
        final byte[][] cells;

        Row(long id, byte[][] cells) {
            this.id = id;
            this.cells = cells;
        }
    }

    static void run(Context ctx) {
        RecContactPlan.Plan plan = RecContactPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-RECORD-PLAN\ncontact\n", 10_000));
        if (plan == null) return;
        if (!grant(ctx, android.Manifest.permission.READ_CONTACTS, android.Manifest.permission.WRITE_CONTACTS)) return;
        ContentResolver cr = ctx.getContentResolver();
        long ins = 0, rep = 0, del = 0, failed = 0;
        for (String nid : plan.deletes) {
            try {
                Long id = find(cr, nid);
                if (id == null) { failed++; continue; }
                if (id < 0) continue;
                int n = cr.delete(ContentUris.withAppendedId(ContactsContract.RawContacts.CONTENT_URI, id), null, null);
                if (n > 0) del++; else failed++;
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecContactPlan.Rec r : plan.replaces) {
            try {
                Long id = find(cr, r.nid);
                if (id == null || id < 0) { failed++; continue; }
                List<Row> local = readRows(cr, id);
                if (local == null) { failed++; continue; }
                List<byte[][]> have = new ArrayList<>(), want = new ArrayList<>();
                for (Row l : local) have.add(l.cells);
                for (String[] w : r.rows) want.add(RecContactPlan.cells(w));
                RecContactPlan.Diff d = RecContactPlan.diff(have, want);
                ArrayList<ContentProviderOperation> ops = new ArrayList<>();
                for (int k : d.dropLocal) {
                    ops.add(ContentProviderOperation.newDelete(
                            ContentUris.withAppendedId(ContactsContract.Data.CONTENT_URI, local.get(k).id)).build());
                }
                for (int k : d.addRecord) {
                    ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                            .withValue(ContactsContract.Data.RAW_CONTACT_ID, id)
                            .withValues(values(r.rows.get(k))).build());
                }
                if (!ops.isEmpty()) cr.applyBatch(ContactsContract.AUTHORITY, ops);
                rep++;
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecContactPlan.Rec r : plan.inserts) {
            try {
                Long held = find(cr, r.nid);
                if (held == null) { failed++; continue; }
                if (held >= 0) continue;
                ArrayList<ContentProviderOperation> ops = new ArrayList<>();
                ContentValues acct = new ContentValues();
                acct.putNull(ContactsContract.RawContacts.ACCOUNT_NAME);
                acct.putNull(ContactsContract.RawContacts.ACCOUNT_TYPE);
                ops.add(ContentProviderOperation.newInsert(ContactsContract.RawContacts.CONTENT_URI)
                        .withValues(acct).build());
                ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                        .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, 0)
                        .withValue(ContactsContract.Data.MIMETYPE, RecContactPlan.ID_MIME)
                        .withValue(ContactsContract.Data.DATA1, RecContactPlan.text(r.nid)).build());
                for (String[] w : r.rows) {
                    ops.add(ContentProviderOperation.newInsert(ContactsContract.Data.CONTENT_URI)
                            .withValueBackReference(ContactsContract.Data.RAW_CONTACT_ID, 0)
                            .withValues(values(w)).build());
                }
                cr.applyBatch(ContactsContract.AUTHORITY, ops);
                ins++;
            } catch (Throwable t) {
                failed++;
            }
        }
        DaemonSocket.roundTrip("REC-RECORD-PLAN-DONE\ncontact\t" + ins + "\t" + rep + "\t" + del + "\t" + failed + "\n", 10_000);
        android.util.Log.i("NowhereChooser", "rec contact plan: inserted " + ins + ", replaced " + rep + ", deleted " + del
                + ", failed " + failed);
    }

    /** The profile-owner self-grant of perms in this roamed user (RecMintApply's); false when any did not take. */
    private static boolean grant(Context ctx, String... perms) {
        try {
            android.app.admin.DevicePolicyManager dpm = ctx.getSystemService(android.app.admin.DevicePolicyManager.class);
            if (dpm == null) return false;
            android.content.ComponentName admin = new android.content.ComponentName(ctx, AdminReceiver.class);
            for (String p : perms) {
                if (!dpm.setPermissionGrantState(admin, ctx.getPackageName(), p,
                        android.app.admin.DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED)) return false;
            }
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    /** The raw contact id of the one local contact holding this nid: >= 0 found, -1 the look-up completed with none,
     *  null the look-up did not complete or found more than one. */
    private static Long find(ContentResolver cr, String nid) {
        try {
            List<Long> raws = new ArrayList<>();
            try (Cursor c = cr.query(ContactsContract.Data.CONTENT_URI,
                    new String[]{ContactsContract.Data.RAW_CONTACT_ID},
                    ContactsContract.Data.MIMETYPE + "=? AND " + ContactsContract.Data.DATA1 + "=?",
                    new String[]{RecContactPlan.ID_MIME, RecContactPlan.text(nid)}, null)) {
                if (c == null) return null;
                while (c.moveToNext()) if (!c.isNull(0) && !raws.contains(c.getLong(0))) raws.add(c.getLong(0));
            }
            long hit = -1;
            for (long raw : raws) {
                try (Cursor c = cr.query(ContentUris.withAppendedId(ContactsContract.RawContacts.CONTENT_URI, raw),
                        new String[]{ContactsContract.RawContacts._ID},
                        ContactsContract.RawContacts.ACCOUNT_TYPE + " IS NULL AND " + ContactsContract.RawContacts.DELETED
                                + "=0", null, null)) {
                    if (c == null) return null;
                    if (!c.moveToFirst()) continue;
                    if (hit >= 0) return null;
                    hit = raw;
                }
            }
            return hit;
        } catch (Throwable t) {
            return null;
        }
    }

    /** A raw contact's data rows other than the id and group-membership rows, each cell as RecMintApply reads it, or
     *  null when the read did not complete. */
    private static List<Row> readRows(ContentResolver cr, long rawId) {
        String[] proj = new String[DATA_COLS.length + 1];
        System.arraycopy(DATA_COLS, 0, proj, 0, DATA_COLS.length);
        proj[DATA_COLS.length] = ContactsContract.Data._ID;
        try (Cursor c = cr.query(ContactsContract.Data.CONTENT_URI, proj,
                ContactsContract.Data.RAW_CONTACT_ID + "=?", new String[]{Long.toString(rawId)}, null)) {
            if (c == null) return null;
            List<Row> rows = new ArrayList<>();
            while (c.moveToNext()) {
                byte[][] r = new byte[DATA_COLS.length][];
                for (int i = 0; i < DATA_COLS.length; i++) r[i] = cell(c, i);
                if (RecContactPlan.isPrivate(r[0])) continue;
                rows.add(new Row(c.getLong(DATA_COLS.length), r));
            }
            return rows;
        } catch (Throwable t) {
            return null;
        }
    }

    /** One cell by its type: NULL null, BLOB its raw bytes, anything else its string's UTF-8 bytes (RecMintApply's). */
    private static byte[] cell(Cursor c, int i) {
        switch (c.getType(i)) {
            case Cursor.FIELD_TYPE_NULL:
                return null;
            case Cursor.FIELD_TYPE_BLOB:
                return c.getBlob(i);
            default:
                return RecMint.utf8(c.getString(i));
        }
    }

    /** An inserted row's values: MIMETYPE and DATA1-DATA14 as text, DATA15 as a blob, NULL as NULL. */
    private static ContentValues values(String[] w) {
        ContentValues v = new ContentValues();
        v.put(ContactsContract.Data.MIMETYPE, RecContactPlan.text(w[0]));
        for (int k = 1; k <= 14; k++) v.put("data" + k, RecContactPlan.text(w[k]));
        v.put(ContactsContract.Data.DATA15, RecContactPlan.blob(w[15]));
        return v;
    }
}
