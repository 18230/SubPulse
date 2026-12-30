"""Exercise dictation through the real server. The Swift harness supplies an isolated pasteboard."""
import asyncio
import json
import ssl
import sys
import wave
from pathlib import Path

from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed

async def main():
    creds = json.loads((Path.home() / "Library/Application Support/SubPulse/Pairing/mobile.json").read_text())
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_verify_locations(cadata=creds["cert"])
    ctx.check_hostname = False
    url = f"wss://{sys.argv[1]}:49832/dictation"
    async with connect(url, ssl=ctx, proxy=None) as ws:
        await ws.send(creds["token"])
        if sys.argv[2] == "blocked":
            try:
                await ws.recv()
                raise AssertionError("dictation enabled without local consent")
            except ConnectionClosed as e:
                assert e.rcvd.code == 4004
            return
        assert json.loads(await ws.recv())["type"] == "ready"
        with wave.open("android/app/src/main/res/raw/example.wav") as f:
            data = f.readframes(f.getnframes())
        for start in range(0,len(data),1280):
            await ws.send(data[start:start+1280].ljust(1280,b'\x00'))
            await asyncio.sleep(.04)
        # Stop without trailing silence, while the final sentence is still active.
        await ws.send("finish")
        count = 0
        while True:
            event = json.loads(await asyncio.wait_for(ws.recv(),10))
            assert event["type"] in ("input","finished")
            assert "剪贴板" in event["message"]
            if event["type"] == "finished":
                assert count > 0 and event.get("text")
                return
            assert event.get("text")
            count += 1

asyncio.run(main())
