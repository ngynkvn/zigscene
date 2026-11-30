//! Lua scene controls and parameter rows shared between Looks and the Layers inspector.
const std = @import("std");
const rl = @import("raylib");
const fields = @import("fields.zig");
const geometry = @import("geometry.zig");
const ui = @import("theme.zig");
const Scene = @import("../scripting/Scene.zig");

// The same wrapping routine measures and draws, keeping scrolling/hit areas aligned.
fn wrapped(text: []const u8, x: f32, y: f32, width: f32, color: rl.Color, paint: bool) f32 {
    var rest = text;
    var lines: usize = 0;
    while (rest.len > 0) {
        var buffer: [256]u8 = @splat(0);
        var end: usize = 0;
        var space: usize = 0;
        while (end < rest.len and end < buffer.len - 5 and rest[end] != '\n') {
            const length = std.unicode.utf8ByteSequenceLength(rest[end]) catch 1;
            const next = @min(rest.len, end + length);
            @memcpy(buffer[end..next], rest[end..next]);
            buffer[next] = 0;
            if (end > 0 and ui.textWidth(std.mem.span(@as([*:0]const u8, @ptrCast(&buffer))), 12) > width) break;
            if (rest[end] == ' ') space = end;
            end = next;
        }
        if (end < rest.len and rest[end] != '\n' and space > 0) end = space;
        if (end == 0 and rest[0] != '\n') end = @min(rest.len, std.unicode.utf8ByteSequenceLength(rest[0]) catch 1);
        buffer[end] = 0;
        if (paint) ui.label(std.mem.span(@as([*:0]const u8, @ptrCast(&buffer))), x, y + @as(f32, @floatFromInt(lines)) * 17, 12, color);
        rest = rest[end..];
        if (rest.len > 0 and (rest[0] == '\n' or rest[0] == ' ')) rest = rest[1..];
        lines += 1;
    }
    return @as(f32, @floatFromInt(lines)) * 17;
}

fn noticeHeight(scene: *const Scene, width: f32) f32 {
    const message = if (scene.errorMessage().len > 0) scene.errorMessage() else scene.logMessage();
    return if (message.len == 0) 0 else 28 + wrapped(message, 0, 0, width - 16, ui.muted, false);
}

pub fn loaderHeight(scene: *const Scene, width: f32) f32 {
    return 180 + noticeHeight(scene, width);
}

pub fn inspectorHeight(scene: *Scene, width: f32) f32 {
    return 128 + noticeHeight(scene, width) + @as(f32, @floatFromInt(scene.params().len)) * geometry.row_height;
}

fn button(view: rl.Rectangle, x: f32, y: f32, width: f32, label: [:0]const u8, selected: bool, enabled: bool) bool {
    return ui.button(ui.rect(x, y, width, 30), label, selected, enabled and ui.overlapsView(view, y, 30));
}

fn drawNotice(scene: *const Scene, view: rl.Rectangle, y_start: f32) f32 {
    var y = y_start;
    const is_error = scene.errorMessage().len > 0;
    const message = if (is_error) scene.errorMessage() else scene.logMessage();
    if (message.len > 0) {
        ui.label(if (is_error) "Script error" else "Script message", view.x + 8, y, 12, if (is_error) ui.danger else ui.accent);
        y += 22;
        y += wrapped(message, view.x + 8, y, view.width - 16, ui.muted, true) + 6;
    }
    return y;
}

/// Lua scene loader section (examples, reload, unload, auto-reload, messages).
/// Returns the Y coordinate after the section.
pub fn drawLoader(scene: *Scene, view: rl.Rectangle, start_y: f32) f32 {
    var y = start_y;
    ui.label(scene.name(), view.x + 4, y, 14, ui.text);
    ui.label(if (scene.runtime == null) "Drop a .lua file or pick an example" else if (scene.usesBuiltin()) "Lua overlay active" else "Lua custom scene active", view.x + 4, y + 20, 11, if (scene.runtime != null) ui.accent else ui.muted);
    var caption_buffer: [256]u8 = undefined;
    const caption = if (scene.path().len > 0)
        std.mem.printSentinel(&caption_buffer, "File: {s}", .{std.fs.path.basename(scene.path())}, 0) catch "External Lua file"
    else
        "Edit parameters in Layers when active.";
    ui.label(caption, view.x + 4, y + 38, 11, ui.muted);
    y += 58;
    const third = (view.width - 12) / 3;
    inline for (Scene.examples, 0..) |entry, i| {
        const example: Scene.Example = @fromBackingInt(@intCast(i));
        if (button(view, view.x + @as(f32, @floatFromInt(i)) * (third + 6), y, third, entry.label, scene.example == example, true)) {
            scene.loadExample(example);
            return start_y + loaderHeight(scene, view.width);
        }
    }
    y += 36;
    const half = (view.width - 8) / 2;
    if (button(view, view.x, y, half, "Reload / F5", false, scene.canReload())) {
        scene.reload();
        return start_y + loaderHeight(scene, view.width);
    }
    if (button(view, view.x + half + 8, y, half, "Use built-in", scene.runtime == null, scene.canReload() or scene.runtime != null)) {
        scene.unload();
        return start_y + loaderHeight(scene, view.width);
    }
    y += 36;
    const shown = ui.overlapsView(view, y, 30);
    if (ui.checkbox(ui.rect(view.x, y, view.width, 30), "Auto reload", scene.auto_reload, scene.path().len > 0 and shown)) scene.auto_reload = !scene.auto_reload;
    y += 38;
    return drawNotice(scene, view, y) + 12;
}

/// Active Lua script controls + unified parameter fields inside the Layers inspector.
pub fn drawInspector(scene: *Scene, view: rl.Rectangle, start_y: f32) f32 {
    var y = start_y;
    ui.label(scene.name(), view.x + 4, y, 14, ui.text);
    const mode_text: [:0]const u8 = if (scene.runtime == null) "No script loaded" else if (scene.usesBuiltin()) "Overlay on built-in layers" else "Replaces built-in layers";
    ui.label(mode_text, view.x + 4, y + 20, 11, if (scene.runtime != null) ui.accent else ui.muted);
    y += 42;
    const half = (view.width - 8) / 2;
    if (button(view, view.x, y, half, "Reload / F5", false, scene.canReload())) {
        fields.editing = null;
        scene.reload();
        return y + 86;
    }
    if (button(view, view.x + half + 8, y, half, "Unload", false, scene.canReload() or scene.runtime != null)) {
        fields.editing = null;
        scene.unload();
        return y + 86;
    }
    y += 36;
    if (ui.checkbox(ui.rect(view.x, y, view.width, 30), "Auto reload", scene.auto_reload, scene.path().len > 0 and ui.overlapsView(view, y, 30))) scene.auto_reload = !scene.auto_reload;
    y += 38;
    y = drawNotice(scene, view, y);
    if (scene.params().len == 0) {
        ui.label("This script exposes no parameters.", view.x + 4, y + 4, 12, ui.muted);
        return y + 28;
    }
    for (scene.params(), 0..) |*param, i| {
        fields.paramField(fields.lua_param_base + i, param, view, y);
        y += geometry.row_height;
    }
    return y + 12;
}
