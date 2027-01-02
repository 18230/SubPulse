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
import android.provider.MediaStore;
import android.provider.Settings;
import android.text.TextUtils;
import android.view.*;
import android.widget.*;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.text.SimpleDateFormat;
import java.util.*;
import java.util.concurrent.atomic.AtomicBoolean;
import okhttp3.*;
import okio.ByteString;
import org.json.JSONArray;
import org.json.JSONObject;

public class MainActivity extends Activity {
    static final int INK = 0xff112421, MUTED = 0xff627672, TEAL = 0xff0b6b5a, TEAL_SOFT = 0xffe6f2ee;
    static final int PAPER = 0xfff3f6f5, CARD = 0xffffffff, DARK = 0xff0f2925, BORDER = 0x120f2925;
    static final int TRACK = 0xffe5ecea, DANGER = 0xffd14343;
    static final int AUDIO = 14, PROJECT = 15;

    TextView cardLabel, device, state, help, holdHint;
    View statusDot;
    Button start, demo;
    LinearLayout content, options, inputStatusCard, inputZone, systemActions, connCard, clipboardZone, clipboardList;
    VoicePulseView pulseView;
    HoldToTalkButton holdButton;
    AttachClipCapsule attachClipPill, translatePill;
    LinearLayout lockedControls, remoteKeysRow, capsuleRow;
    TextView footnote, inputGuide, inputStatusTitle, inputStatusDetail, clipboardMeta;
    CaptureMode mode;
    final Button[] modes = new Button[CaptureMode.values().length];
    SharedPreferences prefs;
    ClipboardStore clipStore;
    MediaPlayer player;

    private static final long HEARTBEAT_INTERVAL_MS = 5000;
    boolean checking;
    private boolean heartbeatInFlight;
    private int checkGeneration;
    private String deviceCode = "";
    private Pairing awaitingApproval;
    private AlertDialog trustDialog;
    private volatile boolean clipSyncInFlight;
    private volatile boolean clipPushInFlight;
    private long pinnedClipId = -1;
    private final Set<Long> clipImageFetching = Collections.synchronizedSet(new HashSet<>());
    private final Runnable focusClipPush = () -> maybeAutoPushPhoneClipboard(false);
    private boolean foreground;
    private boolean autoConnectAttempted;
    private int translateSyncRev;
    private volatile WebSocket heartbeatSocket;
    private volatile OkHttpClient heartbeatClient;
    private final HoldGesture gesture = new HoldGesture();
    private boolean handsFreeLocked;
    private long lockedStartMs;
    private boolean attachClipboardArmed;
    private boolean translateArmed;
    private boolean lastReadyForTargetFetch;
    private String pendingLabelPair;
    private int labelRequest;
    private boolean clipPreviewLoading;
    private String clipPreviewKind = "";
    private String clipPreviewText = "";
    private int clipPreviewGen;
    private String snapshot = "";
    private String snapshotPair = "";
    private int selectionRevision;
    private String checkStatus = "";
    private GradientDrawable statusDotBg;
    private int lastDotColor = -1;
    private float pageScale, spacingScale;

    final Handler ui = new Handler(Looper.getMainLooper());
    final Runnable update = new Runnable() {
        public void run() {
            boolean running = CaptionService.running;
            HostPlatform platform = currentPlatform();
            String title = platform.cardTitle();
            if (!title.contentEquals(cardLabel.getText())) cardLabel.setText(title);
            String savedHost = awaitingApproval != null ? awaitingApproval.host : prefs.getString("host", "");
            String hostText = !savedHost.isEmpty() ? savedHost : (checking ? "正在查找电脑…" : "未连接电脑");
            if (!hostText.contentEquals(device.getText())) device.setText(hostText);

            String connLabel;
            int dotColor;
            if (checking) {
                connLabel = checkStatus;
                dotColor = 0xfff6c15b;
            } else {
                switch (CaptionService.connState) {
                    case "pending": connLabel = platform.pending(deviceCode); dotColor = 0xfff6c15b; break;
                    case "denied": connLabel = "未授权，点击重新申请"; dotColor = 0xffff8d8d; break;
                    case "connecting": connLabel = "正在自动连接…"; dotColor = 0xfff6c15b; break;
                    case "ready": connLabel = "连接成功"; dotColor = 0xff4ce0a0; break;
                    case "connected": connLabel = "已连接"; dotColor = 0xff4ce0a0; break;
                    case "reconnecting": connLabel = "连接断开 · 重连中"; dotColor = 0xfff6c15b; break;
                    case "permission_error": connLabel = "请在电脑端开启手机服务"; dotColor = 0xfff6c15b; break;
                    case "busy": connLabel = "电脑正在服务另一台手机"; dotColor = 0xfff6c15b; break;
                    case "error": connLabel = "未找到电脑，点击此处重试"; dotColor = 0xffff8d8d; break;
                    default:
                        connLabel = savedHost.isEmpty() ? "正在自动查找局域网电脑" : "点击卡片刷新连接";
                        dotColor = 0xff8bc4b2;
                        break;
                }
            }
            if (!connLabel.contentEquals(state.getText())) state.setText(connLabel);
            if (dotColor != lastDotColor) {
                lastDotColor = dotColor;
                statusDotBg.setColor(dotColor);
            }

            for (Button b : modes) b.setEnabled(!running && !checking && !gesture.active());

            boolean input = mode == CaptureMode.INPUT;
            boolean clip = mode == CaptureMode.CLIPBOARD;
            start.setText(running ? "停止实时翻译" : "开始实时翻译");
            start.setEnabled(!CaptionService.finishing);
            demo.setEnabled(CaptionService.connected && !input && !clip);

            if (input) {
                boolean nowReady = "ready".equals(CaptionService.connState);
                if (nowReady && !lastReadyForTargetFetch) {
                    lastReadyForTargetFetch = true;
                    requestPreview(false);
                } else if (!nowReady) {
                    lastReadyForTargetFetch = false;
                }
                updateTranslatePill();
                if (handsFreeLocked && !running) {
                    handsFreeLocked = false;
                }
                updateInputCard(running);
                boolean canHold = !CaptionService.finishing;
                boolean lockedUi = handsFreeLocked && running;
                holdButton.setVisibility(lockedUi ? View.GONE : View.VISIBLE);
                if (lockedControls != null) lockedControls.setVisibility(lockedUi ? View.VISIBLE : View.GONE);
                holdButton.setClipboardArmed(attachClipboardArmed);
                holdButton.setTranslateArmed(translateArmed);
                holdButton.setVisualState(gesture.active(), gesture.action(), CaptionService.finishing, canHold);
                if (capsuleRow != null) {
                    boolean showCapsules = !gesture.active();
                    capsuleRow.setVisibility(showCapsules ? View.VISIBLE : View.INVISIBLE);
                    attachClipPill.setEnabled(showCapsules && !CaptionService.finishing);
                    translatePill.setEnabled(showCapsules && !CaptionService.finishing);
                    capsuleRow.setAlpha(CaptionService.finishing ? 0.55f : 1f);
                }
                if (remoteKeysRow != null) {
                    boolean enableKeys = !gesture.active() && !lockedUi && !CaptionService.finishing;
                    remoteKeysRow.setAlpha(enableKeys ? 1f : 0.35f);
                    for (int i = 0; i < remoteKeysRow.getChildCount(); i++) {
                        View group = remoteKeysRow.getChildAt(i);
                        group.setEnabled(enableKeys);
                    }
                }
                String hint;
                int hintColor;
                if (gesture.active()) {
                    hint = " ";
                    hintColor = MUTED;
                } else if (lockedUi) {
                    hint = "免按住录音中 · 说完点「完成」发送";
                    hintColor = TEAL;
                } else if (CaptionService.finishing) {
                    hint = " ";
                    hintColor = 0xff2b6cb0;
                } else {
                    hint = "按住说话 · 左滑取消 · 右滑回车 · 上滑锁定";
                    hintColor = MUTED;
                }
                if (!hint.contentEquals(holdHint.getText())) holdHint.setText(hint);
                holdHint.setTextColor(hintColor);
            } else if (clip) {
                pulseView.setState("idle");
                holdButton.setVisualState(false, HoldAction.INPUT, false, false);
            } else {
                String nextHelp;
                if (running && CaptionService.connected && CaptionService.audioSilent) {
                    nextHelp = "暂未收到播放声音，请检查音量或应用限制。";
                } else {
                    nextHelp = running ? "切换到视频应用即可，通知栏可随时停止。" :
                        "自动连接同局域网电脑，默认共享整个屏幕音频。";
                }
                if (!nextHelp.contentEquals(help.getText())) help.setText(nextHelp);
                pulseView.setState("idle");
                holdButton.setVisualState(false, HoldAction.INPUT, false, false);
            }
            ui.postDelayed(this, (running || gesture.active() || handsFreeLocked) && input ? 90 : 450);
        }
    };

    private String armedClipboardPreview() {
        if (clipPreviewLoading) return "正在读取电脑剪贴板…";
        switch (clipPreviewKind) {
            case "text": return "将附带：「" + clipPreviewText + "」";
            case "image": return "将附带：" + clipPreviewText;
            case "none": return "电脑剪贴板当前为空或为敏感内容";
            case "error": return "暂时无法读取电脑剪贴板";
            default: return "本次附带所选剪贴板（发完自动复位）";
        }
    }

    private void updateAttachClipPill() {
        if (attachClipPill == null) return;
        attachClipPill.setArmed(attachClipboardArmed, true);
    }

    private String targetLangBadge() {
        String lbl = CaptionService.targetLabel;
        return lbl == null ? "" : lbl.trim();
    }

    private String translateModeSummary() {
        String badge = targetLangBadge();
        return badge.isEmpty() ? "跟随电脑目标语言" : "跟随电脑目标语言（" + badge + "）";
    }

    private void applySyncedTranslate(boolean enabled, int rev) {
        if (rev != translateSyncRev || gesture.active() || CaptionService.finishing) return;
        if (translateArmed == enabled) return;
        translateArmed = enabled;
        if (translatePill != null) translatePill.setArmed(translateArmed, true);
        if (holdButton != null) holdButton.setTranslateArmed(translateArmed);
        updateTranslatePill();
        updateInputCard(CaptionService.running);
    }

    private void updateTranslatePill() {
        if (translatePill == null) return;
        String badge = targetLangBadge();
        String desc = badge.isEmpty() ? "自动翻译（与电脑同步）" : "自动翻译为" + badge + "（与电脑同步）";
        translatePill.setDescription(desc);
        translatePill.setArmed(translateArmed, false);
    }

    private void toggleTranslateOnce() {
        if (CaptionService.finishing) return;
        selectionRevision++;
        int rev = ++translateSyncRev;
        boolean next = !translateArmed;
        translateArmed = next;
        if (translatePill != null) translatePill.setArmed(next, true);
        if (holdButton != null) holdButton.setTranslateArmed(next);
        Haptics.toggleClip(this, translatePill, next);
        String pair = prefs.getString("pair", "");
        if (!pair.isEmpty() && "ready".equals(CaptionService.connState)) {
            MacControl.request(pair, "{\"op\":\"set_translate\",\"enabled\":" + next + "}", reply -> {
                if (isFinishing() || isDestroyed() || rev != translateSyncRev) return;
                if (reply == null) {
                    toast("暂未同步到电脑，请检查连接");
                    return;
                }
                if (reply.has("enabled")) {
                    boolean serverEnabled = reply.optBoolean("enabled", next);
                    String lbl = reply.optString("targetLabel", "");
                    if (!lbl.isEmpty()) CaptionService.targetLabel = lbl;
                    translateArmed = serverEnabled;
                    if (translatePill != null) translatePill.setArmed(serverEnabled, false);
                    if (holdButton != null) holdButton.setTranslateArmed(serverEnabled);
                    updateTranslatePill();
                    updateInputCard(CaptionService.running);
                }
            });
        }
        updateInputCard(CaptionService.running);
    }

    private String armedSummaryLine() {
        String modeSummary = translateModeSummary();
        if (translateArmed && attachClipboardArmed) {
            return modeSummary + " · " + armedClipboardPreview();
        }
        if (attachClipboardArmed) return armedClipboardPreview();
        if (translateArmed) return modeSummary + " · 与电脑同步";
        return "";
    }

    private void clearAttachClipboard(boolean release) {
        if (release) MacControl.release(snapshotPair, snapshot);
        snapshot = snapshotPair = "";
        attachClipboardArmed = false;
        clipPreviewLoading = false;
        clipPreviewKind = "";
        clipPreviewText = "";
        clipPreviewGen++;
        updateAttachClipPill();
        if (holdButton != null) holdButton.setClipboardArmed(false);
    }

    private void toggleAttachClipboard() {
        if (CaptionService.finishing) return;
        selectionRevision++;
        if (attachClipboardArmed) {
            clearAttachClipboard(true);
            Haptics.toggleClip(this, attachClipPill, false);
        } else {
            attachClipboardArmed = true;
            clipPreviewLoading = true;
            clipPreviewKind = "";
            clipPreviewText = "";
            updateAttachClipPill();
            if (holdButton != null) holdButton.setClipboardArmed(true);
            Haptics.toggleClip(this, attachClipPill, true);
            requestPreview(true);
        }
        updateInputCard(CaptionService.running);
    }

    private void requestPreview(boolean capture) {
        String pair = prefs.getString("pair", "");
        // A clipboard preview also returns the language. Never coalesce explicit captures.
        if (!capture && pair.equals(pendingLabelPair)) return;
        pendingLabelPair = pair;
        int labelGen = ++labelRequest;
        int syncRev = translateSyncRev;
        int gen = capture ? ++clipPreviewGen : clipPreviewGen;
        MacControl.request(pair, "{\"op\":\"current\",\"capture\":" + capture + "}", reply -> {
            if (labelGen == labelRequest) pendingLabelPair = null;
            String id = reply == null ? "" : reply.optString("snapshot", "");
            if (isFinishing() || isDestroyed() || !pair.equals(prefs.getString("pair", ""))
                    || (capture && (gen != clipPreviewGen || !attachClipboardArmed))) {
                MacControl.release(pair, id);
                return;
            }
            String label = reply == null ? "" : reply.optString("targetLabel", "");
            if (labelGen == labelRequest && !label.isEmpty()) CaptionService.targetLabel = label;
            if (reply != null && reply.has("translateEnabled")) {
                applySyncedTranslate(reply.optBoolean("translateEnabled", translateArmed), syncRev);
            }
            updateTranslatePill();
            if (capture) {
                clipPreviewLoading = false;
                snapshotPair = pair;
                snapshot = id.matches("[a-f0-9]{32}") ? id : "";
                clipPreviewKind = reply == null ? "error" : reply.optString("kind", "error");
                if (snapshot.isEmpty() && !"none".equals(clipPreviewKind)) clipPreviewKind = "error";
                clipPreviewText = reply == null ? "" : reply.optString("preview", "");
            }
            updateInputCard(CaptionService.running);
        });
    }

    private void updateInputCard(boolean running) {
        String phase;
        if (gesture.active() && gesture.action() == HoldAction.CANCEL) phase = "cancel";
        else if (gesture.active() && gesture.action() == HoldAction.RETURN) phase = "return";
        else if (running) phase = CaptionService.inputPhase;
        else if ("done".equals(CaptionService.inputPhase)) phase = "done";
        else phase = "idle";
        pulseView.setState(phase);

        String lockClock = "";
        if (handsFreeLocked && running) {
            long sec = Math.max(0, (SystemClock.elapsedRealtime() - lockedStartMs) / 1000L);
            lockClock = String.format(java.util.Locale.US, " %02d:%02d", sec / 60, sec % 60);
        }

        String armedTag = "";
        if (attachClipboardArmed && translateArmed) armedTag = "（译+剪贴板）";
        else if (attachClipboardArmed) armedTag = "（已挂剪贴板）";
        else if (translateArmed) armedTag = "（已挂翻译）";

        String title;
        String fb = CaptionService.inputFeedback;
        switch (phase) {
            case "cancel": title = "松开取消输入"; break;
            case "return":
                if (translateArmed && attachClipboardArmed) title = "翻译+剪贴板并回车";
                else if (translateArmed) title = "翻译并回车";
                else if (attachClipboardArmed) title = "附带剪贴板并回车";
                else title = "输入后按一次回车";
                break;
            case "connecting": title = "正在连接电脑…"; break;
            case "listening":
                title = (handsFreeLocked ? "免按住聆听中" + lockClock : "正在聆听，请说话") + armedTag;
                break;
            case "speaking":
                title = (handsFreeLocked ? "免按住录音中" + lockClock : "正在本地录音…") + armedTag;
                break;
            case "processing": title = "正在识别并输入…"; break;
            case "done": title = (fb != null && !fb.isEmpty()) ? fb : "输入完成"; break;
            default:
                if (gesture.active() && gesture.action() == HoldAction.LOCK) title = "松开锁定免按住";
                else if (attachClipboardArmed && translateArmed) title = "已开启自动翻译 + 剪贴板";
                else if (attachClipboardArmed) title = "已预挂剪贴板";
                else if (translateArmed) title = "已开启自动翻译";
                else title = "准备就绪";
                break;
        }
        if (gesture.active() && gesture.action() == HoldAction.LOCK) {
            title = "松开锁定免按住";
        }
        if (!title.contentEquals(inputStatusTitle.getText())) inputStatusTitle.setText(title);

        String echoed = CaptionService.inputText;
        boolean anyArmed = attachClipboardArmed || translateArmed;
        String detail;
        if (gesture.active() && gesture.action() == HoldAction.CANCEL) {
            detail = attachClipboardArmed ? "取消本次语音并清除剪贴板附加" : "丢弃这次语音，滑回中间可继续输入";
        } else if (gesture.active() && gesture.action() == HoldAction.LOCK) {
            detail = "松手后继续录音，方便口述长内容";
        } else if (gesture.active() && gesture.action() == HoldAction.RETURN) {
            detail = anyArmed ? armedSummaryLine() + " · 回车可能发送消息" : "回车可能发送消息，滑回中间可只输入文字";
        } else if (anyArmed && !"processing".equals(phase)) {
            detail = armedSummaryLine();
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
            detail = "停顿后可继续说，松开后整段发送";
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
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        prefs = getSharedPreferences("mobile", MODE_PRIVATE);
        clipStore = new ClipboardStore(this);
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
        String verLabel = "v0.9.18";
        try {
            String vn = getPackageManager().getPackageInfo(getPackageName(), 0).versionName;
            if (vn != null && !vn.isEmpty()) verLabel = "v" + vn;
        } catch (Exception ignored) {}
        badge.setText(verLabel);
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
            b.setTextSize(13.5f * pageScale);
            b.setPadding(dp(4), 0, dp(4), 0);
            b.setEllipsize(TextUtils.TruncateAt.END);
            styleFlatButton(b);
            b.setOnClickListener(v -> {
                if (!CaptionService.running && !gesture.active()) {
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
            if (!CaptionService.running && !checking && !gesture.active()) {
                discoverMac(false);
            }
        });

        cardLabel = new TextView(this);
        cardLabel.setText(currentPlatform().cardTitle());
        cardLabel.setTextSize(Math.max(11f, 11.5f * pageScale));
        cardLabel.setTextColor(0xff92cbb8);
        cardLabel.setTypeface(Typeface.DEFAULT_BOLD);
        connCard.addView(cardLabel);

        device = label(connCard, prefs.getString("host", "正在查找电脑…"), 24, Color.WHITE, true);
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
            if (hasVerifiedMac()) requestStartSystem();
        });
        demo = button(systemActions, "播放英文测试音频", false, v -> playDemo());

        options = box(content, 12);
        options.setBackground(roundedStroke(CARD, 20, BORDER, 0.5f));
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
        inputStatusCard.setBackground(roundedStroke(CARD, 22, BORDER, 0.5f));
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
        inputZone.addView(topSpacer, new LinearLayout.LayoutParams(-1, 0, 0.22f));

        capsuleRow = new LinearLayout(this);
        capsuleRow.setOrientation(LinearLayout.HORIZONTAL);
        capsuleRow.setGravity(Gravity.CENTER);

        attachClipPill = new AttachClipCapsule(this, pageScale, "clipboard", "剪贴板", "附带剪贴板");
        attachClipPill.setOnClickListener(v -> toggleAttachClipboard());
        updateAttachClipPill();
        LinearLayout.LayoutParams clipLp = new LinearLayout.LayoutParams(-2, dp(38));
        clipLp.setMarginEnd(dp(12));
        capsuleRow.addView(attachClipPill, clipLp);

        translatePill = new AttachClipCapsule(this, pageScale, "translate", "翻译", "自动翻译");
        translatePill.setOnClickListener(v -> toggleTranslateOnce());
        updateTranslatePill();
        capsuleRow.addView(translatePill, new LinearLayout.LayoutParams(-2, dp(38)));

        LinearLayout.LayoutParams rowLp = new LinearLayout.LayoutParams(-2, -2);
        rowLp.bottomMargin = gap(4);
        inputZone.addView(capsuleRow, rowLp);

        int btnSize = dp(264);
        holdButton = new HoldToTalkButton(this);
        LinearLayout.LayoutParams holdLp = new LinearLayout.LayoutParams(-1, btnSize);
        holdLp.topMargin = 0;
        inputZone.addView(holdButton, holdLp);
        setupHoldGesture();

        lockedControls = buildLockedControls();
        lockedControls.setVisibility(View.GONE);
        LinearLayout.LayoutParams lockLp = new LinearLayout.LayoutParams(-1, btnSize);
        lockLp.topMargin = 0;
        inputZone.addView(lockedControls, lockLp);

        holdHint = new TextView(this);
        holdHint.setText("按住说话 · 左滑取消 · 右滑回车 · 上滑锁定");
        holdHint.setTextSize(Math.max(11.5f, 13.5f * pageScale));
        holdHint.setTextColor(MUTED);
        holdHint.setGravity(Gravity.CENTER);
        holdHint.setPadding(0, gap(4), 0, gap(6));
        inputZone.addView(holdHint, new LinearLayout.LayoutParams(-1, -2));

        remoteKeysRow = buildRemoteKeysRow();
        LinearLayout.LayoutParams rkLp = new LinearLayout.LayoutParams(-2, -2);
        rkLp.topMargin = gap(8);
        inputZone.addView(remoteKeysRow, rkLp);

        View bottomSpacer = new View(this);
        inputZone.addView(bottomSpacer, new LinearLayout.LayoutParams(-1, 0, 0.35f));

        inputGuide = label(content, "光标在输入框内直接输入 · 不在输入框内自动复制剪贴板", 11.5f, 0xff829490, false);
        inputGuide.setGravity(Gravity.CENTER);
        inputGuide.setPadding(0, gap(4), 0, gap(4));

        // ── CLIPBOARD (Mac -> Phone latest 10 items) section ──────────────────
        clipboardZone = box(content, 14);
        LinearLayout clipHeader = new LinearLayout(this);
        clipHeader.setOrientation(LinearLayout.HORIZONTAL);
        clipHeader.setGravity(Gravity.CENTER_VERTICAL);
        clipboardZone.addView(clipHeader, new LinearLayout.LayoutParams(-1, -2));

        clipboardMeta = new TextView(this);
        clipboardMeta.setText("最近 10 条 · 电脑 ↔ 手机");
        clipboardMeta.setTextSize(Math.max(11.5f, 13f * pageScale));
        clipboardMeta.setTextColor(MUTED);
        clipHeader.addView(clipboardMeta, new LinearLayout.LayoutParams(0, -2, 1f));

        Button pushClipBtn = miniActionButton("发电脑", true, v -> maybeAutoPushPhoneClipboard(true));
        LinearLayout.LayoutParams psLp = new LinearLayout.LayoutParams(-2, dp(30));
        psLp.setMarginEnd(dp(6));
        clipHeader.addView(pushClipBtn, psLp);

        Button refreshClipBtn = miniActionButton("刷新", false, v -> syncClipboardFromMac(true));
        LinearLayout.LayoutParams rfLp = new LinearLayout.LayoutParams(-2, dp(30));
        rfLp.setMarginEnd(dp(6));
        clipHeader.addView(refreshClipBtn, rfLp);

        Button clearClipBtn = miniActionButton("清空", false, v -> {
            clipStore.clear();
            renderClipboardList();
            toast("已清空手机端记录");
        });
        clipHeader.addView(clearClipBtn, new LinearLayout.LayoutParams(-2, dp(30)));

        clipboardList = box(clipboardZone, 10);
        renderClipboardList();

        String savedMode = prefs.getString("mode", "SYSTEM");
        CaptureMode initial = CaptureMode.from(savedMode);
        if (!initial.name().equals(savedMode)) prefs.edit().putString("mode", initial.name()).apply();
        selectMode(initial);
        setContentView(page);
    }

    private LinearLayout buildLockedControls() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_HORIZONTAL | Gravity.BOTTOM);
        row.setPadding(0, 0, 0, gap(56));

        LinearLayout cancelCol = circleActionCol("cancel", "取消", 58, Color.WHITE, BORDER, 0xff556764, v -> finishLocked(true, false));
        LinearLayout sendCol = circleActionCol("check", "完成输入", 82, TEAL, 0, Color.WHITE, v -> finishLocked(false, false));
        LinearLayout retCol = circleActionCol("return", "并回车", 58, TEAL_SOFT, 0, TEAL, v -> finishLocked(false, true));

        LinearLayout.LayoutParams sideLp = new LinearLayout.LayoutParams(-2, -2);
        sideLp.setMarginEnd(dp(24));
        row.addView(cancelCol, sideLp);

        LinearLayout.LayoutParams midLp = new LinearLayout.LayoutParams(-2, -2);
        midLp.setMarginEnd(dp(24));
        row.addView(sendCol, midLp);

        row.addView(retCol, new LinearLayout.LayoutParams(-2, -2));
        return row;
    }

    private LinearLayout buildRemoteKeysRow() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER);

        LinearLayout undoCol = circleActionCol("undo", "撤回", 44, Color.WHITE, BORDER, 0xff526561, v -> sendRemoteKey("undo", v));
        LinearLayout delCol = circleActionCol("backspace", "退格", 44, Color.WHITE, BORDER, 0xff526561, v -> sendRemoteKey("backspace", v));
        LinearLayout retCol = circleActionCol("return", "回车", 44, Color.WHITE, BORDER, 0xff526561, v -> sendRemoteKey("return", v));

        LinearLayout.LayoutParams lp1 = new LinearLayout.LayoutParams(-2, -2);
        lp1.setMarginEnd(dp(30));
        row.addView(undoCol, lp1);

        LinearLayout.LayoutParams lp2 = new LinearLayout.LayoutParams(-2, -2);
        lp2.setMarginEnd(dp(30));
        row.addView(delCol, lp2);

        row.addView(retCol, new LinearLayout.LayoutParams(-2, -2));
        return row;
    }

    private LinearLayout circleActionCol(String iconKind, String caption, int sizeDp,
                                         int fillColor, int strokeColor, int fgColor, View.OnClickListener onClick) {
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setGravity(Gravity.CENTER_HORIZONTAL);
        col.setClickable(true);
        col.setFocusable(true);
        col.setOnClickListener(onClick);

        View circle = new View(this) {
            private final Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final RectF arc = new RectF();
            private final Path path = new Path();
            @Override protected void onDraw(Canvas canvas) {
                float cx = getWidth() * 0.5f, cy = getHeight() * 0.5f;
                float r = Math.min(cx, cy) - (strokeColor == 0 ? 0f : dp(0.5f));
                p.setStyle(Paint.Style.FILL);
                p.setColor(fillColor);
                canvas.drawCircle(cx, cy, r, p);
                if (strokeColor != 0) {
                    p.setStyle(Paint.Style.STROKE);
                    p.setStrokeWidth(Math.max(1f, getResources().getDisplayMetrics().density * 0.55f));
                    p.setColor(strokeColor);
                    canvas.drawCircle(cx, cy, r, p);
                }
                p.setStyle(Paint.Style.STROKE);
                p.setStrokeCap(Paint.Cap.ROUND);
                p.setStrokeJoin(Paint.Join.ROUND);
                p.setColor(fgColor);
                float d = getResources().getDisplayMetrics().density;
                p.setStrokeWidth(Math.max(d * 1.8f, r * (sizeDp >= 70 ? 0.088f : 0.095f)));
                float k = r * 0.36f;
                if ("cancel".equals(iconKind)) {
                    canvas.drawLine(cx - k, cy - k, cx + k, cy + k, p);
                    canvas.drawLine(cx + k, cy - k, cx - k, cy + k, p);
                } else if ("check".equals(iconKind)) {
                    canvas.drawLine(cx - k * 1.05f, cy + k * 0.05f, cx - k * 0.22f, cy + k * 0.85f, p);
                    canvas.drawLine(cx - k * 0.22f, cy + k * 0.85f, cx + k * 1.15f, cy - k * 0.75f, p);
                } else if ("return".equals(iconKind)) {
                    float rk = k * 1.12f;
                    canvas.drawLine(cx + rk * 0.82f, cy - rk * 0.62f, cx + rk * 0.82f, cy + rk * 0.24f, p);
                    canvas.drawLine(cx + rk * 0.82f, cy + rk * 0.24f, cx - rk * 0.82f, cy + rk * 0.24f, p);
                    canvas.drawLine(cx - rk * 0.82f, cy + rk * 0.24f, cx - rk * 0.26f, cy - rk * 0.30f, p);
                    canvas.drawLine(cx - rk * 0.82f, cy + rk * 0.24f, cx - rk * 0.26f, cy + rk * 0.78f, p);
                } else if ("undo".equals(iconKind)) {
                    float uk = k * 1.15f;
                    arc.set(cx - uk * 0.75f, cy - uk * 0.35f, cx + uk * 0.82f, cy + uk * 1.05f);
                    canvas.drawArc(arc, 180f, 185f, false, p);
                    canvas.drawLine(cx - uk * 0.75f, cy + uk * 0.35f, cx - uk * 0.75f, cy - uk * 0.30f, p);
                    canvas.drawLine(cx - uk * 0.75f, cy + uk * 0.35f, cx - uk * 0.12f, cy + uk * 0.35f, p);
                } else if ("backspace".equals(iconKind)) {
                    float bk = k * 1.25f;
                    path.reset();
                    path.moveTo(cx - bk * 1.02f, cy);
                    path.lineTo(cx - bk * 0.42f, cy - bk * 0.64f);
                    path.lineTo(cx + bk * 0.92f, cy - bk * 0.64f);
                    path.lineTo(cx + bk * 0.92f, cy + bk * 0.64f);
                    path.lineTo(cx - bk * 0.42f, cy + bk * 0.64f);
                    path.close();
                    canvas.drawPath(path, p);
                    float xk = bk * 0.28f;
                    float xcx = cx + bk * 0.24f;
                    canvas.drawLine(xcx - xk, cy - xk, xcx + xk, cy + xk, p);
                    canvas.drawLine(xcx + xk, cy - xk, xcx - xk, cy + xk, p);
                }
            }
        };
        circle.setContentDescription(caption);
        col.addView(circle, new LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp)));

        TextView label = new TextView(this);
        label.setText(caption);
        label.setTextSize(Math.max(10.5f, 11.5f * pageScale));
        label.setTextColor(sizeDp >= 70 ? TEAL : MUTED);
        label.setTypeface(sizeDp >= 70 ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
        label.setPadding(0, dp(sizeDp >= 70 ? 8 : 10), 0, 0);
        col.addView(label, new LinearLayout.LayoutParams(-2, -2));
        return col;
    }

    private void cancelSelection() {
        selectionRevision++;
        if (attachClipboardArmed) clearAttachClipboard(true);
    }

    private void sendDictation(boolean pressReturn, View view) {
        boolean clip = attachClipboardArmed, translate = translateArmed;
        String id = snapshot, pair = snapshotPair, kind = clipPreviewKind, preview = clipPreviewText;
        int revision = ++selectionRevision;
        if (clip) clearAttachClipboard(false);
        Haptics.releaseSend(this, view);
        Intent intent = new Intent(this, CaptionService.class).setAction("stop")
            .putExtra("pressReturn", pressReturn).putExtra("attachClipboard", clip)
            .putExtra("snapshot", id).putExtra("translateOnce", translate);
        if (clip) {
            intent.putExtra("retry", new ResultReceiver(ui) {
                @Override protected void onReceiveResult(int code, Bundle data) {
                    if (revision != selectionRevision || isFinishing() || isDestroyed()) return;
                    if (pair.isEmpty() || pair.equals(prefs.getString("pair", ""))) {
                        attachClipboardArmed = true;
                        snapshot = id;
                        snapshotPair = pair;
                        clipPreviewKind = id.isEmpty() ? "error" : kind;
                        clipPreviewText = preview;
                        updateAttachClipPill();
                    }
                    updateInputCard(CaptionService.running);
                }
            });
        }
        startService(intent);
    }

    private void finishLocked(boolean cancel, boolean pressReturn) {
        handsFreeLocked = false;
        if (cancel) {
            cancelSelection();
            Haptics.releaseCancel(this, lockedControls);
            startService(new Intent(this, CaptionService.class).setAction("cancel"));
        } else {
            sendDictation(pressReturn, lockedControls);
        }
        ui.removeCallbacks(update);
        ui.post(update);
    }

    private void sendRemoteKey(String key, View view) {
        if (gesture.active() || handsFreeLocked || CaptionService.finishing) return;
        String raw = prefs.getString("pair", "");
        if (raw.isEmpty() || !"ready".equals(CaptionService.connState)) {
            toast("未连接电脑");
            return;
        }
        MacControl.request(raw, "{\"op\":\"key\",\"key\":\"" + key + "\"}", reply -> {
            if (isFinishing() || isDestroyed()) return;
            if (reply != null && "key_ok".equals(reply.optString("type")) && key.equals(reply.optString("key"))) {
                Haptics.tapKey(this, view);
            } else {
                toast(reply == null ? "电脑未确认按键，请检查连接" : reply.optString("message", "按键未执行"));
            }
        });
    }

    private void setupHoldGesture() {
        holdButton.setOnTouchListener((v, event) -> {
            switch (event.getActionMasked()) {
                case MotionEvent.ACTION_DOWN: {
                    if (!holdButton.acceptsPress(event.getX(), event.getY())) return false;
                    if (CaptionService.finishing || CaptionService.running) return true;
                    if (!hasVerifiedMac()) return true;
                    if (!hasInputPermissions()) {
                        requestInputPermissions();
                        return true;
                    }
                    selectionRevision++;
                    gesture.begin(holdButton, event);
                    Haptics.pressStart(this, v);
                    CaptionService.inputFeedback = "";
                    CaptionService.inputText = "";
                    CaptionService.inputPhase = "connecting";
                    startForegroundService(new Intent(this, CaptionService.class).putExtra("mode", CaptureMode.INPUT.name()));
                    ui.removeCallbacks(update);
                    ui.post(update);
                    return true;
                }
                case MotionEvent.ACTION_MOVE: {
                    if (!gesture.active()) return true;
                    if (gesture.move(holdButton, event)) {
                        Haptics.slide(this, v, gesture.action());
                        ui.removeCallbacks(update);
                        ui.post(update);
                    }
                    return true;
                }
                case MotionEvent.ACTION_POINTER_DOWN:
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL: {
                    if (!gesture.active()) return true;
                    boolean interrupted = event.getActionMasked() != MotionEvent.ACTION_UP;
                    long heldMs = gesture.duration();
                    HoldAction action = gesture.release(holdButton, event, heldMs);
                    if (action == HoldAction.LOCK) {
                        handsFreeLocked = true;
                        lockedStartMs = gesture.startedAt();
                        Haptics.slide(this, v, HoldAction.LOCK);
                    } else if (action == HoldAction.CANCEL) {
                        if (!interrupted && heldMs >= 200) cancelSelection();
                        Haptics.releaseCancel(this, v);
                        if (!interrupted && heldMs < 200) CaptionService.inputFeedback = "按住时间太短，请重新说话";
                        startService(new Intent(this, CaptionService.class).setAction("cancel"));
                    } else {
                        sendDictation(action == HoldAction.RETURN, v);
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
        boolean system = mode == CaptureMode.SYSTEM;
        boolean input = mode == CaptureMode.INPUT;
        boolean clip = mode == CaptureMode.CLIPBOARD;
        systemActions.setVisibility(system ? View.VISIBLE : View.GONE);
        options.setVisibility(system ? View.VISIBLE : View.GONE);
        demo.setVisibility(system ? View.VISIBLE : View.GONE);
        footnote.setVisibility(system ? View.VISIBLE : View.GONE);
        inputZone.setVisibility(input ? View.VISIBLE : View.GONE);
        inputStatusCard.setVisibility(input ? View.VISIBLE : View.GONE);
        inputGuide.setVisibility(input ? View.VISIBLE : View.GONE);
        clipboardZone.setVisibility(clip ? View.VISIBLE : View.GONE);
        if (clip) {
            renderClipboardList();
            syncClipboardFromMac(false);
        }
    }

    private Button miniActionButton(String text, boolean primary, View.OnClickListener listener) {
        Button b = new Button(this);
        b.setText(text);
        b.setTextSize(Math.max(11f, 12f * pageScale));
        styleFlatButton(b);
        b.setPadding(dp(10), 0, dp(10), 0);
        b.setBackground(rounded(primary ? TEAL : TEAL_SOFT, 10));
        b.setTextColor(primary ? Color.WHITE : TEAL);
        if (primary) b.setTypeface(Typeface.DEFAULT_BOLD);
        b.setOnClickListener(listener);
        return b;
    }

    private String formatBytes(int bytes) {
        if (bytes < 1024) return bytes + " B";
        if (bytes < 1024 * 1024) return (bytes / 1024) + " KB";
        return String.format(Locale.US, "%.1f MB", bytes / (1024f * 1024f));
    }

    private String formatClipTime(long tsSec) {
        if (tsSec <= 0) return "";
        return new SimpleDateFormat("HH:mm", Locale.getDefault()).format(new Date(tsSec * 1000L));
    }

    private Bitmap decodeSampledBitmap(File file, int reqWidth, int reqHeight) {
        try {
            BitmapFactory.Options opts = new BitmapFactory.Options();
            opts.inJustDecodeBounds = true;
            BitmapFactory.decodeFile(file.getAbsolutePath(), opts);
            int sample = 1;
            while ((opts.outWidth / sample) > reqWidth * 2 || (opts.outHeight / sample) > reqHeight * 2) {
                sample *= 2;
            }
            BitmapFactory.Options decodeOpts = new BitmapFactory.Options();
            decodeOpts.inSampleSize = sample;
            return BitmapFactory.decodeFile(file.getAbsolutePath(), decodeOpts);
        } catch (Throwable ignored) {
            return null;
        }
    }

    void renderClipboardList() {
        if (clipboardList == null || clipStore == null) return;
        clipboardList.removeAllViews();
        List<ClipboardStore.Item> items = clipStore.list();
        if (clipboardMeta != null) {
            clipboardMeta.setText(items.isEmpty() ? "最近 10 条 · 电脑 ↔ 手机" : "共 " + items.size() + " 条 · 电脑 ↔ 手机");
        }
        if (items.isEmpty()) {
            LinearLayout empty = new LinearLayout(this);
            empty.setOrientation(LinearLayout.VERTICAL);
            empty.setGravity(Gravity.CENTER);
            empty.setBackground(roundedStroke(CARD, 18, BORDER, 0.5f));
            empty.setPadding(dp(20), gap(28), dp(20), gap(28));
            TextView tv = label(empty, "暂无同步内容", 13f, MUTED, false);
            tv.setGravity(Gravity.CENTER);
            clipboardList.addView(empty, new LinearLayout.LayoutParams(-1, -2));
            return;
        }
        for (int i = 0; i < items.size(); i++) {
            final ClipboardStore.Item item = items.get(i);
            LinearLayout card = new LinearLayout(this);
            card.setOrientation(LinearLayout.VERTICAL);
            card.setBackground(roundedStroke(CARD, 18, BORDER, 0.5f));
            card.setPadding(dp(14), gap(12), dp(14), gap(12));
            LinearLayout.LayoutParams clp = new LinearLayout.LayoutParams(-1, -2);
            if (i > 0) clp.topMargin = gap(10);
            clipboardList.addView(card, clp);

            LinearLayout top = new LinearLayout(this);
            top.setOrientation(LinearLayout.HORIZONTAL);
            top.setGravity(Gravity.CENTER_VERTICAL);
            card.addView(top, new LinearLayout.LayoutParams(-1, -2));

            String badgeText;
            int badgeBg;
            int badgeFg;
            if (item.isFromPhone()) {
                badgeText = item.isImage() ? "手机 · 图片" : (item.translated ? "手机 · 已译" : "手机 · 文本");
                badgeBg = item.translated ? TEAL_SOFT : 0xffeef3f8;
                badgeFg = item.translated ? TEAL : 0xff385a7c;
            } else {
                badgeText = item.isImage() ? "电脑 · 图片" : (item.translated ? "电脑 · 已译" : "电脑 · 文本");
                badgeBg = (item.isImage() || item.translated) ? TEAL_SOFT : 0xffeef2f1;
                badgeFg = (item.isImage() || item.translated) ? TEAL : MUTED;
            }
            TextView badge = new TextView(this);
            badge.setText(badgeText);
            badge.setTextSize(Math.max(10f, 11f * pageScale));
            badge.setTextColor(badgeFg);
            badge.setTypeface(Typeface.DEFAULT_BOLD);
            badge.setBackground(rounded(badgeBg, 8));
            badge.setPadding(dp(7), dp(2), dp(7), dp(2));
            top.addView(badge);

            if (item.isImage()) {
                String info = (item.width > 0 && item.height > 0 ? item.width + "×" + item.height + " · " : "") + formatBytes(item.bytes);
                TextView infoView = new TextView(this);
                infoView.setText(info);
                infoView.setTextSize(Math.max(10.5f, 11.5f * pageScale));
                infoView.setTextColor(MUTED);
                infoView.setPadding(dp(8), 0, 0, 0);
                top.addView(infoView);
            }

            View spacer = new View(this);
            top.addView(spacer, new LinearLayout.LayoutParams(0, 1, 1f));

            TextView timeView = new TextView(this);
            timeView.setText(formatClipTime(item.ts));
            timeView.setTextSize(Math.max(10.5f, 11.5f * pageScale));
            timeView.setTextColor(MUTED);
            timeView.setFontFeatureSettings("tnum");
            top.addView(timeView);

            if (item.isImage()) {
                File imgFile = clipStore.imageFile(item);
                if (imgFile.isFile() && imgFile.length() > 0) {
                    Bitmap bmp = decodeSampledBitmap(imgFile, dp(320), dp(180));
                    if (bmp != null) {
                        ImageView iv = new ImageView(this);
                        iv.setImageBitmap(bmp);
                        iv.setAdjustViewBounds(true);
                        iv.setScaleType(ImageView.ScaleType.FIT_CENTER);
                        iv.setBackground(rounded(0xfff4f7f6, 12));
                        LinearLayout.LayoutParams ivLp = new LinearLayout.LayoutParams(-1, -2);
                        ivLp.topMargin = gap(8);
                        iv.setMaxHeight(dp(180));
                        card.addView(iv, ivLp);
                    }
                } else {
                    TextView hint = label(card, clipImageFetching.contains(item.id) ? "正在加载缩略图…" : "点击按钮加载图片", 12f, MUTED, false);
                    hint.setPadding(0, gap(8), 0, gap(2));
                }
                LinearLayout row = new LinearLayout(this);
                row.setOrientation(LinearLayout.HORIZONTAL);
                LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(-1, dp(34));
                rlp.topMargin = gap(10);
                card.addView(row, rlp);

                Button copyImg = miniActionButton("复制图片", false, v -> copyOrFetchImage(item, false));
                LinearLayout.LayoutParams cLp = new LinearLayout.LayoutParams(0, -1, 1f);
                cLp.setMarginEnd(dp(8));
                row.addView(copyImg, cLp);

                Button saveImg = miniActionButton("保存到手机", true, v -> copyOrFetchImage(item, true));
                row.addView(saveImg, new LinearLayout.LayoutParams(0, -1, 1f));
            } else {
                TextView body = label(card, item.text, 13.5f, INK, false);
                body.setMaxLines(5);
                body.setEllipsize(TextUtils.TruncateAt.END);
                body.setPadding(0, gap(6), 0, 0);
                body.setOnClickListener(v -> copyTextToPhone(item));

                if (item.translated && !item.original.isEmpty()) {
                    TextView orig = label(card, item.original, 11.5f, MUTED, false);
                    orig.setMaxLines(2);
                    orig.setEllipsize(TextUtils.TruncateAt.END);
                    orig.setPadding(0, gap(3), 0, 0);
                }

                LinearLayout row = new LinearLayout(this);
                row.setOrientation(LinearLayout.HORIZONTAL);
                row.setGravity(Gravity.END);
                LinearLayout.LayoutParams rlp = new LinearLayout.LayoutParams(-1, dp(32));
                rlp.topMargin = gap(8);
                card.addView(row, rlp);

                boolean isPinned = item.id == pinnedClipId;
                Button pinBtn = miniActionButton(isPinned ? "取消置顶" : "置顶", isPinned, v -> togglePinToOverlay(item));
                LinearLayout.LayoutParams pLp = new LinearLayout.LayoutParams(-2, -1);
                pLp.setMarginEnd(dp(8));
                row.addView(pinBtn, pLp);

                Button copyBtn = miniActionButton("复制", false, v -> copyTextToPhone(item));
                row.addView(copyBtn, new LinearLayout.LayoutParams(-2, -1));
            }
        }
    }

    private void copyTextToPhone(ClipboardStore.Item item) {
        ClipboardManager cm = getSystemService(ClipboardManager.class);
        if (cm == null) return;
        // Record signature first so switching apps won't re-push as a duplicate history item.
        clipStore.setLastPushedSig(ClipboardStore.sha256(item.text));
        cm.setPrimaryClip(ClipData.newPlainText("SubPulse", item.text));
        Haptics.releaseSend(this, clipboardZone);
        deliverItemToHost(item, true);
    }

    private void deliverItemToHost(ClipboardStore.Item item, boolean showCopiedToast) {
        String rawPair = prefs.getString("pair", "");
        if (rawPair.isEmpty()) {
            if (showCopiedToast) toast("已复制到手机剪贴板");
            return;
        }
        final Pairing p;
        try {
            p = new Pairing(rawPair);
        } catch (Exception e) {
            if (showCopiedToast) toast("已复制到手机剪贴板");
            return;
        }
        try {
            final OkHttpClient client = p.client(3);
            final AtomicBoolean done = new AtomicBoolean();
            final WebSocket socket = p.connect(client, "clipboard", new WebSocketListener() {
                void finish(boolean ok) {
                    if (!done.compareAndSet(false, true)) return;
                    runOnUiThread(() -> {
                        if (isFinishing() || isDestroyed()) return;
                        if (showCopiedToast) {
                            toast(ok ? (item.isImage() ? "已复制图片并同步到电脑" : "已复制并同步到电脑")
                                : (item.isImage() ? "已复制图片（电脑未连接）" : "已复制到手机剪贴板（电脑未连接）"));
                        }
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) {
                    try {
                        ws.send(p.token);
                        JSONObject req = new JSONObject();
                        req.put("op", "deliver");
                        req.put("kind", item.kind);
                        if (item.isImage()) {
                            req.put("id", item.id);
                        } else {
                            req.put("text", item.text);
                            req.put("translated", item.translated);
                        }
                        ws.send(req.toString());
                    } catch (Exception e) {
                        ws.close(1000, "err");
                        finish(false);
                    }
                }
                public void onMessage(WebSocket ws, String text) {
                    ws.close(1000, "done");
                    finish(text.contains("\"deliver_ok\""));
                }
                public void onFailure(WebSocket ws, Throwable e, Response r) { finish(false); }
                public void onClosed(WebSocket ws, int code, String reason) { finish(false); }
            });
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 5000);
        } catch (Exception e) {
            if (showCopiedToast) toast("已复制到手机剪贴板");
        }
    }

    private void togglePinToOverlay(ClipboardStore.Item item) {
        String rawPair = prefs.getString("pair", "");
        if (rawPair.isEmpty()) { toast("未连接电脑"); return; }
        final Pairing p;
        try { p = new Pairing(rawPair); } catch (Exception e) { toast("请先连接电脑"); return; }
        final boolean unpin = item.id == pinnedClipId;
        try {
            final OkHttpClient client = p.client(3);
            final AtomicBoolean done = new AtomicBoolean();
            final WebSocket socket = p.connect(client, "clipboard", new WebSocketListener() {
                void finish(boolean ok, String err) {
                    if (!done.compareAndSet(false, true)) return;
                    runOnUiThread(() -> {
                        if (isFinishing() || isDestroyed()) return;
                        if (ok) {
                            pinnedClipId = unpin ? -1 : item.id;
                            renderClipboardList();
                            Haptics.releaseSend(MainActivity.this, clipboardZone);
                            toast(unpin ? "已取消置顶" : "已置顶到电脑悬浮框");
                        } else {
                            toast(err != null ? err : "操作失败");
                        }
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) {
                    try {
                        ws.send(p.token);
                        JSONObject req = new JSONObject();
                        req.put("op", unpin ? "unpin" : "pin");
                        if (!unpin) {
                            req.put("text", item.text);
                            if (item.translated && !item.original.isEmpty()) req.put("original", item.original);
                        }
                        ws.send(req.toString());
                    } catch (Exception e) {
                        ws.close(1000, "err");
                        finish(false, "操作失败");
                    }
                }
                public void onMessage(WebSocket ws, String text) {
                    ws.close(1000, "done");
                    finish(text.contains("\"pin_ok\""), "操作失败");
                }
                public void onFailure(WebSocket ws, Throwable e, Response r) { finish(false, "无法连接电脑"); }
                public void onClosed(WebSocket ws, int code, String reason) { finish(false, "连接已断开"); }
            });
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 5000);
        } catch (Exception e) {
            toast("操作失败");
        }
    }

    private void copyOrFetchImage(ClipboardStore.Item item, boolean saveToGallery) {
        File existing = clipStore.imageFile(item);
        if (existing.isFile() && existing.length() > 0) {
            if (saveToGallery) saveImageToGallery(existing, item.id);
            else copyImageToClipboard(item);
            return;
        }
        toast("正在加载图片…");
        fetchClipboardImage(item, () -> {
            if (saveToGallery) saveImageToGallery(clipStore.imageFile(item), item.id);
            else copyImageToClipboard(item);
        });
    }

    private void copyImageToClipboard(ClipboardStore.Item item) {
        ClipboardManager cm = getSystemService(ClipboardManager.class);
        if (cm == null) return;
        File f = clipStore.imageFile(item);
        if (f.isFile()) {
            try (FileInputStream in = new FileInputStream(f); ByteArrayOutputStream out = new ByteArrayOutputStream()) {
                byte[] buf = new byte[16384];
                int n;
                while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                clipStore.setLastPushedSig(ClipboardStore.sha256(out.toByteArray()));
            } catch (Exception ignored) {}
        }
        Uri uri = ClipFileProvider.uriFor(item.fileName());
        cm.setPrimaryClip(ClipData.newUri(getContentResolver(), "SubPulse Image", uri));
        Haptics.releaseSend(this, clipboardZone);
        deliverItemToHost(item, true);
    }

    private void maybeAutoPushPhoneClipboard(boolean manual) {
        if (clipPushInFlight || isFinishing() || isDestroyed() || (!manual && (CaptionService.running || gesture.active()))) {
            return;
        }
        String rawPair = prefs.getString("pair", "");
        if (rawPair.isEmpty() || !"ready".equals(CaptionService.connState)) {
            if (manual) toast("未连接电脑");
            return;
        }
        ClipboardManager cm = getSystemService(ClipboardManager.class);
        if (cm == null || !cm.hasPrimaryClip()) {
            if (manual) toast("手机剪贴板为空");
            return;
        }
        ClipData clip;
        try {
            clip = cm.getPrimaryClip();
        } catch (Exception e) {
            if (manual) toast("无法读取手机剪贴板");
            return;
        }
        if (clip == null || clip.getItemCount() == 0) {
            if (manual) toast("手机剪贴板为空");
            return;
        }
        ClipDescription desc = clip.getDescription();
        if (Build.VERSION.SDK_INT >= 33 && desc != null && desc.getExtras() != null
            && desc.getExtras().getBoolean(ClipDescription.EXTRA_IS_SENSITIVE, false)) {
            if (manual) toast("检测到敏感内容，已跳过上传");
            return;
        }
        ClipData.Item item = clip.getItemAt(0);
        Uri uri = item.getUri();
        if (uri != null && ClipFileProvider.AUTHORITY.equals(uri.getAuthority())) {
            if (manual) toast("剪贴板中是来自电脑的图片");
            return;
        }
        if (uri != null && desc != null && desc.hasMimeType("image/*")) {
            pushImageUriToMac(uri, rawPair, manual);
            return;
        }
        CharSequence cs = item.getText();
        if (cs == null) cs = item.coerceToText(this);
        String text = cs == null ? "" : cs.toString();
        if (text.trim().isEmpty()) {
            if (manual) toast("手机剪贴板为空");
            return;
        }
        String capped = text.length() > 16000 ? text.substring(0, 16000) : text;
        String sig = ClipboardStore.sha256(capped);
        if (!manual && sig.equals(clipStore.lastPushedSig())) return;
        pushTextToMac(capped, sig, rawPair, manual);
    }

    private void pushTextToMac(String text, String sig, String rawPair, boolean manual) {
        final Pairing p;
        try { p = new Pairing(rawPair); } catch (Exception e) { return; }
        final long id = clipStore.nextPhoneClipId();
        final long ts = System.currentTimeMillis() / 1000L;
        clipPushInFlight = true;
        try {
            final OkHttpClient client = p.client(3);
            final AtomicBoolean done = new AtomicBoolean();
            final WebSocket socket = p.connect(client, "clipboard", new WebSocketListener() {
                void finish(boolean ok, String err) {
                    if (!done.compareAndSet(false, true)) return;
                    clipPushInFlight = false;
                    runOnUiThread(() -> {
                        if (isFinishing() || isDestroyed()) return;
                        if (!ok && manual) toast(err != null ? err : "同步失败");
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) {
                    try {
                        ws.send(p.token);
                        JSONObject req = new JSONObject();
                        req.put("op", "push");
                        req.put("kind", "text");
                        req.put("id", id);
                        req.put("text", text);
                        req.put("ts", ts);
                        ws.send(req.toString());
                    } catch (Exception e) {
                        ws.close(1000, "err");
                        finish(false, "发送失败");
                    }
                }
                public void onMessage(WebSocket ws, String respText) {
                    try {
                        JSONObject obj = new JSONObject(respText);
                        if ("push_ok".equals(obj.optString("type"))) {
                            long assignedId = obj.optLong("id", id);
                            long assignedTs = obj.optLong("ts", ts);
                            clipStore.setLastPushedSig(sig);
                            clipStore.merge(Collections.singletonList(
                                new ClipboardStore.Item(assignedId, "text", "phone", text, "", false, 0, 0, 0, assignedTs)
                            ), 0);
                            runOnUiThread(() -> {
                                if (isFinishing() || isDestroyed()) return;
                                if (mode == CaptureMode.CLIPBOARD) renderClipboardList();
                                Haptics.releaseSend(MainActivity.this, connCard);
                                toast("剪贴板已同步");
                                ui.postDelayed(() -> syncClipboardFromMac(false), 700);
                            });
                            ws.close(1000, "done");
                            finish(true, null);
                            return;
                        }
                    } catch (Exception ignored) {}
                    ws.close(1000, "err");
                    finish(false, "同步剪贴板失败");
                }
                public void onFailure(WebSocket ws, Throwable e, Response r) { finish(false, "无法连接电脑"); }
                public void onClosed(WebSocket ws, int code, String reason) { finish(false, "连接已断开"); }
            });
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 5000);
        } catch (Exception e) {
            clipPushInFlight = false;
            if (manual) toast("同步失败");
        }
    }

    private void pushImageUriToMac(Uri uri, String rawPair, boolean manual) {
        final Pairing p;
        try { p = new Pairing(rawPair); } catch (Exception e) { return; }
        clipPushInFlight = true;
        new Thread(() -> {
            byte[] pngData = null;
            int width = 0, height = 0;
            try (InputStream in = getContentResolver().openInputStream(uri)) {
                if (in != null) {
                    Bitmap bmp = BitmapFactory.decodeStream(in);
                    if (bmp != null) {
                        width = bmp.getWidth();
                        height = bmp.getHeight();
                        ByteArrayOutputStream out = new ByteArrayOutputStream();
                        bmp.compress(Bitmap.CompressFormat.PNG, 100, out);
                        bmp.recycle();
                        if (out.size() > 0 && out.size() <= 10 * 1024 * 1024) pngData = out.toByteArray();
                    }
                }
            } catch (Exception ignored) {}
            if (pngData == null) {
                clipPushInFlight = false;
                if (manual) runOnUiThread(() -> toast("读取剪贴板图片失败或超过 10MB"));
                return;
            }
            String sig = ClipboardStore.sha256(pngData);
            if (!manual && sig.equals(clipStore.lastPushedSig())) {
                clipPushInFlight = false;
                return;
            }
            final byte[] finalPng = pngData;
            final int fw = width, fh = height;
            final long id = clipStore.nextPhoneClipId();
            final long ts = System.currentTimeMillis() / 1000L;
            try {
                final OkHttpClient client = p.client(6);
                final AtomicBoolean done = new AtomicBoolean();
                final WebSocket socket = p.connect(client, "clipboard", new WebSocketListener() {
                    void finish(boolean ok, String err) {
                        if (!done.compareAndSet(false, true)) return;
                        clipPushInFlight = false;
                        if (!ok && manual) runOnUiThread(() -> toast(err != null ? err : "图片发送失败"));
                        client.dispatcher().executorService().shutdown();
                    }
                    public void onOpen(WebSocket ws, Response response) {
                        try {
                            ws.send(p.token);
                            JSONObject start = new JSONObject();
                            start.put("op", "push_img_start");
                            start.put("id", id);
                            start.put("bytes", finalPng.length);
                            start.put("width", fw);
                            start.put("height", fh);
                            start.put("ts", ts);
                            ws.send(start.toString());
                            for (int off = 0; off < finalPng.length; off += 65536) {
                                int len = Math.min(65536, finalPng.length - off);
                                ws.send(ByteString.of(finalPng, off, len));
                            }
                            ws.send("{\"op\":\"push_img_end\"}");
                        } catch (Exception e) {
                            ws.close(1000, "err");
                            finish(false, "图片发送失败");
                        }
                    }
                    public void onMessage(WebSocket ws, String respText) {
                        try {
                            JSONObject obj = new JSONObject(respText);
                            if ("push_ok".equals(obj.optString("type"))) {
                                long assignedId = obj.optLong("id", id);
                                long assignedTs = obj.optLong("ts", ts);
                                clipStore.saveImageBytes(assignedId, finalPng);
                                clipStore.setLastPushedSig(sig);
                                clipStore.merge(Collections.singletonList(
                                    new ClipboardStore.Item(assignedId, "image", "phone", "", "", false, finalPng.length, fw, fh, assignedTs)
                                ), 0);
                                runOnUiThread(() -> {
                                    if (isFinishing() || isDestroyed()) return;
                                    if (mode == CaptureMode.CLIPBOARD) renderClipboardList();
                                    Haptics.releaseSend(MainActivity.this, connCard);
                                    toast("图片已同步");
                                });
                                ws.close(1000, "done");
                                finish(true, null);
                                return;
                            }
                        } catch (Exception ignored) {}
                        ws.close(1000, "err");
                        finish(false, "同步图片失败");
                    }
                    public void onFailure(WebSocket ws, Throwable e, Response r) { finish(false, "无法连接电脑"); }
                    public void onClosed(WebSocket ws, int code, String reason) { finish(false, "连接已断开"); }
                });
                ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 10000);
            } catch (Exception e) {
                clipPushInFlight = false;
                if (manual) runOnUiThread(() -> toast("图片发送失败"));
            }
        }, "SubPulse-PushImg").start();
    }

    private void saveImageToGallery(File src, long id) {
        if (!src.isFile()) { toast("图片文件不存在"); return; }
        new Thread(() -> {
            boolean ok = false;
            try {
                ContentValues values = new ContentValues();
                values.put(MediaStore.Images.Media.DISPLAY_NAME, "SubPulse_" + id + ".png");
                values.put(MediaStore.Images.Media.MIME_TYPE, "image/png");
                values.put(MediaStore.Images.Media.RELATIVE_PATH, Environment.DIRECTORY_PICTURES + "/SubPulse");
                values.put(MediaStore.Images.Media.IS_PENDING, 1);
                Uri uri = getContentResolver().insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values);
                if (uri != null) {
                    try (FileInputStream in = new FileInputStream(src);
                         OutputStream out = getContentResolver().openOutputStream(uri)) {
                        if (out != null) {
                            byte[] buf = new byte[16384];
                            int n;
                            while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                            out.flush();
                            ok = true;
                        }
                    }
                    values.clear();
                    values.put(MediaStore.Images.Media.IS_PENDING, 0);
                    getContentResolver().update(uri, values, null, null);
                }
            } catch (Exception ignored) {}
            final boolean saved = ok;
            runOnUiThread(() -> {
                if (isFinishing() || isDestroyed()) return;
                if (saved) {
                    Haptics.resultInserted(this);
                    toast("已保存到相册 Pictures/SubPulse");
                } else {
                    Haptics.resultError(this);
                    toast("保存图片失败");
                }
            });
        }, "SubPulse-SaveImg").start();
    }

    private void syncClipboardFromMac(boolean manual) {
        if (clipSyncInFlight || (!manual && (checking || gesture.active() || CaptionService.running))) return;
        String raw = prefs.getString("pair", "");
        if (raw.isEmpty()) {
            if (manual) toast("未连接电脑");
            return;
        }
        final Pairing p;
        try {
            p = new Pairing(raw);
        } catch (Exception e) {
            if (manual) toast("请先连接电脑");
            return;
        }
        final String request = clipStore.listRequest();
        clipSyncInFlight = true;
        try {
            final OkHttpClient client = p.client(3);
            final AtomicBoolean done = new AtomicBoolean();
            final WebSocket socket = p.connect(client, "clipboard", new WebSocketListener() {
                void finish(WebSocket ws) {
                    if (!done.compareAndSet(false, true)) return;
                    clipSyncInFlight = false;
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) {
                    ws.send(p.token);
                    ws.send(request);
                }
                public void onMessage(WebSocket ws, String text) {
                    try {
                        JSONObject obj = new JSONObject(text);
                        if (!"clips".equals(obj.optString("type"))) return;
                        long latestId = obj.optLong("latestId", 0);
                        JSONArray arr = obj.optJSONArray("items");
                        List<ClipboardStore.Item> incoming = new ArrayList<>();
                        if (arr != null) {
                            for (int i = 0; i < arr.length(); i++) {
                                ClipboardStore.Item item = ClipboardStore.Item.fromJson(arr.optJSONObject(i));
                                if (item != null) incoming.add(item);
                            }
                        }
                        boolean changed = clipStore.mergeDelta(incoming, latestId,
                            obj.optString("epoch"), obj.optLong("revision", -1));
                        runOnUiThread(() -> {
                            if (isFinishing() || isDestroyed()) return;
                            if (changed || manual) {
                                if (mode == CaptureMode.CLIPBOARD) renderClipboardList();
                                if (manual && !changed) toast("已是最新");
                            }
                            int prefetched = 0;
                            for (ClipboardStore.Item it : clipStore.list()) {
                                if (it.isImage() && !clipStore.hasImageFile(it) && prefetched < 3) {
                                    prefetched++;
                                    fetchClipboardImage(it, null);
                                }
                            }
                        });
                    } catch (Exception ignored) {
                    } finally {
                        ws.close(1000, "done");
                        finish(ws);
                    }
                }
                public void onFailure(WebSocket ws, Throwable e, Response r) {
                    finish(ws);
                    if (manual) runOnUiThread(() -> toast("刷新剪贴板失败，请检查连接"));
                }
                public void onClosed(WebSocket ws, int code, String reason) { finish(ws); }
            });
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 5000);
        } catch (Exception e) {
            clipSyncInFlight = false;
            if (manual) toast("刷新剪贴板失败");
        }
    }

    private void fetchClipboardImage(ClipboardStore.Item item, Runnable onReady) {
        if (!clipImageFetching.add(item.id)) return;
        String raw = prefs.getString("pair", "");
        if (raw.isEmpty()) {
            clipImageFetching.remove(item.id);
            if (onReady != null) toast("未连接电脑");
            return;
        }
        final Pairing p;
        try {
            p = new Pairing(raw);
        } catch (Exception e) {
            clipImageFetching.remove(item.id);
            return;
        }
        try {
            final OkHttpClient client = p.client(6);
            final AtomicBoolean done = new AtomicBoolean();
            final ByteArrayOutputStream buffer = new ByteArrayOutputStream();
            final WebSocket socket = p.connect(client, "clipboard", new WebSocketListener() {
                void complete(boolean ok, String errMsg) {
                    if (!done.compareAndSet(false, true)) return;
                    clipImageFetching.remove(item.id);
                    runOnUiThread(() -> {
                        if (isFinishing() || isDestroyed()) return;
                        if (mode == CaptureMode.CLIPBOARD) renderClipboardList();
                        if (ok && onReady != null) onReady.run();
                        else if (!ok && onReady != null) toast(errMsg != null ? errMsg : "图片加载失败");
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) {
                    ws.send(p.token);
                    ws.send("{\"op\":\"image\",\"id\":" + item.id + "}");
                }
                public void onMessage(WebSocket ws, String text) {
                    try {
                        JSONObject obj = new JSONObject(text);
                        String type = obj.optString("type");
                        if ("img_end".equals(type)) {
                            byte[] bytes = buffer.toByteArray();
                            boolean saved = bytes.length > 0 && clipStore.saveImageBytes(item.id, bytes) != null;
                            ws.close(1000, "done");
                            complete(saved, saved ? null : "缓存图片失败");
                        } else if ("img_error".equals(type)) {
                            ws.close(1000, "err");
                            complete(false, obj.optString("message", "图片已过期"));
                        }
                    } catch (Exception e) {
                        ws.close(1000, "err");
                        complete(false, "图片解析失败");
                    }
                }
                public void onMessage(WebSocket ws, ByteString bytes) {
                    if (buffer.size() + bytes.size() > 10 * 1024 * 1024) {
                        ws.cancel();
                        complete(false, "图片过大");
                        return;
                    }
                    try {
                        buffer.write(bytes.toByteArray());
                    } catch (Exception e) {
                        ws.cancel();
                        complete(false, "读取图片失败");
                    }
                }
                public void onFailure(WebSocket ws, Throwable e, Response r) { complete(false, "无法拉取图片，请检查连接"); }
                public void onClosed(WebSocket ws, int code, String reason) { complete(false, "连接已断开"); }
            });
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 10000);
        } catch (Exception e) {
            clipImageFetching.remove(item.id);
            if (onReady != null) toast("拉取图片失败");
        }
    }

    private HostPlatform currentPlatform() {
        return awaitingApproval == null ? HostPlatform.saved(prefs) : awaitingApproval.platform;
    }

    private boolean hasVerifiedMac() {
        if (!"pending".equals(CaptionService.connState) && !"denied".equals(CaptionService.connState)) {
            try { new Pairing(prefs.getString("pair", "")); return true; }
            catch (IllegalArgumentException ignored) {}
        }
        toast(currentPlatform().approvalHint());
        if (!heartbeatInFlight && !checking) discoverMac(false);
        return false;
    }

    private void autoConnectOnOpen() {
        if (autoConnectAttempted || checking || CaptionService.running || "denied".equals(CaptionService.connState)) return;
        autoConnectAttempted = true;
        discoverMac(true);
    }

    private void discoverMac(boolean quiet) {
        if (trustDialog != null) return;
        final int generation = ++checkGeneration;
        heartbeatInFlight = true;
        checking = !quiet || !"ready".equals(CaptionService.connState);
        checkStatus = "正在自动搜索局域网电脑…";
        updateNow();
        new Thread(() -> {
            Pairing found = Pairing.discover(prefs, 1800, !quiet);
            runOnUiThread(() -> {
                if (!currentCheck(generation)) return;
                if (found == null) {
                    finishCheck(null, "error", !quiet);
                    return;
                }
                verifyConnection(found, !quiet, generation, false);
            });
        }, "SubPulse-Discover").start();
    }

    private boolean currentCheck(int generation) {
        if (generation != checkGeneration) return false;
        if (foreground && !isFinishing() && !isDestroyed() && !CaptionService.running) return true;
        checking = heartbeatInFlight = false;
        return false;
    }

    // Only a check socket can request permission. Never start audio or clipboard sync for a candidate.
    private void verifyConnection(Pairing p, boolean manual, int generation, boolean retryDiscovery) {
        checkStatus = "正在连接 " + p.host + "…";
        int syncRev = translateSyncRev;
        try {
            OkHttpClient client = p.client(3);
            heartbeatClient = client;
            AtomicBoolean done = new AtomicBoolean();
            WebSocket socket = p.connect(client, "check", new WebSocketListener() {
                void finish(WebSocket ws, JSONObject reply) {
                    if (!done.compareAndSet(false, true)) return;
                    String result = reply == null ? "error" : reply.optString("type", "error");
                    Pairing confirmed = reply == null ? p : p.confirmedBy(reply);
                    boolean hasTranslate = reply != null && reply.has("translateEnabled");
                    boolean syncedTranslate = hasTranslate && reply.optBoolean("translateEnabled", false);
                    String syncedLabel = reply == null ? "" : reply.optString("targetLabel", "");
                    runOnUiThread(() -> {
                        if (heartbeatSocket == ws) heartbeatSocket = null;
                        if (heartbeatClient == client) heartbeatClient = null;
                        if (!currentCheck(generation)) return;
                        if ("error".equals(result) && retryDiscovery) {
                            awaitingApproval = null;
                            discoverMac(true);
                        } else {
                            if ("ok".equals(result) && confirmed.pin.equals(Pairing.savedPin(prefs))) {
                                if (!syncedLabel.isEmpty()) CaptionService.targetLabel = syncedLabel;
                                if (hasTranslate) applySyncedTranslate(syncedTranslate, syncRev);
                            }
                            finishCheck(confirmed, result, manual);
                        }
                    });
                    client.dispatcher().executorService().shutdown();
                }
                public void onOpen(WebSocket ws, Response response) { ws.send(p.token); }
                public void onMessage(WebSocket ws, String text) {
                    try { finish(ws, new JSONObject(text)); }
                    catch (Exception e) { finish(ws, null); }
                    ws.close(1000, "done");
                }
                public void onFailure(WebSocket ws, Throwable e, Response r) { finish(ws, null); }
                public void onClosed(WebSocket ws, int code, String reason) { finish(ws, null); }
            }, manual);
            heartbeatSocket = socket;
            ui.postDelayed(() -> { if (!done.get()) socket.cancel(); }, 4000);
        } catch (Exception e) {
            finishCheck(p, "error", manual);
        }
    }

    private void finishCheck(Pairing p, String result, boolean manual) {
        checking = heartbeatInFlight = false;
        boolean wasOnline = "ready".equals(CaptionService.connState);
        awaitingApproval = null;
        if ("ok".equals(result) && p != null) {
            if (!p.pin.equals(Pairing.savedPin(prefs))) {
                // First install or an explicit switch to a different computer. Never send content
                // merely because an unrecognized discovery responder answered "ok".
                CaptionService.connState = "pending";
                deviceCode = p.code();
                awaitingApproval = p;
                trustDialog = new AlertDialog.Builder(this)
                    .setTitle(p.platform.trustTitle())
                    .setMessage(p.host + " · " + deviceCode + "。" + p.platform.checkCodeHint())
                    .setPositiveButton("信任", (d, w) -> saveVerified(p, false))
                    .setNegativeButton("取消", (d, w) -> CaptionService.connState = "denied")
                    .setOnCancelListener(d -> CaptionService.connState = "denied")
                    .setOnDismissListener(d -> { trustDialog = null; awaitingApproval = null; updateNow(); })
                    .show();
            } else {
                saveVerified(p, wasOnline);
            }
        } else if ("pending".equals(result) && p != null) {
            awaitingApproval = p;
            deviceCode = p.code();
            CaptionService.connState = "pending";
        } else if ("denied".equals(result)) {
            CaptionService.connState = "denied";
        } else {
            CaptionService.connState = "busy".equals(result) ? "busy" : "error";
            if (manual) toast("未找到电脑，请确认同一 Wi-Fi 且电脑已打开 SubPulse");
            else if (wasOnline) toast("与电脑连接已断开");
        }
        updateNow();
    }

    private void saveVerified(Pairing p, boolean wasOnline) {
        p.save(prefs);
        CaptionService.connState = "ready";
        if (!wasOnline) {
            toast("连接成功");
            maybeAutoPushPhoneClipboard(false);
        }
        syncClipboardFromMac(false);
        updateNow();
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
            if (!CaptionService.running && !checking && !heartbeatInFlight && !gesture.active()) {
                runSilentHeartbeat();
            }
            ui.postDelayed(this, HEARTBEAT_INTERVAL_MS);
        }
    };

    private void cancelHeartbeat() {
        ++checkGeneration;
        checking = false;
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
        if (trustDialog != null || "denied".equals(CaptionService.connState)) return;
        Pairing target = awaitingApproval;
        if (target == null) {
            try { target = Pairing.saved(prefs); }
            catch (IllegalArgumentException e) { discoverMac(true); return; }
        }
        heartbeatInFlight = true;
        verifyConnection(target, false, ++checkGeneration, true);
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
    @Override public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        ui.removeCallbacks(focusClipPush);
        if (hasFocus && foreground) {
            ui.postDelayed(focusClipPush, 120);
        }
    }
    @Override protected void onPause() {
        foreground = false;
        ui.removeCallbacks(focusClipPush);
        cancelHeartbeat();
        autoConnectAttempted = false;
        if (gesture.active() && !handsFreeLocked) {
            gesture.reset(holdButton);
            startService(new Intent(this, CaptionService.class).setAction("cancel"));
        }
        ui.removeCallbacks(update);
        super.onPause();
    }
    @Override protected void onStop() { autoConnectAttempted = false; super.onStop(); }
    @Override protected void onDestroy() {
        MacControl.release(snapshotPair, snapshot);
        ui.removeCallbacksAndMessages(null);
        if (player != null) player.release();
        super.onDestroy();
    }
}
