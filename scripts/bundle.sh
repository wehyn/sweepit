#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/dist/Sweepit.app"

# Without a certificate the build is signed ad hoc. macOS then sees every rebuild as a new app and asks for its
# permissions again. To keep them, choose a certificate once (see README). It is never committed.
# Git exits with 1 when nothing is chosen. Any other error stops the build.
IDENTITY="$(git -C "$ROOT" config sweepit.signIdentity || { [ $? -eq 1 ] && echo -; })"

swift build -c release --package-path "$ROOT"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$ROOT/.build/release/Sweepit" "$APP_DIR/Contents/MacOS/Sweepit"
cp "$ROOT/Assets/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>Sweepit</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>com.wehyn.sweepit</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Sweepit</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.7.2</string>
  <key>CFBundleVersion</key>
  <string>9</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

if ! codesign --force --deep --timestamp=none --sign "$IDENTITY" --identifier com.wehyn.sweepit "$APP_DIR"; then
  # The linker already signed the binary ad hoc, so what is left would still open.
  rm -rf "$APP_DIR"
  echo "Signing failed, so there is no app in dist. Check the certificate chosen in sweepit.signIdentity." >&2
  exit 1
fi

echo "Built and signed $APP_DIR"
