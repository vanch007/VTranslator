#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
audio_file="${1:-${LIVE_TRANSLATE_ACCEPTANCE_AUDIO_FILE:-}}"
transcript_file="${LIVE_TRANSLATE_ACCEPTANCE_TRANSCRIPT_FILE:-}"
simulator_udid="${LIVE_TRANSLATE_ACCEPTANCE_SIMULATOR_UDID:-}"
device_id="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_ID:-}"
source_language="${LIVE_TRANSLATE_ACCEPTANCE_SOURCE_LANGUAGE:-en}"
target_language="${LIVE_TRANSLATE_ACCEPTANCE_TARGET_LANGUAGE:-zh}"
start_seconds="${LIVE_TRANSLATE_ACCEPTANCE_START_SECONDS:-240}"
simulator_seconds="${LIVE_TRANSLATE_ACCEPTANCE_SIMULATOR_SECONDS:-20}"
device_seconds="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_SECONDS:-10}"
skip_simulator="${LIVE_TRANSLATE_ACCEPTANCE_SKIP_SIMULATOR:-0}"
skip_apple_smoke="${LIVE_TRANSLATE_ACCEPTANCE_SKIP_APPLE_SMOKE:-0}"
skip_device="${LIVE_TRANSLATE_ACCEPTANCE_SKIP_DEVICE:-0}"
strict="${LIVE_TRANSLATE_ACCEPTANCE_STRICT:-0}"
report_dir="${LIVE_TRANSLATE_ACCEPTANCE_REPORT_DIR:-$repo_root/Reports/live-translate-replay}"
summary_json="${LIVE_TRANSLATE_ACCEPTANCE_SUMMARY_JSON:-$report_dir/live-translate-acceptance-latest.json}"
summary_markdown="${LIVE_TRANSLATE_ACCEPTANCE_SUMMARY_MARKDOWN:-$report_dir/live-translate-acceptance-latest.md}"
manifest_json="${LIVE_TRANSLATE_ACCEPTANCE_MANIFEST_JSON:-$report_dir/live-translate-acceptance-run.json}"

mkdir -p "$report_dir"

if [[ -z "$audio_file" ]]; then
  echo "Usage: $0 <audio-file> (or set LIVE_TRANSLATE_ACCEPTANCE_AUDIO_FILE)" >&2
  exit 2
fi

echo "Live Translate acceptance workflow"
echo "Audio: $audio_file"
echo "Source/target: $source_language -> $target_language"
echo "Report directory: $report_dir"

python3 - "$manifest_json" <<PY
import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

manifest = {
    "generatedAt": datetime.now(timezone.utc).isoformat(),
    "repoRoot": "$repo_root",
    "audio": "$audio_file",
    "transcript": "$transcript_file",
    "sourceLanguage": "$source_language",
    "targetLanguage": "$target_language",
    "startSeconds": float("$start_seconds"),
    "simulatorSeconds": float("$simulator_seconds"),
    "deviceSeconds": float("$device_seconds"),
    "simulatorUDID": "$simulator_udid",
    "deviceID": "$device_id",
    "reportDir": "$report_dir",
    "summaryJson": "$summary_json",
    "summaryMarkdown": "$summary_markdown",
    "strict": "$strict" == "1",
    "skipSimulator": "$skip_simulator" == "1",
    "skipAppleSmoke": "$skip_apple_smoke" == "1",
    "skipDevice": "$skip_device" == "1",
    "developerDir": os.environ.get("DEVELOPER_DIR", ""),
}

Path(sys.argv[1]).write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY

if [[ "$skip_simulator" != "1" ]]; then
  echo
  echo "== Simulator local-audio replay =="
  DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}" \
  LIVE_REPLAY_SIMULATOR_UDID="$simulator_udid" \
  LIVE_REPLAY_START_SECONDS="$start_seconds" \
  LIVE_REPLAY_SECONDS="$simulator_seconds" \
  LIVE_REPLAY_CAPTURE_SECONDS="${LIVE_TRANSLATE_ACCEPTANCE_SIMULATOR_CAPTURE_SECONDS:-60}" \
  LIVE_REPLAY_SCREENSHOT_SECONDS="${LIVE_TRANSLATE_ACCEPTANCE_SCREENSHOT_SECONDS:-10}" \
  LIVE_REPLAY_SOURCE_LANGUAGE="$source_language" \
  LIVE_REPLAY_TARGET_LANGUAGE="$target_language" \
  LIVE_REPLAY_TRANSCRIPT_FILE="$transcript_file" \
  LIVE_REPLAY_REPORT_DIR="$report_dir" \
  LIVE_REPLAY_TRANSLATION_BACKEND="${LIVE_TRANSLATE_ACCEPTANCE_SIMULATOR_BACKEND:-appleTranslation}" \
  LIVE_REPLAY_ALLOW_ASSISTED_TRANSLATION=1 \
  LIVE_REPLAY_PLAYBACK_SPEED="${LIVE_TRANSLATE_ACCEPTANCE_PLAYBACK_SPEED:-1}" \
    "$repo_root/Scripts/run_live_translate_replay_on_simulator.sh" "$audio_file"
fi

if [[ "$skip_apple_smoke" != "1" ]]; then
  echo
  echo "== Apple Translation simulator smoke =="
  DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}" \
  APPLE_TRANSLATION_SMOKE_SIMULATOR_UDID="$simulator_udid" \
  APPLE_TRANSLATION_SMOKE_SOURCE="$source_language" \
  APPLE_TRANSLATION_SMOKE_TARGET="$target_language" \
  APPLE_TRANSLATION_SMOKE_REPORT_DIR="$report_dir" \
    "$repo_root/Scripts/run_apple_translation_smoke_on_simulator.sh"
fi

if [[ "$skip_device" != "1" ]]; then
  echo
  echo "== Physical iPhone MLX real-backend replay =="
  DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}" \
  LIVE_REPLAY_DEVICE_ID="$device_id" \
  LIVE_REPLAY_SKIP_BUILD="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_SKIP_BUILD:-1}" \
  LIVE_REPLAY_SKIP_INSTALL="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_SKIP_INSTALL:-1}" \
  LIVE_REPLAY_START_SECONDS="$start_seconds" \
  LIVE_REPLAY_SECONDS="$device_seconds" \
  LIVE_REPLAY_CAPTURE_SECONDS="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_CAPTURE_SECONDS:-90}" \
  LIVE_REPLAY_SOURCE_LANGUAGE="$source_language" \
  LIVE_REPLAY_TARGET_LANGUAGE="$target_language" \
  LIVE_REPLAY_TRANSCRIPT_FILE="$transcript_file" \
  LIVE_REPLAY_REPORT_DIR="$report_dir" \
  LIVE_REPLAY_TRANSLATION_BACKEND=mlxLocal \
  LIVE_REPLAY_DOWNLOAD_MODELS="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_DOWNLOAD_MODELS:-0}" \
  LIVE_REPLAY_ALLOW_ASSISTED_TRANSLATION=0 \
  LIVE_REPLAY_REQUIRE_NATIVE_ASR_PARTIAL="${LIVE_TRANSLATE_ACCEPTANCE_REQUIRE_NATIVE_ASR_PARTIAL:-1}" \
  LIVE_REPLAY_WAIT_FOR_UNLOCK_SECONDS="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_WAIT_FOR_UNLOCK_SECONDS:-0}" \
  LIVE_REPLAY_WAIT_FOR_UNLOCK_INTERVAL_SECONDS="${LIVE_TRANSLATE_ACCEPTANCE_DEVICE_WAIT_FOR_UNLOCK_INTERVAL_SECONDS:-5}" \
  LIVE_REPLAY_PLAYBACK_SPEED="${LIVE_TRANSLATE_ACCEPTANCE_PLAYBACK_SPEED:-1}" \
    "$repo_root/Scripts/run_live_translate_replay_on_device.sh" "$audio_file"
fi

echo
echo "== Acceptance summary =="
python3 "$repo_root/Scripts/summarize_live_translate_acceptance.py" \
  --report-dir "$report_dir" \
  --json "$summary_json" \
  --markdown "$summary_markdown"

overall_status="$(
  python3 - "$summary_json" <<'PY'
import json
import sys
from pathlib import Path

data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print(data.get("overallStatus", "pending"))
PY
)"

if [[ "$strict" == "1" && "$overall_status" != "pass" ]]; then
  echo "Strict acceptance failed: overallStatus=$overall_status" >&2
  python3 - "$summary_json" <<'PY' >&2
import json
import sys
from pathlib import Path

data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
for action in data.get("nextActions", []):
    print(f"- {action.get('title')}: {action.get('reason')}")
PY
  exit 2
fi
