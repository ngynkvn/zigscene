//! Measure the complete render-thread analysis path with the same stereo PCM.
//! No device, GUI, filesystem input or timer calls inside the measured loop.
const std = @import("std");
const processor = @import("audio/processor.zig");
const Audio = @import("core/config.zig").Audio;

pub fn main(init: std.process.Init) void {
    processor.selectSource(.capture);
    var pcm: [Audio.buffer_size * Audio.channels]f32 = undefined;
    for (&pcm, 0..) |*sample, i| sample.* = @sin(@as(f32, @floatFromInt(i)) * 0.017);
    const iterations = 20_000;
    var times: [7]i64 = undefined;
    for (0..times.len + 1) |i| {
        const start = std.Io.Clock.awake.now(init.io);
        for (0..iterations) |_| {
            processor.submitCapture(&pcm);
            _ = processor.update(1.0 / 60.0);
            std.mem.doNotOptimizeAway(processor.spectrum.ptr);
            std.mem.doNotOptimizeAway(processor.bands);
            std.mem.doNotOptimizeAway(processor.rms_energy);
        }
        const elapsed = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
        if (i > 0) times[i - 1] = @intCast(@divTrunc(elapsed, iterations));
    }
    std.mem.sort(i64, &times, {}, std.sort.asc(i64));
    std.debug.print("{s} analysis median {d} ns/block (7 runs of {d} blocks)\n", .{ if (@import("rust.zig").enabled) "Rust" else "Zig", times[times.len / 2], iterations });
}
