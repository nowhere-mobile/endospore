package android.graphics;

/** A stub for test-gate-b3-java.sh: a named face; create() names the fallback it was asked for. */
public class Typeface {
    public static final Typeface SANS_SERIF = new Typeface("sans-serif");
    public final String name;
    public Typeface(String name) { this.name = name; }
    public static Typeface create(Typeface family, int weight, boolean italic) {
        return new Typeface("fallback:" + family.name + ":" + weight + ":" + italic);
    }
}
