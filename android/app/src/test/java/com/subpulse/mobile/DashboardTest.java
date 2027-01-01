package com.subpulse.mobile;

import static org.junit.Assert.*;
import android.view.*;
import android.widget.ScrollView;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;

@RunWith(RobolectricTestRunner.class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk=35)
public class DashboardTest {
    @Test public void horizontalAndLockGesturesAreDeliberateAndReversible() {
        for (int h : new int[]{125, 176, 206, 426, 620}) {
            assertEquals(HoldAction.INPUT, HoldAction.at(0, 0, h, HoldAction.INPUT));
            assertEquals(HoldAction.INPUT, HoldAction.at(0, .20f*h, h, HoldAction.INPUT));
            assertEquals(HoldAction.INPUT, HoldAction.at(0, -h, h, HoldAction.INPUT));
            assertEquals(HoldAction.INPUT, HoldAction.at(.25f*h, 0, h, HoldAction.INPUT));
            assertEquals(HoldAction.INPUT, HoldAction.at(-.25f*h, 0, h, HoldAction.INPUT));
            assertEquals(HoldAction.CANCEL, HoldAction.at(-.45f*h, 0, h, HoldAction.INPUT));
            assertEquals(HoldAction.RETURN, HoldAction.at(.45f*h, 0, h, HoldAction.INPUT));
            assertEquals(HoldAction.LOCK, HoldAction.at(0, .40f*h, h, HoldAction.INPUT));
            assertEquals(HoldAction.LOCK, HoldAction.at(0, .25f*h, h, HoldAction.LOCK));
            assertEquals(HoldAction.INPUT, HoldAction.at(0, .25f*h, h, HoldAction.INPUT));
            assertEquals(HoldAction.RETURN, HoldAction.at(.32f*h, 0, h, HoldAction.RETURN));
            assertEquals(HoldAction.INPUT, HoldAction.at(.32f*h, 0, h, HoldAction.INPUT));
            assertEquals(HoldAction.INPUT, HoldAction.at(0, 0, h, HoldAction.CANCEL));
            assertEquals(HoldAction.INPUT, HoldAction.at(0, 0, h, HoldAction.RETURN));
            assertEquals(HoldAction.INPUT, HoldAction.at(0, 0, h, HoldAction.LOCK));
        }
        for (HoldAction action : HoldAction.values()) {
            assertEquals(HoldAction.CANCEL, HoldAction.release(true, 1200, action));
            assertEquals(HoldAction.CANCEL, HoldAction.release(false, 100, action));
            assertEquals(action, HoldAction.release(false, 1200, action));
        }
    }

    @Test public void finishNeverDropsRequestedOptionsAndSendsReturn() throws Exception {
        var ready = new org.json.JSONObject().put("supportsReturn", true);
        var intent = new android.content.Intent();
        assertEquals("finish", new DictationRequest(intent).finishCommand(ready));
        intent.putExtra("pressReturn", true);
        assertEquals("finish_return", new DictationRequest(intent).finishCommand(ready));
        intent.putExtra("attachClipboard", true);
        assertNull(new DictationRequest(intent).finishCommand(ready));
        ready.put("supportsClipboard", true).put("supportsSnapshot", true);
        assertEquals("finish_clipboard", new DictationRequest(intent).finishCommand(ready));
        String id = "a".repeat(32);
        intent.putExtra("snapshot", id);
        assertEquals("finish_clipboard@" + id, new DictationRequest(intent).finishCommand(ready));
        ready.put("supportsClipboardReturn", true);
        assertEquals("finish_clipboard_return@" + id, new DictationRequest(intent).finishCommand(ready));
        intent.putExtra("translateOnce", true);
        assertNull(new DictationRequest(intent).finishCommand(ready));
        ready.put("supportsTranslate", true);
        assertEquals("finish+clip+return+translate@" + id, new DictationRequest(intent).finishCommand(ready));
        intent.putExtra("snapshot", "invalid");
        assertEquals("finish+clip+translate", new DictationRequest(intent).finishCommand(ready));
        intent.putExtra("attachClipboard", false);
        assertEquals("finish+return+translate", new DictationRequest(intent).finishCommand(ready));
    }

    @Test @Config(qualifiers="w360dp-h792dp-port-xxhdpi")
    public void touchSequenceForwardsOnlyTheSelectedRelease() {
        var context = org.robolectric.RuntimeEnvironment.getApplication();
        org.robolectric.shadows.ShadowApplication app = org.robolectric.shadow.api.Shadow.extract(context);
        app.grantPermissions(android.Manifest.permission.RECORD_AUDIO, android.Manifest.permission.POST_NOTIFICATIONS);
        var prefs = context.getSharedPreferences("mobile", 0);
        prefs.edit().putString("mode", "INPUT").putString("pair", "subpulse://192.168.1.2:49832/"
            + "a".repeat(64) + "/v2_" + "B".repeat(43)).commit();
        try (var controller = Robolectric.buildActivity(MainActivity.class).create()) {
            MainActivity a = controller.get();
            a.holdButton.layout(0, 0, 840, 420);
            for (int dx : new int[]{-270, 270, 0, 1, 2}) {
                touch(a, MotionEvent.ACTION_DOWN, 420, 210);
                assertEquals("INPUT", app.getNextStartedService().getStringExtra("mode"));
                org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofMillis(600));
                if (dx == 1 || dx == 2) touch(a, MotionEvent.ACTION_MOVE, 690, 56);
                int x = Math.abs(dx) > 2 ? 420 + dx : 420;
                int y = Math.abs(dx) > 2 ? 56 : 210;
                touch(a, MotionEvent.ACTION_MOVE, x, y);
                assertNull(app.getNextStartedService());
                touch(a, dx == 2 ? MotionEvent.ACTION_CANCEL : MotionEvent.ACTION_UP, x, y);
                var intent = app.getNextStartedService();
                assertEquals(dx < 0 || dx == 2 ? "cancel" : "stop", intent.getAction());
                assertEquals(dx == 270, intent.getBooleanExtra("pressReturn", false));
                assertFalse(intent.getBooleanExtra("attachClipboard", false));
                assertNull(app.getNextStartedService());
            }
            // Clipboard is one-shot (cleared by explicit cancel & send); translate is persistent and synced with PC.
            assertFalse(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertFalse(a.translatePill.createAccessibilityNodeInfo().isChecked());
            a.attachClipPill.performClick();
            a.translatePill.performClick();
            assertTrue(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertTrue(a.translatePill.createAccessibilityNodeInfo().isChecked());
            touch(a, MotionEvent.ACTION_DOWN, 420, 210);
            assertEquals("INPUT", app.getNextStartedService().getStringExtra("mode"));
            org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofMillis(600));
            touch(a, MotionEvent.ACTION_MOVE, 150, 210);
            touch(a, MotionEvent.ACTION_UP, 150, 210);
            assertEquals("cancel", app.getNextStartedService().getAction());
            assertFalse(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertTrue(a.translatePill.createAccessibilityNodeInfo().isChecked());
            a.attachClipPill.performClick();
            touch(a, MotionEvent.ACTION_DOWN, 420, 210);
            app.getNextStartedService();
            touch(a, MotionEvent.ACTION_UP, 420, 210);
            assertEquals("cancel", app.getNextStartedService().getAction());
            assertTrue(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertTrue(a.translatePill.createAccessibilityNodeInfo().isChecked());

            touch(a, MotionEvent.ACTION_DOWN, 420, 210);
            assertEquals("INPUT", app.getNextStartedService().getStringExtra("mode"));
            org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofMillis(600));
            touch(a, MotionEvent.ACTION_MOVE, 690, 210);
            touch(a, MotionEvent.ACTION_UP, 690, 210);
            var combo = app.getNextStartedService();
            assertEquals("stop", combo.getAction());
            assertTrue(combo.getBooleanExtra("pressReturn", false));
            assertTrue(combo.getBooleanExtra("attachClipboard", false));
            assertTrue(combo.getBooleanExtra("translateOnce", false));
            assertFalse(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertTrue(a.translatePill.createAccessibilityNodeInfo().isChecked());

            // A failed connection before submission restores the one-shot clipboard selection without touching persistent translate.
            android.os.ResultReceiver retry = combo.getParcelableExtra("retry");
            assertNotNull(retry);
            retry.send(1, null);
            org.robolectric.shadows.ShadowLooper.idleMainLooper();
            assertTrue(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertTrue(a.translatePill.createAccessibilityNodeInfo().isChecked());
            assertNull(app.getNextStartedService());
            a.attachClipPill.performClick();
            a.translatePill.performClick();
            assertFalse(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertFalse(a.translatePill.createAccessibilityNodeInfo().isChecked());

            // Swipe up locks hands-free mode without stopping the service.
            touch(a, MotionEvent.ACTION_DOWN, 420, 210);
            assertEquals("INPUT", app.getNextStartedService().getStringExtra("mode"));
            org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofMillis(600));
            touch(a, MotionEvent.ACTION_MOVE, 420, 20);
            touch(a, MotionEvent.ACTION_UP, 420, 20);
            assertNull(app.getNextStartedService());
            assertEquals(3, a.remoteKeysRow.getChildCount());
            a.lockedControls.getChildAt(2).performClick();
            var lockedSend = app.getNextStartedService();
            assertEquals("stop", lockedSend.getAction());
            assertTrue(lockedSend.getBooleanExtra("pressReturn", false));
            touch(a, MotionEvent.ACTION_DOWN, 420, 210);
            app.getNextStartedService();
            org.robolectric.shadows.ShadowSystemClock.advanceBy(java.time.Duration.ofMillis(600));
            touch(a, MotionEvent.ACTION_UP, 420, 20);
            a.translatePill.performClick();
            a.attachClipPill.performClick();
            a.lockedControls.getChildAt(0).performClick();
            assertEquals("cancel", app.getNextStartedService().getAction());
            assertFalse(a.attachClipPill.createAccessibilityNodeInfo().isChecked());
            assertTrue(a.translatePill.createAccessibilityNodeInfo().isChecked());
            a.translatePill.performClick();
            assertFalse(a.translatePill.createAccessibilityNodeInfo().isChecked());
        }
    }

    private void touch(MainActivity a, int action, float x, float y) {
        long now = android.os.SystemClock.uptimeMillis();
        MotionEvent event = MotionEvent.obtain(now, now, action, x, y, 0);
        try { assertTrue(a.holdButton.dispatchTouchEvent(event)); }
        finally { event.recycle(); }
    }

    private void check(boolean expectFit) {
        try (var controller=Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity activity=controller.get();
            ScrollView page=(ScrollView)activity.content.getParent();
            assertFalse(page.isVerticalScrollBarEnabled());
            assertFalse(page.isHorizontalScrollBarEnabled());
            var resources=activity.getResources();
            var config=resources.getConfiguration();
            float density=resources.getDisplayMetrics().density;
            int width=Math.round(config.screenWidthDp*density);
            int height=Math.round((config.screenHeightDp-64)*density);
            activity.help.setText("只翻译手机播放的系统声音，不读取画面。");
            page.setPadding(activity.dp(20),activity.gap(16),activity.dp(20),activity.gap(16));
            page.measure(View.MeasureSpec.makeMeasureSpec(width,View.MeasureSpec.EXACTLY),
                         View.MeasureSpec.makeMeasureSpec(height,View.MeasureSpec.EXACTLY));
            page.layout(0,0,width,height);
            int required=activity.content.getHeight()+page.getPaddingTop()+page.getPaddingBottom();
            String size="screen="+config.screenWidthDp+"x"+config.screenHeightDp+" required="+required+" viewport="+height;
            System.out.println(size);
            if(expectFit)assertTrue(size,required<=height);
            else if(required>height)assertTrue(page.canScrollVertically(1));
            for(var button:new View[]{activity.start,activity.demo})
                assertTrue(button.getWidth()>0&&button.getHeight()>0);
            assertEquals(1,activity.device.getMaxLines());
            assertEquals(1,activity.state.getMaxLines());
        }
    }
    @Test @Config(qualifiers="w360dp-h792dp-port-xxhdpi")
    public void legacyMicFallsBackToPlayback() {
        var prefs=org.robolectric.RuntimeEnvironment.getApplication().getSharedPreferences("mobile",0);
        prefs.edit().putString("mode","MIC").putInt("size",14).putString("pair","test").commit();
        try(var controller=Robolectric.buildActivity(MainActivity.class).setup()){
            var a=controller.get();
            assertEquals(CaptureMode.SYSTEM,a.mode);
            assertEquals("SYSTEM",prefs.getString("mode",""));
            assertEquals(14,prefs.getInt("size",0));
            assertEquals("test",prefs.getString("pair",""));
            assertFalse(CaptionService.running);
        }
    }
    @Test @Config(qualifiers="w360dp-h792dp-port-xxhdpi")
    public void inputAndCaptionsAreSeparate() {
        assertArrayEquals(new CaptureMode[]{CaptureMode.SYSTEM,CaptureMode.INPUT,CaptureMode.CLIPBOARD},CaptureMode.values());
        assertEquals("audio",CaptureMode.SYSTEM.endpoint);
        assertEquals("dictation",CaptureMode.INPUT.endpoint);
        assertEquals("clipboard",CaptureMode.CLIPBOARD.endpoint);
        try (var controller=Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity a=controller.get();
            for (CaptureMode m : CaptureMode.values()) {
                a.modes[m.ordinal()].performClick();
                assertEquals(m,a.mode);
                assertEquals(m,CaptureMode.from(a.prefs.getString("mode","")));
                assertEquals(m==CaptureMode.INPUT, a.inputZone.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.INPUT, a.inputStatusCard.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.INPUT, a.inputGuide.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.SYSTEM, a.options.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.SYSTEM, a.systemActions.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.CLIPBOARD, a.clipboardZone.getVisibility()==View.VISIBLE);
                if (m==CaptureMode.INPUT) {
                    assertNotNull(a.holdButton);
                    a.capture();
                    org.robolectric.shadows.ShadowApplication app=org.robolectric.shadow.api.Shadow.extract(a.getApplication());
                    var intent=app.getNextStartedService();
                    assertEquals(m.name(),intent.getStringExtra("mode"));
                    assertFalse(intent.hasExtra("projection"));
                }
            }
        }
    }
    @Test
    public void clipboardStoreKeepsLatestTen() {
        var ctx = org.robolectric.RuntimeEnvironment.getApplication();
        ClipboardStore store = new ClipboardStore(ctx);
        store.clear();
        java.util.List<ClipboardStore.Item> batch = new java.util.ArrayList<>();
        for (int i = 1; i <= 12; i++) {
            batch.add(new ClipboardStore.Item(i, "text", "item-" + i, "", false, 0, 0, 0, 1700000000L + i));
        }
        assertTrue(store.merge(batch, 12));
        var kept = store.list();
        assertEquals(10, kept.size());
        assertEquals(12, kept.get(0).id);
        assertEquals(3, kept.get(9).id);
        assertEquals(12, store.lastId());
        // Duplicate merge is ignored.
        assertFalse(store.merge(java.util.List.of(batch.get(11)), 12));
        // Phone source and pushed-signature dedup persist cleanly.
        ClipboardStore.Item phoneItem = new ClipboardStore.Item(13, "text", "phone", "from phone", "", false, 0, 0, 0, 1700000013L);
        assertTrue(store.merge(java.util.List.of(phoneItem), 13));
        assertTrue(store.list().get(0).isFromPhone());
        // Out-of-order earlier host item after a phone push is still merged in timestamp order.
        ClipboardStore.Item earlierHost = new ClipboardStore.Item(12, "text", "mac", "translated", "orig", true, 0, 0, 0, 1700000012L);
        assertTrue(store.merge(java.util.List.of(earlierHost), 12));
        assertEquals(13, store.list().get(0).id);
        assertEquals(12, store.list().get(1).id);
        assertTrue(store.list().get(1).translated);
        // In-place update from host replaces untranslated phone item with translated text.
        ClipboardStore.Item updatedPhone = new ClipboardStore.Item(13, "text", "phone", "translated phone", "from phone", true, 0, 0, 0, 1700000013L);
        assertTrue(store.merge(java.util.List.of(updatedPhone), 13));
        assertEquals("translated phone", store.list().get(0).text);
        assertEquals("from phone", store.list().get(0).original);
        assertTrue(store.list().get(0).translated);
        String sig = ClipboardStore.sha256("from phone");
        store.setLastPushedSig(sig);
        assertEquals(sig, store.lastPushedSig());
        store.clear();
        assertTrue(store.list().isEmpty());
    }
    @Test
    public void deltaRetainsTranslationsAndRespectsClear() {
        var store = new ClipboardStore(org.robolectric.RuntimeEnvironment.getApplication());
        var old = new ClipboardStore.Item(81, "text", "old", "", false, 0, 0, 0, 1);
        var translated = new ClipboardStore.Item(81, "text", "新", "old", true, 0, 0, 0, 1);
        assertTrue(store.mergeDelta(java.util.List.of(old), 81, "a", 1));
        assertTrue(store.mergeDelta(java.util.List.of(translated), 81, "a", 2));
        assertTrue(store.listRequest().contains("\"since\":2"));
        store.clear();
        assertFalse(store.mergeDelta(java.util.List.of(translated), 81, "a", 3));
        assertTrue(store.list().isEmpty());
        var next = new ClipboardStore.Item(82, "text", "next", "", false, 0, 0, 0, 2);
        assertTrue(store.mergeDelta(java.util.List.of(next), 82, "b", 1));
        assertEquals(82, store.list().get(0).id);
    }

    @Test
    public void platformTracksCurrentComputerAndSurvivesReconnect() throws Exception {
        var prefs = org.robolectric.RuntimeEnvironment.getApplication().getSharedPreferences("mobile", 0);
        var raw = new org.json.JSONObject().put("app","subpulse").put("version",2)
            .put("host","192.168.0.25").put("port",49832).put("pin","a".repeat(64));
        var legacy = Pairing.fromDiscoveryJson(raw.toString(), prefs, "");
        assertEquals(HostPlatform.UNKNOWN, legacy.platform);
        assertEquals("信任这台电脑？", legacy.platform.trustTitle());
        try (var controller = Robolectric.buildActivity(MainActivity.class).create()) {
            var screen = controller.get();
            String[][] examples = {{"macos", "Mac"}, {"Windows", "Windows"}, {"linux", "Linux"},
                {"unknown", "电脑"}, {"custom text", "电脑"}};
            for (String[] example : examples) {
                String label = example[1];
                var device = Pairing.fromDiscoveryJson(raw.put("platform", example[0]).toString(), prefs, legacy.pin);
                assertEquals(label, device.platform.label);
                assertTrue(device.platform.trustTitle().contains(label));
                assertTrue(device.platform.pending("ABC12345").contains(label));
                assertTrue(device.platform.approvalHint().contains(label));
                assertTrue(device.platform.checkCodeHint().contains(label));
                assertEquals(legacy.code(), device.code());
                assertEquals(legacy.toUri(), device.toUri());
                device.save(prefs);
                assertEquals(device.platform, Pairing.saved(prefs).platform);
                var changedHost = new org.json.JSONObject(raw.toString()).put("host", "192.168.0.31");
                var rediscovered = Pairing.fromDiscoveryJson(changedHost.toString(), prefs, device.pin);
                assertNotNull(rediscovered);
                assertEquals("192.168.0.31", rediscovered.host);
                assertEquals(device.platform, rediscovered.platform);
                assertEquals(device.token, rediscovered.token);
                screen.update.run();
                assertEquals(label + " · 局域网自动连接", screen.cardLabel.getText().toString());
                screen.ui.removeCallbacks(screen.update);
            }
        }
        var mac = legacy.confirmedBy(new org.json.JSONObject().put("platform","macos"));
        assertEquals(HostPlatform.MAC, mac.platform);
        assertSame(mac, mac.confirmedBy(new org.json.JSONObject().put("type","ok")));
        var windows = mac.confirmedBy(new org.json.JSONObject().put("platform","windows"));
        assertEquals(HostPlatform.WINDOWS, windows.platform);
        assertEquals(mac.toUri(), windows.toUri());
    }

    @Test
    public void pairingFromDiscoveryJson() {
        String pin = "a".repeat(64);
        var prefs = org.robolectric.RuntimeEnvironment.getApplication().getSharedPreferences("discovery", 0);
        String json = "{\"app\":\"subpulse\",\"version\":2,\"host\":\"192.168.0.25\",\"port\":49832,\"pin\":\"" + pin + "\"}";
        Pairing discovered = Pairing.fromDiscoveryJson(json, prefs, "");
        assertNotNull(discovered);
        assertEquals("192.168.0.25", discovered.host);
        assertEquals(pin, discovered.pin);
        assertTrue(discovered.token.startsWith("v2_"));
        assertEquals(8, discovered.code().length());
        assertEquals(discovered.token, Pairing.fromDiscoveryJson(json, prefs, pin).token);
        assertNull(Pairing.fromDiscoveryJson(json, prefs, "b".repeat(64)));
        assertNull(Pairing.fromDiscoveryJson(json.replace("subpulse","other"), prefs, pin));
        assertNull(Pairing.fromDiscoveryJson(json.replace("{", "{\"token\":\"legacy\","), prefs, pin));
        String legacy = discovered.toUri().replace(discovered.token, "B".repeat(43));
        prefs.edit().putString("pair", legacy).commit();
        assertEquals(pin, Pairing.savedPin(prefs));
        assertThrows(IllegalArgumentException.class, () -> new Pairing(legacy));
        assertFalse(Pairing.isValidPrivateHost("8.8.8.8"));
        assertTrue(Pairing.isValidPrivateHost("10.0.0.2"));
        assertTrue(Pairing.isValidPrivateHost("172.16.5.9"));
        assertFalse(Pairing.isValidPrivateHost("192.168.0.999"));
    }
    @Test
    public void hapticWaveformsAndOutcomeClassification() {
        long[][] timings = {
            Haptics.PRESS_START_TIMINGS, Haptics.CANCEL_ENTER_TIMINGS, Haptics.RETURN_ENTER_TIMINGS,
            Haptics.CLIPBOARD_ENTER_TIMINGS, Haptics.LOCK_ENTER_TIMINGS, Haptics.TAP_KEY_TIMINGS,
            Haptics.CANCEL_EXIT_TIMINGS,
            Haptics.RELEASE_SEND_TIMINGS, Haptics.RELEASE_CANCEL_TIMINGS,
            Haptics.RESULT_INSERTED_TIMINGS, Haptics.RESULT_COPIED_TIMINGS,
            Haptics.RESULT_WARNING_TIMINGS, Haptics.RESULT_ERROR_TIMINGS
        };
        int[][] amps = {
            Haptics.PRESS_START_AMPS, Haptics.CANCEL_ENTER_AMPS, Haptics.RETURN_ENTER_AMPS,
            Haptics.CLIPBOARD_ENTER_AMPS, Haptics.LOCK_ENTER_AMPS, Haptics.TAP_KEY_AMPS,
            Haptics.CANCEL_EXIT_AMPS,
            Haptics.RELEASE_SEND_AMPS, Haptics.RELEASE_CANCEL_AMPS,
            Haptics.RESULT_INSERTED_AMPS, Haptics.RESULT_COPIED_AMPS,
            Haptics.RESULT_WARNING_AMPS, Haptics.RESULT_ERROR_AMPS
        };
        for (int i = 0; i < timings.length; i++) {
            assertEquals(timings[i].length, amps[i].length);
            for (int a : amps[i]) assertTrue(a >= 0 && a <= 255);
        }
        assertEquals("inserted", Haptics.classifyOutcome("inserted", "anything"));
        assertEquals("copied", Haptics.classifyOutcome("copied", "anything"));
        assertEquals("failed", Haptics.classifyOutcome("", "1 句写入剪贴板失败"));
        assertEquals("inserted", Haptics.classifyOutcome("", "已输入到 Mac"));
        assertEquals("copied", Haptics.classifyOutcome("", "已复制到 Mac 剪贴板"));
        assertEquals("protected", Haptics.classifyOutcome("", "密码框已跳过"));
        assertEquals("protected", Haptics.classifyOutcome("", "未识别到语音"));
    }
    @Test @Config(qualifiers="w360dp-h792dp-port-xxhdpi")
    public void keepsScreenAwakeWhileOpen() {
        try (var controller = Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity a = controller.get();
            int flags = a.getWindow().getAttributes().flags;
            assertTrue((flags & WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON) != 0);
        }
    }
    @Test @Config(qualifiers="w320dp-h640dp-port-xhdpi") public void small(){check(true);}
    @Test @Config(qualifiers="w360dp-h720dp-port-xxhdpi") public void medium(){check(true);}
    @Test @Config(qualifiers="w360dp-h792dp-port-xxhdpi") public void phone(){check(true);}
    @Test @Config(qualifiers="w393dp-h852dp-port-xxhdpi") public void tall(){check(true);}
    @Test @Config(qualifiers="w432dp-h960dp-port-xxxhdpi") public void large(){check(true);}
    @Test @Config(qualifiers="w740dp-h360dp-land-xhdpi") public void landscape(){check(false);}
    @Test @Config(qualifiers="w320dp-h480dp-port-hdpi",fontScale=1.6f) public void largeText(){check(false);}
}
