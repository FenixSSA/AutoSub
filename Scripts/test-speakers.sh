#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="$PWD/build/tmp"
cache="$PWD/build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$cache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcrun --sdk macosx swiftc -O -j 2 -swift-version 5 -target arm64-apple-macos14.2 -sdk "$sdk" \
    -module-cache-path "$cache" -I Source/Native -I Source/SpeakerNative \
    -Xcc -I -Xcc "$PWD/Vendor/TinyASR/include" \
    Source/SpeakerAnalysis.swift Source/Recognizer.swift Source/ModelStore.swift Source/CaptionPages.swift Source/SpeechPacing.swift Tests/VoiceVerification.swift Tests/SpeakerReplay.swift \
    build/AudioIO.o build/AutoSubSpeaker.o build/Rust/release/libtinyasr.a -lz -o build/VerifySpeakers
build/VerifySpeakers "$PWD/build/fixtures/speakers" "$PWD/build/AutoSub.app/Contents/Frameworks/libsherpa-onnx-c-api.dylib" "$@"
