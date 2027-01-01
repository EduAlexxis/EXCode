#!/bin/sh
# Builds EXCode as an iPad app for this Apple silicon Mac, puts it in /Applications and opens it.
set -e
cd "$(dirname "$0")/.."
derived="$HOME/Library/Developer/Xcode/DerivedData/EXCode-mac"
log="${TMPDIR:-/tmp}/excode-mac-build.log"
xcodebuild -project EXCode.xcodeproj -scheme EXCode \
    -destination "platform=macOS,arch=arm64,variant=Designed for iPad" \
    -derivedDataPath "$derived" -allowProvisioningUpdates ENABLE_DEBUG_DYLIB=NO build > "$log" 2>&1 \
    || { grep -E "error:|BUILD FAILED" "$log" | head -10; exit 1; }
app=/Applications/EXCode.app
osascript -e 'if application "EXCode" is running then tell application "EXCode" to quit' >/dev/null 2>&1 || true
rm -rf "$app"
mkdir -p "$app/Wrapper"
ditto "$derived/Build/Products/Debug-iphoneos/EXCode.app" "$app/Wrapper/EXCode.app"
ln -s Wrapper/EXCode.app "$app/WrappedBundle"
open "$app"
echo "Installed $app"
