#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="${1:?Destination required}"
VERSION=3.13.14
DIST="$ROOT/.build/python-dist/cpython-$VERSION-macos-aarch64-none"
if [[ ! -x "$DIST/bin/python3.13" ]]; then
    uv python install --install-dir "$ROOT/.build/python-dist" --no-bin "$VERSION"
fi
SITE="$ROOT/engine/.venv/lib/python3.13/site-packages"
test -d "$SITE/mlx" || { echo 'Run scripts/setup_engine.sh first'; exit 1; }
mkdir -p "$TARGET/bin" "$TARGET/lib/python3.13/site-packages"
cp "$DIST/bin/python3.13" "$TARGET/bin/python3.13"
rsync -a --exclude='__pycache__' --exclude='*.pyc' --exclude='/site-packages/' \
    --exclude='/ensurepip/' --exclude='/idlelib/' --exclude='/tkinter/' --exclude='/turtledemo/' \
    --exclude='/lib-dynload/_tkinter*' --exclude='/config-*' "$DIST/lib/python3.13/" "$TARGET/lib/python3.13/"
rsync -a --exclude='__pycache__' --exclude='*.pyc' --exclude='_virtualenv.*' \
    --exclude='/silero_vad/data/*.jit' --exclude='/silero_vad/data/*.safetensors' \
    --exclude='/silero_vad/data/silero_vad_*.onnx' "$SITE/" "$TARGET/lib/python3.13/site-packages/"
cp "$ROOT"/engine/{asr_worker,dictation_correction,model_cache,vad_worker,mobile_server}.py "$TARGET/"
if [[ -d "$ROOT/engine/webrtc_bridge" ]] && command -v go >/dev/null 2>&1; then
    (cd "$ROOT/engine/webrtc_bridge" && CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$TARGET/subpulse-webrtc" .)
elif [[ -x "$ROOT/engine/webrtc_bridge/subpulse-webrtc" ]]; then
    cp "$ROOT/engine/webrtc_bridge/subpulse-webrtc" "$TARGET/subpulse-webrtc"
fi
swift "$ROOT/scripts/dictation_sounds.swift" > "$TARGET/dictation_sounds.txt"
# Fail loudly if any bundled native binary requires newer than macOS 14.0.
python3 - "$TARGET" <<'PY'
import glob, re, subprocess, sys
target = sys.argv[1]
files = ([f"{target}/bin/python3.13"] +
         ([f"{target}/subpulse-webrtc"] if __import__("os").path.isfile(f"{target}/subpulse-webrtc") else []) +
         glob.glob(f"{target}/**/*.so", recursive=True) +
         glob.glob(f"{target}/**/*.dylib", recursive=True))
bad = []
for f in files:
    out = subprocess.check_output(["otool", "-l", f], text=True, stderr=subprocess.DEVNULL)
    m = re.search(r"LC_BUILD_VERSION.*?minos\s+([\d.]+)", out, re.S)
    if m:
        parts = [int(x) for x in m.group(1).split(".")[:2]]
        if tuple(parts) > (14, 0):
            bad.append((m.group(1), f))
if bad:
    for v, p in bad:
        print(f"ERROR: minos {v} > 14.0: {p}", file=sys.stderr)
    sys.exit(1)
PY
