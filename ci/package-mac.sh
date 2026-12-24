#!/usr/bin/env bash
set -euo pipefail
APP="build/Build/Products/Release/Yume.app"
BIN="$APP/Contents/MacOS/Yume"
PLIST="$APP/Contents/Info.plist"
ZIP="Yume-Mac-2.0-RC.zip"
[[ -d "$APP" && -x "$BIN" && -f "$PLIST" ]]

/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$PLIST" | grep -Fx 'com.example.yume.mac'
/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST" | grep -Fx '2.0'
/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$PLIST" | grep -Fx '200'
/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$PLIST" | grep -E '^14(\.0+)*$'
ARCHS="$(lipo -archs "$BIN")"
echo "$ARCHS" | tr ' ' '\n' | grep -Fx arm64
if [[ "${1:-}" == "--sign-only" ]]; then
  codesign --force --deep --sign - "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
  exit 0
fi
# Package the same app that passed launch testing, without modifying its signature.
codesign --verify --deep --strict --verbose=2 "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
unzip -tq "$ZIP"
shasum -a 256 "$ZIP" > "$ZIP.sha256"
{
  echo "Yume Mac 2.0 — release candidate"
  echo "Commit: ${GITHUB_SHA:-local}"
  echo "Architectures: $ARCHS"
  sw_vers
  xcodebuild -version
  cat "$ZIP.sha256"
} > release-build-info.txt
