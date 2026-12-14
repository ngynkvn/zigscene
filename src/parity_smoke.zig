//! Replay the exact same sample stream and clock on one display for both builds.
//! Read the scene texture before GUI composition to exclude cursor and FPS text.
const std = @import("std");
const App = @import("App.zig");
const rl = @import("raylib");
const G = @import("graph/Graph.zig");
const config = @import("core/config.zig");
const capture = @import("audio/capture.zig");
const processor = @import("audio/processor.zig");

pub const fixed_dt: f32 = 1.0 / 60.0;

fn replay(app: *App, name: []const u8) !void {
    const n = config.Audio.buffer_size;
    var pcm: [n * 2]f32 = undefined;
    const out = G.active.nodes[G.active.outputNodeIndex().?].id;
    var visible = false;
    for ([_]usize{ 0, 4, 32, 200, 9, 0 }, 0..) |bin, index| {
        for (0..n) |i| {
            // Round once to f32 so both drivers feed the exact same PCM to the FFT.
            const value: f32 = @floatCast(@sin(std.math.tau * @as(f64, @floatFromInt(bin * i)) / n));
            pcm[2 * i] = value;
            pcm[2 * i + 1] = value * 0.75;
        }
        processor.submitCapture(&pcm);
        app.frame();
        const texture = app.graph_eval.nodeTexture(out) orelse return error.NoOutput;
        const image = rl.LoadImageFromTexture(texture);
        defer rl.UnloadImage(image);
        if (!rl.IsImageValid(image)) return error.ReadbackFailed;
        const pixels = rl.LoadImageColors(image) orelse return error.ReadbackFailed;
        defer rl.UnloadImageColors(pixels);
        const colors = pixels[0..@intCast(image.width * image.height)];
        for (colors) |color| {
            if (color.a > 0 and (color.r > 0 or color.g > 0 or color.b > 0)) {
                visible = true;
                break;
            }
        }
        std.debug.print("PARITY {s} {d} {d}x{d} {x}\n", .{ name, index, image.width, image.height, std.hash.Fnv1a_64.hash(std.mem.sliceAsBytes(colors)) });
    }
    if (!visible) return error.BlankScene;
}

pub fn main() !void {
    @import("editor/State.zig").initDefaults();
    config.Window.fps_limit = 0;
    var app = App.create(.{});
    defer app.destroy();
    capture.active = true;
    defer capture.active = false;
    processor.selectSource(.capture);
    defer processor.selectSource(.none);
    rl.SetMousePosition(10, 10);
    for (G.PatchKind.all) |kind| {
        G.active = .starterPatch(kind);
        try replay(&app, @tagName(kind));
    }
    for (G.NodeKind.all) |kind| {
        if (kind.family() != .visual) continue;
        G.active = .{};
        const src = G.active.addNode(kind, 0, 0).?;
        const out = G.active.addNode(.output, 250, 0).?;
        if (!G.active.connect(src, out, 0)) return error.InvalidGraph;
        try replay(&app, @tagName(kind));
    }
    G.active = .defaultGraph();
    for (std.enums.values(@import("scripting/Scene.zig").Example)) |example| {
        app.script.loadExample(example);
        if (app.script.runtime == null) return error.ScriptFailure;
        try replay(&app, @tagName(example));
    }
}
