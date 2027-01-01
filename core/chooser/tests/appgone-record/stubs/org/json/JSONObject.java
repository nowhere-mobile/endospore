package org.json;

/** Test stub (NWP-20270107-21): the calls the lifted reconcile makes, over the cases' own format and not JSON:
 *  "key=value;key=value". An object is its comma-separated keys ("storedApps=a,b"; "storedApps=" has none). */
public class JSONObject {
    private final java.util.Map<String, String> m = new java.util.LinkedHashMap<>();

    public JSONObject(String text) {
        for (String kv : text.split(";")) {
            int eq = kv.indexOf('=');
            if (eq <= 0) throw new IllegalArgumentException("not the cases' format");
            m.put(kv.substring(0, eq), kv.substring(eq + 1));
        }
    }
    private JSONObject() {}

    public String optString(String k) { return m.getOrDefault(k, ""); }
    public boolean optBoolean(String k, boolean def) { return m.containsKey(k) ? "true".equals(m.get(k)) : def; }
    public JSONObject optJSONObject(String k) {
        if (!m.containsKey(k)) return null;
        JSONObject o = new JSONObject();
        for (String p : m.get(k).split(",")) if (!p.isEmpty()) o.m.put(p, "");
        return o;
    }
    public java.util.Iterator<String> keys() { return m.keySet().iterator(); }
}
