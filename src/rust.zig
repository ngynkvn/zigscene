//! C ABI shared with the Rust real-time engine. No Zig slices or optional
//! pointers cross this boundary. Buffers are borrowed for a single call.
const audio = @import("core/config.zig").Audio;
// The standalone audio tests have no build options or C math library.
pub const enabled = if (@import("builtin").is_test and !@import("builtin").link_libc) false else @import("options").rust;
const N = audio.buffer_size;
comptime {
    if (N != 1024 or audio.channels != 2 or audio.sample_rate != 44100) @compileError("Update the Rust analysis format");
}
pub const Analysis = extern struct {
    beats: extern struct {
        history: [43]f32 = @splat(0),
        cursor: usize = 0,
        len: usize = 0,
        cooldown: usize = 0,
        above: bool = false,
    } = .{},
    previous: f32 = 0,
    idle: f32 = 0,
    rms: f32 = 0,
    peak: f32 = 0,
    clip: f32 = 0,
    bands: [3]f32 = @splat(0),
    beat: bool = false,
};
const Settings = extern struct { dt: f32, gain: f32, blend: f32, held: bool };
pub extern fn zs_analyze(*Analysis, [*]const [N * 2]f32, usize, *[N]f32, *[N / 2]f32, *const Settings) void;
pub const Motion = extern struct { energy: f32, pulse: f32, previous: f32 };
const Response = extern struct { gain: f32, compression: f32, attack: f32, release: f32, decay: f32 };
pub extern fn zs_motion(*Motion, *const Response, f32, f32, bool) void;
pub extern fn zs_halo(*[96]f32, *f32, f32, [*]const f32, usize, f32) void;

const App = @import("App.zig");
pub const Host = extern struct {
    closing: *const fn (*App) callconv(.c) bool,
    begin: *const fn (*App) callconv(.c) f32,
    inputs: *const fn (*App) callconv(.c) void,
    analyze: *const fn (*App, f32) callconv(.c) void,
    window: *const fn (*App, *Window) callconv(.c) void,
    draw: *const fn (*App, f32, *const View) callconv(.c) void,
    finish: *const fn (*App, f32) callconv(.c) void,
};
pub const Window = extern struct {
    width: f32,
    height: f32,
    x: f32,
    y: f32,
    w: f32,
    h: f32,
    scale: f32,
    previous_left: f32,
    scene_only: bool,
};
pub const View = extern struct {
    width: f32,
    height: f32,
    left: f32,
    top: f32,
    right: f32,
    bottom: f32,
    canvas_width: f32,
    canvas_height: f32,
};
pub extern fn zs_run(*App, *const Host) void;
pub extern fn zs_frame(*App, *const Host) void;

pub const Lfo = extern struct { shape: u8, rate: f32, phase: f32 };
pub const Envelope = extern struct { source: u8, gain: f32, attack: f32, release: f32, value: f32 };
pub extern fn zs_lfo(*Lfo, f32, f32) f32;
pub extern fn zs_signals(f32, *const [7]f32, *[2]Lfo, *[2]Envelope, *[11]f32) void;
pub extern fn zs_order(*const [32]u32, usize, *[32]usize) usize;
