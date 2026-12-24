#!/usr/bin/env bash
# Build the release candidate on a Mac; never change installed app or user data.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)" == Darwin ]] || { echo "Run on macOS."; exit 2; }
command -v xcodegen >/dev/null || { echo "Install XcodeGen: brew install xcodegen"; exit 2; }
command -v xcodebuild >/dev/null || { echo "Install Xcode and select it with xcode-select."; exit 2; }
echo "Yume Mac — commit $(git rev-parse --short HEAD)"
bash Tests/run-foundation-tests.sh
xcodegen generate
xcodebuild -project Yume.xcodeproj -scheme Yume \
  -configuration Release -destination 'generic/platform=macOS' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  build 2>&1 | tee /tmp/yume-build.log
bash ci/package-mac.sh --sign-only
APP="$PWD/build/Build/Products/Release/Yume.app"
echo "Verified app: $APP"
if [[ "${1:-}" == "--open" ]]; then
  open "$APP"
fi
