#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ENGINE_DIR="$ROOT_DIR/engine"
VENV_DIR="$ENGINE_DIR/.venv"

echo "==> Setting up SubPulse local MLX ASR engine in $VENV_DIR"

if ! command -v uv >/dev/null 2>&1; then
  echo "Error: uv is required. Install it from https://docs.astral.sh/uv/"
  exit 1
fi

uv venv --python 3.13 "$VENV_DIR"
uv pip install --python "$VENV_DIR/bin/python" -r "$ENGINE_DIR/requirements.txt"
# Force macOS 14.0 arm64 MLX wheels even when building on newer macOS (e.g. macOS 27).
uv pip install --python "$VENV_DIR/bin/python" --no-deps --reinstall \
  "https://files.pythonhosted.org/packages/be/9c/2b24f1df996286ddb656b509ae0d2a732878a8491712e91bb234d85c459b/mlx-0.32.5-cp313-cp313-macosx_14_0_arm64.whl" \
  "https://files.pythonhosted.org/packages/82/9f/de0f97f5f59cef6335c5a22ce9f262da0f1743f70e7ab080286f5fb3bdee/mlx_metal-0.32.5-py3-none-macosx_14_0_arm64.whl"
uv pip install --python "$VENV_DIR/bin/python" --no-deps silero-vad==6.3

mkdir -p "$ROOT_DIR/.build"
swift "$ROOT_DIR/scripts/dictation_sounds.swift" > "$ROOT_DIR/.build/dictation_sounds.txt"
echo "==> Done! Python environment ready at $VENV_DIR/bin/python"
