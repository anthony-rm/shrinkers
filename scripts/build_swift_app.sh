#!/usr/bin/env bash
# Build Shrinkers.app from the Swift package.
#
# Pipeline: universal release build (arm64 + x86_64), assemble the .app by
# hand (executable + Info.plist + icon + localizations), ad-hoc codesign. No
# Developer ID, no notarization, permanently.
#
# Usage: scripts/build_swift_app.sh [--launch]
#   --launch: open the built app after a successful build (smoke test).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PKG_DIR="${ROOT_DIR}"
SWIFT_BUILD_FLAGS=(-c release --arch arm64 --arch x86_64)
BUILD_DIR="$(cd "${PKG_DIR}" && swift build "${SWIFT_BUILD_FLAGS[@]}" --show-bin-path)"
DIST_DIR="${ROOT_DIR}/dist"
APP_PATH="${DIST_DIR}/Shrinkers.app"
ICON="${DIST_DIR}/AppIcon.icns"

fail() { echo "error: $*" >&2; exit 1; }

# --- release build ----------------------------------------------------------
# Bounded retry on the known CLT macro-plugin flake (see verify_swift.sh for
# the signature); a real compile error surfaces in full and stops the script.
log="$(mktemp -t shrinkers-swift-release)"
trap 'rm -f "${log}"' EXIT

build_ok=0
for attempt in 1 2 3; do
  if ( cd "${PKG_DIR}" && swift build "${SWIFT_BUILD_FLAGS[@]}" ) >"${log}" 2>&1; then
    build_ok=1
    break
  fi
  if grep -q 'TestingMacros.*could not be found' "${log}" && [ "${attempt}" -lt 3 ]; then
    echo "note: CLT macro-plugin flake (attempt ${attempt}) — retrying"
    continue
  fi
  cat "${log}" >&2
  fail "swift build -c release failed"
done
[ "${build_ok}" -eq 1 ] || fail "swift build -c release failed"
grep -E 'warning:' "${log}" | grep -v 'ld: warning: search path' || true

BINARY="${BUILD_DIR}/ShrinkersApp"
[ -x "${BINARY}" ] || fail "release binary missing at ${BINARY}"

# --- assemble the bundle -----------------------------------------------------
rm -rf "${APP_PATH}"
mkdir -p "${APP_PATH}/Contents/MacOS" "${APP_PATH}/Contents/Resources"

cp "${BINARY}" "${APP_PATH}/Contents/MacOS/Shrinkers"
BIN_SIZE="$(du -h "${APP_PATH}/Contents/MacOS/Shrinkers" | cut -f1)"
ARCHS="$(lipo -archs "${APP_PATH}/Contents/MacOS/Shrinkers")"

# --- icon ---------------------------------------------------------------------
# The .icns is generated, not committed: scripts/make_app_icon.sh is its
# reproducible source.
if [ ! -f "${ICON}" ]; then
  echo "note: no AppIcon.icns in dist/ — generating"
  "${SCRIPT_DIR}/make_app_icon.sh" "${ICON}"
fi

cat > "${APP_PATH}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>Shrinkers</string>
    <key>CFBundleDisplayName</key>
    <string>Shrinkers</string>
    <key>CFBundleIdentifier</key>
    <string>com.shrinkers.desktop</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>fr</string>
        <string>de</string>
        <string>es</string>
        <string>ja</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleVersion</key>
    <string>0.2.0</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.0</string>
    <key>CFBundleExecutable</key>
    <string>Shrinkers</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPhotoLibraryUsageDescription</key>
    <string>Shrinkers reads your photo library to find the largest photos and videos and estimate the space smaller copies would save. It never changes your library during a scan; replacements happen only on your command and only after the copy is verified.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Shrinkers reads and restores an item's title, caption and keywords through Photos when it replaces a compressed item, so nothing is lost.</string>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
</dict>
</plist>
PLIST

if [ -f "${ICON}" ]; then
  cp "${ICON}" "${APP_PATH}/Contents/Resources/AppIcon.icns"
fi

# --- localizations ------------------------------------------------------------
# SwiftPM packs Resources/*.lproj into Shrinkers_ShrinkersApp.bundle; SwiftUI
# text resolves through the app's main bundle, so the .lproj folders must sit
# directly in Contents/Resources.
RESOURCE_BUNDLE="${BUILD_DIR}/Shrinkers_ShrinkersApp.bundle"
rm -rf "${APP_PATH}/Contents/Resources/"*.lproj
if [ -d "${RESOURCE_BUNDLE}" ]; then
  while IFS= read -r lproj; do
    [ -f "${lproj}/Localizable.strings" ] || continue
    cp -R "${lproj}" "${APP_PATH}/Contents/Resources/"
  done < <(find "${RESOURCE_BUNDLE}" -maxdepth 3 -type d -name '*.lproj')
fi

# --- ad-hoc signing (permanent state, by user decision) -----------------------
codesign --force --sign - "${APP_PATH}" >/dev/null 2>&1 \
  || fail "ad-hoc codesign failed"
codesign --verify --strict "${APP_PATH}" >/dev/null 2>&1 \
  || fail "signature does not verify"

# --- launch smoke test (optional) ---------------------------------------------
if [ "${1:-}" = "--launch" ]; then
  open "${APP_PATH}"
  sleep 2
  pgrep -x Shrinkers >/dev/null || fail "launched app is not running after 2 s"
  echo "Smoke test: app is running."
fi

echo "Built ${APP_PATH} (${ARCHS}, ${BIN_SIZE}, ad-hoc signed)."
