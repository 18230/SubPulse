package com.subpulse.mobile;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.media.*;
import android.media.projection.MediaProjectionConfig;
import android.media.projection.MediaProjectionManager;
import android.net.Uri;
import android.os.*;
import android.provider.Settings;
import android.text.TextUtils;
import android.view.*;
import android.widget.*;
import java.util.concurrent.atomic.AtomicBoolean;
import okhttp3.*;

public class MainActivity extends Activity {
    static final int INK = 0xff112421, MUTED = 0xff627672, TEAL = 0xff0b6b5a, TEAL_SOFT = 0xffe6f2ee;
    static final int PAPER = 0xfff3f6f5, CARD = 0xffffffff, DARK = 0xff0f2925, BORDER = 0xffe3ebe8;
    static final int TRACK = 0xffe5ecea, DANGER = 0xffd14343;
    static final int AUDIO = 14, PROJECT = 15;

    TextView device, state, help, holdHint;
    View statusDot;
    Button start, demo;
    LinearLayout content, options, inputStatusCard, inputZone, systemActions, connCard;
    VoicePulseView pulseView;
    HoldToTalkButton holdButton;
    TextView footnote, inputGuide, inputStatusTitle, inputStatusDetail;
    CaptureMode mode;
    final Button[] modes = new Button[CaptureMode.values().length];
    SharedPreferences prefs;
    MediaPlayer player;

    private static final long HEARTBEAT_INTERVAL_MS = 5000;
    boolean checking;
    private boolean heartbeatInFlight;
    private boolean foreground;
    private boolean autoConnectAttempted;
    private volatile WebSocket heartbeatSocket;
    private volatile OkHttpClient heartbeatClient;
    private boolean isHolding;
    private boolean cancelSlide;
    private long holdStartMs;
    private float touchStartY;
    private String checkStatus = "";
    private GradientDrawable statusDotBg;
    private int lastDotColor = -1;
    private float pageScale, spacingScale;

    final Handler ui = new Handler(Looper.getMainLooper());
    final Runnable update = new Runnable() {
        public void run() {
            boolean running = CaptionService.running;
            String savedHost = prefs.getString("host", "");
            String hostText = !savedHost.isEmpty() ? savedHost : (checking ? "正在查找 Mac…" : "未连接 Mac");
            if (!hostText.contentEquals(device.getText())) device.setText(hostText);

            String connLabel;
            int dotColor;
            if (checking) {
                connLabel = checkStatus;
                dotColor = 0xfff6c15b;
            } else {
                switch (CaptionService.connState) {
                    case "connecting": connLabel = "正在自动连接…"; dotColor = 0xfff6c15b; break;
                    case "ready": connLabel = "连接成功"; dotColor = 0xff4ce0a0; break;
                    case "connected": connLabel = "已连接"; dotColor = 0xff4ce0a0; break;
                    case "reconnecting": connLabel = "连接断开 · 重连中"; dotColor = 0xfff6c15b; break;
                    case "permission_error": connLabel = "请在 Mac 开启「允许手机语音输入」"; dotColor = 0xfff6c15b; break;
                    case "busy": connLabel = "Mac 正在服务另一台手机"; dotColor = 0xfff6c15b; break;
                    case "error": connLabel = "未找到 Mac，点击此处重试"; dotColor = 0xffff8d8d; break;
                    default:
                        connLabel = savedHost.isEmpty() ? "正在自动查找局域网 Mac" : "点击卡片刷新连接";
                        dotColor = 0xff8bc4b2;
                        break;
                }
            }
            if (!connLabel.contentEquals(state.getText())) state.setText(connLabel);
            if (dotColor != lastDotColor) {
                lastDotColor = dotColor;
                statusDotBg.setColor(dotColor);
            }

            for (Button b : modes) b.setEnabled(!running && !checking && !isHolding);

            boolean input = mode == CaptureMode.INPUT;
            start.setText(running ? "停止实时翻译" : "开始实时翻译");
            start.setEnabled(!CaptionService.finishing);
            demo.setEnabled(CaptionService.connected && !input);

            if (input) {
                updateInputCard(running);
                boolean canHold = !CaptionService.finishing;
                holdButton.setVisualState(isHolding, cancelSlide, CaptionService.finishing, canHold);
                String hint;
                int hintColor;
                if (isHolding && cancelSlide) {
                    hint = "松开手指，取消本次输入";
                    hintColor = DANGER;
                } else if (isHolding) {
                    hint = "松开结束 · 上滑取消";
                    hintColor = TEAL;
                } else if (CaptionService.finishing) {
                    hint = "正在识别最后一句…";
                    hintColor = 0xff2b6cb0;
                } else {
                    hint = "按住说话 · 松开完成输入";
                    hintColor = MUTED;
                }
                if (!hint.contentEquals(holdHint.getText())) holdHint.setText(hint);
                holdHint.setTextColor(hintColor);
            } else {
                String nextHelp;
                if (running && CaptionService.connected && CaptionService.audioSilent) {
                    nextHelp = "暂未收到播放声音，请检查音量或应用限制。";
                } else {
                    nextHelp = running ? "切换到视频应用即可，通知栏可随时停止。" :
                        "自动连接同局域网 Mac，默认共享整个屏幕音频。";
                }
                if (!nextHelp.contentEquals(help.getText())) help.setText(nextHelp);
                pulseView.setState("idle");
                holdButton.setVisualState(false, false, false, false);
            }
            ui.postDelayed(this, (running || isHolding) && input ? 90 : 450);
        }
    };

    private void updateInputCard(boolean running) {
        String phase;
        if (isHolding && cancelSlide) phase = "cancel";
        else if (running) phase = CaptionService.inputPhase;
        else if ("done".equals(CaptionService.inputPhase)) phase = "done";
        else phase = "idle";
        pulseView.setState(phase);

        String title;
        String fb = CaptionService.inputFeedback;
        switch (phase) {
            case "cancel": title = "松开取消输入"; break;
            case "connecting": title = "正在连接 Mac…"; break;
            case "listening": title = "正在聆听，请说话"; break;
            case "speaking": title = "正在接收语音…"; break;
            case "processing": title = "正在识别并输入…"; break;
            case "done": title = (fb != null && !fb.isEmpty()) ? fb : "输入完成"; break;
            default: title = "准备就绪"; break;
        }
        if (!title.contentEquals(inputStatusTitle.getText())) inputStatusTitle.setText(title);

        String echoed = CaptionService.inputText;
        String detail;
        if (isHolding && cancelSlide) {
            detail = "本次录音不会发送到电脑";
        } else if (echoed != null && !echoed.isEmpty() && !running) {
            detail = "「" + echoed + "」";
        } else if (echoed != null && !echoed.isEmpty() && running) {
            detail = echoed;
        } else if (fb != null && !fb.isEmpty() && !"done".equals(phase)) {
            if (running && CaptionService.inputCount > 0 && !fb.contains("句")) {
                detail = fb + " · 已输入 " + CaptionService.inputCount + " 句";
            } else {
                detail = fb;
            }
        } else {
            detail = "文字同步显示在 Mac 悬浮框，直达光标输入框";
        }
        if (!detail.contentEquals(inputStatusDetail.getText())) inputStatusDetail.setText(detail);
    }

    int dp(float n) { return Math.round(getResources().getDisplayMetrics().density * n * pageScale); }
    int gap(float n) { return Math.round(dp(n) * spacingScale); }

    GradientDrawable rounded(int color, float radiusDp) {
        GradientDrawable b = new GradientDrawable();
        b.setColor(color);
        b.setCornerRadius(dp(radiusDp));
        return b;
    }

    GradientDrawable roundedStroke(int color, float radiusDp, int strokeColor, float strokeDp) {
        GradientDrawable b = rounded(color, radiusDp);
        b.setStroke(Math.max(1, Math.round(getResources().getDisplayMetrics().density * strokeDp)), strokeColor);
        return b;
    }

    LinearLayout box(LinearLayout parent, float marginTop) {
        LinearLayout panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, -2);
        lp.topMargin = gap(marginTop);
        parent.addView(panel, lp);
        return panel;
    }

    TextView label(LinearLayout parent, String value, float size, int color, boolean bold) {
        TextView t = new TextView(this);
        t.setText(value);
        t.setTextSize(Math.max(11f, size * pageScale));
        t.setTextColor(color);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        t.setLineSpacing(gap(2), 1);
        parent.addView(t);
        return t;
    }

    void styleFlatButton(Button b) {
        b.setAllCaps(false);
        b.setSingleLine(true);
        b.setMinWidth(0);
        b.setMinimumWidth(0);
        b.setMinHeight(0);
        b.setMinimumHeight(0);
        b.setStateListAnimator(null);
        b.setElevation(0f);
    }

    Button button(LinearLayout parent, String title, boolean primary, View.OnClickListener action) {
        Button b = new Button(this);
        b.setText(title);
        b.setTextSize((primary ? 16.5f : 14f) * pageScale);
        styleFlatButton(b);
        b.setBackground(primary ? rounded(TEAL, 16) : rounded(TEAL_SOFT, 14));
        b.setTextColor(primary ? Color.WHITE : TEAL);
        if (primary) b.setTypeface(Typeface.DEFAULT_BOLD);
        b.setPadding(dp(12), 0, dp(12), 0);
        b.setOnClickListener(action);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, dp(primary ? 52 : 44));
        lp.topMargin = gap(primary ? 12 : 8);
        parent.addView(b, lp);
        return b;
    }

    private void addDivider(LinearLayout parent) {
        View d = new View(this);
        d.setBackgroundColor(0xffedf2f0);
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-1, Math.max(1, dp(1)));
        lp.topMargin = gap(6);
        lp.bottomMargin = gap(6);
        parent.addView(d, lp);
    }

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        prefs = getSharedPreferences("mobile", MODE_PRIVATE);
        Configuration window = getResources().getConfiguration();
        float available = Math.min(window.screenHeightDp / 930f, window.screenWidthDp / 400f);
        pageScale = Math.max(.74f, Math.min(.86f, available));
        spacingScale = Math.max(.42f, Math.min(1f, (window.screenHeightDp - 500) / 330f));

        ScrollView page = new ScrollView(this);
        page.setVerticalScrollBarEnabled(false);
        page.setHorizontalScrollBarEnabled(false);
        page.setOverScrollMode(View.OVER_SCROLL_NEVER);
        page.setFillViewport(true);
        page.setBackgroundColor(PAPER);
        page.setOnApplyWindowInsetsListener((v, i) -> {
            Insets insets = i.getSystemWindowInsets();
            v.setPadding(dp(20) + insets.left, insets.top + gap(16), dp(20) + insets.right, insets.bottom + gap(16));
            return i;
        });
        getWindow().getDecorView().setSystemUiVisibility(
            View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);

        content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        page.addView(content);

        // Header row
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        content.addView(header, new LinearLayout.LayoutParams(-1, -2));

        TextView brand = new TextView(this);
        brand.setText("SubPulse");
        brand.setTextSize(26 * pageScale);
        brand.setTextColor(INK);
        brand.setTypeface(Typeface.DEFAULT_BOLD);
        header.addView(brand, new LinearLayout.LayoutParams(0, -2, 1f));

        TextView badge = new TextView(this);
        badge.setText("v0.9");
        badge.setTextSize(11.5f * pageScale);
        badge.setTextColor(MUTED);
        badge.setBackground(rounded(0xffe6ecea, 10));
        badge.setPadding(dp(9), dp(3), dp(9), dp(3));
        header.addView(badge);

        // Segmented tab pill bar
        LinearLayout selector = box(content, 16);
        selector.setOrientation(LinearLayout.HORIZONTAL);
        selector.setBackground(rounded(TRACK, 16));
        selector.setPadding(dp(4), dp(4), dp(4), dp(4));
        for (CaptureMode m : CaptureMode.values()) {
            Button b = new Button(this);
            b.setText(m.title);
            b.setTextSize(14.5f * pageScale);
            styleFlatButton(b);
            b.setOnClickListener(v -> {
                if (!CaptionService.running && !isHolding) {
                    prefs.edit().putString("mode", m.name()).apply();
                    selectMode(m);
                    updateNow();
                }
            });
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, dp(40), 1f);
            selector.addView(b, lp);
            modes[m.ordinal()] = b;
        }

        // Ultra-clean LAN connection card — tap anywhere on it to re-scan if offline
        connCard = box(content, 14);
        connCard.setBackground(rounded(DARK, 22));
        connCard.setPadding(dp(20), gap(16), dp(20), gap(16));
        connCard.setOnClickListener(v -> {
            if (!CaptionService.running && !checking && !isHolding) {
                discoverMac(false);
            }
        });

        TextView cardLabel = new TextView(this);
        cardLabel.setText("MAC · 局域网自动连接");
        cardLabel.setTextSize(Math.max(11f, 11.5f * pageScale));
        cardLabel.setTextColor(0xff92cbb8);
        cardLabel.setTypeface(Typeface.DEFAULT_BOLD);
        connCard.addView(cardLabel);

        device = label(connCard, prefs.getString("host", "正在查找 Mac…"), 24, Color.WHITE, true);
        device.setSingleLine(true);
        device.setEllipsize(TextUtils.TruncateAt.END);
        device.setFontFeatureSettings("tnum");
        device.setPadding(0, gap(6), 0, gap(2));

        LinearLayout stateRow = new LinearLayout(this);
        stateRow.setOrientation(LinearLayout.HORIZONTAL);
        stateRow.setGravity(Gravity.CENTER_VERTICAL);
        connCard.addView(stateRow, new LinearLayout.LayoutParams(-1, dp(22)));

        statusDot = new View(this);
        statusDotBg = new GradientDrawable();
        statusDotBg.setShape(GradientDrawable.OVAL);
        statusDotBg.setColor(0xff6e8782);
        statusDot.setBackground(statusDotBg);
        LinearLayout.LayoutParams dotLp = new LinearLayout.LayoutParams(dp(8), dp(8));
        dotLp.setMarginEnd(dp(8));
        stateRow.addView(statusDot, dotLp);

        state = new TextView(this);
        state.setTextSize(Math.max(11.5f, 13.5f * pageScale));
        state.setTextColor(0xffbfead9);
        state.setSingleLine(true);
        state.setEllipsize(TextUtils.TruncateAt.END);
        stateRow.addView(state, new LinearLayout.LayoutParams(0, -2, 1f));

        // ── SYSTEM (real-time translation) section ───────────────────────────
        systemActions = box(content, 14);
        help = label(systemActions, "", 13f, MUTED, false);
        help.setLines(1);
        help.setMaxLines(1);
        help.setEllipsize(TextUtils.TruncateAt.END);
        help.setPadding(dp(4), 0, dp(4), gap(2));

        start = button(systemActions, "开始实时翻译", true, v -> {
            if (CaptionService.running) {
                startService(new Intent(this, CaptionService.class).setAction("stop"));
                return;
            }
            requestStartSystem();
        });
        demo = button(systemActions, "播放英文测试音频", false, v -> playDemo());

        options = box(content, 12);
        options.setBackground(roundedStroke(CARD, 20, BORDER, 1f));
        options.setPadding(dp(18), gap(12), dp(18), gap(14));
        TextView optTitle = label(options, "手机悬浮字幕", 15.5f, INK, true);
        optTitle.setPadding(0, 0, 0, gap(6));
        toggle(options, "显示原文", "original", true);
        addDivider(options);
        toggle(options, "锁定位置，点击穿透", "locked", false);
        addDivider(options);
        slider(options, "中文字号", "size", 14, 32, 20, "pt");
        slider(options, "背景不透明度", "opacity", 20, 95, 76, "%");
        Button resetBtn = button(options, "重置字幕位置", false, v -> prefs.edit().remove("x").remove("y").apply());
        resetBtn.setBackground(rounded(0xfff1f5f4, 12));
        resetBtn.setTextColor(MUTED);

        footnote = label(content, "部分应用会限制内部声音采集。", 12f, MUTED, false);
        footnote.setPadding(dp(4), gap(10), dp(4), 0);

        // ── INPUT (WeChat-style hold-to-talk) section ────────────────────────
        inputZone = box(content, 18);
        inputZone.setGravity(Gravity.CENTER_HORIZONTAL);
        inputZone.setLayoutParams(new LinearLayout.LayoutParams(-1, 0, 1f));
        ((LinearLayout.LayoutParams) inputZone.getLayoutParams()).topMargin = gap(18);

        inputStatusCard = new LinearLayout(this);
        inputStatusCard.setOrientation(LinearLayout.VERTICAL);
        inputStatusCard.setGravity(Gravity.CENTER_HORIZONTAL);
        inputStatusCard.setBackground(roundedStroke(CARD, 22, BORDER, 1f));
        inputStatusCard.setPadding(dp(20), gap(18), dp(20), gap(18));
        inputZone.addView(inputStatusCard, new LinearLayout.LayoutParams(-1, -2));

        pulseView = new VoicePulseView(this);
        LinearLayout.LayoutParams pulseLp = new LinearLayout.LayoutParams(dp(58), dp(34));
        pulseLp.bottomMargin = gap(8);
        inputStatusCard.addView(pulseView, pulseLp);

        inputStatusTitle = new TextView(this);
        inputStatusTitle.setTextSize(Math.max(13f, 16.5f * pageScale));
        inputStatusTitle.setTextColor(INK);
        inputStatusTitle.setTypeface(Typeface.DEFAULT_BOLD);
        inputStatusTitle.setGravity(Gravity.CENTER);
        inputStatusTitle.setSingleLine(true);
        inputStatusTitle.setEllipsize(TextUtils.TruncateAt.END);
        inputStatusCard.addView(inputStatusTitle, new LinearLayout.LayoutParams(-1, -2));

        inputStatusDetail = new TextView(this);
        inputStatusDetail.setTextSize(Math.max(11.5f, 13f * pageScale));
        inputStatusDetail.setTextColor(MUTED);
        inputStatusDetail.setGravity(Gravity.CENTER);
        inputStatusDetail.setMaxLines(2);
        inputStatusDetail.setEllipsize(TextUtils.TruncateAt.END);
        inputStatusDetail.setPadding(0, dp(5), 0, 0);
        inputStatusCard.addView(inputStatusDetail, new LinearLayout.LayoutParams(-1, -2));

        View topSpacer = new View(this);
        inputZone.addView(topSpacer, new LinearLayout.LayoutParams(-1, 0, 0.55f));

        int btnSize = dp(176);
        holdButton = new HoldToTalkButton(this);
        LinearLayout.LayoutParams holdLp = new LinearLayout.LayoutParams(btnSize, btnSize);
        holdLp.topMargin = gap(10);
        inputZone.addView(holdButton, holdLp);
        setupHoldGesture();

        holdHint = new TextView(this);
        holdHint.setText("按住说话 · 松开完成输入");
        holdHint.setTextSize(Math.max(12f, 14f * pageScale));
        holdHint.setTextColor(MUTED);
        holdHint.setGravity(Gravity.CENTER);
        holdHint.setPadding(0, gap(6), 0, gap(8));
        inputZone.addView(holdHint, new LinearLayout.LayoutParams(-1, -2));

        View bottomSpacer = new View(this);
        inputZone.addView(bottomSpacer, new LinearLayout.LayoutParams(-1, 0, 0.45f));

        inputGuide = label(content, "光标在输入框内直接输入 · 不在输入框内自动复制剪贴板", 11.5f, 0xff829490, false);
        inputGuide.setGravity(Gravity.CENTER);
        inputGuide.setPadding(0, gap(4), 0, gap(4));

        String savedMode = prefs.getString("mode", "SYSTEM");
        CaptureMode initial = CaptureMode.from(savedMode);
        if (!initial.name().equals(savedMode)) prefs.edit().putString("mode", initial.name()).apply();
        selectMode(initial);
        setContentView(page);
    }

    private void setupHoldGesture() {
        final float cancelThresholdPx = dp(96);
        holdButton.setOnTouchListener((v, event) -> {
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN: {
                    if (CaptionService.finishing || CaptionService.running) return true;
                    if (!hasInputPermissions()) {
                        requestInputPermissions();
                        return true;
                    }
                    v.getParent().requestDisallowInterceptTouchEvent(true);
                    isHolding = true;
                    cancelSlide = false;
                    holdStartMs = SystemClock.elapsedRealtime();
                    touchStartY = event.getRawY();
                    v.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS);
                    CaptionService.inputFeedback = "";
                    CaptionService.inputText = "";
                    CaptionService.inputPhase = "connecting";
                    startForegroundService(new Intent(this, CaptionService.class).putExtra("mode", CaptureMode.INPUT.name()));
                    ui.removeCallbacks(update);
                    ui.post(update);
                    return true;
                }
                case MotionEvent.ACTION_MOVE: {
                    if (!isHolding) return true;
                    boolean shouldCancel = (touchStartY - event.getRawY()) > cancelThresholdPx;
                    if (shouldCancel != cancelSlide) {
                        cancelSlide = shouldCancel;
                        v.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK);
                        ui.removeCallbacks(update);
                        ui.post(update);
                    }
                    return true;
                }
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL: {
                    if (!isHolding) return true;
                    v.getParent().requestDisallowInterceptTouchEvent(false);
                    boolean cancelled = event.getActionMasked() == MotionEvent.ACTION_CANCEL || cancelSlide;
                    long heldMs = SystemClock.elapsedRealtime() - holdStartMs;
                    isHolding = false;
                    cancelSlide = false;
                    v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
                    if (cancelled) {
                        startService(new Intent(this, CaptionService.class).setAction("cancel"));
                    } else if (heldMs < 200) {
                        CaptionService.inputFeedback = "说话时间太短，请按住不放再说";
                        startService(new Intent(this, CaptionService.class).setAction("cancel"));
                    } else {
                        startService(new Intent(this, CaptionService.class).setAction("stop"));
                    }
                    ui.removeCallbacks(update);
                    ui.post(update);
                    return true;
                }
                default:
                    return true;
            }
        });
    }

    private boolean hasInputPermissions() {
        return granted(Manifest.permission.RECORD_AUDIO) &&
            (Build.VERSION.SDK_INT < 33 || granted(Manifest.permission.POST_NOTIFICATIONS));
    }

    private void requestInputPermissions() {
        requestPermissions(Build.VERSION.SDK_INT >= 33
            ? new String[]{Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS}
            : new String[]{Manifest.permission.RECORD_AUDIO}, AUDIO);
    }

    void selectMode(CaptureMode next) {
        mode = next;
        for (CaptureMode m : CaptureMode.values()) {
            Button b = modes[m.ordinal()];
            boolean active = m == mode;
            b.setSelected(active);
            b.setBackground(active ? rounded(CARD, 13) : null);
            b.setTextColor(active ? INK : MUTED);
            b.setTypeface(active ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
            b.setElevation(active ? dp(1.5f) : 0f);
        }
        boolean input = mode == CaptureMode.INPUT;
        systemActions.setVisibility(input ? View.GONE : View.VISIBLE);
        options.setVisibility(input ? View.GONE : View.VISIBLE);
        demo.setVisibility(input ? View.GONE : View.VISIBLE);
        footnote.setVisibility(input ? View.GONE : View.VISIBLE);
        inputZone.setVisibility(input ? View.VISIBLE : View.GONE);
        inputStatusCard.setVisibility(input ? View.VISIBLE : View.GONE);
        inputGuide.setVisibility(input ? View.VISIBLE : View.GONE);
    }

    private void autoConnectOnOpen() {
        if (autoConnectAttempted || checking || CaptionService.running) return;
        autoConnectAttempted = true;
        discoverMac(true);
    }

    private void discoverMac(boolean quiet) {
        checking = true;
        checkStatus = "正在自动搜索局域网 Mac…";
        ui.removeCallbacks(update);
        ui.post(update);
        final String lastHost = prefs.getString("host", "");
        new Thread(() -> {
            Pairing found = Pairing.discover(lastHost, 2000);
            runOnUiThread(() -> {
                if (isFinishing() || isDestroyed()) { checking = false; return; }
                if (found == null) {
                    checking = false;
                    CaptionService.connState = "error";
                    if (!quiet || lastHost.isEmpty()) {
                        toast("未找到 Mac，请确认同一 Wi-Fi 且电脑已打开 SubPulse");
                    } else {
                        toast("未找到 Mac，点击顶部卡片可重试");
                    }
                    updateNow();
                    return;
                }
                verifyAndSave(found);
            });
        }, "SubPulse-Discover").start();
    }

    private void verifyAndSave(Pairing p) {
        try {
            OkHttpClient client = p.client(3);
            checkStatus = "正在连接 " + p.host + "…";
            ui.removeCallbacks(update);
            ui.post(update);
            AtomicBoolean finished = new AtomicBoolean();
            WebSocket socket = p.connect(client, "check", new WebSocketListener() {
                void finish(boolean ok) {
                    if (!finished.compareAndSet(false, true)) return;
                    runOnUiThread(() -> {
                        checking = false;
                        if (isFinishing() || isDestroyed()) return;
                        if (ok) {
                            prefs.edit().putString("pair", p.toUri()).putString("host", p.host).apply();
                            CaptionService.connState = "ready";
                            toast("连接成功");
                        } else {
                            CaptionService.connState = "error";
                            toast("未找到 Mac，请确认同一 Wi-Fi 且电脑已打开 SubPulse");
                        }
                        updateNow();
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) { ws.send(p.token); }
                public void onMessage(WebSocket ws, String text) { finish(text.equals("{\"type\":\"ok\"}")); ws.close(1000, "done"); }
                public void onFailure(WebSocket ws, Throwable e, Response r) { finish(false); }
                public void onClosed(WebSocket ws, int code, String reason) { finish(false); }
            });
            ui.postDelayed(() -> { if (!finished.get()) socket.cancel(); }, 4000);
        } catch (Exception e) {
            checking = false;
            CaptionService.connState = "error";
            updateNow();
        }
    }

    void toggle(LinearLayout parent, String text, String key, boolean initial) {
        Switch sw = new Switch(this);
        sw.setText(text);
        sw.setTextColor(INK);
        sw.setTextSize(14.5f * pageScale);
        sw.setMinHeight(dp(42));
        sw.setThumbTintList(new ColorStateList(
            new int[][]{{android.R.attr.state_checked}, {}},
            new int[]{TEAL, 0xffffffff}));
        sw.setTrackTintList(new ColorStateList(
            new int[][]{{android.R.attr.state_checked}, {}},
            new int[]{0xff9ed2c4, 0xffd5dedb}));
        sw.setChecked(prefs.getBoolean(key, initial));
        sw.setOnCheckedChangeListener((v, checked) -> prefs.edit().putBoolean(key, checked).apply());
        parent.addView(sw);
    }

    void slider(LinearLayout parent, String text, String key, int min, int max, int initial, String unit) {
        int value = prefs.getInt(key, initial);
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        parent.addView(row, new LinearLayout.LayoutParams(-1, -2));

        TextView title = new TextView(this);
        title.setText(text);
        title.setTextSize(14f * pageScale);
        title.setTextColor(INK);
        row.addView(title, new LinearLayout.LayoutParams(0, -2, 1f));

        TextView valView = new TextView(this);
        valView.setText(value + unit);
        valView.setTextSize(13f * pageScale);
        valView.setTextColor(TEAL);
        valView.setTypeface(Typeface.DEFAULT_BOLD);
        valView.setFontFeatureSettings("tnum");
        row.addView(valView);

        SeekBar bar = new SeekBar(this);
        bar.setMin(min);
        bar.setMax(max);
        bar.setProgress(value);
        bar.setProgressTintList(ColorStateList.valueOf(TEAL));
        bar.setThumbTintList(ColorStateList.valueOf(TEAL));
        bar.setProgressBackgroundTintList(ColorStateList.valueOf(0xffdce5e2));
        bar.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
            public void onStartTrackingTouch(SeekBar b) {}
            public void onStopTrackingTouch(SeekBar b) {}
            public void onProgressChanged(SeekBar b, int n, boolean user) {
                if (user) {
                    valView.setText(n + unit);
                    prefs.edit().putInt(key, n).apply();
                }
            }
        });
        LinearLayout.LayoutParams blp = new LinearLayout.LayoutParams(-1, dp(34));
        blp.bottomMargin = gap(4);
        parent.addView(bar, blp);
    }

    boolean granted(String perm) { return checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED; }

    void requestStartSystem() {
        if (!Settings.canDrawOverlays(this)) {
            new AlertDialog.Builder(this).setTitle("显示悬浮字幕")
                .setMessage("请允许 SubPulse 显示在其他应用上层。授权后返回并再次点击开始。")
                .setPositiveButton("打开设置", (d, w) -> startActivity(new Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:" + getPackageName()))))
                .setNegativeButton("取消", null).show();
            return;
        }
        if (!hasInputPermissions()) {
            requestInputPermissions();
            return;
        }
        capture();
    }

    void capture() {
        if (mode == CaptureMode.INPUT) {
            startForegroundService(new Intent(this, CaptionService.class).putExtra("mode", mode.name()));
            return;
        }
        MediaProjectionManager mgr = getSystemService(MediaProjectionManager.class);
        Intent captureIntent = Build.VERSION.SDK_INT >= 34
            ? mgr.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            : mgr.createScreenCaptureIntent();
        startActivityForResult(captureIntent, PROJECT);
    }

    @Override public void onRequestPermissionsResult(int request, String[] permissions, int[] results) {
        super.onRequestPermissionsResult(request, permissions, results);
        if (request == AUDIO && hasInputPermissions()) {
            if (mode == CaptureMode.SYSTEM) capture();
            else toast("已授权麦克风，长按中间圆形按钮即可说话");
        } else toast("请在系统设置中允许所需权限");
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (result != RESULT_OK || data == null) return;
        if (request == PROJECT) {
            startForegroundService(new Intent(this, CaptionService.class).putExtra("projection", data));
        }
    }

    void playDemo() {
        if (player != null) player.release();
        player = MediaPlayer.create(this, R.raw.example);
        if (player != null) player.start();
    }

    void toast(String message) { Toast.makeText(this, message, Toast.LENGTH_LONG).show(); }
    void updateNow() { if (hasWindowFocus()) { ui.removeCallbacks(update); ui.post(update); } }
    private final Runnable heartbeat = new Runnable() {
        public void run() {
            if (!foreground) return;
            if (!CaptionService.running && !checking && !heartbeatInFlight && !isHolding) {
                runSilentHeartbeat();
            }
            ui.postDelayed(this, HEARTBEAT_INTERVAL_MS);
        }
    };

    private void cancelHeartbeat() {
        ui.removeCallbacks(heartbeat);
        WebSocket ws = heartbeatSocket;
        heartbeatSocket = null;
        if (ws != null) ws.cancel();
        OkHttpClient c = heartbeatClient;
        heartbeatClient = null;
        if (c != null) {
            c.dispatcher().cancelAll();
            c.dispatcher().executorService().shutdown();
        }
        heartbeatInFlight = false;
    }

    private void runSilentHeartbeat() {
        String raw = prefs.getString("pair", "");
        if (raw.isEmpty()) {
            rediscoverSilently();
            return;
        }
        final Pairing p;
        try {
            p = new Pairing(raw);
        } catch (Exception e) {
            rediscoverSilently();
            return;
        }
        try {
            final OkHttpClient client = p.client(2);
            heartbeatInFlight = true;
            heartbeatClient = client;
            final AtomicBoolean done = new AtomicBoolean();
            final WebSocket socket = p.connect(client, "check", new WebSocketListener() {
                void finish(WebSocket ws, boolean ok) {
                    if (!done.compareAndSet(false, true)) return;
                    runOnUiThread(() -> {
                        if (heartbeatSocket == ws) heartbeatSocket = null;
                        if (heartbeatClient == client) heartbeatClient = null;
                        if (!foreground || isFinishing() || isDestroyed() || CaptionService.running) {
                            heartbeatInFlight = false;
                            return;
                        }
                        if (ok) {
                            heartbeatInFlight = false;
                            boolean wasOffline = !"ready".equals(CaptionService.connState) && !"connected".equals(CaptionService.connState);
                            CaptionService.connState = "ready";
                            if (wasOffline) {
                                toast("连接成功");
                                updateNow();
                            }
                        } else {
                            rediscoverSilently();
                        }
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) { ws.send(p.token); }
                public void onMessage(WebSocket ws, String text) { finish(ws, "{\"type\":\"ok\"}".equals(text)); ws.close(1000, "hb"); }
                public void onFailure(WebSocket ws, Throwable e, Response r) { finish(ws, false); }
                public void onClosed(WebSocket ws, int code, String reason) { finish(ws, false); }
            });
            heartbeatSocket = socket;
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 3000);
        } catch (Exception e) {
            heartbeatInFlight = false;
            rediscoverSilently();
        }
    }

    private void rediscoverSilently() {
        final String lastHost = prefs.getString("host", "");
        heartbeatInFlight = true;
        new Thread(() -> {
            Pairing found = Pairing.discover(lastHost, 1500);
            runOnUiThread(() -> {
                heartbeatInFlight = false;
                if (!foreground || isFinishing() || isDestroyed() || CaptionService.running) return;
                if (found != null) {
                    verifyAndSaveQuietly(found);
                } else {
                    boolean wasOnline = "ready".equals(CaptionService.connState) || "connected".equals(CaptionService.connState);
                    CaptionService.connState = "error";
                    if (wasOnline) toast("与 Mac 连接已断开");
                    updateNow();
                }
            });
        }, "SubPulse-Heartbeat").start();
    }

    private void verifyAndSaveQuietly(Pairing p) {
        try {
            final OkHttpClient client = p.client(2);
            heartbeatInFlight = true;
            heartbeatClient = client;
            final AtomicBoolean done = new AtomicBoolean();
            final WebSocket socket = p.connect(client, "check", new WebSocketListener() {
                void finish(WebSocket ws, boolean ok) {
                    if (!done.compareAndSet(false, true)) return;
                    runOnUiThread(() -> {
                        if (heartbeatSocket == ws) heartbeatSocket = null;
                        if (heartbeatClient == client) heartbeatClient = null;
                        heartbeatInFlight = false;
                        if (!foreground || isFinishing() || isDestroyed() || CaptionService.running) return;
                        boolean wasOnline = "ready".equals(CaptionService.connState) || "connected".equals(CaptionService.connState);
                        if (ok) {
                            prefs.edit().putString("pair", p.toUri()).putString("host", p.host).apply();
                            CaptionService.connState = "ready";
                            if (!wasOnline) toast("连接成功");
                        } else {
                            CaptionService.connState = "error";
                            if (wasOnline) toast("与 Mac 连接已断开");
                        }
                        updateNow();
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) { ws.send(p.token); }
                public void onMessage(WebSocket ws, String text) { finish(ws, "{\"type\":\"ok\"}".equals(text)); ws.close(1000, "hb"); }
                public void onFailure(WebSocket ws, Throwable e, Response r) { finish(ws, false); }
                public void onClosed(WebSocket ws, int code, String reason) { finish(ws, false); }
            });
            heartbeatSocket = socket;
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 3000);
        } catch (Exception e) {
            heartbeatInFlight = false;
        }
    }

    @Override protected void onResume() {
        super.onResume();
        foreground = true;
        ui.removeCallbacks(update);
        ui.post(update);
        autoConnectOnOpen();
        ui.removeCallbacks(heartbeat);
        ui.postDelayed(heartbeat, HEARTBEAT_INTERVAL_MS);
    }
    @Override protected void onPause() {
        foreground = false;
        cancelHeartbeat();
        if (isHolding) {
            isHolding = false;
            cancelSlide = false;
            startService(new Intent(this, CaptionService.class).setAction("cancel"));
        }
        ui.removeCallbacks(update);
        super.onPause();
    }
    @Override protected void onStop() { autoConnectAttempted = false; super.onStop(); }
    @Override protected void onDestroy() { ui.removeCallbacksAndMessages(null); if (player != null) player.release(); super.onDestroy(); }
}
