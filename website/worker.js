// SubPulse site worker: serves the single page at / (English) and /zh-Hans/ (Simplified Chinese),
// rewriting <html lang>, <head> tags, visible text, and the latest GitHub Release version server-side.
// /download/mac and /download/android always redirect to the newest DMG/APK from GitHub Releases.
const SITE = "https://subpulse.geekicool.com";
const GH_REPO = "18230/SubPulse";
const GH_API_LATEST = `https://api.github.com/repos/${GH_REPO}/releases/latest`;
const GH_LATEST_PAGE = `https://github.com/${GH_REPO}/releases/latest`;
const RELEASE_CACHE_KEY = `${SITE}/__internal/gh-latest`;
const RELEASE_TTL_SEC = 300;
const MAC_TTL_MS = 48_000;
const SIGNAL_TTL_MS = 35_000;
const MAX_SDP_BYTES = 24_000;
let DICT = null, CODES = null;

function jsonResp(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
      "x-content-type-options": "nosniff",
    },
  });
}

function isHostOnlySdp(sdp) {
  if (typeof sdp !== "string" || sdp.length < 40 || sdp.length > MAX_SDP_BYTES) return false;
  if (/^a=candidate:.*\btyp\s+(relay|srflx|prflx)\b/im.test(sdp)) return false;
  return /^v=0\r?\n/.test(sdp) && /^m=application\s/m.test(sdp);
}

async function roomIdForIP(ip) {
  const bytes = new TextEncoder().encode(`${ip || "local"}:subpulse-lan-v1`);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest)).map((b) => b.toString(16).padStart(2, "0")).join("");
}

/**
 * Ephemeral LAN signaling room scoped strictly to SHA-256(public IP).
 * Only exchanges tiny host-only WebRTC SDP handshakes (TTL <= 35s).
 * Never stores plaintext IPs, audio, transcripts, or clipboard contents.
 */
export class LanRoom {
  constructor(state) {
    this.state = state;
    this.macs = new Map();     // macId -> { seenAt }
    this.offers = new Map();   // reqId -> { macId, deviceId, deviceName, offerSdp, createdAt, sentAt }
    this.waiters = new Map();
    this.answers = new Map();  // reqId -> { macId, answerSdp, createdAt }
  }

  prune(now = Date.now()) {
    for (const [id, m] of this.macs) {
      if (now - m.seenAt > MAC_TTL_MS) this.macs.delete(id);
    }
    for (const [id, o] of this.offers) {
      if (now - o.createdAt > SIGNAL_TTL_MS) this.offers.delete(id);
    }
    for (const [id, a] of this.answers) {
      if (now - a.createdAt > SIGNAL_TTL_MS) this.answers.delete(id);
    }
  }

  async fetch(req) {
    const url = new URL(req.url);
    const p = url.pathname;
    const now = Date.now();
    this.prune(now);

    if (p === "/api/rtc/mac/heartbeat" && req.method === "POST") {
      let body;
      try { body = await req.json(); } catch { return jsonResp({ error: "bad_json" }, 400); }
      const macId = typeof body.macId === "string" && /^[a-f0-9]{16,64}$/.test(body.macId) ? body.macId : "";
      if (!macId) return jsonResp({ error: "bad_mac_id" }, 400);
      this.macs.set(macId, { seenAt: now });

      if (Array.isArray(body.answers)) {
        for (const a of body.answers.slice(0, 8)) {
          if (!a || typeof a.reqId !== "string" || !/^[a-f0-9]{16,40}$/.test(a.reqId)) continue;
          if (!isHostOnlySdp(a.answerSdp)) continue;
          // Only acknowledge the matching offer. A retried heartbeat is idempotent.
          if (this.offers.get(a.reqId)?.macId !== macId) continue;
          this.answers.set(a.reqId, { macId, answerSdp: a.answerSdp, createdAt: now });
          this.offers.delete(a.reqId);
        }
      }

      // A lost HTTP response must not consume an offer. Retry after the ICE gathering window.
      const collect = () => {
        const pending = [];
        const at = Date.now();
        this.prune(at);
        for (const [reqId, o] of this.offers) {
          if (o.macId !== macId || (o.sentAt && at - o.sentAt < 4000)) continue;
          o.sentAt = at;
          pending.push({ reqId, deviceId: o.deviceId, deviceName: o.deviceName, manual: o.manual, offerSdp: o.offerSdp });
        }
        return pending;
      };
      let pending = collect();
      const outstanding = [...this.offers.values()].some(o => o.macId === macId);
      const wait = Math.min(outstanding ? 4000 : 20000, Number(body.waitMs) || 0);
      if (wait > 0 && !pending.length && !body.answers?.length) {
        this.waiters.get(macId)?.();
        await new Promise(resolve => {
          const wake = () => {
            clearTimeout(timer);
            if (this.waiters.get(macId) === wake) this.waiters.delete(macId);
            resolve();
          };
          const timer = setTimeout(wake, wait);
          this.waiters.set(macId, wake);
        });
        pending = collect();
      }
      return jsonResp({ ok: true, adaptive: true, longPoll: true, offers: pending });
    }

    if (p === "/api/rtc/mac/offline" && req.method === "POST") {
      let body;
      try { body = await req.json(); } catch { return jsonResp({ ok: true }); }
      if (typeof body.macId === "string") {
        this.waiters.get(body.macId)?.();
        this.macs.delete(body.macId);
        for (const [reqId, o] of this.offers) { if (o.macId === body.macId) this.offers.delete(reqId); }
        for (const [reqId, a] of this.answers) { if (a.macId === body.macId) this.answers.delete(reqId); }
      }
      return jsonResp({ ok: true });
    }

    if (p === "/api/rtc/peers" && req.method === "GET") {
      const peers = [];
      // Older clients still send their host name. Never publish it in a shared IP room.
      for (const macId of this.macs.keys()) peers.push({ macId, name: "Mac · " + macId.slice(0,6).toUpperCase() });
      return jsonResp({ peers });
    }

    if (p === "/api/rtc/connect" && req.method === "POST") {
      let body;
      try { body = await req.json(); } catch { return jsonResp({ error: "bad_json" }, 400); }
      const macId = typeof body.macId === "string" && /^[a-f0-9]{16,64}$/.test(body.macId) ? body.macId : "";
      const reqId = typeof body.reqId === "string" && /^[a-f0-9]{16,40}$/.test(body.reqId) ? body.reqId : "";
      const deviceId = typeof body.deviceId === "string" && /^[a-f0-9]{64}$/.test(body.deviceId) ? body.deviceId : "";
      const deviceName = typeof body.deviceName === "string" ? body.deviceName.trim().slice(0, 48) : "iPhone 网页端";
      if (!macId || !reqId || !deviceId) return jsonResp({ error: "bad_params" }, 400);
      if (!this.macs.has(macId)) return jsonResp({ error: "mac_offline" }, 404);
      if (!isHostOnlySdp(body.offerSdp)) return jsonResp({ error: "host_candidates_only" }, 400);
      const existing = this.offers.get(reqId) || this.answers.get(reqId);
      if (existing) return existing.macId === macId ? jsonResp({ok:true}) : jsonResp({error:"conflict"},409);
      if (this.offers.size >= 32) return jsonResp({ error: "busy" }, 429);
      this.offers.set(reqId, { macId, deviceId, deviceName: deviceName || "iPhone 网页端", manual: body.manual === true, offerSdp: body.offerSdp, createdAt: now, sentAt: 0 });
      this.waiters.get(macId)?.();
      return jsonResp({ ok: true });
    }

    if (p === "/api/rtc/answer" && req.method === "GET") {
      const reqId = url.searchParams.get("reqId") || "";
      const macId = url.searchParams.get("macId") || "";
      if (!/^[a-f0-9]{16,40}$/.test(reqId) || !/^[a-f0-9]{16,64}$/.test(macId)) {
        return jsonResp({ error: "bad_params" }, 400);
      }
      const a = this.answers.get(reqId);
      if (a && a.macId === macId) {
        // Keep until TTL so the browser can retry after a dropped response.
        return jsonResp({ ready: true, answerSdp: a.answerSdp });
      }
      if (this.offers.has(reqId)) return jsonResp({ ready: false });
      return jsonResp({ ready: false, expired: true }, 404);
    }

    return jsonResp({ error: "not_found" }, 404);
  }
}

async function getLatestRelease(ctx) {
  let cache = null;
  try {
    cache = caches.default;
    const hit = await cache.match(RELEASE_CACHE_KEY);
    if (hit) return await hit.json();
  } catch {}
  try {
    const res = await fetch(GH_API_LATEST, {
      headers: {
        "accept": "application/vnd.github+json",
        "user-agent": "subpulse-site-worker",
      },
    });
    if (!res.ok) return null;
    const data = await res.json();
    const assets = Array.isArray(data.assets) ? data.assets : [];
    const dmg = assets.find((a) => typeof a.name === "string" && a.name.toLowerCase().endsWith(".dmg"))?.browser_download_url || null;
    const apk = assets.find((a) => typeof a.name === "string" && a.name.toLowerCase().endsWith(".apk"))?.browser_download_url || null;
    const tag = typeof data.tag_name === "string" && /^v?\d+\.\d+\.\d+/.test(data.tag_name) ? data.tag_name : null;
    if (!tag && !dmg && !apk) return null;
    const info = {
      tag: tag ? (tag.startsWith("v") ? tag : `v${tag}`) : null,
      version: tag ? tag.replace(/^v/, "") : null,
      dmg,
      apk,
    };
    if (cache) {
      const p = cache.put(
        RELEASE_CACHE_KEY,
        new Response(JSON.stringify(info), {
          headers: {
            "content-type": "application/json",
            "cache-control": `public, max-age=${RELEASE_TTL_SEC}`,
          },
        })
      ).catch(() => {});
      if (ctx && typeof ctx.waitUntil === "function") ctx.waitUntil(p);
    }
    return info;
  } catch {
    return null;
  }
}

function patchEyebrow(text, tag) {
  if (!tag || typeof text !== "string") return text;
  return text.replace(/^v\d+\.\d+\.\d+/, tag);
}

function patchedDict(release) {
  if (!release?.tag) return DICT;
  const out = {};
  for (const c of CODES) {
    out[c] = { ...DICT[c], "hero.eyebrow": patchEyebrow(DICT[c]["hero.eyebrow"], release.tag) };
  }
  return out;
}

async function loadIndex(env, req) {
  const r = await env.ASSETS.fetch(new Request(new URL("/index.html", req.url)));
  const html = await r.text();
  if (!DICT) {
    const m = html.match(/<script type="application\/json" id="i18n">([\s\S]*?)<\/script>/);
    DICT = JSON.parse(m[1].replace(/<\\\//g, "</"));
    CODES = Object.keys(DICT);
  }
  return html;
}

const pageUrl = (c) => SITE + (c === "en" ? "/" : `/${c}/`);

function htmlHeaders(lang) {
  return {
    "content-type": "text/html; charset=utf-8",
    "content-language": lang,
    "cache-control": "public, max-age=300, s-maxage=300",
    "x-content-type-options": "nosniff",
    "referrer-policy": "strict-origin-when-cross-origin",
  };
}

function localize(html, lang, release) {
  const dict = patchedDict(release);
  const t = (k) => dict[lang][k] ?? dict.en[k] ?? "";
  let rw = new HTMLRewriter()
    .on("html", { element(e) { e.setAttribute("lang", lang); } })
    .on("title", { element(e) { e.setInnerContent(t("meta.title")); } })
    .on("meta[data-i18n-head]", { element(e) { e.setAttribute("content", t(e.getAttribute("data-i18n-head"))); } })
    .on("[data-i18n]", { element(e) { e.setInnerContent(t(e.getAttribute("data-i18n"))); } })
    .on("[data-i18n-aria]", { element(e) { e.setAttribute("aria-label", t(e.getAttribute("data-i18n-aria"))); } })
    .on('link[rel="canonical"]', { element(e) { e.setAttribute("href", pageUrl(lang)); } })
    .on('meta[property="og:url"]', { element(e) { e.setAttribute("content", pageUrl(lang)); } })
    .on('meta[property="og:locale"]', { element(e) { e.setAttribute("content", lang.replace("-", "_")); } });
  if (release?.tag) {
    const serialized = JSON.stringify(dict).replace(/<\//g, "<\\/");
    rw = rw.on("script#i18n", { element(e) { e.setInnerContent(serialized, { html: true }); } });
    if (release.version) {
      let ld = "";
      rw = rw.on('script[type="application/ld+json"]', {
        text(chunk) {
          ld += chunk.text;
          if (chunk.lastInTextNode) {
            chunk.replace(ld.replace(/"softwareVersion":"[^"]+"/, `"softwareVersion":"${release.version}"`));
            ld = "";
          } else {
            chunk.remove();
          }
        },
      });
    }
  }
  return rw.transform(new Response(html, { headers: htmlHeaders(lang) }));
}

export default {
  async fetch(req, env, ctx) {
    const url = new URL(req.url);
    const p = url.pathname;

    if (url.hostname.startsWith("www.")) { url.hostname = url.hostname.slice(4); return Response.redirect(url.toString(), 301); }

    if (p.startsWith("/api/rtc/")) {
      const ip = req.headers.get("CF-Connecting-IP") || "local";
      const roomName = await roomIdForIP(ip);
      const stub = env.LAN_ROOMS.get(env.LAN_ROOMS.idFromName(roomName));
      return stub.fetch(req);
    }

    if (p === "/m") return Response.redirect(`${SITE}/m/`, 301);
    if (p === "/m/" || p === "/m/index.html") {
      const r = await env.ASSETS.fetch(new Request(new URL("/m/index.html", req.url)));
      const h = new Headers(r.headers);
      h.set("content-type", "text/html; charset=utf-8");
      h.set("cache-control", "public, max-age=60, s-maxage=300");
      h.set("x-content-type-options", "nosniff");
      h.set("referrer-policy", "strict-origin-when-cross-origin");
      h.set("Content-Security-Policy", "default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' blob: data:; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'");
      return new Response(r.body, { status: r.status, headers: h });
    }

    if (p === "/download/mac" || p === "/download/mac/") {
      const release = await getLatestRelease(ctx);
      return new Response(null, {
        status: 302,
        headers: {
          location: release?.dmg || GH_LATEST_PAGE,
          "cache-control": "public, max-age=60, s-maxage=300",
        },
      });
    }
    if (p === "/download/android" || p === "/download/android/") {
      const release = await getLatestRelease(ctx);
      return new Response(null, {
        status: 302,
        headers: {
          location: release?.apk || GH_LATEST_PAGE,
          "cache-control": "public, max-age=60, s-maxage=300",
        },
      });
    }

    if (p === "/robots.txt") {
      return new Response(`User-agent: *\nAllow: /\n\nSitemap: ${SITE}/sitemap.xml\n`, { headers: { "content-type": "text/plain" } });
    }
    if (p === "/sitemap.xml") {
      await loadIndex(env, req);
      const alts = CODES.map((c) => `<xhtml:link rel="alternate" hreflang="${c}" href="${pageUrl(c)}"/>`).join("") +
        `<xhtml:link rel="alternate" hreflang="x-default" href="${SITE}/"/>`;
      const urls = CODES.map((c) => `<url><loc>${pageUrl(c)}</loc>${alts}<changefreq>weekly</changefreq><priority>${c === "en" ? "1.0" : "0.8"}</priority></url>`).join("");
      return new Response(`<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">${urls}</urlset>`,
        { headers: { "content-type": "application/xml; charset=utf-8" } });
    }

    if (p === "/" || p === "/index.html") {
      const [html, release] = await Promise.all([loadIndex(env, req), getLatestRelease(ctx)]);
      return localize(html, "en", release);
    }

    const seg = p.split("/")[1] || "";
    if (/^[a-zA-Z-]{2,7}$/.test(seg)) {
      const html = await loadIndex(env, req);
      const lang = CODES.find((c) => c.toLowerCase() === seg.toLowerCase());
      if (lang) {
        if (lang === "en") return Response.redirect(SITE + "/", 301);
        if (p !== `/${lang}/`) return Response.redirect(`${SITE}/${lang}/`, 301);
        return localize(html, lang, await getLatestRelease(ctx));
      }
    }

    const res = await env.ASSETS.fetch(req);
    if (res.status === 404) return Response.redirect(SITE + "/", 302);
    if (p.startsWith("/assets/")) {
      const h = new Headers(res.headers); h.set("cache-control", "public, max-age=604800");
      return new Response(res.body, { status: res.status, headers: h });
    }
    return res;
  },
};
