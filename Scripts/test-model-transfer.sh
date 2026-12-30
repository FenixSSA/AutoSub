#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="$PWD/build/tmp"
cache="$PWD/build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$cache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcrun --sdk macosx swiftc -O -j 2 -swift-version 5 -target arm64-apple-macos14.2 -sdk "$sdk" \
    -module-cache-path "$cache" -I Source/Native -Xcc -I -Xcc "$PWD/Vendor/TinyASR/include" \
    Source/ModelStore.swift Tests/ModelTransfer.swift build/AudioIO.o build/Rust/release/libtinyasr.a \
    -lz -o build/VerifyModelTransfer
build/VerifyModelTransfer build/fixtures/silero_vad.onnx.gz
