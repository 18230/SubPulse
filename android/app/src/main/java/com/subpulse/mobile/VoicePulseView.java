package com.subpulse.mobile;

import android.content.Context;
import android.graphics.*;
import android.view.View;

/** Compact animated equalizer bars for live voice input status. */
final class VoicePulseView extends View {
    private static final int BAR_COUNT = 5;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final float density;
    private final float[] weights = {0.55f, 0.85f, 1.0f, 0.85f, 0.55f};
    private float smoothLevel;
    private String phase = "idle";
    private long startMs = System.currentTimeMillis();
    private boolean animating;

    VoicePulseView(Context context) {
        super(context);
        density = context.getResources().getDisplayMetrics().density;
        paint.setStyle(Paint.Style.FILL);
    }

    void setState(String nextPhase) {
        String resolved = nextPhase == null ? "idle" : nextPhase;
        boolean active = "connecting".equals(resolved) || "listening".equals(resolved) ||
            "return".equals(resolved) || "speaking".equals(resolved) || "processing".equals(resolved);
        phase = resolved;
        if (active && !animating) {
            animating = true;
            startMs = System.currentTimeMillis();
            postInvalidateOnAnimation();
        } else if (!active) {
            animating = false;
            smoothLevel = 0f;
            invalidate();
        } else {
            invalidate();
        }
    }

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        if (animating) postInvalidateOnAnimation();
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float w = getWidth(), h = getHeight();
        if (w <= 0 || h <= 0) return;
        float barW = Math.max(density * 3.5f, w / 11f);
        float gap = barW * 0.9f;
        float totalW = BAR_COUNT * barW + (BAR_COUNT - 1) * gap;
        float left = (w - totalW) * 0.5f;
        float midY = h * 0.5f;
        float maxH = h * 0.86f;
        float minH = barW * 1.1f;

        double t = (System.currentTimeMillis() - startMs) / 1000.0;
        float targetLevel = CaptionService.micLevel;
        smoothLevel += (targetLevel - smoothLevel) * 0.35f;

        int color;
        switch (phase) {
            case "connecting": color = 0xffd98a1c; break;
            case "listening": color = 0xff0c8a70; break;
            case "speaking": color = 0xff0aa07d; break;
            case "return": color = 0xff0b6b5a; break;
            case "processing": color = 0xff0b6b5a; break;
            case "cancel": color = 0xff0b6b5a; break;
            case "done": color = 0xff0b6b5a; break;
            default: color = 0xffc2ceca; break;
        }
        paint.setColor(color);

        for (int i = 0; i < BAR_COUNT; i++) {
            float ratio;
            switch (phase) {
                case "connecting":
                    ratio = 0.22f + 0.38f * (float) (0.5 + 0.5 * Math.sin(t * 5.0 - i * 0.7));
                    break;
                case "listening":
                    ratio = 0.20f + 0.22f * (float) (0.5 + 0.5 * Math.sin(t * 2.8 - i * 0.55));
                    break;
                case "return":
                case "speaking":
                    float ripple = 0.82f + 0.18f * (float) Math.sin(t * 14.0 + i * 1.3);
                    ratio = Math.min(1f, Math.max(0.18f, smoothLevel * 1.35f * weights[i] * ripple + 0.18f));
                    break;
                case "processing":
                    ratio = 0.24f + 0.52f * (float) (0.5 + 0.5 * Math.sin(t * 7.5 - i * 0.9));
                    break;
                case "cancel":
                    ratio = 0.24f;
                    break;
                case "done":
                    ratio = 0.30f;
                    break;
                default:
                    ratio = 0.16f;
                    break;
            }
            float bh = minH + (maxH - minH) * ratio;
            float x0 = left + i * (barW + gap);
            float y0 = midY - bh * 0.5f;
            float r = barW * 0.5f;
            canvas.drawRoundRect(x0, y0, x0 + barW, y0 + bh, r, r, paint);
        }

        if (animating && isAttachedToWindow() && getVisibility() == VISIBLE) {
            postInvalidateDelayed(33);
        }
    }
}
