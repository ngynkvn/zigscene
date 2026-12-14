//! Submit the real editor against an unchanged scene. No playback or graph
//! evaluation in the timed loop. EndDrawing includes swap and event polling.
const std = @import("std");
const rl = @import("raylib");
const App = @import("App.zig");
const config = @import("core/config.zig");
const gui = @import("gui.zig");

pub fn main() void {
    @import("editor/State.zig").initDefaults();
    config.Window.fps_limit = 0;
    config.Window.always_on_top = false;
    var app = App.create(.{});
    defer app.destroy();
    rl.SetMousePosition(12, 15);
    for ([_]gui.Tab{ .none, .layers }) |tab| {
        gui.onTabChange(tab);
        // Populate node previews before freezing the scene.
        for (0..3) |_| app.frame();
        const warmup = 60;
        var frames: [240]f64 = undefined;
        var total: f64 = 0;
        var submit: f64 = 0;
        for (0..warmup + frames.len) |i| {
            if (rl.WindowShouldClose()) return;
            const start = rl.GetTime();
            rl.BeginDrawing();
            rl.ClearBackground(rl.BLACK);
            app.drawEditor();
            rl.rlDrawRenderBatchActive();
            const submitted = rl.GetTime();
            rl.EndDrawing();
            const end = rl.GetTime();
            if (i < warmup) continue;
            frames[i - warmup] = (end - start) * 1000;
            total += frames[i - warmup];
            submit += (submitted - start) * 1000;
        }
        std.mem.sort(f64, &frames, {}, std.sort.asc(f64));
        std.debug.print("ui case={s} size={d}x{d} frames={d} submit_ms={d:.3} mean_ms={d:.3} p95_ms={d:.3}\n", .{
            if (tab == .none) "studio" else "layers", rl.GetScreenWidth(), rl.GetScreenHeight(),              frames.len,
            submit / frames.len,                      total / frames.len,  frames[frames.len * 95 / 100 - 1],
        });
    }
}
