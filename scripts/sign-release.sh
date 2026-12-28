#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export SWEEPIT_VERSION="${SWEEPIT_VERSION#v}"
printf '%s\n' "${SPARKLE_ED25519_PRIVATE_KEY:?}" | swift scripts/update-key.swift
scripts/generate-appcast.sh
unset SPARKLE_ED25519_PRIVATE_KEY
cd dist
base="Sweepit-$SWEEPIT_VERSION"
shasum -a 256 "$base.zip" "$base.dmg" appcast.xml > "$base.sha256"
../scripts/verify-package.sh "$base"
