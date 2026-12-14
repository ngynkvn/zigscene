#!/usr/bin/env bash
# Run under a single Xvfb server in CI. Both runs must use the same GPU.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .tmp/parity
for rust in false true; do
  out=.tmp/parity/$rust
  zig build run -Dparity-smoke=true -Drust="$rust" "$@" > "$out.log" 2>&1 || {
    tail -50 "$out.log" >&2
    exit 1
  }
  grep '^PARITY ' "$out.log" > "$out.frames"
done
diff -u .tmp/parity/{false,true}.frames
echo "Matched $(wc -l < .tmp/parity/true.frames) rendered frames."
