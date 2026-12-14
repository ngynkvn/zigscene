#!/usr/bin/env bash
# Stage a portable folder for a local zip or actions/upload-artifact.
set -euo pipefail
cd "$(dirname "$0")/.."
exe=${1:?expected path to an x64 executable}
folder=${2:?expected destination folder}
mkdir -p "$folder/examples"
cp "$exe" LICENSE src/gui/assets/OFL.txt "$folder/"
cp src/scripting/examples/*.lua "$folder/examples/"
cp target/native-deps/raylib-30fa673/LICENSE "$folder/raylib-license.txt"
sed -n '/^\* Copyright (C)/,/^\*\*\*/p' target/native-deps/lua-5.4.9/src/lua.h > "$folder/lua-license.txt"
test -s "$folder/lua-license.txt"
cat > "$folder/Start here.txt" <<END
Zigscene for Windows x64  |  experimental/rust

Extract the folder and open $(basename "$exe"). Drop an MP3, WAV, OGG or
FLAC file on the window to start. Drag examples/orbit.lua into the editor
to switch scenes while the track plays. The Lua examples are editable.

N toggles the network. Use + FX to insert an effect. Press 2 for Looks,
Ctrl+S to save a look, and F11 to present. Escape returns to the editor.
Press 3 for audio inputs and playback devices.

This experimental build is unsigned. Both builds use the same settings
and presets in %APPDATA%\zigscene. Close one before running the other.
END
