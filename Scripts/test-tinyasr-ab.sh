#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "$#" -ne 2 ]; then
    echo "Usage: bash Scripts/test-tinyasr-ab.sh <label> <path to libtinyasr.a>" >&2
    exit 2
fi
label="$1"
case "$label" in
    ''|*[!a-zA-Z0-9_-]*) echo "Invalid run label" >&2; exit 2 ;;
esac
library="$2"
run="$PWD/build/tinyasr-ab"
output="$run/$label"
mkdir -p "$output" "$run/tmp" "$run/ModuleCache"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export TMPDIR="$run/tmp"
export CLANG_MODULE_CACHE_PATH="$run/ModuleCache"
sdk="$(xcrun --sdk macosx --show-sdk-path)"

xcrun --sdk macosx clang -std=c17 -O2 -arch arm64 -isysroot "$sdk" -mmacosx-version-min=14.2 \
    -I Vendor/TinyASR/include -c Source/Native/AudioIO.c -o "$output/AudioIO.o"
xcrun --sdk macosx swiftc -O -j 2 -swift-version 5 -target arm64-apple-macos14.2 -sdk "$sdk" \
    -module-cache-path "$CLANG_MODULE_CACHE_PATH" -I Source/Native -Xcc -I -Xcc "$PWD/Vendor/TinyASR/include" \
    Source/ModelStore.swift Source/Recognizer.swift Tests/TinyASRAB.swift "$output/AudioIO.o" "$library" -lz \
    -o "$output/TinyASRAB"
shasum -a 256 "$library" "$output/TinyASRAB" "$run/fixtures/manifest.json" > "$output/SHA256SUMS"
"$output/TinyASRAB" "$run/fixtures" "$PWD/build/fixtures" > "$output/results.jsonl"
printf '%s\n' "$output/results.jsonl"
