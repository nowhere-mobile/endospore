package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * NWP-20261211-10: the B3 gate's "Trouble signing in?" sheet (docs/product-decisions.md 2026-11-20, "the gate is
 * redesigned as B3"). One link on the gate replaces "Forgot your passphrase?" and "Restore from another device"; the
 * two open from this sheet with their words and destinations unchanged. Restore is offered only with the multi-device
 * flag on, as its link was. A tap's index is FORGOT (0) or RESTORE (1). No option is current.
 *
 * Pure java.util so core/vendor-common/bin/test-gate-b3-java.sh compiles it off the build host.
 */
final class GateTroubleSheet {
    private GateTroubleSheet() {}

    static final String TITLE = "Trouble signing in?";
    static final String FORGOT = "Forgot your passphrase?";
    static final String RESTORE = "Restore from another device";
    static final int FORGOT_INDEX = 0;
    static final int RESTORE_INDEX = 1;

    /** Forgot first; Restore second, only when multiDevice. */
    static PopupSheet.Picker model(boolean multiDevice) {
        List<PopupSheet.Option> options = new ArrayList<>();
        options.add(new PopupSheet.Option(FORGOT, Collections.<String>emptyList(), "", false));
        if (multiDevice) options.add(new PopupSheet.Option(RESTORE, Collections.<String>emptyList(), "", false));
        return new PopupSheet.Picker(TITLE, options);
    }
}
