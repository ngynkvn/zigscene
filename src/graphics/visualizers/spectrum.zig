const Frame = @import("../Frame.zig");
const std = @import("std");
const rl = @import("../../raylib.zig");
const Config = @import("../../core/config.zig").Visualizer.Spectrum;

comptime {
    @setFloatMode(.optimized);
}

pub const FFTSpectrum = struct {
    pub const Params = struct {
        color1: @import("../../ext/vector.zig").Vector3 = .{ .x = 185, .y = 0.35, .z = 0.85 },
        color2: @import("../../ext/vector.zig").Vector3 = .{ .x = 210, .y = 0.55, .z = 0.4 },
        gain: f32 = 3.0,
        height: f32 = 90,

        pub fn fromConfig() Params {
            return .{
                .color1 = Config.color1,
                .color2 = Config.color2,
                .gain = Config.gain,
                .height = Config.height,
            };
        }
    };

    const column_spacing: f32 = 4;
    /// Lowest plotted bin; bin 0 is the DC offset, not a frequency.
    const first_bin: f32 = 1;

    /// Log-frequency analyzer across the viewport, standing on the floor.
    pub fn render(frame: Frame) void {
        renderWith(frame, Params.fromConfig());
    }

    pub fn renderWith(frame: Frame, params: Params) void {
        const bins = frame.spectrum;
        if (bins.len < 2) return;
        const floor = frame.floor();
        const width = frame.viewport.width();
        const focus = frame.focus;
        const columns: usize = @intFromFloat(@max(1, width / column_spacing));
        const bar_width = @max(1, width / @as(f32, @floatFromInt(columns)) - 1);
        const hsv = @import("../../ext/color.zig").Color.hsv.vec3;
        const tips = focus.tint(.spectrum, hsv(params.color1).into());
        const body = focus.tint(.spectrum, hsv(params.color2).into());
        for (0..columns) |column| {
            const x = @as(f32, @floatFromInt(column)) * width / @as(f32, @floatFromInt(columns));
            const raw = @sqrt(@max(0, columnMagnitude(bins, column, columns))) * params.gain;
            const y = params.height * (raw / (1 + raw));
            const py = floor - y - 5;
            rl.DrawRectangleRec(.{ .x = x, .y = py, .width = bar_width, .height = 2 }, tips);
            rl.DrawRectangleRec(.{ .x = x, .y = py + 12, .width = bar_width, .height = @max(0, y - 7) }, body);
        }
    }

    /// Peak magnitude of the bins a column covers. Columns narrower than one
    /// bin (low frequencies) interpolate between neighbours instead of stepping.
    fn columnMagnitude(bins: []const f32, column: usize, columns: usize) f32 {
        const last: f32 = @floatFromInt(bins.len - 1);
        const start = binAt(column, columns, last);
        const end = binAt(column + 1, columns, last);
        if (end - start < 1) {
            const center = std.math.clamp((start + end) / 2, 0, last);
            const index: usize = @min(@as(usize, @intFromFloat(center)), bins.len - 1);
            const next = @min(index + 1, bins.len - 1);
            return std.math.lerp(bins[index], bins[next], center - @floor(center));
        }
        const end_index: usize = @min(@as(usize, @intFromFloat(@max(0, @floor(end)))) + 1, bins.len);
        const start_index: usize = @min(@as(usize, @intFromFloat(@max(0, @ceil(start)))), end_index);
        var peak: f32 = 0;
        for (bins[start_index..end_index]) |bin| peak = @max(peak, bin);
        return peak;
    }

    fn binAt(column: usize, columns: usize, last: f32) f32 {
        const t = @as(f32, @floatFromInt(column)) / @as(f32, @floatFromInt(columns));
        return first_bin * std.math.pow(f32, last / first_bin, t);
    }
};

test "columns cover the lower half of the spectrum in rising order" {
    var spectrum: [512]f32 = undefined;
    for (&spectrum, 0..) |*bin, i| bin.* = @floatFromInt(i);
    var previous: f32 = 0;
    for (0..256) |column| {
        const magnitude = FFTSpectrum.columnMagnitude(&spectrum, column, 256);
        try std.testing.expect(magnitude >= previous);
        previous = magnitude;
    }
    // The lowest column starts at bin 1 (not DC) and the highest reaches the last bin.
    try std.testing.expectApproxEqAbs(@as(f32, 1), FFTSpectrum.columnMagnitude(&spectrum, 0, 256), 0.05);
    try std.testing.expectApproxEqAbs(@as(f32, 511), FFTSpectrum.columnMagnitude(&spectrum, 255, 256), 1);
}

test "columnMagnitude stays within bounds for tiny spectra and extreme column counts" {
    const minimal = [_]f32{ 0, 0.75 };
    for ([_]usize{ 1, 2, 16, 1000 }) |columns| {
        for (0..columns) |column| {
            try std.testing.expectApproxEqAbs(@as(f32, 0.75), FFTSpectrum.columnMagnitude(&minimal, column, columns), 0.001);
        }
    }
    var wide: [512]f32 = @splat(0.25);
    wide[511] = 0.9;
    for ([_]usize{ 1, 2, 3, 512, 1024 }) |columns| {
        const last_mag = FFTSpectrum.columnMagnitude(&wide, columns - 1, columns);
        try std.testing.expect(last_mag >= 0.25 and last_mag <= 0.9);
    }
}
