#!/usr/bin/env bash
# Fetch the same raylib revision and Lua version as the reference app.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p target/native-deps
cd target/native-deps
stage=$(mktemp -d ./sources.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
fetch() {
    local name=$1 url=$2 digest=$3
    if [[ -f "$name/.verified" && $(cat "$name/.verified") == "$digest" ]]; then return; fi
    curl --fail --location --retry 3 "$url" -o "$stage/archive"
    echo "$digest  $stage/archive" | shasum -a 256 -c -
    mkdir "$stage/$name"
    tar xzf "$stage/archive" --strip-components=1 -C "$stage/$name"
    echo "$digest" > "$stage/$name/.verified"
    mv "$stage/$name" "$name"
}
fetch raylib-30fa673 https://codeload.github.com/raysan5/raylib/tar.gz/30fa673ef2fa137588cf8b5732c65d76d86c1570 85ed1ae83384227bd4a4c90b7c17730003265b72831ed996b0ff3b15ee10581a
fetch lua-5.4.9 https://www.lua.org/ftp/lua-5.4.9.tar.gz 2335b6c582a52654f94612bf10d2f4672805d05329aa6568b1d8cd9e5c6fb8e6
