const App = @This();
const rust = @import("rust.zig");
const std = @import("std");
const tracy = @import("tracy");

const AudioSession = @import("audio/Session.zig");
const processor = @import("audio/processor.zig");
const Config = @import("core/config.zig");
const cli = @import("core/cli.zig");
const debug = @import("core/debug.zig");
const init = @import("core/init.zig");
const input_mod = @import("core/input.zig");
const Performance = @import("core/Performance.zig");
const ui = @import("gui/theme.zig");
const pet = @import("core/desktop_pet.zig");
const graphics = @import("graphics.zig");
const gui = @import("gui.zig");
const rl = @import("raylib.zig");
const Renderer = @import("shader/shader.zig").Renderer;
const Highlight = graphics.Highlight;
const Motion = @import("graphics/Motion.zig");
const Signals = @import("modular/Signals.zig");
const Modulation = @import("modular/Modulation.zig");
const GraphMod = @import("graph/Graph.zig");
const GraphEval = @import("graph/Eval.zig");
const TexturePool = @import("graph/TexturePool.zig");
const ScriptScene = @import("scripting/Scene.zig");
const Viewport = graphics.Viewport;
/// Time constant for the scene sliding clear of the side panel.
const viewport_slide_seconds: f32 = 0.12;

preferences_path: ?[]const u8 = null,
input: input_mod.State = .{},
performance: Performance = .{},
audio: AudioSession = .{},
script: ScriptScene = .{},
renderer: Renderer,
elapsed: f32 = 0,
frame_start: f64 = 0,
order: GraphEval.Order = .{},
/// Animated left inset of the scene viewport, in window pixels.
scene_left: f32 = 0,
motion: Motion = .{},
layers: graphics.Builtin = .{},
graph_eval: GraphEval = .{},
tex_pool: TexturePool = .{},
applied_window_opacity: f32 = -1,
applied_fps_limit: i32 = -1,
applied_always_on_top: ?bool = null,
applied_exit_key: c_int = rl.rl.KEY_ESCAPE,
quit_requested: bool = false,

pub fn create(options: cli.Options) App {
    // Normal launches start opaque even if the previous session was translucent.
    if (!options.desktop_pet) Config.Shader.alpha_factor = 1;
    init.startup(options.desktop_pet);
    if (pet.enabled) {
        gui.Network.open = false;
        gui.workspace.active_tab = .layers;
    } else {
        gui.Network.open = true;
        gui.Network.setSplit(true);
        gui.workspace.active_tab = .none;
    }
    var app: App = .{ .renderer = .init() };
    app.applyWindowOpacity();
    app.applyFpsLimit();
    app.applyOptions(options);
    if (pet.enabled and app.audio.notice != null) {
        pet.openControls();
        gui.onTabChange(.audio);
    }
    return app;
}

pub fn destroy(self: *App) void {
    self.script.deinit();
    @import("core/preferences.zig").save(self.preferences_path);
    self.audio.shutdown();
    self.tex_pool.deinit();
    self.renderer.deinit();
    gui.deinit();
    init.shutdown();
    self.* = undefined;
}

pub fn run(self: *App) void {
    if (rust.enabled) return rust.zs_run(self, &host);
    while (!closing(self)) self.frame();
}

fn applyOptions(self: *App, options: cli.Options) void {
    if (options.scene_path) |path| {
        self.script.loadFile(path);
        gui.openLuaInspector();
    }
    if (options.list_audio_devices) AudioSession.listDevices();
    if (options.file) |path| self.audio.playFile(path);
    if (options.capture_mode) |mode| {
        self.audio.startCapture(mode, options.capture_device) catch {};
    }
}

pub const host: rust.Host = .{
    .closing = closing,
    .begin = begin,
    .inputs = inputs,
    .analyze = analyze,
    .window = window,
    .draw = draw,
    .finish = finish,
};

fn closing(self: *App) callconv(.c) bool {
    return self.quit_requested or rl.WindowShouldClose();
}

pub fn frame(self: *App) void {
    if (rust.enabled) return rust.zs_frame(self, &host);
    const dt = self.begin();
    self.inputs();
    self.analyze(dt);
    const viewport = self.updateViewport(dt);
    const scene_only = pet.compact() or self.performance.active;
    self.draw(dt, &.{
        .width = viewport.target_width,
        .height = viewport.target_height,
        .left = viewport.left,
        .top = viewport.top,
        .right = viewport.right,
        .bottom = viewport.bottom,
        .canvas_width = if (scene_only) viewport.target_width else @max(1, @round(gui.Network.previewBounds(gui.sceneBounds()).width * ui.scale_factor)),
        .canvas_height = if (scene_only) viewport.target_height else @max(1, @round(gui.sceneBounds().height * ui.scale_factor)),
    });
    self.finish(dt);
}

fn begin(self: *App) callconv(.c) f32 {
    if (gui.takeSettingsReset()) self.resetSettings();
    if (gui.takeFitRequest()) self.input = .{};
    self.frame_start = rl.rl.GetTime();
    const dt = if (@hasDecl(@import("root"), "fixed_dt")) @import("root").fixed_dt else rl.GetFrameTime();
    self.audio.update();
    return dt;
}

fn inputs(self: *App) callconv(.c) void {
    ui.updateScale();
    if (pet.process(!pet.compact() and gui.pointerOverUi())) {
        gui.cancelInteraction(&self.audio, &self.script);
        processor.smoothing_held = false;
        if (pet.compact()) ui.resetCursor();
        ui.updateScale();
    }
    const performance_changed = self.processPerformance();
    input_mod.processDrops(&self.audio, &self.script, !self.performance.active and !performance_changed);
    if (!self.performance.active and !performance_changed) input_mod.process(&self.input, &self.audio, &self.script);
}

fn analyze(self: *App, dt: f32) callconv(.c) void {
    _ = processor.update(dt);
    self.motion.update(dt, processor.current.rms_energy, processor.current.on_beat);
    Signals.bus.update(dt, .{
        .rms = processor.current.rms_energy,
        .bands = processor.current.bands,
        .peak = processor.current.input_peak,
        .energy = self.motion.energy,
        .pulse = self.motion.pulse,
    });
    self.order = self.graph_eval.stepSignals(&GraphMod.active, &Signals.bus, dt);
}

fn window(self: *App, out: *rust.Window) callconv(.c) void {
    const bounds = gui.Network.previewBounds(gui.sceneBounds());
    out.* = .{
        .width = @floatFromInt(rl.GetScreenWidth()),
        .height = @floatFromInt(rl.GetScreenHeight()),
        .x = bounds.x,
        .y = bounds.y,
        .w = bounds.width,
        .h = bounds.height,
        .scale = ui.scale_factor,
        .previous_left = self.scene_left,
        .scene_only = pet.compact() or self.performance.active,
    };
}

fn draw(self: *App, dt: f32, view: *const rust.View) callconv(.c) void {
    const viewport: Viewport = .{
        .target_width = view.width,
        .target_height = view.height,
        .left = view.left,
        .top = view.top,
        .right = view.right,
        .bottom = view.bottom,
    };
    self.scene_left = view.left;
    const mouse = rl.GetMousePosition();
    const scene_only = pet.compact() or self.performance.active;
    const accepts_pointer = !scene_only and !gui.pointerOverUi();
    const canvas_w = view.canvas_width;
    const canvas_h = view.canvas_height;
    self.script.update(.{
        .width = canvas_w,
        .height = canvas_h,
        .time = self.elapsed,
        .dt = dt,
        .rms = processor.current.rms_energy,
        .energy = self.motion.energy,
        .pulse = self.motion.pulse,
        .bass = processor.current.bands[0],
        .mid = processor.current.bands[1],
        .high = processor.current.bands[2],
        .beat = @intFromBool(processor.current.on_beat),
        .playing = @intFromBool(self.audio.isFilePlaying()),
        .capturing = @intFromBool(self.audio.captureActive()),
        .progress = if (self.audio.hasFile() and !self.audio.captureActive() and self.audio.timeLength() > 0) std.math.clamp(self.audio.timePlayed() / self.audio.timeLength(), 0, 1) else 0,
        .samples = processor.curr_buffer.ptr,
        .sample_count = processor.curr_buffer.len,
        .spectrum = processor.spectrum.ptr,
        .spectrum_count = processor.spectrum.len,
        .mouse_x = if (self.performance.active) viewport.width() / 2 else mouse.x - @round(viewport.left + (viewport.width() - canvas_w) * 0.5),
        .mouse_y = if (self.performance.active) viewport.height() / 2 else mouse.y - @round(viewport.top + (viewport.height() - canvas_h) * 0.5),
        .wheel = if (accepts_pointer) rl.GetMouseWheelMoveV().y else 0,
        .mouse_down = @intFromBool(accepts_pointer and rl.IsMouseButtonDown(rl.rl.MOUSE_BUTTON_LEFT)),
    });
    if (!self.performance.active) gui.prepareScene(&self.script);
    // Apply signal modulation non-destructively for scene and shader rendering only;
    // restored before UI drawing, undo recording, preset capture, or preference saves.
    var mod_guard = Modulation.matrix.applyFrame(&Signals.bus, &self.script);
    defer mod_guard.restore();
    const scene: graphics.Frame = .{
        .dt = dt,
        .time = self.elapsed,
        .samples = processor.curr_buffer,
        .spectrum = processor.spectrum,
        .energy = self.motion.energy,
        .pulse = self.motion.pulse,
        .viewport = viewport,
        .center = viewport.center(),
        .camera = self.input.camera,
        .rotation = self.input.rotation_offset,
        .halo_tilt = self.input.halo_tilt,
        .focus = Highlight.init(if (scene_only) null else gui.hoveredElement(&self.script)),
    };
    if (self.script.usesBuiltin()) self.layers.update(scene);

    const render_context = tracy.traceNamed(@src(), "Render");
    defer render_context.end();
    const audio_end = rl.rl.GetTime();
    const bg_alpha: f32 = if (self.performance.active) 1 else if (pet.compact()) 0 else std.math.clamp(Config.Shader.alpha_factor, 0, 1);
    var graph_scene = scene;
    graph_scene.viewport = .{ .target_width = canvas_w, .target_height = canvas_h };
    graph_scene.center = graph_scene.viewport.center();
    const output_tex = self.graph_eval.render(&GraphMod.active, self.order.slice(), .{
        .previews = !scene_only and gui.Network.open,
        .dt = dt,
        .time = self.elapsed,
        .frame = graph_scene,
        .builtin = &self.layers,
        .script = &self.script,
        .motion = self.motion,
        .renderer = &self.renderer,
        .pool = &self.tex_pool,
        .pet_compact = pet.compact(),
        .background_alpha = bg_alpha,
    });
    const scene_end = rl.rl.GetTime();
    const ui_end = self.renderWindow(viewport, output_tex, bg_alpha, &mod_guard);
    debug.record(.{ .audio = audio_end - self.frame_start, .scene = scene_end - audio_end, .ui = ui_end - scene_end, .present = rl.rl.GetTime() - ui_end });
}

fn finish(self: *App, dt: f32) callconv(.c) void {
    defer tracy.frameMarkNamed("zigscene");
    self.applyWindowOpacity();
    self.applyFpsLimit();
    self.applyAlwaysOnTop();
    self.elapsed += dt;
}

fn processPerformance(self: *App) bool {
    if (!Performance.supported or pet.enabled) return false;
    const requested = gui.takePerformanceRequest();
    const super_down = rl.rl.IsKeyDown(rl.rl.KEY_LEFT_SUPER) or rl.rl.IsKeyDown(rl.rl.KEY_RIGHT_SUPER);
    if (@import("builtin").os.tag == .macos and super_down and rl.isKeyPressed(.Q)) {
        self.quit_requested = true;
        return false;
    }
    const laptop_present = ui.commandDown() and ui.shiftDown() and rl.isKeyPressed(.F);
    if (self.performance.active) {
        if (!rl.isKeyPressed(.ESCAPE) and !rl.isKeyPressed(.F11) and !laptop_present) {
            if (rl.isKeyPressed(.B)) self.performance.blackout = !self.performance.blackout;
            gui.cueShortcuts(&self.script, true);
            return false;
        }
        self.performance.leave();
    } else {
        if (!requested and (gui.editingValue() or (!rl.isKeyPressed(.F11) and !laptop_present))) return false;
        if (!self.performance.enter()) return false;
        gui.cancelInteraction(&self.audio, &self.script);
        self.input.halo_drag = false;
        processor.smoothing_held = false;
    }
    self.script.watch_paused = self.performance.active;
    self.applyWindowOpacity();
    ui.updateScale();
    return true;
}

fn resetSettings(self: *App) void {
    @import("editor/State.zig").resetAll(&self.script);
    self.input = .{};
    self.audio.endSeek();
    processor.smoothing_held = false;
    gui.resetWorkspace();
    @import("core/preferences.zig").save(self.preferences_path);
}

fn applyAlwaysOnTop(self: *App) void {
    if (@import("builtin").os.tag == .emscripten) return;
    const topmost = pet.compact() or Config.Window.always_on_top;
    if (self.applied_always_on_top == topmost) return;
    if (topmost) rl.rl.SetWindowState(rl.FLAG_WINDOW_TOPMOST) else rl.rl.ClearWindowState(rl.FLAG_WINDOW_TOPMOST);
    self.applied_always_on_top = topmost;
}

fn applyFpsLimit(self: *App) void {
    const requested = if (pet.compact() and Config.Window.fps_limit == 0) @as(f32, 60) else Config.Window.fps_limit;
    const limit: i32 = @intFromFloat(@round(std.math.clamp(requested, 0, 360)));
    if (limit == self.applied_fps_limit) return;
    rl.SetTargetFPS(limit);
    self.applied_fps_limit = limit;
}

fn applyExitKey(self: *App) void {
    // Only compact desktop-pet mode quits on Esc; in the studio editor Esc
    // cancels active interactions (menus, cables, selection, performance mode)
    // without unexpectedly closing the window.
    const key: c_int = if (pet.compact()) rl.rl.KEY_ESCAPE else rl.rl.KEY_NULL;
    if (key == self.applied_exit_key) return;
    rl.rl.SetExitKey(key);
    self.applied_exit_key = key;
}

fn applyWindowOpacity(self: *App) void {
    const override = pet.compact() or self.performance.active;
    const opacity = if (override) 1 else std.math.clamp(Config.Window.opacity, 0.15, 1.0);
    if (!override) Config.Window.opacity = opacity;
    if (opacity == self.applied_window_opacity) return;
    rl.SetWindowOpacity(opacity);
    self.applied_window_opacity = opacity;
}

/// Slides the scene clear of the side panel; frame-rate independent.
fn updateViewport(self: *App, dt: f32) Viewport {
    const target_width: f32 = @floatFromInt(@max(1, rl.GetScreenWidth()));
    const target_height: f32 = @floatFromInt(@max(1, rl.GetScreenHeight()));
    if (pet.compact() or self.performance.active) {
        self.scene_left = 0;
        return .{ .target_width = target_width, .target_height = target_height };
    }
    const bounds = gui.Network.previewBounds(gui.sceneBounds());
    const target = bounds.x * ui.scale_factor;
    self.scene_left = Viewport.slide(self.scene_left, target, dt, viewport_slide_seconds);
    return .{
        .left = self.scene_left,
        .top = bounds.y * ui.scale_factor,
        .bottom = target_height - (bounds.y + bounds.height) * ui.scale_factor,
        .right = @max(0, target_width - (bounds.x + bounds.width) * ui.scale_factor),
        .target_width = target_width,
        .target_height = target_height,
    };
}

fn renderWindow(self: *App, viewport: Viewport, output_tex: ?rl.rl.Texture2D, alpha: f32, mod_guard: *Modulation.FrameGuard) f64 {
    rl.BeginDrawing();
    var background = ui.background;
    background.a = @intFromFloat(@round(alpha * 255));
    inline for (.{ "r", "g", "b" }) |channel| {
        @field(background, channel) = @intFromFloat(@round(@as(f32, @floatFromInt(@field(background, channel))) * alpha));
    }
    rl.ClearBackground(background);

    if (output_tex) |tex| {
        const tw: f32 = @floatFromInt(tex.width);
        const th: f32 = @floatFromInt(tex.height);
        const cx = viewport.left + viewport.width() * 0.5;
        const cy = viewport.top + viewport.height() * 0.5;
        rl.rl.BeginScissorMode(
            @intFromFloat(viewport.left),
            @intFromFloat(viewport.top),
            @intFromFloat(viewport.width()),
            @intFromFloat(viewport.height()),
        );
        rl.rl.BeginBlendMode(rl.rl.BLEND_ALPHA_PREMULTIPLY);
        rl.rl.DrawTexturePro(
            tex,
            .{ .x = 0, .y = 0, .width = tw, .height = -th },
            .{ .x = @round(cx - tw * 0.5), .y = @round(cy - th * 0.5), .width = tw, .height = th },
            .{},
            0,
            rl.WHITE,
        );
        rl.rl.EndBlendMode();
        rl.rl.EndScissorMode();
    }

    // Restore base values before UI, undo recording, and preset actions run.
    mod_guard.restore();

    if (self.performance.blackout) {
        rl.rl.DrawRectangle(0, 0, rl.GetScreenWidth(), rl.GetScreenHeight(), rl.rl.BLACK);
    } else if (pet.compact()) {
        pet.drawHint();
    } else if (!self.performance.active) {
        self.drawEditor();
    }
    self.applyExitKey();
    const present_start = rl.rl.GetTime();
    rl.EndDrawing();
    return present_start;
}

/// Draw the editor against the latest scene textures and analysis snapshot.
pub fn drawEditor(self: *App) void {
    ui.beginDrawing();
    gui.frame(&self.audio, &self.script, &self.graph_eval);
    debug.render();
    ui.endDrawing();
}
