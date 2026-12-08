import com.nowhere.relay.call.CarrierWire;
import java.io.IOException;
import java.lang.reflect.Field;
import java.lang.reflect.Modifier;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.Map;
import java.util.TreeMap;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * NWP-20261223-04 (call relay R5a, phone A's carrier leg): CarrierWire, compiled unchanged with the call package, run
 * from CallPathCases.main. The cases:
 *   CARRIER_ENDED_LATCHES      STATE_ENDED latches ended; a later UP or PENDING never clears it, nor makes it up
 *   CARRIER_PENDING_CLEARS_UP  PENDING after UP clears up, and does not end the leg; a fresh leg is neither
 *   CARRIER_DISCONNECT_ENDS    endedOnDisconnect ends the leg for good and clears up
 *   CARRIER_DIGITS             digitOk takes 0-9 * # A-D only; callIdOk takes 32 lowercase hex only
 *   WIRE_CODES                 every int code and the extra's name equal the chooser's RelayCarrierWire, read from the
 *                              file the system property chooser.wire names (test-call-path-java.sh passes it)
 */
final class CarrierWireCases {
    private CarrierWireCases() {}

    static void run() {
        endedLatches();
        pendingClearsUp();
        disconnectEnds();
        digits();
        wireCodes();
    }

    static void endedLatches() {
        CarrierWire.Leg l = new CarrierWire.Leg();
        l.onState(CarrierWire.STATE_UP);
        l.onState(CarrierWire.STATE_ENDED);
        CallPathCases.check("CARRIER_ENDED_LATCHES", l.ended() && !l.up(), "ENDED after UP: ended " + l.ended() + " up " + l.up());
        l.onState(CarrierWire.STATE_UP);
        CallPathCases.check("CARRIER_ENDED_LATCHES", l.ended() && !l.up(), "a later UP revived the leg: ended " + l.ended() + " up " + l.up());
        l.onState(CarrierWire.STATE_PENDING);
        CallPathCases.check("CARRIER_ENDED_LATCHES", l.ended() && !l.up(), "a later PENDING cleared ended: ended " + l.ended() + " up " + l.up());
        l.onState(99);
        CallPathCases.check("CARRIER_ENDED_LATCHES", l.ended() && !l.up(), "an unknown state changed an ended leg");
    }

    static void pendingClearsUp() {
        CarrierWire.Leg l = new CarrierWire.Leg();
        CallPathCases.check("CARRIER_PENDING_CLEARS_UP", !l.up() && !l.ended(), "a fresh leg is up or ended");
        l.onState(CarrierWire.STATE_PENDING);
        CallPathCases.check("CARRIER_PENDING_CLEARS_UP", !l.up() && !l.ended(), "PENDING made the leg up or ended");
        l.onState(CarrierWire.STATE_UP);
        CallPathCases.check("CARRIER_PENDING_CLEARS_UP", l.up() && !l.ended(), "UP did not make the leg up");
        l.onState(CarrierWire.STATE_PENDING);
        CallPathCases.check("CARRIER_PENDING_CLEARS_UP", !l.up() && !l.ended(), "PENDING after UP: up " + l.up() + " ended " + l.ended());
    }

    static void disconnectEnds() {
        CarrierWire.Leg l = new CarrierWire.Leg();
        l.onState(CarrierWire.STATE_UP);
        l.endedOnDisconnect();
        CallPathCases.check("CARRIER_DISCONNECT_ENDS", l.ended() && !l.up(), "endedOnDisconnect: ended " + l.ended() + " up " + l.up());
        l.onState(CarrierWire.STATE_UP);
        CallPathCases.check("CARRIER_DISCONNECT_ENDS", l.ended() && !l.up(), "a late UP revived a disconnected leg");
        CarrierWire.Leg p = new CarrierWire.Leg();
        p.endedOnDisconnect();
        CallPathCases.check("CARRIER_DISCONNECT_ENDS", p.ended() && !p.up(), "a pending leg not ended by endedOnDisconnect");
    }

    static void digits() {
        for (char c : "0123456789*#ABCD".toCharArray())
            CallPathCases.check("CARRIER_DIGITS", CarrierWire.digitOk(c), "digit " + c + " refused");
        for (char c : "aEdZ+ ,;p\n٠".toCharArray())
            CallPathCases.check("CARRIER_DIGITS", !CarrierWire.digitOk(c), "char " + (int) c + " taken as a digit");
        CallPathCases.check("CARRIER_DIGITS", CarrierWire.callIdOk("0123456789abcdef0123456789abcdef"), "a call id refused");
        for (String bad : new String[]{ null, "", "0123456789ABCDEF0123456789abcdef", "0123456789abcdef0123456789abcde",
                "0123456789abcdef0123456789abcdef0", "0123456789abcdef0123456789abcdeg" })
            CallPathCases.check("CARRIER_DIGITS", !CarrierWire.callIdOk(bad), "a bad call id taken: " + bad);
    }

    static void wireCodes() {
        String path = System.getProperty("chooser.wire");
        if (path == null) {
            CallPathCases.check("WIRE_CODES", false, "no chooser.wire property: the chooser's RelayCarrierWire was not read");
            return;
        }
        String src;
        try {
            src = new String(Files.readAllBytes(Paths.get(path)), StandardCharsets.UTF_8);
        } catch (IOException e) {
            CallPathCases.check("WIRE_CODES", false, "cannot read " + path);
            return;
        }
        Map<String, Integer> chooser = new TreeMap<>();
        Matcher m = Pattern.compile("static final int (\\w+) = (-?\\d+);").matcher(src);
        while (m.find()) chooser.put(m.group(1), Integer.valueOf(m.group(2)));
        Map<String, Integer> relay = new TreeMap<>();
        for (Field f : CarrierWire.class.getDeclaredFields()) {
            int mod = f.getModifiers();
            if (f.getType() != int.class || !Modifier.isStatic(mod) || !Modifier.isFinal(mod)) continue;
            try {
                relay.put(f.getName(), Integer.valueOf(f.getInt(null)));
            } catch (IllegalAccessException e) {
                CallPathCases.check("WIRE_CODES", false, "cannot read CarrierWire." + f.getName());
            }
        }
        CallPathCases.check("WIRE_CODES", relay.size() == 8, "CarrierWire has " + relay.size() + " int codes, want 8");
        CallPathCases.check("WIRE_CODES", chooser.equals(relay), "the chooser's codes " + chooser + " are not the relay app's " + relay);
        Matcher x = Pattern.compile("static final String EXTRA_CALL = \"([^\"]*)\";").matcher(src);
        CallPathCases.check("WIRE_CODES", x.find() && x.group(1).equals(CarrierWire.EXTRA_CALL),
                "the chooser's EXTRA_CALL is not the relay app's \"" + CarrierWire.EXTRA_CALL + "\"");
    }
}
