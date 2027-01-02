package com.subpulse.mobile;

import android.content.SharedPreferences;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.security.*;
import java.security.cert.CertificateException;
import java.security.cert.X509Certificate;
import java.util.*;
import java.util.concurrent.TimeUnit;
import javax.net.ssl.*;
import okhttp3.*;
import org.json.JSONObject;

final class Pairing {
    static final int PORT = 49832;
    static final int DISCOVERY_PORT = 49833;
    private static final String DISCOVERY_MAGIC = "SUBPULSE_DISCOVER_V1";
    private static final String PRIVATE_HOST_RE = "(10\\.|192\\.168\\.|172\\.(1[6-9]|2[0-9]|3[01])\\.)[0-9.]+";

    final String host, token, pin;
    final HostPlatform platform;

    Pairing(String value) {
        this(value, HostPlatform.UNKNOWN);
    }

    private Pairing(String value, HostPlatform platform) {
        this.platform = platform;
        URI uri = URI.create(value);
        host = uri.getHost();
        if (!"subpulse".equals(uri.getScheme()) || host == null || uri.getPort() != PORT ||
            !isValidPrivateHost(host) ||
            !uri.getPath().matches("/[a-f0-9]{64}/v2_[a-zA-Z0-9_-]{43}")) throw new IllegalArgumentException();
        String[] fields = uri.getPath().split("/");
        pin = fields[1];
        token = fields[2];
    }

    static Pairing saved(SharedPreferences prefs) {
        return new Pairing(prefs.getString("pair", ""), HostPlatform.saved(prefs));
    }

    void save(SharedPreferences prefs) {
        prefs.edit().putString("pair", toUri()).putString("host", host)
            .putString("platform", platform.id).apply();
    }

    Pairing confirmedBy(JSONObject reply) {
        // Prefer the pinned TLS reply. Older hosts may only advertise a platform during discovery.
        if (!reply.has("platform")) return this;
        HostPlatform actual = HostPlatform.parse(reply.optString("platform"));
        return actual == platform ? this : new Pairing(toUri(), actual);
    }

    static boolean isValidPrivateHost(String candidate) {
        if (candidate == null || !candidate.matches(PRIVATE_HOST_RE)) return false;
        String[] parts = candidate.split("\\.");
        if (parts.length != 4) return false;
        for (String p : parts) {
            int n = Integer.parseInt(p);
            if (n < 0 || n > 255) return false;
        }
        return true;
    }

    static String savedPin(SharedPreferences prefs) {
        // Keep the pinned certificate across the upgrade, discard the old shared credential.
        try {
            String path = URI.create(prefs.getString("pair", "")).getPath();
            String pin = path.split("/")[1];
            if (pin.matches("[a-f0-9]{64}")) return pin;
        } catch (RuntimeException ignored) {}
        return "";
    }

    private static synchronized String credential(SharedPreferences prefs, String pin) {
        String key = "device_" + pin;
        String saved = prefs.getString(key, "");
        if (saved.matches("v2_[a-zA-Z0-9_-]{43}")) return saved;
        byte[] random = new byte[32];
        new SecureRandom().nextBytes(random);
        String value = "v2_" + Base64.getUrlEncoder().withoutPadding().encodeToString(random);
        if (!prefs.edit().putString(key, value).commit()) throw new IllegalStateException();
        return value;
    }

    String code() {
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256").digest((pin + token).getBytes(StandardCharsets.US_ASCII));
            return String.format(Locale.US, "%02X%02X%02X%02X", digest[0], digest[1], digest[2], digest[3]);
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    static Pairing fromDiscoveryJson(String raw, SharedPreferences prefs, String requiredPin) {
        try {
            JSONObject obj = new JSONObject(raw);
            if (!"subpulse".equals(obj.optString("app"))) return null;
            String host = obj.optString("host");
            int port = obj.optInt("port", PORT);
            String pin = obj.optString("pin").toLowerCase(Locale.US);
            if (obj.optInt("version") != 2 || obj.has("token") || port != PORT || !isValidPrivateHost(host)
                || !pin.matches("[a-f0-9]{64}") || (!requiredPin.isEmpty() && !requiredPin.equals(pin))) return null;
            return new Pairing("subpulse://" + host + ":" + PORT + "/" + pin + "/" + credential(prefs, pin),
                HostPlatform.parse(obj.optString("platform")));
        } catch (Exception e) {
            return null;
        }
    }

    String toUri() {
        return "subpulse://" + host + ":" + PORT + "/" + pin + "/" + token;
    }

    /** Zero-config LAN discovery: tries cached host unicast plus subnet/global broadcasts. */
    static Pairing discover(SharedPreferences prefs, int timeoutMs, boolean manual) {
        String lastHost = prefs.getString("host", "");
        String requiredPin = manual ? "" : savedPin(prefs);
        byte[] probe = DISCOVERY_MAGIC.getBytes(StandardCharsets.US_ASCII);
        try (DatagramSocket socket = new DatagramSocket()) {
            socket.setBroadcast(true);
            Set<InetAddress> targets = new LinkedHashSet<>();
            if (isValidPrivateHost(lastHost)) {
                try { targets.add(InetAddress.getByName(lastHost)); } catch (Exception ignored) {}
            }
            targets.add(InetAddress.getByName("255.255.255.255"));
            try {
                Enumeration<NetworkInterface> ifaces = NetworkInterface.getNetworkInterfaces();
                while (ifaces != null && ifaces.hasMoreElements()) {
                    NetworkInterface iface = ifaces.nextElement();
                    if (!iface.isUp() || iface.isLoopback()) continue;
                    for (InterfaceAddress ia : iface.getInterfaceAddresses()) {
                        InetAddress bcast = ia.getBroadcast();
                        if (bcast instanceof Inet4Address) targets.add(bcast);
                    }
                }
            } catch (Exception ignored) {}
            for (InetAddress target : targets) {
                try {
                    socket.send(new DatagramPacket(probe, probe.length, target, DISCOVERY_PORT));
                } catch (Exception ignored) {}
            }
            long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs);
            byte[] buf = new byte[1024];
            while (System.nanoTime() < deadline) {
                int remaining = (int) Math.max(100, TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime()));
                socket.setSoTimeout(remaining);
                DatagramPacket packet = new DatagramPacket(buf, buf.length);
                try {
                    socket.receive(packet);
                } catch (SocketTimeoutException e) {
                    break;
                }
                String raw = new String(packet.getData(), packet.getOffset(), packet.getLength(), StandardCharsets.UTF_8);
                Pairing discovered = fromDiscoveryJson(raw, prefs, requiredPin);
                if (discovered != null && discovered.host.equals(packet.getAddress().getHostAddress())) return discovered;
            }
        } catch (Exception ignored) {}
        return null;
    }

    // Pin the TLS session to the discovered computer's SHA-256 certificate fingerprint.
    private static boolean matches(String pin, X509Certificate certificate) {
        try {
            certificate.checkValidity();
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(certificate.getEncoded());
            StringBuilder hex = new StringBuilder();
            for (byte b : hash) hex.append(String.format(Locale.US, "%02x", b & 255));
            return pin.equals(hex.toString());
        } catch (Exception e) { return false; }
    }

    OkHttpClient client() throws GeneralSecurityException {
        // CaptionService owns its dispatcher and cancels it when recording stops.
        return buildClient(host, pin, 5);
    }

    // Only retain the most recent TLS identity. Tokens are sent per socket, never cached.
    private static String cachedHost, cachedPin;
    private static OkHttpClient controlClient, imageClient;

    OkHttpClient shortClient(boolean image) throws GeneralSecurityException {
        OkHttpClient previous = null;
        OkHttpClient selected;
        synchronized (Pairing.class) {
            if (!host.equals(cachedHost) || !pin.equals(cachedPin)) {
                OkHttpClient next = buildClient(host, pin, 3);
                previous = controlClient;
                imageClient = next.newBuilder().connectTimeout(6, TimeUnit.SECONDS).build();
                controlClient = next;
                cachedHost = host;
                cachedPin = pin;
            }
            selected = image ? imageClient : controlClient;
        }
        // Both timeout variants shared this pool. Leave active sockets and the dispatcher alone.
        if (previous != null) previous.connectionPool().evictAll();
        return selected;
    }

    private static OkHttpClient buildClient(String host, String pin, int connectTimeoutSec) throws GeneralSecurityException {
        X509TrustManager trust = new X509TrustManager() {
            public void checkClientTrusted(X509Certificate[] chain, String auth) throws CertificateException {
                throw new CertificateException();
            }
            public void checkServerTrusted(X509Certificate[] chain, String auth) throws CertificateException {
                if (chain == null || chain.length != 1 || !matches(pin, chain[0])) throw new CertificateException("Unpaired host");
            }
            public X509Certificate[] getAcceptedIssuers() { return new X509Certificate[0]; }
        };
        SSLContext context = SSLContext.getInstance("TLS");
        context.init(null, new TrustManager[]{trust}, null);
        return new OkHttpClient.Builder().sslSocketFactory(context.getSocketFactory(), trust)
            .hostnameVerifier((hostname, session) -> {
                try { return host.equals(hostname) && matches(pin, (X509Certificate)session.getPeerCertificates()[0]); }
                catch (Exception e) { return false; }
            }).proxy(java.net.Proxy.NO_PROXY).followRedirects(false)
            .connectTimeout(connectTimeoutSec, TimeUnit.SECONDS).readTimeout(5, TimeUnit.SECONDS)
            .pingInterval(3, TimeUnit.SECONDS).build();
    }

    WebSocket connect(OkHttpClient client, String path, WebSocketListener listener) {
        return connect(client, path, listener, false);
    }

    WebSocket connect(OkHttpClient client, String path, WebSocketListener listener, boolean manual) {
        String endpoint = "https://" + host + ":" + PORT + "/" + path;
        return client.newWebSocket(new Request.Builder().url(endpoint)
            .header("X-Device", android.os.Build.MODEL.replaceAll("[^a-zA-Z0-9_. -]", ""))
            .header("X-Request", manual ? "1" : "0").build(), listener);
    }
}
