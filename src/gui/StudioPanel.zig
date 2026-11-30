//! Unified Layers inspector (scene stack, live CHOP signals, search, rich HSV swatches,
//! Lua params) and Looks library (starters, Lua scenes, presets, live cues).
const std = @import("std");
const rl = @import("raylib");
const ui = @import("theme.zig");
const fields = @import("fields.zig");
const geometry = @import("geometry.zig");
const config = @import("../core/config.zig");
const settings = @import("../scripting/settings.zig");
const State = @import("../editor/State.zig");
const Presets = @import("../editor/Presets.zig");
const Looks = @import("../editor/Looks.zig");
const Scene = @import("../scripting/Scene.zig");
const Signals = @import("../modular/Signals.zig");
const Modulation = @import("../modular/Modulation.zig");
const GraphMod = @import("../graph/Graph.zig");
const ScriptPanel = @import("ScriptPanel.zig");
const Highlight = @import("../graphics/Highlight.zig");
const Element = Highlight.Element;

pub const Target = union(enum) {
    layer: Element,
    post_fx,
    motion,
    signals,
    lua,

    pub fn eql(a: Target, b: Target) bool {
        return std.meta.eql(a, b);
    }
};

pub const TextFocus = enum { none, preset_name, search };

pub const PanelState = struct {
    active_text: TextFocus = .none,
    name_buffer: [64]u8 = initName(),
    search: [64]u8 = @splat(0),
    selected_preset: ?usize = null,
    selected: Target = .{ .layer = .halo },
    expanded_color: ?usize = firstColorFor(.halo),
    collapsed_shape: bool = false,
    collapsed_color: bool = false,
    notice: [:0]const u8 = "",
    color_notice: [:0]const u8 = "",
};

pub var state: PanelState = .{};

pub fn resetWorkspace() void {
    state = .{};
    Modulation.patch_ui.reset();
}

pub fn editingText() bool {
    return state.active_text != .none;
}

pub fn stopTextEditing() void {
    state.active_text = .none;
}

pub fn selectLayer(element: Element) void {
    state.selected = .{ .layer = element };
    state.search = @splat(0);
    state.expanded_color = firstColorFor(element);
    fields.editing = null;
    Modulation.patch_ui.expanded_target = null;
}

pub fn selectLua() void {
    state.selected = .lua;
    state.search = @splat(0);
    fields.editing = null;
    Modulation.patch_ui.expanded_target = null;
}

/// Keep the Layers inspector from staying stranded on `.lua` after a script unloads.
pub fn syncSelection(scene: *const Scene) void {
    if (state.selected == .lua and !showLuaRow(scene)) {
        for (Element.all) |layer| {
            if (layer.enabled().*) {
                selectLayer(layer);
                return;
            }
        }
        selectLayer(.halo);
    }
}

const V = config.Visualizer;
pub const ColorEntry = struct { name: [:0]const u8, short: [:0]const u8, h: *f32, s: *f32, v: *f32, element: Element };
fn colorEntry(name: [:0]const u8, short: [:0]const u8, vector: *@import("../ext/vector.zig").Vector3, element: Element) ColorEntry {
    return .{ .name = name, .short = short, .h = &vector.x, .s = &vector.y, .v = &vector.z, .element = element };
}

pub const colors = [_]ColorEntry{
    colorEntry("Lines / Primary", "Primary", &V.WaveFormLine.color1, .wave_lines),
    colorEntry("Lines / Secondary", "Secondary", &V.WaveFormLine.color2, .wave_lines),
    colorEntry("Bars / Primary", "Primary", &V.WaveFormBar.color1, .wave_bars),
    colorEntry("Bars / Secondary", "Secondary", &V.WaveFormBar.color2, .wave_bars),
    colorEntry("Bars / Trail", "Trail", &V.WaveFormBar.trail_color, .wave_bars),
    colorEntry("Bubble / Primary", "Primary", &V.Bubble.color1, .bubble),
    colorEntry("Bubble / Secondary", "Secondary", &V.Bubble.color2, .bubble),
    .{ .name = "Halo", .short = "Halo color", .h = &V.Halo.hue, .s = &V.Halo.saturation, .v = &V.Halo.brightness, .element = .halo },
    colorEntry("Spectrum / Tips", "Tips", &V.Spectrum.color1, .spectrum),
    colorEntry("Spectrum / Body", "Body", &V.Spectrum.color2, .spectrum),
};

fn firstColorFor(element: Element) ?usize {
    for (colors, 0..) |entry, i| if (entry.element == element) return i;
    return null;
}

fn hasColors(element: Element) bool {
    return firstColorFor(element) != null;
}

fn initName() [64]u8 {
    var result: [64]u8 = @splat(0);
    @memcpy(result[0..7], "My look");
    return result;
}

fn button(view: rl.Rectangle, x: f32, y: f32, width: f32, label: [:0]const u8, selected: bool, enabled: bool) bool {
    return ui.button(ui.rect(x, y, width, 28), label, selected, enabled and ui.overlapsView(view, y, 28));
}

fn textInput(view: rl.Rectangle, y: f32, buffer: []u8, kind: TextFocus) void {
    const bounds = ui.rect(view.x + 4, y, view.width - 8, 28);
    if (!ui.overlapsView(view, y, 28)) {
        if (state.active_text == kind) state.active_text = .none;
        return;
    }
    const active = state.active_text == kind;
    if (active and rl.IsKeyPressed(rl.KEY_ESCAPE)) state.active_text = .none;
    if (ui.textBox(bounds, buffer, state.active_text == kind)) {
        state.active_text = if (state.active_text == kind) .none else kind;
    }
    if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and !ui.hovered(bounds) and state.active_text == kind) {
        state.active_text = .none;
    }
}

fn isLayerOwned(pointer: *bool, scene: *const Scene) bool {
    for (settings.entries, scene.owned) |entry, owned| {
        if (entry.target == .boolean and entry.target.boolean == pointer and owned) return true;
    }
    return false;
}

fn setLayerVisibility(pointer: *bool, value: bool, scene: *const Scene) void {
    if (isLayerOwned(pointer, scene)) return;
    pointer.* = value;
}

pub fn loadPreset(scene: *Scene, index: usize) bool {
    if (index >= Presets.store.len) return false;
    const item = &Presets.store.items[index];
    item.apply(scene) catch {
        state.notice = "Scene unavailable. Current look kept.";
        return false;
    };
    state.selected_preset = index;
    state.name_buffer = item.name_buffer;
    state.notice = "Loaded. Undo returns to your previous look.";
    state.active_text = .none;
    Element.solo = null;
    Modulation.patch_ui.reset();
    if (scene.runtime != null and !scene.usesBuiltin()) state.selected = .lua else syncSelection(scene);
    return true;
}

pub fn cueShortcuts(scene: *Scene, number_keys: bool) void {
    for (Presets.store.cues, 0..) |assignment, slot| {
        const offset: c_int = @intCast(slot);
        if (!rl.IsKeyPressed(rl.KEY_F1 + offset) and !(number_keys and rl.IsKeyPressed(rl.KEY_ONE + offset))) continue;
        const index = assignment orelse continue;
        if (!loadPreset(scene, index)) State.history.notice = "Cue unavailable. Current look kept.";
        break;
    }
}

// --- Unified Layers & Inspector ---

const stack_row_h: f32 = 28;
const stack_row_step: f32 = 30;
const armed_banner_h: f32 = 34;
const expanded_color_base_h: f32 = 64;

fn showLuaRow(scene: *const Scene) bool {
    return scene.runtime != null or scene.canReload() or scene.errorMessage().len > 0;
}

fn stackSectionHeight(scene: *const Scene) f32 {
    var h: f32 = 34; // heading + Show/Hide all
    if (showLuaRow(scene)) h += stack_row_step + 4;
    if (!scene.usesBuiltin()) h += 20; // "Replaced by Lua scene" note
    h += @as(f32, @floatFromInt(Element.all.len)) * stack_row_step;
    h += 10; // divider
    h += 3 * stack_row_step; // Post FX + Audio & Motion + Signals (CHOP)
    h += 12; // spacing
    if (Modulation.patch_ui.armed_channel != null) h += armed_banner_h;
    return h;
}

fn isColorSetting(entry: settings.Setting) bool {
    if (entry.target != .scalar) return false;
    const ptr = entry.target.scalar;
    for (colors) |entry_color| {
        if (ptr == entry_color.h or ptr == entry_color.s or ptr == entry_color.v) return true;
    }
    return false;
}

fn settingElement(name: []const u8) ?Element {
    for (Element.all) |layer| {
        if (std.mem.startsWith(u8, name, layer.prefix())) return layer;
    }
    return null;
}

fn matchesTargetScalar(entry: settings.Setting, target: Target) bool {
    if (entry.target != .scalar or !entry.visual()) return false;
    return switch (target) {
        .layer => |layer| std.mem.startsWith(u8, entry.name, layer.prefix()) and !isColorSetting(entry),
        .post_fx => std.mem.startsWith(u8, entry.name, "shader."),
        .motion => std.mem.startsWith(u8, entry.name, "motion.") or std.mem.startsWith(u8, entry.name, "audio."),
        .signals, .lua => false,
    };
}

fn friendlyName(entry: settings.Setting, buffer: *[96]u8, include_group: bool) [:0]const u8 {
    if (!include_group) {
        if (entry.label) |label| return label;
    } else {
        if (settingElement(entry.name)) |layer| {
            if (entry.label) |label| return std.mem.printSentinel(buffer, "{s}: {s}", .{ layer.info().short, label }, 0) catch label;
        }
        if (std.mem.startsWith(u8, entry.name, "shader.")) {
            if (entry.label) |label| return std.mem.printSentinel(buffer, "Post FX: {s}", .{label}, 0) catch label;
        }
        if (std.mem.startsWith(u8, entry.name, "motion.") or std.mem.startsWith(u8, entry.name, "audio.")) {
            if (entry.label) |label| return std.mem.printSentinel(buffer, "Motion: {s}", .{label}, 0) catch label;
        }
    }
    for (colors) |entry_color| {
        for ([_]*f32{ entry_color.h, entry_color.s, entry_color.v }, [_][]const u8{ "hue", "saturation", "brightness" }) |pointer, suffix| {
            if (entry.target == .scalar and entry.target.scalar == pointer) {
                const name = if (include_group) entry_color.name else entry_color.short;
                return std.mem.printSentinel(buffer, "{s} {s}", .{ name, suffix }, 0) catch unreachable;
            }
        }
    }
    return std.mem.printSentinel(buffer, "{s}", .{entry.name}, 0) catch unreachable;
}

fn matchesSearch(entry: settings.Setting, query: []const u8) bool {
    if (entry.target != .scalar or !entry.visual()) return false;
    var buffer: [96]u8 = undefined;
    return std.ascii.findIgnoreCase(entry.name, query) != null or
        std.ascii.findIgnoreCase(friendlyName(entry, &buffer, true), query) != null;
}

fn colorExpandedHeight(entry: ColorEntry, scene: *const Scene) f32 {
    return fields.fieldHeight(entry.h, scene) +
        fields.fieldHeight(entry.s, scene) +
        fields.fieldHeight(entry.v, scene) +
        expanded_color_base_h;
}

fn signalsInspectorHeight() f32 {
    var h: f32 = 28; // Live channels heading
    h += @as(f32, @floatFromInt(Signals.Channel.count)) * 30;
    h += 14 + 28; // LFOs heading
    h += 2 * (34 + geometry.row_height); // 2 LFOs (shape row + rate slider)
    h += 10 + 28; // Envelopes heading
    h += 2 * (34 + 3 * geometry.row_height); // 2 Envelopes (source row + gain/attack/release)
    h += 14 + 28; // Active patches heading
    h += if (Modulation.matrix.len == 0) 26 else @as(f32, @floatFromInt(Modulation.matrix.len)) * 54;
    return h + 16;
}

pub fn layersHeight(scene: *Scene, width: f32) f32 {
    var h = stackSectionHeight(scene);
    // Search input
    h += 38;
    const query = std.mem.sliceTo(&state.search, 0);
    if (query.len > 0) {
        h += 28;
        var matched: usize = 0;
        for (settings.entries) |entry| if (matchesSearch(entry, query)) {
            h += fields.fieldHeight(entry.target.scalar, scene);
            matched += 1;
        };
        if (matched == 0) h += 28;
        return h + 16;
    }

    // Inspector header + reset
    h += 36;
    switch (state.selected) {
        .lua => {
            h += ScriptPanel.inspectorHeight(scene, width);
        },
        .signals => {
            h += signalsInspectorHeight();
        },
        .post_fx, .motion => {
            for (settings.entries) |entry| if (matchesTargetScalar(entry, state.selected)) {
                h += fields.fieldHeight(entry.target.scalar, scene);
            };
            if (state.selected == .post_fx) h += 24;
        },
        .layer => |layer| {
            // Shape / properties section
            h += 34;
            if (!state.collapsed_shape) {
                for (settings.entries) |entry| if (matchesTargetScalar(entry, state.selected)) {
                    h += fields.fieldHeight(entry.target.scalar, scene);
                };
            }
            // Rich HSV color section (only for layers that have colors)
            if (hasColors(layer)) {
                h += 34;
                if (!state.collapsed_color) {
                    for (colors, 0..) |entry, i| {
                        if (entry.element != layer) continue;
                        h += 36;
                        if (state.expanded_color == i) h += colorExpandedHeight(entry, scene);
                    }
                }
            }
        },
    }
    return h + 20;
}

/// Scoped hover highlight: only highlights the exact layer row or active layer controls,
/// never when hovering global Post FX, Motion, Signals, Lua, Search, or empty panel space.
pub fn layersElementAt(scene: *const Scene, view: rl.Rectangle, scroll: f32, mouse: rl.Vector2, dragging: ?usize) ?Element {
    if (dragging) |id| {
        if (id >= fields.color_base and id < fields.color_base + colors.len * 3) {
            return colors[(id - fields.color_base) / 3].element;
        }
        if (id >= fields.inspector_base and id < fields.inspector_base + settings.entries.len) {
            return settingElement(settings.entries[id - fields.inspector_base].name);
        }
        return null;
    }
    if (!rl.CheckCollisionPointRec(mouse, view)) return null;

    // 1. Check the compact Scene stack layer rows
    var y = view.y - scroll + 34;
    if (showLuaRow(scene)) y += stack_row_step + 4;
    if (!scene.usesBuiltin()) y += 20;
    for (Element.all) |layer| {
        if (rl.CheckCollisionPointRec(mouse, ui.rect(view.x, y, view.width, stack_row_h))) return layer;
        y += stack_row_step;
    }

    // 2. Check inspector content below search input
    const inspector_top = view.y - scroll + stackSectionHeight(scene) + 38;
    const query = std.mem.sliceTo(&state.search, 0);
    if (query.len > 0) {
        var row_y = inspector_top + 28;
        for (settings.entries) |entry| {
            if (!matchesSearch(entry, query)) continue;
            const rh = fields.fieldHeight(entry.target.scalar, scene);
            if (rl.CheckCollisionPointRec(mouse, ui.rect(view.x, row_y, view.width, rh))) {
                return settingElement(entry.name);
            }
            row_y += rh;
        }
        return null;
    }

    const layer = switch (state.selected) {
        .layer => |elem| elem,
        else => return null,
    };
    // Highlight only within the actual control bounds of the selected layer, not trailing empty space.
    var body_y = inspector_top + 36;
    const body_start = body_y;
    body_y += 34;
    if (!state.collapsed_shape) {
        for (settings.entries) |entry| if (matchesTargetScalar(entry, state.selected)) {
            body_y += fields.fieldHeight(entry.target.scalar, scene);
        };
    }
    if (hasColors(layer)) {
        body_y += 34;
        if (!state.collapsed_color) {
            for (colors, 0..) |entry, i| {
                if (entry.element != layer) continue;
                body_y += 36;
                if (state.expanded_color == i) body_y += colorExpandedHeight(entry, scene);
            }
        }
    }
    if (mouse.y >= body_start and mouse.y < body_y) return layer;
    return null;
}

pub fn drawLayers(scene: *Scene, view: rl.Rectangle, scroll: f32) void {
    syncSelection(scene);
    var y = view.y - scroll;
    const actions_visible = ui.overlapsView(view, y, 30);
    ui.heading("Scene stack", view.x + 4, y + 6, view.width - 144);
    if (ui.ghostButton(ui.rect(view.x + view.width - 134, y + 3, 64, 24), "Show all", false, actions_visible and scene.usesBuiltin())) {
        for (Element.all) |layer| setLayerVisibility(layer.enabled(), true, scene);
    }
    if (ui.ghostButton(ui.rect(view.x + view.width - 66, y + 3, 66, 24), "Hide all", false, actions_visible and scene.usesBuiltin())) {
        for (Element.all) |layer| setLayerVisibility(layer.enabled(), false, scene);
    }
    y += 34;

    if (showLuaRow(scene)) {
        const bounds = ui.rect(view.x, y, view.width, stack_row_h);
        const visible = ui.overlapsView(view, y, stack_row_h);
        const is_sel = state.selected == .lua;
        const over = visible and ui.hovered(bounds);
        ui.rowFill(bounds, is_sel, over);
        const badge_text: [:0]const u8 = if (scene.errorMessage().len > 0) "ERR" else "LUA";
        const badge = ui.rect(bounds.x + 6, bounds.y + 6, 30, 16);
        ui.framed(badge, 3, if (scene.errorMessage().len > 0) ui.well else ui.accent_soft, if (scene.errorMessage().len > 0) ui.danger else ui.accent);
        ui.centered(badge_text, badge, 10, if (scene.errorMessage().len > 0) ui.danger else ui.accent);
        var name_buf: [256]u8 = undefined;
        ui.label(ui.fitted(scene.name(), 13, bounds.width - 48, &name_buf), bounds.x + 42, bounds.y + 7, 13, ui.text);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(bounds, "Lua scene", visible)) selectLua();
        y += stack_row_step + 4;
    }

    const builtin_active = scene.usesBuiltin();
    if (!builtin_active) {
        ui.label("Built-in layers paused while Lua replaces scene", view.x + 6, y + 2, 11, ui.muted);
        y += 20;
    }

    for (Element.all) |layer| {
        const info = layer.info();
        const shown = layer.enabled().*;
        const soloed = Element.solo == layer;
        const owned = isLayerOwned(layer.enabled(), scene);
        const bounds = ui.rect(view.x, y, view.width, stack_row_h);
        const visible = ui.overlapsView(view, y, stack_row_h);
        const eye_rect = ui.rect(bounds.x + 2, bounds.y + 2, 24, 24);
        const solo_rect = ui.rect(bounds.x + bounds.width - 28, bounds.y + 3, 24, 22);
        const body_rect = ui.rect(bounds.x + 30, bounds.y, bounds.width - 62, stack_row_h);
        const is_sel = state.selected.eql(.{ .layer = layer });
        const over_eye = visible and ui.hovered(eye_rect);
        const over_solo = visible and ui.hovered(solo_rect);
        const over_row = visible and ui.hovered(bounds) and !over_eye and !over_solo;

        ui.rowFill(bounds, is_sel, over_row);
        const eye_tip: [:0]const u8 = if (owned) "Controlled by Lua" else if (shown) "Hide layer" else "Show layer";
        if (ui.iconButton(eye_rect, if (shown) .eye else .eye_off, "Show or hide layer", false, visible and !owned and builtin_active)) {
            setLayerVisibility(layer.enabled(), !shown, scene);
        }
        if (visible) ui.tooltip(eye_rect, eye_tip);
        const label_color = if (!builtin_active) ui.faint else if (shown or soloed) ui.text else ui.muted;
        ui.label(info.title, body_rect.x + 2, bounds.y + 7, 13, label_color);
        if (owned) {
            const lua_w = ui.textWidth("Lua", 10);
            ui.label("Lua", solo_rect.x - lua_w - 6, bounds.y + 9, 10, ui.faint);
        }
        if (ui.ghostButton(solo_rect, "S", soloed, visible and builtin_active)) {
            Element.solo = if (soloed) null else layer;
        }
        if (visible) ui.tooltip(solo_rect, if (soloed) "Exit solo" else "Solo this layer");
        if (over_row) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(body_rect, info.title, visible)) {
            selectLayer(layer);
        }
        y += stack_row_step;
    }

    ui.hline(view.x + 4, y + 4, view.width - 8, ui.divider);
    y += 10;

    // Pipeline / global rows: Post FX, Audio & Motion, Signals (CHOP)
    var route_buf: [32]u8 = undefined;
    const sig_hint: [:0]const u8 = if (Modulation.matrix.len > 0)
        std.mem.printSentinel(&route_buf, "{d} patched", .{Modulation.matrix.len}, 0) catch "patched"
    else
        "Live audio & LFOs";
    const globals = .{
        .{ Target.post_fx, "Post FX", "Chroma, noise & alpha", false },
        .{ Target.motion, "Audio & motion", "Envelope, beat & smoothing", false },
        .{ Target.signals, "Signals (CHOP)", sig_hint, Modulation.matrix.len > 0 },
    };
    inline for (globals) |item| {
        const bounds = ui.rect(view.x, y, view.width, stack_row_h);
        const visible = ui.overlapsView(view, y, stack_row_h);
        const is_sel = state.selected.eql(item[0]);
        const over = visible and ui.hovered(bounds);
        ui.rowFill(bounds, is_sel, over);
        ui.label(item[1], bounds.x + 10, bounds.y + 7, 13, ui.text);
        var hint_buf: [256]u8 = undefined;
        const name_w = ui.textWidth(item[1], 13) + 18;
        if (bounds.width - name_w > 54) {
            ui.label(ui.fitted(item[2], 11, bounds.width - name_w - 8, &hint_buf), bounds.x + name_w, bounds.y + 9, 11, if (item[3]) ui.accent else ui.muted);
        }
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(bounds, item[1], visible)) {
            state.selected = item[0];
            state.search = @splat(0);
            fields.editing = null;
            Modulation.patch_ui.expanded_target = null;
        }
        y += stack_row_step;
    }
    y += 12;

    // Armed signal patching banner
    if (Modulation.patch_ui.armed_channel) |armed| {
        const banner = ui.rect(view.x + 2, y, view.width - 4, 28);
        const vis = ui.overlapsView(view, y, 28);
        ui.framed(banner, 4, ui.accent_soft, ui.accent);
        var msg_buf: [96]u8 = undefined;
        var fit_buf: [256]u8 = undefined;
        const msg = std.mem.printSentinel(&msg_buf, "Patch {s}: click any ~ badge", .{armed.label()}, 0) catch "Patching";
        ui.label(ui.fitted(msg, 11, banner.width - 62, &fit_buf), banner.x + 8, banner.y + 8, 11, ui.accent);
        if (ui.ghostButton(ui.rect(banner.x + banner.width - 52, banner.y + 3, 48, 22), "Cancel", false, vis)) {
            Modulation.patch_ui.armed_channel = null;
        }
        y += armed_banner_h;
    }

    // Cross-layer parameter search
    textInput(view, y, &state.search, .search);
    if (state.search[0] == 0 and state.active_text != .search) ui.label("Search all parameters...", view.x + 12, y + 7, 12, ui.faint);
    if (ui.overlapsView(view, y, 28)) ui.icon(.search, .{ .x = view.x + view.width - 18, .y = y + 14 }, ui.muted);
    y += 38;

    const query = std.mem.sliceTo(&state.search, 0);
    if (query.len > 0) {
        ui.heading("Matching parameters", view.x + 4, y + 4, view.width - 8);
        y += 28;
        var count: usize = 0;
        for (settings.entries, 0..) |entry, i| {
            if (!matchesSearch(entry, query)) continue;
            var label_buf: [96]u8 = undefined;
            const hue = std.mem.endsWith(u8, entry.name, ".h") or std.mem.eql(u8, entry.name, "halo.hue");
            y += fields.fieldWithMod(fields.inspector_base + i, friendlyName(entry, &label_buf, true), entry.target.scalar, .{ @floatCast(entry.min), @floatCast(entry.max) }, view, y, hue);
            count += 1;
        }
        if (count == 0) ui.label("No matching parameters.", view.x + 6, y + 4, 12, ui.muted);
        return;
    }

    // Selected item inspector header
    const header_title: [:0]const u8 = switch (state.selected) {
        .layer => |layer| layer.info().title,
        .post_fx => "Post FX",
        .motion => "Audio & motion",
        .signals => "Signals (CHOP)",
        .lua => "Lua script",
    };
    const show_reset = state.selected != .lua;
    ui.heading(header_title, view.x + 4, y + 6, view.width - (if (show_reset) @as(f32, 66) else 8));
    if (show_reset and ui.ghostButton(ui.rect(view.x + view.width - 56, y + 3, 56, 24), "Reset", false, ui.overlapsView(view, y + 3, 24))) {
        fields.editing = null;
        switch (state.selected) {
            .layer => |layer| {
                for (settings.entries, 0..) |entry, i| {
                    if (entry.target == .scalar and std.mem.startsWith(u8, entry.name, layer.prefix()) and !scene.owned[i]) {
                        entry.set(State.defaults[i]);
                    }
                }
            },
            .post_fx => State.resetPrefix("shader.", scene),
            .motion => {
                State.resetPrefix("motion.", scene);
                for (settings.entries, 0..) |entry, i| {
                    if (entry.visual() and std.mem.startsWith(u8, entry.name, "audio.") and !scene.owned[i]) entry.set(State.defaults[i]);
                }
            },
            .signals => {
                Modulation.matrix.clear();
                Signals.bus.resetConfig();
                Modulation.patch_ui.reset();
            },
            .lua => {},
        }
    }
    y += 36;

    switch (state.selected) {
        .lua => {
            _ = ScriptPanel.drawInspector(scene, view, y);
        },
        .signals => {
            drawSignalsInspector(view, y);
        },
        .post_fx => {
            for (settings.entries, 0..) |entry, i| {
                if (!matchesTargetScalar(entry, .post_fx)) continue;
                var label_buf: [96]u8 = undefined;
                y += fields.fieldWithMod(fields.inspector_base + i, friendlyName(entry, &label_buf, false), entry.target.scalar, .{ @floatCast(entry.min), @floatCast(entry.max) }, view, y, false);
            }
            ui.label("Background opacity resets to 1.0 on normal launch.", view.x + 6, y + 4, 11, ui.muted);
        },
        .motion => {
            for (settings.entries, 0..) |entry, i| {
                if (!matchesTargetScalar(entry, .motion)) continue;
                var label_buf: [96]u8 = undefined;
                y += fields.fieldWithMod(fields.inspector_base + i, friendlyName(entry, &label_buf, false), entry.target.scalar, .{ @floatCast(entry.min), @floatCast(entry.max) }, view, y, false);
            }
        },
        .layer => |layer| {
            // Shape / properties disclosure
            const shape_vis = ui.overlapsView(view, y, 28);
            if (ui.disclosure(ui.rect(view.x, y, view.width - 62, 28), "Properties", !state.collapsed_shape, shape_vis)) {
                state.collapsed_shape = !state.collapsed_shape;
                fields.editing = null;
            }
            if (ui.ghostButton(ui.rect(view.x + view.width - 56, y + 2, 56, 24), "Reset", false, shape_vis)) {
                fields.editing = null;
                for (settings.entries, 0..) |entry, i| if (matchesTargetScalar(entry, state.selected) and !scene.owned[i]) entry.set(State.defaults[i]);
            }
            ui.hline(view.x, y + 31, view.width, ui.divider);
            y += 34;
            if (!state.collapsed_shape) {
                for (settings.entries, 0..) |entry, i| {
                    if (!matchesTargetScalar(entry, state.selected)) continue;
                    var label_buf: [96]u8 = undefined;
                    y += fields.fieldWithMod(fields.inspector_base + i, friendlyName(entry, &label_buf, false), entry.target.scalar, .{ @floatCast(entry.min), @floatCast(entry.max) }, view, y, false);
                }
            }

            // Rich HSV Color + Swatches disclosure (only if this layer has colors)
            if (hasColors(layer)) {
                const col_vis = ui.overlapsView(view, y, 28);
                if (ui.disclosure(ui.rect(view.x, y, view.width - 62, 28), "Color & swatches", !state.collapsed_color, col_vis)) {
                    state.collapsed_color = !state.collapsed_color;
                    fields.editing = null;
                }
                if (ui.ghostButton(ui.rect(view.x + view.width - 56, y + 2, 56, 24), "Reset", false, col_vis)) {
                    fields.editing = null;
                    for (settings.entries, 0..) |entry, i| {
                        if (std.mem.startsWith(u8, entry.name, layer.prefix()) and isColorSetting(entry) and !scene.owned[i]) {
                            entry.set(State.defaults[i]);
                        }
                    }
                }
                ui.hline(view.x, y + 31, view.width, ui.divider);
                y += 34;
                if (!state.collapsed_color) {
                    y = drawLayerColors(scene, layer, view, y);
                }
            }
        },
    }
}

pub fn drawSparkline(bounds: rl.Rectangle, channel: Signals.Channel) void {
    ui.framed(bounds, 3, ui.background, ui.divider);
    const inner_x = bounds.x + 2;
    const inner_y = bounds.y + 2;
    const inner_w = @max(1, bounds.width - 4);
    const inner_h = @max(1, bounds.height - 4);
    const n = Signals.history_len;
    const step = inner_w / @as(f32, @floatFromInt(n - 1));
    var prev: rl.Vector2 = .{
        .x = inner_x,
        .y = inner_y + inner_h * (1.0 - Signals.bus.historyAt(channel, 0)),
    };
    for (1..n) |i| {
        const next: rl.Vector2 = .{
            .x = inner_x + @as(f32, @floatFromInt(i)) * step,
            .y = inner_y + inner_h * (1.0 - Signals.bus.historyAt(channel, i)),
        };
        rl.DrawLineEx(prev, next, 1.4, ui.accent);
        prev = next;
    }
}

fn drawSignalsInspector(view: rl.Rectangle, start_y: f32) void {
    var y = start_y;
    ui.heading("Live channels", view.x + 4, y + 4, view.width - 8);
    y += 28;
    for (Signals.Channel.all) |ch| {
        const vis = ui.overlapsView(view, y, 26);
        if (vis) {
            ui.label(ch.label(), view.x + 4, y + 6, 12, ui.secondary);
            const scope_x = view.x + 56;
            const patch_w: f32 = 46;
            const val_w: f32 = 34;
            const scope_w = @max(40, view.width - 56 - val_w - patch_w - 14);
            drawSparkline(ui.rect(scope_x, y + 2, scope_w, 22), ch);
            var val_buf: [16]u8 = undefined;
            const val_str = std.mem.printSentinel(&val_buf, "{d:.2}", .{Signals.bus.value(ch)}, 0) catch "0.00";
            ui.label(val_str, scope_x + scope_w + 6, y + 7, 11, ui.text);
            const armed = Modulation.patch_ui.armed_channel == ch;
            const patch_btn = ui.rect(view.x + view.width - patch_w, y + 1, patch_w, 24);
            const btn_label: [:0]const u8 = if (armed) "Armed" else "Patch";
            if (ui.buttonWithId(patch_btn, btn_label, 0x30000000 + @as(u64, @backingInt(ch)), armed, true)) {
                Modulation.patch_ui.armed_channel = if (armed) null else ch;
            }
            ui.tooltip(patch_btn, "Arm this channel, then click any parameter ~ badge");
        }
        y += 30;
    }

    y += 14;
    ui.heading("LFO generators", view.x + 4, y + 4, view.width - 8);
    y += 28;
    const defaults_sig: Signals.ConfigSnapshot = .{};
    for (&Signals.bus.lfos, 0..) |*lfo, i| {
        const vis = ui.overlapsView(view, y, 28);
        var title_buf: [24]u8 = undefined;
        const title = std.mem.printSentinel(&title_buf, "LFO {d} shape", .{i + 1}, 0) catch "LFO";
        ui.label(title, view.x + 6, y + 7, 12, ui.secondary);
        if (ui.buttonWithId(ui.rect(view.x + view.width - 84, y, 80, 26), lfo.config.shape.label(), 0x30000100 + @as(u64, i), false, vis)) {
            lfo.config.shape = lfo.config.shape.next();
        }
        y += 34;
        const def_rate = defaults_sig.lfos[i].rate_hz;
        var rate_buf: [24]u8 = undefined;
        const rate_label = std.mem.printSentinel(&rate_buf, "LFO {d} rate (Hz)", .{i + 1}, 0) catch "Rate";
        if (fields.scalarRow(fields.signal_base + i * 2, rate_label, &lfo.config.rate_hz, .{ 0.05, 8.0 }, view, y, false, false, @abs(lfo.config.rate_hz - def_rate) > 1e-4)) {
            lfo.config.rate_hz = def_rate;
        }
        y += geometry.row_height;
    }

    y += 10;
    ui.heading("Band envelopes", view.x + 4, y + 4, view.width - 8);
    y += 28;
    for (&Signals.bus.envelopes, 0..) |*env, i| {
        const vis = ui.overlapsView(view, y, 28);
        var title_buf: [24]u8 = undefined;
        const title = std.mem.printSentinel(&title_buf, "Env {d} source", .{i + 1}, 0) catch "Env";
        ui.label(title, view.x + 6, y + 7, 12, ui.secondary);
        if (ui.buttonWithId(ui.rect(view.x + view.width - 84, y, 80, 26), env.config.source.label(), 0x30000200 + @as(u64, i), false, vis)) {
            env.config.source = env.config.source.next();
        }
        y += 34;
        const def = defaults_sig.envelopes[i];
        const base = fields.signal_base + 10 + i * 4;
        if (fields.scalarRow(base + 0, "Gain", &env.config.gain, .{ 0.2, 6.0 }, view, y, false, false, @abs(env.config.gain - def.gain) > 1e-4)) env.config.gain = def.gain;
        y += geometry.row_height;
        if (fields.scalarRow(base + 1, "Attack (s)", &env.config.attack, .{ 0.005, 0.5 }, view, y, false, false, @abs(env.config.attack - def.attack) > 1e-4)) env.config.attack = def.attack;
        y += geometry.row_height;
        if (fields.scalarRow(base + 2, "Release (s)", &env.config.release, .{ 0.02, 1.5 }, view, y, false, false, @abs(env.config.release - def.release) > 1e-4)) env.config.release = def.release;
        y += geometry.row_height;
    }

    y += 14;
    ui.heading("Active patches", view.x + 4, y + 4, view.width - 8);
    y += 28;
    if (Modulation.matrix.len == 0) {
        ui.label("No patches yet. Click Patch above or ~ on a slider.", view.x + 6, y + 4, 11, ui.muted);
        return;
    }
    for (Modulation.matrix.slice(), 0..) |*route, i| {
        const vis = ui.overlapsView(view, y, 50);
        if (vis) {
            const box = ui.rect(view.x + 2, y, view.width - 4, 48);
            ui.framed(box, 4, ui.well, ui.divider);
            const tag = ui.rect(box.x + 6, box.y + 5, 24, 16);
            ui.framed(tag, 3, ui.accent_soft, ui.accent);
            ui.centered(route.channel.shortTag(), tag, 9, ui.accent);
            var target_buf: [96]u8 = undefined;
            var fit_buf: [256]u8 = undefined;
            const target_name = if (route.target < settings.entries.len)
                friendlyName(settings.entries[route.target], &target_buf, true)
            else
                "Unknown";
            ui.label(ui.fitted(target_name, 12, box.width - 64, &fit_buf), box.x + 36, box.y + 6, 12, ui.text);
            if (ui.iconButton(ui.rect(box.x + box.width - 26, box.y + 2, 22, 22), .close, "Remove patch", false, true)) {
                Modulation.matrix.removeAt(i);
                break;
            }
            var pct_buf: [24]u8 = undefined;
            const pct: i32 = @intFromFloat(@round(route.amount * 100));
            const sign: []const u8 = if (pct > 0) "+" else "";
            const pct_str = std.mem.printSentinel(&pct_buf, "{s}{d}%", .{ sign, pct }, 0) catch "0%";
            ui.label(pct_str, box.x + 8, box.y + 28, 11, ui.accent);
            const slider_x = box.x + 50;
            const on_w: f32 = 28;
            const inv_w: f32 = 28;
            const slider_w = @max(32, box.width - 58 - on_w - inv_w - 12);
            _ = fields.slider(fields.mod_amount_base + 1 + i, ui.rect(slider_x, box.y + 25, slider_w, 18), &route.amount, -1.0, 1.0, route.enabled, false);
            route.amount = Modulation.Route.clampedAmount(route.amount);
            const on_btn = ui.rect(slider_x + slider_w + 4, box.y + 24, on_w, 20);
            if (ui.buttonWithId(on_btn, if (route.enabled) "On" else "Off", 0x30000400 + @as(u64, i), route.enabled, true)) {
                route.enabled = !route.enabled;
            }
            ui.tooltip(on_btn, "Enable or bypass this patch");
            const inv_btn = ui.rect(on_btn.x + on_w + 4, box.y + 24, inv_w, 20);
            if (ui.buttonWithId(inv_btn, "Inv", 0x30000500 + @as(u64, i), route.invert, route.enabled)) route.invert = !route.invert;
        }
        y += 54;
    }
}

fn drawLayerColors(scene: *Scene, layer: Element, view: rl.Rectangle, start_y: f32) f32 {
    var y = start_y;
    for (colors, 0..) |entry, i| {
        if (entry.element != layer) continue;
        const row = ui.rect(view.x, y, view.width, 30);
        const shown = ui.overlapsView(view, y, 30);
        const open = state.expanded_color == i;
        const over = shown and ui.hovered(row);
        ui.rowFill(row, open, over);
        ui.framed(ui.rect(row.x + 7, row.y + 6, 18, 18), 3, rl.ColorFromHSV(entry.h.*, entry.s.*, entry.v.*), ui.hairline);
        ui.label(entry.short, row.x + 35, row.y + 8, 13, ui.text);
        ui.icon(if (open) .chevron_down else .chevron_right, .{ .x = row.x + row.width - 14, .y = row.y + 15 }, if (over or open) ui.text else ui.muted);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(row, entry.name, shown)) {
            state.expanded_color = if (open) null else i;
            fields.editing = null;
        }
        y += 36;
        if (state.expanded_color != i) continue;

        const pointers = [_]*f32{ entry.h, entry.s, entry.v };
        for (pointers, [_][:0]const u8{ "Hue", "Saturation", "Brightness" }, 0..) |pointer, label, j| {
            y += fields.fieldWithMod(fields.color_base + i * 3 + j, label, pointer, .{ 0, if (j == 0) 359 else 1 }, view, y, j == 0);
        }
        ui.label("Swatches: click to apply, right-click to save", view.x + 4, y + 2, 11, ui.muted);
        const size = (view.width - 8 * 4) / 8;
        for (Presets.store.swatches, 0..) |swatch, j| {
            const bounds = ui.rect(view.x + 4 + @as(f32, @floatFromInt(j)) * (size + 4), y + 22, size, 26);
            const pointed = ui.overlapsView(view, bounds.y, bounds.height) and ui.hovered(bounds);
            ui.framed(bounds, 3, rl.ColorFromHSV(swatch[0], swatch[1], swatch[2]), if (pointed) ui.text else ui.hairline);
            if (!pointed) continue;
            ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
            if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT)) {
                state.color_notice = "Swatch saved.";
                Presets.saveSwatch(j, .{ entry.h.*, entry.s.*, entry.v.* }) catch {
                    state.color_notice = "Could not save swatch; previous color kept.";
                };
            } else if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT)) {
                for (pointers, swatch) |pointer, value| if (!State.locked(pointer, scene)) {
                    pointer.* = value;
                };
            }
        }
        if (state.color_notice.len > 0) ui.label(state.color_notice, view.x + 4, y + 50, 10, ui.muted);
        y += expanded_color_base_h;
    }
    return y;
}

// --- Unified Looks, Lua Scenes & Live Cues ---

pub fn looksHeight(scene: *const Scene, width: f32) f32 {
    const patches_h: f32 = 34 + @as(f32, @floatFromInt(GraphMod.PatchKind.all.len)) * 42 + 12;
    return 540 + patches_h + ScriptPanel.loaderHeight(scene, width) + @as(f32, @floatFromInt(Presets.store.len)) * 76;
}

fn drawCues(view: rl.Rectangle, y: f32) void {
    ui.heading(if (state.selected_preset == null) "Live cues (select a look to assign)" else "Assign selected look to a cue", view.x + 4, y, view.width - 8);
    const gap: f32 = 4;
    const w = (view.width - gap * (Presets.cue_count - 1)) / Presets.cue_count;
    const labels = [Presets.cue_count][:0]const u8{ "F1", "F2", "F3", "F4" };
    for (labels, 0..) |label, slot| {
        const assignment = Presets.store.cues[slot];
        const bounds = ui.rect(view.x + @as(f32, @floatFromInt(slot)) * (w + gap), y + 20, w, 28);
        const in_view = ui.overlapsView(view, bounds.y, 28);
        const can_edit = in_view and !Presets.load_failed;
        if (ui.button(bounds, label, assignment != null, can_edit and state.selected_preset != null)) {
            Presets.saveCue(slot, state.selected_preset) catch {
                state.notice = "Could not save cue assignment.";
                return;
            };
            state.notice = "Cue assigned. Launch via F1-F4 or status bar.";
        } else if (can_edit and !ui.blocked and assignment != null and ui.hovered(bounds) and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT)) {
            Presets.saveCue(slot, null) catch {
                state.notice = "Could not clear cue assignment.";
                return;
            };
            state.notice = "Cue cleared.";
        }
        const name = if (Presets.store.cues[slot]) |index| Presets.store.items[index].name() else "Empty";
        if (in_view) ui.tooltip(bounds, name);
        var fitted: [256]u8 = undefined;
        ui.centered(ui.fitted(name, 11, w - 4, &fitted), ui.rect(bounds.x, y + 49, w, 14), 11, ui.muted);
    }
}

pub fn drawLooks(scene: *Scene, view: rl.Rectangle, scroll: f32) void {
    var y = view.y - scroll;
    ui.heading("Starter looks", view.x + 4, y + 6, view.width - 8);
    y += 28;
    const kinds = std.meta.tags(Looks.Kind);
    inline for (kinds, 0..) |kind, i| {
        const look = Looks.preset(kind);
        const row = ui.rect(view.x, y, view.width, 68);
        const shown = ui.overlapsView(view, y, 68);
        const over = shown and ui.hovered(row);
        ui.rowFill(row, false, over);
        if (i + 1 < kinds.len) ui.hline(view.x + 8, y + 72, view.width - 16, ui.divider);
        thumbnail(&look, ui.rect(row.x + 8, row.y + 8, 64, 52));
        ui.label(Looks.names[i], row.x + 84, row.y + 15, 14, ui.text);
        var buffer: [256]u8 = undefined;
        ui.label(ui.fitted(Looks.descriptions[i], 11, row.width - 92, &buffer), row.x + 84, row.y + 37, 11, ui.muted);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(row, Looks.names[i], shown)) {
            look.apply(scene) catch {};
            selectLayer(switch (kind) {
                .calm => .halo,
                .pulse => .wave_lines,
                .sculpture => .bubble,
            });
            state.selected_preset = null;
            Element.solo = null;
        }
        y += 76;
    }

    y += 12;
    ui.heading("Modular TOP patches", view.x + 4, y, view.width - 8);
    y += 26;
    inline for (GraphMod.PatchKind.all) |patch| {
        const row = ui.rect(view.x, y, view.width, 38);
        const shown = ui.overlapsView(view, y, 38);
        const over = shown and ui.hovered(row);
        ui.rowFill(row, false, over);
        ui.label(patch.name(), row.x + 10, row.y + 4, 13, ui.text);
        var desc_buf: [256]u8 = undefined;
        ui.label(ui.fitted(patch.summary(), 11, row.width - 20, &desc_buf), row.x + 10, row.y + 21, 11, ui.muted);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(row, patch.name(), shown)) {
            GraphMod.active = GraphMod.Graph.starterPatch(patch);
            state.selected_preset = null;
            Element.solo = null;
            state.notice = "Loaded modular TOP patch. Undo restores previous.";
        }
        y += 42;
    }

    y += 12;
    ui.heading("Lua scenes", view.x + 4, y, view.width - 8);
    y += 26;
    y = ScriptPanel.drawLoader(scene, view, y);

    y += 8;
    ui.heading("Saved looks", view.x + 4, y, view.width - 8);
    textInput(view, y + 22, &state.name_buffer, .preset_name);
    const third = (view.width - 12) / 3;
    const typed_name = std.mem.trim(u8, std.mem.sliceTo(&state.name_buffer, 0), " \t\r\n");
    const can_replace = if (state.selected_preset) |i| std.mem.eql(u8, typed_name, Presets.store.items[i].name()) else false;
    const save_new = button(view, view.x, y + 58, third, "Save as", false, !Presets.load_failed);
    const replace = button(view, view.x + third + 6, y + 58, third, "Replace", false, !Presets.load_failed and can_replace);
    if (save_new or replace) {
        const item = Presets.Preset.capture(scene, std.mem.sliceTo(&state.name_buffer, 0)) catch {
            state.notice = "Enter a name; scene file must still exist.";
            return;
        };
        state.selected_preset = Presets.savePreset(item, replace) catch |err| {
            state.notice = if (err == error.NameExists) "Name exists. Rename it or choose Replace." else "Save failed. Check library space and permissions.";
            return;
        };
        state.notice = if (Presets.persistent()) "Saved to your preset library." else "Saved for this session.";
    }
    if (button(view, view.x + 2 * (third + 6), y + 58, third, "Duplicate", false, state.selected_preset != null and !Presets.load_failed)) {
        var item = Presets.store.items[state.selected_preset.?];
        const typed = std.mem.trim(u8, std.mem.sliceTo(&state.name_buffer, 0), " \t\r\n");
        if (typed.len == 0) {
            state.notice = "Enter a name for the duplicate.";
            return;
        }
        if (std.mem.eql(u8, typed, item.name())) {
            var unique = false;
            for (1..100) |i| {
                var buffer: [64]u8 = @splat(0);
                const label = std.mem.printSentinel(&buffer, "{s:.40} copy {d}", .{ item.name(), i }, 0) catch unreachable;
                var exists = false;
                for (Presets.store.items[0..Presets.store.len]) |*other| if (std.mem.eql(u8, other.name(), label)) {
                    exists = true;
                };
                if (!exists) {
                    item.name_buffer = buffer;
                    unique = true;
                    break;
                }
            }
            if (!unique) {
                state.notice = "Choose a different name.";
                return;
            }
        } else {
            item.name_buffer = @splat(0);
            @memcpy(item.name_buffer[0..typed.len], typed);
        }
        state.selected_preset = Presets.savePreset(item, false) catch {
            state.notice = "Name exists, library full, or save failed.";
            return;
        };
        state.name_buffer = item.name_buffer;
        state.notice = "Duplicated. Click its name below to load.";
    }
    ui.label(if (Presets.load_failed) "Library unreadable; existing file kept." else if (state.notice.len > 0) state.notice else if (Presets.persistent()) "Click a saved look to load it." else "Session library (preferences unavailable).", view.x + 4, y + 96, 11, ui.muted);
    drawCues(view, y + 116);
    y += 196;
    if (Presets.store.len == 0) ui.label("No saved looks yet.", view.x + 4, y + 6, 14, ui.muted);
    const cue_labels = [Presets.cue_count][:0]const u8{ "F1", "F2", "F3", "F4" };
    for (Presets.store.items[0..Presets.store.len], 0..) |*item, i| {
        const row_y = y + @as(f32, @floatFromInt(i)) * 76;
        const bounds = ui.rect(view.x, row_y, view.width, 68);
        const shown = ui.overlapsView(view, row_y, 68);
        const delete_bounds = ui.rect(bounds.x + bounds.width - 32, bounds.y + 21, 26, 26);
        const body = ui.rect(bounds.x, bounds.y, bounds.width - 36, bounds.height);
        const over_delete = shown and ui.hovered(delete_bounds);
        const over = shown and ui.hovered(bounds) and !over_delete;
        ui.rowFill(bounds, state.selected_preset == i, over);
        thumbnail(item, ui.rect(bounds.x + 8, bounds.y + 8, 64, 52));
        var name_fit: [256]u8 = undefined;
        ui.label(ui.fitted(item.name(), 14, view.width - 124, &name_fit), bounds.x + 84, bounds.y + 15, 14, ui.text);
        const subtitle: [:0]const u8 = if (item.example != null or item.path_buffer[0] != 0) "Lua scene" else "Built-in layers";
        ui.label(subtitle, bounds.x + 84, bounds.y + 37, 11, ui.muted);
        var badge_x = bounds.x + 84 + ui.textWidth(subtitle, 11) + 8;
        for (Presets.store.cues, cue_labels) |assignment, cue_label| {
            if (assignment != i) continue;
            const badge_w: f32 = 22;
            if (badge_x + badge_w > delete_bounds.x - 4) break;
            const badge = ui.rect(badge_x, bounds.y + 35, badge_w, 16);
            ui.framed(badge, 3, ui.accent_soft, ui.accent);
            ui.centered(cue_label, badge, 10, ui.accent);
            badge_x += badge_w + 4;
        }
        if (ui.iconButton(delete_bounds, .close, "Delete this saved look", false, shown and !Presets.load_failed)) {
            Presets.deletePreset(i) catch {
                state.notice = "Could not delete look; previous library kept.";
                return;
            };
            if (state.selected_preset) |sel| {
                if (sel == i) state.selected_preset = null else if (sel > i) state.selected_preset = sel - 1;
            }
            state.notice = "Deleted saved look.";
            return;
        }
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(body, item.name(), shown)) {
            _ = loadPreset(scene, i);
        }
    }
}

/// A compact composition preview using the look's actual layers and palette.
pub fn thumbnail(look: *const Presets.Preset, bounds: rl.Rectangle) void {
    const value = struct {
        fn get(preset: *const Presets.Preset, name: []const u8) f32 {
            return @floatCast(preset.values[settings.find(name) orelse unreachable]);
        }
        fn hsv(preset: *const Presets.Preset, comptime name: []const u8) rl.Color {
            return rl.ColorFromHSV(get(preset, name ++ ".h"), get(preset, name ++ ".s"), get(preset, name ++ ".v"));
        }
    };
    ui.framed(bounds, 4, ui.background, ui.hairline);
    if (value.get(look, "marbling.enabled") != 0) {
        const inner = ui.rect(bounds.x + 1, bounds.y + 1, bounds.width - 2, bounds.height - 2);
        const paper = rl.Color{ .r = 210, .g = 222, .b = 204, .a = 255 };
        const ink = rl.Color{ .r = 28, .g = 26, .b = 34, .a = 255 };
        ui.rounded(inner, 3, paper);
        const bands: usize = 4;
        for (0..bands) |band| {
            const base_y = inner.y + 8 + @as(f32, @floatFromInt(band)) * (inner.height - 16) / @as(f32, @floatFromInt(bands - 1));
            const phase: f32 = @as(f32, @floatFromInt(band)) * 1.1;
            for (0..12) |step| {
                const a: f32 = @floatFromInt(step);
                const b: f32 = @floatFromInt(step + 1);
                const x1 = inner.x + 3 + a * (inner.width - 6) / 12;
                const x2 = inner.x + 3 + b * (inner.width - 6) / 12;
                const y1 = std.math.clamp(base_y + @sin(a * 0.65 + phase) * 5, inner.y + 2, inner.y + inner.height - 2);
                const y2 = std.math.clamp(base_y + @sin(b * 0.65 + phase) * 5, inner.y + 2, inner.y + inner.height - 2);
                rl.DrawLineEx(.{ .x = x1, .y = y1 }, .{ .x = x2, .y = y2 }, 2, ink);
            }
        }
    }
    const cx = bounds.x + bounds.width / 2;
    const cy = bounds.y + bounds.height * 0.43;
    if (value.get(look, "scene.halo") != 0) rl.DrawCircleLinesV(.{ .x = cx, .y = cy }, bounds.height * 0.28, rl.ColorFromHSV(value.get(look, "halo.hue"), value.get(look, "halo.saturation"), value.get(look, "halo.brightness")));
    if (value.get(look, "scene.bubble") != 0 or look.example != null or look.path_buffer[0] != 0) {
        const col = value.hsv(look, "bubble.color1");
        rl.DrawCircleLinesV(.{ .x = cx, .y = cy }, bounds.height * 0.3, col);
        rl.DrawEllipseLines(@intFromFloat(cx), @intFromFloat(cy), bounds.height * 0.15, bounds.height * 0.3, col);
    }
    if (value.get(look, "scene.wave_lines") != 0) {
        const col = value.hsv(look, "wave_lines.color2");
        for (0..24) |i| {
            const a: f32 = @floatFromInt(i);
            rl.DrawLineEx(.{ .x = bounds.x + a * bounds.width / 24, .y = cy + @sin(a * 0.5) * 6 }, .{ .x = bounds.x + (a + 1) * bounds.width / 24, .y = cy + @sin((a + 1) * 0.5) * 6 }, 1.5, col);
        }
    }
    const bars = value.get(look, "scene.wave_bars") != 0;
    if (bars or value.get(look, "scene.spectrum") != 0) {
        const col = if (bars) value.hsv(look, "wave_bars.color1") else value.hsv(look, "spectrum.color1");
        for (0..12) |i| {
            const f: f32 = @floatFromInt(i);
            const h = 4 + @abs(@sin(f * 0.7)) * 9;
            ui.rounded(ui.rect(bounds.x + f * bounds.width / 12, bounds.y + bounds.height - h, bounds.width / 12 - 2, h), 1, col);
        }
    }
}

test "layers hover highlights exact stack rows and ignores Post FX, Motion, Signals, and empty space" {
    const old_state = state;
    const old_patch = Modulation.patch_ui;
    defer {
        state = old_state;
        Modulation.patch_ui = old_patch;
    }
    state = .{};
    Modulation.patch_ui.reset();
    const scene: Scene = .{};
    const view = ui.rect(10, 100, 300, 600);

    // Heading / Show-Hide all area does not highlight a layer.
    try std.testing.expectEqual(@as(?Element, null), layersElementAt(&scene, view, 0, .{ .x = 50, .y = 110 }, null));
    // Built-in layer rows start at view.y + 34.
    try std.testing.expectEqual(@as(?Element, .wave_lines), layersElementAt(&scene, view, 0, .{ .x = 50, .y = 140 }, null));
    try std.testing.expectEqual(@as(?Element, .wave_bars), layersElementAt(&scene, view, 0, .{ .x = 50, .y = 170 }, null));
    // Post FX, Motion, and Signals rows do not highlight a layer.
    const post_fx_y = 100 + 34 + @as(f32, @floatFromInt(Element.all.len)) * stack_row_step + 15;
    try std.testing.expectEqual(@as(?Element, null), layersElementAt(&scene, view, 0, .{ .x = 50, .y = post_fx_y }, null));
    try std.testing.expectEqual(@as(?Element, null), layersElementAt(&scene, view, 0, .{ .x = 50, .y = post_fx_y + 2 * stack_row_step }, null));

    // Selecting Post FX, Motion, or Signals never highlights a layer while hovering the inspector.
    for ([_]Target{ .post_fx, .motion, .signals }) |target| {
        state.selected = target;
        try std.testing.expectEqual(@as(?Element, null), layersElementAt(&scene, view, 0, .{ .x = 50, .y = 500 }, null));
    }

    // Dragging a color slider follows its owning layer even outside the panel.
    try std.testing.expectEqual(@as(?Element, .wave_lines), layersElementAt(&scene, view, 0, .{ .x = 900, .y = 600 }, fields.color_base));
    // Dragging a global motion slider does not highlight any layer.
    const motion_idx = settings.find("motion.energy_gain").?;
    try std.testing.expectEqual(@as(?Element, null), layersElementAt(&scene, view, 0, .{ .x = 900, .y = 600 }, fields.inspector_base + motion_idx));
    // Dragging a halo slider highlights halo.
    const halo_idx = settings.find("halo.radius").?;
    try std.testing.expectEqual(@as(?Element, .halo), layersElementAt(&scene, view, 0, .{ .x = 900, .y = 600 }, fields.inspector_base + halo_idx));

    // Initial expanded color matches initial selected layer (.halo).
    try std.testing.expectEqual(firstColorFor(.halo), state.expanded_color);

    // Unloading a Lua scene moves selection off `.lua` back to an active built-in layer.
    selectLua();
    try std.testing.expectEqual(Target.lua, state.selected);
    syncSelection(&scene);
    try std.testing.expect(state.selected != .lua);

    // Bubble color FX scalars stay in Properties, while HSV components belong to Color & swatches.
    const color_scale = settings.entries[settings.find("bubble.color_scale").?];
    const bubble_color_scale = settings.entries[settings.find("bubble.bubble_color_scale").?];
    const bubble_h = settings.entries[settings.find("bubble.color1.h").?];
    try std.testing.expect(!isColorSetting(color_scale));
    try std.testing.expect(!isColorSetting(bubble_color_scale));
    try std.testing.expect(matchesTargetScalar(color_scale, .{ .layer = .bubble }));
    try std.testing.expect(matchesTargetScalar(bubble_color_scale, .{ .layer = .bubble }));
    try std.testing.expect(isColorSetting(bubble_h));
    try std.testing.expect(!matchesTargetScalar(bubble_h, .{ .layer = .bubble }));
}
