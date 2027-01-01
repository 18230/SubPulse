#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="SubPulse"
BUILD_DIR="$ROOT_DIR/.build/release"
APP_BUNDLE="${SUBPULSE_BUILD_DIR:-$ROOT_DIR}/$APP_NAME.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

echo "==> Building $APP_NAME (Release via swiftc)..."
mkdir -p "$BUILD_DIR"

SWIFT_FILES=()
while IFS= read -r f; do
  SWIFT_FILES+=("$f")
done < <(find "$ROOT_DIR/Sources/SubPulse" -name "*.swift" | sort)

SDK_PATH="$(xcrun --show-sdk-path)"

swiftc -O \
  -sdk "$SDK_PATH" \
  -target arm64-apple-macos14.0 \
  -swift-version 5 \
  -framework AppKit \
  -framework SwiftUI \
  -framework ScreenCaptureKit \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework CoreAudio \
  -framework AudioToolbox \
  -framework UniformTypeIdentifiers \
  "${SWIFT_FILES[@]}" \
  -o "$BUILD_DIR/$APP_NAME"

echo "==> Packaging $APP_BUNDLE..."
PREV_DIR=""
if [[ -e "$APP_BUNDLE" ]]; then
    [[ "$(plutil -extract CFBundleIdentifier raw "$CONTENTS/Info.plist")" == "com.subpulse.mac" ]] || exit 1
    PREV_DIR="$(mktemp -d "$BUILD_DIR/previous.XXXXXX")"
    mv "$APP_BUNDLE" "$PREV_DIR/SubPulse.old"
fi
mkdir -p "$MACOS" "$RESOURCES"

cp "$BUILD_DIR/$APP_NAME" "$MACOS/$APP_NAME"
chmod +x "$MACOS/$APP_NAME"
if [[ -f "$ROOT_DIR/assets/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/assets/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi

cat > "$CONTENTS/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>SubPulse</string>
    <key>CFBundleIdentifier</key>
    <string>com.subpulse.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SubPulse</string>
    <key>CFBundleDisplayName</key>
    <string>SubPulse</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.9.17</string>
    <key>CFBundleVersion</key>
    <string>33</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>接收已配对手机的播放音频，并将实时字幕发回手机。</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SubPulse 使用录屏与系统音频权限来采集系统声音并生成实时字幕，仅处理音频。</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>SubPulse 在选择麦克风时采集声音，用于实时转写与翻译。</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "==> Bundling isolated Python, MLX and Silero runtime..."
"$ROOT_DIR/scripts/bundle_runtime.sh" "$RESOURCES/Runtime"
if [[ -n "${SUBPULSE_CODESIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$SUBPULSE_CODESIGN_IDENTITY"
elif security find-identity -v -p codesigning 2>/dev/null | grep -q "SubPulse Local Dev"; then
  SIGN_IDENTITY="SubPulse Local Dev"
else
  SIGN_IDENTITY="-"
fi
SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGN_IDENTITY" == "-" || "$SIGN_IDENTITY" == "SubPulse Local Dev" ]]; then
  SIGN_ARGS+=(--timestamp=none)
fi
echo "==> Signing with identity: $SIGN_IDENTITY"
# Sign native modules first, then seal the complete resource tree.
while IFS= read -r -d '' f; do
  codesign "${SIGN_ARGS[@]}" "$f" 2>/dev/null || { echo "Cannot sign $f"; exit 1; }
done < <(find "$RESOURCES/Runtime" -type f \( -name '*.dylib' -o -name '*.so' -o -name 'python3.13' -o -name 'subpulse-webrtc' \) -print0)
codesign "${SIGN_ARGS[@]}" "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
if [[ -n "$PREV_DIR" ]]; then rm -rf "$PREV_DIR"; fi
echo "==> Standalone app: $APP_BUNDLE"
