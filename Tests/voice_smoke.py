"""Exercise dictation through the real server. The Swift harness supplies an isolated pasteboard."""
import asyncio
import json
import os
import ssl
import sys
import wave
from pathlib import Path

from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed

async def main():
    creds = json.loads((Path(os.environ["SUBPULSE_PAIRING_DIR"]) / "mobile.json").read_text())
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cadata=creds["cert"])
    ctx.check_hostname = False
    url = f"wss://{sys.argv[1]}:49832/dictation"
    async def control(**req):
        async with connect(url.replace("/dictation", "/clipboard"), ssl=ctx, proxy=None) as channel:
            await channel.send(os.environ["SUBPULSE_TEST_DEVICE"])
            await channel.send(json.dumps(req))
            return json.loads(await asyncio.wait_for(channel.recv(), 4))

    async with connect(url, ssl=ctx, proxy=None) as ws:
        await ws.send(os.environ["SUBPULSE_TEST_DEVICE"])
        if sys.argv[2] == "blocked":
            try:
                await ws.recv()
                raise AssertionError("dictation enabled without local consent")
            except ConnectionClosed as e:
                assert e.rcvd.code == 4004
            return
        ready = json.loads(await ws.recv())
        assert ready["type"] == "ready" and ready["supportsReturn"] and ready["supportsClipboard"] and ready["supportsClipboardReturn"] and ready["supportsTranslate"]
        scenario = sys.argv[2]
        assert ready["supportsBatch"] and ready["supportsBatchLength"]
        await ws.send("hold")
        if scenario == "cancel":
            assert (await control(op="key", key="return"))["type"] == "key_error"
            await asyncio.sleep(0.4)
            return
        if scenario == "return-incomplete":
            await ws.send(bytes(32000))
            await ws.send("finish_return:64000")
            event = json.loads(await asyncio.wait_for(ws.recv(), 5))
            assert event["type"] == "finished" and event["outcome"] == "failed"
            assert "不完整" in event["message"] and not event.get("text")
            print("PASS: truncated batch rejected before insertion and Return")
            return
        if scenario == "return-empty":
            for _ in range(12):
                await ws.send(bytes(32000))
            await ws.send("finish_return")
            event = json.loads(await asyncio.wait_for(ws.recv(), 5))
            assert event["type"] == "finished" and event["outcome"] == "empty"
            assert "未回车" in event["message"]
            return
        with wave.open("android/app/src/main/res/raw/example.wav") as f:
            data = f.readframes(f.getnframes())
        if scenario == "return-field":
            # A hold may exceed the old 6s stream timeout. An unfinished upload must not commit.
            await asyncio.sleep(6.2)
            data = bytes(32000 * 8) + data
        for start in range(0, len(data), 32000):
            await ws.send(data[start:start+32000])
        if scenario == "return-field":
            try:
                await asyncio.wait_for(ws.recv(), 0.2)
                raise AssertionError("dictation committed before finish")
            except TimeoutError:
                pass
        if scenario == "no-translation":
            await ws.send(f"finish+return+translate:{len(data)}")
            event = json.loads(await asyncio.wait_for(ws.recv(), 10))
            assert event["type"] == "finished" and event["outcome"] == "failed"
            assert "未输入或回车" in event["message"] and "weather" in event["text"].lower()
            print("PASS: unavailable translation preserves transcript without insertion or Return")
            return
        if scenario in ("clipboard", "clipboard-return", "translate-clip-return", "released-clip"):
            clip = await control(op="current", capture=True)
            assert clip["preview"] == "host clip note" and clip["snapshot"]
            token = clip["snapshot"]
            if scenario == "released-clip":
                assert (await control(op="release", snapshot=token))["type"] == "released"
        if scenario in ("missing-clip", "released-clip"):
            suffix = "" if scenario == "missing-clip" else "@" + token
            await ws.send(f"finish_clipboard_return{suffix}:{len(data)}")
            while True:
                event = json.loads(await asyncio.wait_for(ws.recv(), 10))
                if event["type"] == "finished":
                    assert event.get("text") and "未回车" in event["message"] and "剪贴板" in event["message"]
                    return
        if scenario == "clipboard":
            await ws.send(f"finish_clipboard@{token}:{len(data)}")
        elif scenario == "clipboard-return":
            await ws.send(f"finish_clipboard_return@{token}:{len(data)}")
        elif scenario == "translate-clip-return":
            await ws.send(f"finish+clip+return+translate@{token}:{len(data)}")
        else:
            await ws.send(f"finish_return:{len(data)}" if scenario.startswith("return-") else "finish")
        count = 0
        while True:
            event = json.loads(await asyncio.wait_for(ws.recv(),10))
            assert event["type"] in ("input","finished")
            assert event["outcome"] == ("inserted" if scenario in ("return-field", "clipboard", "clipboard-return", "translate-clip-return") else "copied")
            if event["type"] == "finished" and (scenario.startswith("return-") or scenario in ("clipboard-return", "translate-clip-return")):
                assert ("已回车" if scenario in ("return-field", "clipboard-return", "translate-clip-return") else "未回车") in event["message"]
            if event["type"] == "finished" and scenario in ("clipboard", "clipboard-return", "translate-clip-return"):
                assert "已附带剪贴板" in event["message"]
            if event["type"] == "finished":
                assert count > 0 and event.get("text")
                return
            assert event.get("text")
            count += 1

asyncio.run(main())
