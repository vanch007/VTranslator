#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
bundle_id="${LIVE_AUDIT_BUNDLE_ID:-com.vanch.V-Translator}"
scheme="${LIVE_AUDIT_SCHEME:-VTranslator}"
configuration="${LIVE_AUDIT_CONFIGURATION:-Debug}"
device_id="${LIVE_AUDIT_DEVICE_ID:-}"
derived_data="${LIVE_AUDIT_DERIVED_DATA:-/tmp/VTranslatorLiveAuditDeviceDerived}"
source_language="${LIVE_AUDIT_SOURCE_LANGUAGE:-vi}"
target_language="${LIVE_AUDIT_TARGET_LANGUAGE:-zh}"
translation_backend="${LIVE_AUDIT_TRANSLATION_BACKEND:-mlxLocal}"
capture_seconds="${LIVE_AUDIT_CAPTURE_SECONDS:-300}"
audit_duration="${LIVE_AUDIT_DURATION_SECONDS:-$((capture_seconds - 10))}"
skip_build="${LIVE_AUDIT_SKIP_BUILD:-0}"
skip_install="${LIVE_AUDIT_SKIP_INSTALL:-0}"
skip_launch="${LIVE_AUDIT_SKIP_LAUNCH:-0}"
whisper_model="${LIVE_AUDIT_WHISPER_MODEL:-large-v3}"
whisper_device="${LIVE_AUDIT_WHISPER_DEVICE:-cpu}"
vocal_separation="${LIVE_AUDIT_VOCAL_SEPARATION:-1}"
vocal_separation_device="${LIVE_AUDIT_VOCAL_SEPARATION_DEVICE:-mps}"
report_root="${LIVE_AUDIT_REPORT_DIR:-$repo_root/Reports/live-translate-phone-audit}"
timestamp="$(date +%Y-%m-%d-%H%M%S)"
run_dir="$report_root/live-audit-$timestamp"
console_log="$run_dir/phone-console.log"

if [[ "$audit_duration" -le 0 ]]; then
  audit_duration=1
fi

if [[ ! -d "$DEVELOPER_DIR" ]]; then
  echo "Full Xcode developer directory is missing: $DEVELOPER_DIR" >&2
  exit 1
fi
if ! DEVELOPER_DIR="$DEVELOPER_DIR" xcrun devicectl --help >/dev/null 2>&1; then
  echo "devicectl is unavailable under $DEVELOPER_DIR" >&2
  exit 1
fi
if [[ -z "$device_id" ]]; then
  device_id="$(
    DEVELOPER_DIR="$DEVELOPER_DIR" xcrun devicectl list devices 2>/dev/null \
      | perl -ne 'if (/available.*physical/ && /iPhone/ && /([0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12})/) { print "$1\n"; exit }'
  )"
fi
if [[ -z "$device_id" ]]; then
  echo "No available paired physical iPhone found. Set LIVE_AUDIT_DEVICE_ID." >&2
  exit 1
fi

mkdir -p "$run_dir"
if [[ "$skip_build" != "1" ]]; then
  xcodegen generate
  DEVELOPER_DIR="$DEVELOPER_DIR" xcodebuild \
    -project "$repo_root/VTranslator.xcodeproj" \
    -scheme "$scheme" \
    -configuration "$configuration" \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$derived_data" \
    build \
    -quiet
fi

app_path="$derived_data/Build/Products/${configuration}-iphoneos/VTranslator.app"
if [[ "$skip_install" != "1" ]]; then
  DEVELOPER_DIR="$DEVELOPER_DIR" xcrun devicectl device install app \
    --device "$device_id" \
    "$app_path"
fi

if [[ "$skip_launch" != "1" ]]; then
  echo "Starting phone audit. Stop Live Translate on the phone when the sample is complete."
  set +e
  DEVELOPER_DIR="$DEVELOPER_DIR" xcrun devicectl device process launch \
    --device "$device_id" \
    --terminate-existing \
    --console \
    --timeout "$capture_seconds" \
    "$bundle_id" \
    --show-live-translate \
    --start-live-audit \
    --live-audit \
    --live-audit-duration "$audit_duration" \
    --live-replay-source "$source_language" \
    --live-replay-target "$target_language" \
    --live-replay-translation-backend "$translation_backend" \
    > "$console_log" \
    2>&1
  launch_status=$?
  set -e
  if [[ "$launch_status" -ne 0 ]]; then
    echo "Device console capture ended with status $launch_status; attempting package pull." >&2
  fi
fi

pull_dir="$run_dir/device"
mkdir -p "$pull_dir"
DEVELOPER_DIR="$DEVELOPER_DIR" xcrun devicectl device copy from \
  --device "$device_id" \
  --source Documents/LiveTranslateAudit \
  --destination "$pull_dir" \
  --domain-type appDataContainer \
  --domain-identifier "$bundle_id"

package="$(
  python3 - "$pull_dir" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])
manifests = sorted(
    root.rglob("session.json"),
    key=lambda path: path.stat().st_mtime,
    reverse=True,
)
if manifests:
    print(manifests[0].parent)
PY
)"
if [[ -z "$package" || ! -d "$package" ]]; then
  echo "No pulled LiveTranslateAudit session package was found." >&2
  exit 2
fi
cp "$console_log" "$package/phone-console.log" 2>/dev/null || true

reference_audio="$package/raw-microphone.wav"
if [[ "$vocal_separation" == "1" ]]; then
  set +e
  "$repo_root/Scripts/run_live_audit_vocal_separation.py" \
    "$package" \
    --device "$vocal_separation_device"
  separation_status=$?
  set -e
  if [[ "$separation_status" -eq 0 && -f "$package/reference-vocals.wav" ]]; then
    reference_audio="$package/reference-vocals.wav"
  else
    echo "Vocal separation failed; desktop ASR will use raw microphone audio." >&2
  fi
fi

set +e
"$repo_root/Scripts/run_live_audit_reference_asr.py" \
  "$package" \
  --audio-file "$reference_audio" \
  --language "$source_language" \
  --model "$whisper_model" \
  --device "$whisper_device"
asr_status=$?
"$repo_root/Scripts/run_live_audit_reference_translation.py" "$package"
translation_status=$?
set -e
"$repo_root/Scripts/analyze_live_translate_audit.py" "$package"

echo "Audit package: $package"
echo "Audit report: $package/audit-report.md"
if [[ "$asr_status" -ne 0 ]]; then
  echo "Desktop ASR remains pending; inspect desktop-asr.json." >&2
fi
if [[ "$translation_status" -ne 0 ]]; then
  echo "Reference translation remains pending; configure LIVE_AUDIT_TRANSLATION_COMMAND." >&2
fi
