const std = @import("std");
const rl = @import("raylib");
const Color = rl.Color;

pub fn hsv(v: rl.Vector3) Color {
    return fromHSV(v.x, v.y, v.z);
}

fn channel(offset: f32, hue: f32, saturation: f32, value: f32) u8 {
    const k = @mod(offset + hue, 6);
    const weight = std.math.clamp(@min(k, 4 - k), 0, 1);
    return @intFromFloat((value - value * saturation * weight) * 255);
}

fn fromHSV(raw_hue: f32, raw_saturation: f32, raw_value: f32) Color {
    const hue = if (std.math.isFinite(raw_hue)) raw_hue / 60 else 0;
    const saturation = if (std.math.isFinite(raw_saturation)) std.math.clamp(raw_saturation, 0, 1) else 0;
    const value = if (std.math.isFinite(raw_value)) std.math.clamp(raw_value, 0, 1) else 0;
    return .{
        .r = channel(5, hue, saturation, value),
        .g = channel(3, hue, saturation, value),
        .b = channel(1, hue, saturation, value),
        .a = 255,
    };
}

test "fromHSV conversion" {
    // Red (hue = 0, saturation = 1, value = 1)
    try std.testing.expectEqualDeep(Color{ .r = 255, .g = 0, .b = 0, .a = 255 }, fromHSV(0.0, 1.0, 1.0));
    // Green (hue = 120, saturation = 1, value = 1)
    try std.testing.expectEqualDeep(Color{ .r = 0, .g = 255, .b = 0, .a = 255 }, fromHSV(120.0, 1.0, 1.0));
    // Blue (hue = 240, saturation = 1, value = 1)
    try std.testing.expectEqualDeep(Color{ .r = 0, .g = 0, .b = 255, .a = 255 }, fromHSV(240.0, 1.0, 1.0));
    // White (hue = any, saturation = 0, value = 1)
    try std.testing.expectEqualDeep(Color{ .r = 255, .g = 255, .b = 255, .a = 255 }, fromHSV(0.0, 0.0, 1.0));
    // Black (hue = any, saturation = any, value = 0)
    try std.testing.expectEqualDeep(Color{ .r = 0, .g = 0, .b = 0, .a = 255 }, fromHSV(180.0, 0.5, 0.0));
    // Gray (hue = any, saturation = 0, value = 0.5)
    try std.testing.expectEqualDeep(Color{ .r = 127, .g = 127, .b = 127, .a = 255 }, fromHSV(300.0, 0.0, 0.5));
    // Intermediate color (hue = 60, saturation = 1, value = 0.5)
    try std.testing.expectEqualDeep(Color{ .r = 127, .g = 127, .b = 0, .a = 255 }, fromHSV(60.0, 1.0, 0.5));
    // Hue wrapping around (hue = 360, saturation = 1, value = 1)
    try std.testing.expectEqualDeep(Color{ .r = 255, .g = 0, .b = 0, .a = 255 }, fromHSV(360.0, 1.0, 1.0));
}

test "fromHSV clamps out-of-range and non-finite inputs safely" {
    try std.testing.expectEqualDeep(Color{ .r = 255, .g = 0, .b = 0, .a = 255 }, fromHSV(0.0, 2.5, 1.8));
    try std.testing.expectEqualDeep(Color{ .r = 0, .g = 0, .b = 0, .a = 255 }, fromHSV(120.0, -1.0, -0.5));
    try std.testing.expectEqualDeep(Color{ .r = 255, .g = 255, .b = 255, .a = 255 }, fromHSV(std.math.nan(f32), -0.2, 1.0));
    try std.testing.expectEqualDeep(Color{ .r = 0, .g = 0, .b = 0, .a = 255 }, fromHSV(std.math.inf(f32), std.math.nan(f32), std.math.nan(f32)));
}

test "HSV vectors wrap hue without changing saturation or brightness" {
    const wrapped = hsv(.{ .x = 300, .y = 0.5, .z = 0.8 });
    try std.testing.expectEqualDeep(wrapped, hsv(.{ .x = -60, .y = 0.5, .z = 0.8 }));
    try std.testing.expectEqualDeep(Color{ .r = 204, .g = 102, .b = 204, .a = 255 }, wrapped);
}

test "HSV conversion matches raylib across the color wheel" {
    for (0..36) |x| {
        for (0..10) |y| {
            for (0..10) |z| {
                const h: f32 = @floatFromInt(x * 10);
                const s: f32 = @floatFromInt(y);
                const v: f32 = @floatFromInt(z);
                const raylib_hsv = rl.ColorFromHSV(h, s / 10, v / 10);
                const color = fromHSV(h, s / 10, v / 10);
                try std.testing.expectEqualDeep(raylib_hsv, color);
            }
        }
    }
}
