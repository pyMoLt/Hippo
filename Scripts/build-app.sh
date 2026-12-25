#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=2.0.0
# Folder for intermediate files; an absolute path ends up in messages of the packages, so releases use a neutral one.
DERIVED="${HIPPO_DERIVED_DATA:-$PWD/.build-xcode}"

# 1. Ensure static llama.cpp (Metal) library is built
Scripts/build-llama-metal.sh

# 2. Generate AppIcon.icns from Resources/AppIcon_1024.png
ICONSET="Resources/AppIcon.iconset"
ICON_OUT="Resources/AppIcon.icns"
if [[ -f "Resources/AppIcon_1024.png" && ! -f "$ICON_OUT" ]]; then
  rm -rf "$ICONSET"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z $size $size "Resources/AppIcon_1024.png" --out "$ICONSET/icon_${size}x${size}.png" > /dev/null
    double=$((size * 2))
    sips -z $double $double "Resources/AppIcon_1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" > /dev/null
  done
  iconutil -c icns "$ICONSET" -o "$ICON_OUT"
  rm -rf "$ICONSET"
  echo "Generated $ICON_OUT"
fi

# 3. Build Release targets via xcodebuild (required so MLX Swift compiles mlx.metallib)
# Coverage off: the generated SwiftPM scheme otherwise instruments the release binaries.
xcodebuild -scheme Hippo-Package -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" \
  CLANG_ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO \
  build > /dev/null

PRODUCTS_DIR="$DERIVED/Build/Products/Release"
APP_BUNDLE="build/Hippo.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$PRODUCTS_DIR/HippoApp" "$APP_BUNDLE/Contents/MacOS/Hippo"
cp "$PRODUCTS_DIR/hippo" "$APP_BUNDLE/Contents/MacOS/hippo-cli"
# Symbols and debug information are of no use in the app.
strip -x -S "$APP_BUNDLE/Contents/MacOS/Hippo" "$APP_BUNDLE/Contents/MacOS/hippo-cli" 2> /dev/null
if [[ -f "Helpers/phonon-coreml-export" ]]; then
  cp "Helpers/phonon-coreml-export" "$APP_BUNDLE/Contents/MacOS/phonon-coreml-export"
  chmod +x "$APP_BUNDLE/Contents/MacOS/phonon-coreml-export"
fi

# Copy MLX Metal bundle and default.metallib beside the binaries and inside Contents/Resources
for bundle in "$PRODUCTS_DIR"/*.bundle; do
  if [[ -d "$bundle" ]]; then
    cp -R "$bundle" "$APP_BUNDLE/Contents/Resources/"
    cp -R "$bundle" "$APP_BUNDLE/Contents/MacOS/"
  fi
done
if [[ -f "$PRODUCTS_DIR/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" ]]; then
  cp "$PRODUCTS_DIR/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" "$APP_BUNDLE/Contents/Resources/default.metallib"
  cp "$PRODUCTS_DIR/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" "$APP_BUNDLE/Contents/MacOS/default.metallib"
  cp "$PRODUCTS_DIR/mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib" "$PRODUCTS_DIR/default.metallib"
fi

if [[ -f "$ICON_OUT" ]]; then
  cp "$ICON_OUT" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

cp -R LICENSE THIRD_PARTY.md LICENSES "$APP_BUNDLE/Contents/Resources/"

# Interface translations (German keys, English table) – compile native Xcode String Catalog (.xcstrings) via xcstringstool
python3 Scripts/translations_en.py > /dev/null
if xcrun --find xcstringstool > /dev/null 2>&1 && [[ -f "Resources/Localization/Localizable.xcstrings" ]]; then
  xcrun xcstringstool compile "Resources/Localization/Localizable.xcstrings" \
    --output-directory "$APP_BUNDLE/Contents/Resources" \
    --language de --language en
else
  cp -R Resources/Localization/*.lproj "$APP_BUNDLE/Contents/Resources/"
fi

# Names in the Services menu and phrases for Siri
for language in de en; do
  cp Resources/Localization/$language.lproj/{ServicesMenu,AppShortcuts}.strings "$APP_BUNDLE/Contents/Resources/$language.lproj/" 2> /dev/null || true
done

# Shortcuts only finds the App Intents through this metadata, which Xcode writes for app targets but not for SwiftPM executables
INTENTS="$DERIVED/Build/Intermediates.noindex/Hippo.build/Release/HippoApp-p.build/Objects-normal/arm64"
echo "$INTENTS/HippoApp-primary.swiftconstvalues" > "$INTENTS/const-values.txt"
xcrun appintentsmetadataprocessor --force --quiet-warnings \
  --output "$APP_BUNDLE/Contents/Resources" \
  --toolchain-dir "$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain" \
  --module-name HippoApp \
  --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
  --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" \
  --platform-family macOS --deployment-target 26.0 --target-triple arm64-apple-macos26.0 \
  --source-file-list "$INTENTS/HippoApp.SwiftFileList" \
  --swift-const-vals-list "$INTENTS/const-values.txt" 2> /dev/null
[[ -f "$APP_BUNDLE/Contents/Resources/Metadata.appintents/extract.actionsdata" ]] || { echo "error: no App Intents metadata"; exit 1; }

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>Hippo</string>
  <key>CFBundleDisplayName</key>
  <string>Hippo</string>
  <key>CFBundleIdentifier</key>
  <string>com.pymolt.Hippo</string>
  <key>CFBundleVersion</key>
  <string>$VERSION</string>
  <key>CFBundleShortVersionString</key>
  <string>$VERSION</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleExecutable</key>
  <string>Hippo</string>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>de</string>
  </array>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>com.pymolt.Hippo.url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>hippo</string>
      </array>
    </dict>
  </array>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key>
      <dict>
        <key>default</key>
        <string>In Hippo suchen</string>
      </dict>
      <key>NSMessage</key>
      <string>searchFromService</string>
      <key>NSPortName</key>
      <string>Hippo</string>
      <key>NSSendTypes</key>
      <array>
        <string>NSStringPboardType</string>
        <string>public.utf8-plain-text</string>
      </array>
    </dict>
    <dict>
      <key>NSMenuItem</key>
      <dict>
        <key>default</key>
        <string>Hippo fragen</string>
      </dict>
      <key>NSMessage</key>
      <string>askFromService</string>
      <key>NSPortName</key>
      <string>Hippo</string>
      <key>NSSendTypes</key>
      <array>
        <string>NSStringPboardType</string>
        <string>public.utf8-plain-text</string>
      </array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Supported Hippo Documents &amp; Recordings</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>com.adobe.pdf</string>
        <string>org.idpf.epub-container</string>
        <string>org.openxmlformats.wordprocessingml.document</string>
        <string>org.openxmlformats.presentationml.presentation</string>
        <string>public.audio</string>
        <string>public.movie</string>
      </array>
    </dict>
  </array>
  <!-- AI servers are user-configured (localhost, Tailscale IPs, LAN hosts) and usually speak plain HTTP. -->
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
  </dict>
</dict>
</plist>
EOF

# 4. Ad-hoc sign the app bundle and embedded binaries/metallibs
echo "Signing app bundle ad-hoc (-)"
for metallib in "$APP_BUNDLE/Contents/Resources"/*.metallib "$APP_BUNDLE/Contents/MacOS"/*.metallib "$APP_BUNDLE/Contents/Resources"/*.bundle/Contents/Resources/*.metallib "$APP_BUNDLE/Contents/MacOS"/*.bundle/Contents/Resources/*.metallib; do
  if [[ -f "$metallib" ]]; then
    codesign --force --sign "-" "$metallib"
  fi
done

for bundle in "$APP_BUNDLE/Contents/Resources"/*.bundle "$APP_BUNDLE/Contents/MacOS"/*.bundle; do
  if [[ -d "$bundle" ]]; then
    codesign --force --sign "-" "$bundle"
  fi
done

if [[ -f "$APP_BUNDLE/Contents/MacOS/phonon-coreml-export" ]]; then
  codesign --force --sign "-" "$APP_BUNDLE/Contents/MacOS/phonon-coreml-export"
fi
codesign --force --sign "-" "$APP_BUNDLE/Contents/MacOS/hippo-cli"
codesign --force --sign "-" "$APP_BUNDLE/Contents/MacOS/Hippo"
codesign --force --deep --sign "-" "$APP_BUNDLE"

# Clean up intermediate xcodebuild artifacts and profraw files
rm -rf "$DERIVED" default.profraw

echo "✅ Built & ad-hoc signed $APP_BUNDLE (CLI/MCP: Contents/MacOS/hippo-cli)"
