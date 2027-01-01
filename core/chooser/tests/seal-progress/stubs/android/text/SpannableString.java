package android.text;
/** The text and, per span, "<span>@<start>-<end>". */
public final class SpannableString implements CharSequence {
    private final String s;
    public final StringBuilder spans = new StringBuilder();
    public SpannableString(CharSequence s) { this.s = s.toString(); }
    public void setSpan(Object what, int start, int end, int flags) { spans.append(' ').append(what).append('@').append(start).append('-').append(end); }
    @Override public int length() { return s.length(); }
    @Override public char charAt(int i) { return s.charAt(i); }
    @Override public CharSequence subSequence(int a, int b) { return s.subSequence(a, b); }
    @Override public String toString() { return s; }
}
