package com.nowhere.chooser;

/**
 * NWP-20270101-18: when the gate's two-item rows stack (java.lang only, so it runs under javac).
 *
 * The gate has two rows with two items side by side: "Create a profile" left of "Trouble signing in?", and the
 * footnote left of Emergency call. The start item took what the end item left (weight 1). At the largest font and
 * display size the end item kept its whole width, so the start item had a few letters a line and broke its words.
 *
 * Each item's natural width is the width of its text on one line. When the two together fit the row, they stay side
 * by side as before. When they do not fit, the row stacks them: the end item goes under the start item, and each item
 * gets the full row. An item then wraps only between whole words, because no other item takes its room.
 *
 * All values are pixels. availW is the row's width less its padding; zero or less means the row is not measured yet,
 * and the row stays side by side.
 */
final class GateFit {
    private GateFit() {}

    /** True when the two items, each on one line, are wider than the row together. */
    static boolean stacks(int startW, int endW, int availW) {
        if (availW <= 0) return false;
        return startW + endW > availW;
    }
}
