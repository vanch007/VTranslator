#!/usr/bin/env bash
set -euo pipefail

DESTINATION="${1:-/tmp/VTranslator-Piper-TTS-Int8}"
WORKDIR="${TMPDIR:-/tmp}/vtranslator-piper-source"

mkdir -p "$WORKDIR" "$DESTINATION"

download() {
  local name="$1"
  local url="$2"
  local archive="$WORKDIR/$name.tar.bz2"
  if [[ ! -s "$archive" ]]; then
    curl -L "$url" -o "$archive"
  fi
  tar -xjf "$archive" -C "$DESTINATION"
}

download "vi" "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-vi_VN-vais1000-medium-int8.tar.bz2"
download "zh" "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-zh_CN-chaowen-medium-int8.tar.bz2"
download "en" "https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/vits-piper-en_US-lessac-medium-int8.tar.bz2"

cat > "$DESTINATION/README.md" <<'EOF'
# VTranslator Piper TTS Int8 Pack

Unpacked sherpa-onnx Piper int8 voices for VTranslator:

- Vietnamese: vits-piper-vi_VN-vais1000-medium-int8
- Chinese: vits-piper-zh_CN-chaowen-medium-int8
- English: vits-piper-en_US-lessac-medium-int8

Source: https://k2-fsa.github.io/sherpa/onnx/tts/piper.html
EOF

du -sh "$DESTINATION"
