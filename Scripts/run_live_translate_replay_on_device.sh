#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
audio_file="${1:-${LIVE_REPLAY_AUDIO_FILE:-}}"
transcript_file="${LIVE_REPLAY_TRANSCRIPT_FILE:-}"
bundle_id="${LIVE_REPLAY_BUNDLE_ID:-com.vanch.V-Translator}"
scheme="${LIVE_REPLAY_SCHEME:-VTranslator}"
device_id="${LIVE_REPLAY_DEVICE_ID:-}"
derived_data="${LIVE_REPLAY_DERIVED_DATA:-/tmp/VTranslatorLiveReplayDeviceDerived}"
configuration="${LIVE_REPLAY_CONFIGURATION:-Debug}"
start_seconds="${LIVE_REPLAY_START_SECONDS:-240}"
seconds="${LIVE_REPLAY_SECONDS:-180}"
capture_seconds="${LIVE_REPLAY_CAPTURE_SECONDS:-$((seconds + 90))}"
source_language="${LIVE_REPLAY_SOURCE_LANGUAGE:-en}"
target_language="${LIVE_REPLAY_TARGET_LANGUAGE:-zh}"
asr_model_repo="${LIVE_REPLAY_ASR_MODEL_REPO:-}"
translation_backend="${LIVE_REPLAY_TRANSLATION_BACKEND:-mlxLocal}"
playback_speed="${LIVE_REPLAY_PLAYBACK_SPEED:-1}"
download_models="${LIVE_REPLAY_DOWNLOAD_MODELS:-1}"
allow_assisted_translation="${LIVE_REPLAY_ALLOW_ASSISTED_TRANSLATION:-0}"
require_native_asr_partial="${LIVE_REPLAY_REQUIRE_NATIVE_ASR_PARTIAL:-0}"
require_tts_first_buffer="${LIVE_REPLAY_REQUIRE_TTS_FIRST_BUFFER:-0}"
force_speaker_tts="${LIVE_REPLAY_FORCE_SPEAKER_TTS:-0}"
expected_provider="${LIVE_REPLAY_EXPECTED_PROVIDER:-}"
scenario="${LIVE_REPLAY_SCENARIO:-}"
dfn_variant="${LIVE_REPLAY_DFN_VARIANT:-}"
dfn_baseline_json="${LIVE_REPLAY_DFN_BASELINE_JSON:-}"
skip_build="${LIVE_REPLAY_SKIP_BUILD:-0}"
skip_install="${LIVE_REPLAY_SKIP_INSTALL:-0}"
launch_preflight="${LIVE_REPLAY_DEVICE_LAUNCH_PREFLIGHT:-1}"
wait_for_unlock_seconds="${LIVE_REPLAY_WAIT_FOR_UNLOCK_SECONDS:-0}"
wait_for_unlock_interval_seconds="${LIVE_REPLAY_WAIT_FOR_UNLOCK_INTERVAL_SECONDS:-5}"
audio_filter="${LIVE_REPLAY_AUDIO_FILTER:-highpass=f=90,lowpass=f=7800,dynaudnorm=f=150:g=15:p=0.9}"
report_dir="${LIVE_REPLAY_REPORT_DIR:-$repo_root/Reports/live-translate-replay}"
timestamp="$(date +%Y-%m-%d-%H%M%S)"
log_path="${LIVE_REPLAY_LOG_PATH:-$report_dir/live-translate-device-replay-$timestamp.log}"
json_report_path="${LIVE_REPLAY_JSON_REPORT_PATH:-$report_dir/live-translate-device-replay-$timestamp.json}"
markdown_report_path="${LIVE_REPLAY_MARKDOWN_REPORT_PATH:-$report_dir/live-translate-device-replay-$timestamp.md}"

if ! xcrun devicectl --help >/dev/null 2>&1; then
  echo "devicectl is unavailable. Select a full Xcode installation via DEVELOPER_DIR." >&2
  exit 1
fi

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "ffmpeg is required to prepare replay audio." >&2
  exit 1
fi

if [[ -z "$audio_file" || ! -f "$audio_file" ]]; then
  echo "Usage: $0 <audio-file> (missing audio file: ${audio_file:-<unset>})" >&2
  exit 1
fi

if [[ -z "$device_id" ]]; then
  device_id="$(
    xcrun devicectl list devices 2>/dev/null \
      | perl -ne 'if (/available.*physical/ && /iPhone/ && /([0-9A-F]{8}-(?:[0-9A-F]{4}-){3}[0-9A-F]{12})/) { print "$1\n"; exit }'
  )"
fi

if [[ -z "$device_id" ]]; then
  echo "No available paired physical iPhone found. Set LIVE_REPLAY_DEVICE_ID=<device-id>." >&2
  xcrun devicectl list devices >&2 || true
  exit 1
fi

mkdir -p "$report_dir"
if [[ -z "$expected_provider" && "$allow_assisted_translation" != "1" ]]; then
  case "$translation_backend" in
    mlxLocal) expected_provider="mlxLLM" ;;
    appleTranslation) expected_provider="appleTranslation" ;;
  esac
fi
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

if [[ "$skip_build" != "1" ]]; then
  echo "Building $scheme for physical iOS device..."
  xcodebuild \
    -project "$repo_root/VTranslator.xcodeproj" \
    -scheme "$scheme" \
    -configuration "$configuration" \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$derived_data" \
    build \
    -quiet
fi

app_path="$derived_data/Build/Products/${configuration}-iphoneos/VTranslator.app"
if [[ "$skip_install" != "1" && ! -d "$app_path" ]]; then
  echo "Built app not found at $app_path" >&2
  exit 1
fi

launch_identifier=""
if [[ "$skip_install" != "1" ]]; then
  echo "Installing app on device $device_id..."
  install_json="$tmp_dir/install.json"
  xcrun devicectl device install app \
    --device "$device_id" \
    --json-output "$install_json" \
    "$app_path"

  launch_identifier="$(
    /usr/bin/python3 - "$install_json" <<'PY'
import json
import sys
from pathlib import Path

data = json.loads(Path(sys.argv[1]).read_text())

def walk(value):
    if isinstance(value, dict):
        for key, child in value.items():
            if key == "launchServicesIdentifier" and isinstance(child, str) and child and child != "unknown":
                print(child)
                raise SystemExit
            walk(child)
    elif isinstance(value, list):
        for child in value:
            walk(child)

walk(data)
PY
  )"
fi

if [[ "$launch_preflight" != "0" ]]; then
  echo "Checking device foreground launch availability..."
  preflight_log="$tmp_dir/launch-preflight.log"
  preflight_status=1
  preflight_started_at="$(date +%s)"
  preflight_deadline=$((preflight_started_at + wait_for_unlock_seconds))
  preflight_attempt=0
  while :; do
    preflight_attempt=$((preflight_attempt + 1))
    set +e
    xcrun devicectl device process launch \
      --device "$device_id" \
      --terminate-existing \
      --timeout 15 \
      ${launch_identifier:+--launch-persistent-identifier "$launch_identifier"} \
      "$bundle_id" \
      --live-replay-launch-preflight \
      > "$preflight_log" \
      2>&1
    preflight_status=$?
    set -e
    if [[ "$preflight_status" -eq 0 ]]; then
      if [[ "$preflight_attempt" -gt 1 ]]; then
        echo "Device launch preflight passed after $preflight_attempt attempts."
      fi
      break
    fi
    now="$(date +%s)"
    if [[ "$wait_for_unlock_seconds" -le 0 || "$now" -ge "$preflight_deadline" ]]; then
      break
    fi
    remaining=$((preflight_deadline - now))
    echo "Device launch preflight failed; waiting for unlock (${remaining}s remaining)..."
    sleep "$wait_for_unlock_interval_seconds"
  done
  if [[ "$preflight_status" -ne 0 ]]; then
    cp "$preflight_log" "$log_path"
    echo "Device launch preflight failed with status $preflight_status; writing pending report." >&2
    "$repo_root/Scripts/analyze_live_translate_replay_log.py" \
      "$log_path" \
      --audio "$audio_file" \
      --start-seconds "$start_seconds" \
      --duration-seconds "$seconds" \
      --json "$json_report_path" \
      --markdown "$markdown_report_path" \
      $(if [[ -n "$expected_provider" ]]; then printf '%s %s' '--expected-provider' "$expected_provider"; fi) \
      $(if [[ -n "$scenario" ]]; then printf '%s %s' '--scenario' "$scenario"; fi) \
      $(if [[ -n "$dfn_variant" ]]; then printf '%s %s' '--dfn-variant' "$dfn_variant"; fi) \
      $(if [[ -n "$dfn_baseline_json" ]]; then printf '%s %s' '--baseline-json' "$dfn_baseline_json"; fi) \
      $(if [[ "$require_native_asr_partial" == "1" ]]; then printf '%s' '--require-native-asr-partial'; fi) \
      $(if [[ "$allow_assisted_translation" != "1" ]]; then printf '%s' '--require-real-translation'; fi)
    echo "Replay metrics: $markdown_report_path"
    exit 0
  fi
fi

echo "Preparing replay audio from $audio_file..."
replay_dir="$tmp_dir/LiveTranslateReplay"
mkdir -p "$replay_dir"
ffmpeg -y -hide_banner -loglevel error \
  -i "$audio_file" \
  -ss "$start_seconds" \
  -map 0:a:0 \
  -t "$seconds" \
  -af "$audio_filter" \
  -ac 1 \
  -ar 16000 \
  "$replay_dir/replay.wav"

if [[ -z "$transcript_file" ]]; then
  audio_base="$(basename "$audio_file")"
  audio_stem="${audio_base%.*}"
  audio_dir="$(dirname "$audio_file")"
  transcript_file="$(find "$audio_dir" -maxdepth 3 -type f \( -name "${audio_stem}*.txt" -o -name "${audio_stem}*.md" \) | head -n 1 || true)"
fi
if [[ -n "$transcript_file" && -f "$transcript_file" ]]; then
  cp "$transcript_file" "$replay_dir/replay-transcript.txt"
  echo "Prepared replay transcript from $transcript_file"
fi

echo "Copying replay payload to app Documents..."
xcrun devicectl device copy to \
  --device "$device_id" \
  --source "$replay_dir/replay.wav" \
  --destination Documents/LiveTranslateReplay \
  --domain-type appDataContainer \
  --domain-identifier "$bundle_id"
echo "Replay payload on device:"
xcrun devicectl device info files \
  --device "$device_id" \
  --domain-type appDataContainer \
  --domain-identifier "$bundle_id" \
  --subdirectory Documents \
  --recurse \
  --search LiveTranslateReplay || true

echo "Launching Live Translate replay on device..."
echo "Console log: $log_path"
if [[ "$dfn_variant" == "on" ]]; then
  export DEVICECTL_CHILD_LIVE_TRANSLATE_ENABLE_DFN=1
elif [[ "$dfn_variant" == "off" ]]; then
  export DEVICECTL_CHILD_LIVE_TRANSLATE_ENABLE_DFN=0
fi
launch_args=(
  --show-live-translate
  --start-live-replay
  --live-replay-source "$source_language"
  --live-replay-target "$target_language"
  --live-replay-translation-backend "$translation_backend"
  --live-replay-playback-speed "$playback_speed"
)
if [[ -n "$asr_model_repo" ]]; then
  launch_args+=(--live-replay-asr-model "$asr_model_repo")
fi
if [[ "$download_models" == "1" ]]; then
  launch_args+=(--live-replay-download-models)
fi
if [[ "$allow_assisted_translation" != "1" ]]; then
  launch_args+=(--live-replay-disable-assisted-translation)
fi
if [[ "$force_speaker_tts" == "1" ]]; then
  launch_args+=(--live-replay-force-speaker-tts)
fi

set +e
xcrun devicectl device process launch \
  --device "$device_id" \
  --terminate-existing \
  --console \
  --timeout "$capture_seconds" \
  ${launch_identifier:+--launch-persistent-identifier "$launch_identifier"} \
  "$bundle_id" \
  "${launch_args[@]}" \
  > "$log_path" \
  2>&1
launch_status=$?
set -e

if [[ "$launch_status" -ne 0 ]]; then
  echo "devicectl launch exited with status $launch_status after capture; continuing to analyze logs." >&2
fi

"$repo_root/Scripts/analyze_live_translate_replay_log.py" \
  "$log_path" \
  --audio "$audio_file" \
  --start-seconds "$start_seconds" \
  --duration-seconds "$seconds" \
  --json "$json_report_path" \
  --markdown "$markdown_report_path" \
  $(if [[ -n "$expected_provider" ]]; then printf '%s %s' '--expected-provider' "$expected_provider"; fi) \
  $(if [[ -n "$scenario" ]]; then printf '%s %s' '--scenario' "$scenario"; fi) \
  $(if [[ -n "$dfn_variant" ]]; then printf '%s %s' '--dfn-variant' "$dfn_variant"; fi) \
  $(if [[ -n "$dfn_baseline_json" ]]; then printf '%s %s' '--baseline-json' "$dfn_baseline_json"; fi) \
  $(if [[ "$require_native_asr_partial" == "1" ]]; then printf '%s' '--require-native-asr-partial'; fi) \
  $(if [[ "$require_tts_first_buffer" == "1" ]]; then printf '%s' '--require-tts-first-buffer'; fi) \
  $(if [[ "$allow_assisted_translation" != "1" ]]; then printf '%s' '--require-real-translation'; fi)

echo "Replay metrics: $markdown_report_path"
