#!/usr/bin/env bash
# Verify Shrinkers: module boundaries + build + tests.
#
# The structural rule is the load-bearing part. ShrinkersCore must stay pure
# Foundation so scans, estimates and selection can be tested without a photo
# library, and Photos must appear in exactly one target so no view or engine
# file can silently start reading the library behind the LibraryLoader seam.
#
# Usage: scripts/verify_swift.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
PKG_DIR="${ROOT_DIR}"

if [ ! -d "${PKG_DIR}" ]; then
  echo "error: ${PKG_DIR} does not exist" >&2
  exit 1
fi

fail() { echo "FAIL: $*" >&2; exit 1; }

# --- Module boundaries -------------------------------------------------------
# Forbidden imports, checked per target directory.
core_forbidden='^(import|@_exported[[:space:]]+import)[[:space:]]+(Photos|PhotosUI|AppKit|SwiftUI|AVFoundation)$'
if grep -rEn "${core_forbidden}" "${PKG_DIR}/Sources/ShrinkersCore" >/dev/null 2>&1; then
  grep -rEn "${core_forbidden}" "${PKG_DIR}/Sources/ShrinkersCore" >&2
  fail "ShrinkersCore must not import Photos/PhotosUI/AppKit/SwiftUI/AVFoundation"
fi

# ShrinkersPhotoKit owns the Photos dependency and stays free of SwiftUI UI.
# AppKit is allowed for NSImage previews, as in Keepers; AVFoundation is
# allowed for exporting edited video compositions and playing previews.
photos_kit_forbidden='^(import|@_exported[[:space:]]+import)[[:space:]]+(PhotosUI|SwiftUI)$'
if grep -rEn "${photos_kit_forbidden}" "${PKG_DIR}/Sources/ShrinkersPhotoKit" >/dev/null 2>&1; then
  grep -rEn "${photos_kit_forbidden}" "${PKG_DIR}/Sources/ShrinkersPhotoKit" >&2
  fail "ShrinkersPhotoKit is a non-UI target; SwiftUI belongs in ShrinkersApp"
fi

# ShrinkersEncode owns AVFoundation/ImageIO and must stay free of Photos and UI.
encode_forbidden='^(import|@_exported[[:space:]]+import)[[:space:]]+(Photos|PhotosUI|AppKit|SwiftUI)$'
if grep -rEn "${encode_forbidden}" "${PKG_DIR}/Sources/ShrinkersEncode" >/dev/null 2>&1; then
  grep -rEn "${encode_forbidden}" "${PKG_DIR}/Sources/ShrinkersEncode" >&2
  fail "ShrinkersEncode must not import Photos/PhotosUI/AppKit/SwiftUI"
fi

# AVFoundation appears in the adapter targets only; Core forbids it above.
# Photos is allowed in ShrinkersPhotoKit and nowhere else.
if grep -rEn '^(import|@_exported[[:space:]]+import)[[:space:]]+Photos$' "${PKG_DIR}/Sources/ShrinkersApp" >/dev/null 2>&1; then
  fail "ShrinkersApp must reach the library through ShrinkersCore's LibraryLoader"
fi
if grep -rEn '^(import|@_exported[[:space:]]+import)[[:space:]]+Photos$' "${PKG_DIR}/Sources/ShrinkersCore" >/dev/null 2>&1; then
  fail "ShrinkersCore must not import Photos"
fi

echo "module boundaries: ok"

# --- no network code ---------------------------------------------------------
# AGENTS invariant: no uploads, no accounts, no telemetry, no update check.
# URL(string:) / URL(fileURLWithPath:) are local and allowed; PhotoKit's
# isNetworkAccessAllowed is iCloud access, not app network code.
network_tokens='URLSession|URLRequest|NWConnection|NWListener|NWPathMonitor|WKWebView|(^|[[:space:]])import[[:space:]]+(Network|WebKit|CFNetwork)([[:space:]]|$)'
if grep -rEn "${network_tokens}" "${PKG_DIR}/Sources" >/dev/null 2>&1; then
  grep -rEn "${network_tokens}" "${PKG_DIR}/Sources" >&2
  fail "network APIs are forbidden in Sources"
fi

echo "no network code: ok"

# --- localization parity ------------------------------------------------------
# SwiftUI falls back to the raw English key when a lookup misses, so a string
# missing from one locale is invisible in English and wrong everywhere else.
# Every *.lproj must define the same keys as the first one, each once, with a
# non-empty value.
keys_dir="$(mktemp -d -t shrinkers-l10n)"
trap 'rm -rf "${keys_dir}"' EXIT
lproj_count=0
ref_keys=""
while IFS= read -r lproj; do
  loc="$(basename "${lproj}" .lproj)"
  strings="${lproj}/Localizable.strings"
  [ -f "${strings}" ] || fail "missing Localizable.strings in ${loc}.lproj"
  if grep -nE '^"[^"]*"[[:space:]]*=[[:space:]]*"";' "${strings}" >/dev/null 2>&1; then
    grep -nE '^"[^"]*"[[:space:]]*=[[:space:]]*"";' "${strings}" >&2
    fail "empty localization value in ${loc}.lproj"
  fi
  keys_file="${keys_dir}/${loc}.keys"
  sed -n 's/^"\(.*\)"[[:space:]]*=[[:space:]]*"\(.*\)";$/\1/p' "${strings}" | LC_ALL=C sort > "${keys_file}"
  # With a UTF-8 collation, BSD uniq treats "Key" and "Key…" as equal and
  # reports them as duplicates; compare bytes like the sort does.
  if LC_ALL=C sort "${keys_file}" | LC_ALL=C uniq -d | LC_ALL=C grep . >/dev/null 2>&1; then
    LC_ALL=C sort "${keys_file}" | LC_ALL=C uniq -d >&2
    fail "duplicate localization keys in ${loc}.lproj"
  fi
  lproj_count=$((lproj_count + 1))
  if [ -z "${ref_keys}" ]; then
    ref_keys="${keys_file}"
  elif ! diff -u "${ref_keys}" "${keys_file}" > "${keys_dir}/diff.txt"; then
    cat "${keys_dir}/diff.txt" >&2
    fail "localization keys differ between locales (reference vs ${loc}.lproj)"
  fi
done < <(find "${PKG_DIR}/Sources" -type d -name '*.lproj' | LC_ALL=C sort)

if [ "${lproj_count}" -eq 0 ]; then
  fail "no localization bundles found under Sources"
fi
echo "localization parity: ok (${lproj_count} locales, $(wc -l < "${ref_keys}" | tr -d ' ') keys)"

# --- build + tests ----------------------------------------------------------
cd "${PKG_DIR}"

# swift build emits benign ld warnings about missing CLT framework search
# paths; they are noise, not failures. Anything else gets surfaced.
build_log="$(mktemp -t shrinkers-swift-build)"
trap 'rm -f "${build_log}"; rm -rf "${keys_dir}"' EXIT

# Any `swift` invocation can hit the macro-plugin resolution flake documented
# below, so the build gets the same bounded retry as the tests.
MAX_BUILD_ATTEMPTS=3
build_attempt=1
while true; do
  if swift build >"${build_log}" 2>&1; then
    break
  fi
  if grep -qE '(TestingMacros|SwiftUIMacros).*could not be found' "${build_log}" && [ "${build_attempt}" -lt "${MAX_BUILD_ATTEMPTS}" ]; then
    echo "note: Swift macro-plugin resolution flake (attempt ${build_attempt}) — retrying"
    build_attempt=$((build_attempt + 1))
    continue
  fi
  cat "${build_log}" >&2
  fail "swift build failed"
done
grep -v 'ld: warning: search path' "${build_log}" | grep -E 'warning:|error:' && true

echo "build: ok"

run_tests() {
  # On CI, stream the runner's output live so a stall names its last test, and
  # run serially: the hosted runner is a VM whose pooled video encoder never
  # frees when the AVFoundation suites encode at the same time, and the test
  # process then hangs until the job times out.
  if [ -n "${CI:-}" ]; then
    swift test --no-parallel 2>&1 | tee "${build_log}"
    return "${PIPESTATUS[0]}"
  fi
  swift test >"${build_log}" 2>&1
}

# `swift test` has a known intermittent failure with this CLT: the explicit
# module build planning sometimes omits the `-load-resolved-plugin
# …TestingMacros` argument, and that file dies with "external macro
# implementation type 'TestingMacros.…' could not be found". The same sources
# pass on an immediate rebuild; it is an upstream SwiftPM race (Swift 6.4.x +
# CLT only), not a source-level problem. Retry twice on exactly that signature
# — never retry a real failure.
MAX_TEST_ATTEMPTS=3
attempt=1
while true; do
  if run_tests; then
    break
  fi
  if grep -qE '(TestingMacros|SwiftUIMacros).*could not be found' "${build_log}" && [ "${attempt}" -lt "${MAX_TEST_ATTEMPTS}" ]; then
    echo "note: Swift Testing macro-plugin resolution flake (attempt ${attempt}) — retrying"
    attempt=$((attempt + 1))
    continue
  fi
  [ -n "${CI:-}" ] || cat "${build_log}" >&2
  fail "swift test failed"
done

summary="$(grep -E '^✔ Test run with' "${build_log}" | tail -1)"
echo "tests: ok${summary:+ — ${summary#✔ }}"
