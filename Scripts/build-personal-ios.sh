#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Build a complete, unsigned iPhone/iPad IPA for local signing. No upstream release credentials.
APP_ID=org.opensourcevault.yingxia.ios
OUT="$PWD/build/personal-ios"
mkdir -p "$OUT"

[[ "$(uname -m)" == arm64 ]] || { echo "Apple Silicon required" >&2; exit 1; }
export JOBS="${JOBS:-3}"
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 19)}"

# XcodeGen validates every target even for an iOS-only build. These folders
# belong only to the desktop app; no macOS executables are included in the IPA.
mkdir -p build/ScriptHost build/PythonHost build/JavaHost
xcodegen generate --spec project.yml

echo "::group::Java host and on-device runtime"
Scripts/build-java-host.sh
if ! Scripts/check-apple-runtime.sh "$PWD/build/AppleRuntime/iphoneos" || [[ ! -f build/AppleRuntime/iphoneos/lib/libTVAppleRuntime.a ]]; then
  Scripts/package-apple-runtime.sh ios
else
  Scripts/sync-apple-javahost.sh iphoneos
fi
Scripts/check-java-host.sh build/AppleRuntime/iphoneos/Resources/JavaHost/host.jar
echo "::endgroup::"

echo "::group::Media and plugin dependencies"
Scripts/build-apple-ffmpeg.sh
Scripts/build-apple-libass.sh
Scripts/build-apple-python.sh ios
Scripts/fetch-node-mobile.sh
echo "::endgroup::"

xcodebuild -project TVBox.xcodeproj -scheme TVBox-iOS \
  -configuration Release -destination "generic/platform=iOS" \
  -derivedDataPath "$OUT/DerivedData" YINGXIA_APP_ID="$APP_ID" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  APPLE_SIGN_IN=NO ACCOUNTS_SERVER= build 2>&1 | tee "$OUT/xcodebuild.log"

APP="$OUT/DerivedData/Build/Products/Release-iphoneos/TVBox-iOS.app"
test -d "$APP"

[[ "$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")" == "$APP_ID" ]]
EXT="$APP/PlugIns/YingxiaWidgets.appex"
test -d "$EXT"
[[ "$(plutil -extract CFBundleIdentifier raw "$EXT/Info.plist")" == "$APP_ID.widgets" ]]
[[ "$(plutil -extract YingxiaAppGroup raw "$APP/Info.plist")" == "group.$APP_ID" ]]
[[ "$(plutil -extract YingxiaAppGroup raw "$EXT/Info.plist")" == "group.$APP_ID" ]]
BIN="$(plutil -extract CFBundleExecutable raw "$APP/Info.plist")"
nm -gU "$APP/$BIN" | grep " _JIMAGE_Open$" >/dev/null
Scripts/check-weak-imports.sh "$APP/$BIN" "$EXT/$(plutil -extract CFBundleExecutable raw "$EXT/Info.plist")"
test -f "$APP/JavaHost/host.jar"
test -f "$APP/lib/lib/modules"
test -d "$APP/Frameworks/Python.framework"
test -d "$APP/Frameworks/NodeMobile.framework"

# Stage only the device app; never export using upstream App Store credentials.
rm -rf "$OUT/Payload" "$OUT/Yingxia-Personal-ios-unsigned.ipa"
mkdir -p "$OUT/Payload"
ditto "$APP" "$OUT/Payload/TVBox-iOS.app"
find "$OUT/Payload" -name _CodeSignature -type d -prune -exec rm -rf {} +
find "$OUT/Payload" -name embedded.mobileprovision -type f -delete
(cd "$OUT" && ditto -c -k --keepParent Payload Yingxia-Personal-ios-unsigned.ipa)
unzip -tq "$OUT/Yingxia-Personal-ios-unsigned.ipa"
(cd "$OUT" && shasum -a 256 Yingxia-Personal-ios-unsigned.ipa > SHA256SUMS.txt)
git rev-parse HEAD > "$OUT/commit.txt"
echo "Unsigned IPA: $OUT/Yingxia-Personal-ios-unsigned.ipa"
