"""Run while the local --mobile test coordinator is listening (no phone connected)."""
import asyncio
import json
import os
import ssl
import sys
import wave
from pathlib import Path

from websockets.asyncio.client import connect
from websockets.exceptions import ConnectionClosed

creds = json.loads((Path(os.environ["SUBPULSE_PAIRING_DIR"]) / "mobile.json").read_text())
context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
context.load_verify_locations(cadata=creds["cert"])
context.check_hostname = False
url = f"wss://{sys.argv[1]}:49832"
sample = Path(__file__).resolve().parents[1] / "android/app/src/main/res/raw/example.wav"


async def main():
    async with connect(url + "/check", ssl=context, proxy=None) as ws:
        await ws.send("wrong-token")
        try:
            await ws.recv()
            raise AssertionError("missing authentication")
        except ConnectionClosed as e:
            assert e.rcvd.code == 4001
    for _ in range(20):
        async with connect(url + "/check", ssl=context, proxy=None) as ws:
            await ws.send(os.environ["SUBPULSE_TEST_DEVICE"])
            result = json.loads(await ws.recv())["type"]
            if result == "ok":
                break
            assert result == "pending"
        await asyncio.sleep(0.1)
    else:
        raise AssertionError("device approval timed out")
    async with connect(url + ("/microphone" if "--mic" in sys.argv else "/audio"), ssl=context, proxy=None) as ws:
        await ws.send(os.environ["SUBPULSE_TEST_DEVICE"])
        assert json.loads(await ws.recv())["type"] == "ready"
        async with connect(url + "/audio", ssl=context, proxy=None) as other:
            await other.send(os.environ["SUBPULSE_TEST_DEVICE"])
            try:
                await other.recv()
                raise AssertionError("missing session isolation")
            except ConnectionClosed as e:
                assert e.rcvd.code == 4002
        with wave.open(str(sample)) as f:
            assert f.getframerate() == 16000 and f.getnchannels() == 1
            data = f.readframes(f.getnframes()) + bytes(64000)
        for start in range(0, len(data), 1280):
            await ws.send(data[start:start+1280].ljust(1280,b'\x00'))
            await asyncio.sleep(.04)
        finals = []
        while True:
            try:
                item = json.loads(await asyncio.wait_for(ws.recv(), 2))
                assert "--mac-only" not in sys.argv, "Mac-only mode sent a phone caption"
                print(item["id"], item["final"], item["text"])
                if item["final"]:
                    finals.append(item["text"])
            except TimeoutError:
                break
        if "--mac-only" not in sys.argv:
            assert finals and "天气" in "".join(finals)
    # Each reconnection must start with a fresh session. Non-PCM frames must end it.
    for bad_frame in (b"short", "unexpected"):
        await asyncio.sleep(.2)
        async with connect(url + "/audio", ssl=context, proxy=None) as ws:
            await ws.send(os.environ["SUBPULSE_TEST_DEVICE"])
            assert json.loads(await ws.recv())["type"] == "ready"
            await ws.send(bad_frame)
            try:
                await ws.recv()
                raise AssertionError("invalid frame accepted")
            except ConnectionClosed as e:
                assert e.rcvd.code == 4003
    print("PASS: TLS, authorization, exclusive session, mono PCM, caption destination, reconnect, invalid frames")


asyncio.run(main())
