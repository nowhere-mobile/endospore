package com.nowhere.chooser;

import java.util.Arrays;
import java.util.Collections;

/**
 * NWP-20261211-21: the gate's two report popups as PopupSheet models (docs/backlog.md, "Seven popups are still plain
 * dialogs, outside the bottom-sheet design: ...", slice D01a). What's sent and Report sent were AlertDialogs in
 * ChooserActivity.buildReportScreen and renderGateReportResult. No word changed: What's sent keeps its title and its
 * Close, and Report sent is today's gate message split into Profile's approved SENT_* words (ReportRepairSheets) plus
 * the gate's own KEPT line, with the gate's Done. The sending and failure sheets are ReportRepairSheets.sending() and
 * failed(reply), as Profile's report uses.
 *
 * Pure java.util so a javac suite can compile it off the build host
 * (core/vendor-common/bin/test-gate-report-sheet-java.sh).
 */
final class GateReportSheets {
    private GateReportSheets() {}

    static final String WHATS_SENT = "What's sent";
    static final String CLOSE = "Close";
    /** The gate's sentence: its tickets are kept in the report screen's list (deviceTicketRows). */
    static final String KEPT = "It's also kept in this screen's list.";
    static final String DONE = "Done";

    /** Routine, no context and no line: the caller's preview goes in the slot. Slot 0 (green Close) only closes it. */
    static PopupSheet.Confirm whatsSent() {
        return new PopupSheet.Confirm(PopupSheet.Tone.ROUTINE, WHATS_SENT, "",
                Collections.<PopupSheet.Line>emptyList(),
                Arrays.asList(new PopupSheet.Button(CLOSE, PopupSheet.Style.GREEN_FILLED)));
    }

    /** Routine notice with the reference the support gateway returned. Slot 0 (green Done) closes it, and the caller's
     *  action redraws the report screen so the new ticket shows in its list. */
    static PopupSheet.Confirm reportSent(String ticket) {
        return new PopupSheet.Confirm(PopupSheet.Tone.ROUTINE, ReportRepairSheets.SENT_TITLE,
                ReportRepairSheets.SENT_CONTEXT_START + ticket + ReportRepairSheets.SENT_CONTEXT_END,
                Arrays.asList(
                        new PopupSheet.Line(KEPT, null),
                        new PopupSheet.Line(ReportRepairSheets.SENT_LINE_1, null),
                        new PopupSheet.Line(ReportRepairSheets.SENT_LINE_2, null)),
                Arrays.asList(new PopupSheet.Button(DONE, PopupSheet.Style.GREEN_FILLED)));
    }
}
