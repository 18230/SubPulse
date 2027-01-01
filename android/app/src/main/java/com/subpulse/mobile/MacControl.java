package com.subpulse.mobile;

import android.os.Handler;
import android.os.Looper;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.function.Consumer;
import okhttp3.*;
import org.json.JSONObject;

/** One authenticated request and exactly one completion, delivered on the main thread. */
final class MacControl {
    private static final Handler MAIN = new Handler(Looper.getMainLooper());

    static void request(String pair, String command, Consumer<JSONObject> callback) {
        try {
            Pairing p = new Pairing(pair);
            OkHttpClient client = p.client(3);
            AtomicBoolean done = new AtomicBoolean();
            WebSocket socket = p.connect(client, "clipboard", new WebSocketListener() {
                private void finish(JSONObject reply) {
                    if (!done.compareAndSet(false, true)) return;
                    client.dispatcher().executorService().shutdown();
                    MAIN.post(() -> callback.accept(reply));
                }
                @Override public void onOpen(WebSocket ws, Response response) {
                    if (!ws.send(p.token) || !ws.send(command)) ws.cancel();
                }
                @Override public void onMessage(WebSocket ws, String text) {
                    try { finish(new JSONObject(text)); }
                    catch (Exception e) { finish(null); }
                    ws.close(1000, "done");
                }
                @Override public void onFailure(WebSocket ws, Throwable e, Response r) { finish(null); }
                @Override public void onClosed(WebSocket ws, int code, String reason) { finish(null); }
            });
            MAIN.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 4000);
        } catch (Exception e) {
            MAIN.post(() -> callback.accept(null));
        }
    }

    static void release(String pair, String id) {
        if (id != null && id.matches("[a-f0-9]{32}")) {
            request(pair, "{\"op\":\"release\",\"snapshot\":\"" + id + "\"}", ignored -> {});
        }
    }
}
