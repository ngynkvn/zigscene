const std = @import("std");
const rl = @import("raylib");
const c = @import("settings.zig").c;
const Viewport = @import("../graphics/Viewport.zig");
fn vec2(v: []const f32) rl.Vector2 {
    return .{ .x = v[0], .y = v[1] };
}
fn vec3(v: []const f32) rl.Vector3 {
    return .{ .x = v[0], .y = v[1], .z = v[2] };
}
fn rect(v: []const f32) rl.Rectangle {
    return .{ .x = v[0], .y = v[1], .width = v[2], .height = v[3] };
}

fn is3D(kind: c_int) bool {
    return kind == c.ZS_LINE3D or kind == c.ZS_SPHERE or kind == c.ZS_CUBE;
}

const RaylibSink = struct {
    viewport: Viewport,

    fn begin3D(self: RaylibSink, camera: rl.Camera3D) void {
        self.viewport.begin3D(camera);
    }
    fn end3D(self: RaylibSink) void {
        self.viewport.end3D();
    }
    fn command(_: RaylibSink, item: *const c.ZsCommand) void {
        const v = &item.values;
        const color: rl.Color = .{ .r = item.color[0], .g = item.color[1], .b = item.color[2], .a = item.color[3] };
        switch (item.kind) {
            c.ZS_CLEAR => {
                var clear = color;
                inline for (.{ "r", "g", "b" }) |channel| {
                    @field(clear, channel) = @intCast((@as(u16, @field(color, channel)) * color.a + 127) / 255);
                }
                rl.rlDrawRenderBatchActive();
                rl.ClearBackground(clear);
            },
            c.ZS_LINE => rl.DrawLineEx(vec2(v), vec2(v[2..]), v[4], color),
            c.ZS_CIRCLE => rl.DrawCircleV(vec2(v), v[2], color),
            c.ZS_RING => rl.DrawRing(vec2(v), v[2], v[3], 0, 360, 64, color),
            c.ZS_ARC => rl.DrawRing(vec2(v), v[2], v[3], v[4], v[5], 64, color),
            c.ZS_RECT => rl.DrawRectangleRec(rect(v), color),
            c.ZS_RECT_LINES => rl.DrawRectangleLinesEx(rect(v), v[4], color),
            c.ZS_TRIANGLE => rl.DrawTriangle(vec2(v), vec2(v[2..]), vec2(v[4..]), color),
            c.ZS_TEXT => rl.DrawText(@ptrCast(&item.text), @intFromFloat(v[0]), @intFromFloat(v[1]), @intFromFloat(v[2]), color),
            c.ZS_LINE3D => rl.DrawLine3D(vec3(v), vec3(v[3..]), color),
            c.ZS_SPHERE => if (v[10] != 0) rl.DrawSphereWires(vec3(v), v[3], 12, 16, color) else rl.DrawSphereEx(vec3(v), v[3], 12, 16, color),
            c.ZS_CUBE => if (v[10] != 0) rl.DrawCubeWires(vec3(v), v[3], v[4], v[5], color) else rl.DrawCube(vec3(v), v[3], v[4], v[5], color),
            else => unreachable,
        }
    }
};

/// Consecutive 3D draws share one BeginMode3D/EndMode3D pair so 3D scenes do
/// not flush the render batch or reset projection matrices per primitive.
fn dispatch(commands: []const c.ZsCommand, default_camera: rl.Camera3D, sink: anytype) void {
    var camera = default_camera;
    var in_3d = false;
    defer if (in_3d) sink.end3D();
    for (commands) |*item| {
        if (item.kind == c.ZS_CAMERA) {
            if (in_3d) {
                sink.end3D();
                in_3d = false;
            }
            const v = &item.values;
            camera = .{ .position = vec3(v), .target = vec3(v[3..]), .up = vec3(v[6..]), .fovy = v[9], .projection = rl.CAMERA_PERSPECTIVE };
            continue;
        }
        const need_3d = is3D(item.kind);
        if (need_3d and !in_3d) {
            sink.begin3D(camera);
            in_3d = true;
        } else if (!need_3d and in_3d) {
            sink.end3D();
            in_3d = false;
        }
        sink.command(item);
    }
}

/// Only validated commands reach raylib; scripts cannot unbalance render state.
pub fn draw(commands: []const c.ZsCommand, default_camera: rl.Camera3D, viewport: Viewport) void {
    dispatch(commands, default_camera, RaylibSink{ .viewport = viewport });
}

test "consecutive 3D commands batch into one 3D pass and split on 2D or camera changes" {
    const Recorder = struct {
        begins: usize = 0,
        ends: usize = 0,
        draws: usize = 0,
        active: bool = false,
        last_fov: f32 = 0,

        fn begin3D(self: *@This(), camera: rl.Camera3D) void {
            std.debug.assert(!self.active);
            self.active = true;
            self.begins += 1;
            self.last_fov = camera.fovy;
        }
        fn end3D(self: *@This()) void {
            std.debug.assert(self.active);
            self.active = false;
            self.ends += 1;
        }
        fn command(self: *@This(), item: *const c.ZsCommand) void {
            std.debug.assert(is3D(item.kind) == self.active);
            self.draws += 1;
        }
    };
    const zero: c.ZsCommand = std.mem.zeroes(c.ZsCommand);
    var cam = zero;
    cam.kind = c.ZS_CAMERA;
    cam.values[9] = 60;
    var sphere = zero;
    sphere.kind = c.ZS_SPHERE;
    var cube = zero;
    cube.kind = c.ZS_CUBE;
    var line3d = zero;
    line3d.kind = c.ZS_LINE3D;
    var circle = zero;
    circle.kind = c.ZS_CIRCLE;

    const commands = [_]c.ZsCommand{
        sphere, cube, line3d, sphere, // 1st 3D batch (default camera)
        cam,
        cube, line3d, // 2nd 3D batch (fov 60)
        circle, // 2D interrupts 3D
        sphere, // 3rd 3D batch (closed by defer)
    };
    var recorder: Recorder = .{};
    dispatch(&commands, .{ .fovy = 45, .projection = rl.CAMERA_PERSPECTIVE }, &recorder);
    try std.testing.expect(!recorder.active);
    try std.testing.expectEqual(@as(usize, 3), recorder.begins);
    try std.testing.expectEqual(@as(usize, 3), recorder.ends);
    try std.testing.expectEqual(@as(usize, 8), recorder.draws);
    try std.testing.expectEqual(@as(f32, 60), recorder.last_fov);
}
