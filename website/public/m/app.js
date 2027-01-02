(() => {
  "use strict";

  const $ = (id) => document.getElementById(id);
  const SAMPLE_RATE = 16000;
  const MAX_CLIP_TEXT = 16000; // Unicode code points
  const DISCONNECT_GRACE_MS = 5000;
  const CHUNK_BYTES = 32000;
  const MAX_PCM_BYTES = 5 * 60 * SAMPLE_RATE * 2;
  const STORE_DEVICE = "sp-web-device-id";
  const STORE_CLIPS = "sp-web-clips";
  const STORE_TAB = "sp-web-tab";

  // Elements
  const tabInput = $("tabInput");
  const tabClip = $("tabClip");
  const zoneInput = $("zoneInput");
  const zoneClip = $("zoneClip");
  const connCard = $("connCard");
  const connHost = $("connHost");
  const connDot = $("connDot");
  const connState = $("connState");
  const pulseBars = $("pulseBars");
  const pulseSpans = Array.from(pulseBars.querySelectorAll("span"));
  const statusTitle = $("statusTitle");
  const statusDetail = $("statusDetail");
  const capsuleRow = $("capsuleRow");
  const clipPill = $("clipPill");
  const translatePill = $("translatePill");
  const holdStage = $("holdStage");
  const holdPill = $("holdPill");
  const micPuck = $("micPuck");
  const micRing = $("micRing");
  const puckEqSpans = Array.from($("puckEq").querySelectorAll("span"));
  const lockedControls = $("lockedControls");
  const holdHint = $("holdHint");
  const remoteKeys = $("remoteKeys");
  const clipMeta = $("clipMeta");
  const clipList = $("clipList");
  const pushSheet = $("pushSheet");
  const pushText = $("pushText");
  const pushImgInput = $("pushImgInput");
  const toastEl = $("toast");

  // Persistent random deviceId (64 lowercase hex)
  function getDeviceId() {
    try {
      const saved = localStorage.getItem(STORE_DEVICE);
      if (saved && /^[a-f0-9]{64}$/.test(saved)) return saved;
    } catch {}
    const bytes = new Uint8Array(32);
    crypto.getRandomValues(bytes);
    const id = Array.from(bytes).map((b) => b.toString(16).padStart(2, "0")).join("");
    try { localStorage.setItem(STORE_DEVICE, id); } catch {}
    return id;
  }

  function randomHex(n) {
    const bytes = new Uint8Array(n);
    crypto.getRandomValues(bytes);
    return Array.from(bytes).map((b) => b.toString(16).padStart(2, "0")).join("");
  }

  function detectDeviceName() {
    const ua = navigator.userAgent || "";
    if (/iPhone/i.test(ua)) return "iPhone 网页端";
    if (/iPad/i.test(ua)) return "iPad 网页端";
    if (/Android/i.test(ua)) return "Android 网页端";
    return "浏览器网页端";
  }

  const deviceId = getDeviceId();
  const deviceName = detectDeviceName();

  // State
  let currentTab = "input";
  try {
    if (localStorage.getItem(STORE_TAB) === "clip") currentTab = "clip";
  } catch {}
  let pc = null;
  let ctrl = null;
  let dict = null;
  let authState = "idle"; // idle | searching | connecting | pending | trusted | denied | paused | offline | no_lan
  let macName = "";
  let deviceCode = deviceId.slice(0, 8).toUpperCase();
  let allowInput = true;
  let targetLabel = "";
  let translateArmed = false;
  let attachClipArmed = false;
  let clipSnapshot = "";
  let clipPreviewKind = "";
  let clipPreviewText = "";
  let clipPreviewLoading = false;
  let clips = [], clipV2 = false, pendingPush, incoming, pingStart = 0, lastSync = 0, latency;
  const controlParts = new Map();
  const previews = new Map();
  const prefs = $("preferences"), retention = $("retention"), clearOnExit = $("clearOnExit");
  const readPref = key => { try { return localStorage.getItem(key); } catch { return null; } };
  retention.value = readPref("sp-retention") || "0";
  clearOnExit.checked = readPref("sp-clear") === "1";
  let pinnedClipId = -1;
  let toastTimer = null;
  let connectTimer = null, disconnectTimer = null;
  let reconnectDelay = 1500, currentMac = readPref("sp-mac") || "", recordingEpoch = 0;
  let retryAudio = null, retryTimer, transfer = 0;
  const retryRow = $("retryRow");

  function scheduleReconnect() {
    clearTimeout(connectTimer);
    if (document.hidden || !["offline","no_lan"].includes(authState)) return;
    connectTimer = setTimeout(() => connectLan(), reconnectDelay);
    reconnectDelay = Math.min(30000, reconnectDelay * 2);
  }

  function forgetAudio() {
    clearTimeout(retryTimer);
    retryAudio = null;
    retryRow.hidden = true;
  }

  function offerRetry() {
    if (!retryAudio) return;
    retryRow.hidden = false;
    clearTimeout(retryTimer);
    retryTimer = setTimeout(forgetAudio, 120000);
  }

  $("discardAudio").onclick = forgetAudio;
  $("retryAudio").onclick = () => {
    if (!retryAudio || finishing || gestureActive || handsFreeLocked) return;
    if (authState !== "trusted" || !allowInput || dict?.readyState !== "open" || retryAudio.mac !== currentMac)
      return toast("请先连接原来的电脑并允许输入");
    if (!confirm("请确认上一句尚未输入。只重发语音，不附带剪贴板或回车。")) return;
    try { dict.send("hold"); } catch { return toast("连接已断开"); }
    upload(retryAudio.pcm, false, false, retryAudio.translate);
  };

  let connectingInFlight = false;
  let heartbeatTimer = null;

  // Dictation state
  let audioCtx = null;
  let mediaStream = null;
  let processor = null;
  let sourceNode = null;
  let pcmChunks = [];
  let pcmByteCount = 0;
  let micLevel = 0;
  let smoothLevel = 0;
  let gestureActive = false;
  let gesturePointerId = null;
  let startX = 0, startY = 0, curX = 0, curY = 0, holdStartMs = 0;
  let action = "input"; // input | cancel | return | lock
  let handsFreeLocked = false;
  let finishing = false;
  let finishTimeout = null;
  let animFrame = null;
  let animStart = performance.now();
  let phase = "idle"; // idle | connecting | listening | speaking | processing | done | cancel
  let lastVoiceMs = 0;

  function toast(msg) {
    toastEl.textContent = msg;
    toastEl.classList.add("show");
    clearTimeout(toastTimer);
    toastTimer = setTimeout(() => toastEl.classList.remove("show"), 2200);
  }

  function historyKey(mac) { return STORE_CLIPS + ":" + mac; }

  function pruneHistory(all = false) {
    try {
      // Pre-isolation entries have no reliable Mac identity.
      localStorage.removeItem(STORE_CLIPS);
      for (const key of Object.keys(localStorage).filter(k => k.startsWith(STORE_CLIPS + ":"))) {
        let data;
        try { data = JSON.parse(localStorage.getItem(key)); } catch {}
        if (!data || all) { localStorage.removeItem(key); continue; }
        const expires = Math.min(data.until, data.saved + Number(retention.value) * 1000);
        if (!(expires > Date.now())) localStorage.removeItem(key);
      }
    } catch {}
  }

  function saveClips() {
    if (!currentMac) return;
    try {
      const saved = Date.now();
      if (!Number(retention.value) || !clips.length) localStorage.removeItem(historyKey(currentMac));
      else localStorage.setItem(historyKey(currentMac), JSON.stringify({
        saved, until: saved + Number(retention.value) * 1000, items: clips.slice(0,10)
      }));
    } catch { toast("浏览器无法保存历史"); }
  }

  function resetClips(remove) {
    clips = [];
    pinnedClipId = -1;
    lastSync = 0;
    if (remove) saveClips();
    renderClips();
  }

  function metrics() {
    $("metrics").textContent = authState === "trusted"
      ? ["WebRTC 直连", latency == null ? "测量中" : latency + " ms",
         lastSync ? "上次同步 " + formatTime(lastSync) : ""].filter(Boolean).join(" · ") : "";
  }
  function synced() { lastSync = Date.now() / 1000; metrics(); }

  function changePrivacy() {
    try {
      localStorage.setItem("sp-retention", retention.value);
      localStorage.setItem("sp-clear", clearOnExit.checked ? "1" : "0");
    } catch {}
    pruneHistory(clearOnExit.checked);
    if (!clearOnExit.checked && authState === "trusted") saveClips();
    if (authState !== "trusted" && (!Number(retention.value) || clearOnExit.checked)) resetClips(true);
  }
  retention.onchange = clearOnExit.onchange = changePrivacy;
  $("purge").onclick = () => { pruneHistory(true); resetClips(true); toast("本地记录已清除"); };
  $("closePrefs").onclick = () => prefs.close();
  $("manage").onclick = async () => {
    if (gestureActive || handsFreeLocked || finishing) return toast("请先结束录音");
    prefs.showModal();
    const list = $("macList");
    list.replaceChildren(new Option("正在查找…", ""));
    try {
      const {peers} = await (await signalFetch("/api/rtc/peers", { cache: "no-store" })).json();
      list.replaceChildren(...peers.map(({macId}) => {
        const selected = macId === currentMac;
        const alias = discoveryName(macId);
        const name = selected && authState === "trusted" && macName !== alias
          ? macName + " · " + macId.slice(0, 6).toUpperCase() : alias;
        return new Option(name, macId, false, selected);
      }));
      if (!peers.length) list.add(new Option("未发现电脑", ""));
    } catch { list.replaceChildren(new Option("无法查找电脑", "")); }
  };
  $("useMac").onclick = () => {
    const id = $("macList").value;
    if (!id || connectingInFlight || pendingPush) return toast("请等待连接或传输完成");
    prefs.close();
    closePC();
    if (id !== currentMac) forgetAudio();
    currentMac = id;
    connectLan(true);
  };
  pruneHistory(clearOnExit.checked);
  setInterval(() => {
    pruneHistory();
    if (authState !== "trusted" && clips.length && !readPref(historyKey(currentMac))) resetClips(false);
  }, 30000);
  window.addEventListener("pagehide", () => { if (clearOnExit.checked) resetClips(true); });

  function formatTime(ts) {
    const d = new Date((ts || Date.now() / 1000) * 1000);
    return `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
  }

  function switchTab(next) {
    currentTab = next;
    try { localStorage.setItem(STORE_TAB, next); } catch {}
    const isInput = next === "input";
    tabInput.classList.toggle("active", isInput);
    tabInput.setAttribute("aria-selected", String(isInput));
    tabClip.classList.toggle("active", !isInput);
    tabClip.setAttribute("aria-selected", String(!isInput));
    zoneInput.classList.toggle("active", isInput);
    zoneClip.classList.toggle("active", !isInput);
    if (!isInput && authState === "trusted") sendCtrl({ type: "clip_list" });
  }

  function setConnUI(nextState, hostText, label, dotClass) {
    authState = nextState;
    metrics();
    if (nextState === "trusted") reconnectDelay = 1500;
    if (nextState === "denied") { forgetAudio(); resetClips(true); }
    scheduleReconnect();
    connHost.textContent = hostText;
    connState.textContent = label;
    connDot.className = "conn-dot " + dotClass;
    const ready = nextState === "trusted" && allowInput;
    micPuck.classList.toggle("disabled", !ready && !gestureActive);
    remoteKeys.classList.toggle("dim", !(nextState === "trusted" && allowInput) || gestureActive || handsFreeLocked || finishing);
    if (!gestureActive && !handsFreeLocked && !finishing) {
      if (nextState === "trusted") {
        pulseBars.className = "pulse-bars idle";
        if (phase === "idle") {
          statusTitle.textContent = allowInput ? "按住下方按钮说话" : "请在电脑端开启语音输入";
          statusDetail.textContent = allowInput ? "左滑取消 · 右滑回车 · 上滑锁定" : "Mac 设置 → 语音与手机";
        }
      } else if (nextState === "pending") {
        pulseBars.className = "pulse-bars offline";
        statusTitle.textContent = "等待电脑授权";
        statusDetail.textContent = `在 Mac「语音与手机」允许编号 ${deviceCode}`;
      } else if (nextState === "rtc_blocked") {
        pulseBars.className = "pulse-bars offline";
        statusTitle.textContent = "未检测到局域网直连通道";
        statusDetail.textContent = "请停用 WebRTC 防泄漏扩展，或换用 Safari 打开";
      } else if (nextState === "rtc_unsupported") {
        pulseBars.className = "pulse-bars offline";
        statusTitle.textContent = "当前浏览器不支持 WebRTC";
        statusDetail.textContent = "请使用 Safari 或新版 Chrome 打开";
      } else {
        pulseBars.className = "pulse-bars offline";
        statusTitle.textContent = "按住下方按钮说话";
        statusDetail.textContent = nextState === "no_lan" ? "请确保与 Mac 在同一 Wi-Fi" : "先连接同一局域网下的 Mac";
      }
    }
  }

  function updateCapsules() {
    clipPill.classList.toggle("armed", attachClipArmed);
    clipPill.setAttribute("aria-pressed", String(attachClipArmed));
    translatePill.classList.toggle("armed", translateArmed);
    translatePill.setAttribute("aria-pressed", String(translateArmed));
    const hideCaps = gestureActive || handsFreeLocked;
    capsuleRow.classList.toggle("hidden", hideCaps);
    clipPill.disabled = finishing || authState !== "trusted";
    translatePill.disabled = finishing || authState !== "trusted";
  }

  function sendCtrl(obj) {
    if (ctrl && ctrl.readyState === "open") {
      try { ctrl.send(JSON.stringify(obj)); return true; } catch {}
    }
    return false;
  }

  function closePC() {
    clearTimeout(disconnectTimer);
    disconnectTimer = null;
    if (pc) pc.onconnectionstatechange = null;
    latency = null;
    clipV2 = false;
    controlParts.clear();
    attachClipArmed = clipPreviewLoading = false;
    clipSnapshot = "";
    if (pendingPush) finishPush(false, "连接中断，请检查电脑后再试");
    clearTimeout(incoming?.timer);
    incoming = null;
    $("clipProgress").textContent = "";
    pushSheet.classList.remove("open");
    pushText.value = "";
    pickerChannel = null;
    resetClips(clearOnExit.checked);
    clearInterval(heartbeatTimer);
    heartbeatTimer = null;
    if (gestureActive || handsFreeLocked) {
      if (pcmByteCount >= 6400) retryAudio = {pcm: concatPcm(), mac: currentMac, translate: translateArmed};
      cancelDictation("连接中断");
    }
    if (finishing) {
      ++transfer;
      clearTimeout(finishTimeout);
      finishing = false;
      applyHoldVisual();
    }
    if (retryAudio && retryRow.hidden) offerRetry();
    if (dict) { try { dict.close(); } catch {} dict = null; }
    if (ctrl) { try { ctrl.close(); } catch {} ctrl = null; }
    if (pc) { try { pc.close(); } catch {} pc = null; }
  }

  function hasHostCandidate(sdp) {
    return /^a=candidate:.*\btyp\s+host\b/im.test(sdp || "");
  }

  function stripNonHostCandidates(sdp) {
    return (sdp || "").split(/\r?\n/).filter((line) => {
      if (!line.startsWith("a=candidate:")) return true;
      return /\btyp\s+host\b/i.test(line);
    }).join("\r\n");
  }

  async function waitIceComplete(peer, timeoutMs = 2500) {
    if (peer.iceGatheringState === "complete") return;
    await new Promise((resolve) => {
      const done = () => {
        clearTimeout(t);
        peer.removeEventListener("icegatheringstatechange", onChange);
        resolve();
      };
      const onChange = () => {
        if (peer.iceGatheringState === "complete") done();
      };
      const t = setTimeout(done, timeoutMs);
      peer.addEventListener("icegatheringstatechange", onChange);
    });
  }

  async function signalFetch(url, options) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), 8000);
    try {
      return await fetch(url, { ...options, signal: controller.signal });
    } finally {
      clearTimeout(timer);
    }
  }

  function discoveryName(id) {
    return "Mac · " + id.slice(0, 6).toUpperCase();
  }

  function monitorConnection(peer, lost) {
    peer.onconnectionstatechange = () => {
      if (pc !== peer) return;
      const state = peer.connectionState;
      if (state === "disconnected") {
        if (disconnectTimer === null) {
          disconnectTimer = setTimeout(() => {
            if (pc !== peer) return;
            disconnectTimer = null;
            if (peer.connectionState === "disconnected") lost();
          }, DISCONNECT_GRACE_MS);
        }
        return;
      }
      clearTimeout(disconnectTimer);
      disconnectTimer = null;
      if (state === "failed" || state === "closed") lost();
    };
  }

  async function connectLan(manual = false) {
    if (connectingInFlight) { scheduleReconnect(); return; }
    connectingInFlight = true;
    clearTimeout(connectTimer);
    closePC();
    if (manual || authState === "idle" || authState === "offline" || authState === "no_lan") {
      setConnUI("searching", macName || "正在查找电脑…", "正在自动查找局域网电脑…", "warn");
    }

    try {
      const pr = await signalFetch("/api/rtc/peers", { cache: "no-store" });
      if (!pr.ok) throw new Error("signal_err");
      const pdata = await pr.json();
      const peers = Array.isArray(pdata.peers) ? pdata.peers : [];
      if (peers.length === 0) {
        setConnUI("no_lan", "未发现电脑", "未在同一局域网，点击卡片重试", "err");
        return;
      }
      if (!currentMac && peers.length > 1) {
        setConnUI("choose", "发现多台电脑", "请在「电脑与隐私」选择电脑", "warn");
        return;
      }
      const target = peers.find(p => p.macId === currentMac) || (!currentMac && peers[0]);
      if (!target) {
        setConnUI("offline", macName, "原电脑离线，可在「电脑与隐私」切换", "warn");
        return;
      }
      currentMac = target.macId;
      macName = discoveryName(target.macId);
      setConnUI("connecting", macName, "正在建立局域网直连…", "warn");

      if (typeof RTCPeerConnection === "undefined") {
        setConnUI("rtc_unsupported", macName, "浏览器不支持 WebRTC", "err");
        return;
      }

      // Strict LAN-only: zero STUN, zero TURN.
      const peer = new RTCPeerConnection({ iceServers: [] });
      pc = peer;
      const cChan = peer.createDataChannel("control", { ordered: true });
      const dChan = peer.createDataChannel("dictation", { ordered: true });
      ctrl = cChan;
      dict = dChan;

      cChan.binaryType = "arraybuffer";
      dChan.binaryType = "arraybuffer";

      let opened = false;
      let offerHadHostCand = true;
      const failTimer = setTimeout(() => {
        if (!opened && pc === peer) {
          const iceSt = peer.iceConnectionState;
          closePC();
          if (!offerHadHostCand && (iceSt === "new" || iceSt === "closed")) {
            setConnUI("rtc_blocked", macName, "浏览器拦截了局域网 WebRTC", "warn");
          } else {
            setConnUI("no_lan", macName, "未在同一局域网，点击重试", "err");
          }
        }
      }, 33000);

      let lastPong = Date.now();
      cChan.onopen = () => {
        if (pc !== peer) return;
        opened = true;
        clearTimeout(failTimer);
        lastPong = Date.now();
        pingStart = performance.now();
        sendCtrl({type:"ping"});
        heartbeatTimer = setInterval(() => {
          if (pc !== peer) return;
          if (Date.now() - lastPong > 26000) {
            closePC();
            setConnUI("offline", macName, "连接超时，正在重连", "warn");
          } else { pingStart = performance.now(); sendCtrl({ type: "ping" }); }
        }, 8000);
      };
      cChan.onmessage = (ev) => {
        lastPong = Date.now();
        if (pc === peer && typeof ev.data === "string") handleControlMessage(ev.data);
      };
      cChan.onclose = () => {
        clearTimeout(failTimer);
        if (pc === peer && authState !== "denied") {
          closePC();
          setConnUI("offline", macName || "未连接电脑", "连接已断开，点击卡片重连", "warn");
        }
      };
      dChan.onclose = cChan.onclose;
      dChan.onmessage = (ev) => {
        if (pc === peer && typeof ev.data === "string") handleDictationMessage(ev.data);
      };

      monitorConnection(peer, () => {
        clearTimeout(failTimer);
        closePC();
        if (!opened) {
          setConnUI("no_lan", macName, "未在同一局域网，点击重试", "err");
        } else {
          setConnUI("offline", macName, "连接断开 · 点击重连", "warn");
        }
      });

      const offer = await peer.createOffer();
      await peer.setLocalDescription(offer);
      await waitIceComplete(peer, 2500);
      const localSdp = stripNonHostCandidates(peer.localDescription?.sdp || "");
      offerHadHostCand = hasHostCandidate(localSdp);
      // Allow empty offer candidates too: browsers with strict WebRTC privacy still
      // connect directly to the Mac's real LAN host candidate in the answer SDP.

      const reqId = randomHex(12);
      const request = {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          macId: target.macId,
          reqId,
          deviceId,
          deviceName,
          manual,
          offerSdp: localSdp,
        }),
      };
      // A timeout may occur after the room has already stored the request.
      let accepted = false;
      for (let attempt = 0; attempt < 2 && pc === peer; attempt++) {
        try {
          const response = await signalFetch("/api/rtc/connect", request);
          if (response.ok) { accepted = true; break; }
          if (response.status < 500) break;
        } catch {}
      }
      if (!accepted) throw new Error("connect_err");

      // Poll answer for up to 29s
      const deadline = Date.now() + 29000;
      let answerSdp = null;
      while (Date.now() < deadline && pc === peer) {
        await new Promise((r) => setTimeout(r, deadline - Date.now() > 25000 ? 550 : 1300));
        try {
          const ar = await signalFetch(`/api/rtc/answer?macId=${encodeURIComponent(target.macId)}&reqId=${encodeURIComponent(reqId)}`, { cache: "no-store" });
          if (ar.status === 404) break;
          if (!ar.ok) continue;
          const ad = await ar.json();
          if (ad.ready && ad.answerSdp) {
            answerSdp = ad.answerSdp;
            break;
          }
        } catch { /* Retry the same offer until the handshake deadline. */ }
      }
      if (pc !== peer) return;
      if (!answerSdp) {
        clearTimeout(failTimer);
        closePC();
        setConnUI("no_lan", macName, "电脑未响应握手，点击重试", "err");
        return;
      }
      await peer.setRemoteDescription({ type: "answer", sdp: answerSdp });
      if (!offerHadHostCand) {
        setTimeout(() => {
          if (!opened && pc === peer && peer.iceConnectionState === "new") {
            clearTimeout(failTimer);
            closePC();
            setConnUI("rtc_blocked", macName, "浏览器拦截了局域网 WebRTC", "warn");
          }
        }, 3200);
      }
    } catch {
      closePC();
      setConnUI("no_lan", macName || "未连接电脑", "未找到局域网电脑，点击重试", "err");
    } finally {
      connectingInFlight = false;
    }
  }

  function handleControlMessage(raw) {
    let msg;
    try { msg = JSON.parse(raw); } catch { return; }
    switch (msg.type) {
      case "ctrl_part": {
        if (authState !== "trusted" || !Number.isInteger(msg.total) || msg.total < 1 || msg.total > 3000000) break;
        try {
          if (msg.offset === 0 && controlParts.size < 4) {
            controlParts.set(msg.key, {data: new Uint8Array(msg.total), offset:0});
            setTimeout(() => controlParts.delete(msg.key), 15000);
          }
          const entry = controlParts.get(msg.key);
          if (!entry || entry.offset !== msg.offset) break;
          const part = Uint8Array.from(atob(msg.data), c => c.charCodeAt(0));
          entry.data.set(part, entry.offset);
          entry.offset += part.length;
          if (entry.offset === entry.data.length) {
            controlParts.delete(msg.key);
            const payload = new TextDecoder().decode(entry.data);
            if (JSON.parse(payload).type !== "ctrl_part") handleControlMessage(payload);
          }
        } catch { controlParts.delete(msg.key); }
        break;
      }
      case "pong":
        latency = Math.round(performance.now() - pingStart);
        metrics();
        break;
      case "clip_push_ok":
      case "clip_push_error":
        if (pendingPush && pendingPush.token === msg.request)
          finishPush(msg.type === "clip_push_ok", msg.message);
        break;
      case "image_part": receiveImage(msg); break;
      case "image_error":
        if (incoming?.id === msg.id) endImage("图片已过期，请刷新");
        break;
      case "auth":
        if (msg.state === "trusted") {
          if (typeof msg.macName === "string" && msg.macName) macName = msg.macName;
          clipV2 = msg.clipV2 === true;
          try {
            localStorage.setItem("sp-mac", currentMac);
            const cached = JSON.parse(readPref(historyKey(currentMac)));
            if (cached?.until > Date.now() && Array.isArray(cached.items)) {
              clips = cached.items; renderClips();
            }
          } catch {}
          targetLabel = msg.targetLabel || "";
          translateArmed = msg.translateEnabled === true;
          allowInput = msg.allowInput !== false;
          setConnUI("trusted", macName || "Mac", "连接成功", "ok");
          updateCapsules();
          sendCtrl({ type: "clip_list" });
        } else if (msg.state === "pending") {
          deviceCode = msg.code || deviceCode;
          setConnUI("pending", macName || "Mac", `等待电脑授权 · 编号 ${deviceCode}`, "warn");
          updateCapsules();
        } else if (msg.state === "denied") {
          closePC();
          const reason = msg.reason === "busy" ? "电脑待审批设备已满，请稍后点击重试" :
            msg.reason === "expired" ? "授权申请已过期，点击重新申请" : "未授权，点击重新申请";
          // Capacity and expiry are temporary. Preserve opted-in local history.
          const paused = msg.reason === "busy" || msg.reason === "expired";
          setConnUI(paused ? "paused" : "denied", macName || "Mac", reason, "err");
          updateCapsules();
        }
        break;
      case "allow_input":
        allowInput = msg.enabled === true;
        if (!allowInput && (gestureActive || handsFreeLocked || finishing)) {
          ++transfer;
          clearTimeout(finishTimeout);
          cancelDictation("电脑已暂停语音输入");
          forgetAudio();
        }
        if (authState === "trusted") setConnUI("trusted", macName || "Mac", "连接成功", "ok");
        break;
      case "target_label":
        targetLabel = msg.label || "";
        break;
      case "translate_state":
        if (!gestureActive && !finishing) {
          translateArmed = msg.enabled === true;
          updateCapsules();
        }
        break;
      case "clip_list":
        if (authState !== "trusted") break;
        if (msg.items == null) msg.items = [];
        if (Array.isArray(msg.items)) {
          clips = msg.items.slice(0, 10);
          saveClips();
          synced();
          renderClips();
        }
        break;
      case "clip_new":
        if (authState === "trusted" && msg.item) {
          clips = [msg.item, ...clips.filter((c) => c.id !== msg.item.id)].slice(0, 10);
          saveClips();
          synced();
          renderClips();
        }
        break;
      case "clip_update":
        if (authState === "trusted" && msg.item) {
          clips = clips.map((c) => (c.id === msg.item.id ? msg.item : c));
          saveClips();
          synced();
          renderClips();
        }
        break;
      case "clip_preview":
        clipPreviewLoading = false;
        if (msg.snapshot) {
          clipSnapshot = msg.snapshot;
          clipPreviewKind = msg.kind || "text";
          clipPreviewText = msg.preview || "";
          attachClipArmed = true;
          statusTitle.textContent = "已附带电脑剪贴板";
          statusDetail.textContent = clipPreviewKind === "image" ? "将附带当前图片（发完自动复位）" : (clipPreviewText || "已选中当前剪贴板");
        } else {
          attachClipArmed = false;
          clipSnapshot = "";
          toast("电脑剪贴板为空或不可读");
        }
        updateCapsules();
        break;
      case "key_result":
        if (!msg.ok) toast(msg.message || "按键未执行");
        break;
    }
  }

  function handleDictationMessage(raw) {
    let msg;
    try { msg = JSON.parse(raw); } catch { return; }
    if (msg.type === "ready") {
      if (typeof msg.targetLabel === "string" && msg.targetLabel) targetLabel = msg.targetLabel;
      if (!gestureActive && !finishing && typeof msg.translateEnabled === "boolean") {
        translateArmed = msg.translateEnabled;
        updateCapsules();
      }
      if (gestureActive && !handsFreeLocked) phase = "listening";
    } else if (msg.type === "input") {
      if (msg.text) {
        statusTitle.textContent = msg.message || "已输入到电脑";
        statusDetail.textContent = `「${msg.text}」`;
      }
    } else if (msg.type === "finished") {
      ++transfer;
      clearTimeout(finishTimeout);
      if (gestureActive || handsFreeLocked) cancelDictation(msg.message);
      finishing = false;
      if (msg.outcome === "failed" || msg.outcome === "empty") offerRetry();
      else forgetAudio();
      applyHoldVisual();
      phase = "done";
      pulseBars.className = "pulse-bars done";
      statusTitle.textContent = msg.message || "已完成";
      statusDetail.textContent = msg.text ? `「${msg.text}」` : "";
      if (attachClipArmed) {
        attachClipArmed = false;
        clipSnapshot = "";
      }
      updateCapsules();
      remoteKeys.classList.toggle("dim", authState !== "trusted" || !allowInput);
      setTimeout(() => {
        if (!gestureActive && !handsFreeLocked && !finishing) {
          phase = "idle";
          pulseBars.className = authState === "trusted" ? "pulse-bars idle" : "pulse-bars offline";
        }
      }, 2500);
    }
  }

  // Audio capture -> PCM16 16kHz mono
  function downsampleTo16k(input, inRate) {
    if (inRate === SAMPLE_RATE) return input;
    const ratio = inRate / SAMPLE_RATE;
    const outLen = Math.floor(input.length / ratio);
    const out = new Float32Array(outLen);
    for (let i = 0; i < outLen; i++) {
      const start = Math.floor(i * ratio);
      const end = Math.min(input.length, Math.floor((i + 1) * ratio));
      let sum = 0, cnt = 0;
      for (let j = start; j < end; j++) { sum += input[j]; cnt++; }
      out[i] = cnt ? sum / cnt : input[start];
    }
    return out;
  }

  async function startRecording() {
    pcmChunks = [];
    pcmByteCount = 0;
    micLevel = 0;
    lastVoiceMs = performance.now();

    if (!navigator.mediaDevices?.getUserMedia) {
      toast("当前浏览器不支持录音");
      return false;
    }
    const epoch = ++recordingEpoch;
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true, channelCount: 1 },
      });
      if (epoch !== recordingEpoch) {
        stream.getTracks().forEach(t => t.stop());
        return true;
      }
      mediaStream = stream;
    } catch {
      if (epoch !== recordingEpoch) return true;
      toast("未获得麦克风权限");
      return false;
    }
    const AC = window.AudioContext || window.webkitAudioContext;
    audioCtx = new AC();
    if (audioCtx.state === "suspended") await audioCtx.resume();
    if (epoch !== recordingEpoch) return true;
    sourceNode = audioCtx.createMediaStreamSource(mediaStream);
    processor = audioCtx.createScriptProcessor(2048, 1, 1);
    let lastElapsed = -1;
    processor.onaudioprocess = (ev) => {
      if (!gestureActive && !handsFreeLocked) return;
      const ch = ev.inputBuffer.getChannelData(0);
      let sumSq = 0;
      for (let i = 0; i < ch.length; i++) sumSq += ch[i] * ch[i];
      const rms = Math.sqrt(sumSq / ch.length);
      micLevel = Math.min(1, rms * 10);
      if (micLevel > 0.08) lastVoiceMs = performance.now();

      const resampled = downsampleTo16k(ch, audioCtx.sampleRate);
      const pcm = new Int16Array(resampled.length);
      for (let i = 0; i < resampled.length; i++) {
        const s = Math.max(-1, Math.min(1, resampled[i]));
        pcm[i] = s < 0 ? s * 0x8000 : s * 0x7fff;
      }
      const bytes = new Uint8Array(pcm.buffer);
      const part = bytes.subarray(0, MAX_PCM_BYTES - pcmByteCount);
      pcmChunks.push(part);
      pcmByteCount += part.byteLength;
      const elapsed = Math.floor(pcmByteCount / 32000);
      if ((action === "input" || handsFreeLocked) && elapsed !== lastElapsed) {
        lastElapsed = elapsed;
        statusDetail.textContent = `已录 ${elapsed} 秒 · 剩余 ${300 - elapsed} 秒`;
      }
      if (pcmByteCount === MAX_PCM_BYTES) {
        if (action === "cancel" && gestureActive) return cancelDictation();
        gestureActive = false;
        handsFreeLocked = true;
        stopRecording();
        statusTitle.textContent = "已录满 5 分钟，录音已停止";
        statusDetail.textContent = "请选择完成输入或取消";
        applyHoldVisual();
      }
    };
    sourceNode.connect(processor);
    processor.connect(audioCtx.destination);
    return true;
  }

  function stopRecording() {
    ++recordingEpoch;
    if (processor) { processor.onaudioprocess = null; try { processor.disconnect(); } catch {} processor = null; }
    if (sourceNode) { try { sourceNode.disconnect(); } catch {} sourceNode = null; }
    if (mediaStream) { mediaStream.getTracks().forEach((t) => t.stop()); mediaStream = null; }
    if (audioCtx) { try { audioCtx.close(); } catch {} audioCtx = null; }
    micLevel = 0;
  }

  function concatPcm() {
    const out = new Uint8Array(pcmByteCount);
    let offset = 0;
    for (const c of pcmChunks) {
      out.set(c, offset);
      offset += c.byteLength;
    }
    return out;
  }

  function startEqAnim() {
    if (animFrame) return;
    animStart = performance.now();
    const tick = () => {
      const t = (performance.now() - animStart) / 1000;
      smoothLevel += (micLevel - smoothLevel) * 0.35;
      const weights = [0.55, 0.85, 1.0, 0.85, 0.55];
      if (gestureActive || handsFreeLocked) {
        const speaking = performance.now() - lastVoiceMs < 480;
        if (!finishing && action !== "cancel") {
          phase = speaking ? "speaking" : "listening";
          pulseBars.className = "pulse-bars " + phase;
        }
        pulseSpans.forEach((sp, i) => {
          const ripple = 0.82 + 0.18 * Math.sin(t * 14 + i * 1.3);
          const ratio = speaking
            ? Math.min(1, Math.max(0.18, smoothLevel * 1.35 * weights[i] * ripple + 0.18))
            : 0.20 + 0.22 * (0.5 + 0.5 * Math.sin(t * 2.8 - i * 0.55));
          sp.style.height = `${Math.round(5 + 24 * ratio)}px`;
        });
        puckEqSpans.forEach((sp, i) => {
          const ripple = 0.8 + 0.2 * Math.sin(t * 12 + i * 1.2);
          const ratio = Math.min(1, Math.max(0.24, smoothLevel * 1.3 * weights[i] * ripple + 0.24));
          sp.style.height = `${Math.round(5 + 19 * ratio)}px`;
        });
      } else if (finishing) {
        pulseBars.className = "pulse-bars processing";
        pulseSpans.forEach((sp, i) => {
          const ratio = 0.24 + 0.52 * (0.5 + 0.5 * Math.sin(t * 7.5 - i * 0.9));
          sp.style.height = `${Math.round(5 + 24 * ratio)}px`;
        });
      } else {
        pulseSpans.forEach((sp) => { sp.style.height = ""; });
        animFrame = null;
        return;
      }
      animFrame = requestAnimationFrame(tick);
    };
    animFrame = requestAnimationFrame(tick);
  }

  function applyHoldVisual() {
    holdStage.classList.toggle("pressed", gestureActive);
    holdStage.classList.toggle("act-cancel", gestureActive && action === "cancel");
    holdStage.classList.toggle("act-return", gestureActive && action === "return");
    holdStage.classList.toggle("act-lock", gestureActive && action === "lock");

    if (gestureActive) {
      const dx = Math.max(-96, Math.min(96, curX - startX));
      const dy = Math.max(-72, Math.min(16, curY - startY));
      micPuck.style.transform = `translate(calc(-50% + ${dx}px), calc(-50% + ${action === "lock" ? dy * 0.65 : dy * 0.25}px))`;
      micRing.style.transform = `translate(calc(-50% + ${dx * 0.45}px), calc(-50% + ${dy * 0.15}px))`;
      if (action === "cancel") {
        holdPill.textContent = "松开取消";
        statusTitle.textContent = "松开取消本次输入";
        statusDetail.textContent = "移回中间可继续输入";
      } else if (action === "return") {
        holdPill.textContent = "输入并回车";
        statusTitle.textContent = "松开输入并按回车";
        statusDetail.textContent = "可能直接发送聊天消息";
      } else if (action === "lock") {
        holdPill.textContent = "松开锁定免按住";
        statusTitle.textContent = "松开锁定录音";
        statusDetail.textContent = "说完点击「完成输入」发送";
      } else {
        holdPill.textContent = attachClipArmed && translateArmed
          ? "松手输入（附带剪贴板 · 翻译）"
          : (attachClipArmed ? "松手输入（附带剪贴板）" : (translateArmed ? "松手输入（翻译）" : "松手输入"));
        statusTitle.textContent = "正在本地录音...";
        statusDetail.textContent = "停顿后可继续说，松开后整段发送";
      }
      holdHint.textContent = " ";
    } else {
      micPuck.style.transform = "";
      micRing.style.transform = "";
      if (handsFreeLocked) {
        holdHint.textContent = "免按住录音中 · 说完点「完成」发送";
        holdHint.classList.add("locked");
      } else {
        holdHint.textContent = finishing ? " " : "按住说话 · 左滑取消 · 右滑回车 · 上滑锁定";
        holdHint.classList.remove("locked");
      }
    }
    holdStage.classList.toggle("hidden", handsFreeLocked);
    lockedControls.classList.toggle("active", handsFreeLocked);
    updateCapsules();
    remoteKeys.classList.toggle("dim", gestureActive || handsFreeLocked || finishing || authState !== "trusted" || !allowInput);
  }

  function finishAndSend(pressReturn) {
    stopRecording();
    const pcm = concatPcm();
    pcmChunks = [];
    pcmByteCount = 0;
    if (pcm.byteLength < 6400) {
      try { dict.send("cancel"); } catch {}
      statusTitle.textContent = "按住时间太短";
      statusDetail.textContent = "请重新按住说话";
      gestureActive = false;
      handsFreeLocked = false;
      applyHoldVisual();
      return;
    }
    upload(pcm, pressReturn, attachClipArmed && clipSnapshot, translateArmed);
  }

  async function upload(pcm, pressReturn, snapshot, translate) {
    forgetAudio();
    retryAudio = {pcm, mac: currentMac, translate};
    const channel = dict, epoch = ++transfer;
    finishing = true;
    phase = "processing";
    statusTitle.textContent = "正在识别并输入…";
    statusDetail.textContent = `发送 ${Math.round(pcm.byteLength / 32000)} 秒音频到 Mac`;
    applyHoldVisual();
    startEqAnim();

    const flags = [];
    if (pressReturn) flags.push("return");
    if (snapshot) flags.push("clip");
    if (translate) flags.push("translate");
    let cmd = flags.length ? `finish_${flags.join("_")}` : "finish";
    if (snapshot) cmd += `@${snapshot}`;
    cmd += `:${pcm.byteLength}`;

    try {
      const deadline = Date.now() + 60000;
      for (let i = 0; i < pcm.byteLength; i += CHUNK_BYTES) {
        while (channel.bufferedAmount > 256 * 1024) {
          if (epoch !== transfer) return;
          if (channel.readyState !== "open" || Date.now() > deadline) throw Error("timeout");
          await new Promise(resolve => setTimeout(resolve, 30));
        }
        if (epoch !== transfer) return;
        channel.send(pcm.subarray(i, i + CHUNK_BYTES));
        statusTitle.textContent = `正在上传 ${Math.min(100, Math.floor((i + CHUNK_BYTES) * 100 / pcm.length))}%`;
      }
      channel.send(cmd);
      statusTitle.textContent = "正在识别并输入…";
    } catch {
      if (epoch !== transfer) return;
      cancelDictation("发送失败");
      offerRetry();
      return;
    }
    clearTimeout(finishTimeout);
    finishTimeout = setTimeout(() => {
      if (finishing && epoch === transfer) {
        closePC();
        setConnUI("offline", macName, "等待超时，正在重连", "warn");
        statusTitle.textContent = "等待超时";
        statusDetail.textContent = "请检查最后一句是否已输入";
      }
    }, 60000);
  }

  function cancelDictation(msg = "已取消本次输入") {
    stopRecording();
    pcmChunks = [];
    pcmByteCount = 0;
    if (dict && dict.readyState === "open") {
      try { dict.send("cancel"); } catch {}
    }
    gestureActive = false;
    handsFreeLocked = false;
    finishing = false;
    phase = "idle";
    pulseBars.className = authState === "trusted" ? "pulse-bars idle" : "pulse-bars offline";
    statusTitle.textContent = msg;
    statusDetail.textContent = "左滑取消 · 右滑回车 · 上滑锁定";
    applyHoldVisual();
  }

  // Pointer gesture events on mic puck
  micPuck.addEventListener("pointerdown", async (ev) => {
    ev.preventDefault();
    if (gestureActive || handsFreeLocked || finishing) return;
    if (authState !== "trusted") {
      toast(authState === "pending" ? "请先在电脑端点击允许" : "请先连接同一局域网下的 Mac");
      if (authState !== "pending" && authState !== "connecting") connectLan(true);
      return;
    }
    if (!allowInput) {
      toast("请先在电脑端允许语音输入");
      return;
    }
    if (!dict || dict.readyState !== "open") {
      toast("语音通道未就绪，正在重连");
      connectLan(true);
      return;
    }
    forgetAudio();
    gestureActive = true;
    gesturePointerId = ev.pointerId;
    startX = curX = ev.clientX;
    startY = curY = ev.clientY;
    holdStartMs = performance.now();
    action = "input";
    try { micPuck.setPointerCapture(ev.pointerId); } catch {}
    try { dict.send("hold"); } catch { return cancelDictation("连接已断开"); }
    applyHoldVisual();
    startEqAnim();
    const ok = await startRecording().catch(() => false);
    if (!ok && (gestureActive || handsFreeLocked)) {
      cancelDictation("无法开启麦克风");
    }
  });

  micPuck.addEventListener("pointermove", (ev) => {
    if (!gestureActive || ev.pointerId !== gesturePointerId) return;
    curX = ev.clientX;
    curY = ev.clientY;
    const dx = curX - startX;
    const dy = curY - startY;
    if (dy < -58 && Math.abs(dx) < 62) action = "lock";
    else if (dx < -54) action = "cancel";
    else if (dx > 54) action = "return";
    else action = "input";
    applyHoldVisual();
  });

  function onPointerUp(ev) {
    if (!gestureActive || ev.pointerId !== gesturePointerId) return;
    const heldMs = performance.now() - holdStartMs;
    const finalAction = action;
    gestureActive = false;
    gesturePointerId = null;
    if (finalAction === "lock") {
      handsFreeLocked = true;
      statusTitle.textContent = "免按住录音中…";
      statusDetail.textContent = "说完点击「完成输入」发送";
      applyHoldVisual();
      startEqAnim();
    } else if (finalAction === "cancel" || heldMs < 200) {
      cancelDictation(heldMs < 200 && finalAction !== "cancel" ? "按住时间太短，请重新说话" : "已取消本次输入");
    } else {
      finishAndSend(finalAction === "return");
    }
  }
  micPuck.addEventListener("pointerup", onPointerUp);
  micPuck.addEventListener("pointercancel", () => { if (gestureActive) cancelDictation(); });

  $("lockCancelBtn").addEventListener("click", () => cancelDictation("已取消本次输入"));
  $("lockSendBtn").addEventListener("click", () => {
    handsFreeLocked = false;
    finishAndSend(false);
  });
  $("lockReturnBtn").addEventListener("click", () => {
    handsFreeLocked = false;
    finishAndSend(true);
  });

  // Capsules
  clipPill.addEventListener("click", () => {
    if (authState !== "trusted") { toast("未连接电脑"); return; }
    if (attachClipArmed) {
      attachClipArmed = false;
      if (clipSnapshot) sendCtrl({ type: "clip_release", snapshot: clipSnapshot });
      clipSnapshot = "";
      statusTitle.textContent = "按住下方按钮说话";
      statusDetail.textContent = "已取消附带剪贴板";
      updateCapsules();
      return;
    }
    if (clipPreviewLoading) return;
    clipPreviewLoading = true;
    sendCtrl({ type: "clip_preview" });
  });

  translatePill.addEventListener("click", () => {
    if (authState !== "trusted") { toast("未连接电脑"); return; }
    translateArmed = !translateArmed;
    updateCapsules();
    sendCtrl({ type: "set_translate", enabled: translateArmed });
    if (translateArmed) {
      statusDetail.textContent = targetLabel ? `跟随电脑目标语言（${targetLabel}） · 与电脑同步` : "已开启自动翻译 · 与电脑同步";
    } else {
      statusDetail.textContent = "已关闭自动翻译 · 与电脑同步";
    }
  });

  // Prevent iOS Safari double-tap / pinch zoom when tapping backspace/undo/return rapidly.
  document.addEventListener("dblclick", (ev) => ev.preventDefault(), { passive: false });
  document.addEventListener("gesturestart", (ev) => ev.preventDefault(), { passive: false });
  let lastTouchEnd = 0;
  document.addEventListener("touchend", (ev) => {
    const btn = ev.target.closest("button, .circle-col, .capsule, .tab, .mini-btn, .clip-act");
    if (!btn || btn === micPuck || btn.closest("#holdStage")) return;
    const now = Date.now();
    if (now - lastTouchEnd <= 320) {
      ev.preventDefault();
      if (!btn.disabled) btn.click();
    }
    lastTouchEnd = now;
  }, { passive: false });

  // Remote keys
  remoteKeys.querySelectorAll("button[data-key]").forEach((btn) => {
    btn.addEventListener("click", () => {
      if (authState !== "trusted" || !allowInput) { toast("未连接电脑"); return; }
      sendCtrl({ type: "remote_key", key: btn.dataset.key });
    });
  });

  // Clipboard tab rendering
  function renderClips() {
    for (const [id, preview] of previews) {
      if (!clips.some(c => c.id === id)) {
        URL.revokeObjectURL(preview.url);
        previews.delete(id);
      }
    }
    clipMeta.textContent = `共 ${clips.length} 条 · 电脑 ↔ 手机`;
    clipList.innerHTML = "";
    if (clips.length === 0) {
      const empty = document.createElement("div");
      empty.className = "clip-empty";
      empty.textContent = "暂无剪贴板记录。在电脑复制文本或点「发电脑」即可同步。";
      clipList.appendChild(empty);
      return;
    }
    for (const item of clips) {
      const card = document.createElement("div");
      card.className = "clip-card";
      const top = document.createElement("div");
      top.className = "clip-card-top";
      const tag = document.createElement("span");
      tag.className = "clip-tag";
      tag.textContent = (item.origin === "web" ? "网页" : "电脑") + (item.kind === "image" ? " · 图片" : " · 文本");
      const tm = document.createElement("span");
      tm.className = "clip-time";
      tm.textContent = formatTime(item.ts);
      top.append(tag, tm);

      const txt = document.createElement("div");
      txt.className = "clip-text";
      txt.textContent = item.kind === "image" ? `[图片 ${item.bytes ? Math.max(1, Math.round(item.bytes / 1024)) + " KB" : ""}]` : (item.text || "");

      const actions = document.createElement("div");
      actions.className = "clip-actions";
      if (item.kind === "image") {
        const preview = previews.get(item.id);
        const btn = document.createElement("button");
        btn.className = "clip-act";
        if (preview) {
          const image = new Image();
          image.src = preview.url;
          image.alt = "同步的剪贴板图片";
          txt.replaceChildren(image);
          btn.textContent = "复制图片";
          btn.onclick = async () => {
            try {
              await navigator.clipboard.write([new ClipboardItem({"image/png":preview.blob})]);
              toast("图片已复制");
            } catch { toast("请长按图片保存"); }
          };
        } else {
          btn.textContent = "查看图片";
          btn.onclick = () => requestImage(item.id);
        }
        actions.append(btn);
      } else if (item.text) {
        const pinBtn = document.createElement("button");
        pinBtn.type = "button";
        const isPin = pinnedClipId === item.id;
        pinBtn.className = "clip-act" + (isPin ? " pinned" : "");
        pinBtn.textContent = isPin ? "取消置顶" : "置顶";
        pinBtn.addEventListener("click", () => {
          if (authState !== "trusted") return toast("电脑未连接");
          if (pinnedClipId === item.id) {
            if (!sendCtrl({ type: "clip_unpin" })) return toast("取消置顶请求发送失败");
            pinnedClipId = -1;
            toast("已发送取消置顶请求");
          } else {
            if (!sendCtrl({ type: "clip_pin", text: item.text, original: item.original || "" }))
              return toast("置顶请求发送失败");
            pinnedClipId = item.id;
            toast("已发送置顶请求");
          }
          renderClips();
        });

        const copyBtn = document.createElement("button");
        copyBtn.type = "button";
        copyBtn.className = "clip-act";
        copyBtn.textContent = "复制";
        copyBtn.addEventListener("click", async () => {
          try {
            await navigator.clipboard.writeText(item.text);
            toast("已复制");
          } catch {
            const ta = document.createElement("textarea");
            ta.value = item.text;
            ta.style.position = "fixed";
            ta.style.opacity = "0";
            document.body.appendChild(ta);
            ta.select();
            let copied = false;
            try { copied = document.execCommand("copy"); } catch {}
            ta.remove();
            toast(copied ? "已复制" : "复制失败，请检查浏览器权限");
          }
        });
        actions.append(pinBtn, copyBtn);
      }
      card.append(top, txt, actions);
      clipList.appendChild(card);
    }
  }

  const clipProgress = $("clipProgress");
  function finishPush(ok, message) {
    clearTimeout(pendingPush?.timer);
    pendingPush = null;
    clipProgress.textContent = "";
    $("pushClipBtn").disabled = $("sheetSend").disabled = false;
    if (ok) {
      synced();
      pushText.value = "";
      pushSheet.classList.remove("open");
    }
    toast(message || (ok ? "电脑已确认接收" : "发送失败"));
  }

  async function pushClip(kind, bytes, channel) {
    if (!clipV2) return toast("请连接支持分块传输的新版电脑端");
    if (authState !== "trusted" || !channel || channel !== ctrl || pendingPush) return toast("电脑已切换或正在传输");
    const token = randomHex(16);
    const task = {token};
    pendingPush = task;
    $("pushClipBtn").disabled = $("sheetSend").disabled = true;
    const size = bytes.byteLength;
    const deadline = Date.now() + 55000;
    try {
      if (!sendCtrl({type:"clip_begin", request:token, kind, bytes:size})) throw Error();
      for (let pos=0; pos<size; pos+=24576) {
        while (channel.bufferedAmount > 262144) {
          if (pendingPush !== task) return;
          if (Date.now()>deadline || channel.readyState !== "open") throw Error();
          await new Promise(resolve=>setTimeout(resolve,20));
        }
        if (pendingPush !== task || ctrl !== channel) return;
        channel.send(bytes.subarray(pos,pos+24576));
        clipProgress.textContent = "正在发送 " + Math.floor(100*Math.min(size,pos+24576)/size) + "%";
      }
      if (!sendCtrl({type:"clip_end",request:token})) throw Error();
      clipProgress.textContent = "等待电脑确认…";
      task.timer = setTimeout(() => {
        if (task === pendingPush) finishPush(false, "未收到确认，请先检查电脑");
      },30000);
    } catch {
      if (task === pendingPush) finishPush(false,"传输中断，请重试");
    }
  }

  function pushString(text, channel) {
    if (!text.trim()) return toast("请先粘贴内容");
    let count = 0;
    for (const _ of text) {
      if (++count > MAX_CLIP_TEXT) return toast("文字超过 16000 字，请分段发送");
    }
    return pushClip("text", new TextEncoder().encode(text), channel);
  }

  function endImage(error) {
    clearTimeout(incoming?.timer);
    incoming = null;
    clipProgress.textContent = "";
    if (error) toast(error);
  }

  function requestImage(id) {
    if (!clipV2 || authState !== "trusted") return toast("请连接新版电脑端");
    if (incoming) return toast("请等待当前图片下载完成");
    if (!sendCtrl({type:"clip_get_image",id})) return toast("连接中断");
    incoming = {id, parts:[], received:0, timer:setTimeout(()=>endImage("图片下载超时"),60000)};
    clipProgress.textContent = "正在获取图片…";
  }

  function receiveImage(msg) {
    if (!incoming || incoming.id !== msg.id) return;
    try {
      const part = Uint8Array.from(atob(msg.data), c=>c.charCodeAt(0));
      if (msg.offset !== incoming.received || !Number.isInteger(msg.bytes) ||
          msg.bytes > 10485760 || msg.offset + part.length > msg.bytes ||
          (incoming.total && incoming.total !== msg.bytes)) throw Error();
      incoming.total = msg.bytes;
      incoming.parts.push(part);
      incoming.received += part.length;
      clipProgress.textContent = "正在读取 " + Math.floor(100*incoming.received/msg.bytes) + "%";
      if (incoming.received === msg.bytes) {
        const blob = new Blob(incoming.parts,{type:"image/png"});
        // Only keep one decoded preview on memory-constrained phones.
        for (const old of previews.values()) URL.revokeObjectURL(old.url);
        previews.clear();
        previews.set(msg.id,{blob,url:URL.createObjectURL(blob)});
        endImage();
        synced();
        renderClips();
      }
    } catch { endImage("图片接收不完整"); }
  }

  $("pushClipBtn").onclick = async () => {
    if (authState !== "trusted") return toast("未连接电脑");
    const channel = ctrl;
    try { pushText.value = await navigator.clipboard.readText(); }
    catch { pushText.value = ""; }
    if (channel !== ctrl) { pushText.value = ""; return; }
    pushSheet.classList.add("open");
    if (!pushText.value) setTimeout(() => pushText.focus(), 80);
  };
  $("sheetCancel").onclick = () => pushSheet.classList.remove("open");
  $("sheetSend").onclick = () => pushString(pushText.value, ctrl);
  let pickerChannel;
  $("pickImgBtn").onclick = () => { pickerChannel = ctrl; pushImgInput.click(); };
  pushImgInput.onchange = async () => {
    const file = pushImgInput.files?.[0], channel = pickerChannel;
    pickerChannel = null;
    pushImgInput.value = "";
    if (!file || pendingPush) return;
    pushSheet.classList.remove("open");
    const img = new Image(), url = URL.createObjectURL(file);
    try {
      img.src = url;
      await img.decode();
      const canvas = document.createElement("canvas");
      let scale = Math.min(1,2560/Math.max(img.naturalWidth,img.naturalHeight));
      for (let i=0;i<5;i++,scale*=0.75) {
        canvas.width = Math.max(1,Math.round(img.naturalWidth*scale));
        canvas.height = Math.max(1,Math.round(img.naturalHeight*scale));
        canvas.getContext("2d").drawImage(img,0,0,canvas.width,canvas.height);
        const blob = await new Promise(resolve => canvas.toBlob(resolve,"image/png"));
        if (blob && blob.size <= 10485760) {
          const bytes = new Uint8Array(await blob.arrayBuffer());
          return pushClip("image",bytes,channel);
        }
      }
      toast("图片过大，请选择较小的图片");
    } catch { toast("无法读取图片"); }
    finally { URL.revokeObjectURL(url); }
  };

  $("refreshClipBtn").addEventListener("click", () => {
    if (authState !== "trusted") { connectLan(true); return; }
    if (!sendCtrl({ type: "clip_list" })) toast("刷新失败");
  });

  $("clearClipBtn").addEventListener("click", () => {
    clips = [];
    pinnedClipId = -1;
    saveClips();
    renderClips();
    toast("已清空手机端记录");
  });

  tabInput.addEventListener("click", () => { if (!gestureActive) switchTab("input"); });
  tabClip.addEventListener("click", () => { if (!gestureActive) switchTab("clip"); });
  connCard.addEventListener("click", () => { if (!gestureActive && !handsFreeLocked && !finishing) connectLan(true); });

  window.addEventListener("online", scheduleReconnect);
  document.addEventListener("visibilitychange", () => {
    if (!["denied", "paused"].includes(authState) && document.visibilityState === "visible" && (!ctrl || ctrl.readyState !== "open")) {
      connectLan(false);
    }
  });

  switchTab(currentTab);
  renderClips();
  updateCapsules();
  connectLan(false);
})();
