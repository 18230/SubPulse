// Run with node --test Tests/web_companion.mjs. No live Worker, mic or Mac required.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync, mkdtempSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";

const read = file => readFileSync(new URL("../website/" + file, import.meta.url), "utf8");

test("room keeps sleeping Mac reachable and exchanges offers and answers", async () => {
  const { LanRoom } = await import("data:text/javascript;base64," + Buffer.from(read("worker.js")).toString("base64"));
  const room = new LanRoom({});
  const call = async (path, data) => (await room.fetch(new Request("https://local/api/rtc/" + path,
    data && {method: "POST", body: JSON.stringify(data)}))).json();
  const macId = "a".repeat(24), reqId = "b".repeat(24);
  const sdp = "v=0\r\nm=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n";
  const beat = answers => call("mac/heartbeat", {macId, answers});
  assert.equal((await beat([])).adaptive, true);
  room.prune(Date.now() + 25000);
  assert.equal((await call("peers")).peers.length, 1);
  const waiter = call("mac/heartbeat", {macId, waitMs:2000});
  await new Promise(resolve => setTimeout(resolve,10));
  assert.ok((await call("connect", {macId, reqId, deviceId:"c".repeat(64), offerSdp:sdp})).ok);
  assert.equal((await waiter).offers[0].reqId, reqId);
  assert.deepEqual((await beat([])).offers, []);
  // Discard the first offer response and simulate a lease timeout.
  room.offers.get(reqId).sentAt -= 5000;
  assert.equal((await beat([])).offers[0].reqId, reqId);
  await call("mac/heartbeat",{macId:"c".repeat(24),answers:[{reqId, answerSdp:sdp}]});
  assert.ok(room.offers.has(reqId));
  await beat([{reqId, answerSdp:sdp}]);
  assert.equal((await call("answer?macId=" + macId + "&reqId=" + reqId)).answerSdp, sdp);
  assert.equal((await call("answer?macId=" + macId + "&reqId=" + reqId)).answerSdp, sdp);
  room.prune(Date.now() + 50000);
  assert.equal(room.answers.size,0);
  assert.equal(room.waiters.size,0);
  assert.deepEqual((await call("peers")).peers, []);
});

test("browser caps audio, throttles upload and retries without return or snapshot", {
  skip: !process.env.CHROME_BIN && "Set CHROME_BIN to a headless Chromium executable"
}, () => {
  const dir = mkdtempSync(join(tmpdir(), "subpulse-browser-"));
  try {
    const page = join(dir, "test.html");
    const app = read("public/m/app.js").replace(/  connectLan\(false\);\s*\}\)\(\);\s*$/, `
      (async () => {
        const check = (ok, reason) => { if (!ok) throw Error(reason); };
        currentMac = "a".repeat(24);
        const oldKey = historyKey(currentMac);
        retention.value = "3600";
        clips = [{id:1,text:"device A"}];
        saveClips();
        check(readPref(oldKey), "missing history");
        closePC();
        currentMac = "b".repeat(24);
        handleControlMessage(JSON.stringify({type:"auth",state:"trusted",clipV2:true}));
        check(!clips.length && !clipList.textContent.includes("device A"),"cross-device history");
        clips = [{id:2,text:"device B"}];
        saveClips();
        clearOnExit.checked = true;
        closePC();
        check(!readPref(historyKey(currentMac)), "disconnect policy");
        clearOnExit.checked = false;
        const old = JSON.parse(readPref(oldKey));
        old.until = 1;
        localStorage.setItem(oldKey,JSON.stringify(old));
        pruneHistory();
        check(!readPref(oldKey), "expired cache");
        retention.value = "0";
        clips = [{id:3,text:"discard"}];
        saveClips();
        check(!readPref(historyKey(currentMac)), "history disabled");
        handleControlMessage(JSON.stringify({type:"clip_list",items:null}));
        check(!clips.length, "empty update");
        ctrl = {readyState:"open",send:()=>{throw Error("full")},close(){}};
        clipV2 = true;
        await pushString("test",ctrl);
        check(!pendingPush && toastEl.textContent.includes("中断"), "false send success");
        closePC();
        const sent = [];
        dict = {readyState:"open", bufferedAmount:300000, send: part => sent.push(part)};
        setConnUI("trusted","Mac","ok","ok");
        const pending = upload(new Uint8Array(64002), true, "a".repeat(32), true);
        check(sent.length === 0, "no backpressure");
        dict.bufferedAmount = 0;
        await pending;
        check(sent.length === 4 && sent[2].length === 2, "wrong chunks");
        handleDictationMessage(JSON.stringify({type:"finished",outcome:"failed"}));
        check(!retryRow.hidden, "retry missing");
        window.confirm = () => true;
        $("retryAudio").click();
        check(sent.at(-1) === "finish_translate:64002", "unsafe retry");
        handleDictationMessage(JSON.stringify({type:"finished",outcome:"inserted"}));
        check(!retryAudio && retryRow.hidden, "retained audio");
        Object.defineProperty(navigator,"mediaDevices",{value:{getUserMedia:async()=>({getTracks:()=>[]})}});
        window.AudioContext = class {
          sampleRate = 16000;
          createMediaStreamSource(){return {connect(){},disconnect(){}}}
          createScriptProcessor(){return {connect(){},disconnect(){}}}
          close(){}
        };
        gestureActive = true;
        await startRecording();
        pcmByteCount = MAX_PCM_BYTES - 2;
        const count = sent.length;
        processor.onaudioprocess({inputBuffer:{getChannelData:()=>new Float32Array(16)}});
        check(pcmByteCount === MAX_PCM_BYTES && handsFreeLocked && !processor && sent.length === count, "cap");
        document.body.textContent = "BROWSER_PASS";
      })().catch(e => document.body.textContent = "BROWSER_FAIL " + e.stack);
    })();`);
    const html = read("public/m/index.html").replace(/<link[^>]*>/g, "")
      .replace('<script src="/m/app.js"></script>', () => "<script>" + app + "</script>");
    writeFileSync(page, html);
    const result = spawnSync(process.env.CHROME_BIN, ["--headless", "--disable-background-networking",
      "--user-data-dir=" + dir, "--virtual-time-budget=2000", "--dump-dom", "file://" + page],
      { encoding:"utf8", timeout:15000 });
    assert.equal(result.status, 0, result.stderr);
    assert.match(result.stdout, /<body>BROWSER_PASS/, result.stderr + result.stdout.slice(0,600));
  } finally { rmSync(dir, {recursive:true,force:true}); }
});
