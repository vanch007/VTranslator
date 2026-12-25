#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/vtranslator-piper-native.XXXXXX")"
ESPEAK_REPO="${WORK_DIR}/espeak-ng"
SIM_BUILD="${WORK_DIR}/espeak-ios-sim"
DEVICE_BUILD="${WORK_DIR}/espeak-ios-device"
HEADERS_DIR="${WORK_DIR}/headers"
UCD_HEADERS_DIR="${WORK_DIR}/ucd-headers"
OUT_DIR="${PIPER_XCFRAMEWORK_DIR:-${ROOT_DIR}/Packages/PiperNativeRuntime/XCFrameworks}"

trap 'rm -rf "${WORK_DIR}"' EXIT
mkdir -p "${WORK_DIR}" "${OUT_DIR}"
IOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET:-26.0}"
# Use the same eSpeak revision for device and simulator slices.
ESPEAK_REVISION="${ESPEAK_REVISION:-fe4ad0aa63a91d1ba3b90bb634e6aead00cd8aba}"
git init --quiet "${ESPEAK_REPO}"
git -C "${ESPEAK_REPO}" fetch --depth 1 https://github.com/espeak-ng/espeak-ng.git "${ESPEAK_REVISION}"
git -C "${ESPEAK_REPO}" checkout --quiet --detach FETCH_HEAD

python3 - <<'PY' "${ESPEAK_REPO}/src/CMakeLists.txt"
from pathlib import Path
path = Path(__import__("sys").argv[1])
text = path.read_text()
text = text.replace(
    "install(TARGETS espeak-ng-bin)",
    "install(TARGETS espeak-ng-bin RUNTIME DESTINATION bin BUNDLE DESTINATION bin)",
)
path.write_text(text)
PY

build_espeak() {
    local build_dir="$1"
    local sdk="$2"
    cmake -S "${ESPEAK_REPO}" -B "${build_dir}" -G Xcode \
        -DCMAKE_OSX_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET}" \
        -DCMAKE_XCODE_ATTRIBUTE_IPHONEOS_DEPLOYMENT_TARGET="${IOS_DEPLOYMENT_TARGET}" \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_SYSROOT="${sdk}" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DBUILD_SHARED_LIBS=OFF \
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
        -DUSE_ASYNC=OFF \
        -DUSE_MBROLA=OFF \
        -DUSE_LIBSONIC=OFF \
        -DUSE_LIBPCAUDIO=OFF \
        -DUSE_KLATT=OFF \
        -DUSE_SPEECHPLAYER=OFF \
        -DCOMPILE_INTONATIONS=OFF \
        -DENABLE_TESTS=OFF
    cmake --build "${build_dir}" --config Release --target espeak-ng ucd -- -quiet
}

build_espeak "${SIM_BUILD}" iphonesimulator
build_espeak "${DEVICE_BUILD}" iphoneos

mkdir -p "${HEADERS_DIR}/espeak-ng" "${UCD_HEADERS_DIR}"
cp "${ESPEAK_REPO}"/src/include/espeak-ng/*.h "${HEADERS_DIR}/espeak-ng/"
cp "${SIM_BUILD}/src/libespeak-ng/include/config.h" "${HEADERS_DIR}/config.h"
touch "${UCD_HEADERS_DIR}/ucd.h"

rm -rf "${OUT_DIR}/espeak-ng.xcframework" "${OUT_DIR}/ucd.xcframework"
xcodebuild -create-xcframework \
    -library "${DEVICE_BUILD}/src/libespeak-ng/Release-iphoneos/libespeak-ng.a" -headers "${HEADERS_DIR}" \
    -library "${SIM_BUILD}/src/libespeak-ng/Release-iphonesimulator/libespeak-ng.a" -headers "${HEADERS_DIR}" \
    -output "${OUT_DIR}/espeak-ng.xcframework"

xcodebuild -create-xcframework \
    -library "${DEVICE_BUILD}/src/ucd-tools/Release-iphoneos/libucd.a" -headers "${UCD_HEADERS_DIR}" \
    -library "${SIM_BUILD}/src/ucd-tools/Release-iphonesimulator/libucd.a" -headers "${UCD_HEADERS_DIR}" \
    -output "${OUT_DIR}/ucd.xcframework"
