#!/bin/bash
# Optional sample codecs for the native integration test. Neither tool is
# invoked by Zirconia. Leave existing files in the build directory alone.
set -eu
directory=$1
mkdir -p "$directory"
if command -v ffmpeg >/dev/null 2>&1; then
    sample_audio() {
        if [[ ! -f "$directory/clip.$1" ]]; then
            ffmpeg -nostdin -v error -f lavfi -i anullsrc=r=44100:cl=mono -t 50 "$directory/clip.$1"
        fi
    }
    sample_audio m4a
    sample_audio mp3
    for type in mp4 mov; do
        if [[ ! -f "$directory/film.$type" ]]; then
            ffmpeg -nostdin -v error -f lavfi -i testsrc2=size=320x180:rate=8 -t 4 -c:v h264 -pix_fmt yuv420p "$directory/film.$type"
        fi
    done
fi
if command -v cwebp >/dev/null 2>&1 && [[ ! -f "$directory/image.webp" ]]; then
    cwebp -quiet build/Zirconia.iconset/icon_128x128.png -o "$directory/image.webp"
fi
if [[ ! -f "$directory/document.docx" ]]; then
    printf 'Zirconia document preview\n' | textutil -stdin -format txt -convert docx -output "$directory/document.docx"
fi
