package android.content.res;

/** A stub for test-gate-b3-java.sh: a font table the cases fill, and a switch that makes getFont throw. */
public class Resources {
    public final java.util.Map<String, Integer> ids = new java.util.HashMap<>();
    public RuntimeException fontThrows;
    public final java.util.List<String> asked = new java.util.ArrayList<>();
    public int getIdentifier(String name, String type, String pkg) {
        asked.add(type + "/" + name + "@" + pkg);
        Integer id = "font".equals(type) ? ids.get(name) : null;
        return id == null ? 0 : id;
    }
    public android.graphics.Typeface getFont(int id) {
        if (fontThrows != null) throw fontThrows;
        return new android.graphics.Typeface("font#" + id);
    }
}
