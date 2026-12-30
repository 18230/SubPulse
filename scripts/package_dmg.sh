#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/SubPulse.app}"
codesign --verify --deep --strict "$APP"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
mkdir -p "$ROOT/dist" "$ROOT/.build"
TEMP="$(mktemp -d "$ROOT/.build/dmg.XXXXXX")"
trap 'python3 -c "import shutil, sys; shutil.rmtree(sys.argv[1])" "$TEMP"' EXIT
mkdir "$TEMP/volume"
ditto "$APP" "$TEMP/volume/SubPulse.app"
ln -s /Applications "$TEMP/volume/Applications"
cp "$ROOT/安装说明.txt" "$TEMP/volume/"
OUT="$ROOT/dist/SubPulse-$VERSION-arm64.dmg"
hdiutil create -quiet -fs HFS+ -format UDZO -volname "SubPulse $VERSION" \
  -srcfolder "$TEMP/volume" "$TEMP/SubPulse.dmg"
hdiutil verify -quiet "$TEMP/SubPulse.dmg"
mv "$TEMP/SubPulse.dmg" "$OUT"
echo "$OUT"
