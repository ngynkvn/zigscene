const Frame = @import("../Frame.zig");
const std = @import("std");

const hsv = @import("../../ext/color.zig").Color.hsv.vec3;
const cnv = @import("../../ext/convert.zig");
const ffi = cnv.ffi;
const rl = @import("../../raylib.zig");

comptime {
    @setFloatMode(.optimized);
}

pub const Bubble = struct {
    const Config = @import("../../core/config.zig").Visualizer.Bubble;
    const Vector3 = @import("../../ext/vector.zig").Vector3;

    pub const Params = struct {
        ring_radius: f32 = 3.25,
        sphere_radius: f32 = 3,
        height_ring: f32 = 0.1,
        effect: f32 = 0.5,
        color_scale: f32 = 45,
        bubble_color_scale: f32 = 40,
        color1: Vector3 = .{ .x = 195, .y = 0.5, .z = 1 },
        color2: Vector3 = .{ .x = 117, .y = 1, .z = 1 },

        pub fn fromConfig() Params {
            return .{
                .ring_radius = Config.ring_radius,
                .sphere_radius = Config.sphere_radius,
                .height_ring = Config.height_ring,
                .effect = Config.effect,
                .color_scale = Config.color_scale,
                .bubble_color_scale = Config.bubble_color_scale,
                .color1 = Config.color1,
                .color2 = Config.color2,
            };
        }
    };

    pub fn render(frame: Frame) void {
        renderWith(frame, Params.fromConfig());
    }

    pub fn renderWith(frame: Frame, params: Params) void {
        const t = frame.time;
        const energy = frame.energy;
        const pulse = frame.pulse;
        const focus = frame.focus;
        const samples = frame.samples;
        var color1 = params.color1;
        const color2 = params.color2;
        const r_ring: f32 = params.ring_radius;
        const r_sphere: f32 = params.sphere_radius;
        const height_ring: f32 = params.height_ring;
        const effect: f32 = params.effect;
        const color_scale: f32 = params.color_scale;
        const bubble_color_scale: f32 = params.bubble_color_scale;
        frame.viewport.begin3D(frame.camera);
        defer frame.viewport.end3D();
        rl.rlRotatef(frame.rotation, 0, 1, 0);
        {
            rl.rlPushMatrix();
            rl.rlRotatef(t * 32, 1, 1, 1);
            color1.x += energy * bubble_color_scale + pulse * 20;
            rl.DrawSphereWires(.{}, r_sphere + energy * effect + pulse * 0.3, 10, 10, focus.tint(.bubble, hsv(color1).into()));
            rl.rlPopMatrix();
        }
        rl.rlPushMatrix();
        rl.rlRotatef(t * 32, 0.1, 0.1, 1);
        const segments = 128;
        const tsteps = std.math.tau / @as(f32, @floatFromInt(segments));
        for (0..segments) |i| {
            const sample = if (samples.len == 0) 0 else samples[i * samples.len / segments];
            const v = std.math.clamp(@abs(sample), 0, 1.5);
            const r = r_ring +
                (effect * energy) +
                (v * effect) + pulse * 0.25;

            const angle_rad = ffi(f32, i) * tsteps;
            const x = @cos(angle_rad) * r;
            const y = @sin(angle_rad) * r;

            rl.rlPushMatrix();
            rl.rlTranslatef(x, y, 0);
            rl.rlRotatef(90 + (angle_rad * 180 / std.math.pi), 0, 0, 1);

            var col = color2;
            col.x += energy * color_scale + v * 30 + pulse * 20;
            rl.DrawCubeWires(.{}, 0.05, height_ring + v * effect + energy * 0.2 + pulse * 0.15, 0.05, focus.tint(.bubble, hsv(col).into()));
            rl.rlPopMatrix();
        }
        rl.rlPopMatrix();
    }
};
