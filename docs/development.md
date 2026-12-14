# Development

[Project home](../README.md) · [All docs](README.md) ·
[Architecture](../ARCHITECTURE.md) · [Lua scenes](scripting.md)

Use **Zig 0.17.1** and **stable Rust** with Cargo. Run the commands below from the repository root.

**On this page:** [Setup](#setup) · [Native builds](#native-builds) ·
[Tests](#tests) · [Web build](#web-build) · [Release builds](#release-builds) ·
[Diagnostics](#profiling-and-diagnostics) · [Code changes](#where-to-change-the-code)

## Setup

Clone the repository and check your Zig version:

```sh
git clone -b experimental/rust https://github.com/ngynkvn/zigscene
cd zigscene
zig version # should print 0.17.1
rustup default stable
```

The build fetches its pinned dependencies; no separate Lua interpreter is needed.
See [build.zig.zon](../build.zig.zon) for dependencies and
[build.zig](../build.zig) for build options.

### Linux dependencies

On Ubuntu, the CI build installs these development packages:

```sh
sudo apt install -y \
  libasound2-dev libx11-dev libxrandr-dev libxi-dev \
  libgl1-mesa-dev libglu1-mesa-dev libxcursor-dev libxinerama-dev \
  libwayland-dev libxkbcommon-dev
```

The native development build selects X11. The release build step uses raylib's
default backend configuration, which also needs Wayland development tools.
See [CI](../.github/workflows/test.yml) for the current build environment.

## Standalone Rust desktop

`rust/native/` implements the desktop app, graph, renderer, audio transport,
Lua host and editor. The `standalone` feature builds raylib, Lua, the scene
sandbox, file chooser and audio backends with the system C compiler.
`dev/native-deps.sh` needs Bash, curl, tar and shasum. Repeat it after a
`cargo clean`. The reference comparison also needs Zig 0.17.1.

```sh
dev/native-deps.sh
cargo test --locked --no-default-features --features standalone
cargo test --locked --no-default-features --features standalone --lib -- --ignored # playback device
cargo run --locked --no-default-features --features standalone --bin zigscene-rs -- song.wav
xvfb-run -a dev/standalone-parity.sh
```

To build the Windows archive on Ubuntu install `gcc-mingw-w64-x86-64` and `zip`.

```sh
rustup target add x86_64-pc-windows-gnu
cargo build --locked --release --no-default-features --features standalone --target x86_64-pc-windows-gnu --bin zigscene-rs
dev/package-windows.sh target/x86_64-pc-windows-gnu/release/zigscene-rs.exe .tmp/windows-rust
(cd .tmp/windows-rust && zip -r ../zigscene-rust-windows-x64.zip .)
```

The standalone check compares 84 final scene texture hashes on one Linux
display. It uses baseline x86-64 C code generation and rounds synthesized
samples to f32 after evaluating the sine in f64. Compiler-specific rounding
in the signal generator or raylib geometry can otherwise change edge pixels.
This check excludes the editor, physical audio devices and browser. The
standalone editor is experimental and the browser still uses the Zig host.

## Engine comparison

Use `cargo run --release` for the Rust desktop entry point on Linux. It calls
`zig build rust-host` at build time. The executable uses the same settings and
presets as the stable app. For an isolated run set `XDG_CONFIG_HOME` to an
absolute temporary directory on Linux.

Use `zig build run` for the cross-platform launcher. It compiles the engine
as an allocation-free Rust static library and links it with the Zig application.
Add `-Drust=false` to run the Zig reference without Cargo. The Rust port is
incremental. Both launchers share the UI, audio I/O, playback, Lua, settings,
preset storage and raylib rendering, including the same shaders.

```sh
cargo test --locked
xvfb-run -a cargo test --locked --bin zigscene -- --ignored  # Linux desktop
zig build check
dev/parity.sh                   # or xvfb-run -a dev/parity.sh on Linux
zig build run -Dui-smoke=true
zig build run -Dpet-smoke=true
```

The test suite compares raw analyzer outputs, signal histories and evaluation
order. The parity script renders fixed audio and time steps in every starter
patch, visual generator and bundled Lua example. It compares dimensions and
RGBA hashes from the final scene textures on the same GPU. Logs are under
`.tmp/parity/`. Cursor, editor chrome and wall-clock diagnostics are outside
that comparison. The UI checks cover interaction and playback separately.

Install the extra Rust targets for the builds you use.

```sh
rustup target add x86_64-pc-windows-gnu  # Windows or zig build release-build
rustup target add aarch64-apple-darwin   # Apple silicon from an Intel Mac
rustup target add wasm32-unknown-emscripten  # browser
```

## Native builds

| Command | Result |
| --- | --- |
| `zig build` | Debug application in `zig-out/bin` |
| `zig build run` | Build and launch |
| `zig build run -- song.wav` | Launch with a track |
| `zig build run -- --scene=src/scripting/examples/orbit.lua song.wav` | Launch with a Lua scene and track |
| `zig build -Doptimize=safe` | Optimized application with safety checks |
| `zig build run -Doptimize=fast` | Build and run optimized for speed |
| `zig build check` | Compile the native app and run both test roots |

Debug builds retain application checks while compiling raylib and Lua with
`safe` optimization. To debug raylib without that optimization, use
`zig build -Draylib-optimize=debug`.

### Isolate preferences for manual checks

The native app saves settings on exit. On Linux, use a scratch config directory
so test runs do not overwrite your usual settings. This example also mutes output:

```sh
mkdir -p /tmp/zigscene-check/zigscene
printf 'audio.volume=0\n' > /tmp/zigscene-check/zigscene/settings.conf
XDG_CONFIG_HOME=/tmp/zigscene-check zig build run -- song.wav
```

On other platforms, use a test account or back up the
[settings file](usage.md#saved-settings) before a manual run.

## Tests

Run these checks before recording a change:

```sh
zig fmt --check src
zig build test --summary all
zig build
zig build release-build
```

There are two test roots:

| Root | Coverage |
| --- | --- |
| [`src/main.zig`](../src/main.zig) | Raylib-linked audio/preview, capture selection, UI geometry, viewport, preferences, and Lua integration |
| [`src/audio_test.zig`](../src/audio_test.zig) | Queue ordering, CLI, motion, geometry, FFT, beat detection, and frame analysis without raylib |

**Register tests explicitly.** Add a file to a root's `test` block when adding
its tests; an ordinary transitive import does not ensure they run. The headless
suite does not open a window or audio device. Raylib file-decoding tests disable
its stdout trace logging because Zig uses stdout for its test-runner protocol.

For visual or input changes, also run the app and check the affected controls,
window sizes, and built-in/Lua scenes. CPU tests cannot verify GPU output. For a repeatable rendering pass, run
`zig build run -Dui-smoke=true`. It renders all editor tabs at representative window
sizes and UI scales into `.tmp/ui-review` without reading or writing preferences.
It also checks opaque startup, the topmost default, file/Space playback, keyboard focus, starter-look
switching, and undo through raylib input events. The performance check also verifies the full-size
viewport, cue loading and rollback, black output pixels, playback continuity, and return to the editor.
It also captures the live input meter with synthetic PCM. Inspect the images for clipping
or rendering problems, including the built-in and Lua 3D scenes.
`zig build run -Dpet-smoke=true` checks desktop-pet transitions with raylib input
events: right-click control resets, opening without an accidental reset, text
editing cleanup, render-texture resizing, session overrides, and hard reset.
It captures `.tmp/pet-check` screenshots without reading or saving preferences.

CI runs Linux tests, native and Windows release builds, a macOS release build,
and a web build with bundle validation and a Chromium smoke check. See the
[test workflow](../.github/workflows/test.yml).

## Web build

On pushes to `main`, [CI](../.github/workflows/test.yml) publishes the web
bundle to [GitHub Pages](https://ngynkvn.github.io/zigscene/) after validation
and both Chromium smoke checks pass. The deploy job copies the tested
`index.html`, `index.js` and `index.wasm` into the root of the existing
`wasm` branch. It waits for Pages to publish that commit and requests a build
if one does not start automatically. Keep Pages configured to serve the root of
the `wasm` branch.

To redeploy, run **Zig Build and Test** from the Actions tab on `main`.
Older revisions and other branches cannot publish.

Install and activate the [Emscripten SDK](https://emscripten.org/docs/getting_started/downloads.html).
The repository's CI uses Emscripten `6.0.5`. With `EMSDK` set:

```sh
zig build web -Dtarget=wasm32-emscripten -Doptimize=safe

# Build and serve locally with emrun
zig build web-run -Dtarget=wasm32-emscripten -Doptimize=safe
```

Use `-Demscripten-dir=/path/to/emscripten` to specify the directory containing
`emcc` explicitly. The deployable bundle is written to `zig-out/web`. Serve the
bundle over HTTP.

After building, check browser startup, preset save/replace/duplicate,
settings reset, the file chooser, dropped audio, and recovery from a rejected post shader:

```sh
npm ci --prefix tests/web
tests/web/node_modules/.bin/playwright install chromium
npm test --prefix tests/web
```

The check serves the bundle locally, mutes its audio, and writes screenshots and
console logs to `.tmp/web-check`. Set `CHROMIUM_PATH` to use an installed Chromium
browser. Screenshots support visual review; the automated assertions check
continued rendering, shader availability/fallback, audio loading, and runtime errors.

The browser target is experimental. It supports dropped audio files, but Lua
scenes, native live capture, native window management, and saved preferences are
unavailable. Playback refills and preview generation run on the browser thread.
Keep native thread/file paths guarded for Emscripten.
Use `core/memory.zig` for allocations shared with browser code: Emscripten's
allocator refreshes JavaScript heap views when memory grows. Zig's direct
WebAssembly page allocator bypasses those updates and breaks audio/file I/O.

## Release builds

`zig build release-build` builds binaries with `safe` optimization for the host and
x86_64 Windows, under target-specific directories in `zig-out`. Additional Linux
cross-targets are currently disabled because of the raylib display dependencies;
the release workflow builds Linux natively.

Publishing a GitHub release triggers the [release workflow](../.github/workflows/release.yml).
It builds macOS Apple Silicon (`aarch64-macos.15.0`, cross-compiled with the
native Xcode SDK on `macos-15-intel` to avoid GitHub's hosted macOS arm64 runner
capacity issues), Linux x86_64 (on `ubuntu-24.04`), Windows x86_64, and the web
bundle, packages Unix binaries as `.tar.gz` (retaining executable permissions)
and Windows/web bundles as `.zip`, and uploads all four archives in a single
publish step once every build succeeds. The workflow can also be triggered
manually with `workflow_dispatch` to dry-run all four builds, or with an
optional `tag` input to upload assets to an existing release.

## Profiling and diagnostics

Press **D** or click the FPS counter to see CPU timings for audio/update, scene
drawing, UI, and presentation/wait. Lua update and command generation are part of
audio/update; executing Lua drawing commands is part of scene drawing.
Presentation/wait includes frame-cap sleep, so it is not GPU-only timing.

Use a consistent optimization mode, track, source/device rate, and window size
when comparing runs. Measure memory and timing rather than extrapolating from
track duration. On Linux, `/proc/self/status` exposes peak resident memory as
`VmHWM`; its reported file length is zero, so read its contents rather than
allocating from the file length.

### Comparing computation and editor drawing

Use the same machine, Zig version, CPU target and build mode for both revisions.
Run one process at a time, repeat in reverse order and compare medians. Keep
the display resolution, scaling, graphics driver and swap settings fixed. Record
the commit and compiler versions with the results.

```sh
zig build bench-compute -Doptimize=fast -Dcpu=baseline
zig build run -Dui-bench=true -Doptimize=safe -Dcpu=baseline
```

The first command builds a headless executable. It calls the same
`audio/analysis.zig` API as the live processor with explicit settings and a
seeded sequence of 16 stereo blocks. No callback, capture queue, window,
renderer, Lua script or file I/O runs in the timed section. Each case starts
from fresh state for one warmup and nine timed trials. Compare the printed
checksums before comparing median nanoseconds per operation. They summarize
the last output of each trial. Use the unit tests for full correctness checks.

| Case | One operation |
| --- | --- |
| `single` | Analyze 1,024 stereo frames including smoothing, beat detection, FFT and bands |
| `catch_up` | Analyze four consecutive blocks with one FFT on the newest block |
| `signals` | Advance one motion envelope and signal bus with history at a fixed 60 Hz step |
| `order` | Compute one topological order, rotating through the starter patches |

The second command opens an uncapped window with default settings. Leave
the pointer and keyboard idle. The studio and Layers cases each prepare the
scene for three frames, then draw the editor over a cleared background with
cached previews. Scene rendering, playback and audio analysis stay outside
the timing loop. After 60 warmup draws, 240 draws provide the mean submission
time (`submit_ms`, including the batch flush), total mean and nearest-rank p95
frame times. Total time includes swapping and event polling. Driver stalls
can affect either measurement. These figures describe the default editor,
including its layout and drawing work, with no active user interaction.

On this branch the compute command uses the release Rust library through
the production adapter. Add `-Drust=false` to run the Zig reference in the
same checkout. Both desktop variants use the same Rust DSP. Graph ordering
here includes the Zig host's preparation of the edges. The standalone editor
has its own graph representation.

The Zig UI command exercises the hybrid editor. After the standalone setup
above, run the matching Rust editor probe with

```sh
cargo run --release --locked --no-default-features --features standalone --bin zigscene-rs -- --bench-ui
```

Both probes use the real editor drawing code. Layouts and widgets differ.
Use scene parity checks separately to validate visualization output.

### Full scene benchmark

Use `zig build run -Dscene-bench=true -Doptimize=safe` to measure the
built-in scene with synthetic PCM and no audible output or preference changes.
It reports mean, p95, and p99 frame times with the panel open and hidden, comparing
one upload buffer against the native renderer's twelve buffers in alternating
order. Run without `-Doptimize` to check a Debug build. These measurements include
presentation and depend on the display, GPU, and other running apps; they do not
measure audio-to-display latency.

On the development Mac at 1024 × 768, two alternating ReleaseSafe measurements
with the Shape panel open averaged 3.29–3.32 ms with one upload buffer and
1.76–1.77 ms with the native configuration. The p95 decreased from 6.27–6.37 ms
to 4.27–4.32 ms. Both cases used the same color caching, scene geometry, and
synthetic audio; this isolates the upload-buffer change rather than estimating
performance on other machines.

The [audio experiment](audio-experiment.md) includes an offline frame-analysis
benchmark command and its original measurements. Those results describe that
analysis pass, not overall application performance.

## Where to change the code

Start with the [module map](../ARCHITECTURE.md#module-map). The architecture guide
also describes [frame flow](../ARCHITECTURE.md#frame-flow),
[audio workers](../ARCHITECTURE.md#audio-and-the-seek-waveform),
[Lua ownership](../ARCHITECTURE.md#lua-boundary), and
[adding settings or drawing primitives](../ARCHITECTURE.md#extending-the-interface).

Use the [Lua guide](scripting.md) when a change only needs a new scene rather than
an application change.

For network changes, exercise both edit and playback paths with the UI smoke executable. Check that moving or rewiring nodes leaves transport usable, that Display previews the chosen texture, and that the graph is hidden during presentation. Operator definitions and port validation live in `src/graph/Graph.zig`, render dispatch lives in `Eval.zig`, and network gestures live in `src/gui/NodeCanvas.zig`.
