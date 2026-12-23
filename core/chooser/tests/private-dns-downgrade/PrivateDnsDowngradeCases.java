package com.nowhere.chooser;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/**
 * NWP-20261122-07: the cases of test-private-dns-downgrade-java.sh, compiled with PrivateDnsDowngrade.java alone.
 * NWP-20261127-07: the surface (gate, session uid, none) and the session sequences S1-S8; R1, a retained dialog after a
 * restart of user 0's process (RF-001).
 * NWP-20261214-06: H1-H7, a phone still on a retired host (dns.mullvad.net) is moved to the primary at start; an owner's
 * host, the primary itself and an unset host are left alone, and the mode is never touched.
 * NWP-20261231-03: D1-D9, every close of the prompt names its reason (PrivateDnsDowngrade.CLOSE_*), no dismiss when no
 * prompt is open, and presence(). FakeUi records "dismiss:<reason>".
 * NWP-20261231-04: K1-K11, within a session an "off" holds on the same Wi-Fi network (docs/product-decisions.md
 * 2026-12-15): kept across the phone's own Wi-Fi drop, asked again on another name or mobile data, forgotten at the
 * user's removal, another session in front, or a restart; never held with no session or an unreadable name.
 */
public class PrivateDnsDowngradeCases {
    static int fails = 0;

    static void ok(String what, boolean cond, String got) {
        if (cond) { System.out.println("ok " + what); return; }
        fails++;
        System.out.println("FAIL " + what + ": got " + got);
    }

    static void eq(String what, Object got, Object want) {
        ok(what, want == null ? got == null : want.equals(got), String.valueOf(got) + ", want " + want);
    }

    /** A network handle: equal by id, like android.net.Network (a fresh parcelled object per callback). */
    static final class Net {
        final int id;
        Net(int id) { this.id = id; }
        @Override public boolean equals(Object o) { return o instanceof Net && ((Net) o).id == id; }
        @Override public int hashCode() { return id; }
    }

    /** The settings and the marker. A restart is a fresh FakeIo over the same marker and setting. */
    static final class FakeIo implements PrivateDnsDowngrade.Io {
        final String[] mode;
        final boolean[] marker;
        final List<String> ops = new ArrayList<>();
        boolean markFails, setFails, hostFails;
        String host;
        final java.util.Map<Object, String> names = new java.util.HashMap<>(); // a Net's raw Wi-Fi name; none = not Wi-Fi

        FakeIo(String[] mode, boolean[] marker) { this.mode = mode; this.marker = marker; }
        FakeIo(String m, boolean marked) { this(new String[] { m }, new boolean[] { marked }); }

        @Override public String mode() { return mode[0]; }
        @Override public boolean setMode(String m) {
            ops.add("mode=" + m);
            if (setFails) return false;
            mode[0] = m;
            return true;
        }
        @Override public String specifier() { return host; }
        @Override public boolean setSpecifier(String h) {
            ops.add("host=" + h);
            if (hostFails) return false;
            host = h;
            return true;
        }
        @Override public boolean marked() { return marker[0]; }
        @Override public boolean mark() {
            ops.add("mark");
            if (markFails) return false;
            marker[0] = true;
            return true;
        }
        @Override public boolean unmark() {
            ops.add("unmark");
            marker[0] = false;
            return true;
        }
        @Override public String wifiName(Object n) {
            ops.add("name?"); // the read, never the name
            return names.get(n);
        }
    }

    /** The prompt's surfaces: records show(token, surface) and dismiss(reason) as "dismiss:<reason>". */
    static final class FakeUi implements PrivateDnsDowngrade.Ui {
        final List<String> ops = new ArrayList<>();
        long lastShown;
        int lastSurface = Integer.MIN_VALUE;

        @Override public boolean show(long token, int surface) {
            ops.add("show");
            lastShown = token;
            lastSurface = surface;
            return true;
        }
        @Override public void dismiss(String reason) { ops.add("dismiss:" + reason); }
    }

    /** A gate in front on a blocked network A, its dialog up: the start of every RF-001 sequence. */
    static PrivateDnsDowngrade.Gate askedOnA(FakeIo io, FakeUi ui, Net a) {
        PrivateDnsDowngrade.Gate g = new PrivateDnsDowngrade.Gate(io, ui);
        g.onAvailable(a);
        g.onSurface(PrivateDnsDowngrade.SURFACE_GATE);
        g.onBroken(a, true);
        return g;
    }

    /** A roamed user uid in front on a blocked network A, the notification posted there: the start of S1-S6. */
    static PrivateDnsDowngrade.Gate askedInSession(FakeIo io, FakeUi ui, Net a, int uid) {
        PrivateDnsDowngrade.Gate g = new PrivateDnsDowngrade.Gate(io, ui);
        g.onAvailable(a);
        g.onSurface(uid);
        g.onBroken(a, true);
        return g;
    }

    /**
     * NWP-20261231-04: session uid in front on blocked Wi-Fi a, Continue from its notification, then the cold lock: the
     * gate in front, a lost, and the watcher's onLost restore. The ops and the dialog's ops are cleared after.
     */
    static PrivateDnsDowngrade.Gate heldThenColdLocked(FakeIo io, FakeUi ui, Net a, int uid) {
        PrivateDnsDowngrade.Gate g = askedInSession(io, ui, a, uid);
        g.onContinue(ui.lastShown);
        g.onSurface(PrivateDnsDowngrade.SURFACE_GATE);
        g.onLost(a);
        PrivateDnsDowngrade.restoreIfMarked(io);
        io.ops.clear();
        ui.ops.clear();
        return g;
    }

    public static void main(String[] a) throws Exception {
        // 1. blocked: only hostname mode with the signal
        eq("blocked hostname + broken", PrivateDnsDowngrade.blocked("hostname", true), true);
        eq("not blocked hostname, not broken", PrivateDnsDowngrade.blocked("hostname", false), false);
        eq("not blocked off + broken", PrivateDnsDowngrade.blocked("off", true), false);
        eq("not blocked unset + broken", PrivateDnsDowngrade.blocked(null, true), false);
        eq("not blocked another mode + broken", PrivateDnsDowngrade.blocked("automatic", true), false);

        // 2. prompt
        Net net = new Net(100), sameNet = new Net(100), other = new Net(101);
        final int GATE = PrivateDnsDowngrade.SURFACE_GATE, NONE = PrivateDnsDowngrade.SURFACE_NONE;
        eq("prompt: blocked, gate in front, a network", PrivateDnsDowngrade.prompt(true, GATE, net, null), true);
        eq("no prompt: gate not in front", PrivateDnsDowngrade.prompt(true, NONE, net, null), false);
        eq("no prompt: not blocked", PrivateDnsDowngrade.prompt(false, GATE, net, null), false);
        eq("no prompt: no network", PrivateDnsDowngrade.prompt(true, GATE, null, null), false);
        eq("no prompt: the declined network", PrivateDnsDowngrade.prompt(true, GATE, net, net), false);
        eq("no prompt: the declined network, a fresh equal object", PrivateDnsDowngrade.prompt(true, GATE, sameNet, net), false);
        eq("prompt again on a new network", PrivateDnsDowngrade.prompt(true, GATE, other, net), true);
        eq("prompt: a session surface prompts", PrivateDnsDowngrade.prompt(true, 7, net, null), true);
        eq("no prompt: a session surface, the declined network", PrivateDnsDowngrade.prompt(true, 7, net, net), false);

        // 3. downgrade: the marker, then off
        FakeIo io = new FakeIo("hostname", false);
        eq("downgrade returns true", PrivateDnsDowngrade.downgrade(io), true);
        eq("downgrade order: the marker, then off", io.ops, Arrays.asList("mark", "mode=off"));
        eq("downgrade value", io.mode[0], "off");
        eq("downgrade leaves the marker", io.marker[0], true);

        // 4. the marker cannot be written: no mode write
        io = new FakeIo("hostname", false);
        io.markFails = true;
        eq("downgrade without a marker returns false", PrivateDnsDowngrade.downgrade(io), false);
        eq("downgrade without a marker writes no mode", io.ops, Arrays.asList("mark"));
        eq("downgrade without a marker keeps hostname", io.mode[0], "hostname");

        // 5. the mode is no longer strict: nothing at all
        io = new FakeIo("off", false);
        eq("downgrade from off returns false", PrivateDnsDowngrade.downgrade(io), false);
        eq("downgrade from off writes nothing", io.ops, new ArrayList<String>());

        // 6. restore with the marker: hostname, then the marker removed
        io = new FakeIo("off", true);
        eq("restore with the marker returns true", PrivateDnsDowngrade.restoreIfMarked(io), true);
        eq("restore order: hostname, then unmark", io.ops, Arrays.asList("mode=hostname", "unmark"));
        eq("restore value", io.mode[0], "hostname");
        eq("restore removes the marker", io.marker[0], false);

        // 7. restore without the marker: nothing, the owner's own setting survives
        io = new FakeIo("off", false);
        eq("restore without the marker returns false", PrivateDnsDowngrade.restoreIfMarked(io), false);
        eq("restore without the marker writes nothing", io.ops, new ArrayList<String>());
        eq("restore without the marker keeps the owner's off", io.mode[0], "off");

        // 8. the hostname write fails: the marker stays for the next start or network change
        io = new FakeIo("off", true);
        io.setFails = true;
        eq("restore with a failed write returns false", PrivateDnsDowngrade.restoreIfMarked(io), false);
        eq("restore with a failed write keeps the marker", io.marker[0], true);
        eq("restore with a failed write does not unmark", io.ops, Arrays.asList("mode=hostname"));

        // 9. a downgrade, then a restart: a fresh io over the same marker restores
        String[] setting = { "hostname" };
        boolean[] marker = { false };
        PrivateDnsDowngrade.downgrade(new FakeIo(setting, marker));
        eq("after the downgrade the setting is off", setting[0], "off");
        FakeIo restarted = new FakeIo(setting, marker);
        eq("the restart restores", PrivateDnsDowngrade.restoreIfMarked(restarted), true);
        eq("after the restart the setting is hostname", setting[0], "hostname");
        eq("after the restart the marker is gone", marker[0], false);
        FakeIo again = new FakeIo(setting, marker);
        PrivateDnsDowngrade.restoreIfMarked(again);
        eq("a second restart writes nothing", again.ops, new ArrayList<String>());

        // 11. RF-001: the dialog belongs to one default network
        Net netA = new Net(200), netB = new Net(201), netA2 = new Net(200);
        FakeIo gio = new FakeIo("hostname", false);
        FakeUi ui = new FakeUi();
        PrivateDnsDowngrade.Gate g = askedOnA(gio, ui, netA);
        eq("seq A blocked, gate in front: the dialog shows", ui.ops, Arrays.asList("show"));
        long tokA = ui.lastShown;
        g.onBroken(netA2, true);
        eq("seq the same network again: no second dialog", ui.ops, Arrays.asList("show"));
        eq("seq a new default network B: the onAvailable is new", g.onAvailable(netB), true);
        eq("seq a new default network B: A's dialog is dismissed", ui.ops, Arrays.asList("show", "dismiss:new-network"));
        eq("seq Continue on A's old dialog after B came: no downgrade", g.onContinue(tokA), false);
        eq("seq Continue on A's old dialog after B came: nothing written", gio.ops, new ArrayList<String>());
        eq("seq ... strict mode stays on B", gio.mode[0], "hostname");

        // 11b. B is blocked too: B's own dialog shows; A's stale button still writes nothing
        g.onBroken(netB, true);
        eq("seq B blocked: B's own dialog shows", ui.ops, Arrays.asList("show", "dismiss:new-network", "show"));
        long tokB = ui.lastShown;
        eq("seq B's dialog has a new token", tokB != tokA, true);
        eq("seq A's stale Continue while B's dialog is up: no downgrade", g.onContinue(tokA), false);
        eq("seq A's stale Continue while B's dialog is up: nothing written", gio.ops, new ArrayList<String>());
        g.onStay(tokA);
        eq("seq Continue on B's own dialog downgrades", g.onContinue(tokB), true);
        eq("seq ... marker, then off", gio.ops, Arrays.asList("mark", "mode=off"));

        // 11c. the broken signal clears while the dialog is up: it closes, and its Continue writes nothing
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedOnA(gio, ui, netA);
        tokA = ui.lastShown;
        g.onBroken(netA, false);
        eq("seq the signal clears: the dialog is dismissed", ui.ops, Arrays.asList("show", "dismiss:not-blocked"));
        eq("seq Continue after the signal cleared: no downgrade", g.onContinue(tokA), false);
        eq("seq ... nothing written", gio.ops, new ArrayList<String>());

        // 11d. A is lost: the dialog closes, and its Continue writes nothing
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedOnA(gio, ui, netA);
        tokA = ui.lastShown;
        g.onLost(netA2);
        eq("seq A lost: the dialog is dismissed", ui.ops, Arrays.asList("show", "dismiss:lost"));
        eq("seq Continue after A was lost: no downgrade", g.onContinue(tokA), false);
        eq("seq ... nothing written", gio.ops, new ArrayList<String>());

        // 11e. a lost network that is not the default one changes nothing
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedOnA(gio, ui, netA);
        tokA = ui.lastShown;
        g.onLost(netB);
        eq("seq another network lost: the dialog stays", ui.ops, Arrays.asList("show"));
        eq("seq ... its Continue still downgrades", g.onContinue(tokA), true);

        // 11f. the gate leaves the front: the dialog closes; back in front it asks again with a new token
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedOnA(gio, ui, netA);
        tokA = ui.lastShown;
        g.onSurface(PrivateDnsDowngrade.SURFACE_NONE);
        eq("seq the gate leaves the front: the dialog is dismissed", ui.ops, Arrays.asList("show", "dismiss:no-surface"));
        g.onDismissed(tokA);
        g.onSurface(PrivateDnsDowngrade.SURFACE_GATE);
        eq("seq the gate is back: it asks again", ui.ops, Arrays.asList("show", "dismiss:no-surface", "show"));
        eq("seq ... the old dialog's Continue writes nothing", g.onContinue(tokA), false);
        eq("seq ... nothing written", gio.ops, new ArrayList<String>());

        // 11g. Stay private: not asked again on that network (a fresh equal object), asked on a new one
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedOnA(gio, ui, netA);
        g.onStay(ui.lastShown);
        g.onBroken(netA2, true);
        g.onSurface(PrivateDnsDowngrade.SURFACE_NONE);
        g.onSurface(PrivateDnsDowngrade.SURFACE_GATE);
        eq("seq Stay private: not asked again on A", ui.ops, Arrays.asList("show"));
        g.onAvailable(netB);
        g.onBroken(netB, true);
        eq("seq Stay private on A: asked on B", ui.ops, Arrays.asList("show", "show"));
        eq("seq ... nothing written", gio.ops, new ArrayList<String>());

        // 11h. the dialog could not show: the next event tries again
        gio = new FakeIo("hostname", false);
        final int[] shows = { 0 };
        PrivateDnsDowngrade.Ui failing = new PrivateDnsDowngrade.Ui() {
            @Override public boolean show(long token, int surface) { return ++shows[0] > 1; }
            @Override public void dismiss(String reason) {}
        };
        g = new PrivateDnsDowngrade.Gate(gio, failing);
        g.onAvailable(netA);
        g.onSurface(PrivateDnsDowngrade.SURFACE_GATE);
        g.onBroken(netA, true);
        g.onBroken(netA, true);
        eq("seq a failed show is retried at the next event", shows[0], 2);

        // 12. surface(): the resumed gate wins; else a roamed current user; else NONE
        eq("surface: gate resumed, user 0 current", PrivateDnsDowngrade.surface(true, 0), GATE);
        eq("surface: gate resumed wins over a session user", PrivateDnsDowngrade.surface(true, 10), GATE);
        eq("surface: a roamed user in front", PrivateDnsDowngrade.surface(false, 10), 10);
        eq("surface: user 0 current, gate not resumed", PrivateDnsDowngrade.surface(false, 0), NONE);
        eq("surface: the current user unread", PrivateDnsDowngrade.surface(false, -1), NONE);

        // NWP-20261127-07: the session half (h50 #4 A1). uid 10 and 11 are two roamed users.
        final int UA = 10, UB = 11;

        // S1 blocked with a session in front: the prompt goes to that session
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, UA);
        eq("S1 blocked, a session in front: shown", ui.ops, Arrays.asList("show"));
        eq("S1 ... on the session's surface", ui.lastSurface, UA);
        long tokS = ui.lastShown;

        // S2 session -> gate: the notification is dismissed and the gate dialog shows with a new token
        g.onSurface(GATE);
        eq("S2 session -> gate: dismissed, then shown again", ui.ops, Arrays.asList("show", "dismiss:surface-change", "show"));
        eq("S2 ... on the gate", ui.lastSurface, GATE);
        long tokG = ui.lastShown;
        eq("S2 ... with a new token", tokG != tokS && tokG != 0, true);

        // S3 the old (session) token after S2: Continue and Stay do nothing; the gate's own prompt still stands
        eq("S3 the old token's Continue: no downgrade", g.onContinue(tokS), false);
        eq("S3 ... nothing written", gio.ops, new ArrayList<String>());
        eq("S3 ... strict mode stays", gio.mode[0], "hostname");
        g.onStay(tokS);
        eq("S3 the old token's Stay did not decline: the gate's Continue downgrades", g.onContinue(tokG), true);
        eq("S3 ... marker, then off (then the hold reads the name)", gio.ops, Arrays.asList("mark", "mode=off", "name?"));

        // S4 Continue from the session token: the marker, then off; the next network restores hostname
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, UA);
        eq("S4 Continue from the session downgrades", g.onContinue(ui.lastShown), true);
        eq("S4 ... marker, then off (then the hold reads the name)", gio.ops, Arrays.asList("mark", "mode=off", "name?"));
        eq("S4 ... the next network is new", g.onAvailable(netB), true);
        eq("S4 ... and the restore runs", PrivateDnsDowngrade.restoreIfMarked(gio), true);
        eq("S4 ... hostname is back", gio.mode[0], "hostname");
        eq("S4 ... the marker is gone", gio.marker[0], false);

        // S5 Stay private from the session: not asked again on that network, asked on a new one
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, UA);
        g.onStay(ui.lastShown);
        g.onBroken(netA2, true);
        g.onSurface(GATE);
        g.onSurface(UA);
        eq("S5 Stay private in the session: not asked again on A", ui.ops, Arrays.asList("show"));
        g.onAvailable(netB);
        g.onBroken(netB, true);
        eq("S5 ... asked on B", ui.ops, Arrays.asList("show", "show"));
        eq("S5 ... in the session", ui.lastSurface, UA);
        eq("S5 ... nothing written", gio.ops, new ArrayList<String>());

        // S6 session A -> session B: the prompt moves to B with a new token; A's token does nothing
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, UA);
        long tokUA = ui.lastShown;
        g.onSurface(UB);
        eq("S6 session A -> B: dismissed, then shown again", ui.ops, Arrays.asList("show", "dismiss:surface-change", "show"));
        eq("S6 ... in B", ui.lastSurface, UB);
        eq("S6 ... with a new token", ui.lastShown != tokUA, true);
        eq("S6 A's token's Continue: no downgrade", g.onContinue(tokUA), false);
        eq("S6 ... nothing written", gio.ops, new ArrayList<String>());

        // S7 NONE shows nothing, and a prompt open at the gate closes when the surface goes to NONE
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = new PrivateDnsDowngrade.Gate(gio, ui);
        g.onAvailable(netA);
        g.onSurface(NONE);
        g.onBroken(netA, true);
        eq("S7 NONE: nothing shown", ui.ops, new ArrayList<String>());
        g.onSurface(GATE);
        g.onSurface(NONE);
        eq("S7 gate -> NONE: dismissed, nothing shown after", ui.ops, Arrays.asList("show", "dismiss:no-surface"));

        // S8 a Gate first fed a session (a process born mid-session, no switch after it), then broken
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = new PrivateDnsDowngrade.Gate(gio, ui);
        g.onSurface(UA);
        g.onAvailable(netA);
        g.onBroken(netA, true);
        eq("S8 born mid-session, then blocked: shown", ui.ops, Arrays.asList("show"));
        eq("S8 ... in the session", ui.lastSurface, UA);

        // R1 RF-001: a session dialog outlives user 0's process. A Gate born after the restart, on a new blocked network,
        // must not accept the retained dialog's token; its own prompt still works.
        String[] rSetting = { "hostname" };
        boolean[] rMarker = { false };
        FakeUi rUi = new FakeUi();
        askedInSession(new FakeIo(rSetting, rMarker), rUi, netA, UA);
        long retained = rUi.lastShown;
        FakeIo rIo = new FakeIo(rSetting, rMarker);
        PrivateDnsDowngrade.restoreIfMarked(rIo);
        FakeUi rUi2 = new FakeUi();
        PrivateDnsDowngrade.Gate rg = askedInSession(rIo, rUi2, netB, UA);
        eq("R1 the restarted Gate asks on B", rUi2.ops, Arrays.asList("show"));
        eq("R1 ... with a token the old Gate never gave", rUi2.lastShown != retained && rUi2.lastShown != 0, true);
        eq("R1 the retained dialog's Continue: no downgrade", rg.onContinue(retained), false);
        eq("R1 ... nothing written", rIo.ops, new ArrayList<String>());
        eq("R1 ... strict mode stays", rSetting[0], "hostname");
        rg.onStay(retained);
        eq("R1 the new prompt's Continue still downgrades", rg.onContinue(rUi2.lastShown), true);
        eq("R1 ... marker, then off (then the hold reads the name)", rIo.ops, Arrays.asList("mark", "mode=off", "name?"));

        // NWP-20261231-04: within a session, an "off" holds on the same Wi-Fi network. Each reconnect is a new Net (a new
        // Network object); names are raw, as WifiConfiguration.SSID gives them (quoted) or not.
        final int S11 = 11, S12 = 12;
        Net a1 = new Net(300), a2 = new Net(301), a3 = new Net(302), mob = new Net(303), b1 = new Net(304);
        Net unk = new Net(305), unk2 = new Net(306);

        // K1 Continue in session 11 on A; the cold lock drops A; A comes back as a new Net: Off is kept, no prompt
        FakeIo k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        FakeUi kui = new FakeUi();
        g = askedInSession(k, kui, a1, S11);
        eq("K1 Continue in session 11 on A downgrades", g.onContinue(kui.lastShown), true);
        g.onSurface(GATE);
        g.onLost(a1);
        PrivateDnsDowngrade.restoreIfMarked(k);
        eq("K1 A lost: the watcher's onLost restores strict mode", k.mode[0], "hostname");
        k.ops.clear();
        kui.ops.clear();
        eq("K1 a new Net named A is a new default network", g.onAvailable(a2), true);
        eq("K1 keepOff on A again", g.keepOff(a2), true);
        eq("K1 order", k.ops, Arrays.asList("name?", "mark", "mode=off"));
        eq("K1 mode off", k.mode[0], "off");
        eq("K1 marker set", k.marker[0], true);
        g.onBroken(a2, true);
        g.onSurface(S11);
        ok("K1 no prompt", !kui.ops.contains("show"), kui.ops.toString());
        k.ops.clear();
        eq("K1 a second callback on A keeps Off and writes nothing", g.keepOff(a2), true);
        eq("K1 nothing written the second time", k.ops, Arrays.asList("name?"));

        // K2 the same hold, then mobile data (a Net with no Wi-Fi name): not kept, and the restore puts strict back
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\"");
        kui = new FakeUi();
        g = askedInSession(k, kui, a1, S11);
        g.onContinue(kui.lastShown);
        eq("K2 mobile data is a new default network", g.onAvailable(mob), true);
        eq("K2 keepOff on mobile data", g.keepOff(mob), false);
        eq("K2 the restore runs", PrivateDnsDowngrade.restoreIfMarked(k), true);
        eq("K2 hostname is back", k.mode[0], "hostname");

        // K3 another name: restored and asked there; back on A, Off again (the other network did not end the hold)
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(b1, "\"B\""); k.names.put(a3, "A");
        kui = new FakeUi();
        g = heldThenColdLocked(k, kui, a1, S11);
        g.onSurface(S11);
        g.onAvailable(b1);
        eq("K3 keepOff on B", g.keepOff(b1), false);
        PrivateDnsDowngrade.restoreIfMarked(k);
        eq("K3 B: strict mode stays", k.mode[0], "hostname");
        g.onBroken(b1, true);
        eq("K3 B blocked: asked there", kui.ops.contains("show") && kui.lastSurface == S11, true);
        g.onAvailable(a3);
        eq("K3 back on A: keepOff", g.keepOff(a3), true);
        eq("K3 back on A: Off", k.mode[0], "off");

        // K4 the user is removed: the hold goes with it
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        kui = new FakeUi();
        g = heldThenColdLocked(k, kui, a1, S11);
        g.onUserRemoved(S11);
        g.onAvailable(a2);
        eq("K4 after user 11 is removed: keepOff on A", g.keepOff(a2), false);
        eq("K4 strict mode stays", k.mode[0], "hostname");
        g.onSurface(S11);
        eq("K4 the removed user's id back in front holds nothing", g.keepOff(a2), false);

        // K5 another session comes in front: the hold is gone, also when 11 comes back
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        kui = new FakeUi();
        g = heldThenColdLocked(k, kui, a1, S11);
        g.onSurface(S12);
        g.onAvailable(a2);
        eq("K5 session 12 in front: keepOff on A", g.keepOff(a2), false);
        g.onSurface(GATE);
        g.onSurface(S11);
        eq("K5 session 11 back after 12: keepOff on A", g.keepOff(a2), false);
        eq("K5 strict mode stays", k.mode[0], "hostname");

        // K6 a Continue at the gate with no session ever in front: no hold, re-asked per Network object
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        kui = new FakeUi();
        g = askedOnA(k, kui, a1);
        eq("K6 the gate's Continue downgrades", g.onContinue(kui.lastShown), true);
        g.onLost(a1);
        PrivateDnsDowngrade.restoreIfMarked(k);
        g.onAvailable(a2);
        eq("K6 no session: keepOff on A", g.keepOff(a2), false);
        eq("K6 strict mode stays", k.mode[0], "hostname");

        // K7 session 11 in front, then the cold lock; Continue on the gate sheet holds for 11, after 11 is back too
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        kui = new FakeUi();
        g = askedInSession(k, kui, a1, S11);
        g.onSurface(GATE);
        eq("K7 the prompt moved to the gate", kui.lastSurface, GATE);
        eq("K7 the gate sheet's Continue downgrades", g.onContinue(kui.lastShown), true);
        g.onLost(a1);
        PrivateDnsDowngrade.restoreIfMarked(k);
        g.onSurface(S11);
        g.onAvailable(a2);
        eq("K7 11 back: keepOff on A", g.keepOff(a2), true);
        eq("K7 Off", k.mode[0], "off");

        // K8 the key: one pair of quotes stripped; empty, null and Android's unknown name never hold
        eq("K8 quoted A", PrivateDnsDowngrade.wifiKey("\"A\""), "A");
        eq("K8 bare A", PrivateDnsDowngrade.wifiKey("A"), "A");
        eq("K8 only one pair stripped", PrivateDnsDowngrade.wifiKey("\"\"A\"\""), "\"A\"");
        eq("K8 empty", PrivateDnsDowngrade.wifiKey(""), null);
        eq("K8 empty quoted", PrivateDnsDowngrade.wifiKey("\"\""), null);
        eq("K8 null", PrivateDnsDowngrade.wifiKey(null), null);
        eq("K8 unknown ssid", PrivateDnsDowngrade.wifiKey("<unknown ssid>"), null);
        eq("K8 unknown ssid quoted", PrivateDnsDowngrade.wifiKey("\"<unknown ssid>\""), null);
        k = new FakeIo("hostname", false);
        k.names.put(unk, "<unknown ssid>"); k.names.put(unk2, "<unknown ssid>");
        kui = new FakeUi();
        g = heldThenColdLocked(k, kui, unk, S11);
        g.onSurface(S11);
        g.onAvailable(unk2);
        eq("K8 a Continue on an unreadable name holds nothing", g.keepOff(unk2), false);

        // K9 no hold: keepOff reads no name (a binder call on the main thread)
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        kui = new FakeUi();
        g = askedInSession(k, kui, a1, S11);
        g.onAvailable(a2);
        eq("K9 no hold: keepOff", g.keepOff(a2), false);
        ok("K9 no hold: no name read", !k.ops.contains("name?"), k.ops.toString());

        // K10 a hold, but the owner set the mode to another value: keepOff writes nothing
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        kui = new FakeUi();
        g = heldThenColdLocked(k, kui, a1, S11);
        k.mode[0] = null;
        g.onAvailable(a2);
        eq("K10 the owner's setting: keepOff", g.keepOff(a2), false);
        eq("K10 nothing written", k.ops, Arrays.asList("name?"));
        eq("K10 the owner's setting stays", k.mode[0], null);

        // K11 a restart: a new Gate over the same settings and marker holds nothing
        k = new FakeIo("hostname", false);
        k.names.put(a1, "\"A\""); k.names.put(a2, "\"A\"");
        kui = new FakeUi();
        g = askedInSession(k, kui, a1, S11);
        g.onContinue(kui.lastShown);
        FakeIo k2 = new FakeIo(k.mode, k.marker);
        k2.names.putAll(k.names);
        PrivateDnsDowngrade.Gate fresh = new PrivateDnsDowngrade.Gate(k2, new FakeUi());
        PrivateDnsDowngrade.restoreIfMarked(k2);
        fresh.onSurface(S11);
        fresh.onAvailable(a2);
        eq("K11 a new Gate: keepOff on A", fresh.keepOff(a2), false);
        eq("K11 strict mode after the restart", k2.mode[0], "hostname");

        // 11. NWP-20261214-06: the retired host
        FakeIo h1 = new FakeIo("hostname", false);
        h1.host = "dns.mullvad.net";
        eq("H1 a phone on dns.mullvad.net is moved", PrivateDnsDowngrade.moveRetiredHost(h1), true);
        eq("H1 ... to dns.quad9.net", h1.host, "dns.quad9.net");
        eq("H1 ... one write, the host only", h1.ops, Arrays.asList("host=dns.quad9.net"));
        eq("H1 ... strict mode stays", h1.mode[0], "hostname");
        FakeIo h2 = new FakeIo("hostname", false);
        h2.host = "dns.quad9.net";
        eq("H2 already on the primary: not moved", PrivateDnsDowngrade.moveRetiredHost(h2), false);
        eq("H2 ... nothing written", h2.ops, new ArrayList<String>());
        FakeIo h3 = new FakeIo("hostname", false);
        h3.host = "dns.example.org";
        eq("H3 an owner's own host: left alone", PrivateDnsDowngrade.moveRetiredHost(h3), false);
        eq("H3 ... nothing written", h3.ops, new ArrayList<String>());
        eq("H3 ... the host kept", h3.host, "dns.example.org");
        FakeIo h4 = new FakeIo(null, false);
        eq("H4 an unset host: left alone", PrivateDnsDowngrade.moveRetiredHost(h4), false);
        eq("H4 ... nothing written", h4.ops, new ArrayList<String>());
        FakeIo h5 = new FakeIo("hostname", false);
        h5.host = "dns.mullvad.net";
        h5.hostFails = true;
        eq("H5 a write that does not land: false", PrivateDnsDowngrade.moveRetiredHost(h5), false);
        FakeIo h6 = new FakeIo("off", true);
        h6.host = "dns.mullvad.net";
        eq("H6 a downgraded phone is moved too", PrivateDnsDowngrade.moveRetiredHost(h6), true);
        eq("H6 ... and stays downgraded", h6.mode[0], "off");
        eq("H6 ... the marker untouched", h6.marker[0], true);
        eq("H6 ... the restore later brings strict mode back on the new host",
                PrivateDnsDowngrade.restoreIfMarked(h6) && "hostname".equals(h6.mode[0]) && "dns.quad9.net".equals(h6.host),
                true);
        eq("H7 HOST_PRIMARY", PrivateDnsDowngrade.HOST_PRIMARY, "dns.quad9.net");
        eq("H7 HOSTS_RETIRED", PrivateDnsDowngrade.HOSTS_RETIRED, Arrays.asList("dns.mullvad.net"));

        // NWP-20261231-03: every close of an open prompt names its reason, so the log tells the Gate's close from a post
        // the system dropped. A session prompt (uid 11) on a blocked network A is the start of D1-D6.
        final int U11 = 11, U12 = 12;

        // D1 a new default network closes with new-network
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, U11);
        g.onAvailable(netB);
        eq("D1 a new default network: dismiss:new-network", ui.ops, Arrays.asList("show", "dismiss:new-network"));

        // D2 the loss of the default network closes with lost
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, U11);
        g.onLost(netA2);
        eq("D2 the default network lost: dismiss:lost", ui.ops, Arrays.asList("show", "dismiss:lost"));

        // D3 the broken signal clearing closes with not-blocked
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, U11);
        g.onBroken(netA, false);
        eq("D3 the signal clears: dismiss:not-blocked", ui.ops, Arrays.asList("show", "dismiss:not-blocked"));

        // D4 the mode leaving strict (the owner set Off) closes with not-blocked at the next evaluation
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, U11);
        gio.mode[0] = "off";
        g.onBroken(netA, true);
        eq("D4 the mode left strict: dismiss:not-blocked", ui.ops, Arrays.asList("show", "dismiss:not-blocked"));

        // D5 the surface going to NONE closes with no-surface (onSurface closes before evaluate runs)
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, U11);
        g.onSurface(NONE);
        eq("D5 the surface to NONE: dismiss:no-surface", ui.ops, Arrays.asList("show", "dismiss:no-surface"));

        // D6 session 11 -> session 12 closes with surface-change, then asks in 12
        gio = new FakeIo("hostname", false);
        ui = new FakeUi();
        g = askedInSession(gio, ui, netA, U11);
        g.onSurface(U12);
        eq("D6 session 11 -> 12: dismiss:surface-change, then shown", ui.ops,
                Arrays.asList("show", "dismiss:surface-change", "show"));
        eq("D6 ... in 12", ui.lastSurface, U12);

        // D7 no prompt open: no close event calls dismiss (and so logs nothing)
        gio = new FakeIo("off", false);
        ui = new FakeUi();
        g = new PrivateDnsDowngrade.Gate(gio, ui);
        g.onSurface(U11);
        g.onAvailable(netA);
        g.onBroken(netA, true);
        g.onBroken(netA, false);
        g.onSurface(U12);
        g.onSurface(NONE);
        g.onAvailable(netB);
        g.onLost(netB);
        eq("D7 no prompt open: no dismiss at any event", ui.ops, new ArrayList<String>());

        // D8 presence: the count of the prompt's active notifications as one fixed word
        eq("D8 presence(-1)", PrivateDnsDowngrade.presence(-1), "unreadable");
        eq("D8 presence(0)", PrivateDnsDowngrade.presence(0), "absent");
        eq("D8 presence(1)", PrivateDnsDowngrade.presence(1), "present");
        eq("D8 presence(2)", PrivateDnsDowngrade.presence(2), "present");

        // D9 every close reason is a distinct, non-empty word of [a-z-] only
        List<String> reasons = Arrays.asList(PrivateDnsDowngrade.CLOSE_NEW_NETWORK, PrivateDnsDowngrade.CLOSE_LOST,
                PrivateDnsDowngrade.CLOSE_NOT_BLOCKED, PrivateDnsDowngrade.CLOSE_NO_SURFACE, PrivateDnsDowngrade.CLOSE_SURFACE,
                PrivateDnsDowngrade.CLOSE_REPLACED, PrivateDnsDowngrade.CLOSE_CHOICE);
        for (String r : reasons) ok("D9 close reason " + r + " is a word of [a-z-]", r != null && r.matches("[a-z-]+"), r);
        eq("D9 the close reasons are distinct", new java.util.HashSet<>(reasons).size(), reasons.size());
        eq("D9 the close reasons", reasons, Arrays.asList("new-network", "lost", "not-blocked", "no-surface",
                "surface-change", "replaced", "choice"));

        // 10. the words, verbatim from h49 #2 (the suite extracted them from the doc)
        List<String> e = Files.readAllLines(Paths.get(a[0]), StandardCharsets.UTF_8);
        eq("title", PrivateDnsDowngrade.TITLE, e.get(0));
        eq("body", PrivateDnsDowngrade.BODY, e.get(1));
        eq("continue button", PrivateDnsDowngrade.CONTINUE, e.get(2));
        eq("stay button", PrivateDnsDowngrade.STAY, e.get(3));
        eq("MODE_OFF", PrivateDnsDowngrade.MODE_OFF, "off");
        eq("MODE_STRICT", PrivateDnsDowngrade.MODE_STRICT, "hostname");

        System.exit(fails == 0 ? 0 : 1);
    }
}
