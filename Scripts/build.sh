#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="$PWD/build/tmp"
export CARGO_HOME="$PWD/build/CargoHome"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/build/Rust}"
export MACOSX_DEPLOYMENT_TARGET=14.2
cache="$PWD/build/ModuleCache"
mkdir -p "$TMPDIR" "$cache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
app="${AUTOSUB_APP_PATH:-$PWD/build/AutoSub.app}"
export CLANG_MODULE_CACHE_PATH="$cache"
if [ ! -f build/MT/output/libAutoSubMT.dylib ] || [ Source/TranslationNative/AutoSubMT.cpp -nt build/MT/output/libAutoSubMT.dylib ] || [ Source/TranslationNative/CMakeLists.txt -nt build/MT/output/libAutoSubMT.dylib ]; then
    Scripts/build-mt.sh
fi
cargo +1.95.0 build --offline --locked --manifest-path Vendor/TinyASR/Cargo.toml --release --features c-api --jobs 2
xcrun --sdk macosx clang -std=c17 -O2 -arch arm64 -isysroot "$sdk" -mmacosx-version-min=14.2 \
    -I Vendor/TinyASR/include -c Source/Native/AudioIO.c -o build/AudioIO.o
if [ ! -f build/Speaker/lib/libsherpa-onnx-c-api.dylib ]; then
    mkdir -p build/Speaker
    archive=$(bash Scripts/prepare-speaker.sh)
    tar -xjf "$archive" --strip-components 1 -C build/Speaker
fi
xcrun --sdk macosx clang -std=c17 -O2 -arch arm64 -isysroot "$sdk" -mmacosx-version-min=14.2 \
    -I Vendor/Speaker -c Source/SpeakerNative/AutoSubSpeaker.c -o build/AutoSubSpeaker.o
xcrun --sdk macosx swiftc -O -j 2 -swift-version 5 -target arm64-apple-macos14.2 -sdk "$sdk" \
    -module-cache-path "$cache" -I Source/Native -I Source/TranslationNative -I Source/SpeakerNative -Xcc -I -Xcc "$PWD/Vendor/TinyASR/include" \
    Source/*.swift build/AudioIO.o build/AutoSubSpeaker.o "$CARGO_TARGET_DIR/release/libtinyasr.a" -lz -L build/MT/output -lAutoSubMT \
    -Xlinker -rpath -Xlinker @executable_path/../Frameworks -o build/AutoSubExecutable
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks"
cp Resources/Info.plist "$app/Contents/Info.plist"
for locale in ru en; do
    mkdir -p "$app/Contents/Resources/$locale.lproj"
    cp Resources/"$locale.lproj/"*.strings "$app/Contents/Resources/$locale.lproj/"
done
cp Resources/*.json Resources/*.txt Resources/*.wav Resources/AutoSub.icns "$app/Contents/Resources/"
cp Vendor/TinyASR/LICENSE "$app/Contents/Resources/TinyASR-LICENSE.txt"
cp build/MT/output/libAutoSubMT.dylib build/AutoSubMT.signed.dylib
codesign --force --sign - build/AutoSubMT.signed.dylib
mv -f build/AutoSubMT.signed.dylib "$app/Contents/Frameworks/libAutoSubMT.dylib"
for runtime in libsherpa-onnx-c-api.dylib libonnxruntime.dylib; do
    cp "build/Speaker/lib/$runtime" "build/Speaker-$runtime"
    codesign --force --sign - "build/Speaker-$runtime"
    mv -f "build/Speaker-$runtime" "$app/Contents/Frameworks/$runtime"
done
Scripts/build-voice.sh "$app"
mv -f build/AutoSubExecutable "$app/Contents/MacOS/AutoSub"
codesign --force --sign - --identifier pro.autosub.AutoSub "$app"
codesign --verify --deep --strict "$app"
printf '%s\n' "$app"
