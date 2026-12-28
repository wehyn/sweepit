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
[[ "$BUILD" =~ ^[1-9][0-9]*$ ]] || {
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
SWEEPIT_APPCAST_URL="${SWEEPIT_APPCAST_URL:-}"
SWEEPIT_ED25519_PUBLIC_KEY="${SWEEPIT_ED25519_PUBLIC_KEY:-}"
if [[ -n "$SWEEPIT_APPCAST_URL$SWEEPIT_ED25519_PUBLIC_KEY" ]]; then
  [[ "$SWEEPIT_APPCAST_URL" =~ ^https://github.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases/latest/download/appcast.xml$ &&
     "$SWEEPIT_ED25519_PUBLIC_KEY" =~ ^[A-Za-z0-9+/]{43}=$ ]] || {
    echo "Provide both a GitHub HTTPS appcast and Sparkle public key" >&2; exit 1
  }
fi
TIMESTAMP="${SWEEPIT_CODESIGN_TIMESTAMP:-none}"

swift build -c release --package-path "$ROOT"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources" "$APP_DIR/Contents/Frameworks"
cp "$ROOT/.build/release/Sweepit" "$APP_DIR/Contents/MacOS/Sweepit"
cp "$ROOT/Assets/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

framework="$APP_DIR/Contents/Frameworks/Sparkle.framework"
ditto "$ROOT/.build/release/Sparkle.framework" "$framework"
cp "$ROOT/.build/artifacts/sparkle/Sparkle/LICENSE" "$APP_DIR/Contents/Resources/Sparkle-LICENSE"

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
${SWEEPIT_APPCAST_URL:+  <key>SUFeedURL</key>
  <string>$SWEEPIT_APPCAST_URL</string>
  <key>SUPublicEDKey</key>
  <string>${SWEEPIT_ED25519_PUBLIC_KEY:-}</string>
  <key>SUEnableAutomaticChecks</key>
  <false/>
  <key>SURequireFeedBundleIdentifier</key>
  <true/>
  <key>SURequireSignedFeed</key>
  <true/>
  <key>SUVerifyUpdateBeforeExtraction</key>
  <true/>
  <key>SUAutomaticallyUpdate</key>
  <false/>}
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

plutil -lint "$APP_DIR/Contents/Info.plist"
# Sign inside out. Ad-hoc binaries have no Team ID for hardened library validation.
flags=(--force --sign "$IDENTITY")
if [[ "$IDENTITY" != - ]]; then flags+=(--options runtime); fi
case "$TIMESTAMP" in
  required) flags+=(--timestamp) ;;
  none) flags+=(--timestamp=none) ;;
  *) echo "Unknown timestamp policy" >&2; exit 1 ;;
esac
trap 'rm -rf "$APP_DIR"' ERR
current="$framework/Versions/Current"
for component in "$current"/XPCServices/{Downloader,Installer}.xpc "$current/Autoupdate" "$current/Updater.app" "$framework" "$APP_DIR"; do
  codesign "${flags[@]}" "$component"
done
codesign --verify --deep --strict "$APP_DIR"
trap - ERR

echo "Built and signed $APP_DIR (version $VERSION, build $BUILD)"
