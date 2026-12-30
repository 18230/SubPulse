package com.subpulse.mobile;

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
    Pairing(String value) {
        URI uri = URI.create(value);
        host = uri.getHost();
        if (!"subpulse".equals(uri.getScheme()) || host == null || uri.getPort() != PORT ||
            !isValidPrivateHost(host) ||
            !uri.getPath().matches("/[a-f0-9]{64}/[a-zA-Z0-9_-]{43}")) throw new IllegalArgumentException();
        String[] fields = uri.getPath().split("/");
        pin = fields[1];
        token = fields[2];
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

    static Pairing fromDiscoveryJson(String raw) {
        try {
            JSONObject obj = new JSONObject(raw);
            if (!"subpulse".equals(obj.optString("app"))) return null;
            String host = obj.optString("host");
            int port = obj.optInt("port", PORT);
            String pin = obj.optString("pin");
            String token = obj.optString("token");
            if (port != PORT || !isValidPrivateHost(host) || pin.isEmpty() || token.isEmpty()) return null;
            return new Pairing("subpulse://" + host + ":" + PORT + "/" + pin.toLowerCase(Locale.US) + "/" + token);
        } catch (Exception e) {
            return null;
        }
    }

    Pairing withHost(String newHost) {
        String trimmed = newHost == null ? "" : newHost.trim();
        if (!isValidPrivateHost(trimmed)) throw new IllegalArgumentException("无效的局域网 IP");
        return new Pairing("subpulse://" + trimmed + ":" + PORT + "/" + pin + "/" + token);
    }

    String toUri() {
        return "subpulse://" + host + ":" + PORT + "/" + pin + "/" + token;
    }

    /** Zero-config LAN discovery: tries cached host unicast plus subnet/global broadcasts. */
    static Pairing discover(String lastHost, int timeoutMs) {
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
                Pairing discovered = fromDiscoveryJson(raw);
                if (discovered != null) return discovered;
            }
        } catch (Exception ignored) {}
        return null;
    }

    // Pin the TLS session to the discovered Mac's SHA-256 certificate fingerprint.
    private boolean matches(X509Certificate certificate) {
        try {
            certificate.checkValidity();
            byte[] hash = MessageDigest.getInstance("SHA-256").digest(certificate.getEncoded());
            StringBuilder hex = new StringBuilder();
            for (byte b : hash) hex.append(String.format(Locale.US, "%02x", b & 255));
            return pin.equals(hex.toString());
        } catch (Exception e) { return false; }
    }

    OkHttpClient client() throws GeneralSecurityException {
        return client(5);
    }

    OkHttpClient client(int connectTimeoutSec) throws GeneralSecurityException {
        X509TrustManager trust = new X509TrustManager() {
            public void checkClientTrusted(X509Certificate[] chain, String auth) throws CertificateException {
                throw new CertificateException();
            }
            public void checkServerTrusted(X509Certificate[] chain, String auth) throws CertificateException {
                if (chain == null || chain.length != 1 || !matches(chain[0])) throw new CertificateException("Unpaired Mac");
            }
            public X509Certificate[] getAcceptedIssuers() { return new X509Certificate[0]; }
        };
        SSLContext context = SSLContext.getInstance("TLS");
        context.init(null, new TrustManager[]{trust}, null);
        return new OkHttpClient.Builder().sslSocketFactory(context.getSocketFactory(), trust)
            .hostnameVerifier((hostname, session) -> {
                try { return host.equals(hostname) && matches((X509Certificate)session.getPeerCertificates()[0]); }
                catch (Exception e) { return false; }
            }).proxy(java.net.Proxy.NO_PROXY).followRedirects(false)
            .connectTimeout(connectTimeoutSec, TimeUnit.SECONDS).readTimeout(5, TimeUnit.SECONDS)
            .pingInterval(3, TimeUnit.SECONDS).build();
    }

    WebSocket connect(OkHttpClient client, String path, WebSocketListener listener) {
        String endpoint = "https://" + host + ":" + PORT + "/" + path;
        return client.newWebSocket(new Request.Builder().url(endpoint).build(), listener);
    }
}
