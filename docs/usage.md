# User guide

[Project home](../README.md) · [All docs](README.md) ·
[Lua scenes](scripting.md) · [Development](development.md)

Use zigscene with a track or live audio, then adjust the scene from the tabs.
For installation, start with [Getting started](../README.md#getting-started).

**On this page:** [Playback](#play-a-track) · [Capture](#capture-live-audio) ·
[Live performance](#live-performance) ·
[Customization](#customize-the-scene) · [Shortcuts](#shortcuts) ·
[Saved settings](#saved-settings) · [Troubleshooting](#troubleshooting)

## Play a track

Choose **Open audio** (or **Ctrl/Cmd+O**) to browse for an MP3, WAV, or OGG, or
drop one onto the window. On minimal Linux desktops without a graphical
chooser, Open audio provides a full-path entry instead. On native builds, you
can also drop a FLAC file onto the window or pass its path on the command line.

Click **×** on the welcome dialog to dismiss it for the current session.

Opening or dropping a new file switches back
from live capture to file playback. Dropping multiple audio files queues up to
64 tracks in drop order, starting with the first playable file; if none can be
opened, the active source stays unchanged.

The player at the bottom of the window provides:

| Control | Action |
| --- | --- |
| Round **Play / Pause** button, **Space**, or **P** | Pause or resume the loaded track |
| **Previous / Next** icons, **[**, or **]** | Step through queued tracks (unreadable entries are skipped while keeping the active track) |
| **Repeat** button or **R** | Cycle **Repeat all** (default), **Repeat 1**, and **No repeat** |
| **A/B** button or **L** | Set loop start **A**, then loop end **B**, then clear (right-click or **Shift+L** clears immediately) |
| **Open audio** | Choose another track |
| **Volume** | Change the output volume |
| Waveform | Hover to preview a time. Drag the playhead and release to seek. The shaded range marks an active **A/B** loop. |
| **Devices** | Choose the live-capture source |
| **Capture / M** | Start or stop the selected capture source |

The track name, playback state, and queue position (when multiple tracks are
queued) appear beside the play button. Elapsed and total time sit at either end
of the waveform (on the waveform in small windows). Switching tracks clears any
active A/B loop. Loading and capture errors appear in the player with a
**Dismiss** button.

Click **Hide player** at the top-right of the player to give the scene more
space. Playback and the **P** / **M** shortcuts keep working. **Expand
player** at the right of the status bar brings the controls back; it highlights
when there is an audio notice. Native builds remember whether the player is hidden.

### Read the seek waveform

The outline preserves sample peaks; the brighter body shows RMS, a measure of
average signal level. Its colors show frequency bands:

| Color | Band |
| --- | --- |
| Red | Low: below 250 Hz |
| Green | Mid: 250 Hz–4 kHz |
| Blue | High: above 4 kHz |

Colored thickness shows each band's relative RMS. Steep 24 dB-per-octave
filters split the bands, so colors blend only near the crossovers. The preview uses the source file's sample rate and up to 8,192 bins,
then combines bins for the display without skipping transients.

Native MP3, WAV, OGG, and FLAC previews build in the background. A preview may
take a moment to appear, especially after switching tracks. For decoding and
caching details, see [Audio and the seek waveform](../ARCHITECTURE.md#audio-and-the-seek-waveform).

## Capture live audio

The welcome screen's **Capture system audio** starts the automatic system source.
If it cannot start, the device panel opens so you can choose a source.

1. Click **Devices** beside the capture button.
2. Choose **System audio** or **Input**, then select a device by name.
3. Click **Capture / M**, or press **M**, to start. Use it again to stop.

Stop capture before changing devices. Use **Refresh devices** after connecting
hardware. The button and **M** reuse your selection for the rest of the session.
When capture stops, the previous file resumes if it was playing before capture
started.

During capture, the player shows the louder channel's sample peak in dBFS. Check
the meter with the mixer playing at the level you expect during the set. **No input
signal** means the peak is below −60 dBFS. **Input clipping** holds for one second
after a captured sample reaches full scale. Adjust the mixer or interface gain
upstream of zigscene to leave headroom.

### Platform setup

| Platform | System audio source |
| --- | --- |
| Windows | The selected playback device's loopback stream |
| Linux | A monitor input; automatic selection looks for `Monitor` in the name |
| macOS | A virtual loopback input, with system sound routed into it |
| Browser | Live capture is unavailable; drop an audio file instead |

On macOS, automatic system-audio selection looks for common loopback inputs
(such as BlackHole, Loopback, Soundflower, or VB-Cable); choose another source
in **Devices** if needed.
On Linux, select a different monitor/input if automatic selection is silent.

### Command line

From a source checkout:

```sh
zig build run -- --system-audio
zig build run -- --input-audio
zig build run -- --list-audio-devices
zig build run -- --system-audio --audio-device=0
```

For a downloaded binary, pass the same flags directly to the executable.
Command-line selections also appear in the **Devices** panel.

## Live performance

1. In **Devices**, choose the input receiving your mix, start capture, and confirm
   that the meter responds. Choose **Input** for a mixer feed through an audio
   interface or **System audio** for a loopback feed from your DJ software.
2. In **Looks / 2**, save the looks you want during the set. Select a saved look
   and click a cue slot (**F1–F4**) above the saved looks. Right-click a slot to
   clear it. The assignments save with your native preset library. Press each
   function key in the editor to rehearse it.
3. With the projector connected as an extended display, move the zigscene window
   onto it. Click **Present** in the status bar or press **F11**. The native window
   fills its current display with the scene and hides the editor and cursor.
4. With zigscene focused, press **1–4** or **F1–F4** to launch cues. Press **B** to
   black out the screen or bring the visuals back. You can change cues under
   blackout while audio and scene animation continue. Press **Esc** or **F11**
   to return to the editor.

Presentation uses one window. Leave presentation to adjust capture or edit looks.
Transport shortcuts, file drops, mouse interaction with the scene, and automatic
Lua file reload pause in presentation. A cue with a missing or invalid Lua source
keeps the current look. Keep any referenced scene files available locally during
the set.

## Customize the scene

| Tab / key | Controls |
| --- | --- |
| **Network / N** | Primary split workspace: live preview alongside the click-to-drag operator graph |
| **Layers / 1** | Toggle the side drawer to edit built-in layer geometry, colors, and audio response |
| **Looks / 2** | Toggle starter looks, modular patches, Lua examples, saved looks, and live cues |
| **Audio / 3** | Toggle output volume, live capture sources, and track queue |
| **Settings / 4** | Toggle FPS, window opacity, interface size, and always-on-top |
| **H** | Hide or restore the last opened side drawer |

Hover over a layer's settings to highlight it in the scene. The highlight stays
active while dragging a slider; hidden layers stay hidden. **Show all / Hide
all** in Layers controls the built-in layers. See [Lua scenes](scripting.md) to
try a custom visualizer.

Beats and sharp increases in audio level react on the first analyzed frame.
**Swell rise** in Motion controls gradual increases; **Fall time** controls the
decay. Waveform smoothing preserves the leading edge of hits. Holding
**Shift+Space** applies deliberately heavier waveform smoothing.

### Marbling

Open **Layers / 1**, select **Marbling**, and click **Hidden** to turn it on. The ink pattern flows behind the
other layers. Click **Solo** for a full-field view.
**Contour strength** sets how pronounced the bands are. **Dot coverage** at zero
shows the smooth marbling, and higher values bring in warped rows of dots.
Adjust **Film grain** for texture, or set **Flow speed** to zero to stop the flow.
**Audio response** controls how much musical energy speeds up the flow and how
much beats bend the pattern. Marbling follows **Background opacity** and its
settings are included when you save a preset.

### Explore and save a look

Open **Looks / 2** and try **Calm**, **Pulse**, or **Bubble Sculpture**. Each row shows a
small palette-and-layer preview; Lua looks use a generic scene symbol.

Enter a name and choose **Save as** to create a saved look. Existing names are
protected: select that look and choose **Replace** to overwrite it. Click a saved
look to restore its visual settings, Lua scene reference, and parameters.
**Duplicate** makes a separate copy, and **×** deletes a saved look (clearing any
cue assigned to it). Looks assigned to cues show their **F1–F4** badge directly
on the row. The library holds 24 saved looks in addition
to the three starters.
Native builds save immediately to `presets.json` beside `settings.conf`; browser
presets last for the session. External Lua files are referenced by absolute path,
so keep those files available. A missing or invalid scene keeps the current look.
Window, interface, volume, and capture-device settings are excluded.

Use **Undo / Redo** in the status bar or the keyboard shortcuts to explore visual
changes. History holds up to 63 edits, groups a completed slider drag into one
edit, and includes switching starter or saved looks, including their Lua scenes
and parameters. Directly loading or reloading a Lua file starts a new history.
A teal dot marks controls changed from their defaults. Click the reset arrow
beside a changed value or right-click the control to reset it; section
**Reset** buttons restore a group. Lua-owned host controls display **Lua** and
remain locked; adjust the scene's exposed parameters instead.

**Layers / 1** opens first. Click a layer name for its properties, or its eye icon to toggle visibility. **Solo** previews one layer and preserves saved visibility. Select **Post FX**, **Audio & Motion**, or **Signals** to edit shared controls.

In the inspector, expand a color to edit all three HSV components. Click a swatch to
apply it; right-click a swatch to save the current color. The eight shared swatches
save alongside presets on native builds. Spectrum tips and body have separate colors.

### Panel and UI size

Scroll with the wheel, scrollbar, or **Page Up / Page Down**. Tabs remember their
scroll position within the session. The scene fits between the header, panel,
and player. Drag the scene with the left mouse button to turn the halo in any
direction. **Fit scene** restores the built-in camera and halo after zooming,
rotating, or turning; Lua scenes manage their own cameras. Opening or hiding the panel slides the scene.

Choose 75%, 100%, 125%, or 150% UI size in **Settings**. Text, controls, and mouse
targets scale together and fit smaller windows. Resize a panel by dragging its
right edge, bottom edge, or bottom-right grip. **Reset UI size and panel** restores
the default layout.

Small windows use a narrower inspector and a shorter player automatically.
**Tab / Shift+Tab** moves focus between visible buttons, text fields, and numeric
controls. **Enter / Space** activates a focused button. On a numeric control,
use the arrow keys to adjust, **Shift** for finer changes, **Home / End** for the
range limits, or **Enter** to type a value. Hover for labels and control hints.

### Window and background

- **Window opacity** changes the opacity of the whole native window.
- **Background opacity** changes only the scene background. Normal launches start
  at `1` (fully opaque), even after a translucent session. Lower it to reveal the
  desktop. It is also available in Shape.
- **Always on top** keeps the native window above other windows and defaults to
  off. Turn it on when you want zigscene to stay above other windows.
- **FPS limit** sets the frame cap; `0` means uncapped, the default.

Enable **Show FPS** in Settings to display FPS and frame time. Click it or press **D** for
CPU diagnostics. See [Profiling and diagnostics](development.md#profiling-and-diagnostics)
for what those timings measure.

## Shortcuts

| Key or gesture | Action |
| --- | --- |
| **1–4** | Toggle a side drawer tab, as listed [above](#customize-the-scene) |
| **N** | Toggle the Network workspace between Split/Overlay and full-canvas Scene view |
| **I** | Toggle the Network node inspector |
| **Tab**, **/**, or **Cmd/Ctrl+K** over Network | Open the searchable operator palette (or double-click empty canvas) |
| **E** over Network | Insert an effect before Output |
| **Cmd/Ctrl+D** over Network | Duplicate the selected operator |
| **+** / **-** / **F** / **Cmd/Ctrl+0** over Network | Zoom in, zoom out, or fit the graph |
| **Ctrl/Cmd+Z** | Undo a visual or graph edit |
| **Ctrl/Cmd+Shift+Z** or **Ctrl/Cmd+Y** | Redo a visual or graph edit |
| Right-click (or **Ctrl+Click** on macOS) | Reset a control, disconnect a port, or save a swatch |
| **Space / P** | Play/pause a loaded file (Space activates a focused control) |
| **[ / ]** | Previous / next track in the dropped queue |
| **R** | Cycle repeat mode (**Repeat all**, **Repeat 1**, **No repeat**) |
| **L** / **Shift+L** | Step A/B loop (**Set A** → **Set B** → **Clear**) / clear A/B loop |
| **Ctrl/Cmd+O** | Open an audio file |
| **Tab / Shift+Tab** | Move keyboard focus forward/backward outside the Network graph |
| **Enter / Space** | Activate the focused button |
| **Page Up / Page Down** | Scroll the side panel |
| **M** | Start/stop the selected capture source |
| Hold **Shift+Space** | Temporarily apply heavier waveform smoothing |
| **F5** or **Cmd/Ctrl+R** | Reload the selected Lua scene |
| **F1–F4** | Launch an assigned saved look |
| **1–4** in presentation | Launch an assigned saved look |
| **Cmd/Ctrl+Shift+F**, **F11**, or **Present** | Enter presentation on the current display in the native editor |
| **B** | Toggle blackout in presentation |
| **Esc** / **Cmd/Ctrl+Shift+F** / **F11** | Return from presentation to the editor |
| **Esc** in editor | Cancel active menus, cables, or node selection (does not quit) |
| **Cmd+Q** (macOS) | Quit cleanly and save preferences |
| **F** (when Network is hidden) | Toggle borderless window mode |
| **C** | Switch the built-in camera between perspective and orthographic |
| **Left / Right** | Rotate the built-in 3D scene when no UI control has keyboard focus |
| Vertical wheel over the scene | Move the camera closer/farther (stops short of the scene center) |
| Horizontal wheel over the scene | Rotate the built-in 3D scene |
| Left-drag on the scene | Turn the halo in any direction |
| Wheel over a panel | Scroll its controls |
| **D** or click the FPS counter | Toggle diagnostics |

Playback, camera, diagnostics, and smoothing shortcuts are ignored while editing
a numeric value or text field. Press **Esc** to cancel an active field edit
without closing the app (numeric fields restore their previous value), or **Tab**
to finish text entry and advance focus.
Holding Shift+Space does not change the saved smoothing setting.

## Saved settings

Native host settings save when the app closes: volume, layer controls, colors,
panel sizes, player visibility, UI scale, FPS limit, window opacity, and always-on-top.
Normal launches reset background opacity to `1`; desktop-pet mode keeps its
transparent presentation.

| Platform | Settings file |
| --- | --- |
| Linux | `$XDG_CONFIG_HOME/zigscene/settings.conf`, or `~/.config/zigscene/settings.conf` |
| Windows | `%APPDATA%\zigscene\settings.conf` |
| macOS | `~/Library/Application Support/zigscene/settings.conf` |
| Browser | No settings file; preferences last for the session |

The file contains `name=value` lines using the [settings reference](scripting.md#settings-reference)
paths. Booleans are saved as `0` or `1`. Unknown or malformed entries are ignored;
valid numbers are clamped to supported ranges. On Linux, an empty or relative
`XDG_CONFIG_HOME` falls back to `~/.config`.

Use **Reset all settings** at the top of **Settings / 4** to restore the original
visual, audio, window, and layout defaults. It unloads the active Lua scene, resets
the camera, and clears solo mode and edit history. Native builds save the reset
immediately. Saved presets and swatches stay in your library, and the current
audio source keeps playing. **Reset UI size and panel** resets only the layout.

Lua-owned overrides are restored before saving, so they do not replace your
preferences. UI edits do not rewrite a Lua source file. Script parameter sliders
survive reload by ID; save a preset to restore them across app restarts. Capture-device
selection also lasts only for the session.

## Troubleshooting

### A file does not load

Read the error in the player. Try an MP3, WAV, or OGG file, or drop a FLAC file
onto the native app. Dropping another file retries playback. A failed load keeps
the current audio source.

### Capture fails or is silent

Stop capture, open **Devices**, refresh the list, and select the correct source.
Check the [platform setup](#platform-setup), particularly monitor inputs on Linux
and loopback routing on macOS. If a device was disconnected, refresh and select
an available device before restarting capture.

### A Lua scene fails

Open **Looks / 2** to read the error. Compile/setup failures keep the previous
scene running; runtime failures return to the built-in scene and restore the
script's settings. Fix the file and save or press **F5** to retry. See
[Reloading and errors](scripting.md#reloading-and-errors).

### macOS blocks the downloaded app

If the binary is quarantined and you trust the release you downloaded, remove
the quarantine attribute from that binary, then run it again:

```sh
xattr -d com.apple.quarantine ./zigscene-macos-aarch64
./zigscene-macos-aarch64
```

### Settings do not survive a restart

Close the app normally so it can save, then check the platform's
[settings path](#saved-settings) and that its directory is writable. Browser
settings and capture-device selections are session-only. A Lua scene may also
apply its own overrides when loaded.

### Patch a visual to the music

zigscene opens directly into the **Network** workspace in **Split** mode (live output on the left, interactive operator graph on the right, with a draggable divider between them). Press **N** to toggle full-canvas Scene view, or switch between **Split** and translucent **Overlay** in the Network toolbar.

To try an effect on the whole patch, click **+ FX** (or press **E** over the network). Type part of its name or use **↑** and **↓**, then press **Enter**. Zigscene inserts the effect just before **Output**, returns the preview to Output and selects the new effect. Use **Bypass** to compare, or **Cmd/Ctrl+Z** to undo the insertion. If Output is empty, connect a visual to it first. Use **+ Add** for separate branches or a two-input **Composite**.

- **Navigate on a laptop trackpad**: Left-click and drag empty canvas (or two-finger swipe on macOS, or Option+drag / middle-drag anywhere) to pan. Hold **Cmd/Ctrl** or **Option** while scrolling, press **+** / **-**, or use the toolbar zoom controls to zoom. Press **F** (or **Cmd/Ctrl+0**) to fit the graph. Arrow keys nudge the selected node (or pan when nothing is selected).
- **Add and switch patches**: Click **+ Add**, double-click empty canvas, or press **Tab** / **/** / **Cmd+K** to open the categorized operator palette. Scroll or use the arrow keys to reach operators below the visible list. Use **Patches** in the toolbar to load a starter patch.
- **Wire by drag or click**: Drag an output socket onto an input socket (or onto a card body to auto-pick a compatible input), or click-and-release an output socket to enter click-to-connect mode without holding the trackpad down. Dragging an output onto empty canvas opens the operator palette and wires the newly added operator automatically. Click a wired input socket to unplug and re-route it, or use the **×** disconnect buttons in the inspector.
- **Inspect and modulate**: Select any node to open its right-hand inspector (**I** toggles it). Use **Bypass**, **View** (preview a node's texture directly), **Dup** (**Cmd/Ctrl+D**), and **Del** (**Backspace**). For linked default nodes (**Marbling**, **Chromatic**), click **Edit in node (Detach)** to unlock independent per-node sliders and signal modulation; **Scene Layers** exposes direct layer toggles right in the inspector. Modulate any parameter by dragging/clicking a Signal output onto it or clicking its **~** badge to pick a Signal node; adjust depth, invert, or remove routes directly with left-clicks. Saved looks and **Cmd/Ctrl+Z** undo include all graph edits.
