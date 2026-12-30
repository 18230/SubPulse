package com.subpulse.mobile;

import android.content.Context;
import android.graphics.*;
import android.view.View;

/** Clean WeChat-style circular hold-to-talk button with animated mic halo and slide-to-cancel state. */
final class HoldToTalkButton extends View {
    private final Paint circlePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint haloPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint ringPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint iconPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final float density;

    private boolean pressedState;
    private boolean cancelState;
    private boolean finishingState;
    private boolean enabledState = true;
    private float smoothLevel;
    private float pressScale = 1f;
    private long startMs = System.currentTimeMillis();
    private boolean animating;

    HoldToTalkButton(Context context) {
        super(context);
        density = context.getResources().getDisplayMetrics().density;
        circlePaint.setStyle(Paint.Style.FILL);
        haloPaint.setStyle(Paint.Style.FILL);
        ringPaint.setStyle(Paint.Style.STROKE);
        ringPaint.setStrokeWidth(density * 2f);
        iconPaint.setStyle(Paint.Style.STROKE);
        iconPaint.setStrokeCap(Paint.Cap.ROUND);
        iconPaint.setStrokeJoin(Paint.Join.ROUND);
        setClickable(true);
        setFocusable(true);
        setContentDescription("按住说话，松开完成输入");
    }

    void setVisualState(boolean pressed, boolean cancel, boolean finishing, boolean enabled) {
        this.pressedState = pressed;
        this.cancelState = cancel;
        this.finishingState = finishing;
        this.enabledState = enabled;
        boolean shouldAnimate = pressed || finishing;
        if (shouldAnimate && !animating) {
            animating = true;
            startMs = System.currentTimeMillis();
            postInvalidateOnAnimation();
        } else if (!shouldAnimate) {
            animating = false;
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
        float cx = w * 0.5f, cy = h * 0.5f;
        float maxRadius = Math.min(w, h) * 0.48f;
        float baseRadius = maxRadius * 0.66f;

        float targetScale = pressedState ? 0.94f : 1f;
        pressScale += (targetScale - pressScale) * 0.35f;

        float levelTarget = (pressedState && !cancelState) ? CaptionService.micLevel : 0f;
        smoothLevel += (levelTarget - smoothLevel) * 0.32f;

        double t = (System.currentTimeMillis() - startMs) / 1000.0;

        int fillColor;
        int haloColor;
        int ringColor;
        if (!enabledState) {
            fillColor = 0xffb8c5c1;
            haloColor = 0x18000000;
            ringColor = 0x00000000;
        } else if (pressedState && cancelState) {
            fillColor = 0xffd14343;
            haloColor = 0x2ed14343;
            ringColor = 0x66d14343;
        } else if (pressedState) {
            fillColor = 0xff0c8a70;
            haloColor = 0x280c8a70;
            ringColor = 0x550c8a70;
        } else if (finishingState) {
            fillColor = 0xff2b6cb0;
            haloColor = 0x222b6cb0;
            ringColor = 0x442b6cb0;
        } else {
            fillColor = 0xff0b6b5a;
            haloColor = 0x180b6b5a;
            ringColor = 0x2e0b6b5a;
        }

        // Outer ambient halo / live voice ripple
        float breath = (pressedState || finishingState) ? (float) (0.5 + 0.5 * Math.sin(t * 4.5)) : 0f;
        float haloRadius = baseRadius * (1.18f + breath * 0.14f + smoothLevel * 0.28f);
        haloPaint.setColor(haloColor);
        canvas.drawCircle(cx, cy, Math.min(maxRadius, haloRadius), haloPaint);

        if (pressedState || finishingState) {
            float pulsePhase = (float) ((t * 1.15) % 1.0);
            float rippleR = baseRadius * (1.0f + pulsePhase * 0.44f);
            int rippleAlpha = Math.round((1f - pulsePhase) * 90f);
            ringPaint.setColor((ringColor & 0x00ffffff) | (rippleAlpha << 24));
            canvas.drawCircle(cx, cy, Math.min(maxRadius, rippleR), ringPaint);
        } else {
            ringPaint.setColor(ringColor);
            canvas.drawCircle(cx, cy, baseRadius * 1.11f, ringPaint);
        }

        // Main circular button body with subtle depth ring
        float r = baseRadius * pressScale;
        circlePaint.setColor(0x14000000);
        canvas.drawCircle(cx, cy + density * 2.5f, r, circlePaint);
        circlePaint.setColor(fillColor);
        canvas.drawCircle(cx, cy, r, circlePaint);

        // Crisp vector microphone icon (or X when sliding to cancel)
        float u = r * 0.34f;
        iconPaint.setColor(Color.WHITE);
        iconPaint.setStrokeWidth(Math.max(density * 2.4f, r * 0.062f));
        if (pressedState && cancelState) {
            float k = u * 0.72f;
            canvas.drawLine(cx - k, cy - k, cx + k, cy + k, iconPaint);
            canvas.drawLine(cx + k, cy - k, cx - k, cy + k, iconPaint);
        } else {
            // Sleek elongated pill mic capsule
            float capW = u * 0.34f;
            RectF cap = new RectF(cx - capW, cy - u * 0.94f, cx + capW, cy + u * 0.22f);
            canvas.drawRoundRect(cap, capW, capW, iconPaint);
            // Mic cradle arc
            float arcW = u * 0.70f;
            RectF arc = new RectF(cx - arcW, cy - u * 0.26f, cx + arcW, cy + u * 0.56f);
            canvas.drawArc(arc, 0f, 180f, false, iconPaint);
            // Stem & base
            canvas.drawLine(cx, cy + u * 0.56f, cx, cy + u * 0.96f, iconPaint);
            canvas.drawLine(cx - u * 0.42f, cy + u * 0.96f, cx + u * 0.42f, cy + u * 0.96f, iconPaint);
        }

        if (animating || Math.abs(pressScale - targetScale) > 0.005f) {
            postInvalidateDelayed(32);
        }
    }
}
