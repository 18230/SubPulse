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

    @Test public void reusableClientsRespectHostPinAndServiceLifetime() throws Exception {
        String uri = "subpulse://192.168.1.2:49832/" + "a".repeat(64) + "/v2_" + "b".repeat(43);
        Pairing p = new Pairing(uri);
        OkHttpClient client = p.shortClient(false);
        assertSame(client, new Pairing(uri).shortClient(false));
        assertSame(client.dispatcher(), p.shortClient(true).dispatcher());
        assertSame(client.connectionPool(), p.shortClient(true).connectionPool());
        assertEquals(3000, client.connectTimeoutMillis());
        assertEquals(6000, p.shortClient(true).connectTimeoutMillis());
        assertNotSame(client.dispatcher(), p.client().dispatcher());
        assertNotSame(client, new Pairing(uri.replace("a".repeat(64), "c".repeat(64))).shortClient(false));
        assertNotSame(p.shortClient(false), new Pairing(uri.replace("1.2:", "1.3:")).shortClient(false));
    }

    @Test(timeout=15000) public void switchingHostsEvictsOnlyIdleConnections() throws Exception {
        String uri = "subpulse://192.168.1.2:49832/" + "a".repeat(64) + "/v2_" + "b".repeat(43);
        Pairing pair = new Pairing(uri);
        OkHttpClient old = pair.shortClient(false);
        ConnectionPool pool = old.connectionPool();
        // Use loopback HTTP to put a reusable idle connection and an unread response
        // in the same pool. No pairing token or actual LAN service is involved.
        ExecutorService worker = Executors.newSingleThreadExecutor();
        try (ServerSocket server = new ServerSocket(0, 2, InetAddress.getByName("127.0.0.1"))) {
            server.setSoTimeout(4000);
            Request request = new Request.Builder().url("http://127.0.0.1:" + server.getLocalPort()).build();
            Future<Response> first = worker.submit(() -> old.newCall(request).execute());
            try (Socket active = replyOnLoopback(server); Response response = first.get(4, TimeUnit.SECONDS)) {
                Future<Response> second = worker.submit(() -> pair.shortClient(true).newCall(request).execute());
                try (Socket idle = replyOnLoopback(server); Response done = second.get(4, TimeUnit.SECONDS)) {
                    assertEquals("ok", done.body().string());
                    assertEquals(1, pool.idleConnectionCount());
                    assertSame(old, pair.shortClient(false));
                    assertEquals(1, pool.idleConnectionCount());
                    new Pairing(uri.replace("1.2:", "1.3:")).shortClient(false);
                    assertEquals(0, pool.idleConnectionCount());
                    assertEquals(1, pool.connectionCount());
                    assertEquals("ok", response.body().string());
                }
            }
        } finally {
            worker.shutdownNow();
            pool.evictAll();
        }
    }

    private static Socket replyOnLoopback(ServerSocket server) throws IOException {
        Socket socket = server.accept();
        socket.setSoTimeout(4000);
        BufferedReader reader = new BufferedReader(new InputStreamReader(socket.getInputStream(), StandardCharsets.US_ASCII));
        String line;
        while ((line = reader.readLine()) != null && !line.isEmpty()) { /* consume headers */ }
        socket.getOutputStream().write("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".getBytes(StandardCharsets.US_ASCII));
        return socket;
    }

    @Test public void clipboardCountsCodePoints() {
        String limit = "🙂".repeat(16000);
        assertEquals(limit, ClipboardStore.syncText(limit, true));
        assertNull(ClipboardStore.syncText(limit + "a", true));
        assertEquals("🙂".repeat(15999) + "…", ClipboardStore.syncText(limit + "a", false));
        assertNull(ClipboardStore.syncText("e\u0301".repeat(8001), true));
    }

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
