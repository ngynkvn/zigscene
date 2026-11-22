//! Preset library, searchable layer inspector and full HSV palette controls.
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
const Highlight = @import("../graphics/Highlight.zig");
const Element = Highlight.Element;

pub var text_editing = false;
var name_buffer: [64]u8 = initName();
var search: [64]u8 = @splat(0);
var selected_preset: ?usize = null;
var selected_layer: Element = .halo;
var expanded_color: ?usize = 0;
var collapsed: [3]bool = .{ false, true, true };
var choosing_layer = false;
var notice: [:0]const u8 = "";
var color_notice: [:0]const u8 = "";

pub fn resetWorkspace() void {
    text_editing = false;
    name_buffer = initName();
    search = @splat(0);
    selected_preset = null;
    selected_layer = .halo;
    expanded_color = 0;
    collapsed = .{ false, true, true };
    choosing_layer = false;
    notice = "";
    color_notice = "";
}

/// The inspector's previous/next buttons wrap around the layer list.
fn neighbor(layer: Element, forward: bool) Element {
    const count = Element.all.len;
    const index = std.mem.indexOfScalar(Element, Element.all, layer).?;
    return Element.all[(index + (if (forward) 1 else count - 1)) % count];
}
const V = config.Visualizer;
const Color = struct { name: [:0]const u8, h: *f32, s: *f32, v: *f32, element: Element };
fn color(name: [:0]const u8, vector: *@import("../ext/vector.zig").Vector3, element: Element) Color {
    return .{ .name = name, .h = &vector.x, .s = &vector.y, .v = &vector.z, .element = element };
}
pub const colors = [_]Color{
    color("Lines / Primary", &V.WaveFormLine.color1, .wave_lines),
    color("Lines / Secondary", &V.WaveFormLine.color2, .wave_lines),
    color("Bars / Primary", &V.WaveFormBar.color1, .wave_bars),
    color("Bars / Secondary", &V.WaveFormBar.color2, .wave_bars),
    color("Bars / Trail", &V.WaveFormBar.trail_color, .wave_bars),
    color("Bubble / Primary", &V.Bubble.color1, .bubble),
    color("Bubble / Secondary", &V.Bubble.color2, .bubble),
    .{ .name = "Halo", .h = &V.Halo.hue, .s = &V.Halo.saturation, .v = &V.Halo.brightness, .element = .halo },
    color("Spectrum / Tips", &V.Spectrum.color1, .spectrum),
    color("Spectrum / Body", &V.Spectrum.color2, .spectrum),
};
fn initName() [64]u8 {
    var result: [64]u8 = @splat(0);
    @memcpy(result[0..7], "My look");
    return result;
}
fn visible(view: rl.Rectangle, y: f32, h: f32) bool {
    return y >= view.y and y + h <= view.y + view.height;
}
fn button(view: rl.Rectangle, x: f32, y: f32, width: f32, label: [:0]const u8, selected: bool, enabled: bool) bool {
    return ui.button(ui.rect(x, y, width, 28), label, selected, enabled and visible(view, y, 28));
}
fn textInput(view: rl.Rectangle, y: f32, buffer: []u8) void {
    const bounds = ui.rect(view.x + 4, y, view.width - 8, 28);
    if (!visible(view, y, 28)) {
        text_editing = false;
        return;
    }
    if (text_editing and rl.IsKeyPressed(rl.KEY_ESCAPE)) text_editing = false;
    if (ui.textBox(bounds, buffer, text_editing)) text_editing = !text_editing;
    if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT) and !ui.hovered(bounds)) text_editing = false;
}

pub fn presetsHeight() f32 {
    return 500 + @as(f32, @floatFromInt(Presets.store.len)) * 76;
}

fn loadPreset(scene: *Scene, index: usize) bool {
    const item = &Presets.store.items[index];
    item.apply(scene) catch {
        notice = "Scene unavailable. Current look kept.";
        return false;
    };
    selected_preset = index;
    name_buffer = item.name_buffer;
    notice = "Loaded. Undo returns to your previous look.";
    text_editing = false;
    Element.solo = null;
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

fn drawCues(view: rl.Rectangle, y: f32) void {
    ui.heading(if (selected_preset == null) "Select a saved look to assign a cue" else "Assign selected look to a cue", view.x + 4, y, view.width - 8);
    const gap = 4;
    const w = (view.width - gap * (Presets.cue_count - 1)) / Presets.cue_count;
    const labels = [Presets.cue_count][:0]const u8{ "F1", "F2", "F3", "F4" };
    for (labels, 0..) |label, slot| {
        const assignment = Presets.store.cues[slot];
        const bounds = ui.rect(view.x + @as(f32, @floatFromInt(slot)) * (w + gap), y + 20, w, 28);
        const in_view = visible(view, bounds.y, 28);
        const can_edit = in_view and !Presets.load_failed;
        if (ui.button(bounds, label, assignment != null, can_edit and selected_preset != null)) {
            Presets.saveCue(slot, selected_preset) catch {
                notice = "Could not save cue assignment.";
                return;
            };
            notice = "Cue assigned. Use its function key to launch.";
        } else if (can_edit and !ui.blocked and assignment != null and ui.hovered(bounds) and rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT)) {
            Presets.saveCue(slot, null) catch {
                notice = "Could not clear cue assignment.";
                return;
            };
            notice = "Cue cleared.";
        }
        const name = if (Presets.store.cues[slot]) |index| Presets.store.items[index].name() else "Empty";
        if (in_view) ui.tooltip(bounds, name);
        var fitted: [256]u8 = undefined;
        ui.centered(ui.fitted(name, 11, w - 4, &fitted), ui.rect(bounds.x, y + 49, w, 14), 11, ui.muted);
    }
}

pub fn drawPresets(scene: *Scene, view: rl.Rectangle, scroll: f32) void {
    var y = view.y - scroll;
    ui.heading("Starter looks", view.x + 4, y + 6, view.width - 8);
    y += 28;
    const kinds = std.meta.tags(Looks.Kind);
    inline for (kinds, 0..) |kind, i| {
        const look = Looks.preset(kind);
        const row = ui.rect(view.x, y, view.width, 68);
        const over = visible(view, y, 68) and ui.hovered(row);
        ui.rowFill(row, false, over);
        if (i + 1 < kinds.len) ui.hline(view.x + 8, y + 72, view.width - 16, ui.divider);
        thumbnail(&look, ui.rect(row.x + 8, row.y + 8, 64, 52));
        ui.label(Looks.names[i], row.x + 84, row.y + 15, 14, ui.text);
        var buffer: [256]u8 = undefined;
        ui.label(ui.fitted(Looks.descriptions[i], 11, row.width - 92, &buffer), row.x + 84, row.y + 37, 11, ui.muted);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(row, Looks.names[i], visible(view, y, 68))) {
            look.apply(scene) catch {};
            selected_layer = switch (kind) {
                .calm => .halo,
                .pulse => .wave_lines,
                .sculpture => .bubble,
            };
            selected_preset = null;
            Element.solo = null;
        }
        y += 76;
    }
    y += 16;
    ui.heading("Name your look", view.x + 4, y, view.width - 8);
    textInput(view, y + 20, &name_buffer);
    const third = (view.width - 12) / 3;
    const typed_name = std.mem.trim(u8, std.mem.sliceTo(&name_buffer, 0), " \t\r\n");
    const can_replace = if (selected_preset) |i| std.mem.eql(u8, typed_name, Presets.store.items[i].name()) else false;
    const save_new = button(view, view.x, y + 56, third, "Save as", false, !Presets.load_failed);
    const replace = button(view, view.x + third + 6, y + 56, third, "Replace", false, !Presets.load_failed and can_replace);
    if (save_new or replace) {
        const item = Presets.Preset.capture(scene, std.mem.sliceTo(&name_buffer, 0)) catch {
            notice = "Enter a name; scene file must still exist.";
            return;
        };
        selected_preset = Presets.savePreset(item, replace) catch |err| {
            notice = if (err == error.NameExists) "Name exists. Rename it or choose Replace." else "Save failed. Check library space and permissions.";
            return;
        };
        notice = if (Presets.persistent()) "Saved to your preset library." else "Saved for this session.";
    }
    if (button(view, view.x + 2 * (third + 6), y + 56, third, "Duplicate", false, selected_preset != null and !Presets.load_failed)) {
        var item = Presets.store.items[selected_preset.?];
        const typed = std.mem.trim(u8, std.mem.sliceTo(&name_buffer, 0), " \t\r\n");
        if (typed.len == 0) {
            notice = "Enter a name for the duplicate.";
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
                notice = "Choose a different name.";
                return;
            }
        } else {
            item.name_buffer = @splat(0);
            @memcpy(item.name_buffer[0..typed.len], typed);
        }
        selected_preset = Presets.savePreset(item, false) catch {
            notice = "Name exists, library full, or save failed.";
            return;
        };
        name_buffer = item.name_buffer;
        notice = "Duplicated. Click its name below to load.";
    }
    ui.label(if (Presets.load_failed) "Library unreadable; existing file kept." else if (notice.len > 0) notice else if (Presets.persistent()) "Click a saved look to load it." else "Session library (preferences unavailable).", view.x + 4, y + 94, 11, ui.muted);
    drawCues(view, y + 114);
    y += 64;
    if (Presets.store.len == 0) ui.label("No saved looks yet.", view.x + 4, y + 142, 14, ui.muted);
    const cue_labels = [Presets.cue_count][:0]const u8{ "F1", "F2", "F3", "F4" };
    for (Presets.store.items[0..Presets.store.len], 0..) |*item, i| {
        const row_y = y + 140 + @as(f32, @floatFromInt(i)) * 76;
        const bounds = ui.rect(view.x, row_y, view.width, 68);
        const shown = visible(view, row_y, 68);
        const delete_bounds = ui.rect(bounds.x + bounds.width - 32, bounds.y + 21, 26, 26);
        const body = ui.rect(bounds.x, bounds.y, bounds.width - 36, bounds.height);
        const over_delete = shown and ui.hovered(delete_bounds);
        const over = shown and ui.hovered(bounds) and !over_delete;
        ui.rowFill(bounds, selected_preset == i, over);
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
                notice = "Could not delete look; previous library kept.";
                return;
            };
            if (selected_preset) |sel| {
                if (sel == i) selected_preset = null else if (sel > i) selected_preset = sel - 1;
            }
            notice = "Deleted saved look.";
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

const expanded_height: f32 = 3 * geometry.row_height + 62;
pub fn colorHeight() f32 {
    return 28 + colors.len * 38 + (if (expanded_color != null) expanded_height else 0);
}
pub fn colorElementAt(view: rl.Rectangle, scroll: f32, mouse: rl.Vector2, dragging: ?usize) ?Element {
    if (dragging) |id| {
        if (id >= 100 and id < 100 + colors.len * 3) return colors[(id - 100) / 3].element;
        return null;
    }
    if (!rl.CheckCollisionPointRec(mouse, view)) return null;
    var y = view.y - scroll + 28;
    for (colors, 0..) |entry, i| {
        const h: f32 = 38 + (if (expanded_color == i) expanded_height else 0);
        if (rl.CheckCollisionPointRec(mouse, ui.rect(view.x, y, view.width, h))) return entry.element;
        y += h;
    }
    return null;
}
pub fn drawColors(scene: *Scene, view: rl.Rectangle, scroll: f32) void {
    var y = view.y - scroll;
    var hint: [256]u8 = undefined;
    ui.label(ui.fitted("Expand a color to edit hue, saturation and brightness", 11, view.width - 8, &hint), view.x + 4, y + 4, 11, ui.muted);
    y += 28;
    for (colors, 0..) |entry, i| {
        const row = ui.rect(view.x, y, view.width, 30);
        const shown = visible(view, y, 30);
        const open = expanded_color == i;
        const over = shown and ui.hovered(row);
        ui.rowFill(row, open, over);
        ui.framed(ui.rect(row.x + 7, row.y + 6, 18, 18), 3, rl.ColorFromHSV(entry.h.*, entry.s.*, entry.v.*), ui.hairline);
        ui.label(entry.name, row.x + 35, row.y + 8, 13, ui.text);
        ui.icon(if (open) .chevron_down else .chevron_right, .{ .x = row.x + row.width - 14, .y = row.y + 15 }, if (over or open) ui.text else ui.muted);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (ui.activate(row, entry.name, shown)) expanded_color = if (open) null else i;
        y += 38;
        if (expanded_color != i) continue;
        const pointers = [_]*f32{ entry.h, entry.s, entry.v };
        for (pointers, [_][:0]const u8{ "Hue", "Saturation", "Brightness" }, 0..) |pointer, label, j| {
            fields.field(100 + i * 3 + j, label, pointer, .{ 0, if (j == 0) 359 else 1 }, view, y, j == 0);
            y += geometry.row_height;
        }
        ui.label("Swatches: click to apply, right-click to save", view.x + 4, y + 2, 11, ui.muted);
        const size = (view.width - 8 * 4) / 8;
        for (Presets.store.swatches, 0..) |swatch, j| {
            const bounds = ui.rect(view.x + 4 + @as(f32, @floatFromInt(j)) * (size + 4), y + 22, size, 26);
            const pointed = visible(view, bounds.y, bounds.height) and ui.hovered(bounds);
            ui.framed(bounds, 3, rl.ColorFromHSV(swatch[0], swatch[1], swatch[2]), if (pointed) ui.text else ui.hairline);
            if (!pointed) continue;
            ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
            if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_RIGHT)) {
                color_notice = "Swatch saved.";
                Presets.saveSwatch(j, .{ entry.h.*, entry.s.*, entry.v.* }) catch {
                    color_notice = "Could not save swatch; previous color kept.";
                };
            } else if (rl.IsMouseButtonPressed(rl.MOUSE_BUTTON_LEFT)) {
                for (pointers, swatch) |pointer, value| if (!State.locked(pointer, scene)) {
                    pointer.* = value;
                };
            }
        }
        ui.label(color_notice, view.x + 4, y + 50, 10, ui.muted);
        y += 62;
    }
}

fn category(entry: settings.Setting) usize {
    if (std.mem.startsWith(u8, entry.name, "motion.") or std.mem.startsWith(u8, entry.name, "audio.")) return 2;
    if (std.mem.indexOf(u8, entry.name, "color") != null or std.mem.startsWith(u8, entry.name, "halo.hue") or std.mem.startsWith(u8, entry.name, "halo.saturation") or std.mem.startsWith(u8, entry.name, "halo.brightness")) return 1;
    return 0;
}
fn friendly(entry: settings.Setting, buffer: *[96]u8) [:0]const u8 {
    if (entry.label) |label| return label;
    for (colors) |entry_color| {
        for ([_]*f32{ entry_color.h, entry_color.s, entry_color.v }, [_][]const u8{ "hue", "saturation", "brightness" }) |pointer, suffix| {
            if (entry.target == .scalar and entry.target.scalar == pointer) {
                const name = if (std.mem.indexOf(u8, entry_color.name, " / ")) |split| entry_color.name[split + 3 ..] else entry_color.name;
                return std.mem.printSentinel(buffer, "{s} {s}", .{ name, suffix }, 0) catch unreachable;
            }
        }
    }
    return std.mem.printSentinel(buffer, "{s}", .{entry.name}, 0) catch unreachable;
}
fn matches(entry: settings.Setting, group: usize) bool {
    if (entry.target != .scalar or !entry.visual() or category(entry) != group) return false;
    if (group != 2 and !std.mem.startsWith(u8, entry.name, selected_layer.prefix())) return false;
    var buffer: [96]u8 = undefined;
    const query = std.mem.sliceTo(&search, 0);
    return query.len == 0 or std.ascii.findIgnoreCase(entry.name, query) != null or std.ascii.findIgnoreCase(friendly(entry, &buffer), query) != null;
}
pub fn inspectorHeight() f32 {
    var height: f32 = 112 + (if (choosing_layer) @as(f32, @floatFromInt(Element.all.len)) * 32 else 0);
    for (0..3) |group| {
        height += 34;
        if (collapsed[group] and search[0] == 0) continue;
        for (settings.entries) |entry| if (matches(entry, group)) {
            height += geometry.row_height;
        };
    }
    return height + 24;
}
pub fn inspectorElement() Element {
    return selected_layer;
}
pub fn selectLayer(element: Element) void {
    selected_layer = element;
    search = @splat(0);
}
pub fn drawInspector(scene: *Scene, view: rl.Rectangle, scroll: f32) void {
    var y = view.y - scroll;
    const top_shown = visible(view, y, 28);
    if (ui.iconButton(ui.rect(view.x, y, 28, 28), .chevron_left, "Previous layer", false, top_shown)) selected_layer = neighbor(selected_layer, false);
    if (ui.dropdown(ui.rect(view.x + 34, y, view.width - 68, 28), selected_layer.info().short, choosing_layer, top_shown)) choosing_layer = !choosing_layer;
    if (ui.iconButton(ui.rect(view.x + view.width - 28, y, 28, 28), .chevron_right, "Next layer", false, top_shown)) selected_layer = neighbor(selected_layer, true);
    y += 34;
    if (choosing_layer) {
        for (Element.all) |candidate| {
            const name = candidate.info().short;
            const row = ui.rect(view.x + 34, y, view.width - 68, 28);
            const shown = visible(view, y, 28);
            const over = shown and ui.hovered(row);
            ui.rowFill(row, selected_layer == candidate, over);
            ui.label(name, row.x + 10, row.y + 7, 13, ui.text);
            if (selected_layer == candidate) ui.icon(.check, .{ .x = row.x + row.width - 14, .y = row.y + 14 }, ui.accent);
            if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
            if (ui.activate(row, name, shown)) {
                selected_layer = candidate;
                choosing_layer = false;
            }
            y += 32;
        }
    }
    const third = (view.width - 12) / 3;
    const layer = selected_layer;
    const enabled = layer.enabled();
    const owned = blk: {
        for (settings.entries, scene.owned) |entry, owns| if (entry.target == .boolean and entry.target.boolean == enabled) break :blk owns;
        break :blk false;
    };
    if (button(view, view.x, y, third, if (owned) "Lua owns" else if (enabled.*) "Visible" else "Hidden", enabled.*, !owned)) enabled.* = !enabled.*;
    if (button(view, view.x + third + 6, y, third, "Solo", Element.solo == layer, scene.usesBuiltin())) Element.solo = if (Element.solo == layer) null else layer;
    if (button(view, view.x + 2 * (third + 6), y, third, "Reset layer", false, true)) State.resetPrefix(layer.prefix(), scene);
    y += 36;
    textInput(view, y, &search);
    if (search[0] == 0 and !text_editing) ui.label("Search this layer...", view.x + 12, y + 7, 12, ui.faint);
    if (visible(view, y, 28)) ui.icon(.search, .{ .x = view.x + view.width - 18, .y = y + 14 }, ui.muted);
    y += 42;
    var count: usize = 0;
    for ([_][:0]const u8{ "Shape", "Color", "Global response" }, 0..) |label, group| {
        const shown = visible(view, y, 28);
        if (ui.disclosure(ui.rect(view.x, y, view.width - 62, 28), label, !collapsed[group] or search[0] != 0, shown)) collapsed[group] = !collapsed[group];
        if (ui.ghostButton(ui.rect(view.x + view.width - 56, y + 2, 56, 24), "Reset", false, shown)) {
            for (settings.entries, 0..) |entry, i| if (matches(entry, group) and !scene.owned[i]) entry.set(State.defaults[i]);
        }
        ui.hline(view.x, y + 31, view.width, ui.divider);
        y += 34;
        if (collapsed[group] and search[0] == 0) continue;
        for (settings.entries, 0..) |entry, i| {
            if (!matches(entry, group)) continue;
            var buffer: [96]u8 = undefined;
            fields.field(5000 + i, friendly(entry, &buffer), entry.target.scalar, .{ @floatCast(entry.min), @floatCast(entry.max) }, view, y, false);
            y += geometry.row_height;
            count += 1;
        }
    }
    if (count == 0) ui.label("No matching controls. Try another search.", view.x + 4, y + 6, 12, ui.muted);
}
