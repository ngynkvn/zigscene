# Architecture

[Project home](README.md) · [All docs](docs/README.md) ·
[Development](docs/development.md) · [Lua API](docs/scripting.md)

The experimental branch also provides a [standalone Rust desktop](docs/development.md#standalone-rust-desktop).
Its entry point is `rust/standalone.rs`. The Rust app owns the window loop,
editor, GPU passes and playback. A bounded queue takes stereo PCM from audio
callbacks, a worker refills streams, and a separate decoder computes the
seek waveform. The two desktop apps share the DSP modules, GLSL assets,
C sandbox and audio backends. The following describes the reference host.

The reference host is a Zig 0.17 application with raylib rendering/audio, a custom immediate
mode GUI, and an embedded Lua 5.4 scene runtime. Native and Emscripten builds use
the same application, scene, and UI code. Lua controls scene composition and
animation through a bounded API; Zig owns the window, audio devices, GPU state,
playback controls, and resource lifetime.

**On this page:** [Frame flow](#frame-flow) · [Module map](#module-map) ·
[Audio](#audio-and-the-seek-waveform) · [Lua boundary](#lua-boundary) ·
[UI and preferences](#ui-and-window-settings) · [Builds and tests](#builds-dependencies-and-tests) ·
[Extending the app](#extending-the-interface)

For build commands and environment setup, use the [development guide](docs/development.md).
For playback and controls, use the [user guide](docs/usage.md).

## Frame flow

```mermaid
flowchart TD
    File[File playback / raylib mixer] --> Queue[SampleQueue]
    Capture[Native capture / miniaudio] --> Queue
    Queue --> Analysis[Render-thread audio analysis: waveform, FFT, beat, RMS]
    Analysis --> Motion[Motion energy and beat envelope]
    Motion --> Lua[Lua update and draw: settings + command buffer]
    Input[Keyboard, drops, resize, mouse] --> App[App.frame]
    App --> Analysis
    Lua --> Builtin[Optional built-in scene layers]
    Builtin --> Custom[Validated Lua drawing commands]
    Custom --> Texture[Scene render texture]
    Texture --> Shader[Chromatic aberration and noise]
    Shader --> UI[Settings, script sliders, seek waveform, FPS]
    UI --> Present[Present and apply window preferences]
```

[`src/main.zig`](src/main.zig) parses the CLI and owns the native app lifetime.
The web entry point keeps an `App` in module storage and registers its frame
callback with Emscripten. [`App.zig`](src/App.zig) owns the audio session, script
controller, render texture/shader, camera/input state, and visualizer history.

Each `App.frame`:

1. Applies volume (and refills browser playback), then processes input and resizes the
   render texture if necessary.
2. Takes up to four recent fixed audio blocks and advances the motion envelope.
3. Builds a Lua context from the latest analysis and input, polls any watched
   script, runs update/draw under protection, and commits valid settings changes.
4. Advances built-in visualizer history when built-in rendering is enabled.
5. Renders the built-in layers (unless replaced) and the Lua command buffer into
   the scene texture, inside the [scene viewport](#scene-viewport).
6. Clears/composites the window, applies the post-processing shader, draws the UI
   and diagnostics, presents, and applies changed FPS, opacity, and topmost state.

No Lua runs on audio/device threads. `destroy` closes Lua and restores its
settings, saves native preferences, stops audio, releases the renderer and UI
caches, then closes raylib.

The native raylib backend rotates twelve geometry upload buffers. Scene/UI
boundaries flush the batch several times per frame; rotating avoids immediately
rewriting a buffer still in use by the GPU. The web backend retains raylib's
default buffer count. Waveform and spectrum colors are converted once per frame
and reused across their samples/columns, including hover tinting. The
[scene benchmark](docs/development.md#profiling-and-diagnostics) compares the
native buffer configuration with a single buffer while preserving scene detail.

## Module map

### Application and settings

| Area | Responsibility |
| --- | --- |
| [`src/core/config.zig`](src/core/config.zig) | Mutable host settings and built-in GUI control metadata |
| [`src/core/preferences.zig`](src/core/preferences.zig) | Native settings file loading, validation and saving |
| [`src/core/cli.zig`](src/core/cli.zig) | Audio/capture flags and `--scene=path` parsing |
| [`src/core/desktop_pet.zig`](src/core/desktop_pet.zig) | Compact overlay, dragging and transitions to full controls |
| [`src/core/Performance.zig`](src/core/Performance.zig) | Session-only fullscreen presentation, cursor and exit key |
| [`src/core/input.zig`](src/core/input.zig) | Keyboard shortcuts, Lua/audio drop routing, resize, camera gestures |
| [`src/core/event.zig`](src/core/event.zig) | Direct tab/swipe dispatch helpers |
| [`src/core/init.zig`](src/core/init.zig) | Window/audio startup and alpha-compositing setup |

### Audio

| Area | Responsibility |
| --- | --- |
| [`src/audio/Session.zig`](src/audio/Session.zig) | Playback/capture/seek transitions, track queue orchestration, A/B looping and user notices |
| [`src/audio/Queue.zig`](src/audio/Queue.zig) | Session track queue, repeat modes and A/B loop bounds without raylib state |
| [`src/audio/processor.zig`](src/audio/processor.zig) | Audio callbacks, queue drain, source resets and current result |
| [`src/audio/analysis.zig`](src/audio/analysis.zig) | Per-stream waveform smoothing, FFT, RMS and beat detection with explicit inputs |
| [`src/audio/SampleQueue.zig`](src/audio/SampleQueue.zig) | Bounded stereo PCM transfer from callbacks to analysis |
| [`src/audio/playback.zig`](src/audio/playback.zig) | File playback, refill worker control, and preview-job lifetime |
| [`src/audio/capture.zig`](src/audio/capture.zig) | Native device enumeration, selection, and capture |
| [`src/audio/WaveformPreview.zig`](src/audio/WaveformPreview.zig) | Incremental peak, RMS, and band analysis for seeking |

### Rendering and UI

| Area | Responsibility |
| --- | --- |
| [`src/graphics.zig`](src/graphics.zig) | Built-in visualizer state and draw order |
| [`src/graphics/Frame.zig`](src/graphics/Frame.zig) | Shared audio, motion, viewport and focus inputs to visualizers |
| [`src/graphics/layer.zig`](src/graphics/layer.zig) | Layer names, visibility toggles and setting prefixes |
| [`src/graphics/Viewport.zig`](src/graphics/Viewport.zig) | Available canvas: 2D offset, fitted 3D projection, slide easing |
| [`src/graphics/Motion.zig`](src/graphics/Motion.zig) | Frame-rate independent energy/beat envelope |
| [`src/shader/shader.zig`](src/shader/shader.zig) | Embedded GLSL programs and uniforms |
| [`src/gui.zig`](src/gui.zig) | Tabs, panel scrolling and resizing, and dialog coordination |
| [`src/gui/Player.zig`](src/gui/Player.zig) | Player dock, queue transport, repeat, A/B loop markers, volume and seek waveform |
| [`src/gui/fields.zig`](src/gui/fields.zig) | Shared sliders, value rows and edit state |
| [`src/gui/theme.zig`](src/gui/theme.zig) | Palette, font atlases, logical UI scale and matching hit coordinates |
| [`src/core/debug.zig`](src/core/debug.zig) | FPS/frame timing and CPU-stage diagnostics |

### Scripting

| Area | Responsibility |
| --- | --- |
| [`src/scripting/Scene.zig`](src/scripting/Scene.zig) | Lua VM lifetime, transactional reload, file watching and setting ownership |
| [`src/scripting/lua_scene.c`](src/scripting/lua_scene.c) | Protected Lua execution, validation and bounded commands/context |
| [`src/scripting/settings.zig`](src/scripting/settings.zig) | Stable script paths mapped to typed host setting pointers/ranges |
| [`src/scripting/render.zig`](src/scripting/render.zig) | Converts validated commands to raylib calls |
| [`src/gui/ScriptPanel.zig`](src/gui/ScriptPanel.zig) | Example/reload controls, errors/messages and script parameter sliders |

## Audio and the seek waveform

### Playback and capture

Native file playback refills on a dedicated worker every 5 ms, independently of
rendering, Lua, and window event stalls. Playback controls and decoder access share
a mutex; replacing a file or shutting down joins the worker before unloading it.
Playback is primed on play/resume. Browsers, and native worker-start failures,
retain frame-driven refills. The worker never calls UI or graphics APIs.

Multi-file drops populate [`Queue.zig`](src/audio/Queue.zig) (up to 64 paths,
heap-owned to keep `Session` small on browser stacks). Raylib handles native
stream looping when repeating a single active track without an A/B loop;
otherwise `playback.zig` records natural end-of-track transitions atomically in
`refill` so `Session.update()` advances through the queue, enforces A/B loop
wraps, or stops cleanly while keeping the active track if a queued file fails.

### Live analysis

`analysis.Analyzer.update` accepts zero to four stereo blocks and explicit
elapsed time, gain, smoothing and hold settings. An empty batch advances the
silence timers. Each instance owns its result, scratch space and beat history.
The live processor publishes a read-only view of its most recent result.
The [headless benchmark](docs/development.md#comparing-computation-and-editor-drawing)
calls the same analysis API directly.

File analysis uses raylib's mixed-audio callback. The build sets the mixer and capture rate to the same 44,100 Hz so FFT bin frequencies follow the analysis configuration across output devices. Live capture uses a thin C
miniaudio adapter; `capture.zig` bridges it into Zig. `SampleQueue` transfers
stereo PCM into fixed 1,024-frame blocks so device callbacks do not execute FFT,
GUI, Lua, or GPU work. Switching sources resets analysis state. The render
thread bounds its analysis work to four blocks per frame, dropping older whole
blocks when it falls behind and preserving partial blocks for the next frame. Oversized callbacks
retain only the newest queue-capacity frames; wrapped copies use at most two
contiguous segments on submission and consumption.

The live waveform and spectrum describe the latest analyzed block. The processor
runs one FFT per render frame with new audio and shares its normalized magnitudes
and three-band amplitudes (low/mid/high) with the built-in layers and Lua. A Hann window scaled by 2 keeps tone peaks.
RMS is the highest block RMS in the current frame's batch, so brief hits are
preserved even when a quieter block follows. Beat events accumulate across that batch and trigger on
threshold crossings, with a cooldown, rather than repeatedly during sustained
loud passages. Seeking clears queued PCM and analysis history. If callbacks stop,
waveform, FFT, RMS and beat history expire together after 120 ms.
The capture meter folds absolute sample peaks across both channels and across
that batch. Its level decays between updates and clears when callbacks expire.
A full-scale sample holds the clipping indicator for one second.
Sharp RMS increases bypass waveform and motion attack smoothing on their first
analyzed frame, including before beat history has warmed up. Near-silent noise
does not open this attack path; holding Shift+Space keeps the requested heavy waveform
smoothing. Motion applies attack/release smoothing to gradual swells/decays,
gain/compression and an exponential beat pulse. The halo takes the peak of each group of three bins from 1 through 288,
with a 12 ms attack and 90 ms release.
Lua gets copies of these values in reused Lua tables, including smoothed
mono samples and the first half of the linear FFT magnitude array. Lua never
receives pointers into the audio queue.

### Seek preview and worker lifetime

The seek waveform summarizes the whole track separately from live analysis.
[`WaveformPreview.zig`](src/audio/WaveformPreview.zig) preserves peaks, RMS, and
bass/mid/high bands in up to 8,192 bins, with filters at the source sample rate.

Native MP3, WAV, OGG, and FLAC previews decode in fixed-size chunks through
[`preview_decoder.c`](src/audio/preview_decoder.c), which reuses raylib's decoder
implementations. `WaveformPreview.Builder` keeps filter state across chunks and
maps frames into bins using the total source frame count. WAV, OGG, and FLAC retain
raylib's 16-bit conversion. Browser builds and other formats retain whole-file
decoding.

On native threaded builds, [`playback.zig`](src/audio/playback.zig) owns one
background preview job and at most one pending request:

1. The worker decodes and builds its private preview, then marks it complete.
2. The render thread calls `pollPreview()`, joins the completed worker, and
   adopts its result unless the track was replaced. Adoption increments the
   waveform revision.
3. Switching tracks replaces the pending path and marks the active result for
   discard. Obsolete pending tracks are never decoded.
4. After joining the active worker, the render thread starts the newest pending
   request. Shutdown drops that request and joins any active worker.

The preview worker checks an atomic cancellation flag between decoded
chunks so track switches and shutdown stop promptly; opening a file or running
the whole-file fallback still finishes before the worker joins. Thread-start
failures build inline only when no worker is active. Browser and single-threaded
builds generate previews inline.

### Display cache

[`WaveformCache.zig`](src/gui/WaveformCache.zig) combines preview bins at display
resolution and caches their geometry in a texture. Playback progress and seeking
draw over it; ordinary frames do not rescan the track. A changed track revision
or display size invalidates the cache.

## Lua boundary

The public C ABI is in [`lua_scene.h`](src/scripting/lua_scene.h). Zig sees an
opaque `ZsScene` pointer and plain setting, parameter, context, and drawing-command
structs. The bridge has no Zig callback pointers.

This separation is deliberate: Lua raises errors using `longjmp`. Lua API calls
that can raise, including script compilation and setup, occur inside a C
`lua_pcall` boundary. A jump never unwinds a Zig stack frame or crosses a Zig
`defer`. Errors are copied to a bounded string before returning to Zig.

### Runtime containment

The VM opens only base/math/string/table/utf8. Host I/O, dynamic loading,
metatable access and coroutine/debug APIs are excluded. A custom allocator caps
Lua heap usage at 16 MiB. Instruction hooks budget setup and each frame; the hook
continues raising after exhaustion, even if a script tries to catch it. Source,
parameter, string and draw-command counts have additional fixed bounds.
These are containment and responsiveness measures, not a hard real-time guarantee
or an isolation boundary for hostile code. C standard-library operations are not
preempted by a Lua instruction hook.

### Settings ownership and reload

The registry maps stable lowercase paths such as `halo.radius` and
`window.always_on_top` to typed Zig pointers. It snapshots current values for Lua
and supplies exact numeric ranges and Boolean type information. Lua writes go
into its private snapshot and dirty mask. The host commits those writes only
after successful protected execution.

The controller records the original value when a script first writes a setting.
Unloading restores only those owned settings. A reload builds its candidate from
the pre-script baseline, allowing removed config keys to release their overrides.
Slider values are copied by ID and clamped to the candidate's range.

Reload creates a separate candidate VM. If compilation, config validation, or
setup fails, the current VM continues running and its settings remain unchanged.
If initialization succeeds, the old VM is destroyed, its settings restored, and
the candidate's settings committed. Runtime update/draw errors discard that
frame's commands/writes, unload the failed VM, restore its settings, and resume
the built-in scene. The failed source stays selected for retry.

File watching polls every 0.75 seconds with one `stat` call. A file whose inode,
size and modification time match the last read, and which was already older than two
seconds when read, is not opened again. Otherwise the poll reads at most 1 MiB and
compares a content hash. Files modified within the last two seconds are always
re-read, so multiple edits within one coarse filesystem timestamp are still
detected, and unchanged content is not recompiled. Failed content is remembered too, avoiding
repeated compilation every frame. Manual reload bypasses the hash. Embedded
examples use exactly the same loader without filesystem watching.

### Rendering contract

Scripts choose `mode = "overlay"` or `"replace"`. Overlay draws after the built-in
layers; replace skips them. Lua drawing calls only append validated commands:
there are no GPU calls while Lua runs. Invalid command arguments never append a
partial command, including errors caught with Lua `pcall`.

The Zig renderer consumes the completed buffer in order within the scene texture.
It controls all `BeginMode3D`/`EndMode3D` pairs, batching consecutive 3D
commands until a 2D command, camera change, or buffer end so scripts cannot
leave the camera or draw state unbalanced. A `camera` command changes later custom 3D draws within
that frame; otherwise they use the host camera. There is no persistent camera
state hidden in the command buffer. Textures, meshes and shader handles are not
exposed to Lua in the current interface.

### Scene viewport

All scene drawing, built-in and Lua, happens inside the available canvas
([`Viewport.zig`](src/graphics/Viewport.zig)), excluding the header, side panel,
player, and status bar. The left inset eases toward `gui.sceneLeft()` so opening or hiding
the panel slides the scene. 2D layers use a pushed translation and a shared
scissor rectangle. 3D passes leave that translation and use a matching GL
viewport and centered projection; narrow canvases widen the vertical field of
view to preserve the horizontal framing. Lua receives the canvas size and
local mouse coordinates. Compact desktop-pet mode retains the full window.

The scene texture then passes through the existing shader. UI draws afterward,
so replacing a scene does not replace playback or settings controls. Source-over
alpha uses separate RGB/alpha blend factors, preserving an opaque destination
when background opacity is 1. Window opacity remains a separate OS-level control.

## UI and window settings

Native presentation fills the display occupied by the editor window. `App`
uses the full scene viewport and opaque output, suspends the editor input and
Lua file watch, and draws blackout after compositing the scene. Audio and scene
updates continue. Leaving restores the prior window mode. Cue assignments live
in the preset library and resolve by saved name on load. They use the same
transactional preset application as the editor.

Native `--desktop-pet` mode defaults to system-audio capture (or plays a supplied
audio file) in a 400 × 400 transparent, undecorated window. Right-click opens
the controls; right-clicking the scene outside the UI returns to the pet.
Compact presentation overrides stay outside the persisted settings: UI and
background noise are hidden, the window is topmost, and an uncapped FPS setting
uses 60 FPS. Entering the compact view ends active UI gestures. Dragging queries
the native cursor rather than raylib's cached mouse events, so a stationary
cursor cannot repeat a drag as the window moves. See the
[desktop-pet guide](docs/desktop-pet.md).

### Drawing and interaction

The header, side panel, player, and status bar dock flush to the window edges
and meet at one-pixel seams, leaving the rest of the window to the canvas.
[`theme.zig`](src/gui/theme.zig) holds the graphite palette and the shared
controls (button kinds, check boxes, disclosure rows, select fields, and line
icons) so panels stay visually consistent.

Widgets request cursor shapes during drawing. The theme applies the final shape
once, only when it changes; resetting the native cursor between widgets caused
per-frame arrow/hand switching and repeated GLFW cursor allocation on hover.

The UI draws in logical coordinates using a scale transform. Mouse coordinates,
scissor rectangles and panel geometry use the same scale. Font atlases are baked
at the largest supported UI scale and reused across size changes. Window minimums
and panel constraints keep controls reachable when resized. Horizontal/vertical
panel resizing and whole-UI scale are independent preferences.

Scene parameters reuse the common slider interaction with a separate ID range.
The scripting panel's measured height offsets the built-in layer list and its
hover/highlight mapping. Errors wrap and contribute to scroll height. Script
reloads replace parameter storage only between frames or after that frame's
parameter loop is skipped.

### Saved preferences

Native host settings, including window preferences, volume, colors, panel sizes
and UI scale, persist in a `name=value` file driven by the scripting registry.
See the [settings file locations](docs/usage.md#saved-settings) for each platform.
Loading happens before window creation; unknown or malformed values are ignored
and finite numeric values are clamped to their registered ranges. Missing or
unreadable files do not prevent startup. Saving writes a uniquely named temporary file in the settings directory and
atomically renames it over the settings file, so concurrent instances never
share a temporary and a failed save leaves the previous file intact. This happens after Lua teardown restores its owned settings, so script
overrides do not become user preferences. Browser settings remain session-local.
Changing a slider does not rewrite a Lua script. FPS 0 means uncapped.
Normal launches reset background opacity to `1` after preferences load.
**Always on top** defaults to off; changing it applies/clears raylib's native
topmost flag without recreating the window.
Browser builds disable that control.

## Builds, dependencies and tests

See [Development](docs/development.md) for setup, commands, and the verification
checklist. This section describes how the build is organized.

### Dependencies

[`build.zig`](build.zig) attaches raylib, optional Tracy, and Lua to the native
app/tests and to the web library. Lua source is pinned by URL and Zig package hash
in [`build.zig.zon`](build.zig.zon). [`deps/build/lua.zig`](deps/build/lua.zig)
compiles only the Lua core and exposed libraries plus the C bridge; no system Lua
or interpreter executable is needed. Lua's license is bundled in
[`docs/licenses/Lua.txt`](docs/licenses/Lua.txt).

Native audio selection links the vendored tinyfiledialogs library, with source
version, hashes, and license in [`deps/tinyfiledialogs/SOURCE.txt`](deps/tinyfiledialogs/SOURCE.txt).
It uses a graphical system chooser, falling back to a path-entry dialog when no
chooser is available. The browser uses an asynchronous HTML file input and adopts
the selected virtual file on the next frame.

Development builds retain Zig debug checks while compiling raylib and Lua with
`safe` optimization. This avoids per-vertex/backend work and interpreter
work dominating development FPS. `-Draylib-optimize=debug` opts into raylib's
unoptimized backend.

### Browser build

Emscripten links the Zig application, raylib, and Lua archives through
[`deps/build/emcc.zig`](deps/build/emcc.zig). Lua C compilation enables Emscripten
setjmp/longjmp lowering; this is required for its protected error boundary in
WebAssembly. See [Emscripten's setjmp support](https://emscripten.org/docs/porting/setjmp-longjmp.html).
The web target is experimental and has a dedicated CI build and bundle check.
Lua scene loading, native capture, and native window management are disabled in
browser builds.

### Test coverage

The main test root includes audio, GUI geometry/highlighting, diagnostics and Lua
integration tests. `audio_test.zig` is an independent test root for the queue,
CLI, motion, geometry, FFT, beat detection and frame analysis. Native preference
tests cover file round trips, value validation, platform paths and restoration
of script-owned settings before serialization.

Lua integration tests execute the real C bridge without opening a window:
lifecycle/context updates, settings/parameter rollback, failed reloads, file
watching, invalid drawing, instruction/memory limits, library
restrictions, and all bundled examples. GPU/window behavior still needs a native
or browser smoke test.

## Extending the interface

### Add a host setting

1. Add storage and any built-in control metadata to
   [`core/config.zig`](src/core/config.zig).
2. Add sliders to their config group's `Scalars` list. The registry in
   [`scripting/settings.zig`](src/scripting/settings.zig) derives each slider's
   name from the group prefix and variable name. Register toggles, colors, and
   settings without sliders in the registry directly. Lua and native preferences
   use the same names.
3. Update the [settings reference](docs/scripting.md#settings-reference) and
   relevant tests. Keep names stable for saved scripts and preference files.

### Add a drawing primitive

1. Add a command kind to [`lua_scene.h`](src/scripting/lua_scene.h).
2. Validate and encode arguments in [`lua_scene.c`](src/scripting/lua_scene.c).
3. Implement raylib dispatch in [`scripting/render.zig`](src/scripting/render.zig).
4. Add headless validation tests, a visual example, and a
   [drawing API](docs/scripting.md#drawing-api) entry.

Keep Lua errors inside C and graphics lifetime/state management inside Zig.

### Modular render graph

The render thread updates the signal bus in `src/modular/Signals.zig` after audio analysis. The host modulation matrix applies temporary values during scene rendering and restores base values before drawing controls or saving state. The active graph in `src/graph/Graph.zig` owns stable node IDs, typed wires, parameter routes, positions and the display selection. Cycle checks cover both wires and parameter dependencies.

`src/graph/Eval.zig` evaluates signals and renders visual operators in dependency order. The Scene Layers operator consumes the existing layer and Lua draw paths. `TexturePool.zig` owns node render targets and feedback history. The two passes share one topological order per frame. When the network is hidden, rendering follows dependencies from Output and the optional View node. Disconnected visuals pause until they are needed again. With the network visible, all cards receive live previews. Feedback zoom, rotation and trail persistence scale with elapsed time relative to a 60 Hz reference, capped at 100 ms per frame. Signal plots share the same 30 Hz clock.

The network editor (`src/gui/NodeCanvas.zig`) opens by default in a resizable Split workspace alongside the live output preview, reads completed textures and signal history after rendering, supports click-to-drag canvas panning, macOS two-finger trackpad navigation, drag-or-click cable patching, and an inline node/modulation inspector. Undo and presets capture the graph model separately from transient GPU resources.
