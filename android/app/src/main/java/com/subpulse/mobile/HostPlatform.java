package com.subpulse.mobile;

import android.content.SharedPreferences;
import java.util.Locale;

// Presentation only. Never use a discovery label to identify or authorize a computer.
enum HostPlatform {
    MAC("macos", "Mac", "Mac"),
    WINDOWS("windows", "Windows", "Windows 电脑"),
    LINUX("linux", "Linux", "Linux 电脑"),
    UNKNOWN("unknown", "电脑", "电脑");

    final String id, label, deviceName;

    HostPlatform(String id, String label, String deviceName) {
        this.id = id;
        this.label = label;
        this.deviceName = deviceName;
    }

    static HostPlatform parse(String value) {
        if (value == null) return UNKNOWN;
        switch (value.trim().toLowerCase(Locale.ROOT)) {
            case "mac": case "macos": case "darwin": return MAC;
            case "windows": case "win32": return WINDOWS;
            case "linux": return LINUX;
            default: return UNKNOWN;
        }
    }

    static HostPlatform saved(SharedPreferences prefs) {
        return parse(prefs.getString("platform", ""));
    }

    String cardTitle() { return label + " · 局域网自动连接"; }
    String pending(String code) { return "请在" + location() + "授权 · " + code; }
    String approvalHint() { return "请先在" + location() + "允许这台手机连接"; }
    String trustTitle() { return "信任这台" + (this == UNKNOWN ? "" : " ") + deviceName + "？"; }
    String checkCodeHint() { return "请核对" + location() + "「已授权设备」中的编号。"; }

    private String location() { return this == UNKNOWN ? "电脑端" : " " + label + " "; }
}
