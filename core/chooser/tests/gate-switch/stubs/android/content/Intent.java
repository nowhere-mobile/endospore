package android.content;

import java.util.HashMap;
import java.util.Map;

public class Intent {
    public final Map<String, Object> extras = new HashMap<>();
    public Class<?> target;
    public Intent() {}
    public Intent(Context c, Class<?> cls) { target = cls; }
    public Intent putExtra(String k, int v) { extras.put(k, v); return this; }
    public Intent putExtra(String k, boolean v) { extras.put(k, v); return this; }
    public int getIntExtra(String k, int d) { Object o = extras.get(k); return o instanceof Integer ? (Integer) o : d; }
    public boolean getBooleanExtra(String k, boolean d) { Object o = extras.get(k); return o instanceof Boolean ? (Boolean) o : d; }
}
