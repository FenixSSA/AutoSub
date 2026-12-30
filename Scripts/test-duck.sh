#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR="$PWD/build/tmp" CLANG_MODULE_CACHE_PATH="$PWD/build/ModuleCache"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
ulimit -c 0
mkdir -p "$TMPDIR" build/Voice
exe=build/Voice/DuckProbe
if [[ ! -x "$exe" || Tests/DuckProbe.mm -nt "$exe" || build/AudioIO.o -nt "$exe" || "$0" -nt "$exe" ]]; then
    cat >build/Voice/probe-info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>pro.autosub.test.StereoProbe</string>
<key>CFBundleName</key><string>AutoSub Stereo Test</string>
<key>NSAudioCaptureUsageDescription</key><string>Только для проверки приглушения на синтетическом звуке собственного тестового плеера AutoSub.</string>
</dict></plist>
PLIST
    xcrun --sdk macosx clang++ -O2 -std=c++17 -fobjc-arc -target arm64-apple-macos14.2 \
        -I Source/Native -I Vendor/TinyASR/include Tests/DuckProbe.mm build/AudioIO.o \
        -Wl,-sectcreate,__TEXT,__info_plist,build/Voice/probe-info.plist \
        -framework Foundation -framework CoreAudio -framework AVFoundation -lz -o "$exe"
    codesign --force --sign - --identifier pro.autosub.test.StereoProbe "$exe"
fi
if [[ "${1:-}" != "--build" ]]; then "$exe" "${1:---preflight}"; fi
