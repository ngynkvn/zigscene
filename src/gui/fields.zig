//! Value rows and sliders shared by every panel, with the pointer and keyboard
//! ownership they need: one slider drag and one numeric edit at a time.
const std = @import("std");
const rl = @import("raylib");
const State = @import("../editor/State.zig");
const Scene = @import("../scripting/Scene.zig");
const controls = @import("controls.zig");
const geometry = @import("geometry.zig");
const ui = @import("theme.zig");

/// Disjoint ID ranges for gestures and value rows.
pub const seek_id: usize = 1000;
pub const volume_id: usize = 1001;
pub const scrollbar_id: usize = 2000;
pub const resize_id: usize = 3000;
pub const lua_param_base: usize = 4000;
pub const inspector_base: usize = 5000;
pub const color_base: usize = 6000;
pub const settings_base: usize = 7000;
pub const audio_base: usize = 7500;

/// The control that owns the current mouse drag, if any.
pub var active_slider: ?usize = null;
/// The value row whose number is being typed, if any.
pub var editing: ?usize = null;
var editing_seen: bool = false;
var editing_original: f32 = 0;
var editing_buffer: [128]u8 = @splat(0);
/// The scene whose Lua-owned settings are locked; set each frame.
pub var script: ?*Scene = null;

pub fn beginFrame() void {
    editing_seen = false;
}

pub fn endFrame() void {
    if (editing != null and !editing_seen) editing = null;
}

fn startEditing(id: usize, current: f32) void {
    editing = id;
    editing_seen = true;
    editing_original = current;
    @memset(&editing_buffer, 0);
    _ = std.mem.printSentinel(&editing_buffer, "{d:.3}", .{current}, 0) catch unreachable;
}

/// Shared scalar row with numeric editing, keyboard steps, modified dot, reset icon,
/// right-click reset, and slider. Returns true if the user requested a reset.
pub fn scalarRow(
    id: usize,
    label: [:0]const u8,
    value: *f32,
    range: [2]f32,
    view: rl.Rectangle,
    y: f32,
    hue: bool,
    locked: bool,
    modified: bool,
) bool {
    const visible = ui.overlapsView(view, y, geometry.row_height);
    if ((!visible or locked) and editing == id) editing = null;
    if (locked and active_slider == id) active_slider = null;
    if (!visible and active_slider != id) return false;

    const was_editing = editing == id;
    const row_enabled = visible and !locked;
    if (was_editing and row_enabled) editing_seen = true;
    var fitted_buffer: [256]u8 = undefined;
    ui.label(ui.fitted(label, 13, view.width - 116, &fitted_buffer), view.x + 8, y + 5, 13, if (locked) ui.faint else ui.secondary);
    if (row_enabled) ui.tooltip(ui.rect(view.x, y, view.width - 106, 24), label);
    if (!locked and modified) rl.DrawCircleV(.{ .x = view.x + 2, .y = y + 11 }, 2, ui.accent);
    const box = ui.rect(view.x + view.width - 98, y, 64, 24);
    const focused = ui.focusable(0x10000000 + id, box, row_enabled);
    if (focused and editing == null) {
        const step = (range[1] - range[0]) / (if (rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT)) @as(f32, 1000) else 100);
        if (rl.IsKeyPressed(rl.KEY_LEFT) or rl.IsKeyPressedRepeat(rl.KEY_LEFT)) value.* -= step;
        if (rl.IsKeyPressed(rl.KEY_RIGHT) or rl.IsKeyPressedRepeat(rl.KEY_RIGHT)) value.* += step;
        if (rl.IsKeyPressed(rl.KEY_HOME)) value.* = range[0];
        if (rl.IsKeyPressed(rl.KEY_END)) value.* = range[1];
    }
    if (editing == id and rl.IsKeyPressed(rl.KEY_ESCAPE)) {
        value.* = editing_original;
        editing = null;
    }
    if (editing == id) {
        if (ui.valueBox(box, &editing_buffer, value) or rl.IsKeyPressed(rl.KEY_TAB) or
            (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and !ui.hovered(box))) editing = null;
    } else {
        var buf: [32]u8 = undefined;
        const number = if (locked) "Lua" else if (range[1] <= 2)
            std.mem.printSentinel(&buf, "{d:.3}", .{value.*}, 0) catch unreachable
        else
            std.mem.printSentinel(&buf, "{d:.1}", .{value.*}, 0) catch unreachable;
        const over_box = row_enabled and ui.hovered(box);
        ui.framed(box, 3, ui.field, if (over_box) ui.muted else ui.divider);
        ui.label(number, box.x + box.width - 8 - ui.textWidth(number, 12), box.y + 6, 12, if (locked) ui.faint else ui.text);
        if (over_box) {
            ui.requestCursor(rl.MOUSE_CURSOR_IBEAM);
            if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT)) startEditing(id, value.*);
        }
    }
    if (focused and !was_editing and editing == null and rl.IsKeyPressed(rl.KEY_ENTER)) startEditing(id, value.*);
    var reset_requested = false;
    const reset = ui.rect(view.x + view.width - 28, y, 24, 24);
    if (row_enabled and modified and ui.iconButton(reset, .reset, "Reset this value to its default", false, true)) {
        reset_requested = true;
    }
    if (row_enabled) {
        ui.tooltip(box, "Enter a value; arrow keys adjust; Shift for finer steps");
        if (modified) ui.tooltip(reset, "Reset this value to its default");
    }
    if (row_enabled and ui.hovered(ui.rect(view.x, y, view.width, geometry.row_height)) and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT)) {
        reset_requested = true;
        editing = null;
    }
    _ = slider(id, ui.rect(view.x + 8, y + geometry.slider_top, view.width - 16, geometry.slider_height), value, range[0], range[1], row_enabled, hue);
    controls.constrainScalar(.{ label, value, .{ range[0], range[1] } });
    return reset_requested;
}

/// Host setting row backed by the settings registry and undo defaults.
pub fn field(id: usize, label: [:0]const u8, value: *f32, range: [2]f32, view: rl.Rectangle, y: f32, hue: bool) void {
    const locked = if (script) |scene| State.locked(value, scene) else false;
    const modified = State.changed(value);
    if (scalarRow(id, label, value, range, view, y, hue, locked, modified)) {
        if (script) |scene| State.reset(value, scene);
    }
}

/// Lua parameter row sharing numeric input, modified indicator, and reset UX with host fields.
pub fn paramField(id: usize, param: *Scene.c.ZsParam, view: rl.Rectangle, y: f32) void {
    const label = std.mem.span(@as([*:0]const u8, @ptrCast(&param.label)));
    const modified = @abs(param.value - param.default_value) > 1e-4;
    if (scalarRow(id, label, &param.value, .{ param.min, param.max }, view, y, false, false, modified)) {
        param.value = param.default_value;
    }
}

/// Inline numeric editor without a slider track (used for custom FPS entry).
pub fn compactNumberBox(id: usize, bounds: rl.Rectangle, value: *f32, range: [2]f32, enabled: bool, locked: bool, tip: [:0]const u8) void {
    const can_edit = enabled and !locked;
    const was_editing = editing == id;
    if (!can_edit and editing == id) editing = null;
    if (was_editing and can_edit) editing_seen = true;
    const focused = ui.focusable(0x10000000 + id, bounds, can_edit);
    if (focused and editing == null) {
        const step: f32 = if (rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT)) 1 else 10;
        if (rl.IsKeyPressed(rl.KEY_LEFT) or rl.IsKeyPressedRepeat(rl.KEY_LEFT)) value.* -= step;
        if (rl.IsKeyPressed(rl.KEY_RIGHT) or rl.IsKeyPressedRepeat(rl.KEY_RIGHT)) value.* += step;
        if (rl.IsKeyPressed(rl.KEY_HOME)) value.* = range[0];
        if (rl.IsKeyPressed(rl.KEY_END)) value.* = range[1];
    }
    if (editing == id and rl.IsKeyPressed(rl.KEY_ESCAPE)) {
        value.* = editing_original;
        editing = null;
    }
    if (editing == id) {
        if (ui.valueBox(bounds, &editing_buffer, value) or rl.IsKeyPressed(rl.KEY_TAB) or
            (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and !ui.hovered(bounds))) editing = null;
    } else {
        var buf: [32]u8 = undefined;
        const text = if (locked) "Lua" else if (value.* <= 0) "Off" else std.mem.printSentinel(&buf, "{d:.0}", .{value.*}, 0) catch unreachable;
        const over = can_edit and ui.hovered(bounds);
        ui.framed(bounds, 3, ui.field, if (over) ui.muted else ui.divider);
        ui.label(text, bounds.x + bounds.width - 8 - ui.textWidth(text, 12), bounds.y + (bounds.height - 12) / 2, 12, if (can_edit) ui.text else ui.faint);
        if (over) {
            ui.requestCursor(rl.MOUSE_CURSOR_IBEAM);
            if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT)) startEditing(id, value.*);
        }
    }
    if (focused and !was_editing and editing == null and rl.IsKeyPressed(rl.KEY_ENTER)) startEditing(id, value.*);
    if (enabled) ui.tooltip(bounds, if (locked) "Controlled by the active Lua scene" else tip);
    controls.constrainScalar(.{ tip, value, .{ range[0], range[1] } });
}

/// A generous hit area around a slim track; drag ownership survives leaving it.
pub fn slider(id: usize, bounds: rl.Rectangle, value: *f32, min: f32, max: f32, enabled: bool, hue: bool) bool {
    // Host and Lua fields register their numeric box; standalone sliders (volume) register here.
    if (id == volume_id and ui.focusable(0x20000000 + id, bounds, enabled) and !ui.typing) {
        const step = (max - min) / (if (rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT)) @as(f32, 1000) else 100);
        if (rl.IsKeyPressed(rl.KEY_LEFT) or rl.IsKeyPressedRepeat(rl.KEY_LEFT)) value.* -= step;
        if (rl.IsKeyPressed(rl.KEY_RIGHT) or rl.IsKeyPressedRepeat(rl.KEY_RIGHT)) value.* += step;
        if (rl.IsKeyPressed(rl.KEY_HOME)) value.* = min;
        if (rl.IsKeyPressed(rl.KEY_END)) value.* = max;
        value.* = std.math.clamp(value.*, min, max);
    }
    const over = enabled and ui.hovered(bounds);
    if (over and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and active_slider == null) {
        active_slider = id;
        editing = null;
    }
    const dragging = active_slider == id;
    if (dragging and rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT) and bounds.width > 0) {
        value.* = min + std.math.clamp((ui.mousePosition().x - bounds.x) / bounds.width, 0, 1) * (max - min);
    }
    if (over or dragging) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
    const ratio = if (max > min) std.math.clamp((value.* - min) / (max - min), 0, 1) else 0;
    const cy = bounds.y + bounds.height / 2;
    if (hue) {
        for (0..6) |i| {
            const x = bounds.x + @as(f32, @floatFromInt(i)) * bounds.width / 6;
            const a = rl.ColorFromHSV(@as(f32, @floatFromInt(i)) * 60, 0.7, 0.92);
            const b = rl.ColorFromHSV(@as(f32, @floatFromInt(i + 1)) * 60, 0.7, 0.92);
            rl.DrawRectangleGradientEx(ui.rect(x, cy - 2, bounds.width / 6 + 1, 4), a, a, b, b);
        }
    } else {
        ui.rounded(ui.rect(bounds.x, cy - 1.5, bounds.width, 3), 1.5, ui.selection);
        if (ratio > 0) ui.rounded(ui.rect(bounds.x, cy - 1.5, @max(3, bounds.width * ratio), 3), 1.5, if (enabled) ui.accent else ui.faint);
    }
    // A white knob with a dark ring stays legible over both track colors.
    const center = rl.Vector2{ .x = bounds.x + ratio * bounds.width, .y = cy };
    const radius: f32 = if (over or dragging) 6.5 else 5.5;
    if (dragging) rl.DrawCircleV(center, 11, rl.Fade(ui.accent, 0.2));
    rl.DrawCircleV(center, radius + 1, ui.hairline);
    rl.DrawCircleV(center, radius, if (enabled or dragging) ui.text else ui.muted);
    return dragging;
}

test "editing survives the frame it starts and clears when unmounted on a later frame" {
    const prev_editing = editing;
    const prev_seen = editing_seen;
    defer {
        editing = prev_editing;
        editing_seen = prev_seen;
    }
    editing = null;
    beginFrame();
    startEditing(5001, 42);
    endFrame();
    try std.testing.expectEqual(@as(?usize, 5001), editing);

    // If the field is not rendered on the next frame, endFrame clears editing.
    beginFrame();
    endFrame();
    try std.testing.expectEqual(@as(?usize, null), editing);
}
