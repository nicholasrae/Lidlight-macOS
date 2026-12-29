#!/bin/zsh
# Builds Lidlight.app next to this script. Usage: ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p build
STAGING=$(mktemp -d "$PWD/build/.lidlight.XXXXXXXX")
trap 'rm -rf "$STAGING"' EXIT
APP=$STAGING/Lidlight.app
DESTINATION=$PWD/build/Lidlight.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -parse-as-library -swift-version 6 -strict-concurrency=complete -warnings-as-errors \
  -target arm64-apple-macos14.4 \
  -o "$APP/Contents/MacOS/Lidlight" \
  Sources/*.swift

cp Resources/Lidlight.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.lidlight</string>
  <key>CFBundleName</key><string>Lidlight</string>
  <key>CFBundleDisplayName</key><string>Lidlight</string>
  <key>CFBundleExecutable</key><string>Lidlight</string>
  <key>CFBundleIconFile</key><string>Lidlight.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.4.4</string>
  <key>CFBundleVersion</key><string>9</string>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>LSUIElement</key><true/>
  <key>NSAudioCaptureUsageDescription</key>
  <string>Music mode listens to what your Mac plays to light the logo on the beat. Nothing is recorded or sent anywhere.</string>
</dict>
</plist>
PLIST

plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict --deep "$APP"

# Both paths are on the same volume. Swap bundles in one operation so even
# an interrupted rebuild cannot leave the login item with a missing target.
if [[ -e "$DESTINATION" ]]; then
  [[ ! -L "$DESTINATION" && -f "$DESTINATION/Contents/MacOS/Lidlight" ]] || {
    echo "Won't replace an unexpected bundle at $DESTINATION" >&2
    exit 1
  }
  swift -e '
    import Darwin
    guard renamex_np(CommandLine.arguments[1], CommandLine.arguments[2], UInt32(RENAME_SWAP)) == 0 else {
        perror("Cannot replace Lidlight.app")
        exit(1)
    }
  ' "$APP" "$DESTINATION"
else
  mv "$APP" "$DESTINATION"
fi
echo "Built $DESTINATION"
