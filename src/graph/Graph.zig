//! Music-focused operator graph (Signals / Visuals / FX & Mix / Output).
//! Zero raylib dependency so DAG invariants, topological sort, cycle rejection,
//! signal patching, and starter patches run headlessly in both test roots.
const std = @import("std");
const rust = @import("../rust.zig");
const Signals = @import("../modular/Signals.zig");

pub const max_nodes: usize = 32;
pub const max_wires: usize = 64;
pub const max_param_mods: usize = 32;
pub const max_params: usize = 8;

pub const PortType = enum(u8) { signal, texture };
pub const Family = enum(u8) { signal, visual, fx, output };

pub const ParamDef = struct {
    id: [:0]const u8,
    label: [:0]const u8,
    min: f32,
    max: f32,
    default: f32,
    is_hue: bool = false,
    /// Non-zero when this parameter selects among discrete choices (0..choice_count-1).
    choice_count: u8 = 0,
};

pub const NodeKind = enum(u8) {
    // Signals (CHOP)
    sig_audio,
    sig_lfo,
    sig_math,
    // Visual generators (TOP)
    vis_scene,
    vis_halo,
    vis_spectrum,
    vis_wave_lines,
    vis_wave_bars,
    vis_bubble,
    vis_marbling,
    // FX & Mix (TOP)
    fx_feedback,
    fx_glow,
    fx_kaleidoscope,
    fx_color_grade,
    fx_chromatic,
    fx_composite,
    // Final sink
    output,

    pub const all = std.enums.values(NodeKind);

    pub fn id(self: NodeKind) [:0]const u8 {
        return @tagName(self);
    }

    pub fn fromId(name: []const u8) ?NodeKind {
        for (all) |k| {
            if (std.mem.eql(u8, k.id(), name)) return k;
        }
        return null;
    }

    pub fn title(self: NodeKind) [:0]const u8 {
        return switch (self) {
            .sig_audio => "Audio Signal",
            .sig_lfo => "LFO",
            .sig_math => "Signal Math",
            .vis_scene => "Scene Layers",
            .vis_halo => "Halo",
            .vis_spectrum => "Spectrum",
            .vis_wave_lines => "Wave Lines",
            .vis_wave_bars => "Wave Bars",
            .vis_bubble => "3D Bubble",
            .vis_marbling => "Marbling",
            .fx_feedback => "Feedback",
            .fx_glow => "Glow",
            .fx_kaleidoscope => "Kaleidoscope",
            .fx_color_grade => "Color Grade",
            .fx_chromatic => "Chromatic",
            .fx_composite => "Composite",
            .output => "Output",
        };
    }

    pub fn family(self: NodeKind) Family {
        return switch (self) {
            .sig_audio, .sig_lfo, .sig_math => .signal,
            .vis_scene, .vis_halo, .vis_spectrum, .vis_wave_lines, .vis_wave_bars, .vis_bubble, .vis_marbling => .visual,
            .fx_feedback, .fx_glow, .fx_kaleidoscope, .fx_color_grade, .fx_chromatic, .fx_composite => .fx,
            .output => .output,
        };
    }

    pub fn inputCount(self: NodeKind) u8 {
        return switch (self) {
            .sig_audio, .sig_lfo => 0,
            .sig_math => 2,
            .vis_scene, .vis_halo, .vis_spectrum, .vis_wave_lines, .vis_wave_bars, .vis_bubble, .vis_marbling => 0,
            .fx_feedback, .fx_glow, .fx_kaleidoscope, .fx_color_grade, .fx_chromatic => 1,
            .fx_composite => 2,
            .output => 1,
        };
    }

    pub fn inputType(self: NodeKind, slot: u8) PortType {
        _ = slot;
        return switch (self) {
            .sig_math => .signal,
            else => .texture,
        };
    }

    pub fn inputName(self: NodeKind, slot: u8) [:0]const u8 {
        return switch (self) {
            .sig_math => if (slot == 0) "A" else "B",
            .fx_composite => if (slot == 0) "Base" else "Over",
            else => "In",
        };
    }

    pub fn outputType(self: NodeKind) ?PortType {
        return switch (self.family()) {
            .signal => .signal,
            .visual, .fx => .texture,
            .output => null,
        };
    }

    pub fn paramDefs(self: NodeKind) []const ParamDef {
        return switch (self) {
            .sig_audio => &.{
                .{ .id = "channel", .label = "Channel", .min = 0, .max = @floatFromInt(Signals.Channel.count - 1), .default = @floatFromInt(@backingInt(Signals.Channel.bass)), .choice_count = @intCast(Signals.Channel.count) },
                .{ .id = "gain", .label = "Gain", .min = 0, .max = 4, .default = 1 },
                .{ .id = "offset", .label = "Offset", .min = -1, .max = 1, .default = 0 },
            },
            .sig_lfo => &.{
                .{ .id = "shape", .label = "Shape", .min = 0, .max = 3, .default = 0, .choice_count = 4 },
                .{ .id = "rate", .label = "Rate (Hz)", .min = 0.05, .max = 8, .default = 0.5 },
                .{ .id = "amp", .label = "Amplitude", .min = 0, .max = 1, .default = 1 },
                .{ .id = "phase", .label = "Phase", .min = 0, .max = 1, .default = 0 },
            },
            .sig_math => &.{
                .{ .id = "op", .label = "Operation", .min = 0, .max = 4, .default = 0, .choice_count = 5 },
                .{ .id = "gain", .label = "Gain", .min = 0, .max = 4, .default = 1 },
                .{ .id = "offset", .label = "Offset", .min = -1, .max = 1, .default = 0 },
            },
            .vis_scene => &.{},
            .vis_halo => &.{
                .{ .id = "radius", .label = "Radius", .min = 40, .max = 260, .default = 115 },
                .{ .id = "depth", .label = "Depth", .min = 0, .max = 220, .default = 55 },
                .{ .id = "spin", .label = "Spin", .min = -1, .max = 1, .default = 0.08 },
                .{ .id = "hue", .label = "Hue", .min = 0, .max = 359, .default = 185, .is_hue = true },
                .{ .id = "sat", .label = "Saturation", .min = 0, .max = 1, .default = 0.6 },
                .{ .id = "val", .label = "Brightness", .min = 0, .max = 1, .default = 0.9 },
            },
            .vis_spectrum => &.{
                .{ .id = "gain", .label = "Gain", .min = 0.2, .max = 10, .default = 3.0 },
                .{ .id = "height", .label = "Height", .min = 20, .max = 300, .default = 100 },
                .{ .id = "hue1", .label = "Tips hue", .min = 0, .max = 359, .default = 185, .is_hue = true },
                .{ .id = "hue2", .label = "Body hue", .min = 0, .max = 359, .default = 215, .is_hue = true },
            },
            .vis_wave_lines => &.{
                .{ .id = "amp", .label = "Amplitude", .min = 0, .max = 100, .default = 60 },
                .{ .id = "hue1", .label = "Primary hue", .min = 0, .max = 359, .default = 190, .is_hue = true },
                .{ .id = "hue2", .label = "Secondary hue", .min = 0, .max = 359, .default = 290, .is_hue = true },
            },
            .vis_wave_bars => &.{
                .{ .id = "amp", .label = "Amplitude", .min = 0, .max = 100, .default = 55 },
                .{ .id = "base_h", .label = "Base height", .min = 0, .max = 100, .default = 16 },
                .{ .id = "decay", .label = "Trail decay", .min = 0.05, .max = 2, .default = 0.6 },
                .{ .id = "hue", .label = "Hue", .min = 0, .max = 359, .default = 260, .is_hue = true },
            },
            .vis_bubble => &.{
                .{ .id = "ring", .label = "Ring radius", .min = 0.1, .max = 8, .default = 3.2 },
                .{ .id = "sphere", .label = "Sphere radius", .min = 0.1, .max = 4, .default = 2.6 },
                .{ .id = "effect", .label = "Audio response", .min = 0.1, .max = 1, .default = 0.5 },
                .{ .id = "hue1", .label = "Primary hue", .min = 0, .max = 359, .default = 195, .is_hue = true },
                .{ .id = "hue2", .label = "Secondary hue", .min = 0, .max = 359, .default = 120, .is_hue = true },
            },
            .vis_marbling => &.{
                .{ .id = "scale", .label = "Scale", .min = 0.5, .max = 2.5, .default = 1.0 },
                .{ .id = "speed", .label = "Flow speed", .min = 0, .max = 2, .default = 0.75 },
                .{ .id = "distortion", .label = "Distortion", .min = 0, .max = 1.5, .default = 0.9 },
                .{ .id = "contours", .label = "Contours", .min = 0, .max = 1, .default = 0.85 },
                .{ .id = "dots", .label = "Dots", .min = 0, .max = 1, .default = 0.35 },
                .{ .id = "grain", .label = "Grain", .min = 0, .max = 0.35, .default = 0.16 },
                .{ .id = "response", .label = "Audio response", .min = 0, .max = 2, .default = 1.0 },
            },
            .fx_feedback => &.{
                .{ .id = "decay", .label = "Decay", .min = 0, .max = 0.98, .default = 0.86 },
                .{ .id = "zoom", .label = "Zoom", .min = 0.9, .max = 1.1, .default = 1.012 },
                .{ .id = "rotate", .label = "Rotate (rad)", .min = -0.15, .max = 0.15, .default = 0.0 },
                .{ .id = "mix", .label = "Mix", .min = 0, .max = 1, .default = 0.85 },
            },
            .fx_glow => &.{
                .{ .id = "threshold", .label = "Threshold", .min = 0, .max = 1, .default = 0.25 },
                .{ .id = "intensity", .label = "Intensity", .min = 0, .max = 2.5, .default = 0.9 },
                .{ .id = "radius", .label = "Radius", .min = 1, .max = 8, .default = 3.5 },
            },
            .fx_kaleidoscope => &.{
                .{ .id = "segments", .label = "Segments", .min = 1, .max = 16, .default = 6 },
                .{ .id = "angle", .label = "Angle", .min = 0, .max = 6.283, .default = 0 },
                .{ .id = "zoom", .label = "Zoom", .min = 0.5, .max = 2, .default = 1.0 },
            },
            .fx_color_grade => &.{
                .{ .id = "hue", .label = "Hue shift", .min = -180, .max = 180, .default = 0 },
                .{ .id = "sat", .label = "Saturation", .min = 0, .max = 2, .default = 1.0 },
                .{ .id = "bright", .label = "Brightness", .min = 0, .max = 2, .default = 1.0 },
                .{ .id = "contrast", .label = "Contrast", .min = 0.5, .max = 2, .default = 1.0 },
            },
            .fx_chromatic => &.{
                .{ .id = "chroma", .label = "Chroma", .min = 0, .max = 0.01, .default = 0.0015 },
                .{ .id = "noise", .label = "Noise", .min = 0, .max = 0.5, .default = 0.0 },
            },
            .fx_composite => &.{
                .{ .id = "mode", .label = "Blend mode", .min = 0, .max = 4, .default = 0, .choice_count = 5 },
                .{ .id = "opacity", .label = "Opacity", .min = 0, .max = 1, .default = 1.0 },
            },
            .output => &.{},
        };
    }

    pub fn choiceLabel(self: NodeKind, param_idx: usize, value: usize) [:0]const u8 {
        return switch (self) {
            .sig_audio => if (param_idx == 0 and value < Signals.Channel.count) Signals.Channel.all[value].label() else "Bass",
            .sig_lfo => if (param_idx == 0) switch (value % 4) {
                0 => "Sine",
                1 => "Tri",
                2 => "Saw",
                else => "Square",
            } else "",
            .sig_math => if (param_idx == 0) switch (value % 5) {
                0 => "Add",
                1 => "Multiply",
                2 => "Max",
                3 => "Mix 50%",
                else => "Invert A",
            } else "",
            .fx_composite => if (param_idx == 0) switch (value % 5) {
                0 => "Over",
                1 => "Add",
                2 => "Screen",
                3 => "Multiply",
                else => "Diff",
            } else "",
            else => "",
        };
    }
};

pub const Node = struct {
    id: u16 = 0,
    kind: NodeKind = .output,
    x: f32 = 0,
    y: f32 = 0,
    params: [max_params]f32 = @splat(0),
    bypass: bool = false,
    /// When true on primary built-in nodes, reads live parameters from host Config.*
    /// so Layers/Looks/Lua/Phase-2 modulation stay seamlessly in sync.
    sync_host: bool = false,

    pub fn init(id: u16, kind: NodeKind, x: f32, y: f32) Node {
        var node: Node = .{ .id = id, .kind = kind, .x = x, .y = y };
        for (kind.paramDefs(), 0..) |def, i| node.params[i] = def.default;
        return node;
    }

    pub fn clampParams(self: *Node) void {
        for (self.kind.paramDefs(), 0..) |def, i| {
            const v = self.params[i];
            self.params[i] = if (std.math.isFinite(v)) std.math.clamp(v, def.min, def.max) else def.default;
        }
    }

    pub fn eql(a: Node, b: Node) bool {
        if (a.id != b.id or a.kind != b.kind or a.x != b.x or a.y != b.y or a.bypass != b.bypass or a.sync_host != b.sync_host) return false;
        const n = a.kind.paramDefs().len;
        return std.mem.eql(f32, a.params[0..n], b.params[0..n]);
    }
};

pub const Wire = struct {
    src_node: u16 = 0,
    dst_node: u16 = 0,
    dst_slot: u8 = 0,

    pub fn eql(a: Wire, b: Wire) bool {
        return a.src_node == b.src_node and a.dst_node == b.dst_node and a.dst_slot == b.dst_slot;
    }
};

pub const ParamMod = struct {
    src_node: u16 = 0,
    dst_node: u16 = 0,
    param_index: u8 = 0,
    amount: f32 = 0.25,
    invert: bool = false,
    enabled: bool = true,

    pub fn clampedAmount(value: f32) f32 {
        return if (std.math.isFinite(value)) std.math.clamp(value, -1.0, 1.0) else 0;
    }

    pub fn eql(a: ParamMod, b: ParamMod) bool {
        return a.src_node == b.src_node and
            a.dst_node == b.dst_node and
            a.param_index == b.param_index and
            a.amount == b.amount and
            a.invert == b.invert and
            a.enabled == b.enabled;
    }
};

pub const PatchKind = enum(u8) {
    default,
    feedback_trails,
    kaleido_ink,
    neon_club,

    pub const all = std.enums.values(PatchKind);

    pub fn name(self: PatchKind) [:0]const u8 {
        return switch (self) {
            .default => "Default Studio",
            .feedback_trails => "Feedback Trails",
            .kaleido_ink => "Kaleido Ink",
            .neon_club => "Neon Club Stack",
        };
    }

    pub fn summary(self: PatchKind) [:0]const u8 {
        return switch (self) {
            .default => "Built-in layers, marbling and chromatic post FX",
            .feedback_trails => "Beat-zoomed halo trails with reactive glow",
            .kaleido_ink => "LFO-spun kaleidoscope ink with bass hue grade",
            .neon_club => "Halo + 3D bubble blended into trails and glow",
        };
    }
};

pub const Graph = struct {
    nodes: [max_nodes]Node = @splat(.{}),
    node_count: usize = 0,
    wires: [max_wires]Wire = @splat(.{}),
    wire_count: usize = 0,
    param_mods: [max_param_mods]ParamMod = @splat(.{}),
    param_mod_count: usize = 0,
    next_id: u16 = 1,
    /// Optional Display flag (like TouchDesigner's blue Display flag) to preview any TOP node.
    display_node: ?u16 = null,

    pub fn eql(a: *const Graph, b: *const Graph) bool {
        if (a.node_count != b.node_count or a.wire_count != b.wire_count or a.param_mod_count != b.param_mod_count or a.display_node != b.display_node) return false;
        for (a.nodes[0..a.node_count], b.nodes[0..b.node_count]) |na, nb| if (!na.eql(nb)) return false;
        for (a.wires[0..a.wire_count], b.wires[0..b.wire_count]) |wa, wb| if (!wa.eql(wb)) return false;
        for (a.param_mods[0..a.param_mod_count], b.param_mods[0..b.param_mod_count]) |ma, mb| if (!ma.eql(mb)) return false;
        return true;
    }

    pub fn findById(self: *const Graph, id: u16) ?usize {
        for (self.nodes[0..self.node_count], 0..) |node, i| {
            if (node.id == id) return i;
        }
        return null;
    }

    pub fn nodePtr(self: *Graph, id: u16) ?*Node {
        const idx = self.findById(id) orelse return null;
        return &self.nodes[idx];
    }

    pub fn outputNodeIndex(self: *const Graph) ?usize {
        for (self.nodes[0..self.node_count], 0..) |node, i| {
            if (node.kind == .output) return i;
        }
        return null;
    }

    fn allocId(self: *Graph) ?u16 {
        var attempts: usize = 0;
        while (attempts < 65535) : (attempts += 1) {
            const candidate = if (self.next_id == 0) @as(u16, 1) else self.next_id;
            self.next_id = candidate +% 1;
            if (self.next_id == 0) self.next_id = 1;
            if (self.findById(candidate) == null) return candidate;
        }
        return null;
    }

    pub fn addNode(self: *Graph, kind: NodeKind, x: f32, y: f32) ?u16 {
        if (self.node_count >= max_nodes) return null;
        // Keep a single Output sink per graph.
        if (kind == .output and self.outputNodeIndex() != null) return null;
        const id = self.allocId() orelse return null;
        self.nodes[self.node_count] = Node.init(id, kind, x, y);
        self.node_count += 1;
        return id;
    }

    /// Splice a single-input effect into the final wire as one undoable edit.
    /// Stage the change so capacity or validation failures leave the patch intact.
    pub fn insertOutputEffect(self: *Graph, kind: NodeKind, spacing: f32) ?u16 {
        if (kind.family() != .fx or kind.inputCount() != 1) return null;
        const index = self.outputNodeIndex() orelse return null;
        const output = self.nodes[index];
        const source = self.inputSource(output.id, 0) orelse return null;
        var next = self.*;
        const effect = next.addNode(kind, output.x, output.y) orelse return null;
        if (!next.connect(source, effect, 0) or !next.connect(effect, output.id, 0)) return null;
        next.nodes[index].x += spacing;
        next.display_node = null;
        self.* = next;
        return effect;
    }

    pub fn duplicateNode(self: *Graph, id: u16) ?u16 {
        const idx = self.findById(id) orelse return null;
        const src = self.nodes[idx];
        if (src.kind == .output) return null;
        const copy_id = self.addNode(src.kind, src.x + 36, src.y + 36) orelse return null;
        const dst = self.nodePtr(copy_id).?;
        dst.params = src.params;
        dst.bypass = src.bypass;
        dst.sync_host = false;
        return copy_id;
    }

    pub fn removeNode(self: *Graph, id: u16) bool {
        const idx = self.findById(id) orelse return false;
        // Never allow removing the Output sink.
        if (self.nodes[idx].kind == .output) return false;
        if (idx + 1 < self.node_count) {
            std.mem.copyForwards(Node, self.nodes[idx .. self.node_count - 1], self.nodes[idx + 1 .. self.node_count]);
        }
        self.node_count -= 1;

        var wi: usize = 0;
        while (wi < self.wire_count) {
            const w = self.wires[wi];
            if (w.src_node == id or w.dst_node == id) {
                self.removeWireAt(wi);
            } else {
                wi += 1;
            }
        }
        var mi: usize = 0;
        while (mi < self.param_mod_count) {
            const m = self.param_mods[mi];
            if (m.src_node == id or m.dst_node == id) {
                self.removeParamModAt(mi);
            } else {
                mi += 1;
            }
        }
        if (self.display_node == id) self.display_node = null;
        return true;
    }

    pub fn removeWireAt(self: *Graph, index: usize) void {
        if (index >= self.wire_count) return;
        if (index + 1 < self.wire_count) {
            std.mem.copyForwards(Wire, self.wires[index .. self.wire_count - 1], self.wires[index + 1 .. self.wire_count]);
        }
        self.wire_count -= 1;
    }

    pub fn disconnect(self: *Graph, dst_node: u16, dst_slot: u8) bool {
        for (self.wires[0..self.wire_count], 0..) |w, i| {
            if (w.dst_node == dst_node and w.dst_slot == dst_slot) {
                self.removeWireAt(i);
                return true;
            }
        }
        return false;
    }

    pub fn inputSource(self: *const Graph, dst_node: u16, dst_slot: u8) ?u16 {
        for (self.wires[0..self.wire_count]) |w| {
            if (w.dst_node == dst_node and w.dst_slot == dst_slot) return w.src_node;
        }
        return null;
    }

    /// True if `target` is reachable from `start` via existing wires or param mods.
    fn reaches(self: *const Graph, start: u16, target: u16) bool {
        if (start == target) return true;
        var visited: [max_nodes]bool = @splat(false);
        var stack: [max_nodes]u16 = undefined;
        var sp: usize = 0;
        visited[self.findById(start) orelse return false] = true;
        stack[sp] = start;
        sp += 1;
        while (sp > 0) {
            sp -= 1;
            const cur = stack[sp];
            for (self.wires[0..self.wire_count]) |w| {
                if (w.src_node != cur) continue;
                if (w.dst_node == target) return true;
                const idx = self.findById(w.dst_node) orelse continue;
                if (!visited[idx]) {
                    visited[idx] = true;
                    stack[sp] = w.dst_node;
                    sp += 1;
                }
            }
            for (self.param_mods[0..self.param_mod_count]) |m| {
                if (m.src_node != cur) continue;
                if (m.dst_node == target) return true;
                const idx = self.findById(m.dst_node) orelse continue;
                if (!visited[idx]) {
                    visited[idx] = true;
                    stack[sp] = m.dst_node;
                    sp += 1;
                }
            }
        }
        return false;
    }

    pub fn connect(self: *Graph, src_node: u16, dst_node: u16, dst_slot: u8) bool {
        if (src_node == dst_node) return false;
        const src_idx = self.findById(src_node) orelse return false;
        const dst_idx = self.findById(dst_node) orelse return false;
        const src_kind = self.nodes[src_idx].kind;
        const dst_kind = self.nodes[dst_idx].kind;
        if (dst_slot >= dst_kind.inputCount()) return false;
        const out_type = src_kind.outputType() orelse return false;
        if (out_type != dst_kind.inputType(dst_slot)) return false;
        // Adding edge src -> dst creates a cycle iff dst already reaches src.
        if (self.reaches(dst_node, src_node)) return false;

        // Replace existing wire into this slot in place if one exists.
        for (self.wires[0..self.wire_count]) |*w| {
            if (w.dst_node == dst_node and w.dst_slot == dst_slot) {
                w.src_node = src_node;
                return true;
            }
        }
        if (self.wire_count >= max_wires) return false;
        self.wires[self.wire_count] = .{ .src_node = src_node, .dst_node = dst_node, .dst_slot = dst_slot };
        self.wire_count += 1;
        return true;
    }

    pub fn removeParamModAt(self: *Graph, index: usize) void {
        if (index >= self.param_mod_count) return;
        if (index + 1 < self.param_mod_count) {
            std.mem.copyForwards(ParamMod, self.param_mods[index .. self.param_mod_count - 1], self.param_mods[index + 1 .. self.param_mod_count]);
        }
        self.param_mod_count -= 1;
    }

    pub fn removeParamModsFor(self: *Graph, dst_node: u16, param_index: u8) void {
        var i: usize = 0;
        while (i < self.param_mod_count) {
            const m = self.param_mods[i];
            if (m.dst_node == dst_node and m.param_index == param_index) {
                self.removeParamModAt(i);
            } else {
                i += 1;
            }
        }
    }

    pub fn connectParamMod(self: *Graph, src_node: u16, dst_node: u16, param_index: u8, amount: f32, invert: bool) bool {
        if (src_node == dst_node) return false;
        const src_idx = self.findById(src_node) orelse return false;
        const dst_idx = self.findById(dst_node) orelse return false;
        if (self.nodes[src_idx].kind.outputType() != .signal) return false;
        if (self.nodes[dst_idx].sync_host or param_index >= self.nodes[dst_idx].kind.paramDefs().len) return false;
        if (self.reaches(dst_node, src_node)) return false;

        const clamped = ParamMod.clampedAmount(amount);
        for (self.param_mods[0..self.param_mod_count]) |*m| {
            if (m.src_node == src_node and m.dst_node == dst_node and m.param_index == param_index) {
                m.amount = clamped;
                m.invert = invert;
                m.enabled = true;
                return true;
            }
        }
        if (self.param_mod_count >= max_param_mods) return false;
        self.param_mods[self.param_mod_count] = .{
            .src_node = src_node,
            .dst_node = dst_node,
            .param_index = param_index,
            .amount = clamped,
            .invert = invert,
            .enabled = true,
        };
        self.param_mod_count += 1;
        return true;
    }

    /// Computes topological node indices (Kahn's algorithm) across wires and param_mods.
    pub fn topologicalOrder(self: *const Graph, out: *[max_nodes]usize) usize {
        if (!rust.enabled) return self.referenceOrder(out);
        var edges: [max_nodes]u32 = @splat(0);
        inline for (.{ self.wires[0..self.wire_count], self.param_mods[0..self.param_mod_count] }) |links| {
            for (links) |link| {
                const src = self.findById(link.src_node) orelse continue;
                const dst = self.findById(link.dst_node) orelse continue;
                edges[src] |= @as(u32, 1) << @intCast(dst);
            }
        }
        out.* = @splat(0);
        return rust.zs_order(&edges, self.node_count, out);
    }

    fn referenceOrder(self: *const Graph, out: *[max_nodes]usize) usize {
        const n = self.node_count;
        var indegree: [max_nodes]u16 = @splat(0);
        var adj: [max_nodes][max_nodes]bool = @splat(@splat(false));

        for (self.wires[0..self.wire_count]) |w| {
            const s = self.findById(w.src_node) orelse continue;
            const d = self.findById(w.dst_node) orelse continue;
            if (!adj[s][d]) {
                adj[s][d] = true;
                indegree[d] += 1;
            }
        }
        for (self.param_mods[0..self.param_mod_count]) |m| {
            const s = self.findById(m.src_node) orelse continue;
            const d = self.findById(m.dst_node) orelse continue;
            if (!adj[s][d]) {
                adj[s][d] = true;
                indegree[d] += 1;
            }
        }

        var queue: [max_nodes]usize = undefined;
        var head: usize = 0;
        var tail: usize = 0;
        for (0..n) |i| {
            if (indegree[i] == 0) {
                queue[tail] = i;
                tail += 1;
            }
        }
        var count: usize = 0;
        while (head < tail) {
            const u = queue[head];
            head += 1;
            out[count] = u;
            count += 1;
            for (0..n) |v| {
                if (!adj[u][v]) continue;
                indegree[v] -= 1;
                if (indegree[v] == 0) {
                    queue[tail] = v;
                    tail += 1;
                }
            }
        }
        return count;
    }

    /// Default studio graph matching the built-in scene + marbling + chromatic pipeline.
    pub fn defaultGraph() Graph {
        var g: Graph = .{};
        const bass = g.addNode(.sig_audio, 60, 60).?;
        g.nodePtr(bass).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.bass));

        const pulse = g.addNode(.sig_audio, 60, 210).?;
        g.nodePtr(pulse).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.pulse));

        const marbling = g.addNode(.vis_marbling, 300, 60).?;
        g.nodePtr(marbling).?.sync_host = true;

        const scene = g.addNode(.vis_scene, 300, 220).?;

        const comp = g.addNode(.fx_composite, 550, 140).?;
        const chroma = g.addNode(.fx_chromatic, 790, 140).?;
        g.nodePtr(chroma).?.sync_host = true;

        const out = g.addNode(.output, 1030, 140).?;

        _ = g.connect(marbling, comp, 0);
        _ = g.connect(scene, comp, 1);
        _ = g.connect(comp, chroma, 0);
        _ = g.connect(chroma, out, 0);
        return g;
    }

    pub fn starterPatch(kind: PatchKind) Graph {
        return switch (kind) {
            .default => defaultGraph(),
            .feedback_trails => blk: {
                var g: Graph = .{};
                const bass = g.addNode(.sig_audio, 50, 60).?;
                g.nodePtr(bass).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.bass));
                const pulse = g.addNode(.sig_audio, 50, 210).?;
                g.nodePtr(pulse).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.pulse));

                const halo = g.addNode(.vis_halo, 280, 120).?;
                g.nodePtr(halo).?.params[0] = 120; // radius
                g.nodePtr(halo).?.params[1] = 85; // depth
                g.nodePtr(halo).?.params[3] = 185; // hue

                const fb = g.addNode(.fx_feedback, 520, 120).?;
                g.nodePtr(fb).?.params[0] = 0.89; // decay
                g.nodePtr(fb).?.params[1] = 1.015; // zoom
                g.nodePtr(fb).?.params[2] = 0.015; // rotate
                g.nodePtr(fb).?.params[3] = 0.9; // mix

                const glow = g.addNode(.fx_glow, 760, 120).?;
                g.nodePtr(glow).?.params[0] = 0.2;
                g.nodePtr(glow).?.params[1] = 1.1;
                g.nodePtr(glow).?.params[2] = 4.0;

                const chroma = g.addNode(.fx_chromatic, 1000, 120).?;
                g.nodePtr(chroma).?.params[0] = 0.002;

                const out = g.addNode(.output, 1240, 120).?;

                _ = g.connect(halo, fb, 0);
                _ = g.connect(fb, glow, 0);
                _ = g.connect(glow, chroma, 0);
                _ = g.connect(chroma, out, 0);
                _ = g.connectParamMod(pulse, fb, 1, 0.22, false); // Beat -> Feedback zoom
                _ = g.connectParamMod(bass, glow, 1, 0.45, false); // Bass -> Glow intensity
                _ = g.connectParamMod(bass, halo, 3, 0.2, false); // Bass -> Halo hue
                break :blk g;
            },
            .kaleido_ink => blk: {
                var g: Graph = .{};
                const lfo = g.addNode(.sig_lfo, 50, 60).?;
                g.nodePtr(lfo).?.params[1] = 0.14; // slow spin
                const bass = g.addNode(.sig_audio, 50, 210).?;
                g.nodePtr(bass).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.bass));

                const ink = g.addNode(.vis_marbling, 290, 120).?;
                g.nodePtr(ink).?.params[2] = 1.15; // distortion
                g.nodePtr(ink).?.params[4] = 0.45; // dots

                const kal = g.addNode(.fx_kaleidoscope, 530, 120).?;
                g.nodePtr(kal).?.params[0] = 6; // 6 segments
                g.nodePtr(kal).?.params[2] = 1.1;

                const grade = g.addNode(.fx_color_grade, 770, 120).?;
                g.nodePtr(grade).?.params[1] = 1.35; // saturation
                g.nodePtr(grade).?.params[3] = 1.25; // contrast

                const out = g.addNode(.output, 1010, 120).?;

                _ = g.connect(ink, kal, 0);
                _ = g.connect(kal, grade, 0);
                _ = g.connect(grade, out, 0);
                _ = g.connectParamMod(lfo, kal, 1, 1.0, false); // LFO -> Kaleidoscope angle
                _ = g.connectParamMod(bass, grade, 0, 0.35, false); // Bass -> Hue shift
                break :blk g;
            },
            .neon_club => blk: {
                var g: Graph = .{};
                const bass = g.addNode(.sig_audio, 40, 60).?;
                g.nodePtr(bass).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.bass));
                const pulse = g.addNode(.sig_audio, 40, 220).?;
                g.nodePtr(pulse).?.params[0] = @floatFromInt(@backingInt(Signals.Channel.pulse));

                const halo = g.addNode(.vis_halo, 260, 60).?;
                g.nodePtr(halo).?.params[3] = 300; // magenta halo
                g.nodePtr(halo).?.params[4] = 0.8;
                const bubble = g.addNode(.vis_bubble, 260, 230).?;
                g.nodePtr(bubble).?.params[3] = 185; // cyan bubble

                const mix = g.addNode(.fx_composite, 500, 140).?;
                g.nodePtr(mix).?.params[0] = 1; // Additive
                g.nodePtr(mix).?.params[1] = 0.95;

                const fb = g.addNode(.fx_feedback, 730, 140).?;
                g.nodePtr(fb).?.params[0] = 0.82;
                g.nodePtr(fb).?.params[1] = 1.018;
                g.nodePtr(fb).?.params[3] = 0.8;

                const glow = g.addNode(.fx_glow, 960, 140).?;
                g.nodePtr(glow).?.params[0] = 0.22;
                g.nodePtr(glow).?.params[1] = 1.25;
                g.nodePtr(glow).?.params[2] = 4.5;

                const out = g.addNode(.output, 1190, 140).?;

                _ = g.connect(halo, mix, 0);
                _ = g.connect(bubble, mix, 1);
                _ = g.connect(mix, fb, 0);
                _ = g.connect(fb, glow, 0);
                _ = g.connect(glow, out, 0);
                _ = g.connectParamMod(pulse, glow, 1, 0.4, false);
                _ = g.connectParamMod(bass, bubble, 1, 0.25, false);
                break :blk g;
            },
        };
    }
};

pub var active: Graph = Graph.defaultGraph();

test "graph enforces port types, rejects cycles, cleans up on node removal, and sorts topologically" {
    var g: Graph = .{};
    const sig = g.addNode(.sig_audio, 0, 0).?;
    const halo = g.addNode(.vis_halo, 100, 0).?;
    const glow = g.addNode(.fx_glow, 200, 0).?;
    const fb = g.addNode(.fx_feedback, 300, 0).?;
    const out = g.addNode(.output, 400, 0).?;

    // Type mismatch: signal cannot plug into texture input.
    try std.testing.expect(!g.connect(sig, glow, 0));
    // Valid texture chain.
    try std.testing.expect(g.connect(halo, glow, 0));
    try std.testing.expect(g.connect(glow, fb, 0));
    try std.testing.expect(g.connect(fb, out, 0));
    // Cycle rejection: fb -> glow would cycle.
    try std.testing.expect(!g.connect(fb, glow, 0));
    // Self-connection rejected.
    try std.testing.expect(!g.connect(glow, glow, 0));
    // Valid signal -> node param modulation.
    try std.testing.expect(g.connectParamMod(sig, glow, 1, 0.5, false));
    // Texture node cannot modulate a parameter.
    try std.testing.expect(!g.connectParamMod(halo, glow, 1, 0.5, false));

    var order: [max_nodes]usize = undefined;
    const count = g.topologicalOrder(&order);
    try std.testing.expectEqual(g.node_count, count);

    var pos: [max_nodes]usize = undefined;
    for (order[0..count], 0..) |node_idx, rank| pos[node_idx] = rank;
    try std.testing.expect(pos[g.findById(halo).?] < pos[g.findById(glow).?]);
    try std.testing.expect(pos[g.findById(sig).?] < pos[g.findById(glow).?]);
    try std.testing.expect(pos[g.findById(glow).?] < pos[g.findById(fb).?]);
    try std.testing.expect(pos[g.findById(fb).?] < pos[g.findById(out).?]);

    // Removing Output sink is forbidden.
    try std.testing.expect(!g.removeNode(out));
    // Duplicating a non-output node copies parameters independently; Output cannot be duplicated.
    try std.testing.expectEqual(@as(?u16, null), g.duplicateNode(out));
    const glow_copy = g.duplicateNode(glow).?;
    try std.testing.expect(glow_copy != glow);
    try std.testing.expectEqual(NodeKind.fx_glow, g.nodePtr(glow_copy).?.kind);
    try std.testing.expect(!g.nodePtr(glow_copy).?.sync_host);
    try std.testing.expect(g.removeNode(glow_copy));
    // Removing glow removes incident wires and param_mods cleanly.
    try std.testing.expect(g.removeNode(glow));
    try std.testing.expectEqual(@as(usize, 0), g.param_mod_count);
    try std.testing.expectEqual(@as(usize, 1), g.wire_count); // only fb -> out remains
}

test "all starter patches are acyclic, have one Output sink, and round-trip NodeKind IDs" {
    for (NodeKind.all) |k| {
        try std.testing.expectEqual(k, NodeKind.fromId(k.id()).?);
    }
    for (PatchKind.all) |patch| {
        const g = Graph.starterPatch(patch);
        try std.testing.expect(g.outputNodeIndex() != null);
        var order: [max_nodes]usize = undefined;
        try std.testing.expectEqual(g.node_count, g.topologicalOrder(&order));
        for (g.nodes[0..g.node_count]) |node| {
            for (node.kind.paramDefs(), 0..) |def, i| {
                try std.testing.expect(node.params[i] >= def.min and node.params[i] <= def.max);
            }
        }
    }
}

test "insert FX preserves upstream connections and switches View back to Output" {
    var graph = Graph.defaultGraph();
    const output = graph.nodes[graph.outputNodeIndex().?];
    const source = graph.inputSource(output.id, 0).?;
    graph.display_node = source;
    const original = graph;
    const effect = graph.insertOutputEffect(.fx_glow, 224).?;
    try std.testing.expectEqual(effect, graph.inputSource(output.id, 0).?);
    try std.testing.expectEqual(source, graph.inputSource(effect, 0).?);
    try std.testing.expectEqual(output.x, graph.nodePtr(effect).?.x);
    try std.testing.expectEqual(output.x + 224, graph.nodePtr(output.id).?.x);
    try std.testing.expect(graph.display_node == null);
    try std.testing.expectEqual(original.wire_count + 1, graph.wire_count);
    try std.testing.expectEqual(original.inputSource(source, 0), graph.inputSource(source, 0));
    try std.testing.expect(graph.insertOutputEffect(.fx_composite, 224) == null);
    while (graph.node_count < max_nodes) _ = graph.addNode(.sig_audio, 0, 0);
    const full = graph;
    try std.testing.expect(graph.insertOutputEffect(.fx_glow, 224) == null);
    try std.testing.expect(graph.eql(&full));
    graph = .{};
    _ = graph.addNode(.output, 0, 0);
    const empty = graph;
    try std.testing.expect(graph.insertOutputEffect(.fx_glow, 224) == null);
    try std.testing.expect(graph.eql(&empty));
}

test "Rust preserves Zig evaluation order with duplicate links, cycles and sparse ids" {
    if (!rust.enabled) return error.SkipZigTest;
    var g: Graph = .{ .node_count = max_nodes };
    for (&g.nodes, 0..) |*node, i| node.id = @intCast(3 * i + 1);
    var seed: u32 = 1;
    for (0..256) |i| {
        seed = seed *% 1664525 +% 1013904223;
        const src = g.nodes[(seed >> 8) % max_nodes].id;
        const dst = g.nodes[(seed >> 16) % max_nodes].id;
        g.wires[i % max_wires] = .{ .src_node = src, .dst_node = dst };
        g.wire_count = @min(i + 1, max_wires);
        g.param_mods[i % max_param_mods] = .{ .src_node = src, .dst_node = dst };
        g.param_mod_count = @min(i + 1, max_param_mods);
        var a: [max_nodes]usize = undefined;
        var b: [max_nodes]usize = undefined;
        const n = g.topologicalOrder(&a);
        const expected = g.referenceOrder(&b);
        try std.testing.expectEqualSlices(usize, b[0..expected], a[0..n]);
    }
}
