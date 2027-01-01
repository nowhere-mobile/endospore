package org.json;

import java.util.HashMap;
import java.util.Map;

/** Reads no JSON: the text is the name of an object that the cases put into known. */
public class JSONObject {
    public static final Map<String, JSONObject> known = new HashMap<>();
    public final Map<String, Object> m = new HashMap<>();

    public JSONObject() {}

    public JSONObject(String name) { m.putAll(known.get(name).m); }

    public String optString(String k, String or) { return m.containsKey(k) ? (String) m.get(k) : or; }

    public JSONArray optJSONArray(String k) { return (JSONArray) m.get(k); }
}
