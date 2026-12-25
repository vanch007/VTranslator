#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <audio-file> [bundle-id] [simulator-udid]" >&2
  exit 2
fi

audio_file="$1"
bundle_id="${2:-com.vanch.V-Translator}"
simulator_udid="${3:-booted}"
seconds="${LIVE_REPLAY_SECONDS:-180}"
start_seconds="${LIVE_REPLAY_START_SECONDS:-0}"
audio_filter="${LIVE_REPLAY_AUDIO_FILTER:-highpass=f=90,lowpass=f=7800,dynaudnorm=f=150:g=15:p=0.9}"

if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "ffmpeg is required to prepare replay audio." >&2
  exit 1
fi

if [[ ! -f "$audio_file" ]]; then
  echo "audio file not found: $audio_file" >&2
  exit 1
fi

container_path="$(xcrun simctl get_app_container "$simulator_udid" "$bundle_id" data)"
replay_dir="$container_path/Documents/LiveTranslateReplay"
mkdir -p "$replay_dir"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

ffmpeg -y -hide_banner -loglevel error \
  -i "$audio_file" \
  -ss "$start_seconds" \
  -map 0:a:0 \
  -t "$seconds" \
  -af "$audio_filter" \
  -ac 1 \
  -ar 16000 \
  "$tmp_dir/replay.wav"

cp "$tmp_dir/replay.wav" "$replay_dir/replay.wav"
echo "Prepared $replay_dir/replay.wav (start=${start_seconds}s, duration=${seconds}s, filter=${audio_filter})"
