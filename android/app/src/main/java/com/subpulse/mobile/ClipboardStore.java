package com.subpulse.mobile;

import android.content.Context;
import android.content.SharedPreferences;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.ArrayList;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONObject;

/** Keeps the latest 10 synced clipboard items across Mac and phone (metadata in prefs, PNGs in app filesDir/clips). */
final class ClipboardStore {
    static final int MAX_ITEMS = 10;
    static final int MAX_CLIP_TEXT = 16_000; // Unicode code points, including the ellipsis

    static String syncText(String text, boolean manual) {
        if (text.length() <= MAX_CLIP_TEXT || text.codePointCount(0, text.length()) <= MAX_CLIP_TEXT) return text;
        if (manual) return null;
        return text.substring(0, text.offsetByCodePoints(0, MAX_CLIP_TEXT - 1)) + "…";
    }

    private static final String PREFS = "clipboard_store";
    private static final String KEY_ITEMS = "items";
    private static final String KEY_LAST_ID = "last_id";
    private static final String KEY_LAST_PUSHED_SIG = "last_pushed_sig";

    static final class Item {
        final long id;
        final String kind; // "text" or "image"
        final String source; // "mac" or "phone"
        final String text;
        final String original;
        final boolean translated;
        final int bytes;
        final int width;
        final int height;
        final long ts;

        Item(long id, String kind, String text, String original, boolean translated,
             int bytes, int width, int height, long ts) {
            this(id, kind, "mac", text, original, translated, bytes, width, height, ts);
        }

        Item(long id, String kind, String source, String text, String original, boolean translated,
             int bytes, int width, int height, long ts) {
            this.id = id;
            this.kind = kind;
            this.source = ("phone".equals(source)) ? "phone" : "mac";
            this.text = text;
            this.original = original;
            this.translated = translated;
            this.bytes = bytes;
            this.width = width;
            this.height = height;
            this.ts = ts;
        }

        boolean isImage() { return "image".equals(kind); }
        boolean isFromPhone() { return "phone".equals(source); }
        String fileName() { return id + ".png"; }

        JSONObject toJson() {
            JSONObject obj = new JSONObject();
            try {
                obj.put("id", id);
                obj.put("kind", kind);
                obj.put("source", source);
                obj.put("text", text);
                if (!original.isEmpty()) obj.put("original", original);
                obj.put("translated", translated);
                obj.put("bytes", bytes);
                obj.put("width", width);
                obj.put("height", height);
                obj.put("ts", ts);
            } catch (Exception ignored) {}
            return obj;
        }

        static Item fromJson(JSONObject obj) {
            if (obj == null) return null;
            long id = obj.optLong("id", 0);
            String kind = obj.optString("kind", "");
            if (id <= 0 || (!"text".equals(kind) && !"image".equals(kind))) return null;
            return new Item(
                id,
                kind,
                obj.optString("source", "mac"),
                obj.optString("text", ""),
                obj.optString("original", ""),
                obj.optBoolean("translated", false),
                obj.optInt("bytes", 0),
                obj.optInt("width", 0),
                obj.optInt("height", 0),
                obj.optLong("ts", 0)
            );
        }
    }

    private final SharedPreferences prefs;
    private final File clipsDir;

    ClipboardStore(Context ctx) {
        this.prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        this.clipsDir = new File(ctx.getFilesDir(), "clips");
    }

    synchronized long lastId() {
        return prefs.getLong(KEY_LAST_ID, 0);
    }

    synchronized long nextPhoneClipId() {
        return Math.max(System.currentTimeMillis(), lastId() + 1);
    }

    synchronized String lastPushedSig() {
        return prefs.getString(KEY_LAST_PUSHED_SIG, "");
    }

    synchronized void setLastPushedSig(String sig) {
        prefs.edit().putString(KEY_LAST_PUSHED_SIG, sig == null ? "" : sig).apply();
    }

    static String sha256(String text) {
        return sha256(("t:" + text).getBytes(StandardCharsets.UTF_8));
    }

    static String sha256(byte[] data) {
        try {
            MessageDigest md = MessageDigest.getInstance("SHA-256");
            byte[] digest = md.digest(data);
            StringBuilder sb = new StringBuilder(digest.length * 2);
            for (byte b : digest) sb.append(String.format("%02x", b));
            return sb.toString();
        } catch (Exception e) {
            return String.valueOf(java.util.Arrays.hashCode(data));
        }
    }

    synchronized List<Item> list() {
        List<Item> out = new ArrayList<>();
        String raw = prefs.getString(KEY_ITEMS, "[]");
        try {
            JSONArray arr = new JSONArray(raw);
            for (int i = 0; i < arr.length(); i++) {
                Item item = Item.fromJson(arr.optJSONObject(i));
                if (item != null) out.add(item);
            }
        } catch (Exception ignored) {}
        return out;
    }

    synchronized String listRequest() {
        String epoch = prefs.getString("epoch", "");
        long since = prefs.getLong("revision", 0);
        return "{\"op\":\"list\",\"epoch\":" + JSONObject.quote(epoch) + ",\"since\":" + since + "}";
    }

    synchronized boolean mergeDelta(List<Item> items, long latest, String epoch, long revision) {
        if (epoch.isEmpty() || revision < 0) return false;
        if (epoch.equals(prefs.getString("epoch", "")) && revision <= prefs.getLong("revision", 0)) return false;
        java.util.Set<String> hidden = prefs.getStringSet("cleared", java.util.Collections.emptySet());
        List<Item> incoming = new ArrayList<>();
        for (Item item : items) {
            if (!hidden.contains(Long.toString(item.id))) incoming.add(item);
        }
        boolean changed = !incoming.isEmpty() && merge(incoming, latest);
        prefs.edit().putString("epoch", epoch).putLong("revision", revision).apply();
        return changed;
    }

    /** Merges incoming items, deduplicates by id, sorts newest-first, and keeps newest 10. */
    synchronized boolean merge(List<Item> incoming, long latestId) {
        List<Item> existing = list();
        List<Item> updated = new ArrayList<>();

        for (Item next : incoming) {
            if (next == null || containsId(updated, next.id)) continue;
            updated.add(next);
        }
        for (Item old : existing) {
            if (containsId(updated, old.id)) continue;
            updated.add(old);
        }
        updated.sort((a, b) -> Long.compare(b.id, a.id));
        while (updated.size() > MAX_ITEMS) {
            Item dropped = updated.remove(updated.size() - 1);
            deleteImageFile(dropped);
        }
        boolean changed = updated.size() != existing.size();
        if (!changed) {
            for (int i = 0; i < updated.size(); i++) {
                if (updated.get(i).id != existing.get(i).id
                    || updated.get(i).translated != existing.get(i).translated
                    || !updated.get(i).text.equals(existing.get(i).text)) {
                    changed = true;
                    break;
                }
            }
        }
        if (changed) {
            JSONArray arr = new JSONArray();
            for (Item it : updated) arr.put(it.toJson());
            prefs.edit().putString(KEY_ITEMS, arr.toString()).apply();
        }
        long prevLast = prefs.getLong(KEY_LAST_ID, 0);
        if (latestId > prevLast) {
            prefs.edit().putLong(KEY_LAST_ID, latestId).apply();
        }
        return changed;
    }

    synchronized void clear() {
        // A late translation can update a cleared item without changing its id.
        java.util.Set<String> hidden = new java.util.HashSet<>(
            prefs.getStringSet("cleared", java.util.Collections.emptySet()));
        for (Item item : list()) {
            hidden.add(Long.toString(item.id));
            deleteImageFile(item);
        }
        while (hidden.size() > 2 * MAX_ITEMS) {
            hidden.remove(java.util.Collections.min(hidden, (a,b) -> Long.compare(Long.parseLong(a), Long.parseLong(b))));
        }
        File[] files = clipsDir.listFiles();
        if (files != null) {
            for (File f : files) f.delete();
        }
        prefs.edit().putString(KEY_ITEMS, "[]").putStringSet("cleared", hidden).apply();
    }

    File imageFile(Item item) {
        return new File(clipsDir, item.fileName());
    }

    boolean hasImageFile(Item item) {
        File f = imageFile(item);
        return f.isFile() && f.length() > 0;
    }

    File saveImageBytes(long id, byte[] data) {
        if (!clipsDir.exists()) clipsDir.mkdirs();
        File target = new File(clipsDir, id + ".png");
        File tmp = new File(clipsDir, id + ".tmp");
        try (FileOutputStream out = new FileOutputStream(tmp)) {
            out.write(data);
            out.flush();
        } catch (Exception e) {
            tmp.delete();
            return null;
        }
        if (!tmp.renameTo(target)) {
            tmp.delete();
            return null;
        }
        return target;
    }

    private void deleteImageFile(Item item) {
        if (item.isImage()) {
            File f = imageFile(item);
            if (f.exists()) f.delete();
        }
    }

    private static boolean containsId(List<Item> list, long id) {
        for (Item item : list) if (item.id == id) return true;
        return false;
    }
}
