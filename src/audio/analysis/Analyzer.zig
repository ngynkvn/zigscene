//! Stateful stereo analysis. Each stream owns its history and scratch buffers.
//! The caller supplies consecutive blocks and the elapsed time, including gaps.
const std = @import("std");
const Audio = @import("../../core/config.zig").Audio;
const frame_analysis = @import("frame.zig");
const response = @import("response.zig");
const fft = @import("fft.zig");
const Analyzer = @This();
const N = Audio.buffer_size;
const beat_retrigger_blocks = 8;
pub const audio_hold_seconds: f32 = 0.12;
pub const max_blocks = 4;
pub const Block = [N * Audio.channels]f32;
pub const Settings = struct {
    dt: f32,
    gain: f32,
    blend: f32,
    held: bool = false,
};

pub const Result = struct {
    wave: [N]f32 = @splat(0),
    /// Positive frequencies (excluding Nyquist), normalized by block length.
    bins: [N / 2]f32 = @splat(0),
    /// Parseval amplitudes below 250 Hz, 250–4000 Hz and above 4000 Hz.
    bands: [3]f32 = @splat(0),
    on_beat: bool = false,
    /// Maximum block RMS in the batch, including short hits.
    rms_energy: f32 = 0,
    input_peak: f32 = 0,
    clip_seconds_remaining: f32 = 0,
};

const low_band_end: usize = @max(2, @min(N / 2, @divFloor(250 * N, Audio.sample_rate) + 1));
const mid_band_end: usize = @max(low_band_end + 1, @min(N / 2, @divFloor(4000 * N, Audio.sample_rate) + 1));

result: Result = .{},
raw_sample: [N]f32 = @splat(0),
fft_buffer: [N]fft.ComplexF32 = @splat(.init(0, 0)),
detector: @import("beat_detector.zig") = .{},
beat_cooldown: usize = 0,
previous_block_rms: f32 = 0,
seconds_since_audio: f32 = 0,

fn expire(self: *Analyzer) void {
    self.result = .{ .clip_seconds_remaining = self.result.clip_seconds_remaining };
    self.detector = .{};
    self.beat_cooldown = 0;
    self.previous_block_rms = 0;
}

pub fn update(self: *Analyzer, blocks: []const Block, settings: Settings) bool {
    std.debug.assert(blocks.len <= max_blocks);
    self.result.on_beat = false;
    const elapsed = @max(0, settings.dt);
    self.result.clip_seconds_remaining = @max(0, self.result.clip_seconds_remaining - elapsed);
    self.result.input_peak *= @exp(-4 * elapsed);
    if (blocks.len == 0) {
        const held = self.seconds_since_audio < audio_hold_seconds;
        self.seconds_since_audio += elapsed;
        // Capture can stop delivering callbacks altogether. Expire waveform,
        // spectrum and Lua RMS together instead of freezing their last values.
        if (held and self.seconds_since_audio >= audio_hold_seconds) self.expire();
        return false;
    }
    self.seconds_since_audio = 0;
    var peak_rms: f32 = 0;
    var peak_sample: f32 = 0;
    for (blocks) |*block| {
        const levels = self.processBuffer(block, settings);
        peak_rms = @max(peak_rms, levels.rms);
        peak_sample = @max(peak_sample, levels.peak);
    }
    self.result.rms_energy = peak_rms;
    self.result.input_peak = @min(1, @max(self.result.input_peak, peak_sample));
    if (peak_sample >= 1) self.result.clip_seconds_remaining = 1;
    self.transform();
    return true;
}

/// Only the newest block is displayed, so catching up after a slow frame costs
/// one transform rather than one per block.
fn transform(self: *Analyzer) void {
    fft.window(&self.fft_buffer);
    fft.fft(&self.fft_buffer);
    for (&self.result.bins, self.fft_buffer[0..self.result.bins.len]) |*magnitude, bin| magnitude.* = bin.magnitude() / @as(f32, N);
    self.result.bands = .{
        bandAmplitude(self.result.bins[1..low_band_end]),
        bandAmplitude(self.result.bins[low_band_end..mid_band_end]),
        bandAmplitude(self.result.bins[mid_band_end..]),
    };
}

fn bandAmplitude(bins: []const f32) f32 {
    var sum: f32 = 0;
    for (bins) |magnitude| sum += magnitude * magnitude;
    return @sqrt(sum);
}

fn processBuffer(self: *Analyzer, buffer: *const Block, settings: Settings) frame_analysis.Levels {
    const blend = if (settings.held) 0.98 else settings.blend;
    const levels = frame_analysis.analyze(true, buffer, &self.raw_sample, &self.result.wave, &self.fft_buffer, blend, settings.gain);
    // Preserve the front edge of a hit unless maximum smoothing is held.
    if (!settings.held and response.isOnset(levels.rms, self.previous_block_rms)) {
        for (&self.result.wave, &self.raw_sample) |*value, raw| value.* = std.math.clamp(raw * settings.gain, -2, 2);
    }
    self.previous_block_rms = levels.rms;

    const detected = self.detector.processEnergy(levels.energy);
    if (self.beat_cooldown > 0) self.beat_cooldown -= 1;
    const hit = detected and self.beat_cooldown == 0;
    if (hit) self.beat_cooldown = beat_retrigger_blocks;
    self.result.on_beat = self.result.on_beat or hit;
    return levels;
}

test "independent streams retain history and expire separately" {
    var left: Analyzer = .{};
    var right: Analyzer = .{};
    const quiet: Block = @splat(0.05);
    const hit: Block = @splat(1);
    const settings: Settings = .{ .dt = 0.02, .gain = 1, .blend = 0.5 };
    for (0..12) |_| _ = left.update(&.{quiet}, settings);
    _ = right.update(&.{hit}, settings);
    _ = left.update(&.{hit}, settings);
    try std.testing.expect(left.result.on_beat);
    try std.testing.expect(!right.result.on_beat);
    _ = left.update(&.{}, .{ .dt = 0.25, .gain = 1, .blend = 0.5 });
    try std.testing.expectEqualDeep(Result{ .clip_seconds_remaining = 0.75 }, left.result);
    try std.testing.expect(right.result.rms_energy > 0);
}
