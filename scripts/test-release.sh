#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
public="$(swift scripts/update-key.swift test "$tmp/key")"
export SWEEPIT_ED25519_PUBLIC_KEY="$public"
export SPARKLE_ED25519_PRIVATE_KEY="$(cat "$tmp/key")"
export SWEEPIT_VERSION=0.0.1 SWEEPIT_BUILD=2
if SWEEPIT_RELEASE_IDENTITY=- scripts/release.sh 2>/dev/null; then exit 1; fi
scripts/release.sh --adhoc
ditto -x -k dist/Sweepit-0.0.1.zip "$tmp"
codesign --verify --deep --strict "$tmp/Sweepit.app"
plist="$tmp/Sweepit.app/Contents/Info.plist"
[[ "$(plutil -extract SUFeedURL raw "$plist")" == "https://github.com/${GITHUB_REPOSITORY:-wehyn/sweepit}/releases/latest/download/appcast.xml" ]]
[[ "$(plutil -extract SUPublicEDKey raw "$plist")" == "$public" ]]
for key in SUEnableAutomaticChecks SUAutomaticallyUpdate; do
    [[ "$(plutil -extract "$key" raw "$plist")" == false ]]
done
for key in SUVerifyUpdateBeforeExtraction SURequireSignedFeed SURequireFeedBundleIdentifier; do
    [[ "$(plutil -extract "$key" raw "$plist")" == true ]]
done
sign=.build/artifacts/sparkle/Sparkle/bin/sign_update
sed 's/>2<\//>3<\//' dist/appcast.xml > "$tmp/modified.xml"
if "$sign" --ed-key-file "$tmp/key" --verify "$tmp/modified.xml" 2>/dev/null; then
    echo "Accepted modified feed" >&2; exit 1
fi
signature="$(xmllint --xpath 'string(//enclosure/@*[local-name()="edSignature"])' dist/appcast.xml)"
"$sign" --ed-key-file "$tmp/key" --verify dist/Sweepit-0.0.1.zip "$signature"
cp dist/Sweepit-0.0.1.zip "$tmp/modified.zip"
printf x >> "$tmp/modified.zip"
if "$sign" --ed-key-file "$tmp/key" --verify "$tmp/modified.zip" "$signature" 2>/dev/null; then
    echo "Accepted modified ZIP" >&2; exit 1
fi
cp dist/appcast.xml "$tmp/previous.xml"
export SWEEPIT_PREVIOUS_FEED="$tmp/previous.xml"
export GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-wehyn/sweepit}"
if SWEEPIT_RELEASE_MODE=notarized scripts/generate-appcast.sh 2>"$tmp/error"; then
    echo "Accepted a signing mode change" >&2; exit 1
fi
grep -q "Cannot change signing mode" "$tmp/error"
SWEEPIT_RELEASE_MODE=adhoc scripts/generate-appcast.sh
cp "$tmp/previous.xml" dist/appcast.xml
(cd dist && shasum -a 256 -c Sweepit-0.0.1.sha256)
echo "Verified release and rejected modified feed and ZIP"
