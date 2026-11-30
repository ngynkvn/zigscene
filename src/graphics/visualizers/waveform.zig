const Frame = @import("../Frame.zig");
const Highlight = @import("../Highlight.zig");
const std = @import("std");
const hsv = @import("../../ext/color.zig").Color.hsv.vec3;
const cnv = @import("../../ext/convert.zig");
const ffi = cnv.ffi;
const rl = @import("../../raylib.zig");

comptime {
    @setFloatMode(.optimized);
}

pub const WaveFormLine = struct {
    const Config = @import("../../core/config.zig").Visualizer.WaveFormLine;
    const Vector3 = @import("../../ext/vector.zig").Vector3;
    pub const Params = struct {
        amplitude: f32 = 60,
        color1: Vector3 = .{ .x = 0, .y = 0, .z = 0.96 },
        color2: Vector3 = .{ .x = 100, .y = 1, .z = 0.90 },

        pub fn fromConfig() Params {
            return .{
                .amplitude = Config.amplitude,
                .color1 = Config.color1,
                .color2 = Config.color2,
            };
        }
    };

    pub const Style = struct {
        primary: rl.Color,
        secondary: rl.Color,
        emphasized: bool,

        pub fn init(focus: Highlight, params: Params) Style {
            return .{
                .primary = focus.tint(.wave_lines, hsv(params.color1).into()),
                .secondary = focus.tint(.wave_lines, hsv(params.color2).into()),
                .emphasized = focus.selected(.wave_lines),
            };
        }
    };

    /// The waveform above the scene center and the spectrum below it.
    pub fn render(frame: Frame) void {
        renderWith(frame, Params.fromConfig());
    }

    pub fn renderWith(frame: Frame, params: Params) void {
        const count = frame.samples.len;
        if (count == 0) return;
        const style = Style.init(frame.focus, params);
        const spacing = frame.viewport.width() / ffi(f32, count);
        for (frame.samples, 0..) |value, i| plot(frame.center.y - 80, spacing, i, value, params.amplitude, style);
        if (frame.spectrum.len == 0) return;
        // The lower line spans the whole transform: a real signal's upper
        // half mirrors its lower half.
        const last_bin = frame.spectrum.len - 1;
        for (0..count) |i| {
            const bin = @min(i, count - i, last_bin);
            plot(frame.center.y * 2, spacing, i, frame.spectrum[bin] * 1.2, params.amplitude, style);
        }
    }

    fn plot(baseline: f32, spacing: f32, i: usize, v: f32, amplitude: f32, style: Style) void {
        const px = ffi(f32, i) * spacing;
        const py = baseline - std.math.clamp(v * amplitude, -250, 250);
        // zig fmt: off
        rl.DrawRectangleRec(.{ .x = px, .y = py,      .width = spacing, .height = if (style.emphasized) 3 else 1 }, style.primary);
        rl.DrawRectangleRec(.{ .x = px, .y = py + 8,  .width = spacing, .height = if (style.emphasized) 4 else 2 }, style.secondary);
        // zig fmt: on
    }
};

pub const WaveFormBar = struct {
    const Config = @import("../../core/config.zig");
    const Vector3 = @import("../../ext/vector.zig").Vector3;
    const N = Config.Audio.buffer_size;
    const WaveConfig = Config.Visualizer.WaveFormBar;

    pub const Params = struct {
        amplitude: f32 = 50,
        base_h: f32 = 20,
        trail_decay: f32 = 0.6,
        color1: Vector3 = .{ .x = 250, .y = 1, .z = 0.94 },
        color2: Vector3 = .{ .x = 270, .y = 1, .z = 0.9 },
        trail_color: Vector3 = .{ .x = 210, .y = 1, .z = 0.473 },

        pub fn fromConfig() Params {
            return .{
                .amplitude = WaveConfig.amplitude,
                .base_h = WaveConfig.base_h,
                .trail_decay = WaveConfig.trail_decay,
                .color1 = WaveConfig.color1,
                .color2 = WaveConfig.color2,
                .trail_color = WaveConfig.trail_color,
            };
        }
    };

    /// Decaying peak height per sample column: the trail behind each bar.
    maxes: [N]f32 = @splat(0),

    pub const Style = struct {
        primary: rl.Color,
        secondary: rl.Color,
        trail: rl.Color,

        pub fn init(focus: Highlight, params: Params) Style {
            return .{
                .primary = focus.tint(.wave_bars, hsv(params.color1).into()),
                .secondary = focus.tint(.wave_bars, hsv(params.color2).into()),
                .trail = focus.tint(.wave_bars, hsv(params.trail_color).into()),
            };
        }
    };

    pub fn advance(self: *WaveFormBar, dt_seconds: f32) void {
        self.advanceWith(dt_seconds, Params.fromConfig());
    }

    pub fn advanceWith(self: *WaveFormBar, dt_seconds: f32, params: Params) void {
        const factor = @exp(-@min(dt_seconds, 0.1) / @max(params.trail_decay, 0.01));
        for (&self.maxes) |*value| value.* = @max(params.base_h, value.* * factor);
    }

    pub fn render(self: *WaveFormBar, frame: Frame) void {
        self.renderWith(frame, Params.fromConfig());
    }

    pub fn renderWith(self: *WaveFormBar, frame: Frame, params: Params) void {
        const count = @min(frame.samples.len, self.maxes.len);
        if (count == 0) return;
        const style = Style.init(frame.focus, params);
        const spacing = frame.viewport.width() / ffi(f32, count);
        const base = params.base_h;
        const floor = frame.floor();
        for (frame.samples[0..count], self.maxes[0..count], 0..) |value, *max, i| {
            const px = ffi(f32, i) * spacing;
            const y = std.math.clamp(@abs(value) * params.amplitude, 0, 350);
            max.* = @max(y + base, max.*);
            rl.DrawRectangleRec(.{
                .x = px,
                .y = floor - max.*,
                .width = spacing,
                .height = max.*,
            }, style.trail);
            rl.DrawRectangleGradientEx(.{
                .x = px,
                .y = floor - y - base,
                .width = spacing,
                .height = y + base,
            }, style.primary, style.secondary, style.secondary, style.primary);
        }
    }
};
