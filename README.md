# zigscene

An audio visualizer built with Rust, Zig and raylib. Play an audio file or capture live
audio, patch the music into visual effects, or write a Lua scene.

**Zig 0.17.1** · [Releases](https://github.com/ngynkvn/zigscene/releases) ·
[Documentation](docs/README.md)

## Experimental Rust branch

**Try the standalone Rust editor** on Linux with stable Rust, a C compiler
and the [native dependencies](docs/development.md#linux-dependencies).
The setup script downloads and verifies pinned raylib and Lua sources.
This build runs without Zig.

```sh
dev/native-deps.sh
cargo run --locked --release --no-default-features --features standalone --bin zigscene-rs
```

On Windows, open a successful [branch build](https://github.com/ngynkvn/zigscene/actions/workflows/test.yml?query=branch%3Aexperimental%2Frust)
and download **zigscene-rust-windows-x64**. Extract it and run
`zigscene-rs.exe`. The **zigscene-windows-x64** artifact contains the
comparison editor with the Zig host. Both use the same preset library.
Close one before opening the other.

Press **Ctrl+K** to search actions, use the arrow keys and Enter to choose,
and **Ctrl+S** to save. Drop files to play them, or hold **Shift** while
dropping to append to a queue. Open **Audio / 3** to reorder or remove tracks.

**Run the comparison editor** with stable Rust and Zig 0.17.1.

```sh
cargo run --release -- --scene=src/scripting/examples/orbit.lua song.wav
```

Omit everything after `--release` to open the editor without a track. Cargo builds
the Zig host and links it into the Rust executable. Rust runs the frame loop,
audio analysis, motion, halo, modulation signals and graph ordering. The editor,
audio devices, player, presets, Lua and renderer share the existing implementation.
The browser build uses the same Rust engine. Published releases and the live site
track the stable branch.

See [engine comparison](docs/development.md#engine-comparison) to run the Zig
reference or compare rendered frames.

![Neon Club Stack playing a track, with a green halo around a blue wireframe sphere](docs/assets/neon-club.jpg)

Choose **Looks → Modular TOP patches → Neon Club Stack** for this starter. **Kaleido Ink** uses the bass signal to shift the color of a mirrored ink pattern. Press **N** to switch between Network and the full scene while the track plays.

| Kaleido Ink during playback | The same patch in Network view |
| --- | --- |
| ![Mirrored marbling converging into a star](docs/assets/kaleido-ink.jpg) | ![Audio and LFO signals wired into live Kaleidoscope and Color Grade stages](docs/assets/kaleido-network.jpg) |

## Getting started

1. [Download a release](#download-a-release) or [build from source](#build-from-source).
2. Choose **Open audio** or **Capture system audio**. You can also
   drop an MP3, WAV, or OGG onto the window.
3. In **Network**, click **+ FX**, choose **Glow**, and adjust **Intensity** while the track plays. Use **Bypass** to compare.
4. Choose **Calm**, **Pulse**, or **Bubble Sculpture** in **Looks / 2**, then tune a layer
   in **Layers / 1**. **Looks / 2** has programmable Lua examples.
5. Choose **Save as** to keep a look. **Undo / Redo** includes switching looks.

The editor adapts to small windows, keeps the scene clear of the controls, and
includes keyboard focus, visible resets, and full HSV colors with saved swatches.
See [visual editing](docs/usage.md#explore-and-save-a-look).

For live audio, click **Devices** in the player, choose a source, then click
**Capture / M**. See the [capture guide](docs/usage.md#capture-live-audio) for
platform-specific setup.

### Download a release

Choose an archive from [Releases](https://github.com/ngynkvn/zigscene/releases):

| Platform | Archive | After extraction |
| --- | --- | --- |
| macOS, Apple Silicon | `zigscene-macos-aarch64.tar.gz` | Run `./zigscene-macos-aarch64` |
| Linux, x86_64 | `zigscene-linux-x86_64.tar.gz` | Run `./zigscene-linux-x86_64` |
| Windows, x86_64 | `zigscene-windows-x86_64.zip` | Open the extracted folder and run `zigscene.exe` |

The macOS and Linux archives preserve executable permissions. For example:

```sh
tar -xzf zigscene-macos-aarch64.tar.gz
./zigscene-macos-aarch64
```

If macOS blocks a trusted download, see
[macOS quarantine](docs/usage.md#macos-blocks-the-downloaded-app).

### Build from source

With stable Rust and Zig `0.17.1` on your `PATH`, run these commands from the repository root:

```sh
zig build run

# Or start with a track
zig build run -- song.wav
```

See the [development guide](docs/development.md) for cloning, Linux dependencies,
optimized builds, tests, and release builds.

### Web build

The browser target supports **Open audio** and dropped files.
Lua scenes, live capture, and native window controls are unavailable there;
browser preferences are not saved.
See [building for the web](docs/development.md#web-build) for Emscripten commands
and output files.

## Usage

| Task | Where to go |
| --- | --- |
| Play a track, seek, or understand waveform colors | [Playback](docs/usage.md#play-a-track) |
| Capture system audio or choose an input | [Live capture](docs/usage.md#capture-live-audio) |
| Run a small Windows desktop overlay | [Desktop pet](docs/desktop-pet.md) |
| Find a key or mouse control | [Shortcuts](docs/usage.md#shortcuts) |
| Change layers, layout, opacity, or FPS | [Customize the scene](docs/usage.md#customize-the-scene) |
| Find or reset saved preferences | [Saved settings](docs/usage.md#saved-settings) |
| Resolve loading, capture, or script problems | [Troubleshooting](docs/usage.md#troubleshooting) |

Native settings persist between runs, including volume, colors, panel sizes,
UI scale, and window preferences. Lua overrides are restored before settings are
saved. Capture-device selection and script parameter sliders last for the session.

## Programmable scenes

Open **Looks / 2** and choose **Palette** (built-in layers), **Orbit** (2D), or
**Sculpture** (3D). Each example has an **Audio response** slider and editable
[source](src/scripting/examples).

Drop a `.lua` file to load your own scene, or launch with one:

```sh
zig build run -- --scene=src/scripting/examples/orbit.lua song.wav
```

Lua is embedded; no separate installation is needed. Files reload when saved,
and **F5** reloads manually. Start with the
[Lua scene guide](docs/scripting.md#script-structure), then use its
[API and settings reference](docs/scripting.md#host-interface).

## Documentation

[Browse all documentation](docs/README.md), or go directly to:

- [User guide](docs/usage.md): playback, capture, controls, and preferences.
- [Lua scenes](docs/scripting.md): examples, callbacks, drawing, and settings.
- [Development](docs/development.md): builds, tests, and diagnostics.
- [Architecture](ARCHITECTURE.md): frame flow, module ownership, audio, and Lua.
- [Audio experiment](docs/audio-experiment.md): historical measurements and limits.

## Screenshots

The native workspace includes starter looks, full HSV color editing, a searchable
layer inspector, and live Lua scene parameters. Click an image for a closer look.

| Starter looks | HSV color editor |
| --- | --- |
| [![Calm starter look, preset previews, and the waveform player](docs/assets/studio.png)](docs/assets/studio.png) | [![HSV color editor with hue, saturation, brightness, and saved swatches](docs/assets/color-editor.png)](docs/assets/color-editor.png) |

| Layer inspector | Lua scene studio |
| --- | --- |
| [![Layer inspector with search, visibility, solo, and grouped shape and color controls](docs/assets/layer-inspector.png)](docs/assets/layer-inspector.png) | [![Orbital sculpture Lua scene with editable parameters and the waveform player](docs/assets/lua-sculpture.png)](docs/assets/lua-sculpture.png) |

[![Compact layer editor at 640 by 480](docs/assets/compact-editor.png)](docs/assets/compact-editor.png)

<details>
<summary>More visualizations</summary>

<div style="display: flex; flex-wrap: wrap; gap: 10px;">
    <img src="https://github.com/user-attachments/assets/c87094ec-866d-4cd1-ad56-1fe32f4a6de0" alt="example" style="width: 40%;"/>
    <img src="https://github.com/user-attachments/assets/c61581d6-0686-4786-9f4f-2cdd4cfb98dc" alt="example" style="width: 47%;"/>
    <img src="https://github.com/user-attachments/assets/125bb810-4936-4b71-9610-727efa382211" alt="example" style="width: 40%;"/>
    <img src="https://github.com/user-attachments/assets/4e427ed1-1396-4c51-a5fe-27ca09f74000" alt="example" style="width: 46%;"/>
</div>

</details>

## Licenses

### UI font

The interface embeds Lato Regular by the Lato Project Authors under the
SIL Open Font License
([font license](src/gui/assets/OFL.txt)).

### Lua license

Lua 5.4.9 is embedded under the MIT license
([Lua copyright and license](docs/licenses/Lua.txt)).

### Audio chooser

Native file selection uses tinyfiledialogs under the Zlib license
([source and license](deps/tinyfiledialogs/SOURCE.txt)).
