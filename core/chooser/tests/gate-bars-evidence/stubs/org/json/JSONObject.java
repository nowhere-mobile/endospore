package org.json;

/** Host stub (NWP-20261217-22 suite): keeps every put, in order, with its value's own type. */
public class JSONObject {
    public final java.util.LinkedHashMap<String, Object> map = new java.util.LinkedHashMap<>();
    public JSONObject put(String k, Object v) throws JSONException {
        if (k == null) throw new JSONException("null key");
        map.put(k, v);
        return this;
    }
}
