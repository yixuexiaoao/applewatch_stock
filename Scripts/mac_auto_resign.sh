#!/usr/bin/env bash
# Optional macOS launchd auto-resign helper for Personal Team (7-day profile) installs.
# Checks embedded.mobileprovision remaining lifetime and ONLY rebuilds/reinstalls when
# remaining time <= 48 hours (172800 seconds), with lockfile & cooldown guards to
# prevent infinite resign loops and strict secret/UDID/Apple-ID redaction in logs.
#
# Usage:
#   bash Scripts/mac_auto_resign.sh [--check-only] [--force] [--app /path/to/MarketWrist.app]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

RENEW_THRESHOLD_SECONDS="${MW_RENEW_THRESHOLD_SECONDS:-172800}" # 48 hours
COOLDOWN_SECONDS="${MW_RESIGN_COOLDOWN_SECONDS:-21600}"        # 6 hours

STATE_DIR="${HOME}/Library/Application Support/MarketWrist"
LOG_DIR="${HOME}/Library/Logs/MarketWrist"
LOG_FILE="${LOG_DIR}/resign.log"
STATE_FILE="${STATE_DIR}/resign_state.env"
LOCK_DIR="${STATE_DIR}/resign.lock"

CHECK_ONLY=0
FORCE=0
APP_PATH="${MW_APP_PATH:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check-only)
      CHECK_ONLY=1
      shift
      ;;
    --force)
      FORCE=1
      shift
      ;;
    --app)
      APP_PATH="${2:-}"
      shift 2
      ;;
    -h|--help)
      echo "Usage: bash Scripts/mac_auto_resign.sh [--check-only] [--force] [--app /path/to/MarketWrist.app]"
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

mkdir -p "${STATE_DIR}" "${LOG_DIR}"

sanitize_text() {
  python3 -c '
import re, sys
text = sys.stdin.read()
text = re.sub(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", "[REDACTED_EMAIL]", text)
text = re.sub(r"\b00008\d{3}-[0-9A-Fa-f]{12,16}\b", "[REDACTED_UDID]", text)
text = re.sub(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b", "[REDACTED_UUID]", text)
text = re.sub(r"(?i)(Team\s*ID|DEVELOPMENT_TEAM)\s*[:=]\s*[A-Z0-9]{10}", r"\1=[REDACTED_TEAM]", text)
sys.stdout.write(text)
'
}

log_msg() {
  local level="$1"
  shift
  local ts
  ts="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
  local sanitized
  sanitized="$(printf '%s' "$*" | sanitize_text)"
  printf '%s [%s] %s\n' "${ts}" "${level}" "${sanitized}" | tee -a "${LOG_FILE}"
}

notify_user() {
  local title="$1"
  local message="$2"
  if command -v osascript >/dev/null 2>&1; then
    osascript -e "display notification \"${message}\" with title \"${title}\"" >/dev/null 2>&1 || true
  fi
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  log_msg "ERROR" "mac_auto_resign.sh requires macOS with Xcode installed."
  exit 1
fi

# Atomic lock to prevent overlapping launchd invocations.
if ! mkdir "${LOCK_DIR}" 2>/dev/null; then
  log_msg "WARN" "Another resign check is already in progress; skipping."
  exit 0
fi
trap 'rmdir "${LOCK_DIR}" 2>/dev/null || true' EXIT

# Locate built MarketWrist.app if not explicitly passed.
if [[ -z "${APP_PATH}" ]]; then
  for candidate in \
    "${REPO_ROOT}/build/DerivedData/Build/Products/Release-iphoneos/MarketWrist.app" \
    "${REPO_ROOT}/build/DerivedData/Build/Products/Debug-iphoneos/MarketWrist.app" \
    "${HOME}"/Library/Developer/Xcode/DerivedData/MarketWrist-*/Build/Products/*-iphoneos/MarketWrist.app; do
    if [[ -d "${candidate}" && -f "${candidate}/embedded.mobileprovision" ]]; then
      APP_PATH="${candidate}"
      break
    fi
  done
fi

REMAINING_SECONDS=""
if [[ -n "${APP_PATH}" && -f "${APP_PATH}/embedded.mobileprovision" ]]; then
  REMAINING_SECONDS="$(
    security cms -D -i "${APP_PATH}/embedded.mobileprovision" 2>/dev/null | python3 -c '
import datetime as dt, plistlib, sys
data = sys.stdin.buffer.read()
if not data:
    sys.exit(2)
plist = plistlib.loads(data)
exp = plist.get("ExpirationDate")
if not isinstance(exp, dt.datetime):
    sys.exit(3)
if exp.tzinfo is None:
    exp = exp.replace(tzinfo=dt.timezone.utc)
now = dt.datetime.now(dt.timezone.utc)
print(int((exp - now).total_seconds()))
' || echo ""
  )"
fi

if [[ -n "${REMAINING_SECONDS}" ]]; then
  REMAINING_HOURS="$(( REMAINING_SECONDS / 3600 ))"
  log_msg "INFO" "Provisioning profile remaining lifetime: ${REMAINING_HOURS}h (${REMAINING_SECONDS}s)"
  if [[ "${FORCE}" -eq 0 && "${REMAINING_SECONDS}" -gt "${RENEW_THRESHOLD_SECONDS}" ]]; then
    log_msg "INFO" "Remaining lifetime exceeds threshold ($((RENEW_THRESHOLD_SECONDS / 3600))h); no rebuild needed."
    exit 0
  fi
else
  log_msg "WARN" "No embedded.mobileprovision found in local DerivedData; renewal/install required if device app is near 7-day expiry."
  if [[ "${CHECK_ONLY}" -eq 1 ]]; then
    exit 2
  fi
fi

if [[ "${CHECK_ONLY}" -eq 1 ]]; then
  log_msg "INFO" "Check-only mode: renewal threshold reached."
  exit 0
fi

# Cooldown guard prevents infinite rebuild/reinstall loops on repeated failures or triggers.
NOW_EPOCH="$(date -u +%s)"
if [[ "${FORCE}" -eq 0 && -f "${STATE_FILE}" ]]; then
  # shellcheck source=/dev/null
  source "${STATE_FILE}" || true
  LAST_ATTEMPT_EPOCH="${LAST_ATTEMPT_EPOCH:-0}"
  ELAPSED="$(( NOW_EPOCH - LAST_ATTEMPT_EPOCH ))"
  if [[ "${ELAPSED}" -lt "${COOLDOWN_SECONDS}" ]]; then
    log_msg "INFO" "Cooldown active (${ELAPSED}s < ${COOLDOWN_SECONDS}s); skipping automatic rebuild."
    exit 0
  fi
fi

LOCAL_SIGNING="${REPO_ROOT}/Config/LocalSigning.xcconfig"
if [[ ! -f "${LOCAL_SIGNING}" ]] || ! grep -qE '^MW_DEVELOPMENT_TEAM\s*=\s*[A-Z0-9]{10}' "${LOCAL_SIGNING}"; then
  log_msg "ERROR" "Config/LocalSigning.xcconfig missing or MW_DEVELOPMENT_TEAM unset. Run Scripts/configure_signing.sh first."
  notify_user "MarketWrist 续签暂停" "请先运行 Scripts/configure_signing.sh 配置本地签名。"
  exit 1
fi

printf 'LAST_ATTEMPT_EPOCH=%s\nLAST_STATUS=IN_PROGRESS\n' "${NOW_EPOCH}" > "${STATE_FILE}"

if command -v xcodegen >/dev/null 2>&1; then
  if [[ ! -d "${REPO_ROOT}/MarketWrist.xcodeproj" || "${REPO_ROOT}/project.yml" -nt "${REPO_ROOT}/MarketWrist.xcodeproj/project.pbxproj" ]]; then
    log_msg "INFO" "Regenerating MarketWrist.xcodeproj via xcodegen..."
    (cd "${REPO_ROOT}" && xcodegen generate >/dev/null)
  fi
fi

DERIVED_DATA="${REPO_ROOT}/build/DerivedData"
log_msg "INFO" "Starting signed Release device build (iOS + embedded Watch + Widgets)..."
BUILD_OUTPUT=""
if ! BUILD_OUTPUT="$(
  xcodebuild \
    -project "${REPO_ROOT}/MarketWrist.xcodeproj" \
    -scheme MarketWrist \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "${DERIVED_DATA}" \
    -allowProvisioningUpdates \
    build 2>&1
)"; then
  printf '%s\n' "${BUILD_OUTPUT}" | tail -n 30 | sanitize_text >> "${LOG_FILE}"
  printf 'LAST_ATTEMPT_EPOCH=%s\nLAST_STATUS=BUILD_FAILED\n' "${NOW_EPOCH}" > "${STATE_FILE}"
  log_msg "ERROR" "xcodebuild failed during automatic renewal. Check Xcode Accounts login and device pairing."
  notify_user "MarketWrist 自动续签失败" "请打开 Xcode 确认账号登录与手机信任状态。"
  exit 1
fi

BUILT_APP="${DERIVED_DATA}/Build/Products/Release-iphoneos/MarketWrist.app"
if [[ ! -d "${BUILT_APP}" ]]; then
  printf 'LAST_ATTEMPT_EPOCH=%s\nLAST_STATUS=APP_MISSING\n' "${NOW_EPOCH}" > "${STATE_FILE}"
  log_msg "ERROR" "Built MarketWrist.app not found after build."
  exit 1
fi

# Discover connected iPhone (USB or paired Wi-Fi) via devicectl without logging UDIDs.
TARGET_DEVICE_ID="${MW_DEVICE_ID:-}"
if [[ -z "${TARGET_DEVICE_ID}" ]] && command -v xcrun >/dev/null 2>&1; then
  DEVICES_JSON="$(mktemp)"
  if xcrun devicectl list devices --json-output "${DEVICES_JSON}" >/dev/null 2>&1; then
    TARGET_DEVICE_ID="$(
      python3 - "${DEVICES_JSON}" <<'PYEOF'
import json, sys
try:
    payload = json.load(open(sys.argv[1], "r", encoding="utf-8"))
    for dev in payload.get("result", {}).get("devices", []):
        props = dev.get("deviceProperties", {})
        hw = dev.get("hardwareProperties", {})
        conn = dev.get("connectionProperties", {})
        if hw.get("platform") == "iOS" and conn.get("pairingState") == "paired":
            if conn.get("tunnelState") == "connected" or props.get("bootState") == "booted":
                print(dev.get("identifier", ""))
                sys.exit(0)
except Exception:
    pass
PYEOF
    )"
  fi
  rm -f "${DEVICES_JSON}"
fi

if [[ -z "${TARGET_DEVICE_ID}" ]]; then
  printf 'LAST_ATTEMPT_EPOCH=%s\nLAST_STATUS=DEVICE_UNAVAILABLE\n' "${NOW_EPOCH}" > "${STATE_FILE}"
  log_msg "WARN" "Signed build succeeded, but no connected paired iPhone was detected. Connect iPhone via USB/Wi-Fi and install from Xcode."
  notify_user "MarketWrist 待连接安装" "已完成重签编译，请连接 iPhone 完成安装并同步手表。"
  exit 0
fi

log_msg "INFO" "Installing refreshed companion app onto paired iOS device via devicectl..."
if INSTALL_OUTPUT="$(xcrun devicectl device install app --device "${TARGET_DEVICE_ID}" "${BUILT_APP}" 2>&1)"; then
  printf 'LAST_ATTEMPT_EPOCH=%s\nLAST_STATUS=INSTALLED\n' "${NOW_EPOCH}" > "${STATE_FILE}"
  log_msg "INFO" "Resign and install completed successfully. Watch companion syncs automatically when paired."
  notify_user "MarketWrist 已自动续签安装" "7 天签名已刷新，请在手表确认表盘组件正常。"
else
  printf '%s\n' "${INSTALL_OUTPUT}" | tail -n 20 | sanitize_text >> "${LOG_FILE}"
  printf 'LAST_ATTEMPT_EPOCH=%s\nLAST_STATUS=INSTALL_FAILED\n' "${NOW_EPOCH}" > "${STATE_FILE}"
  log_msg "ERROR" "devicectl install failed. Unlock iPhone/Watch and verify Developer Mode."
  notify_user "MarketWrist 安装失败" "请解锁 iPhone 并检查开发者模式或信任状态。"
  exit 1
fi
