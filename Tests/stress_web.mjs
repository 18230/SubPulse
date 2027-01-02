// Run bash Tests/build_web_harness.sh first. Only loopback HTTP and temporary test credentials.
import http from "node:http";
import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import worker, { LanRoom } from "../website/worker.js";
const root = fileURLToPath(new URL("../", import.meta.url));
const build = path.join(root, ".build/stress");
const temp = fs.mkdtempSync(path.join(build,"qa-"));
const room = new LanRoom({});
const voices = Number(process.env.VOICES || 500);
const images = Number(process.env.IMAGES || 100), reconnects = Number(process.env.RECONNECTS || 200);
let chrome, driver, done = false;
function finish(ok) {
  if (done) return;
  done = true;
  fs.writeFileSync(temp+"/complete","");
  chrome?.kill();
  server.close();
  setTimeout(() => {
    if (driver?.exitCode !== 0) ok = false;
    driver?.kill();
    fs.rmSync(temp,{recursive:true,force:true});
    process.exit(ok?0:1);
  }, 2500);
}

const exercise = `
  (async () => {
    const report = text => fetch("/report",{method:"POST",body:text});
    const wait = async (check, label, timeout=15000) => {
      const start = Date.now();
      while (!check()) {
        if (Date.now()-start>timeout) throw Error(label+" "+authState+" "+toastEl.textContent);
        await new Promise(r=>setTimeout(r,25));
      }
    };
    try {
      await wait(()=>authState==="denied" && !connectingInFlight,"initial refusal");
      if (macName !== discoveryName(currentMac)) throw Error("private name before approval");
      await connectLan(false);
      await wait(()=>authState==="denied" && !connectingInFlight,"automatic retry cooldown");
      await connectLan(true);
      await wait(()=>authState==="trusted" && !connectingInFlight,"manual reapplication");
      await report("PASS denial, automatic cooldown, manual reapplication");
      if (!macName || macName === discoveryName(currentMac)) throw Error("trusted name missing");
      await pushString("🙂".repeat(16000),ctrl);
      await wait(()=>!pendingPush && clips[0]?.text==="🙂".repeat(16000),"Unicode limit");
      await pushString("force-failure",ctrl);
      await wait(()=>!pendingPush,"negative ack");
      if (!toastEl.textContent.includes("无法写入")) throw Error("false positive");
      await pushString("QA isolated text",ctrl);
      await wait(()=>!pendingPush && clips[0]?.text==="QA isolated text","text ack");
      if (!toastEl.textContent.includes("已复制")) throw Error("missing copy ack");
      await report("PASS positive and negative Mac receipts");
      const sample = new Uint8Array(64002).fill(1);
      for (let n=1;n<=${voices};n++) {
        dict.send("hold");
        await upload(sample,false,false,false);
        await wait(()=>!finishing,"dictation "+n);
        if(statusTitle.textContent!=="QA-"+n)throw Error("session "+n+" "+statusTitle.textContent);
      }
      await report("PASS PCM sessions "+${voices});
      const canvas=document.createElement("canvas");
      canvas.width=960;canvas.height=640;
      const ctx=canvas.getContext("2d"), frame=ctx.createImageData(960,640);
      for (let i=0;i<frame.data.length;i+=65536) crypto.getRandomValues(frame.data.subarray(i,i+65536));
      for(let i=3;i<frame.data.length;i+=4)frame.data[i]=255;
      ctx.putImageData(frame,0,0);
      const data=new Uint8Array(await (await new Promise(r=>canvas.toBlob(r))).arrayBuffer());
      if(data.length<1000000) throw Error("fixture too small");
      const digest = async bytes=>new Uint8Array(await crypto.subtle.digest("SHA-256",bytes)).join(",");
      const hash = await digest(data);
      for(let i=0;i<${images};i++){
        const before=clips.map(c=>c.id);
        await pushClip("image",data,ctrl);
        await wait(()=>!pendingPush && clips.filter(c=>!before.includes(c.id)).length>=2,"upload "+i,40000);
        // The Mac driver re-exports the isolated pasteboard under its own ID.
        const item=clips.find(c=>!before.includes(c.id) && c.origin==="mac");
        if(!item || !Number.isSafeInteger(item.id) || !clips.every(c=>Number.isSafeInteger(c.id))) throw Error("invalid clipboard IDs");
        requestImage(item.id);
        await wait(()=>!incoming,"image download");
        if(!previews.has(item.id) || await digest(await previews.get(item.id).blob.arrayBuffer())!==hash)
          throw Error("image mismatch "+i);
        if((i+1)%10===0)await report("images "+(i+1)+" bytes "+data.length);
      }
      await report("PASS images "+${images});
      for(let i=0;i<${reconnects};i++){
        const previous=pc;
        await connectLan(true);
        await wait(()=>pc!==previous && authState==="trusted" && ctrl?.readyState==="open","connect "+i,35000);
        if((i+1)%10===0)await report("reconnects "+(i+1));
      }
      await report("PASS reconnects "+${reconnects});
      await report("DONE");
    }catch(e){await report("FAIL "+e.message+" "+e.stack)}
  })();`;
const app=fs.readFileSync(root+"website/public/m/app.js","utf8").replace(/\}\)\(\);\s*$/,()=>exercise+"\n})();");
const server=http.createServer(async(req,res)=>{
  const chunks=[]; for await(const part of req)chunks.push(part);
  const body=Buffer.concat(chunks);
  if(req.url==="/report"){
    const msg=body.toString();
    console.log(new Date().toISOString(),msg);
    res.end("ok");
    if(msg.startsWith("FAIL") || msg==="DONE") finish(msg==="DONE");
    return;
  }
  if(req.url.startsWith("/api/rtc/")){
    const r=await room.fetch(new Request(url+req.url,{method:req.method,body:body.length?body:undefined}));
    res.writeHead(r.status,{"content-type":"application/json"}); res.end(await r.text());return;
  }
  if(req.url==="/m/"){
    const page=await worker.fetch(new Request(url+req.url), {
      ASSETS:{fetch:async()=>new Response(fs.readFileSync(root+"website/public/m/index.html"))}
    });
    res.writeHead(page.status,Object.fromEntries(page.headers));
    res.end(await page.text());return;
  }
  if(req.url==="/m/app.js"){res.setHeader("Content-Type","text/javascript");res.end(app);return}
  if(req.url==="/m/styles.css"){res.setHeader("Content-Type","text/css");res.end(fs.readFileSync(root+"website/public/m/styles.css"));return}
  res.writeHead(404);res.end();
});
await new Promise(resolve=>server.listen(0,"127.0.0.1",resolve));
const url="http://127.0.0.1:"+server.address().port;
fs.mkdirSync(temp+"/bin");
fs.symlinkSync("/usr/bin/python3",temp+"/bin/python3.13");
fs.writeFileSync(temp+"/mobile_server.py",`import sys,os,json,time
print(json.dumps({"event":"listening"}),flush=True)
if not os.path.exists("crashed"):
    open("crashed","w").close()
    time.sleep(0.4)
    print(json.dumps({"event":"error","message":"QA test crash"}),flush=True)
    time.sleep(0.2)
    sys.exit(1)
for line in sys.stdin: pass
`);
fs.writeFileSync(temp+"/subpulse-webrtc",`#!/bin/sh
exec "${build}/bridge" -pairing-dir "${temp}" -signal-url "${url}" "$@"
`,{mode:0o700});
driver=spawn(build+"/harness",[],{cwd:temp,stdio:"inherit",env:{...process.env,SUBPULSE_PAIRING_DIR:temp,SUBPULSE_TEST_RUNTIME:temp,SUBPULSE_ENABLE_WEBRTC:"1",SUBPULSE_TEST_REAPPLY:"1"}});
driver.on("exit",code=>{if(!done){console.error("driver exited",code);finish(false)}});
setTimeout(()=>{
  chrome=spawn(process.env.CHROME_BIN||"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",[
    "--headless","--disable-background-networking","--no-first-run","--no-default-browser-check",
    "--user-data-dir="+temp+"/profile",url+"/m/"],{stdio:"ignore"});
},1200);
setTimeout(()=>finish(false),1800000);
