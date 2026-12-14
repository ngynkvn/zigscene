//! Configurable frame counter and optional diagnostics, toggled with D.
const std = @import("std");
const processor = @import("../audio/processor.zig");
const config = @import("config.zig");
const gui = @import("../gui.zig");
const ui = @import("../gui/theme.zig");
const rl = @import("../raylib.zig");

const panel_width: f32 = 280;
const panel_height: f32 = 186;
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

const Layout = struct { badge: rl.Rectangle, panel: rl.Rectangle };

fn computeLayout(scene: rl.Rectangle, preview: rl.Rectangle, network_open: bool, network_split: bool) Layout {
    if (network_open) {
        // Stay clear of the Network toolbar (top) and Node Inspector (right).
        const area = if (network_split) preview else scene;
        const bottom_pad: f32 = if (network_split) 10 else 28;
        const max_w = @max(120, @min(area.width, scene.width) - 20);
        const badge_w = @min(@as(f32, 196), max_w);
        const badge_h: f32 = 26;
        const badge_x = area.x + 10;
        const badge_y = @max(area.y + 42, area.y + area.height - badge_h - bottom_pad);
        const p_w = @min(panel_width, @max(@min(@as(f32, 180), scene.width - 20), area.width - 20));
        const p_y = @max(area.y + 42, badge_y - panel_height - 8);
        return .{
            .badge = ui.rect(badge_x, badge_y, badge_w, badge_h),
            .panel = ui.rect(badge_x, p_y, p_w, panel_height),
        };
    }
    // Plain Scene view: sits left of the canvas's Fit scene button, or below it when narrow.
    const badge_w = @min(@as(f32, 196), @max(120, scene.width - 24));
    const p_w = @min(panel_width, @max(180, scene.width - 24));
    if (scene.width >= 312) {
        return .{
            .badge = ui.rect(scene.x + scene.width - 300, scene.y + 10, 196, 26),
            .panel = ui.rect(@max(scene.x + 12, scene.x + scene.width - p_w - 12), scene.y + 44, p_w, panel_height),
        };
    }
    return .{
        .badge = ui.rect(@max(scene.x + 12, scene.x + scene.width - badge_w - 10), scene.y + 42, badge_w, 26),
        .panel = ui.rect(@max(scene.x + 12, scene.x + scene.width - p_w - 10), scene.y + 76, p_w, panel_height),
    };
}

fn currentLayout() Layout {
    const scene = gui.sceneBounds();
    return computeLayout(scene, gui.Network.previewBounds(scene), gui.Network.open, gui.Network.isSplit());
}

pub fn pointerOverUi() bool {
    if (gui.workspace.path_entry) return false;
    const box = currentLayout();
    return ((config.Interface.show_fps or visible) and ui.hovered(box.badge)) or (visible and ui.hovered(box.panel));
}

pub fn frame() void {
    if (!ui.commandDown() and rl.isKeyPressed(.D)) visible = !visible;
}

pub fn render() void {
    if (gui.workspace.path_entry or (!config.Interface.show_fps and !visible)) return;
    const box = currentLayout();
    const badge = box.badge;
    ui.card(badge);
    var counter_buffer: [64]u8 = undefined;
    const counter = if (badge.width >= 170)
        std.mem.printSentinel(&counter_buffer, "{d} FPS   {d:.1} ms   / D", .{ rl.GetFPS(), rl.GetFrameTime() * 1000 }, 0) catch return
    else
        std.mem.printSentinel(&counter_buffer, "{d} FPS / D", .{rl.GetFPS()}, 0) catch return;
    if (ui.button(badge, counter, visible, true)) visible = !visible;
    if (!visible) return;
    const panel = box.panel;
    ui.card(panel);
    var fit_buf: [256]u8 = undefined;
    const text_w = @max(40, panel.width - 24);
    ui.label(ui.fitted("Debug  /  D to close", 14, text_w, &fit_buf), panel.x + 12, panel.y + 12, 14, ui.text);

    const mouse = rl.GetMousePosition();
    const delta = rl.GetMouseDelta();
    const wheel = rl.GetMouseWheelMoveV();
    drawLine(panel, 38, "Audio / update: {d:.2} ms", .{displayed.audio});
    drawLine(panel, 60, "Scene: {d:.2} ms  UI: {d:.2} ms", .{ displayed.scene, displayed.ui });
    drawLine(panel, 82, "Present / wait: {d:.2} ms", .{displayed.present});
    drawLine(panel, 104, "Mouse: {d:.0}, {d:.0}  Move: {d:.0}, {d:.0}", .{ mouse.x, mouse.y, delta.x, delta.y });
    drawLine(panel, 126, "Wheel: {d:.1}, {d:.1}  Left: {}", .{ wheel.x, wheel.y, rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT) });
    drawLine(panel, 148, "Audio RMS: {d:.3}  Beat: {}", .{ processor.current.rms_energy, processor.current.on_beat });
    ui.label(ui.fitted("CPU timings; wait includes the FPS limit", 10, text_w, &fit_buf), panel.x + 12, panel.y + 172, 10, ui.muted);
}

fn drawLine(panel: rl.Rectangle, y: f32, comptime format: []const u8, args: anytype) void {
    var buffer: [128]u8 = undefined;
    var fit_buf: [256]u8 = undefined;
    const line = std.mem.printSentinel(&buffer, format, args, 0) catch return;
    ui.label(ui.fitted(line, 12, @max(40, panel.width - 24), &fit_buf), panel.x + 12, panel.y + y, 12, ui.text);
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

test "debug overlay stays clear of the Network toolbar and Node Inspector" {
    const scene = ui.rect(0, 40, 1280, 636);
    const preview = ui.rect(0, 40, 461, 636);
    const toolbar_bottom: f32 = 40 + 34;

    // Split Network mode: stays inside the left live preview pane, clear of toolbar and right Network area.
    const split_box = computeLayout(scene, preview, true, true);
    try std.testing.expect(split_box.badge.x + split_box.badge.width <= preview.x + preview.width);
    try std.testing.expect(split_box.panel.x + split_box.panel.width <= preview.x + preview.width);
    try std.testing.expect(split_box.badge.y >= toolbar_bottom);
    try std.testing.expect(split_box.panel.y >= toolbar_bottom);

    // Overlay Network mode: stays at bottom-left, below the toolbar and left of the 240px right inspector.
    const overlay_box = computeLayout(scene, scene, true, false);
    try std.testing.expect(overlay_box.badge.y >= toolbar_bottom);
    try std.testing.expect(overlay_box.panel.y >= toolbar_bottom);
    try std.testing.expect(overlay_box.panel.x + overlay_box.panel.width <= scene.x + scene.width - 240);

    // Plain Scene mode: sits left of Fit scene when wide, and below Fit scene when narrow.
    const plain_wide = computeLayout(scene, scene, false, false);
    try std.testing.expect(plain_wide.badge.x + plain_wide.badge.width <= scene.x + scene.width - 94);
    const narrow_scene = ui.rect(320, 40, 260, 400);
    const plain_narrow = computeLayout(narrow_scene, narrow_scene, false, false);
    try std.testing.expect(plain_narrow.badge.y >= narrow_scene.y + 36);
}
