#!/usr/bin/env bash
set -euo pipefail

# Restores the externalized prebuilt XCFrameworks required to build VTranslator:
#   - Packages/CrispASRRuntime/XCFrameworks/crispasr.xcframework
#   - Packages/SherpaOnnxSwift/XCFrameworks/sherpa-onnx.xcframework
#   - Packages/SherpaOnnxSwift/XCFrameworks/onnxruntime.xcframework
#
# Usage:
#   Scripts/fetch_binary_deps.sh
#   Scripts/fetch_binary_deps.sh --local-dir /path/to/VTranslator-release-assets
#   Scripts/fetch_binary_deps.sh --base-url https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss
#   VTRANSLATOR_BINARY_ASSETS_URL=https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss \
#     Scripts/fetch_binary_deps.sh

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECKSUMS_FILE="${ROOT_DIR}/Scripts/binary-deps.sha256"
DEFAULT_BASE_URL="https://github.com/vanch007/VTranslator/releases/download/v1.0.2-oss"
LOCAL_DIR="${VTRANSLATOR_RELEASE_ASSETS_DIR:-}"
BASE_URL="${VTRANSLATOR_BINARY_ASSETS_URL:-${DEFAULT_BASE_URL}}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --local-dir)
      LOCAL_DIR="$2"
      shift 2
      ;;
    --base-url)
      BASE_URL="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,12p' "${BASH_SOURCE[0]}"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ ! -f "${CHECKSUMS_FILE}" ]]; then
  echo "Checksum manifest not found: ${CHECKSUMS_FILE}" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vtranslator-binary-deps.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT

expected_sha() {
  local archive="$1"
  awk -v f="${archive}" '$2 == f { print $1; exit }' "${CHECKSUMS_FILE}"
}

verify_sha() {
  local path="$1"
  local archive="$2"
  local expected
  expected="$(expected_sha "${archive}")"
  if [[ -z "${expected}" ]]; then
    echo "No checksum recorded for ${archive} in ${CHECKSUMS_FILE}" >&2
    exit 1
  fi
  local actual
  actual="$(shasum -a 256 "${path}" | awk '{ print $1 }')"
  if [[ "${actual}" != "${expected}" ]]; then
    echo "SHA-256 mismatch for ${archive}: expected ${expected}, got ${actual}" >&2
    exit 1
  fi
}

obtain_archive() {
  local archive="$1"
  local dst="${WORK_DIR}/${archive}"
  if [[ -n "${LOCAL_DIR}" ]]; then
    local src="${LOCAL_DIR}/${archive}"
    if [[ ! -f "${src}" ]]; then
      echo "Local asset not found: ${src}" >&2
      exit 1
    fi
    cp "${src}" "${dst}"
  elif [[ -n "${BASE_URL}" ]]; then
    local url="${BASE_URL%/}/${archive}"
    echo "Downloading ${url}..."
    curl -fL --retry 3 --retry-delay 2 -o "${dst}" "${url}"
  else
    echo "Specify --local-dir <dir> or --base-url <release-download-url> (or set VTRANSLATOR_BINARY_ASSETS_URL)." >&2
    echo "See README.md for the GitHub Releases binary assets instructions." >&2
    exit 2
  fi
  verify_sha "${dst}" "${archive}"
}

install_xcframework() {
  local archive="$1"
  local target_dir="$2"
  local framework_name="$3"
  obtain_archive "${archive}"
  mkdir -p "${target_dir}"
  rm -rf "${target_dir}/${framework_name}"
  ditto -x -k "${WORK_DIR}/${archive}" "${target_dir}"
  if [[ ! -d "${target_dir}/${framework_name}" ]]; then
    echo "Archive ${archive} did not contain ${framework_name}" >&2
    exit 1
  fi
  echo "Verified & installed ${target_dir}/${framework_name}"
}

install_xcframework "crispasr.xcframework.zip" "${ROOT_DIR}/Packages/CrispASRRuntime/XCFrameworks" "crispasr.xcframework"
install_xcframework "sherpa-onnx.xcframework.zip" "${ROOT_DIR}/Packages/SherpaOnnxSwift/XCFrameworks" "sherpa-onnx.xcframework"
install_xcframework "onnxruntime.xcframework.zip" "${ROOT_DIR}/Packages/SherpaOnnxSwift/XCFrameworks" "onnxruntime.xcframework"

echo "All external binary XCFrameworks are ready."
