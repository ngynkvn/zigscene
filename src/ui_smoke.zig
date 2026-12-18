//! Render the editor at representative window sizes for visual QA.
const std = @import("std");
const rl = @import("raylib");
const App = @import("App.zig");
const config = @import("core/config.zig");
const gui = @import("gui.zig");
const State = @import("editor/State.zig");
const Presets = @import("editor/Presets.zig");
const Looks = @import("editor/Looks.zig");

fn key(app: *App, code: c_int) void {
    rl.PlayAutomationEvent(.{ .type = 1, .params = .{ code, 0, 0, 0 } });
    app.frame();
    rl.PlayAutomationEvent(.{ .type = 2, .params = .{ code, 0, 0, 0 } });
    app.frame();
    rl.PlayAutomationEvent(.{ .type = 1, .params = .{ code, 0, 0, 0 } });
    app.frame();
}

fn click(app: *App, x: f32, y: f32) void {
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(x), @intFromFloat(y), 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 5, .params = .{ 0, 0, 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(x), @intFromFloat(y), 0, 0 } });
    app.frame();
    rl.PlayAutomationEvent(.{ .type = 6, .params = .{ 0, 0, 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(x), @intFromFloat(y), 0, 0 } });
    app.frame();
    rl.PlayAutomationEvent(.{ .type = 5, .params = .{ 0, 0, 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(x), @intFromFloat(y), 0, 0 } });
    app.frame();
}

fn drag(app: *App, from: rl.Vector2, to: rl.Vector2) void {
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(from.x), @intFromFloat(from.y), 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 5, .params = .{ 0, 0, 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(from.x), @intFromFloat(from.y), 0, 0 } });
    app.frame();
    rl.PlayAutomationEvent(.{ .type = 6, .params = .{ 0, 0, 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(from.x), @intFromFloat(from.y), 0, 0 } });
    app.frame();
    for (1..9) |step| {
        const t = @as(f32, @floatFromInt(step)) / 8;
        rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @intFromFloat(from.x + (to.x - from.x) * t), @intFromFloat(from.y + (to.y - from.y) * t), 0, 0 } });
        app.frame();
    }
    rl.PlayAutomationEvent(.{ .type = 5, .params = .{ 0, 0, 0, 0 } });
    app.frame();
}

// The last pointer move and release arrive together. Use the real paused
// eight-second test track so the playback clock cannot mask a stale position.
fn checkScrub(app: *App, from_x: i32, to_x: i32, y: i32, interrupt: bool) !void {
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ from_x, y, 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 6, .params = .{ 0, 0, 0, 0 } });
    app.frame();
    if (!app.audio.isSeeking() or @abs(app.audio.timePlayed() - 2) > 0.02) return error.SeekPreviewFailed;
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ @divExact(from_x + to_x, 2), y, 0, 0 } });
    app.frame();
    if (!app.audio.isSeeking() or @abs(app.audio.timePlayed() - 4) > 0.02) return error.SeekMotionFailed;
    // A failed drop replaces the compact waveform with a notice.
    if (interrupt) app.audio.playFile(".tmp/ui-review/missing-track.wav");
    defer app.audio.notice = null;
    rl.PlayAutomationEvent(.{ .type = 7, .params = .{ to_x, y, 0, 0 } });
    rl.PlayAutomationEvent(.{ .type = 5, .params = .{ 0, 0, 0, 0 } });
    app.frame();
    const expected: f32 = if (interrupt) 4 else 6;
    if (app.audio.isSeeking() or app.audio.isFilePlaying() or @abs(app.audio.timePlayed() - expected) > 0.02) return error.SeekReleaseFailed;
}

fn screenshot(path: [*:0]const u8) !void {
    const pixels = rl.LoadImageFromScreen();
    defer rl.UnloadImage(pixels);
    if (!rl.ExportImage(pixels, path)) return error.ScreenshotFailed;
}

fn checkPerformance(app: *App) !void {
    // Restart the test track so editor QA cannot exhaust it before this check.
    app.audio.playFile(".tmp/ui-review/test-sweep.wav");
    config.Window.opacity = 0.6;
    const width = rl.GetScreenWidth();
    const height = rl.GetScreenHeight();
    gui.onTabChange(.looks);
    app.frame();
    key(app, rl.KEY_PAGE_DOWN);
    key(app, rl.KEY_PAGE_DOWN);
    const orbit_idx = Presets.store.find("Spectral orbit").?;
    const baseline_idx = Presets.store.find("Studio baseline").?;
    try Presets.saveCue(1, orbit_idx);
    app.frame();
    try screenshot(".tmp/ui-review/performance-cues.png");
    try Presets.store.items[baseline_idx].apply(&app.script);
    if (app.script.runtime != null) return error.StartingLookDidNotLoad;
    config.Shader.alpha_factor = 0.4;
    var broken = Presets.store.items[0];
    broken.name_buffer = @splat(0);
    @memcpy(broken.name_buffer[0..11], "Missing Lua");
    const missing = ".tmp/ui-review/missing-cue.lua";
    @memcpy(broken.path_buffer[0..missing.len], missing);
    Presets.store.cues[2] = try Presets.store.put(broken, false);

    key(app, rl.KEY_F11);
    if (!app.performance.active or !app.script.watch_paused or !rl.IsCursorHidden() or app.applied_window_opacity != 1) return error.PresentationDidNotStart;
    if (config.Shader.alpha_factor != 0.4 or config.Window.opacity != 0.6) return error.PresentationChangedPreferences;
    if (app.script.last_frame.width != @as(f32, @floatFromInt(rl.GetScreenWidth())) or
        app.script.last_frame.height != @as(f32, @floatFromInt(rl.GetScreenHeight()))) return error.PresentationViewportClipped;

    key(app, rl.KEY_B);
    if (!app.performance.blackout) return error.BlackoutDidNotStart;
    key(app, rl.KEY_TWO);
    if (app.script.example != .orbit or app.script.runtime == null) return error.CueDidNotLoad;
    const orbit_alpha = config.Shader.alpha_factor;
    const orbit_revision = app.script.revision;
    key(app, rl.KEY_F3);
    if (app.script.revision != orbit_revision or app.script.runtime == null) return error.CueFailureReplacedLook;
    key(app, rl.KEY_P);
    if (!app.audio.isFilePlaying() or !app.performance.blackout) return error.PresentationChangedPlayback;
    const image = rl.LoadImageFromScreen();
    defer rl.UnloadImage(image);
    const pixels = rl.LoadImageColors(image);
    defer rl.UnloadImageColors(pixels);
    for (pixels[0..@intCast(image.width * image.height)]) |pixel| {
        if (pixel.r != 0 or pixel.g != 0 or pixel.b != 0) return error.BlackoutLeakedPixels;
    }
    try screenshot(".tmp/ui-review/performance-blackout.png");

    key(app, rl.KEY_B);
    if (app.performance.blackout) return error.BlackoutDidNotEnd;
    try screenshot(".tmp/ui-review/performance-orbit.png");
    key(app, rl.KEY_ESCAPE);
    if (app.performance.active or app.script.watch_paused or rl.IsCursorHidden()) return error.PresentationDidNotEnd;
    if (rl.WindowShouldClose() or rl.IsWindowState(rl.FLAG_BORDERLESS_WINDOWED_MODE)) return error.EditorWindowDidNotReturn;
    if (rl.GetScreenWidth() != width or rl.GetScreenHeight() != height or app.applied_window_opacity != 0.6 or
        config.Shader.alpha_factor != orbit_alpha) return error.PresentationChangedPreferences;
}

// Exercise the real capture queue, FFT, operator graph and GPU. A full-scale
// tone should put the tallest column near its logarithmic bin coordinate.
fn checkSpectrum(app: *App) !void {
    const graph = &@import("graph/Graph.zig").active;
    const saved = graph.*;
    defer graph.* = saved;
    graph.* = .{};
    const spectrum = graph.addNode(.vis_spectrum, 0, 0).?;
    const output = graph.addNode(.output, 250, 0).?;
    if (!graph.connect(spectrum, output, 0)) return error.SpectrumConnectionFailed;
    const n = config.Audio.buffer_size;
    var pcm: [n * 2]f32 = undefined;
    for ([_]usize{ 4, 32, 200, 0 }) |bin| {
        for (0..n) |i| {
            pcm[2 * i] = @sin(std.math.tau * @as(f32, @floatFromInt(bin * i)) / n);
            pcm[2 * i + 1] = pcm[2 * i];
        }
        @import("audio/processor.zig").submitCapture(&pcm);
        app.frame();
        const tex = app.graph_eval.nodeTexture(output) orelse return error.MissingSpectrum;
        const image = rl.LoadImageFromTexture(tex);
        defer rl.UnloadImage(image);
        const pixels = rl.LoadImageColors(image);
        defer rl.UnloadImageColors(pixels);
        const width: usize = @intCast(image.width);
        // RenderTexture rows read back bottom first. Silence leaves only
        // the tip baseline within the lowest eleven rows.
        var peak: usize = 0;
        for (pixels[0..@intCast(image.width * image.height)], 0..) |pixel, index| {
            if (pixel.a > 0) peak = index;
        }
        if (bin == 0) {
            if (peak / width > 12) return error.StaleSpectrum;
            continue;
        }
        const expected = @log(@as(f32, @floatFromInt(bin))) / @log(@as(f32, n / 2 - 1));
        const actual = @as(f32, @floatFromInt(peak % width)) / @as(f32, @floatFromInt(width));
        if (peak / width < 70 or @abs(expected - actual) > 0.03) return error.IncorrectSpectrumPeak;
    }
}

fn reviewCaptureMeter(app: *App) !void {
    // Feed the capture queue directly so QA never opens the microphone.
    const capture = @import("audio/capture.zig");
    const processor = @import("audio/processor.zig");
    app.audio.togglePlayback();
    capture.active = true;
    defer capture.active = false;
    processor.selectSource(.capture);
    defer processor.selectSource(.none);
    try checkSpectrum(app);
    const sample_count = config.Audio.buffer_size * config.Audio.channels;
    const signal: [sample_count]f32 = @splat(0.25);
    for (0..4) |_| {
        processor.submitCapture(&signal);
        app.frame();
    }
    try screenshot(".tmp/ui-review/capture-meter.png");
    const full_scale: [sample_count]f32 = @splat(-1);
    rl.SetWindowSize(640, 480);
    for (0..4) |_| {
        processor.submitCapture(&full_scale);
        app.frame();
    }
    try screenshot(".tmp/ui-review/capture-meter-clipping.png");
}

// Generate audio only for this QA executable; the application bundles no audio.
fn writeTestTrack(path: [*:0]const u8) !void {
    const sample_rate = 22050;
    const samples = try std.heap.page_allocator.alloc(i16, sample_rate * 8);
    defer std.heap.page_allocator.free(samples);
    for (samples, 0..) |*sample, i| {
        const t = @as(f64, @floatFromInt(i)) / sample_rate;
        const envelope = @exp(-5 * @mod(t, 0.5));
        sample.* = @intFromFloat(6000 * envelope * @sin(2 * std.math.pi * (110 * t + 40 * t * t)));
    }
    const wave: rl.Wave = .{ .frameCount = @intCast(samples.len), .sampleRate = sample_rate, .sampleSize = 16, .channels = 1, .data = samples.ptr };
    if (!rl.ExportWave(wave, path)) return error.TestTrackFailed;
}

// Exercise the editor font and raylib's actual glyph widths.
fn checkFittedLabels() !void {
    const ui = @import("gui/theme.zig");
    var buf: [256]u8 = undefined;
    const name = "Café 🎧 session.flac";
    for ([_][:0]const u8{ "", "...", "Caf...", "Café...", "Café 🎧...", name }) |expected| {
        const result = ui.fitted(name, 12, ui.textWidth(expected, 12), &buf);
        if (!std.mem.eql(u8, result, expected)) return error.LabelFitFailed;
    }
    // The buffer limit falls inside the last character of the prefix.
    const prefix: [251]u8 = @splat('W');
    const result = ui.fitted(prefix ++ "é" ++ "WWWWWWWWWW", 12, ui.textWidth(prefix ++ "é...", 12), &buf);
    if (!std.mem.eql(u8, result, prefix ++ "...")) return error.LabelBoundaryFailed;
}

pub fn main() !void {
    State.initDefaults();
    config.Window.fps_limit = 60;
    if (config.Window.always_on_top) return error.TopmostDefaultFailed;
    config.Shader.alpha_factor = 0.3; // Simulate a saved translucent background.
    config.Audio.volume = 0;
    var app = App.create(.{});
    defer app.destroy();
    try checkFittedLabels();
    if (config.Shader.alpha_factor != 1 or rl.IsWindowState(rl.FLAG_WINDOW_TOPMOST)) return error.StartupPresentationFailed;
    const io = std.Io.Threaded.global_single_threaded.io();
    try std.Io.Dir.cwd().createDirPath(io, ".tmp/ui-review");
    for (0..30) |_| app.frame();
    if (!gui.Network.open or !gui.Network.isSplit()) return error.NetworkDefaultFailed;
    try screenshot(".tmp/ui-review/welcome-network.png");
    if (app.audio.hasFile() or app.audio.isFilePlaying()) return error.UnexpectedStartupAudio;
    try writeTestTrack(".tmp/ui-review/test-sweep.wav");
    app.audio.playFile(".tmp/ui-review/test-sweep.wav");
    for (0..120) |_| {
        app.frame();
        if (app.audio.waveform().len > 0) break;
    }
    if (!app.audio.hasFile() or !app.audio.isFilePlaying() or app.audio.waveform().len == 0) return error.FilePlaybackFailed;
    key(&app, rl.KEY_SPACE);
    if (app.audio.isFilePlaying()) return error.PlaybackShortcutFailed;
    rl.SetWindowSize(640, 480);
    app.frame();
    try checkScrub(&app, 165, 475, @intFromFloat(gui.dockBounds().y + 58), false);
    try checkScrub(&app, 165, 475, @intFromFloat(gui.dockBounds().y + 58), true);
    rl.SetWindowSize(1024, 768);
    app.frame();
    try checkScrub(&app, 250, 622, @intFromFloat(gui.dockBounds().y + 71), false);
    rl.SetWindowSize(1280, 800);
    app.frame();
    key(&app, rl.KEY_SPACE);
    if (!app.audio.isFilePlaying()) return error.PlaybackShortcutFailed;
    // Exercise click-to-drag panning, operator add, and node inspector in the default Split Network workspace.
    drag(&app, .{ .x = 900, .y = 560 }, .{ .x = 800, .y = 500 });
    try screenshot(".tmp/ui-review/network-split.png");
    // Toggle Network off to verify full-scene editing, tab navigation, and keyboard focus.
    key(&app, rl.KEY_N);
    if (gui.Network.open) return error.NetworkDidNotClose;
    rl.SetWindowSize(1024, 768);
    app.frame();
    // Scroll past the clipped queue rows and select the last visible track.
    const paths: [@import("audio/Session.zig").max_queue_tracks][]const u8 = @splat(".tmp/ui-review/test-sweep.wav");
    app.audio.playFiles(&paths);
    gui.onTabChange(.audio);
    app.frame();
    gui.workspace.scroll = gui.workspace.audio_content_height;
    app.frame();
    click(&app, 120, gui.dockBounds().y - 64);
    if (app.audio.queueIndex() != paths.len - 1 or !app.audio.isFilePlaying()) return error.QueueSelectionFailed;
    gui.workspace.scroll = 0;
    app.audio.playFile(paths[0]);
    gui.onTabChange(.looks);
    app.frame();
    click(&app, 160, 222); // Pulse starter card.
    if (!config.Scene.wave_lines or config.Scene.halo) return error.StarterLookFailed;
    State.history.undo(&app.script);
    if (!config.Scene.halo or config.Scene.wave_lines) return error.LookUndoFailed;
    click(&app, 700, 150); // Canvas clears keyboard focus.
    key(&app, rl.KEY_TAB);
    if (!@import("gui/theme.zig").keyboardActive()) return error.KeyboardFocusFailed;
    key(&app, rl.KEY_SPACE); // Activates the focused control, without pausing audio.
    if (!app.audio.isFilePlaying()) return error.KeyboardFocusFailed;
    try Looks.preset(.calm).apply(&app.script);
    @import("gui/StudioPanel.zig").resetWorkspace();
    click(&app, 700, 150);
    _ = try Presets.store.put(try Presets.Preset.capture(&app.script, "Studio baseline"), false);
    app.script.loadExample(.orbit);
    _ = try Presets.store.put(try Presets.Preset.capture(&app.script, "Spectral orbit"), false);
    app.script.unload();
    const sizes = .{ .{ 1024, 768, 100 }, .{ 640, 480, 100 }, .{ 1024, 768, 150 } };
    inline for (sizes) |size| {
        rl.SetWindowSize(size[0], size[1]);
        config.Interface.scale_percent = size[2];
        for ([_]gui.Tab{ .layers, .looks, .audio, .settings }) |tab| {
            gui.onTabChange(tab);
            for (0..4) |_| app.frame();
            var path: [256]u8 = undefined;
            const filename = try std.mem.printSentinel(&path, ".tmp/ui-review/{s}-{d}-{d}.png", .{ @tagName(tab), size[0], size[2] }, 0);
            try screenshot(filename.ptr);
        }
        inline for (.{ Looks.Kind.pulse, Looks.Kind.sculpture }) |kind| {
            try Looks.preset(kind).apply(&app.script);
            gui.onTabChange(.looks);
            for (0..8) |_| app.frame();
            var path: [256]u8 = undefined;
            const filename = try std.mem.printSentinel(&path, ".tmp/ui-review/{s}-{d}-{d}.png", .{ @tagName(kind), size[0], size[2] }, 0);
            try screenshot(filename.ptr);
        }
        app.script.loadExample(.sculpture);
        gui.openLuaInspector();
        for (0..8) |_| app.frame();
        var path: [256]u8 = undefined;
        const filename = try std.mem.printSentinel(&path, ".tmp/ui-review/lua-{d}-{d}.png", .{ size[0], size[2] }, 0);
        try screenshot(filename.ptr);
        try Looks.preset(.calm).apply(&app.script);
    }
    rl.SetWindowSize(1024, 768);
    config.Interface.scale_percent = 100;
    gui.onTabChange(.layers);
    for (0..4) |_| app.frame();
    if (app.input.halo_tilt.w != 1) return error.HaloTiltFailed; // Canvas clicks alone must not turn it.
    drag(&app, .{ .x = 640, .y = 420 }, .{ .x = 720, .y = 340 });
    if (app.input.halo_tilt.w > 0.95 or app.input.halo_drag) return error.HaloTiltFailed;
    try screenshot(".tmp/ui-review/halo-tilt.png");
    click(&app, 970, 63); // Fit scene.
    app.frame();
    if (app.input.halo_tilt.w != 1) return error.HaloTiltFailed;
    gui.onTabChange(.none);
    const graph = &@import("graph/Graph.zig").active;
    const old_graph = graph.*;
    graph.* = @import("graph/Graph.zig").Graph.starterPatch(.kaleido_ink);
    app.audio.playFile(".tmp/ui-review/test-sweep.wav");
    for (0..45) |_| app.frame();
    try screenshot(".tmp/ui-review/kaleido-ink.png");
    key(&app, rl.KEY_N);
    if (!gui.Network.open) return error.NetworkDidNotOpen;
    gui.Network.setSplit(true);
    for (0..8) |_| app.frame();
    try screenshot(".tmp/ui-review/network.png");
    const net_left = @round(gui.sceneBounds().width * 0.36);
    const before_fx = graph.*;
    click(&app, net_left + 88, 57);
    if (!gui.Network.palette) return error.EffectMenuDidNotOpen;
    key(&app, rl.KEY_DOWN);
    key(&app, rl.KEY_ENTER);
    const output = graph.nodes[graph.outputNodeIndex().?].id;
    const glow = graph.inputSource(output, 0) orelse return error.EffectNotConnected;
    if (graph.nodePtr(glow).?.kind != .fx_glow or graph.inputSource(glow, 0) != before_fx.inputSource(output, 0)) return error.EffectNotInserted;
    State.history.undo(&app.script);
    if (!graph.eql(&before_fx)) return error.EffectUndoFailed;
    app.frame();
    click(&app, net_left + 30, 57); // + Add in Split Network toolbar.
    if (!gui.Network.palette) return error.OperatorPaletteDidNotOpen;
    const before = graph.node_count;
    key(&app, rl.KEY_ENTER);
    if (graph.node_count != before + 1) return error.OperatorNotAdded;
    for (0..4) |_| app.frame();
    try screenshot(".tmp/ui-review/network-inspector.png");
    key(&app, rl.KEY_D);
    for (0..4) |_| app.frame();
    try screenshot(".tmp/ui-review/network-debug.png");
    key(&app, rl.KEY_D);
    State.history.undo(&app.script);
    if (graph.node_count != before) return error.OperatorUndoFailed;
    key(&app, rl.KEY_N);
    graph.* = @import("graph/Graph.zig").Graph.starterPatch(.neon_club);
    for (0..45) |_| app.frame();
    try screenshot(".tmp/ui-review/neon-club.png");
    graph.* = old_graph;
    try checkPerformance(&app);
    try reviewCaptureMeter(&app);
    std.debug.print("Editor, playback, cue assignment and switching, fullscreen and blackout checks passed.\n", .{});
}
