//! The transport dock: playback, queue, repeat, A/B loop, capture and volume
//! controls above a seekable waveform. Requests that belong to the wider
//! workspace are returned to the caller rather than acted on here.
const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");
const AudioSession = @import("../audio/Session.zig");
const processor = @import("../audio/processor.zig");
const config = @import("../core/config.zig");
const fields = @import("fields.zig");
const geometry = @import("geometry.zig");
const ui = @import("theme.zig");
const WaveformCache = @import("WaveformCache.zig");

pub const Action = enum { open_audio, toggle_devices };
pub const Context = struct {
    /// A dialog is open over the workspace, so the dock must not start one.
    modal: bool,
    devices_open: bool,
};

var waveform_cache: WaveformCache = .{};
var modal = false;
var devices_open = false;
var request: ?Action = null;

pub fn deinit() void {
    waveform_cache.deinit();
}

/// Ends a seek or volume drag whose button, track or dock went away.
pub fn update(audio: *AudioSession, dock: rl.Rectangle) void {
    if (audio.isSeeking()) {
        const compact = geometry.compact(ui.width(), ui.height());
        const visible = config.Interface.show_player and !(compact and audio.notice != null);
        const active = visible and fields.active_slider == fields.seek_id;
        const held = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT);
        // Include pointer travel on release, but never seek beneath a notice.
        if (active and (held or rl.IsMouseButtonReleased(rl.MOUSE_BUTTON_LEFT))) {
            seekAtPointer(audio, if (compact) compactTrack(dock) else wideRow2(dock).track);
        }
        if (!active or !held) audio.endSeek();
    }
    if (!audio.isSeeking() and fields.active_slider == fields.seek_id) fields.active_slider = null;
    if (!config.Interface.show_player and fields.active_slider == fields.volume_id) fields.active_slider = null;
}

pub fn draw(audio: *AudioSession, dock: rl.Rectangle, context: Context) ?Action {
    if (!config.Interface.show_player) return null;
    modal = context.modal;
    devices_open = context.devices_open;
    request = null;
    ui.fill(dock, ui.surface);
    ui.hline(dock.x, dock.y, dock.width, ui.hairline);
    if (geometry.compact(ui.width(), ui.height())) drawCompact(audio, dock) else drawWide(audio, dock);
    return request;
}

/// Round transport button; the accent fill marks a loaded track.
fn playButton(audio: *AudioSession, bounds: rl.Rectangle, file: bool) void {
    const enabled = file and !modal;
    const over = enabled and ui.hovered(bounds);
    const center = rl.Vector2{ .x = bounds.x + bounds.width / 2, .y = bounds.y + bounds.height / 2 };
    rl.DrawCircleV(center, bounds.width / 2, if (!file) ui.control else if (over) ui.accent_hover else ui.accent);
    ui.icon(if (audio.isFilePlaying()) .pause else .play, center, if (file) ui.on_accent else ui.faint);
    ui.tooltip(bounds, "Play or pause (Space / P)");
    if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
    if (ui.activate(bounds, "Playback", enabled)) audio.togglePlayback();
}

fn prevButton(audio: *AudioSession, bounds: rl.Rectangle) void {
    if (ui.iconButton(bounds, .prev_track, "Previous track ([)", false, !modal and audio.canPreviousTrack())) audio.previousTrack();
}

fn nextButton(audio: *AudioSession, bounds: rl.Rectangle) void {
    if (ui.iconButton(bounds, .next_track, "Next track (])", false, !modal and audio.canNextTrack())) audio.nextTrack();
}

fn repeatButton(audio: *AudioSession, bounds: rl.Rectangle, compact: bool) void {
    const mode = audio.repeatMode();
    const label = if (compact) mode.compactLabel() else mode.label();
    if (ui.button(bounds, label, mode != .off, !modal)) audio.cycleRepeat();
    ui.tooltip(bounds, switch (mode) {
        .all => "Repeat queue (R to cycle)",
        .one => "Repeat current track (R to cycle)",
        .off => "Repeat off (R to cycle)",
    });
}

fn loopLabel(loop: AudioSession.LoopRange, compact: bool) [:0]const u8 {
    if (loop.active()) return "A-B";
    if (loop.a != null) return if (compact) "A.." else "Set B";
    return "A/B";
}

fn loopButton(audio: *AudioSession, bounds: rl.Rectangle, enabled: bool, compact: bool) void {
    const has_a = audio.loop.a != null;
    const active = audio.loop.active();
    if (ui.button(bounds, loopLabel(audio.loop, compact), has_a, enabled)) audio.stepLoop();
    if (enabled and has_a and ui.hovered(bounds) and ui.secondaryPressed()) audio.clearLoop();
    ui.tooltip(bounds, if (active)
        "Clear A-B loop (L or right-click)"
    else if (has_a)
        "Set loop end B (L) / right-click to clear"
    else
        "Set loop start A (L)");
}

/// Speaker icon, slider and level; returns the left edge it used.
fn drawVolume(right: f32, y: f32, slider_width: f32, enabled: bool) f32 {
    var volume_buffer: [16]u8 = undefined;
    const percent: u32 = @intFromFloat(@round(std.math.clamp(config.Audio.volume, 0, 1) * 100));
    const volume = std.mem.printSentinel(&volume_buffer, "{d}%", .{percent}, 0) catch unreachable;
    const level_x = right - 34;
    ui.label(volume, level_x, y + 7, 12, ui.secondary);
    const track = ui.rect(level_x - 12 - slider_width, y + 5, slider_width, 18);
    _ = fields.slider(fields.volume_id, track, &config.Audio.volume, 0, 1, enabled, false);
    ui.icon(.volume, .{ .x = track.x - 22, .y = y + 14 }, ui.muted);
    return track.x - 34;
}

fn formatTime(buffer: []u8, seconds: f32) [:0]const u8 {
    const whole: u32 = if (std.math.isFinite(seconds)) @intFromFloat(std.math.clamp(seconds, 0, 359999)) else 0;
    return std.mem.printSentinel(buffer, "{d}:{d:0>2}", .{ whole / 60, whole % 60 }, 0) catch unreachable;
}

const WideRow2 = struct {
    track: rl.Rectangle,
    repeat: rl.Rectangle,
    loop: rl.Rectangle,
};

fn wideRow2(dock: rl.Rectangle) WideRow2 {
    const loop_bounds = ui.rect(dock.x + dock.width - 16 - 56, dock.y + 57, 56, 28);
    const repeat_bounds = ui.rect(loop_bounds.x - 6 - 82, dock.y + 57, 82, 28);
    const track_left = dock.x + 64;
    const track_right = repeat_bounds.x - 56;
    return .{
        .track = ui.rect(track_left, dock.y + 52, @max(40, track_right - track_left), 38),
        .repeat = repeat_bounds,
        .loop = loop_bounds,
    };
}

fn drawWide(audio: *AudioSession, dock: rl.Rectangle) void {
    const live = audio.captureActive();
    const file = audio.hasFile() and !live;
    const capture_supported = builtin.os.tag != .emscripten;
    const row = dock.y + 10;
    prevButton(audio, ui.rect(12, row + 4, 24, 24));
    playButton(audio, ui.rect(40, row, 32, 32), file);
    nextButton(audio, ui.rect(76, row + 4, 24, 24));

    // Controls are placed from the right edge so the title gets what is left.
    var x = dock.width - 16 - 88;
    if (ui.button(ui.rect(x, row + 2, 88, 28), "Hide player", false, true)) {
        config.Interface.show_player = false;
        return;
    }
    x = drawVolume(x - 16, row + 2, if (dock.width < 960) 72 else 96, true);
    ui.vline(x, row + 6, 20, ui.divider);
    x -= 12 + 90;
    if (ui.button(ui.rect(x, row + 2, 90, 28), "Open audio", false, !modal)) request = .open_audio;
    x -= 8 + 70;
    if (ui.button(ui.rect(x, row + 2, 70, 28), "Devices", devices_open, capture_supported)) request = .toggle_devices;
    x -= 8 + 118;
    if (ui.button(ui.rect(x, row + 2, 118, 28), if (live) "Stop capture / M" else if (capture_supported) "Capture / M" else "Live unavailable", live, capture_supported)) audio.toggleCapture();
    if (audio.notice != null) {
        x -= 8 + 72;
        if (ui.button(ui.rect(x, row + 2, 72, 28), "Dismiss", false, true)) audio.notice = null;
    }

    const title_x: f32 = 110;
    const title_w = @max(0, x - 16 - title_x);
    var buffer: [256]u8 = undefined;
    if (audio.notice) |notice| {
        ui.label(ui.fitted(notice, 13, title_w, &buffer), title_x, row + 9, 13, ui.warning);
        ui.tooltip(ui.rect(title_x, row, title_w, 32), notice);
    } else {
        var name_buffer: [512]u8 = undefined;
        var status_buffer: [64]u8 = undefined;
        const title: [:0]const u8 = if (live) "Live input" else if (file) (std.mem.printSentinel(&name_buffer, "{s}", .{audio.filename()}, 0) catch "Audio file") else "No audio loaded";
        const base_status: [:0]const u8 = if (live) (if (audio.captureMode() == .system) "System audio" else "Input device") else if (!file) "Open a file or capture live audio" else if (audio.isSeeking()) "Seeking" else if (audio.isFilePlaying()) "Playing" else "Paused";
        const status: [:0]const u8 = if (file and audio.queueLen() > 1)
            (std.mem.printSentinel(&status_buffer, "{s}  \u{b7}  {d} / {d}", .{ base_status, audio.queueIndex() + 1, audio.queueLen() }, 0) catch base_status)
        else
            base_status;
        ui.label(ui.fitted(title, 14, title_w, &buffer), title_x, row + 1, 14, ui.text);
        ui.label(status, title_x, row + 20, 11, if (live) ui.accent else ui.muted);
        // Band colors of the seek waveform, beside the status when there is room.
        var legend_x = title_x + ui.textWidth(status, 11) + 14;
        if (file and legend_x + 150 <= title_x + title_w) {
            for ([_][:0]const u8{ "Low", "Mid", "High" }, WaveformCache.colors) |band, color| {
                rl.DrawCircleV(.{ .x = legend_x + 3, .y = row + 26 }, 3, color);
                ui.label(band, legend_x + 10, row + 20, 11, ui.muted);
                legend_x += 18 + ui.textWidth(band, 11) + 12;
            }
        }
    }

    if (file) {
        const layout = wideRow2(dock);
        var time_buffer: [24]u8 = undefined;
        const elapsed = formatTime(&time_buffer, audio.timePlayed());
        ui.label(elapsed, layout.track.x - 10 - ui.textWidth(elapsed, 12), layout.track.y + 12, 12, ui.secondary);
        const total = formatTime(&time_buffer, audio.timeLength());
        ui.label(total, layout.track.x + layout.track.width + 10, layout.track.y + 12, 12, ui.muted);
        drawWaveformScrubber(audio, layout.track, false);
        repeatButton(audio, layout.repeat, false);
        loopButton(audio, layout.loop, !modal and audio.timeLength() > AudioSession.LoopRange.min_span_seconds, false);
    } else if (live) {
        drawInputMeter(ui.rect(16, dock.y + 52, dock.width - 32, 38));
    } else {
        const empty = ui.rect(16, dock.y + 52, dock.width - 32, 38);
        ui.rounded(empty, 4, ui.background);
        ui.label("Drop audio files anywhere to start listening.", empty.x + 12, empty.y + 12, 13, ui.muted);
    }
}

fn compactTrack(dock: rl.Rectangle) rl.Rectangle {
    return ui.rect(dock.x + 10, dock.y + 44, dock.width - 20, 28);
}

fn drawCompact(audio: *AudioSession, dock: rl.Rectangle) void {
    const live = audio.captureActive();
    const file = audio.hasFile() and !live;
    const row = dock.y + 8;
    prevButton(audio, ui.rect(dock.x + 8, row + 2, 24, 24));
    playButton(audio, ui.rect(dock.x + 34, row, 28, 28), file);
    nextButton(audio, ui.rect(dock.x + 64, row + 2, 24, 24));
    if (ui.button(ui.rect(dock.x + 94, row, 52, 28), "Open", false, !modal)) request = .open_audio;
    if (ui.button(ui.rect(dock.x + 152, row, 72, 28), if (live) "Stop live" else "Capture", live, builtin.os.tag != .emscripten and !modal)) audio.toggleCapture();
    if (ui.button(ui.rect(dock.x + 230, row, 64, 28), "Devices", devices_open, builtin.os.tag != .emscripten and !modal)) request = .toggle_devices;
    repeatButton(audio, ui.rect(dock.x + 300, row, 48, 28), true);
    loopButton(audio, ui.rect(dock.x + 354, row, 42, 28), file and !modal and audio.timeLength() > AudioSession.LoopRange.min_span_seconds, true);
    if (ui.button(ui.rect(dock.x + dock.width - 62, row, 52, 28), "Hide", false, !modal)) config.Interface.show_player = false;
    _ = drawVolume(dock.x + dock.width - 74, row, 72, !modal);
    const lower = compactTrack(dock);
    if (audio.notice) |notice| {
        var buffer: [256]u8 = undefined;
        ui.label(ui.fitted(notice, 12, lower.width - 66, &buffer), lower.x, lower.y + 7, 12, ui.warning);
        if (ui.button(ui.rect(lower.x + lower.width - 62, lower.y, 62, 28), "Dismiss", false, true)) audio.notice = null;
    } else if (file) {
        drawWaveformScrubber(audio, lower, true);
    } else if (live) {
        drawInputMeter(lower);
    } else {
        ui.rounded(lower, 4, ui.background);
        ui.label("Open audio or capture a live source", lower.x + 10, lower.y + 8, 12, ui.muted);
    }
}

fn drawInputMeter(bounds: rl.Rectangle) void {
    const db = 20 * @log10(@max(0.001, processor.current.input_peak));
    const shown_db: f32 = if (db > -0.5) 0 else db;
    const clipped = processor.current.clip_seconds_remaining > 0;
    const color = if (clipped) rl.RED else if (db >= -6) ui.warning else ui.accent;
    var buffer: [32]u8 = undefined;
    const label: [:0]const u8 = if (clipped) "Input clipping" else if (db <= -60) "No input signal" else std.mem.printSentinel(&buffer, "Peak {d:.0} dBFS", .{shown_db}, 0) catch unreachable;
    ui.rounded(bounds, 4, ui.background);
    const middle = bounds.y + bounds.height / 2;
    ui.label(label, bounds.x + 10, middle - 7, 12, if (clipped) ui.warning else ui.secondary);
    const bar = ui.rect(bounds.x + 128, middle - 3, @max(0, bounds.width - 140), 6);
    ui.fill(bar, ui.divider);
    const level = std.math.clamp((db + 60) / 60, 0, 1);
    if (level > 0 and bar.width > 0) ui.fill(ui.rect(bar.x, bar.y, bar.width * level, bar.height), color);
    ui.tooltip(bounds, "Captured stereo peak, from -60 to 0 dBFS");
}

fn drawLoopMarker(bounds: rl.Rectangle, x: f32, tag: [:0]const u8, color: rl.Color, align_right: bool) void {
    rl.DrawLineEx(.{ .x = x, .y = bounds.y }, .{ .x = x, .y = bounds.y + bounds.height }, 1.5, color);
    const badge_w: f32 = 13;
    const badge_h: f32 = 13;
    const raw_x = if (align_right) x - badge_w - 1 else x + 2;
    const badge_x = std.math.clamp(raw_x, bounds.x + 1, @max(bounds.x + 1, bounds.x + bounds.width - badge_w - 1));
    const badge = ui.rect(badge_x, bounds.y + 2, badge_w, badge_h);
    ui.framed(badge, 2, ui.well, color);
    ui.centered(tag, badge, 10, color);
}

fn drawLoopOverlay(loop: AudioSession.LoopRange, duration: f32, bounds: rl.Rectangle) void {
    const start = loop.a orelse return;
    if (duration <= 0 or bounds.width <= 0) return;
    const ax = bounds.x + bounds.width * std.math.clamp(start / duration, 0, 1);
    if (loop.b) |end| {
        const bx = bounds.x + bounds.width * std.math.clamp(end / duration, 0, 1);
        const span = @max(1, bx - ax);
        ui.fill(ui.rect(ax, bounds.y + 1, span, @max(0, bounds.height - 2)), rl.Fade(ui.accent, 0.16));
        ui.fill(ui.rect(ax, bounds.y, span, 2), ui.accent);
        drawLoopMarker(bounds, ax, "A", ui.accent, false);
        drawLoopMarker(bounds, bx, "B", ui.accent, true);
    } else {
        drawLoopMarker(bounds, ax, "A", ui.warning, false);
    }
}

fn seekAtPointer(audio: *AudioSession, bounds: rl.Rectangle) void {
    if (bounds.width <= 0) return;
    const fraction = (ui.mousePosition().x - bounds.x) / bounds.width;
    audio.seekTo(audio.timeLength() * fraction);
}

/// `timer` overlays elapsed and total time where there is no room beside it.
fn drawWaveformScrubber(audio: *AudioSession, bounds: rl.Rectangle, timer: bool) void {
    const duration = audio.timeLength();
    const mouse = ui.mousePosition();
    const hovering = ui.hovered(bounds) and duration > 0 and bounds.width > 0;
    if (hovering and ui.primaryPressed() and fields.active_slider == null) {
        fields.active_slider = fields.seek_id;
        fields.editing = null;
        seekAtPointer(audio, bounds);
    }
    if (hovering or audio.isSeeking()) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
    ui.rounded(bounds, 4, ui.background);
    const waveform = audio.waveform();
    const played = std.math.clamp(audio.timePlayed() / @max(duration, 0.001), 0, 1);
    waveform_cache.draw(waveform, bounds, played);
    if (waveform.len == 0) {
        ui.hline(bounds.x, bounds.y + bounds.height / 2, bounds.width, ui.divider);
        if (!timer) {
            ui.label(if (@import("../audio/playback.zig").previewPending()) "Building waveform..." else "Waveform unavailable; seeking still works.", bounds.x + 8, bounds.y + bounds.height / 2 - 14, 11, ui.muted);
        }
    }
    drawLoopOverlay(audio.loop, duration, bounds);
    const playhead_x = bounds.x + bounds.width * played;
    rl.DrawLineEx(.{ .x = playhead_x, .y = bounds.y }, .{ .x = playhead_x, .y = bounds.y + bounds.height }, 1.5, ui.text);

    if (timer) {
        var elapsed_buffer: [24]u8 = undefined;
        var total_buffer: [24]u8 = undefined;
        var timer_buffer: [64]u8 = undefined;
        const value = if (audio.queueLen() > 1)
            (std.mem.printSentinel(&timer_buffer, "{d}/{d} \u{b7} {s} / {s}", .{ audio.queueIndex() + 1, audio.queueLen(), formatTime(&elapsed_buffer, audio.timePlayed()), formatTime(&total_buffer, duration) }, 0) catch unreachable)
        else
            (std.mem.printSentinel(&timer_buffer, "{s} / {s}", .{ formatTime(&elapsed_buffer, audio.timePlayed()), formatTime(&total_buffer, duration) }, 0) catch unreachable);
        const timer_width = ui.textWidth(value, 12) + 16;
        const timer_bounds = ui.rect(bounds.x + bounds.width - timer_width - 3, bounds.y + 3, timer_width, bounds.height - 6);
        ui.framed(timer_bounds, 3, ui.well, ui.divider);
        ui.centered(value, timer_bounds, 12, ui.text);
        // Show the current track name on the left opposite the compact timer pill.
        var name_right = bounds.x + 6;
        const max_name_w = timer_bounds.x - bounds.x - 14;
        if (max_name_w > 60) {
            var raw_name: [512]u8 = undefined;
            var fit_name: [256]u8 = undefined;
            const raw = std.mem.printSentinel(&raw_name, "{s}", .{audio.filename()}, 0) catch "Audio file";
            const capped_w = if (waveform.len == 0) @min(max_name_w * 0.5, max_name_w - 10) else max_name_w - 10;
            const label = ui.fitted(raw, 11, capped_w, &fit_name);
            const pill_w = ui.textWidth(label, 11) + 12;
            const pill = ui.rect(bounds.x + 3, bounds.y + 3, pill_w, bounds.height - 6);
            ui.framed(pill, 3, rl.Fade(ui.well, 0.85), ui.divider);
            ui.centered(label, pill, 11, ui.secondary);
            name_right = pill.x + pill.width + 8;
        }
        if (waveform.len == 0 and timer_bounds.x - name_right > 72) {
            var status_buf: [256]u8 = undefined;
            const status = if (@import("../audio/playback.zig").previewPending()) "Building waveform..." else "Waveform unavailable";
            ui.label(ui.fitted(status, 11, timer_bounds.x - name_right - 6, &status_buf), name_right, bounds.y + (bounds.height - 11) / 2, 11, ui.muted);
        }
    }
    if (hovering) {
        var preview_buffer: [48]u8 = undefined;
        var time_buffer: [24]u8 = undefined;
        const preview = std.mem.printSentinel(&preview_buffer, "Seek to {s}", .{formatTime(&time_buffer, duration * std.math.clamp((mouse.x - bounds.x) / bounds.width, 0, 1))}, 0) catch unreachable;
        const preview_width = ui.textWidth(preview, 12) + 20;
        const preview_x = std.math.clamp(mouse.x - preview_width / 2, bounds.x, bounds.x + bounds.width - preview_width);
        rl.DrawLineEx(.{ .x = mouse.x, .y = bounds.y }, .{ .x = mouse.x, .y = bounds.y + bounds.height }, 1, ui.accent);
        const preview_bounds = ui.rect(preview_x, bounds.y - 28, preview_width, 24);
        ui.framed(preview_bounds, 4, ui.well, ui.accent);
        ui.centered(preview, preview_bounds, 12, ui.text);
    }
}

test "wide player row 2 reserves non-overlapping room for seek, repeat, and A/B" {
    for ([_]f32{ 820, 1024, 1440 }) |width| {
        const layout = wideRow2(ui.rect(0, 644, width, geometry.dock_height));
        try std.testing.expect(layout.track.width >= 400);
        try std.testing.expect(layout.track.x + layout.track.width + 48 <= layout.repeat.x);
        try std.testing.expect(layout.repeat.x + layout.repeat.width + 6 <= layout.loop.x);
        try std.testing.expect(layout.loop.x + layout.loop.width <= width - 16);
    }
}

test "A/B button labels reflect unset, partial, and active loop states" {
    var loop: AudioSession.LoopRange = .{};
    try std.testing.expectEqualStrings("A/B", loopLabel(loop, false));
    try std.testing.expectEqualStrings("A/B", loopLabel(loop, true));
    loop.setA(1, 10);
    try std.testing.expectEqualStrings("Set B", loopLabel(loop, false));
    try std.testing.expectEqualStrings("A..", loopLabel(loop, true));
    loop.setB(5, 10);
    try std.testing.expectEqualStrings("A-B", loopLabel(loop, false));
    try std.testing.expectEqualStrings("A-B", loopLabel(loop, true));
}
