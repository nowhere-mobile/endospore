package org.json;

import java.util.ArrayList;
import java.util.List;

public class JSONArray {
    public final List<JSONObject> l = new ArrayList<>();

    public int length() { return l.size(); }

    public JSONObject getJSONObject(int i) { return l.get(i); }
}
