#!/bin/zsh
# Builds Slate and wraps it in a signed .app bundle at build/Slate.app
#   UNIVERSAL=1      build arm64 + x86_64 slices and merge with lipo (release builds)
#   SIGN_IDENTITY=…  override the signing identity (default: ad-hoc "-")
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Slate"
BUNDLE_ID="com.altslate.slate"
VERSION="${VERSION:-$(tr -d '[:space:]' < VERSION)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP="build/${APP_NAME}.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN="$APP/Contents/MacOS/${APP_NAME}"

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  SLICE_DIR="$(mktemp -d)"
  trap 'rm -rf "$SLICE_DIR"' EXIT
  SLICES=()
  for triple in arm64-apple-macosx x86_64-apple-macosx; do
    swift build -c release --product Slate --triple "$triple"
    BIN_DIR="$(swift build -c release --product Slate --triple "$triple" --show-bin-path)"
    cp "${BIN_DIR}/Slate" "${SLICE_DIR}/Slate-${triple}"
    SLICES+=("${SLICE_DIR}/Slate-${triple}")
  done
  lipo -create -output "$BIN" "${SLICES[@]}"
else
  swift build -c release --product Slate
  BIN_DIR="$(swift build -c release --product Slate --show-bin-path)"
  cp "${BIN_DIR}/Slate" "$BIN"
fi

[[ -f Resources/AppIcon.icns ]] || ./scripts/make-icns.sh
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>${APP_NAME}</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>${APP_NAME}</string>
  <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Copyright © AltSlate Labs</string>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Source Code &amp; Text</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.source-code</string>
        <string>public.plain-text</string>
        <string>public.html</string>
        <string>net.daringfireball.markdown</string>
        <string>public.json</string>
        <string>public.yaml</string>
        <string>public.xml</string>
        <string>public.folder</string>
        <string>public.item</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

echo "APPL????" > "$APP/Contents/PkgInfo"

SIGN_FLAGS=(--force --options runtime --entitlements Resources/Slate.entitlements --identifier "$BUNDLE_ID")
[[ "$SIGN_IDENTITY" == Developer\ ID\ Application* ]] && SIGN_FLAGS+=(--timestamp)
codesign "${SIGN_FLAGS[@]}" --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict --verbose=1 "$APP"
echo "Built $APP v${VERSION} ($(lipo -archs "$BIN"))"
