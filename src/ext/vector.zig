const std = @import("std");
const math = std.math;

fn feql(x: f32, y: f32) bool {
    return x == y or (math.isFinite(x) and math.isFinite(y) and
        @abs(x - y) <= 0.000001 * @max(1, @abs(x), @abs(y)));
}

pub const Vector3 = extern struct {
    x: f32 = 0,
    y: f32 = 0,
    z: f32 = 0,

    pub fn equals(p: Vector3, q: Vector3) bool {
        return feql(p.x, q.x) and feql(p.y, q.y) and feql(p.z, q.z);
    }
};

test "vector equality compares components with a relative tolerance" {
    try std.testing.expect(Vector3.equals(.{ .x = 1 }, .{ .x = 1.0000001 }));
    try std.testing.expect(!Vector3.equals(.{ .x = 1 }, .{ .x = 2 }));
    try std.testing.expect(!Vector3.equals(.{ .z = 1 }, .{ .z = 2 }));
    try std.testing.expect(!feql(math.nan(f32), math.nan(f32)));
}
