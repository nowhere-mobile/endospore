package com.nowhere.chooser;

/**
 * The first-boot OS agreement screen: its one gate and its text (NWP-20261114-11). Decided in
 * docs/product-decisions.md, 2026-10-24: the screen is built now, with DRAFT text, on beta-ring images only, behind one
 * gate whose flip waits for counsel's review of the screen and the text together. Backlog row: "The first-boot OS
 * agreement screen (Nowhere Mobile LLC), with DRAFT text and the affirmative lost-passphrase acknowledgement, shown on
 * beta-ring images only behind one gate".
 *
 * <p>The ring signal (NWP-20261114-13): beta-setup and, since NWP-20261221-02, beta bake
 * {@code NOWHERE_OS_AGREEMENT=draft}, and the daemon's {@code GET-OS-AGREEMENT} answers {@code draft} or {@code off}.
 * A prod/stable image bakes no ring, so it answers {@code off}. {@link #shouldShow} takes only an exact {@code draft}
 * (after a trim) while the gate is off, so null, "", {@code off}, an {@code ERR} reply or a daemon without the verb all
 * hide the screen. Every failure hides the DRAFT text; no failure shows it.
 *
 * <p>What the text is (docs/legal-fact-pack.md §2.3, §2.5, §8; docs/legal-checklist.md item 7): disclaimers, service
 * terms and what the phone does and does not keep, from Nowhere Mobile LLC. It is NOT styled or titled as a licence over
 * the code: the OS source is already Apache-2.0, and a second licence on top invites a conflict. The lost-passphrase
 * acknowledgement ({@link #ACK}) is its own confirmation, never one sentence with {@link #AGREE}. Every claim stays
 * inside docs/privacy-claims.md §3, with its qualifier in the same paragraph (§4 rule 2).
 *
 * <p>Pure, java.lang only, so {@code test-os-agreement-java.sh} compiles it as-is with its cases. The model for one
 * gate in one file is nowhere-cloud's COPY GATE ({@code cmd/storefront/copygates.go}).
 */
final class OsAgreement {
    private OsAgreement() {}

    // ---- THE GATE ------------------------------------------------------------------------------------------------
    // PRODUCTION_APPROVED is the one switch. It is false: only a beta-ring image (GET-OS-AGREEMENT = draft) shows the
    // screen, and it shows the DRAFT mark. To flip it, open its own PR that changes this one line. That PR cites where
    // counsel's approval of the screen AND the text together is recorded (backlog §D, "Draft the OS and storefront
    // agreements for counsel review"). The same PR removes the DRAFT mark and puts the approved text in place of the
    // draft text below. There is no other flip: not the ring key, not an env var, not a runtime flag, not a build tag.
    static final boolean PRODUCTION_APPROVED = false;

    /** The version of the text. The device records it on accept, and asks again when it changes. */
    static final String VERSION = "draft-1";

    /** True when the first-run flow shows the screen, for the daemon's GET-OS-AGREEMENT reply. */
    static boolean shouldShow(String daemonReply) {
        return PRODUCTION_APPROVED || (daemonReply != null && "draft".equals(daemonReply.trim()));
    }

    /** True while the text is not approved: the screen shows {@link #DRAFT_MARK} at its top. */
    static boolean showsDraftMark() {
        return !PRODUCTION_APPROVED;
    }

    /** Setup goes on only with both confirmations: the agreement AND the lost-passphrase acknowledgement. */
    static boolean canContinue(boolean accepted, boolean acknowledged) {
        return accepted && acknowledged;
    }

    // ---- CREATE (NWP-20261202-23) --------------------------------------------------------------------------------
    // docs/product-decisions.md, 2026-11-10, "Create offers to finish setting up Google Play after the first
    // switch-in, asks for the lost-passphrase acknowledgement at every Create, and shows the OS agreement at Create at
    // least on rental phones", item 2: Create asks for the same separate, affirmative acknowledgement (ACK) before the
    // profile is made, with the same DRAFT text and behind the same one gate (PRODUCTION_APPROVED). No second flip.
    // Nothing about the acknowledgement is recorded, sent or logged.
    //
    // NWP-20261221-02: docs/product-decisions.md, 2026-12-01, "every legal-acceptance screen is built now with DRAFT
    // words behind its gate; the OS agreement shows at every Create on every phone, and the storefront checkout gets its
    // acknowledgement": Create also shows the OS agreement (createAgreeText) with its own tick (AGREE), above the
    // acknowledgement, behind the same one gate. Create goes on only with BOTH ticks. Nothing about either tick is
    // recorded, sent or logged.
    static final int CREATE_WAIT = 0, CREATE_ASK = 1, CREATE_GO = 2;

    /** What a Create tap does: with the gate showing the text, go on only when the agreement AND the acknowledgement
     *  are ticked. A null reply means the gate was not read yet: with the gate off, wait and re-read. */
    static int createStep(String gateReply, boolean agreed, boolean acknowledged) {
        if (gateReply == null) {
            return PRODUCTION_APPROVED ? (agreed && acknowledged ? CREATE_GO : CREATE_ASK) : CREATE_WAIT;
        }
        return shouldShow(gateReply) ? (agreed && acknowledged ? CREATE_GO : CREATE_ASK) : CREATE_GO;
    }

    /** True when the create form shows the agreement text and both boxes: create mode, and the gate shows the text. */
    static boolean createAckShown(String gateReply, boolean createMode) {
        return createMode && shouldShow(gateReply);
    }

    /** The box's text: {@link #ACK}, and the DRAFT mark under it while the text is not approved. */
    static String createAckText() {
        return showsDraftMark() ? ACK + "\n" + DRAFT_MARK : ACK;
    }

    /** The agreement text above the create form's agreement box: {@link #TITLE} and {@link #BODY}, with the DRAFT mark
     *  first while the text is not approved. */
    static String createAgreeText() {
        String text = TITLE + "\n\n" + BODY;
        return showsDraftMark() ? DRAFT_MARK + "\n\n" + text : text;
    }

    // ---- SAVE (NWP-20261204-09) ----------------------------------------------------------------------------------
    // docs/product-decisions.md, 2026-11-10, "three answers to harvest 63: a claim lapses after 60 minutes, the
    // lost-passphrase acknowledgement also guards Profile's save, and a "None" default app roams in a later slice",
    // answer 2: Profile's save ceremony asks for the same acknowledgement (ACK) before a device-local profile is saved
    // to the store (PROMOTE2), with the same DRAFT text and behind the same one gate (PRODUCTION_APPROVED). One rule:
    // saveStep is createStep, with its codes. No second flip. Nothing about the acknowledgement is recorded, sent or
    // logged. Save shows only the acknowledgement (the 2026-12-01 decision changes Create only), so the agreement is
    // passed as ticked and Save keeps its rule.

    /** What a Save tap does: {@link #createStep}'s rule with the agreement taken as ticked, and its codes. */
    static int saveStep(String gateReply, boolean acknowledged) {
        return createStep(gateReply, true, acknowledged);
    }

    /** True when the save ceremony shows the acknowledgement box: the gate shows the text. */
    static boolean saveAckShown(String gateReply) {
        return shouldShow(gateReply);
    }

    // ---- THE TEXT (DRAFT) ----------------------------------------------------------------------------------------
    static final String TITLE = "Before you set up this phone";

    static final String DRAFT_MARK = "DRAFT -- not yet reviewed by counsel. This text will change.";

    static final String BODY_FROM =
            "These terms are from Nowhere Mobile LLC, which makes the nowhere operating system on this phone.";
    // BODY_KEEPS and BODY_WE_SEE carry their qualifiers (docs/privacy-claims.md §3 and §4 rule 2); the cases pin them.
    static final String BODY_KEEPS = "What this phone keeps. Your profiles are not kept on this phone. At sign-in, "
            + "your profile comes back from your store. At sign-out or power-off, the phone wipes it. Some phone "
            + "settings stay on the phone, for example which SIM is tied to which profile.";
    static final String BODY_WE_SEE = "What we keep. There are no accounts. We see only encrypted pieces of your data, "
            + "their sizes, and when and from which network address they are stored. We cannot read them.";
    static final String BODY_PASSPHRASE = "Your passphrase. Your passphrase makes the key to your data. We keep no copy "
            + "of it and we cannot reset it. You also get a 12-word recovery code when you make a profile.";
    static final String BODY_SOFTWARE = "The software. The source code of this operating system is public under the "
            + "Apache-2.0 terms. These terms do not change the rights that those terms give you.";
    static final String BODY_WARRANTY = "No warranty. The phone and the service are given as they are, without "
            + "warranty, to the extent the law allows. This does not remove rights that the law of your country gives "
            + "you and that cannot be waived.";

    static final String BODY = BODY_FROM + "\n\n" + BODY_KEEPS + "\n\n" + BODY_WE_SEE + "\n\n" + BODY_PASSPHRASE
            + "\n\n" + BODY_SOFTWARE + "\n\n" + BODY_WARRANTY;

    /** The first confirmation: the terms above. */
    static final String AGREE = "I have read these terms and I agree to them.";

    /** The second confirmation, on its own control: a lost passphrase cannot be recovered by anyone. */
    static final String ACK = "I understand that if I lose my passphrase and my 12-word recovery code, no one can "
            + "recover my data. Not nowhere, and not anyone else.";

    static final String ACCEPT = "Agree and continue";

    /** Create refused: the agreement box or the acknowledgement box is not ticked (DRAFT). */
    static final String CREATE_BOTH_NEED = "tick both boxes to agree and confirm, then create the profile";

    /** Create refused: the gate is not read yet (DRAFT). */
    static final String CREATE_WAIT_TEXT = "one moment, then tap Create profile again";

    /** Save refused: the box is not ticked (DRAFT). */
    static final String SAVE_ACK_NEED = "tick the box to confirm you understand, then tap Save";

    /** Save refused: the gate is not read yet (DRAFT). */
    static final String SAVE_WAIT_TEXT = "one moment, then tap Save again";
}
