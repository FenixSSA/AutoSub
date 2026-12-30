#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="$PWD/build/tmp"
cache="$PWD/build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$cache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
xcrun --sdk macosx swiftc -Onone -j 2 -swift-version 5 -target arm64-apple-macos14.2 -sdk "$sdk" \
    -module-cache-path "$cache" -I Source/Native -I Source/SpeakerNative -I Source/TranslationNative \
    -Xcc -I -Xcc "$PWD/Vendor/TinyASR/include" \
    Source/ModelStore.swift Source/Recognizer.swift Source/Capture.swift Source/SpeakerAnalysis.swift Source/CaptionPages.swift Source/LanguageDetection.swift Source/SpeechPacing.swift \
    Source/CaptionStyle.swift Source/Preferences.swift Source/Overlay.swift Source/HotKey.swift \
    Source/TranslationProvider.swift Source/TranslationSegments.swift Tests/CaptionProof.swift Tests/GlassProof.swift \
    build/AudioIO.o build/AutoSubSpeaker.o build/Rust/release/libtinyasr.a -lz -L build/MT/output -lAutoSubMT \
    -Xlinker -rpath -Xlinker "$PWD/build/MT/output" -o build/CaptionProof
build/CaptionProof "$PWD/build/CaptionProof.png" "$@"
