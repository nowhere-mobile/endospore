package com.nowhere.chooser;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.view.View;

/**
 * NWP-20261213-04: the Apps tab's "⋯" button (docs/product-decisions.md, 2026-11-20, the Profile redesign's Apps
 * bullet). A 44dp circle in the palette's fieldBg with a 1dp buttonLn ring, and three dots of radius 1.8 at 5,12,
 * 12,12 and 19,12 of a 24-unit box drawn 20dp, centred, in secondary. Drawn in code from GatePalette.active(), so it
 * follows the look and holds no colour of its own. ProfileActivity sets its tap and its content description.
 */
final class AppsMenuButton extends View {
    private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint ring = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint dot = new Paint(Paint.ANTI_ALIAS_FLAG);

    AppsMenuButton(Context ctx) {
        super(ctx);
        setClickable(true);
        setFocusable(true);
        fill.setStyle(Paint.Style.FILL);
        ring.setStyle(Paint.Style.STROKE);
        dot.setStyle(Paint.Style.FILL);
    }

    @Override
    protected void onDraw(Canvas c) {
        GatePalette p = GatePalette.active();
        float d = getResources().getDisplayMetrics().density;
        float w = getWidth(), h = getHeight();
        float cx = w / 2f, cy = h / 2f;
        float stroke = 1f * d;
        float r = Math.min(w, h) / 2f;
        fill.setColor(p.fieldBg);
        c.drawCircle(cx, cy, r, fill);
        ring.setColor(p.buttonLn);
        ring.setStrokeWidth(stroke);
        c.drawCircle(cx, cy, r - stroke / 2f, ring);
        // The glyph: a 24-unit box drawn 20dp, centred.
        float s = 20f * d / 24f;
        float ox = cx - 12f * s, oy = cy - 12f * s;
        dot.setColor(p.secondary);
        c.drawCircle(ox + 5f * s, oy + 12f * s, 1.8f * s, dot);
        c.drawCircle(ox + 12f * s, oy + 12f * s, 1.8f * s, dot);
        c.drawCircle(ox + 19f * s, oy + 12f * s, 1.8f * s, dot);
    }
}
