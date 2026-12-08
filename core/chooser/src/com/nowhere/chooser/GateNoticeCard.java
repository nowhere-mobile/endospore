package com.nowhere.chooser;

import java.util.ArrayList;
import java.util.Collections;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/** NWP-20261220-24: the rows of the gate's "While you were away" card (pure, java.util only). The card replaces the one
 *  line ChooserActivity.summarize drew in the B3 chip: it groups the same entries the same way (per line label, in
 *  first-seen order, then per kind: missed calls, incoming calls, messages, the loss notice) but gives each group its
 *  own row, so ChooserActivity can draw an icon for the row's kind. It shows up to MAX_ROWS rows and counts the rest
 *  for "+N more".
 *
 *  Each entry is one of ChooserActivity.telNotices: {line label, "call" (a missed call) | "incoming" | "message",
 *  count (the notice's running nowhere_count), "true" for a loss notice, the single-notice text, ...}. Fields 5-7
 *  belong to NoticeTap and LossNoticeStamp; this class does not read them.
 *
 *  The text is content-free, the same words summarize builds: a row names its line label and the kind and count,
 *  never a number, a body or a sender. The one exception is the one summarize makes: exactly ONE notice that stands
 *  for ONE event shows its own text (field 4: the title and the opted-in "From <number>" line, #146). */
final class GateNoticeCard {
    private GateNoticeCard() {}

    static final String HEADER = "While you were away";
    static final int MAX_ROWS = 3;

    /** A row's kind. The icon follows it: a call icon for MISSED and INCOMING, the message glyph for MESSAGE, the
     *  warning glyph for LOSS. A loss notice is LOSS whatever its field 1. */
    static final String MISSED = "call", INCOMING = "incoming", MESSAGE = "message", LOSS = "loss";
    private static final String[] ORDER = {MISSED, INCOMING, MESSAGE, LOSS};

    /** One row: the line label, the kind, the text to show and the entries it groups (LossNoticeStamp reads them). */
    static final class Row {
        final String label, kind, text;
        final List<String[]> entries;

        Row(String label, String kind, String text, List<String[]> entries) {
            this.label = label;
            this.kind = kind;
            this.text = text;
            this.entries = entries;
        }
    }

    /** The card: count is the number of notices (entries, not events and not rows), header the header line, rows at
     *  most MAX_ROWS of them, more the rows past those. count 0 means no card. */
    static final class Card {
        final int count;
        final String header;
        final List<Row> rows;
        final int more;

        Card(int count, String header, List<Row> rows, int more) {
            this.count = count;
            this.header = header;
            this.rows = rows;
            this.more = more;
        }
    }

    /** The header line for count notices: "While you were away · 3". */
    static String header(int count) {
        return HEADER + " · " + count;
    }

    /** The overflow line for more rows past MAX_ROWS: "+1 more". */
    static String moreText(int more) {
        return "+" + more + " more";
    }

    /** The card for notices. A null or empty list, or one of null entries only, gives count 0, no rows and more 0. The
     *  input is not changed, and a later change to it does not change the card. */
    static Card rows(List<String[]> notices) {
        ArrayList<String[]> in = new ArrayList<>();
        if (notices != null) for (String[] n : notices) if (n != null) in.add(n.clone());
        if (in.isEmpty()) return new Card(0, header(0), Collections.<Row>emptyList(), 0);
        ArrayList<Row> all = new ArrayList<>();
        if (in.size() == 1 && "1".equals(field(in.get(0), 2))) {
            String[] n = in.get(0);
            all.add(new Row(field(n, 0), kindOf(n), field(n, 4), Collections.unmodifiableList(in)));
        } else {
            // label -> kind -> the entries of that line and kind, both in the order the row list needs
            LinkedHashMap<String, Map<String, List<String[]>>> byLine = new LinkedHashMap<>();
            for (String[] n : in) {
                Map<String, List<String[]>> kinds = byLine.get(field(n, 0));
                if (kinds == null) {
                    kinds = new LinkedHashMap<>();
                    for (String k : ORDER) kinds.put(k, new ArrayList<String[]>());
                    byLine.put(field(n, 0), kinds);
                }
                kinds.get(kindOf(n)).add(n);
            }
            for (Map.Entry<String, Map<String, List<String[]>>> line : byLine.entrySet()) {
                for (String k : ORDER) {
                    List<String[]> es = line.getValue().get(k);
                    if (es.isEmpty()) continue;
                    int events = 0;
                    for (String[] n : es) events += countOf(n);
                    String label = line.getKey();
                    String text = (label.isEmpty() ? "" : label + " — ") + kindText(k, events);
                    all.add(new Row(label, k, text, Collections.unmodifiableList(es)));
                }
            }
        }
        int shown = Math.min(MAX_ROWS, all.size());
        return new Card(in.size(), header(in.size()), Collections.unmodifiableList(new ArrayList<>(all.subList(0, shown))),
                all.size() - shown);
    }

    /** The words summarize uses for events of kind k, counted by events. */
    static String kindText(String k, int events) {
        if (MISSED.equals(k)) return events == 1 ? "Missed call" : events + " missed calls";
        if (INCOMING.equals(k)) return events == 1 ? "Incoming call" : events + " incoming calls";
        if (LOSS.equals(k)) return events == 1 ? "1 may not have been saved" : events + " may not have been saved";
        return events == 1 ? "New message" : events + " new messages";
    }

    /** LOSS for a loss notice; else MISSED or INCOMING for a call, and MESSAGE for anything else (as summarize). */
    private static String kindOf(String[] n) {
        if ("true".equals(field(n, 3))) return LOSS;
        String k = field(n, 1);
        if (MISSED.equals(k)) return MISSED;
        if (INCOMING.equals(k)) return INCOMING;
        return MESSAGE;
    }

    private static int countOf(String[] n) {
        try { return Math.max(1, Integer.parseInt(field(n, 2).trim())); } catch (NumberFormatException e) { return 1; }
    }

    private static String field(String[] n, int i) {
        return i < n.length && n[i] != null ? n[i] : "";
    }
}
