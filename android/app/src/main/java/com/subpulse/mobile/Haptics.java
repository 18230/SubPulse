package com.subpulse.mobile;

import android.content.Context;
import android.media.AudioAttributes;
import android.os.Build;
import android.os.VibrationAttributes;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.os.VibratorManager;
import android.view.HapticFeedbackConstants;
import android.view.View;

/**
 * Distinct blind-operation haptic waveforms for phone-as-mic dictation:
 * press, horizontal magnetic snap (cancel/return/center), release, and desktop outcome.
 * Uses media/sonification usage so feedback stays perceptible even when system touch haptics are disabled.
 */
final class Haptics {
    static final long[] PRESS_START_TIMINGS = {0, 48, 40, 68};
    static final int[] PRESS_START_AMPS = {0, 220, 0, 255};

    static final long[] CANCEL_ENTER_TIMINGS = {0, 65};
    static final int[] CANCEL_ENTER_AMPS = {0, 255};

    static final long[] RETURN_ENTER_TIMINGS = {0, 42, 42, 62};
    static final int[] RETURN_ENTER_AMPS = {0, 200, 0, 255};

    static final long[] CLIPBOARD_ENTER_TIMINGS = {0, 32, 34, 32};
    static final int[] CLIPBOARD_ENTER_AMPS = {0, 185, 0, 215};

    static final long[] LOCK_ENTER_TIMINGS = {0, 36, 36, 56};
    static final int[] LOCK_ENTER_AMPS = {0, 195, 0, 245};

    static final long[] TAP_KEY_TIMINGS = {0, 24};
    static final int[] TAP_KEY_AMPS = {0, 175};

    static final long[] CANCEL_EXIT_TIMINGS = {0, 34};
    static final int[] CANCEL_EXIT_AMPS = {0, 175};

    static final long[] RELEASE_SEND_TIMINGS = {0, 52};
    static final int[] RELEASE_SEND_AMPS = {0, 240};

    static final long[] RELEASE_CANCEL_TIMINGS = {0, 42, 40, 28};
    static final int[] RELEASE_CANCEL_AMPS = {0, 220, 0, 130};

    static final long[] RESULT_INSERTED_TIMINGS = {0, 58, 70, 72};
    static final int[] RESULT_INSERTED_AMPS = {0, 245, 0, 255};

    static final long[] RESULT_COPIED_TIMINGS = {0, 180};
    static final int[] RESULT_COPIED_AMPS = {0, 205};

    static final long[] RESULT_WARNING_TIMINGS = {0, 85};
    static final int[] RESULT_WARNING_AMPS = {0, 165};

    static final long[] RESULT_ERROR_TIMINGS = {0, 60, 55, 60, 55, 60};
    static final int[] RESULT_ERROR_AMPS = {0, 255, 0, 255, 0, 255};

    private Haptics() {}

    static void pressStart(Context ctx, View view) {
        play(ctx, view, PRESS_START_TIMINGS, PRESS_START_AMPS, HapticFeedbackConstants.LONG_PRESS, true);
    }

    static void toggleClip(Context ctx, View view, boolean armed) {
        if (armed) {
            play(ctx, view, CLIPBOARD_ENTER_TIMINGS, CLIPBOARD_ENTER_AMPS, HapticFeedbackConstants.CLOCK_TICK, true);
        } else {
            play(ctx, view, CANCEL_EXIT_TIMINGS, CANCEL_EXIT_AMPS, HapticFeedbackConstants.CLOCK_TICK, true);
        }
    }

    static void tapKey(Context ctx, View view) {
        play(ctx, view, TAP_KEY_TIMINGS, TAP_KEY_AMPS, HapticFeedbackConstants.CLOCK_TICK, true);
    }

    static void slide(Context ctx, View view, HoldAction action) {
        if (action == HoldAction.RETURN) {
            play(ctx, view, RETURN_ENTER_TIMINGS, RETURN_ENTER_AMPS, HapticFeedbackConstants.CLOCK_TICK, true);
        } else if (action == HoldAction.LOCK) {
            play(ctx, view, LOCK_ENTER_TIMINGS, LOCK_ENTER_AMPS, HapticFeedbackConstants.CLOCK_TICK, true);
        } else if (action == HoldAction.CANCEL) {
            play(ctx, view, CANCEL_ENTER_TIMINGS, CANCEL_ENTER_AMPS, HapticFeedbackConstants.CLOCK_TICK, true);
        } else {
            play(ctx, view, CANCEL_EXIT_TIMINGS, CANCEL_EXIT_AMPS, HapticFeedbackConstants.CLOCK_TICK, true);
        }
    }

    static void releaseSend(Context ctx, View view) {
        play(ctx, view, RELEASE_SEND_TIMINGS, RELEASE_SEND_AMPS, HapticFeedbackConstants.VIRTUAL_KEY, true);
    }

    static void releaseCancel(Context ctx, View view) {
        play(ctx, view, RELEASE_CANCEL_TIMINGS, RELEASE_CANCEL_AMPS, HapticFeedbackConstants.VIRTUAL_KEY, true);
    }

    static void resultInserted(Context ctx) {
        play(ctx, null, RESULT_INSERTED_TIMINGS, RESULT_INSERTED_AMPS, -1, false);
    }

    static void resultCopied(Context ctx) {
        play(ctx, null, RESULT_COPIED_TIMINGS, RESULT_COPIED_AMPS, -1, false);
    }

    static void resultWarning(Context ctx) {
        play(ctx, null, RESULT_WARNING_TIMINGS, RESULT_WARNING_AMPS, -1, false);
    }

    static void resultError(Context ctx) {
        play(ctx, null, RESULT_ERROR_TIMINGS, RESULT_ERROR_AMPS, -1, false);
    }

    static String classifyOutcome(String outcome, String message) {
        if (outcome != null && !outcome.isEmpty()) return outcome;
        if (message == null || message.isEmpty()) return "empty";
        if (message.contains("失败") || message.contains("中断") || message.contains("超时")) return "failed";
        if (message.contains("已输入")) return "inserted";
        if (message.contains("剪贴板")) return "copied";
        if (message.contains("密码框") || message.contains("未识别")) return "protected";
        return "empty";
    }

    static void playOutcome(Context ctx, String outcome, String message) {
        switch (classifyOutcome(outcome, message)) {
            case "inserted": resultInserted(ctx); break;
            case "copied": resultCopied(ctx); break;
            case "failed": resultError(ctx); break;
            default: resultWarning(ctx); break;
        }
    }

    private static Vibrator vibrator(Context ctx) {
        if (ctx == null) return null;
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                VibratorManager mgr = ctx.getSystemService(VibratorManager.class);
                return mgr != null ? mgr.getDefaultVibrator() : null;
            }
            return ctx.getSystemService(Vibrator.class);
        } catch (Throwable ignored) {
            return null;
        }
    }

    @SuppressWarnings("deprecation")
    private static void play(Context ctx, View fallbackView, long[] timings, int[] amps,
                             int fallbackConstant, boolean cancelPrevious) {
        try {
            Vibrator v = vibrator(ctx);
            if (v != null && v.hasVibrator()) {
                if (cancelPrevious) v.cancel();
                VibrationEffect effect = v.hasAmplitudeControl()
                    ? VibrationEffect.createWaveform(timings, amps, -1)
                    : VibrationEffect.createWaveform(timings, -1);
                if (Build.VERSION.SDK_INT >= 33) {
                    VibrationAttributes attrs = new VibrationAttributes.Builder()
                        .setUsage(VibrationAttributes.USAGE_MEDIA)
                        .build();
                    v.vibrate(effect, attrs);
                } else {
                    AudioAttributes attrs = new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                        .build();
                    v.vibrate(effect, attrs);
                }
                return;
            }
        } catch (Throwable ignored) {}
        if (fallbackView != null && fallbackConstant >= 0) {
            try {
                fallbackView.performHapticFeedback(fallbackConstant);
            } catch (Throwable ignored) {}
        }
    }
}
