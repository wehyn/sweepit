#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="${1:?archive base name required}"
DIST="$ROOT/dist"
unzip -t "$DIST/$BASE.zip" >/dev/null
hdiutil verify "$DIST/$BASE.dmg" >/dev/null
(cd "$DIST" && shasum -a 256 -c "$BASE.sha256")
MOUNT="$(mktemp -d "$DIST/mount.XXXXXX")"
trap 'hdiutil detach "$MOUNT" >/dev/null || exit 1; rmdir "$MOUNT"' EXIT
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$DIST/$BASE.dmg" >/dev/null
[[ -d "$MOUNT/Sweepit.app" && $(readlink "$MOUNT/Applications") == /Applications ]]
codesign --verify --deep --strict "$MOUNT/Sweepit.app"
