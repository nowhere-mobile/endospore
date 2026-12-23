package com.nowhere.chooser;

/**
 * NWP-20261122-07: the rules of the blocked-encrypted-DNS prompt at the gate (Q028 2026-10-20; h49 #2 2026-10-31,
 * draft A and rule (ii); h50 #4 2026-11-01, A1 and B1 -- docs/product-decisions.md). NWP-20261127-07 (h50 #4 A1): the
 * same prompt in a signed-in session, as a notification there whose tap opens the same dialog. The prompt has ONE
 * surface at a time (the gate, the roamed user in front, or none); the choice applies phone-wide either way.
 *
 * WHY. Provision sets strict private DNS (hostname mode). A network that blocks DoT then fails every lookup, the
 * network never validates, and the gate and every session stay offline there with no way out. The gate now asks;
 * "Continue without encryption" sets private DNS Off (plain DNS, B1); "Stay private" leaves the phone offline there.
 *
 * Rule (ii): the downgrade writes ONE marker that holds no network name, BEFORE the mode, so a restart can never leave
 * the phone unencrypted with nothing to say so. At every start, and at every network change except a return to the
 * held Wi-Fi network below, the gate turns strict mode back on only if the marker is there, then removes it; with no
 * marker nothing is written, so an owner's own private-DNS setting survives.
 *
 * NWP-20261231-04 (docs/product-decisions.md 2026-12-15, "within a session, an encrypted-DNS "off" holds on the same
 * Wi-Fi network", which narrows rule (ii) above, Q028 and h50 #4): the hold belongs to the SESSION, not to the gate. A
 * Continue made while a roamed session exists (in its notification dialog, or on the gate sheet while that session is
 * cold-locked) holds for that session's user and that Wi-Fi network's name. While that user is the session and the
 * default network is a Wi-Fi network of the same name, a new Network object keeps Off ({@link Gate#keepOff}): the
 * phone's own Wi-Fi drops at a cold lock and its resume no longer bring strict mode back. Another Wi-Fi network or
 * mobile data restores strict mode and asks there, but does not end the hold: back on the held name it is Off again.
 * A Continue with no session (before any sign-in, after the session's user is removed) holds nothing and is re-asked
 * per Network object, as before. An unreadable name never holds. The hold is forgotten at that user's removal, when
 * another roamed user comes in front, and at any restart of user 0's process (start's restore puts strict mode back,
 * the safe direction). The name is RAM only: never logged, never written, never in the marker. "Stay private" is
 * unchanged (per Network object, RAM).
 *
 * Pure java.* and PopupSheet so a plain javac suite runs it (core/chooser/test-private-dns-downgrade-java.sh). The settings and the
 * marker come through {@link Io}; PrivateDnsWatch supplies the real one.
 */
final class PrivateDnsDowngrade {
    private PrivateDnsDowngrade() {}

    /** Settings.Global private_dns_mode and the user-0 marker file, as PrivateDnsWatch reaches them. */
    interface Io {
        /** The current private_dns_mode; null when unset. */
        String mode();
        /** Write private_dns_mode; true when the write landed. */
        boolean setMode(String mode);
        /** The marker exists. */
        boolean marked();
        /** Create the empty marker; true when it exists afterwards. */
        boolean mark();
        /** Delete the marker; true when it is gone afterwards. */
        boolean unmark();
        /** The current private_dns_specifier (the strict-mode host); null when unset. */
        String specifier();
        /** Write private_dns_specifier; true when the write landed. */
        boolean setSpecifier(String host);
        /**
         * NWP-20261231-04: the raw Wi-Fi name (SSID) of this network; null when it is not Wi-Fi or cannot be read. A
         * binder call: the Gate reads it only while a hold exists. Never logged.
         */
        String wifiName(Object network);
    }

    /** Where the prompt shows; PrivateDnsWatch puts it on the resumed gate or in the roamed user in front. */
    interface Ui {
        /**
         * Show the prompt on this surface: the gate dialog for {@link #SURFACE_GATE}, a notification in that user for a
         * uid > 0. Its buttons and its dismissal come back with this token. False when it did not show.
         */
        boolean show(long token, int surface);
        /**
         * Close the showing prompt, on whichever surface it went to. The reason is one of the CLOSE_* words; the UI logs
         * it (NWP-20261231-03).
         */
        void dismiss(String reason);
    }

    // The prompt's surface: nobody can see it, the resumed gate, or (a value > 0) the uid of the roamed user in front.
    static final int SURFACE_NONE = -1, SURFACE_GATE = 0;

    // The choice a session's dialog sends to user 0 (PrivateDnsChoiceReceiver); protocol words, never shown.
    static final String CHOICE_CONTINUE = "continue", CHOICE_STAY = "stay";

    // NWP-20261231-03: why an open prompt closed, one fixed word per cause, for the chooser's log only; protocol words,
    // never shown. A new default network; the loss of this one; the signal cleared or the mode left strict (and any other
    // reason the prompt no longer holds); the surface went to NONE; the surface moved (gate and session, session A and
    // session B); PromptUi replaced it with the next one; a choice came back from the session's dialog.
    static final String CLOSE_NEW_NETWORK = "new-network", CLOSE_LOST = "lost", CLOSE_NOT_BLOCKED = "not-blocked",
            CLOSE_NO_SURFACE = "no-surface", CLOSE_SURFACE = "surface-change", CLOSE_REPLACED = "replaced",
            CLOSE_CHOICE = "choice";

    static final String MODE_STRICT = "hostname";
    static final String MODE_OFF = "off";

    // NWP-20261214-06 (docs/product-decisions.md 2026-12-14, "private DNS moves from Mullvad to Quad9, with DNS4EU as
    // the backup"): the strict-mode host Nowhere sets, and the hosts it once set that are gone. Mullvad retired its
    // public encrypted DNS, and provisioning wrote its host once per fresh /data, so every fielded phone still held it.
    static final String HOST_PRIMARY = "dns.quad9.net";
    static final java.util.List<String> HOSTS_RETIRED = java.util.Collections.singletonList("dns.mullvad.net");

    // The decided words, verbatim from h49 #2 (the suite compares them with the doc).
    static final String TITLE = "This network blocks encrypted DNS";
    static final String BODY = "Nothing can connect here while lookups stay private. If you continue, whoever runs this "
            + "network (at work, your employer) can see the name of every site and service this phone looks up while it "
            + "is on it. This covers the whole phone, including a profile that is signed in. Private lookups come back "
            + "when you leave this network.";
    static final String CONTINUE = "Continue without encryption";
    static final String STAY = "Stay private";

    // DRAFT (NWP-20261211-22): mockup for Chester. Design A puts the green safe way out first, before today's order.
    /** NWP-20261211-22: the prompt as a design A warning, on the gate and in a session alike: the decided title and
     *  body, no lines, "Stay private" green (slot 0), then "Continue without encryption" red-outlined (slot 1). */
    static PopupSheet.Confirm sheet() {
        return new PopupSheet.Confirm(PopupSheet.Tone.WARNING, TITLE, BODY, java.util.Collections.emptyList(),
                java.util.Arrays.asList(new PopupSheet.Button(STAY, PopupSheet.Style.GREEN_FILLED),
                        new PopupSheet.Button(CONTINUE, PopupSheet.Style.RED_OUTLINED)));
    }

    /**
     * NWP-20261231-03: the count of the prompt's notifications that user's NotificationManager still holds, as one fixed
     * word for the log: "unreadable" when the read failed (a negative count), "absent" for none, "present" otherwise.
     */
    static String presence(int matches) {
        if (matches < 0) return "unreadable";
        return matches == 0 ? "absent" : "present";
    }

    /** Strict mode is on and the network says private DNS is broken. */
    static boolean blocked(String mode, boolean privateDnsBroken) {
        return MODE_STRICT.equals(mode) && privateDnsBroken;
    }

    /**
     * Show the prompt: blocked, a surface other than NONE, a network, and not the network the user chose "Stay private"
     * on. equals, not ==: ConnectivityManager parcels a fresh Network object into each callback for one network.
     */
    static boolean prompt(boolean blocked, int surface, Object network, Object declinedOn) {
        return blocked && surface != SURFACE_NONE && network != null && !network.equals(declinedOn);
    }

    /**
     * The surface from what user 0 sees: the resumed gate wins (ACTION_USER_SWITCHED and the gate's resume come in
     * either order on a switch back, and the resumed gate is the screen in front); else a roamed current user; else
     * NONE (a currentUser of -1, unread, is NONE too).
     */
    static int surface(boolean gateResumed, int currentUser) {
        if (gateResumed) return SURFACE_GATE;
        return currentUser > 0 ? currentUser : SURFACE_NONE;
    }

    /**
     * NWP-20261231-04: a Wi-Fi name as the hold compares it: one pair of surrounding quotes stripped (WifiConfiguration
     * quotes a UTF-8 SSID). Null for null, empty, or Android's unknown name: an unreadable name never holds.
     */
    static String wifiKey(String raw) {
        if (raw == null) return null;
        String k = raw;
        if (k.length() >= 2 && k.startsWith("\"") && k.endsWith("\"")) k = k.substring(1, k.length() - 1);
        if (k.isEmpty() || "<unknown ssid>".equals(k)) return null;
        return k;
    }

    /**
     * "Continue without encryption": the marker FIRST, then Off. Nothing is written when the mode is no longer strict
     * (the owner changed it while the dialog was up) or when the marker cannot be written. The specifier is left alone.
     */
    static boolean downgrade(Io io) {
        if (!MODE_STRICT.equals(io.mode())) return false;
        if (!io.mark()) return false;
        return io.setMode(MODE_OFF);
    }

    /**
     * At every start: a phone still holding a host Nowhere once set and that is gone is moved to the primary. Any other
     * host is an owner's own choice and is left alone; the mode is never touched (a downgraded phone stays downgraded,
     * and its restore later brings strict mode back on the new host). True when it moved.
     */
    static boolean moveRetiredHost(Io io) {
        String h = io.specifier();
        if (h == null || !HOSTS_RETIRED.contains(h)) return false;
        return io.setSpecifier(HOST_PRIMARY);
    }

    /** At every start and network change: only with the marker, strict mode back on, THEN the marker removed. */
    static boolean restoreIfMarked(Io io) {
        if (!io.marked()) return false;
        if (!io.setMode(MODE_STRICT)) return false;
        io.unmark();
        return true;
    }

    /**
     * The dialog belongs to ONE default network (the consent is per network, Q028). Any event that makes {@link #prompt}
     * false closes it: a new default network, the loss of this one, the broken signal clearing, the surface going to
     * NONE. A change of surface (gate and session, session A and session B) closes it too, and the new surface is asked
     * with a new token, so an old notification's token does nothing. Tokens start at a random value per Gate, so a
     * dialog that outlived a restart of this process carries no token the new Gate accepts. A button of a closed dialog
     * does nothing, and Continue writes only while the dialog's network is still the default network and still blocked.
     * PrivateDnsWatch feeds it the callbacks; the javac suite feeds it sequences. Main thread only, like the callbacks.
     *
     * NWP-20261231-04: it also holds the session's "off" on one Wi-Fi name (the class comment): session is the roamed
     * user last in front (the gate in front, a cold lock, does not end it), and heldUid/heldName the hold. RAM only.
     */
    static final class Gate {
        private final Io io;
        private final Ui ui;
        private Object current;             // the default network, or null
        private boolean broken;             // the current network says private DNS is broken
        private int surface = SURFACE_NONE; // where the prompt can show (SURFACE_GATE, a session uid, or NONE)
        private Object declinedOn;          // "Stay private" was chosen on this network (RAM only)
        private Object askedOn;             // the network of the showing prompt
        private long asked;                 // the showing prompt's token; 0 = none
        private long lastToken;             // random at construction: no token of an earlier Gate is reused
        private int session = -1;           // the roamed user last in front, or -1 (none, or removed)
        private int heldUid = -1;           // the session a Continue was made in, or -1
        private String heldName;            // that Wi-Fi network's name (wifiKey); RAM only, never logged or written

        Gate(Io io, Ui ui) {
            this.io = io;
            this.ui = ui;
            // A session's dialog lives in another user's process and can outlive this one: a Gate born after a restart
            // must never issue a token an earlier Gate gave out, or that old dialog would consent for a new network.
            // Random per Gate, in RAM only: no durable state.
            this.lastToken = new java.security.SecureRandom().nextLong();
        }

        /** A default network came up. True when it is a new one: the caller then restores (rule (ii)). */
        boolean onAvailable(Object n) {
            if (n.equals(current)) return false;
            current = n;
            broken = false;
            close(CLOSE_NEW_NETWORK); // the old network's dialog is no consent for this one
            return true;
        }

        void onLost(Object n) {
            if (!n.equals(current)) return;
            current = null;
            broken = false;
            close(CLOSE_LOST);
        }

        void onBroken(Object n, boolean b) {
            if (!n.equals(current)) return;
            broken = b;
            evaluate();
        }

        /** The surface changed or was read again: a new surface closes the open prompt, then it is evaluated. */
        void onSurface(int s) {
            if (s > 0 && s != session) {
                session = s;
                if (heldUid != s) clearHold(); // another roamed user in front: the hold is not theirs
            }
            if (s != surface) {
                surface = s;
                // the old surface's prompt is closed; a new token goes to the new one
                close(s == SURFACE_NONE ? CLOSE_NO_SURFACE : CLOSE_SURFACE);
            }
            evaluate();
        }

        /** "Continue without encryption" on the dialog with this token. True when it downgraded. */
        boolean onContinue(long token) {
            if (token == 0 || token != asked) return false; // a closed dialog's button
            Object on = askedOn;
            asked = 0;
            askedOn = null;
            if (current == null || !current.equals(on)) return false; // the default network changed under it
            if (!blocked(io.mode(), broken)) return false;            // no longer blocked
            boolean done = downgrade(io);
            // Within a session, the Continue holds on this Wi-Fi network's name; with no session it holds nothing.
            String key = done && session > 0 ? wifiKey(io.wifiName(on)) : null;
            if (key != null) {
                heldUid = session;
                heldName = key;
            } else {
                clearHold();
            }
            return done;
        }

        /** ACTION_USER_REMOVED: a removed user is no session, and its hold goes with it. */
        void onUserRemoved(int uid) {
            if (uid <= 0) return;
            if (session == uid) session = -1;
            if (heldUid == uid) clearHold();
        }

        /**
         * A new default network came up (after {@link #onAvailable} said so): true when it is the held Wi-Fi network of
         * the session in front or cold-locked, so the caller keeps Off and does not restore. Off is then in place: the
         * marker and Off are there already (nothing written), or {@link #downgrade} puts them back, marker first (an
         * onLost restored strict mode in the gap). Nothing is written when the mode is no longer strict: an owner's own
         * setting. The name is read only while a hold exists: a binder call on the main thread.
         */
        boolean keepOff(Object n) {
            if (heldName == null || heldUid != session) return false;
            if (!heldName.equals(wifiKey(io.wifiName(n)))) return false;
            if (io.marked() && MODE_OFF.equals(io.mode())) return true;
            return downgrade(io); // keepOff: the marker first, then Off
        }

        private void clearHold() {
            heldUid = -1;
            heldName = null;
        }

        /** "Stay private" on the dialog with this token: not asked again on that network. */
        void onStay(long token) {
            if (token == 0 || token != asked) return;
            declinedOn = askedOn;
            asked = 0;
            askedOn = null;
        }

        /** The dialog with this token went away without a choice. */
        void onDismissed(long token) {
            if (token == 0 || token != asked) return;
            asked = 0;
            askedOn = null;
        }

        private void evaluate() {
            boolean b = blocked(io.mode(), broken);
            if (!prompt(b, surface, current, declinedOn)) {
                close(b && surface == SURFACE_NONE ? CLOSE_NO_SURFACE : CLOSE_NOT_BLOCKED);
                return;
            }
            if (asked != 0) return;
            long t = ++lastToken;
            if (t == 0) t = ++lastToken; // 0 means none
            asked = t;
            askedOn = current;
            if (!ui.show(t, surface)) {
                asked = 0;
                askedOn = null;
            }
        }

        /** Close the open prompt for this CLOSE_* reason; nothing (no dismiss, no log line) when none is open. */
        private void close(String reason) {
            if (asked == 0) return;
            asked = 0;
            askedOn = null;
            ui.dismiss(reason);
        }
    }
}
