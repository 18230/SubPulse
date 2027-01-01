package com.subpulse.mobile;

/** Slide left to cancel, right to send with Return, or up to lock hands-free recording. */
enum HoldAction {
    INPUT, CANCEL, RETURN, LOCK;

    static HoldAction at(float dx, float up, float height, HoldAction current) {
        if (height <= 0) return INPUT;
        float absX = Math.abs(dx);
        HoldAction side = dx < 0 ? CANCEL : RETURN;
        float sideMin = height * (side == current ? .28f : .38f);
        float upMin = height * (current == LOCK ? .22f : .31f);
        boolean preferUp = current == LOCK ? up >= absX * 0.85f : up > absX;
        if (up > 0 && preferUp && up >= upMin) return LOCK;
        if (absX >= sideMin) return side;
        if (up >= upMin) return LOCK;
        return INPUT;
    }

    static HoldAction release(boolean interrupted, long heldMs, HoldAction selected) {
        return interrupted || heldMs < 200 ? CANCEL : selected;
    }
}
