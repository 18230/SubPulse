package com.subpulse.mobile;

import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.content.pm.ServiceInfo;
import android.content.res.Configuration;
import android.media.*;
import android.media.projection.*;
import android.os.*;
import android.provider.Settings;
import java.util.ArrayDeque;
import okhttp3.*;
import okio.ByteString;
import org.json.JSONObject;

public class CaptionService extends Service {
    static volatile boolean running, connected, finishing;
    static volatile String status = "等待连接";
    static volatile String connState = "idle";
    static volatile String inputPhase = "idle";
    static volatile String inputFeedback = "";
    static volatile String inputText = "";
    static volatile int inputCount = 0;
    static volatile float micLevel = 0f;
    static volatile boolean audioSilent = false;

    private CaptureMode mode = CaptureMode.SYSTEM;
    private static final String CHANNEL = "captions";
    private static final int NOTIFICATION = 12;
    private final Handler ui = new Handler(Looper.getMainLooper());
    private MediaProjection projection;
    private AudioRecord recorder;
    private Thread stream;
    private OkHttpClient client;
    private Pairing pair;
    private SharedPreferences prefs;
    private volatile WebSocket socket;
    private int retries, lastID;
    private boolean finalized, stopping, discoveredThisRun, endWithError, pendingFinish;
    private final ArrayDeque<byte[]> preBuffer = new ArrayDeque<>();
    private static final int MAX_PRE_FRAMES = 32;
    private CaptionOverlay overlay;
    private volatile long lastSound, lastVoice;
    private long lastUpdate;
    private volatile boolean quiet;

    private Notification notification() {
        int flags = PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE;
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), flags);
        PendingIntent stop = PendingIntent.getService(this, 1, new Intent(this, CaptionService.class).setAction("stop"), flags);
        Notification.Builder builder = new Notification.Builder(this, CHANNEL);
        if (Build.VERSION.SDK_INT >= 31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        return builder.setSmallIcon(R.drawable.ic_notify)
            .setColor(MainActivity.TEAL).setContentTitle("SubPulse · " + mode.title)
            .setOngoing(true).setOnlyAlertOnce(true).setShowWhen(false)
            .setContentText(status).setContentIntent(open)
            .addAction(new Notification.Action.Builder(null, mode == CaptureMode.INPUT ? "结束输入" : "停止翻译", stop).build()).build();
    }

    private void report(String message) {
        if (message.equals(status)) return;
        status = message;
        if (running) getSystemService(NotificationManager.class).notify(NOTIFICATION, notification());
    }

    public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent == null ? "stop" : intent.getAction();
        if ("cancel".equals(action)) {
            if (mode == CaptureMode.INPUT) {
                inputPhase = "idle";
                if (inputFeedback == null || inputFeedback.isEmpty()) inputFeedback = "已取消本次输入";
                stop("已取消", false, "ready");
            } else {
                stop("已停止", false, "idle");
            }
            return START_NOT_STICKY;
        }
        if (intent == null || "stop".equals(action)) {
            if (mode == CaptureMode.INPUT && running && !finishing) {
                if (connected && socket != null) {
                    finishInput();
                } else {
                    // User spoke and released before TLS/ready finished: flush buffered audio once ready.
                    pendingFinish = true;
                    micLevel = 0f;
                    inputPhase = "processing";
                    try { if (recorder != null) recorder.stop(); } catch (Exception ignored) {}
                    report("正在发送语音…");
                    ui.postDelayed(() -> {
                        if (pendingFinish && running && !finishing) {
                            inputFeedback = "连接超时，未发送";
                            stop("连接超时", true, "error");
                        }
                    }, 6000);
                }
            } else {
                stop("已停止", false, connected ? "ready" : "idle");
            }
            return START_NOT_STICKY;
        }
        if (running) return START_NOT_STICKY;
        try {
            mode = CaptureMode.from(intent.getStringExtra("mode"));
            NotificationManager nm = getSystemService(NotificationManager.class);
            nm.createNotificationChannel(new NotificationChannel(CHANNEL, "实时翻译与语音输入", NotificationManager.IMPORTANCE_LOW));
            status = "正在连接 Mac…";
            connState = "connecting";
            discoveredThisRun = false;
            endWithError = false;
            pendingFinish = false;
            audioSilent = false;
            micLevel = 0f;
            synchronized (preBuffer) { preBuffer.clear(); }
            if (mode == CaptureMode.INPUT) {
                inputPhase = "connecting";
                inputFeedback = "";
                inputText = "";
                inputCount = 0;
            }
            int type = mode == CaptureMode.SYSTEM ? ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION :
                (Build.VERSION.SDK_INT >= 30 ? ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE : 0);
            startForeground(NOTIFICATION, notification(), type);
            running = true;
            prefs = getSharedPreferences("mobile", MODE_PRIVATE);
            String savedPair = prefs.getString("pair", "");
            if (!savedPair.isEmpty()) {
                try {
                    pair = new Pairing(savedPair);
                    client = pair.client();
                } catch (Exception ignored) {
                    pair = null;
                    client = null;
                }
            } else {
                pair = null;
                client = null;
            }
            if (mode == CaptureMode.SYSTEM && !Settings.canDrawOverlays(this)) throw new IllegalStateException();
            if (checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                stop("录音权限已被撤回，请重新授权", true, "error");
                return START_NOT_STICKY;
            }
            AudioRecord.Builder builder = new AudioRecord.Builder();
            if (mode == CaptureMode.SYSTEM) {
                Intent grant = intent.getParcelableExtra("projection");
                projection = getSystemService(MediaProjectionManager.class).getMediaProjection(Activity.RESULT_OK, grant);
                if (projection == null) throw new IllegalStateException();
                projection.registerCallback(new MediaProjection.Callback() {
                    @Override public void onStop() { stop("系统已结束音频采集", false, "idle"); }
                }, ui);
                builder.setAudioPlaybackCaptureConfig(new AudioPlaybackCaptureConfiguration.Builder(projection)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build());
            } else {
                builder.setAudioSource(MediaRecorder.AudioSource.VOICE_RECOGNITION);
            }
            int min = AudioRecord.getMinBufferSize(16000, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
            recorder = builder
                .setAudioFormat(new AudioFormat.Builder().setSampleRate(16000).setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build())
                .setBufferSizeInBytes(Math.max(8192, min * 2)).build();
            recorder.startRecording();
            if (recorder.getRecordingState() != AudioRecord.RECORDSTATE_RECORDING) throw new IllegalStateException();
            if (mode == CaptureMode.SYSTEM) overlay = new CaptionOverlay(this, prefs);
            stream = new Thread(this::streamAudio, "SubPulse-PCM");
            stream.start();
            if (pair != null && client != null) {
                connect();
            } else {
                tryRediscoverThenRetry();
            }
        } catch (Exception e) {
            android.util.Log.e("SubPulse", "capture setup: " + e.getClass().getSimpleName() + " " + e.getMessage());
            stop(mode == CaptureMode.SYSTEM ? "音频采集失败，请检查录音、共享和悬浮窗权限" : "无法使用麦克风，请检查权限或占用情况", true, "error");
        }
        return START_NOT_STICKY;
    }

    private void streamAudio() {
        android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO);
        byte[] block = new byte[1280];
        int n = 0;
        while (running && !finishing && !Thread.currentThread().isInterrupted()) {
            int r = recorder.read(block, n, block.length - n, AudioRecord.READ_BLOCKING);
            if (!running || finishing) return;
            if (r < 0) { ui.post(() -> stop("音频流已中断，请重新开始", true, "error")); return; }
            n += r;
            if (n != block.length) continue;
            n = 0;
            int peak = 0;
            double sumSq = 0;
            for (int i = 0; i < block.length; i += 2) {
                int s = (short) ((block[i] & 255) | (block[i + 1] << 8));
                int abs = Math.abs(s);
                if (abs > peak) peak = abs;
                sumSq += (double) s * s;
            }
            float rms = (float) Math.sqrt(sumSq / 640.0) / 32768f;
            float norm = Math.min(1f, rms * 10f);
            micLevel = norm > micLevel ? norm : (micLevel * 0.72f + norm * 0.28f);

            WebSocket ws = socket;
            if (!connected || ws == null) {
                if (mode == CaptureMode.INPUT && !pendingFinish) {
                    if (norm > 0.08f) lastVoice = SystemClock.elapsedRealtime();
                    inputPhase = (SystemClock.elapsedRealtime() - lastVoice < 480) ? "speaking" : "listening";
                    synchronized (preBuffer) {
                        if (preBuffer.size() >= MAX_PRE_FRAMES) preBuffer.pollFirst();
                        preBuffer.addLast(block.clone());
                    }
                }
                continue;
            }
            if (ws.queueSize() > 16000) { ws.cancel(); continue; }
            synchronized (this) {
                if (finishing || ws != socket) continue;
                ws.send(ByteString.of(block));
            }
            long now = SystemClock.elapsedRealtime();
            if (peak > 65) lastSound = now;
            if (mode == CaptureMode.INPUT) {
                if (norm > 0.08f) lastVoice = now;
                inputPhase = (now - lastVoice < 480) ? "speaking" : "listening";
            }
            boolean silent = now - lastSound > 7000;
            audioSilent = silent;
            if (silent != quiet && now - lastUpdate > 1200) {
                lastUpdate = now;
                quiet = silent;
                ui.post(() -> {
                    if (connected && !finishing) report(silent ?
                        (mode == CaptureMode.SYSTEM ? "未收到声音，请检查播放状态或应用采集限制" : "麦克风已开启 · 等待说话")
                        : "正在传输音频 · " + pair.host);
                });
            }
        }
    }

    // Stop the microphone first, then let the Mac commit the last partial utterance.
    private synchronized void finishInput() {
        if (finishing) return;
        finishing = true;
        micLevel = 0f;
        inputPhase = "processing";
        try { recorder.stop(); } catch (Exception ignored) {}
        report("正在处理最后一句…");
        if (!socket.send("finish")) {
            inputFeedback = "连接中断，最后一句可能未输入";
            stop("连接中断，最后一句可能未输入", true, "error");
            return;
        }
        ui.postDelayed(() -> {
            inputFeedback = "等待超时，请检查最后一句";
            stop("等待超时，请检查最后一句", true, "error");
        }, 12000);
    }

    private void connect() {
        if (!running) return;
        connState = retries == 0 ? "connecting" : "reconnecting";
        socket = pair.connect(client, mode.endpoint, new WebSocketListener() {
            public void onOpen(WebSocket ws, Response r) { ws.send(pair.token); }
            public void onMessage(WebSocket ws, String text) {
                ui.post(() -> {
                    if (ws != socket || !running) return;
                    try {
                        JSONObject obj = new JSONObject(text);
                        String type = obj.optString("type");
                        if ("ready".equals(type)) {
                            retries = 0;
                            lastID = 0;
                            finalized = false;
                            lastSound = SystemClock.elapsedRealtime();
                            lastVoice = 0;
                            quiet = false;
                            audioSilent = false;
                            connected = true;
                            connState = "connected";
                            if (mode == CaptureMode.INPUT) {
                                synchronized (preBuffer) {
                                    while (!preBuffer.isEmpty()) {
                                        ws.send(ByteString.of(preBuffer.pollFirst()));
                                    }
                                }
                                if (pendingFinish) {
                                    pendingFinish = false;
                                    finishInput();
                                    return;
                                }
                                inputPhase = "listening";
                            }
                            report("已连接 · " + pair.host);
                            if (overlay != null) overlay.show("", "已连接 Mac，等待声音", false);
                        } else if (mode == CaptureMode.INPUT && "finished".equals(type)) {
                            String msg = obj.getString("message");
                            String echoed = obj.optString("text", "");
                            inputFeedback = msg;
                            if (!echoed.isEmpty()) inputText = echoed;
                            inputPhase = "done";
                            stop(msg, false, "ready");
                        } else if (mode == CaptureMode.INPUT && "input".equals(type)) {
                            String msg = obj.getString("message");
                            String echoed = obj.optString("text", "");
                            inputFeedback = msg;
                            if (!echoed.isEmpty()) inputText = echoed;
                            if (!msg.contains("未识别")) inputCount += 1;
                            if (!finishing) report(msg);
                        } else if (overlay != null && "caption".equals(type)) {
                            int id = obj.getInt("id");
                            if (id < lastID || (id == lastID && finalized)) return;
                            lastID = id;
                            finalized = obj.getBoolean("final");
                            overlay.show(obj.getString("source"), obj.getString("text"), finalized);
                        }
                    } catch (Exception ignored) {}
                });
            }
            public void onClosing(WebSocket ws, int code, String reason) { ws.close(code, null); lost(ws, code); }
            public void onClosed(WebSocket ws, int code, String reason) { lost(ws, code); }
            public void onFailure(WebSocket ws, Throwable t, Response r) {
                android.util.Log.w("SubPulse", "WebSocket: " + t.getClass().getSimpleName());
                lost(ws, t instanceof javax.net.ssl.SSLException ? 4001 : 0);
            }
        });
    }

    private void tryRediscoverThenRetry() {
        discoveredThisRun = true;
        final String lastHost = pair != null ? pair.host : prefs.getString("host", "");
        new Thread(() -> {
            Pairing found = Pairing.discover(lastHost, 2000);
            ui.post(() -> {
                if (!running) return;
                if (found != null) {
                    try {
                        OkHttpClient nextClient = found.client();
                        if (client != null) { client.dispatcher().cancelAll(); client.connectionPool().evictAll(); }
                        pair = found;
                        client = nextClient;
                        prefs.edit().putString("pair", found.toUri()).putString("host", found.host).apply();
                        retries = 0;
                        report("已自动找到 Mac · " + found.host);
                        connect();
                        return;
                    } catch (Exception ignored) {}
                }
                if (mode == CaptureMode.INPUT) {
                    inputFeedback = "未在局域网找到 Mac";
                    stop("未找到 Mac，请确认同一 Wi-Fi 且电脑已打开 SubPulse", true, "error");
                } else {
                    scheduleReconnect();
                }
            });
        }, "SubPulse-Discover").start();
    }

    private void scheduleReconnect() {
        if (retries >= 12) {
            stop("无法连接，请检查 Mac 手机服务", true, "error");
            return;
        }
        int delay = Math.min(8, 1 << Math.min(3, retries++));
        connState = "reconnecting";
        report("未找到 Mac · " + delay + " 秒后重试");
        ui.postDelayed(() -> {
            if (!running) return;
            if (pair == null || client == null) tryRediscoverThenRetry();
            else connect();
        }, delay * 1000L);
    }

    private void lost(WebSocket ws, int code) {
        ui.post(() -> {
            if (!running || ws != socket) return;
            socket = null;
            connected = false;
            micLevel = 0f;
            if (code == 4004) { stop("请先在 Mac 开启「允许手机语音输入」", true, "permission_error"); return; }
            if (finishing) {
                inputFeedback = "连接中断，最后一句可能未输入";
                stop("连接中断，最后一句可能未输入", true, "error");
                return;
            }
            if (code == 4002) { stop("Mac 正在为另一台手机提供字幕", true, "busy"); return; }
            if ((code == 0 || code == 4001) && !discoveredThisRun) {
                connState = "connecting";
                report("正在局域网查找 Mac…");
                tryRediscoverThenRetry();
                return;
            }
            if (code == 4001) { stop("连接校验失败，请确认 Mac 版本一致", true, "error"); return; }
            if (mode == CaptureMode.INPUT) {
                inputFeedback = "语音输入已中断，请重新开始";
                stop("语音输入已中断，请检查 Mac 连接后重新开始", true, "error");
                return;
            }
            scheduleReconnect();
        });
    }

    private void stop(String message, boolean error, String nextConnState) {
        if (stopping) return;
        stopping = true;
        endWithError = error;
        connState = nextConnState;
        status = message;
        stopSelf();
    }

    public void onDestroy() {
        running = false;
        connected = false;
        finishing = false;
        pendingFinish = false;
        micLevel = 0f;
        audioSilent = false;
        synchronized (preBuffer) { preBuffer.clear(); }
        if (!stopping) {
            status = "已停止";
            connState = "idle";
        } else if (!endWithError && "connecting".equals(connState)) {
            connState = "idle";
        }
        if (!"done".equals(inputPhase)) inputPhase = "idle";
        stopping = true;
        ui.removeCallbacksAndMessages(null);
        if (stream != null) stream.interrupt();
        if (recorder != null) {
            try { recorder.stop(); } catch (Exception ignored) {}
            recorder.release();
        }
        if (socket != null) socket.close(1000, "stop");
        if (client != null) { client.dispatcher().cancelAll(); client.connectionPool().evictAll(); }
        if (projection != null) projection.stop();
        if (overlay != null) overlay.close();
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }

    @Override public void onConfigurationChanged(Configuration c) { super.onConfigurationChanged(c); if (overlay != null) overlay.apply(); }
    @Override public IBinder onBind(Intent i) { return null; }
}
