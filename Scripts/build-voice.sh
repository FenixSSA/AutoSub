#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export TMPDIR="$PWD/build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/build/ModuleCache"
base="$PWD/build/Voice"
sourceDir="$base/espeak-ng-1.52.0"
mkdir -p "$base" "$TMPDIR" "$CLANG_MODULE_CACHE_PATH"
(cd Vendor/Voice && shasum -a 256 -c SHA256SUMS)
if [ ! -d "$sourceDir" ]; then
    tar xzf Vendor/Voice/espeak-ng-1.52.0.tar.gz -C "$base"
fi
if [ ! -x "$base/phonetic/src/espeak-ng" ] || [ ! -s "$base/phonetic/espeak-ng-data/ru_dict" ]; then
    cmake -S "$sourceDir" -B "$base/phonetic" -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=14.2 -DUSE_LIBSONIC=OFF -DSONIC_LIB=unused -DSONIC_INC=unused \
        -DUSE_MBROLA=OFF -DUSE_LIBPCAUDIO=OFF -DUSE_ASYNC=OFF -DESPEAK_BUILD_MANPAGES=OFF
    cmake --build "$base/phonetic" -j 2
fi
xcrun clang++ -std=c++17 -O2 -mmacosx-version-min=14.2 -I Vendor/Voice Source/VoiceNative/Render.cpp \
    -Lbuild/Speaker/lib -lonnxruntime -Wl,-rpath,@executable_path/../Frameworks -o "$base/RenderVoice"
if [ "$#" -eq 0 ]; then exit 0; fi
contents="$1/Contents"
target="$contents/Resources/espeak-ng-data"
mkdir -p "$target/lang" "$contents/Helpers"
for pair in "phonetic/src/espeak-ng" RenderVoice; do
    cp "$base/$pair" "$base/voice-code.signed"
    codesign --force --sign - "$base/voice-code.signed"
    mv -f "$base/voice-code.signed" "$contents/Helpers/${pair##*/}"
done
cp "$sourceDir"/COPYING* "$contents/Resources/"
cp Vendor/Voice/*.txt "$contents/Resources/"
cd "$base/phonetic/espeak-ng-data"
cp phondata phonindex phontab intonations {ru,en,de,es,fr,hi,pt,it}_dict "$target/"
for lang in gmw/{en,en-US,de} zle/ru roa/{es,fr,it,pt,pt-BR} inc/hi; do
    mkdir -p "$target/lang/${lang%/*}"
    cp "lang/$lang" "$target/lang/$lang"
done
