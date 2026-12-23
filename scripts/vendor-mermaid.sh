#!/bin/bash
# Refresh the offline runtime from a pinned upstream archive. This is a
# maintainer command. Building or running Zirconia never invokes npm.
set -euo pipefail
cd "$(dirname "$0")/.."
version=13.0.0
integrity='0Uk8PJOpT+swi1Pl+tuja0rpeBFNpC8KXNQwFqyBvggxR3ywmM6fA4JJDSJCTjFvPHSjlly7dsuedjHZR4GGIQ=='
mkdir -p build Vendor/Mermaid Resources/Licenses
package="build/mermaid-$version.tgz"
if [[ ! -f "$package" ]]; then
    npm pack "mermaid@$version" --ignore-scripts --pack-destination build --silent
fi
if [[ "$(openssl dgst -sha512 -binary "$package" | openssl base64 -A)" != "$integrity" ]]; then
    echo "Unexpected Mermaid archive checksum" >&2
    exit 1
fi
tar -xOf "$package" package/dist/mermaid.min.js | gzip -n -9 > Vendor/Mermaid/mermaid.min.js.gz
{
    echo "Mermaid $version (https://github.com/mermaid-js/mermaid)"
    echo
    tar -xOf "$package" package/LICENSE
    echo
    tar -xOf "$package" package/THIRD_PARTY_NOTICES
} | sed 's/[[:space:]]*$//' > Resources/Licenses/Mermaid.txt
