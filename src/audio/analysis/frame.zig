//! Stereo analysis only: never modifies the samples sent to the audio device.
const std = @import("std");
const Complex = std.math.Complex(f32);

pub const Levels = struct { rms: f32 = 0, energy: f32 = 0, peak: f32 = 0 };

/// The scalar path is retained as a reference for tests and benchmarks.
/// Four lanes fit baseline x86-64 SSE; AVX is not required.
pub fn analyze(comptime simd: bool, stereo: []const f32, raw: []f32, smoothed: []f32, spectrum: []Complex, blend: f32, gain: f32) Levels {
    std.debug.assert(stereo.len == raw.len * 2);
    std.debug.assert(smoothed.len == raw.len and spectrum.len == raw.len);
    if (raw.len == 0) return .{};
    var sum: f32 = 0;
    var peak: f32 = 0;
    var i: usize = 0;
    if (simd) {
        const V = @Vector(4, f32);
        const zero: V = @splat(0);
        const max_finite: V = @splat(std.math.floatMax(f32));
        var energy: V = zero;
        var peaks: V = zero;
        while (i + 4 <= raw.len) : (i += 4) {
            const samples: @Vector(8, f32) = stereo[i * 2 ..][0..8].*;
            const raw_left = @shuffle(f32, samples, undefined, @Vector(4, i32){ 0, 2, 4, 6 });
            const raw_right = @shuffle(f32, samples, undefined, @Vector(4, i32){ 1, 3, 5, 7 });
            const left = @select(f32, @abs(raw_left) <= max_finite, raw_left, zero);
            const right = @select(f32, @abs(raw_right) <= max_finite, raw_right, zero);
            const mono = (left + right) * @as(V, @splat(0.5));
            const previous: V = smoothed[i..][0..4].*;
            const next = @as(V, @splat(blend)) * previous + @as(V, @splat(1 - blend)) * mono * @as(V, @splat(gain));
            raw[i..][0..4].* = mono;
            smoothed[i..][0..4].* = @min(@max(next, @as(V, @splat(-2))), @as(V, @splat(2)));
            const combined = left + right;
            inline for (0..4) |lane| spectrum[i + lane] = .init(combined[lane], 0);
            energy += left * left + right * right;
            peaks = @max(peaks, @max(@abs(left), @abs(right)));
        }
        sum = @reduce(.Add, energy);
        peak = @reduce(.Max, peaks);
    }
    // Handles short blocks and tails without reading beyond the input.
    while (i < raw.len) : (i += 1) {
        const raw_left = stereo[i * 2];
        const raw_right = stereo[i * 2 + 1];
        const left: f32 = if (std.math.isFinite(raw_left)) raw_left else 0;
        const right: f32 = if (std.math.isFinite(raw_right)) raw_right else 0;
        const mono = (left + right) * 0.5;
        raw[i] = mono;
        smoothed[i] = std.math.clamp(blend * smoothed[i] + (1 - blend) * mono * gain, -2, 2);
        spectrum[i] = .init(left + right, 0);
        sum += left * left + right * right;
        peak = @max(peak, @abs(left), @abs(right));
    }
    const mean_energy = sum / @as(f32, @floatFromInt(stereo.len));
    return .{ .rms = @sqrt(mean_energy), .energy = mean_energy, .peak = peak };
}

test "SIMD matches scalar stereo analysis including tails and clamping" {
    var random = std.Random.DefaultPrng.init(42);
    var stereo: [2054]f32 = undefined;
    for (&stereo) |*sample| sample.* = random.random().float(f32) * 8 - 4;
    for ([_]usize{ 0, 1, 3, 4, 7, 1024, 1027 }) |len| {
        for ([_]f32{ 0, 0.55, 0.98, 1 }) |blend| {
            var scalar_raw: [1027]f32 = undefined;
            var vector_raw: [1027]f32 = undefined;
            var scalar_smooth: [1027]f32 = @splat(0.25);
            var vector_smooth = scalar_smooth;
            var scalar_fft: [1027]Complex = undefined;
            var vector_fft: [1027]Complex = undefined;
            const expected = analyze(false, stereo[0 .. len * 2], scalar_raw[0..len], scalar_smooth[0..len], scalar_fft[0..len], blend, 3);
            const actual = analyze(true, stereo[0 .. len * 2], vector_raw[0..len], vector_smooth[0..len], vector_fft[0..len], blend, 3);
            try std.testing.expectApproxEqAbs(expected.rms, actual.rms, 0.00001);
            try std.testing.expectEqual(expected.peak, actual.peak);
            for (0..len) |i| {
                try std.testing.expectApproxEqAbs(scalar_raw[i], vector_raw[i], 0.00001);
                try std.testing.expectApproxEqAbs(scalar_smooth[i], vector_smooth[i], 0.00001);
                try std.testing.expectEqual(scalar_fft[i], vector_fft[i]);
            }
        }
    }
}

test "silence remains silent" {
    const input: [8]f32 = @splat(0);
    var raw: [4]f32 = undefined;
    var smooth: [4]f32 = @splat(0);
    var spectrum: [4]Complex = undefined;
    try std.testing.expectEqual(Levels{}, analyze(true, &input, &raw, &smooth, &spectrum, 0.55, 1));
    try std.testing.expectEqualSlices(f32, &.{ 0, 0, 0, 0 }, &smooth);
}

test "non-finite PCM samples sanitize cleanly in both SIMD and scalar paths" {
    const stereo = [_]f32{
        std.math.nan(f32), 0.5,
        std.math.inf(f32), -std.math.inf(f32),
        -0.5,              0.5,
        0.25,              -0.25,
        std.math.nan(f32), std.math.inf(f32),
    };
    var scalar_raw: [5]f32 = undefined;
    var vector_raw: [5]f32 = undefined;
    var scalar_smooth: [5]f32 = @splat(0.2);
    var vector_smooth = scalar_smooth;
    var scalar_fft: [5]Complex = undefined;
    var vector_fft: [5]Complex = undefined;
    const expected = analyze(false, &stereo, &scalar_raw, &scalar_smooth, &scalar_fft, 0.5, 1);
    const actual = analyze(true, &stereo, &vector_raw, &vector_smooth, &vector_fft, 0.5, 1);
    try std.testing.expect(std.math.isFinite(actual.rms) and std.math.isFinite(actual.energy) and std.math.isFinite(actual.peak));
    try std.testing.expectApproxEqAbs(expected.rms, actual.rms, 0.00001);
    try std.testing.expectApproxEqAbs(expected.energy, actual.energy, 0.00001);
    try std.testing.expectEqual(expected.peak, actual.peak);
    try std.testing.expectEqual(@as(f32, 0.5), actual.peak);
    for (0..5) |i| {
        try std.testing.expect(std.math.isFinite(vector_raw[i]) and std.math.isFinite(vector_smooth[i]));
        try std.testing.expectApproxEqAbs(scalar_raw[i], vector_raw[i], 0.00001);
        try std.testing.expectApproxEqAbs(scalar_smooth[i], vector_smooth[i], 0.00001);
        try std.testing.expectEqual(scalar_fft[i], vector_fft[i]);
    }
}
