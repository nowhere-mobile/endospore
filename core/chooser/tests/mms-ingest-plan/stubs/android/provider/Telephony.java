package android.provider;

public final class Telephony {
    public static final class Threads {
        /** Whether a thread was ever looked up while the rest of a cut-off delivery was still there. */
        public static boolean besideHalf;

        public static long getOrCreateThreadId(android.content.Context c, java.util.Set<String> to) {
            for (java.util.Map<String, String> r : c.cr.table("pdu").values()) {
                besideHalf |= String.valueOf(r.get("m_id")).startsWith("nowhere-part:");
            }
            return 7;
        }
    }
}
