const std = @import("std");
const builtin = @import("builtin");
const App = @import("App.zig");
const cli = @import("core/cli.zig");

pub const panic = if (builtin.os.tag == .emscripten)
    std.debug.FullPanic(webPanic)
else
    std.debug.FullPanic(std.debug.defaultPanic);
// Zig 0.16's default debug I/O instantiates unsupported process waiting code
// for Emscripten. Web panics trap directly, so no debug I/O is needed there.
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = if (builtin.os.tag == .emscripten)
    null
else
    std.Io.Threaded.global_single_threaded;
pub const std_options_debug_io: std.Io = if (builtin.os.tag == .emscripten)
    undefined
else
    std.Io.Threaded.global_single_threaded.io();

fn webPanic(_: []const u8, _: ?usize) noreturn {
    @trap();
}

var web_app: ?App = null;

fn webFrame() callconv(.c) void {
    web_app.?.frame();
}

pub fn main(process_init: std.process.Init.Minimal) !void {
    @import("editor/State.zig").initDefaults();
    if (builtin.os.tag == .emscripten) {
        web_app = App.create(.{});
        emscripten_set_main_loop(webFrame, 0, 1);
        return;
    }

    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const args = try process_init.args.toSlice(allocator);
    // argv can legally be empty when a parent process calls execve directly.
    const user_args = if (args.len > 0) args[1..] else args;
    const plain_args = try allocator.alloc([]const u8, user_args.len);
    for (user_args, plain_args) |arg, *plain| plain.* = arg;
    const options = cli.parse(plain_args) catch |err| {
        std.debug.print("Invalid command line: {s}\n", .{@errorName(err)});
        return err;
    };

    const preferences = @import("core/preferences.zig");
    const preferences_path = preferences.path(process_init.environ, allocator) catch null;
    preferences.load(preferences_path);
    @import("editor/Presets.zig").init(preferences_path);
    defer @import("editor/Presets.zig").deinit();
    var app = App.create(options);
    app.preferences_path = preferences_path;
    defer app.destroy();
    app.run();
}

extern fn emscripten_set_main_loop(callback: *const fn () callconv(.c) void, fps: c_int, simulate_infinite_loop: c_int) void;

extern fn zigscene_test_capture_selection() c_int;
test "capture selection survives device reorder and detects removal" {
    if (builtin.os.tag != .emscripten) try std.testing.expectEqual(@as(c_int, 0), zigscene_test_capture_selection());
}

test "root" {
    _ = @import("ext/vector.zig");
    _ = @import("ext/color.zig");
    _ = @import("editor/State.zig");
    _ = @import("editor/Presets.zig");
    _ = @import("editor/Looks.zig");
    _ = @import("audio/playback.zig");
    _ = @import("audio/Session.zig");
    _ = @import("audio/WaveformPreview.zig");
    _ = @import("audio/processor.zig");
    _ = @import("graphics.zig");
    _ = @import("shader/shader.zig");
    _ = @import("graphics/Highlight.zig");
    _ = @import("graphics/layer.zig");
    _ = @import("graphics/Viewport.zig");
    _ = @import("graphics/visualizers/spectrum.zig");
    _ = @import("graphics/visualizers/halo.zig");
    _ = @import("gui.zig");
    _ = @import("gui/StudioPanel.zig");
    _ = @import("gui/NodeCanvas.zig");
    _ = @import("gui/fields.zig");
    _ = @import("gui/theme.zig");
    _ = @import("gui/Player.zig");
    _ = @import("gui/Cursor.zig");
    _ = @import("gui/Focus.zig");
    _ = @import("gui/controls.zig");
    _ = @import("core/debug.zig");
    _ = @import("core/config.zig");
    _ = @import("core/input.zig");
    _ = @import("core/desktop_pet.zig");
    _ = @import("core/preferences.zig");
    _ = @import("scripting/render.zig");
    _ = @import("scripting/tests.zig");
    _ = @import("modular/Signals.zig");
    _ = @import("modular/Modulation.zig");
    _ = @import("graph/Graph.zig");
    _ = @import("graph/Eval.zig");
}
