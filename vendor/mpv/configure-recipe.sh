#!/usr/bin/env bash
set -euo pipefail

overlay=$1
recipe=$2
luajit_ref=$3
[[ "$luajit_ref" =~ ^[a-f0-9]{40}$ ]]
here=$(cd "$(dirname "$0")" && pwd)

cp "$overlay/ffmpeg.cmake" "$overlay/mpv.cmake" "$recipe/packages/"
cp "$here/luajit.cmake" "$recipe/packages/luajit.cmake"
test "$(grep -c '^    mpv$' "$recipe/packages/CMakeLists.txt")" = 1
test "$(grep -c -- '-Dlua=disabled' "$recipe/packages/mpv.cmake")" = 1
test "$(grep -c 'LTO_JOB=1 PDB=1 ' "$recipe/packages/mpv.cmake")" = 1
sed -i '/^    mpv$/i\    luajit' "$recipe/packages/CMakeLists.txt"
sed -i '/^    DEPENDS$/a\        luajit' "$recipe/packages/mpv.cmake"
sed -i 's/-Dlua=disabled/-Dlua=luajit/' "$recipe/packages/mpv.cmake"
sed -i -e 's/LTO_JOB=1 PDB=1 /LTO_JOB=1 PDB=0 /' \
    -e '/\${mpv_copy_debug}/d' -e '/^    COMMAND .*\/mpv-debug/d' "$recipe/packages/mpv.cmake"
sed -i "s/@LUAJIT_REF@/$luajit_ref/g" "$recipe/packages/luajit.cmake"
printf '\nluajit %s\n' "$luajit_ref" >> "$overlay/sources.lock"
