package com.nowhere.chooser;

import android.content.ContentProviderOperation;
import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.provider.CalendarContract;

import java.util.ArrayList;
import java.util.Collections;

/** NWP-20261229-06 (convergence slice 5, the chooser's event half; docs/multi-device-convergence.md 8, 10 row 5): at
 *  sign-in, after RecMintApply has given this session's local events their UIDs, apply the event plan the agent serves
 *  at GET-REC-RECORD-PLAN for the kind event to this roamed user's calendar, through the calendar provider -- never a
 *  write to calendar.db. RecSmsApply's twin. The agent decides (it merges the #rec event records of every handset and
 *  answers NONE when no plan exists: the plan exists only after a NOWHERE_CONVERGE=1 sign-in, so on measure or off
 *  nothing is written here); this class only carries out the ops, in the order deletes, replaces, inserts, then reports
 *  the counts with REC-RECORD-PLAN-DONE. It never asks for the contact plan.
 *
 *  ONLY LOCAL CALENDARS (8.3, answer 3: synced-account records are not merged): an event is found by its UID_2445
 *  among the events, deleted 0, of calendars whose ACCOUNT_TYPE is exactly LOCAL (re-checked in Java), and an insert
 *  goes into the LOCAL calendar with the lowest _ID; with none, the insert fails. A look-up that did not complete (no
 *  cursor, a throw) is a failure, never "absent". d deletes the event (an absent one changes nothing); r updates the
 *  fifteen content columns by the event's own URI with no selection (the provider refuses a selection on an event-id
 *  update from an app that is not its sync adapter, 8.1 "Minting as built"), then replaces its reminders and
 *  attendees, and a missing event is a failure; i is skipped when the UID is held, else inserted with UID_2445 and its
 *  reminders and attendees. Nothing retries: a failed op is counted, and the agent's next plan carries it again.
 *
 *  AN r OR i IS ONE BATCH, ALL OR NOTHING. The event write and every reminder and attendee write of the op go in one
 *  ContentResolver.applyBatch. The calendar provider runs a batch in one database transaction and rolls it back when
 *  an op throws; an insert that returns no row throws, and the event update carries an expected count of 1. So a
 *  failed child write leaves the event as it was: an i leaves no event (the next plan's i finds the UID absent and
 *  inserts it whole), an r leaves the old content with its old reminders and attendees. An event that committed
 *  before its children would keep part of them, and the held-UID skip would then hide the loss for good.
 *
 *  Runs IN the roamed user (CredentialService's non-live telingest start); user 0 (the kiosk) writes nothing. The
 *  profile-owner self-grant of READ_CALENDAR and WRITE_CALENDAR (RecMintApply's) comes first; when it does not take,
 *  every op is counted failed. The one log line holds the four counts only -- never a title, a time, an address, a UID
 *  or an exception message. */
final class RecEventApply {
    private RecEventApply() {}

    static void run(Context ctx) {
        RecEventPlan.Plan plan = RecEventPlan.parse(DaemonSocket.roundTripLinesOrNull("GET-REC-RECORD-PLAN\nevent\n", 10_000));
        if (plan == null) return;
        if (android.os.UserHandle.myUserId() == 0) return;
        ContentResolver cr = ctx.getContentResolver();
        long ins = 0, rep = 0, del = 0, failed = 0;
        if (!grant(ctx, android.Manifest.permission.READ_CALENDAR, android.Manifest.permission.WRITE_CALENDAR)) {
            failed = plan.deletes.size() + plan.replaces.size() + plan.inserts.size();
            plan = new RecEventPlan.Plan(Collections.emptyList(), Collections.emptyList(), Collections.emptyList());
        }
        for (RecEventPlan.Op o : plan.deletes) {
            try {
                Long id = find(cr, o.uid);
                if (id == null) { failed++; continue; }
                if (id < 0) continue;
                if (cr.delete(eventUri(id), null, null) > 0) del++; else failed++;
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecEventPlan.Op o : plan.replaces) {
            try {
                Long id = find(cr, o.uid);
                if (id == null || id < 0) { failed++; continue; }
                String[] ev = {Long.toString(id)};
                ArrayList<ContentProviderOperation> b = new ArrayList<>();
                b.add(ContentProviderOperation.newUpdate(eventUri(id)).withValues(content(o)).withExpectedCount(1).build());
                b.add(ContentProviderOperation.newDelete(CalendarContract.Reminders.CONTENT_URI)
                        .withSelection(CalendarContract.Reminders.EVENT_ID + "=?", ev).build());
                b.add(ContentProviderOperation.newDelete(CalendarContract.Attendees.CONTENT_URI)
                        .withSelection(CalendarContract.Attendees.EVENT_ID + "=?", ev).build());
                children(b, id, o);
                cr.applyBatch(CalendarContract.AUTHORITY, b);
                rep++;
            } catch (Throwable t) {
                failed++;
            }
        }
        for (RecEventPlan.Op o : plan.inserts) {
            try {
                Long id = find(cr, o.uid);
                if (id == null) { failed++; continue; }
                if (id >= 0) continue;
                Long cal = localCalendar(cr);
                if (cal == null) { failed++; continue; }
                ContentValues v = content(o);
                v.put(CalendarContract.Events.CALENDAR_ID, cal);
                v.put(CalendarContract.Events.UID_2445, RecEventPlan.text(o.uid));
                ArrayList<ContentProviderOperation> b = new ArrayList<>();
                b.add(ContentProviderOperation.newInsert(CalendarContract.Events.CONTENT_URI).withValues(v).build());
                children(b, -1, o);
                cr.applyBatch(CalendarContract.AUTHORITY, b);
                ins++;
            } catch (Throwable t) {
                failed++;
            }
        }
        DaemonSocket.roundTrip("REC-RECORD-PLAN-DONE\nevent\t" + ins + "\t" + rep + "\t" + del + "\t" + failed + "\n", 10_000);
        android.util.Log.i("NowhereChooser", "rec event plan: inserted " + ins + ", replaced " + rep + ", deleted " + del
                + ", failed " + failed);
    }

    private static Uri eventUri(long id) {
        return ContentUris.withAppendedId(CalendarContract.Events.CONTENT_URI, id);
    }

    /** The _ID of the event of a LOCAL calendar, deleted 0, whose UID_2445 is the op's (the lowest when several), -1
     *  the query completed with none, null the look-up did not complete. */
    private static Long find(ContentResolver cr, String uid) {
        try (Cursor c = cr.query(CalendarContract.Events.CONTENT_URI,
                new String[]{CalendarContract.Events._ID, CalendarContract.Events.ACCOUNT_TYPE},
                CalendarContract.Events.UID_2445 + "=? AND " + CalendarContract.Events.DELETED + "=0 AND "
                        + CalendarContract.Events.ACCOUNT_TYPE + "=?",
                new String[]{RecEventPlan.text(uid), CalendarContract.ACCOUNT_TYPE_LOCAL},
                CalendarContract.Events._ID + " ASC")) {
            if (c == null) return null;
            while (c.moveToNext()) {
                if (CalendarContract.ACCOUNT_TYPE_LOCAL.equals(c.getString(1))) return c.getLong(0);
            }
            return -1L;
        } catch (Throwable t) {
            return null;
        }
    }

    /** The _ID of the LOCAL calendar with the lowest _ID, or null when there is none or the look-up did not complete. */
    private static Long localCalendar(ContentResolver cr) {
        try (Cursor c = cr.query(CalendarContract.Calendars.CONTENT_URI,
                new String[]{CalendarContract.Calendars._ID, CalendarContract.Calendars.ACCOUNT_TYPE},
                CalendarContract.Calendars.ACCOUNT_TYPE + "=?", new String[]{CalendarContract.ACCOUNT_TYPE_LOCAL},
                CalendarContract.Calendars._ID + " ASC")) {
            if (c == null) return null;
            while (c.moveToNext()) {
                if (CalendarContract.ACCOUNT_TYPE_LOCAL.equals(c.getString(1))) return c.getLong(0);
            }
            return null;
        } catch (Throwable t) {
            return null;
        }
    }

    /** The fifteen content columns of an r or i op. */
    private static ContentValues content(RecEventPlan.Op o) {
        ContentValues v = new ContentValues();
        for (int k = 0; k < RecEventPlan.COLS.length; k++) {
            if (RecEventPlan.intCol(k)) putInt(v, RecEventPlan.COLS[k], o.col(k));
            else v.put(RecEventPlan.COLS[k], RecEventPlan.text(o.col(k)));
        }
        return v;
    }

    /** Add the op's reminders and attendees to batch b: for event id, or, when id is -1, for the event that b's
     *  first op inserts (a back reference to its result). */
    private static void children(ArrayList<ContentProviderOperation> b, long id, RecEventPlan.Op o) {
        for (String[] r : RecEventPlan.reminders(o.fields[RecEventPlan.REMINDERS])) {
            ContentValues v = new ContentValues();
            putInt(v, CalendarContract.Reminders.MINUTES, r[0]);
            putInt(v, CalendarContract.Reminders.METHOD, r[1]);
            b.add(child(CalendarContract.Reminders.CONTENT_URI, CalendarContract.Reminders.EVENT_ID, id, v));
        }
        for (String[] a : RecEventPlan.attendees(o.fields[RecEventPlan.ATTENDEES])) {
            ContentValues v = new ContentValues();
            v.put(CalendarContract.Attendees.ATTENDEE_EMAIL, a[0]);
            v.put(CalendarContract.Attendees.ATTENDEE_NAME, a[1]);
            putInt(v, CalendarContract.Attendees.ATTENDEE_RELATIONSHIP, a[2]);
            putInt(v, CalendarContract.Attendees.ATTENDEE_TYPE, a[3]);
            putInt(v, CalendarContract.Attendees.ATTENDEE_STATUS, a[4]);
            b.add(child(CalendarContract.Attendees.CONTENT_URI, CalendarContract.Attendees.EVENT_ID, id, v));
        }
    }

    /** The insert of one child row v into uri, its column col set to event id, or to batch result 0 when id is -1. */
    private static ContentProviderOperation child(Uri uri, String col, long id, ContentValues v) {
        ContentProviderOperation.Builder c = ContentProviderOperation.newInsert(uri).withValues(v);
        if (id < 0) c.withValueBackReference(col, 0); else c.withValue(col, id);
        return c.build();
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

    /** Put an integer field: its value as a long, or its decimal text when it is past a long's range; NULL (`-` or a
     *  null value) as NULL. */
    private static void putInt(ContentValues v, String col, String field) {
        String s = field == null ? null : RecEventPlan.nul(field);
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
