const std = @import("std");
const rust = @import("../rust.zig");
var analysis: rust.Analysis = .{};

const Config = @import("../core/config.zig");
const N = Config.Audio.buffer_size;
const channels = Config.Audio.channels;
const max_blocks_per_frame = 4;
const beat_retrigger_blocks = 8;
comptime {
    if (channels != 2) @compileError("audio analysis expects stereo input");
}
const frame_analysis = @import("analysis/frame.zig");
const response = @import("analysis/response.zig");
const beat = @import("analysis/beat_detector.zig");
const fft = @import("analysis/fft.zig");
const SampleQueue = @import("SampleQueue.zig");
var samples: SampleQueue = .{};

/// Currently loaded audio buffer data
var audio_buffer = std.mem.zeroes([N]f32);
/// Unsmoothed mono samples written by frame analysis.
var raw_sample = std.mem.zeroes([N]f32);

/// Smoothed mono samples of the latest analyzed block.
pub const curr_buffer: []const f32 = &audio_buffer;

/// FFT scratch: frame analysis writes the block here, `transform` replaces it.
var fft_buffer = std.mem.zeroes([N]fft.ComplexF32);
var magnitudes = std.mem.zeroes([N / 2]f32);
/// Magnitudes of the latest block's positive frequencies (DC up to, excluding,
/// Nyquist), divided by the block length. Every visual and Lua read this one
/// array, so the transform and its square roots run once per analyzed frame.
pub const spectrum: []const f32 = &magnitudes;
/// Parseval band amplitudes (low < 250 Hz, mid 250–4000 Hz, high > 4000 Hz)
/// derived from `spectrum` once per analyzed frame.
pub var bands: [3]f32 = .{ 0, 0, 0 };
const low_band_end: usize = @max(2, @min(magnitudes.len, @divFloor(250 * N, Config.Audio.sample_rate) + 1));
const mid_band_end: usize = @max(low_band_end + 1, @min(magnitudes.len, @divFloor(4000 * N, Config.Audio.sample_rate) + 1));

// Analysis
pub var on_beat = false;
var beat_cooldown: usize = 0;
var previous_block_rms: f32 = 0;
/// Peak block RMS since the previous render frame, so short hits survive batching.
pub var rms_energy: f32 = 0;
/// Recent peak across both input channels, before visual gain and smoothing.
pub var input_peak: f32 = 0;
pub var clip_seconds_remaining: f32 = 0;
const audio_hold_seconds: f32 = 0.12;
var seconds_since_audio: f32 = 0;
/// Space holds maximum smoothing for analysis only. It never writes the
/// setting, so it cannot leak into saved preferences or Lua setting rollback.
pub var smoothing_held = false;
const held_blend: f32 = 0.98;

/// Accepts a buffer of the stream + the length of the buffer
/// The buffer is composed of PCM samples from the audio stream
/// that were passed to raylib / miniaudio.h
pub fn audioStreamCallback(ptr: ?*anyopaque, frames: c_uint) callconv(.c) void {
    const data = ptr orelse return;
    const buffer: []const f32 = @as([*]f32, @ptrCast(@alignCast(data)))[0 .. frames * channels];
    samples.submit(.file, buffer);
}

pub fn submitCapture(buffer: []const f32) void {
    samples.submit(.capture, buffer);
}

pub fn selectSource(source: SampleQueue.Source) void {
    samples.selectSource(source);
    if (rust.enabled) analysis = .{};
    seconds_since_audio = 0;
    clip_seconds_remaining = 0;
    clearAnalysis();
}

fn clearAnalysis() void {
    @memset(&audio_buffer, 0);
    @memset(&raw_sample, 0);
    @memset(&fft_buffer, .init(0, 0));
    @memset(&magnitudes, 0);
    bands = .{ 0, 0, 0 };
    rms_energy = 0;
    input_peak = 0;
    on_beat = false;
    beat_cooldown = 0;
    previous_block_rms = 0;
    beat.reset();
}

/// Run fixed-size analysis on the render thread, outside device callbacks.
pub fn update(dt: f32) bool {
    var blocks: [max_blocks_per_frame][N * channels]f32 = undefined;
    const count = samples.popLatestBlocks(&blocks);
    if (rust.enabled) {
        rust.zs_analyze(&analysis, &blocks, count, &audio_buffer, &magnitudes, &.{
            .dt = dt,
            .gain = Config.Audio.wave_gain,
            .blend = Config.Audio.wave_blend,
            .held = smoothing_held,
        });
        on_beat = analysis.beat;
        input_peak = analysis.peak;
        clip_seconds_remaining = analysis.clip;
        rms_energy = analysis.rms;
        bands = analysis.bands;
        return count > 0;
    }
    return referenceUpdate(dt, blocks[0..count]);
}

fn referenceUpdate(dt: f32, blocks: []const [N * channels]f32) bool {
    const count = blocks.len;
    on_beat = false;
    const elapsed = @max(0, dt);
    clip_seconds_remaining = @max(0, clip_seconds_remaining - elapsed);
    input_peak *= @exp(-4 * elapsed);
    if (count == 0) {
        const held = seconds_since_audio < audio_hold_seconds;
        seconds_since_audio += elapsed;
        // Capture can stop delivering callbacks altogether. Expire waveform,
        // spectrum and Lua RMS together instead of freezing their last values.
        if (held and seconds_since_audio >= audio_hold_seconds) clearAnalysis();
        return false;
    }
    seconds_since_audio = 0;
    var peak_rms: f32 = 0;
    var peak_sample: f32 = 0;
    for (blocks[0..count]) |*block| {
        const levels = processBuffer(block);
        peak_rms = @max(peak_rms, levels.rms);
        peak_sample = @max(peak_sample, levels.peak);
    }
    rms_energy = peak_rms;
    input_peak = @min(1, @max(input_peak, peak_sample));
    if (peak_sample >= 1) clip_seconds_remaining = 1;
    transform();
    return true;
}

/// Only the newest block is displayed, so catching up after a slow frame costs
/// one transform rather than one per block.
fn transform() void {
    fft.window(&fft_buffer);
    fft.fft(&fft_buffer);
    for (&magnitudes, fft_buffer[0..magnitudes.len]) |*magnitude, bin| magnitude.* = bin.magnitude() / @as(f32, N);
    bands = .{
        bandAmplitude(magnitudes[1..low_band_end]),
        bandAmplitude(magnitudes[low_band_end..mid_band_end]),
        bandAmplitude(magnitudes[mid_band_end..]),
    };
}

fn bandAmplitude(bins: []const f32) f32 {
    var sum: f32 = 0;
    for (bins) |magnitude| sum += magnitude * magnitude;
    return @sqrt(sum);
}

fn processBuffer(buffer: []const f32) frame_analysis.Levels {
    std.debug.assert(buffer.len == N * channels);
    const curr_len = buffer.len / channels;

    const levels = processFrame(buffer, curr_len);
    const detected = beat.processEnergy(levels.energy);
    if (beat_cooldown > 0) beat_cooldown -= 1;
    const hit = detected and beat_cooldown == 0;
    if (hit) beat_cooldown = beat_retrigger_blocks;
    on_beat = on_beat or hit;
    return levels;
}

fn processFrame(buffer: []const f32, len: usize) frame_analysis.Levels {
    const blend = if (smoothing_held) held_blend else Config.Audio.wave_blend;
    const levels = frame_analysis.analyze(true, buffer, raw_sample[0..len], audio_buffer[0..len], fft_buffer[0..len], blend, Config.Audio.wave_gain);
    // Preserve the front edge of a hit instead of blending it through several
    // previous blocks. Holding Space explicitly requests the slower response.
    if (!smoothing_held and response.isOnset(levels.rms, previous_block_rms)) {
        for (audio_buffer[0..len], raw_sample[0..len]) |*value, raw| value.* = std.math.clamp(raw * Config.Audio.wave_gain, -2, 2);
    }
    previous_block_rms = levels.rms;
    return levels;
}

test "one full-scale stereo sample holds the clip indicator across quiet blocks" {
    selectSource(.capture);
    defer selectSource(.none);
    var block: [N * channels]f32 = @splat(0);
    block[1] = -1;
    submitCapture(&block);
    block[1] = 0;
    submitCapture(&block);
    try std.testing.expect(update(0.01));
    try std.testing.expectEqual(@as(f32, 1), input_peak);
    try std.testing.expectEqual(@as(f32, 1), clip_seconds_remaining);
    try std.testing.expect(!update(0.5));
    try std.testing.expectEqual(@as(f32, 0), input_peak);
    try std.testing.expectEqual(@as(f32, 0.5), clip_seconds_remaining);
    selectSource(.file);
    try std.testing.expectEqual(@as(f32, 0), clip_seconds_remaining);
}

test "a render stall catches up to the newest complete audio block" {
    selectSource(.capture);
    defer selectSource(.none);
    const old: [N * channels]f32 = @splat(0.1);
    const recent: [N * channels]f32 = @splat(0.5);
    for (0..7) |_| submitCapture(&old);
    submitCapture(&recent);
    try std.testing.expect(update(0));
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), rms_energy, 0.00001);
    try std.testing.expect(!update(0));
}

test "a short hit survives quieter blocks in the same render frame" {
    selectSource(.capture);
    defer selectSource(.none);
    const hit: [N * channels]f32 = @splat(0.5);
    const silence: [N * channels]f32 = @splat(0);
    submitCapture(&hit);
    for (0..3) |_| submitCapture(&silence);
    try std.testing.expect(update(0));
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), rms_energy, 0.00001);
    submitCapture(&silence);
    try std.testing.expect(update(0));
    try std.testing.expectEqual(@as(f32, 0), rms_energy);
}

test "missing callbacks expire all analysis exposed to visuals" {
    selectSource(.capture);
    defer selectSource(.none);
    const hit: [N * channels]f32 = @splat(0.5);
    submitCapture(&hit);
    try std.testing.expect(update(0));
    try std.testing.expect(!update(audio_hold_seconds / 2));
    try std.testing.expect(rms_energy > 0);
    try std.testing.expect(!update(audio_hold_seconds));
    try std.testing.expectEqual(@as(f32, 0), rms_energy);
    for (curr_buffer) |value| try std.testing.expectEqual(@as(f32, 0), value);
    for (spectrum) |value| try std.testing.expectEqual(@as(f32, 0), value);
    try std.testing.expectEqual([3]f32{ 0, 0, 0 }, bands);
    try std.testing.expect(!on_beat);
}

test "spectral bands isolate bass, mid, and high tones with balanced levels" {
    selectSource(.capture);
    defer selectSource(.none);
    var levels: [3]f32 = undefined;
    for ([_]usize{ 3, 24, 200 }, 0..) |bin, expected_band| {
        var block: [N * channels]f32 = undefined;
        for (0..N) |i| {
            const phase = std.math.tau * @as(f32, @floatFromInt(i * bin)) / N;
            const value = 0.5 * @sin(phase);
            block[i * 2] = value;
            block[i * 2 + 1] = value;
        }
        submitCapture(&block);
        try std.testing.expect(update(0));
        levels[expected_band] = bands[expected_band];
        for (bands, 0..) |level, b| {
            if (b == expected_band) {
                try std.testing.expect(level > 0.5);
            } else {
                try std.testing.expect(level < 0.01);
            }
        }
    }
    // Parseval band RMS keeps a tone's level consistent across narrow and wide bands.
    try std.testing.expectApproxEqAbs(levels[0], levels[1], 0.02);
    try std.testing.expectApproxEqAbs(levels[1], levels[2], 0.02);
}

test "the spectrum describes the newest block of a batch, normalized by its length" {
    selectSource(.capture);
    defer selectSource(.none);
    // Bin 64 of a 1,024-frame block; the older block is a different tone.
    var old: [N * channels]f32 = undefined;
    var recent: [N * channels]f32 = undefined;
    for (0..N) |i| {
        const phase = std.math.tau * @as(f32, @floatFromInt(i)) / N;
        old[i * 2] = @sin(phase * 200);
        old[i * 2 + 1] = old[i * 2];
        recent[i * 2] = 0.5 * @sin(phase * 64);
        recent[i * 2 + 1] = recent[i * 2];
    }
    submitCapture(&old);
    submitCapture(&recent);
    try std.testing.expect(update(0));
    // Left + right doubles the amplitude; the scaled Hann window keeps the peak.
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), spectrum[64], 0.01);
    try std.testing.expect(spectrum[200] < 0.001);
    try std.testing.expectEqual(N / 2, spectrum.len);
}

test "a fresh hit reaches waveform and motion on its first analyzed frame" {
    const old_blend = Config.Audio.wave_blend;
    const old_gain = Config.Audio.wave_gain;
    const old_attack = Config.Motion.attack_seconds;
    const old_hold = smoothing_held;
    defer {
        Config.Audio.wave_blend = old_blend;
        Config.Audio.wave_gain = old_gain;
        Config.Motion.attack_seconds = old_attack;
        smoothing_held = old_hold;
        selectSource(.none);
    }
    Config.Audio.wave_blend = 0.98;
    Config.Audio.wave_gain = 1;
    Config.Motion.attack_seconds = 0.5;
    smoothing_held = false;
    var hit: [N * channels]f32 = @splat(0.4);
    for ([_]SampleQueue.Source{ .file, .capture }) |source| {
        selectSource(source);
        var motion: @import("../graphics/Motion.zig") = .{};
        if (source == .file) audioStreamCallback(&hit, N) else submitCapture(&hit);
        try std.testing.expect(update(1.0 / 144.0));
        // First sound after loading has no beat-detector history yet.
        try std.testing.expect(!on_beat);
        motion.update(1.0 / 144.0, rms_energy, on_beat);
        const level = rms_energy * Config.Motion.energy_gain;
        const target = std.math.clamp(level / (1 + Config.Motion.compression * level), 0, 1.5);
        try std.testing.expectApproxEqAbs(target, motion.energy, 0.00001);
        for (curr_buffer) |value| try std.testing.expectApproxEqAbs(@as(f32, 0.4), value, 0.00001);
    }

    selectSource(.capture);
    smoothing_held = true;
    submitCapture(&hit);
    _ = update(1.0 / 144.0);
    try std.testing.expect(curr_buffer[0] < 0.02);
}

test "Rust and reference agree on successive PCM batches, spikes, gaps and resets" {
    if (!rust.enabled) return error.SkipZigTest;
    defer selectSource(.none);
    const held_before = smoothing_held;
    defer smoothing_held = held_before;
    var prng = std.Random.DefaultPrng.init(0x5ce1e);
    var blocks: [4][N * channels]f32 = undefined;
    var wave: [N]f32 = @splat(0);
    var bins: [N / 2]f32 = @splat(0);
    var state: rust.Analysis = .{};
    selectSource(.capture);
    var beats: usize = 0;
    for (0..160) |frame| {
        if (frame == 98) {
            selectSource(.file);
            state = .{};
            @memset(&wave, 0);
            @memset(&bins, 0);
        }
        const dt: f32 = if (frame % 40 == 39) 0.15 else 1.0 / 60.0;
        const count = if (frame % 40 == 39) 0 else frame % 5;
        smoothing_held = frame % 11 == 0;
        for (blocks[0..count], 0..) |*block, i| {
            const gain: f32 = if (i == 0 and frame % 9 == 0) 1.2 else 0.15;
            for (block) |*value| value.* = (prng.random().float(f32) * 2 - 1) * gain;
            block[24] = std.math.nan(f32);
            block[67] = std.math.inf(f32);
        }
        _ = referenceUpdate(dt, blocks[0..count]);
        rust.zs_analyze(&state, &blocks, count, &wave, &bins, &.{
            .dt = dt,
            .gain = Config.Audio.wave_gain,
            .blend = Config.Audio.wave_blend,
            .held = smoothing_held,
        });
        if (on_beat) beats += 1;
        try std.testing.expectEqual(on_beat, state.beat);
        try std.testing.expectEqual(clip_seconds_remaining, state.clip);
        try std.testing.expectEqual(input_peak, state.peak);
        try std.testing.expectEqual(rms_energy, state.rms);
        try std.testing.expectEqualSlices(f32, &audio_buffer, &wave);
        try std.testing.expectEqualSlices(f32, &magnitudes, &bins);
        try std.testing.expectEqual(bands, state.bands);
    }
    try std.testing.expect(beats > 0);
}
