const std = @import("std");
const AudioConfig = @import("../../core/config.zig").Audio;

// One energy value is measured per analysis block, so this covers about one second.
const N = @divTrunc(@as(usize, AudioConfig.sample_rate), AudioConfig.buffer_size);
/// Blocks of history (~190 ms) needed before the average is meaningful.
const min_history = 8;
/// Matches `response.zig`'s 0.0001 RMS floor so near-silent dither cannot fake beats.
const min_energy: f32 = 1e-8;
const beat_sensitivity: f32 = 1.5142857;
const variance_sensitivity: f32 = -0.0025714;

const Detector = @This();
energy_history: [N]f32 = @splat(0),
history_pos: usize = 0,
history_len: usize = 0,
was_above_threshold: bool = false,

/// Frame analysis already computes the block's mean square energy. Detect
/// an onset when it crosses the threshold from recent energy and variance.
/// https://archive.gamedev.net/archive/reference/programming/features/beatdetection/index.html
pub fn processEnergy(self: *Detector, raw_energy: f32) bool {
    const current_energy: f32 = if (std.math.isFinite(raw_energy) and raw_energy > 0) raw_energy else 0;

    // Only filled entries count, so zeroed history after a reset cannot fake a spike.
    const above_threshold = self.history_len >= min_history and current_energy >= min_energy and isSpike(self.energy_history[0..self.history_len], current_energy);
    const beat = above_threshold and !self.was_above_threshold;
    self.was_above_threshold = above_threshold;
    self.energy_history[self.history_pos] = current_energy;
    self.history_pos = (self.history_pos + 1) % N;
    self.history_len = @min(self.history_len + 1, N);
    return beat;
}

fn isSpike(history: []const f32, current_energy: f32) bool {
    var local_average: f32 = 0;
    for (history) |energy| local_average += energy;
    local_average /= @floatFromInt(history.len);

    var local_variance: f32 = 0;
    for (history) |energy| {
        const d = energy - local_average;
        local_variance += (d * d);
    }
    local_variance /= @floatFromInt(history.len - 1);

    // "We can choose with a linear decrease of 'C' with 'V' (the variance)
    // and for example when V → 200, C → 1.0 and when V → 25, C → 1.45 "
    const C = @max(@as(f32, 1.0), beat_sensitivity + (variance_sensitivity * local_variance));

    return current_energy > C * local_average;
}

test "steady signal is not a beat, a sudden spike is" {
    var detector: Detector = .{};
    const steady: f32 = 0.04;
    for (0..N * 2) |_| try std.testing.expect(!detector.processEnergy(steady));
    const spike: f32 = 0.16;
    try std.testing.expect(detector.processEnergy(spike));
}

test "no beats while history warms up after a reset" {
    var detector: Detector = .{};
    const loud: f32 = 0.25;
    for (0..min_history) |_| try std.testing.expect(!detector.processEnergy(loud));
    // The average now reflects real audio, not the zeroed history.
    try std.testing.expect(!detector.processEnergy(loud));
}

test "quiet passages still register relative spikes" {
    var detector: Detector = .{};
    const quiet: f32 = 1e-4;
    for (0..N) |_| _ = detector.processEnergy(quiet);
    const hit: f32 = 4e-4;
    try std.testing.expect(detector.processEnergy(hit));
}

test "a sustained loud passage produces one onset, not repeated beats" {
    var detector: Detector = .{};
    const silence: f32 = 0;
    const loud: f32 = 0.25;
    for (0..N) |_| _ = detector.processEnergy(silence);
    try std.testing.expect(detector.processEnergy(loud));
    for (0..N) |_| try std.testing.expect(!detector.processEnergy(loud));
    for (0..N) |_| _ = detector.processEnergy(silence);
    try std.testing.expect(detector.processEnergy(loud));
}

test "near-silent dither noise and non-finite input do not trigger false beats" {
    var detector: Detector = .{};
    const silence: f32 = 0;
    const dither: f32 = 1e-10;
    const poison: f32 = std.math.nan(f32);
    for (0..N) |_| _ = detector.processEnergy(silence);
    try std.testing.expect(!detector.processEnergy(dither));
    try std.testing.expect(!detector.processEnergy(poison));
    // A real hit still registers afterward because history stayed finite.
    const hit: f32 = 0.0625;
    try std.testing.expect(detector.processEnergy(hit));
}
