#!/bin/bash
# Keep project generation reproducible without requiring a global installation.
set -euo pipefail
cd "$(dirname "$0")/.."
version=4.220.3
checksum=bf1adb132994eda30f947b8e57c7cdf339c4a0e6672e204cadb7eb823912101a
directory="build/tuist/$version"

if [[ ! -x "$directory/tuist" ]]; then
    mkdir -p build/tuist
    stage=$(mktemp -d build/tuist/download.XXXXXXXX)
    trap 'rm -rf "$stage"' EXIT
    curl -fLsS --retry 3 "https://github.com/tuist/tuist/releases/download/$version/tuist.zip" -o "$stage/tuist.zip"
    echo "$checksum  $stage/tuist.zip" | shasum -a 256 --check
    ditto -x -k "$stage/tuist.zip" "$stage/bin"
    mv "$stage/bin" "$directory"
    rm -rf "$stage"
    trap - EXIT
fi

exec "$directory/tuist" "$@"
