package com.subpulse.mobile;

enum CaptureMode {
    SYSTEM("实时翻译", "audio"), INPUT("语音输入", "dictation"), CLIPBOARD("剪贴板", "clipboard");

    final String title, endpoint;
    CaptureMode(String title, String endpoint) {
        this.title = title;
        this.endpoint = endpoint;
    }
    static CaptureMode from(String key) {
        for (CaptureMode mode : values()) if (mode.name().equals(key)) return mode;
        return SYSTEM;
    }
}
