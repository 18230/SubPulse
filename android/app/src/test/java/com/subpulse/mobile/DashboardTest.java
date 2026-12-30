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
        assertArrayEquals(new CaptureMode[]{CaptureMode.SYSTEM,CaptureMode.INPUT},CaptureMode.values());
        assertEquals("audio",CaptureMode.SYSTEM.endpoint);
        assertEquals("dictation",CaptureMode.INPUT.endpoint);
        try (var controller=Robolectric.buildActivity(MainActivity.class).setup()) {
            MainActivity a=controller.get();
            for (CaptureMode m : CaptureMode.values()) {
                a.modes[m.ordinal()].performClick();
                assertEquals(m,a.mode);
                assertEquals(m,CaptureMode.from(a.prefs.getString("mode","")));
                assertEquals(m==CaptureMode.INPUT, a.inputZone.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.INPUT, a.inputStatusCard.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.INPUT, a.inputGuide.getVisibility()==View.VISIBLE);
                assertEquals(m!=CaptureMode.INPUT, a.options.getVisibility()==View.VISIBLE);
                assertEquals(m==CaptureMode.SYSTEM, a.systemActions.getVisibility()==View.VISIBLE);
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
    public void pairingFromDiscoveryJson() {
        String pin = "a".repeat(64);
        String token = "B".repeat(43);
        String json = "{\"app\":\"subpulse\",\"host\":\"192.168.0.25\",\"port\":49832,\"pin\":\"" + pin + "\",\"token\":\"" + token + "\"}";
        Pairing discovered = Pairing.fromDiscoveryJson(json);
        assertNotNull(discovered);
        assertEquals("192.168.0.25", discovered.host);
        assertEquals(pin, discovered.pin);
        assertEquals(token, discovered.token);
        assertNull(Pairing.fromDiscoveryJson("{\"app\":\"other\",\"host\":\"192.168.0.25\",\"port\":49832,\"pin\":\"" + pin + "\",\"token\":\"" + token + "\"}"));
        assertFalse(Pairing.isValidPrivateHost("8.8.8.8"));
        assertTrue(Pairing.isValidPrivateHost("10.0.0.2"));
        assertTrue(Pairing.isValidPrivateHost("172.16.5.9"));
        assertFalse(Pairing.isValidPrivateHost("192.168.0.999"));
    }
    @Test @Config(qualifiers="w320dp-h640dp-port-xhdpi") public void small(){check(true);}
    @Test @Config(qualifiers="w360dp-h720dp-port-xxhdpi") public void medium(){check(true);}
    @Test @Config(qualifiers="w360dp-h792dp-port-xxhdpi") public void phone(){check(true);}
    @Test @Config(qualifiers="w393dp-h852dp-port-xxhdpi") public void tall(){check(true);}
    @Test @Config(qualifiers="w432dp-h960dp-port-xxxhdpi") public void large(){check(true);}
    @Test @Config(qualifiers="w740dp-h360dp-land-xhdpi") public void landscape(){check(false);}
    @Test @Config(qualifiers="w320dp-h480dp-port-hdpi",fontScale=1.6f) public void largeText(){check(false);}
}
