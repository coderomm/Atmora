#!/bin/zsh
# Builds Atmora.app from the Swift package (no Xcode needed): compiles a universal
# release binary, assembles the bundle with its resources, and signs it ad hoc.
set -euo pipefail
cd "$(dirname "$0")"

# Your own builds unlock without a licence key (DEV_UNLOCK); RELEASE=1 ./build.sh leaves
# that out, so a release build always needs a real key.
FLAGS=()
if [[ "${RELEASE:-0}" != "1" ]]; then FLAGS=(-Xswiftc -DDEV_UNLOCK); fi
# DODO_TEST=1: Dodo test mode (test servers and test products). It also leaves out the
# developer unlock, so the licence flow can be tried for real.
if [[ "${DODO_TEST:-0}" == "1" ]]; then FLAGS=(-Xswiftc -DDODO_TEST); fi

# One build per architecture (a combined --arch build needs Xcode), joined with lipo.
swift build -c release --triple arm64-apple-macosx14.0 "${FLAGS[@]}"
swift build -c release --triple x86_64-apple-macosx14.0 "${FLAGS[@]}"
mkdir -p build
BIN=build/Atmora-universal
lipo -create \
  "$(swift build -c release --triple arm64-apple-macosx14.0 "${FLAGS[@]}" --show-bin-path)/Atmora" \
  "$(swift build -c release --triple x86_64-apple-macosx14.0 "${FLAGS[@]}" --show-bin-path)/Atmora" \
  -output "$BIN"

APP=build/Atmora.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Atmora"
cp -R Resources/. "$APP/Contents/Resources/"
cp Info.plist "$APP/Contents/Info.plist"
# Sparkle, for updates.
mkdir -p "$APP/Contents/Frameworks"
cp -R .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$APP/Contents/Frameworks/"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad hoc signing for local builds (sign Sparkle's helpers first, then the app). For a release,
# sign with your Developer ID and --options runtime, then notarise.
SIGN="${SIGN_IDENTITY:--}"
RUNTIME=()
if [[ "$SIGN" != "-" ]]; then RUNTIME=(--options runtime); fi
FW="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
for item in "$FW/XPCServices/Downloader.xpc" "$FW/XPCServices/Installer.xpc" "$FW/Updater.app" "$FW/Autoupdate"; do
  [[ -e "$item" ]] && codesign --force --sign "$SIGN" "${RUNTIME[@]}" "$item"
done
codesign --force --sign "$SIGN" "${RUNTIME[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign "$SIGN" "${RUNTIME[@]}" "$APP"
echo "Built $PWD/$APP"
