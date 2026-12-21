#!/bin/bash
set -euo pipefail

# Only execute when generating dSYMs for iOS device builds:
# MapLibre's separate dSYM archive contains arm64 device symbols only, and Debug/Simulator
# builds do not need it (Xcode still sets DWARF_DSYM_FOLDER_PATH during those builds).
if [ -z "${DWARF_DSYM_FOLDER_PATH:-}" ] \
  || [ "${DEBUG_INFORMATION_FORMAT:-}" != "dwarf-with-dsym" ] \
  || [ "${PLATFORM_NAME:-}" != "iphoneos" ]; then
  exit 0
fi

# Detect tagged MapLibre version from Package.resolved via JSON parsing
RESOLVED_FILE="${SRCROOT}/Sillage.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
if [ ! -f "$RESOLVED_FILE" ]; then
  echo "warning: Package.resolved not found at ${RESOLVED_FILE}. Continuing without MapLibre dSYM."
  exit 0
fi

VERSION=$(/usr/bin/python3 - "$RESOLVED_FILE" <<'PY' || true
import json
import sys

try:
    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        data = json.load(fh)
    for pin in data.get("pins", []):
        if pin.get("identity") == "maplibre-gl-native-distribution":
            version = pin.get("state", {}).get("version")
            if isinstance(version, str) and version:
                print(version)
            break
except Exception:
    pass
PY
)

if [ -z "$VERSION" ]; then
  echo "warning: Could not determine a tagged MapLibre version from Package.resolved. Continuing without MapLibre dSYM."
  exit 0
fi

CACHE_DIR="${SRCROOT}/Frameworks/dSYMs/${VERSION}"
mkdir -p "$CACHE_DIR"

DSYM_BUNDLE="${CACHE_DIR}/MapLibre.framework.dSYM"
DEVICE_DSYM_BUNDLE="${CACHE_DIR}/MapLibre_ios_device.framework.dSYM"
DWARF_BINARY="${DSYM_BUNDLE}/Contents/Resources/DWARF/MapLibre"
LEGACY_DWARF_BINARY="${DSYM_BUNDLE}/Contents/Resources/DWARF/MapLibre_ios_device"

# Make sure cached files are user-writable and migrate any legacy cache layout
chmod -R u+w "$CACHE_DIR" 2>/dev/null || true
rm -rf "$DEVICE_DSYM_BUNDLE"
if [ -f "$LEGACY_DWARF_BINARY" ] && { [ -L "$DWARF_BINARY" ] || [ ! -e "$DWARF_BINARY" ]; }; then
  rm -f "$DWARF_BINARY"
  mv "$LEGACY_DWARF_BINARY" "$DWARF_BINARY"
fi

# Download and extract into a same-filesystem temp dir if not validly cached; fail open when offline
WORK_DIR=""
cleanup() {
  if [ -n "$WORK_DIR" ]; then
    chmod -R u+w "$WORK_DIR" 2>/dev/null || true
    rm -rf "$WORK_DIR"
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if [ ! -f "$DWARF_BINARY" ] || [ -L "$DWARF_BINARY" ]; then
  WORK_DIR=$(mktemp -d "${CACHE_DIR}/.tmp.XXXXXX")
  DSYM_ZIP="${WORK_DIR}/MapLibre_ios_device.framework.dSYM.zip"
  DOWNLOAD_URL="https://github.com/maplibre/maplibre-native/releases/download/ios-v${VERSION}/MapLibre_ios_device.framework.dSYM.zip"

  echo "Downloading MapLibre v${VERSION} dSYM..."
  if ! curl -fsSL --connect-timeout 10 --speed-limit 1024 --speed-time 30 -o "$DSYM_ZIP" "$DOWNLOAD_URL"; then
    echo "warning: Could not download MapLibre v${VERSION} dSYM (offline or unavailable). Continuing without MapLibre dSYM."
    exit 0
  fi

  if ! unzip -q -o "$DSYM_ZIP" -d "$WORK_DIR"; then
    echo "warning: Failed to extract MapLibre v${VERSION} dSYM archive. Continuing without MapLibre dSYM."
    exit 0
  fi
  chmod -R u+w "$WORK_DIR" 2>/dev/null || true

  STAGED_BUNDLE="${WORK_DIR}/MapLibre.framework.dSYM"
  if [ -d "${WORK_DIR}/MapLibre_ios_device.framework.dSYM" ]; then
    mv "${WORK_DIR}/MapLibre_ios_device.framework.dSYM" "$STAGED_BUNDLE"
  fi

  STAGED_DWARF_DIR="${STAGED_BUNDLE}/Contents/Resources/DWARF"
  if [ -f "${STAGED_DWARF_DIR}/MapLibre_ios_device" ] && [ ! -e "${STAGED_DWARF_DIR}/MapLibre" ]; then
    mv "${STAGED_DWARF_DIR}/MapLibre_ios_device" "${STAGED_DWARF_DIR}/MapLibre"
  fi

  if [ ! -f "${STAGED_DWARF_DIR}/MapLibre" ]; then
    echo "warning: Extracted MapLibre v${VERSION} dSYM is missing its DWARF binary. Continuing without MapLibre dSYM."
    exit 0
  fi

  rm -rf "$DSYM_BUNDLE"
  mv "$STAGED_BUNDLE" "$DSYM_BUNDLE"
fi

# Copy a single MapLibre.framework.dSYM bundle to the archive/build dSYM directory
if [ -f "$DWARF_BINARY" ]; then
  echo "Copying MapLibre dSYM (v${VERSION}) to ${DWARF_DSYM_FOLDER_PATH}..."
  mkdir -p "$DWARF_DSYM_FOLDER_PATH"

  # Remove any existing destination dSYM bundles to avoid "Permission denied" and stale duplicates
  rm -rf "${DWARF_DSYM_FOLDER_PATH}/MapLibre.framework.dSYM"
  rm -rf "${DWARF_DSYM_FOLDER_PATH}/MapLibre_ios_device.framework.dSYM"

  cp -R "$DSYM_BUNDLE" "${DWARF_DSYM_FOLDER_PATH}/"
  chmod -R u+w "${DWARF_DSYM_FOLDER_PATH}/MapLibre.framework.dSYM" 2>/dev/null || true
  echo "Successfully copied MapLibre dSYM."
else
  echo "warning: MapLibre dSYM could not be prepared."
fi

