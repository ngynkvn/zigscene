//! Runtime topological evaluator for the modular Signal + Visual + FX operator graph.
//! Produces live signal sparklines and per-node GPU textures for Output and Phase 4 node previews.
const std = @import("std");
const rl = @import("../raylib.zig");
const Config = @import("../core/config.zig");
const Signals = @import("../modular/Signals.zig");
const GraphMod = @import("Graph.zig");
const Graph = GraphMod.Graph;
const Node = GraphMod.Node;
const NodeKind = GraphMod.NodeKind;
const TexturePool = @import("TexturePool.zig");
const graphics = @import("../graphics.zig");
const Highlight = graphics.Highlight;
const Layer = graphics.Layer;
const Viewport = graphics.Viewport;
const Motion = @import("../graphics/Motion.zig");
const ScriptScene = @import("../scripting/Scene.zig");
const Renderer = @import("../shader/shader.zig").Renderer;
const MarblingParams = @import("../shader/shader.zig").MarblingParams;
const Halo = @import("../graphics/visualizers/halo.zig").Halo;
const FFTSpectrum = @import("../graphics/visualizers/spectrum.zig").FFTSpectrum;
const waveform = @import("../graphics/visualizers/waveform.zig");
const WaveFormLine = waveform.WaveFormLine;
const WaveFormBar = waveform.WaveFormBar;
const Bubble = @import("../graphics/visualizers/bubble.zig").Bubble;
const Vector3 = @import("../ext/vector.zig").Vector3;

const Eval = @This();

const sample_interval_seconds: f32 = 1.0 / 30.0;

pub const NodeRuntime = struct {
    node_id: u16 = 0,
    kind: NodeKind = .output,
    signal_value: f32 = 0,
    history: [Signals.history_len]f32 = @splat(0),
    history_cursor: usize = 0,
    lfo_phase: f32 = 0,
    marbling_phase: f32 = 0,
    halo: Halo = .{},
    wave_bars: WaveFormBar = .{},
    texture: ?rl.Texture2D = null,
};

states: [GraphMod.max_nodes]NodeRuntime = @splat(.{}),
sample_accum: f32 = 0,

fn getOrInitState(self: *Eval, node: *const Node) *NodeRuntime {
    for (&self.states) |*s| {
        if (s.node_id == node.id and s.kind == node.kind) return s;
    }
    for (&self.states) |*s| {
        if (s.node_id == 0) {
            s.* = .{ .node_id = node.id, .kind = node.kind };
            return s;
        }
    }
    // Fallback if all slots occupied by stale IDs: overwrite slot 0 cleanly.
    self.states[0] = .{ .node_id = node.id, .kind = node.kind };
    return &self.states[0];
}

pub fn findState(self: *const Eval, node_id: u16) ?*const NodeRuntime {
    for (&self.states) |*s| {
        if (s.node_id == node_id) return s;
    }
    return null;
}

pub fn nodeTexture(self: *const Eval, node_id: u16) ?rl.Texture2D {
    const s = self.findState(node_id) orelse return null;
    return s.texture;
}

pub fn nodeSignal(self: *const Eval, node_id: u16) f32 {
    const s = self.findState(node_id) orelse return 0;
    return s.signal_value;
}

pub fn nodeHistoryAt(self: *const Eval, node_id: u16, index: usize) f32 {
    const s = self.findState(node_id) orelse return 0;
    const slot = (s.history_cursor + (index % Signals.history_len)) % Signals.history_len;
    return s.history[slot];
}

fn pruneStates(self: *Eval, graph: *const Graph) void {
    for (&self.states) |*s| {
        if (s.node_id == 0) continue;
        const idx = graph.findById(s.node_id) orelse {
            s.* = .{};
            continue;
        };
        if (graph.nodes[idx].kind != s.kind) s.* = .{};
    }
}

/// Evaluates `node.params[param_idx]` plus any incoming Signal-node `param_mods`.
pub fn effectiveParam(self: *const Eval, graph: *const Graph, node: *const Node, param_idx: usize) f32 {
    const defs = node.kind.paramDefs();
    if (param_idx >= defs.len) return 0;
    const def = defs[param_idx];
    var total_delta: f32 = 0;
    for (graph.param_mods[0..graph.param_mod_count]) |m| {
        if (!m.enabled or m.dst_node != node.id or m.param_index != param_idx) continue;
        const raw = self.nodeSignal(m.src_node);
        const sig = if (m.invert) 1.0 - raw else raw;
        total_delta += sig * m.amount * (def.max - def.min);
    }
    const base = if (std.math.isFinite(node.params[param_idx])) node.params[param_idx] else def.default;
    return std.math.clamp(base + total_delta, def.min, def.max);
}

/// Steps all Signal (CHOP) nodes in topological order and records 30 Hz sparklines.
pub fn stepSignals(self: *Eval, graph: *const Graph, bus: *const Signals.Bus, dt_seconds: f32) void {
    self.pruneStates(graph);
    const dt = if (std.math.isFinite(dt_seconds)) std.math.clamp(dt_seconds, 0, 0.1) else 0;
    var order: [GraphMod.max_nodes]usize = undefined;
    const count = graph.topologicalOrder(&order);

    self.sample_accum += dt;
    const samples: usize = @intFromFloat(self.sample_accum / sample_interval_seconds);
    if (samples > 0) self.sample_accum = @mod(self.sample_accum, sample_interval_seconds);

    for (order[0..count]) |idx| {
        const node = &graph.nodes[idx];
        if (node.kind.family() != .signal) continue;
        const st = self.getOrInitState(node);
        if (node.bypass) {
            st.signal_value = 0;
        } else switch (node.kind) {
            .sig_audio => {
                const ch_idx: usize = @min(@as(usize, @intFromFloat(@max(0, @round(self.effectiveParam(graph, node, 0))))), Signals.Channel.count - 1);
                const ch = Signals.Channel.all[ch_idx];
                const gain = self.effectiveParam(graph, node, 1);
                const offset = self.effectiveParam(graph, node, 2);
                st.signal_value = std.math.clamp(bus.value(ch) * gain + offset, 0, 1);
            },
            .sig_lfo => {
                const shape_idx: usize = @as(usize, @intFromFloat(@max(0, @round(self.effectiveParam(graph, node, 0))))) % 4;
                const rate = self.effectiveParam(graph, node, 1);
                const amp = self.effectiveParam(graph, node, 2);
                const phase_off = self.effectiveParam(graph, node, 3);
                st.lfo_phase = @mod(st.lfo_phase + dt * rate, 1.0);
                const p = @mod(st.lfo_phase + phase_off, 1.0);
                const wave: f32 = switch (shape_idx) {
                    0 => 0.5 + 0.5 * @sin(p * std.math.tau),
                    1 => 1.0 - @abs(p * 2.0 - 1.0),
                    2 => p,
                    else => if (p < 0.5) @as(f32, 1.0) else 0.0,
                };
                st.signal_value = std.math.clamp(wave * amp, 0, 1);
            },
            .sig_math => {
                const a = if (graph.inputSource(node.id, 0)) |src| self.nodeSignal(src) else 0;
                const b = if (graph.inputSource(node.id, 1)) |src| self.nodeSignal(src) else 0;
                const op: usize = @as(usize, @intFromFloat(@max(0, @round(self.effectiveParam(graph, node, 0))))) % 5;
                const gain = self.effectiveParam(graph, node, 1);
                const offset = self.effectiveParam(graph, node, 2);
                const raw: f32 = switch (op) {
                    0 => a + b,
                    1 => a * b,
                    2 => @max(a, b),
                    3 => (a + b) * 0.5,
                    else => 1.0 - a,
                };
                st.signal_value = std.math.clamp(raw * gain + offset, 0, 1);
            },
            else => {},
        }
        for (0..samples) |_| {
            st.history[st.history_cursor] = st.signal_value;
            st.history_cursor = (st.history_cursor + 1) % Signals.history_len;
        }
    }
}

pub const RenderInput = struct {
    dt: f32,
    time: f32,
    frame: graphics.Frame,
    builtin: *graphics.Builtin,
    script: *const ScriptScene,
    motion: Motion,
    renderer: *Renderer,
    pool: *TexturePool,
    pet_compact: bool,
    background_alpha: f32,
};

fn drawFullQuad(tex: rl.Texture2D, w: f32, h: f32, tint: rl.Color) void {
    rl.rl.DrawTexturePro(
        tex,
        .{ .x = 0, .y = 0, .width = @floatFromInt(tex.width), .height = -@as(f32, @floatFromInt(tex.height)) },
        .{ .x = 0, .y = 0, .width = w, .height = h },
        .{},
        0,
        tint,
    );
}

/// Evaluates all Visual and FX TOP nodes into pooled FBOs and returns the final texture to present.
pub fn render(self: *Eval, graph: *const Graph, input: RenderInput) ?rl.Texture2D {
    const w: i32 = @max(1, @as(i32, @intFromFloat(@round(input.frame.viewport.target_width))));
    const h: i32 = @max(1, @as(i32, @intFromFloat(@round(input.frame.viewport.target_height))));
    input.pool.ensureSize(w, h);
    input.pool.prune(graph);

    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    const local_viewport: Viewport = .{ .target_width = fw, .target_height = fh };
    var local_frame = input.frame;
    local_frame.viewport = local_viewport;
    local_frame.center = local_viewport.center();

    var order: [GraphMod.max_nodes]usize = undefined;
    const count = graph.topologicalOrder(&order);

    for (order[0..count]) |idx| {
        const node = &graph.nodes[idx];
        const fam = node.kind.family();
        if (fam == .signal) continue;
        const st = self.getOrInitState(node);
        st.texture = null;

        if (node.kind == .output) {
            if (graph.inputSource(node.id, 0)) |src_id| st.texture = self.nodeTexture(src_id);
            continue;
        }

        if (node.bypass) {
            if (node.kind.inputCount() > 0) {
                if (graph.inputSource(node.id, 0)) |src_id| st.texture = self.nodeTexture(src_id);
            }
            continue;
        }

        // Accumulate straight-alpha primitives into premultiplied graph textures.
        if (fam == .visual) {
            rl.rl.rlSetBlendFactorsSeparate(rl.rl.RL_SRC_ALPHA, rl.rl.RL_ONE_MINUS_SRC_ALPHA, rl.rl.RL_ONE, rl.rl.RL_ONE_MINUS_SRC_ALPHA, rl.rl.RL_FUNC_ADD, rl.rl.RL_FUNC_ADD);
            rl.rl.BeginBlendMode(rl.rl.BLEND_CUSTOM_SEPARATE);
        }
        defer if (fam == .visual) rl.rl.EndBlendMode();
        switch (node.kind) {
            .vis_scene => {
                const rt = input.pool.acquireOutput(node.id) orelse continue;
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                local_viewport.begin();
                if (input.script.usesBuiltin()) input.builtin.render(local_frame);
                input.script.render(local_frame.camera, local_viewport);
                local_viewport.end();
                rl.EndTextureMode();
                st.texture = rt.texture;
            },
            .vis_halo => {
                const params: Halo.Params = if (node.sync_host) Halo.Params.fromConfig() else .{
                    .radius = self.effectiveParam(graph, node, 0),
                    .depth = self.effectiveParam(graph, node, 1),
                    .spin = self.effectiveParam(graph, node, 2),
                    .hue = self.effectiveParam(graph, node, 3),
                    .saturation = self.effectiveParam(graph, node, 4),
                    .brightness = self.effectiveParam(graph, node, 5),
                };
                st.halo.updateWith(input.dt, local_frame.spectrum, params.spin);
                const rt = input.pool.acquireOutput(node.id) orelse continue;
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                st.halo.renderWith(local_frame, params);
                rl.EndTextureMode();
                st.texture = rt.texture;
            },
            .vis_spectrum => {
                const params: FFTSpectrum.Params = if (node.sync_host) FFTSpectrum.Params.fromConfig() else .{
                    .gain = self.effectiveParam(graph, node, 0),
                    .height = self.effectiveParam(graph, node, 1),
                    .color1 = .{ .x = self.effectiveParam(graph, node, 2), .y = 0.55, .z = 0.9 },
                    .color2 = .{ .x = self.effectiveParam(graph, node, 3), .y = 0.6, .z = 0.48 },
                };
                const rt = input.pool.acquireOutput(node.id) orelse continue;
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                FFTSpectrum.renderWith(local_frame, params);
                rl.EndTextureMode();
                st.texture = rt.texture;
            },
            .vis_wave_lines => {
                const params: WaveFormLine.Params = if (node.sync_host) WaveFormLine.Params.fromConfig() else .{
                    .amplitude = self.effectiveParam(graph, node, 0),
                    .color1 = .{ .x = self.effectiveParam(graph, node, 1), .y = 0.2, .z = 0.96 },
                    .color2 = .{ .x = self.effectiveParam(graph, node, 2), .y = 0.85, .z = 0.92 },
                };
                const rt = input.pool.acquireOutput(node.id) orelse continue;
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                WaveFormLine.renderWith(local_frame, params);
                rl.EndTextureMode();
                st.texture = rt.texture;
            },
            .vis_wave_bars => {
                const hue = self.effectiveParam(graph, node, 3);
                const params: WaveFormBar.Params = if (node.sync_host) WaveFormBar.Params.fromConfig() else .{
                    .amplitude = self.effectiveParam(graph, node, 0),
                    .base_h = self.effectiveParam(graph, node, 1),
                    .trail_decay = self.effectiveParam(graph, node, 2),
                    .color1 = .{ .x = hue, .y = 0.85, .z = 0.94 },
                    .color2 = .{ .x = @mod(hue + 25, 360), .y = 0.85, .z = 0.9 },
                    .trail_color = .{ .x = @mod(hue + 320, 360), .y = 0.8, .z = 0.45 },
                };
                st.wave_bars.advanceWith(input.dt, params);
                const rt = input.pool.acquireOutput(node.id) orelse continue;
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                st.wave_bars.renderWith(local_frame, params);
                rl.EndTextureMode();
                st.texture = rt.texture;
            },
            .vis_bubble => {
                const params: Bubble.Params = if (node.sync_host) Bubble.Params.fromConfig() else .{
                    .ring_radius = self.effectiveParam(graph, node, 0),
                    .sphere_radius = self.effectiveParam(graph, node, 1),
                    .effect = self.effectiveParam(graph, node, 2),
                    .color1 = Vector3{ .x = self.effectiveParam(graph, node, 3), .y = 0.6, .z = 1.0 },
                    .color2 = Vector3{ .x = self.effectiveParam(graph, node, 4), .y = 0.9, .z = 1.0 },
                };
                const rt = input.pool.acquireOutput(node.id) orelse continue;
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                local_viewport.begin();
                Bubble.renderWith(local_frame, params);
                local_viewport.end();
                rl.EndTextureMode();
                st.texture = rt.texture;
            },
            .vis_marbling => {
                if (node.sync_host and (input.pet_compact or !input.script.usesBuiltin() or !Layer.marbling.visible())) {
                    continue;
                }
                const params: MarblingParams = if (node.sync_host) MarblingParams.fromConfig() else .{
                    .scale = self.effectiveParam(graph, node, 0),
                    .speed = self.effectiveParam(graph, node, 1),
                    .distortion = self.effectiveParam(graph, node, 2),
                    .contours = self.effectiveParam(graph, node, 3),
                    .dots = self.effectiveParam(graph, node, 4),
                    .grain = self.effectiveParam(graph, node, 5),
                    .response = self.effectiveParam(graph, node, 6),
                };
                const rt = input.pool.acquireOutput(node.id) orelse continue;
                const alpha_byte: u8 = @intFromFloat(@round(std.math.clamp(input.background_alpha, 0, 1) * 255));
                const tint = local_frame.focus.tint(.marbling, .{ .r = 255, .g = 255, .b = 255, .a = if (node.sync_host) alpha_byte else 255 });
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                input.renderer.drawMarblingWith(input.dt, local_viewport, input.motion, params, &st.marbling_phase, tint);
                rl.EndTextureMode();
                st.texture = rt.texture;
            },
            .fx_feedback => {
                const in_tex = if (graph.inputSource(node.id, 0)) |sid| self.nodeTexture(sid) else null;
                const src = in_tex orelse continue;
                const dest = input.pool.acquireOutput(node.id) orelse continue;
                const prev = input.pool.acquireFeedback(node.id) orelse continue;
                const params = [4]f32{
                    self.effectiveParam(graph, node, 0),
                    self.effectiveParam(graph, node, 1),
                    self.effectiveParam(graph, node, 2),
                    self.effectiveParam(graph, node, 3),
                };
                const fx = &input.renderer.fx;
                const aspect: f32 = fw / @max(fh, 1);
                rl.BeginTextureMode(dest);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                rl.BeginShaderMode(fx.feedback);
                rl.rl.SetShaderValueTexture(fx.feedback, fx.fb_prev_loc, prev.texture);
                rl.SetShaderValue(fx.feedback, fx.fb_params_loc, &params, rl.rl.RL_SHADER_UNIFORM_VEC4);
                rl.SetShaderValue(fx.feedback, fx.fb_aspect_loc, &aspect, rl.RL_SHADER_UNIFORM_FLOAT);
                rl.rl.rlDisableColorBlend();
                drawFullQuad(src, fw, fh, rl.WHITE);
                rl.EndShaderMode();
                rl.rl.rlEnableColorBlend();
                rl.EndTextureMode();
                // Swap so `prev` now stores this frame's result (O(1), zero copy).
                st.texture = input.pool.swapFeedback(node.id);
            },
            .fx_glow => {
                const src = (if (graph.inputSource(node.id, 0)) |sid| self.nodeTexture(sid) else null) orelse continue;
                const dest = input.pool.acquireOutput(node.id) orelse continue;
                const texel = [2]f32{ 1.0 / fw, 1.0 / fh };
                const params = [4]f32{
                    self.effectiveParam(graph, node, 0),
                    self.effectiveParam(graph, node, 1),
                    self.effectiveParam(graph, node, 2),
                    0,
                };
                const fx = &input.renderer.fx;
                rl.BeginTextureMode(dest);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                rl.BeginShaderMode(fx.glow);
                rl.SetShaderValue(fx.glow, fx.glow_texel_loc, &texel, rl.rl.RL_SHADER_UNIFORM_VEC2);
                rl.SetShaderValue(fx.glow, fx.glow_params_loc, &params, rl.rl.RL_SHADER_UNIFORM_VEC4);
                rl.rl.rlDisableColorBlend();
                drawFullQuad(src, fw, fh, rl.WHITE);
                rl.EndShaderMode();
                rl.rl.rlEnableColorBlend();
                rl.EndTextureMode();
                st.texture = dest.texture;
            },
            .fx_kaleidoscope => {
                const src = (if (graph.inputSource(node.id, 0)) |sid| self.nodeTexture(sid) else null) orelse continue;
                const dest = input.pool.acquireOutput(node.id) orelse continue;
                const params = [4]f32{
                    self.effectiveParam(graph, node, 0),
                    self.effectiveParam(graph, node, 1),
                    self.effectiveParam(graph, node, 2),
                    fw / fh,
                };
                const fx = &input.renderer.fx;
                rl.BeginTextureMode(dest);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                rl.BeginShaderMode(fx.kaleidoscope);
                rl.SetShaderValue(fx.kaleidoscope, fx.kaleido_params_loc, &params, rl.rl.RL_SHADER_UNIFORM_VEC4);
                rl.rl.rlDisableColorBlend();
                drawFullQuad(src, fw, fh, rl.WHITE);
                rl.EndShaderMode();
                rl.rl.rlEnableColorBlend();
                rl.EndTextureMode();
                st.texture = dest.texture;
            },
            .fx_color_grade => {
                const src = (if (graph.inputSource(node.id, 0)) |sid| self.nodeTexture(sid) else null) orelse continue;
                const dest = input.pool.acquireOutput(node.id) orelse continue;
                const params = [4]f32{
                    self.effectiveParam(graph, node, 0) / 360.0,
                    self.effectiveParam(graph, node, 1),
                    self.effectiveParam(graph, node, 2),
                    self.effectiveParam(graph, node, 3),
                };
                const fx = &input.renderer.fx;
                rl.BeginTextureMode(dest);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                rl.BeginShaderMode(fx.color_grade);
                rl.SetShaderValue(fx.color_grade, fx.grade_params_loc, &params, rl.rl.RL_SHADER_UNIFORM_VEC4);
                rl.rl.rlDisableColorBlend();
                drawFullQuad(src, fw, fh, rl.WHITE);
                rl.EndShaderMode();
                rl.rl.rlEnableColorBlend();
                rl.EndTextureMode();
                st.texture = dest.texture;
            },
            .fx_chromatic => {
                const src = (if (graph.inputSource(node.id, 0)) |sid| self.nodeTexture(sid) else null) orelse continue;
                const chroma = if (node.sync_host) Config.Shader.chroma_factor else self.effectiveParam(graph, node, 0);
                const noise = if (input.pet_compact) @as(f32, 0) else if (node.sync_host) Config.Shader.noise_factor else self.effectiveParam(graph, node, 1);
                if (chroma <= 0 and noise <= 0) {
                    st.texture = src;
                    continue;
                }
                const dest = input.pool.acquireOutput(node.id) orelse continue;
                rl.BeginTextureMode(dest);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                rl.BeginShaderMode(input.renderer.program);
                input.renderer.setChromaticUniforms(input.time, chroma, noise, input.background_alpha);
                rl.rl.rlDisableColorBlend();
                drawFullQuad(src, fw, fh, rl.WHITE);
                rl.EndShaderMode();
                rl.rl.rlEnableColorBlend();
                rl.EndTextureMode();
                st.texture = dest.texture;
            },
            .fx_composite => {
                const tex_a = if (graph.inputSource(node.id, 0)) |sid| self.nodeTexture(sid) else null;
                const tex_b = if (graph.inputSource(node.id, 1)) |sid| self.nodeTexture(sid) else null;
                if (tex_a == null and tex_b == null) continue;
                if (tex_b == null) {
                    st.texture = tex_a;
                    continue;
                }
                const dest = input.pool.acquireOutput(node.id) orelse continue;
                const params = [4]f32{
                    self.effectiveParam(graph, node, 0),
                    self.effectiveParam(graph, node, 1),
                    if (tex_a == null) 1 else 0,
                    0,
                };
                const fx = &input.renderer.fx;
                rl.BeginTextureMode(dest);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                rl.BeginShaderMode(fx.composite);
                rl.rl.SetShaderValueTexture(fx.composite, fx.comp_tex_b_loc, tex_b.?);
                rl.SetShaderValue(fx.composite, fx.comp_params_loc, &params, rl.rl.RL_SHADER_UNIFORM_VEC4);
                rl.rl.rlDisableColorBlend();
                drawFullQuad(tex_a orelse tex_b.?, fw, fh, rl.WHITE);
                rl.EndShaderMode();
                rl.rl.rlEnableColorBlend();
                rl.EndTextureMode();
                st.texture = dest.texture;
            },
            else => {},
        }
    }

    // Honor TouchDesigner-style Display flag if set to a valid TOP node.
    if (graph.display_node) |disp_id| {
        if (self.nodeTexture(disp_id)) |tex| return tex;
    }
    if (graph.outputNodeIndex()) |out_idx| {
        return self.nodeTexture(graph.nodes[out_idx].id);
    }
    return null;
}

test "signal nodes evaluate audio, LFO, math chains, and modulate downstream node parameters" {
    var g: Graph = .{};
    const bass = g.addNode(.sig_audio, 0, 0).?;
    g.nodePtr(bass).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.bass));
    const lfo = g.addNode(.sig_lfo, 0, 100).?;
    g.nodePtr(lfo).?.params[0] = 3; // Square wave -> starts at 1.0
    g.nodePtr(lfo).?.params[1] = 1.0;
    const math = g.addNode(.sig_math, 150, 50).?;
    g.nodePtr(math).?.params[0] = 1; // Multiply
    const glow = g.addNode(.fx_glow, 300, 50).?;
    g.nodePtr(glow).?.params[1] = 0.5; // base intensity
    _ = g.addNode(.output, 450, 50).?;

    try std.testing.expect(g.connect(bass, math, 0));
    try std.testing.expect(g.connect(lfo, math, 1));
    try std.testing.expect(g.connectParamMod(math, glow, 1, 0.5, false));

    var bus: Signals.Bus = .{};
    bus.update(0.05, .{ .bands = .{ 0.8, 0, 0 } });
    var eval: Eval = .{};
    eval.stepSignals(&g, &bus, 0.05);

    const bass_val = eval.nodeSignal(bass);
    const lfo_val = eval.nodeSignal(lfo);
    const math_val = eval.nodeSignal(math);
    try std.testing.expect(bass_val > 0.9);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), lfo_val, 0.001);
    try std.testing.expectApproxEqAbs(bass_val, math_val, 0.001);

    const eff = eval.effectiveParam(&g, g.nodePtr(glow).?, 1);
    try std.testing.expect(eff > 1.5 and eff <= 2.5);
}
