package com.nowhere.chooser;

import java.util.Locale;

/**
 * Cases for OsAgreement (NWP-20261114-11, docs/product-decisions.md 2026-10-24): the one gate is off, only an exact
 * "draft" ring reply shows the screen, setup goes on only with both confirmations, and the DRAFT text is not styled as a
 * licence and claims nothing beyond docs/privacy-claims.md §3. Since NWP-20261202-23 (docs/product-decisions.md
 * 2026-11-10, item 2) they also check the create form's acknowledgement: createStep waits on an unread gate, asks while
 * a draft reply's box is unticked and goes on every other reply; createAckShown only in create mode; createAckText
 * carries ACK and the DRAFT mark; the two refusal lines claim nothing about privacy. Since NWP-20261204-09
 * (docs/product-decisions.md 2026-11-10, "three answers to harvest 63", answer 2) they check Profile's save ceremony:
 * saveStep is createStep's rule, saveAckShown is shouldShow, and the two save refusal lines name the box and Save.
 * Since NWP-20261221-02 (docs/product-decisions.md 2026-12-01, "every legal-acceptance screen is built now with DRAFT
 * words behind its gate ...") Create also shows the OS agreement with its own tick: createStep asks until both ticks are
 * set while a draft reply shows the text, saveStep is createStep with the agreement taken as ticked, and
 * createAgreeText is the DRAFT mark, TITLE and BODY.
 * Since NWP-20261224-12 they also check FirstBootScreen, the first-boot screen choice: atStart draws nothing with a
 * secret or during a switch-in, the plain cover while first run is not done, and the enrol screen after it; afterStore
 * sends configured=no to first run (or the store hint once first run is done), and turns every other answer under a
 * secretless cover into the enrol screen, so the gate never stands without an owner secret (NWP-20260903-10).
 * Exits 1 on any failure.
 */
public class OsAgreementCases {
    private static int failures = 0;

    private static void check(String what, boolean ok) {
        if (!ok) { failures++; System.err.println("  CASE FAIL " + what); }
    }

    private static String show(String s) {
        return s == null ? "null" : "\"" + s.replace("\r", "\\r").replace("\n", "\\n") + "\"";
    }

    private static String lower(String s) {
        return s == null ? "" : s.toLowerCase(Locale.ROOT);
    }

    // The two BODY paragraphs that carry their qualifiers (privacy-claims.md §4 rule 2). The literal here is the pin: a
    // change of these words needs a change of this case.
    private static final String PINNED_KEEPS = "What this phone keeps. Your profiles are not kept on this phone. At "
            + "sign-in, your profile comes back from your store. At sign-out or power-off, the phone wipes it. Some "
            + "phone settings stay on the phone, for example which SIM is tied to which profile.";
    private static final String PINNED_WE_SEE = "What we keep. There are no accounts. We see only encrypted pieces of "
            + "your data, their sizes, and when and from which network address they are stored. We cannot read them.";

    public static void main(String[] args) {
        // The gate is off until counsel approves the screen and the text together, and while it is off the DRAFT mark
        // shows.
        check("PRODUCTION_APPROVED is false", !OsAgreement.PRODUCTION_APPROVED);
        check("showsDraftMark() is true while the gate is off", OsAgreement.showsDraftMark());

        // Only an exact "draft" (after a trim) shows the screen; every other reply, null included, hides it.
        for (String r : new String[] {null, "", " ", "off", "off\n", "ERR", "ERR unknown command", "DRAFT", "Draft",
                "drafty", "draft-1", "on", "OK"}) {
            check("shouldShow(" + show(r) + ") is false", !OsAgreement.shouldShow(r));
        }
        for (String r : new String[] {"draft", "draft ", " draft\n", "draft\r\n"}) {
            check("shouldShow(" + show(r) + ") is true", OsAgreement.shouldShow(r));
        }

        // Setup goes on only with the agreement AND the acknowledgement.
        check("canContinue(false, false) is false", !OsAgreement.canContinue(false, false));
        check("canContinue(true, false) is false", !OsAgreement.canContinue(true, false));
        check("canContinue(false, true) is false", !OsAgreement.canContinue(false, true));
        check("canContinue(true, true) is true", OsAgreement.canContinue(true, true));

        String[][] texts = {
            {"TITLE", OsAgreement.TITLE}, {"DRAFT_MARK", OsAgreement.DRAFT_MARK}, {"BODY", OsAgreement.BODY},
            {"AGREE", OsAgreement.AGREE}, {"ACK", OsAgreement.ACK}, {"ACCEPT", OsAgreement.ACCEPT},
            {"VERSION", OsAgreement.VERSION},
            {"CREATE_BOTH_NEED", OsAgreement.CREATE_BOTH_NEED}, {"CREATE_WAIT_TEXT", OsAgreement.CREATE_WAIT_TEXT},
            {"createAgreeText()", OsAgreement.createAgreeText()},
            {"SAVE_ACK_NEED", OsAgreement.SAVE_ACK_NEED}, {"SAVE_WAIT_TEXT", OsAgreement.SAVE_WAIT_TEXT},
        };
        for (String[] t : texts) check(t[0] + " is set", t[1] != null && !t[1].trim().isEmpty());

        // Not styled or titled as a licence over the Apache-2.0 code (legal-fact-pack.md §2.5).
        for (String[] t : texts) {
            String l = lower(t[1]);
            for (String banned : new String[] {"eula", "end user license", "license agreement"}) {
                check(t[0] + " does not contain \"" + banned + "\": " + show(t[1]), !l.contains(banned));
            }
        }

        check("DRAFT_MARK says DRAFT: " + show(OsAgreement.DRAFT_MARK),
                OsAgreement.DRAFT_MARK != null && OsAgreement.DRAFT_MARK.contains("DRAFT"));
        check("BODY names Nowhere Mobile LLC",
                OsAgreement.BODY != null && OsAgreement.BODY.contains("Nowhere Mobile LLC"));

        // The acknowledgement names the passphrase and says no one, Nowhere included, can recover it
        // (legal-fact-pack.md §2.3, legal-checklist.md item 7).
        String ack = lower(OsAgreement.ACK);
        check("ACK names the passphrase: " + show(OsAgreement.ACK), ack.contains("passphrase"));
        check("ACK says no one can recover: " + show(OsAgreement.ACK), ack.contains("no one") && ack.contains("recover"));
        check("ACK names Nowhere: " + show(OsAgreement.ACK), ack.contains("nowhere"));

        // Two separate confirmations: neither text holds the other.
        String agree = OsAgreement.AGREE == null ? "" : OsAgreement.AGREE;
        String ackRaw = OsAgreement.ACK == null ? "" : OsAgreement.ACK;
        check("ACK is not part of AGREE", !agree.contains(ackRaw));
        check("AGREE is not part of ACK", !ackRaw.contains(agree));
        check("AGREE does not name the passphrase: " + show(agree), !lower(agree).contains("passphrase"));

        // BODY keeps to privacy-claims.md §3: the rejected over-claims stay out, the qualified paragraphs stay in.
        String body = lower(OsAgreement.BODY);
        for (String over : new String[] {"nothing of yours", "do not know who you are", "anonymous", "guarantee",
                "cannot be hacked"}) {
            check("BODY does not say \"" + over + "\"", !body.contains(over));
        }
        String b = OsAgreement.BODY == null ? "" : OsAgreement.BODY;
        check("BODY holds the pinned \"What this phone keeps\" paragraph", b.contains(PINNED_KEEPS));
        check("BODY holds the pinned \"What we keep\" paragraph", b.contains(PINNED_WE_SEE));

        // The create form (NWP-20261202-23): the same ACK, behind the same one gate. A null reply is "not read yet":
        // with the gate off, Create waits and re-reads, ticked or not.
        check("CREATE_WAIT, CREATE_ASK and CREATE_GO are distinct", OsAgreement.CREATE_WAIT != OsAgreement.CREATE_ASK
                && OsAgreement.CREATE_ASK != OsAgreement.CREATE_GO && OsAgreement.CREATE_WAIT != OsAgreement.CREATE_GO);
        // Since NWP-20261221-02 (docs/product-decisions.md, 2026-12-01) Create also shows the OS agreement, with its own
        // tick: with the gate showing the text, Create goes on only with BOTH ticks.
        for (boolean a : new boolean[] {false, true}) {
            for (boolean k : new boolean[] {false, true}) {
                check("createStep(null, " + a + ", " + k + ") is CREATE_WAIT while the gate is off",
                        OsAgreement.createStep(null, a, k) == OsAgreement.CREATE_WAIT);
            }
        }
        String[] draftReplies = {"draft", "draft ", " draft\n"};
        String[] otherReplies = {"", " ", "off", "ERR", "ERR unknown command", "DRAFT", "Draft", "drafty"};
        for (String r : draftReplies) {
            check("createStep draft, neither ticked: createStep(" + show(r) + ", false, false) is CREATE_ASK",
                    OsAgreement.createStep(r, false, false) == OsAgreement.CREATE_ASK);
            check("createStep draft, only the acknowledgement: createStep(" + show(r) + ", false, true) is CREATE_ASK",
                    OsAgreement.createStep(r, false, true) == OsAgreement.CREATE_ASK);
            check("createStep draft, only the agreement: createStep(" + show(r) + ", true, false) is CREATE_ASK",
                    OsAgreement.createStep(r, true, false) == OsAgreement.CREATE_ASK);
            check("createStep draft, both ticked: createStep(" + show(r) + ", true, true) is CREATE_GO",
                    OsAgreement.createStep(r, true, true) == OsAgreement.CREATE_GO);
            check("createAckShown(" + show(r) + ", true) is true", OsAgreement.createAckShown(r, true));
        }
        for (String r : otherReplies) {
            for (boolean a : new boolean[] {false, true}) {
                for (boolean k : new boolean[] {false, true}) {
                    check("createStep(" + show(r) + ", " + a + ", " + k + ") is CREATE_GO",
                            OsAgreement.createStep(r, a, k) == OsAgreement.CREATE_GO);
                }
            }
            check("createAckShown(" + show(r) + ", true) is false", !OsAgreement.createAckShown(r, true));
        }
        check("createAckShown(null, true) is false", !OsAgreement.createAckShown(null, true));
        check("createAckShown off create mode: createAckShown(null, false) is false", !OsAgreement.createAckShown(null, false));
        for (String[] set : new String[][] {draftReplies, otherReplies}) {
            for (String r : set) {
                check("createAckShown off create mode: createAckShown(" + show(r) + ", false) is false",
                        !OsAgreement.createAckShown(r, false));
            }
        }
        String cat = OsAgreement.createAckText();
        check("createAckText holds ACK: " + show(cat), cat != null && cat.contains(OsAgreement.ACK));
        check("createAckText holds DRAFT_MARK while showsDraftMark(): " + show(cat),
                !OsAgreement.showsDraftMark() || (cat != null && cat.contains(OsAgreement.DRAFT_MARK)));
        check("createAckText is ACK, a newline and DRAFT_MARK: " + show(cat),
                (OsAgreement.ACK + "\n" + OsAgreement.DRAFT_MARK).equals(cat));
        String cgt = OsAgreement.createAgreeText();
        check("createAgreeText holds TITLE: " + show(cgt), cgt != null && cgt.contains(OsAgreement.TITLE));
        check("createAgreeText holds BODY: " + show(cgt), cgt != null && cgt.contains(OsAgreement.BODY));
        check("createAgreeText starts with DRAFT_MARK while showsDraftMark(): " + show(cgt),
                !OsAgreement.showsDraftMark() || (cgt != null && cgt.startsWith(OsAgreement.DRAFT_MARK)));
        check("createAgreeText is DRAFT_MARK, TITLE and BODY: " + show(cgt), (OsAgreement.DRAFT_MARK + "\n\n"
                + OsAgreement.TITLE + "\n\n" + OsAgreement.BODY).equals(cgt));
        check("createAgreeText does not hold AGREE or ACK (each is its own tick): " + show(cgt), cgt != null
                && !cgt.contains(OsAgreement.AGREE) && !cgt.contains(OsAgreement.ACK));
        check("CREATE_BOTH_NEED is the decided line: " + show(OsAgreement.CREATE_BOTH_NEED),
                "tick both boxes to agree and confirm, then create the profile".equals(OsAgreement.CREATE_BOTH_NEED));
        check("CREATE_BOTH_NEED names both boxes: " + show(OsAgreement.CREATE_BOTH_NEED),
                lower(OsAgreement.CREATE_BOTH_NEED).contains("both boxes"));
        check("CREATE_WAIT_TEXT names the Create profile button: " + show(OsAgreement.CREATE_WAIT_TEXT),
                OsAgreement.CREATE_WAIT_TEXT != null && OsAgreement.CREATE_WAIT_TEXT.contains("Create profile"));
        for (String[] t : new String[][] {{"CREATE_BOTH_NEED", OsAgreement.CREATE_BOTH_NEED},
                {"CREATE_WAIT_TEXT", OsAgreement.CREATE_WAIT_TEXT}, {"SAVE_ACK_NEED", OsAgreement.SAVE_ACK_NEED},
                {"SAVE_WAIT_TEXT", OsAgreement.SAVE_WAIT_TEXT}}) {
            for (String claim : new String[] {"nothing of yours", "do not know who you are", "anonymous", "guarantee",
                    "cannot be hacked", "private", "encrypt", "wipe"}) {
                check(t[0] + " makes no privacy claim (\"" + claim + "\")", !lower(t[1]).contains(claim));
            }
        }

        // Profile's save ceremony (NWP-20261204-09): the same ACK, the same one gate, createStep's rule. A null reply is
        // "not read yet": with the gate off, Save waits and re-reads, ticked or not.
        check("saveStep(null, false) is CREATE_WAIT", OsAgreement.saveStep(null, false) == OsAgreement.CREATE_WAIT);
        check("saveStep(null, true) is CREATE_WAIT", OsAgreement.saveStep(null, true) == OsAgreement.CREATE_WAIT);
        check("saveStep(\"draft\", false) is CREATE_ASK", OsAgreement.saveStep("draft", false) == OsAgreement.CREATE_ASK);
        check("saveStep(\"draft\", true) is CREATE_GO", OsAgreement.saveStep("draft", true) == OsAgreement.CREATE_GO);
        check("saveStep(\" draft\\n\", false) is CREATE_ASK",
                OsAgreement.saveStep(" draft\n", false) == OsAgreement.CREATE_ASK);
        for (String r : new String[] {"off", "", "ERR"}) {
            check("saveStep(" + show(r) + ", false) is CREATE_GO", OsAgreement.saveStep(r, false) == OsAgreement.CREATE_GO);
        }
        // Save shows only the acknowledgement: its rule is createStep's with the agreement taken as ticked.
        for (String[] set : new String[][] {{null}, draftReplies, otherReplies}) {
            for (String r : set) {
                for (boolean t : new boolean[] {false, true}) {
                    check("one rule: saveStep(" + show(r) + ", " + t + ") is createStep(" + show(r) + ", true, " + t + ")",
                            OsAgreement.saveStep(r, t) == OsAgreement.createStep(r, true, t));
                }
            }
        }
        check("saveAckShown(\"draft\") is true", OsAgreement.saveAckShown("draft"));
        for (String r : new String[] {"off", "", null}) {
            check("saveAckShown(" + show(r) + ") is false", !OsAgreement.saveAckShown(r));
        }
        check("SAVE_ACK_NEED names the box and Save: " + show(OsAgreement.SAVE_ACK_NEED),
                lower(OsAgreement.SAVE_ACK_NEED).contains("box")
                        && OsAgreement.SAVE_ACK_NEED != null && OsAgreement.SAVE_ACK_NEED.contains("Save"));
        check("SAVE_WAIT_TEXT names Save: " + show(OsAgreement.SAVE_WAIT_TEXT),
                OsAgreement.SAVE_WAIT_TEXT != null && OsAgreement.SAVE_WAIT_TEXT.contains("Save"));
        for (String[] t : new String[][] {{"SAVE_ACK_NEED", OsAgreement.SAVE_ACK_NEED},
                {"SAVE_WAIT_TEXT", OsAgreement.SAVE_WAIT_TEXT}}) {
            check(t[0] + " holds no \"&\": " + show(t[1]), t[1] != null && !t[1].contains("&"));
        }

        // NWP-20261224-12: FirstBootScreen. The expected values are written out, row by row, from the backlog row's fix;
        // they are not computed through the class.
        check("FirstBootScreen constants are NONE 0, ENROL 1, COVER 2, FIRST_RUN 3, STORE_HINT 4",
                FirstBootScreen.NONE == 0 && FirstBootScreen.ENROL == 1 && FirstBootScreen.COVER == 2
                        && FirstBootScreen.FIRST_RUN == 3 && FirstBootScreen.STORE_HINT == 4);
        // atStart(secretSet, firstRunDone, switchingIn): every combination.
        int[][] atStart = {
                // secretSet, firstRunDone, switchingIn, want
                {0, 0, 0, FirstBootScreen.COVER},   // a fresh phone: the plain cover, never the enrol screen
                {0, 1, 0, FirstBootScreen.ENROL},   // first run done, no secret: the enrol screen at once, as before
                {0, 0, 1, FirstBootScreen.NONE},    // a switch-in relaunch draws nothing
                {0, 1, 1, FirstBootScreen.NONE},
                {1, 0, 0, FirstBootScreen.NONE},    // a secret is set: nothing to heal
                {1, 1, 0, FirstBootScreen.NONE},
                {1, 0, 1, FirstBootScreen.NONE},
                {1, 1, 1, FirstBootScreen.NONE},
        };
        for (int[] c : atStart) {
            int got = FirstBootScreen.atStart(c[0] == 1, c[1] == 1, c[2] == 1);
            check("atStart(secretSet " + (c[0] == 1) + ", firstRunDone " + (c[1] == 1) + ", switchingIn " + (c[2] == 1)
                    + ") is " + c[3] + ", got " + got, got == c[3]);
        }
        // afterStore(configuredNo, firstRunDone, secretSet, coverUp): every combination.
        int[][] afterStore = {
                // configuredNo, firstRunDone, secretSet, coverUp, want
                {1, 0, 0, 1, FirstBootScreen.FIRST_RUN},  // a fresh phone under the cover: first run replaces it
                {1, 0, 0, 0, FirstBootScreen.FIRST_RUN},
                {1, 0, 1, 1, FirstBootScreen.FIRST_RUN},
                {1, 0, 1, 0, FirstBootScreen.FIRST_RUN},  // a secret and no store, first run not done: as before
                {1, 1, 0, 1, FirstBootScreen.STORE_HINT}, // first run done: never first run again
                {1, 1, 0, 0, FirstBootScreen.STORE_HINT},
                {1, 1, 1, 1, FirstBootScreen.STORE_HINT},
                {1, 1, 1, 0, FirstBootScreen.STORE_HINT},
                {0, 0, 0, 1, FirstBootScreen.ENROL},      // THE P0 CASE: a baked store (or no answer) under the cover
                {0, 1, 0, 1, FirstBootScreen.ENROL},
                {0, 0, 0, 0, FirstBootScreen.NONE},       // no cover: the enrol screen is already up, or a switch-in
                {0, 1, 0, 0, FirstBootScreen.NONE},
                {0, 0, 1, 1, FirstBootScreen.NONE},       // a secret was set meanwhile: the gate may stand
                {0, 1, 1, 1, FirstBootScreen.NONE},
                {0, 0, 1, 0, FirstBootScreen.NONE},
                {0, 1, 1, 0, FirstBootScreen.NONE},
        };
        for (int[] c : afterStore) {
            int got = FirstBootScreen.afterStore(c[0] == 1, c[1] == 1, c[2] == 1, c[3] == 1);
            check("afterStore(configuredNo " + (c[0] == 1) + ", firstRunDone " + (c[1] == 1) + ", secretSet "
                    + (c[2] == 1) + ", coverUp " + (c[3] == 1) + ") is " + c[4] + ", got " + got, got == c[4]);
        }
        check("the cover with no secret and no configured=no (a baked store, or no answer) is ENROL, never NONE: the "
                + "gate never stands without an owner secret (NWP-20260903-10)",
                FirstBootScreen.afterStore(false, false, false, true) == FirstBootScreen.ENROL);

        if (failures > 0) {
            System.err.println("  " + failures + " case(s) failed");
            System.exit(1);
        }
        System.out.println("  cases ok");
    }
}
