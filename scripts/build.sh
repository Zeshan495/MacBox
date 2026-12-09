#!/bin/bash
# Builds a universal (arm64 + x86_64) MacBox.app signed with the virtualization entitlement.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/MacBox"

APP="build/MacBox.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/MacBox"
cp Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signing is enough for local use; the entitlement is required for Virtualization.framework.
codesign --force --sign - --entitlements MacBox.entitlements "$APP"

echo
echo "Built $APP"
lipo -archs "$APP/Contents/MacOS/MacBox"
echo "Run it with:  open $APP"
