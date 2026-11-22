//! Configurable frame counter and optional diagnostics, toggled with D.
const std = @import("std");
const processor = @import("../audio/processor.zig");
const config = @import("config.zig");
const geometry = @import("../gui/geometry.zig");
const ui = @import("../gui/theme.zig");
const rl = @import("../raylib.zig");

const panel_width: f32 = 280;
const panel_height: f32 = 186;
const panel_margin: f32 = 16;
var visible = false;

pub const Timings = struct {
    audio: f64 = 0,
    scene: f64 = 0,
    ui: f64 = 0,
    present: f64 = 0,
};
pub var latest: Timings = .{};
var displayed: Timings = .{};
var accumulated: Timings = .{};
var frame_count: usize = 0;
var elapsed: f64 = 0;

/// Seconds measured on the CPU; presentation includes the frame-limit wait.
pub fn record(timings: Timings) void {
    latest = timings;
    inline for (@typeInfo(Timings).@"struct".field_names) |name| {
        @field(accumulated, name) += @field(timings, name);
    }
    frame_count += 1;
    elapsed += timings.audio + timings.scene + timings.ui + timings.present;
    if (elapsed >= 0.25) {
        inline for (@typeInfo(Timings).@"struct".field_names) |name| {
            @field(displayed, name) = @field(accumulated, name) * 1000 / @as(f64, @floatFromInt(frame_count));
        }
        accumulated = .{};
        frame_count = 0;
        elapsed = 0;
    }
}

// Sits left of the canvas's Fit scene button rather than on top of it.
fn badgeBounds() rl.Rectangle {
    return ui.rect(@max(12, ui.width() - 300), geometry.panel_top + 10, 196, 26);
}

fn panelBounds() rl.Rectangle {
    return ui.rect(@max(panel_margin, ui.width() - panel_width - 12), geometry.panel_top + 44, panel_width, panel_height);
}

pub fn pointerOverUi() bool {
    return ((config.Interface.show_fps or visible) and ui.hovered(badgeBounds())) or (visible and ui.hovered(panelBounds()));
}

pub fn frame() void {
    if (rl.isKeyPressed(.D)) visible = !visible;
}

pub fn render() void {
    if (!config.Interface.show_fps and !visible) return;
    const badge = badgeBounds();
    ui.card(badge);
    var counter_buffer: [64]u8 = undefined;
    const counter = std.mem.printSentinel(&counter_buffer, "{d} FPS   {d:.1} ms   / D", .{ rl.GetFPS(), rl.GetFrameTime() * 1000 }, 0) catch return;
    if (ui.button(badge, counter, visible, true)) visible = !visible;
    if (!visible) return;
    const panel = panelBounds();
    ui.card(panel);
    ui.label("Debug  /  D to close", panel.x + 12, panel.y + 12, 14, ui.text);

    const mouse = rl.GetMousePosition();
    const delta = rl.GetMouseDelta();
    const wheel = rl.GetMouseWheelMoveV();
    drawLine(panel, 38, "Audio / update: {d:.2} ms", .{displayed.audio});
    drawLine(panel, 60, "Scene: {d:.2} ms  UI: {d:.2} ms", .{ displayed.scene, displayed.ui });
    drawLine(panel, 82, "Present / wait: {d:.2} ms", .{displayed.present});
    drawLine(panel, 104, "Mouse: {d:.0}, {d:.0}  Move: {d:.0}, {d:.0}", .{ mouse.x, mouse.y, delta.x, delta.y });
    drawLine(panel, 126, "Wheel: {d:.1}, {d:.1}  Left: {}", .{ wheel.x, wheel.y, rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT) });
    drawLine(panel, 148, "Audio RMS: {d:.3}  Beat: {}", .{ processor.rms_energy, processor.on_beat });
    ui.label("CPU timings; wait includes the FPS limit", panel.x + 12, panel.y + 172, 10, ui.muted);
}

fn drawLine(panel: rl.Rectangle, y: f32, comptime format: []const u8, args: anytype) void {
    var buffer: [128]u8 = undefined;
    const line = std.mem.printSentinel(&buffer, format, args, 0) catch return;
    ui.label(line, panel.x + 12, panel.y + y, 12, ui.text);
}

test "debug timings average over each quarter-second window and reset" {
    const old_latest = latest;
    const old_displayed = displayed;
    const old_accumulated = accumulated;
    const old_count = frame_count;
    const old_elapsed = elapsed;
    defer {
        latest = old_latest;
        displayed = old_displayed;
        accumulated = old_accumulated;
        frame_count = old_count;
        elapsed = old_elapsed;
    }
    displayed = .{};
    accumulated = .{};
    frame_count = 0;
    elapsed = 0;

    record(.{ .audio = 0.01, .scene = 0.02, .ui = 0.03, .present = 0.04 });
    try std.testing.expectEqual(@as(f64, 0), displayed.audio);
    try std.testing.expectEqual(@as(usize, 1), frame_count);

    record(.{ .audio = 0.03, .scene = 0.04, .ui = 0.05, .present = 0.08 });
    try std.testing.expectEqual(@as(usize, 0), frame_count);
    try std.testing.expectApproxEqAbs(@as(f64, 20), displayed.audio, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f64, 30), displayed.scene, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f64, 40), displayed.ui, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f64, 60), displayed.present, 0.0001);
}
