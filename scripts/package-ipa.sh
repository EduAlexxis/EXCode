#!/bin/sh
# Makes build/EXCode.ipa to give out: a release build without the macOS base system, which the app downloads, and
# without anyone's provisioning profile. It is signed ad hoc only to record the entitlements for whoever re-signs it.
set -e
cd "$(dirname "$0")/.."
# Outside the project: folders such as Documents add attributes that stop codesign.
derived=$(mktemp -d)
trap 'rm -rf "$derived"' EXIT
out="$PWD/build/EXCode.ipa"
log="$derived/build.log"
rm -f "$out"
mkdir -p "$derived/Payload" build
xcodegen generate > /dev/null
xcodebuild -project EXCode.xcodeproj -scheme EXCode -configuration Release -destination "generic/platform=iOS" \
    -derivedDataPath "$derived" -skipMacroValidation CODE_SIGNING_ALLOWED=NO build > "$log" 2>&1 \
    || { grep -E "error:|BUILD FAILED" "$log" | head -10; exit 1; }

# The app must ask for the same image that the package would have put inside it.
package="$derived/SourcePackages/checkouts/swipterm-darwin-system/Package.swift"
for value in $(sed -nE 's/.*static let (release|checksum) = "(.*)"/\2/p' EXCode/Engine/SystemImage.swift); do
    grep -q "$value" "$package" || { echo "SystemImage.swift doesn't match $package"; exit 1; }
done

app="$derived/Payload/EXCode.app"
ditto --norsrc --noextattr "$derived/Build/Products/Release-iphoneos/EXCode.app" "$app"
rm -rf "$app/Frameworks/LibSwiptermDarwinSystem.framework"
# Sideloading tools rename the app but not what is in Extensions, and iOS then refuses the install. Without the preview
# extension, previews run inside EXCode.
rm -rf "$app/Extensions"
find "$app" -name embedded.mobileprovision -delete

sign() { codesign --force --sign - --generate-entitlement-der ${2:+--entitlements "$2"} "$1"; }
find "$app" \( -name "*.dylib" -o -name "*.framework" \) -print0 | while IFS= read -r -d '' code; do sign "$code"; done
# The entitlement files name the app ID by its build setting, which only Xcode fills in.
app_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
for name in DarwinWorker EXCode; do
    sed "s/\$(APP_ID)/$app_id/g" "Support/$name.entitlements" > "$derived/$name.entitlements"
done
sign "$app/PlugIns/DarwinWorker.appex" "$derived/DarwinWorker.entitlements"
sign "$app" "$derived/EXCode.entitlements"
(cd "$derived" && zip -qry "$out" Payload)
du -h "$out"
