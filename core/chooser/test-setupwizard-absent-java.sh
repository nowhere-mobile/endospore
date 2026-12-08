#!/usr/bin/env bash
# test-setupwizard-absent-java.sh [<ChooserActivity.java>] [--mutate] -- the roamed user's setup-wizard disable, run under
# javac with a stub PackageManager (NWP-20261218-22).
#
# WHY THIS IS COMMITTED. prepRoamedUser disabled org.lineageos.setupwizard for the roamed user on every edition, and on
# GrapheneOS (Endospore), where that package does not exist, it logged "disable setupwizard" with a stack at every sign-in.
# ChooserActivity.disableSetupWizardIfPresent now asks the user's PackageManager first. This suite copies that method out
# of ChooserActivity.java UNCHANGED into a harness and runs it against a stub PackageManager and a stub Log:
#   A1 absent package: the query names org.lineageos.setupwizard with MATCH_UNINSTALLED_PACKAGES; no disable; no log line.
#   A2 present package: one disable, of org.lineageos.setupwizard, COMPONENT_ENABLED_STATE_DISABLED_USER, flags 0; no log.
#   A3 the query fails another way: no disable; one fixed warning, without a Throwable.
#   A4 the disable fails: one disable call; one fixed warning, without a Throwable.
#   A5 (source) prepRoamedUser passes the roamed user's PackageManager to the method, logs a context failure without a
#      stack, and no other line of ChooserActivity.java disables the package.
# What it does NOT prove: Android's package visibility for a secondary user, or a device sign-in (the merger reads one
# lynx sign-in's logcat for that).
#
# ⚠ IT FAILS WHEN THERE IS NO JAVAC, IT NEVER SKIPS (exit 2), like the other javac suites.
#
#   bash test-setupwizard-absent-java.sh            # the cases
#   bash test-setupwizard-absent-java.sh --mutate   # ... plus broken copies that must each FAIL a named assertion
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CA="$HERE/src/com/nowhere/chooser/ChooserActivity.java"
MUTATE=no
for a in "$@"; do case "$a" in --mutate) MUTATE=yes ;; *) CA="$a" ;; esac; done
HOST_JDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin

# One root for everything this suite creates (the harness, the classes, every mutant copy); one trap.
W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT
export TMPDIR="$W"

if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$HOST_JDK/javac" ] && [ -x "$HOST_JDK/java" ]; then
  JAVAC="$HOST_JDK/javac"; JAVA="$HOST_JDK/java"
else
  echo "FAIL: no javac -- not on PATH and not at $HOST_JDK. This suite did NOT run and does not skip: install a JDK or" \
       "run it on the build VM." >&2
  exit 2
fi
"$JAVAC" -version || { echo "FAIL: $JAVAC does not run" >&2; exit 2; }
[ -f "$CA" ] || { echo "FAIL: missing $CA" >&2; exit 2; }

# The stubs: only the members the method touches, with Android's constant values.
STUB="$W/stub"
mkdir -p "$STUB/android/content/pm" "$STUB/android/util"
cat > "$STUB/android/content/pm/ApplicationInfo.java" <<'EOF'
package android.content.pm;
public class ApplicationInfo {}
EOF
cat > "$STUB/android/content/pm/PackageManager.java" <<'EOF'
package android.content.pm;
public class PackageManager {
    public static final int MATCH_UNINSTALLED_PACKAGES = 0x00002000;
    public static final int COMPONENT_ENABLED_STATE_DEFAULT = 0;
    public static final int COMPONENT_ENABLED_STATE_DISABLED = 2;
    public static final int COMPONENT_ENABLED_STATE_DISABLED_USER = 3;
    public static class NameNotFoundException extends Exception {
        public NameNotFoundException(String m) { super(m); }
    }
    public ApplicationInfo getApplicationInfo(String pkg, int flags) throws NameNotFoundException {
        throw new UnsupportedOperationException("stub");
    }
    public void setApplicationEnabledSetting(String pkg, int state, int flags) {
        throw new UnsupportedOperationException("stub");
    }
}
EOF
cat > "$STUB/android/util/Log.java" <<'EOF'
package android.util;
public final class Log {
    public static final java.util.List<String> lines = new java.util.ArrayList<>();
    public static int stacks = 0;
    public static int w(String tag, String msg) { lines.add(tag + ": " + msg); return 0; }
    public static int w(String tag, String msg, Throwable t) { lines.add(tag + ": " + msg); stacks++; return 0; }
    public static int w(String tag, Throwable t) { lines.add(tag + ": <throwable>"); stacks++; return 0; }
}
EOF

# extract <ChooserActivity.java> -> the method, verbatim, from its signature to its closing brace at 4 spaces.
extract() {
  perl -0ne 'print $1 if /(\n    static void disableSetupWizardIfPresent\(android\.content\.pm\.PackageManager pm\) \{\n.*?\n    \}\n)/s' "$1"
}

# cases <ChooserActivity.java> -> 0 pass, 1 an assertion failed (prints "--- FAIL <id>"), 3 no harness or no compile.
cases() {
  local ca="$1" d body rc=0 fn line
  d=$(mktemp -d -p "$W")
  body=$(extract "$ca")
  if [ -z "$body" ]; then
    echo "--- FAIL A1..A4: disableSetupWizardIfPresent(android.content.pm.PackageManager pm) is not in $ca"
    rc=1
  else
    {
      echo 'public class SetupWizardCases {'
      printf '%s\n' "$body"
      cat <<'EOF'
    static final String PKG = "org.lineageos.setupwizard";
    static int fails = 0;
    static void check(String id, boolean ok, String what) {
        if (!ok) { fails++; System.out.println("--- FAIL " + id + ": " + what); }
    }
    static class Pm extends android.content.pm.PackageManager {
        final String mode; String qPkg; int qFlags = -1; int sets = 0; String sPkg; int sState = -1; int sFlags = -1;
        Pm(String mode) { this.mode = mode; }
        @Override public android.content.pm.ApplicationInfo getApplicationInfo(String pkg, int flags)
                throws NameNotFoundException {
            qPkg = pkg; qFlags = flags;
            if (mode.equals("absent")) throw new NameNotFoundException(pkg);
            if (mode.equals("queryfails")) throw new SecurityException("stub: no cross-user query");
            return new android.content.pm.ApplicationInfo();
        }
        @Override public void setApplicationEnabledSetting(String pkg, int state, int flags) {
            sets++; sPkg = pkg; sState = state; sFlags = flags;
            if (mode.equals("setfails")) throw new IllegalArgumentException("stub: Unknown package " + pkg);
        }
    }
    static Pm run(String mode) {
        android.util.Log.lines.clear(); android.util.Log.stacks = 0;
        Pm pm = new Pm(mode);
        disableSetupWizardIfPresent(pm);
        return pm;
    }
    public static void main(String[] a) {
        Pm p = run("absent");
        check("A1", PKG.equals(p.qPkg), "the absent case queried " + p.qPkg + ", want " + PKG);
        check("A1", p.qFlags == android.content.pm.PackageManager.MATCH_UNINSTALLED_PACKAGES,
                "the query flags are " + p.qFlags + ", want MATCH_UNINSTALLED_PACKAGES");
        check("A1", p.sets == 0, "an absent package was disabled " + p.sets + " time(s)");
        check("A1", android.util.Log.lines.isEmpty(), "an absent package logged " + android.util.Log.lines);

        p = run("present");
        check("A2", p.sets == 1, "a present package was disabled " + p.sets + " time(s), want 1");
        check("A2", PKG.equals(p.sPkg), "the disable named " + p.sPkg + ", want " + PKG);
        check("A2", p.sState == android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED_USER,
                "the disable state is " + p.sState + ", want COMPONENT_ENABLED_STATE_DISABLED_USER");
        check("A2", p.sFlags == 0, "the disable flags are " + p.sFlags + ", want 0");
        check("A2", android.util.Log.lines.isEmpty(), "a present package logged " + android.util.Log.lines);

        p = run("queryfails");
        check("A3", p.sets == 0, "a failed query still disabled " + p.sets + " time(s)");
        check("A3", android.util.Log.lines.size() == 1
                && android.util.Log.lines.get(0).equals("NowhereChooser: disable setupwizard failed"),
                "a failed query logged " + android.util.Log.lines + ", want one fixed warning");
        check("A3", android.util.Log.stacks == 0, "a failed query logged a stack");

        p = run("setfails");
        check("A4", p.sets == 1, "the disable ran " + p.sets + " time(s), want 1");
        check("A4", android.util.Log.lines.size() == 1
                && android.util.Log.lines.get(0).equals("NowhereChooser: disable setupwizard failed"),
                "a failed disable logged " + android.util.Log.lines + ", want one fixed warning");
        check("A4", android.util.Log.stacks == 0, "a failed disable logged a stack");

        if (fails == 0) System.out.println("ok A1 A2 A3 A4");
        System.exit(fails == 0 ? 0 : 1);
    }
}
EOF
    } > "$d/SetupWizardCases.java"
    mkdir -p "$d/classes"
    if ! "$JAVAC" -J-Djava.io.tmpdir="$W" -nowarn -d "$d/classes" "$STUB"/android/content/pm/*.java \
         "$STUB"/android/util/Log.java "$d/SetupWizardCases.java" >"$d/javac.out" 2>&1; then
      cat "$d/javac.out"; rm -rf "$d"; echo "BROKEN: the harness did not compile"; return 3
    fi
    "$JAVA" -Djava.io.tmpdir="$W" -cp "$d/classes" SetupWizardCases || rc=1
  fi

  # A5: the caller, read as source. prepRoamedUser's body is from its signature to the next method at 4 spaces.
  fn=$(perl -0ne 'print $1 if /(\n    private void prepRoamedUser\(int uid\) \{\n.*?\n    \}\n)/s' "$ca")
  if [[ "$fn" != *'userPm = createContextAsUser(android.os.UserHandle.of(uid), 0).getPackageManager();'* ]]; then
    echo "--- FAIL A5: prepRoamedUser does not take the roamed user's PackageManager"; rc=1
  fi
  if [[ "$fn" != *'disableSetupWizardIfPresent(userPm);'* ]]; then
    echo "--- FAIL A5: prepRoamedUser does not call disableSetupWizardIfPresent(userPm)"; rc=1
  fi
  if [[ "$fn" != *'android.util.Log.w("NowhereChooser", "disable setupwizard failed: no user context");'* ]]; then
    echo "--- FAIL A5: prepRoamedUser does not log a context failure as one fixed line"; rc=1
  fi
  if [[ "$fn" == *'"disable setupwizard", t)'* || "$fn" == *'"disable setupwizard failed", t)'* ]]; then
    echo "--- FAIL A5: prepRoamedUser logs a setupwizard failure with its stack"; rc=1
  fi
  line=$(grep -c 'setApplicationEnabledSetting(pkg,\|setApplicationEnabledSetting("org.lineageos.setupwizard"' "$ca")
  if [ "$line" != 1 ] || [ -z "$body" ] || [[ "$body" != *'setApplicationEnabledSetting(pkg,'* ]]; then
    echo "--- FAIL A5: the setupwizard disable is not exactly one call, inside disableSetupWizardIfPresent ($line found)"
    rc=1
  fi
  [ "$rc" -eq 0 ] && echo "ok A5"
  rm -rf "$d"
  return "$rc"
}

echo "== $CA"
cases "$CA"; rc=$?
if [ "$rc" -ne 0 ]; then echo "FAILED (rc=$rc)"; [ "$rc" -eq 1 ] && exit 1 || exit 2; fi
[ "$MUTATE" = yes ] || exit 0

command -v perl >/dev/null 2>&1 || { echo "FAIL: --mutate needs perl, and there is none -- refusing to report" >&2; exit 1; }
echo "== mutations (each must be CONVICTED by its named assertion; one that does not apply or compile is a failure)"
mut() { # mut <label> <assertion id that must convict> <perl-expr>
  local d m rc o; d=$(mktemp -d -p "$W"); m="$d/ChooserActivity.java"
  if ! perl -0pe "$3" "$CA" > "$m"; then echo "  ERROR     $1 -- perl failed on the mutation"; rm -rf "$d"; return 1; fi
  if [ ! -s "$m" ]; then echo "  ERROR     $1 -- the mutant is empty"; rm -rf "$d"; return 1; fi
  if cmp -s "$CA" "$m"; then echo "  INERT     $1 -- the mutation changed nothing"; rm -rf "$d"; return 1; fi
  o=$(cases "$m" 2>&1); rc=$?
  rm -rf "$d"
  case "$rc" in
    1) if [[ "$o" == *"--- FAIL $2"* ]]; then echo "  convicted $1 (by $2)"; return 0
       else echo "  BROKEN    $1 -- failed, but not by $2:"; printf '%s\n' "$o" | sed 's/^/      /'; return 1; fi ;;
    0) echo "  SURVIVED  $1"; return 1 ;;
    *) echo "  BROKEN    $1 -- the mutant did not compile or run (rc=$rc)"; printf '%s\n' "$o" | sed 's/^/      /'
       return 1 ;;
  esac
}
fails=0
mut "M1 the existence check removed" A1 \
  's/(static void disableSetupWizardIfPresent\(.*?)\n {12}try \{\n {16}pm\.getApplicationInfo\([^\n]*\n {12}\} catch \(android\.content\.pm\.PackageManager\.NameNotFoundException absent\) \{\n {16}return;[^\n]*\n {12}\}\n/$1\n/s' \
  || fails=$((fails+1))
mut "M2 the existence check inverted (absent disables, present returns)" A1 \
  's/(catch \(android\.content\.pm\.PackageManager\.NameNotFoundException absent\) \{\n {16})return;([^\n]*\n {12}\}\n)( {12}pm\.setApplicationEnabledSetting\(pkg,\n[^\n]*\n)/$1$3                return;\n            }\n            return;\n/s' \
  || fails=$((fails+1))
mut "M3 a log line on the absent path" A1 \
  's/(NameNotFoundException absent\) \{\n {16})return;/${1}android.util.Log.w("NowhereChooser", "setupwizard absent"); return;/' \
  || fails=$((fails+1))
mut "M4 the helper logs its failure with the stack" A3 \
  's/android\.util\.Log\.w\("NowhereChooser", "disable setupwizard failed"\);/android.util.Log.w("NowhereChooser", "disable setupwizard failed", t);/' \
  || fails=$((fails+1))
mut "M5 the disable state DISABLED, not DISABLED_USER" A2 \
  's/(pm\.setApplicationEnabledSetting\(pkg,\n {20}android\.content\.pm\.PackageManager\.)COMPONENT_ENABLED_STATE_DISABLED_USER/${1}COMPONENT_ENABLED_STATE_DISABLED/' \
  || fails=$((fails+1))
mut "M6 the caller no longer calls the helper" A5 \
  's/\n {8}disableSetupWizardIfPresent\(userPm\);\n/\n/' \
  || fails=$((fails+1))
[ "$fails" -eq 0 ] && echo "== all mutations convicted" || { echo "== $fails mutation(s) not convicted"; exit 1; }
