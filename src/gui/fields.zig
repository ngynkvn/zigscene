//! Value rows, live modulation indicators, and sliders shared by every panel,
//! with one slider drag and one numeric edit active at a time.
const std = @import("std");
const rl = @import("raylib");
const State = @import("../editor/State.zig");
const Scene = @import("../scripting/Scene.zig");
const settings = @import("../scripting/settings.zig");
const Signals = @import("../modular/Signals.zig");
const Modulation = @import("../modular/Modulation.zig");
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
pub const signal_base: usize = 8000;
pub const mod_amount_base: usize = 8500;
pub const mod_strip_height: f32 = 66;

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

/// Height consumed by a host setting field, including its inline modulation strip if expanded.
pub fn fieldHeight(value: *f32, scene: *const Scene) f32 {
    const idx = settings.indexOf(value) orelse return geometry.row_height;
    if (scene.owned[idx] or !Modulation.Matrix.isModifiableTarget(idx)) return geometry.row_height;
    return if (Modulation.patch_ui.expanded_target == idx) geometry.row_height + mod_strip_height else geometry.row_height;
}

/// Shared scalar row with numeric editing, keyboard steps, modified dot, reset icon,
/// right-click reset, optional live modulation tick, and slider. Returns true if reset requested.
pub fn scalarRowWithMod(
    id: usize,
    label: [:0]const u8,
    value: *f32,
    range: [2]f32,
    view: rl.Rectangle,
    y: f32,
    hue: bool,
    locked: bool,
    modified: bool,
    live_value: ?f32,
    label_right_reserve: f32,
) bool {
    const visible = ui.overlapsView(view, y, geometry.row_height);
    if ((!visible or locked) and editing == id) editing = null;
    if (locked and active_slider == id) active_slider = null;
    if (!visible and active_slider != id) return false;

    const was_editing = editing == id;
    const row_enabled = visible and !locked;
    if (was_editing and row_enabled) editing_seen = true;
    var fitted_buffer: [256]u8 = undefined;
    ui.label(ui.fitted(label, 13, @max(40, view.width - label_right_reserve), &fitted_buffer), view.x + 8, y + 5, 13, if (locked) ui.faint else ui.secondary);
    if (row_enabled) ui.tooltip(ui.rect(view.x, y, @max(40, view.width - label_right_reserve + 10), 24), label);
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
    _ = sliderWithMod(id, ui.rect(view.x + 8, y + geometry.slider_top, view.width - 16, geometry.slider_height), value, range[0], range[1], row_enabled, hue, live_value);
    controls.constrainScalar(.{ label, value, .{ range[0], range[1] } });
    return reset_requested;
}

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
    return scalarRowWithMod(id, label, value, range, view, y, hue, locked, modified, null, 116);
}

/// Host setting row backed by the settings registry (non-visual or without inline mod strip).
pub fn field(id: usize, label: [:0]const u8, value: *f32, range: [2]f32, view: rl.Rectangle, y: f32, hue: bool) void {
    const locked = if (script) |scene| State.locked(value, scene) else false;
    const modified = State.changed(value);
    if (scalarRow(id, label, value, range, view, y, hue, locked, modified)) {
        if (script) |scene| State.reset(value, scene);
    }
}

/// Visual host setting row with live modulation badge, animated track indicator, and
/// collapsible inline modulation strip. Returns the vertical height consumed.
pub fn fieldWithMod(id: usize, label: [:0]const u8, value: *f32, range: [2]f32, view: rl.Rectangle, y: f32, hue: bool) f32 {
    const locked = if (script) |scene| State.locked(value, scene) else false;
    const modified = State.changed(value);
    const setting_idx = settings.indexOf(value);
    const can_mod = !locked and setting_idx != null and Modulation.Matrix.isModifiableTarget(setting_idx.?);
    const live_val = if (can_mod) Modulation.matrix.effectiveForPointer(value) else null;

    // Draw the compact modulation patch badge before right-click reset checks on the row.
    var badge_consumed_right = false;
    if (can_mod) {
        const idx = setting_idx.?;
        const badge = ui.rect(view.x + view.width - 128, y + 2, 24, 20);
        const visible = ui.overlapsView(view, y, geometry.row_height);
        const primary = Modulation.matrix.primaryRouteForPointer(value);
        const expanded = Modulation.patch_ui.expanded_target == idx;
        const armed = Modulation.patch_ui.armed_channel != null;
        const badge_label: [:0]const u8 = if (primary) |r| r.channel.shortTag() else "~";
        const over_badge = visible and ui.hovered(badge);
        if (over_badge and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT)) {
            Modulation.matrix.removeForTarget(idx);
            if (expanded) Modulation.patch_ui.expanded_target = null;
            badge_consumed_right = true;
        }
        const active_style = primary != null or expanded;
        const bg = if (armed and over_badge) ui.accent else if (active_style) ui.accent_soft else if (over_badge) ui.raised else ui.field;
        const border_col = if (armed or active_style) ui.accent else if (over_badge) ui.muted else ui.divider;
        const ink = if (armed and over_badge) ui.on_accent else if (active_style) ui.accent else ui.muted;
        ui.framed(badge, 3, bg, border_col);
        ui.centered(badge_label, badge, 10, ink);
        if (over_badge) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (visible) {
            const tip: [:0]const u8 = if (armed)
                "Click to patch armed signal here"
            else if (primary != null)
                "Edit modulation (right-click to clear)"
            else
                "Modulate with a live audio/LFO signal";
            ui.tooltip(badge, tip);
        }
        var id_buf: [32]u8 = undefined;
        const stable_name = std.mem.printSentinel(&id_buf, "mod_{d}", .{idx}, 0) catch "mod";
        if (ui.activate(badge, stable_name, visible)) {
            editing = null;
            if (Modulation.patch_ui.armed_channel) |ch| {
                _ = Modulation.matrix.setTargetRoute(idx, ch, 0.25, false);
                Modulation.patch_ui.expanded_target = idx;
                Modulation.patch_ui.armed_channel = null;
            } else {
                Modulation.patch_ui.expanded_target = if (expanded) null else idx;
            }
        }
    }

    const reset_req = scalarRowWithMod(id, label, value, range, view, y, hue, locked, modified, live_val, if (can_mod) 144 else 116);
    if (reset_req and !badge_consumed_right) {
        if (script) |scene| State.reset(value, scene);
    }

    if (can_mod and Modulation.patch_ui.expanded_target == setting_idx.?) {
        drawModStrip(setting_idx.?, view, y + geometry.row_height);
        return geometry.row_height + mod_strip_height;
    }
    return geometry.row_height;
}

fn drawModStrip(setting_idx: usize, view: rl.Rectangle, y: f32) void {
    const strip = ui.rect(view.x + 4, y + 2, view.width - 8, mod_strip_height - 6);
    if (!ui.overlapsView(view, strip.y, strip.height)) return;
    ui.framed(strip, 4, ui.well, ui.divider);

    const route_idx = Modulation.matrix.findByTarget(setting_idx);
    const active_ch: ?Signals.Channel = if (route_idx) |ri| Modulation.matrix.routes[ri].channel else null;

    // Row 1: quick signal source selector chips
    const quick = [_]Signals.Channel{ .bass, .mid, .high, .energy, .pulse, .lfo1, .lfo2, .env1, .env2 };
    const pad: f32 = 4;
    const chip_w = (strip.width - pad * 2 - @as(f32, @floatFromInt(quick.len - 1)) * 2) / @as(f32, @floatFromInt(quick.len));
    for (quick, 0..) |ch, i| {
        const cx = strip.x + pad + @as(f32, @floatFromInt(i)) * (chip_w + 2);
        const chip = ui.rect(cx, strip.y + 4, chip_w, 20);
        const sel = active_ch == ch;
        const over = ui.hovered(chip);
        ui.framed(chip, 3, if (sel) ui.accent_soft else if (over) ui.raised else ui.control, if (sel) ui.accent else ui.divider);
        ui.centered(ch.shortTag(), chip, 9, if (sel) ui.accent else ui.text);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        ui.tooltip(chip, ch.label());
        var name_buf: [24]u8 = undefined;
        const chip_name = std.mem.printSentinel(&name_buf, "mch_{d}_{d}", .{ setting_idx, i }, 0) catch "mch";
        if (ui.activate(chip, chip_name, true)) {
            const amt: f32 = if (route_idx) |ri| Modulation.matrix.routes[ri].amount else 0.25;
            const inv: bool = if (route_idx) |ri| Modulation.matrix.routes[ri].invert else false;
            _ = Modulation.matrix.setTargetRoute(setting_idx, ch, amt, inv);
        }
    }

    // Row 2: depth slider, enable, invert, clear
    const row_y = strip.y + 30;
    if (Modulation.matrix.findByTarget(setting_idx)) |ri| {
        const route = &Modulation.matrix.routes[ri];
        var pct_buf: [24]u8 = undefined;
        const pct: i32 = @intFromFloat(@round(route.amount * 100));
        const sign: []const u8 = if (pct > 0) "+" else "";
        const pct_label = std.mem.printSentinel(&pct_buf, "{s}{d}%", .{ sign, pct }, 0) catch "0%";
        ui.label(pct_label, strip.x + 6, row_y + 5, 11, if (route.enabled) ui.accent else ui.muted);
        const slider_x = strip.x + 48;
        const clear_w: f32 = 22;
        const inv_w: f32 = 28;
        const on_w: f32 = 28;
        const slider_w = @max(32, strip.width - 54 - on_w - inv_w - clear_w - 14);
        _ = slider(mod_amount_base, ui.rect(slider_x, row_y + 2, slider_w, 18), &route.amount, -1.0, 1.0, route.enabled, false);
        route.amount = Modulation.Route.clampedAmount(route.amount);
        const on_rect = ui.rect(slider_x + slider_w + 4, row_y, on_w, 22);
        if (ui.buttonWithId(on_rect, if (route.enabled) "On" else "Off", 0x30000300, route.enabled, true)) {
            route.enabled = !route.enabled;
        }
        ui.tooltip(on_rect, "Enable or bypass this modulation");
        const inv_rect = ui.rect(on_rect.x + on_w + 4, row_y, inv_w, 22);
        if (ui.buttonWithId(inv_rect, "Inv", 0x30000301, route.invert, route.enabled)) route.invert = !route.invert;
        ui.tooltip(inv_rect, "Invert signal polarity");
        const clr_rect = ui.rect(inv_rect.x + inv_w + 4, row_y, clear_w, 22);
        if (ui.iconButton(clr_rect, .close, "Remove modulation", false, true)) {
            Modulation.matrix.removeForTarget(setting_idx);
            Modulation.patch_ui.expanded_target = null;
        }
    } else {
        ui.label("Pick a signal above to modulate this parameter.", strip.x + 8, row_y + 5, 11, ui.muted);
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

pub fn slider(id: usize, bounds: rl.Rectangle, value: *f32, min: f32, max: f32, enabled: bool, hue: bool) bool {
    return sliderWithMod(id, bounds, value, min, max, enabled, hue, null);
}

/// A generous hit area around a slim track; drag ownership survives leaving it.
pub fn sliderWithMod(id: usize, bounds: rl.Rectangle, value: *f32, min: f32, max: f32, enabled: bool, hue: bool, live_value: ?f32) bool {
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
    // Live animated modulation span + real-time value marker.
    if (live_value) |live| if (max > min) {
        const live_ratio = std.math.clamp((live - min) / (max - min), 0, 1);
        const base_x = bounds.x + ratio * bounds.width;
        const live_x = bounds.x + live_ratio * bounds.width;
        const left = @min(base_x, live_x);
        const span = @abs(live_x - base_x);
        if (span > 0.5) ui.rounded(ui.rect(left, cy - 2.5, span, 5), 2, rl.Fade(ui.accent_hover, 0.6));
        rl.DrawCircleV(.{ .x = live_x, .y = cy }, 3.2, ui.accent_hover);
    };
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
