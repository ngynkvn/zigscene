const std = @import("std");
const builtin = @import("builtin");
const rl = @import("../raylib.zig");
const Config = @import("../core/config.zig");
const Motion = @import("../graphics/Motion.zig");
const Viewport = @import("../graphics/Viewport.zig");

/// Desktop uses OpenGL 3.3; the browser build runs raylib on OpenGL ES 2 /
/// WebGL, which only accepts GLSL ES 1.00. Both share one shader body.
const web = builtin.os.tag == .emscripten;
const vertex_prelude = if (web)
    \\#version 100
    \\attribute vec3 vertexPosition;
    \\attribute vec2 vertexTexCoord;
    \\attribute vec4 vertexColor;
    \\varying vec2 fragTexCoord;
    \\varying vec4 fragColor;
    \\
else
    \\#version 330
    \\in vec3 vertexPosition;
    \\in vec2 vertexTexCoord;
    \\in vec4 vertexColor;
    \\out vec2 fragTexCoord;
    \\out vec4 fragColor;
    \\
;
const fragment_prelude = if (web)
    \\#version 100
    \\#ifdef GL_FRAGMENT_PRECISION_HIGH
    \\precision highp float;
    \\#else
    \\precision mediump float;
    \\#endif
    \\varying vec2 fragTexCoord;
    \\varying vec4 fragColor;
    \\#define texture texture2D
    \\#define finalColor gl_FragColor
    \\
else
    \\#version 330
    \\in vec2 fragTexCoord;
    \\in vec4 fragColor;
    \\out vec4 finalColor;
    \\
;
const fragment_source = fragment_prelude ++ @embedFile("chromatic.fs.glsl");
const marbling_source = fragment_prelude ++ @embedFile("marbling.fs.glsl");
const feedback_source = fragment_prelude ++ @embedFile("feedback.fs.glsl");
const glow_source = fragment_prelude ++ @embedFile("glow.fs.glsl");
const kaleidoscope_source = fragment_prelude ++ @embedFile("kaleidoscope.fs.glsl");
const color_grade_source = fragment_prelude ++ @embedFile("color_grade.fs.glsl");
const composite_source = fragment_prelude ++ @embedFile("composite.fs.glsl");
const vertex_source = vertex_prelude ++ @embedFile("chromatic.vs.glsl");

pub const MarblingParams = struct {
    scale: f32 = 1,
    speed: f32 = 0.75,
    distortion: f32 = 0.9,
    contours: f32 = 0.85,
    dots: f32 = 0.35,
    grain: f32 = 0.16,
    response: f32 = 1,

    pub fn fromConfig() MarblingParams {
        return .{
            .scale = Config.Marbling.scale,
            .speed = Config.Marbling.speed,
            .distortion = Config.Marbling.distortion,
            .contours = Config.Marbling.contours,
            .dots = Config.Marbling.dots,
            .grain = Config.Marbling.grain,
            .response = Config.Marbling.response,
        };
    }
};

pub const FxShaders = struct {
    feedback: rl.Shader,
    fb_prev_loc: c_int,
    fb_params_loc: c_int,
    fb_aspect_loc: c_int,

    glow: rl.Shader,
    glow_texel_loc: c_int,
    glow_params_loc: c_int,

    kaleidoscope: rl.Shader,
    kaleido_params_loc: c_int,

    color_grade: rl.Shader,
    grade_params_loc: c_int,

    composite: rl.Shader,
    comp_tex_b_loc: c_int,
    comp_params_loc: c_int,

    pub fn init() FxShaders {
        const fb = rl.LoadShaderFromMemory(vertex_source, feedback_source);
        const gl = rl.LoadShaderFromMemory(vertex_source, glow_source);
        const ka = rl.LoadShaderFromMemory(vertex_source, kaleidoscope_source);
        const cg = rl.LoadShaderFromMemory(vertex_source, color_grade_source);
        const co = rl.LoadShaderFromMemory(vertex_source, composite_source);
        return .{
            .feedback = fb,
            .fb_prev_loc = rl.rlGetLocationUniform(fb.id, "prevTex"),
            .fb_params_loc = rl.rlGetLocationUniform(fb.id, "fbParams"),
            .fb_aspect_loc = rl.rlGetLocationUniform(fb.id, "fbAspect"),
            .glow = gl,
            .glow_texel_loc = rl.rlGetLocationUniform(gl.id, "texelSize"),
            .glow_params_loc = rl.rlGetLocationUniform(gl.id, "glowParams"),
            .kaleidoscope = ka,
            .kaleido_params_loc = rl.rlGetLocationUniform(ka.id, "kaleidoParams"),
            .color_grade = cg,
            .grade_params_loc = rl.rlGetLocationUniform(cg.id, "gradeParams"),
            .composite = co,
            .comp_tex_b_loc = rl.rlGetLocationUniform(co.id, "texB"),
            .comp_params_loc = rl.rlGetLocationUniform(co.id, "compParams"),
        };
    }

    pub fn deinit(self: *FxShaders) void {
        rl.UnloadShader(self.feedback);
        rl.UnloadShader(self.glow);
        rl.UnloadShader(self.kaleidoscope);
        rl.UnloadShader(self.color_grade);
        rl.UnloadShader(self.composite);
    }
};

pub const Renderer = struct {
    scene_texture: rl.RenderTexture2D,
    program: rl.Shader,
    marbling: Marbling,
    fx: FxShaders,
    chroma_factor_location: c_int,
    noise_factor_location: c_int,
    background_alpha_location: c_int,
    time_location: c_int,

    pub fn init() Renderer {
        const program = rl.LoadShaderFromMemory(vertex_source, fragment_source);
        const renderer: Renderer = .{
            .scene_texture = rl.LoadRenderTexture(rl.GetScreenWidth(), rl.GetScreenHeight()),
            .program = program,
            .marbling = .init(),
            .fx = .init(),
            .chroma_factor_location = rl.rlGetLocationUniform(program.id, "chromaFactor"),
            .noise_factor_location = rl.rlGetLocationUniform(program.id, "noiseFactor"),
            .background_alpha_location = rl.rlGetLocationUniform(program.id, "backgroundAlpha"),
            .time_location = rl.rlGetLocationUniform(program.id, "time"),
        };
        // A driver that rejects the shader leaves raylib's default shader in
        // place. The scene still renders, only without the post effects, and
        // raylib ignores uniform writes to missing (-1) locations.
        if (renderer.chroma_factor_location == -1 or renderer.noise_factor_location == -1) {
            rl.rl.TraceLog(rl.rl.LOG_WARNING, "zigscene: post-processing shader unavailable; rendering without chroma and noise");
        }
        return renderer;
    }

    pub fn deinit(self: *Renderer) void {
        rl.UnloadRenderTexture(self.scene_texture);
        rl.UnloadShader(self.program);
        rl.UnloadShader(self.marbling.program);
        self.fx.deinit();
        self.* = undefined;
    }

    pub fn resize(self: *Renderer, width: i32, height: i32) void {
        rl.UnloadRenderTexture(self.scene_texture);
        self.scene_texture = rl.LoadRenderTexture(width, height);
    }

    pub fn drawMarbling(self: *Renderer, dt: f32, viewport: Viewport, motion: Motion, tint: rl.Color) void {
        self.marbling.drawWith(dt, self.scene_texture.texture, viewport, motion, MarblingParams.fromConfig(), &self.marbling.phase, tint);
    }

    pub fn drawMarblingWith(self: *Renderer, dt: f32, viewport: Viewport, motion: Motion, params: MarblingParams, phase: *f32, tint: rl.Color) void {
        self.marbling.drawWith(dt, self.scene_texture.texture, viewport, motion, params, phase, tint);
    }

    /// Per-frame post-effect uniforms. Call inside `BeginShaderMode(program)`.
    pub fn setUniforms(self: *const Renderer, time: f32, noise_factor: f32, background_alpha: f32) void {
        self.setChromaticUniforms(time, Config.Shader.chroma_factor, noise_factor, background_alpha);
    }

    pub fn setChromaticUniforms(self: *const Renderer, time: f32, chroma_factor: f32, noise_factor: f32, background_alpha: f32) void {
        const wrapped_time = @mod(time, 1000);
        rl.SetShaderValue(self.program, self.chroma_factor_location, &chroma_factor, rl.RL_SHADER_UNIFORM_FLOAT);
        rl.SetShaderValue(self.program, self.noise_factor_location, &noise_factor, rl.RL_SHADER_UNIFORM_FLOAT);
        rl.SetShaderValue(self.program, self.background_alpha_location, &background_alpha, rl.RL_SHADER_UNIFORM_FLOAT);
        rl.SetShaderValue(self.program, self.time_location, &wrapped_time, rl.RL_SHADER_UNIFORM_FLOAT);
    }
};

const Marbling = struct {
    program: rl.Shader,
    flow_location: c_int,
    finish_location: c_int,
    phase: f32 = 0,

    fn init() Marbling {
        const program = rl.LoadShaderFromMemory(vertex_source, marbling_source);
        const marbling: Marbling = .{
            .program = program,
            .flow_location = rl.rlGetLocationUniform(program.id, "flow"),
            .finish_location = rl.rlGetLocationUniform(program.id, "surfaceFinish"),
        };
        if (marbling.flow_location < 0 or marbling.finish_location < 0) {
            rl.rl.TraceLog(rl.rl.LOG_WARNING, "zigscene: marbling shader unavailable");
        }
        return marbling;
    }

    fn drawWith(self: *const Marbling, dt_seconds: f32, texture: rl.rl.Texture2D, viewport: Viewport, motion: Motion, params: MarblingParams, phase: *f32, tint: rl.Color) void {
        const width = viewport.width();
        const height = viewport.height();
        if (self.flow_location < 0 or self.finish_location < 0 or tint.a == 0) return;

        const dt = std.math.clamp(dt_seconds, 0, 0.1);
        const audio_speed = params.response * (motion.energy + 0.35 * motion.pulse);
        phase.* = @mod(phase.* + dt * params.speed * (1 + audio_speed), 2 * std.math.pi);
        const distortion = params.distortion * (1 + 0.25 * params.response * motion.pulse);
        const flow = [4]f32{ width / @max(height, 1), params.scale, distortion, phase.* };
        const finish = [3]f32{ params.contours, params.dots, params.grain };

        rl.BeginShaderMode(self.program);
        rl.SetShaderValue(self.program, self.flow_location, &flow, rl.rl.RL_SHADER_UNIFORM_VEC4);
        rl.SetShaderValue(self.program, self.finish_location, &finish, rl.rl.RL_SHADER_UNIFORM_VEC3);
        // This pass replaces the viewport's clear color, including its alpha.
        // Begin/EndShaderMode flush the batch before each blend state change.
        rl.rl.rlDisableColorBlend();
        // Use the full source texture bounds for normalized [0,1] UVs; the shader is procedural.
        rl.rl.DrawTexturePro(texture, .{ .width = @floatFromInt(texture.width), .height = @floatFromInt(texture.height) }, .{
            .x = viewport.left,
            .y = viewport.top,
            .width = width,
            .height = height,
        }, .{}, 0, tint);
        rl.EndShaderMode();
        rl.rl.rlEnableColorBlend();
    }
};

test "all shader variants declare a GLSL version first" {
    inline for (.{
        fragment_source,
        marbling_source,
        feedback_source,
        glow_source,
        kaleidoscope_source,
        color_grade_source,
        composite_source,
        vertex_source,
    }) |source| {
        try std.testing.expect(std.mem.startsWith(u8, source, "#version "));
        // Shared bodies must not carry their own version directive.
        try std.testing.expect(std.mem.indexOf(u8, source[1..], "#version") == null);
    }
}
