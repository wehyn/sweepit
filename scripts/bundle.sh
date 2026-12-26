#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/dist/Sweepit.app"

VERSION="${SWEEPIT_VERSION:-}"
BUILD="${SWEEPIT_BUILD:-}"
if [[ -z "$VERSION" ]]; then
  tag="$(git -C "$ROOT" describe --tags --exact-match --match 'v[0-9]*' 2>/dev/null || true)"
  if [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    VERSION="${tag#v}"
  else
    VERSION="0.0.0"
  fi
fi
if [[ -z "$BUILD" ]]; then
  BUILD="$(git -C "$ROOT" rev-list --count HEAD)"
fi
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo "SWEEPIT_VERSION must be a semantic version such as 0.8.0" >&2
  exit 1
}
[[ "$BUILD" =~ ^[0-9]+$ ]] || {
  echo "SWEEPIT_BUILD must be a numeric build number" >&2
  exit 1
}

# Without a certificate the build is signed ad hoc. macOS then sees every rebuild as a new app and asks for its
# permissions again. To keep them, choose a certificate once (see README). It is never committed.
# Git exits with 1 when nothing is chosen. Any other error stops the build.
IDENTITY="${SWEEPIT_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(git -C "$ROOT" config sweepit.signIdentity 2>/dev/null || true)"
fi
IDENTITY="${IDENTITY:--}"
TIMESTAMP="${SWEEPIT_CODESIGN_TIMESTAMP:-none}"

swift build -c release --package-path "$ROOT"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$ROOT/.build/release/Sweepit" "$APP_DIR/Contents/MacOS/Sweepit"
cp "$ROOT/Assets/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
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
  <string>$VERSION</string>
  <key>CFBundleVersion</key>
  <string>$BUILD</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

if ! codesign --force --deep --options runtime --timestamp="$TIMESTAMP" --sign "$IDENTITY" --identifier com.wehyn.sweepit "$APP_DIR"; then
  # The linker already signed the binary ad hoc, so what is left would still open.
  rm -rf "$APP_DIR"
  echo "Signing failed, so there is no app in dist. Check the certificate chosen in sweepit.signIdentity." >&2
  exit 1
fi

codesign --verify --deep --strict "$APP_DIR"

echo "Built and signed $APP_DIR (version $VERSION, build $BUILD)"
