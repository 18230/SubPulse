"""One Android client over pinned TLS. stdin/stdout are private JSONL pipes to Swift."""
import asyncio
import base64
from datetime import datetime, timedelta, timezone

import hmac
import ipaddress
import json
import os
from pathlib import Path
import secrets
import ssl
import sys
import tempfile
import time

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from websockets.asyncio.server import serve
from websockets.exceptions import ConnectionClosed

PORT = 49832
DISCOVERY_PORT = 49833
DISCOVERY_MAGIC = b"SUBPULSE_DISCOVER_V1"


class DiscoveryProtocol(asyncio.DatagramProtocol):
    """Reply to private-LAN discovery probes with connection credentials for zero-QR auto-connect."""

    def __init__(self, host: str, pin: str, token: str):
        self.host = host
        self.pin = pin.lower()
        self.pin_prefix = pin[:16].lower()
        self.token = token
        self.transport = None

    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data: bytes, addr):
        if not self.transport or len(data) > 64:
            return
        try:
            peer = ipaddress.IPv4Address(addr[0])
            if not peer.is_private or peer.is_unspecified:
                return
        except ValueError:
            return
        if data != DISCOVERY_MAGIC:
            prefix = DISCOVERY_MAGIC + b":"
            if not data.startswith(prefix):
                return
            requested = data[len(prefix):].decode("ascii", errors="ignore").strip().lower()
            if not requested or not self.pin_prefix.startswith(requested):
                return
        payload = json.dumps({
            "app": "subpulse",
            "host": self.host,
            "port": PORT,
            "pinPrefix": self.pin_prefix,
            "pin": self.pin,
            "token": self.token,
        }).encode("utf-8")
        try:
            self.transport.sendto(payload, addr)
        except OSError:
            pass


def identity(directory, reset=False):
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    file = directory / "mobile.json"
    if not reset and file.exists():
        return json.loads(file.read_text())
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "SubPulse")])
    now = datetime.now(timezone.utc)
    certificate = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                   .public_key(key.public_key()).serial_number(x509.random_serial_number())
                   .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=3650))
                   .sign(key, hashes.SHA256()))
    creds = dict(token=secrets.token_urlsafe(32), pin=certificate.fingerprint(hashes.SHA256()).hex(),
                 cert=certificate.public_bytes(serialization.Encoding.PEM).decode(),
                 key=key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                       serialization.NoEncryption()).decode())
    with tempfile.NamedTemporaryFile(mode="w", dir=directory, delete=False) as tmp:
        json.dump(creds, tmp)
    os.replace(tmp.name, file)
    return creds


def emit(event, **data):
    print(json.dumps(dict(event=event, **data)), flush=True)


async def run(host, reset=False, allow_input_default=False):
    ip = ipaddress.IPv4Address(host)
    if not ip.is_private or ip.is_loopback or ip.is_unspecified:
        raise ValueError("请选择局域网地址")
    root = Path.home() / "Library/Application Support/SubPulse/Pairing"
    creds = identity(root, reset)
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.minimum_version = ssl.TLSVersion.TLSv1_2
    with tempfile.NamedTemporaryFile(mode="w", dir=root) as f:
        f.write(creds["cert"] + creds["key"])
        f.flush()
        tls.load_cert_chain(f.name)
    active = None
    generation = 0
    allow_input = allow_input_default

    async def receive(ws):
        nonlocal active, generation
        try:
            try:
                peer = ipaddress.IPv4Address(ws.remote_address[0])
                if not peer.is_private or peer.is_unspecified:
                    await ws.close(4001, "lan only")
                    return
            except (TypeError, IndexError, ValueError):
                await ws.close(4001, "lan only")
                return
            auth = await asyncio.wait_for(ws.recv(), timeout=5)
            if not isinstance(auth, str) or not hmac.compare_digest(auth.encode(), creds["token"].encode()):
                await ws.close(4001, "pair again")
                return
            if ws.request.path == "/check":
                emit("seen", peer=str(peer))
                await ws.send('{"type":"ok"}')
                return
            mode = {"/audio": "system", "/microphone": "mic", "/dictation": "dictation"}.get(ws.request.path)
            if mode == "dictation" and not allow_input:
                await ws.close(4004, "enable voice input on Mac")
                return
            if mode is None or active is not None:
                await ws.close(4002, "busy")
                return
            active = ws
            generation += 1
            emit("connected", session=generation, mode=mode)
            await ws.send('{"type":"ready"}')
            start = time.monotonic()
            count = 0
            while True:
                frame = await asyncio.wait_for(ws.recv(), timeout=6)
                if mode == "dictation" and frame == "finish":
                    emit("finish", session=generation)
                    await asyncio.wait_for(ws.wait_closed(), timeout=15)
                    break
                if not isinstance(frame, bytes) or len(frame) != 1280:
                    await ws.close(4003, "expected 40ms PCM16 mono")
                    break
                count += 1
                if count > 40 + (time.monotonic() - start) * 28:
                    await ws.close(4003, "rate")
                    break
                emit("pcm", session=generation, data=base64.b64encode(frame).decode())
        except (TimeoutError, ConnectionClosed):
            pass
        finally:
            if active is ws:
                active = None
                emit("disconnected", session=generation)

    discovery_transport = None
    try:
        loop = asyncio.get_running_loop()
        discovery_transport, _ = await loop.create_datagram_endpoint(
            lambda: DiscoveryProtocol(host, creds["pin"], creds["token"]),
            local_addr=("0.0.0.0", DISCOVERY_PORT),
            allow_broadcast=True,
        )
    except OSError:
        discovery_transport = None

    try:
        async with serve(receive, host, PORT, ssl=tls, compression=None, origins=[None],
                         ping_interval=3, ping_timeout=3, close_timeout=2, max_size=2048, max_queue=10):
            emit("listening", qr=f"subpulse://{host}:{PORT}/{creds['pin']}/{creds['token']}")
            reader = asyncio.StreamReader()
            await asyncio.get_running_loop().connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
            while line := await reader.readline():
                msg = json.loads(line)
                if msg.get("type") == "allowInput":
                    allow_input = msg.get("enabled") is True
                    if not allow_input and active is not None and active.request.path == "/dictation":
                        await active.close(4004, "voice input disabled")
                    continue
                if msg.get("session") == generation and active is not None:
                    try:
                        await active.send(line.decode().strip())
                    except ConnectionClosed:
                        pass
    finally:
        if discovery_transport is not None:
            discovery_transport.close()


if __name__ == "__main__":
    try:
        asyncio.run(run(sys.argv[1], "--reset" in sys.argv, "--allow-input" in sys.argv))
    except Exception as exc:
        emit("error", message=str(exc)[:180])
        sys.exit(1)
