#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="dieuthyno"
ARCH="${ARCH:-universal}"
BUILD_DIR="${ROOT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
ZIP_PATH="${BUILD_DIR}/${APP_NAME}.app.zip"

mkdir -p "$BUILD_DIR"

echo "==> Building ${APP_NAME} & dieuthyno-smc (${ARCH}, release)..."
if [[ "$ARCH" == "universal" ]]; then
  # Build arm64 and x86_64 separately via SwiftPM's native llbuild backend and merge with lipo
  # instead of dual --arch flags (which route through XCBuild and fail on Xcode 16 SwiftPM graphs).
  swift build -c release --arch arm64 --product "$APP_NAME"
  swift build -c release --arch arm64 --product dieuthyno-smc
  ARM64_BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"

  swift build -c release --arch x86_64 --product "$APP_NAME"
  swift build -c release --arch x86_64 --product dieuthyno-smc
  X86_64_BIN_DIR="$(swift build -c release --arch x86_64 --show-bin-path)"

  BIN_DIR="${BUILD_DIR}/universal-bin"
  rm -rf "$BIN_DIR"
  mkdir -p "$BIN_DIR"
  lipo -create "${ARM64_BIN_DIR}/${APP_NAME}" "${X86_64_BIN_DIR}/${APP_NAME}" -output "${BIN_DIR}/${APP_NAME}"
  lipo -create "${ARM64_BIN_DIR}/dieuthyno-smc" "${X86_64_BIN_DIR}/dieuthyno-smc" -output "${BIN_DIR}/dieuthyno-smc"
  chmod 755 "${BIN_DIR}/${APP_NAME}" "${BIN_DIR}/dieuthyno-smc"

  for fw in "${ARM64_BIN_DIR}"/*.framework; do
    if [[ -d "$fw" ]]; then
      fw_name="$(basename "$fw")"
      ditto "$fw" "${BIN_DIR}/${fw_name}"
      fw_stem="${fw_name%.framework}"
      fw_bin="${BIN_DIR}/${fw_name}/${fw_stem}"
      x86_fw_bin="${X86_64_BIN_DIR}/${fw_name}/${fw_stem}"
      if [[ -f "$fw_bin" && -f "$x86_fw_bin" ]]; then
        fw_bin_real="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$fw_bin")"
        x86_fw_bin_real="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$x86_fw_bin")"
        if ! lipo -info "$fw_bin_real" 2>/dev/null | grep -qw "x86_64"; then
          lipo -create "$fw_bin_real" "$x86_fw_bin_real" -output "${fw_bin_real}.universal"
          mv "${fw_bin_real}.universal" "$fw_bin_real"
        fi
      fi
    fi
  done
  XCODE_ARCHS="arm64 x86_64"
else
  swift build -c release --arch "$ARCH" --product "$APP_NAME"
  swift build -c release --arch "$ARCH" --product dieuthyno-smc
  BIN_DIR="$(swift build -c release --arch "$ARCH" --show-bin-path)"
  XCODE_ARCHS="$ARCH"
fi

BIN_PATH="${BIN_DIR}/${APP_NAME}"
HELPER_BIN_PATH="${BIN_DIR}/dieuthyno-smc"
test -x "$BIN_PATH"
test -x "$HELPER_BIN_PATH"

MARKETING_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${ROOT_DIR}/Resources/Info.plist")"
BUILD_VERSION="${DIEUTHYNO_BUILD_NUMBER:-1}"

WIDGET_PROJECT="${ROOT_DIR}/WidgetExtension/DieuthynoFotMobWidgetExtension.xcodeproj"
WIDGET_PBXPROJ="${WIDGET_PROJECT}/project.pbxproj"
WIDGET_SOURCES_DIR="${ROOT_DIR}/Sources/DieuthynoFotMobWidget"
WIDGET_DERIVED_DIR="${BUILD_DIR}/xcode-widget-extension"
WIDGET_BUILT_APPEX="${WIDGET_DERIVED_DIR}/Build/Products/Release/DieuthynoFotMobWidget.appex"
WIDGET_APPEX="${APP_BUNDLE}/Contents/PlugIns/DieuthynoFotMobWidget.appex"
WIDGET_ENTITLEMENTS="${ROOT_DIR}/Resources/FotMobWidget.entitlements"
APP_ENTITLEMENTS="${ROOT_DIR}/Resources/Dieuthyno.entitlements"

echo "==> Verifying DieuthynoFotMobWidget sources match Xcode project..."
python3 - "$WIDGET_SOURCES_DIR" "$WIDGET_PBXPROJ" <<'PY'
import os, re, sys

sources_dir, pbxproj_path = sys.argv[1], sys.argv[2]
disk_files = sorted(f for f in os.listdir(sources_dir) if f.endswith(".swift"))
with open(pbxproj_path, "r", encoding="utf-8") as fh:
    pbxproj = fh.read()

# Match PBXBuildFile entries in Sources phase: "/* Foo.swift in Sources */"
proj_files = sorted(set(re.findall(r"/\*\s*([A-Za-z0-9_.-]+\.swift)\s+in Sources\s*\*/", pbxproj)))
if disk_files != proj_files:
    sys.stderr.write(
        "ERROR: Sources/DieuthynoFotMobWidget Swift files drifted from DieuthynoFotMobWidgetExtension.xcodeproj!\n"
        f"  On disk: {disk_files}\n"
        f"  In pbxproj: {proj_files}\n"
    )
    sys.exit(1)
print(f"Widget source list aligned ({len(disk_files)} Swift files).")
PY

echo "==> Building DieuthynoFotMobWidget.appex via xcodebuild (${XCODE_ARCHS}, Release)..."
rm -rf "$WIDGET_DERIVED_DIR"
xcodebuild \
  -project "$WIDGET_PROJECT" \
  -scheme DieuthynoFotMobWidgetExtension \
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
test -x "${WIDGET_BUILT_APPEX}/Contents/MacOS/DieuthynoFotMobWidget"

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE" "$ZIP_PATH"
mkdir -p \
  "${APP_BUNDLE}/Contents/MacOS" \
  "${APP_BUNDLE}/Contents/Frameworks" \
  "${APP_BUNDLE}/Contents/Helpers" \
  "${APP_BUNDLE}/Contents/PlugIns" \
  "${APP_BUNDLE}/Contents/Resources"

cp "$BIN_PATH" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "$HELPER_BIN_PATH" "${APP_BUNDLE}/Contents/Helpers/dieuthyno-smc"
chmod 755 "${APP_BUNDLE}/Contents/Helpers/dieuthyno-smc"
cp -R "$WIDGET_BUILT_APPEX" "$WIDGET_APPEX"
chmod 755 "${WIDGET_APPEX}/Contents/MacOS/DieuthynoFotMobWidget"
cp "${ROOT_DIR}/Resources/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"

# Embed Notch runtime resources (MediaRemoteAdapter and compiled asset catalog)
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
if [[ -n "${DIEUTHYNO_BUILD_COMMIT:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :DieuthynoBuildCommit" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :DieuthynoBuildCommit string ${DIEUTHYNO_BUILD_COMMIT}" "$PLIST"
fi
if [[ -n "${DIEUTHYNO_BUILD_SHORT_COMMIT:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :DieuthynoBuildShortCommit" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :DieuthynoBuildShortCommit string ${DIEUTHYNO_BUILD_SHORT_COMMIT}" "$PLIST"
fi
if [[ -n "${DIEUTHYNO_BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${DIEUTHYNO_BUILD_NUMBER}" "$PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${DIEUTHYNO_BUILD_NUMBER}" "$WIDGET_PLIST"
  /usr/libexec/PlistBuddy -c "Delete :DieuthynoBuildNumber" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :DieuthynoBuildNumber integer ${DIEUTHYNO_BUILD_NUMBER}" "$PLIST"
fi
if [[ -n "${DIEUTHYNO_BUILD_DATE:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Delete :DieuthynoBuildDate" "$PLIST" 2>/dev/null || true
  /usr/libexec/PlistBuddy -c "Add :DieuthynoBuildDate string ${DIEUTHYNO_BUILD_DATE}" "$PLIST"
fi

echo "==> Generating AppIcon.icns..."
swift "${ROOT_DIR}/scripts/generate-icon.swift" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

chmod -R u+w "$APP_BUNDLE"
xattr -cr "$APP_BUNDLE"
find "$APP_BUNDLE" -name '._*' -delete

if [[ -n "${DIEUTHYNO_CODESIGN_IDENTITY:-}" ]]; then
  echo "==> Signing ${APP_BUNDLE} with identity '${DIEUTHYNO_CODESIGN_IDENTITY}'..."
  SIGN_ARGS=(--force --sign "${DIEUTHYNO_CODESIGN_IDENTITY}")
  if [[ -n "${DIEUTHYNO_CODESIGN_KEYCHAIN:-}" ]]; then
    SIGN_ARGS+=(--keychain "${DIEUTHYNO_CODESIGN_KEYCHAIN}")
  fi
  APP_SIGN_ARGS=()
  if [[ "${DIEUTHYNO_CODESIGN_IDENTITY}" == "Developer ID Application:"* || "${DIEUTHYNO_CODESIGN_HARDENED:-0}" == "1" ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
    # The hardened runtime blocks camera, calendar, location and Apple events without these.
    APP_SIGN_ARGS=(--entitlements "$APP_ENTITLEMENTS")
  fi
  codesign "${SIGN_ARGS[@]}" "${APP_BUNDLE}/Contents/Helpers/dieuthyno-smc"
  codesign "${SIGN_ARGS[@]}" "${APP_BUNDLE}/Contents/Resources/MediaRemoteAdapterTestClient"
  for fw in "${APP_BUNDLE}/Contents/Frameworks"/*.framework; do
    if [[ -d "$fw" ]]; then
      codesign "${SIGN_ARGS[@]}" "$fw"
    fi
  done
  codesign "${SIGN_ARGS[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "${WIDGET_APPEX}/Contents/MacOS/DieuthynoFotMobWidget"
  codesign "${SIGN_ARGS[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
  codesign "${SIGN_ARGS[@]}" ${APP_SIGN_ARGS[@]+"${APP_SIGN_ARGS[@]}"} "$APP_BUNDLE"
else
  echo "==> Ad-hoc signing ${APP_BUNDLE}..."
  codesign --force --sign - "${APP_BUNDLE}/Contents/Helpers/dieuthyno-smc"
  codesign --force --sign - "${APP_BUNDLE}/Contents/Resources/MediaRemoteAdapterTestClient"
  for fw in "${APP_BUNDLE}/Contents/Frameworks"/*.framework; do
    if [[ -d "$fw" ]]; then
      codesign --force --sign - "$fw"
    fi
  done
  codesign --force --sign - --entitlements "$WIDGET_ENTITLEMENTS" "${WIDGET_APPEX}/Contents/MacOS/DieuthynoFotMobWidget"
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
test "$WIDGET_BUNDLE_ID" = "com.orvoss.dieuthyno.fotmob-widget"

XPC_CHECK_OUTPUT="$("${WIDGET_APPEX}/Contents/MacOS/DieuthynoFotMobWidget" 2>&1 || true)"
echo "Widget direct-exec check: ${XPC_CHECK_OUTPUT}"
if [[ "$XPC_CHECK_OUTPUT" != *"An XPC Service cannot be run directly."* ]]; then
  echo "ERROR: DieuthynoFotMobWidget binary did not behave as an XPC app extension!" >&2
  exit 1
fi

echo "==> Verifying binary architectures (${XCODE_ARCHS})..."
verify_binary_archs() {
  local binary_path="$1"
  local info
  info="$(lipo -info "$binary_path")"
  echo "  ${info}"
  for expected_arch in $XCODE_ARCHS; do
    if ! grep -qw "$expected_arch" <<< "$info"; then
      echo "ERROR: ${binary_path} is missing expected architecture '${expected_arch}' (lipo: ${info})" >&2
      exit 1
    fi
  done
}
verify_binary_archs "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
verify_binary_archs "${APP_BUNDLE}/Contents/Helpers/dieuthyno-smc"
verify_binary_archs "${WIDGET_APPEX}/Contents/MacOS/DieuthynoFotMobWidget"

echo "==> Packaging ${ZIP_PATH}..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

if [[ -n "${APPLE_NOTARY_KEYCHAIN_PROFILE:-}" ]] || \
   [[ -n "${APPLE_NOTARY_APPLE_ID:-}" && -n "${APPLE_NOTARY_TEAM_ID:-}" && -n "${APPLE_NOTARY_APP_PASSWORD:-}" ]]; then
  if [[ "${DIEUTHYNO_CODESIGN_IDENTITY:-}" != "Developer ID Application:"* ]]; then
    echo "==> Skipping notarization: APPLE_NOTARY_* is set, but DIEUTHYNO_CODESIGN_IDENTITY is not a Developer ID Application identity."
  else
    echo "==> Submitting ${ZIP_PATH} for Apple notarization..."
    NOTARY_ARGS=(submit "$ZIP_PATH" --wait)
    if [[ -n "${APPLE_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
      NOTARY_ARGS+=(--keychain-profile "${APPLE_NOTARY_KEYCHAIN_PROFILE}")
    else
      NOTARY_ARGS+=(
        --apple-id "${APPLE_NOTARY_APPLE_ID}"
        --team-id "${APPLE_NOTARY_TEAM_ID}"
        --password "${APPLE_NOTARY_APP_PASSWORD}"
      )
    fi
    xcrun notarytool "${NOTARY_ARGS[@]}"
    echo "==> Stapling notarization ticket to ${APP_BUNDLE}..."
    xcrun stapler staple "$APP_BUNDLE"
    xcrun stapler validate "$APP_BUNDLE"
    echo "==> Re-packaging stapled ${ZIP_PATH}..."
    rm -f "$ZIP_PATH"
    ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  fi
else
  echo "==> Skipping notarization (no APPLE_NOTARY_* credentials configured)."
fi

echo "==> Done: ${APP_BUNDLE} and ${ZIP_PATH}"
