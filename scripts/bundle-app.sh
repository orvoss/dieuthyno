#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="orvios"
ARCH="${ARCH:-universal}"
BUILD_DIR="${ROOT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
ZIP_PATH="${BUILD_DIR}/${APP_NAME}.app.zip"

mkdir -p "$BUILD_DIR"

echo "==> Building ${APP_NAME} & orvios-smc (${ARCH}, release)..."
if [[ "$ARCH" == "universal" ]]; then
  swift build -c release --arch arm64 --arch x86_64 --product "$APP_NAME"
  swift build -c release --arch arm64 --arch x86_64 --product orvios-smc
  BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
  XCODE_ARCHS="arm64 x86_64"
else
  swift build -c release --arch "$ARCH" --product "$APP_NAME"
  swift build -c release --arch "$ARCH" --product orvios-smc
  BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"
  XCODE_ARCHS="$ARCH"
fi

BIN_PATH="${BIN_DIR}/${APP_NAME}"
HELPER_BIN_PATH="${BIN_DIR}/orvios-smc"
test -x "$BIN_PATH"
test -x "$HELPER_BIN_PATH"

MARKETING_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${ROOT_DIR}/Resources/Info.plist")"
BUILD_VERSION="${ORVIOS_BUILD_NUMBER:-1}"

WIDGET_PROJECT="${ROOT_DIR}/WidgetExtension/OrviosFotMobWidgetExtension.xcodeproj"
WIDGET_DERIVED_DIR="${BUILD_DIR}/xcode-widget-extension"
WIDGET_BUILT_APPEX="${WIDGET_DERIVED_DIR}/Build/Products/Release/OrviosFotMobWidget.appex"
WIDGET_APPEX="${APP_BUNDLE}/Contents/PlugIns/OrviosFotMobWidget.appex"
WIDGET_ENTITLEMENTS="${ROOT_DIR}/Resources/FotMobWidget.entitlements"

echo "==> Building OrviosFotMobWidget.appex via xcodebuild (${XCODE_ARCHS}, Release)..."
rm -rf "$WIDGET_DERIVED_DIR"
xcodebuild \
  -project "$WIDGET_PROJECT" \
  -scheme OrviosFotMobWidgetExtension \
  -configuration Release \
  -destination "generic/platform=macOS" \
  -derivedDataPath "$WIDGET_DERIVED_DIR" \
  -skipMacroValidation \
  -skipPackagePluginValidation \
  MARKETING_VERSION="$MARKETING_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_VERSION" \
  CODE_SIGNING_ALLOWED=NO \
  ARCHS="$XCODE_ARCHS" \
  ONLY_ACTIVE_ARCH=NO \
  build

test -d "$WIDGET_BUILT_APPEX"
test -x "${WIDGET_BUILT_APPEX}/Contents/MacOS/OrviosFotMobWidget"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE" "$ZIP_PATH"
mkdir -p \
  "${APP_BUNDLE}/Contents/MacOS" \
  "${APP_BUNDLE}/Contents/Frameworks" \
  "${APP_BUNDLE}/Contents/Helpers" \
  "${APP_BUNDLE}/Contents/PlugIns" \
  "${APP_BUNDLE}/Contents/Resources"

cp "$BIN_PATH" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "$HELPER_BIN_PATH" "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
chmod 755 "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
cp -R "$WIDGET_BUILT_APPEX" "$WIDGET_APPEX"
chmod 755 "${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

# Embed Notch runtime resources (welcome audio, MediaRemoteAdapter, and compiled asset catalog)
cp "${ROOT_DIR}/Resources/boring.m4a" "${APP_BUNDLE}/Contents/Resources/boring.m4a"
cp "${ROOT_DIR}/Resources/mediaremote-adapter/mediaremote-adapter.pl" "${APP_BUNDLE}/Contents/Resources/mediaremote-adapter.pl"
chmod 755 "${APP_BUNDLE}/Contents/Resources/mediaremote-adapter.pl"
cp "${ROOT_DIR}/Resources/mediaremote-adapter/MediaRemoteAdapterTestClient" "${APP_BUNDLE}/Contents/Resources/MediaRemoteAdapterTestClient"
chmod 755 "${APP_BUNDLE}/Contents/Resources/MediaRemoteAdapterTestClient"
ditto "${ROOT_DIR}/Resources/mediaremote-adapter/MediaRemoteAdapter.framework" "${APP_BUNDLE}/Contents/Frameworks/MediaRemoteAdapter.framework"

# Copy any dynamic SwiftPM frameworks (e.g. Lottie) produced next to the binary
EMBEDDED_DYNAMIC_FW=0
for fw in "${BIN_DIR}"/*.framework; do
  if [[ -d "$fw" ]]; then
    fw_name="$(basename "$fw")"
    echo "==> Embedding SwiftPM framework ${fw_name}..."
    ditto "$fw" "${APP_BUNDLE}/Contents/Frameworks/${fw_name}"
    EMBEDDED_DYNAMIC_FW=1
  fi
done
if [[ "$EMBEDDED_DYNAMIC_FW" == "1" ]]; then
  install_name_tool -add_rpath "@executable_path/../Frameworks" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}" 2>/dev/null || true
fi

echo "==> Compiling NotchAssets.xcassets..."
xcrun actool "${ROOT_DIR}/Resources/NotchAssets.xcassets" \
  --compile "${APP_BUNDLE}/Contents/Resources" \
  --platform macosx \
  --minimum-deployment-target 14.0 \
  --output-partial-info-plist "${BUILD_DIR}/notch-assets-info.plist" >/dev/null
rm -f "${BUILD_DIR}/notch-assets-info.plist"

PLIST="${APP_BUNDLE}/Contents/Info.plist"
WIDGET_PLIST="${WIDGET_APPEX}/Contents/Info.plist"
if [[ -n "${ORVIOS_BUILD_COMMIT:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildCommit" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildCommit string ${ORVIOS_BUILD_COMMIT}" "$PLIST"
fi
if [[ -n "${ORVIOS_BUILD_SHORT_COMMIT:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildShortCommit" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildShortCommit string ${ORVIOS_BUILD_SHORT_COMMIT}" "$PLIST"
fi
if [[ -n "${ORVIOS_BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${ORVIOS_BUILD_NUMBER}" "$PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${ORVIOS_BUILD_NUMBER}" "$WIDGET_PLIST"
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildNumber" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildNumber integer ${ORVIOS_BUILD_NUMBER}" "$PLIST"
fi
if [[ -n "${ORVIOS_BUILD_DATE:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :OrviosBuildDate" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :OrviosBuildDate string ${ORVIOS_BUILD_DATE}" "$PLIST"
fi

echo "==> Generating AppIcon.icns..."
swift "${ROOT_DIR}/scripts/generate-icon.swift" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

chmod -R u+w "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE"
find "$APP_BUNDLE" -name '._*' -delete

if [[ -n "${ORVIOS_CODESIGN_IDENTITY:-}" ]]; then
  echo "==> Signing ${APP_BUNDLE} with identity '${ORVIOS_CODESIGN_IDENTITY}'..."
  SIGN_ARGS=(--force --sign "${ORVIOS_CODESIGN_IDENTITY}")
  if [[ -n "${ORVIOS_CODESIGN_KEYCHAIN:-}" ]]; then
    SIGN_ARGS+=(--keychain "${ORVIOS_CODESIGN_KEYCHAIN}")
  fi
  if [[ "${ORVIOS_CODESIGN_IDENTITY}" == "Developer ID Application:"* || "${ORVIOS_CODESIGN_HARDENED:-0}" == "1" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
  fi
  codesign "${SIGN_ARGS[@]}" "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
  codesign "${SIGN_ARGS[@]}" "${APP_BUNDLE}/Contents/Resources/MediaRemoteAdapterTestClient"
  for fw in "${APP_BUNDLE}/Contents/Frameworks"/*.framework; do
    if [[ -d "$fw" ]]; then
      codesign "${SIGN_ARGS[@]}" "$fw"
    fi
  done
  codesign "${SIGN_ARGS[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget"
  codesign "${SIGN_ARGS[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
  codesign "${SIGN_ARGS[@]}" "$APP_BUNDLE"
else
  echo "==> Ad-hoc signing ${APP_BUNDLE}..."
  codesign --force --sign - "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
  codesign --force --sign - "${APP_BUNDLE}/Contents/Resources/MediaRemoteAdapterTestClient"
  for fw in "${APP_BUNDLE}/Contents/Frameworks"/*.framework; do
    if [[ -d "$fw" ]]; then
      codesign --force --sign - "$fw"
    fi
  done
  codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget"
  codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
  codesign --force --sign - "$APP_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
echo "==> Designated requirement:"
codesign -d -r- "$APP_BUNDLE" 2>&1 || true

echo "==> Verifying widget extension bundle..."
plutil -lint "$WIDGET_PLIST"
WIDGET_PKG_TYPE="$(/usr/libexec/PlistBuddy -c "Print :CFBundlePackageType" "$WIDGET_PLIST")"
WIDGET_EXT_POINT="$(/usr/libexec/PlistBuddy -c "Print :NSExtension:NSExtensionPointIdentifier" "$WIDGET_PLIST")"
WIDGET_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$WIDGET_PLIST")"
test "$WIDGET_PKG_TYPE" = "XPC!"
test "$WIDGET_EXT_POINT" = "com.apple.widgetkit-extension"
test "$WIDGET_BUNDLE_ID" = "com.orvoss.orvios.fotmob-widget"

XPC_CHECK_OUTPUT="$("${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget" 2>&1 || true)"
echo "Widget direct-exec check: ${XPC_CHECK_OUTPUT}"
if [[ "$XPC_CHECK_OUTPUT" != *"An XPC Service cannot be run directly."* ]]; then
  echo "ERROR: OrviosFotMobWidget binary did not behave as an XPC app extension!" >&2
  exit 1
fi

echo "==> Verifying binary architectures..."
lipo -info "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
lipo -info "${APP_BUNDLE}/Contents/Helpers/orvios-smc"
lipo -info "${WIDGET_APPEX}/Contents/MacOS/OrviosFotMobWidget"

echo "==> Packaging ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Done: ${APP_BUNDLE} and ${ZIP_PATH}"
