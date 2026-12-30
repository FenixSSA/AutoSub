#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="$PWD/build/tmp"
mkdir -p "$TMPDIR" "$PWD/build/MT/source"
src="$PWD/build/MT/source"
out="$PWD/build/MT/output"
stamp="$src/.verified-sha"
if ! cmp -s "$stamp" Vendor/Translation/SHA256SUMS; then
    shasum -a 256 -c Vendor/Translation/SHA256SUMS
    unpack() {
        mkdir -p "$2"
        tar -xzf "Vendor/Translation/$1.tar.gz" --strip-components 1 -C "$2"
    }
    unpack CTranslate2 "$src/ctranslate2"
    unpack spdlog "$src/ctranslate2/third_party/spdlog"
    unpack ruy "$src/ctranslate2/third_party/ruy"
    unpack cpuinfo "$src/ctranslate2/third_party/ruy/third_party/cpuinfo"
    unpack sentencepiece "$src/sentencepiece"
    cp Vendor/Translation/SHA256SUMS "$stamp"
fi
cmake -S Source/TranslationNative -B "$out" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=14.2 \
    -DCMAKE_OSX_SYSROOT="$(xcrun --sdk macosx --show-sdk-path)" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
    -DCMAKE_C_COMPILER="$(xcrun --find clang)" -DCMAKE_CXX_COMPILER="$(xcrun --find clang++)" \
    -DAUTOSUB_CTRANSLATE2="$src/ctranslate2" -DAUTOSUB_SENTENCEPIECE="$src/sentencepiece"
cmake --build "$out" --target AutoSubMT --parallel 2
