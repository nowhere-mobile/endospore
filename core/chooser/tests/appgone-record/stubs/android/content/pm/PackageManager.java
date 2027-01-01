package android.content.pm;

import java.util.HashSet;
import java.util.Set;

/** Test stub (NWP-20270107-21): an installed package answers every lookup, an archived one only MATCH_ARCHIVED_PACKAGES,
 *  another user's copy only MATCH_ANY_USER. With {@link #failing} every lookup throws, as a dead binder does. */
public class PackageManager {
    public static class NameNotFoundException extends Exception {}
    public static final int MATCH_UNINSTALLED_PACKAGES = 0x00002000;
    public static final int MATCH_ANY_USER = 0x00400000;
    public static final long MATCH_ARCHIVED_PACKAGES = 1L << 32;

    public static final class ApplicationInfoFlags {
        final long value;
        private ApplicationInfoFlags(long value) { this.value = value; }
        public static ApplicationInfoFlags of(long value) { return new ApplicationInfoFlags(value); }
    }

    public final Set<String> installed = new HashSet<>();
    public final Set<String> archived = new HashSet<>();
    public final Set<String> otherUser = new HashSet<>();
    public boolean failing;

    public ApplicationInfo getApplicationInfo(String p, int flags) throws NameNotFoundException {
        return getApplicationInfo(p, ApplicationInfoFlags.of(flags));
    }

    public ApplicationInfo getApplicationInfo(String p, ApplicationInfoFlags flags) throws NameNotFoundException {
        if (failing) throw new RuntimeException("dead binder");
        if (installed.contains(p)
                || ((flags.value & MATCH_ARCHIVED_PACKAGES) != 0 && archived.contains(p))
                || ((flags.value & MATCH_ANY_USER) != 0 && otherUser.contains(p))) return new ApplicationInfo();
        throw new NameNotFoundException();
    }
}
