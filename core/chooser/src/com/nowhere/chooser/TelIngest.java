package com.nowhere.chooser;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import java.util.List;

/**
 * #135 delivery v2: insert this session's decrypted telephony inbox (calls/SMS that arrived while the
 * profile was away, sealed at the gate, decrypted by the agent at roam-in) into the roamed user's OWN
 * SMS/CallLog providers.
 *
 * This runs IN the roamed user (started via CredentialService at login) because the previous deliverer --
 * the su:s0 roamd worker doing cross-user `content insert` -- structurally cannot know whether a row
 * landed: DIA-56 denies capturing cmd output (a query read-back is blind) and `content insert` exits 0
 * even when the provider drops the row. That blindness either lost the call-log record (provider DB not
 * settled right after roam-in) or duplicated the SMS (#360's blind retry -> 15 copies). Here we are a
 * normal app in the target user: our ContentResolver query WORKS, so every insert is verify-first
 * (idempotent, keyed on the unique arrival-ms date) and can retry safely.
 *
 * Delivery runs THREE passes (after an initial settle delay): the roam-in E2E showed a row can vanish
 * AFTER an apparently-successful insert (the provider DB is being settled/clobbered during session
 * bring-up -- roamd's warmed insert was lost even though an identical one minutes later persisted), so a
 * verified row is re-verified -- and re-inserted if gone -- on the later passes. The buffer is session-scoped tmpfs, and
 * the claim empties it. ~~Best-effort by contract: the buffer is ACKed (dropped) after the passes either way.~~
 * (Superseded by NWP-20261006-05 and NWP-20261130-01: each row keeps a sealed copy until ackLanded names it, and an SMS
 * or MMS is named only once this session has read it back.)
 */
final class TelIngest {
    private static final long SETTLE_MS = 20_000;               // initial wait: let grant/seed/restore churn pass
    private static final long[] REVERIFY_MS = {15_000, 45_000}; // later passes catch a clobbered-after-insert row
    private static final int MAX_TEL_RETRIES = 3;               // #135 Part 3: cap RESTAGE re-attempts of a call that won't persist
    private static final long LIVE_READBACK_MS = 1_500;         // NWP-20261130-01: a live run has one read-back; let the insert commit
    private static final String MESSAGING = "com.android.messaging"; // the roamed default SMS app (the #148 cede)

    // NWP-20261010-13: there is no record here of which notices are showing. The tag of each message notice names its
    // row (noticeTag), and MessagingSuppressor clears the read (or deleted) ones all session (clearReadNotices). This
    // used to be two static maps drained by a read-watch that gave up after 3 minutes and lived only as long as the
    // delivery worker, and each run's finally cleared BOTH maps, so a second text inside those 3 minutes lost its
    // tracking when the first watch ended. A text read later than that kept its notice for the rest of the session.

    private TelIngest() {}

    /** NWP-20261019-27: which token of a claimed row carries its retry count, or -1 for a row this loop does not
     *  re-stage. calls=true is the call-log loop (a "call" row of 6+ tokens: deliver() reads f[0..5], retry is f[6]);
     *  calls=false is the SMS/MMS loop (sms: 6 fields, mms: 3 fields, then the "sim:<tag>" slot if the row has one, then
     *  the retry, NWP-20261130-01). A call row is never taken by the SMS/MMS loop, or a missing call would be re-staged
     *  twice and land twice in the call log. */
    static int restageBase(String[] f, boolean calls) {
        if (calls) return f.length >= 6 && "call".equals(f[0]) ? 6 : -1;
        if ("sms".equals(f[0]) && f.length >= 6) return f.length > 6 && f[6].startsWith("sim:") ? 7 : 6;
        if ("mms".equals(f[0]) && f.length >= 3) return f.length > 3 && f[3].startsWith("sim:") ? 4 : 3;
        return -1;
    }

    /** The row to hand back to the daemon: f[0..base-1] verbatim (a call's f[5] "-<simTag>" or a row's "sim:<tag>" included) plus the retry
     *  count + 1, or null once the count has reached maxRetries. A retry token that does not parse counts as 0. */
    static String restageLine(String[] f, int base, int maxRetries) {
        int retry = 0;
        if (f.length > base) { try { retry = Integer.parseInt(f[base]); } catch (Throwable ignore) {} }
        if (retry >= maxRetries) return null;
        StringBuilder row = new StringBuilder(f[0]);
        for (int k = 1; k < base; k++) row.append(' ').append(f[k]);
        return row.append(' ').append(retry + 1).toString();
    }

    // NWP-20261112-21: what a delivery does with a row, from its pre-insert lookup (exists / mmsExists).
    static final int DONE = 0;   // the row is there: verified, nothing to insert
    static final int INSERT = 1; // the lookup completed and found no row: insert it
    static final int RETRY = 2;  // the lookup did not complete: insert nothing; the next pass or sign-in asks again

    /** NWP-20261112-21: TRUE -> DONE, FALSE -> INSERT, null (the lookup did not complete) -> RETRY. Never unboxes. */
    static int rowStep(Boolean present) {
        if (Boolean.TRUE.equals(present)) return DONE;
        if (Boolean.FALSE.equals(present)) return INSERT;
        return RETRY;
    }

    /** NWP-20261112-21: the post-insert read-back. Only TRUE stands in for a null insert result; a lookup that did not
     *  complete (null) counts in unknown, like every other lookup site, and is not ok. Never unboxes. */
    static boolean readBack(Boolean present, int[] unknown) {
        if (present == null) unknown[0]++;
        return Boolean.TRUE.equals(present);
    }

    /** Fetch this user's staged rows from the daemon, insert-with-verify into our own providers, ack.
     *  live=false is the roam-in path (wait out session bring-up, then re-verify across passes). live=true
     *  (#149) is a text/call that arrived while this session is already up and running: insert immediately,
     *  no settle, single pass, and post an in-session notification so a message the user is waiting for pings. */
    static void run(Context ctx, boolean live) {
        // CLAIM the staged rows FIRST (GET-TELINGEST atomically takes the mailbox on the daemon side), THEN,
        // for a login (non-live) delivery, wait out session bring-up and re-verify. Claiming before the settle
        // is what makes a live SMS arriving during that window land in a FRESH mailbox delivered by its OWN
        // run -- so it can neither eat this login's backlog nor post a notification for every backlog row.
        List<String> reply = DaemonSocket.roundTripLines("GET-TELINGEST\n", 10_000);
        if (reply.isEmpty() || !reply.get(0).startsWith("OK") || reply.size() < 2) return;
        ensureSmsWrite(ctx);     // #149: cede moved OP_WRITE_SMS to Messaging; re-grant it so our insert lands.
        ensureCallLogGrant(ctx); // #135: grant our own CALL_LOG in this roamed user so the call insert lands.
        ensureSmsRead(ctx);      // NWP-20261006-07: so a resent text is found in Messages, not inserted twice.
        ensureReadRestrictedMessages(ctx); // #150: needed to write MMS part data (MmsProvider.openFile restricted-read).
        ensureNotificationListener(ctx); // task_c272758a (force-ours): our listener cancels Bugle's duplicate SMS notice
        ensureContactsRead(ctx); // NWP-20261201-29: so a text's notice can name its sender from this profile's contacts.
        if (!live) { try { Thread.sleep(SETTLE_MS); } catch (InterruptedException ignored) { return; } }
        int verified = 0;
        // insertedThisRun: SMS/MMS dedup across the 3 passes (#371) -- the in-memory guard, kept for a row this run
        // inserted and cannot see (a fallback row on GrapheneOS 2026110200, NWP-20261130-01). NWP-20261224-03: keyed by
        // the K2 identity (smsK2Key, mmsK2Key; docs/multi-device-convergence.md 6.3), not the time alone, so two texts
        // in one millisecond are both inserted. Since NWP-20261006-07 the chooser reads its own
        // Messages back (ensureSmsRead), so a text that is ALREADY there -- from an earlier session whose
        // acknowledgement was lost, NWP-20261006-05 -- is found and not inserted again. CALL rows do NOT use it
        // (a completed callExists() is authoritative via READ_CALL_LOG), so their re-verify passes re-check + re-insert a
        // dropped row. notified: post each missed-call notice once, independent of re-inserts. unknown (NWP-20261112-21):
        // how many row lookups this run did not complete -- counted for the log line after the final acknowledgement.
        final java.util.Set<String> insertedThisRun = new java.util.HashSet<>();
        final java.util.Set<Long> notified = new java.util.HashSet<>();
        final int[] unknown = new int[1];
        final TelSeen seen = new TelSeen(); // NWP-20261129-02: this run's read-back evidence
        final int passes = live ? 1 : REVERIFY_MS.length + 1; // login: settle + 2 re-verifies; live: once
        final boolean[] everOk = new boolean[reply.size()]; // NWP-20261005-15: did this row land on ANY pass
        final boolean[] acked = new boolean[reply.size()];  // NWP-20261006-05: its sealed copy released
        final boolean[] readOk = new boolean[reply.size()]; // NWP-20261130-01: an SMS or MMS this session read back
        final TelSub.Tally tally = new TelSub.Tally();      // NWP-20261130-01: the batch's one log line
        for (int pass = 0; pass < passes; pass++) {
            verified = 0;
            final TelSub.Sims sims = activeSims(ctx);
            seen.defaultSms = defaultSmsSub(); // NWP-20261204-11: the default SMS SIM this pass, for the read-back line
            for (int i = 1; i < reply.size(); i++) {
                if (deliver(ctx, reply.get(i), insertedThisRun, notified, unknown, sims, tally, seen)) { verified++; everOk[i] = true; }
            }
            // NWP-20261130-01: read each inserted SMS and MMS back, as the session's Messages would. A sign-in's later
            // passes ride out a commit race; a live run has only this pass, so it waits once.
            if (live && TelSub.notReadBack(reply, everOk, readOk) > 0) {
                try { Thread.sleep(LIVE_READBACK_MS); } catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }
            }
            readBackRows(ctx, reply, everOk, readOk, unknown);
            // NWP-20261006-05: release the sealed copy of each SMS/MMS that landed, as soon as its pass ends -- not
            // after the settle and the re-verify passes, so a session that ends mid-run does not get back a text it
            // already holds. Calls wait for the final call-log check below.
            ackLanded(ctx, reply, everOk, readOk, acked, false, unknown);
            if (pass + 1 >= passes) break;
            try { Thread.sleep(REVERIFY_MS[pass]); } catch (InterruptedException ignored) { break; }
        }
        android.util.Log.i("NowhereChooser", "telingest" + (live ? " (live)" : "") + ": " + verified + "/"
                + (reply.size() - 1) + " telephony row(s) verified in " + android.os.Process.myUserHandle());
        // #135 Part 3: GET-TELINGEST already CLAIMED (removed) the mailbox, so a call that never persisted would
        // be lost. For CALL rows a completed callExists() is authoritative; one that did not complete re-stages -- do a
        // FINAL check and, for any still missing (or unknown), RE-STAGE it (RESTAGE-TELINGEST) so a later kick (a
        // cold-lock resume re-kick, #385) retries it, rather than dropping it silently. A trailing retry token caps
        // the attempts so a permanently-failing row can't loop; once capped, log it LOUDLY and drop. (With
        // ensureCallLogGrant the insert normally succeeds, so this is the rare-transient-failure safety net.)
        for (int i = 1; i < reply.size(); i++) {
            String[] f = reply.get(i).split(" ");
            if (restageBase(f, true) >= 0) {
                try {
                    long when = Long.parseLong(f[1]);
                    // NWP-20261226-06: found by the call's K2 fields (docs/multi-device-convergence.md 6.3), as deliver() wrote them.
                    Boolean present = callExists(ctx, decTok(f[4]), when, Long.parseLong(f[3]), Integer.parseInt(f[2]));
                    if (present == null) unknown[0]++;
                    if (Boolean.TRUE.equals(present)) continue; // persisted -> fine; unknown re-stages like absent (the redelivery re-checks)
                    // Retry count = a 7th token (deliver() uses f[0..5]); f[5] echoed VERBATIM: a call row's "-<simTag>" (NWP-20260924-07).
                    String line = restageLine(f, 6, MAX_TEL_RETRIES);
                    if (line != null) {
                        DaemonSocket.roundTrip("RESTAGE-TELINGEST\n" + line + "\n", 5_000);
                        android.util.Log.w("NowhereChooser", "telingest: call row " + when + " did NOT persist after "
                                + passes + " pass(es) -- RE-STAGED (retry " + line.substring(line.lastIndexOf(' ') + 1)
                                + "/" + MAX_TEL_RETRIES + ")");
                    } else {
                        android.util.Log.w("NowhereChooser", "telingest: call row " + when
                                + " did NOT persist after " + MAX_TEL_RETRIES + " retries -- DROPPED");
                    }
                } catch (Throwable ignore) {}
            }
        }
        // NWP-20261005-15: ...and an SMS or MMS that never landed is re-staged too. Until now only calls were: an SMS
        // whose insert the provider refused (a session still under no_sms, frankel 0.5.41) was ACKed and lost, and the
        // daemon keeps no other copy of a row it handed to a live owner. "Never landed" is this run's own record --
        // deliver() returned false on every pass, i.e. the insert returned no row and the read-back did not see one
        // -- because an SMS read-back alone was not authoritative when this was written (READ_SMS was ceded; it is
        // granted back since NWP-20261006-07, and a session where that grant fails still behaves as here). The
        // daemon returns the row to the mailbox of the SIM it was claimed from, or drops it if that SIM was unassigned meanwhile. Same retry
        // cap as a call, carried the same way: one trailing token after the row's own fields.
        for (int i = 1; i < reply.size(); i++) {
            if (everOk[i]) continue;
            String[] f = reply.get(i).split(" ");
            int base = restageBase(f, false);
            if (base < 0) continue;
            long when = 0;
            try { when = Long.parseLong(f[1]); } catch (Throwable ignore) {}
            String line = restageLine(f, base, MAX_TEL_RETRIES);
            if (line != null) {
                DaemonSocket.roundTrip("RESTAGE-TELINGEST\n" + line + "\n", 5_000);
                android.util.Log.w("NowhereChooser", "telingest: " + f[0] + " row " + when + " did NOT land after "
                        + passes + " pass(es) -- RE-STAGED (retry " + line.substring(line.lastIndexOf(' ') + 1)
                        + "/" + MAX_TEL_RETRIES + ")");
            } else {
                android.util.Log.w("NowhereChooser", "telingest: " + f[0] + " row " + when
                        + " did NOT land after " + MAX_TEL_RETRIES + " retries -- DROPPED");
            }
        }
        ackLanded(ctx, reply, everOk, readOk, acked, true, unknown);
        // NWP-20261130-01: one line per batch, counts only (Tally takes only ints).
        android.util.Log.i("NowhereChooser", tally.line(live, TelSub.notReadBack(reply, everOk, readOk)));
        // NWP-20261112-21: counts only, never a number, a body or a time.
        if (unknown[0] > 0) android.util.Log.w("NowhereChooser", "telingest: " + unknown[0]
                + " row lookup(s) did not complete -- not inserted or acknowledged on that answer, asked again later");
        // NWP-20261129-02: can the session's reader see what this run inserted? Read after the last pass, so a provider
        // still settling at sign-in is not counted hidden. A read that cannot see (OP_READ_SMS ignored answers an empty
        // cursor, clearReadNotices' rule) is unknown, never hidden. A live run (one per text reaching a signed-in
        // session) sends nothing -- docs/product-decisions.md 2026-11-06 "twenty answers to harvest 60" #4: the
        // read-back line is for sign-in deliveries only, since a line per arrival puts each text's time into login.log,
        // which in-session reports carry (telSlowWait's rule); sign-in and resume deliveries insert through the same
        // deliver() with the same sub_id, and the daemon's "staged <n> sealed telephony item(s)" line already dates
        // them. Counts only.
        // NWP-20261224-03: this read-back asks by date alone (seen.sms holds times only). It decides nothing: the
        // insert and the acknowledgement ask smsExists, by the K2 fields.
        if (!live) {
            final boolean canRead = canReadMessages(ctx);
            for (long w : seen.sms) seen.readBack("sms", canRead ? exists(ctx, android.provider.Telephony.Sms.Inbox.CONTENT_URI, w) : null);
            for (long w : seen.mms) seen.readBack("mms", canRead ? mmsExists(ctx, w) : null);
        }
        if (TelSeen.sends(live, seen)) DaemonSocket.roundTrip("TELINGEST-SEEN\n" + seen.line() + "\n", 5_000);
        DaemonSocket.roundTrip("ACK-TELINGEST\n", 5_000);
        // NB (task_c272758a): deliver() posts OUR own in-session SMS notice for every injected row (single,
        // consistent ping, live + backlog); the default messaging app's OWN duplicate notice for a live row is
        // cancelled by MessagingSuppressor (our listener). Calls get postMissedCallNotice; MMS -> postRoamedMessageNotice.
        // #175 + task_c272758a, NWP-20261010-13: reading the message -- through our notice or by opening Messaging
        // directly -- clears our notice through MessagingSuppressor (clearReadNotices), at any time in the session.
        // Nothing waits for it here.
    }

    /** NWP-20261010-13: the tag of the notice for the message row that arrived at `when` -- "sms:<ms>" or "mms:<ms>".
     *  The tag IS the record of what the notice stands for (noticeRow reads it back), which is what lets the clear
     *  be stateless. The MMS notice was tagged "nowhere_mms" with an id hashed from the arrival, which cannot be read
     *  back, so it needed a static map to find its message. */
    static String noticeTag(String kind, long when) { return kind + ":" + when; }

    /** NWP-20261010-13: the message row a notice tag names, as {kind, arrival-ms} -- or null for any tag that is not
     *  exactly one noticeTag wrote (a missed-call notice, a gate notice, a malformed or non-canonical number), which
     *  the clear never touches. Canonical means the round trip: "sms:007" and "sms:+7" name no row. */
    static String[] noticeRow(String tag) {
        if (tag == null) return null;
        int c = tag.indexOf(':');
        if (c < 0) return null;
        String kind = tag.substring(0, c), ms = tag.substring(c + 1);
        if (!"sms".equals(kind) && !"mms".equals(kind)) return null;
        long when;
        try { when = Long.parseLong(ms); } catch (NumberFormatException e) { return null; }
        if (when <= 0 || !tag.equals(noticeTag(kind, when))) return null;
        return new String[]{kind, ms};
    }

    /** NWP-20261010-13: the provider query that finds the row a notice names, as {uri, selection, argument}. An SMS by
     *  its arrival-ms date, the key every insert is verified by (exists()); an MMS by the message id stamped at its
     *  insert (mmsKey) -- its date is in seconds, too coarse to name one message, and its row id is not in the tag. */
    static String[] rowQuery(String[] row) {
        if ("mms".equals(row[0])) return new String[]{"content://mms", "m_id=?", mmsKey(Long.parseLong(row[1]))};
        return new String[]{"content://sms", "date=?", row[1]};
    }

    // NWP-20261010-13: what the provider says about a notice's row, besides its "read" column (0 unread, >0 read).
    static final int ROW_BLIND = -1; // could not ask: no READ_SMS grant or op, no cursor, or the query threw
    static final int ROW_GONE = -2;  // asked and answered: there is no such row
    // ...and what a sweep does with the notice.
    static final int NOTICE_CLEAR = 1; // cancel it
    static final int NOTICE_POLL = 0;  // keep it, and keep the re-sweep going for it
    static final int NOTICE_KEEP = -1; // keep it, and do not re-sweep for it
    // A row the provider says is gone, in a notice younger than this, may still be on its way: at sign-in an
    // immediate read-back races the provider's commit and false-negatives (see deliver()). Longer than the whole
    // login delivery (SETTLE_MS + REVERIFY_MS).
    static final long GONE_GRACE_MS = 120_000L;

    /** NWP-20261010-13: a row's state from one read-back. canRead is our READ_SMS permission AND its app-op: with the
     *  op ignored the provider answers an EMPTY cursor, not an error, so without this a blind read-back would look
     *  like every row gone. answered is a cursor came back; found is it had a row; read is that row's column. */
    static int rowState(boolean canRead, boolean answered, boolean found, int read) {
        if (!canRead || !answered) return ROW_BLIND;
        if (!found) return ROW_GONE;
        return Math.max(read, 0);
    }

    /** NWP-20261010-13: what a sweep does with a notice, from its row's state and the notice's age:
     *  - read: CLEAR -- reading the message, anywhere, clears our notice, as a native one clears.
     *  - unread: POLL -- keep it; a read that notifies no observer is caught by the bounded re-sweep.
     *  - gone, and older than GONE_GRACE_MS: CLEAR -- the conversation was deleted, and Bugle drops its notice on a
     *    delete too. Younger: POLL, since the row may still be committing; the re-sweep decides it once it is old.
     *  - blind: KEEP, and no re-sweep -- nothing is cleared on a read-back that could not see, and polling a
     *    read-back that cannot see would never end. A tap or a swipe still clears it. */
    static int noticeAction(int state, long ageMs) {
        if (state > 0) return NOTICE_CLEAR;
        if (state == 0) return NOTICE_POLL;
        if (state == ROW_GONE) return ageMs >= GONE_GRACE_MS ? NOTICE_CLEAR : NOTICE_POLL;
        return NOTICE_KEEP;
    }

    /** NWP-20261010-13: each of these active notice tags that names a message row, in order, with what a sweep does
     *  with it (noticeAction). ageOf gives a notice's age in ms; stateOf answers a rowQuery with rowState. A tag that
     *  names no row (noticeRow) is left out and never looked up; a repeated tag is decided once. */
    static java.util.Map<String, Integer> noticeActions(java.util.List<String> tags,
                                                        java.util.function.ToLongFunction<String> ageOf,
                                                        java.util.function.ToIntFunction<String[]> stateOf) {
        java.util.Map<String, Integer> out = new java.util.LinkedHashMap<>();
        if (tags == null) return out;
        for (String tag : tags) {
            String[] row = noticeRow(tag);
            if (row == null || out.containsKey(tag)) continue;
            out.put(tag, noticeAction(stateOf.applyAsInt(rowQuery(row)), ageOf.applyAsLong(tag)));
        }
        return out;
    }

    /** NWP-20261010-13 (#175, task_c272758a): cancel each of our message notices whose message is now read -- or whose
     *  conversation is gone -- so reading it in Messaging, not only tapping our notice, clears ours, as a native
     *  notice would. STATELESS: the notices come from the NotificationManager (this package, this user) and the
     *  rows from the provider, on every call, so it holds nothing that a second text, a second delivery run or a
     *  restarted process can lose. Called by MessagingSuppressor. Returns {notices to re-sweep for (POLL), notices
     *  cleared}. Same user throughout: the notice, Messaging and the rows are all the roamed user's. */
    static int[] clearReadNotices(Context ctx) {
        android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
        if (nm == null) return new int[]{0, 0};
        android.service.notification.StatusBarNotification[] active;
        try { active = nm.getActiveNotifications(); } catch (Throwable t) { return new int[]{0, 0}; }
        if (active == null) return new int[]{0, 0};
        final long now = System.currentTimeMillis();
        final java.util.Map<String, Long> posted = new java.util.HashMap<>();
        java.util.List<String> tags = new java.util.ArrayList<>();
        for (android.service.notification.StatusBarNotification sbn : active) {
            if (noticeRow(sbn.getTag()) == null) continue;
            tags.add(sbn.getTag());
            posted.put(sbn.getTag(), sbn.getPostTime());
        }
        if (tags.isEmpty()) return new int[]{0, 0};
        final boolean canRead = canReadMessages(ctx);
        final java.util.Set<String> gone = new java.util.HashSet<>(); // the rowQuery args answered ROW_GONE
        java.util.Map<String, Integer> act = noticeActions(tags, tag -> now - posted.get(tag), q -> {
            int st = readState(ctx, q, canRead);
            if (st == ROW_GONE) gone.add(q[0] + "|" + q[2]);
            return st;
        });
        int poll = 0, cleared = 0, clearedGone = 0;
        for (android.service.notification.StatusBarNotification sbn : active) {
            Integer a = act.get(sbn.getTag());
            if (a == null) continue;
            if (a == NOTICE_CLEAR) {
                try { nm.cancel(sbn.getTag(), sbn.getId()); cleared++; } catch (Throwable ignore) {}
                String[] q = rowQuery(noticeRow(sbn.getTag()));
                if (gone.contains(q[0] + "|" + q[2])) clearedGone++;
            } else if (a == NOTICE_POLL) {
                poll++;
            }
        }
        // Counts only, never a number, a body or a time. GONE cannot tell a conversation the user deleted from a row
        // that vanished after its insert (the provider settling at sign-in, see deliver()), so a gone clear is counted
        // apart: a vanished text leaves this trace even though its notice goes.
        if (cleared > 0) {
            android.util.Log.i("NowhereChooser", "NWP-20261010-13 cleared " + cleared + " message notice(s), "
                    + clearedGone + " of them for a row that is gone (deleted, or vanished after its insert)");
        }
        if (cleared > 0) syncMessageSummary(ctx); // NWP-20261118-16: the summary goes with the group's last notice
        if (!canRead) android.util.Log.w("NowhereChooser", "NWP-20261010-13 cannot read Messages: notices kept, not polled");
        return new int[]{poll, cleared};
    }

    /** NWP-20261010-13: whether our read-back can see Messages at all: READ_SMS granted (ensureSmsRead) AND its app-op
     *  allowed, the op the #148 cede moves to Messaging. Only MODE_ALLOWED counts -- anything else reads as blind. */
    private static boolean canReadMessages(Context ctx) {
        try {
            if (ctx.checkSelfPermission(android.Manifest.permission.READ_SMS)
                    != android.content.pm.PackageManager.PERMISSION_GRANTED) return false;
            android.app.AppOpsManager ao = ctx.getSystemService(android.app.AppOpsManager.class);
            return ao != null && ao.unsafeCheckOpNoThrow(android.app.AppOpsManager.OPSTR_READ_SMS,
                    android.os.Process.myUid(), ctx.getPackageName()) == android.app.AppOpsManager.MODE_ALLOWED;
        } catch (Throwable t) {
            return false;
        }
    }

    /** NWP-20261010-13: one read-back of the row a rowQuery finds, as rowState. */
    private static int readState(Context ctx, String[] q, boolean canRead) {
        if (!canRead) return rowState(false, false, false, 0);
        try (Cursor c = ctx.getContentResolver().query(Uri.parse(q[0]), new String[]{"read"}, q[1],
                new String[]{q[2]}, null)) {
            if (c == null) return rowState(true, false, false, 0);
            boolean found = c.moveToFirst();
            return rowState(true, true, found, found ? c.getInt(0) : 0);
        } catch (Throwable t) {
            return rowState(true, false, false, 0);
        }
    }

    /** NWP-20261130-01: the snapshot of the active SIMs this user can see, for TelSub.file. The plain list, which the
     *  platform filters by user: a row must go under a SIM this session can read. A failure, or an ICCID that does not
     *  read, leaves no match for that SIM, so its rows take the fallback and count in the batch line. */
    private static TelSub.Sims activeSims(Context ctx) {
        try {
            android.telephony.SubscriptionManager sm = ctx.getSystemService(android.telephony.SubscriptionManager.class);
            List<android.telephony.SubscriptionInfo> list = sm == null ? null : sm.getActiveSubscriptionInfoList();
            if (list == null) return TelSub.Sims.NONE;
            int[] ids = new int[list.size()];
            String[] iccids = new String[list.size()];
            for (int i = 0; i < ids.length; i++) {
                ids[i] = list.get(i).getSubscriptionId();
                try { iccids[i] = list.get(i).getIccId(); } catch (Throwable ignore) {}
            }
            return new TelSub.Sims(ids, iccids);
        } catch (Throwable t) {
            return TelSub.Sims.NONE;
        }
    }

    /** NWP-20261204-11: the default SMS subscription, which MmsProvider checks the addr and part inserts against
     *  (they carry no sub_id). -1 when there is none or the read throws. It is counted, never logged. */
    private static int defaultSmsSub() {
        try {
            return android.telephony.SubscriptionManager.getDefaultSmsSubscriptionId();
        } catch (Throwable t) {
            return -1;
        }
    }

    /** NWP-20261130-01: read back each SMS and MMS that landed and has not read back yet, through the provider the
     *  session's Messages reads, under the same per-user filter. Only a lookup that found the row sets readOk; a
     *  blind or failed lookup counts in unknown. */
    private static void readBackRows(Context ctx, List<String> reply, boolean[] everOk, boolean[] readOk, int[] unknown) {
        boolean canRead = canReadMessages(ctx);
        for (int i = 1; i < reply.size(); i++) {
            if (!everOk[i] || readOk[i]) continue;
            String[] f = reply.get(i).split(" ");
            boolean mms = "mms".equals(f[0]);
            if (!mms && !"sms".equals(f[0])) continue;
            try {
                long when = Long.parseLong(f[1]);
                Boolean present = TelSub.lookup(canRead, mms ? mmsExists(ctx, when)
                        : smsExists(ctx, decTok(f[4]), when, decTok(f[5])));
                readOk[i] = readBack(present, unknown);
            } catch (Throwable ignore) {}
        }
    }

    /** NWP-20261006-05: tell the daemon which rows LANDED, so it drops their sealed copies (ACK-TELROWS). A row never
     *  acknowledged keeps its copy, pending, and comes back at the profile's next sign-in if this session ends first.
     *  An SMS or MMS landed when this session read it back (readBackRows, NWP-20261130-01: a Uri from the insert is not
     *  enough, because the provider takes a row its filter then hides); a call (only when calls is set, after the final
     *  pass) only if the call log shows it -- the check the call re-stage uses, so a call that vanished keeps its copy.
     *  Each row is acknowledged once; acked records which. A call lookup that did not complete counts in unknown and
     *  acknowledges nothing (NWP-20261112-21). */
    private static void ackLanded(Context ctx, List<String> reply, boolean[] everOk, boolean[] readOk, boolean[] acked,
                                  boolean calls, int[] unknown) {
        StringBuilder keys = new StringBuilder();
        int n = 0;
        for (int i = 1; i < reply.size(); i++) {
            if (acked[i]) continue;
            String[] f = reply.get(i).split(" ");
            if (f.length < 2 || !TelSub.ackable(f[0], everOk[i], readOk[i])) continue;
            if ("call".equals(f[0])) {
                if (!calls) continue;
                try {
                    // NWP-20261226-06: found by the call's K2 fields (docs/multi-device-convergence.md 6.3), as deliver() wrote them.
                    Boolean present = callExists(ctx, decTok(f[4]), Long.parseLong(f[1]), Long.parseLong(f[3]), Integer.parseInt(f[2]));
                    if (present == null) unknown[0]++;
                    if (!Boolean.TRUE.equals(present)) continue; // NWP-20261112-21: acknowledged only on a lookup that found it
                } catch (Throwable t) { continue; }
            }
            keys.append(f[0]).append(' ').append(f[1]).append('\n');
            acked[i] = true;
            n++;
        }
        if (n > 0) DaemonSocket.roundTrip("ACK-TELROWS\n" + n + "\n" + keys, 5_000);
    }

    /** One row, verify-first: "&lt;kind&gt; &lt;when_ms&gt; &lt;call_type&gt; &lt;dur_sec&gt; &lt;from_b64&gt; &lt;body_b64&gt;"
     *  (the agent's telingest wire format; an EMPTY from/body is the "-" sentinel -- an empty base64 token would not survive
     *  DaemonSocket's line trim + split(" ")'s trailing-empty drop, which silently rejected every call row in the first cut;
     *  a CALL's body slot is "-" or "-<simTag>", never read, NWP-20260924-07; an SMS may carry "sim:&lt;tag&gt;" after its
     *  body, NWP-20261130-01). Returns true when the row is VERIFIED present;
     *  false, inserting nothing, when its lookup did not complete (counted in unknown, NWP-20261112-21). */
    private static boolean deliver(Context ctx, String line, java.util.Set<String> insertedThisRun,
                                   java.util.Set<Long> notified, int[] unknown, TelSub.Sims sims, TelSub.Tally tally, TelSeen seen) {
        try {
            String[] f = line.split(" ");
            // #150 P4: MMS arrives as "mms <when> <telItem_json_b64>" (3 tokens, not the 6-token sms/call
            // line) -- route it to the multi-table content://mms insert before the 6-token guard.
            if (f.length >= 3 && "mms".equals(f[0])) return deliverMms(ctx, f, insertedThisRun, unknown, sims, tally, seen);
            if (f.length < 6) return false;
            long when = Long.parseLong(f[1]);
            String from = decTok(f[4]);
            String body = null; // NWP-20261224-03: an SMS body, decoded once; the insert and every K2 look-up use it
            int callType = 0;   // NWP-20261226-06: a call's type and duration, parsed once; the insert and both
            long durSec = 0L;   // callExists look-ups use them (docs/multi-device-convergence.md 6.3)
            Uri uri;
            boolean missedCall = false;
            int sub = TelSub.NO_SUB;
            final boolean isCall = "call".equals(f[0]);
            ContentValues v = new ContentValues();
            if ("sms".equals(f[0])) {
                uri = android.provider.Telephony.Sms.Inbox.CONTENT_URI;
                body = decTok(f[5]);
                v.put("address", from);
                v.put("body", body);
                v.put("date", when);
                v.put("date_sent", 0L); // NWP-20261224-03: stored as smsExists asks for it (SMS_K2_WHERE)
                v.put("read", 0);
                // NWP-20261130-01: filed under the real subscription of the SIM it arrived on. The provider's read
                // filter is sub-associated-with-caller-user, plus sub_id==-1 only for user 0 since GrapheneOS
                // 2026110200 (c756a6ab4). We still do NOT associate the SIM with the session (that reroutes inbound
                // delivery natively to Messaging, which as an ordinary app cannot WRITE it): our privileged agent stays
                // the writer. ~~#148: tag the row -1 so the roamed user's Messaging can DISPLAY it.~~ (Superseded by the
                // 2026-11-06 decision. -1 stays only as the fallback for a row with no tag or a SIM not in this session;
                // on 2026110200 such a row is hidden, does not read back, and keeps its sealed copy.) The row lives in
                // this user's own CE mmssms.db (wipes with the session, no cross-profile leak).
                sub = TelSub.file(v, TelSub.rowTag(f), sims);
            } else if (isCall) {
                uri = android.provider.CallLog.Calls.CONTENT_URI; // WRITE/READ_CALL_LOG granted per-user (ensureCallLogGrant)
                callType = Integer.parseInt(f[2]);                // agent stores CallLog.Calls types (incoming/missed)
                durSec = Long.parseLong(f[3]);
                v.put("number", from);
                v.put("date", when);
                v.put("type", callType);
                v.put("duration", durSec);
                v.put("new", 1);
                missedCall = callType == android.provider.CallLog.Calls.MISSED_TYPE; // 3 -> owner needs a ping at login
                // NWP-20261216-10: the call log names the line the call came in on. The row's SIM (TelSub.callTag) maps
                // to its active subscription, and that subscription to its PhoneAccount as placeOwnerCall finds it. Only
                // the two PHONE_ACCOUNT columns are written: an unknown column makes the insert throw and loses the
                // call. No match, or any failure, leaves the row as before (no account) and never fails the insert.
                sub = TelSub.subFor(TelSub.callTag(f), sims);
                if (sub != TelSub.NO_SUB) {
                    try {
                        android.telecom.TelecomManager tc = ctx.getSystemService(android.telecom.TelecomManager.class);
                        android.telephony.TelephonyManager tm = ctx.getSystemService(android.telephony.TelephonyManager.class);
                        android.telecom.PhoneAccountHandle acct = null;
                        for (android.telecom.PhoneAccountHandle h : tc.getCallCapablePhoneAccounts()) {
                            try { if (tm.getSubscriptionId(h) == sub) { acct = h; break; } } catch (Throwable ig) {}
                        }
                        if (acct != null) {
                            String comp = acct.getComponentName().flattenToString();
                            String id = acct.getId();
                            v.put(android.provider.CallLog.Calls.PHONE_ACCOUNT_COMPONENT_NAME, comp);
                            v.put(android.provider.CallLog.Calls.PHONE_ACCOUNT_ID, id);
                        }
                    } catch (Throwable t) {
                        v.remove(android.provider.CallLog.Calls.PHONE_ACCOUNT_COMPONENT_NAME);
                        v.remove(android.provider.CallLog.Calls.PHONE_ACCOUNT_ID);
                    }
                }
            } else return false;
            // Dedup / re-verify strategy differs by kind (#135 Part 3):
            //  - SMS: insertedThisRun guards the 3 passes against a double-insert (#371). Its cost: a row that
            //    VANISHES after an apparently-good insert is never re-checked (the short-circuit hides it). Since
            //    NWP-20261006-07 the look-up below can read Messages (ensureSmsRead), so a text ANOTHER session already
            //    inserted -- redelivered because its acknowledgement was lost -- is found and not shown twice. Since
            //    NWP-20261224-03 a text is found by its K2 fields (smsK2Key, smsExists), so a different text in the
            //    same millisecond is a new row.
            //  - CALL: READ_CALL_LOG IS granted (ensureCallLogGrant), so a completed callExists() is AUTHORITATIVE. We
            //    do NOT short-circuit on insertedThisRun -- every pass re-checks callExists() and RE-INSERTS a call row
            //    that the provider dropped after insert. Idempotent because only a completed lookup that found no row
            //    inserts: a lookup that did not complete (the provider restarting during bring-up) answers unknown and
            //    inserts nothing (rowStep RETRY, NWP-20261112-21). Since NWP-20261226-06 a call is found by its K2
            //    fields (number, date, duration, type: CALL_K2_WHERE), so a different call in the same millisecond is
            //    a new row.
            if (!isCall && insertedThisRun.contains(smsK2Key(from, when, body))) return true; // SMS dedup
            // NWP-20261130-01: an SMS lookup by a reader without READ_SMS is unknown, never "absent" (TelSub.lookup).
            Boolean found = isCall ? callExists(ctx, from, when, durSec, callType) : smsExists(ctx, from, when, body);
            int step = rowStep(isCall ? found : TelSub.lookup(canReadMessages(ctx), found));
            if (step == DONE) return true; // present: fresh dedup, or confirmed-persisted on a re-verify pass
            if (step != INSERT) { unknown[0]++; return false; } // NWP-20261112-21: unknown -- insert nothing, ask again later
            // insert() returns the new row's Uri on success -- trust it on the FIRST insert (an immediate look-up
            // re-read races the provider's async commit and false-negatives). A later re-verify pass then re-checks
            // callExists() (settled by then) and, for a CALL, re-inserts if the row vanished.
            Uri ins = ctx.getContentResolver().insert(uri, v);
            if (ins != null && !isCall) seen.inserted("sms", when); // NWP-20261129-02: a call is never counted
            if (ins != null && !isCall) tally.inserted(sub); // NWP-20261130-01: the batch line
            boolean ok = ins != null || readBack(isCall ? callExists(ctx, from, when, durSec, callType) : smsExists(ctx, from, when, body), unknown); // read back only on a null result
            if (ok) {
                if (!isCall) insertedThisRun.add(smsK2Key(from, when, body)); // SMS: remember it so no later pass re-inserts (calls rely on callExists())
                // Post the missed-call notice EXACTLY ONCE per row (notified.add is true only the first time), so a
                // re-verify re-insert of a vanished call doesn't re-ping the owner. A missed call delivered at
                // login has no live MissedCallNotifier behind it and the dialer doesn't notify on an inserted row,
                // so without this the seal-for-owner miss (#163 P2) would land silently. Owner's own in-session
                // data -> showing the caller number matches native behaviour (no leak).
                if (missedCall && notified.add(when)) postMissedCallNotice(ctx, from, when);
                // task_c272758a: post OUR own in-session SMS notice for every injected row -- the single, consistent
                // ping in BOTH the live and backlog cases (Chester's ask: always ours, not the messaging app's). The
                // default messaging app's OWN duplicate notice for a live row is cancelled by MessagingSuppressor
                // (our NotificationListenerService, enabled at login), which also clears ours once the message is
                // read: its tag names the row (noticeTag, clearReadNotices -- NWP-20261010-13).
                if (!isCall && notified.add(when)) {
                    postRoamedMessageNotice(ctx, noticeTag("sms", when), from, null, body, null, when);
                }
            }
            return ok;
        } catch (Throwable t) {
            // SecurityException here means a perm/role regression -- log it loudly; the verify-first shape
            // makes the next pass a safe no-op retry either way.
            android.util.Log.w("NowhereChooser", "telingest row", t);
            return false;
        }
    }

    /** #150 P4: insert one sealed-then-decrypted MMS into THIS roamed user's own per-user MMS provider so
     *  its Messaging displays it. Wire: "mms &lt;when_ms&gt; &lt;telItem_json_b64&gt; [sim:&lt;tag&gt;]" (serializeTelIngest).
     *  Multi-table, mirroring an inbound M-Retrieve.conf persist (a minimal PduPersister): a pdu row
     *  (content://mms, msg_box=inbox, m_type=RETRIEVE_CONF, date in SECONDS, sub_id the row's SIM's subscription, as an
     *  SMS, NWP-20261130-01, ~~sub_id=-1 so the read-filter's INVALID clause lets the roamed Messaging show it~~
     *  (superseded by the 2026-11-06 decision)), the FROM address row,
     *  then each part (text/smil -&gt; the "text" column; media -&gt; the bytes via openOutputStream). A text-only MMS
     *  saves its parts first, under a placeholder id, and moves them to the pdu in one update (NWP-20261204-10). Dedup
     *  via insertedThisRun within a run, and across sessions by the message id it stamps (mmsExists,
     *  NWP-20261006-07), which comes last: the sealed copy goes as soon as mmsExists finds the message, so a row whose
     *  delivery was cut off must not be found (mmsHalfKey). OP_WRITE_SMS (ensureSmsWrite, run())
     *  authorises the mms write too. A lookup that did not complete inserts nothing (unknown, NWP-20261112-21). */
    private static boolean deliverMms(Context ctx, String[] f, java.util.Set<String> insertedThisRun, int[] unknown,
                                      TelSub.Sims sims, TelSub.Tally tally, TelSeen seen) {
        try {
            long when = Long.parseLong(f[1]);
            if (insertedThisRun.contains(mmsK2Key(when))) return true; // dedup across the 3 verify passes
            // NWP-20261006-07: and across sessions -- an MMS an earlier session inserted, redelivered because its
            // acknowledgement was lost (NWP-20261006-05), is already in this profile's Messages. Found by the
            // message id we stamp on every insert below: its date is only in SECONDS, too coarse to name one message.
            int step = rowStep(TelSub.lookup(canReadMessages(ctx), mmsExists(ctx, when)));
            if (step == DONE) return true;
            if (step != INSERT) { unknown[0]++; return false; } // NWP-20261112-21: unknown -- insert nothing, ask again later
            byte[] jb = android.util.Base64.decode(f[2], android.util.Base64.NO_WRAP);
            org.json.JSONObject o = new org.json.JSONObject(new String(jb, java.nio.charset.StandardCharsets.UTF_8));
            String from = o.optString("from", "");
            String subject = o.optString("subject", "");
            String note = o.optString("note", ""); // #150 degrade tag (e.g. "too-large"): rendered as a hint below
            org.json.JSONArray parts = o.optJSONArray("parts");

            // First, so that the thread is found or made after the delete: a thread that no message points to may go.
            dropHalfMms(ctx, when);

            // Compute the conversation thread from the SENDER and set it on the pdu. Without this the MMS
            // never joins the sender's thread (for MMS the addr row is inserted AFTER the pdu, so the provider
            // can't auto-derive it at pdu-insert time) -> Messaging shows "unknown sender" AND skips notifying
            // (Bugle notifies on messages it can attribute). getOrCreateThreadId also creates the canonical
            // address so the sender resolves.
            long threadId = 0;
            if (!from.isEmpty()) {
                try {
                    java.util.HashSet<String> recips = new java.util.HashSet<>();
                    recips.add(from);
                    threadId = android.provider.Telephony.Threads.getOrCreateThreadId(ctx, recips);
                } catch (Throwable ignore) {}
            }

            // Decode the parts and decide the hint BEFORE the pdu insert (no provider call): a text-only MMS is
            // written parts first, so the plan needs every part's type.
            int n = parts == null ? 0 : parts.length();
            StringBuilder preview = new StringBuilder();
            boolean hasMedia = false;
            String mediaLabel = null; // #150: label the notice by the media KIND, not a hardcoded "Photo"
            String[] cts = new String[n + 1];
            String[] names = new String[n + 1];
            byte[][] datas = new byte[n + 1][];
            for (int i = 0; i < n; i++) {
                org.json.JSONObject p = parts.getJSONObject(i);
                String ct = p.optString("ct", "application/octet-stream");
                byte[] data = android.util.Base64.decode(p.optString("data", ""), android.util.Base64.NO_WRAP);
                cts[i] = ct;
                names[i] = p.optString("name", "");
                datas[i] = data;
                if (ct.startsWith("text/plain")) {
                    String s = new String(data, java.nio.charset.StandardCharsets.UTF_8).trim();
                    if (!s.isEmpty()) { if (preview.length() > 0) preview.append(' '); preview.append(s); }
                } else if (ct.startsWith("image/") || ct.startsWith("video/") || ct.startsWith("audio/")) {
                    hasMedia = true;
                    // #150: a video MMS was reading "Photo". Label by kind, video winning over a co-attached image.
                    String kind = ct.startsWith("video/") ? "🎥 Video" : ct.startsWith("audio/") ? "🎙 Audio" : "📷 Photo";
                    if (mediaLabel == null || "🎥 Video".equals(kind)) mediaLabel = kind;
                }
            }
            // #150: a DEGRADED MMS (e.g. over-cap -> media dropped by the seal, note="too-large") arrives with
            // no parts. Render the reason as a text part so the thread isn't a blank bubble and the in-session
            // notice says something useful instead of a bare "New message".
            boolean hint = MmsIngestPlan.hint(note, preview.length() > 0, hasMedia);
            if (hint) {
                String text = "too-large".equals(note)
                        ? "[Attachment too large to download]"
                        : "[Message couldn't be downloaded]";
                cts[n] = "text/plain";
                names[n] = "hint.txt";
                datas[n] = text.getBytes(java.nio.charset.StandardCharsets.UTF_8);
                preview.append(text);
            }
            int total = hint ? n + 1 : n;
            boolean textOnly = MmsIngestPlan.textOnly(java.util.Arrays.asList(cts).subList(0, total));

            ContentValues pdu = new ContentValues();
            pdu.put("date", when / 1000L); // MMS date is SECONDS (SMS date is ms) -- wrong scale => wrong day
            pdu.put("msg_box", 1);         // MESSAGE_BOX_INBOX
            pdu.put("read", 0);
            pdu.put("seen", 0);
            pdu.put("m_type", 132);        // PduHeaders.MESSAGE_TYPE_RETRIEVE_CONF
            pdu.put("ct_t", "application/vnd.wap.multipart.related");
            int sub = TelSub.file(pdu, TelSub.rowTag(f), sims); // NWP-20261130-01: its SIM's subscription, as an SMS
            pdu.put("m_id", mmsHalfKey(when)); // its own id comes last, after every write (nameMms)
            if (threadId > 0) pdu.put("thread_id", threadId); // join the sender's conversation (fixes attribution + notify)
            if (!subject.isEmpty()) { pdu.put("sub", subject); pdu.put("sub_cs", 106); }
            pdu.put("text_only", textOnly ? 1 : 0); // NWP-20261204-10: as PduPersister sets it
            // NWP-20261204-10, row "An inbound text MMS is delivered but shows an empty balloon in the Messaging
            // app". Messaging imports an MMS when its pdu lands, so a pdu with no parts yet can import as an empty
            // balloon. That is a hypothesis; the handset check in the row decides it. AOSP's PduPersister.persist
            // saves the parts under a placeholder message id first, inserts the pdu, then moves the parts to it in
            // one update. A text-only MMS is written the same way here. A refused placeholder part, or an update
            // that does not move every part, falls back to today's order (parts after the pdu, under its id). A
            // media MMS keeps today's order: openOutputStream's lookup is not proven to see a part with no pdu.
            long ph = MmsIngestPlan.placeholderMid(when);
            boolean[] ok = new boolean[total];
            boolean early = false;
            if (textOnly) {
                deleteMmsParts(ctx, ph); // an earlier attempt of this same unacknowledged delivery that died midway
                early = true;
                for (int k = 0; k < total && early; k++) {
                    ok[k] = insertMmsPart(ctx, ph, k, cts[k], names[k], datas[k], sub);
                    early = ok[k];
                }
                if (!early) deleteMmsParts(ctx, ph); // a refused part: this message takes today's order
            }
            Uri mmsUri = ctx.getContentResolver().insert(Uri.parse("content://mms"), pdu);
            if (mmsUri == null && early) deleteMmsParts(ctx, ph);
            if (mmsUri == null) return false;
            seen.inserted("mms", when); // NWP-20261129-02
            tally.inserted(sub); // NWP-20261130-01: the batch line
            seen.mmsDefault(sub, sims.subIds); // NWP-20261204-11: "... an MMS delivered into a session can arrive without
            // its sender or its parts on a two-SIM phone" -- was it filed off the default SMS SIM, or that SIM unseen
            long id = android.content.ContentUris.parseId(mmsUri);
            if (early) {
                int moved = -1;
                try {
                    ContentValues mv = new ContentValues();
                    mv.put("mid", id);
                    moved = ctx.getContentResolver().update(Uri.parse("content://mms/" + ph + "/part"), mv, null, null);
                } catch (Throwable ignore) {}
                if (moved != total) {
                    android.util.Log.w("NowhereChooser", "mms parts-first: moved " + moved + " of " + total
                            + ", re-inserting under the message");
                    deleteMmsParts(ctx, ph);
                    deleteMmsParts(ctx, id); // a partial move left some under id: re-inserting all must not duplicate
                    early = false;
                }
            }

            // FROM address (type 137) so Messaging attributes the sender; charset 106 = UTF-8.
            ContentValues addr = new ContentValues();
            addr.put("address", from.isEmpty() ? "insert-address-token" : from);
            addr.put("type", 137);
            addr.put("charset", 106);
            // NWP-20270102-06: insertChild tags it with the pdu's sub_id first, untagged as the fallback
            Uri addrUri = null; // NWP-20261129-02: still non-fatal; a throw counts as not inserted
            try { addrUri = insertChild(ctx, Uri.parse("content://mms/" + id + "/addr"), addr, sub); } catch (Throwable ignore) {}
            seen.addr(addrUri != null);

            if (!early) {
                for (int k = 0; k < total; k++) ok[k] = insertMmsPart(ctx, id, k, cts[k], names[k], datas[k], sub);
            }
            for (boolean b : ok) seen.part(b); // NWP-20261129-02: each part's final outcome, once
            if (!nameMms(ctx, id, when)) return false; // not found under its id, so the next pass or sign-in writes it anew
            insertedThisRun.add(mmsK2Key(when));
            // #150 (i): Bugle imports a sealed MMS delivered at login via its provider sync, but -- unlike a
            // live SMS -- treats the back-dated row as historical catch-up and does NOT raise a notification
            // (verified on lynx: read=0 at insert, no com.android.messaging notice; the owner missed it). MMS
            // has NO live path (every MMS lands via this login/backlog path, see P2), so the chooser posts its own.
            // On LineageOS Messaging can answer a picture message too, from its receiver of MMS_DOWNLOADED (read in its
            // source, not seen on a phone): the gate switches that receiver off before the download (NWP-20270107-01).
            // #175, NWP-20261010-13: tagged by its arrival, so MessagingSuppressor clears it once the MMS is read.
            postRoamedMessageNotice(ctx, noticeTag("mms", when), from, subject, preview.toString(), mediaLabel, when);
            android.util.Log.i("NowhereChooser", "#150 MMS ingested id=" + id + " parts=" + n);
            return true;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "mms ingest row", t);
            return false;
        }
    }

    /** #150 (i): post a NEW-MESSAGE notification for a delivered MMS in the ROAMED owner's OWN session.
     *  (Reuses TEL_CHANNEL, defined below alongside postMissedCallNotice -- same "Messages & calls" channel.)
     *  Distinct from SmsDeliverReceiver.postMessageNotice, which is the CONTENT-FREE notice shown at the GATE
     *  (a shared, pre-login screen) -- here we are inside the authenticated owner's session, so a normal
     *  content notification (sender + a short preview, tappable to the conversation) is appropriate, exactly
     *  like a phone's built-in messaging notification. VISIBILITY_PRIVATE still hides the content on a
     *  warm-locked keyguard. Tapping opens the sender's thread in the default messaging app (Bugle).
     *  NWP-20261010-13: the lock screen shows the PUBLIC version, which is content-free ("New message", no sender,
     *  no text) -- with none, a redacted row said only the app's label. Both versions are named "Messages" instead of
     *  the chooser's label, "Profile" (Chester, 2026-10-10; SmsDeliverReceiver.substituteAppName): the public version
     *  is drawn from its own extras, so it carries the name too. The name stays "Messages" whichever app holds the
     *  SMS role: since 2026-10-11 that is the profile's own choice (SmsRoleRoam), and the tap opens THAT app
     *  (messageTapPackage) -- the sender's thread when it handles VIEW sms:, else its SENDTO smsto: compose screen.
     *  NWP-20261118-16: every message notice is in one group (MessageGroup.KEY), with a summary of ours.
     *  NWP-20261201-29: the title is the sender's name from this profile's contacts, else the number (SenderName). */
    private static void postRoamedMessageNotice(Context ctx, String tag, String from, String subject, String preview,
                                                String mediaLabel, long when) {
        try {
            android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
            if (nm == null) return;
            SmsDeliverReceiver.ensureTelChannel(nm); // HIGH + explicit sound + vibrate -> the roamed session alerts
            String title = SenderName.senderTitle(from, SenderName.lookUpSender(from, android.os.UserHandle.myUserId()) ? contactName(ctx, from) : null);
            String body = preview == null ? "" : preview.trim();
            if (body.isEmpty() && subject != null) body = subject.trim();
            if (mediaLabel != null) body = body.isEmpty() ? mediaLabel : (body + "  " + mediaLabel);
            if (body.isEmpty()) body = "New message";
            android.app.PendingIntent pi = android.app.PendingIntent.getActivity(ctx, (int) when,
                    messageTapIntent(ctx, from),
                    android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
            android.os.Bundle named = new android.os.Bundle();
            named.putString(SmsDeliverReceiver.EXTRA_SUBST_APP_NAME, SmsDeliverReceiver.substituteAppName(tag.startsWith("mms:") ? "mms" : "sms"));
            android.app.Notification locked = NotifIcon.preferSmallIcon(new android.app.Notification.Builder(ctx, TEL_CHANNEL)) // the public version; NWP-20261218-15: the card shows the small icon
                    .setSmallIcon(R.drawable.ic_notif_message)
                    .addExtras(named)
                    .setContentTitle("New message")
                    .setCategory(android.app.Notification.CATEGORY_MESSAGE)
                    .setWhen(when)
                    .setShowWhen(true)
                    .build();
            android.app.Notification.Builder b = NotifIcon.preferSmallIcon(new android.app.Notification.Builder(ctx, TEL_CHANNEL)) // NWP-20261218-15: the card shows the small icon
                    .setSmallIcon(R.drawable.ic_notif_message)
                    .setContentTitle(title)
                    .setContentText(body)
                    .setCategory(android.app.Notification.CATEGORY_MESSAGE)
                    .setGroup(MessageGroup.KEY)
                    .setVisibility(android.app.Notification.VISIBILITY_PRIVATE)
                    .setPublicVersion(locked)
                    .addExtras(named)
                    .setWhen(when)
                    .setShowWhen(true)
                    .setAutoCancel(true)
                    .setContentIntent(pi);
            // id keyed on the arrival-ms so a re-verify pass or re-login updates rather than stacks duplicates,
            // while two different MMS still get distinct notifications.
            nm.notify(tag, (int) (when ^ (when >>> 32)), b.build());
            traceNoticeReadBack(ctx, tag, (int) (when ^ (when >>> 32)), false, named.getString(SmsDeliverReceiver.EXTRA_SUBST_APP_NAME)); // NWP-20261128-33
            syncMessageSummary(ctx); // NWP-20261118-16: the group's own summary, so Android never posts its own
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "roamed message notice", t);
        }
    }

    /** NWP-20261010-13: where a tap on a message notice goes -- the sender's thread, in the default SMS app, never
     *  through a "Open with" chooser. The tap used to be an IMPLICIT VIEW sms:<from>. The SMS role pins a preferred
     *  activity for SENDTO, not for VIEW, so with a second handler installed (WhatsApp) the system asked which app.
     *  Now it is pinned to a package (messageTapPackage) and takes the action that package handles (messageTapAction).
     *  Resolved when the notice is posted. */
    private static android.content.Intent messageTapIntent(Context ctx, String from) {
        android.content.pm.PackageManager pm = ctx.getPackageManager();
        String holder = null;
        try { holder = android.provider.Telephony.Sms.getDefaultSmsPackage(ctx); } catch (Throwable ignore) {}
        boolean messaging = false;
        try { pm.getPackageInfo(MESSAGING, 0); messaging = true; } catch (Throwable ignore) {}
        String pkg = messageTapPackage(holder, ctx.getPackageName(), messaging ? MESSAGING : null);
        boolean hasFrom = from != null && !from.isEmpty();
        android.content.Intent view = hasFrom
                ? new android.content.Intent(android.content.Intent.ACTION_VIEW, Uri.fromParts("sms", from, null)) : null;
        boolean viewResolves = false;
        if (view != null && pkg != null) {
            view.setPackage(pkg);
            try { viewResolves = view.resolveActivity(pm) != null; } catch (Throwable ignore) {}
        }
        android.content.Intent open;
        switch (messageTapAction(hasFrom, pkg != null, viewResolves)) {
            case "view":
                open = view;
                break;
            case "sendto":
                open = new android.content.Intent(android.content.Intent.ACTION_SENDTO, Uri.fromParts("smsto", from, null))
                        .setPackage(pkg);
                break;
            default: // "launch": no sender to open a thread for -- the app's own entry, else any messaging app
                open = pkg == null ? null : pm.getLaunchIntentForPackage(pkg);
                if (open == null) {
                    open = new android.content.Intent(android.content.Intent.ACTION_MAIN)
                            .addCategory(android.content.Intent.CATEGORY_APP_MESSAGING);
                }
        }
        open.addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK);
        return open;
    }

    /** NWP-20261010-13: the package a message notice's tap opens. The SMS role holder, unless there is none or it is
     *  the chooser itself (it holds the role only if the #148 cede did not land, and its SMS components are inert
     *  stubs that are disabled in a roamed user); then `fallback`, Messaging -- the default the sign-in gives -- when it
     *  is installed. null leaves the tap unpinned: the old implicit intent, the last resort when no messaging app is
     *  known at all. */
    static String messageTapPackage(String roleHolder, String self, String fallback) {
        if (roleHolder != null && !roleHolder.isEmpty() && !roleHolder.equals(self)) return roleHolder;
        return fallback == null || fallback.isEmpty() || fallback.equals(self) ? null : fallback;
    }

    /** NWP-20261010-13: the action of a message notice's tap: "view" (VIEW sms:<from>, the thread), "sendto"
     *  (SENDTO smsto:<from>), or "launch" (the app's entry, when there is no sender). VIEW is the thread, but no
     *  contract makes an SMS app handle it; SENDTO smsto: is one the SMS role requires of its holder, so it is the
     *  fallback when the pinned package does not take VIEW (Bugle takes both, into the same conversation). An
     *  unpinned tap stays VIEW, as before. */
    static String messageTapAction(boolean hasFrom, boolean pinned, boolean viewResolves) {
        if (!hasFrom) return "launch";
        return !pinned || viewResolves ? "view" : "sendto";
    }

    /** NWP-20261118-16: post or cancel the summary of the message group (MessageGroup), from the number of message
     *  notices showing (noticeRow names a row for their tags, never for the summary's). The backlog row "Tapping a text
     *  notification in a session sometimes opens the Profile screen instead of the message": with no summary of ours,
     *  Android bundles the notices under its own, whose tap is the chooser's launch activity, Profile. This summary's
     *  tap is messageTapIntent(ctx, null), the SMS app's own entry, never the chooser. It never alerts on its own
     *  (GROUP_ALERT_CHILDREN): each notice still alerts once. It holds a count only, no sender, number or text, and its
     *  public version holds none either. Best effort: a failure is logged without content and the notices stand. */
    static void syncMessageSummary(Context ctx) {
        try {
            android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
            if (nm == null) return;
            android.service.notification.StatusBarNotification[] active = nm.getActiveNotifications();
            int n = 0;
            if (active != null) {
                for (android.service.notification.StatusBarNotification sbn : active) {
                    if (noticeRow(sbn.getTag()) != null) n++;
                }
            }
            if (MessageGroup.wantSummary(n)) {
                SmsDeliverReceiver.ensureTelChannel(nm);
                android.os.Bundle extras = new android.os.Bundle();
                extras.putString(SmsDeliverReceiver.EXTRA_SUBST_APP_NAME, SmsDeliverReceiver.substituteAppName("sms"));
                android.app.Notification hidden = NotifIcon.preferSmallIcon(new android.app.Notification.Builder(ctx, TEL_CHANNEL)) // the public version; NWP-20261218-15: the card shows the small icon
                        .setSmallIcon(R.drawable.ic_notif_message)
                        .addExtras(extras)
                        .setContentTitle("New messages")
                        .setCategory(android.app.Notification.CATEGORY_MESSAGE)
                        .build();
                android.app.PendingIntent tap = android.app.PendingIntent.getActivity(ctx, MessageGroup.SUMMARY_REQUEST,
                        messageTapIntent(ctx, null),
                        android.app.PendingIntent.FLAG_IMMUTABLE | android.app.PendingIntent.FLAG_UPDATE_CURRENT);
                android.app.Notification summary = NotifIcon.preferSmallIcon(new android.app.Notification.Builder(ctx, TEL_CHANNEL)) // NWP-20261218-15: the card shows the small icon
                        .setSmallIcon(R.drawable.ic_notif_message)
                        .addExtras(extras)
                        .setContentTitle(MessageGroup.summaryText(n))
                        .setCategory(android.app.Notification.CATEGORY_MESSAGE)
                        .setGroup(MessageGroup.KEY)
                        .setGroupSummary(true)
                        .setGroupAlertBehavior(android.app.Notification.GROUP_ALERT_CHILDREN)
                        .setVisibility(android.app.Notification.VISIBILITY_PRIVATE)
                        .setPublicVersion(hidden)
                        .setAutoCancel(true)
                        .setContentIntent(tap)
                        .build();
                nm.notify(MessageGroup.SUMMARY_TAG, MessageGroup.SUMMARY_ID, summary);
                traceNoticeReadBack(ctx, MessageGroup.SUMMARY_TAG, MessageGroup.SUMMARY_ID, true, extras.getString(SmsDeliverReceiver.EXTRA_SUBST_APP_NAME)); // NWP-20261128-33
            } else {
                nm.cancel(MessageGroup.SUMMARY_TAG, MessageGroup.SUMMARY_ID);
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "NWP-20261118-16 message summary", t);
        }
    }

    /** NWP-20261128-33: the backlog row 'On the lock screen an SMS notice shows as "Profile" with a legacy glyph and
     *  no public text'. About 1 s after a notify (NMS enqueues it asynchronously), read back what Android kept for
     *  (tag, id) and put ONE line into login.log through IDLE-TRACE: whether the posted android.substName survived,
     *  whether a public version is there, and whether the small icon is ours (MsgNoticeTrace.line, integers only).
     *  Its own thread: it never delays the notice and never throws into it. */
    private static void traceNoticeReadBack(final Context ctx, final String tag, final int id, final boolean summary,
                                            final String expected) {
        try {
            Thread t = new Thread(() -> {
                try {
                    Thread.sleep(1000);
                    android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
                    if (nm == null) return;
                    android.service.notification.StatusBarNotification[] active = nm.getActiveNotifications();
                    android.app.Notification n = null;
                    if (active != null) {
                        for (android.service.notification.StatusBarNotification sbn : active) {
                            if (sbn.getId() == id && java.util.Objects.equals(sbn.getTag(), tag)) {
                                n = sbn.getNotification();
                                break;
                            }
                        }
                    }
                    String sub = null;
                    boolean pub = false, icon = false;
                    if (n != null) {
                        if (n.extras != null) sub = n.extras.getString(SmsDeliverReceiver.EXTRA_SUBST_APP_NAME);
                        pub = n.publicVersion != null;
                        android.graphics.drawable.Icon ic = n.getSmallIcon();
                        icon = ic != null && ic.getType() == android.graphics.drawable.Icon.TYPE_RESOURCE
                                && ic.getResId() == R.drawable.ic_notif_message;
                    }
                    ChooserActivity.idleTrace(MsgNoticeTrace.line(n != null, summary, sub, expected, pub, icon));
                } catch (Throwable ignore) {}
            }, "nowhere-smsnotice-trace");
            t.setDaemon(true);
            t.start();
        } catch (Throwable ignore) {}
    }

    /** Whether an insert's answer names a row: a uri that ends in an id above 0. An insert that Android refuses to this
     *  session (its profile owns no SIM of the phone) answers the table's uri with /0 at its end, and no exception. */
    static boolean stored(Uri u) {
        try {
            return u != null && android.content.ContentUris.parseId(u) > 0;
        } catch (RuntimeException e) {
            return false; // the last path segment is no number
        }
    }

    /** #150 P4: insert one MMS part row + (for media) stream its bytes into the provider. text/plain +
     *  application/smil go in the "text" column; binary media (image/...) is written via openOutputStream on
     *  the returned part Uri (the provider stores it at _data). NWP-20261129-02: returns whether the part row's insert
     *  returned a row's Uri (stored); a byte write that fails after it still returns true, since the row is there. NWP-20270102-06:
     *  sub is the pdu's sub_id, which the row insert carries first (insertChild); TelSub.NO_SUB inserts it untagged. */
    static boolean insertMmsPart(Context ctx, long mid, int seq, String ct, String name, byte[] data, int sub) {
        boolean inserted = false;
        try {
            ContentValues v = new ContentValues();
            v.put("mid", mid);
            v.put("seq", seq);
            v.put("ct", ct);
            if (!name.isEmpty()) { v.put("cl", name); v.put("name", name); v.put("fn", name); }
            boolean isText = MmsText.storedAsText(ct);
            if (isText) {
                v.put("chset", 106); // UTF-8
                v.put("text", new String(data, java.nio.charset.StandardCharsets.UTF_8));
            }
            Uri partUri = insertChild(ctx, Uri.parse("content://mms/" + mid + "/part"), v, sub);
            inserted = stored(partUri);
            if (!isText && partUri != null && data.length > 0) {
                // Write the media bytes. During login bring-up the per-user provider is still settling, so the
                // just-inserted part row can be briefly invisible to openFile's lookup -> FileNotFoundException
                // "No entry for content://mms/part/N", which would leave the image a 0-byte file. Retry with
                // backoff until it opens (the same settle window the sms/call re-verify passes ride out).
                for (int attempt = 0; ; attempt++) {
                    try (java.io.OutputStream os = ctx.getContentResolver().openOutputStream(partUri)) {
                        if (os != null) os.write(data);
                        break;
                    } catch (java.io.FileNotFoundException fnf) {
                        if (attempt >= 20) { // ~10s total -- give up, log loudly (the row still shows, no image)
                            android.util.Log.w("NowhereChooser", "#150 mms part data never writable: " + partUri, fnf);
                            break;
                        }
                        try { Thread.sleep(500); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); break; }
                    }
                }
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "mms part", t);
        }
        return inserted;
    }

    /** NWP-20270102-06, row "On GrapheneOS 2026110200 an MMS delivered into a session can arrive without its sender or
     *  its parts on a two-SIM phone": insert one addr or part row of an MMS. MmsProvider checks these inserts against
     *  their sub_id, and one with no sub_id against the default SMS subscription, which the session's user may not be
     *  associated with. So for a real subscription (MmsIngestPlan.tagChildren) a COPY of v carrying sub_id goes in
     *  first; v itself is never changed. When that insert returns null or throws, or sub is not a real subscription,
     *  the untagged insert of v runs as before: the addr and part tables may have no sub_id column, and there the
     *  untagged insert keeps today's result. Its Throwable reaches the caller's catch, as before. No log line: the
     *  telingest read-back counters say whether the sender and the parts landed. */
    private static Uri insertChild(Context ctx, Uri uri, ContentValues v, int sub) {
        if (MmsIngestPlan.tagChildren(sub)) {
            try {
                ContentValues tagged = new ContentValues(v);
                tagged.put("sub_id", sub);
                Uri u = ctx.getContentResolver().insert(uri, tagged);
                if (u != null) return u;
            } catch (Throwable ignore) {}
        }
        return ctx.getContentResolver().insert(uri, v);
    }

    /** NWP-20261204-10: delete every part row under mid (deliverMms's placeholder, or a fallback's partial move). */
    private static void deleteMmsParts(Context ctx, long mid) {
        try { ctx.getContentResolver().delete(Uri.parse("content://mms/" + mid + "/part"), null, null); } catch (Throwable ignore) {}
    }

    /** #149: grant OUR OWN OP_WRITE_SMS in this roamed user so the ContentResolver.insert into content://sms
     *  lands. cede makes Messaging the default SMS app, which moves OP_WRITE_SMS to Messaging and leaves ours
     *  at "ignore". We hold MANAGE_APP_OPS_MODES (platform-signed) so we can set our own app-op. Idempotent
     *  and cheap. (READ_SMS is not granted here: a runtime permission needs the profile-owner path, which
     *  ensureSmsRead takes since NWP-20261006-07.) */
    static void ensureSmsWrite(Context ctx) {
        try {
            android.app.AppOpsManager ao = ctx.getSystemService(android.app.AppOpsManager.class);
            if (ao != null) {
                int op = android.app.AppOpsManager.strOpToOp(android.app.AppOpsManager.OPSTR_WRITE_SMS);
                ao.setMode(op, android.os.Process.myUid(), ctx.getPackageName(),
                        android.app.AppOpsManager.MODE_ALLOWED);
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "telingest ensure WRITE_SMS", t);
        }
    }

    /** NWP-20261006-07: grant the chooser READ_SMS in THIS roamed user, so exists() and mmsExists() can see what is
     *  already in the profile's Messages. A text whose acknowledgement was lost (NWP-20261006-05) comes back at the
     *  next sign-in, and without this the chooser could not tell it already held it, so it showed twice. The same
     *  profile-owner path as ensureCallLogGrant (the chooser cannot self-grant a runtime permission, and READ_SMS is
     *  hard-restricted like CALL_LOG; the chooser is RESTRICTION_SYSTEM_EXEMPT), plus our OP_READ_SMS app-op, which
     *  cede moved to Messaging with the write op. It adds no knowledge: the chooser decrypted and wrote every row it
     *  will look for, and the lookups ask only whether one exists. A failure leaves the read-back blind: since
     *  NWP-20261130-01 a blind run inserts and acknowledges no SMS or MMS (TelSub.lookup), and the sealed copy stays. */
    static void ensureSmsRead(Context ctx) {
        try {
            android.app.admin.DevicePolicyManager dpm = ctx.getSystemService(android.app.admin.DevicePolicyManager.class);
            if (dpm != null) {
                dpm.setPermissionGrantState(new android.content.ComponentName(ctx, AdminReceiver.class),
                        ctx.getPackageName(), android.Manifest.permission.READ_SMS,
                        android.app.admin.DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED);
            }
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "telingest grant READ_SMS", t); }
        try {
            android.app.AppOpsManager ao = ctx.getSystemService(android.app.AppOpsManager.class);
            if (ao != null) {
                ao.setMode(android.app.AppOpsManager.strOpToOp(android.app.AppOpsManager.OPSTR_READ_SMS),
                        android.os.Process.myUid(), ctx.getPackageName(), android.app.AppOpsManager.MODE_ALLOWED);
            }
        } catch (Throwable t) { android.util.Log.w("NowhereChooser", "telingest ensure READ_SMS op", t); }
    }

    /** NWP-20261006-07: the message id stamped on each MMS the chooser inserts, from the row's arrival ms. */
    private static String mmsKey(long when) { return "nowhere:" + when; }

    /** The message id an MMS carries until its sender and all its parts were written. Android can stop the app, or restart, in
     *  between (a picture's bytes alone can take seconds at sign-in, insertMmsPart). The row that is left has this id, so
     *  mmsExists does not take it for the message, its sealed copy stays, and the next delivery writes it anew. Only a delivery
     *  that was cut off is covered: a sender or a part that Android refused, or a picture whose bytes could not be written
     *  in any try, does not hold the message back, as before. */
    private static String mmsHalfKey(long when) { return "nowhere-part:" + when; }

    /** Removes what a delivery of this message that was cut off left; the provider removes its addr and part rows too. */
    private static void dropHalfMms(Context ctx, long when) {
        ctx.getContentResolver().delete(Uri.parse("content://mms"), "m_id=?", new String[]{mmsHalfKey(when)});
    }

    /** Gives a message that is written to its end its own id; false when the row did not take it. */
    private static boolean nameMms(Context ctx, long id, long when) {
        ContentValues v = new ContentValues();
        v.put("m_id", mmsKey(when));
        return ctx.getContentResolver().update(Uri.parse("content://mms/" + id), v, null, null) == 1;
    }

    /** NWP-20261224-03: the K2 identity of an ingested text (docs/multi-device-convergence.md 6.2, 6.3): type, sender,
     *  arrival ms, date_sent and body. TelIngest files every text in the inbox (type 1) with date_sent 0. */
    static final String SMS_K2_WHERE = "type=? AND address=? AND date=? AND date_sent=? AND body=?";

    /** NWP-20261224-03: SMS_K2_WHERE's arguments, in its order; a null sender or body is "". */
    static String[] smsK2Args(String address, long when, String body) {
        return new String[]{"1", address == null ? "" : address, Long.toString(when), "0", body == null ? "" : body};
    }

    /** NWP-20261224-03: a text's key in insertedThisRun. The sender's length splits sender from body, so ("a", "bc")
     *  and ("ab", "c") differ; a null sender or body is "". */
    static String smsK2Key(String address, long when, String body) {
        String a = address == null ? "" : address;
        return "sms " + when + " " + a.length() + ":" + a + (body == null ? "" : body);
    }

    /** NWP-20261226-06: the K2 identity of an ingested call (docs/multi-device-convergence.md 6.3): number, arrival ms,
     *  duration in seconds and CallLog type, the four columns deliver() writes. */
    static final String CALL_K2_WHERE = "number=? AND date=? AND duration=? AND type=?";

    /** NWP-20261226-06: CALL_K2_WHERE's arguments, in its order; a null number is "" (a call with no number). */
    static String[] callK2Args(String number, long when, long durSec, int type) {
        return new String[]{number == null ? "" : number, Long.toString(when), Long.toString(durSec), Integer.toString(type)};
    }

    /** NWP-20261226-06: whether the call log holds the call with these K2 fields -- TRUE found, FALSE the query completed
     *  with no row, null the lookup did not complete. Two calls in one millisecond are two rows. */
    private static Boolean callExists(Context ctx, String number, long when, long durSec, int type) {
        try (Cursor c = ctx.getContentResolver().query(android.provider.CallLog.Calls.CONTENT_URI, new String[]{"_id"},
                CALL_K2_WHERE, callK2Args(number, when, durSec, type), null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }

    /** NWP-20261224-03: an MMS's key in insertedThisRun: its message id and inbox box, as mmsExists asks. */
    static String mmsK2Key(long when) {
        return "mms " + mmsKey(when) + " 1";
    }

    /** NWP-20261224-03: whether Messages holds the text with these K2 fields -- TRUE found, FALSE the query completed
     *  with no row, null the lookup did not complete. Two texts in one millisecond are two rows. */
    private static Boolean smsExists(Context ctx, String address, long when, String body) {
        try (Cursor c = ctx.getContentResolver().query(android.provider.Telephony.Sms.CONTENT_URI, new String[]{"_id"},
                SMS_K2_WHERE, smsK2Args(address, when, body), null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }

    /** NWP-20261006-07, NWP-20261112-21: whether an MMS this chooser inserted for the row arriving at `when` is already
     *  in Messages -- TRUE found, FALSE the query completed with no row, null the lookup did not complete. Since
     *  NWP-20261224-03 by its K2 identity: the message id and the inbox box (msg_box 1) the insert writes. */
    private static Boolean mmsExists(Context ctx, long when) {
        try (Cursor c = ctx.getContentResolver().query(Uri.parse("content://mms"), new String[]{"_id"},
                "m_id=? AND msg_box=?", new String[]{mmsKey(when), "1"}, null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }

    /** task_c272758a (force-ours): grant our MessagingSuppressor NotificationListenerService access in THIS (roamed)
     *  user so it binds + cancels Bugle's duplicate live-SMS notice. Uses NotificationManager.setNotificationListener
     *  AccessGranted -- the @SystemApi (platform_apis) that `cmd notification allow_listener` uses, which the
     *  framework does NOT permission-gate for the same-user/own-component case (setNotificationListenerAccessGranted
     *  ForUser). Writing enabled_notification_listeners directly does NOT rebind the listener -- proven on lynx. */
    static void ensureNotificationListener(Context ctx) {
        try {
            android.content.ComponentName comp = new android.content.ComponentName(ctx, MessagingSuppressor.class);
            android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
            if (nm != null && !nm.isNotificationListenerAccessGranted(comp)) {
                nm.setNotificationListenerAccessGranted(comp, true);
                android.util.Log.i("NowhereChooser", "task_c272758a granted MessagingSuppressor listener in " + android.os.Process.myUserHandle());
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "grant notif listener", t);
        }
    }

    /** #150: self-grant OP_READ_RESTRICTED_MESSAGES so we can write MMS part media bytes. To store a media
     *  part's bytes the chooser does openOutputStream(content://mms/part/N); MmsProvider.openFile runs an
     *  INTERNAL restricted-read query, and (with the secureAccessToRestrictedRcsMessages flag on) that query
     *  filters parts by canReadRestrictedMessages = isSystemOrPhone OR isDefaultSmsApp OR the
     *  OP_READ_RESTRICTED_MESSAGES app-op. In the roamed user the chooser is NOT the default SMS app (Messaging
     *  is, per the #368 cede), so without this op the part is filtered out -> "No entry for content://mms/part/N"
     *  -> the image lands as a 0-byte file. We hold MANAGE_APP_OPS_MODES (platform-signed), so grant our own op.
     *  Idempotent; text/smil parts don't need it (they use the "text" column, no openFile). */
    private static void ensureReadRestrictedMessages(Context ctx) {
        try {
            android.app.AppOpsManager ao = ctx.getSystemService(android.app.AppOpsManager.class);
            if (ao != null) {
                int op = android.app.AppOpsManager.strOpToOp(android.app.AppOpsManager.OPSTR_READ_RESTRICTED_MESSAGES);
                ao.setMode(op, android.os.Process.myUid(), ctx.getPackageName(),
                        android.app.AppOpsManager.MODE_ALLOWED);
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "telingest ensure READ_RESTRICTED_MESSAGES", t);
        }
    }

    private static final String TEL_CHANNEL = "nowhere_telephony2"; // MUST match SmsDeliverReceiver.TEL_CHANNEL (v2 id; ensureTelChannel sets HIGH+sound+vibrate)

    /** Post an in-session "Missed call" notification for a call delivered at login/roam-in. The framework's
     *  MissedCallNotifier only fires for a LIVE miss and the dialer does not notify on an inserted row, so
     *  without this a seal-for-owner missed call lands silently in the log. One per call (id keyed on the
     *  unique arrival-ms so distinct misses don't collapse), tappable to open the call log. Runs in the roamed
     *  owner's own user, so the caller number is the owner's own data -- shown as native does. Best-effort.
     *  NWP-20261123-24: named "Phone" (SmsDeliverReceiver.substituteAppName), drawn with the white handset ic_notif_call. */
    private static void postMissedCallNotice(Context ctx, String number, long when) {
        try {
            android.app.NotificationManager nm = ctx.getSystemService(android.app.NotificationManager.class);
            if (nm == null) return;
            SmsDeliverReceiver.ensureTelChannel(nm); // HIGH + explicit sound + vibrate -> the roamed session alerts
            String who = (number == null || number.isEmpty()) ? "Unknown caller" : number;
            android.content.Intent view = new android.content.Intent(android.content.Intent.ACTION_VIEW)
                    .setType(android.provider.CallLog.Calls.CONTENT_TYPE)
                    .addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK);
            android.app.PendingIntent pi = android.app.PendingIntent.getActivity(
                    ctx, (int) when, view, android.app.PendingIntent.FLAG_IMMUTABLE);
            android.os.Bundle named = new android.os.Bundle(); // NWP-20261123-24: named "Phone", not the chooser's label
            named.putString(SmsDeliverReceiver.EXTRA_SUBST_APP_NAME, SmsDeliverReceiver.substituteAppName("call"));
            android.app.Notification.Builder b = NotifIcon.preferSmallIcon(new android.app.Notification.Builder(ctx, TEL_CHANNEL)) // NWP-20261218-15: the card shows the small icon
                    .setSmallIcon(R.drawable.ic_notif_call)
                    .addExtras(named)
                    .setContentTitle("Missed call")
                    .setContentText(who)
                    .setContentIntent(pi)
                    .setAutoCancel(true);
            nm.notify("nowhere_missed_call", (int) when, b.build());
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "telingest missed-call notice", t);
        }
    }

    /** #135: ensure the chooser holds READ/WRITE_CALL_LOG in THIS roamed user before the call insert.
     *  Why this is needed and why it must live here (proven on lynx 2026-07-14): READ/WRITE_CALL_LOG are the
     *  CALL_LOG HARD-RESTRICTED permission group, which DefaultPermissionGrantPolicy grants only to user 0 --
     *  our default-permissions XML (nowhere-chooser-calls.xml) grants ANSWER_PHONE_CALLS to a roamed secondary
     *  but NOT the CALL_LOG group, so the roamed chooser has WRITE_CALL_LOG=granted=false and the delivered-call
     *  insert throws SecurityException. The chooser can't self-grant a RUNTIME perm (no GRANT_RUNTIME_PERMISSIONS)
     *  the way ensureSmsWrite self-grants the OP_WRITE_SMS APP-OP, and su:s0 roamd (endospore_priv) can't grant a
     *  hard-restricted perm either. But the chooser IS the PROFILE OWNER of the roamed user, and a profile owner
     *  CAN grant its user's apps runtime perms via DevicePolicyManager.setPermissionGrantState -- the one
     *  privileged path that works here. Runs as the roamed user (TelIngest is kicked in it), idempotent. */
    static void ensureCallLogGrant(Context ctx) {
        try {
            android.app.admin.DevicePolicyManager dpm = ctx.getSystemService(android.app.admin.DevicePolicyManager.class);
            if (dpm == null) return;
            android.content.ComponentName admin = new android.content.ComponentName(ctx, AdminReceiver.class);
            for (String p : new String[]{ android.Manifest.permission.WRITE_CALL_LOG,
                                          android.Manifest.permission.READ_CALL_LOG }) {
                try {
                    dpm.setPermissionGrantState(admin, ctx.getPackageName(), p,
                            android.app.admin.DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED);
                } catch (Throwable t) { android.util.Log.w("NowhereChooser", "telingest grant " + p, t); }
            }
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "telingest ensureCallLogGrant", t);
        }
    }

    /** NWP-20261201-29: ensure the chooser can read THIS roamed user's contacts, so a text's notice can name its sender.
     *  The profile-owner self-grant of ensureCallLogGrant, READ only. User 0 never holds it, whatever starts a run there. */
    private static void ensureContactsRead(Context ctx) {
        if (android.os.UserHandle.myUserId() == 0) return;
        try {
            android.app.admin.DevicePolicyManager dpm = ctx.getSystemService(android.app.admin.DevicePolicyManager.class);
            if (dpm == null) return;
            android.content.ComponentName admin = new android.content.ComponentName(ctx, AdminReceiver.class);
            dpm.setPermissionGrantState(admin, ctx.getPackageName(), android.Manifest.permission.READ_CONTACTS,
                    android.app.admin.DevicePolicyManager.PERMISSION_GRANT_STATE_GRANTED);
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "telingest ensureContactsRead", t);
        }
    }

    /** NWP-20261201-29: the display name this profile's contacts hold for `from`, or null: no match, no READ_CONTACTS
     *  (SecurityException), or a provider not ready at sign-in. The log line names the exception's class only and never
     *  passes the Throwable: a provider's message can quote the lookup URI, and the URI holds the number. */
    private static String contactName(Context ctx, String from) {
        try (Cursor c = ctx.getContentResolver().query(
                Uri.withAppendedPath(android.provider.ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(from)),
                new String[]{ android.provider.ContactsContract.PhoneLookup.DISPLAY_NAME }, null, null, null)) {
            return c != null && c.moveToFirst() ? c.getString(0) : null;
        } catch (Throwable t) {
            android.util.Log.w("NowhereChooser", "telingest contactName: " + t.getClass().getName());
            return null;
        }
    }

    /** Decode a wire token: the "-" sentinel is an empty value, anything else is standard base64. */
    private static String decTok(String tok) throws java.io.UnsupportedEncodingException {
        if ("-".equals(tok)) return "";
        return new String(android.util.Base64.decode(tok, android.util.Base64.DEFAULT), "UTF-8");
    }

    /** NWP-20261112-21: whether `uri` holds a row dated `when` -- TRUE found, FALSE the query completed with no row,
     *  null the lookup did not complete (no cursor, or the query threw while the provider churns at sign-in). */
    private static Boolean exists(Context ctx, Uri uri, long when) {
        try (Cursor c = ctx.getContentResolver().query(uri, new String[]{"_id"},
                "date=?", new String[]{Long.toString(when)}, null)) {
            if (c == null) return null;
            return c.moveToFirst();
        } catch (Throwable t) {
            return null;
        }
    }
}
