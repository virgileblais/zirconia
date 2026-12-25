#!/bin/bash
# Xcode launched from Finder can have a different PATH than the terminal.
# Keep the compiler, Cargo and the iOS standard libraries on one toolchain.
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PATH:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin"

if ! command -v rustup >/dev/null; then
    version=1.29.4
    case "$(uname -m)" in
        arm64)
            host=aarch64-apple-darwin
            checksum=217d1f3386b158fa54c14e234bf59b060abfb955d511e2603e94ace0467796f8 ;;
        x86_64)
            host=x86_64-apple-darwin
            checksum=f97e49b1b02ec47930267463c8f1167971e1cef8b664ef98eabb891cdd420d40 ;;
        *) echo "Unsupported Mac architecture" >&2; exit 1 ;;
    esac
    cache="$HOME/Library/Caches/Zirconia/DeveloperTools/$host"
    export RUSTUP_HOME="$cache/toolchains"
    if [[ ! -x "$cache/$version/rustup" ]]; then
        mkdir -p "$cache/$version"
        stage=$(mktemp -d "$cache/bootstrap.XXXXXXXX")
        trap 'rm -rf "$stage"' EXIT
        curl -fLsS --retry 3 "https://static.rust-lang.org/rustup/archive/$version/$host/rustup-init" -o "$stage/rustup-init"
        echo "$checksum  $stage/rustup-init" | shasum -a 256 --check >&2
        chmod +x "$stage/rustup-init"
        CARGO_HOME="$stage/cargo" RUSTUP_INIT_SKIP_PATH_CHECK=yes "$stage/rustup-init" \
            -q -y --no-modify-path --profile minimal --default-toolchain none > "$stage/setup.log" 2>&1 || {
                cat "$stage/setup.log" >&2
                exit 1
            }
        mv "$stage/cargo/bin/rustup" "$cache/$version/rustup"
        rm -rf "$stage"
        trap - EXIT
    fi
    export PATH="$cache/$version:$PATH"
fi

# Read rust-toolchain.toml even when Homebrew's cargo is first on PATH.
if [[ "$(rustup toolchain install --help)" == *--no-update* ]]; then
    rustup -q toolchain install --no-self-update --no-update
else
    # Older rustup releases install missing overrides when queried.
    rustup show active-toolchain >/dev/null
fi
cargo=$(rustup which cargo)
export PATH="$(dirname "$cargo"):$PATH"
if [[ "$(uname -m)" == x86_64 && ! -d "$(dirname "$cargo")/../lib/rustlib/x86_64-apple-ios" ]]; then
    rustup target add x86_64-apple-ios
fi
exec "$cargo" "$@"
