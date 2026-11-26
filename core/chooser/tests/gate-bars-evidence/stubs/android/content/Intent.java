package android.content;

/** Host stub (NWP-20261217-22 suite). */
public class Intent {
    private final String action;
    private final java.util.HashMap<String, Integer> ints = new java.util.HashMap<>();
    public Intent(String action) { this.action = action; }
    public Intent putExtra(String k, int v) { ints.put(k, v); return this; }
    public String getAction() { return action; }
    public int getIntExtra(String k, int def) { Integer v = ints.get(k); return v == null ? def : v; }
}
