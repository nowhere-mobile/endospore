package com.nowhere.chooser;

import android.app.Activity;
import android.app.Application;
import android.app.Dialog;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.util.Log;

import java.lang.reflect.Method;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * NWP-20261122-07: the gate half of the blocked-encrypted-DNS prompt (h49 #2, h50 #4 A1/B1; the rules are in
 * PrivateDnsDowngrade). NWP-20261127-07: the session half (h50 #4 A1). User 0 only: start returns at once in any other
 * user.
 *
 * Started from NowhereApp.onCreate (every process birth: this process is android:persistent and can restart during a
 * session with no gate Activity) and from ChooserActivity.onCreate; idempotent. At start, and at every change of the
 * default network, it puts strict mode back if the marker is there (rule (ii)), except on a return to the Wi-Fi network a
 * session's Continue holds (NWP-20261231-04, PrivateDnsDowngrade.Gate.keepOff). When the default network says private
 * DNS is broken while strict mode is on, it asks on the prompt's surface: the decided dialog on the resumed gate, or,
 * while a roamed user is in front, a notification with the decided title and body in that user, whose tap opens the
 * same dialog there (PrivateDnsPromptActivity). That dialog's choice comes back to user 0 by an explicit broadcast
 * (PrivateDnsChoiceReceiver -> onChoice) with the prompt's token, so the Gate here decides, phone-wide. The surface is
 * fed at start (ActivityManager.getCurrentUser: a process born mid-session gets no switch broadcast), at every
 * ACTION_USER_SWITCHED and at every resume and pause of the gate.
 *
 * Everything here is RAM except the marker: files/dns-downgraded in user 0's files dir, empty, no network name
 * (docs/threat-model.md section 2, third table). "Stay private" keeps the Network object in RAM only. The held Wi-Fi
 * name of a session's Continue (NWP-20261231-04) is RAM only too, in the Gate: never logged, never written, forgotten
 * at a restart of this process and at ACTION_USER_REMOVED of its user. Logs carry the mode word, a user id, a fixed
 * close reason and a fixed presence word only (NWP-20261231-03), never a network name, SSID or id. All callbacks run on
 * the main thread, so no locks.
 * The prompt's state (which network it asks about, where it shows, when it closes, when a button may write) is
 * PrivateDnsDowngrade.Gate.
 */
final class PrivateDnsWatch {
    private static final String TAG = "NowhereChooser";
    private static final String SETTING = "private_dns_mode";
    private static final String SETTING_HOST = "private_dns_specifier";
    private static final AtomicBoolean STARTED = new AtomicBoolean(false);
    private static final String CHANNEL = "nowhere.privatedns";
    private static final int NOTIF_ID = 0x0D25; // the chooser's other ids are 0x0D1A-0x0D24 (ChooserActivity)

    private static PrivateDnsDowngrade.Io io;
    private static PrivateDnsDowngrade.Gate gate; // the prompt's state, per default network (PrivateDnsDowngrade.Gate)
    private static PromptUi ui;                   // the gate dialog and the session notification
    private static Activity front;                // the resumed gate, or null
    private static boolean gateResumed;           // a ChooserActivity is resumed
    private static int currentUser = -1;          // the current user (ActivityManager), -1 unread
    private static Dialog dialog;                 // the showing gate sheet, or null
    private static Method brokenMethod;
    private static boolean brokenLogged;

    private PrivateDnsWatch() {}

    static void start(Context ctx) {
        if (android.os.UserHandle.myUserId() != 0) return;
        if (!STARTED.compareAndSet(false, true)) return;
        final Context app = ctx.getApplicationContext();
        io = new SettingsIo(app);
        ui = new PromptUi(app);
        gate = new PrivateDnsDowngrade.Gate(io, ui);
        PrivateDnsDowngrade.moveRetiredHost(io); // NWP-20261214-06: off a retired host, before anything reads it
        PrivateDnsDowngrade.restoreIfMarked(io); // rule (ii): at every start
        currentUser = currentUser(); // a process born mid-session gets no switch broadcast
        feed();
        try {
            IntentFilter f = new IntentFilter(Intent.ACTION_USER_SWITCHED);
            Handler main = new Handler(Looper.getMainLooper());
            if (android.os.Build.VERSION.SDK_INT >= 33) {
                app.registerReceiver(new UserSwitch(), f, null, main, Context.RECEIVER_NOT_EXPORTED);
            } else {
                app.registerReceiver(new UserSwitch(), f, null, main);
            }
        } catch (Throwable t) {
            Log.w(TAG, "private dns watch: user-switch receiver: " + t.getClass().getName());
        }
        // NWP-20261231-04: a removed user's hold goes with it. Not ACTION_USER_STOPPED: every cold lock sends that.
        try {
            app.registerReceiver(new UserRemoved(), new IntentFilter(Intent.ACTION_USER_REMOVED), null,
                    new Handler(Looper.getMainLooper()), Context.RECEIVER_NOT_EXPORTED);
        } catch (Throwable t) {
            Log.w(TAG, "private dns watch: user-removed receiver: " + t.getClass().getName());
        }
        ((Application) app).registerActivityLifecycleCallbacks(new GateFront());
        ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
        if (cm == null) {
            Log.w(TAG, "private dns watch: no ConnectivityManager");
            return;
        }
        cm.registerDefaultNetworkCallback(new DefaultNet(), new Handler(Looper.getMainLooper()));
    }

    /** The current user, or -1 (read as SURFACE_NONE, the fail-safe) when it cannot be read. */
    private static int currentUser() {
        try {
            return android.app.ActivityManager.getCurrentUser();
        } catch (Throwable t) {
            return -1;
        }
    }

    /** Tell the Gate where the prompt can show now. Main thread. */
    private static void feed() {
        gate.onSurface(PrivateDnsDowngrade.surface(gateResumed, currentUser));
    }

    /**
     * The choice made on a session's dialog, from PrivateDnsChoiceReceiver on the main thread. The Gate refuses a token
     * that is not its open prompt's (an old notification, a second tap after a change of surface). A choice clears the
     * prompt without closing it, so the notification that carried this token is cancelled here.
     */
    static void onChoice(long token, boolean cont) {
        if (gate == null) return; // the watch is not started in this process
        if (cont) gate.onContinue(token); else gate.onStay(token);
        ui.chosen(token);
    }

    /** ACTION_USER_SWITCHED, on the main thread: the user now in front. */
    private static final class UserSwitch extends BroadcastReceiver {
        @Override
        public void onReceive(Context c, Intent i) {
            int to = i.getIntExtra(Intent.EXTRA_USER_HANDLE, -1);
            if (to < 0) return;
            currentUser = to;
            feed();
        }
    }

    /** ACTION_USER_REMOVED, on the main thread: that user's session and its hold are forgotten. */
    private static final class UserRemoved extends BroadcastReceiver {
        @Override
        public void onReceive(Context c, Intent i) {
            int gone = i.getIntExtra(Intent.EXTRA_USER_HANDLE, -1);
            if (gone > 0) gate.onUserRemoved(gone);
        }
    }

    private static final class DefaultNet extends ConnectivityManager.NetworkCallback {
        @Override
        public void onAvailable(Network n) {
            if (!gate.onAvailable(n)) return; // the same default network: nothing changed
            if (gate.keepOff(n)) { // NWP-20261231-04: the session's held Wi-Fi network is back
                Log.i(TAG, "private dns mode kept off: same Wi-Fi, same session");
                return;
            }
            PrivateDnsDowngrade.restoreIfMarked(io); // rule (ii): a new default network
        }

        @Override
        public void onLost(Network n) {
            gate.onLost(n);
            PrivateDnsDowngrade.restoreIfMarked(io); // rule (ii): the network went away
        }

        @Override
        public void onCapabilitiesChanged(Network n, NetworkCapabilities nc) {
            gate.onBroken(n, privateDnsBroken(nc));
        }
    }

    /** "The gate is resumed": a resumed ChooserActivity. */
    private static final class GateFront implements Application.ActivityLifecycleCallbacks {
        @Override
        public void onActivityResumed(Activity a) {
            if (!(a instanceof ChooserActivity)) return;
            front = a;
            gateResumed = true;
            feed();
        }

        @Override
        public void onActivityPaused(Activity a) {
            if (a != front) return;
            front = null;
            gateResumed = false;
            feed(); // closes the dialog with no choice made; the next resume asks again
        }

        @Override
        public void onActivityDestroyed(Activity a) {
            if (a != front) return;
            front = null;
            gateResumed = false;
            feed();
        }

        @Override public void onActivityCreated(Activity a, Bundle b) {}
        @Override public void onActivityStarted(Activity a) {}
        @Override public void onActivityStopped(Activity a) {}
        @Override public void onActivitySaveInstanceState(Activity a, Bundle b) {}
    }

    /**
     * NetworkCapabilities.isPrivateDnsBroken() is hidden; the chooser is platform-signed, so reflection reaches it.
     * A null, a missing method or any failure reads false (logged once): the fail-safe is never to downgrade.
     */
    static boolean privateDnsBroken(NetworkCapabilities nc) {
        if (nc == null) return false;
        try {
            if (brokenMethod == null) brokenMethod = NetworkCapabilities.class.getMethod("isPrivateDnsBroken");
            return Boolean.TRUE.equals(brokenMethod.invoke(nc));
        } catch (Throwable t) {
            if (!brokenLogged) {
                brokenLogged = true;
                Log.w(TAG, "private dns broken signal unreadable: " + t.getClass().getName());
            }
            return false;
        }
    }

    /**
     * The prompt on its surface: the dialog on the resumed gate, or a notification in the roamed user in front. Each
     * button, the dismissal and the notification's tap carry the token the Gate gave this prompt.
     *
     * NWP-20261231-03, evidence for the backlog row "The session's blocked-encrypted-DNS prompt was not shown". After
     * the post line ("private dns prompt -> user N"), the post is checked in that user's NotificationManager at 2 s and
     * at 30 s ("private dns prompt check -> user N at 2 s: present"). Every close of a posted prompt logs its reason
     * ("private dns prompt closed -> user N (new-network)", PrivateDnsDowngrade.CLOSE_*), and so does the close of a gate
     * sheet that is still showing ("... closed -> gate (reason)"). Read together: "present" at both checks and no close
     * line means the post was kept; "absent" with no close line means the system dropped it; a close line names the
     * Gate's (or a choice's) reason, and a close stops the checks. "unreadable" means the read failed, not that the post
     * is gone. "present" says the notification is active, not that anyone saw it. The lines hold fixed words and a user
     * id only: no title, body, channel, network name or profile.
     */
    private static final class PromptUi implements PrivateDnsDowngrade.Ui {
        private final Context app;
        private int postedUid = -1; // the user the notification went to; -1 = none
        private long postedToken;   // the token it carries; 0 = none

        PromptUi(Context app) {
            this.app = app;
        }

        @Override
        public boolean show(long token, int surface) {
            dismiss(PrivateDnsDowngrade.CLOSE_REPLACED); // one prompt at a time
            if (surface == PrivateDnsDowngrade.SURFACE_GATE) return showGate(token);
            if (surface > 0) return postSession(token, surface);
            return false;
        }

        /** The decided prompt on the resumed gate, as a held design A sheet (NWP-20261211-22). */
        private boolean showGate(long token) {
            Activity a = front;
            if (a == null) return false;
            try {
                // Held: a choice is required; a back press must not loop the prompt. Slot 0 is Stay private, slot 1
                // Continue without encryption (PrivateDnsDowngrade.sheet).
                Dialog d = SheetDialog.confirmHeld(a, PrivateDnsDowngrade.sheet(),
                        new Runnable[] { () -> gate.onStay(token), () -> gate.onContinue(token) });
                if (d == null) return false;
                // A sheet button dismisses the sheet first and then runs its choice, and Dialog delivers onDismiss by a
                // message on the main thread, after that tap returns: the choice reaches the Gate before
                // onDismissed, as the plain dialog's buttons did.
                d.setOnDismissListener(x -> gate.onDismissed(token));
                dialog = d;
                return true;
            } catch (Throwable t) {
                dialog = null;
                Log.w(TAG, "private dns prompt: " + t.getClass().getName());
                return false;
            }
        }

        /**
         * The decided title and body as a notification in roamed user uid, posted through that user's context (the
         * ChooserActivity.postBackupNotice shape). Its tap opens PrivateDnsPromptActivity there with this token, through
         * an IMMUTABLE PendingIntent made from that user's context, so no holder can fill in another token. Ongoing: it
         * stays until a choice is made or the Gate closes the prompt.
         */
        private boolean postSession(long token, int uid) {
            try {
                Context uc = app.createContextAsUser(android.os.UserHandle.of(uid), 0);
                NotificationManager nm = uc.getSystemService(NotificationManager.class);
                if (nm == null) return false;
                // The channel's name is the decided title: a channel name shows in Settings, and there are no new words.
                nm.createNotificationChannel(new NotificationChannel(CHANNEL, PrivateDnsDowngrade.TITLE,
                        NotificationManager.IMPORTANCE_HIGH));
                PendingIntent pi = PendingIntent.getActivity(uc, 0,
                        new Intent(uc, PrivateDnsPromptActivity.class)
                                .putExtra(PrivateDnsPromptActivity.EXTRA_TOKEN, token)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                        PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
                Notification n = new Notification.Builder(uc, CHANNEL)
                        .setSmallIcon(R.drawable.ic_nowhere_notif)
                        .setContentTitle(PrivateDnsDowngrade.TITLE)
                        .setContentText(PrivateDnsDowngrade.BODY)
                        .setStyle(new Notification.BigTextStyle().bigText(PrivateDnsDowngrade.BODY))
                        .setContentIntent(pi)
                        .setOngoing(true)
                        .setShowWhen(false)
                        .build();
                nm.notify(NOTIF_ID, n);
                postedUid = uid;
                postedToken = token;
                Log.i(TAG, "private dns prompt -> user " + uid + " (mode " + io.mode() + ")");
                // NWP-20261231-03: notify returns without error when the system drops a post, so look again.
                Handler h = new Handler(Looper.getMainLooper());
                h.postDelayed(() -> checkPosted(uc, uid, token, 2), 2000L);
                h.postDelayed(() -> checkPosted(uc, uid, token, 30), 30000L);
                return true;
            } catch (Throwable t) {
                Log.w(TAG, "private dns prompt -> user " + uid + ": " + t.getClass().getName());
                return false;
            }
        }

        /**
         * NWP-20261231-03: the post with this token in user uid, atSeconds after it, is still in that user's
         * NotificationManager, or not. Nothing when the prompt was closed or replaced since (its close line said why).
         * The count is read through uc, the post's own context; the channel is not read: a cross-user channel read
         * resolves in user uid while the post used the chooser's own uid, so it would say absent for a channel that works.
         */
        private void checkPosted(Context uc, int uid, long token, int atSeconds) {
            if (postedUid != uid || postedToken != token) return; // closed since: the close line said why
            int n = 0;
            try {
                NotificationManager nm = uc.getSystemService(NotificationManager.class);
                for (android.service.notification.StatusBarNotification s : nm.getActiveNotifications()) {
                    if (s.getId() == NOTIF_ID) n++;
                }
            } catch (Throwable t) {
                n = -1;
            }
            Log.i(TAG, "private dns prompt check -> user " + uid + " at " + atSeconds + " s: "
                    + PrivateDnsDowngrade.presence(n));
        }

        /** A choice came back with this token: cancel the notification only when it carries this token. */
        void chosen(long token) {
            if (token == 0 || token != postedToken) return;
            cancelSession(PrivateDnsDowngrade.CLOSE_CHOICE);
        }

        @Override
        public void dismiss(String reason) {
            cancelSession(reason);
            Dialog d = dialog;
            dialog = null;
            // A sheet button dismisses the sheet before its choice reaches the Gate, so the field can still hold a sheet
            // that is gone: only a sheet still showing is closed (and logged) here.
            if (d == null || !d.isShowing()) return;
            Log.i(TAG, "private dns prompt closed -> gate (" + reason + ")");
            try {
                d.dismiss();
            } catch (Throwable ignored) {
            }
        }

        /** Cancel the notification in the user it was posted to, if any, and log why. Never throws. */
        private void cancelSession(String reason) {
            int uid = postedUid;
            postedUid = -1;
            postedToken = 0;
            if (uid <= 0) return;
            try {
                Context uc = app.createContextAsUser(android.os.UserHandle.of(uid), 0);
                NotificationManager nm = uc.getSystemService(NotificationManager.class);
                if (nm == null) {
                    Log.w(TAG, "private dns prompt cancel, user " + uid + " (" + reason + "): no NotificationManager");
                    return;
                }
                nm.cancel(NOTIF_ID);
                Log.i(TAG, "private dns prompt closed -> user " + uid + " (" + reason + ")");
            } catch (Throwable t) {
                Log.w(TAG, "private dns prompt cancel, user " + uid + " (" + reason + "): " + t.getClass().getName());
            }
        }
    }

    /**
     * The real Io: Settings.Global (the chooser holds WRITE_SECURE_SETTINGS), the user-0 marker file, and a Wi-Fi
     * network's name (RAM only, never logged).
     */
    private static final class SettingsIo implements PrivateDnsDowngrade.Io {
        private final Context app;
        private final ContentResolver cr;
        private final java.io.File marker;

        SettingsIo(Context app) {
            this.app = app;
            cr = app.getContentResolver();
            marker = new java.io.File(app.getFilesDir(), "dns-downgraded");
        }

        /**
         * NWP-20261231-04: the raw name of this network when it is Wi-Fi, read as ChooserActivity.readConnectedSsid
         * reads it (the connected network id in the device owner's configured-network list: getSSID needs the location
         * grant). Null when it is not Wi-Fi or on any failure. No log line here, so none can carry a name.
         */
        @Override
        public String wifiName(Object n) {
            try {
                ConnectivityManager cm = app.getSystemService(ConnectivityManager.class);
                NetworkCapabilities nc = cm == null ? null : cm.getNetworkCapabilities((Network) n);
                if (nc == null || !nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return null;
                android.net.wifi.WifiManager wm = app.getSystemService(android.net.wifi.WifiManager.class);
                android.net.wifi.WifiInfo info = wm == null ? null : wm.getConnectionInfo();
                int id = info == null ? -1 : info.getNetworkId();
                if (id == -1) return null;
                java.util.List<android.net.wifi.WifiConfiguration> cfgs = wm.getConfiguredNetworks();
                if (cfgs == null) return null;
                for (android.net.wifi.WifiConfiguration c : cfgs) {
                    if (c.networkId == id) return c.SSID;
                }
                return null;
            } catch (Throwable t) {
                return null;
            }
        }

        @Override
        public String mode() {
            try {
                return Settings.Global.getString(cr, SETTING);
            } catch (Throwable t) {
                return null;
            }
        }

        @Override
        public boolean setMode(String m) {
            try {
                boolean ok = Settings.Global.putString(cr, SETTING, m);
                Log.i(TAG, "private dns mode -> " + m + (ok ? "" : " (NOT written)"));
                return ok;
            } catch (Throwable t) {
                Log.w(TAG, "private dns mode -> " + m + " failed: " + t.getClass().getName());
                return false;
            }
        }

        @Override
        public String specifier() {
            try {
                return Settings.Global.getString(cr, SETTING_HOST);
            } catch (Throwable t) {
                return null;
            }
        }

        @Override
        public boolean setSpecifier(String h) {
            try {
                boolean ok = Settings.Global.putString(cr, SETTING_HOST, h);
                Log.i(TAG, "private dns host -> " + h + (ok ? "" : " (NOT written)"));
                return ok;
            } catch (Throwable t) {
                Log.w(TAG, "private dns host -> " + h + " failed: " + t.getClass().getName());
                return false;
            }
        }

        @Override
        public boolean marked() {
            return marker.exists();
        }

        @Override
        public boolean mark() {
            try {
                return marker.createNewFile() || marker.exists();
            } catch (Throwable t) {
                return false;
            }
        }

        @Override
        public boolean unmark() {
            try {
                return marker.delete() || !marker.exists();
            } catch (Throwable t) {
                return false;
            }
        }
    }
}
