#!/usr/bin/env bash
set -euo pipefail

# Reproducibly builds Packages/CrispASRRuntime/XCFrameworks/crispasr.xcframework
# from the pinned upstream CrispStrobe/CrispASR revision with Metal enabled and
# host Homebrew pkg-config isolated.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-26.0}"
CRISPASR_REVISION="${CRISPASR_REVISION:-aa2a2136cee5f6110ab841ca45b1c8e49e7d3e32}"
OUT_DIR="${CRISPASR_XCFRAMEWORK_DIR:-${ROOT_DIR}/Packages/CrispASRRuntime/XCFrameworks}"
HEADERS_SRC="${ROOT_DIR}/Packages/CrispASRRuntime/Sources/CrispASRC/include"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vtranslator-crispasr.XXXXXX")"
trap 'rm -rf "${WORK_DIR}"' EXIT

SRC_DIR="${WORK_DIR}/src"
BUILD_ROOT="${WORK_DIR}/build"
HEADERS_DIR="${WORK_DIR}/headers/crispasr_xcfw"
mkdir -p "${BUILD_ROOT}" "${HEADERS_DIR}" "${OUT_DIR}"

export PKG_CONFIG_PATH=""
export PKG_CONFIG_LIBDIR="/dev/null"

git init --quiet "${SRC_DIR}"
git -C "${SRC_DIR}" fetch --depth 1 https://github.com/CrispStrobe/CrispASR.git "${CRISPASR_REVISION}"
git -C "${SRC_DIR}" checkout --quiet --detach FETCH_HEAD
git -C "${SRC_DIR}" submodule update --init --depth 1 ggml third_party/c2pa-audio

build_slice() {
  local name="$1"
  local sdk="$2"
  local release_dir="$3"
  local out_lib="$4"
  local bdir="${BUILD_ROOT}/${name}"

  cmake -S "${SRC_DIR}" -B "${bdir}" -G Xcode \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="${sdk}" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET}" \
    -DCMAKE_XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET}" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED=NO \
    -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGN_IDENTITY="" \
    -DCMAKE_XCODE_ATTRIBUTE_ONLY_ACTIVE_ARCH=NO \
    -DBUILD_SHARED_LIBS=OFF \
    -DCRISPASR_BUILD_EXAMPLES=OFF \
    -DCRISPASR_BUILD_TESTS=OFF \
    -DCRISPASR_BUILD_SERVER=OFF \
    -DCRISPASR_OPUS=OFF \
    -DCRISPASR_AMR=OFF \
    -DGGML_METAL=ON \
    -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_BLAS_DEFAULT=ON \
    -DGGML_METAL_USE_BF16=ON \
    -DGGML_NATIVE=OFF \
    -DGGML_OPENMP=OFF

  cmake --build "${bdir}" --config Release -- -quiet

  local libs=()
  while IFS= read -r -d '' lib; do
    libs+=("$lib")
  done < <(find "${bdir}/ggml/src" "${bdir}/src" "${bdir}/crisp_audio" "${bdir}/crisp_lid" "${bdir}/crisp_punc" "${bdir}/crisp_truecase" "${bdir}/glint" "${bdir}/_deps" -path "*/${release_dir}/*.a" -print0 2>/dev/null | sort -z)
  libtool -static -o "${out_lib}" "${libs[@]}" 2>/dev/null
}

build_slice device iphoneos Release-iphoneos "${BUILD_ROOT}/libcrispasr_device.a"
build_slice simulator iphonesimulator Release-iphonesimulator "${BUILD_ROOT}/libcrispasr_sim.a"

cp "${HEADERS_SRC}"/*.h "${HEADERS_DIR}/"
rm -rf "${OUT_DIR}/crispasr.xcframework"
xcodebuild -create-xcframework \
  -library "${BUILD_ROOT}/libcrispasr_device.a" -headers "${WORK_DIR}/headers" \
  -library "${BUILD_ROOT}/libcrispasr_sim.a" -headers "${WORK_DIR}/headers" \
  -output "${OUT_DIR}/crispasr.xcframework"
