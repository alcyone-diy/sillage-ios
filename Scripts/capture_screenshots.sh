#!/usr/bin/env bash
#
#  capture_screenshots.sh
#  Alcyone Sillage
#
#  Captures localized iPhone App Store screenshots from AppStore/screenshots/*/config.json
#  using the currently booted (or specified) iOS Simulator.
#
#  Usage:
#    ./Scripts/capture_screenshots.sh
#    ./Scripts/capture_screenshots.sh --locale fr-FR
#    ./Scripts/capture_screenshots.sh --locale en-GB --shot 01-navigation --skip-build
#    ./Scripts/capture_screenshots.sh --clean --simulator "iPhone 18 Pro Max"
#    ./Scripts/capture_screenshots.sh --clean-only
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SCREENSHOTS_ROOT="${REPO_ROOT}/AppStore/screenshots"
DERIVED_DATA="${REPO_ROOT}/.derivedData/screenshots"
BUNDLE_ID="com.alcyone-sillage.sillage.debug"

SIMULATOR_QUERY=""
FILTER_LOCALE=""
FILTER_SHOT=""
SKIP_BUILD=0
CLEAN=0
CLEAN_ONLY=0
TILE_WAIT_SECONDS=1
READY_TIMEOUT_SECONDS=35

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Options:
  --simulator <name|udid>   Target iOS Simulator (defaults to booted simulator)
  --locale <locale>         Capture/clean only one locale (e.g. fr-FR, en-US, en-GB, en-CA, fr-CA, en-AU)
  --shot <shot-id>          Capture/clean only one shot (e.g. 01-navigation, 02-anchor, ...)
  --tile-wait <seconds>     Extra settle time after app signals tiles rendered (default: 1)
  --skip-build              Skip xcodebuild and reuse the currently installed Debug app
  --clean                   Remove existing PNG screenshots (respecting --locale/--shot) before capturing
  --clean-only              Remove existing PNG screenshots (respecting --locale/--shot) and exit
  -h, --help                Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --simulator)
      SIMULATOR_QUERY="${2:?Missing value for --simulator}"
      shift 2
      ;;
    --locale)
      FILTER_LOCALE="${2:?Missing value for --locale}"
      shift 2
      ;;
    --shot)
      FILTER_SHOT="${2:?Missing value for --shot}"
      shift 2
      ;;
    --tile-wait)
      TILE_WAIT_SECONDS="${2:?Missing value for --tile-wait}"
      shift 2
      ;;
    --skip-build)
      SKIP_BUILD=1
      shift
      ;;
    --clean)
      CLEAN=1
      shift
      ;;
    --clean-only)
      CLEAN=1
      CLEAN_ONLY=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

resolve_simulator_udid() {
  python3 - "$SIMULATOR_QUERY" <<'PY'
import json, subprocess, sys

query = sys.argv[1].strip()
data = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))
devices = []
for runtime, items in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for d in items:
        if d.get("isAvailable"):
            devices.append(d)

if query:
    for d in devices:
        if d["udid"] == query or d["name"].lower() == query.lower():
            print(d["udid"])
            sys.exit(0)
    sys.stderr.write(f"Simulator not found: {query}\n")
    sys.exit(1)

booted = [d for d in devices if d.get("state") == "Booted" and "iPhone" in d.get("name", "")]
if booted:
    print(booted[0]["udid"])
    sys.exit(0)

pro_max = [d for d in devices if "iPhone" in d.get("name", "") and "Pro Max" in d.get("name", "")]
if pro_max:
    print(pro_max[-1]["udid"])
    sys.exit(0)

iphones = [d for d in devices if "iPhone" in d.get("name", "")]
if iphones:
    print(iphones[-1]["udid"])
    sys.exit(0)

sys.stderr.write("No available iPhone simulator found.\n")
sys.exit(1)
PY
}

SIM_UDID="$(resolve_simulator_udid)"

# Output folder is named after the simulator (e.g. "iPhone 18 Pro") so shots from different devices never mix.
SIM_NAME="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
udid = sys.argv[1]
for items in json.load(sys.stdin).get("devices", {}).values():
    for d in items:
        if d["udid"] == udid:
            print(d["name"])
            sys.exit(0)
sys.exit(1)
' "${SIM_UDID}")"

clean_screenshots() {
  local locales=()
  if [[ -n "${FILTER_LOCALE}" ]]; then
    local target_dir="${SCREENSHOTS_ROOT}/${FILTER_LOCALE}"
    if [[ ! -d "${target_dir}" ]]; then
      echo "❌ Locale directory not found: ${target_dir}" >&2
      exit 1
    fi
    locales+=("${FILTER_LOCALE}")
  else
    while IFS= read -r dir; do
      locales+=("$(basename "${dir}")")
    done < <(find "${SCREENSHOTS_ROOT}" -mindepth 1 -maxdepth 1 -type d | sort)
  fi

  local removed=0
  for loc in "${locales[@]}"; do
    local out_dir="${SCREENSHOTS_ROOT}/${loc}/${SIM_NAME}"
    [[ -d "${out_dir}" ]] || continue
    if [[ -n "${FILTER_SHOT}" ]]; then
      local png="${out_dir}/${FILTER_SHOT}.png"
      if [[ -f "${png}" ]]; then
        rm -f "${png}"
        removed=$((removed + 1))
      fi
    else
      while IFS= read -r png; do
        rm -f "${png}"
        removed=$((removed + 1))
      done < <(find "${out_dir}" -maxdepth 1 -name "*.png")
    fi
  done

  echo "🧹 Removed ${removed} screenshot(s)."
}

if [[ "${CLEAN}" -eq 1 ]]; then
  clean_screenshots
  if [[ "${CLEAN_ONLY}" -eq 1 ]]; then
    exit 0
  fi
fi

echo "📱 Target simulator: ${SIM_NAME} (${SIM_UDID})"

# Boot simulator if not already booted
if ! xcrun simctl list devices | grep -q "${SIM_UDID}.*(Booted)"; then
  echo "🚀 Booting simulator..."
  xcrun simctl boot "${SIM_UDID}"
  xcrun simctl bootstatus "${SIM_UDID}" -b
fi

READY_FILE=""
BUILD_LOG=""
cleanup() {
  [[ -n "${READY_FILE}" ]] && rm -f "${READY_FILE}"
  [[ -n "${BUILD_LOG}" ]] && rm -f "${BUILD_LOG}"
  xcrun simctl terminate "${SIM_UDID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
  xcrun simctl status_bar "${SIM_UDID}" clear >/dev/null 2>&1 || true
}
trap cleanup EXIT

if [[ "${SKIP_BUILD}" -eq 0 ]]; then
  echo "🔨 Building Alcyone Sillage (Debug) for simulator ${SIM_UDID}..."
  BUILD_LOG="$(mktemp /tmp/sillage-screenshot-build.XXXXXX)"
  if ! xcodebuild \
    -project "${REPO_ROOT}/Sillage.xcodeproj" \
    -scheme "Sillage" \
    -configuration Debug \
    -destination "id=${SIM_UDID}" \
    -derivedDataPath "${DERIVED_DATA}" \
    build >"${BUILD_LOG}" 2>&1; then
    echo "❌ Build failed. Last 60 lines of build log:" >&2
    tail -n 60 "${BUILD_LOG}" >&2
    exit 1
  fi
  tail -n 3 "${BUILD_LOG}"
  rm -f "${BUILD_LOG}"
  BUILD_LOG=""

  APP_PATH="${DERIVED_DATA}/Build/Products/Debug-iphonesimulator/Alcyone Sillage.app"
  if [[ ! -d "${APP_PATH}" ]]; then
    echo "❌ Built app not found at ${APP_PATH}" >&2
    exit 1
  fi

  echo "📦 Installing app into simulator..."
  xcrun simctl install "${SIM_UDID}" "${APP_PATH}"
fi

READY_FILE="$(mktemp /tmp/sillage-screenshot-ready.XXXXXX)"

# Set clean App Store status bar (9:41, full battery, full signal)
xcrun simctl status_bar "${SIM_UDID}" override \
  --time "9:41" \
  --dataNetwork wifi \
  --wifiMode active \
  --wifiBars 3 \
  --cellularMode active \
  --cellularBars 4 \
  --batteryState charged \
  --batteryLevel 100

CONFIG_FILES=()
if [[ -n "${FILTER_LOCALE}" ]]; then
  TARGET_CONFIG="${SCREENSHOTS_ROOT}/${FILTER_LOCALE}/config.json"
  if [[ ! -f "${TARGET_CONFIG}" ]]; then
    echo "❌ Config not found: ${TARGET_CONFIG}" >&2
    exit 1
  fi
  CONFIG_FILES+=("${TARGET_CONFIG}")
else
  while IFS= read -r cfg; do
    CONFIG_FILES+=("${cfg}")
  done < <(find "${SCREENSHOTS_ROOT}" -mindepth 2 -maxdepth 2 -name "config.json" | sort)
fi

TOTAL_CAPTURED=0

for CONFIG_PATH in "${CONFIG_FILES[@]}"; do
  eval "$(python3 - "$CONFIG_PATH" <<'PY'
import json, shlex, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    cfg = json.load(f)
print(f"LOCALE={shlex.quote(cfg['locale'])}")
print(f"APPLE_LANG={shlex.quote(cfg['appleLanguage'])}")
print(f"APPLE_LOCALE={shlex.quote(cfg['appleLocale'])}")
shots = sorted(cfg.get("shots", {}).keys())
print("SHOT_IDS=(" + " ".join(shlex.quote(s) for s in shots) + ")")
PY
)"

  OUT_DIR="${SCREENSHOTS_ROOT}/${LOCALE}/${SIM_NAME}"
  mkdir -p "${OUT_DIR}"
  echo ""
  echo "🌍 Locale ${LOCALE} (${APPLE_LANG} / ${APPLE_LOCALE})"

  for SHOT_ID in "${SHOT_IDS[@]}"; do
    if [[ -n "${FILTER_SHOT}" && "${SHOT_ID}" != "${FILTER_SHOT}" ]]; then
      continue
    fi

    OUTPUT_PNG="${OUT_DIR}/${SHOT_ID}.png"
    echo "   📸 Capturing ${SHOT_ID} -> ${OUTPUT_PNG#${REPO_ROOT}/}"

    xcrun simctl terminate "${SIM_UDID}" "${BUNDLE_ID}" >/dev/null 2>&1 || true
    rm -f "${READY_FILE}"

    xcrun simctl launch "${SIM_UDID}" "${BUNDLE_ID}" \
      -AppleLanguages "(${APPLE_LANG})" \
      -AppleLocale "${APPLE_LOCALE}" \
      --screenshot-config "${CONFIG_PATH}" \
      --screenshot-shot "${SHOT_ID}" \
      --screenshot-ready-file "${READY_FILE}" >/dev/null

    # Wait for ScreenshotShotDriver to signal readiness
    ELAPSED=0
    while [[ ! -s "${READY_FILE}" && "${ELAPSED}" -lt $((READY_TIMEOUT_SECONDS * 4)) ]]; do
      sleep 0.25
      ELAPSED=$((ELAPSED + 1))
    done

    if [[ ! -s "${READY_FILE}" ]]; then
      echo "   ⚠️  Timed out waiting for ready signal on ${LOCALE}/${SHOT_ID}; capturing anyway." >&2
    fi

    if python3 -c "import sys; sys.exit(0 if float(sys.argv[1]) > 0 else 1)" "${TILE_WAIT_SECONDS}" 2>/dev/null; then
      sleep "${TILE_WAIT_SECONDS}"
    fi

    xcrun simctl io "${SIM_UDID}" screenshot "${OUTPUT_PNG}" >/dev/null
    TOTAL_CAPTURED=$((TOTAL_CAPTURED + 1))
  done
done

if [[ "${TOTAL_CAPTURED}" -eq 0 ]]; then
  echo "❌ No screenshots matched (locale='${FILTER_LOCALE:-all}', shot='${FILTER_SHOT:-all}')." >&2
  exit 1
fi

echo ""
echo "✅ Done! Captured ${TOTAL_CAPTURED} screenshot(s) into AppStore/screenshots/."
