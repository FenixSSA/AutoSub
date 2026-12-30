#!/bin/bash
# Resolve the official Sherpa archive locally or download the exact pinned release.
# Print only the verified, absolute archive path to stdout for the build script.
set -euo pipefail
cd "$(dirname "$0")/.."
asset='sherpa-onnx-v2.0.1-arm64.tar.bz2'
url='https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.1/sherpa-onnx-v2.0.1-osx-arm64-shared-no-tts-lib.tar.bz2'
read -r expected manifest_asset < Vendor/Speaker/SHA256SUMS
if [[ "$manifest_asset" != "$asset" || ! "$expected" =~ ^[0-9a-f]{64}$ ]]; then
    printf 'Invalid Sherpa-ONNX checksum manifest\n' >&2
    exit 1
fi
legacy="$PWD/Vendor/Speaker/$asset"
cache="$PWD/build/Speaker/downloads"
pinned="$cache/$asset"
verify() {
    local digest
    digest=$(shasum -a 256 "$1")
    digest=${digest%% *}
    if [[ "$digest" != "$expected" ]]; then
        printf 'Sherpa-ONNX checksum mismatch: %s\n' "$1" >&2
        return 1
    fi
}
# Keep compatible with existing local workspaces without copying their archive.
if [[ -f "$legacy" ]]; then
    verify "$legacy"
    printf '%s\n' "$legacy"
    exit 0
fi
if [[ -f "$pinned" ]]; then
    verify "$pinned"
    printf '%s\n' "$pinned"
    exit 0
fi
mkdir -p "$cache"
temporary=$(mktemp "$cache/.download.XXXXXX")
trap 'rm -f "$temporary"' EXIT
printf 'Downloading pinned Sherpa-ONNX v2.0.1 release asset...\n' >&2
curl --fail --location --proto '=https' --proto-redir '=https' --retry 2 --output "$temporary" "$url"
verify "$temporary"
mv -f "$temporary" "$pinned"
printf '%s\n' "$pinned"
