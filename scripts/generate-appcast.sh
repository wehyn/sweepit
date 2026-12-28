#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../dist"
version="${SWEEPIT_VERSION:?}"
build="${SWEEPIT_BUILD:?}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]] || exit 1
zip="Sweepit-$version.zip"
sign() {
    printf '%s\n' "${SPARKLE_ED25519_PRIVATE_KEY:?}" |
        ../.build/artifacts/sparkle/Sparkle/bin/sign_update --ed-key-file - "$@"
}
signature="$(sign -p "$zip")"
sign --verify "$zip" "$signature"
tmp="$(mktemp -d ./feed.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
    <title>Sweepit Updates</title>
    <sparkle:bundleIdentifier>com.wehyn.sweepit</sparkle:bundleIdentifier>
    <item>
      <title>Sweepit $version</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/$GITHUB_REPOSITORY/releases/download/v$version/$zip"
                 length="$(stat -f %z "$zip")" type="application/octet-stream" sparkle:edSignature="$signature" />
    </item>
  </channel>
</rss>
XML
sign "$tmp/appcast.xml"
sign --verify "$tmp/appcast.xml"
xmllint --noout "$tmp/appcast.xml"
mv "$tmp/appcast.xml" appcast.xml
