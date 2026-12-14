#!/bin/bash
# Builds and signs build/Interject.app. Signs with SIGN_ID, the hash in .sign-id, or the first
# development certificate found. Using the same one each time keeps the permissions macOS has granted.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -n "${SIGN_ID:-}" ] || [ ! -f .sign-id ] || SIGN_ID=$(<.sign-id)
id="${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
xcodegen -q
xcodebuild -project Interject.xcodeproj -scheme Interject -configuration "${CONFIG:-Release}" -derivedDataPath build/derived -quiet build
rm -rf build/Interject.app
cp -R "build/derived/Build/Products/${CONFIG:-Release}/Interject.app" build/
codesign --force --deep --options runtime --entitlements App/Interject.entitlements --sign "${id:--}" build/Interject.app
codesign --verify --strict build/Interject.app
echo "build/Interject.app"
