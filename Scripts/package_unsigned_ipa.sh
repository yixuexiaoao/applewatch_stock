#!/usr/bin/env bash
# Package an unsigned WatchBridge-compatible Companion IPA from an Xcode .xcarchive
# and strictly validate bundle layout, executables, and Bundle ID hierarchy.
#
# Usage:
#   bash Scripts/package_unsigned_ipa.sh [XCARCHIVE_PATH] [OUTPUT_IPA_PATH]

set -euo pipefail

ARCHIVE_PATH="${1:-build/MarketWrist.xcarchive}"
OUTPUT_IPA="${2:-build/MarketWrist-unsigned-companion.ipa}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ "${ARCHIVE_PATH}" != /* ]]; then
  ARCHIVE_PATH="${REPO_ROOT}/${ARCHIVE_PATH}"
fi
if [[ "${OUTPUT_IPA}" != /* ]]; then
  OUTPUT_IPA="${REPO_ROOT}/${OUTPUT_IPA}"
fi

OUTPUT_DIR="$(dirname "${OUTPUT_IPA}")"
MANIFEST_PATH="${OUTPUT_DIR}/ipa-manifest.txt"

if [[ ! -d "${ARCHIVE_PATH}" ]]; then
  echo "ERROR: Archive not found: ${ARCHIVE_PATH}" >&2
  exit 1
fi

SOURCE_IOS_APP="${ARCHIVE_PATH}/Products/Applications/MarketWrist.app"
if [[ ! -d "${SOURCE_IOS_APP}" ]]; then
  echo "ERROR: Missing MarketWrist.app inside archive at: ${SOURCE_IOS_APP}" >&2
  exit 1
fi

mkdir -p "${OUTPUT_DIR}"
rm -f "${OUTPUT_IPA}" "${MANIFEST_PATH}"

STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGING_DIR}"' EXIT

mkdir -p "${STAGING_DIR}/Payload"
if command -v ditto >/dev/null 2>&1; then
  ditto "${SOURCE_IOS_APP}" "${STAGING_DIR}/Payload/MarketWrist.app"
else
  cp -a "${SOURCE_IOS_APP}" "${STAGING_DIR}/Payload/MarketWrist.app"
fi

IOS_APP="${STAGING_DIR}/Payload/MarketWrist.app"
WATCH_APP="${IOS_APP}/Watch/MarketWristWatch.app"
WIDGET_APPEX="${WATCH_APP}/PlugIns/MarketWristWatchWidgets.appex"

# 1. Verify directory layout and executables.
if [[ ! -d "${IOS_APP}" || ! -s "${IOS_APP}/MarketWrist" ]]; then
  echo "ERROR: Missing Payload/MarketWrist.app or executable MarketWrist" >&2
  exit 1
fi
if [[ ! -d "${WATCH_APP}" || ! -s "${WATCH_APP}/MarketWristWatch" ]]; then
  echo "ERROR: Missing Payload/MarketWrist.app/Watch/MarketWristWatch.app or executable MarketWristWatch" >&2
  exit 1
fi
if [[ ! -d "${WIDGET_APPEX}" || ! -s "${WIDGET_APPEX}/MarketWristWatchWidgets" ]]; then
  echo "ERROR: Missing Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex or executable" >&2
  exit 1
fi

for plist_file in "${IOS_APP}/Info.plist" "${WATCH_APP}/Info.plist" "${WIDGET_APPEX}/Info.plist"; do
  if [[ ! -f "${plist_file}" ]]; then
    echo "ERROR: Missing Info.plist at ${plist_file}" >&2
    exit 1
  fi
done

for cal_mic in XSHG XHKG XNAS XTKS XKRX; do
  cal_file="${WIDGET_APPEX}/Calendars/${cal_mic}.json"
  if [[ ! -s "${cal_file}" ]]; then
    echo "ERROR: Missing or empty widget calendar at ${cal_file}" >&2
    exit 1
  fi
done

if [[ -e "${WIDGET_APPEX}/Metadata.appintents" ]]; then
  echo "ERROR: Unexpected Metadata.appintents inside ${WIDGET_APPEX}; watch widgets must remain pure StaticConfiguration for WatchBridge compatibility" >&2
  exit 1
fi

WATCH_CALENDARS_STATUS="not bundled in Watch.app"
watch_cal_count=0
for cal_mic in XSHG XHKG XNAS XTKS XKRX; do
  if [[ -s "${WATCH_APP}/Calendars/${cal_mic}.json" ]]; then
    watch_cal_count=$((watch_cal_count + 1))
  fi
done
if [[ "${watch_cal_count}" -eq 5 ]]; then
  WATCH_CALENDARS_STATUS="5/5 present (XSHG, XHKG, XNAS, XTKS, XKRX)"
elif [[ "${watch_cal_count}" -gt 0 ]]; then
  WATCH_CALENDARS_STATUS="${watch_cal_count}/5 present"
fi

# 2. Validate Info.plist Bundle IDs and watchOS companion pairing with Python plistlib.
BUNDLE_REPORT="$(
  python3 - "${IOS_APP}/Info.plist" "${WATCH_APP}/Info.plist" "${WIDGET_APPEX}/Info.plist" <<'PYEOF'
import plistlib
import sys

ios_plist_path, watch_plist_path, widget_plist_path = sys.argv[1:4]

with open(ios_plist_path, "rb") as f:
    ios_info = plistlib.load(f)
with open(watch_plist_path, "rb") as f:
    watch_info = plistlib.load(f)
with open(widget_plist_path, "rb") as f:
    widget_info = plistlib.load(f)

ios_id = str(ios_info.get("CFBundleIdentifier", "")).strip()
watch_id = str(watch_info.get("CFBundleIdentifier", "")).strip()
widget_id = str(widget_info.get("CFBundleIdentifier", "")).strip()
companion_id = str(watch_info.get("WKCompanionAppBundleIdentifier", "")).strip()
wk_app = watch_info.get("WKApplication")
ext_point = str((widget_info.get("NSExtension") or {}).get("NSExtensionPointIdentifier", "")).strip()
widget_display_name = str(widget_info.get("CFBundleDisplayName", "")).strip()
short_ver = str(ios_info.get("CFBundleShortVersionString", "")).strip()
build_ver = str(ios_info.get("CFBundleVersion", "")).strip()

errors = []
unresolved_marker = "$" + "("
if not ios_id or unresolved_marker in ios_id:
    errors.append(f"Invalid iOS CFBundleIdentifier: {ios_id!r}")
if not watch_id or unresolved_marker in watch_id:
    errors.append(f"Invalid Watch CFBundleIdentifier: {watch_id!r}")
if not widget_id or unresolved_marker in widget_id:
    errors.append(f"Invalid Widget CFBundleIdentifier: {widget_id!r}")
if companion_id != ios_id:
    errors.append(
        f"WKCompanionAppBundleIdentifier ({companion_id!r}) != iOS CFBundleIdentifier ({ios_id!r})"
    )
if not watch_id.startswith(f"{ios_id}."):
    errors.append(f"Watch Bundle ID ({watch_id!r}) is not a dotted child of iOS Bundle ID ({ios_id!r})")
if not widget_id.startswith(f"{watch_id}."):
    errors.append(f"Widget Bundle ID ({widget_id!r}) is not a dotted child of Watch Bundle ID ({watch_id!r})")
if wk_app is not True:
    errors.append(f"Watch Info.plist WKApplication must be true, got {wk_app!r}")
if not widget_display_name or unresolved_marker in widget_display_name:
    errors.append(f"Widget Info.plist CFBundleDisplayName invalid or empty: {widget_display_name!r}")
if ext_point != "com.apple.widgetkit-extension":
    errors.append(f"Widget NSExtensionPointIdentifier invalid: {ext_point!r}")

if errors:
    for err in errors:
        print(f"ERROR: {err}", file=sys.stderr)
    sys.exit(1)

print(f"iOS Bundle ID       : {ios_id}")
print(f"Watch Bundle ID     : {watch_id}")
print(f"Watch Companion ID  : {companion_id}")
print(f"Widget Bundle ID    : {widget_id}")
print(f"Widget Display Name : {widget_display_name}")
print(f"Widget Ext Point    : {ext_point}")
print(f"Marketing Version   : {short_ver} ({build_ver})")
print("Widget Info.plist   :")
for k in sorted(widget_info.keys()):
    print(f"  - {k}: {widget_info[k]!r}")
PYEOF
)"

# 3. Verify architecture slices are real-device arm64 (never simulator) when lipo is available.
ARCH_REPORT="Arch Check          : skipped (lipo unavailable)"
if command -v lipo >/dev/null 2>&1; then
  IOS_ARCH="$(lipo -archs "${IOS_APP}/MarketWrist" 2>/dev/null || echo unknown)"
  WATCH_ARCH="$(lipo -archs "${WATCH_APP}/MarketWristWatch" 2>/dev/null || echo unknown)"
  WIDGET_ARCH="$(lipo -archs "${WIDGET_APPEX}/MarketWristWatchWidgets" 2>/dev/null || echo unknown)"
  for arch_info in "iOS:${IOS_ARCH}" "Watch:${WATCH_ARCH}" "Widget:${WIDGET_ARCH}"; do
    if [[ "${arch_info}" == *x86_64* ]]; then
      echo "ERROR: Simulator x86_64 slice detected in ${arch_info}; companion IPA must be device binary." >&2
      exit 1
    fi
  done
  ARCH_REPORT="Arch Slices         : iOS=[${IOS_ARCH}], Watch=[${WATCH_ARCH}], Widget=[${WIDGET_ARCH}]"
fi

# 4. Create the IPA archive with zip -qry.
(
  cd "${STAGING_DIR}"
  zip -qry "${OUTPUT_IPA}" Payload
)

if [[ ! -f "${OUTPUT_IPA}" ]]; then
  echo "ERROR: Failed to generate IPA at ${OUTPUT_IPA}" >&2
  exit 1
fi

# 5. Double-check the zipped IPA contains all 3 required payloads and compute SHA-256 + sizes.
ZIP_SUMMARY="$(
  python3 - "${OUTPUT_IPA}" <<'PYEOF'
import hashlib
import pathlib
import sys
import zipfile

ipa_path = pathlib.Path(sys.argv[1])
data = ipa_path.read_bytes()
sha256 = hashlib.sha256(data).hexdigest()
size_bytes = len(data)
size_mb = size_bytes / (1024 * 1024)

required_entries = [
    "Payload/MarketWrist.app/MarketWrist",
    "Payload/MarketWrist.app/Info.plist",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/MarketWristWatch",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/Info.plist",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/MarketWristWatchWidgets",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/Info.plist",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/Calendars/XSHG.json",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/Calendars/XHKG.json",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/Calendars/XNAS.json",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/Calendars/XTKS.json",
    "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/Calendars/XKRX.json",
]

with zipfile.ZipFile(ipa_path, "r") as zf:
    names = set(zf.namelist())
    missing = [req for req in required_entries if req not in names]
    if missing:
        for m in missing:
            print(f"ERROR: Missing zip entry in IPA: {m}", file=sys.stderr)
        sys.exit(1)
    empty_entries = [req for req in required_entries if zf.getinfo(req).file_size <= 0]
    if empty_entries:
        for e in empty_entries:
            print(f"ERROR: Empty zip entry in IPA: {e}", file=sys.stderr)
        sys.exit(1)
    file_count = len(names)
    has_cal_bundle = any("MarketCore_MarketCore.bundle" in n for n in names)
    widget_prefix = "Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/"
    widget_entries = sorted(n[len(widget_prefix):] for n in names if n.startswith(widget_prefix) and n != widget_prefix)

print(f"IPA File            : {ipa_path.name}")
print(f"IPA Size            : {size_bytes} bytes ({size_mb:.2f} MB)")
print(f"IPA SHA-256         : {sha256}")
print(f"Zip Entry Count     : {file_count}")
print(f"MarketCore Bundle   : {'present' if has_cal_bundle else 'embedded/static'}")
print("Widget Calendars    : 5/5 present in .appex (XSHG, XHKG, XNAS, XTKS, XKRX)")
print("Widget AppIntents   : none (pure StaticConfiguration)")
print(f"Widget .appex Files ({len(widget_entries)}):")
for entry_name in widget_entries[:40]:
    print(f"  - {entry_name}")
PYEOF
)"

GENERATED_AT="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

{
  echo "MarketWrist Unsigned Companion IPA Manifest"
  echo "==========================================="
  echo "Generated At (UTC)  : ${GENERATED_AT}"
  echo "Status              : VERIFIED (unsigned WatchBridge-ready companion IPA)"
  echo "${ZIP_SUMMARY}"
  echo "${BUNDLE_REPORT}"
  echo "Watch Calendars     : ${WATCH_CALENDARS_STATUS}"
  echo "${ARCH_REPORT}"
  echo ""
  echo "Verified Companion Structure:"
  echo "  [OK] Payload/MarketWrist.app/MarketWrist"
  echo "  [OK] Payload/MarketWrist.app/Watch/MarketWristWatch.app/MarketWristWatch"
  echo "  [OK] Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/MarketWristWatchWidgets"
  echo "  [OK] Payload/MarketWrist.app/Watch/MarketWristWatch.app/PlugIns/MarketWristWatchWidgets.appex/Calendars/{XSHG,XHKG,XNAS,XTKS,XKRX}.json"
  echo "  [OK] Widget Info.plist CFBundleDisplayName valid & NSExtensionPointIdentifier == com.apple.widgetkit-extension"
  echo "  [OK] WKCompanionAppBundleIdentifier == iOS CFBundleIdentifier"
  echo "  [OK] Bundle ID prefix hierarchy aligned across iOS / Watch / Widgets"
} | tee "${MANIFEST_PATH}"
