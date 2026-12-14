#!/usr/bin/env bash
# Run both renderers on one display with the same x86-64 baseline for raylib.
# A native CPU build can contract multiply/adds in the C geometry functions.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tmp/parity
out=.tmp/parity
zig build run -Dparity-smoke=true -Drust=false -Dcpu=baseline "$@" > "$out/reference.log" 2>&1 || {
    tail -50 "$out/reference.log" >&2
    exit 1
}
cargo run --locked --no-default-features --features standalone --bin zigscene-rs -- --parity-smoke > "$out/standalone.log" 2>&1 || {
    tail -50 "$out/standalone.log" >&2
    exit 1
}
for name in reference standalone; do
    grep '^PARITY ' "$out/$name.log" > "$out/$name.frames"
    test "$(wc -l < "$out/$name.frames")" -eq 84
done
diff -u "$out/reference.frames" "$out/standalone.frames"
echo "All 84 standalone scene frames matched the Zig reference."
