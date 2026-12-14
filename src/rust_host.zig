//! Native services for the Cargo executable. No process entry point here.
const std = @import("std");
const App = @import("App.zig");
const Presets = @import("editor/Presets.zig");
const preferences = @import("core/preferences.zig");
const Launch = extern struct {
    desktop_pet: bool,
    list: bool,
    capture: i32,
    device: i32,
    file: ?[*]const u8,
    file_len: usize,
    scene: ?[*]const u8,
    scene_len: usize,
};

export fn zs_open(opts: *const Launch, path: [*]const u8, len: usize) ?*App {
    const app = std.heap.page_allocator.create(App) catch return null;
    const config = if (len == 0) null else path[0..len];
    @import("editor/State.zig").initDefaults();
    preferences.load(config);
    Presets.init(config);
    app.* = App.create(.{
        .desktop_pet = opts.desktop_pet,
        .list_audio_devices = opts.list,
        .capture_device = opts.device,
        .capture_mode = switch (opts.capture) {
            0 => .input,
            1 => .system,
            else => null,
        },
        .file = if (opts.file) |p| p[0..opts.file_len] else null,
        .scene_path = if (opts.scene) |p| p[0..opts.scene_len] else null,
    });
    app.preferences_path = config;
    return app;
}

export fn zs_host() *const @import("rust.zig").Host {
    return &App.host;
}

export fn zs_close(app: *App) void {
    app.destroy();
    Presets.deinit();
    std.heap.page_allocator.destroy(app);
}
