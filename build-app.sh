#!/bin/bash
# リリースビルドして build/ShinTerm.app を作る
set -euo pipefail
cd "$(dirname "$0")"
swift build -c release
APP=build/ShinTerm.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ShinTerm "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
codesign --force -s - "$APP" >/dev/null 2>&1
echo "built: $APP"
