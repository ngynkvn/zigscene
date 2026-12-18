//! Versioned visual presets and user color swatches. All writes replace atomically.
const std = @import("std");
const builtin = @import("builtin");
const settings = @import("../scripting/settings.zig");
const State = @import("State.zig");
const Scene = @import("../scripting/Scene.zig");
const Signals = @import("../modular/Signals.zig");
const Modulation = @import("../modular/Modulation.zig");
const GraphMod = @import("../graph/Graph.zig");
const allocator = @import("../core/memory.zig").allocator;
pub const capacity = 24;
pub const cue_count = 4;
// Full 24-look libraries with routed graphs exceed 512 KiB. Leave room for
// escaped scene paths and parameters while bounding native startup reads.
const file_limit = 4 * 1024 * 1024;
const Pair = struct { name: []const u8, value: f64 };
const ModRecord = struct { channel: []const u8, target: []const u8, amount: f64, invert: bool = false, enabled: bool = true };
const LfoRecord = struct { shape: Signals.LfoShape = .sine, rate_hz: f64 = 0.5 };
const EnvRecord = struct { source: Signals.EnvelopeSource = .bass, gain: f64 = 1.6, attack: f64 = 0.02, release: f64 = 0.22 };
const NodeRecord = struct {
    id: u16,
    kind: []const u8,
    x: f64 = 0,
    y: f64 = 0,
    params: []const f64 = &.{},
    bypass: bool = false,
    sync_host: bool = false,
};
const WireRecord = struct { src: u16, dst: u16, slot: u8 = 0 };
const GraphModRecord = struct { src: u16, dst: u16, param: u8, amount: f64, invert: bool = false, enabled: bool = true };
const GraphRecord = struct {
    nodes: []const NodeRecord = &.{},
    wires: []const WireRecord = &.{},
    param_mods: []const GraphModRecord = &.{},
    display_node: ?u16 = null,
};
const Record = struct {
    name: []const u8,
    scene: []const u8 = "",
    example: ?Scene.Example = null,
    values: []const Pair,
    params: []const Pair = &.{},
    modulations: []const ModRecord = &.{},
    lfos: ?[2]LfoRecord = null,
    envelopes: ?[2]EnvRecord = null,
    graph: ?GraphRecord = null,
};
const Document = struct {
    version: u32 = 2,
    presets: []const Record,
    swatches: [8][3]f32 = initial_swatches,
    cues: [cue_count]?[]const u8 = @splat(null),
};
const initial_swatches = [8][3]f32{ .{ 190, 0.8, 1 }, .{ 280, 0.7, 1 }, .{ 20, 0.85, 1 }, .{ 140, 0.7, 0.9 }, .{ 330, 0.6, 1 }, .{ 55, 0.8, 1 }, .{ 220, 0.7, 0.8 }, .{ 0, 0, 1 } };

pub const Preset = struct {
    name_buffer: [64]u8 = @splat(0),
    path_buffer: [4096]u8 = @splat(0),
    example: ?Scene.Example = null,
    values: State.Values = @splat(0),
    param_ids: [16][48]u8 = @splat(@splat(0)),
    param_values: [16]f32 = @splat(0),
    param_count: usize = 0,
    modulations: Modulation.Snapshot = .{},
    graph: GraphMod.Graph = GraphMod.Graph.defaultGraph(),

    pub fn name(self: *const Preset) [:0]const u8 {
        return std.mem.span(@as([*:0]const u8, @ptrCast(&self.name_buffer)));
    }
    fn path(self: *const Preset) [:0]const u8 {
        return std.mem.span(@as([*:0]const u8, @ptrCast(&self.path_buffer)));
    }

    pub fn capture(scene: *Scene, name_text: []const u8) !Preset {
        const label = std.mem.trim(u8, name_text, " \t\r\n");
        if (label.len == 0 or label.len >= 64 or std.mem.indexOfScalar(u8, label, 0) != null) return error.InvalidName;
        const snap = State.Snapshot.capture(scene);
        var result: Preset = .{ .values = snap.values, .example = scene.example, .modulations = snap.modulations, .graph = snap.graph };
        @memcpy(result.name_buffer[0..label.len], label);
        if (scene.path().len > 0) {
            if (builtin.os.tag == .emscripten) return error.SceneUnavailable;
            const io = std.Io.Threaded.global_single_threaded.io();
            const resolved = try std.Io.Dir.cwd().realPathFileAlloc(io, scene.path(), allocator);
            defer allocator.free(resolved);
            if (resolved.len >= result.path_buffer.len) return error.PathTooLong;
            @memcpy(result.path_buffer[0..resolved.len], resolved);
        }
        for (scene.params(), 0..) |param, i| {
            result.param_ids[i] = param.id;
            result.param_values[i] = param.value;
            result.param_count += 1;
        }
        return result;
    }

    pub fn apply(self: *const Preset, scene: *Scene) !void {
        State.history.record(scene);
        const original = settings.snapshot();
        const original_previous = scene.previous;
        const original_modulations = Modulation.matrix.snapshot(&Signals.bus);
        const original_graph = GraphMod.active;
        // Setup must see the saved baseline too, not the outgoing look.
        for (settings.entries, self.values, 0..) |entry, value, i| {
            if (!entry.visual()) continue;
            if (scene.owned[i]) scene.previous[i] = value else entry.set(value);
        }
        errdefer {
            for (settings.entries, original) |entry, value| entry.set(value.value);
            scene.previous = original_previous;
            Modulation.matrix.applySnapshot(&Signals.bus, &original_modulations);
            GraphMod.active = original_graph;
        }
        // The scene loader retains its VM on compile/read failure. Retain its
        // reference as well so a failed preset cannot change future reloads.
        if (self.path().len > 0 or self.example != null) {
            const old_path = scene.path_buffer;
            const old_example = scene.example;
            const old_hash = scene.last_hash;
            const revision = scene.revision;
            if (self.example) |example| scene.loadExample(example) else scene.loadFile(self.path());
            if (scene.revision == revision) {
                scene.path_buffer = old_path;
                scene.example = old_example;
                scene.last_hash = old_hash;
                return error.SceneUnavailable;
            }
        } else scene.unload();
        for (settings.entries, self.values, 0..) |entry, value, i| {
            if (!entry.visual()) continue;
            if (scene.owned[i]) scene.previous[i] = value else entry.set(value);
        }
        for (scene.params()) |*param| {
            for (0..self.param_count) |i| {
                if (std.mem.eql(u8, std.mem.sliceTo(&param.id, 0), std.mem.sliceTo(&self.param_ids[i], 0))) {
                    param.value = std.math.clamp(self.param_values[i], param.min, param.max);
                    break;
                }
            }
        }
        Modulation.matrix.applySnapshot(&Signals.bus, &self.modulations);
        GraphMod.active = self.graph;
        State.history.revision = scene.revision;
        State.history.record(scene);
    }
};

pub const Store = struct {
    items: [capacity]Preset = undefined,
    len: usize = 0,
    swatches: [8][3]f32 = initial_swatches,
    cues: [cue_count]?usize = @splat(null),

    pub fn find(self: *const Store, label: []const u8) ?usize {
        for (self.items[0..self.len], 0..) |*item, i| {
            if (std.mem.eql(u8, item.name(), label)) return i;
        }
        return null;
    }

    pub fn put(self: *Store, preset: Preset, replace: bool) !usize {
        if (self.find(preset.name())) |i| {
            if (!replace) return error.NameExists;
            self.items[i] = preset;
            return i;
        }
        if (self.len == capacity) return error.LibraryFull;
        self.items[self.len] = preset;
        self.len += 1;
        return self.len - 1;
    }

    pub fn remove(self: *Store, index: usize) !void {
        if (index >= self.len) return error.OutOfBounds;
        std.mem.copyForwards(Preset, self.items[index .. self.len - 1], self.items[index + 1 .. self.len]);
        self.len -= 1;
        for (&self.cues) |*cue| {
            if (cue.*) |assigned| {
                if (assigned == index) cue.* = null else if (assigned > index) cue.* = assigned - 1;
            }
        }
    }

    pub fn encode(self: *const Store, gpa: std.mem.Allocator) ![]u8 {
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const scratch = arena.allocator();
        const records = try scratch.alloc(Record, self.len);
        for (self.items[0..self.len], 0..) |*item, index| {
            var values = try scratch.alloc(Pair, settings.entries.len);
            var count: usize = 0;
            for (settings.entries, item.values) |entry, value| {
                if (!entry.visual()) continue;
                values[count] = .{ .name = entry.name, .value = value };
                count += 1;
            }
            const params = try scratch.alloc(Pair, item.param_count);
            for (0..item.param_count) |i| params[i] = .{ .name = std.mem.sliceTo(&item.param_ids[i], 0), .value = item.param_values[i] };
            const mod_count = @min(item.modulations.len, Modulation.max_routes);
            var mods = try scratch.alloc(ModRecord, mod_count);
            var valid_mods: usize = 0;
            for (item.modulations.routes[0..mod_count]) |route| {
                if (!Modulation.Matrix.isModifiableTarget(route.target)) continue;
                mods[valid_mods] = .{
                    .channel = route.channel.id(),
                    .target = settings.entries[route.target].name,
                    .amount = route.amount,
                    .invert = route.invert,
                    .enabled = route.enabled,
                };
                valid_mods += 1;
            }
            const default_sig: Signals.ConfigSnapshot = .{};
            const has_sig = !item.modulations.signals.eql(default_sig);
            var lfos: ?[2]LfoRecord = null;
            var envs: ?[2]EnvRecord = null;
            if (has_sig) {
                lfos = .{
                    .{ .shape = item.modulations.signals.lfos[0].shape, .rate_hz = item.modulations.signals.lfos[0].rate_hz },
                    .{ .shape = item.modulations.signals.lfos[1].shape, .rate_hz = item.modulations.signals.lfos[1].rate_hz },
                };
                envs = .{
                    .{ .source = item.modulations.signals.envelopes[0].source, .gain = item.modulations.signals.envelopes[0].gain, .attack = item.modulations.signals.envelopes[0].attack, .release = item.modulations.signals.envelopes[0].release },
                    .{ .source = item.modulations.signals.envelopes[1].source, .gain = item.modulations.signals.envelopes[1].gain, .attack = item.modulations.signals.envelopes[1].attack, .release = item.modulations.signals.envelopes[1].release },
                };
            }
            const default_graph = GraphMod.Graph.defaultGraph();
            var graph_rec: ?GraphRecord = null;
            if (!item.graph.eql(&default_graph)) {
                const nodes = try scratch.alloc(NodeRecord, item.graph.node_count);
                for (item.graph.nodes[0..item.graph.node_count], 0..) |node, ni| {
                    const pcount = node.kind.paramDefs().len;
                    const pvals = try scratch.alloc(f64, pcount);
                    for (0..pcount) |pi| pvals[pi] = node.params[pi];
                    nodes[ni] = .{
                        .id = node.id,
                        .kind = node.kind.id(),
                        .x = node.x,
                        .y = node.y,
                        .params = pvals,
                        .bypass = node.bypass,
                        .sync_host = node.sync_host,
                    };
                }
                const wires = try scratch.alloc(WireRecord, item.graph.wire_count);
                for (item.graph.wires[0..item.graph.wire_count], 0..) |w, wi| {
                    wires[wi] = .{ .src = w.src_node, .dst = w.dst_node, .slot = w.dst_slot };
                }
                const gmods = try scratch.alloc(GraphModRecord, item.graph.param_mod_count);
                for (item.graph.param_mods[0..item.graph.param_mod_count], 0..) |m, mi| {
                    gmods[mi] = .{ .src = m.src_node, .dst = m.dst_node, .param = m.param_index, .amount = m.amount, .invert = m.invert, .enabled = m.enabled };
                }
                graph_rec = .{
                    .nodes = nodes,
                    .wires = wires,
                    .param_mods = gmods,
                    .display_node = item.graph.display_node,
                };
            }
            records[index] = .{
                .name = item.name(),
                .scene = item.path(),
                .example = item.example,
                .values = values[0..count],
                .params = params,
                .modulations = mods[0..valid_mods],
                .lfos = lfos,
                .envelopes = envs,
                .graph = graph_rec,
            };
        }
        var doc: Document = .{ .presets = records, .swatches = self.swatches };
        for (self.cues, &doc.cues) |cue, *label| {
            if (cue) |index| label.* = self.items[index].name();
        }
        return std.json.Stringify.valueAlloc(gpa, doc, .{ .whitespace = .indent_2 });
    }

    pub fn decode(self: *Store, source: []const u8) !void {
        const parsed = try std.json.parseFromSlice(Document, allocator, source, .{ .ignore_unknown_fields = true });
        defer parsed.deinit();
        const doc = parsed.value;
        if ((doc.version != 1 and doc.version != 2) or doc.presets.len > capacity) return error.InvalidLibrary;
        const next = try allocator.create(Store);
        defer allocator.destroy(next);
        next.* = .{};
        for (doc.presets) |record| {
            if (record.name.len == 0 or record.name.len >= 64 or record.scene.len >= 4096 or record.params.len > 16 or record.modulations.len > Modulation.max_routes or
                std.mem.indexOfScalar(u8, record.name, 0) != null or std.mem.indexOfScalar(u8, record.scene, 0) != null) return error.InvalidLibrary;
            var item: Preset = .{ .values = State.defaults, .example = record.example };
            @memcpy(item.name_buffer[0..record.name.len], record.name);
            @memcpy(item.path_buffer[0..record.scene.len], record.scene);
            for (record.values) |pair| {
                if (!std.math.isFinite(pair.value)) return error.InvalidLibrary;
                if (settings.find(pair.name)) |i| {
                    const entry = settings.entries[i];
                    if (entry.visual()) item.values[i] = std.math.clamp(pair.value, entry.min, entry.max);
                }
            }
            for (record.params, 0..) |pair, i| {
                if (pair.name.len == 0 or pair.name.len >= 48 or std.mem.indexOfScalar(u8, pair.name, 0) != null or !std.math.isFinite(pair.value) or @abs(pair.value) > 1000000) return error.InvalidLibrary;
                @memcpy(item.param_ids[i][0..pair.name.len], pair.name);
                item.param_values[i] = @floatCast(pair.value);
                item.param_count += 1;
            }
            for (record.modulations) |mod| {
                if (!std.math.isFinite(mod.amount)) return error.InvalidLibrary;
                const ch = Signals.Channel.fromId(mod.channel) orelse continue;
                const target_idx = settings.find(mod.target) orelse continue;
                if (!Modulation.Matrix.isModifiableTarget(target_idx)) continue;
                const decoded: Modulation.Route = .{
                    .channel = ch,
                    .target = @intCast(target_idx),
                    .amount = Modulation.Route.clampedAmount(@floatCast(mod.amount)),
                    .invert = mod.invert,
                    .enabled = mod.enabled,
                };
                var replaced_existing = false;
                for (item.modulations.routes[0..item.modulations.len]) |*existing| {
                    if (existing.channel == ch and existing.target == target_idx) {
                        existing.* = decoded;
                        replaced_existing = true;
                        break;
                    }
                }
                if (!replaced_existing and item.modulations.len < Modulation.max_routes) {
                    item.modulations.routes[item.modulations.len] = decoded;
                    item.modulations.len += 1;
                }
            }
            if (record.lfos) |lfos| {
                for (lfos, 0..) |lfo, i| {
                    if (!std.math.isFinite(lfo.rate_hz)) return error.InvalidLibrary;
                    item.modulations.signals.lfos[i] = (Signals.LfoConfig{ .shape = lfo.shape, .rate_hz = @floatCast(lfo.rate_hz) }).clamped();
                }
            }
            if (record.envelopes) |envs| {
                for (envs, 0..) |env, i| {
                    if (!std.math.isFinite(env.gain) or !std.math.isFinite(env.attack) or !std.math.isFinite(env.release)) return error.InvalidLibrary;
                    item.modulations.signals.envelopes[i] = (Signals.EnvelopeConfig{
                        .source = env.source,
                        .gain = @floatCast(env.gain),
                        .attack = @floatCast(env.attack),
                        .release = @floatCast(env.release),
                    }).clamped();
                }
            }
            if (record.graph) |grec| {
                if (grec.nodes.len > GraphMod.max_nodes or grec.wires.len > GraphMod.max_wires or grec.param_mods.len > GraphMod.max_param_mods) {
                    return error.InvalidLibrary;
                }
                var g: GraphMod.Graph = .{};
                var max_id: u16 = 0;
                for (grec.nodes) |nr| {
                    if (nr.id == 0 or !std.math.isFinite(nr.x) or !std.math.isFinite(nr.y)) return error.InvalidLibrary;
                    const kind = GraphMod.NodeKind.fromId(nr.kind) orelse return error.InvalidLibrary;
                    if (g.findById(nr.id) != null) return error.InvalidLibrary;
                    if (kind == .output and g.outputNodeIndex() != null) return error.InvalidLibrary;
                    var node = GraphMod.Node.init(nr.id, kind, @floatCast(nr.x), @floatCast(nr.y));
                    node.bypass = nr.bypass;
                    node.sync_host = nr.sync_host;
                    const defs = kind.paramDefs();
                    const pcount = @min(nr.params.len, defs.len);
                    for (0..pcount) |pi| {
                        if (!std.math.isFinite(nr.params[pi])) return error.InvalidLibrary;
                        node.params[pi] = @floatCast(nr.params[pi]);
                    }
                    node.clampParams();
                    g.nodes[g.node_count] = node;
                    g.node_count += 1;
                    if (nr.id > max_id) max_id = nr.id;
                }
                g.next_id = max_id +% 1;
                if (g.next_id == 0) g.next_id = 1;
                for (grec.wires) |wr| {
                    if (g.inputSource(wr.dst, wr.slot) != null or !g.connect(wr.src, wr.dst, wr.slot)) return error.InvalidLibrary;
                }
                for (grec.param_mods) |mr| {
                    if (!std.math.isFinite(mr.amount)) return error.InvalidLibrary;
                    if (g.connectParamMod(mr.src, mr.dst, mr.param, @floatCast(mr.amount), mr.invert)) {
                        for (g.param_mods[0..g.param_mod_count]) |*pm| {
                            if (pm.src_node == mr.src and pm.dst_node == mr.dst and pm.param_index == mr.param) {
                                pm.enabled = mr.enabled;
                                break;
                            }
                        }
                    } else return error.InvalidLibrary;
                }
                if (grec.display_node) |disp| {
                    const idx = g.findById(disp) orelse return error.InvalidLibrary;
                    if (g.nodes[idx].kind.outputType() != .texture) return error.InvalidLibrary;
                    g.display_node = disp;
                }
                if (g.outputNodeIndex() == null) return error.InvalidLibrary;
                item.graph = g;
            }
            _ = try next.put(item, false);
        }
        for (doc.swatches) |color| for (color, 0..) |value, i| {
            if (!std.math.isFinite(value) or value < 0 or value > (if (i == 0) @as(f32, 359) else 1)) return error.InvalidLibrary;
        };
        next.swatches = doc.swatches;
        for (doc.cues, &next.cues) |label, *cue| {
            if (label) |name| cue.* = next.find(name);
        }
        self.* = next.*;
    }
};
pub var store: Store = .{};
var file_path: ?[]const u8 = null;
pub var load_failed = false;

pub fn init(preferences_path: ?[]const u8) void {
    if (builtin.os.tag == .emscripten) return;
    const preferences = preferences_path orelse return;
    const parent = std.fs.path.dirname(preferences) orelse return;
    file_path = std.fs.path.join(allocator, &.{ parent, "presets.json" }) catch return;
    const source = std.Io.Dir.cwd().readFileAlloc(std.Io.Threaded.global_single_threaded.io(), file_path.?, allocator, .limited(file_limit)) catch |err| {
        load_failed = err != error.FileNotFound;
        return;
    };
    defer allocator.free(source);
    store.decode(source) catch {
        load_failed = true;
    };
}
pub fn deinit() void {
    if (file_path) |path| allocator.free(path);
    file_path = null;
}
pub fn persistent() bool {
    return file_path != null;
}

pub fn write(dir: std.Io.Dir, io: std.Io, path: []const u8, library: *const Store) !void {
    const source = try library.encode(allocator);
    defer allocator.free(source);
    try writeEncoded(dir, io, path, source);
}

fn writeEncoded(dir: std.Io.Dir, io: std.Io, path: []const u8, source: []const u8) !void {
    // readFileAlloc rejects the exact limit too. Never replace a readable library
    // with a file the next launch would refuse.
    if (source.len >= file_limit) return error.StreamTooLong;
    if (std.fs.path.dirname(path)) |parent| try dir.createDirPath(io, parent);
    var atomic = try dir.createFileAtomic(io, path, .{ .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, source);
    try atomic.replace(io);
}

pub fn save() !void {
    if (load_failed) return error.InvalidLibrary;
    if (builtin.os.tag == .emscripten) return;
    const path = file_path orelse return;
    try write(std.Io.Dir.cwd(), std.Io.Threaded.global_single_threaded.io(), path, &store);
}

/// Rolls back only the touched slot: a copy of the whole library is ~130 KiB,
/// more than the browser build's stack.
pub fn savePreset(item: Preset, replace: bool) !usize {
    const previous_len = store.len;
    const replaced: ?Preset = if (store.find(item.name())) |i| store.items[i] else null;
    const index = try store.put(item, replace);
    save() catch |err| {
        if (replaced) |old| store.items[index] = old else store.len = previous_len;
        return err;
    };
    return index;
}
pub fn saveSwatch(index: usize, color: [3]f32) !void {
    const previous = store.swatches[index];
    store.swatches[index] = color;
    save() catch |err| {
        store.swatches[index] = previous;
        return err;
    };
}

pub fn saveCue(slot: usize, preset_index: ?usize) !void {
    const previous = store.cues[slot];
    store.cues[slot] = preset_index;
    errdefer store.cues[slot] = previous;
    try save();
}

/// Rolls back only the removed slot and cue indices to stay within the web stack.
pub fn deletePreset(index: usize) !void {
    if (index >= store.len) return error.OutOfBounds;
    const removed = store.items[index];
    const previous_cues = store.cues;
    try store.remove(index);
    save() catch |err| {
        std.mem.copyBackwards(Preset, store.items[index + 1 .. store.len + 1], store.items[index..store.len]);
        store.items[index] = removed;
        store.len += 1;
        store.cues = previous_cues;
        return err;
    };
}

test "preset file round trip preserves names, visual settings and parameters" {
    const before = settings.snapshot();
    defer for (settings.entries, before) |entry, value| entry.set(value.value);
    State.initDefaults();
    var scene: Scene = .{};
    defer scene.deinit();
    scene.loadExample(.orbit);
    scene.params()[0].value = 210;
    var library: Store = .{};
    library.cues[2] = try library.put(try Preset.capture(&scene, "My orbit"), false);
    const source = try library.encode(std.testing.allocator);
    defer std.testing.allocator.free(source);
    try std.testing.expect(std.mem.indexOf(u8, source, "audio.volume") == null);
    try std.testing.expect(std.mem.indexOf(u8, source, "window.opacity") == null);
    var restored: Store = .{};
    try restored.decode(source);
    try std.testing.expectEqual(library.cues, restored.cues);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, std.testing.io, "presets.json", &restored);
    try write(tmp.dir, std.testing.io, "presets.json", &restored);
    scene.unload();
    const volume = settings.entries[settings.find("audio.volume").?];
    volume.set(0.23);
    try restored.items[0].apply(&scene);
    try std.testing.expectEqualStrings("My orbit", restored.items[0].name());
    try std.testing.expectEqual(@as(f32, 210), scene.params()[0].value);
    try std.testing.expectApproxEqAbs(@as(f64, 0.23), volume.get(), 1e-6);
}

test "old libraries have empty cues and stale cues keep valid looks" {
    var library: Store = .{};
    try library.decode("{\"presets\":[{\"name\":\"Keep\",\"values\":[]}]}");
    try std.testing.expectEqual(@as([cue_count]?usize, @splat(null)), library.cues);
    try library.decode("{\"presets\":[{\"name\":\"Keep\",\"values\":[]}],\"cues\":[\"Missing\",\"Keep\",null,null]}");
    try std.testing.expectEqual(@as([cue_count]?usize, .{ null, 0, null, null }), library.cues);
}

test "invalid libraries and missing scenes preserve existing data" {
    State.initDefaults();
    var scene: Scene = .{};
    defer scene.deinit();
    var library: Store = .{};
    _ = try library.put(try Preset.capture(&scene, "Keep"), false);
    try std.testing.expectError(error.InvalidLibrary, library.decode("{\"version\":99,\"presets\":[]}"));
    try std.testing.expectEqualStrings("Keep", library.items[0].name());
    scene.loadExample(.orbit);
    const previous_runtime = scene.runtime;
    const previous_revision = scene.revision;
    var broken = library.items[0];
    const path = ".zig-cache/missing-preset-scene.lua";
    @memcpy(broken.path_buffer[0..path.len], path);
    try std.testing.expectError(error.SceneUnavailable, broken.apply(&scene));
    try std.testing.expectEqual(previous_runtime, scene.runtime);
    try std.testing.expectEqual(previous_revision, scene.revision);
    try std.testing.expectEqual(Scene.Example.orbit, scene.example.?);
    try std.testing.expectError(error.NameExists, library.put(library.items[0], false));
}

test "preset setup sees saved baseline and failed restore rolls it back" {
    const before = settings.snapshot();
    defer for (settings.entries, before) |entry, value| entry.set(value.value);
    const radius = settings.entries[settings.find("halo.radius").?];
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "look.lua", .data = "return {config={halo={radius=scene.get('halo.radius')+10}}}" });
    const path = try tmp.dir.realPathFileAlloc(std.testing.io, "look.lua", std.testing.allocator);
    defer std.testing.allocator.free(path);
    var scene: Scene = .{};
    defer scene.deinit();
    radius.set(70);
    scene.loadFile(path);
    try std.testing.expect(scene.runtime != null);
    try std.testing.expectEqual(@as(f64, 80), radius.get());
    const preset = try Preset.capture(&scene, "Baseline");
    scene.unload();
    radius.set(150);
    try preset.apply(&scene);
    try std.testing.expectEqual(@as(f64, 80), radius.get());
    const previous = scene.previous;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "look.lua", .data = "invalid lua!" });
    try std.testing.expectError(error.SceneUnavailable, preset.apply(&scene));
    try std.testing.expectEqual(@as(f64, 80), radius.get());
    try std.testing.expectEqualSlices(f64, &previous, &scene.previous);
    scene.unload();
    try std.testing.expectEqual(@as(f64, 70), radius.get());
}

test "a failed save rolls back a replaced or appended preset" {
    const previous_store = store;
    const previous_failed = load_failed;
    defer {
        store = previous_store;
        load_failed = previous_failed;
    }
    State.initDefaults();
    var scene: Scene = .{};
    defer scene.deinit();
    store = .{};
    load_failed = false;
    var first = try Preset.capture(&scene, "Look");
    first.values[0] = 1;
    _ = try savePreset(first, false);
    // An unreadable library refuses writes; the in-memory store must not change.
    load_failed = true;
    var changed = first;
    changed.values[0] = 2;
    try std.testing.expectError(error.InvalidLibrary, savePreset(changed, true));
    try std.testing.expectEqual(@as(usize, 1), store.len);
    try std.testing.expectEqual(@as(f64, 1), store.items[0].values[0]);
    try std.testing.expectError(error.InvalidLibrary, savePreset(try Preset.capture(&scene, "Other"), false));
    try std.testing.expectEqual(@as(usize, 1), store.len);
}

test "look switching can undo and redo scenes and their parameters" {
    const old = settings.snapshot();
    const old_history = State.history;
    defer {
        for (settings.entries, old) |entry, value| entry.set(value.value);
        State.history = old_history;
    }
    var scene: Scene = .{};
    defer scene.deinit();
    const baseline = try Preset.capture(&scene, "Before");
    scene.loadExample(.orbit);
    scene.params()[0].value = 123;
    const orbit = try Preset.capture(&scene, "Orbit");
    try baseline.apply(&scene);
    State.history.reset(&scene);
    try orbit.apply(&scene);
    try std.testing.expect(scene.example == .orbit);
    scene.params()[0].value = 160;
    State.history.record(&scene);
    State.history.undo(&scene);
    try std.testing.expectEqual(@as(f32, 123), scene.params()[0].value);
    @import("../core/config.zig").Audio.volume = 0.123;
    State.history.undo(&scene);
    try std.testing.expect(scene.runtime == null);
    State.history.redo(&scene);
    try std.testing.expect(scene.example == .orbit);
    try std.testing.expectEqual(@as(f32, 123), scene.params()[0].value);
    try std.testing.expectEqual(@as(f32, 0.123), @import("../core/config.zig").Audio.volume);
    State.history.redo(&scene);
    try std.testing.expectEqual(@as(f32, 160), scene.params()[0].value);
}

test "undo same Lua look restores its saved baseline without overwriting animation" {
    const old = settings.snapshot();
    const old_history = State.history;
    defer {
        for (settings.entries, old) |entry, value| entry.set(value.value);
        State.history = old_history;
    }
    var scene: Scene = .{};
    defer scene.deinit();
    scene.loadExample(.palette);
    const radius = settings.find("halo.radius").?;
    const baseline = scene.previous[radius];
    State.history.reset(&scene);
    var look = try Preset.capture(&scene, "Other baseline");
    look.values[radius] = 215;
    try look.apply(&scene);
    try std.testing.expectEqual(@as(f64, 215), scene.previous[radius]);
    settings.entries[radius].set(180); // A subsequent animation frame.
    State.history.undo(&scene);
    try std.testing.expectEqual(baseline, scene.previous[radius]);
    try std.testing.expectEqual(@as(f64, 180), settings.entries[radius].get());
    State.history.redo(&scene);
    scene.unload();
    try std.testing.expectEqual(@as(f64, 215), settings.entries[radius].get());
}

test "deleting a preset updates cues and rolls back on save failure" {
    const previous_store = store;
    const previous_failed = load_failed;
    defer {
        store = previous_store;
        load_failed = previous_failed;
    }
    State.initDefaults();
    var scene: Scene = .{};
    defer scene.deinit();
    store = .{};
    load_failed = false;
    _ = try savePreset(try Preset.capture(&scene, "First"), false);
    _ = try savePreset(try Preset.capture(&scene, "Second"), false);
    _ = try savePreset(try Preset.capture(&scene, "Third"), false);
    store.cues = .{ 0, 1, 2, null };

    try deletePreset(1);
    try std.testing.expectEqual(@as(usize, 2), store.len);
    try std.testing.expectEqualStrings("First", store.items[0].name());
    try std.testing.expectEqualStrings("Third", store.items[1].name());
    try std.testing.expectEqual([cue_count]?usize{ 0, null, 1, null }, store.cues);

    load_failed = true;
    try std.testing.expectError(error.InvalidLibrary, deletePreset(0));
    try std.testing.expectEqual(@as(usize, 2), store.len);
    try std.testing.expectEqualStrings("First", store.items[0].name());
    try std.testing.expectEqualStrings("Third", store.items[1].name());
    try std.testing.expectEqual([cue_count]?usize{ 0, null, 1, null }, store.cues);
    try std.testing.expectError(error.OutOfBounds, deletePreset(9));
}

test "presets serialize modulation routes and signal configs and roll back on failed scene apply" {
    const before = settings.snapshot();
    const old_mod = Modulation.matrix.snapshot(&Signals.bus);
    defer {
        for (settings.entries, before) |entry, old| entry.set(old.value);
        Modulation.matrix.applySnapshot(&Signals.bus, &old_mod);
    }
    State.initDefaults();
    Modulation.matrix.clear();
    Signals.bus.resetConfig();

    const radius = settings.find("halo.radius").?;
    _ = Modulation.matrix.addOrUpdate(.bass, radius, 0.55, true);
    Signals.bus.lfos[0].config = .{ .shape = .saw, .rate_hz = 2.0 };
    Signals.bus.envelopes[1].config = .{ .source = .mid, .gain = 3.0, .attack = 0.05, .release = 0.4 };

    var scene: Scene = .{};
    defer scene.deinit();
    var library: Store = .{};
    _ = try library.put(try Preset.capture(&scene, "Bass Halo"), false);
    const json = try library.encode(std.testing.allocator);
    defer std.testing.allocator.free(json);

    Modulation.matrix.clear();
    Signals.bus.resetConfig();

    var restored: Store = .{};
    try restored.decode(json);
    try restored.items[0].apply(&scene);
    try std.testing.expectEqual(@as(usize, 1), Modulation.matrix.len);
    try std.testing.expectEqual(Signals.Channel.bass, Modulation.matrix.routes[0].channel);
    try std.testing.expectEqual(@as(u16, @intCast(radius)), Modulation.matrix.routes[0].target);
    try std.testing.expectApproxEqAbs(@as(f32, 0.55), Modulation.matrix.routes[0].amount, 0.001);
    try std.testing.expect(Modulation.matrix.routes[0].invert);
    try std.testing.expectEqual(Signals.LfoShape.saw, Signals.bus.lfos[0].config.shape);
    try std.testing.expectApproxEqAbs(@as(f32, 2.0), Signals.bus.lfos[0].config.rate_hz, 0.001);
    try std.testing.expectEqual(Signals.EnvelopeSource.mid, Signals.bus.envelopes[1].config.source);

    // A preset with a missing Lua file must roll back modulations too.
    var broken = restored.items[0];
    broken.modulations.len = 0;
    const missing = ".zig-cache/missing-mod-scene.lua";
    @memcpy(broken.path_buffer[0..missing.len], missing);
    try std.testing.expectError(error.SceneUnavailable, broken.apply(&scene));
    try std.testing.expectEqual(@as(usize, 1), Modulation.matrix.len);
}

test "presets serialize modular TOP graphs, stay v1 compatible, and roll back on failure" {
    const before = settings.snapshot();
    const old_graph = GraphMod.active;
    defer {
        for (settings.entries, before) |entry, old| entry.set(old.value);
        GraphMod.active = old_graph;
    }
    State.initDefaults();

    var custom = GraphMod.Graph.starterPatch(.kaleido_ink);
    const lfo = custom.addNode(.sig_lfo, -120, 40).?;
    custom.nodePtr(lfo).?.params[1] = 1.75;
    const glow = custom.addNode(.fx_glow, 480, 140).?;
    custom.nodePtr(glow).?.bypass = true;
    custom.nodePtr(glow).?.params[1] = 1.9;
    try std.testing.expect(custom.connectParamMod(lfo, glow, 1, -0.35, true));
    custom.display_node = glow;
    GraphMod.active = custom;

    var scene: Scene = .{};
    defer scene.deinit();
    var library: Store = .{};
    _ = try library.put(try Preset.capture(&scene, "Kaleido Rig"), false);
    const json = try library.encode(std.testing.allocator);
    defer std.testing.allocator.free(json);

    GraphMod.active = GraphMod.Graph.defaultGraph();
    var restored: Store = .{};
    try restored.decode(json);
    try restored.items[0].apply(&scene);
    try std.testing.expect(GraphMod.active.eql(&custom));
    try std.testing.expectEqual(glow, GraphMod.active.display_node.?);
    try std.testing.expect(GraphMod.active.nodePtr(glow).?.bypass);
    try std.testing.expectApproxEqAbs(@as(f32, 1.9), GraphMod.active.nodePtr(glow).?.params[1], 0.001);

    // v1 presets without a "graph" key decode cleanly to the default graph.
    var legacy: Store = .{};
    try legacy.decode("{\"version\":1,\"presets\":[{\"name\":\"Legacy\",\"values\":[]}]}");
    try std.testing.expect(legacy.items[0].graph.eql(&GraphMod.Graph.defaultGraph()));

    // A preset with a missing Lua file must roll back GraphMod.active too.
    var broken = restored.items[0];
    broken.graph = GraphMod.Graph.defaultGraph();
    const missing = ".zig-cache/missing-graph-scene.lua";
    @memcpy(broken.path_buffer[0..missing.len], missing);
    try std.testing.expectError(error.SceneUnavailable, broken.apply(&scene));
    try std.testing.expect(GraphMod.active.eql(&custom));
}

test "a full library of routed graphs can be reopened with its cues" {
    const previous_store = store;
    const previous_failed = load_failed;
    defer {
        store = previous_store;
        load_failed = previous_failed;
    }
    var scene: Scene = .{};
    defer scene.deinit();
    var graph = GraphMod.Graph.defaultGraph();
    const lfo = graph.addNode(.sig_lfo, -120, 40).?;
    while (graph.node_count < GraphMod.max_nodes) {
        const effect = graph.insertOutputEffect(.fx_feedback, 260).?;
        try std.testing.expect(graph.connectParamMod(lfo, effect, 1, 0.55, false));
    }
    var library: Store = .{};
    for (0..capacity) |i| {
        var name: [64]u8 = undefined;
        var look = try Preset.capture(&scene, try std.fmt.bufPrint(&name, "Feedback {d}", .{i}));
        look.graph = graph;
        _ = try library.put(look, false);
    }
    library.cues = .{ 0, 7, 15, capacity - 1 };
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try write(tmp.dir, std.testing.io, "presets.json", &library);
    const parent = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(parent);
    const preferences = try std.fs.path.join(std.testing.allocator, &.{ parent, "settings.conf" });
    defer std.testing.allocator.free(preferences);
    store = .{};
    load_failed = false;
    init(preferences);
    defer deinit();
    try std.testing.expect(!load_failed);
    try std.testing.expectEqual(capacity, store.len);
    try std.testing.expectEqual(library.cues, store.cues);
    for (library.items[0..capacity], store.items[0..capacity]) |*saved, *loaded| {
        try std.testing.expectEqualStrings(saved.name(), loaded.name());
        try std.testing.expect(loaded.graph.eql(&graph));
    }
}

test "replacing a library never touches an unrelated presets.json.tmp" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "presets.json.tmp", .data = "unrelated" });
    const library: Store = .{};
    try write(tmp.dir, io, "presets.json", &library);
    try write(tmp.dir, io, "presets.json", &library);
    const data = try tmp.dir.readFileAlloc(io, "presets.json.tmp", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(data);
    try std.testing.expectEqualStrings("unrelated", data);
}

test "an oversized save preserves the previous preset file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const prior = "{\"presets\":[]}";
    try tmp.dir.writeFile(io, .{ .sub_path = "presets.json", .data = prior });
    const oversized = try std.testing.allocator.alloc(u8, file_limit);
    defer std.testing.allocator.free(oversized);
    @memcpy(oversized[0..prior.len], prior);
    @memset(oversized[prior.len..], ' ');
    try std.testing.expectError(error.StreamTooLong, writeEncoded(tmp.dir, io, "presets.json", oversized));
    const data = try tmp.dir.readFileAlloc(io, "presets.json", std.testing.allocator, .limited(64));
    defer std.testing.allocator.free(data);
    try std.testing.expectEqualStrings(prior, data);
}
