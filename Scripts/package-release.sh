#!/bin/bash
# Builds Hippo and packs it as DMG and ZIP with checksums into ../releases (or the folder given as first argument).
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="${1:-../releases}"

HIPPO_DERIVED_DATA="${HIPPO_DERIVED_DATA:-/private/tmp/Hippo-Release-DD}" Scripts/build-app.sh
APP=build/Hippo.app
codesign --verify --deep --strict "$APP"
if grep -rqa "$HOME" "$APP"; then
  echo "error: the app contains the path of the home folder" >&2
  exit 1
fi

NAME="Hippo-$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")-macos-arm64"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
rm -f "$OUT/$NAME".{zip,dmg,sha256}
STAGE="$(mktemp -d /private/tmp/Hippo-release.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/Hippo.app"
ditto -c -k --sequesterRsrc --keepParent "$STAGE/Hippo.app" "$OUT/$NAME.zip"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname Hippo -srcfolder "$STAGE" -format UDZO -ov "$OUT/$NAME.dmg"
hdiutil verify -quiet "$OUT/$NAME.dmg"
(cd "$OUT" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > "$NAME.sha256")
echo "Packed $OUT/$NAME.dmg and .zip"
