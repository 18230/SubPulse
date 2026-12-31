package com.subpulse.mobile;

import android.content.Context;
import android.graphics.*;
import android.view.View;

/**
 * Tactile horizontal magnetic rail: keeps the signature deep-teal circular puck
 * constant in every state while dragging left cancels and dragging right presses Return.
 */
final class HoldToTalkButton extends View {
    private static final int TEAL = 0xff0b6b5a;
    private static final int TEAL_SOFT = 0xffe2f0ec;
    private static final int TRACK_BG = 0xffe5ecea;
    private static final int TRACK_STROKE = 0xffd2dedb;
    private static final int MUTED_ICON = 0xff7b8f8b;

    private final Paint puckPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint shadowPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint haloPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint ringPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint trackPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint trackStrokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint fillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint iconPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint glyphPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint chevronPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint pillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint pillTextPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint slotTextPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint barPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final RectF capsule = new RectF();
    private final RectF cradle = new RectF();
    private final RectF trackRect = new RectF();
    private final RectF pillRect = new RectF();
    private final RectF arcRect = new RectF();
    private final Path trackClip = new Path();
    private final float density;

    private boolean pressedState;
    private HoldAction selected = HoldAction.INPUT;
    private boolean finishingState;
    private boolean enabledState = true;
    private float rawDragDx;
    private float smoothDragX;
    private float smoothLevel;
    private float pressScale = 1f;
    private long startMs = System.currentTimeMillis();
    private boolean animating;
    private final float[] eqWeights = {0.48f, 0.80f, 1.0f, 0.80f, 0.48f};

    HoldToTalkButton(Context context) {
        super(context);
        density = context.getResources().getDisplayMetrics().density;

        puckPaint.setStyle(Paint.Style.FILL);
        shadowPaint.setStyle(Paint.Style.FILL);
        haloPaint.setStyle(Paint.Style.FILL);

        ringPaint.setStyle(Paint.Style.STROKE);
        ringPaint.setStrokeWidth(density * 2.5f);
        ringPaint.setStrokeCap(Paint.Cap.ROUND);

        trackPaint.setStyle(Paint.Style.FILL);
        trackStrokePaint.setStyle(Paint.Style.STROKE);
        trackStrokePaint.setStrokeWidth(Math.max(1f, density * 1f));
        fillPaint.setStyle(Paint.Style.FILL);

        iconPaint.setStyle(Paint.Style.STROKE);
        iconPaint.setStrokeCap(Paint.Cap.ROUND);
        iconPaint.setStrokeJoin(Paint.Join.ROUND);

        glyphPaint.setStyle(Paint.Style.STROKE);
        glyphPaint.setStrokeCap(Paint.Cap.ROUND);
        glyphPaint.setStrokeJoin(Paint.Join.ROUND);

        chevronPaint.setStyle(Paint.Style.STROKE);
        chevronPaint.setStrokeCap(Paint.Cap.ROUND);
        chevronPaint.setStrokeJoin(Paint.Join.ROUND);
        chevronPaint.setStrokeWidth(Math.max(1.5f, density * 1.6f));

        pillPaint.setStyle(Paint.Style.FILL);
        pillTextPaint.setTextAlign(Paint.Align.CENTER);
        pillTextPaint.setTypeface(Typeface.DEFAULT_BOLD);

        slotTextPaint.setTextAlign(Paint.Align.CENTER);
        slotTextPaint.setTypeface(Typeface.DEFAULT_BOLD);

        barPaint.setStyle(Paint.Style.FILL);
        barPaint.setColor(Color.WHITE);

        setClickable(true);
        setFocusable(true);
        setContentDescription("按住说话，左滑取消，右滑回车，原位松开输入");
    }

    void setVisualState(boolean pressed, HoldAction action, boolean finishing, boolean enabled) {
        this.pressedState = pressed;
        this.selected = pressed ? action : HoldAction.INPUT;
        this.finishingState = finishing;
        this.enabledState = enabled;
        if (!pressed) rawDragDx = 0f;
        boolean shouldAnimate = pressed || finishing;
        if (shouldAnimate && !animating) {
            animating = true;
            startMs = System.currentTimeMillis();
            postInvalidateOnAnimation();
        } else if (!shouldAnimate) {
            animating = false;
            smoothDragX = 0f;
            invalidate();
        } else {
            invalidate();
        }
    }

    void setDragOffset(float dxPx) {
        this.rawDragDx = dxPx;
        if (pressedState) invalidate();
    }

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        if (animating) postInvalidateOnAnimation();
    }

    boolean acceptsPress(float x, float y) {
        return Math.hypot(x - getWidth() / 2f, y - getHeight() / 2f) <= getHeight() / 2f;
    }

    private void drawMicIcon(Canvas canvas, float cx, float cy, float r) {
        float u = r * 0.36f;
        iconPaint.setColor(Color.WHITE);
        iconPaint.setStrokeWidth(Math.max(density * 2.2f, r * 0.068f));
        float capW = u * 0.34f;
        capsule.set(cx - capW, cy - u * 0.94f, cx + capW, cy + u * 0.22f);
        canvas.drawRoundRect(capsule, capW, capW, iconPaint);
        float arcW = u * 0.70f;
        cradle.set(cx - arcW, cy - u * 0.26f, cx + arcW, cy + u * 0.56f);
        canvas.drawArc(cradle, 0f, 180f, false, iconPaint);
        canvas.drawLine(cx, cy + u * 0.56f, cx, cy + u * 0.96f, iconPaint);
        canvas.drawLine(cx - u * 0.42f, cy + u * 0.96f, cx + u * 0.42f, cy + u * 0.96f, iconPaint);
    }

    private void drawCancelIcon(Canvas canvas, float cx, float cy, float halfSize, int color, float stroke) {
        glyphPaint.setColor(color);
        glyphPaint.setStrokeWidth(stroke);
        canvas.drawLine(cx - halfSize, cy - halfSize, cx + halfSize, cy + halfSize, glyphPaint);
        canvas.drawLine(cx + halfSize, cy - halfSize, cx - halfSize, cy + halfSize, glyphPaint);
    }

    private void drawReturnIcon(Canvas canvas, float cx, float cy, float halfSize, int color, float stroke) {
        glyphPaint.setColor(color);
        glyphPaint.setStrokeWidth(stroke);
        float k = halfSize;
        canvas.drawLine(cx + k * 0.85f, cy - k * 0.65f, cx + k * 0.85f, cy + k * 0.22f, glyphPaint);
        canvas.drawLine(cx + k * 0.85f, cy + k * 0.22f, cx - k * 0.85f, cy + k * 0.22f, glyphPaint);
        canvas.drawLine(cx - k * 0.85f, cy + k * 0.22f, cx - k * 0.28f, cy - k * 0.35f, glyphPaint);
        canvas.drawLine(cx - k * 0.85f, cy + k * 0.22f, cx - k * 0.28f, cy + k * 0.78f, glyphPaint);
    }

    private void drawPuckEqualizer(Canvas canvas, float cx, float cy, float r, double t) {
        float barW = Math.max(density * 2.8f, r * 0.088f);
        float gap = barW * 0.92f;
        float totalW = eqWeights.length * barW + (eqWeights.length - 1) * gap;
        float left = cx - totalW * 0.5f;
        float maxH = r * 0.92f;
        float minH = barW * 1.15f;
        for (int i = 0; i < eqWeights.length; i++) {
            float wave = 0.62f + 0.38f * (float) Math.sin(t * 11.0 + i * 1.15);
            float level = Math.min(1f, Math.max(0.22f, smoothLevel * 1.25f + 0.28f));
            float bh = minH + (maxH - minH) * eqWeights[i] * wave * level;
            float x0 = left + i * (barW + gap);
            canvas.drawRoundRect(x0, cy - bh * 0.5f, x0 + barW, cy + bh * 0.5f, barW * 0.5f, barW * 0.5f, barPaint);
        }
    }

    private void drawStatusPill(Canvas canvas, float cx, float cy, HoldAction action) {
        String label;
        if (action == HoldAction.CANCEL) {
            label = "松手取消";
        } else if (action == HoldAction.RETURN) {
            label = "松手输入并回车";
        } else {
            label = "松手输入";
        }
        float textSize = density * 12.5f;
        pillTextPaint.setTextSize(textSize);
        float tw = pillTextPaint.measureText(label);
        float pw = tw + density * 24f;
        float ph = density * 26f;
        pillRect.set(cx - pw * 0.5f, cy - ph * 0.5f, cx + pw * 0.5f, cy + ph * 0.5f);
        pillPaint.setColor(TEAL_SOFT);
        canvas.drawRoundRect(pillRect, ph * 0.5f, ph * 0.5f, pillPaint);
        pillTextPaint.setColor(TEAL);
        canvas.drawText(label, cx, cy - (pillTextPaint.ascent() + pillTextPaint.descent()) * 0.5f, pillTextPaint);
    }

    private void drawHoldingRail(Canvas canvas, float w, float h, double t) {
        float cx = w * 0.5f;
        float trackH = Math.min(density * 92f, h * 0.54f);
        float cy = h * 0.59f;
        float padX = density * 6f;
        float trackLeft = padX;
        float trackRight = w - padX;
        float trackRadius = trackH * 0.5f;

        float puckRadius = trackH * 0.49f;
        float maxTravel = Math.max(1f, (trackRight - trackLeft) * 0.5f - puckRadius - density * 4f);

        float targetDx;
        if (selected == HoldAction.CANCEL) {
            targetDx = -maxTravel;
        } else if (selected == HoldAction.RETURN) {
            targetDx = maxTravel;
        } else {
            targetDx = Math.max(-maxTravel * 0.72f, Math.min(maxTravel * 0.72f, rawDragDx * 0.85f));
        }
        smoothDragX += (targetDx - smoothDragX) * 0.36f;
        float norm = Math.max(-1f, Math.min(1f, smoothDragX / maxTravel));
        float puckX = cx + smoothDragX;

        // Floating minimal status pill above the rail
        drawStatusPill(canvas, cx, h * 0.145f, selected);

        // Recessed horizontal magnetic rail
        trackRect.set(trackLeft, cy - trackRadius, trackRight, cy + trackRadius);
        trackPaint.setColor(TRACK_BG);
        canvas.drawRoundRect(trackRect, trackRadius, trackRadius, trackPaint);

        // Dynamic directional tint sweeping from puck toward active end
        int clipSave = canvas.save();
        trackClip.reset();
        trackClip.addRoundRect(trackRect, trackRadius, trackRadius, Path.Direction.CW);
        canvas.clipPath(trackClip);
        if (norm < -0.04f) {
            float alpha = Math.min(1f, -norm);
            int tint = (Math.round(alpha * (selected == HoldAction.CANCEL ? 44f : 28f)) << 24) | (TEAL & 0x00ffffff);
            fillPaint.setColor(tint);
            canvas.drawRect(trackLeft, cy - trackRadius, puckX, cy + trackRadius, fillPaint);
        } else if (norm > 0.04f) {
            float alpha = Math.min(1f, norm);
            int tint = (Math.round(alpha * (selected == HoldAction.RETURN ? 44f : 28f)) << 24) | (TEAL & 0x00ffffff);
            fillPaint.setColor(tint);
            canvas.drawRect(puckX, cy - trackRadius, trackRight, cy + trackRadius, fillPaint);
        }
        canvas.restoreToCount(clipSave);

        trackStrokePaint.setColor(selected == HoldAction.INPUT ? TRACK_STROKE : 0x550b6b5a);
        canvas.drawRoundRect(trackRect, trackRadius, trackRadius, trackStrokePaint);

        // Far-left & far-right destination glyphs smoothly fading before puck overlap
        float leftSlotX = trackLeft + puckRadius + density * 4f;
        float rightSlotX = trackRight - puckRadius - density * 4f;
        float iconY = cy - density * 7f;
        float labelY = cy + density * 17f;
        slotTextPaint.setTextSize(density * 11f);

        float leftFade = norm < -0.05f ? Math.max(0f, 1f - (-norm - 0.05f) / 0.40f) : 1f;
        float leftAlpha = (selected == HoldAction.RETURN ? 0.35f : 1f) * leftFade;
        int leftColor = norm < -0.10f ? TEAL : MUTED_ICON;
        if (leftAlpha > 0.02f) {
            int argb = (Math.round(leftAlpha * 255f) << 24) | (leftColor & 0x00ffffff);
            drawCancelIcon(canvas, leftSlotX, iconY, density * 7.5f, argb, density * 2.2f);
            slotTextPaint.setColor(argb);
            canvas.drawText("取消", leftSlotX, labelY, slotTextPaint);
        }

        float rightFade = norm > 0.05f ? Math.max(0f, 1f - (norm - 0.05f) / 0.40f) : 1f;
        float rightAlpha = (selected == HoldAction.CANCEL ? 0.35f : 1f) * rightFade;
        int rightColor = norm > 0.10f ? TEAL : MUTED_ICON;
        if (rightAlpha > 0.02f) {
            int argb = (Math.round(rightAlpha * 255f) << 24) | (rightColor & 0x00ffffff);
            drawReturnIcon(canvas, rightSlotX, iconY, density * 8.5f, argb, density * 2.2f);
            slotTextPaint.setColor(argb);
            canvas.drawText("回车", rightSlotX, labelY, slotTextPaint);
        }

        // Subtle directional chevrons fading as user drags
        if (Math.abs(norm) < 0.25f) {
            float fade = 1f - Math.abs(norm) / 0.25f;
            float chevSize = density * 5f;
            float chevAlpha = 0.26f + 0.18f * (float) (0.5 + 0.5 * Math.sin(t * 3.8));
            chevronPaint.setColor((Math.round(fade * chevAlpha * 255f) << 24) | 0x0b6b5a);
            float lx = cx - puckRadius - density * 15f;
            float rx = cx + puckRadius + density * 15f;
            canvas.drawLine(lx + chevSize * 0.5f, cy - chevSize, lx - chevSize * 0.5f, cy, chevronPaint);
            canvas.drawLine(lx - chevSize * 0.5f, cy, lx + chevSize * 0.5f, cy + chevSize, chevronPaint);
            canvas.drawLine(rx - chevSize * 0.5f, cy - chevSize, rx + chevSize * 0.5f, cy, chevronPaint);
            canvas.drawLine(rx + chevSize * 0.5f, cy, rx - chevSize * 0.5f, cy + chevSize, chevronPaint);
        }

        // Signature #0b6b5a theme across all states — consistent puck, ring, and labels!
        if (selected == HoldAction.INPUT) {
            float pulsePhase = (float) ((t * 1.1) % 1.0);
            float rippleR = puckRadius + density * (4f + pulsePhase * 20f + smoothLevel * 10f);
            int rippleAlpha = Math.round((1f - pulsePhase) * 85f);
            ringPaint.setStrokeWidth(density * 2f);
            ringPaint.setColor((rippleAlpha << 24) | (TEAL & 0x00ffffff));
            canvas.drawCircle(puckX, cy, rippleR, ringPaint);
        } else {
            haloPaint.setColor(0x2e0b6b5a);
            canvas.drawCircle(puckX, cy, puckRadius + density * 8f, haloPaint);
            ringPaint.setStrokeWidth(density * 3f);
            ringPaint.setColor(TEAL);
            canvas.drawCircle(puckX, cy, puckRadius + density * 2.5f, ringPaint);
        }

        // Soft grounding shadow
        shadowPaint.setColor(0x28082820);
        canvas.drawCircle(puckX, cy + density * 3f, puckRadius, shadowPaint);

        // Constant deep-teal puck body
        puckPaint.setColor(TEAL);
        canvas.drawCircle(puckX, cy, puckRadius, puckPaint);

        // Crisp inner icon reflecting armed action
        if (selected == HoldAction.CANCEL) {
            drawCancelIcon(canvas, puckX, cy, puckRadius * 0.27f, Color.WHITE, Math.max(density * 2.6f, puckRadius * 0.085f));
        } else if (selected == HoldAction.RETURN) {
            drawReturnIcon(canvas, puckX, cy, puckRadius * 0.30f, Color.WHITE, Math.max(density * 2.6f, puckRadius * 0.085f));
        } else {
            drawPuckEqualizer(canvas, puckX, cy, puckRadius, t);
        }
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float w = getWidth(), h = getHeight();
        if (w <= 0 || h <= 0) return;

        float levelTarget = (pressedState && selected != HoldAction.CANCEL) ? CaptionService.micLevel : 0f;
        smoothLevel += (levelTarget - smoothLevel) * 0.34f;
        double t = (System.currentTimeMillis() - startMs) / 1000.0;

        if (pressedState) {
            pressScale = 0.96f;
            drawHoldingRail(canvas, w, h, t);
            if (animating) postInvalidateDelayed(24);
            return;
        }

        float cx = w * 0.5f, cy = h * 0.5f;
        float maxRadius = Math.min(w, h) * 0.48f;
        float baseRadius = maxRadius * 0.66f;
        float targetScale = 1f;
        pressScale += (targetScale - pressScale) * 0.35f;
        float r = baseRadius * pressScale;

        if (finishingState) {
            // Constant teal puck centered with rotating progress arc + gentle equalizer
            shadowPaint.setColor(0x18000000);
            canvas.drawCircle(cx, cy + density * 2.5f, r, shadowPaint);
            puckPaint.setColor(TEAL);
            canvas.drawCircle(cx, cy, r, puckPaint);
            drawPuckEqualizer(canvas, cx, cy, r * 0.88f, t);

            float arcR = r + density * 8f;
            ringPaint.setStrokeWidth(density * 2.6f);
            ringPaint.setColor(0x280b6b5a);
            canvas.drawCircle(cx, cy, arcR, ringPaint);

            arcRect.set(cx - arcR, cy - arcR, cx + arcR, cy + arcR);
            float sweepStart = (float) ((t * 280.0) % 360.0);
            ringPaint.setColor(TEAL);
            canvas.drawArc(arcRect, sweepStart, 88f, false, ringPaint);

            if (animating) postInvalidateDelayed(24);
            return;
        }

        // Idle: exact signature circular deep-teal mic button
        int fillColor = enabledState ? TEAL : 0xffb8c5c1;
        int haloColor = enabledState ? 0x180b6b5a : 0x18000000;
        int ringColor = enabledState ? 0x2e0b6b5a : 0x00000000;

        haloPaint.setColor(haloColor);
        canvas.drawCircle(cx, cy, Math.min(maxRadius, baseRadius * 1.18f), haloPaint);
        ringPaint.setStrokeWidth(density * 2f);
        ringPaint.setColor(ringColor);
        canvas.drawCircle(cx, cy, baseRadius * 1.11f, ringPaint);

        shadowPaint.setColor(0x14000000);
        canvas.drawCircle(cx, cy + density * 2.5f, r, shadowPaint);
        puckPaint.setColor(fillColor);
        canvas.drawCircle(cx, cy, r, puckPaint);

        drawMicIcon(canvas, cx, cy, r);

        if (Math.abs(pressScale - targetScale) > 0.005f) {
            postInvalidateDelayed(24);
        }
    }
}
