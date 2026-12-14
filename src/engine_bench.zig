//! Common headless runner. Fixtures, resets, verification and output are untimed.
const std = @import("std");
const analysis = @import("audio/analysis.zig");
const Motion = @import("graphics/Motion.zig");
const Signals = @import("modular/Signals.zig");
const graph = @import("graph/Graph.zig");

const dt = 1.0 / 60.0;
const response: Motion.Settings = .{
    .energy_gain = 3,
    .compression = 1.2,
    .attack_seconds = 0.08,
    .release_seconds = 0.35,
    .beat_decay_seconds = 0.28,
};
const Work = enum { single, catch_up, signals, order };

pub fn main(init: std.process.Init) void {
    var pcm: [16]analysis.Block = undefined;
    var random = std.Random.DefaultPrng.init(0x5ce1e);
    for (&pcm, 0..) |*block, i| {
        const amplitude: f32 = if (i % 7 == 0) 1.2 else 0.15;
        for (block) |*v| v.* = (random.random().float(f32) * 2 - 1) * amplitude;
    }
    var patches: [graph.PatchKind.all.len]graph.Graph = undefined;
    for (&patches, graph.PatchKind.all) |*patch, kind| patch.* = graph.Graph.starterPatch(kind);

    inline for (std.enums.values(Work)) |work| {
        const count = switch (work) {
            .single, .catch_up => 4096,
            .signals, .order => 262144,
        };
        var runs: [9]i64 = undefined;
        var checksum: f64 = 0;
        for (0..runs.len + 1) |trial| {
            var analyzer: analysis.Analyzer = .{};
            var motion: Motion = .{};
            var bus: Signals.Bus = .{};
            var order: [graph.max_nodes]usize = undefined;
            var size: usize = 0;
            const start = std.Io.Clock.awake.now(init.io);
            for (0..count) |i| switch (work) {
                .single, .catch_up => {
                    const batch = if (work == .single) 1 else 4;
                    const offset = i * batch % pcm.len;
                    _ = analyzer.update(pcm[offset..][0..batch], .{ .dt = dt, .gain = 1, .blend = 0.55 });
                    std.mem.doNotOptimizeAway(&analyzer.result);
                },
                .signals => {
                    const level = @abs(pcm[0][i % pcm[0].len]);
                    motion.step(response, dt, level, i % 32 == 0);
                    bus.update(dt, .{ .rms = level, .peak = level, .bands = .{ level, level * 0.5, level * 0.25 }, .energy = motion.energy, .pulse = motion.pulse });
                    std.mem.doNotOptimizeAway(&bus);
                },
                .order => {
                    size = patches[i % patches.len].topologicalOrder(&order);
                    std.mem.doNotOptimizeAway(&order);
                    std.mem.doNotOptimizeAway(size);
                },
            };
            const elapsed = start.durationTo(std.Io.Clock.awake.now(init.io)).toNanoseconds();
            if (trial > 0) runs[trial - 1] = @intCast(elapsed);
            var sum: f64 = 0;
            switch (work) {
                .single, .catch_up => {
                    for (analyzer.result.wave) |v| sum += @abs(v);
                    for (analyzer.result.bins) |v| sum += v;
                    sum += analyzer.result.rms_energy;
                },
                .signals => for (bus.values) |v| {
                    sum += v;
                },
                .order => for (order[0..size], 1..) |v, i| {
                    sum += @floatFromInt(v * i);
                },
            }
            if (!std.math.isFinite(sum) or sum <= 0 or (trial != 0 and sum != checksum)) @panic("invalid or unstable benchmark output");
            checksum = sum;
        }
        std.mem.sort(i64, &runs, {}, std.sort.asc(i64));
        std.debug.print("compute backend={s} case={s} iterations={d} median_ns={d:.2} checksum={d:.6}\n", .{
            analysis.backend, @tagName(work), count, @as(f64, @floatFromInt(runs[runs.len / 2])) / count, checksum,
        });
    }
}
