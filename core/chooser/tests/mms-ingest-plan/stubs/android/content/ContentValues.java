package android.content;

import java.util.LinkedHashMap;
import java.util.Map;

public final class ContentValues {
    final Map<String, Object> m = new LinkedHashMap<>();

    public ContentValues() {}

    public ContentValues(ContentValues o) { m.putAll(o.m); }

    public void put(String k, String v) { m.put(k, v); }

    public void put(String k, Long v) { m.put(k, v); }

    public void put(String k, Integer v) { m.put(k, v); }
}
