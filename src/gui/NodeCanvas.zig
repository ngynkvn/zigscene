const std = @import("std");
const R = @import("../raylib.zig");
const rl = R.rl;
const ui = @import("theme.zig");
const G = @import("../graph/Graph.zig");
const Eval = @import("../graph/Eval.zig");
const V = R.Vector2;
const Rect = R.Rectangle;

pub var open = false;
pub var palette = false;
var split = false;
var inspector = true;
var zoom: f32 = 0.7;
var offset: V = .{};
var selected: ?u16 = null;
var dragging: ?u16 = null;
var cable: ?u16 = null;
var slider: ?usize = null;
var previous: V = .{};
var query: [40]u8 = @splat(0);
var query_len: usize = 0;
var insertion: V = .{};
var notice: [:0]const u8 = "";
var fit_next = true;

pub fn toggle() void {
    open = !open;
    cancel();
    fit_next = open;
}
pub fn cancel() void {
    palette = false;
    dragging = null;
    cable = null;
    slider = null;
}
fn point(x: f32, y: f32) V {
    return .{ .x = x, .y = y };
}
fn pos(view: Rect, x: f32, y: f32) V {
    return point(view.x + offset.x + x * zoom, view.y + offset.y + y * zoom);
}
fn world(view: Rect, p: V) V {
    return point((p.x - view.x - offset.x) / zoom, (p.y - view.y - offset.y) / zoom);
}
fn fit(view: Rect) void {
    const nodes = G.active.nodes[0..G.active.node_count];
    if (nodes.len == 0) return;
    var lo = point(nodes[0].x, nodes[0].y);
    var hi = lo;
    for (nodes) |n| {
        lo = point(@min(lo.x, n.x), @min(lo.y, n.y));
        hi = point(@max(hi.x, n.x + 160), @max(hi.y, n.y + 94));
    }
    zoom = std.math.clamp(@min((view.width - 24) / @max(1, hi.x - lo.x), (view.height - 88) / @max(1, hi.y - lo.y)), 0.15, 1.5);
    offset = point((view.width - (hi.x - lo.x) * zoom) / 2 - lo.x * zoom, (view.height - (hi.y - lo.y) * zoom) / 2 - lo.y * zoom + 14);
}
fn port(view: Rect, n: G.Node, slot: ?u8) V {
    return pos(view, n.x + if (slot == null) @as(f32, 160) else 0, n.y + 38 + @as(f32, @floatFromInt(slot orelse 0)) * 26);
}
fn wire(a: V, b: V, color: R.Color) void {
    const bend = @max(24, @abs(b.x - a.x) * 0.4);
    rl.DrawSplineSegmentBezierCubic(a, point(a.x + bend, a.y), point(b.x - bend, b.y), b, 2, color);
}
fn tint(n: G.Node) R.Color {
    return switch (n.kind.family()) {
        .signal => ui.accent,
        .visual => .{ .r = 142, .g = 173, .b = 250, .a = 255 },
        .fx => .{ .r = 250, .g = 182, .b = 128, .a = 255 },
        .output => ui.text,
    };
}
fn operatorMenu(view: Rect, mouse: V) void {
    const menu = ui.rect(view.x + 8, view.y + 38, @min(220, view.width - 16), @min(386, view.height - 46));
    ui.fill(menu, ui.surface);
    var c = rl.GetCharPressed();
    while (c > 0) : (c = rl.GetCharPressed()) {
        if (c >= 32 and c < 127 and query_len + 1 < query.len) {
            query[query_len] = @intCast(c);
            query_len += 1;
        }
    }
    if (rl.IsKeyPressed(rl.KEY_BACKSPACE) and query_len > 0) query_len -= 1;
    query[query_len] = 0;
    ui.label(if (query_len == 0) "Find operator…" else query[0..query_len :0], menu.x + 8, menu.y + 6, 13, ui.text);
    var y = menu.y + 25;
    for (G.NodeKind.all) |kind| {
        var matched: usize = 0;
        for (kind.title()) |ch| {
            if (matched < query_len and std.ascii.toLower(ch) == std.ascii.toLower(query[matched])) matched += 1;
        }
        if (matched != query_len or y + 19 > menu.y + menu.height) continue;
        if (ui.button(ui.rect(menu.x + 4, y, menu.width - 8, 19), kind.title(), false, true) or (y == menu.y + 25 and rl.IsKeyPressed(rl.KEY_ENTER))) {
            selected = G.active.addNode(kind, insertion.x, insertion.y);
            notice = if (selected == null) "Node limit reached" else "";
            palette = false;
            break;
        }
        y += 20;
    }
    if (rl.IsKeyPressed(rl.KEY_ESCAPE) or (rl.IsMouseButtonPressed(0) and !ui.hoveredAt(menu, mouse))) palette = false;
}
fn showMenu(view: Rect, p: V) void {
    palette = true;
    query_len = 0;
    insertion = world(view, p);
}
fn networkBounds(bounds: Rect) Rect {
    var view = bounds;
    if (split) {
        view.x += view.width * 0.4;
        view.width *= 0.6;
    }
    return view;
}
pub fn previewBounds(bounds: Rect) Rect {
    var preview = bounds;
    if (open and split) preview.width *= 0.4;
    return preview;
}
pub fn pointerOver(bounds: Rect) bool {
    return open and (dragging != null or cable != null or slider != null or ui.hovered(networkBounds(bounds)));
}
const Hit = struct { id: u16, slot: ?u8 = null, output: bool = false };
fn hitNode(view: Rect, mouse: V) ?Hit {
    var pick: ?Hit = null;
    var distance: f32 = 81;
    var i = G.active.node_count;
    while (i > 0) {
        i -= 1;
        const n = G.active.nodes[i];
        var j = n.kind.inputCount();
        while (j > 0) {
            j -= 1;
            const pin = port(view, n, @intCast(j));
            const d = (pin.x - mouse.x) * (pin.x - mouse.x) + (pin.y - mouse.y) * (pin.y - mouse.y);
            if (d <= 16) return .{ .id = n.id, .slot = @intCast(j) };
            if (d < distance) {
                distance = d;
                pick = .{ .id = n.id, .slot = @intCast(j) };
            }
        }
        if (n.kind.outputType() != null) {
            const pin = port(view, n, null);
            const d = (pin.x - mouse.x) * (pin.x - mouse.x) + (pin.y - mouse.y) * (pin.y - mouse.y);
            if (d <= 25) return .{ .id = n.id, .output = true };
            if (d < distance) {
                distance = d;
                pick = .{ .id = n.id, .output = true };
            }
        }
        const p = pos(view, n.x, n.y);
        if (ui.hoveredAt(ui.rect(p.x, p.y, 160 * zoom, 94 * zoom), mouse)) return pick orelse Hit{ .id = n.id };
    }
    return pick;
}
var inspector_scroll: f32 = 0;
pub fn draw(bounds: Rect, eval: *const Eval, enabled: bool) void {
    if (!open) return;
    var view = networkBounds(bounds);
    const dock_w: f32 = if (inspector and selected != null and view.width > 310) 170 else 0;
    view.width -= dock_w;
    if (view.width < 1 or view.height < 42) return;
    const mouse = ui.mousePosition();
    const over = ui.hoveredAt(view, mouse);
    const menu_was_open = palette;
    const down = enabled and !palette and rl.IsMouseButtonPressed(0);
    const up = enabled and rl.IsMouseButtonReleased(0);
    if (fit_next) {
        fit(view);
        fit_next = false;
    }
    ui.beginScissor(view, 0);
    ui.fill(view, .{ .r = 18, .g = 22, .b = 26, .a = if (split) 255 else 174 });
    if (enabled and over and !palette) {
        const scroll = rl.GetMouseWheelMove();
        if (scroll != 0) {
            const anchor = world(view, mouse);
            zoom = std.math.clamp(zoom * std.math.pow(f32, 1.14, scroll), 0.15, 2);
            offset = point(mouse.x - view.x - anchor.x * zoom, mouse.y - view.y - anchor.y * zoom);
        }
        if (rl.IsMouseButtonDown(rl.MOUSE_BUTTON_MIDDLE)) {
            offset.x += mouse.x - previous.x;
            offset.y += mouse.y - previous.y;
        }
        if (rl.IsKeyPressed(rl.KEY_TAB)) showMenu(view, mouse);
        if (rl.IsKeyPressed(rl.KEY_F)) fit(view);
        if (rl.IsKeyPressed(rl.KEY_DELETE) or rl.IsKeyPressed(rl.KEY_BACKSPACE)) {
            if (selected) |id| {
                if (G.active.removeNode(id)) selected = null;
            }
        }
    }
    if (enabled and rl.IsMouseButtonDown(0)) {
        if (dragging) |id| {
            if (G.active.nodePtr(id)) |n| {
                n.x += (mouse.x - previous.x) / zoom;
                n.y += (mouse.y - previous.y) / zoom;
            }
        }
    }
    previous = mouse;
    for (G.active.wires[0..G.active.wire_count]) |w| {
        const a = G.active.nodePtr(w.src_node) orelse continue;
        const b = G.active.nodePtr(w.dst_node) orelse continue;
        wire(port(view, a.*, null), port(view, b.*, w.dst_slot), tint(a.*));
    }
    for (G.active.param_mods[0..G.active.param_mod_count]) |route| {
        if (!route.enabled) continue;
        const src = G.active.nodePtr(route.src_node) orelse continue;
        const dst = G.active.nodePtr(route.dst_node) orelse continue;
        wire(port(view, src.*, null), pos(view, dst.x, dst.y + 84), ui.accent);
    }
    if (cable) |id| {
        if (G.active.nodePtr(id)) |n| wire(port(view, n.*, null), mouse, tint(n.*));
    }
    const hit = if (over and mouse.y > view.y + 32 and enabled and !palette) hitNode(view, mouse) else null;
    for (G.active.nodes[0..G.active.node_count]) |*n| {
        const p = pos(view, n.x, n.y);
        const card = ui.rect(p.x, p.y, 160 * zoom, 94 * zoom);
        ui.framed(card, 4, ui.surface, if (selected == n.id) ui.text else tint(n.*));
        ui.label(n.kind.title(), p.x + 6 * zoom, p.y + 4 * zoom, 14 * zoom, tint(n.*));
        const preview = ui.rect(p.x + 10 * zoom, p.y + 25 * zoom, 140 * zoom, 58 * zoom);
        if (eval.nodeTexture(n.id)) |tex| {
            rl.BeginBlendMode(rl.BLEND_ALPHA_PREMULTIPLY);
            defer rl.EndBlendMode();
            rl.DrawTexturePro(tex, ui.rect(0, 0, @floatFromInt(tex.width), -@as(f32, @floatFromInt(tex.height))), preview, .{}, 0, R.WHITE);
        } else if (n.kind.family() == .signal) {
            var last = point(preview.x, preview.y + preview.height);
            for (0..64) |i| {
                const next = point(preview.x + preview.width * @as(f32, @floatFromInt(i)) / 63, preview.y + (1 - eval.nodeHistoryAt(n.id, i)) * preview.height);
                rl.DrawLineEx(last, next, 1, tint(n.*));
                last = next;
            }
        }
        for (0..n.kind.inputCount()) |i| rl.DrawCircleV(port(view, n.*, @intCast(i)), 4, tint(n.*));
        if (n.kind.outputType() != null) rl.DrawCircleV(port(view, n.*, null), 5, tint(n.*));
    }
    if (hit) |target| {
        if (target.slot) |slot| {
            if (up) {
                if (cable) |src| notice = if (G.active.connect(src, target.id, slot)) "" else "Incompatible connection or cycle";
            }
            if (rl.IsMouseButtonPressed(1)) _ = G.active.disconnect(target.id, slot);
        } else if (down and target.output) {
            cable = target.id;
        } else if (down) {
            if (selected != target.id) inspector_scroll = 0;
            selected = target.id;
            dragging = target.id;
        }
    } else if (down and over and mouse.y > view.y + 32) selected = null;
    if (ui.button(ui.rect(view.x + 4, view.y + 3, 55, 25), "+ Add", false, enabled and !palette)) showMenu(view, point(view.x + view.width / 2, view.y + view.height / 2));
    if (ui.button(ui.rect(view.x + 62, view.y + 3, 38, 25), "Fit", false, enabled and !palette)) fit(view);
    if (ui.button(ui.rect(view.x + 103, view.y + 3, 47, 25), "Split", split, enabled and !palette)) {
        split = !split;
        fit_next = true;
    }
    if (notice.len > 0) ui.label(notice, view.x + 5, view.y + view.height - 18, 12, ui.text);
    if (palette and menu_was_open and enabled) operatorMenu(view, mouse);
    ui.endScissor();
    if (dock_w > 0 and selected != null) {
        if (G.active.nodePtr(selected.?)) |n| {
            const x = view.x + view.width;
            ui.fill(ui.rect(x, view.y, dock_w, view.height), ui.surface);
            ui.label(n.kind.title(), x + 8, view.y + 8, 15, tint(n.*));
            var y = view.y + 32;
            if (n.kind != .output and ui.button(ui.rect(x + 6, y, 74, 24), "Bypass", n.bypass, enabled and !palette)) n.bypass = !n.bypass;
            if (n.kind.outputType() == .texture and ui.button(ui.rect(x + 82, y, 76, 24), "Display", G.active.display_node == n.id, enabled and !palette)) G.active.display_node = if (G.active.display_node == n.id) null else n.id;
            y += 32;
            const list = ui.rect(x, y, dock_w, @max(1, view.y + view.height - y));
            if (enabled and ui.hovered(list)) inspector_scroll -= rl.GetMouseWheelMove() * 32;
            inspector_scroll = if (n.sync_host) 0 else std.math.clamp(inspector_scroll, 0, @max(0, @as(f32, @floatFromInt(n.kind.paramDefs().len)) * 32 - list.height));
            ui.beginScissor(list, inspector_scroll);
            defer ui.endScissor();
            y -= inspector_scroll;
            if (n.sync_host) {
                ui.label("Linked to Layers", x + 8, y, 12, ui.muted);
            } else for (n.kind.paramDefs(), 0..) |def, i| {
                const row = ui.rect(x + 8, y, dock_w - 16, 29);
                ui.label(def.label, row.x, y, 12, ui.text);
                var value_buf: [32]u8 = undefined;
                const label = if (def.choice_count > 0) n.kind.choiceLabel(i, @intFromFloat(@round(n.params[i]))) else std.mem.printSentinel(&value_buf, "{d:.2}", .{n.params[i]}, 0) catch "";
                ui.label(label, row.x + row.width - ui.textWidth(label, 11), y, 11, ui.muted);
                ui.fill(ui.rect(row.x, y + 16, row.width, 5), ui.divider);
                ui.fill(ui.rect(row.x, y + 16, row.width * (n.params[i] - def.min) / (def.max - def.min), 5), tint(n.*));
                if (ui.hoveredAt(list, mouse) and ui.hoveredAt(row, mouse) and enabled and !palette) {
                    if (down) slider = i;
                    if (up) {
                        if (cable) |src| notice = if (G.active.connectParamMod(src, n.id, @intCast(i), 1, false)) "" else "Cannot modulate this parameter";
                    }
                    if (rl.IsMouseButtonPressed(1)) G.active.removeParamModsFor(n.id, @intCast(i));
                }
                if (enabled and slider == i and rl.IsMouseButtonDown(0)) {
                    const val = def.min + (def.max - def.min) * std.math.clamp((mouse.x - row.x) / row.width, 0, 1);
                    n.params[i] = if (def.choice_count > 0) @round(val) else val;
                }
                y += 32;
            }
        } else selected = null;
    }
    if (!rl.IsMouseButtonDown(0)) {
        dragging = null;
        cable = null;
        slider = null;
    }
}
pub fn toggleInspector() void {
    inspector = !inspector;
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
    try std.testing.expectEqual(point(170, 58), world(view, pin));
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
