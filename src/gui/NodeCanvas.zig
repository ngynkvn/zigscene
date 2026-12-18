//! Interactive live node network canvas (Signals / Visuals / FX & Mix / Output).
//! Designed for laptop trackpads and click-to-drag workflows: left-drag empty
//! canvas or two-finger swipe to pan, Cmd/Ctrl+scroll or toolbar +/- to zoom,
//! drag or click-to-connect cables, drag-out-to-add operators, and a full
//! parameter/modulation inspector without requiring middle- or right-clicks.
const std = @import("std");
const builtin = @import("builtin");
const rl = @import("raylib");
const ui = @import("theme.zig");
const Config = @import("../core/config.zig");
const G = @import("../graph/Graph.zig");
const Eval = @import("../graph/Eval.zig");
const V = rl.Vector2;
const Rect = rl.Rectangle;

pub const Action = enum { open_layers };

pub var open = true;
pub var palette = false;
var split = true;
var split_ratio: f32 = 0.36;
var inspector = true;
var zoom: f32 = 0.72;
var offset: V = .{};
var selected: ?u16 = null;
var dragging: ?u16 = null;
var panning = false;
var pan_origin: V = .{};
var pan_moved = false;
var cable: ?u16 = null;
var cable_sticky = false;
var cable_origin: V = .{};
var pending_wire_src: ?u16 = null;
var slider: ?usize = null;
var mod_slider: ?usize = null;
var mod_picker_param: ?usize = null;
var patch_menu = false;
var resizing_split = false;
var previous: V = .{};
var query: [40]u8 = @splat(0);
var query_len: usize = 0;
var menu_index: usize = 0;
var menu_first: usize = 0;
var insert_fx = false;
var menu_anchor: V = .{};
var insertion: V = .{};
var notice: [:0]const u8 = "";
var fit_next = true;
var last_network_size: V = .{};
var inspector_scroll: f32 = 0;
var last_empty_click_time: f64 = -10;
var last_empty_click_pos: V = .{};

const toolbar_h: f32 = 34;
const card_w: f32 = 168;
const card_h: f32 = 100;
const split_min_ratio: f32 = 0.22;
const split_max_ratio: f32 = 0.68;

pub fn isSplit() bool {
    return split;
}
pub fn setSplit(value: bool) void {
    if (split != value) {
        split = value;
        fit_next = true;
    }
}
pub fn isTyping() bool {
    return palette;
}
pub fn toggle() void {
    open = !open;
    cancel();
    fit_next = open;
}
pub fn toggleInspector() void {
    inspector = !inspector;
}
pub fn resetView() void {
    cancel();
    split = true;
    split_ratio = 0.36;
    inspector = true;
    selected = null;
    inspector_scroll = 0;
    notice = "";
    fit_next = true;
}
pub fn cancel() void {
    palette = false;
    patch_menu = false;
    dragging = null;
    panning = false;
    pan_moved = false;
    cable = null;
    cable_sticky = false;
    pending_wire_src = null;
    slider = null;
    mod_slider = null;
    mod_picker_param = null;
    resizing_split = false;
}
pub fn handleEscape() bool {
    if (!open) return false;
    if (patch_menu) {
        patch_menu = false;
        return true;
    }
    if (palette) {
        palette = false;
        pending_wire_src = null;
        return true;
    }
    if (cable != null) {
        cable = null;
        cable_sticky = false;
        return true;
    }
    if (mod_picker_param != null) {
        mod_picker_param = null;
        return true;
    }
    if (selected != null) {
        selected = null;
        return true;
    }
    return false;
}

fn point(x: f32, y: f32) V {
    return .{ .x = x, .y = y };
}
fn distSq(a: V, b: V) f32 {
    const dx = a.x - b.x;
    const dy = a.y - b.y;
    return dx * dx + dy * dy;
}
fn pos(view: Rect, x: f32, y: f32) V {
    return point(view.x + offset.x + x * zoom, view.y + offset.y + y * zoom);
}
fn world(view: Rect, p: V) V {
    return point((p.x - view.x - offset.x) / zoom, (p.y - view.y - offset.y) / zoom);
}
fn zoomAt(view: Rect, pivot: V, steps: f32) void {
    const anchor = world(view, pivot);
    zoom = std.math.clamp(zoom * std.math.pow(f32, 1.14, steps), 0.1, 2.0);
    offset = point(pivot.x - view.x - anchor.x * zoom, pivot.y - view.y - anchor.y * zoom);
}
fn applyWheelNav(view: Rect, mouse: V, wheel: V, zoom_mod: bool, shift: bool, mac_trackpad: bool) void {
    if (wheel.x == 0 and wheel.y == 0) return;
    if (zoom_mod) {
        const delta = if (@abs(wheel.y) >= @abs(wheel.x)) wheel.y else wheel.x;
        zoomAt(view, mouse, delta * 0.85);
    } else if (mac_trackpad) {
        // Two-finger trackpad swipe pans smoothly in 2D on macOS.
        offset.x += wheel.x * 28;
        offset.y += wheel.y * 28;
    } else if (@abs(wheel.x) > 0.01 or shift) {
        offset.x += (if (@abs(wheel.x) > 0.01) wheel.x else wheel.y) * 28;
        if (@abs(wheel.x) > 0.01) offset.y += wheel.y * 28;
    } else {
        zoomAt(view, mouse, wheel.y);
    }
}
fn fit(view: Rect) void {
    const nodes = G.active.nodes[0..G.active.node_count];
    if (nodes.len == 0) return;
    var lo = point(nodes[0].x, nodes[0].y);
    var hi = lo;
    for (nodes) |n| {
        lo = point(@min(lo.x, n.x), @min(lo.y, n.y));
        hi = point(@max(hi.x, n.x + card_w), @max(hi.y, n.y + card_h));
    }
    const avail_w = @max(40, view.width - 44);
    const avail_h = @max(40, view.height - toolbar_h - 48);
    zoom = std.math.clamp(@min(avail_w / @max(1, hi.x - lo.x), avail_h / @max(1, hi.y - lo.y)), 0.1, 1.35);
    offset = point(
        (view.width - (hi.x - lo.x) * zoom) / 2 - lo.x * zoom,
        toolbar_h + (view.height - toolbar_h - (hi.y - lo.y) * zoom) / 2 - lo.y * zoom,
    );
}
fn port(view: Rect, n: G.Node, slot: ?u8) V {
    return pos(view, n.x + if (slot == null) card_w else 0, n.y + 42 + @as(f32, @floatFromInt(slot orelse 0)) * 26);
}
fn wire(a: V, b: V, color: rl.Color, thickness: f32) void {
    const bend = @max(28, @abs(b.x - a.x) * 0.42);
    const c1 = point(a.x + bend, a.y);
    const c2 = point(b.x - bend, b.y);
    rl.DrawSplineSegmentBezierCubic(a, c1, c2, b, thickness + 2, rl.Fade(ui.hairline, 0.7));
    rl.DrawSplineSegmentBezierCubic(a, c1, c2, b, thickness, color);
}
fn fitThumbnail(bounds: Rect, texture_width: f32, texture_height: f32) Rect {
    const aspect = texture_width / texture_height;
    const w = @min(bounds.width, bounds.height * aspect);
    const h = @min(bounds.height, bounds.width / aspect);
    return ui.rect(bounds.x + (bounds.width - w) / 2, bounds.y + (bounds.height - h) / 2, w, h);
}

fn tint(n: G.Node) rl.Color {
    return familyColor(n.kind.family());
}
fn familyColor(family: G.Family) rl.Color {
    return switch (family) {
        .signal => ui.accent,
        .visual => .{ .r = 132, .g = 176, .b = 252, .a = 255 },
        .fx => .{ .r = 250, .g = 180, .b = 120, .a = 255 },
        .output => ui.text,
    };
}
fn familyTag(family: G.Family) [:0]const u8 {
    return switch (family) {
        .signal => "SIG",
        .visual => "VIS",
        .fx => "FX",
        .output => "OUT",
    };
}
fn canConnectWire(src_id: u16, dst: G.Node, slot: u8) bool {
    if (src_id == dst.id) return false;
    const src = G.active.nodePtr(src_id) orelse return false;
    const out_type = src.kind.outputType() orelse return false;
    if (slot >= dst.kind.inputCount()) return false;
    return out_type == dst.kind.inputType(slot);
}
fn firstCompatibleSlot(src_id: u16, dst: G.Node) ?u8 {
    var fallback: ?u8 = null;
    for (0..dst.kind.inputCount()) |slot_usize| {
        const slot: u8 = @intCast(slot_usize);
        if (!canConnectWire(src_id, dst, slot)) continue;
        if (G.active.inputSource(dst.id, slot) == null) return slot;
        if (fallback == null) fallback = slot;
    }
    return fallback;
}
fn kindAcceptsSource(kind: G.NodeKind, src_id: ?u16) bool {
    const sid = src_id orelse return kind != .output or G.active.outputNodeIndex() == null;
    const src = G.active.nodePtr(sid) orelse return true;
    const out_type = src.kind.outputType() orelse return true;
    if (kind == .output and G.active.outputNodeIndex() != null) return false;
    for (0..kind.inputCount()) |slot| {
        if (kind.inputType(@intCast(slot)) == out_type) return true;
    }
    // Signal sources can also modulate any visual/FX operator's parameters.
    return out_type == .signal and kind.paramDefs().len > 0 and kind.family() != .output;
}

fn matchesQuery(title: []const u8) bool {
    if (query_len == 0) return true;
    var matched: usize = 0;
    for (title) |ch| {
        if (matched < query_len and std.ascii.toLower(ch) == std.ascii.toLower(query[matched])) matched += 1;
    }
    return matched == query_len;
}

fn spawnOperator(kind: G.NodeKind) void {
    if (insert_fx) {
        palette = false;
        selected = G.active.insertOutputEffect(kind, card_w + 56) orelse {
            notice = "Check Output connection and node limit";
            return;
        };
        inspector = true;
        inspector_scroll = 0;
        mod_picker_param = null;
        fit_next = true;
        notice = "";
        return;
    }
    var x = insertion.x;
    var y = insertion.y;
    // Nudge slightly if stacking directly on an existing node.
    for (0..6) |_| {
        var overlaps = false;
        for (G.active.nodes[0..G.active.node_count]) |n| {
            if (@abs(n.x - x) < 22 and @abs(n.y - y) < 22) {
                overlaps = true;
                break;
            }
        }
        if (!overlaps) break;
        x += 28;
        y += 28;
    }
    const created = G.active.addNode(kind, x, y);
    if (created) |new_id| {
        selected = new_id;
        inspector_scroll = 0;
        mod_picker_param = null;
        notice = "";
        if (pending_wire_src) |src_id| {
            if (G.active.nodePtr(new_id)) |dst| {
                if (firstCompatibleSlot(src_id, dst.*)) |slot| {
                    if (!G.active.connect(src_id, new_id, slot)) notice = "Incompatible connection or cycle";
                } else if (dst.kind.paramDefs().len > 0) {
                    _ = G.active.connectParamMod(src_id, new_id, 0, 0.35, false);
                }
            }
        }
    } else {
        notice = "Node limit reached";
    }
    pending_wire_src = null;
    palette = false;
}

fn firstVisible(first: usize, index: usize, rows: usize, count: usize) usize {
    return @min(@max(first, (index + 1) -| rows), index, count -| rows);
}

fn operatorMenu(view: Rect, mouse: V) void {
    const w = @min(252, @max(120, view.width - 16));
    const h = @min(if (insert_fx) @as(f32, 174) else 420, @max(100, view.height - toolbar_h - 14));
    const mx = std.math.clamp(menu_anchor.x, view.x + 8, @max(view.x + 8, view.x + view.width - w - 8));
    const my = std.math.clamp(menu_anchor.y, view.y + toolbar_h + 4, @max(view.y + toolbar_h + 4, view.y + view.height - h - 8));
    const menu = ui.rect(mx, my, w, h);
    ui.card(menu);

    var c = rl.GetCharPressed();
    while (c > 0) : (c = rl.GetCharPressed()) {
        if (c >= 32 and c < 127 and query_len + 1 < query.len) {
            query[query_len] = @intCast(c);
            query_len += 1;
            menu_index = 0;
        }
    }
    if ((rl.IsKeyPressed(rl.KEY_BACKSPACE) or rl.IsKeyPressedRepeat(rl.KEY_BACKSPACE)) and query_len > 0) {
        query_len -= 1;
        menu_index = 0;
    }
    query[query_len] = 0;

    // Collect matching operators grouped by family.
    var list: [G.NodeKind.all.len]G.NodeKind = undefined;
    var count: usize = 0;
    const families = [_]G.Family{ .signal, .visual, .fx };
    for (families) |fam| {
        for (G.NodeKind.all) |kind| {
            if (kind.family() != fam) continue;
            if (insert_fx and (fam != .fx or kind.inputCount() != 1)) continue;
            if (!kindAcceptsSource(kind, pending_wire_src)) continue;
            if (!matchesQuery(kind.title())) continue;
            list[count] = kind;
            count += 1;
        }
    }
    const rows: usize = @intFromFloat(@floor((menu.height - 62) / 22));
    const wheel = if (ui.hoveredAt(menu, mouse)) rl.GetMouseWheelMoveV().y else 0;
    if (count > 0) {
        if (wheel != 0) {
            const limit = count -| rows;
            menu_first = if (wheel < 0) @min(limit, menu_first + 1) else @min(limit, menu_first -| 1);
            menu_index = std.math.clamp(menu_index, menu_first, @min(count, menu_first + rows) - 1);
        }
        if (rl.IsKeyPressed(rl.KEY_DOWN) or rl.IsKeyPressedRepeat(rl.KEY_DOWN)) menu_index = (menu_index + 1) % count;
        if (rl.IsKeyPressed(rl.KEY_UP) or rl.IsKeyPressedRepeat(rl.KEY_UP)) menu_index = (menu_index + count - 1) % count;
        if (menu_index >= count) menu_index = count - 1;
    } else menu_index = 0;

    menu_first = firstVisible(menu_first, menu_index, rows, count);
    if (count > 0 and rl.IsKeyPressed(rl.KEY_ENTER)) {
        spawnOperator(list[menu_index]);
        return;
    }

    // Header / search input
    const search_box = ui.rect(menu.x + 8, menu.y + 8, menu.width - 16, 26);
    ui.framed(search_box, 4, ui.field, ui.accent);
    var prompt_buf: [64]u8 = undefined;
    const placeholder: [:0]const u8 = if (insert_fx) "Insert FX before Output" else if (pending_wire_src) |sid| blk: {
        const title = if (G.active.nodePtr(sid)) |src| src.kind.title() else "Node";
        break :blk std.mem.printSentinel(&prompt_buf, "Connect {s} to...", .{title}, 0) catch "Connect to...";
    } else "Type to filter operators...";
    ui.label(if (query_len == 0) placeholder else query[0..query_len :0], search_box.x + 8, search_box.y + 6, 12, if (query_len == 0) ui.muted else ui.text);

    var y = search_box.y + 32;
    const end = @min(count, menu_first + rows);
    for (list[menu_first..end], menu_first..) |kind, idx| {
        const fam = kind.family();
        const row = ui.rect(menu.x + 6, y, menu.width - 12, 21);
        const over = ui.hoveredAt(row, mouse);
        // A stationary pointer must not steal keyboard selection while filtering.
        if (over and distSq(mouse, previous) > 0) menu_index = idx;
        const highlighted = menu_index == idx;
        ui.rowFill(row, highlighted, over);
        ui.label(familyTag(fam), row.x + 5, row.y + 5, 10, familyColor(fam));
        ui.label(kind.title(), row.x + 34, row.y + 4, 12, if (highlighted) ui.text else ui.secondary);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (over and ui.primaryPressed()) {
            spawnOperator(kind);
            return;
        }
        y += 22;
    }
    if (count > rows) {
        const unit = 22 * @as(f32, @floatFromInt(rows)) / @as(f32, @floatFromInt(count));
        ui.fill(ui.rect(menu.x + w - 5, search_box.y + 32 + unit * @as(f32, @floatFromInt(menu_first)), 2, unit * @as(f32, @floatFromInt(rows))), ui.accent);
    }
    if (count == 0) {
        ui.label("No matching operators", menu.x + 12, y + 6, 12, ui.muted);
    }
    ui.label(if (w < 206) "Enter add · Esc close" else "Up/Down · Enter add · Esc close", menu.x + 10, menu.y + menu.height - 18, 10, ui.muted);
    if (rl.IsKeyPressed(rl.KEY_ESCAPE) or (ui.primaryPressed() and !ui.hoveredAt(menu, mouse))) {
        palette = false;
        pending_wire_src = null;
    }
}

fn showMenu(view: Rect, anchor_screen: V, spawn_at_anchor: bool, src_wire: ?u16) void {
    ui.clearFocus();
    palette = true;
    cable = null;
    cable_sticky = false;
    menu_first = 0;
    insert_fx = false;
    patch_menu = false;
    query_len = 0;
    menu_index = 0;
    pending_wire_src = src_wire;
    menu_anchor = anchor_screen;
    if (src_wire != null or spawn_at_anchor) {
        insertion = world(view, anchor_screen);
    } else if (selected) |sel_id| {
        if (G.active.nodePtr(sel_id)) |sel| {
            insertion = point(sel.x + card_w + 56, sel.y);
        } else {
            insertion = world(view, point(view.x + view.width * 0.5 - card_w * zoom * 0.5, view.y + toolbar_h + (view.height - toolbar_h) * 0.5 - card_h * zoom * 0.5));
        }
    } else {
        insertion = world(view, point(view.x + view.width * 0.5 - card_w * zoom * 0.5, view.y + toolbar_h + (view.height - toolbar_h) * 0.5 - card_h * zoom * 0.5));
    }
}

fn showEffects(view: Rect, anchor: V) void {
    const out = G.active.outputNodeIndex() orelse return;
    if (G.active.inputSource(G.active.nodes[out].id, 0) == null) {
        notice = "Connect Output first";
        return;
    }
    showMenu(view, anchor, false, null);
    insert_fx = true;
}

fn drawPatchMenu(view: Rect, anchor: Rect, mouse: V) void {
    const item_h: f32 = 38;
    const count = G.PatchKind.all.len;
    const w: f32 = @min(248, @max(180, view.width - 16));
    const h: f32 = @as(f32, @floatFromInt(count)) * item_h + 14;
    const menu = ui.rect(std.math.clamp(anchor.x, view.x + 6, @max(view.x + 6, view.x + view.width - w - 6)), anchor.y + anchor.height + 4, w, h);
    ui.card(menu);
    var y = menu.y + 7;
    inline for (G.PatchKind.all) |patch| {
        const row = ui.rect(menu.x + 6, y, menu.width - 12, item_h - 2);
        const over = ui.hoveredAt(row, mouse);
        ui.rowFill(row, false, over);
        ui.label(patch.name(), row.x + 8, row.y + 4, 12, ui.text);
        var sum_buf: [256]u8 = undefined;
        ui.label(ui.fitted(patch.summary(), 10, row.width - 16, &sum_buf), row.x + 8, row.y + 20, 10, ui.muted);
        if (over) ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        if (over and ui.primaryPressed()) {
            G.active = G.Graph.starterPatch(patch);
            selected = null;
            mod_picker_param = null;
            fit_next = true;
            notice = "";
            patch_menu = false;
            return;
        }
        y += item_h;
    }
    if (rl.IsKeyPressed(rl.KEY_ESCAPE) or (ui.primaryPressed() and !ui.hoveredAt(menu, mouse) and !ui.hoveredAt(anchor, mouse))) {
        patch_menu = false;
    }
}

fn networkBounds(bounds: Rect) Rect {
    var view = bounds;
    if (split) {
        const preview_w = @round(bounds.width * std.math.clamp(split_ratio, split_min_ratio, split_max_ratio));
        view.x += preview_w;
        view.width = @max(1, bounds.width - preview_w);
    }
    return view;
}
pub fn previewBounds(bounds: Rect) Rect {
    var preview = bounds;
    if (open and split) {
        preview.width = @max(1, @round(bounds.width * std.math.clamp(split_ratio, split_min_ratio, split_max_ratio)));
    }
    return preview;
}
fn splitHandleRect(bounds: Rect) Rect {
    const net = networkBounds(bounds);
    return ui.rect(net.x - 5, bounds.y, 10, bounds.height);
}
pub fn pointerOver(bounds: Rect) bool {
    return open and (dragging != null or panning or cable != null or slider != null or mod_slider != null or resizing_split or
        (split and ui.hovered(splitHandleRect(bounds))) or
        ui.hovered(networkBounds(bounds)));
}

const Hit = struct { id: u16, slot: ?u8 = null, output: bool = false };
fn hitNode(view: Rect, mouse: V) ?Hit {
    var pick: ?Hit = null;
    var distance: f32 = 169; // 13px forgiving radius for laptop trackpads
    var i = G.active.node_count;
    while (i > 0) {
        i -= 1;
        const n = G.active.nodes[i];
        var j = n.kind.inputCount();
        while (j > 0) {
            j -= 1;
            const pin = port(view, n, @intCast(j));
            const d = distSq(pin, mouse);
            if (d <= 36) return .{ .id = n.id, .slot = @intCast(j) };
            if (d < distance) {
                distance = d;
                pick = .{ .id = n.id, .slot = @intCast(j) };
            }
        }
        if (n.kind.outputType() != null) {
            const pin = port(view, n, null);
            const d = distSq(pin, mouse);
            if (d <= 49) return .{ .id = n.id, .output = true };
            if (d < distance) {
                distance = d;
                pick = .{ .id = n.id, .output = true };
            }
        }
        const p = pos(view, n.x, n.y);
        if (ui.hoveredAt(ui.rect(p.x, p.y, card_w * zoom, card_h * zoom), mouse)) return pick orelse Hit{ .id = n.id };
    }
    return pick;
}

fn drawGrid(view: Rect) void {
    const spacing = @max(18.0, 32.0 * zoom);
    const start_x = view.x + @mod(offset.x, spacing);
    const start_y = view.y + toolbar_h + @mod(offset.y - toolbar_h, spacing);
    const dot_color = rl.Color{ .r = 56, .g = 62, .b = 70, .a = if (split) 190 else 130 };
    var y = start_y;
    while (y < view.y + view.height) : (y += spacing) {
        var x = start_x;
        while (x < view.x + view.width) : (x += spacing) {
            rl.DrawRectangleRec(ui.rect(@round(x), @round(y), 1.5, 1.5), dot_color);
        }
    }
}

fn duplicateNode(graph: *G.Graph, id: u16) ?u16 {
    const copy_id = graph.duplicateNode(id) orelse return null;
    const copy = graph.nodePtr(copy_id).?;
    if (copy.sync_host) detachSyncHost(copy);
    return copy_id;
}

fn detachSyncHost(n: *G.Node) void {
    switch (n.kind) {
        .vis_marbling => {
            n.params[0] = Config.Marbling.scale;
            n.params[1] = Config.Marbling.speed;
            n.params[2] = Config.Marbling.distortion;
            n.params[3] = Config.Marbling.contours;
            n.params[4] = Config.Marbling.dots;
            n.params[5] = Config.Marbling.grain;
            n.params[6] = Config.Marbling.response;
        },
        .fx_chromatic => {
            n.params[0] = Config.Shader.chroma_factor;
            n.params[1] = Config.Shader.noise_factor;
        },
        .vis_halo => {
            n.params[0] = Config.Visualizer.Halo.radius;
            n.params[1] = Config.Visualizer.Halo.depth;
            n.params[2] = Config.Visualizer.Halo.spin;
            n.params[3] = Config.Visualizer.Halo.hue;
            n.params[4] = Config.Visualizer.Halo.saturation;
            n.params[5] = Config.Visualizer.Halo.brightness;
        },
        .vis_spectrum => {
            n.params[0] = Config.Visualizer.Spectrum.gain;
            n.params[1] = Config.Visualizer.Spectrum.height;
            n.params[2] = Config.Visualizer.Spectrum.color1.x;
            n.params[3] = Config.Visualizer.Spectrum.color2.x;
        },
        .vis_wave_lines => {
            n.params[0] = Config.Visualizer.WaveFormLine.amplitude;
            n.params[1] = Config.Visualizer.WaveFormLine.color1.x;
            n.params[2] = Config.Visualizer.WaveFormLine.color2.x;
        },
        .vis_wave_bars => {
            n.params[0] = Config.Visualizer.WaveFormBar.amplitude;
            n.params[1] = Config.Visualizer.WaveFormBar.base_h;
            n.params[2] = Config.Visualizer.WaveFormBar.trail_decay;
            n.params[3] = Config.Visualizer.WaveFormBar.color1.x;
        },
        .vis_bubble => {
            n.params[0] = Config.Visualizer.Bubble.ring_radius;
            n.params[1] = Config.Visualizer.Bubble.sphere_radius;
            n.params[2] = Config.Visualizer.Bubble.effect;
            n.params[3] = Config.Visualizer.Bubble.color1.x;
            n.params[4] = Config.Visualizer.Bubble.color2.x;
        },
        else => {},
    }
    n.clampParams();
    n.sync_host = false;
}

fn drawSliderBar(track: Rect, ratio: f32, live_ratio: ?f32, accent: rl.Color, is_hue: bool, hovered: bool, active: bool) void {
    const cy = track.y + track.height * 0.5;
    if (is_hue) {
        for (0..6) |seg| {
            const sx = track.x + @as(f32, @floatFromInt(seg)) * track.width / 6;
            const a = rl.ColorFromHSV(@as(f32, @floatFromInt(seg)) * 60, 0.72, 0.92);
            const b = rl.ColorFromHSV(@as(f32, @floatFromInt(seg + 1)) * 60, 0.72, 0.92);
            rl.DrawRectangleGradientEx(ui.rect(sx, cy - 2.5, track.width / 6 + 1, 5), a, a, b, b);
        }
    } else {
        ui.rounded(ui.rect(track.x, cy - 2, track.width, 4), 2, ui.divider);
        if (ratio > 0) ui.rounded(ui.rect(track.x, cy - 2, @max(4, track.width * ratio), 4), 2, accent);
    }
    if (live_ratio) |lr| {
        const bx = track.x + ratio * track.width;
        const lx = track.x + lr * track.width;
        if (@abs(lx - bx) > 0.8) ui.rounded(ui.rect(@min(bx, lx), cy - 3, @abs(lx - bx), 6), 2, rl.Fade(ui.accent_hover, 0.55));
        rl.DrawCircleV(point(lx, cy), 3.4, ui.accent_hover);
    }
    const knob = point(track.x + ratio * track.width, cy);
    const radius: f32 = if (hovered or active) 6.0 else 5.0;
    if (active) rl.DrawCircleV(knob, 10, rl.Fade(accent, 0.22));
    rl.DrawCircleV(knob, radius + 1, ui.hairline);
    rl.DrawCircleV(knob, radius, ui.text);
}

fn drawInspector(dock: Rect, eval: *const Eval, mouse: V, enabled: bool, primary_down: bool, primary_up: bool, secondary_down: bool) ?Action {
    var action: ?Action = null;
    const sel_id = selected orelse return null;
    const n = G.active.nodePtr(sel_id) orelse {
        selected = null;
        return null;
    };
    const controls_enabled = enabled and !palette and !patch_menu;
    ui.fill(dock, ui.surface);
    ui.vline(dock.x, dock.y, dock.height, ui.hairline);

    // Header: title + family tag
    const fam_color = tint(n.*);
    ui.fill(ui.rect(dock.x + 1, dock.y, dock.width - 1, toolbar_h), ui.well);
    ui.hline(dock.x, dock.y + toolbar_h - 1, dock.width, ui.hairline);
    const tag_rect = ui.rect(dock.x + 8, dock.y + 9, 30, 16);
    ui.framed(tag_rect, 3, ui.background, fam_color);
    ui.centered(familyTag(n.kind.family()), tag_rect, 9, fam_color);
    var title_buf: [256]u8 = undefined;
    ui.label(ui.fitted(n.kind.title(), 13, dock.width - 78, &title_buf), dock.x + 44, dock.y + 10, 13, ui.text);

    if (ui.iconButton(ui.rect(dock.x + dock.width - 29, dock.y + 5, 24, 24), .close, "Hide inspector (I)", false, controls_enabled)) {
        inspector = false;
        fit_next = true;
        return null;
    }

    // Quick node actions (all left-clickable on laptop)
    var y = dock.y + toolbar_h + 8;
    const inner_x = dock.x + 8;
    const inner_w = dock.width - 16;
    if (n.kind != .output) {
        const has_display = n.kind.outputType() == .texture;
        const gap: f32 = 4;
        const btn_count: f32 = if (has_display) 4 else 3;
        const bw = (inner_w - gap * (btn_count - 1)) / btn_count;
        var bx = inner_x;
        if (ui.button(ui.rect(bx, y, bw, 24), "Bypass", n.bypass, controls_enabled)) n.bypass = !n.bypass;
        bx += bw + gap;
        if (has_display) {
            const is_disp = G.active.display_node == n.id;
            const disp_btn = ui.rect(bx, y, bw, 24);
            if (ui.button(disp_btn, "View", is_disp, controls_enabled)) G.active.display_node = if (is_disp) null else n.id;
            ui.tooltip(disp_btn, "Preview this node's texture directly");
            bx += bw + gap;
        }
        const dup_btn = ui.rect(bx, y, bw, 24);
        if (ui.button(dup_btn, "Dup", false, controls_enabled)) {
            if (duplicateNode(&G.active, n.id)) |copy_id| {
                selected = copy_id;
                mod_picker_param = null;
                inspector_scroll = 0;
                return null;
            } else notice = "Node limit reached";
        }
        ui.tooltip(dup_btn, "Duplicate node (Cmd/Ctrl+D)");
        bx += bw + gap;
        const del_btn = ui.rect(bx, y, bw, 24);
        if (ui.button(del_btn, "Del", false, controls_enabled)) {
            if (G.active.removeNode(n.id)) {
                selected = null;
                mod_picker_param = null;
                return null;
            }
        }
        ui.tooltip(del_btn, "Remove node (Backspace)");
        y += 30;
    }

    const list = ui.rect(dock.x + 1, y, dock.width - 1, @max(1, dock.y + dock.height - y));
    if (controls_enabled and ui.hoveredAt(list, mouse)) {
        const wheel = rl.GetMouseWheelMoveV();
        if (wheel.y != 0) inspector_scroll -= wheel.y * 28;
    }

    ui.beginScissor(list, inspector_scroll);
    defer ui.endScissor();
    var cy = y - inspector_scroll;
    const start_cy = cy;

    // Signal live readout
    if (n.kind.family() == .signal) {
        var sig_buf: [32]u8 = undefined;
        const val = eval.nodeSignal(n.id);
        const s_label = std.mem.printSentinel(&sig_buf, "Live value: {d:.2}", .{val}, 0) catch "Live";
        ui.label(s_label, inner_x, cy, 11, ui.accent);
        ui.fill(ui.rect(inner_x, cy + 16, inner_w, 4), ui.divider);
        ui.fill(ui.rect(inner_x, cy + 16, inner_w * std.math.clamp(val, 0, 1), 4), ui.accent);
        cy += 28;
    }

    // Input connections with 1-click Disconnect (no right-click required)
    if (n.kind.inputCount() > 0) {
        ui.heading("Inputs", inner_x, cy, inner_w);
        cy += 22;
        for (0..n.kind.inputCount()) |slot_usize| {
            const slot: u8 = @intCast(slot_usize);
            const row = ui.rect(inner_x, cy, inner_w, 24);
            ui.framed(row, 3, ui.well, ui.divider);
            const slot_name = n.kind.inputName(slot);
            ui.label(slot_name, row.x + 6, row.y + 6, 11, ui.muted);
            const label_x = row.x + ui.textWidth(slot_name, 11) + 14;
            if (G.active.inputSource(n.id, slot)) |src_id| {
                const src_title = if (G.active.nodePtr(src_id)) |src| src.kind.title() else "Connected";
                var src_buf: [256]u8 = undefined;
                ui.label(ui.fitted(src_title, 11, @max(20, row.x + row.width - 28 - label_x), &src_buf), label_x, row.y + 6, 11, ui.text);
                if (ui.iconButton(ui.rect(row.x + row.width - 24, row.y + 1, 22, 22), .close, "Disconnect wire", false, controls_enabled and ui.overlapsView(list, row.y, row.height))) {
                    _ = G.active.disconnect(n.id, slot);
                }
            } else {
                ui.label("Unconnected", label_x, row.y + 6, 11, ui.faint);
            }
            cy += 28;
        }
        cy += 4;
    }

    // Scene Layers quick toggles directly in Network
    if (n.kind == .vis_scene) {
        ui.heading("Scene layers", inner_x, cy, inner_w);
        cy += 24;
        const toggles = .{
            .{ "Halo", &Config.Scene.halo },
            .{ "Spectrum", &Config.Scene.spectrum },
            .{ "Wave lines", &Config.Scene.wave_lines },
            .{ "Wave bars", &Config.Scene.wave_bars },
            .{ "3D Bubble", &Config.Scene.bubble },
        };
        inline for (toggles) |item| {
            if (ui.checkbox(ui.rect(inner_x, cy, inner_w, 26), item[0], item[1].*, controls_enabled and ui.overlapsView(list, cy, 26))) {
                item[1].* = !item[1].*;
            }
            cy += 28;
        }
        cy += 4;
        if (ui.button(ui.rect(inner_x, cy, inner_w, 26), "Open Layers & Colors", false, controls_enabled and ui.overlapsView(list, cy, 26))) {
            action = .open_layers;
        }
        cy += 34;
    } else if (n.sync_host) {
        // Synced default starter node: allow quick enable + 1-click detach into independent node controls.
        const banner = ui.rect(inner_x, cy, inner_w, 52);
        ui.framed(banner, 4, ui.well, ui.divider);
        ui.label("Linked to Layers panel", banner.x + 8, banner.y + 6, 11, ui.secondary);
        if (ui.button(ui.rect(banner.x + 8, banner.y + 24, banner.width - 16, 22), "Edit in node (Detach)", false, controls_enabled and ui.overlapsView(list, banner.y, banner.height))) {
            detachSyncHost(n);
        }
        cy += 60;
        if (n.kind == .vis_marbling) {
            if (ui.checkbox(ui.rect(inner_x, cy, inner_w, 26), "Marbling visible", Config.Marbling.enabled, controls_enabled and ui.overlapsView(list, cy, 26))) {
                Config.Marbling.enabled = !Config.Marbling.enabled;
            }
            cy += 30;
        }
        if (ui.button(ui.rect(inner_x, cy, inner_w, 26), "Open Layers panel", false, controls_enabled and ui.overlapsView(list, cy, 26))) {
            action = .open_layers;
        }
        cy += 34;
    } else if (n.kind.paramDefs().len > 0) {
        ui.heading("Parameters", inner_x, cy, inner_w);
        cy += 24;
        for (n.kind.paramDefs(), 0..) |def, i| {
            const p_idx: u8 = @intCast(i);
            const row_vis = ui.overlapsView(list, cy, 38);
            const changed = @abs(n.params[i] - def.default) > 1e-4;
            if (def.choice_count > 0) {
                // Laptop-friendly segmented stepper for discrete choices.
                const cur_choice: usize = @min(@as(usize, @intFromFloat(@max(0, @round(n.params[i])))), def.choice_count - 1);
                ui.label(def.label, inner_x, cy, 11, ui.secondary);
                cy += 16;
                const prev_r = ui.rect(inner_x, cy, 24, 24);
                const next_r = ui.rect(inner_x + inner_w - 24, cy, 24, 24);
                const mid_r = ui.rect(inner_x + 26, cy, inner_w - 52, 24);
                if (ui.iconButton(prev_r, .chevron_left, "Previous option", false, controls_enabled and row_vis)) {
                    const next_val = (cur_choice + def.choice_count - 1) % def.choice_count;
                    n.params[i] = @floatFromInt(next_val);
                }
                if (ui.buttonWithId(mid_r, n.kind.choiceLabel(i, cur_choice), 0x41000000 + @as(u64, n.id) * 16 + i, false, controls_enabled and row_vis)) {
                    const next_val = (cur_choice + 1) % def.choice_count;
                    n.params[i] = @floatFromInt(next_val);
                }
                if (ui.iconButton(next_r, .chevron_right, "Next option", false, controls_enabled and row_vis)) {
                    const next_val = (cur_choice + 1) % def.choice_count;
                    n.params[i] = @floatFromInt(next_val);
                }
                cy += 32;
                continue;
            }

            // Check active modulations on this parameter.
            var has_mod = false;
            for (G.active.param_mods[0..G.active.param_mod_count]) |m| {
                if (m.dst_node == n.id and m.param_index == p_idx) {
                    has_mod = true;
                    break;
                }
            }
            const cable_can_mod = if (cable) |src_id| blk: {
                if (src_id == n.id) break :blk false;
                const src = G.active.nodePtr(src_id) orelse break :blk false;
                break :blk src.kind.outputType() == .signal;
            } else false;

            const row = ui.rect(inner_x, cy, inner_w, 36);
            if (cable_can_mod and row_vis) {
                const over_drop = ui.hoveredAt(list, mouse) and ui.hoveredAt(row, mouse);
                ui.framed(ui.rect(row.x - 3, row.y - 2, row.width + 6, row.height + 2), 4, if (over_drop) ui.accent_soft else ui.well, ui.accent);
                if (over_drop and ((primary_up and !cable_sticky) or (primary_down and cable_sticky))) {
                    if (cable) |src_id| {
                        notice = if (G.active.connectParamMod(src_id, n.id, p_idx, 0.35, false)) "" else "Cannot modulate this parameter";
                        cable = null;
                        cable_sticky = false;
                    }
                }
            }

            // Header row: label, value, optional reset icon, ~ mod picker button
            const mod_btn = ui.rect(row.x + row.width - 22, cy, 22, 18);
            const reset_btn = ui.rect(mod_btn.x - 22, cy, 20, 18);
            var value_buf: [32]u8 = undefined;
            const val_str = if (def.max - def.min <= 0.1)
                std.mem.printSentinel(&value_buf, "{d:.4}", .{n.params[i]}, 0) catch ""
            else if (def.max <= 4)
                std.mem.printSentinel(&value_buf, "{d:.2}", .{n.params[i]}, 0) catch ""
            else
                std.mem.printSentinel(&value_buf, "{d:.1}", .{n.params[i]}, 0) catch "";
            const val_w = ui.textWidth(val_str, 11);
            const val_x = (if (changed) reset_btn.x else mod_btn.x) - val_w - 6;
            var lbl_buf: [256]u8 = undefined;
            ui.label(ui.fitted(def.label, 12, @max(32, val_x - row.x - 4), &lbl_buf), row.x, cy + 2, 12, ui.secondary);
            ui.label(val_str, val_x, cy + 3, 11, ui.muted);

            if (changed and ui.iconButton(reset_btn, .reset, "Reset to default", false, controls_enabled and row_vis)) {
                n.params[i] = def.default;
            }
            const picker_open = mod_picker_param == i;
            if (ui.buttonWithId(mod_btn, "~", 0x42000000 + @as(u64, n.id) * 16 + i, has_mod or picker_open, controls_enabled and row_vis)) {
                mod_picker_param = if (picker_open) null else i;
            }
            ui.tooltip(mod_btn, "Modulate with a Signal node");

            // Slider track
            const track = ui.rect(row.x, cy + 19, row.width, 16);
            const over_track = controls_enabled and row_vis and ui.hoveredAt(list, mouse) and ui.hoveredAt(track, mouse);
            if (over_track) {
                ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
                if (primary_down and !cable_sticky) slider = i;
                if (secondary_down) {
                    if (has_mod) G.active.removeParamModsFor(n.id, p_idx) else n.params[i] = def.default;
                }
            }
            if (controls_enabled and slider == i and rl.IsMouseButtonDown(0)) {
                const t = std.math.clamp((mouse.x - track.x) / @max(1, track.width), 0, 1);
                n.params[i] = def.min + (def.max - def.min) * t;
            }
            const ratio = if (def.max > def.min) std.math.clamp((n.params[i] - def.min) / (def.max - def.min), 0, 1) else 0;
            const live_ratio: ?f32 = if (has_mod and def.max > def.min)
                std.math.clamp((eval.effectiveParam(&G.active, n, i) - def.min) / (def.max - def.min), 0, 1)
            else
                null;
            drawSliderBar(track, ratio, live_ratio, fam_color, def.is_hue, over_track, slider == i);
            cy += 40;

            // Active modulation routes on this parameter (editable without right-click!)
            var mi: usize = 0;
            while (mi < G.active.param_mod_count) {
                const m = &G.active.param_mods[mi];
                if (m.dst_node != n.id or m.param_index != p_idx) {
                    mi += 1;
                    continue;
                }
                const mbox = ui.rect(inner_x, cy, inner_w, 42);
                const m_vis = ui.overlapsView(list, cy, 42);
                ui.framed(mbox, 3, ui.well, ui.divider);
                const src_title = if (G.active.nodePtr(m.src_node)) |src| src.kind.title() else "Signal";
                var mtitle_buf: [256]u8 = undefined;
                ui.label(ui.fitted(src_title, 10, mbox.width - 78, &mtitle_buf), mbox.x + 6, mbox.y + 4, 10, ui.accent);
                var pct_buf: [16]u8 = undefined;
                const pct: i32 = @intFromFloat(@round(m.amount * 100));
                const pct_s = std.mem.printSentinel(&pct_buf, "{s}{d}%", .{ if (pct > 0) "+" else "", pct }, 0) catch "0%";
                ui.label(pct_s, mbox.x + mbox.width - 68, mbox.y + 4, 10, ui.muted);
                if (ui.buttonWithId(ui.rect(mbox.x + mbox.width - 42, mbox.y + 2, 20, 16), "Inv", 0x43000000 + @as(u64, mi), m.invert, controls_enabled and m_vis)) {
                    m.invert = !m.invert;
                }
                if (ui.iconButton(ui.rect(mbox.x + mbox.width - 20, mbox.y + 1, 18, 18), .close, "Remove modulation", false, controls_enabled and m_vis)) {
                    G.active.removeParamModAt(mi);
                    continue;
                }
                const mtrack = ui.rect(mbox.x + 6, mbox.y + 22, mbox.width - 12, 16);
                const m_over = controls_enabled and m_vis and ui.hoveredAt(list, mouse) and ui.hoveredAt(mtrack, mouse);
                if (m_over) {
                    ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
                    if (primary_down and !cable_sticky) mod_slider = mi;
                }
                if (controls_enabled and mod_slider == mi and rl.IsMouseButtonDown(0)) {
                    const t = std.math.clamp((mouse.x - mtrack.x) / @max(1, mtrack.width), 0, 1);
                    m.amount = G.ParamMod.clampedAmount(-1.0 + 2.0 * t);
                }
                drawSliderBar(mtrack, (m.amount + 1.0) * 0.5, null, ui.accent, false, m_over, mod_slider == mi);
                cy += 46;
                mi += 1;
            }

            // Inline 1-click Signal picker when user clicks `~` on a laptop
            if (picker_open) {
                var sig_count: usize = 0;
                for (G.active.nodes[0..G.active.node_count]) |cand| {
                    if (cand.id != n.id and cand.kind.outputType() == .signal) sig_count += 1;
                }
                const ph: f32 = 24 + @as(f32, @floatFromInt(@max(@as(usize, 1), sig_count))) * 24;
                const pbox = ui.rect(inner_x, cy, inner_w, ph);
                ui.framed(pbox, 4, ui.background, ui.accent);
                ui.label("Pick a Signal node:", pbox.x + 6, pbox.y + 4, 10, ui.accent);
                var py = pbox.y + 20;
                if (sig_count == 0) {
                    if (ui.button(ui.rect(pbox.x + 6, py, pbox.width - 12, 20), "+ Add Audio Signal", false, controls_enabled and ui.overlapsView(list, py, 20))) {
                        if (G.active.addNode(.sig_audio, n.x - card_w - 60, n.y)) |new_sig| {
                            _ = G.active.connectParamMod(new_sig, n.id, p_idx, 0.35, false);
                            mod_picker_param = null;
                        }
                    }
                } else {
                    for (G.active.nodes[0..G.active.node_count]) |cand| {
                        if (cand.id == n.id or cand.kind.outputType() != .signal) continue;
                        var c_buf: [64]u8 = undefined;
                        const extra = if (cand.kind == .sig_audio) cand.kind.choiceLabel(0, @intFromFloat(@round(cand.params[0]))) else cand.kind.title();
                        const clbl = if (cand.kind == .sig_audio)
                            (std.mem.printSentinel(&c_buf, "Audio: {s}", .{extra}, 0) catch cand.kind.title())
                        else
                            cand.kind.title();
                        if (ui.buttonWithId(ui.rect(pbox.x + 6, py, pbox.width - 12, 20), clbl, 0x44000000 + @as(u64, cand.id) * 16 + i, false, controls_enabled and ui.overlapsView(list, py, 20))) {
                            notice = if (G.active.connectParamMod(cand.id, n.id, p_idx, 0.35, false)) "" else "Cannot modulate this parameter";
                            mod_picker_param = null;
                        }
                        py += 24;
                    }
                }
                cy += ph + 6;
            }
        }
    } else {
        ui.label("Final graph output.", inner_x, cy, 12, ui.muted);
        cy += 22;
    }

    const total_h = (cy - start_cy) + 16;
    inspector_scroll = std.math.clamp(inspector_scroll, 0, @max(0, total_h - list.height));
    return action;
}

pub fn draw(bounds: Rect, eval: *const Eval, enabled: bool) ?Action {
    if (!open) return null;
    const mouse = ui.mousePosition();
    const primary_down = enabled and ui.primaryPressed();
    const primary_up = enabled and rl.IsMouseButtonReleased(0);
    const secondary_down = enabled and ui.secondaryPressed();

    // Resizable vertical divider between Live Preview and Network in Split mode.
    if (split) {
        const handle = splitHandleRect(bounds);
        const over_handle = enabled and !palette and !patch_menu and ui.hoveredAt(handle, mouse);
        if (over_handle and primary_down) resizing_split = true;
        if (resizing_split) {
            if (rl.IsMouseButtonDown(0) and bounds.width > 1) {
                split_ratio = std.math.clamp((mouse.x - bounds.x) / bounds.width, split_min_ratio, split_max_ratio);
            } else {
                resizing_split = false;
            }
        }
        if (over_handle or resizing_split) ui.requestCursor(rl.MOUSE_CURSOR_RESIZE_EW);
    } else {
        resizing_split = false;
    }

    const net_area = networkBounds(bounds);
    const dock_w: f32 = if (inspector and selected != null and net_area.width >= 380)
        (if (net_area.width >= 560) @as(f32, 240) else 200)
    else
        0;
    const view = ui.rect(net_area.x, net_area.y, @max(1, net_area.width - dock_w), net_area.height);
    if (view.width < 1 or view.height < toolbar_h + 12) return null;

    const over_view = ui.hoveredAt(view, mouse);
    const over_canvas = over_view and mouse.y > view.y + toolbar_h;
    const over_net = ui.hoveredAt(net_area, mouse);
    const menu_was_open = palette;
    const patch_was_open = patch_menu;
    // Track the workspace, not the inspector dock: selecting a node must
    // never move its drag target out from under the pointer.
    const size = point(net_area.width, net_area.height);
    if (distSq(size, last_network_size) > 0) {
        fit_next = true;
        last_network_size = size;
    }
    if (fit_next and dragging == null) {
        fit(view);
        fit_next = false;
    }

    // Trackpad / keyboard navigation over Network.
    const graph_active = enabled and !palette and !patch_menu and !resizing_split;
    if (graph_active and over_canvas) {
        const wheel = rl.GetMouseWheelMoveV();
        applyWheelNav(view, mouse, wheel, ui.commandDown() or ui.optionDown(), ui.shiftDown(), builtin.os.tag == .macos);
    }
    if (graph_active and over_net) {
        if (rl.IsKeyPressed(rl.KEY_E) and !ui.commandDown()) {
            showEffects(view, point(view.x + 8, view.y + toolbar_h + 4));
        } else if (rl.IsKeyPressed(rl.KEY_TAB) or rl.IsKeyPressed(rl.KEY_SLASH) or (ui.commandDown() and rl.IsKeyPressed(rl.KEY_K))) {
            showMenu(view, if (over_canvas) mouse else point(view.x + 8, view.y + toolbar_h + 4), over_canvas, null);
        }
        if (rl.IsKeyPressed(rl.KEY_F) or (ui.commandDown() and rl.IsKeyPressed(rl.KEY_ZERO))) fit(view);
        if (rl.IsKeyPressed(rl.KEY_EQUAL) or rl.IsKeyPressed(rl.KEY_KP_ADD)) {
            zoomAt(view, point(view.x + view.width * 0.5, view.y + toolbar_h + (view.height - toolbar_h) * 0.5), 1.4);
        }
        if (rl.IsKeyPressed(rl.KEY_MINUS) or rl.IsKeyPressed(rl.KEY_KP_SUBTRACT)) {
            zoomAt(view, point(view.x + view.width * 0.5, view.y + toolbar_h + (view.height - toolbar_h) * 0.5), -1.4);
        }
        if (ui.commandDown() and rl.IsKeyPressed(rl.KEY_D)) {
            if (selected) |id| {
                if (duplicateNode(&G.active, id)) |copy_id| {
                    selected = copy_id;
                    inspector_scroll = 0;
                    mod_picker_param = null;
                }
            }
        }
        if (rl.IsKeyPressed(rl.KEY_DELETE) or rl.IsKeyPressed(rl.KEY_BACKSPACE)) {
            if (selected) |id| {
                if (G.active.removeNode(id)) {
                    selected = null;
                    mod_picker_param = null;
                }
            }
        }
        if (!ui.keyboardActive()) {
            const step: f32 = if (ui.shiftDown()) 40 else 14;
            var dx: f32 = 0;
            var dy: f32 = 0;
            if (rl.IsKeyPressed(rl.KEY_LEFT) or rl.IsKeyPressedRepeat(rl.KEY_LEFT)) dx -= step;
            if (rl.IsKeyPressed(rl.KEY_RIGHT) or rl.IsKeyPressedRepeat(rl.KEY_RIGHT)) dx += step;
            if (rl.IsKeyPressed(rl.KEY_UP) or rl.IsKeyPressedRepeat(rl.KEY_UP)) dy -= step;
            if (rl.IsKeyPressed(rl.KEY_DOWN) or rl.IsKeyPressedRepeat(rl.KEY_DOWN)) dy += step;
            if (dx != 0 or dy != 0) {
                if (selected) |id| {
                    if (G.active.nodePtr(id)) |n| {
                        n.x += dx;
                        n.y += dy;
                    }
                } else {
                    offset.x -= dx * 2;
                    offset.y -= dy * 2;
                }
            }
        }
    }

    // Active drag & pan motion
    const middle_pan = graph_active and over_canvas and rl.IsMouseButtonDown(rl.MOUSE_BUTTON_MIDDLE);
    if (middle_pan) {
        offset.x += mouse.x - previous.x;
        offset.y += mouse.y - previous.y;
        ui.requestCursor(rl.MOUSE_CURSOR_RESIZE_ALL);
    }
    if (enabled and rl.IsMouseButtonDown(0)) {
        if (panning) {
            if (!pan_moved and distSq(mouse, pan_origin) > 9) pan_moved = true;
            if (pan_moved) {
                offset.x += mouse.x - previous.x;
                offset.y += mouse.y - previous.y;
                ui.requestCursor(rl.MOUSE_CURSOR_RESIZE_ALL);
            }
        } else if (dragging) |id| {
            if (G.active.nodePtr(id)) |n| {
                n.x += (mouse.x - previous.x) / zoom;
                n.y += (mouse.y - previous.y) / zoom;
                ui.requestCursor(rl.MOUSE_CURSOR_RESIZE_ALL);
            }
        }
    }

    ui.beginScissor(view, 0);
    ui.fill(view, .{ .r = 22, .g = 25, .b = 30, .a = if (split) 255 else 188 });
    drawGrid(view);

    // Draw existing data wires and parameter modulation wires.
    for (G.active.wires[0..G.active.wire_count]) |w| {
        const a = G.active.nodePtr(w.src_node) orelse continue;
        const b = G.active.nodePtr(w.dst_node) orelse continue;
        wire(port(view, a.*, null), port(view, b.*, w.dst_slot), tint(a.*), 2.2);
    }
    for (G.active.param_mods[0..G.active.param_mod_count]) |route| {
        if (!route.enabled) continue;
        const src = G.active.nodePtr(route.src_node) orelse continue;
        const dst = G.active.nodePtr(route.dst_node) orelse continue;
        wire(port(view, src.*, null), pos(view, dst.x, dst.y + card_h - 10), rl.Fade(ui.accent, 0.8), 1.6);
    }
    if (cable) |id| {
        if (G.active.nodePtr(id)) |n| wire(port(view, n.*, null), mouse, tint(n.*), 2.4);
    }

    const hit = if (over_canvas and graph_active) hitNode(view, mouse) else null;

    // Draw operator cards
    for (G.active.nodes[0..G.active.node_count]) |*n| {
        const p = pos(view, n.x, n.y);
        const card = ui.rect(p.x, p.y, card_w * zoom, card_h * zoom);
        const fam_color = tint(n.*);
        const is_sel = selected == n.id;
        const is_disp = G.active.display_node == n.id;
        const edge_col = if (is_sel) ui.text else if (is_disp) ui.accent else fam_color;
        ui.framed(card, @max(3, 5 * zoom), if (n.bypass) ui.well else ui.surface, edge_col);
        // Header strip
        const header_h = 22 * zoom;
        ui.fill(ui.rect(card.x + 1, card.y + 1, @max(0, card.width - 2), header_h), rl.Fade(fam_color, if (n.bypass) 0.08 else 0.16));
        if (zoom >= 0.32) {
            var name_buf: [256]u8 = undefined;
            const title_sz = std.math.clamp(13 * zoom, 9, 15);
            ui.label(ui.fitted(n.kind.title(), title_sz, @max(12, card.width - 14 * zoom), &name_buf), p.x + 7 * zoom, p.y + 4 * zoom, title_sz, if (n.bypass) ui.muted else ui.text);
        }
        // Status pill on card (BYP / VIEW)
        if (zoom >= 0.45 and (n.bypass or is_disp)) {
            const pill_w = 32 * zoom;
            const pill = ui.rect(card.x + card.width - pill_w - 4 * zoom, card.y + 3 * zoom, pill_w, 14 * zoom);
            ui.framed(pill, 2, if (is_disp) ui.accent_soft else ui.background, if (is_disp) ui.accent else ui.warning);
            ui.centered(if (is_disp) "VIEW" else "BYP", pill, std.math.clamp(9 * zoom, 9, 11), if (is_disp) ui.accent else ui.warning);
        }

        const preview = ui.rect(p.x + 10 * zoom, p.y + 26 * zoom, (card_w - 20) * zoom, (card_h - 34) * zoom);
        if (eval.nodeTexture(n.id)) |tex| {
            const tw: f32 = @floatFromInt(tex.width);
            const th: f32 = @floatFromInt(tex.height);
            ui.fill(preview, ui.background);
            rl.BeginBlendMode(rl.BLEND_ALPHA_PREMULTIPLY);
            defer rl.EndBlendMode();
            rl.DrawTexturePro(tex, ui.rect(0, 0, tw, -th), fitThumbnail(preview, tw, th), .{}, 0, rl.WHITE);
        } else if (n.kind.family() == .signal) {
            ui.fill(preview, ui.background);
            const state = eval.findState(n.id) orelse continue;
            var last = point(preview.x, preview.y + (1 - state.historyAt(0)) * preview.height);
            for (1..state.history.len) |i| {
                const fraction = @as(f32, @floatFromInt(i)) / (state.history.len - 1);
                const next = point(preview.x + preview.width * fraction, preview.y + (1 - state.historyAt(i)) * preview.height);
                rl.DrawLineEx(last, next, 1.4, fam_color);
                last = next;
            }
            if (zoom >= 0.5) {
                var val_buf: [16]u8 = undefined;
                const val_s = std.mem.printSentinel(&val_buf, "{d:.2}", .{state.signal_value}, 0) catch "";
                ui.label(val_s, preview.x + 4, preview.y + 3, 10, ui.accent);
            }
        } else {
            ui.fill(preview, ui.background);
        }

        // Input sockets with drop-target highlighting and readable labels
        for (0..n.kind.inputCount()) |slot_usize| {
            const slot: u8 = @intCast(slot_usize);
            const pin = port(view, n.*, slot);
            const hovered_pin = if (hit) |h| h.id == n.id and h.slot == slot else false;
            const compatible = if (cable) |src_id| canConnectWire(src_id, n.*, slot) else false;
            const radius: f32 = if (hovered_pin or compatible) 6.5 else 5.0;
            if (compatible) rl.DrawCircleV(pin, 10, rl.Fade(ui.accent, 0.35));
            rl.DrawCircleV(pin, radius + 1.2, ui.hairline);
            rl.DrawCircleV(pin, radius, if (hovered_pin or compatible) ui.accent else fam_color);
            if (zoom >= 0.58) {
                ui.label(n.kind.inputName(slot), pin.x + 8, pin.y - 5, 10, ui.muted);
            }
        }
        // Output socket
        if (n.kind.outputType() != null) {
            const pin = port(view, n.*, null);
            const hovered_pin = if (hit) |h| h.id == n.id and h.output else false;
            const radius: f32 = if (hovered_pin or cable == n.id) 7.0 else 5.5;
            if (hovered_pin or cable == n.id) rl.DrawCircleV(pin, 10.5, rl.Fade(fam_color, 0.32));
            rl.DrawCircleV(pin, radius + 1.2, ui.hairline);
            rl.DrawCircleV(pin, radius, if (hovered_pin or cable == n.id) ui.text else fam_color);
        }
    }

    // Pointer cursor hints over sockets & cards
    if (hit) |target| {
        if (target.slot != null or target.output) {
            ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        } else if (!panning and dragging == null) {
            ui.requestCursor(rl.MOUSE_CURSOR_POINTING_HAND);
        }
    }

    // Handle mouse interactions on nodes, sockets, and click-to-drag empty canvas!
    if (graph_active and over_canvas) {
        if (ui.optionDown() and primary_down) {
            // Option+drag pans from anywhere (even starting over a card).
            panning = true;
            pan_origin = mouse;
            pan_moved = true;
        } else if (hit) |target| {
            if (target.slot) |slot| {
                if (primary_up and !cable_sticky) {
                    if (cable) |src| {
                        notice = if (G.active.connect(src, target.id, slot)) "" else "Incompatible connection or cycle";
                        cable = null;
                    }
                } else if (primary_down and cable_sticky) {
                    if (cable) |src| {
                        notice = if (G.active.connect(src, target.id, slot)) "" else "Incompatible connection or cycle";
                        cable = null;
                        cable_sticky = false;
                    }
                } else if (secondary_down) {
                    _ = G.active.disconnect(target.id, slot);
                } else if (primary_down) {
                    // Left-clicking an already-connected input unplugs and picks up its wire.
                    if (G.active.inputSource(target.id, slot)) |existing| {
                        _ = G.active.disconnect(target.id, slot);
                        cable = existing;
                        cable_sticky = false;
                        cable_origin = mouse;
                    }
                }
            } else if (target.output) {
                if (primary_down) {
                    cable = target.id;
                    cable_sticky = false;
                    cable_origin = mouse;
                }
            } else {
                // Card body hit
                if (primary_up and !cable_sticky and cable != null) {
                    if (cable) |src| {
                        if (src != target.id) {
                            if (G.active.nodePtr(target.id)) |dst| {
                                if (firstCompatibleSlot(src, dst.*)) |slot| {
                                    notice = if (G.active.connect(src, target.id, slot)) "" else "Incompatible connection or cycle";
                                }
                            }
                            cable = null;
                        }
                    }
                } else if (primary_down and cable_sticky and cable != null) {
                    if (cable) |src| {
                        if (src != target.id) {
                            if (G.active.nodePtr(target.id)) |dst| {
                                if (firstCompatibleSlot(src, dst.*)) |slot| {
                                    notice = if (G.active.connect(src, target.id, slot)) "" else "Incompatible connection or cycle";
                                } else notice = "Click a parameter row to modulate";
                            }
                        }
                        cable = null;
                        cable_sticky = false;
                    }
                } else if (primary_down) {
                    if (selected != target.id) {
                        inspector_scroll = 0;
                        mod_picker_param = null;
                    }
                    selected = target.id;
                    dragging = target.id;
                }
            }
        } else if (primary_down) {
            // Left-click-drag on empty canvas pans smoothly; quick click deselects or double-clicks to add.
            panning = true;
            pan_origin = mouse;
            pan_moved = false;
        }
    }

    // Top Network toolbar
    ui.fill(ui.rect(view.x, view.y, view.width, toolbar_h), ui.well);
    ui.hline(view.x, view.y + toolbar_h - 1, view.width, ui.hairline);
    var tx = view.x + 6;
    const ty = view.y + 4;
    const th: f32 = 26;
    const compact = view.width < 380;
    const add_btn = ui.rect(tx, ty, if (compact) 46 else 58, th);
    if (ui.button(add_btn, if (compact) "Add" else "+ Add", palette and !insert_fx, enabled and !patch_menu)) {
        if (palette) {
            palette = false;
            pending_wire_src = null;
        } else {
            showMenu(view, point(add_btn.x, add_btn.y + add_btn.height + 4), false, null);
        }
    }
    ui.tooltip(add_btn, "Add operator (Tab or double-click canvas)");
    tx += add_btn.width + 4;
    const fx_btn = ui.rect(tx, ty, if (compact) 38 else 52, th);
    if (ui.button(fx_btn, if (compact) "FX" else "+ FX", palette and insert_fx, enabled and !patch_menu)) {
        if (palette) {
            palette = false;
            pending_wire_src = null;
        } else showEffects(view, point(fx_btn.x, fx_btn.y + th + 4));
    }
    if (!palette) ui.tooltip(fx_btn, "Insert an effect before Output (E)");
    tx += fx_btn.width + 4;

    const patch_btn = ui.rect(tx, ty, 70, th);
    if (ui.button(patch_btn, "Patches", patch_menu, enabled and !palette)) {
        patch_menu = !patch_menu;
    }
    ui.tooltip(patch_btn, "Load a musical starter patch");
    tx += 74;

    if (view.width >= 318) {
        const fit_btn = ui.rect(tx, ty, 40, th);
        if (ui.button(fit_btn, "Fit", false, graph_active)) fit(view);
        ui.tooltip(fit_btn, "Fit graph to view (F)");
        tx += 44;
    }

    // Right-side toolbar controls
    var rx = view.x + view.width - 6;
    const insp_w: f32 = if (view.width >= 430) 74 else 52;
    if (rx - tx >= insp_w) {
        rx -= insp_w;
        const insp_btn = ui.rect(rx, ty, insp_w, th);
        if (ui.button(insp_btn, if (view.width >= 430) "Inspector" else "Props", inspector and selected != null, graph_active)) {
            inspector = !inspector;
        }
        ui.tooltip(insp_btn, "Toggle node parameter inspector (I)");
        rx -= 6;
    }

    const mode_w: f32 = if (view.width >= 380) 64 else 50;
    if (rx - tx >= mode_w) {
        rx -= mode_w;
        const mode_btn = ui.rect(rx, ty, mode_w, th);
        if (ui.button(mode_btn, if (split) "Split" else "Overlay", split, graph_active)) {
            split = !split;
            fit_next = true;
        }
        ui.tooltip(mode_btn, "Switch between Split preview and translucent Overlay");
        rx -= 8;
    }

    // Compact laptop zoom controls (- 72% +) whenever there's horizontal space
    if (rx - tx >= 104) {
        const zoom_out = ui.rect(tx + 4, ty, 24, th);
        var pct_buf: [16]u8 = undefined;
        const pct_str = std.mem.printSentinel(&pct_buf, "{d:.0}%", .{zoom * 100}, 0) catch "100%";
        const zoom_pct = ui.rect(zoom_out.x + 26, ty, 44, th);
        const zoom_in = ui.rect(zoom_pct.x + 46, ty, 24, th);
        const pivot = point(view.x + view.width * 0.5, view.y + toolbar_h + (view.height - toolbar_h) * 0.5);
        if (ui.button(zoom_out, "-", false, graph_active)) zoomAt(view, pivot, -1.4);
        ui.tooltip(zoom_out, "Zoom out (-)");
        if (ui.ghostButton(zoom_pct, pct_str, false, graph_active)) {
            const anchor = world(view, pivot);
            zoom = 1.0;
            offset = point(pivot.x - view.x - anchor.x * zoom, pivot.y - view.y - anchor.y * zoom);
        }
        ui.tooltip(zoom_pct, "Reset zoom to 100%");
        if (ui.button(zoom_in, "+", false, graph_active)) zoomAt(view, pivot, 1.4);
        ui.tooltip(zoom_in, "Zoom in (+)");
    }

    // Sticky cable or status notice bar at bottom of canvas
    if (cable != null) {
        const msg: [:0]const u8 = if (cable_sticky)
            "Click a highlighted input socket or inspector parameter · Esc to cancel"
        else
            "Drop on a highlighted input, parameter, or empty canvas to add";
        ui.label(msg, view.x + 8, view.y + view.height - 20, 11, ui.accent);
    } else if (notice.len > 0) {
        ui.label(notice, view.x + 8, view.y + view.height - 20, 11, ui.warning);
    }

    if (palette and menu_was_open and enabled) operatorMenu(view, mouse);
    if (patch_menu and patch_was_open and enabled) drawPatchMenu(view, patch_btn, mouse);
    ui.endScissor();

    // Draw vertical split seam + subtle grab pill on left edge of network
    if (split) {
        ui.vline(net_area.x, net_area.y, net_area.height, if (resizing_split) ui.accent else ui.hairline);
        const mid_y = net_area.y + net_area.height * 0.5;
        ui.rounded(ui.rect(net_area.x - 2, mid_y - 18, 4, 36), 2, if (resizing_split) ui.accent else ui.border);
    }

    // Draw right-hand Node Inspector BEFORE releasing cable state so parameter drops connect!
    var action: ?Action = null;
    if (dock_w > 0 and selected != null) {
        action = drawInspector(ui.rect(view.x + view.width, view.y, dock_w, view.height), eval, mouse, enabled, primary_down, primary_up, secondary_down);
    }

    // Mouse-release transitions (click vs pan, click-to-connect vs drag-out-to-add)
    if (primary_up) {
        if (panning) {
            if (!pan_moved) {
                if (cable != null) {
                    cable = null;
                    cable_sticky = false;
                } else {
                    const now = rl.GetTime();
                    if (now - last_empty_click_time <= 0.35 and distSq(mouse, last_empty_click_pos) <= 100) {
                        showMenu(view, mouse, true, null);
                        last_empty_click_time = -10;
                    } else {
                        selected = null;
                        mod_picker_param = null;
                        last_empty_click_time = now;
                        last_empty_click_pos = mouse;
                    }
                }
            }
            panning = false;
            pan_moved = false;
        }
        if (cable) |src_id| {
            if (!cable_sticky) {
                if (distSq(mouse, cable_origin) < 36) {
                    // Quick click on output socket -> sticky click-to-connect for laptop trackpads!
                    cable_sticky = true;
                } else if (over_canvas and !palette and !patch_menu) {
                    // Dragged wire onto empty canvas -> open operator menu and auto-wire!
                    showMenu(view, mouse, true, src_id);
                    cable = null;
                } else {
                    cable = null;
                }
            }
        }
    }
    if (!rl.IsMouseButtonDown(0)) {
        dragging = null;
        panning = false;
        pan_moved = false;
        slider = null;
        mod_slider = null;
        if (!cable_sticky) cable = null;
    }
    previous = mouse;
    return action;
}

test "canvas transform round trips and a covering card wins over a hidden socket" {
    const old = G.active;
    const old_zoom = zoom;
    const old_offset = offset;
    defer {
        G.active = old;
        zoom = old_zoom;
        offset = old_offset;
    }
    G.active = .{};
    zoom = 0.5;
    offset = point(-13, 27);
    const view = ui.rect(89, 35, 420, 260);
    const base = G.active.addNode(.vis_halo, 10, 20).?;
    const cover = G.active.addNode(.fx_composite, 110, 30).?;
    const pin = port(view, G.active.nodePtr(base).?.*, null);
    try std.testing.expectEqual(point(10 + card_w, 20 + 42), world(view, pin));
    const target = hitNode(view, pin).?;
    try std.testing.expectEqual(cover, target.id);
    try std.testing.expect(!target.output and target.slot == null);
    zoom = 0.15;
    const overlapping = port(view, G.active.nodePtr(cover).?.*, 1);
    try std.testing.expectEqual(@as(?u8, 1), hitNode(view, overlapping).?.slot);
    zoom = 0.5;
    const slot1 = port(view, G.active.nodePtr(cover).?.*, 1);
    try std.testing.expectEqual(@as(?u8, 1), hitNode(view, point(slot1.x, slot1.y - 5)).?.slot);
}

test "trackpad wheel pans on macOS, zooms with modifier, and split layout stays disjoint" {
    const old_zoom = zoom;
    const old_offset = offset;
    const old_open = open;
    const old_split = split;
    const old_ratio = split_ratio;
    defer {
        zoom = old_zoom;
        offset = old_offset;
        open = old_open;
        split = old_split;
        split_ratio = old_ratio;
    }
    const view = ui.rect(100, 40, 600, 400);
    zoom = 1.0;
    offset = point(0, 0);
    // Two-finger swipe on macOS pans in 2D without changing zoom.
    applyWheelNav(view, point(400, 240), point(1.5, -2.0), false, false, true);
    try std.testing.expectEqual(@as(f32, 1.0), zoom);
    try std.testing.expectApproxEqAbs(@as(f32, 42.0), offset.x, 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, -56.0), offset.y, 0.01);

    // Cmd/Opt + scroll zooms around the pointer, keeping world anchor fixed.
    const pivot = point(350, 220);
    const before_world = world(view, pivot);
    applyWheelNav(view, pivot, point(0, 2.0), true, false, true);
    try std.testing.expect(zoom > 1.0);
    const after_world = world(view, pivot);
    try std.testing.expectApproxEqAbs(before_world.x, after_world.x, 0.01);
    try std.testing.expectApproxEqAbs(before_world.y, after_world.y, 0.01);

    // Split preview and network bounds partition the canvas without overlapping.
    open = true;
    split = true;
    split_ratio = 0.36;
    const bounds = ui.rect(0, 40, 1000, 600);
    const prev = previewBounds(bounds);
    const net = networkBounds(bounds);
    try std.testing.expectEqual(bounds.x, prev.x);
    try std.testing.expectEqual(prev.x + prev.width, net.x);
    try std.testing.expectEqual(bounds.width, prev.width + net.width);
}

test "detaching a synced node copies live host parameters and clears sync_host" {
    const old_chroma = Config.Shader.chroma_factor;
    const old_noise = Config.Shader.noise_factor;
    defer {
        Config.Shader.chroma_factor = old_chroma;
        Config.Shader.noise_factor = old_noise;
    }
    Config.Shader.chroma_factor = 0.0042;
    Config.Shader.noise_factor = 0.18;
    var node = G.Node.init(1, .fx_chromatic, 0, 0);
    node.sync_host = true;
    detachSyncHost(&node);
    try std.testing.expect(!node.sync_host);
    try std.testing.expectApproxEqAbs(@as(f32, 0.0042), node.params[0], 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.18), node.params[1], 1e-5);
}

test "duplicating a linked node snapshots host parameters without changing the source" {
    const old_chroma = Config.Shader.chroma_factor;
    const old_noise = Config.Shader.noise_factor;
    defer {
        Config.Shader.chroma_factor = old_chroma;
        Config.Shader.noise_factor = old_noise;
    }
    Config.Shader.chroma_factor = 0;
    Config.Shader.noise_factor = 0.18;
    var graph = G.Graph.defaultGraph();
    const output = graph.nodes[graph.outputNodeIndex().?];
    const id = graph.inputSource(output.id, 0).?;
    const source = graph.nodePtr(id).?;
    source.bypass = true;
    const before = source.*;
    const copy = graph.nodePtr(duplicateNode(&graph, id).?).?;
    try std.testing.expect(!copy.sync_host and copy.bypass);
    try std.testing.expectEqual(@as(f32, 0), copy.params[0]);
    Config.Shader.noise_factor = 0;
    try std.testing.expectEqual(@as(f32, 0.18), copy.params[1]);
    copy.params[0] = 0.005;
    try std.testing.expectEqual(before, source.*);
    try std.testing.expectEqual(@as(f32, 0), Config.Shader.chroma_factor);
    try std.testing.expectEqual(id, graph.inputSource(output.id, 0).?);
    try std.testing.expectEqual(@as(?u16, null), graph.inputSource(copy.id, 0));
}

test "duplicating hidden marbling detaches its controls without enabling the host layer" {
    const old_visible = Config.Marbling.enabled;
    const old_speed = Config.Marbling.speed;
    defer {
        Config.Marbling.enabled = old_visible;
        Config.Marbling.speed = old_speed;
    }
    Config.Marbling.enabled = false;
    Config.Marbling.speed = 1.5;
    var graph: G.Graph = .{};
    const id = graph.addNode(.vis_marbling, 0, 0).?;
    graph.nodePtr(id).?.sync_host = true;
    const copy_id = duplicateNode(&graph, id).?;
    const copy = graph.nodePtr(copy_id).?;
    try std.testing.expect(!copy.sync_host and !copy.bypass);
    try std.testing.expectEqual(@as(f32, 1.5), copy.params[1]);
    try std.testing.expect(!Config.Marbling.enabled);
    // Once detached, subsequent duplicates take their values from the node.
    copy.params[1] = 0.25;
    const next = graph.nodePtr(duplicateNode(&graph, copy_id).?).?;
    try std.testing.expectEqual(@as(f32, 0.25), next.params[1]);
}

test "palette keeps every keyboard result visible even on short canvases" {
    var first: usize = 0;
    for (0..16) |i| {
        first = firstVisible(first, i, 4, 16);
        try std.testing.expect(first <= i and first + 4 > i);
    }
    try std.testing.expectEqual(@as(usize, 12), first);
    try std.testing.expectEqual(@as(usize, 0), firstVisible(first, 0, 4, 16));
    try std.testing.expectEqual(@as(usize, 0), firstVisible(first, 0, 4, 0));
}

test "node thumbnails preserve the live output aspect and center" {
    const bounds = ui.rect(10, 20, 120, 60);
    try std.testing.expectEqual(ui.rect(55, 20, 30, 60), fitThumbnail(bounds, 300, 600));
    try std.testing.expectEqual(ui.rect(10, 35, 120, 30), fitThumbnail(bounds, 800, 200));
}
