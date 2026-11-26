package android.widget;

/** A stub for test-gate-b3-java.sh: records the two formats. */
public class TextClock {
    public CharSequence f12, f24;
    public TextClock(android.content.Context c) {}
    public void setFormat12Hour(CharSequence f) { f12 = f; }
    public void setFormat24Hour(CharSequence f) { f24 = f; }
}
