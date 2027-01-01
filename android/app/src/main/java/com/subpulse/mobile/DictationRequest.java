package com.subpulse.mobile;

import android.content.Intent;
import org.json.JSONObject;

/** One hold, including the exact clipboard preview selected by the user. */
final class DictationRequest {
    final boolean enter, clip, translate;
    final String snapshot;

    DictationRequest(Intent intent) {
        enter = intent.getBooleanExtra("pressReturn", false);
        clip = intent.getBooleanExtra("attachClipboard", false);
        translate = intent.getBooleanExtra("translateOnce", false);
        String id = intent.getStringExtra("snapshot");
        snapshot = clip && id != null && id.matches("[a-f0-9]{32}") ? id : "";
    }

    String finishCommand(JSONObject ready) {
        // Older hosts must never receive an unqualified Return or silently paste the current clipboard.
        if (clip && (!ready.optBoolean("supportsSnapshot") || !ready.optBoolean("supportsClipboard"))) return null;
        if (translate && (!ready.optBoolean("supportsTranslate") || !ready.optBoolean("supportsSnapshot"))) return null;
        boolean sendReturn = enter && ready.optBoolean("supportsReturn")
            && (!clip || (ready.optBoolean("supportsClipboardReturn") && !snapshot.isEmpty()));
        String command;
        if (translate) {
            command = "finish" + (clip ? "+clip" : "") + (sendReturn ? "+return" : "") + "+translate";
        } else {
            command = "finish" + (clip ? "_clipboard" : "") + (sendReturn ? "_return" : "");
        }
        return snapshot.isEmpty() ? command : command + "@" + snapshot;
    }
}
