package com.subpulse.mobile;

/** Pure horizontal slide: pull left to cancel, pull right to send with Return. */
enum HoldAction {
    INPUT, CANCEL, RETURN;

    static HoldAction at(float dx, float up, float height, HoldAction current) {
        if (height <= 0) return INPUT;
        HoldAction side = dx < 0 ? CANCEL : RETURN;
        boolean staying = side == current;
        float minSide = height * (staying ? .28f : .38f);
        return Math.abs(dx) >= minSide ? side : INPUT;
    }

    static HoldAction release(boolean interrupted, long heldMs, HoldAction selected) {
        return interrupted || heldMs < 200 ? CANCEL : selected;
    }
}
