//! Headless analysis API. The caller owns one analyzer per audio stream.
const std = @import("std");
const Reference = @import("analysis/Analyzer.zig");
pub const Block = Reference.Block;
pub const Settings = Reference.Settings;
pub const Result = Reference.Result;
pub const max_blocks = Reference.max_blocks;
pub const audio_hold_seconds = Reference.audio_hold_seconds;
const rust = @import("../rust.zig");
pub const Analyzer = if (rust.enabled) RustAnalyzer else Reference;
pub const backend = if (rust.enabled) "rust" else "zig";

const RustAnalyzer = struct {
    state: rust.Analysis = .{},
    result: Reference.Result = .{},

    pub fn update(self: *RustAnalyzer, blocks: []const Reference.Block, settings: Reference.Settings) bool {
        std.debug.assert(blocks.len <= Reference.max_blocks);
        rust.zs_analyze(&self.state, blocks.ptr, blocks.len, &self.result.wave, &self.result.bins, &.{
            .dt = settings.dt,
            .gain = settings.gain,
            .blend = settings.blend,
            .held = settings.held,
        });
        self.result.on_beat = self.state.beat;
        self.result.input_peak = self.state.peak;
        self.result.clip_seconds_remaining = self.state.clip;
        self.result.rms_energy = self.state.rms;
        self.result.bands = self.state.bands;
        return blocks.len > 0;
    }
};

test "Rust and reference agree on successive PCM batches, spikes, gaps and resets" {
    if (!rust.enabled) return error.SkipZigTest;
    var reference: Reference = .{};
    var candidate: RustAnalyzer = .{};
    var prng = std.Random.DefaultPrng.init(0x5ce1e);
    var blocks: [Reference.max_blocks]Block = undefined;
    var beats: usize = 0;
    for (0..160) |frame| {
        if (frame == 98) {
            reference = .{};
            candidate = .{};
        }
        const dt: f32 = if (frame % 40 == 39) 0.15 else 1.0 / 60.0;
        const count = if (frame % 40 == 39) 0 else frame % 5;
        for (blocks[0..count], 0..) |*block, i| {
            const gain: f32 = if (i == 0 and frame % 9 == 0) 1.2 else 0.15;
            for (block) |*value| value.* = (prng.random().float(f32) * 2 - 1) * gain;
            block[24] = std.math.nan(f32);
            block[67] = std.math.inf(f32);
        }
        const settings: Reference.Settings = .{ .dt = dt, .gain = 1, .blend = 0.55, .held = frame % 11 == 0 };
        const updated = reference.update(blocks[0..count], settings);
        try std.testing.expectEqual(updated, candidate.update(blocks[0..count], settings));
        if (reference.result.on_beat) beats += 1;
        try std.testing.expectEqualDeep(reference.result, candidate.result);
    }
    try std.testing.expect(beats > 0);
}
