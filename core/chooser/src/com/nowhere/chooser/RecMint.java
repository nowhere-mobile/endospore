package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/** NWP-20261228-09 (convergence slice 5; docs/multi-device-convergence.md 8.1 "Minting as built"): the Nowhere id of a
 *  local contact and the UID of a local-calendar event, for the records that have none. Pure (java.* only), so
 *  test-rec-mint-java.sh compiles and runs it; RecMintApply reads the providers and writes the values.
 *
 *  THE RULE. The value is derived from the record's content, so two phones that restored the same unminted record mint
 *  the SAME value, and `#rec` holds the record once. F(b) is a 4-byte big-endian length, then b; F(NULL) is the four
 *  bytes 0xFFFFFFFF alone. Text is its UTF-8 bytes; a count and k are their decimal ASCII.
 *  <pre>
 *   nid = hex(SHA-256(F("nowhere-contact-v1") | C | F(k))[:16])
 *   UID = "nowhere-" + hex(SHA-256(F("nowhere-event-v1") | E | F(nr) | R | F(na) | A | F(k))[:16]) + "@nowhere.invalid"
 *  </pre>
 *  C: each data row's sixteen items (mimetype, data1..data15) framed and concatenated, the rows sorted by those bytes
 *  (unsigned, a shorter equal prefix first), duplicates kept, no count. contacts-rows' adjustments apply: no private id
 *  row, no group-membership row, a photo row's data14 NULL. E: the seventeen event fields calendar-rows prints, in its
 *  order, minus the provider's own _id and calendar_id (EVENT_FIELDS). R: each reminder's F(minutes) F(method); A:
 *  each attendee's F(email) F(name) F(relationship) F(type) F(status); each list sorted like C's rows, with its count.
 *
 *  k is the smallest index whose value no id row (contacts) or UID (local-calendar events) on this phone already holds
 *  and no earlier record of this run took, the records taken in the order of their canonical bytes (assign). The value
 *  is minted once and stored: a later edit never changes it. It is unkeyed by design: it stays in the provider and the
 *  sealed vault, and `#rec` keys it again (rec_contact.go recContactID, rec_event.go recEventID). */
final class RecMint {
    private RecMint() {}

    static final String ID_MIME = "vnd.android.cursor.item/vnd.nowhere.id";
    static final String GROUP_MIME = "vnd.android.cursor.item/group_membership";
    static final String PHOTO_MIME = "vnd.android.cursor.item/photo";

    /** calendar-rows' event columns, in its order, without _id and calendar_id: the event canonical form's fields. */
    static final String[] EVENT_FIELDS = {"uid2445", "deleted", "title", "eventLocation", "description", "dtstart",
            "dtend", "duration", "eventTimezone", "eventEndTimezone", "allDay", "rrule", "rdate", "exrule", "exdate",
            "availability", "accessLevel"};
    /** A reminder's two fields and an attendee's five, in their framed order. */
    static final String[] REMINDER_FIELDS = {"minutes", "method"};
    static final String[] ATTENDEE_FIELDS = {"attendeeEmail", "attendeeName", "attendeeRelationship", "attendeeType",
            "attendeeStatus"};

    /** Text as UTF-8 bytes; null stays null. */
    static byte[] utf8(String s) {
        return s == null ? null : s.getBytes(StandardCharsets.UTF_8);
    }

    /** F(item) for each item, concatenated: a 4-byte big-endian length then the bytes; NULL is 0xFFFFFFFF alone. */
    static byte[] frame(byte[]... items) {
        int n = 0;
        for (byte[] b : items) n += 4 + (b == null ? 0 : b.length);
        byte[] out = new byte[n];
        int p = 0;
        for (byte[] b : items) {
            long len = b == null ? 0xFFFFFFFFL : b.length;
            out[p++] = (byte) (len >>> 24);
            out[p++] = (byte) (len >>> 16);
            out[p++] = (byte) (len >>> 8);
            out[p++] = (byte) len;
            if (b != null) {
                System.arraycopy(b, 0, out, p, b.length);
                p += b.length;
            }
        }
        return out;
    }

    /** Unsigned lexicographic order; a shorter array that is a prefix of the other sorts first. */
    static int compare(byte[] a, byte[] b) {
        int n = Math.min(a.length, b.length);
        for (int i = 0; i < n; i++) {
            int c = (a[i] & 0xff) - (b[i] & 0xff);
            if (c != 0) return c;
        }
        return a.length - b.length;
    }

    private static byte[] concat(List<byte[]> parts) {
        int n = 0;
        for (byte[] b : parts) n += b.length;
        byte[] out = new byte[n];
        int p = 0;
        for (byte[] b : parts) {
            System.arraycopy(b, 0, out, p, b.length);
            p += b.length;
        }
        return out;
    }

    /** Each entry framed (width items each, a wrong width is refused), sorted by its framed bytes, concatenated. */
    private static byte[] sortedFramed(List<byte[][]> entries, int width) {
        List<byte[]> enc = new ArrayList<>();
        if (entries != null) {
            for (byte[][] e : entries) {
                if (e == null || e.length != width) throw new IllegalArgumentException("an entry of another width");
                enc.add(frame(e));
            }
        }
        Collections.sort(enc, RecMint::compare);
        return concat(enc);
    }

    /** A contact's canonical bytes C from its data rows, each the sixteen items mimetype, data1..data15. The private
     *  id row and every group-membership row are left out; a photo row's data14 is NULL. */
    static byte[] contactCanon(List<byte[][]> rows) {
        List<byte[][]> kept = new ArrayList<>();
        byte[] id = utf8(ID_MIME), group = utf8(GROUP_MIME), photo = utf8(PHOTO_MIME);
        for (byte[][] r : rows) {
            if (r == null || r.length != 16) throw new IllegalArgumentException("a data row of another width");
            if (Arrays.equals(r[0], id) || Arrays.equals(r[0], group)) continue;
            if (Arrays.equals(r[0], photo)) {
                r = r.clone();
                r[14] = null;
            }
            kept.add(r);
        }
        return sortedFramed(kept, 16);
    }

    /** An event's canonical bytes: E, then F(reminder count) R, then F(attendee count) A. */
    static byte[] eventCanon(byte[][] fields, List<byte[][]> reminders, List<byte[][]> attendees) {
        if (fields == null || fields.length != EVENT_FIELDS.length) throw new IllegalArgumentException("event fields");
        int nr = reminders == null ? 0 : reminders.size(), na = attendees == null ? 0 : attendees.size();
        List<byte[]> parts = new ArrayList<>();
        parts.add(frame(fields));
        parts.add(frame(utf8(Integer.toString(nr))));
        parts.add(sortedFramed(reminders, REMINDER_FIELDS.length));
        parts.add(frame(utf8(Integer.toString(na))));
        parts.add(sortedFramed(attendees, ATTENDEE_FIELDS.length));
        return concat(parts);
    }

    private static String hash16(String domain, byte[] canon, int k) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            md.update(frame(utf8(domain)));
            md.update(canon);
            md.update(frame(utf8(Integer.toString(k))));
            byte[] d = md.digest();
            StringBuilder sb = new StringBuilder(32);
            for (int i = 0; i < 16; i++) sb.append(String.format("%02x", d[i] & 0xff));
            return sb.toString();
        } catch (java.security.NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    /** The nid of contact canonical bytes C at index k. */
    static String nidOf(byte[] canon, int k) {
        return hash16("nowhere-contact-v1", canon, k);
    }

    /** The UID of event canonical bytes at index k. */
    static String uidOf(byte[] canon, int k) {
        return "nowhere-" + hash16("nowhere-event-v1", canon, k) + "@nowhere.invalid";
    }

    static String contactNid(List<byte[][]> rows, int k) {
        return nidOf(contactCanon(rows), k);
    }

    static String eventUid(byte[][] fields, List<byte[][]> reminders, List<byte[][]> attendees, int k) {
        return uidOf(eventCanon(fields, reminders, attendees), k);
    }

    /** A kind's value function: nidOf or uidOf. */
    interface Namer {
        String name(byte[] canon, int k);
    }

    /** Each record's k (index for index with canons): the records are taken in the order of their canonical bytes,
     *  and each gets the smallest k whose value is not in held and no earlier record took. held is the values this
     *  phone already holds; it is not changed. */
    static int[] assign(List<byte[]> canons, Set<String> held, Namer namer) {
        Integer[] order = new Integer[canons.size()];
        for (int i = 0; i < order.length; i++) order[i] = i;
        Arrays.sort(order, (a, b) -> compare(canons.get(a), canons.get(b)));
        Set<String> taken = new HashSet<>();
        int[] ks = new int[order.length];
        for (int i : order) {
            int k = 0;
            String v = namer.name(canons.get(i), k);
            while (held.contains(v) || taken.contains(v)) {
                k++;
                v = namer.name(canons.get(i), k);
            }
            taken.add(v);
            ks[i] = k;
        }
        return ks;
    }

    /** assign with nothing held, records told apart by their canonical bytes alone: identical records get 0, 1, 2. */
    static int[] assign(List<byte[]> canons) {
        return assign(canons, Collections.<String>emptySet(), (c, k) -> Arrays.toString(c) + "/" + k);
    }
}
