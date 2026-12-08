const std = @import("std");
const gui = @import("../gui.zig");

const ScriptScene = @import("../scripting/Scene.zig");
const AudioSession = @import("../audio/Session.zig");
const processor = @import("../audio/processor.zig");
const pet = @import("desktop_pet.zig");
pub const rl = @import("../raylib.zig");
pub const Config = @import("config.zig");
pub const debug = @import("debug.zig");
const Highlight = @import("../graphics/Highlight.zig");
const Modulation = @import("../modular/Modulation.zig");
const Tilt = @import("../graphics/visualizers/halo.zig").Tilt;

pub const State = struct {
    rotation_offset: f32 = 0,
    halo_tilt: Tilt = .{},
    /// A left press on the scene keeps turning the halo until release.
    halo_drag: bool = false,
    camera: rl.Camera3D = .{
        .position = Config.Camera.initial_position,
        .target = Config.Camera.initial_target,
        .up = .{ .x = 0, .y = 1, .z = 0 },
        .fovy = Config.Camera.fov,
        .projection = rl.CAMERA_PERSPECTIVE,
    },
};

/// Wheel zoom keeps the camera in front of its target. Reaching the target
/// collapses the view direction and passing it flips the scene.
const min_camera_distance: f32 = 2;
const max_camera_distance: f32 = 60;
fn zoom(camera: *rl.Camera3D, amount: f32) void {
    camera.position.z = std.math.clamp(camera.position.z + amount, camera.target.z + min_camera_distance, camera.target.z + max_camera_distance);
}

/// A press while editing a value is typing, not a shortcut. Release always ends the hold.
fn smoothingHold(held: *bool, pressed: bool, released: bool, editing: bool) void {
    if (pressed and !editing) held.* = true else if (released) held.* = false;
}

fn routeDropPath(path: []const u8, audio_out: [][]const u8, audio_count: *usize) bool {
    if (std.ascii.endsWithIgnoreCase(path, ".lua")) return true;
    if (audio_count.* < audio_out.len) {
        audio_out[audio_count.*] = path;
        audio_count.* += 1;
    }
    return false;
}

pub fn processDrops(audio: *AudioSession, script: *ScriptScene, accept: bool) void {
    if (!rl.IsFileDropped()) return;
    const files = rl.LoadDroppedFiles();
    defer rl.UnloadDroppedFiles(files);
    if (!accept) return;
    // Retain one extra slot so Session can report when a drop exceeds queue capacity.
    var audio_paths: [AudioSession.max_queue_tracks + 1][]const u8 = undefined;
    var audio_count: usize = 0;
    for (0..files.count) |i| {
        const path = std.mem.span(files.paths[i]);
        if (routeDropPath(path, &audio_paths, &audio_count)) {
            script.loadFile(path);
            gui.openLuaInspector();
        }
    }
    if (audio_count > 0) audio.playFiles(audio_paths[0..audio_count]);
}

pub fn process(state: *State, audio: *AudioSession, script: *ScriptScene) void {
    const ctx = @import("tracy").traceNamed(@src(), "input_processing");
    defer ctx.end();
    if (!pet.compact()) gui.editorShortcuts(script);
    const ui = @import("../gui/theme.zig");
    ui.typing = gui.editingValue();
    if (!gui.editingValue() and !pet.compact()) {
        const command = ui.commandDown();
        const shift = ui.shiftDown();
        if (rl.isKeyPressed(.ESCAPE)) {
            if (Modulation.patch_ui.armed_channel != null) {
                Modulation.patch_ui.armed_channel = null;
            } else {
                _ = gui.Network.handleEscape();
            }
        }
        if (!command and rl.isKeyPressed(.C)) state.camera.projection = switch (state.camera.projection) {
            rl.CAMERA_PERSPECTIVE => rl.CAMERA_ORTHOGRAPHIC,
            rl.CAMERA_ORTHOGRAPHIC => rl.CAMERA_PERSPECTIVE,
            else => unreachable,
        };

        if (rl.rl.IsKeyPressed(rl.rl.KEY_F5) or (command and rl.isKeyPressed(.R))) {
            if (script.canReload()) script.reload();
        }

        if (!command and rl.isKeyPressed(.M)) audio.toggleCapture();

        // Shortcuts 1-4 toggle side drawers; H or plain 0 hides/shows the panel.
        if (!command) {
            if (rl.isKeyPressed(.ONE)) {
                gui.toggleTab(.layers);
            } else if (rl.isKeyPressed(.TWO)) {
                gui.toggleTab(.looks);
            } else if (rl.isKeyPressed(.THREE)) {
                gui.toggleTab(.audio);
            } else if (rl.isKeyPressed(.FOUR)) {
                gui.toggleTab(.settings);
            } else if (rl.isKeyPressed(.H) or rl.isKeyPressed(.ZERO)) {
                gui.togglePanel();
            }
        }

        if (!command and rl.isKeyPressed(.N)) gui.Network.toggle();
        if (!command and rl.isKeyPressed(.I) and gui.Network.open) gui.Network.toggleInspector();
        if (!command and !shift and rl.isKeyPressed(.F) and !gui.Network.open) {
            rl.ToggleBorderlessWindowed();
        }
        if ((!command and rl.isKeyPressed(.P)) or (rl.isKeyPressed(.SPACE) and !shift and !ui.keyboardActive())) audio.togglePlayback();
        if (rl.isKeyPressed(.LEFT_BRACKET)) audio.previousTrack();
        if (rl.isKeyPressed(.RIGHT_BRACKET)) audio.nextTrack();
        if (!command and rl.isKeyPressed(.R)) audio.cycleRepeat();
        if (!command and rl.isKeyPressed(.L)) {
            if (shift) audio.clearLoop() else audio.stepLoop();
        }
        if (!ui.keyboardActive() and !gui.Network.pointerOver(gui.sceneBounds())) {
            if (rl.isKeyDown(.LEFT)) state.rotation_offset -= 100 * rl.GetFrameTime();
            if (rl.isKeyDown(.RIGHT)) state.rotation_offset += 100 * rl.GetFrameTime();
        }
        if (command and rl.rl.IsKeyPressed(rl.rl.KEY_O)) gui.openAudio(audio);
        debug.frame();
    }

    const shift_held = ui.shiftDown();
    smoothingHold(&processor.smoothing_held, rl.isKeyPressed(.SPACE) and shift_held, rl.isKeyReleased(.SPACE) or !shift_held, gui.editingValue() or pet.compact());

    if (pet.compact()) return;
    // Turn only after the press frame, so the halo starts from where it was grabbed.
    const left_down = rl.IsMouseButtonDown(rl.MOUSE_BUTTON_LEFT);
    if (state.halo_drag and left_down) {
        const delta = rl.GetMouseDelta();
        state.halo_tilt.drag(delta.x, delta.y);
    }
    if (ui.primaryPressed()) state.halo_drag = !gui.pointerOverUi() and script.usesBuiltin() and Highlight.Element.halo.visible();
    if (!left_down) state.halo_drag = false;
    const wheelMove = rl.GetMouseWheelMoveV();
    if (@abs(wheelMove.x) > @abs(wheelMove.y)) {
        gui.onSwipe(.horizontal, wheelMove.x);
        if (!gui.pointerOverUi()) state.rotation_offset += wheelMove.x;
    } else {
        gui.onSwipe(.vertical, wheelMove.y);
        if (!gui.pointerOverUi()) zoom(&state.camera, wheelMove.y);
    }
}

test "space smoothing ignores editing and never writes the saved setting" {
    const original = Config.Audio.wave_blend;
    defer Config.Audio.wave_blend = original;
    Config.Audio.wave_blend = 0.4;
    var held = false;
    smoothingHold(&held, true, false, true);
    try std.testing.expect(!held);
    smoothingHold(&held, true, false, false);
    try std.testing.expect(held);
    // Editing may start mid-hold; release still ends it.
    smoothingHold(&held, false, true, true);
    try std.testing.expect(!held);
    // The user's setting is untouched throughout, so preferences save it as-is.
    try std.testing.expectEqual(@as(f32, 0.4), Config.Audio.wave_blend);
}

test "wheel zoom never reaches or passes the camera target" {
    var state: State = .{};
    for (0..100) |_| zoom(&state.camera, -1);
    try std.testing.expectEqual(state.camera.target.z + min_camera_distance, state.camera.position.z);
    for (0..100) |_| zoom(&state.camera, 1);
    try std.testing.expectEqual(state.camera.target.z + max_camera_distance, state.camera.position.z);
    // The default position is inside the range, so a fresh camera is unchanged.
    const fresh: State = .{};
    try std.testing.expect(fresh.camera.position.z > fresh.camera.target.z + min_camera_distance);
    try std.testing.expect(fresh.camera.position.z < fresh.camera.target.z + max_camera_distance);
}

test "dropped audio routing preserves order, separates Lua scripts, and respects capacity" {
    var out: [3][]const u8 = undefined;
    var count: usize = 0;
    var lua_count: usize = 0;
    for ([_][]const u8{ "one.wav", "scene.LUA", "two.mp3", "three.ogg", "four.wav" }) |path| {
        if (routeDropPath(path, &out, &count)) lua_count += 1;
    }
    try std.testing.expectEqual(@as(usize, 1), lua_count);
    try std.testing.expectEqual(@as(usize, 3), count);
    try std.testing.expectEqualStrings("one.wav", out[0]);
    try std.testing.expectEqualStrings("two.mp3", out[1]);
    try std.testing.expectEqualStrings("three.ogg", out[2]);
}
