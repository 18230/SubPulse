package com.subpulse.mobile;

import android.os.SystemClock;
import android.view.MotionEvent;

/** Tracks a single press. Service actions and one-shot options remain with the activity. */
final class HoldGesture {
    private float x, y;
    private long start;
    private boolean active;
    private HoldAction action = HoldAction.INPUT;

    boolean active() { return active; }
    HoldAction action() { return action; }
    long startedAt() { return start; }
    long duration() { return SystemClock.elapsedRealtime() - start; }

    void begin(HoldToTalkButton button, MotionEvent event) {
        button.getParent().requestDisallowInterceptTouchEvent(true);
        active = true;
        start = SystemClock.elapsedRealtime();
        x = event.getRawX();
        y = event.getRawY();
        action = HoldAction.INPUT;
        button.setDragOffset(0, 0);
    }

    private HoldAction hit(HoldToTalkButton button, MotionEvent event) {
        int height = Math.min(button.getHeight(), Math.round(button.getResources().getDisplayMetrics().density * 184f));
        return HoldAction.at(event.getRawX() - x, y - event.getRawY(), height, action);
    }

    boolean move(HoldToTalkButton button, MotionEvent event) {
        button.setDragOffset(event.getRawX() - x, event.getRawY() - y);
        HoldAction previous = action;
        action = hit(button, event);
        return previous != action;
    }

    HoldAction release(HoldToTalkButton button, MotionEvent event, long heldMs) {
        HoldAction result = HoldAction.release(event.getActionMasked() != MotionEvent.ACTION_UP, heldMs, hit(button, event));
        reset(button);
        return result;
    }

    void reset(HoldToTalkButton button) {
        if (button.getParent() != null) button.getParent().requestDisallowInterceptTouchEvent(false);
        active = false;
        action = HoldAction.INPUT;
        button.setDragOffset(0, 0);
    }
}
