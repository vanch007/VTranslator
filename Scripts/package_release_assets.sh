#!/usr/bin/env bash
set -euo pipefail

# Packages the large prebuilt XCFrameworks into release archives + SHA256SUMS.txt
# outside the git working tree so the source repository stays lightweight and
# under GitHub's 100 MB per-file limit.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-${VTRANSLATOR_RELEASE_ASSETS_DIR:-${ROOT_DIR}/../VTranslator-release-assets}}"

mkdir -p "${OUT_DIR}"

pack() {
  local parent_dir="$1"
  local framework_name="$2"
  local archive_name="${framework_name}.zip"
  local source_path="${parent_dir}/${framework_name}"

  if [[ ! -d "${source_path}" ]]; then
    echo "Missing ${source_path}" >&2
    exit 1
  fi

  echo "Packaging ${archive_name}..."
  (
    cd "${parent_dir}"
    rm -f "${OUT_DIR}/${archive_name}"
    ditto -c -k --sequesterRsrc --keepParent "${framework_name}" "${OUT_DIR}/${archive_name}"
  )
}

pack "${ROOT_DIR}/Packages/CrispASRRuntime/XCFrameworks" "crispasr.xcframework"
pack "${ROOT_DIR}/Packages/SherpaOnnxSwift/XCFrameworks" "sherpa-onnx.xcframework"
pack "${ROOT_DIR}/Packages/SherpaOnnxSwift/XCFrameworks" "onnxruntime.xcframework"

(
  cd "${OUT_DIR}"
  shasum -a 256 crispasr.xcframework.zip onnxruntime.xcframework.zip sherpa-onnx.xcframework.zip > SHA256SUMS.txt
  cp SHA256SUMS.txt "${ROOT_DIR}/Scripts/binary-deps.sha256"
  ls -lh crispasr.xcframework.zip onnxruntime.xcframework.zip sherpa-onnx.xcframework.zip SHA256SUMS.txt
)
echo "Updated ${OUT_DIR}/SHA256SUMS.txt and Scripts/binary-deps.sha256"
