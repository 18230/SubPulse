"""Exercise LAN clipboard requests over isolated loopback TLS, with no real pairing files."""
import asyncio
import json
import os
from pathlib import Path
import secrets
import ssl
import sys
import tempfile
import unittest
from unittest.mock import patch

from websockets.asyncio.client import connect

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "engine"))
import mobile_server as mobile


class ClipboardTest(unittest.IsolatedAsyncioTestCase):
    async def test_unicode_limits_and_history(self):
        events = asyncio.Queue()
        loop = asyncio.get_running_loop()
        serve = mobile.serve
        servers = []

        def local_server(handler, host, port, **opts):
            servers.append(serve(handler, "127.0.0.1", 0, **opts))
            return servers[0]

        async def event(name):
            while True:
                kind, fields = await asyncio.wait_for(events.get(), 3)
                if kind == name:
                    return fields

        reader, writer = os.pipe()
        with (tempfile.TemporaryDirectory() as root, os.fdopen(reader, "rb") as source,
              os.fdopen(writer, "wb", buffering=0) as commands,
              patch.dict(os.environ, SUBPULSE_PAIRING_DIR=root),
              patch.object(sys, "stdin", source),
              patch.object(loop, "create_datagram_endpoint", side_effect=OSError()),
              patch.object(mobile, "emit", lambda name, **fields: events.put_nowait((name, fields))),
              patch.object(mobile, "serve", local_server)):
            task = asyncio.create_task(mobile.run("192.168.1.2"))
            try:
                await event("listening")
                await event("devices")
                port = servers[0].server.sockets[0].getsockname()[1]
                url = f"wss://127.0.0.1:{port}"
                creds = json.loads((Path(root) / "mobile.json").read_text())
                tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
                tls.load_verify_locations(cadata=creds["cert"])
                tls.check_hostname = False
                token = "v2_" + secrets.token_urlsafe(32)
                async with connect(url + "/check", ssl=tls, proxy=None) as ws:
                    await ws.send(token)
                    self.assertEqual(json.loads(await ws.recv())["type"], "pending")
                device = (await event("devices"))["pending"][0]["id"]
                commands.write((json.dumps(dict(type="device", action="allow", id=device)) + "\n").encode())
                self.assertEqual((await event("devices"))["trusted"][0]["id"], device)
                async with connect(url + "/clipboard", ssl=tls, proxy=None) as ws:
                    await ws.send(token)

                    async def request(**data):
                        await ws.send(json.dumps(data))
                        return json.loads(await asyncio.wait_for(ws.recv(), 3))

                    limit = "🙂" * 16000
                    for op in ("push", "pin", "deliver"):
                        for text, message in ((limit + "a", "16000"), ("e\u0301" * 8001, "16000"),
                                              ("\ud800", "无效字符"), (None, "空文本"),
                                              (False, "类型错误"), (123, "类型错误")):
                            reply = await request(op=op, kind="text", text=text, original=None)
                            self.assertEqual(reply["type"], op + "_error")
                            self.assertIn(message, reply["message"])
                        reply = await request(op=op, kind="text", text=limit, original=None)
                        self.assertEqual(reply["type"], op + "_ok")
                        payload = await event("clip_" + op)
                        self.assertEqual(payload["text"], limit)
                        if op == "pin":
                            self.assertEqual(payload["original"], "")
                    reply = await request(op="pin", text="hi", original=[])
                    self.assertEqual(reply["type"], "pin_error")
                    self.assertIn("类型错误", reply["message"])
                    items = (await request(op="list"))["items"]
                    self.assertEqual([c["text"] for c in items], [limit])
            finally:
                commands.close()
                await asyncio.wait_for(task, 5)


if __name__ == "__main__":
    unittest.main()
