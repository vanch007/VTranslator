#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
audio_file="${1:-${LIVE_REPLAY_AUDIO_FILE:-}}"
transcript_file="${LIVE_REPLAY_TRANSCRIPT_FILE:-}"
bundle_id="${LIVE_REPLAY_BUNDLE_ID:-com.vanch.V-Translator}"
scheme="${LIVE_REPLAY_SCHEME:-VTranslator}"
device_name="${LIVE_REPLAY_DEVICE_NAME:-iPhone 17 Pro}"
derived_data="${LIVE_REPLAY_DERIVED_DATA:-/tmp/VTranslatorLiveReplayDerived}"
destination_udid="${LIVE_REPLAY_SIMULATOR_UDID:-}"
start_seconds="${LIVE_REPLAY_START_SECONDS:-240}"
seconds="${LIVE_REPLAY_SECONDS:-180}"
capture_seconds="${LIVE_REPLAY_CAPTURE_SECONDS:-$((seconds + 45))}"
source_language="${LIVE_REPLAY_SOURCE_LANGUAGE:-en}"
target_language="${LIVE_REPLAY_TARGET_LANGUAGE:-zh}"
translation_backend="${LIVE_REPLAY_TRANSLATION_BACKEND:-mlxLocal}"
playback_speed="${LIVE_REPLAY_PLAYBACK_SPEED:-1}"
download_models="${LIVE_REPLAY_DOWNLOAD_MODELS:-1}"
allow_assisted_translation="${LIVE_REPLAY_ALLOW_ASSISTED_TRANSLATION:-0}"
allow_mlx_simulator="${LIVE_REPLAY_ALLOW_MLX_SIMULATOR:-1}"
require_native_asr_partial="${LIVE_REPLAY_REQUIRE_NATIVE_ASR_PARTIAL:-0}"
require_tts_first_buffer="${LIVE_REPLAY_REQUIRE_TTS_FIRST_BUFFER:-0}"
force_speaker_tts="${LIVE_REPLAY_FORCE_SPEAKER_TTS:-0}"
expected_provider="${LIVE_REPLAY_EXPECTED_PROVIDER:-}"
scenario="${LIVE_REPLAY_SCENARIO:-}"
dfn_variant="${LIVE_REPLAY_DFN_VARIANT:-}"
dfn_baseline_json="${LIVE_REPLAY_DFN_BASELINE_JSON:-}"
report_dir="${LIVE_REPLAY_REPORT_DIR:-$repo_root/Reports/live-translate-replay}"
timestamp="$(date +%Y-%m-%d-%H%M%S)"
log_path="${LIVE_REPLAY_LOG_PATH:-$report_dir/live-translate-replay-$timestamp.log}"
json_report_path="${LIVE_REPLAY_JSON_REPORT_PATH:-$report_dir/live-translate-replay-$timestamp.json}"
markdown_report_path="${LIVE_REPLAY_MARKDOWN_REPORT_PATH:-$report_dir/live-translate-replay-$timestamp.md}"
screenshot_path="${LIVE_REPLAY_SCREENSHOT_PATH:-$report_dir/live-translate-replay-$timestamp.png}"
screenshot_seconds="${LIVE_REPLAY_SCREENSHOT_SECONDS:-8}"

if ! xcrun simctl help >/dev/null 2>&1; then
  echo "simctl is unavailable. Select a full Xcode with: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
  exit 1
fi

if [[ -z "$audio_file" || ! -f "$audio_file" ]]; then
  echo "Usage: $0 <audio-file> (missing audio file: ${audio_file:-<unset>})" >&2
  exit 1
fi

if [[ -z "$destination_udid" ]]; then
  booted_udid="$(xcrun simctl list devices booted | sed -n 's/.*(\([0-9A-F-]\{36\}\)) (Booted).*/\1/p' | head -n 1)"
  if [[ -n "$booted_udid" ]]; then
    destination_udid="$booted_udid"
  else
    destination_udid="$(xcrun simctl list devices available \
      | awk -v name="$device_name" 'index($0, name " (") && index($0, "(Shutdown)") { print; exit }' \
      | sed -n 's/.*(\([0-9A-F][0-9A-F-]*\)) (Shutdown).*/\1/p')"
    if [[ -z "$destination_udid" ]]; then
      echo "No booted simulator and no available simulator named '$device_name'." >&2
      exit 1
    fi
    xcrun simctl boot "$destination_udid" >/dev/null || true
  fi
fi

echo "Building $scheme for simulator $destination_udid..."
extra_swift_flags=""
if [[ "$allow_mlx_simulator" == "1" ]]; then
  extra_swift_flags='$(inherited) -DALLOW_MLX_SIMULATOR'
fi
xcodebuild \
  -project "$repo_root/VTranslator.xcodeproj" \
  -scheme "$scheme" \
  -configuration Debug \
  -destination "platform=iOS Simulator,id=$destination_udid" \
  -derivedDataPath "$derived_data" \
  ${extra_swift_flags:+OTHER_SWIFT_FLAGS="$extra_swift_flags"} \
  build \
  -quiet

app_path="$derived_data/Build/Products/Debug-iphonesimulator/VTranslator.app"
if [[ ! -d "$app_path" ]]; then
  echo "Built app not found at $app_path" >&2
  exit 1
fi

echo "Installing app..."
xcrun simctl install "$destination_udid" "$app_path"
xcrun simctl privacy "$destination_udid" grant microphone "$bundle_id" >/dev/null 2>&1 || true
xcrun simctl privacy "$destination_udid" grant speech-recognition "$bundle_id" >/dev/null 2>&1 || true
sim_tcc_db="$HOME/Library/Developer/CoreSimulator/Devices/$destination_udid/data/Library/TCC/TCC.db"
if [[ -f "$sim_tcc_db" ]] && command -v sqlite3 >/dev/null 2>&1; then
  sqlite3 "$sim_tcc_db" \
    "insert or replace into access (service, client, client_type, auth_value, auth_reason, auth_version, indirect_object_identifier, flags, last_modified) values ('kTCCServiceSpeechRecognition','$bundle_id',0,2,4,1,'UNUSED',0,CAST(strftime('%s','now') AS INTEGER));" \
    >/dev/null 2>&1 || true
  xcrun simctl spawn "$destination_udid" launchctl kickstart -k user/501/com.apple.tccd >/dev/null 2>&1 || true
fi

echo "Preparing replay audio from $audio_file..."
LIVE_REPLAY_START_SECONDS="$start_seconds" \
LIVE_REPLAY_SECONDS="$seconds" \
  "$repo_root/Scripts/prepare_live_replay_audio.sh" "$audio_file" "$bundle_id" "$destination_udid"

if [[ -z "$transcript_file" ]]; then
  audio_base="$(basename "$audio_file")"
  audio_stem="${audio_base%.*}"
  audio_dir="$(dirname "$audio_file")"
  transcript_file="$(find "$audio_dir" -maxdepth 3 -type f \\( -name "${audio_stem}*.txt" -o -name "${audio_stem}*.md" \\) | head -n 1 || true)"
fi
if [[ -n "$transcript_file" && -f "$transcript_file" ]]; then
  container_path="$(xcrun simctl get_app_container "$destination_udid" "$bundle_id" data)"
  replay_dir="$container_path/Documents/LiveTranslateReplay"
  cp "$transcript_file" "$replay_dir/replay-transcript.txt"
  echo "Prepared $replay_dir/replay-transcript.txt"
fi

echo "Launching Live Translate replay..."
mkdir -p "$report_dir"
if [[ -z "$expected_provider" && "$allow_assisted_translation" != "1" ]]; then
  case "$translation_backend" in
    mlxLocal) expected_provider="mlxLLM" ;;
    appleTranslation) expected_provider="appleTranslation" ;;
  esac
fi
if [[ "$dfn_variant" == "on" ]]; then
  export SIMCTL_CHILD_LIVE_TRANSLATE_ENABLE_DFN=1
elif [[ "$dfn_variant" == "off" ]]; then
  export SIMCTL_CHILD_LIVE_TRANSLATE_ENABLE_DFN=0
fi
echo "Console log: $log_path"
log_predicate='subsystem == "com.vanch.VTranslator" OR eventMessage CONTAINS "LIVE_TRANSLATE"'
xcrun simctl spawn "$destination_udid" log stream \
  --style compact \
  --level debug \
  --predicate "$log_predicate" \
  > "$log_path" \
  2>&1 &
log_pid=$!
sleep 1

xcrun simctl launch \
  --terminate-running-process \
  "$destination_udid" \
  "$bundle_id" \
  --show-live-translate \
  --start-live-replay \
  --live-replay-source \
  "$source_language" \
  --live-replay-target \
  "$target_language" \
  --live-replay-translation-backend \
  "$translation_backend" \
  --live-replay-playback-speed \
  "$playback_speed" \
  $(if [[ "$download_models" == "1" ]]; then printf '%s' '--live-replay-download-models'; fi) \
  $(if [[ "$force_speaker_tts" == "1" ]]; then printf '%s' '--live-replay-force-speaker-tts'; fi) \
  $(if [[ "$allow_assisted_translation" != "1" ]]; then printf '%s' '--live-replay-disable-assisted-translation'; fi)

(
  sleep "$screenshot_seconds"
  xcrun simctl io "$destination_udid" screenshot "$screenshot_path" >/dev/null 2>&1 || true
) &
screenshot_pid=$!

sleep "$capture_seconds"
xcrun simctl terminate "$destination_udid" "$bundle_id" >/dev/null 2>&1 || true
kill "$log_pid" >/dev/null 2>&1 || true
wait "$screenshot_pid" >/dev/null 2>&1 || true
wait "$log_pid" >/dev/null 2>&1 || true

if [[ ! -f "$screenshot_path" ]]; then
  screenshot_path=""
fi

"$repo_root/Scripts/analyze_live_translate_replay_log.py" \
  "$log_path" \
  --audio "$audio_file" \
  --start-seconds "$start_seconds" \
  --duration-seconds "$seconds" \
  --json "$json_report_path" \
  --markdown "$markdown_report_path" \
  $(if [[ -n "$screenshot_path" ]]; then printf '%s %s' '--screenshot' "$screenshot_path"; fi) \
  $(if [[ -n "$expected_provider" ]]; then printf '%s %s' '--expected-provider' "$expected_provider"; fi) \
  $(if [[ -n "$scenario" ]]; then printf '%s %s' '--scenario' "$scenario"; fi) \
  $(if [[ -n "$dfn_variant" ]]; then printf '%s %s' '--dfn-variant' "$dfn_variant"; fi) \
  $(if [[ -n "$dfn_baseline_json" ]]; then printf '%s %s' '--baseline-json' "$dfn_baseline_json"; fi) \
  $(if [[ "$require_native_asr_partial" == "1" ]]; then printf '%s' '--require-native-asr-partial'; fi) \
  $(if [[ "$require_tts_first_buffer" == "1" ]]; then printf '%s' '--require-tts-first-buffer'; fi) \
  $(if [[ "$allow_assisted_translation" != "1" ]]; then printf '%s' '--require-real-translation'; fi)

echo "Replay metrics: $markdown_report_path"
