#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export SWEEPIT_VERSION="${SWEEPIT_VERSION#v}"
export SWEEPIT_BUILD="${SWEEPIT_BUILD:-${GITHUB_RUN_NUMBER:-}}"
export GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-wehyn/sweepit}"
[[ "$GITHUB_REPOSITORY" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || exit 1
[[ "$SWEEPIT_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$SWEEPIT_BUILD" =~ ^[1-9][0-9]*$ ]] || exit 1
export SWEEPIT_APPCAST_URL="https://github.com/$GITHUB_REPOSITORY/releases/latest/download/appcast.xml"
package_only=false
if [[ "${1:-}" == --package-only ]]; then
    package_only=true
    shift
fi
notary=true
if [[ $# == 1 && "$1" == --adhoc ]]; then
    notary=false
    export SWEEPIT_RELEASE_MODE=adhoc
    export SWEEPIT_SIGN_IDENTITY=- SWEEPIT_CODESIGN_TIMESTAMP=none
    echo "Ad-hoc distribution. Gatekeeper may block installation."
elif [[ $# == 0 ]]; then
    export SWEEPIT_RELEASE_MODE=notarized
    [[ "${SWEEPIT_RELEASE_IDENTITY:-}" == "Developer ID Application: "* ]] || {
        echo "A Developer ID Application identity is required" >&2; exit 1
    }
    : "${APPLE_NOTARY_APPLE_ID:?}" "${APPLE_NOTARY_TEAM_ID:?}" "${APPLE_NOTARY_PASSWORD:?}"
    export SWEEPIT_SIGN_IDENTITY="$SWEEPIT_RELEASE_IDENTITY" SWEEPIT_CODESIGN_TIMESTAMP=required
else
    echo "Usage: scripts/release.sh [--package-only] [--adhoc]" >&2; exit 1
fi
# Keep the local signing seed out of all packaging subprocesses.
seed="${SPARKLE_ED25519_PRIVATE_KEY:-}"
unset SPARKLE_ED25519_PRIVATE_KEY
: "${SWEEPIT_ED25519_PUBLIC_KEY:?}"
scripts/bundle.sh
cd dist
tmp="$(mktemp -d ./package.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
notarize() {
    xcrun notarytool submit "$1" --apple-id "$APPLE_NOTARY_APPLE_ID" \
        --team-id "$APPLE_NOTARY_TEAM_ID" --password "$APPLE_NOTARY_PASSWORD" --wait \
        --output-format json > "$tmp/result.json"
    [[ "$(plutil -extract status raw "$tmp/result.json")" == Accepted ]] || {
        cat "$tmp/result.json" >&2; exit 1
    }
    xcrun stapler staple "$2"
    xcrun stapler validate "$2"
}
if $notary; then
    ditto -c -k --keepParent Sweepit.app "$tmp/submission.zip"
    notarize "$tmp/submission.zip" Sweepit.app
    spctl --assess --type execute --verbose=2 Sweepit.app
fi
base="Sweepit-$SWEEPIT_VERSION"
ditto -c -k --keepParent Sweepit.app "$tmp/$base.zip"
mkdir "$tmp/image"
ditto Sweepit.app "$tmp/image/Sweepit.app"
ln -s /Applications "$tmp/image/Applications"
hdiutil create -volname "Sweepit $SWEEPIT_VERSION" -srcfolder "$tmp/image" -format UDZO "$tmp/$base.dmg"
if $notary; then
    codesign --timestamp --sign "$SWEEPIT_SIGN_IDENTITY" "$tmp/$base.dmg"
    notarize "$tmp/$base.dmg" "$tmp/$base.dmg"
    spctl --assess --type open --context context:primary-signature "$tmp/$base.dmg"
fi
mv "$tmp/$base.zip" "$tmp/$base.dmg" .
if $package_only; then exit 0; fi
SPARKLE_ED25519_PRIVATE_KEY="${seed:?}" ../scripts/sign-release.sh
