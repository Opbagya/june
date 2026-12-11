#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/JUNE.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/JUNE" "$APP/Contents/MacOS/JUNE"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature with a stable identifier-only designated requirement so
# macOS Accessibility permissions are tied to com.june.app instead of each
# build's changing cdhash.
codesign --force --deep --sign - --identifier com.june.app -r='designated => identifier "com.june.app"' "$APP" >/dev/null 2>&1 \
  || codesign --force --deep --sign - --identifier com.june.app "$APP" >/dev/null 2>&1 \
  || codesign --force --sign - "$APP" >/dev/null 2>&1 \
  || echo "warning: ad-hoc codesign failed"

echo "Built $APP"
