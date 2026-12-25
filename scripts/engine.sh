#!/bin/bash
# Tuist runs this during generation and when an engine input changes in Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
export MACOSX_DEPLOYMENT_TARGET=26.0 IPHONEOS_DEPLOYMENT_TARGET=26.0
mkdir -p build
stage=$(mktemp -d build/engine.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT

# Device arm64 and Simulator arm64 are different platforms. Xcode selects
# the correct library and its module map from the resulting XCFramework.
slices=()
build_slice() {
    local sdk="$1" target="$2"
    local lib="$stage/$sdk/libZirconiaEngine.a"
    mkdir -p "$stage/$sdk"
    SDKROOT="$(xcrun --sdk "$sdk" --show-sdk-path)" cargo build --locked --release --lib \
        --package zirconia --target-dir target --target "$target"
    cp "target/$target/release/libzirconia.a" "$lib"
    slices+=(-library "$lib" -headers crates/zirconia-engine/include)
}

case "$(uname -m)" in
    arm64) mac=aarch64-apple-darwin; simulator=aarch64-apple-ios-sim ;;
    x86_64) mac=x86_64-apple-darwin; simulator=x86_64-apple-ios ;;
    *) echo "Unsupported Mac architecture" >&2; exit 1 ;;
esac

build_slice macosx "$mac"
build_slice iphoneos aarch64-apple-ios
build_slice iphonesimulator "$simulator"
xcodebuild -create-xcframework "${slices[@]}" -output "$stage/ZirconiaEngine.xcframework"
rsync -a --delete "$stage/ZirconiaEngine.xcframework/" build/ZirconiaEngine.xcframework/
