package com.nowhere.chooser;

import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.provider.CalendarContract;
import android.provider.ContactsContract;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** NWP-20261228-09 (convergence slice 5; docs/multi-device-convergence.md 8.1 "Minting as built"): at sign-in, give
 *  each local contact without one its private Nowhere id row, and each event of a LOCAL calendar without one a UID,
 *  the values RecMint derives from the record's content. Without them the agent's base tables leave the record out
 *  (`unminted`, `nouid`) and it can never converge.
 *
 *  THE GATE. GET-REC-MINT names the kinds: the login daemon answers from the markers a NOWHERE_CONVERGE=1 sign-in
 *  wrote after its base read (core/agent/rec_mint.go). NONE, no answer or any other reply writes nothing, so measure
 *  and off never touch either provider. User 0 (the kiosk) never mints.
 *
 *  THE ORDER, per kind: the profile-owner self-grant (TelIngest's ensureCallLogGrant pattern), then EVERY read: the
 *  values this phone already holds, the candidates and their content. A read that does not complete (no cursor, a
 *  throw) mints nothing for that kind: an absence read from a partial cursor is never proof. Then RecMint.assign picks
 *  every k before the first write, and each write is in its own try: a failure is counted and the next goes on.
 *
 *  contact: a raw contact with account_type NULL (the device account; synced-account records are not merged, 8.3)
 *  and deleted 0 that holds NO data row of RecMint.ID_MIME. One or more such rows, empty or NULL included: it is left
 *  alone. The row is re-checked just before the insert, and the insert is the three columns RAW_CONTACT_ID, MIMETYPE
 *  and DATA1. event: an event whose calendar's ACCOUNT_TYPE is exactly LOCAL, deleted 0, UID_2445 NULL or empty and
 *  ORIGINAL_ID NULL. A recurring event's exception (ORIGINAL_ID set) is counted `exception` and never minted: a UID of
 *  its own would detach it from its series once events are written from #rec. The calendar provider refuses a
 *  selection on an event-id update from an app that is not its sync adapter, so the event is re-read just before its
 *  update and the update is by id alone; an update of no row counts skipped.
 *
 *  Cells are read by type: NULL is null, a BLOB its raw bytes (a photo's thumbnail), anything else its string's UTF-8
 *  bytes. The one log line holds counts and fixed words only, never a value, a name or an exception message. */
final class RecMintApply {
    private RecMintApply() {}

    /** minted, skipped, failed, exception (events only). */
    private static final class Counts {
        long minted, skipped, failed, exception;

        String line() {
            return "minted " + minted + ", skipped " + skipped + ", failed " + failed;
        }
    }

    /** A candidate: its provider row id and its canonical bytes. */
    private static final class Rec {
        final long id;
        final byte[] canon;

        Rec(long id, byte[] canon) {
            this.id = id;
            this.canon = canon;
        }
    }

    static void run(Context ctx) {
        String reply = DaemonSocket.roundTrip("GET-REC-MINT\n", 10_000);
        boolean contact, event;
        if ("OK contact event".equals(reply)) {
            contact = true;
            event = true;
        } else if ("OK contact".equals(reply)) {
            contact = true;
            event = false;
        } else if ("OK event".equals(reply)) {
            contact = false;
            event = true;
        } else {
            return; // NONE, no answer or a reply this reader does not know: nothing is written
        }
        if (android.os.UserHandle.myUserId() == 0) return;
        ContentResolver cr = ctx.getContentResolver();
        StringBuilder log = new StringBuilder("rec mint:");
        if (contact) {
            Counts c = new Counts();
            if (grant(ctx, android.Manifest.permission.READ_CONTACTS, android.Manifest.permission.WRITE_CONTACTS)) {
                mintContacts(cr, c);
            } else {
                c.failed++;
            }
            log.append(" contact ").append(c.line()).append(';');
        }
        if (event) {
            Counts e = new Counts();
            if (grant(ctx, android.Manifest.permission.READ_CALENDAR, android.Manifest.permission.WRITE_CALENDAR)) {
                mintEvents(cr, e);
            } else {
                e.failed++;
            }
            log.append(" event ").append(e.line()).append(", exception ").append(e.exception).append(';');
        }
        android.util.Log.i("NowhereChooser", log.toString());
    }

    /** The profile-owner self-grant of perms in this roamed user; false when any did not take. */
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

    /** One cell by its type: NULL null, BLOB its raw bytes, anything else its string's UTF-8 bytes. */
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

    // ------------------------------------------------------------------------------------------------- contacts

    private static final String[] DATA_COLS = {ContactsContract.Data.MIMETYPE, "data1", "data2", "data3", "data4",
            "data5", "data6", "data7", "data8", "data9", "data10", "data11", "data12", "data13", "data14", "data15"};

    private static void mintContacts(ContentResolver cr, Counts n) {
        Set<String> held = new HashSet<>();
        List<Rec> recs = new ArrayList<>();
        try {
            // every id row on this phone: a value one of them holds is never minted again
            try (Cursor c = cr.query(ContactsContract.Data.CONTENT_URI, new String[]{ContactsContract.Data.DATA1},
                    ContactsContract.Data.MIMETYPE + "=?", new String[]{RecMint.ID_MIME}, null)) {
                if (c == null) { n.failed++; return; }
                while (c.moveToNext()) if (!c.isNull(0)) held.add(c.getString(0));
            }
            List<Long> local = new ArrayList<>();
            try (Cursor c = cr.query(ContactsContract.RawContacts.CONTENT_URI,
                    new String[]{ContactsContract.RawContacts._ID},
                    ContactsContract.RawContacts.ACCOUNT_TYPE + " IS NULL AND " + ContactsContract.RawContacts.DELETED
                            + "=0", null, null)) {
                if (c == null) { n.failed++; return; }
                while (c.moveToNext()) local.add(c.getLong(0));
            }
            for (long id : local) {
                List<byte[][]> rows = readDataRows(cr, id);
                if (rows == null) { n.failed++; return; }
                if (hasIdRow(rows)) { n.skipped++; continue; }
                recs.add(new Rec(id, RecMint.contactCanon(rows)));
            }
        } catch (Throwable t) {
            n.failed++;
            return;
        }
        List<byte[]> canons = new ArrayList<>();
        for (Rec r : recs) canons.add(r.canon);
        int[] ks = RecMint.assign(canons, held, RecMint::nidOf);
        for (int i = 0; i < recs.size(); i++) {
            Rec r = recs.get(i);
            try {
                List<byte[][]> now = readDataRows(cr, r.id);
                if (now == null) { n.failed++; continue; }
                if (hasIdRow(now)) { n.skipped++; continue; }
                ContentValues v = new ContentValues();
                v.put(ContactsContract.Data.RAW_CONTACT_ID, r.id);
                v.put(ContactsContract.Data.MIMETYPE, RecMint.ID_MIME);
                v.put(ContactsContract.Data.DATA1, RecMint.nidOf(r.canon, ks[i]));
                if (cr.insert(ContactsContract.Data.CONTENT_URI, v) != null) n.minted++; else n.failed++;
            } catch (Throwable t) {
                n.failed++;
            }
        }
    }

    /** A raw contact's data rows, each the sixteen cells of DATA_COLS, or null when the read did not complete. */
    private static List<byte[][]> readDataRows(ContentResolver cr, long rawId) {
        try (Cursor c = cr.query(ContactsContract.Data.CONTENT_URI, DATA_COLS,
                ContactsContract.Data.RAW_CONTACT_ID + "=?", new String[]{Long.toString(rawId)}, null)) {
            if (c == null) return null;
            List<byte[][]> rows = new ArrayList<>();
            while (c.moveToNext()) {
                byte[][] r = new byte[DATA_COLS.length][];
                for (int i = 0; i < DATA_COLS.length; i++) r[i] = cell(c, i);
                rows.add(r);
            }
            return rows;
        } catch (Throwable t) {
            return null;
        }
    }

    /** Whether any row is the private id row (an empty or NULL value included). */
    private static boolean hasIdRow(List<byte[][]> rows) {
        byte[] id = RecMint.utf8(RecMint.ID_MIME);
        for (byte[][] r : rows) if (java.util.Arrays.equals(r[0], id)) return true;
        return false;
    }

    // ------------------------------------------------------------------------------------------------- events

    private static final String[] REMINDER_COLS = {CalendarContract.Reminders.MINUTES,
            CalendarContract.Reminders.METHOD};
    private static final String[] ATTENDEE_COLS = {CalendarContract.Attendees.ATTENDEE_EMAIL,
            CalendarContract.Attendees.ATTENDEE_NAME, CalendarContract.Attendees.ATTENDEE_RELATIONSHIP,
            CalendarContract.Attendees.ATTENDEE_TYPE, CalendarContract.Attendees.ATTENDEE_STATUS};

    private static void mintEvents(ContentResolver cr, Counts n) {
        Set<String> held = new HashSet<>();
        List<Rec> recs = new ArrayList<>();
        int nf = RecMint.EVENT_FIELDS.length;
        String[] proj = new String[nf + 3];
        System.arraycopy(RecMint.EVENT_FIELDS, 0, proj, 0, nf);
        proj[nf] = CalendarContract.Events._ID;
        proj[nf + 1] = CalendarContract.Events.ACCOUNT_TYPE;
        proj[nf + 2] = CalendarContract.Events.ORIGINAL_ID;
        try {
            List<Long> ids = new ArrayList<>();
            List<byte[][]> fields = new ArrayList<>();
            try (Cursor c = cr.query(CalendarContract.Events.CONTENT_URI, proj,
                    CalendarContract.Events.ACCOUNT_TYPE + "=?", new String[]{CalendarContract.ACCOUNT_TYPE_LOCAL},
                    null)) {
                if (c == null) { n.failed++; return; }
                while (c.moveToNext()) {
                    if (!CalendarContract.ACCOUNT_TYPE_LOCAL.equals(c.getString(nf + 1))) continue;
                    String uid = c.getString(0);
                    if (uid != null && !uid.isEmpty()) {
                        held.add(uid); // every local event's UID, a deleted one's too: never minted again
                        n.skipped++;
                        continue;
                    }
                    if (c.isNull(1) || c.getLong(1) != 0) continue; // deleted: the base leaves it out anyway
                    if (!c.isNull(nf + 2)) { n.exception++; continue; }
                    byte[][] f = new byte[nf][];
                    for (int i = 0; i < nf; i++) f[i] = cell(c, i);
                    ids.add(c.getLong(nf));
                    fields.add(f);
                }
            }
            for (int i = 0; i < ids.size(); i++) {
                List<byte[][]> rem = readChildren(cr, CalendarContract.Reminders.CONTENT_URI,
                        CalendarContract.Reminders.EVENT_ID, REMINDER_COLS, ids.get(i));
                List<byte[][]> att = readChildren(cr, CalendarContract.Attendees.CONTENT_URI,
                        CalendarContract.Attendees.EVENT_ID, ATTENDEE_COLS, ids.get(i));
                if (rem == null || att == null) { n.failed++; return; }
                recs.add(new Rec(ids.get(i), RecMint.eventCanon(fields.get(i), rem, att)));
            }
        } catch (Throwable t) {
            n.failed++;
            return;
        }
        List<byte[]> canons = new ArrayList<>();
        for (Rec r : recs) canons.add(r.canon);
        int[] ks = RecMint.assign(canons, held, RecMint::uidOf);
        for (int i = 0; i < recs.size(); i++) {
            Rec r = recs.get(i);
            try {
                Uri u = ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, r.id);
                Boolean open = stillUnminted(cr, u);
                if (open == null) { n.failed++; continue; }
                if (!open) { n.skipped++; continue; }
                ContentValues v = new ContentValues();
                v.put(CalendarContract.Events.UID_2445, RecMint.uidOf(r.canon, ks[i]));
                if (cr.update(u, v, null, null) > 0) n.minted++; else n.skipped++;
            } catch (Throwable t) {
                n.failed++;
            }
        }
    }

    /** An event's reminders or attendees, each the cells of cols, or null when the read did not complete. */
    private static List<byte[][]> readChildren(ContentResolver cr, Uri uri, String eventCol, String[] cols, long id) {
        try (Cursor c = cr.query(uri, cols, eventCol + "=?", new String[]{Long.toString(id)}, null)) {
            if (c == null) return null;
            List<byte[][]> rows = new ArrayList<>();
            while (c.moveToNext()) {
                byte[][] r = new byte[cols.length][];
                for (int i = 0; i < cols.length; i++) r[i] = cell(c, i);
                rows.add(r);
            }
            return rows;
        } catch (Throwable t) {
            return null;
        }
    }

    /** TRUE the event still has no UID, is not deleted and is no exception; FALSE it no longer qualifies; null the
     *  read did not complete. */
    private static Boolean stillUnminted(ContentResolver cr, Uri u) {
        try (Cursor c = cr.query(u, new String[]{CalendarContract.Events.UID_2445, CalendarContract.Events.DELETED,
                CalendarContract.Events.ORIGINAL_ID}, null, null, null)) {
            if (c == null) return null;
            if (!c.moveToFirst()) return false;
            String uid = c.getString(0);
            return (uid == null || uid.isEmpty()) && !c.isNull(1) && c.getLong(1) == 0 && c.isNull(2);
        } catch (Throwable t) {
            return null;
        }
    }
}
