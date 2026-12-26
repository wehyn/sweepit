#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${SWEEPIT_VERSION:-}"
BUILD="${SWEEPIT_BUILD:-${GITHUB_RUN_NUMBER:-}}"
IDENTITY="${SWEEPIT_RELEASE_IDENTITY:-}"

if [[ "$VERSION" == v* ]]; then
    VERSION="${VERSION#v}"
fi

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    echo "SWEEPIT_VERSION must be a semantic version such as 0.8.0 or v0.8.0" >&2
    exit 1
}
[[ "$BUILD" =~ ^[0-9]+$ ]] || {
    echo "SWEEPIT_BUILD must be a numeric build number" >&2
    exit 1
}
[[ -n "$IDENTITY" ]] || {
    echo "SWEEPIT_RELEASE_IDENTITY must name a Developer ID Application certificate" >&2
    exit 1
}
[[ -n "${APPLE_NOTARY_APPLE_ID:-}" ]] || { echo "APPLE_NOTARY_APPLE_ID is required" >&2; exit 1; }
[[ -n "${APPLE_NOTARY_TEAM_ID:-}" ]] || { echo "APPLE_NOTARY_TEAM_ID is required" >&2; exit 1; }
[[ -n "${APPLE_NOTARY_PASSWORD:-}" ]] || { echo "APPLE_NOTARY_PASSWORD is required" >&2; exit 1; }

APP_DIR="$ROOT/dist/Sweepit.app"
ARCHIVE="$ROOT/dist/Sweepit-$VERSION.zip"
CHECKSUM="$ARCHIVE.sha256"

SWEEPIT_SIGN_IDENTITY="$IDENTITY" \
SWEEPIT_VERSION="$VERSION" \
SWEEPIT_BUILD="$BUILD" \
SWEEPIT_CODESIGN_TIMESTAMP=required \
    "$ROOT/scripts/bundle.sh"

codesign --verify --deep --strict --verbose=2 "$APP_DIR"
ditto -c -k --keepParent "$APP_DIR" "$ARCHIVE"
xcrun notarytool submit "$ARCHIVE" \
    --apple-id "$APPLE_NOTARY_APPLE_ID" \
    --team-id "$APPLE_NOTARY_TEAM_ID" \
    --password "$APPLE_NOTARY_PASSWORD" \
    --wait
xcrun stapler staple "$APP_DIR"
spctl --assess --type execute --verbose=2 "$APP_DIR"
ditto -c -k --keepParent "$APP_DIR" "$ARCHIVE"
(cd "$ROOT/dist" && shasum -a 256 "$(basename "$ARCHIVE")") > "$CHECKSUM"

echo "Built notarized release $ARCHIVE"
