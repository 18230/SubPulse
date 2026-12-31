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
        assert ready["type"] == "ready" and ready["supportsReturn"]
        scenario = sys.argv[2]
        assert ready["supportsBatch"] and ready["supportsBatchLength"]
        await ws.send("hold")
        if scenario == "cancel":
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
        await ws.send(f"finish_return:{len(data)}" if scenario.startswith("return-") else "finish")
        count = 0
        while True:
            event = json.loads(await asyncio.wait_for(ws.recv(),10))
            assert event["type"] in ("input","finished")
            assert event["outcome"] == ("inserted" if scenario == "return-field" else "copied")
            if event["type"] == "finished" and scenario.startswith("return-"):
                assert ("已回车" if scenario == "return-field" else "未回车") in event["message"]
            if event["type"] == "finished":
                assert count > 0 and event.get("text")
                return
            assert event.get("text")
            count += 1

asyncio.run(main())
