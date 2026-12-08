package android.text.format;

/**
 * A stub for test-gate-b3-java.sh. For the gate clock's date skeleton it answers as ICU does in en_US and fr_FR
 * (EEEEMMMMd -> "EEEE, MMMM d" and "EEEE d MMMM"); for any other input it names the locale and the skeleton.
 * It proves the clock forwards the locale's answer, not how Android renders it.
 */
public class DateFormat {
    public static String getBestDateTimePattern(java.util.Locale l, String skeleton) {
        String k = l + ":" + skeleton;
        switch (k) {
            case "en_US:EEEEMMMMd": return "EEEE, MMMM d";
            case "fr_FR:EEEEMMMMd": return "EEEE d MMMM";
            default: return "best:" + k;
        }
    }
}
