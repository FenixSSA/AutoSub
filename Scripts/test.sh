#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="$PWD/build/tmp"
cache="$PWD/build/ModuleCache"
export CLANG_MODULE_CACHE_PATH="$cache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
fixture=build/fixtures
cp Resources/TranslationModels.json build/TranslationModels.json
for file in en-ru-uk.tzf silero_vad.onnx; do
    gzip -dc "$fixture/$file.gz" > "$fixture/$file"
done
xcrun --sdk macosx swiftc -O -j 2 -swift-version 5 -target arm64-apple-macos14.2 -sdk "$sdk" \
    -module-cache-path "$cache" -I Source/Native -I Source/TranslationNative -I Source/SpeakerNative -Xcc -I -Xcc "$PWD/Vendor/TinyASR/include" \
    Source/ModelStore.swift Source/Recognizer.swift Source/Capture.swift Source/SpeakerAnalysis.swift Source/CaptionPages.swift Source/LanguageDetection.swift Source/SpeechPacing.swift Source/Preferences.swift Source/CaptionStyle.swift Source/HotKey.swift Source/TranslatedCaptions.swift Source/TranslationSegments.swift Source/TranslationProvider.swift Tests/Verification.swift \
    build/AudioIO.o build/AutoSubSpeaker.o build/Rust/release/libtinyasr.a -lz -L build/MT/output -lAutoSubMT -Xlinker -rpath -Xlinker "$PWD/build/MT/output" -o build/VerifyAutoSub
build/VerifyAutoSub "$fixture" Resources/Models.json "$@"
