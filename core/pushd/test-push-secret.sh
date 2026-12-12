#!/usr/bin/env bash
# test-push-secret.sh [--mutate] -- NWP-20261115-02: NowherePush keeps the push stream secret and presents it (dn-1102 #5).
# The gateway (nowhere-cloud NWC-20261114-01) answers /push/register with {"endpoint","token","secret"}, takes the secret
# in the POST /push/stream body as "secrets":{"<token>":"<secret>"} and in the /push/unregister body as "secret", and
# refuses a presented wrong or empty secret. From GATEWAY_PUSH_SECRETLESS_UNTIL (NWC-20261114-09) a token sent without its
# secret is announced gone. So the phone keeps each registration's secret in registrations.json and presents it.
#
# Lifts PushService's static helpers VERBATIM (by signature) into a harness and runs them under a real JVM: Reg (both
# constructors), parseRegister, jsonString, streamBody, unregisterBody, regFromJson and regToJson (harness A); and
# handleRegister with stubs (harness B; since NWP-20261227-12 with the real Reg and the members named below). The org.json
# stand-in declares Android's checked JSONException on JSONObject(String), getString and put, so a helper that drops its
# throws clause does not compile here (exit 3), as on the build host.
#
# Cases: (a) parseRegister with a secret, without one, with "" (null), and with no token (null); (b) streamBody's exact
# bytes: no secret, mixed, escaping in a token and a secret, and never an empty value; (c) unregisterBody's exact bytes,
# with and without a secret; (d) regToJson -> toString -> JSONObject -> regFromJson keeps the secret, and a legacy object
# (no "secret") or "" loads null; (e) regToJson of a secret-less Reg has no "secret" key; (f) handleRegister keeps the
# secret gatewayRegister returned (its `new Reg(` passes ep[2]).
# On NWP-20261115-02's base harness A printed EXTRACTION FAILED (no parseRegister and the other new helpers) and harness B
# compiled and FAILed (f) on its assertion (the secret is null): exit 2. test-push-stream.sh covers streamLoop and the re-mint (S4).
#
# NWP-20261227-12 (the call relay's one address per profile): every phone of a profile streams on one gateway registration.
# The relay app's REGISTER may carry com.nowhere.push.extra.SHARED (THE BLOB, nr1|<gateway token>|<stream secret>|<endpoint>,
# to adopt) or com.nowhere.push.extra.EXPORT (mint one and hand its blob back in NEW_ENDPOINT); a shared registration is
# dropped on this phone only, never at the gateway. Harness A also lifts blobTokenOk, blobEndpointOk, sharedBlob,
# parseSharedBlob and the BLOB_ constants; harness B now lifts the real Reg, those helpers, handleRegister, handleUnregister,
# remint and broadcastNewEndpoint, with an Intent stand-in that records the package and every extra; harness C compiles the
# whole DistributorReceiver.java against stand-ins (a PendingIntent with a chosen creator, a recording PushService).
# Cases: (x1) the registrations.json round trip keeps shared true and false, and a legacy object reads false; (x2) the blob
# round trip, and a '|' in the endpoint, an empty or 65-char token, a missing field and a wrong prefix refused; (x3) SHARED
# stores the registration shared, mints nothing and broadcasts the endpoint with SHARED, and a malformed one changes nothing;
# (x4) EXPORT mints once and NEW_ENDPOINT carries the minted registration's blob; (x5) SHARED replacing this phone's own
# unshared registration drops that one at the gateway once; (x6) unregistering a shared registration never calls the
# gateway, an unshared one calls it once; (x7) the receiver ignores both extras for another creator and for an intent with no
# PendingIntent whose EXTRA_APPLICATION says com.nowhere.relay, and refuses both extras together; (x8) a gone re-mint of a
# shared registration keeps it shared and hands the relay app the new blob, and (x8c-e) one whose answer the blob cannot
# carry (no secret, a bad token, a '|' in the endpoint) keeps the old registration and drops the new mint at the gateway; (x9) no log line holds a token, a secret or a blob.
# On origin/main harnesses A and B print EXTRACTION FAILED (no BLOB_ constants, no sharedBlob or parseSharedBlob) and harness C
# compiles and FAILs (x7a), (x7b) and (x7f) on its assertions (the receiver passes neither extra): exit 2.
#
# Needs a JDK and FAILS (exit 2) without one: javac/java from PATH, then the build VM's prebuilt JDK 21.
#   bash test-push-secret.sh            # the cases
#   bash test-push-secret.sh --mutate   # ... plus mutants S1-S3 and S5-S19 that must each be CONVICTED by a FAIL
# PUSH_SERVICE_SRC overrides the PushService.java under test (DistributorReceiver.java is read from its directory).
# Exit: 0 pass, 1 a case failed, 2 cannot run (no JDK, EXTRACTION FAILED), 3 a harness does not compile.
set -uo pipefail
MUTATE=no; for a in "$@"; do [ "$a" = --mutate ] && MUTATE=yes; done
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SRC=${PUSH_SERVICE_SRC:-$ROOT/core/pushd/src/com/nowhere/push/PushService.java}
RSRC=$(dirname "$SRC")/DistributorReceiver.java
VMJDK=/mnt/build/lineage/prebuilts/jdk/jdk21/linux-x86/bin
if command -v javac >/dev/null 2>&1 && command -v java >/dev/null 2>&1; then
  JAVAC=$(command -v javac); JAVA=$(command -v java)
elif [ -x "$VMJDK/javac" ] && [ -x "$VMJDK/java" ]; then
  JAVAC=$VMJDK/javac; JAVA=$VMJDK/java
else
  echo "test-push-secret: FAIL -- no javac/java on PATH or in $VMJDK; this suite did NOT run" >&2
  exit 2
fi
"$JAVAC" -J-XX:-UsePerfData -version 2>&1 | sed 's/^/using /'

W=$(mktemp -d) || exit 2
trap 'rm -rf "$W"' EXIT

lift(){ # lift <signature prefix> <file>: from the signature line to the first 4-space-indented closing brace
  awk -v sig="$1" 'index($0,sig)==1{p=1} p{print} p&&$0=="    }"{exit}' "$2"
}

# stubs <dir>: android.util.Log (records every message) and the org.json stand-in with Android's checked exceptions
stubs(){
  local d=$1
  mkdir -p "$d/android/util" "$d/org/json"
  cat >"$d/android/util/Log.java" <<'J'
package android.util;
public final class Log {
    public static final java.util.List<String> msgs = java.util.Collections.synchronizedList(new java.util.ArrayList<>());
    public static int w(String t, String m, Throwable e) { msgs.add(t + ": " + m + " (" + e + ")"); return 0; }
    public static int w(String t, String m) { msgs.add(t + ": " + m); return 0; }
    public static int i(String t, String m) { msgs.add(t + ": " + m); return 0; }
}
J
  cat >"$d/org/json/JSONException.java" <<'J'
package org.json;
public class JSONException extends Exception { public JSONException(String m) { super(m); } }
J
  cat >"$d/org/json/JSONObject.java" <<'J'
package org.json;
import java.util.*;
/** Stand-in: a flat object of string and boolean fields. The checked exceptions mirror Android's org.json. */
public class JSONObject {
    private final Map<String, Object> m = new LinkedHashMap<>();
    public JSONObject() { }
    public JSONObject(String s) throws JSONException {
        int[] i = {0};
        ws(s, i);
        if (i[0] >= s.length() || s.charAt(i[0]) != '{') throw new JSONException("not an object");
        i[0]++; ws(s, i);
        if (i[0] < s.length() && s.charAt(i[0]) == '}') return;
        while (true) {
            ws(s, i); String k = str(s, i); ws(s, i);
            if (i[0] >= s.length() || s.charAt(i[0]) != ':') throw new JSONException("no colon");
            i[0]++; ws(s, i);
            m.put(k, val(s, i)); ws(s, i);
            if (i[0] >= s.length()) throw new JSONException("unterminated");
            char c = s.charAt(i[0]++);
            if (c == '}') return;
            if (c != ',') throw new JSONException("bad separator");
        }
    }
    private static void ws(String s, int[] i) { while (i[0] < s.length() && Character.isWhitespace(s.charAt(i[0]))) i[0]++; }
    private static Object val(String s, int[] i) throws JSONException {
        if (s.startsWith("true", i[0])) { i[0] += 4; return Boolean.TRUE; }
        if (s.startsWith("false", i[0])) { i[0] += 5; return Boolean.FALSE; }
        return str(s, i);
    }
    private static String str(String s, int[] i) throws JSONException {
        if (i[0] >= s.length() || s.charAt(i[0]) != '"') throw new JSONException("not a string");
        StringBuilder b = new StringBuilder();
        for (i[0]++; i[0] < s.length(); i[0]++) {
            char c = s.charAt(i[0]);
            if (c == '"') { i[0]++; return b.toString(); }
            if (c == '\\') {
                char e = s.charAt(++i[0]);
                if (e == 'u') { b.append((char) Integer.parseInt(s.substring(i[0] + 1, i[0] + 5), 16)); i[0] += 4; }
                else b.append(e);
            } else b.append(c);
        }
        throw new JSONException("unterminated string");
    }
    public String getString(String k) throws JSONException {
        Object v = m.get(k);
        if (v == null) throw new JSONException("no value for " + k);
        return String.valueOf(v);
    }
    public JSONObject put(String k, boolean v) throws JSONException {
        if (k == null) throw new JSONException("null key");
        m.put(k, v);
        return this;
    }
    public boolean optBoolean(String k, boolean d) {
        Object v = m.get(k);
        if (v instanceof Boolean) return (Boolean) v;
        if ("true".equals(v)) return true;
        if ("false".equals(v)) return false;
        return d;
    }
    public Object opt(String k) { return m.get(k); }
    public JSONObject put(String k, String v) throws JSONException {
        if (k == null) throw new JSONException("null key");
        m.put(k, v);
        return this;
    }
    public String optString(String k, String d) { Object v = m.get(k); return v == null ? d : String.valueOf(v); }
    public boolean has(String k) { return m.containsKey(k); }
    private static void q(StringBuilder b, String s) {
        b.append('"');
        for (char c : s.toCharArray()) {
            if (c == '"' || c == '\\') b.append('\\').append(c);
            else if (c < 0x20) b.append(String.format("\\u%04x", (int) c));
            else b.append(c);
        }
        b.append('"');
    }
    @Override public String toString() {
        StringBuilder b = new StringBuilder("{");
        for (Map.Entry<String, Object> e : m.entrySet()) {
            if (b.length() > 1) b.append(',');
            q(b, e.getKey()); b.append(':');
            if (e.getValue() instanceof Boolean) b.append(e.getValue()); else q(b, (String) e.getValue());
        }
        return b.append('}').toString();
    }
}
J
}

# content_stubs <dir>: android.content.Intent (records action, package and every extra), Context and BroadcastReceiver,
# android.app.PendingIntent (a chosen creator package) and android.os.Parcelable
content_stubs(){
  local d=$1
  mkdir -p "$d/android/content" "$d/android/app" "$d/android/os"
  cat >"$d/android/os/Parcelable.java" <<'J'
package android.os;
public interface Parcelable { }
J
  cat >"$d/android/app/PendingIntent.java" <<'J'
package android.app;
public final class PendingIntent implements android.os.Parcelable {
    private final String creator;
    public PendingIntent(String creator) { this.creator = creator; }
    public String getCreatorPackage() { return creator; }
}
J
  cat >"$d/android/content/Intent.java" <<'J'
package android.content;
import java.util.*;
public class Intent {
    public static final int FLAG_INCLUDE_STOPPED_PACKAGES = 32;
    private final String action;
    private String pkg;
    private int flags;
    public final Map<String, Object> extras = new LinkedHashMap<>();
    public Intent(String action) { this.action = action; }
    public String getAction() { return action; }
    public Intent setPackage(String p) { pkg = p; return this; }
    public String getPackage() { return pkg; }
    public Intent addFlags(int f) { flags |= f; return this; }
    public int getFlags() { return flags; }
    public Intent putExtra(String k, String v) { extras.put(k, v); return this; }
    public Intent putExtra(String k, boolean v) { extras.put(k, v); return this; }
    public Intent putExtra(String k, android.os.Parcelable v) { extras.put(k, v); return this; }
    public String getStringExtra(String k) { Object v = extras.get(k); return v instanceof String ? (String) v : null; }
    public boolean getBooleanExtra(String k, boolean d) { Object v = extras.get(k); return v instanceof Boolean ? (Boolean) v : d; }
    @SuppressWarnings("unchecked")
    public <T> T getParcelableExtra(String k) { return (T) extras.get(k); }
}
J
  cat >"$d/android/content/Context.java" <<'J'
package android.content;
import java.util.*;
public class Context {
    public final List<Intent> broadcasts = new ArrayList<>();
    public void sendBroadcast(Intent i) { broadcasts.add(i); }
}
J
  cat >"$d/android/content/BroadcastReceiver.java" <<'J'
package android.content;
public abstract class BroadcastReceiver {
    public abstract void onReceive(Context ctx, Intent intent);
}
J
}

# harness_a <dir> <lifted.txt>: the static helpers, (a)-(e), (x1) and (x2)
harness_a(){
  local d=$1 body=$2
  {
    cat <<'J'
import java.nio.charset.StandardCharsets;
import java.util.*;
import org.json.JSONException;
import org.json.JSONObject;

final class Svc {
J
    cat "$body"
    echo "}"
    cat <<'J'
public final class HarnessA {
    static int pass, fail;
    static void check(String name, boolean ok, String why) {
        if (ok) { pass++; System.out.println("  ok    " + name); } else { fail++; System.out.println("  FAIL  " + name + " -- " + why); }
    }
    static String s(byte[] b) { return new String(b, StandardCharsets.UTF_8); }
    static String body(List<String> tokens, Svc.Reg... regs) {
        Map<String, Svc.Reg> byGw = new LinkedHashMap<>();
        for (Svc.Reg r : regs) byGw.put(r.gatewayToken, r);
        return s(Svc.streamBody(tokens, byGw));
    }
    static String show(String[] a) { return a == null ? "null" : Arrays.toString(a); }
    public static void main(String[] args) throws Exception {
        { // (a) parseRegister
            String[] r1 = Svc.parseRegister("{\"endpoint\":\"https://gw/ep-a\",\"token\":\"gwtok-a\",\"secret\":\"sec-a-7q\"}");
            check("(a1) an answer with a secret -> [endpoint, token, secret]",
                  r1 != null && r1.length == 3 && "https://gw/ep-a".equals(r1[0]) && "gwtok-a".equals(r1[1]) && "sec-a-7q".equals(r1[2]), "got " + show(r1));
            String[] r2 = Svc.parseRegister("{\"endpoint\":\"https://gw/ep-a\",\"token\":\"gwtok-a\"}");
            check("(a2) an older gateway's answer (no secret) -> secret null",
                  r2 != null && r2.length == 3 && "gwtok-a".equals(r2[1]) && r2[2] == null, "got " + show(r2));
            String[] r3 = Svc.parseRegister("{\"endpoint\":\"https://gw/ep-a\",\"token\":\"gwtok-a\",\"secret\":\"\"}");
            check("(a3) an empty secret -> null, never \"\"", r3 != null && r3.length == 3 && r3[2] == null, "got " + show(r3));
            String[] r4 = Svc.parseRegister("{\"endpoint\":\"https://gw/ep-a\",\"secret\":\"sec-a-7q\"}");
            check("(a4) no token -> null", r4 == null, "got " + show(r4));
        }
        { // (b) streamBody's exact bytes
            Svc.Reg a = new Svc.Reg("p", "t", "a", "e"), b = new Svc.Reg("p", "t2", "b", "e2");
            String none = body(Arrays.asList("a", "b"), a, b);
            check("(b1) no secret: exactly the tokens-only body", none.equals("{\"tokens\":[\"a\",\"b\"]}"), "got " + none);
            Svc.Reg ma = new Svc.Reg("p", "t", "a", "e", "sec-a-7q"), mc = new Svc.Reg("p", "t3", "c", "e3", "sec-c-7q");
            String mixed = body(Arrays.asList("a", "b", "c"), ma, b, mc);
            String wantMixed = "{\"tokens\":[\"a\",\"b\",\"c\"],\"secrets\":{\"a\":\"sec-a-7q\",\"c\":\"sec-c-7q\"}}";
            check("(b2) mixed: only the tokens with a secret, in token order", mixed.equals(wantMixed), "got " + mixed + " want " + wantMixed);
            String qt = "q\"t\\" + (char) 1, qs = "s\"\\" + (char) 2;
            String esc = body(Arrays.asList(qt), new Svc.Reg("p", "t", qt, "e", qs));
            String wantEsc = "{\"tokens\":[\"q\\\"t\\\\\\u0001\"],\"secrets\":{\"q\\\"t\\\\\\u0001\":\"s\\\"\\\\\\u0002\"}}";
            check("(b3) a quote, a backslash and a control char are escaped in the token and the secret", esc.equals(wantEsc), "got " + esc + " want " + wantEsc);
            String empty = body(Arrays.asList("a"), new Svc.Reg("p", "t", "a", "e", ""));
            check("(b4) a \"\" secret is never sent: no secrets entry and no empty value",
                  empty.equals("{\"tokens\":[\"a\"]}") && !empty.contains(":\"\""), "got " + empty);
        }
        { // (c) unregisterBody's exact bytes
            String u1 = s(Svc.unregisterBody("gwtok-a", null));
            check("(c1) no secret: exactly {\"token\":\"gwtok-a\"}", u1.equals("{\"token\":\"gwtok-a\"}"), "got " + u1);
            String u2 = s(Svc.unregisterBody("gwtok-a", "sec-a-7q"));
            check("(c2) with a secret: exactly {\"token\":\"gwtok-a\",\"secret\":\"sec-a-7q\"}", u2.equals("{\"token\":\"gwtok-a\",\"secret\":\"sec-a-7q\"}"), "got " + u2);
        }
        { // (d) the registrations.json round trip
            Svc.Reg r = new Svc.Reg("org.example.app", "apptok", "gwtok-a", "https://gw/ep-a", "sec-a-7q");
            String text = Svc.regToJson(r).toString();
            Svc.Reg back = Svc.regFromJson(new JSONObject(text));
            check("(d1) regToJson -> toString -> JSONObject -> regFromJson keeps all five fields",
                  back.appPackage.equals("org.example.app") && back.appToken.equals("apptok") && back.gatewayToken.equals("gwtok-a")
                  && back.endpoint.equals("https://gw/ep-a") && "sec-a-7q".equals(back.secret), "file text " + text + " -> secret " + back.secret);
            Svc.Reg legacy = Svc.regFromJson(new JSONObject("{\"app\":\"org.example.app\",\"appToken\":\"apptok\",\"gw\":\"gwtok-a\",\"endpoint\":\"https://gw/ep-a\"}"));
            check("(d2) an object written before the secret (no key) loads null", legacy.secret == null && legacy.gatewayToken.equals("gwtok-a"), "secret " + legacy.secret);
            Svc.Reg blank = Svc.regFromJson(new JSONObject("{\"app\":\"org.example.app\",\"appToken\":\"apptok\",\"gw\":\"gwtok-a\",\"endpoint\":\"https://gw/ep-a\",\"secret\":\"\"}"));
            check("(d3) a \"\" secret loads null", blank.secret == null, "secret [" + blank.secret + "]");
        }
        { // (e) a secret-less Reg writes no secret key
            JSONObject o = Svc.regToJson(new Svc.Reg("org.example.app", "apptok", "gwtok-a", "https://gw/ep-a"));
            check("(e) regToJson of a secret-less Reg has no \"secret\" key", !o.has("secret") && !o.toString().contains("secret"), "object " + o);
        }
        { // (x1) shared survives the registrations.json round trip; absent reads false
            Svc.Reg sh = new Svc.Reg("com.nowhere.relay", "apptok", "gwtok-a", "https://gw/ep-a", "sec-a-7q", true);
            String text = Svc.regToJson(sh).toString();
            Svc.Reg back = Svc.regFromJson(new JSONObject(text));
            check("(x1a) shared=true is written as a JSON boolean and reads back true",
                  back.shared && text.contains("\"shared\":true") && "sec-a-7q".equals(back.secret) && back.gatewayToken.equals("gwtok-a"), "file text " + text + " -> shared " + back.shared);
            Svc.Reg un = new Svc.Reg("com.nowhere.relay", "apptok", "gwtok-a", "https://gw/ep-a", "sec-a-7q");
            String t2 = Svc.regToJson(un).toString();
            Svc.Reg b2 = Svc.regFromJson(new JSONObject(t2));
            check("(x1b) shared=false writes no \"shared\" key and reads back false", !b2.shared && !t2.contains("shared"), "file text " + t2 + " -> shared " + b2.shared);
            Svc.Reg legacy = Svc.regFromJson(new JSONObject("{\"app\":\"org.example.app\",\"appToken\":\"apptok\",\"gw\":\"gwtok-a\",\"endpoint\":\"https://gw/ep-a\",\"secret\":\"sec-a-7q\"}"));
            check("(x1c) a legacy object (no \"shared\" key) reads false", !legacy.shared && "sec-a-7q".equals(legacy.secret), "shared " + legacy.shared);
        }
        { // (x2) THE BLOB: nr1|<gateway token>|<stream secret>|<endpoint>
            String t64 = "", t65;
            for (int k = 0; k < 64; k++) t64 += (char) ('a' + k % 26);
            t65 = t64 + "z";
            Svc.Reg r = new Svc.Reg("com.nowhere.relay", "apptok", "gwTok_1-a", "https://gw.example/push/abc", "Sec-2_b", true);
            String b = Svc.sharedBlob(r);
            String[] f = Svc.parseSharedBlob(b);
            check("(x2a) sharedBlob is exactly nr1|gw|secret|endpoint and parseSharedBlob returns {gw, secret, endpoint}",
                  "nr1|gwTok_1-a|Sec-2_b|https://gw.example/push/abc".equals(b) && f != null && f.length == 3 && "gwTok_1-a".equals(f[0])
                  && "Sec-2_b".equals(f[1]) && "https://gw.example/push/abc".equals(f[2]), "blob " + b + " -> " + show(f));
            String[] f64 = Svc.parseSharedBlob("nr1|" + t64 + "|" + t64 + "|https://gw/e");
            check("(x2b) 64-char tokens are accepted", f64 != null && t64.equals(f64[0]) && t64.equals(f64[1]), "got " + show(f64));
            check("(x2c) a '|' in the endpoint is refused both ways",
                  Svc.sharedBlob(new Svc.Reg("com.nowhere.relay", "apptok", "g", "https://gw/e|x", "s", true)) == null
                  && Svc.parseSharedBlob("nr1|g|s|https://gw/e|x") == null, "a piped endpoint was accepted");
            check("(x2d) an empty token is refused both ways",
                  Svc.parseSharedBlob("nr1||s|https://gw/e") == null && Svc.parseSharedBlob("nr1|g||https://gw/e") == null
                  && Svc.sharedBlob(new Svc.Reg("com.nowhere.relay", "apptok", "", "https://gw/e", "s", true)) == null, "an empty token was accepted");
            check("(x2e) a 65-char token is refused both ways",
                  Svc.parseSharedBlob("nr1|" + t65 + "|s|https://gw/e") == null && Svc.parseSharedBlob("nr1|g|" + t65 + "|https://gw/e") == null
                  && Svc.sharedBlob(new Svc.Reg("com.nowhere.relay", "apptok", t65, "https://gw/e", "s", true)) == null, "a 65-char token was accepted");
            check("(x2f) a missing field is refused",
                  Svc.parseSharedBlob("nr1|g|https://gw/e") == null && Svc.parseSharedBlob("nr1|g|s") == null && Svc.parseSharedBlob("nr1") == null
                  && Svc.parseSharedBlob("") == null && Svc.parseSharedBlob(null) == null
                  && Svc.sharedBlob(new Svc.Reg("com.nowhere.relay", "apptok", "g", "https://gw/e")) == null, "a short blob was accepted");
            check("(x2g) a wrong prefix is refused",
                  Svc.parseSharedBlob("nr2|g|s|https://gw/e") == null && Svc.parseSharedBlob("NR1|g|s|https://gw/e") == null
                  && Svc.parseSharedBlob("|g|s|https://gw/e") == null, "a wrong prefix was accepted");
            check("(x2h) a token outside [A-Za-z0-9_-] and an endpoint not https:// or with a space are refused",
                  Svc.parseSharedBlob("nr1|g.t|s|https://gw/e") == null && Svc.parseSharedBlob("nr1|g|s/x|https://gw/e") == null
                  && Svc.parseSharedBlob("nr1|g|s|http://gw/e") == null && Svc.parseSharedBlob("nr1|g|s|https://") == null
                  && Svc.parseSharedBlob("nr1|g|s|https://gw/e f") == null && Svc.parseSharedBlob("nr1|g|s|https://gw/e\n") == null,
                  "a bad token or endpoint was accepted");
            String ep1024 = "https://gw/", ep1025;
            while (ep1024.length() < 1024) ep1024 += "e";
            ep1025 = ep1024 + "e";
            String big = "nr1|g|s|" + ep1024;
            check("(x2i) a 1024-byte endpoint is accepted, 1025 bytes and a 1300-byte blob are refused",
                  Svc.parseSharedBlob(big) != null && Svc.parseSharedBlob("nr1|g|s|" + ep1025) == null
                  && Svc.parseSharedBlob("nr1|g|s|https://gw/" + "e".repeat(1300)) == null, "the size bounds are wrong");
        }
        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
J
  } >"$d/HarnessA.java"
}

# harness_b <dir> <lifted.txt> <consts.txt>: the real Reg, the blob helpers, handleRegister, handleUnregister, remint and
# broadcastNewEndpoint, with the gateway, the file, the stream and the other broadcasts stubbed: (f) and (x3)-(x6), (x8), (x9)
harness_b(){
  local d=$1 body=$2 consts=$3
  {
    echo "final class DistributorReceiver {"
    cat "$d/rconsts.txt"
    echo "}"
  } >"$d/DistributorReceiver.java"
  {
    cat <<'J'
import java.nio.charset.StandardCharsets;
import java.util.*;
import android.content.Intent;
import android.util.Log;

final class Svc2 {
    private static final String TAG = "NowherePush";
J
    cat "$consts"
    cat <<'J'
    final Map<String, Reg> regs = new LinkedHashMap<>();
    int saves, reconnects, mints, stops;
    String[] mint = {"https://gw/ep-a", "gwtok-a", "sec-a-7q"}; // gatewayRegister's answer: [endpoint, gatewayToken, secret]
    final List<String> unregs = new ArrayList<>(), failed = new ArrayList<>(), unregistered = new ArrayList<>();
    final List<Intent> sent = new ArrayList<>();
    private String[] gatewayRegister() { mints++; return mint; }
    private void gatewayUnregister(String g, String s) { unregs.add(g + "/" + s); }
    private void saveRegs() { saves++; }
    private void broadcastRegistrationFailed(String p, String t, String why) { failed.add(t + ":" + why); }
    private void broadcastUnregistered(Reg r) { unregistered.add(r.appToken); }
    private void reconnectStream() { reconnects++; }
    private void stopSelf() { stops++; }
    private void sendBroadcast(Intent i) { sent.add(i); }
J
    cat "$body"
    cat <<'J'
    void register(String p, String t) { handleRegister(p, t, null, false); }
    void register(String p, String t, String shared, boolean export) { handleRegister(p, t, shared, export); }
    void unregister(String t) { handleUnregister(t); }
    void remintNow(Reg r) { remint(r); }
}
J
    cat <<'J'
public final class HarnessB {
    static final String RELAY = "com.nowhere.relay", APP = "org.example.app";
    static final String SHARED = "com.nowhere.push.extra.SHARED";
    static final String NEW_EP = "org.unifiedpush.android.connector.NEW_ENDPOINT";
    static final String BLOB = "nr1|gwSHAREDtok|SECsharedXYZ|https://gw/push/shared1";
    static final String BLOB2 = "nr1|gwSHAREDtwo|SECsharedTWO|https://gw/push/shared2";
    // every token, secret and blob a case uses: none of them may appear in a log line (x9)
    static final String[] SENTINELS = {"sec-a-7q", "gwtok-a", "gwSHAREDtok", "SECsharedXYZ", "gwSHAREDtwo", "SECsharedTWO",
        "gwEXPtok", "SECexpXYZ", "gwOWNtok", "SECownXYZ", "gwNEWtok", "SECnewXYZ", "gwBADtok", "SECbadXYZ", "nr1|"};
    static int pass, fail;
    static void check(String name, boolean ok, String why) {
        if (ok) { pass++; System.out.println("  ok    " + name); } else { fail++; System.out.println("  FAIL  " + name + " -- " + why); }
    }
    static String show(Intent i) {
        return i == null ? "null" : i.getAction() + " pkg=" + i.getPackage() + " extras=" + i.extras;
    }
    static boolean newEp(Svc2 s, String pkg, String tok, String ep, String blob) {
        if (s.sent.size() != 1) return false;
        Intent i = s.sent.get(0);
        return NEW_EP.equals(i.getAction()) && pkg.equals(i.getPackage()) && tok.equals(i.extras.get("token"))
                && ep.equals(i.extras.get("endpoint")) && Objects.equals(blob, i.extras.get(SHARED))
                && (blob != null || !i.extras.containsKey(SHARED));
    }
    static String st(Svc2 s) {
        return "mints=" + s.mints + " saves=" + s.saves + " reconnects=" + s.reconnects + " unregs=" + s.unregs + " failed=" + s.failed
                + " sent=" + (s.sent.isEmpty() ? "[]" : show(s.sent.get(0)) + (s.sent.size() > 1 ? " +" + (s.sent.size() - 1) : ""));
    }
    public static void main(String[] args) {
        { // (f) an ordinary REGISTER keeps the secret gatewayRegister returned
            Svc2 s = new Svc2();
            s.register(APP, "apptok");
            Svc2.Reg r = s.regs.get("apptok");
            check("(f) handleRegister keeps the secret gatewayRegister returned, saves once, broadcasts once with no SHARED",
                  r != null && "sec-a-7q".equals(r.secret) && "gwtok-a".equals(r.gatewayToken) && !r.shared && s.saves == 1 && s.mints == 1
                  && newEp(s, APP, "apptok", "https://gw/ep-a", null) && s.failed.isEmpty(), st(s));
        }
        { // (x3) SHARED: adopted, no mint, NEW_ENDPOINT carries SHARED
            Svc2 s = new Svc2();
            s.register(RELAY, "apptok", BLOB, false);
            Svc2.Reg r = s.regs.get("apptok");
            check("(x3a) SHARED stores it shared, makes no gatewayRegister call, broadcasts the endpoint with SHARED",
                  r != null && r.shared && "gwSHAREDtok".equals(r.gatewayToken) && "SECsharedXYZ".equals(r.secret)
                  && "https://gw/push/shared1".equals(r.endpoint) && RELAY.equals(r.appPackage) && s.mints == 0 && s.saves == 1
                  && s.reconnects == 1 && s.unregs.isEmpty() && s.failed.isEmpty() && newEp(s, RELAY, "apptok", "https://gw/push/shared1", BLOB), st(s));
            s.sent.clear();
            s.register(RELAY, "apptok", BLOB, false);
            check("(x3b) the same SHARED again: the same registration, no mint, no unregister, SHARED again",
                  s.regs.get("apptok") == r && s.mints == 0 && s.unregs.isEmpty() && newEp(s, RELAY, "apptok", "https://gw/push/shared1", BLOB), st(s));
            s.sent.clear();
            s.register(RELAY, "apptok");
            check("(x3c) a plain re-REGISTER of a shared registration returns it with SHARED, no mint",
                  s.regs.get("apptok") == r && s.mints == 0 && newEp(s, RELAY, "apptok", "https://gw/push/shared1", BLOB), st(s));
            s.sent.clear();
            s.register(RELAY, "apptok", BLOB2, false);
            Svc2.Reg r2 = s.regs.get("apptok");
            check("(x3d) another SHARED over a shared registration replaces it locally, never at the gateway",
                  r2 != null && r2.shared && "gwSHAREDtwo".equals(r2.gatewayToken) && s.unregs.isEmpty() && s.mints == 0
                  && newEp(s, RELAY, "apptok", "https://gw/push/shared2", BLOB2), st(s));
        }
        for (String bad : new String[]{"nr1|gwBADtok|SECbadXYZ|http://gw/push/x", "nr1|gwBADtok|SECbadXYZ", "nr2|gwBADtok|SECbadXYZ|https://gw/e",
                                        "nr1|gwBADtok|SECbadXYZ|https://gw/e|x", "nr1||SECbadXYZ|https://gw/e"}) { // (x3e) a malformed SHARED
            Svc2 s = new Svc2();
            Svc2.Reg own = new Svc2.Reg(RELAY, "apptok", "gwOWNtok", "https://gw/push/own", "SECownXYZ");
            s.regs.put("apptok", own);
            s.register(RELAY, "apptok", bad, false);
            check("(x3e) a malformed SHARED is REGISTRATION_FAILED \"error\" and changes nothing [" + bad.replaceAll("[A-Za-z]+XYZ|gw[A-Z]+tok", "*") + "]",
                  s.regs.get("apptok") == own && s.regs.size() == 1 && s.failed.equals(Arrays.asList("apptok:error")) && s.mints == 0
                  && s.unregs.isEmpty() && s.saves == 0 && s.reconnects == 0 && s.sent.isEmpty(), st(s));
        }
        { // (x3f) both extras at once
            Svc2 s = new Svc2();
            s.register(RELAY, "apptok", BLOB, true);
            check("(x3f) SHARED and EXPORT together are REGISTRATION_FAILED \"error\", nothing stored, no gateway call",
                  s.regs.isEmpty() && s.failed.equals(Arrays.asList("apptok:error")) && s.mints == 0 && s.unregs.isEmpty() && s.sent.isEmpty(), st(s));
        }
        { // (x3g) a shared registration of another app never gets SHARED
            Svc2 s = new Svc2();
            s.regs.put("apptok", new Svc2.Reg(APP, "apptok", "gwSHAREDtok", "https://gw/push/shared1", "SECsharedXYZ", true));
            s.register(APP, "apptok");
            check("(x3g) NEW_ENDPOINT to an app other than com.nowhere.relay never carries SHARED, even for a shared registration",
                  s.mints == 0 && newEp(s, APP, "apptok", "https://gw/push/shared1", null), st(s));
        }
        { // (x4) EXPORT
            Svc2 s = new Svc2();
            s.mint = new String[]{"https://gw/push/exp1", "gwEXPtok", "SECexpXYZ"};
            s.register(RELAY, "apptok", null, true);
            Svc2.Reg r = s.regs.get("apptok");
            String want = "nr1|gwEXPtok|SECexpXYZ|https://gw/push/exp1";
            check("(x4a) EXPORT mints once, stores it shared and NEW_ENDPOINT carries the minted registration's blob",
                  r != null && r.shared && "gwEXPtok".equals(r.gatewayToken) && s.mints == 1 && s.saves == 1 && s.reconnects == 1
                  && s.unregs.isEmpty() && newEp(s, RELAY, "apptok", "https://gw/push/exp1", want), st(s));
            s.sent.clear();
            s.register(RELAY, "apptok", null, true);
            check("(x4b) EXPORT again: no second mint, the same blob", s.mints == 1 && s.regs.get("apptok") == r
                  && newEp(s, RELAY, "apptok", "https://gw/push/exp1", want), st(s));
        }
        { // (x4c) EXPORT from a gateway that returns no secret: nothing shareable, the minted endpoint is dropped
            Svc2 s = new Svc2();
            s.mint = new String[]{"https://gw/push/exp1", "gwEXPtok", null};
            s.register(RELAY, "apptok", null, true);
            check("(x4c) EXPORT of a minted endpoint with no secret is REGISTRATION_FAILED and drops it at the gateway",
                  s.regs.isEmpty() && s.mints == 1 && s.unregs.equals(Arrays.asList("gwEXPtok/null")) && s.failed.equals(Arrays.asList("apptok:error"))
                  && s.sent.isEmpty(), st(s));
        }
        { // (x4d) EXPORT over this phone's own shareable registration: it becomes the shared one
            Svc2 s = new Svc2();
            s.regs.put("apptok", new Svc2.Reg(RELAY, "apptok", "gwOWNtok", "https://gw/push/own", "SECownXYZ"));
            s.register(RELAY, "apptok", null, true);
            Svc2.Reg r = s.regs.get("apptok");
            check("(x4d) EXPORT over this phone's own registration shares it: no mint, no unregister, its blob in NEW_ENDPOINT",
                  r != null && r.shared && "gwOWNtok".equals(r.gatewayToken) && s.mints == 0 && s.unregs.isEmpty() && s.saves == 1
                  && newEp(s, RELAY, "apptok", "https://gw/push/own", "nr1|gwOWNtok|SECownXYZ|https://gw/push/own"), st(s));
        }
        { // (x5) SHARED replacing this phone's own unshared registration
            Svc2 s = new Svc2();
            s.regs.put("apptok", new Svc2.Reg(RELAY, "apptok", "gwOWNtok", "https://gw/push/own", "SECownXYZ"));
            s.register(RELAY, "apptok", BLOB, false);
            Svc2.Reg r = s.regs.get("apptok");
            check("(x5a) SHARED over this phone's own different registration calls gatewayUnregister once, for the old one",
                  r != null && r.shared && "gwSHAREDtok".equals(r.gatewayToken) && s.unregs.equals(Arrays.asList("gwOWNtok/SECownXYZ"))
                  && s.mints == 0 && newEp(s, RELAY, "apptok", "https://gw/push/shared1", BLOB), st(s));
            Svc2 t = new Svc2();
            t.regs.put("apptok", new Svc2.Reg(RELAY, "apptok", "gwSHAREDtok", "https://gw/push/shared1", "SECsharedXYZ"));
            t.register(RELAY, "apptok", BLOB, false);
            Svc2.Reg r2 = t.regs.get("apptok");
            check("(x5b) SHARED naming this phone's own registration marks it shared and unregisters nothing",
                  r2 != null && r2.shared && t.unregs.isEmpty() && t.mints == 0 && newEp(t, RELAY, "apptok", "https://gw/push/shared1", BLOB), st(t));
        }
        { // (x6) UNREGISTER
            Svc2 s = new Svc2();
            s.regs.put("apptok", new Svc2.Reg(RELAY, "apptok", "gwSHAREDtok", "https://gw/push/shared1", "SECsharedXYZ", true));
            s.unregister("apptok");
            check("(x6a) unregistering a shared registration drops it locally and never calls gatewayUnregister",
                  s.regs.isEmpty() && s.unregs.isEmpty() && s.saves == 1 && s.reconnects == 1 && s.unregistered.equals(Arrays.asList("apptok")), st(s));
            Svc2 t = new Svc2();
            t.regs.put("apptok", new Svc2.Reg(APP, "apptok", "gwOWNtok", "https://gw/push/own", "SECownXYZ"));
            t.unregister("apptok");
            check("(x6b) unregistering an unshared registration calls gatewayUnregister once",
                  t.regs.isEmpty() && t.unregs.equals(Arrays.asList("gwOWNtok/SECownXYZ")) && t.unregistered.equals(Arrays.asList("apptok")), st(t));
        }
        { // (x8) a gone re-mint
            Svc2 s = new Svc2();
            Svc2.Reg old = new Svc2.Reg(RELAY, "apptok", "gwSHAREDtok", "https://gw/push/shared1", "SECsharedXYZ", true);
            s.regs.put("apptok", old);
            s.mint = new String[]{"https://gw/push/new1", "gwNEWtok", "SECnewXYZ"};
            s.remintNow(old);
            Svc2.Reg r = s.regs.get("apptok");
            check("(x8a) a gone re-mint of a shared registration keeps it shared and hands the relay app the new blob",
                  r != null && r.shared && "gwNEWtok".equals(r.gatewayToken) && s.mints == 1 && s.unregs.isEmpty()
                  && newEp(s, RELAY, "apptok", "https://gw/push/new1", "nr1|gwNEWtok|SECnewXYZ|https://gw/push/new1"), st(s));
            Svc2 t = new Svc2();
            Svc2.Reg o2 = new Svc2.Reg(APP, "apptok", "gwOWNtok", "https://gw/push/own", "SECownXYZ");
            t.regs.put("apptok", o2);
            t.mint = new String[]{"https://gw/push/new1", "gwNEWtok", "SECnewXYZ"};
            t.remintNow(o2);
            Svc2.Reg r2 = t.regs.get("apptok");
            check("(x8b) a gone re-mint of an unshared registration stays unshared, no SHARED",
                  r2 != null && !r2.shared && "gwNEWtok".equals(r2.gatewayToken) && newEp(t, APP, "apptok", "https://gw/push/new1", null), st(t));
            // (x8c-e) a shared re-mint whose answer the blob cannot carry is a failed re-mint: the old registration stays
            // for the next gone report, the unusable mint is dropped at the gateway, and nothing is saved or broadcast
            String[][] bad = {
                {"x8c", "no secret (an older gateway)", "https://gw/push/new1", "gwNEWtok", null},
                {"x8d", "a malformed gateway token", "https://gw/push/new1", "gwBADtok!", "SECbadXYZ"},
                {"x8e", "a '|' in the endpoint", "https://gw/push/a|b", "gwBADtok", "SECbadXYZ"},
            };
            for (String[] b : bad) {
                Svc2 u = new Svc2();
                Svc2.Reg o3 = new Svc2.Reg(RELAY, "apptok", "gwSHAREDtok", "https://gw/push/shared1", "SECsharedXYZ", true);
                u.regs.put("apptok", o3);
                u.mint = new String[]{b[2], b[3], b[4]};
                u.remintNow(o3);
                check("(" + b[0] + ") a shared re-mint answered with " + b[1] + " keeps the old registration, drops the mint,"
                      + " saves and broadcasts nothing",
                      u.regs.get("apptok") == o3 && u.regs.size() == 1 && u.mints == 1 && u.saves == 0 && u.reconnects == 0
                      && u.sent.isEmpty() && u.failed.isEmpty() && u.unregs.equals(Arrays.asList(b[3] + "/" + b[4])), st(u));
            }
        }
        { // (x9) the log
            String leak = null;
            for (String m : Log.msgs) for (String x : SENTINELS) if (m.contains(x)) leak = x;
            check("(x9) no log line holds a gateway token, a stream secret or a blob", leak == null, "a log line holds a sentinel credential");
        }
        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
J
  } >"$d/HarnessB.java"
}

# harness_c <dir> <DistributorReceiver.java>: the whole receiver against stand-ins, (x7)
harness_c(){
  local d=$1 rcv=$2
  mkdir -p "$d/com/nowhere/push"
  cp "$rcv" "$d/com/nowhere/push/DistributorReceiver.java"
  cat >"$d/com/nowhere/push/PushService.java" <<'J'
package com.nowhere.push;
import android.content.Context;
import android.content.Intent;
import java.util.*;
/** Stand-in: records which entry point the receiver called. */
public class PushService {
    public static final List<String> calls = new ArrayList<>();
    static void enqueueRegister(Context ctx, String app, String token) { calls.add("plain " + app + " " + token); }
    static void enqueueRegisterRelay(Context ctx, String app, String token, String shared, boolean export) {
        calls.add("relay " + app + " " + token + " shared=" + shared + " export=" + export);
    }
    static void enqueueUnregister(Context ctx, String token) { calls.add("unregister " + token); }
    static Intent registrationFailedIntent(String app, String token, String reason) {
        Intent i = new Intent("org.unifiedpush.android.connector.REGISTRATION_FAILED").setPackage(app);
        i.putExtra("token", token);
        i.putExtra("message", reason);
        return i;
    }
}
J
  cat >"$d/HarnessC.java" <<'J'
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import com.nowhere.push.DistributorReceiver;
import com.nowhere.push.PushService;
import java.util.*;

public final class HarnessC {
    static final String REG = "org.unifiedpush.android.distributor.REGISTER";
    static final String SHARED = "com.nowhere.push.extra.SHARED", EXPORT = "com.nowhere.push.extra.EXPORT";
    static final String BLOB = "nr1|gwSHAREDtok|SECsharedXYZ|https://gw/push/shared1";
    static int pass, fail;
    static void check(String name, boolean ok, String why) {
        if (ok) { pass++; System.out.println("  ok    " + name); } else { fail++; System.out.println("  FAIL  " + name + " -- " + why); }
    }
    /** One REGISTER; creator null = no PendingIntent. Returns the receiver's calls plus any broadcast. */
    static List<String> send(String creator, String application, String shared, Boolean export) {
        PushService.calls.clear();
        Intent i = new Intent(REG);
        i.putExtra("token", "apptok");
        if (creator != null) i.putExtra("pi", new PendingIntent(creator));
        if (application != null) i.putExtra("application", application);
        if (shared != null) i.putExtra(SHARED, shared);
        if (export != null) i.putExtra(EXPORT, export.booleanValue());
        Context ctx = new Context();
        new DistributorReceiver().onReceive(ctx, i);
        List<String> out = new ArrayList<>(PushService.calls);
        for (Intent b : ctx.broadcasts) out.add("broadcast " + b.getAction() + " " + b.getPackage() + " " + b.extras.get("message"));
        return out;
    }
    public static void main(String[] args) {
        List<String> r;
        r = send("com.nowhere.relay", null, BLOB, null);
        check("(x7a) the relay's own PendingIntent: SHARED goes through", r.equals(Arrays.asList(
              "relay com.nowhere.relay apptok shared=" + BLOB + " export=false")), "calls " + r);
        r = send("com.nowhere.relay", null, null, true);
        check("(x7b) the relay's own PendingIntent: EXPORT goes through", r.equals(Arrays.asList(
              "relay com.nowhere.relay apptok shared=null export=true")), "calls " + r);
        r = send("org.example.other", "com.nowhere.relay", BLOB, true);
        check("(x7c) another creator: both extras ignored, an ordinary REGISTER", r.equals(Arrays.asList(
              "plain org.example.other apptok")), "calls " + r);
        r = send(null, "com.nowhere.relay", BLOB, null);
        check("(x7d) no PendingIntent, EXTRA_APPLICATION com.nowhere.relay: SHARED ignored, an ordinary REGISTER", r.equals(Arrays.asList(
              "plain com.nowhere.relay apptok")), "calls " + r);
        r = send(null, "com.nowhere.relay", null, true);
        check("(x7e) no PendingIntent, EXTRA_APPLICATION com.nowhere.relay: EXPORT ignored, an ordinary REGISTER", r.equals(Arrays.asList(
              "plain com.nowhere.relay apptok")), "calls " + r);
        r = send("com.nowhere.relay", null, BLOB, true);
        check("(x7f) the relay with both extras: REGISTRATION_FAILED \"error\", nothing enqueued", r.equals(Arrays.asList(
              "broadcast org.unifiedpush.android.connector.REGISTRATION_FAILED com.nowhere.relay error")), "calls " + r);
        r = send("com.nowhere.relay", null, null, null);
        check("(x7g) the relay with neither extra: an ordinary REGISTER", r.equals(Arrays.asList(
              "plain com.nowhere.relay apptok")), "calls " + r);
        System.out.println("passed " + pass + ", failed " + fail);
        System.exit(fail == 0 ? 0 : 1);
    }
}
J
}

# worst <a> <b>: the status that wins, 2 over 3 over 1 over 0
worst(){
  local x
  for x in 2 3 1; do
    if [ "$1" = "$x" ] || [ "$2" = "$x" ]; then echo "$x"; return; fi
  done
  echo 0
}

# run_side <dir> <class> -> compile + run status (every .java under <dir>: the stand-ins and the harness)
run_side(){
  local d=$1 cls=$2
  find "$d" -name '*.java' >"$d/sources.txt"
  "$JAVAC" -J-XX:-UsePerfData -encoding UTF-8 -d "$d/out" @"$d/sources.txt" >"$d/compile.log" 2>&1 \
    || { cat "$d/compile.log" >&2; return 3; }
  "$JAVA" -XX:-UsePerfData -Djava.io.tmpdir="$W" -cp "$d/out" "$cls"
}

# run_one <PushService.java> [sed script applied to the LIFTED code and the receiver copy] -> the worst of harness A's, B's
# and C's status
run_one(){
  local src=$1 mut=${2:-} d a b c ra=0 rb=0 rc3=0 f sig name rsrc
  d=$(mktemp -d -p "$W")
  [ -f "$src" ] || { echo "EXTRACTION FAILED: no $src" >&2; return 2; }
  rsrc=$(dirname "$src")/DistributorReceiver.java
  [ -f "$rsrc" ] || { echo "EXTRACTION FAILED: no $rsrc" >&2; return 2; }
  a="$d/a"; b="$d/b"; c="$d/c"; mkdir -p "$a" "$b" "$c"
  # the BLOB_ constants the blob helpers read
  grep -E '^    static final (String|int) BLOB_[A-Z_]+ = ' "$src" >"$d/consts.txt"
  [ -s "$d/consts.txt" ] || { echo "EXTRACTION FAILED: no BLOB_ constants in $src" >&2; ra=2; rb=2; }
  : >"$a/lifted.txt"
  for sig in '    static final class Reg {' '    static String[] parseRegister(' '    static void jsonString(' \
             '    static byte[] streamBody(' '    static byte[] unregisterBody(' '    static Reg regFromJson(' \
             '    static JSONObject regToJson(' '    static boolean blobTokenOk(' '    static boolean blobEndpointOk(' \
             '    static String sharedBlob(' '    static String[] parseSharedBlob('; do
    f=$(mktemp -p "$d")
    lift "$sig" "$src" >"$f"
    if [ ! -s "$f" ]; then
      name=${sig#    }; echo "EXTRACTION FAILED: $name not found in $src" >&2; ra=2
    fi
    cat "$f" >>"$a/lifted.txt"
  done
  : >"$b/lifted.txt"
  for sig in '    static final class Reg {' '    static boolean blobTokenOk(' '    static boolean blobEndpointOk(' \
             '    static String sharedBlob(' '    static String[] parseSharedBlob(' '    private void handleRegister(' \
             '    private void handleUnregister(' '    private void remint(' '    private void broadcastNewEndpoint('; do
    f=$(mktemp -p "$d")
    lift "$sig" "$src" >"$f"
    if [ ! -s "$f" ]; then
      name=${sig#    }; echo "EXTRACTION FAILED: $name not found in $src" >&2; rb=2
    fi
    cat "$f" >>"$b/lifted.txt"
  done
  grep -E '^    static final String [A-Z_]+ = ' "$rsrc" >"$b/rconsts.txt"
  cp "$rsrc" "$c/receiver.java"
  if [ -n "$mut" ]; then
    cat "$a/lifted.txt" "$b/lifted.txt" "$c/receiver.java" >"$d/before.txt"
    sed -i "$mut" "$a/lifted.txt" "$b/lifted.txt" "$c/receiver.java" || return 2
    cat "$a/lifted.txt" "$b/lifted.txt" "$c/receiver.java" | cmp -s - "$d/before.txt" && { echo "MUTATION INERT" >&2; return 2; }
  fi
  if [ "$ra" = 0 ]; then
    stubs "$a"; cat "$d/consts.txt" "$a/lifted.txt" >"$a/body.txt"; harness_a "$a" "$a/body.txt"; run_side "$a" HarnessA; ra=$?
  fi
  if [ "$rb" = 0 ]; then
    stubs "$b"; content_stubs "$b"; harness_b "$b" "$b/lifted.txt" "$d/consts.txt"; run_side "$b" HarnessB; rb=$?
  fi
  stubs "$c"; content_stubs "$c"; harness_c "$c" "$c/receiver.java"; rm -f "$c/receiver.java"; run_side "$c" HarnessC; rc3=$?
  case "$(worst "$(worst "$ra" "$rb")" "$rc3")" in 0) return 0 ;; 1) return 1 ;; 2) return 2 ;; *) return 3 ;; esac
}

PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }

echo "== the cases =="
run_one "$SRC"; rc=$?
if [ "$rc" = 0 ]; then ok "every case passes"; else no "the suite did not pass (exit $rc: 1 a case, 2 cannot run / extraction failed, 3 no compile)"; fi

if [ "$MUTATE" = yes ] && [ "$rc" = 0 ]; then
  echo
  echo "== mutants (each MUST be convicted by a FAIL in a case) =="
  mutant(){ # mutant <label> <sed script on the lifted code>
    local r mo
    mo=$(run_one "$SRC" "$2" 2>&1); r=$?
    case "$r" in
      1) case "$mo" in
           *"  FAIL  ("*) ok "convicted: $1 ($(printf '%s\n' "$mo" | grep -m1 '  FAIL  (' | sed 's/^  FAIL  //; s/ .*//'))" ;;
           *) no "MUTANT exit 1 with no FAIL line: $1" ;;
         esac ;;
      0) no "NOT CONVICTED: $1 -- suite passes on broken code" ;;
      *) no "MUTANT BROKEN (exit $r, not a case): $1" ;;
    esac
  }
  mutant "S1: streamBody drops the secrets object"      's/if (r == null || r.secret == null || r.secret.isEmpty()) continue;/if (true) continue;/'
  mutant "S2: a secret-less Reg is sent as \"\""        's/if (r == null || r.secret == null || r.secret.isEmpty()) continue;/if (r == null) continue;/; s/jsonString(sb, r.secret);/jsonString(sb, r.secret == null ? "" : r.secret);/'
  mutant "S3: parseRegister drops the secret"           's/secret.isEmpty() ? null : secret}/null}/'
  mutant "S5: unregisterBody omits the secret"          's/if (secret != null) {/if (false) {/'
  mutant "S6: regFromJson ignores the secret"           's/ s.isEmpty() ? null : s,/ null,/'
  mutant "S7: regToJson omits the secret"               '/o.put("secret"/d'
  mutant "S8: handleRegister passes null for the secret" 's/(appPackage, appToken, ep\[1\], ep\[0\], ep\[2\])/(appPackage, appToken, ep[1], ep[0], null)/'
  # NWP-20261227-12: the relay's shared registration
  mutant "S9: shared not persisted"                     '/if (r.shared) o.put("shared", true);/d'
  mutant "S10: the gateway unregister kept for shared"  's/if (!r.shared) gatewayUnregister(r.gatewayToken, r.secret);/gatewayUnregister(r.gatewayToken, r.secret);/'
  mutant "S11: the receiver's package check removed"    's/if (RELAY_PACKAGE.equals(creatorPackage(intent))) {/if (true) {/'
  mutant "S12: the check made on appPackage()"          's/RELAY_PACKAGE.equals(creatorPackage(intent))/RELAY_PACKAGE.equals(appPackage(intent))/'
  mutant "S13: NEW_ENDPOINT does not attach the blob"   '/i.putExtra(DistributorReceiver.EXTRA_SHARED, blob);/d'
  mutant "S14: a bad blob adopted (no field checks)"    's/if (!blobTokenOk(f\[1\]) || !blobTokenOk(f\[2\]) || !blobEndpointOk(f\[3\])) return null;//'
  mutant "S15: EXPORT mints an unshared registration"   's/r = new Reg(appPackage, appToken, ep\[1\], ep\[0\], ep\[2\], true);/r = new Reg(appPackage, appToken, ep[1], ep[0], ep[2], false);/'
  mutant "S16: a '|' allowed in the endpoint"           "s/if (c == '|' || c == 0xFFFD/if (c == 0xFFFD/"
  mutant "S17: a shared one dropped at the gateway on replacement" 's/if (owned \&\& !existing.shared \&\& !same) gatewayUnregister/if (owned \&\& !same) gatewayUnregister/'
  mutant "S18: the re-mint drops shared"                's/ep\[2\], old.shared);/ep[2]);/'
  mutant "S19: the re-mint installs an unshareable mint" 's/if (nr.shared \&\& sharedBlob(nr) == null) {/if (false) {/'
fi

echo
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ] && exit 0
# cannot-run (2) and no-compile (3) are not a failed case: keep the status at the suite boundary
case "$rc" in 2|3) exit "$rc" ;; esac
exit 1
