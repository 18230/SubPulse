package com.subpulse.mobile;

import static org.junit.Assert.*;
import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.*;
import okhttp3.*;
import org.json.JSONObject;
import org.junit.*;
import org.junit.rules.TemporaryFolder;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.RuntimeEnvironment;
import org.robolectric.annotation.Config;

/** Opt-in integration against an isolated, locally launched copy of the packaged Mac service. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk=35)
public class PairingSmokeTest {
    @Rule public TemporaryFolder root = new TemporaryFolder();

    @Test(timeout=30000) public void localMacAuthorization() throws Exception {
        String host = System.getenv("SUBPULSE_TEST_HOST");
        String runtime = System.getenv("SUBPULSE_TEST_RUNTIME");
        Assume.assumeTrue(runtime != null && host != null);
        assertNotNull(NetworkInterface.getByInetAddress(InetAddress.getByName(host)));
        ProcessBuilder builder = new ProcessBuilder(runtime + "/bin/python3.13", "-I", "-B", "-u",
            runtime + "/mobile_server.py", host, "--allow-input");
        builder.environment().put("SUBPULSE_PAIRING_DIR", root.getRoot().getAbsolutePath());
        builder.redirectError(ProcessBuilder.Redirect.INHERIT);
        Process server = builder.start();
        try (BufferedReader events = new BufferedReader(new InputStreamReader(server.getInputStream()));
             PrintWriter controls = new PrintWriter(server.getOutputStream(), true)) {
            assertEquals("listening", new JSONObject(events.readLine()).getString("event"));
            assertEquals("devices", new JSONObject(events.readLine()).getString("event"));
            String reply;
            try (DatagramSocket udp = new DatagramSocket()) {
                udp.setSoTimeout(3000);
                byte[] probe = "SUBPULSE_DISCOVER_V1".getBytes(StandardCharsets.US_ASCII);
                udp.send(new DatagramPacket(probe, probe.length, InetAddress.getByName(host), Pairing.DISCOVERY_PORT));
                DatagramPacket response = new DatagramPacket(new byte[1024], 1024);
                udp.receive(response);
                reply = new String(response.getData(), 0, response.getLength(), StandardCharsets.UTF_8);
            }
            assertFalse(new JSONObject(reply).has("token"));
            var prefs = RuntimeEnvironment.getApplication().getSharedPreferences("test_mac", 0);
            Pairing phone = Pairing.fromDiscoveryJson(reply, prefs, "");
            assertNotNull(phone);
            assertEquals(HostPlatform.MAC, phone.platform);
            assertEquals("pending", exchange(phone, "check"));
            var request = new JSONObject(events.readLine()).getJSONArray("pending").getJSONObject(0);
            String id = request.getString("id");
            assertTrue(id.toUpperCase(java.util.Locale.US).startsWith(phone.code()));
            for (String path : new String[]{"audio", "dictation", "clipboard"}) {
                assertEquals("4005", exchange(phone, path));
            }
            JSONObject command = new JSONObject().put("type", "device").put("id", id);
            controls.println(command.put("action", "allow"));
            assertEquals(1, new JSONObject(events.readLine()).getJSONArray("trusted").length());
            assertEquals("ok", exchange(new Pairing(phone.toUri()), "check"));
            assertEquals("seen", new JSONObject(events.readLine()).getString("event"));
            assertEquals("tls", exchange(new Pairing(phone.toUri().replace(phone.pin, "0".repeat(64))), "check"));
            controls.println(command.put("action", "revoke"));
            assertEquals(0, new JSONObject(events.readLine()).getJSONArray("trusted").length());
            assertEquals("denied", exchange(phone, "check"));
            assertEquals("4005", exchange(phone, "clipboard"));
        } finally {
            server.destroy();
            if (!server.waitFor(3, TimeUnit.SECONDS)) server.destroyForcibly();
        }
    }

    private String exchange(Pairing pair, String path) throws Exception {
        OkHttpClient client = pair.client();
        var outcome = new CompletableFuture<String>();
        WebSocket socket = pair.connect(client, path, new WebSocketListener() {
            public void onOpen(WebSocket ws, Response r) { ws.send(pair.token); }
            public void onMessage(WebSocket ws, String text) {
                try {
                    JSONObject reply = new JSONObject(text);
                    if (!"macos".equals(reply.getString("platform"))) {
                        outcome.completeExceptionally(new AssertionError("unexpected platform in TLS response"));
                        return;
                    }
                    outcome.complete(reply.getString("type"));
                }
                catch (Exception e) { outcome.completeExceptionally(e); }
            }
            public void onClosing(WebSocket ws, int code, String reason) { outcome.complete(String.valueOf(code)); }
            public void onFailure(WebSocket ws, Throwable e, Response r) {
                if (e instanceof javax.net.ssl.SSLException) outcome.complete("tls");
                else outcome.completeExceptionally(e);
            }
        });
        try { return outcome.get(5, TimeUnit.SECONDS); }
        finally {
            socket.cancel();
            client.connectionPool().evictAll();
            client.dispatcher().executorService().shutdown();
        }
    }
}
