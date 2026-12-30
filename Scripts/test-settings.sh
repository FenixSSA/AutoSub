#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export TMPDIR="$PWD/build/tmp"
export CLANG_MODULE_CACHE_PATH="$PWD/build/ModuleCache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
out="$PWD/build/SettingsTest"
mkdir -p "$out" "$TMPDIR"
cp Resources/{Models,TranslationModels,Voices}.json "$out/"
cp -R Resources/{ru,en}.lproj "$out/"
xcrun --sdk macosx swiftc -DSETTINGS_TEST -Onone -j 2 -swift-version 5 -target arm64-apple-macos14.2 -sdk "$sdk" \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" -I Source/Native -I Source/TranslationNative -I Source/SpeakerNative \
    -Xcc -I -Xcc "$PWD/Vendor/TinyASR/include" Source/*.swift Tests/SettingsProof.swift Tests/VoiceProof.swift \
    build/AudioIO.o build/AutoSubSpeaker.o build/Rust/release/libtinyasr.a -lz -L build/MT/output -lAutoSubMT \
    -Xlinker -rpath -Xlinker "$PWD/build/MT/output" -o "$out/VerifySettings"
"$out/VerifySettings" "$out" -AppleLanguages "(${1:-ru})" "${2:-}"
"$out/VerifySettings" "$out" -AppleLanguages "(${1:-ru})" --restore
