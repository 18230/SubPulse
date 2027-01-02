"""One Android client over pinned TLS. stdin/stdout are private JSONL pipes to Swift."""
import asyncio
import base64
from collections import deque
from datetime import datetime, timedelta, timezone

import hashlib
import re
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


def host_platform(system: str) -> str:
    if system == "darwin":
        return "macos"
    if system == "win32":
        return "windows"
    if system.startswith("linux"):
        return "linux"
    return "unknown"


HOST_PLATFORM = host_platform(sys.platform)
PORT = 49832
DISCOVERY_PORT = 49833
DISCOVERY_MAGIC = b"SUBPULSE_DISCOVER_V1"
MAX_CLIPS = 10
MAX_CLIP_TEXT = 16_000  # Unicode code points
MAX_CLIP_IMAGE_BYTES = 10 * 1024 * 1024
IMAGE_CHUNK_BYTES = 65536
MAX_DICTATION_BYTES = 300 * 32000


def normalize_clip_fields(req):
    """Treat JSON null like an omitted field. Text operations still reject blank text."""
    for field in ("text", "original"):
        value = req.get(field)
        if value is None:
            req[field] = ""
        elif not isinstance(value, str):
            return "文本字段类型错误"
        elif len(value) > MAX_CLIP_TEXT:
            return "文字超过 16000 字，请分段发送"
        elif re.search(r"[\ud800-\udfff]", value):
            return "文本包含无效字符"
    return None


class DiscoveryProtocol(asyncio.DatagramProtocol):
    """Reply to private-LAN discovery probes with public connection information only."""

    def __init__(self, host: str, pin: str):
        self.host = host
        self.pin = pin.lower()
        self.pin_prefix = pin[:16].lower()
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
            "version": 2,
            "platform": HOST_PLATFORM,
        }).encode("utf-8")
        try:
            self.transport.sendto(payload, addr)
        except OSError:
            pass


def identity(directory, reset=False):
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    file = directory / "mobile.json"
    if not reset and file.exists():
        creds = json.loads(file.read_text())
        if "token" in creds:
            del creds["token"]
            save_json(file, creds)
        return creds
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(x509.NameOID.COMMON_NAME, "SubPulse")])
    now = datetime.now(timezone.utc)
    certificate = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                   .public_key(key.public_key()).serial_number(x509.random_serial_number())
                   .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=3650))
                   .sign(key, hashes.SHA256()))
    creds = dict(pin=certificate.fingerprint(hashes.SHA256()).hex(),
                 cert=certificate.public_bytes(serialization.Encoding.PEM).decode(),
                 key=key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                       serialization.NoEncryption()).decode())
    save_json(file, creds)
    return creds


def save_json(file, data):
    with tempfile.NamedTemporaryFile(mode="w", dir=file.parent, delete=False) as tmp:
        json.dump(data, tmp)
    os.replace(tmp.name, file)


class Devices:
    def __init__(self, root, pin):
        self.file = root / "devices.json"
        self.pin = pin
        data = json.loads(self.file.read_text()) if self.file.exists() else {}
        self.trusted = data.get("trusted", {}) if data.get("pin") == pin else {}
        self.pending = {}
        self.denied = {}
        self.connections = {}

    def publish(self):
        emit("devices", trusted=list(self.trusted.values()),
             pending=[item for item, _ in self.pending.values()])

    def request(self, device, name, ip, manual):
        now = time.monotonic()
        self.denied = {k: t for k, t in self.denied.items() if t > now}
        if device in self.denied and not manual:
            return "denied"
        self.denied.pop(device, None)
        label = "".join(c for c in name[:40] if c.isalnum() or c in " -_.").strip() or "Android"
        item = dict(id=device, name=label, ip=ip)
        if device in self.pending or len(self.pending) < 5:
            changed = self.pending.get(device, (None,))[0] != item
            self.pending[device] = (item, now + 45)
            if changed:
                self.publish()
            return "pending"
        return "busy"

    async def expire(self):
        while True:
            await asyncio.sleep(5)
            expired = [k for k, (_, until) in self.pending.items() if until < time.monotonic()]
            for key in expired:
                del self.pending[key]
            if expired:
                self.publish()

    async def decide(self, msg):
        key = msg.get("id")
        action = msg.get("action")
        if action == "revoke" and key in self.trusted:
            del self.trusted[key]
        elif action in ("allow", "deny") and key in self.pending:
            item, until = self.pending.pop(key)
            if action == "allow" and until > time.monotonic():
                self.trusted[key] = item
        else:
            return
        save_json(self.file, dict(pin=self.pin, trusted=self.trusted))
        if key not in self.trusted:
            self.denied[key] = time.monotonic() + 600
            for ws, owner in list(self.connections.items()):
                if owner == key:
                    ws.transport.abort()
        self.publish()



def emit(event, **data):
    print(json.dumps(dict(event=event, **data)), flush=True)


async def run(host, reset=False, allow_input_default=False):
    ip = ipaddress.IPv4Address(host)
    if not ip.is_private or ip.is_loopback or ip.is_unspecified:
        raise ValueError("请选择局域网地址")
    root = Path(os.environ.get("SUBPULSE_PAIRING_DIR", Path.home() / "Library/Application Support/SubPulse/Pairing"))
    clips_dir = root / "clips"
    clips_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    clips_dir_resolved = clips_dir.resolve()
    for stale in clips_dir.glob("*.png"):
        try:
            stale.unlink()
        except OSError:
            pass
    creds = identity(root, reset)
    devices = Devices(root, creds["pin"])
    tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    tls.minimum_version = ssl.TLSVersion.TLSv1_2
    with tempfile.NamedTemporaryFile(mode="w", dir=root) as f:
        f.write(creds["cert"] + creds["key"])
        f.flush()
        tls.load_cert_chain(f.name)
    active = None
    generation = 0
    allow_input = allow_input_default
    clips = deque()
    epoch = secrets.token_hex(12)
    revision = 0
    pending_replies = {}

    async def ask_mac(event, **payload):
        request = secrets.token_hex(16)
        future = asyncio.get_running_loop().create_future()
        pending_replies[request] = future
        try:
            emit(event, request=request, **payload)
            return await asyncio.wait_for(future, timeout=2)
        except TimeoutError:
            return {}
        finally:
            pending_replies.pop(request, None)

    target_label = ""
    translate_enabled = False

    # Older clients use named commands. Normalize both formats to the same flags.
    legacy_finish = {
        "finish": (),
        "finish_return": ("return",),
        "finish_clipboard": ("clip",),
        "finish_clipboard_return": ("clip", "return"),
    }

    def parse_finish(cmd):
        flags = legacy_finish.get(cmd)
        if flags is None:
            if not cmd.startswith("finish+"):
                return None
            flags = set(cmd[7:].split("+"))
            if not flags <= {"clip", "return", "translate"}:
                return None
        return ("return" in flags, "clip" in flags, "translate" in flags)

    def changed(entry):
        nonlocal revision
        revision += 1
        entry["rev"] = revision

    def append_clip(entry):
        while len(clips) >= MAX_CLIPS:
            drop_clip_file(clips.popleft())
        changed(entry)
        clips.append(entry)

    def drop_clip_file(entry):
        path = entry.get("path")
        if path:
            try:
                Path(path).unlink(missing_ok=True)
            except OSError:
                pass

    def public_clip(entry):
        if entry["kind"] == "text":
            out = {
                "id": entry["id"],
                "kind": "text",
                "source": entry.get("source", "mac"),
                "text": entry["text"],
                "translated": entry.get("translated", False),
                "ts": entry["ts"],
            }
            if entry.get("original"):
                out["original"] = entry["original"]
            return out
        return {
            "id": entry["id"],
            "kind": "image",
            "source": entry.get("source", "mac"),
            "mime": entry.get("mime", "image/png"),
            "bytes": entry.get("bytes", 0),
            "width": entry.get("width", 0),
            "height": entry.get("height", 0),
            "ts": entry["ts"],
        }

    def store_clip(msg):
        try:
            cid = int(msg["id"])
        except (KeyError, TypeError, ValueError):
            return
        kind = msg.get("kind")
        ts = int(msg.get("ts") or time.time())
        if kind == "text":
            text = str(msg.get("text", ""))[:MAX_CLIP_TEXT]
            if not text:
                return
            entry = {
                "id": cid,
                "kind": "text",
                "source": str(msg.get("source") or "mac"),
                "text": text,
                "original": str(msg.get("original", ""))[:MAX_CLIP_TEXT],
                "translated": msg.get("translated") is True,
                "ts": ts,
            }
        elif kind == "image":
            raw_path = msg.get("path", "")
            try:
                resolved = Path(raw_path).resolve()
                if resolved.parent != clips_dir_resolved or resolved.suffix.lower() != ".png" or not resolved.is_file():
                    return
                size = resolved.stat().st_size
                if size <= 0 or size > MAX_CLIP_IMAGE_BYTES:
                    return
            except OSError:
                return
            entry = {
                "id": cid,
                "kind": "image",
                "source": str(msg.get("source") or "mac"),
                "mime": "image/png",
                "bytes": size,
                "width": int(msg.get("width") or 0),
                "height": int(msg.get("height") or 0),
                "ts": ts,
                "path": str(resolved),
            }
        else:
            return
        append_clip(entry)

    async def receive(ws):
        nonlocal active, generation, translate_enabled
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
            if not isinstance(auth, str) or not re.fullmatch(r"v2_[a-zA-Z0-9_-]{43}", auth):
                await ws.close(4001, "pair again")
                return
            device = hashlib.sha256((creds["pin"] + auth).encode()).hexdigest()
            if device not in devices.trusted:
                if ws.request.path == "/check":
                    headers = ws.request.headers
                    state = devices.request(device, headers.get("X-Device", ""), str(peer),
                                            headers.get("X-Request") == "1")
                    await ws.send(json.dumps({"type": state, "platform": HOST_PLATFORM}))
                else:
                    await ws.close(4005, "authorization required")
                return
            devices.connections[ws] = device
            if ws.request.path == "/check":
                emit("seen", peer=str(peer))
                await ws.send(json.dumps({
                    "type": "ok", "platform": HOST_PLATFORM,
                    "translateEnabled": translate_enabled,
                    "targetLabel": target_label,
                }))
                return
            if ws.request.path == "/clipboard":
                emit("seen", peer=str(peer))
                while True:
                    raw = await asyncio.wait_for(ws.recv(), timeout=8)
                    if device not in devices.trusted or not isinstance(raw, str):
                        break
                    try:
                        req = json.loads(raw)
                    except json.JSONDecodeError:
                        break
                    if not isinstance(req, dict):
                        break
                    op = req.get("op")
                    if op in ("push", "pin", "deliver"):
                        error = normalize_clip_fields(req)
                        if error:
                            await ws.send(json.dumps({"type": op + "_error", "message": error}))
                            continue
                    if op == "list":
                        try:
                            since = int(req.get("since") or 0) if req.get("epoch") == epoch else 0
                        except (TypeError, ValueError):
                            since = 0
                        latest_id = clips[-1]["id"] if clips else 0
                        items = [public_clip(c) for c in clips if c["rev"] > since]
                        await ws.send(json.dumps({"type": "clips", "latestId": latest_id, "items": items, "epoch": epoch, "revision": revision}))
                    elif op == "current":
                        # Only an explicit attachment request reads and freezes clipboard contents.
                        reply = {}
                        if req.get("capture") is True and allow_input:
                            reply = await ask_mac("capture_clip", device=device)
                        if device not in devices.trusted:
                            return
                        await ws.send(json.dumps({
                            "type": "current", "kind": reply.get("kind", "none"),
                            "preview": reply.get("preview", ""), "snapshot": reply.get("snapshot", ""),
                            "targetLabel": target_label,
                            "translateEnabled": translate_enabled,
                        }))
                    elif op == "set_translate":
                        translate_enabled = req.get("enabled") is True
                        emit("set_translate", enabled=translate_enabled)
                        await ws.send(json.dumps({
                            "type": "translate_state",
                            "enabled": translate_enabled,
                            "targetLabel": target_label,
                        }))
                    elif op == "release":
                        token = req.get("snapshot")
                        if isinstance(token, str) and re.fullmatch("[a-f0-9]{32}", token):
                            emit("release_clip", device=device, snapshot=token)
                        await ws.send('{"type":"released"}')
                    elif op == "image":
                        try:
                            target_id = int(req.get("id") or 0)
                        except (TypeError, ValueError):
                            target_id = 0
                        entry = next((c for c in clips if c["id"] == target_id and c["kind"] == "image"), None)
                        if entry is None:
                            await ws.send(json.dumps({"type": "img_error", "id": target_id, "message": "图片已过期"}))
                            continue
                        try:
                            data = Path(entry["path"]).read_bytes()
                        except OSError:
                            await ws.send(json.dumps({"type": "img_error", "id": target_id, "message": "图片已失效"}))
                            continue
                        await ws.send(json.dumps({"type": "img_start", "id": target_id, "mime": "image/png", "bytes": len(data)}))
                        for offset in range(0, len(data), IMAGE_CHUNK_BYTES):
                            if device not in devices.trusted:
                                return
                            await ws.send(data[offset:offset + IMAGE_CHUNK_BYTES])
                            await asyncio.sleep(0)
                        await ws.send(json.dumps({"type": "img_end", "id": target_id}))
                    elif op == "push":
                        kind = req.get("kind")
                        try:
                            cid = int(req.get("id") or int(time.time() * 1000))
                        except (TypeError, ValueError):
                            cid = int(time.time() * 1000)
                        if clips and cid <= clips[-1]["id"]:
                            cid = clips[-1]["id"] + 1
                        ts = int(req.get("ts") or time.time())
                        if kind == "text":
                            text = req.get("text", "")
                            if not text.strip():
                                await ws.send(json.dumps({"type": "push_error", "message": "空文本"}))
                                continue
                            entry = {
                                "id": cid,
                                "kind": "text",
                                "source": "phone",
                                "text": text,
                                "original": "",
                                "translated": False,
                                "ts": ts,
                            }
                            append_clip(entry)
                            emit("clip_push", id=cid, kind="text", text=text, ts=ts)
                            await ws.send(json.dumps({"type": "push_ok", "id": cid, "kind": "text", "ts": ts}))
                        else:
                            await ws.send(json.dumps({"type": "push_error", "message": "不支持的类型"}))
                    elif op == "push_img_start":
                        try:
                            cid = int(req.get("id") or int(time.time() * 1000))
                            expected = int(req.get("bytes") or 0)
                        except (TypeError, ValueError):
                            await ws.send(json.dumps({"type": "push_error", "message": "参数错误"}))
                            continue
                        if expected <= 0 or expected > MAX_CLIP_IMAGE_BYTES:
                            await ws.send(json.dumps({"type": "push_error", "message": "图片过大或为空"}))
                            continue
                        if clips and cid <= clips[-1]["id"]:
                            cid = clips[-1]["id"] + 1
                        ts = int(req.get("ts") or time.time())
                        buf = bytearray()
                        failed = False
                        while True:
                            chunk = await asyncio.wait_for(ws.recv(), timeout=10)
                            if device not in devices.trusted:
                                return
                            if isinstance(chunk, bytes):
                                if len(buf) + len(chunk) > MAX_CLIP_IMAGE_BYTES:
                                    failed = True
                                    break
                                buf.extend(chunk)
                            elif isinstance(chunk, str):
                                try:
                                    ctrl = json.loads(chunk)
                                except json.JSONDecodeError:
                                    failed = True
                                    break
                                if ctrl.get("op") == "push_img_end":
                                    break
                                failed = True
                                break
                        if failed or len(buf) != expected:
                            await ws.send(json.dumps({"type": "push_error", "message": "图片接收失败"}))
                            continue
                        dest = clips_dir / f"{cid}.png"
                        try:
                            dest.write_bytes(bytes(buf))
                            os.chmod(dest, 0o600)
                        except OSError:
                            await ws.send(json.dumps({"type": "push_error", "message": "图片写入失败"}))
                            continue
                        entry = {
                            "id": cid,
                            "kind": "image",
                            "source": "phone",
                            "mime": "image/png",
                            "bytes": len(buf),
                            "width": int(req.get("width") or 0),
                            "height": int(req.get("height") or 0),
                            "ts": ts,
                            "path": str(dest.resolve()),
                        }
                        append_clip(entry)
                        emit("clip_push", id=cid, kind="image", path=str(dest.resolve()), bytes=len(buf),
                             width=entry["width"], height=entry["height"], ts=ts)
                        await ws.send(json.dumps({"type": "push_ok", "id": cid, "kind": "image", "bytes": len(buf), "ts": ts}))
                    elif op == "pin":
                        text = req.get("text", "")
                        original = req.get("original", "")
                        if not text.strip():
                            await ws.send(json.dumps({"type": "pin_error", "message": "空文本"}))
                            continue
                        emit("clip_pin", text=text, original=original)
                        await ws.send(json.dumps({"type": "pin_ok"}))
                    elif op == "unpin":
                        emit("clip_unpin")
                        await ws.send(json.dumps({"type": "pin_ok"}))
                    elif op == "key":
                        key = req.get("key")
                        if not allow_input:
                            await ws.send(json.dumps({"type": "key_error", "message": "请先在电脑端允许语音输入"}))
                            continue
                        if key not in ("undo", "backspace", "return"):
                            await ws.send(json.dumps({"type": "key_error", "message": "不支持的按键"}))
                            continue
                        reply = await ask_mac("remote_key", key=key, deadline=time.time() + 1.8)
                        if reply.get("ok") is True:
                            await ws.send(json.dumps({"type": "key_ok", "key": key}))
                        else:
                            await ws.send(json.dumps({"type": "key_error",
                                                      "message": reply.get("message", "电脑未确认按键，请检查输入框")}))
                    elif op == "deliver":
                        kind = req.get("kind")
                        if kind == "text":
                            text = req.get("text", "")
                            if not text.strip():
                                await ws.send(json.dumps({"type": "deliver_error", "message": "空文本"}))
                                continue
                            already_translated = req.get("translated") is True
                            emit("clip_deliver", kind="text", text=text, translated=already_translated)
                            await ws.send(json.dumps({"type": "deliver_ok"}))
                        elif kind == "image":
                            try:
                                target_id = int(req.get("id") or 0)
                            except (TypeError, ValueError):
                                target_id = 0
                            entry = next((c for c in clips if c["id"] == target_id and c["kind"] == "image"), None)
                            if entry is None:
                                await ws.send(json.dumps({"type": "deliver_error", "message": "图片已过期"}))
                                continue
                            emit("clip_deliver", kind="image", path=entry["path"], bytes=entry.get("bytes", 0))
                            await ws.send(json.dumps({"type": "deliver_ok"}))
                        else:
                            await ws.send(json.dumps({"type": "deliver_error", "message": "不支持的类型"}))
                    else:
                        break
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
            await ws.send(json.dumps({"type": "ready", "supportsReturn": mode == "dictation",
                                      "supportsSnapshot": mode == "dictation",
                                      "supportsClipboard": mode == "dictation",
                                      "supportsClipboardReturn": mode == "dictation",
                                      "supportsTranslate": mode == "dictation",
                                      "targetLabel": target_label,
                                      "translateEnabled": translate_enabled,
                                      "supportsBatch": mode == "dictation", "supportsBatchLength": mode == "dictation"}))
            first = True
            # Allow a bounded startup burst for audio recorded during the TLS handshake.
            burst = 85 if mode == "dictation" else 40
            credit = burst
            last = time.monotonic()
            while True:
                frame = await asyncio.wait_for(ws.recv(), timeout=6)
                if device not in devices.trusted:
                    return
                if mode == "dictation" and first and frame == "hold":
                    # The phone sends only a control frame while held. Do not expose an
                    # interrupted upload to recognition, even if some chunks arrived.
                    pcm = bytearray()
                    deadline = time.monotonic() + 330
                    while True:
                        part = await asyncio.wait_for(ws.recv(), timeout=deadline - time.monotonic())
                        if device not in devices.trusted or not allow_input:
                            return
                        if isinstance(part, str):
                            action, sep, size = part.partition(":")
                            action, marker, snapshot = action.partition("@")
                            parsed = parse_finish(action)
                            if parsed is None or (marker and (not parsed[1] or not re.fullmatch("[a-f0-9]{32}", snapshot))):
                                await ws.close(4003, "invalid finish")
                                return
                            if sep and size != str(len(pcm)):
                                await ws.send(json.dumps({"type": "finished", "outcome": "failed",
                                                         "message": "录音接收不完整，未输入或回车"}))
                                return
                            break
                        if (not isinstance(part, bytes) or not 0 < len(part) <= 32000
                                or len(part) % 2 or len(pcm) + len(part) > MAX_DICTATION_BYTES):
                            await ws.close(4003, "invalid recording")
                            return
                        if not pcm:
                            deadline = time.monotonic() + 30
                        pcm.extend(part)
                    # Options must precede the first audio segment, even on a long hold.
                    emit("options", session=generation, device=device, snapshot=snapshot,
                         pressReturn=parsed[0], attachClipboard=parsed[1], translate=parsed[2])
                    for start in range(0, len(pcm), 32000):
                        emit("pcm", session=generation, data=base64.b64encode(pcm[start:start+32000]).decode())
                        await asyncio.sleep(0)
                    emit("finish", session=generation)
                    await asyncio.wait_for(ws.wait_closed(), timeout=60 + len(pcm) // 64000)
                    break
                first = False
                if mode == "dictation" and isinstance(frame, str):
                    parsed = parse_finish(frame)
                    if parsed is not None:
                        if parsed[1] or parsed[2]:
                            await ws.send(json.dumps({"type": "finished", "outcome": "failed",
                                                      "message": "请更新手机端后再附加或翻译，未输入或回车"}))
                            break
                        emit("options", session=generation, pressReturn=parsed[0])
                        emit("finish", session=generation)
                        await asyncio.wait_for(ws.wait_closed(), timeout=15)
                        break
                if not isinstance(frame, bytes) or len(frame) != 1280:
                    await ws.close(4003, "expected 40ms PCM16 mono")
                    break
                now = time.monotonic()
                credit = min(burst, credit + (now - last) * 28) - 1
                last = now
                if credit < 0:
                    await ws.close(4003, "rate")
                    break
                emit("pcm", session=generation, data=base64.b64encode(frame).decode())
        except (TimeoutError, ConnectionClosed):
            pass
        finally:
            devices.connections.pop(ws, None)
            if active is ws:
                active = None
                emit("disconnected", session=generation)

    expiry_task = asyncio.create_task(devices.expire())
    discovery_transport = None
    try:
        loop = asyncio.get_running_loop()
        discovery_transport, _ = await loop.create_datagram_endpoint(
            lambda: DiscoveryProtocol(host, creds["pin"]),
            local_addr=("0.0.0.0", DISCOVERY_PORT),
            allow_broadcast=True,
        )
    except OSError:
        discovery_transport = None

    try:
        async with serve(receive, host, PORT, ssl=tls, compression=None, origins=[None],
                         ping_interval=3, ping_timeout=3, close_timeout=2, max_size=524288, max_queue=10):
            emit("listening")
            devices.publish()
            reader = asyncio.StreamReader(limit=1024 * 1024)
            await asyncio.get_running_loop().connect_read_pipe(lambda: asyncio.StreamReaderProtocol(reader), sys.stdin)
            while line := await reader.readline():
                msg = json.loads(line)
                if msg.get("type") == "device":
                    await devices.decide(msg)
                    continue
                if msg.get("type") == "allowInput":
                    allow_input = msg.get("enabled") is True
                    if not allow_input and active is not None and active.request.path == "/dictation":
                        await active.close(4004, "voice input disabled")
                    continue
                if msg.get("type") == "clip":
                    store_clip(msg)
                    continue
                if msg.get("type") == "reply":
                    future = pending_replies.get(msg.get("request"))
                    if future is not None and not future.done():
                        future.set_result(msg)
                    continue
                if msg.get("type") == "target_label":
                    lbl = str(msg.get("label", "")).strip()[:12]
                    if lbl:
                        target_label = lbl
                    continue
                if msg.get("type") == "translate_enabled":
                    translate_enabled = msg.get("enabled") is True
                    continue
                if msg.get("type") == "clip_update":
                    try:
                        cid = int(msg["id"])
                    except (KeyError, TypeError, ValueError):
                        continue
                    for entry in clips:
                        if entry["id"] == cid and entry["kind"] == "text":
                            new_text = str(msg.get("text", ""))[:MAX_CLIP_TEXT]
                            if new_text:
                                changed(entry)
                                entry["text"] = new_text
                                entry["original"] = str(msg.get("original", ""))[:MAX_CLIP_TEXT]
                                entry["translated"] = msg.get("translated") is True
                            break
                    continue
                if msg.get("session") == generation and active is not None:
                    try:
                        if msg.get("type") == "busy":
                            await active.close(4002, "busy")
                        else:
                            await active.send(line.decode().strip())
                    except ConnectionClosed:
                        pass
    finally:
        expiry_task.cancel()
        if discovery_transport is not None:
            discovery_transport.close()
        while clips:
            drop_clip_file(clips.popleft())
        for stale in clips_dir.glob("*.png"):
            try:
                stale.unlink()
            except OSError:
                pass


if __name__ == "__main__":
    try:
        asyncio.run(run(sys.argv[1], "--reset" in sys.argv, "--allow-input" in sys.argv))
    except Exception as exc:
        emit("error", message=str(exc)[:180])
        sys.exit(1)
