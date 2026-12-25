#!/bin/bash
# Run from both Tuist generation and Xcode's aggregate build target.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"
export MACOSX_DEPLOYMENT_TARGET=26.0
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
cargo build --locked --release --lib --package zirconia --target-dir target
mkdir -p build
stage=$(mktemp -d build/engine.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
# Match the Clang module name while preserving the crate's public name.
cp target/release/libzirconia.a "$stage/libZirconiaEngine.a"
xcodebuild -create-xcframework -library "$stage/libZirconiaEngine.a" \
    -headers crates/zirconia-engine/include -output "$stage/ZirconiaEngine.xcframework"
rsync -a --delete "$stage/ZirconiaEngine.xcframework/" build/ZirconiaEngine.xcframework/
