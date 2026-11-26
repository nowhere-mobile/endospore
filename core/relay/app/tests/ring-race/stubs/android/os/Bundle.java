package android.os;

import java.util.HashMap;
import java.util.Map;
import java.util.Set;

/** Test stand-in: a map, as android.os.Bundle is. */
public final class Bundle {
    private final Map<String, Object> m = new HashMap<>();
    public void putString(String k, String v) { m.put(k, v); }
    public String getString(String k) { Object v = m.get(k); return v instanceof String ? (String) v : null; }
    public void putBundle(String k, Bundle v) { m.put(k, v); }
    public Bundle getBundle(String k) { Object v = m.get(k); return v instanceof Bundle ? (Bundle) v : null; }
    public Set<String> keySet() { return m.keySet(); }
    public Object get(String k) { return m.get(k); }
}
