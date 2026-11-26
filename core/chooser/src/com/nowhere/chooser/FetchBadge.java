package com.nowhere.chooser;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.view.View;

/**
 * NWP-20261213-04: the small download badge on a Your apps icon whose tap fetches the app (docs/product-decisions.md,
 * 2026-11-20, the Profile redesign's Apps bullet: "An icon whose tap would fetch the app is drawn faded with a small
 * download badge"). A 16dp circle in the palette's bg with a 1dp accent ring, holding a 10dp down arrow in accent:
 * M12 5v12 and M6 12l6 6 6-6 of a 24-unit box, stroke 3, round caps. Drawn in code from GatePalette.active(), so it
 * follows the look and holds no colour of its own. Decorative: the icon under it keeps the tap and its description.
 */
final class FetchBadge extends View {
    private final Paint fill = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint ring = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint arrow = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path path = new Path();

    FetchBadge(Context ctx) {
        super(ctx);
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        setClickable(false);
        setFocusable(false);
        fill.setStyle(Paint.Style.FILL);
        ring.setStyle(Paint.Style.STROKE);
        arrow.setStyle(Paint.Style.STROKE);
        arrow.setStrokeCap(Paint.Cap.ROUND);
        arrow.setStrokeJoin(Paint.Join.ROUND);
    }

    @Override
    protected void onDraw(Canvas c) {
        GatePalette p = GatePalette.active();
        float d = getResources().getDisplayMetrics().density;
        float w = getWidth(), h = getHeight();
        float cx = w / 2f, cy = h / 2f;
        float stroke = 1f * d;
        float r = Math.min(w, h) / 2f;
        fill.setColor(p.bg);
        c.drawCircle(cx, cy, r, fill);
        ring.setColor(p.accent);
        ring.setStrokeWidth(stroke);
        c.drawCircle(cx, cy, r - stroke / 2f, ring);
        // The arrow: a 24-unit box drawn 10dp, centred.
        float s = 10f * d / 24f;
        float ox = cx - 12f * s, oy = cy - 12f * s;
        arrow.setColor(p.accent);
        arrow.setStrokeWidth(3f * s);
        path.reset();
        path.moveTo(ox + 12f * s, oy + 5f * s);
        path.lineTo(ox + 12f * s, oy + 17f * s);
        path.moveTo(ox + 6f * s, oy + 12f * s);
        path.lineTo(ox + 12f * s, oy + 18f * s);
        path.lineTo(ox + 18f * s, oy + 12f * s);
        c.drawPath(path, arrow);
    }
}
