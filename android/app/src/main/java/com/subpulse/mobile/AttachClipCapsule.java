package com.subpulse.mobile;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.animation.DecelerateInterpolator;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

/** Clean fixed-width pill chip with a crisp vector icon and subtle live status dot. */
final class AttachClipCapsule extends FrameLayout {
    private static final int TEAL = 0xff0b6b5a;
    private static final int MINT_DOT = 0xff4ce0a0;
    private static final int OFF_FG = 0xff4c5f5b;
    private static final int OFF_BORDER = 0x140f2925;

    private final IconView icon;
    private final TextView label;
    private final View dot;
    private final GradientDrawable bg = new GradientDrawable();
    private final float density;
    private final String iconKind;
    private String description;
    private boolean armed;
    private float progress = 0f;
    private ValueAnimator animator;

    AttachClipCapsule(Context context, float pageScale, String iconKind, String text, String description) {
        super(context);
        this.iconKind = iconKind;
        this.description = description;
        density = context.getResources().getDisplayMetrics().density;

        setClickable(true);
        setFocusable(true);
        setClipToPadding(false);
        setMinimumWidth(dp(116));
        setMinimumHeight(dp(38));

        bg.setCornerRadius(dp(19));
        setBackground(bg);

        LinearLayout center = new LinearLayout(context);
        center.setOrientation(LinearLayout.HORIZONTAL);
        center.setGravity(Gravity.CENTER);
        center.setPadding(dp(22), 0, dp(22), 0);
        addView(center, new LayoutParams(-2, -2, Gravity.CENTER));

        icon = new IconView(context);
        LinearLayout.LayoutParams iconLp = new LinearLayout.LayoutParams(dp(16), dp(16));
        iconLp.setMarginEnd(dp(6));
        center.addView(icon, iconLp);

        label = new TextView(context);
        label.setText(text);
        label.setIncludeFontPadding(false);
        label.setSingleLine(true);
        label.setTextSize(Math.max(12f, 13f * pageScale));
        label.setLetterSpacing(0.01f);
        center.addView(label, new LinearLayout.LayoutParams(-2, -2));

        dot = new View(context);
        GradientDrawable dotBg = new GradientDrawable();
        dotBg.setShape(GradientDrawable.OVAL);
        dotBg.setColor(MINT_DOT);
        dot.setBackground(dotBg);
        LayoutParams dotLp = new LayoutParams(dp(6), dp(6), Gravity.END | Gravity.CENTER_VERTICAL);
        dotLp.setMarginEnd(dp(13));
        addView(dot, dotLp);

        applyProgress(0f);
        updateTextAndDesc();
    }

    void setDescription(String description) {
        if (description.equals(this.description)) return;
        this.description = description;
        updateTextAndDesc();
    }

    private int dp(float v) {
        return Math.round(density * v);
    }

    void setArmed(boolean next, boolean animate) {
        if (this.armed == next && animator == null) {
            updateTextAndDesc();
            applyProgress(next ? 1f : 0f);
            return;
        }
        this.armed = next;
        updateTextAndDesc();

        float target = next ? 1f : 0f;
        if (animator != null) {
            animator.cancel();
            animator = null;
        }
        if (animate && isAttachedToWindow()) {
            animator = ValueAnimator.ofFloat(progress, target);
            animator.setDuration(160);
            animator.setInterpolator(new DecelerateInterpolator());
            animator.addUpdateListener(a -> applyProgress((float) a.getAnimatedValue()));
            animator.start();
            animate().cancel();
            setScaleX(0.95f);
            setScaleY(0.95f);
            animate().scaleX(1f).scaleY(1f).setDuration(170).setInterpolator(new DecelerateInterpolator()).start();
        } else {
            applyProgress(target);
        }
    }

    private void updateTextAndDesc() {
        label.setTypeface(armed ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
        setContentDescription(description + (armed ? "，已开启，点击关闭" : "，已关闭，点击开启"));
    }

    private void applyProgress(float t) {
        progress = Math.max(0f, Math.min(1f, t));
        int fill = blendColor(Color.WHITE, TEAL, progress);
        int fg = blendColor(OFF_FG, Color.WHITE, progress);
        bg.setColor(fill);
        if (progress >= 0.99f) {
            bg.setStroke(0, Color.TRANSPARENT);
        } else {
            int alpha = Math.round(((OFF_BORDER >>> 24) & 0xff) * (1f - progress));
            int border = (alpha << 24) | (OFF_BORDER & 0x00ffffff);
            bg.setStroke(Math.max(1, Math.round(density * 0.5f)), border);
        }
        label.setTextColor(fg);
        icon.setTint(fg);
        dot.setAlpha(progress);
        dot.setScaleX(0.4f + 0.6f * progress);
        dot.setScaleY(0.4f + 0.6f * progress);
        setElevation(dp(0.8f + 1.4f * progress));
    }

    @Override public void onInitializeAccessibilityNodeInfo(AccessibilityNodeInfo info) {
        super.onInitializeAccessibilityNodeInfo(info);
        info.setClassName("android.widget.Switch");
        info.setCheckable(true);
        info.setChecked(armed);
    }

    private final class IconView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF box = new RectF();
        private int tint = OFF_FG;

        IconView(Context context) {
            super(context);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeCap(Paint.Cap.ROUND);
            paint.setStrokeJoin(Paint.Join.ROUND);
        }

        void setTint(int color) {
            if (tint == color) return;
            tint = color;
            invalidate();
        }

        @Override protected void onDraw(Canvas canvas) {
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float stroke = Math.max(density * 1.45f, Math.min(w, h) * 0.095f);
            paint.setColor(tint);
            paint.setStrokeWidth(stroke);

            if ("translate".equals(iconKind)) {
                float cx = w * 0.5f, cy = h * 0.5f;
                float r = Math.min(w, h) * 0.42f;
                canvas.drawCircle(cx, cy, r, paint);
                canvas.drawLine(cx - r, cy, cx + r, cy, paint);
                box.set(cx - r * 0.48f, cy - r, cx + r * 0.48f, cy + r);
                canvas.drawOval(box, paint);
            } else {
                float padX = w * 0.19f;
                float top = h * 0.22f;
                float bottom = h * 0.90f;
                box.set(padX, top, w - padX, bottom);
                canvas.drawRoundRect(box, w * 0.12f, w * 0.12f, paint);
                box.set(w * 0.34f, h * 0.10f, w * 0.66f, h * 0.28f);
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(blendColor(Color.WHITE, TEAL, progress));
                canvas.drawRoundRect(box, w * 0.08f, w * 0.08f, paint);
                paint.setStyle(Paint.Style.STROKE);
                paint.setColor(tint);
                canvas.drawRoundRect(box, w * 0.08f, w * 0.08f, paint);
                canvas.drawLine(w * 0.35f, h * 0.50f, w * 0.65f, h * 0.50f, paint);
                canvas.drawLine(w * 0.35f, h * 0.68f, w * 0.57f, h * 0.68f, paint);
            }
        }
    }

    private static int blendColor(int a, int b, float t) {
        float c = Math.max(0f, Math.min(1f, t));
        int ar = (a >> 16) & 0xff, ag = (a >> 8) & 0xff, ab = a & 0xff;
        int br = (b >> 16) & 0xff, bgc = (b >> 8) & 0xff, bb = b & 0xff;
        int rr = Math.round(ar + (br - ar) * c);
        int rg = Math.round(ag + (bgc - ag) * c);
        int rb = Math.round(ab + (bb - ab) * c);
        return 0xff000000 | (rr << 16) | (rg << 8) | rb;
    }
}