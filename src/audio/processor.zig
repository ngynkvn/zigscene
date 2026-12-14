//! Device callbacks enqueue samples. Only the render thread owns the analyzer.
const std = @import("std");
const Config = @import("../core/config.zig");
const N = Config.Audio.buffer_size;
const channels = Config.Audio.channels;
comptime {
    if (channels != 2) @compileError("audio analysis expects stereo input");
}
const SampleQueue = @import("SampleQueue.zig");
const analysis = @import("analysis.zig");

var samples: SampleQueue = .{};
var analyzer: analysis.Analyzer = .{};
pub const current: *const analysis.Result = &analyzer.result;
pub const curr_buffer: []const f32 = &current.wave;
pub const spectrum: []const f32 = &current.bins;
/// Space holds maximum smoothing without writing the saved setting.
pub var smoothing_held = false;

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
    analyzer = .{};
}

pub fn update(dt: f32) bool {
    var blocks: [analysis.max_blocks]analysis.Block = undefined;
    const count = samples.popLatestBlocks(&blocks);
    return analyzer.update(blocks[0..count], .{
        .dt = dt,
        .gain = Config.Audio.wave_gain,
        .blend = Config.Audio.wave_blend,
        .held = smoothing_held,
    });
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
    try std.testing.expectEqual(@as(f32, 1), current.input_peak);
    try std.testing.expectEqual(@as(f32, 1), current.clip_seconds_remaining);
    try std.testing.expect(!update(0.5));
    try std.testing.expectEqual(@as(f32, 0), current.input_peak);
    try std.testing.expectEqual(@as(f32, 0.5), current.clip_seconds_remaining);
    selectSource(.file);
    try std.testing.expectEqual(@as(f32, 0), current.clip_seconds_remaining);
}

test "a render stall catches up to the newest complete audio block" {
    selectSource(.capture);
    defer selectSource(.none);
    const old: [N * channels]f32 = @splat(0.1);
    const recent: [N * channels]f32 = @splat(0.5);
    for (0..7) |_| submitCapture(&old);
    submitCapture(&recent);
    try std.testing.expect(update(0));
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), current.rms_energy, 0.00001);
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
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), current.rms_energy, 0.00001);
    submitCapture(&silence);
    try std.testing.expect(update(0));
    try std.testing.expectEqual(@as(f32, 0), current.rms_energy);
}

test "missing callbacks expire all analysis exposed to visuals" {
    selectSource(.capture);
    defer selectSource(.none);
    const hit: [N * channels]f32 = @splat(0.5);
    submitCapture(&hit);
    try std.testing.expect(update(0));
    try std.testing.expect(!update(analysis.audio_hold_seconds / 2));
    try std.testing.expect(current.rms_energy > 0);
    try std.testing.expect(!update(analysis.audio_hold_seconds));
    try std.testing.expectEqual(@as(f32, 0), current.rms_energy);
    for (curr_buffer) |value| try std.testing.expectEqual(@as(f32, 0), value);
    for (spectrum) |value| try std.testing.expectEqual(@as(f32, 0), value);
    try std.testing.expectEqual([3]f32{ 0, 0, 0 }, current.bands);
    try std.testing.expect(!current.on_beat);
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
        levels[expected_band] = current.bands[expected_band];
        for (current.bands, 0..) |level, b| {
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
        try std.testing.expect(!current.on_beat);
        motion.update(1.0 / 144.0, current.rms_energy, current.on_beat);
        const level = current.rms_energy * Config.Motion.energy_gain;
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
