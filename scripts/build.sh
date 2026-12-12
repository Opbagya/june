#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="build/JUNE.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp ".build/release/JUNE" "$APP/Contents/MacOS/JUNE"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
[ -f "Resources/AppIcon.icns" ] && cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
[ -f "Resources/MenuBarIcon.png" ] && cp "Resources/MenuBarIcon.png" "$APP/Contents/Resources/MenuBarIcon.png"
[ -f "Resources/MenuBarIcon@2x.png" ] && cp "Resources/MenuBarIcon@2x.png" "$APP/Contents/Resources/MenuBarIcon@2x.png"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature with a stable identifier-only designated requirement so
# macOS Accessibility permissions are tied to com.june.app instead of each
# build's changing cdhash.
codesign --force --deep --sign - --identifier com.june.app -r='designated => identifier "com.june.app"' "$APP" >/dev/null 2>&1 \
  || codesign --force --deep --sign - --identifier com.june.app "$APP" >/dev/null 2>&1 \
  || codesign --force --sign - "$APP" >/dev/null 2>&1 \
  || echo "warning: ad-hoc codesign failed"

# Install into /Applications so Spotlight & Launchpad find one single JUNE.app.
INSTALL="/Applications/JUNE.app"
if [ -w "/Applications" ]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/$APP" >/dev/null 2>&1 || true
  rm -rf "$INSTALL"
  ditto "$APP" "$INSTALL"
  rm -rf "$APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$INSTALL" >/dev/null 2>&1 || true
  mdimport "$INSTALL" >/dev/null 2>&1 || true
  echo "Built and installed $INSTALL"
else
  echo "Built $APP"
fi
