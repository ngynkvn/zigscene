//! Workspace chrome: header tabs, docked inspector panel, audio/settings views,
//! status bar with quick cues, and welcome/path dialogs.
const std = @import("std");
pub const Network = @import("gui/NodeCanvas.zig");
const builtin = @import("builtin");
const AudioSession = @import("audio/Session.zig");
const config = @import("core/config.zig");
const geometry = @import("gui/geometry.zig");
const State = @import("editor/State.zig");
const Presets = @import("editor/Presets.zig");
const StudioPanel = @import("gui/StudioPanel.zig");
const fields = @import("gui/fields.zig");
const ui = @import("gui/theme.zig");
const rl = @import("raylib");
const Player = @import("gui/Player.zig");
const ScriptScene = @import("scripting/Scene.zig");
const Modulation = @import("modular/Modulation.zig");
const Element = @import("graphics/Highlight.zig").Element;

pub const Direction = enum { horizontal, vertical };
pub const Tab = enum(c_int) { none, layers, looks, audio, settings };
const ResizeMode = enum { none, width, height, both };

pub const Workspace = struct {
    active_tab: Tab = .none,
    previous_tab: Tab = .layers,
    devices_return_tab: ?Tab = null,
    scroll: f32 = 0,
    saved_scroll: [std.enums.values(Tab).len]f32 = @splat(0),
    path_entry: bool = false,
    path_buffer: [4096]u8 = @splat(0),
    fit_requested: bool = false,
    fit_visible: bool = false,
    welcome_open: bool = false,
    welcome_dismissed: bool = false,
    settings_reset_requested: bool = false,
    performance_requested: bool = false,
    scene_revision: ?u64 = null,
    audio_content_height: f32 = 300,
    looks_content_height: f32 = 640,
    layers_content_height: f32 = 640,
    resize_mode: ResizeMode = .none,
    resize_origin: rl.Vector2 = .{},
    resize_size: geometry.Size = .{ .width = 320, .height = 500 },
};

pub var workspace: Workspace = .{};

pub fn deinit() void {
    Network.open = false;
    Network.cancel();
    Player.deinit();
}

pub fn takeFitRequest() bool {
    const fit = workspace.fit_requested;
    workspace.fit_requested = false;
    return fit;
}

/// Apply the reset between frames, before any controls or scripts run again.
pub fn takeSettingsReset() bool {
    const requested = workspace.settings_reset_requested;
    workspace.settings_reset_requested = false;
    return requested;
}

pub fn takePerformanceRequest() bool {
    const requested = workspace.performance_requested;
    workspace.performance_requested = false;
    return requested;
}

pub fn resetWorkspace() void {
    fields.editing = null;
    fields.active_slider = null;
    Player.seeking = false;
    workspace.resize_mode = .none;
    workspace.scroll = 0;
    workspace.saved_scroll = @splat(0);
    workspace.scene_revision = null;
    Element.solo = null;
    StudioPanel.resetWorkspace();
    Network.resetView();
    if (!@import("core/desktop_pet.zig").enabled) {
        Network.open = true;
        workspace.active_tab = .none;
    }
}

pub fn onTabChange(next: Tab) void {
    if (workspace.active_tab == next) return;
    fields.editing = null;
    StudioPanel.stopTextEditing();
    fields.active_slider = null;
    workspace.resize_mode = .none;
    Modulation.patch_ui.reset();
    if (next != .audio) workspace.devices_return_tab = null;
    workspace.saved_scroll[@intCast(@backingInt(workspace.active_tab))] = workspace.scroll;
    workspace.active_tab = next;
    if (next != .none) workspace.previous_tab = next;
    workspace.scroll = workspace.saved_scroll[@intCast(@backingInt(next))];
}

pub fn toggleDevices() void {
    if (workspace.active_tab == .audio) {
        const back = workspace.devices_return_tab orelse .layers;
        workspace.devices_return_tab = null;
        onTabChange(back);
    } else {
        workspace.devices_return_tab = workspace.active_tab;
        onTabChange(.audio);
    }
}

pub fn toggleTab(tab: Tab) void {
    onTabChange(if (workspace.active_tab == tab) .none else tab);
}

pub fn togglePanel() void {
    onTabChange(if (workspace.active_tab == .none) workspace.previous_tab else .none);
}

pub fn openLuaInspector() void {
    StudioPanel.selectLua();
    onTabChange(.layers);
}

pub fn editingValue() bool {
    return Network.isTyping() or fields.editing != null or StudioPanel.editingText() or workspace.path_entry;
}

/// End transient UI gestures before hiding the editor.
pub fn cancelInteraction(audio: *AudioSession, script: *ScriptScene) void {
    Network.cancel();
    audio.endSeek();
    Player.seeking = false;
    fields.editing = null;
    StudioPanel.stopTextEditing();
    fields.active_slider = null;
    workspace.resize_mode = .none;
    Modulation.patch_ui.reset();
    State.history.record(script);
}

fn width() f32 {
    return ui.width();
}
fn height() f32 {
    return ui.height();
}
fn panelSize() geometry.Size {
    return geometry.panelSize(config.Interface.panel_width, config.Interface.panel_height, width(), height(), config.Interface.show_player);
}
fn panel() rl.Rectangle {
    const size = panelSize();
    return ui.rect(0, geometry.panel_top, size.width, size.height);
}
fn viewport() rl.Rectangle {
    const p = panel();
    const top = geometry.panel_header + 10;
    return ui.rect(p.x + 12, p.y + top, p.width - 24, p.height - top - 12);
}

/// UI wheel gestures must not also move the scene camera.
pub fn pointerOverUi() bool {
    return Network.pointerOver(sceneBounds()) or workspace.path_entry or (workspace.fit_visible and ui.hovered(fitBounds())) or workspace.resize_mode != .none or @import("core/debug.zig").pointerOverUi() or
        (workspace.welcome_open and ui.hovered(welcomeBounds())) or
        ui.hovered(headerBounds()) or ui.hovered(statusBounds()) or
        (config.Interface.show_player and ui.hovered(dockBounds())) or
        (workspace.active_tab != .none and ui.hovered(ui.rect(panel().x, panel().y, panel().width + 6, panel().height + 6)));
}

pub fn prepareScene(script: *ScriptScene) void {
    if (workspace.scene_revision != script.revision) {
        Element.solo = null;
        workspace.scene_revision = script.revision;
        if (script.runtime != null and !script.usesBuiltin()) StudioPanel.selectLua();
    }
    StudioPanel.syncSelection(script);
    const view_w = viewport().width;
    workspace.layers_content_height = StudioPanel.layersHeight(script, view_w);
    workspace.looks_content_height = StudioPanel.looksHeight(script, view_w);
}

pub fn frame(audio: *AudioSession, script: *ScriptScene, eval: *@import("graph/Eval.zig")) void {
    ui.blocked = workspace.path_entry;
    fields.script = script;
    fields.beginFrame();
    State.history.sync(script);
    defer {
        fields.endFrame();
        if (!rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT) and !editingValue()) State.history.record(script);
    }
    if (workspace.active_tab == .audio and !audio.capture_devices_loaded) audio.refreshCaptureDevices();
    workspace.audio_content_height = audioContentHeight(audio);
    Player.update(audio);
    if (!rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT)) {
        fields.active_slider = null;
        workspace.resize_mode = .none;
    }
    resizePanel();
    workspace.welcome_open = !workspace.welcome_dismissed and !audio.hasFile() and !audio.captureActive();
    const net_enabled = !workspace.path_entry and fields.editing == null and !StudioPanel.editingText() and !@import("core/debug.zig").pointerOverUi() and !(workspace.welcome_open and ui.hovered(welcomeBounds()));
    if (Network.draw(sceneBounds(), eval, net_enabled)) |action| switch (action) {
        .open_layers => onTabChange(.layers),
    };
    drawHeader();
    if (workspace.active_tab != .none) drawPanel(script, audio);
    if (Player.draw(audio, dockBounds(), .{ .modal = workspace.path_entry, .devices_open = workspace.active_tab == .audio })) |action| switch (action) {
        .open_audio => openAudio(audio),
        .toggle_devices => {
            toggleDevices();
            if (workspace.active_tab == .audio) audio.refreshCaptureDevices();
        },
    };
    drawStatusBar(audio, script);
    workspace.fit_visible = (!Network.open or Network.isSplit()) and script.usesBuiltin() and (audio.hasFile() or audio.captureActive());
    if (workspace.fit_visible and ui.button(fitBounds(), "Fit scene", false, true)) {
        workspace.fit_requested = true;
    }
    if (workspace.welcome_open) drawWelcome(audio);
    ui.blocked = false;
    if (workspace.path_entry) drawPathEntry(audio);
}

pub fn openAudio(audio: *AudioSession) void {
    fields.editing = null;
    fields.active_slider = null;
    StudioPanel.stopTextEditing();
    const picked = @import("audio/Picker.zig").open() catch {
        workspace.path_entry = true;
        return;
    };
    if (picked) |path| audio.playFile(path);
}

fn welcomeBounds() rl.Rectangle {
    const area = if (Network.open and Network.isSplit()) Network.previewBounds(sceneBounds()) else sceneBounds();
    const w = std.math.clamp(area.width - 24, 228, 360);
    const h: f32 = 214;
    const x = std.math.clamp(area.x + (area.width - w) / 2, 12, @max(12, width() - w - 12));
    return ui.rect(x, area.y + @max(8, (area.height - h) / 2), w, h);
}

fn drawWelcome(audio: *AudioSession) void {
    const box = welcomeBounds();
    const w = box.width;
    const pad: f32 = if (w < 300) 16 else 28;
    var title_buf: [256]u8 = undefined;
    var sub_buf: [256]u8 = undefined;
    var drop_buf: [256]u8 = undefined;
    ui.card(box);
    ui.centered(ui.fitted("Bring your scene to life", if (w < 290) 16 else 21, w - 44, &title_buf), ui.rect(box.x, box.y + 30, w, 24), if (w < 290) 16 else 21, ui.text);
    ui.centered(ui.fitted("Open a track or capture live audio.", 13, w - 24, &sub_buf), ui.rect(box.x, box.y + 58, w, 18), 13, ui.muted);
    if (ui.primaryButton(ui.rect(box.x + pad, box.y + 90, w - pad * 2, 34), "Open audio", !workspace.path_entry)) openAudio(audio);
    if (ui.secondaryButton(ui.rect(box.x + pad, box.y + 132, w - pad * 2, 34), "Capture system audio", !workspace.path_entry and builtin.os.tag != .emscripten)) {
        audio.startCapture(.system, -1) catch onTabChange(.audio);
    }
    ui.centered(ui.fitted("Drop an MP3, WAV, OGG or FLAC anywhere.", 11, w - 20, &drop_buf), ui.rect(box.x, box.y + 182, w, 18), 11, ui.muted);
    if (ui.iconButton(ui.rect(box.x + w - 34, box.y + 4, 28, 28), .close, "Close welcome dialog", false, !workspace.path_entry)) {
        workspace.welcome_dismissed = true;
        workspace.welcome_open = false;
    }
}

// A path fallback keeps Open usable on minimal Linux desktops without a chooser.
fn drawPathEntry(audio: *AudioSession) void {
    const w = @min(520, width() - 40);
    const box = ui.rect((width() - w) / 2, (height() - 156) / 2, w, 156);
    ui.fill(ui.rect(0, 0, width(), height()), rl.Fade(ui.background, 0.8));
    ui.card(box);
    ui.label("Open audio file", box.x + 20, box.y + 16, 16, ui.text);
    ui.label("Paste the full path to an MP3, WAV, OGG or FLAC.", box.x + 20, box.y + 42, 12, ui.muted);
    const submit = ui.textBox(ui.rect(box.x + 20, box.y + 66, w - 40, 30), &workspace.path_buffer, true);
    if (ui.secondaryButton(ui.rect(box.x + w - 200, box.y + 110, 84, 30), "Cancel", true) or rl.IsKeyPressed(rl.KEY_ESCAPE)) workspace.path_entry = false;
    if (ui.primaryButton(ui.rect(box.x + w - 104, box.y + 110, 84, 30), "Open", workspace.path_buffer[0] != 0) or (submit and workspace.path_buffer[0] != 0)) {
        audio.playFile(std.mem.sliceTo(&workspace.path_buffer, 0));
        workspace.path_entry = false;
    }
}

fn headerBounds() rl.Rectangle {
    return ui.rect(0, 0, width(), geometry.header_height);
}

fn drawHeader() void {
    const bar = headerBounds();
    ui.fill(bar, ui.surface);
    ui.hline(0, bar.height - 1, bar.width, ui.hairline);
    const middle = bar.height / 2;
    inline for (.{ 8, 16, 22, 13, 6 }, 0..) |h, i| {
        ui.rounded(ui.rect(18 + @as(f32, @floatFromInt(i)) * 4, middle - @as(f32, h) / 2, 2, h), 1, ui.accent);
    }
    const wide = width() >= 920;
    if (wide) ui.label("zigscene", 46, middle - 8, 15, ui.text);
    // Network is the primary patch workspace; 1-4 toggle docked side drawers.
    const tabs = .{
        .{ if (wide) "Layers / 1" else "Layers", Tab.layers },
        .{ if (wide) "Looks / 2" else "Looks", Tab.looks },
        .{ if (wide) "Audio / 3" else "Audio", Tab.audio },
        .{ if (wide) "Settings / 4" else "Settings", Tab.settings },
    };
    const net_w: f32 = if (wide) 98 else 78;
    const tab_w: f32 = if (wide) 94 else 76;
    const tab_x: f32 = if (wide) 132 else 46;
    ui.vline(tab_x - 10, middle - 10, 20, ui.divider);
    const net_btn = ui.rect(tab_x, 6, net_w - 4, 28);
    if (ui.button(net_btn, if (wide) "Network / N" else "Network", Network.open, true)) Network.toggle();
    ui.tooltip(net_btn, "Toggle live node network workspace (N)");
    const drawer_x = tab_x + net_w + 6;
    ui.vline(drawer_x - 5, middle - 10, 20, ui.divider);
    inline for (tabs, 0..) |tab, i| {
        const bounds = ui.rect(drawer_x + @as(f32, @floatFromInt(i)) * tab_w, 6, tab_w - 4, 28);
        const active = workspace.active_tab == tab[1];
        if (ui.ghostButton(bounds, tab[0], active, true)) toggleTab(tab[1]);
    }
    const panel_btn_w: f32 = if (wide) 82 else 68;
    if (ui.ghostButton(ui.rect(width() - panel_btn_w - 10, 6, panel_btn_w, 28), if (workspace.active_tab == .none) "Panel / H" else "Hide / H", false, true)) {
        togglePanel();
    }
}

fn contentHeight(tab: Tab) f32 {
    return switch (tab) {
        .layers => workspace.layers_content_height,
        .looks => workspace.looks_content_height,
        .audio => workspace.audio_content_height,
        .settings => 464,
        .none => 0,
    };
}

/// Resolve against current logical UI coordinates before the scene is drawn.
pub fn hoveredElement(script: *const ScriptScene) ?Element {
    if (workspace.resize_mode != .none or workspace.path_entry) return null;
    if (workspace.active_tab != .layers) return null;
    const view = viewport();
    const offset = std.math.clamp(workspace.scroll, 0, @max(0, contentHeight(.layers) - view.height));
    const dragging = if (rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT)) fields.active_slider else null;
    if (dragging == null and !rl.IsCursorOnScreen()) return null;
    return StudioPanel.layersElementAt(script, view, offset, ui.mousePosition(), dragging);
}

fn drawPanel(script: *ScriptScene, audio: *AudioSession) void {
    const p = panel();
    ui.fill(p, ui.surface);
    ui.vline(p.x + p.width - 1, p.y, p.height, ui.hairline);
    // A manually shortened panel ends above the player instead of meeting it.
    const full = geometry.panelSize(p.width, 0, width(), height(), config.Interface.show_player);
    if (p.height < full.height) ui.hline(p.x, p.y + p.height - 1, p.width, ui.hairline);
    const title: [:0]const u8, const subtitle: [:0]const u8 = switch (workspace.active_tab) {
        .layers => .{ "Layers & inspector", "Toggle layers, edit shape, color, post FX and motion." },
        .looks => .{ "Looks & scenes", "Starters, Lua scenes, saved presets and live cues." },
        .audio => .{ "Audio & devices", "Volume, live capture sources and playback queue." },
        .settings => .{ "Settings", "Frame rate, display and interface layout." },
        .none => unreachable,
    };
    // Docked tab strip opening into the panel body.
    const strip_h = geometry.panel_header;
    ui.fill(ui.rect(p.x, p.y, p.width - 1, strip_h), ui.well);
    const tab = ui.rect(p.x, p.y, @min(p.width - 1, ui.textWidth(title, 13) + 32), strip_h);
    ui.fill(tab, ui.surface);
    ui.vline(tab.x + tab.width, p.y, strip_h, ui.hairline);
    ui.hline(tab.x + tab.width, p.y + strip_h - 1, p.width - 1 - tab.width, ui.hairline);
    ui.label(title, tab.x + 16, p.y + (strip_h - 13) / 2, 13, ui.text);
    ui.tooltip(tab, subtitle);
    const view = viewport();
    const content_h = contentHeight(workspace.active_tab);
    const max_scroll = @max(0, content_h - view.height);
    workspace.scroll = if (std.math.isFinite(workspace.scroll)) std.math.clamp(workspace.scroll, 0, max_scroll) else 0;
    // The scrollbar is draggable as well as wheel-controlled.
    const track = ui.rect(p.x + p.width - 14, view.y, 8, view.height);
    if (max_scroll > 0 and fields.active_slider == null and ui.hovered(track) and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT)) {
        fields.active_slider = fields.scrollbar_id;
        fields.editing = null;
    }
    if (max_scroll > 0 and fields.active_slider == fields.scrollbar_id) {
        const thumb_h = @max(24, view.height * view.height / content_h);
        const travel = view.height - thumb_h;
        if (travel > 0) workspace.scroll = std.math.clamp((ui.mousePosition().y - view.y - thumb_h / 2) / travel, 0, 1) * max_scroll;
    }
    ui.beginScissor(view, workspace.scroll);
    switch (workspace.active_tab) {
        .layers => StudioPanel.drawLayers(script, view, workspace.scroll),
        .looks => StudioPanel.drawLooks(script, view, workspace.scroll),
        .audio => drawAudioTab(view, audio),
        .settings => drawSettings(view, script),
        .none => unreachable,
    }
    ui.endScissor();
    if (max_scroll > 0) {
        const thumb_h = @max(24, view.height * view.height / content_h);
        const lit = fields.active_slider == fields.scrollbar_id or ui.hovered(track);
        ui.rounded(ui.rect(p.x + p.width - 8, view.y + (view.height - thumb_h) * workspace.scroll / max_scroll, 4, thumb_h), 2, if (lit) ui.muted else ui.selection);
    }
    for (0..2) |i| {
        const offset = @as(f32, @floatFromInt(i)) * 4;
        rl.DrawLineEx(.{ .x = p.x + p.width - 11 + offset, .y = p.y + p.height - 4 }, .{ .x = p.x + p.width - 4, .y = p.y + p.height - 11 + offset }, 1, if (workspace.resize_mode != .none) ui.accent else ui.faint);
    }
}

fn statusBounds() rl.Rectangle {
    return ui.rect(0, height() - geometry.status_height, width(), geometry.status_height);
}

/// History, quick cues, hints and workspace facts.
fn drawStatusBar(audio: *AudioSession, script: *ScriptScene) void {
    const bar = statusBounds();
    ui.fill(bar, ui.surface);
    ui.hline(0, bar.y, bar.width, ui.hairline);
    const y = bar.y + 3;
    const h = bar.height - 6;
    if (ui.ghostButton(ui.rect(6, y, 44, h), "Undo", false, State.history.position > 0)) {
        fields.editing = null;
        fields.active_slider = null;
        State.history.undo(script);
    }
    if (ui.ghostButton(ui.rect(52, y, 44, h), "Redo", false, State.history.position + 1 < State.history.len)) {
        fields.editing = null;
        fields.active_slider = null;
        State.history.redo(script);
    }
    ui.vline(102, y + 2, h - 4, ui.divider);

    // Quick clickable live cue launchers whenever any cue is assigned.
    var left_x: f32 = 110;
    var any_cue = false;
    for (Presets.store.cues) |cue| if (cue != null) {
        any_cue = true;
        break;
    };
    if (any_cue) {
        const cue_labels = [Presets.cue_count][:0]const u8{ "F1", "F2", "F3", "F4" };
        for (Presets.store.cues, cue_labels) |assignment, cue_label| {
            const pill = ui.rect(left_x, y, 26, h);
            const active = assignment != null;
            const selected = active and StudioPanel.state.selected_preset == assignment;
            if (ui.ghostButton(pill, cue_label, selected, active)) {
                if (!StudioPanel.loadPreset(script, assignment.?)) State.history.notice = "Cue unavailable. Current look kept.";
            }
            if (assignment) |idx| ui.tooltip(pill, Presets.store.items[idx].name());
            left_x += 28;
        }
        ui.vline(left_x + 2, y + 2, h - 4, ui.divider);
        left_x += 12;
    }

    // Segments are placed from the right edge; the hint takes what is left.
    var right = bar.width - 8;
    if (@import("core/Performance.zig").supported and !@import("core/desktop_pet.zig").enabled) {
        right -= 66;
        const bounds = ui.rect(right, y, 66, h);
        if (ui.ghostButton(bounds, "Present", false, true)) workspace.performance_requested = true;
        ui.tooltip(bounds, if (builtin.os.tag == .macos) "Cmd+Shift+F or F11 Present / Esc Return / B Blackout / 1-4 Cues" else "F11 or Ctrl+Shift+F Present / Esc Return / B Blackout / 1-4 Cues");
        right -= 8;
    }
    if (!config.Interface.show_player) {
        right -= 104;
        if (ui.ghostButton(ui.rect(right, y, 104, h), "Expand player", audio.notice != null, true)) config.Interface.show_player = true;
        right -= 8;
    }
    var buffers: [2][128]u8 = undefined;
    var shown: usize = 0;
    for (Element.all) |layer| shown += @intFromBool(layer.enabled().*);
    const segments = [_][:0]const u8{
        std.mem.printSentinel(&buffers[0], "UI {d:.0}%", .{ui.scale_factor * 100}, 0) catch "",
        if (!script.usesBuiltin())
            std.mem.printSentinel(&buffers[1], "Lua  \u{b7}  {s}", .{script.name()}, 0) catch ""
        else if (script.runtime != null)
            std.mem.printSentinel(&buffers[1], "Lua overlay  \u{b7}  {d} of {d} layers", .{ shown, Element.all.len }, 0) catch ""
        else if (Element.solo) |solo|
            std.mem.printSentinel(&buffers[1], "Solo  \u{b7}  {s}", .{solo.info().short}, 0) catch ""
        else
            std.mem.printSentinel(&buffers[1], "{d} of {d} layers visible", .{ shown, Element.all.len }, 0) catch "",
    };
    for (segments) |segment| {
        const w = ui.textWidth(segment, 12);
        if (right - w - 24 < left_x + 120) break;
        right -= w;
        ui.label(segment, right, bar.y + 6, 12, ui.muted);
        right -= 12;
        ui.vline(right, y + 2, h - 4, ui.divider);
        right -= 12;
    }
    if (right > left_x + 24) {
        var hint: [256]u8 = undefined;
        const default_hint: [:0]const u8 = if (Network.open)
            (if (builtin.os.tag == .macos)
                "Drag canvas or two-finger swipe to pan · Cmd+scroll or +/- zoom · Tab or double-click to add"
            else
                "Drag canvas to pan · Scroll or +/- zoom · Tab or double-click to add · F fit")
        else if (builtin.os.tag == .macos)
            "Drag scene to tilt · N Network · Ctrl+click or reset arrow to restore defaults"
        else
            "Drag scene to tilt · N Network · Right-click any control to reset";
        const message = if (State.history.notice.len > 0) State.history.notice else default_hint;
        ui.label(ui.fitted(message, 12, right - left_x - 8, &hint), left_x, bar.y + 6, 12, ui.muted);
    }
}

fn audioContentHeight(audio: *const AudioSession) f32 {
    var h: f32 = 86; // Output volume
    h += 214 + @as(f32, @floatFromInt(audio.capture_devices.count)) * 36; // Capture devices
    if (audio.queueLen() > 1) {
        h += 48 + @as(f32, @floatFromInt(audio.queueLen())) * 32;
    }
    return h + 16;
}

fn drawAudioTab(view: rl.Rectangle, audio: *AudioSession) void {
    var y = view.y - workspace.scroll;
    groupHeading("Output", view, y, 0);
    y += geometry.group_height;
    fields.field(fields.audio_base, "Master volume", &config.Audio.volume, .{ 0, 1 }, view, y, false);
    y += geometry.row_height + 12;

    const live = audio.captureActive();
    const supported = builtin.os.tag != .emscripten;
    const capture = @import("audio/capture.zig");
    const enabled = supported and fields.active_slider == null;
    groupHeading("Live capture source", view, y, 0);
    const half = (view.width - 8) / 2;
    if (ui.button(ui.rect(view.x, y + 36, half, 30), "System audio", audio.selected_capture_mode == .system, enabled and ui.overlapsView(view, y + 36, 30))) {
        audio.selectCaptureMode(.system);
    }
    if (ui.button(ui.rect(view.x + half + 8, y + 36, half, 30), "Input", audio.selected_capture_mode == .input, enabled and ui.overlapsView(view, y + 36, 30))) {
        audio.selectCaptureMode(.input);
    }
    const hint: [:0]const u8 = if (!supported)
        "Live capture requires the native app."
    else if (live)
        "Live: selecting a source switches immediately."
    else if (audio.selected_capture_mode == .input)
        "Choose a microphone or audio interface input."
    else if (builtin.os.tag == .macos)
        "Choose a loopback input (e.g. BlackHole)."
    else if (builtin.os.tag == .windows)
        "Choose the output you want to capture."
    else
        "Choose a system-audio monitor input.";
    ui.label(hint, view.x + 4, y + 74, 11, if (live) ui.accent else ui.muted);
    if (ui.button(ui.rect(view.x, y + 96, view.width, 30), "Refresh devices", false, enabled and ui.overlapsView(view, y + 96, 30))) audio.refreshCaptureDevices();
    const selected = audio.selectedCaptureDevice();
    ui.label(if (selected == -2) "Selected device disconnected. Choose another." else if (audio.capture_devices.count == 0) "No devices found. Connect one and refresh." else "Selection is kept for this session.", view.x + 4, y + 134, 11, if (selected == -2) ui.warning else ui.muted);
    const automatic: [:0]const u8 = if (audio.selected_capture_mode == capture.Mode.input) "Default input" else "Automatic system audio";
    if (radioRow(ui.rect(view.x, y + 158, view.width, 30), automatic, selected == -1, enabled and ui.overlapsView(view, y + 158, 30))) {
        audio.selectCaptureDevice(-1);
    }
    y += 196;
    for (0..audio.capture_devices.count) |index| {
        if (radioRow(ui.rect(view.x, y, view.width, 30), audio.capture_devices.name(index), selected == @as(i32, @intCast(index)), enabled and ui.overlapsView(view, y, 30))) {
            audio.selectCaptureDevice(@intCast(index));
        }
        y += 36;
    }

    if (audio.queueLen() > 1) {
        y += 14;
        groupHeading("Track queue", view, y, 0);
        y += 34;
        for (0..audio.queueLen()) |index| {
            const row = ui.rect(view.x, y, view.width, 28);
            defer y += 32;
            if (!ui.overlapsView(view, y, row.height)) continue;
            const current = index == audio.queueIndex() and !live;
            const over = ui.hovered(row);
            ui.rowFill(row, current, over);
            // Some filesystems allow 255 characters, each up to four UTF-8 bytes.
            var raw_buf: [4 + 255 * 4 + 1]u8 = undefined;
            var fit_buf: [256]u8 = undefined;
            const name = audio.queueNameAt(index) orelse "Track";
            const raw = std.mem.printSentinel(&raw_buf, "{d}. {s}", .{ index + 1, name }, 0) catch "Track";
            ui.label(ui.fitted(raw, 12, row.width - 16, &fit_buf), row.x + 8, row.y + 8, 12, if (current) ui.accent else ui.text);
            if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
            if (ui.activate(row, raw, true)) {
                audio.selectTrack(index);
                break;
            }
        }
    }
}

/// One choice in an exclusive list, marked with a filled radio dot.
fn radioRow(bounds: rl.Rectangle, value: [:0]const u8, chosen: bool, enabled: bool) bool {
    const over = enabled and ui.hovered(bounds);
    ui.rowFill(bounds, chosen, over);
    const dot = rl.Vector2{ .x = bounds.x + 15, .y = bounds.y + bounds.height / 2 };
    if (chosen) {
        rl.DrawCircleV(dot, 7, if (enabled) ui.accent else ui.accent_soft);
        rl.DrawCircleV(dot, 2.5, ui.on_accent);
    } else {
        rl.DrawCircleV(dot, 7, if (over) ui.muted else ui.border);
        rl.DrawCircleV(dot, 6, ui.field);
    }
    var buffer: [256]u8 = undefined;
    ui.label(ui.fitted(value, 13, bounds.width - 40, &buffer), bounds.x + 30, bounds.y + (bounds.height - 13) / 2, 13, if (enabled or chosen) ui.text else ui.muted);
    if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
    return ui.activate(bounds, value, enabled);
}

fn drawSettings(view: rl.Rectangle, script: *ScriptScene) void {
    var y = view.y - workspace.scroll;
    if (ui.button(ui.rect(view.x, y, view.width, 32), "Reset all settings", false, ui.overlapsView(view, y, 32))) {
        workspace.settings_reset_requested = true;
    }
    ui.label("Restores defaults. Keeps saved presets and swatches.", view.x + 4, y + 40, 11, ui.muted);
    y += 64;

    // Single unified FPS control: preset chips + compact custom numeric entry.
    const fps_locked = State.locked(&config.Window.fps_limit, script);
    groupHeading("Frame rate limit", view, y, 70);
    fields.compactNumberBox(
        fields.settings_base,
        ui.rect(view.x + view.width - 64, y + 2, 64, 24),
        &config.Window.fps_limit,
        .{ 0, 360 },
        ui.overlapsView(view, y + 2, 24),
        fps_locked,
        "Custom FPS limit (0 = unlimited)",
    );
    const presets = [_]f32{ 0, 30, 60, 120, 144, 240 };
    for (presets, 0..) |fps, index| {
        const x = view.x + @as(f32, @floatFromInt(index % 3)) * (view.width + 6) / 3;
        const py = y + 36 + @as(f32, @floatFromInt(index / 3)) * 36;
        var buffer: [16]u8 = undefined;
        const label = if (fps == 0) "Unlimited" else std.mem.printSentinel(&buffer, "{d:.0} FPS", .{fps}, 0) catch unreachable;
        if (ui.button(ui.rect(x, py, (view.width - 12) / 3, 30), label, config.Window.fps_limit == fps, !fps_locked and ui.overlapsView(view, py, 30))) {
            config.Window.fps_limit = fps;
            fields.editing = null;
        }
    }
    y += 114;

    groupHeading("Interface size", view, y, 0);
    for ([_]f32{ 75, 100, 125, 150 }, 0..) |percent, index| {
        const x = view.x + @as(f32, @floatFromInt(index)) * (view.width + 6) / 4;
        const py = y + 34;
        var buffer: [16]u8 = undefined;
        const label = std.mem.printSentinel(&buffer, "{d:.0}%", .{percent}, 0) catch unreachable;
        if (ui.button(ui.rect(x, py, (view.width - 18) / 4, 30), label, config.Interface.scale_percent == percent, ui.overlapsView(view, py, 30))) {
            config.Interface.scale_percent = percent;
            fields.editing = null;
        }
    }
    ui.label("Automatically fits smaller windows", view.x + 4, y + 70, 11, ui.muted);
    y += 92;

    groupHeading("Window", view, y, 50);
    if (ui.ghostButton(ui.rect(view.x + view.width - 50, y + 3, 50, 22), "Reset", false, ui.overlapsView(view, y + 3, 22))) {
        fields.editing = null;
        State.reset(&config.Window.opacity, script);
    }
    y += geometry.group_height;
    fields.field(fields.settings_base + 1, "Window opacity", &config.Window.opacity, .{ 0.15, 1.0 }, view, y, false);
    y += geometry.row_height + 6;

    if (ui.checkbox(ui.rect(view.x, y, view.width, 32), "FPS counter", config.Interface.show_fps, ui.overlapsView(view, y, 32))) {
        config.Interface.show_fps = !config.Interface.show_fps;
    }
    if (ui.checkbox(ui.rect(view.x, y + 38, view.width, 32), if (builtin.os.tag == .emscripten) "Always on top (native only)" else "Always on top", config.Window.always_on_top, builtin.os.tag != .emscripten and ui.overlapsView(view, y + 38, 32))) {
        config.Window.always_on_top = !config.Window.always_on_top;
    }
    if (ui.button(ui.rect(view.x, y + 80, view.width, 32), "Reset UI size and panel", false, ui.overlapsView(view, y + 80, 32))) {
        config.Interface.scale_percent = 100;
        config.Interface.panel_width = 320;
        config.Interface.panel_height = 0;
        workspace.scroll = 0;
        fields.editing = null;
    }
}

fn resizeModeAt(p: rl.Rectangle, mouse: rl.Vector2) ResizeMode {
    const corner = rl.CheckCollisionPointRec(mouse, ui.rect(p.x + p.width - 18, p.y + p.height - 18, 24, 24));
    const right = rl.CheckCollisionPointRec(mouse, ui.rect(p.x + p.width - 2, p.y, 8, p.height + 6));
    const bottom = rl.CheckCollisionPointRec(mouse, ui.rect(p.x, p.y + p.height - 4, p.width + 6, 10));
    return if (corner or (right and bottom)) .both else if (right) .width else if (bottom) .height else .none;
}

fn resizePanel() void {
    if (workspace.active_tab == .none or ui.blocked) return;
    const p = panel();
    const mouse = ui.mousePosition();
    const hover_mode = resizeModeAt(p, mouse);
    if (hover_mode != .none and fields.active_slider == null and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT)) {
        workspace.resize_mode = hover_mode;
        fields.active_slider = fields.resize_id;
        fields.editing = null;
        workspace.resize_origin = mouse;
        workspace.resize_size = .{ .width = p.width, .height = p.height };
    }
    if (workspace.resize_mode != .none and rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT)) {
        const size = geometry.panelSize(workspace.resize_size.width + mouse.x - workspace.resize_origin.x, workspace.resize_size.height + mouse.y - workspace.resize_origin.y, width(), height(), config.Interface.show_player);
        if (workspace.resize_mode == .width or workspace.resize_mode == .both) config.Interface.panel_width = size.width;
        if (workspace.resize_mode == .height or workspace.resize_mode == .both) config.Interface.panel_height = size.height;
    }
    const cursor_mode = if (workspace.resize_mode != .none) workspace.resize_mode else if (fields.active_slider == null) hover_mode else .none;
    switch (cursor_mode) {
        .width => ui.requestCursor(rl.MOUSE_CURSOR_RESIZE_EW),
        .height => ui.requestCursor(rl.MOUSE_CURSOR_RESIZE_NS),
        .both => ui.requestCursor(rl.MOUSE_CURSOR_RESIZE_NWSE),
        .none => {},
    }
}

/// `reserve` leaves room at the right for an inline action such as Reset.
fn groupHeading(name: [:0]const u8, view: rl.Rectangle, y: f32, reserve: f32) void {
    ui.heading(name, view.x + 4, y + 8, view.width - 4 - (if (reserve > 0) reserve + 8 else 4));
}

pub fn onSwipe(dir: Direction, amount: f32) void {
    if (workspace.path_entry) return;
    applyScroll(dir, amount, workspace.active_tab != .none and ui.hovered(panel()));
}

fn applyScroll(dir: Direction, amount: f32, pointer_over_panel: bool) void {
    if (dir == .vertical and amount != 0 and pointer_over_panel and fields.active_slider == null) {
        fields.editing = null;
        workspace.scroll -= amount * 28;
    }
}

/// Left edge of the scene viewport in logical UI coordinates: right of the
/// open side panel, or the window edge when it is hidden.
pub fn sceneLeft() f32 {
    if (workspace.active_tab == .none) return 0;
    const p = panel();
    return p.x + p.width;
}

/// The player dock, in logical UI coordinates.
pub fn dockBounds() rl.Rectangle {
    const h = geometry.dockHeight(width(), height());
    return ui.rect(0, height() - geometry.status_height - h, width(), h);
}

/// The canvas between the docked bars and panels.
pub fn sceneBounds() rl.Rectangle {
    const left = sceneLeft();
    const bottom = if (config.Interface.show_player) dockBounds().y else statusBounds().y;
    return ui.rect(left, geometry.panel_top, @max(1, width() - left), @max(1, bottom - geometry.panel_top));
}

fn fitBounds() rl.Rectangle {
    const area = if (Network.open and Network.isSplit()) Network.previewBounds(sceneBounds()) else sceneBounds();
    return ui.rect(area.x + area.width - 94, geometry.panel_top + 10, 84, 26);
}

pub const cueShortcuts = StudioPanel.cueShortcuts;

pub fn editorShortcuts(script: *ScriptScene) void {
    if (editingValue()) return;
    cueShortcuts(script, false);
    if (workspace.active_tab != .none) {
        if (rl.IsKeyPressed(rl.KEY_PAGE_DOWN)) workspace.scroll += viewport().height * 0.75;
        if (rl.IsKeyPressed(rl.KEY_PAGE_UP)) workspace.scroll -= viewport().height * 0.75;
    }
    const command = rl.IsKeyDown(rl.KEY_LEFT_CONTROL) or rl.IsKeyDown(rl.KEY_RIGHT_CONTROL) or rl.IsKeyDown(rl.KEY_LEFT_SUPER) or rl.IsKeyDown(rl.KEY_RIGHT_SUPER);
    if (!command) return;
    const shift = rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT);
    if (rl.IsKeyPressed(rl.KEY_Z)) {
        if (shift) State.history.redo(script) else State.history.undo(script);
    } else if (rl.IsKeyPressed(rl.KEY_Y)) State.history.redo(script);
}

test "idle wheel input preserves numeric editing and only panel scrolling consumes it" {
    const original = workspace;
    const original_editing = fields.editing;
    const original_slider = fields.active_slider;
    defer {
        workspace = original;
        fields.editing = original_editing;
        fields.active_slider = original_slider;
    }
    workspace.scroll = 80;
    fields.editing = 2;
    fields.active_slider = null;
    applyScroll(.vertical, 0, true);
    try std.testing.expectEqual(@as(?usize, 2), fields.editing);
    applyScroll(.vertical, 1, false);
    applyScroll(.horizontal, 1, true);
    try std.testing.expectEqual(@as(f32, 80), workspace.scroll);
    try std.testing.expectEqual(@as(?usize, 2), fields.editing);
    fields.active_slider = 2;
    applyScroll(.vertical, 1, true);
    try std.testing.expectEqual(@as(f32, 80), workspace.scroll);
    fields.active_slider = null;
    applyScroll(.vertical, 1, true);
    try std.testing.expectEqual(@as(f32, 52), workspace.scroll);
    try std.testing.expectEqual(@as(?usize, null), fields.editing);
}

test "tab navigation restores scroll position and releases field editing" {
    const original = workspace;
    const original_editing = fields.editing;
    const original_slider = fields.active_slider;
    defer {
        workspace = original;
        fields.editing = original_editing;
        fields.active_slider = original_slider;
    }
    workspace = .{};
    workspace.active_tab = .layers;
    workspace.scroll = 120;
    fields.editing = 3;
    fields.active_slider = 4;
    onTabChange(.looks);
    try std.testing.expectEqual(@as(f32, 0), workspace.scroll);
    try std.testing.expectEqual(@as(?usize, null), fields.editing);
    try std.testing.expectEqual(@as(?usize, null), fields.active_slider);
    workspace.scroll = 48;
    onTabChange(.layers);
    try std.testing.expectEqual(@as(f32, 120), workspace.scroll);
    onTabChange(.looks);
    try std.testing.expectEqual(@as(f32, 48), workspace.scroll);
    togglePanel();
    try std.testing.expectEqual(Tab.none, workspace.active_tab);
    togglePanel();
    try std.testing.expectEqual(Tab.looks, workspace.active_tab);

    // Toggling Devices from a tab returns to that tab without breaking togglePanel.
    toggleDevices();
    try std.testing.expectEqual(Tab.audio, workspace.active_tab);
    togglePanel();
    try std.testing.expectEqual(Tab.none, workspace.active_tab);
    togglePanel();
    try std.testing.expectEqual(Tab.audio, workspace.active_tab);

    // Toggling Devices from hidden (.none) restores hidden (.none) on second click.
    onTabChange(.none);
    toggleDevices();
    try std.testing.expectEqual(Tab.audio, workspace.active_tab);
    toggleDevices();
    try std.testing.expectEqual(Tab.none, workspace.active_tab);
}

test "panel resize grip includes its visible corner and excludes the scrollbar" {
    const p = ui.rect(16, 88, 320, 500);
    try std.testing.expectEqual(ResizeMode.both, resizeModeAt(p, .{ .x = 326, .y = 578 }));
    try std.testing.expectEqual(ResizeMode.width, resizeModeAt(p, .{ .x = 336, .y = 300 }));
    try std.testing.expectEqual(ResizeMode.height, resizeModeAt(p, .{ .x = 100, .y = 588 }));
    try std.testing.expectEqual(ResizeMode.none, resizeModeAt(p, .{ .x = 328, .y = 300 }));
    try std.testing.expectEqual(ResizeMode.none, resizeModeAt(p, .{ .x = 100, .y = 300 }));
}

test "the scene viewport starts right of the open panel and at the edge when hidden" {
    const original = workspace;
    defer workspace = original;
    workspace.active_tab = .none;
    try std.testing.expectEqual(@as(f32, 0), sceneLeft());
    for ([_]Tab{ .layers, .looks, .audio, .settings }) |tab| {
        workspace.active_tab = tab;
        const p = panel();
        try std.testing.expectEqual(p.x + p.width, sceneLeft());
    }
}
