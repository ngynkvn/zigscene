//! Non-destructive live signal-to-parameter modulation matrix.
//! Modulated values apply during scene/shader rendering and restore cleanly before
//! UI editing, undo snapshots, preset capture, or preference serialization.
const std = @import("std");
const Signals = @import("Signals.zig");
const settings = @import("../scripting/settings.zig");
const Scene = @import("../scripting/Scene.zig");

pub const max_routes: usize = 32;

pub const Route = struct {
    channel: Signals.Channel = .bass,
    target: u16 = 0,
    amount: f32 = 0.25,
    invert: bool = false,
    enabled: bool = true,

    pub fn clampedAmount(value: f32) f32 {
        return if (std.math.isFinite(value)) std.math.clamp(value, -1.0, 1.0) else 0;
    }

    pub fn eql(a: Route, b: Route) bool {
        return a.channel == b.channel and
            a.target == b.target and
            a.amount == b.amount and
            a.invert == b.invert and
            a.enabled == b.enabled;
    }
};

pub const Snapshot = struct {
    routes: [max_routes]Route = @splat(.{}),
    len: usize = 0,
    signals: Signals.ConfigSnapshot = .{},

    pub fn eql(a: Snapshot, b: Snapshot) bool {
        if (a.len != b.len or !a.signals.eql(b.signals)) return false;
        for (a.routes[0..a.len], b.routes[0..b.len]) |ra, rb| {
            if (!ra.eql(rb)) return false;
        }
        return true;
    }
};

/// RAII-like bracket holding the exact pre-modulation values for one render pass.
pub const FrameGuard = struct {
    saved: [settings.entries.len]f64 = @splat(0),
    touched: [settings.entries.len]bool = @splat(false),
    active: bool = false,

    pub fn restore(self: *FrameGuard) void {
        if (!self.active) return;
        for (settings.entries, self.touched, self.saved) |entry, was_touched, original| {
            if (was_touched) entry.set(original);
        }
        self.active = false;
    }
};

pub const Matrix = struct {
    routes: [max_routes]Route = @splat(.{}),
    len: usize = 0,
    /// Last effective modulated values for live slider visualization in the UI.
    effective: [settings.entries.len]f32 = @splat(0),
    modulated: [settings.entries.len]bool = @splat(false),

    pub fn clear(self: *Matrix) void {
        self.len = 0;
        self.modulated = @splat(false);
    }

    pub fn slice(self: *Matrix) []Route {
        return self.routes[0..self.len];
    }

    pub fn constSlice(self: *const Matrix) []const Route {
        return self.routes[0..self.len];
    }

    pub fn isModifiableTarget(target_index: usize) bool {
        if (target_index >= settings.entries.len) return false;
        const entry = settings.entries[target_index];
        if (entry.target != .scalar or !entry.visual()) return false;
        // Upstream audio/motion settings feed the signal bus rather than being modulated by it.
        return !std.mem.startsWith(u8, entry.name, "audio.") and !std.mem.startsWith(u8, entry.name, "motion.");
    }

    pub fn findByTarget(self: *const Matrix, target_index: usize) ?usize {
        var disabled_fallback: ?usize = null;
        for (self.routes[0..self.len], 0..) |route, i| {
            if (route.target != target_index) continue;
            if (route.enabled) return i;
            if (disabled_fallback == null) disabled_fallback = i;
        }
        return disabled_fallback;
    }

    pub fn findExact(self: *const Matrix, channel: Signals.Channel, target_index: usize) ?usize {
        for (self.routes[0..self.len], 0..) |route, i| {
            if (route.channel == channel and route.target == target_index) return i;
        }
        return null;
    }

    pub fn countForTarget(self: *const Matrix, target_index: usize) usize {
        var count: usize = 0;
        for (self.routes[0..self.len]) |route| {
            if (route.target == target_index and route.enabled) count += 1;
        }
        return count;
    }

    /// Adds a route or updates the existing route matching (channel, target).
    pub fn addOrUpdate(self: *Matrix, channel: Signals.Channel, target_index: usize, amount: f32, invert: bool) ?usize {
        if (!isModifiableTarget(target_index)) return null;
        if (self.findExact(channel, target_index)) |idx| {
            self.routes[idx].amount = Route.clampedAmount(amount);
            self.routes[idx].invert = invert;
            self.routes[idx].enabled = true;
            return idx;
        }
        if (self.len >= max_routes) return null;
        self.routes[self.len] = .{
            .channel = channel,
            .target = @intCast(target_index),
            .amount = Route.clampedAmount(amount),
            .invert = invert,
            .enabled = true,
        };
        const idx = self.len;
        self.len += 1;
        return idx;
    }

    /// Sets the primary route for a target without ever creating duplicate (channel, target) pairs.
    pub fn setTargetRoute(self: *Matrix, target_index: usize, channel: Signals.Channel, amount: f32, invert: bool) ?usize {
        if (!isModifiableTarget(target_index)) return null;
        if (self.findExact(channel, target_index)) |idx| {
            self.routes[idx].amount = Route.clampedAmount(amount);
            self.routes[idx].invert = invert;
            self.routes[idx].enabled = true;
            return idx;
        }
        if (self.findByTarget(target_index)) |idx| {
            self.routes[idx].channel = channel;
            self.routes[idx].amount = Route.clampedAmount(amount);
            self.routes[idx].invert = invert;
            self.routes[idx].enabled = true;
            return idx;
        }
        return self.addOrUpdate(channel, target_index, amount, invert);
    }

    pub fn removeAt(self: *Matrix, index: usize) void {
        if (index >= self.len) return;
        if (index + 1 < self.len) {
            std.mem.copyForwards(Route, self.routes[index .. self.len - 1], self.routes[index + 1 .. self.len]);
        }
        self.len -= 1;
    }

    pub fn removeForTarget(self: *Matrix, target_index: usize) void {
        var i: usize = 0;
        while (i < self.len) {
            if (self.routes[i].target == target_index) {
                self.removeAt(i);
            } else {
                i += 1;
            }
        }
    }

    pub fn snapshot(self: *const Matrix, bus: *const Signals.Bus) Snapshot {
        var result: Snapshot = .{ .len = self.len, .signals = bus.snapshotConfig() };
        @memcpy(result.routes[0..self.len], self.routes[0..self.len]);
        return result;
    }

    pub fn applySnapshot(self: *Matrix, bus: *Signals.Bus, snap: *const Snapshot) void {
        self.clear();
        const count = @min(snap.len, max_routes);
        for (snap.routes[0..count]) |route| {
            if (!isModifiableTarget(route.target)) continue;
            self.routes[self.len] = .{
                .channel = route.channel,
                .target = route.target,
                .amount = Route.clampedAmount(route.amount),
                .invert = route.invert,
                .enabled = route.enabled,
            };
            self.len += 1;
        }
        bus.applyConfig(snap.signals);
    }

    /// Evaluates all enabled modulation routes non-destructively onto host settings.
    /// Caller MUST call `guard.restore()` before UI, undo, preset capture, or saving preferences.
    pub fn applyFrame(self: *Matrix, bus: *const Signals.Bus, scene: *const Scene) FrameGuard {
        var guard: FrameGuard = .{ .active = true };
        self.modulated = @splat(false);
        var deltas: [settings.entries.len]f64 = @splat(0);
        var active_target: [settings.entries.len]bool = @splat(false);

        for (self.routes[0..self.len]) |route| {
            if (!route.enabled) continue;
            const idx: usize = route.target;
            if (!isModifiableTarget(idx)) continue;
            // Respect Lua ownership: scripts always take precedence over UI modulation.
            if (scene.owned[idx]) continue;
            const entry = settings.entries[idx];
            const raw = bus.value(route.channel);
            const sig: f64 = if (route.invert) 1.0 - @as(f64, raw) else @as(f64, raw);
            const amt: f64 = Route.clampedAmount(route.amount);
            const span = entry.max - entry.min;
            deltas[idx] += sig * amt * span;
            active_target[idx] = true;
        }

        for (settings.entries, 0..) |entry, idx| {
            if (!active_target[idx]) continue;
            const base = entry.get();
            guard.saved[idx] = base;
            guard.touched[idx] = true;
            const next = std.math.clamp(base + deltas[idx], entry.min, entry.max);
            entry.set(next);
            self.effective[idx] = @floatCast(next);
            self.modulated[idx] = true;
        }
        return guard;
    }

    pub fn effectiveForPointer(self: *const Matrix, pointer: *f32) ?f32 {
        const idx = settings.indexOf(pointer) orelse return null;
        if (!self.modulated[idx]) return null;
        return self.effective[idx];
    }

    pub fn primaryRouteForPointer(self: *const Matrix, pointer: *f32) ?Route {
        const idx = settings.indexOf(pointer) orelse return null;
        for (self.routes[0..self.len]) |route| {
            if (route.target == idx and route.enabled) return route;
        }
        return null;
    }
};

pub var matrix: Matrix = .{};

/// Interactive patching UI state (armed source channel + expanded inline modulation strip).
pub const PatchUi = struct {
    armed_channel: ?Signals.Channel = null,
    expanded_target: ?usize = null,

    pub fn reset(self: *PatchUi) void {
        self.* = .{};
    }
};

pub var patch_ui: PatchUi = .{};

test "modulation applies non-destructively, sums multiple routes, clamps, and restores base values" {
    const before = settings.snapshot();
    defer for (settings.entries, before) |entry, old| entry.set(old.value);

    const halo_idx = settings.find("halo.radius").?;
    const entry = settings.entries[halo_idx];
    entry.set(100);

    var bus: Signals.Bus = .{};
    bus.update(0.05, .{ .rms = 0.5, .bands = .{ 0.8, 0.1, 0.1 }, .peak = 0.9, .energy = 0.9, .pulse = 1.0 });

    var scene: Scene = .{};
    defer scene.deinit();

    var mat: Matrix = .{};
    _ = mat.addOrUpdate(.pulse, halo_idx, 0.5, false);
    _ = mat.addOrUpdate(.bass, halo_idx, 0.25, false);

    var guard = mat.applyFrame(&bus, &scene);
    // Base 100 + 1.0 * 0.5 * (260 - 40) + bass * 0.25 * 220 -> clamped to <= 260, > 200.
    try std.testing.expect(entry.get() > 200 and entry.get() <= entry.max);
    try std.testing.expect(mat.modulated[halo_idx]);
    try std.testing.expectApproxEqAbs(@as(f32, @floatCast(entry.get())), mat.effective[halo_idx], 0.001);

    guard.restore();
    try std.testing.expectApproxEqAbs(@as(f64, 100), entry.get(), 1e-6);
    // Calling restore twice is idempotent.
    guard.restore();
    try std.testing.expectApproxEqAbs(@as(f64, 100), entry.get(), 1e-6);
}

test "modulation respects Lua-owned settings and rejects non-visual targets" {
    const before = settings.snapshot();
    defer for (settings.entries, before) |entry, old| entry.set(old.value);

    const volume_idx = settings.find("audio.volume").?;
    const wave_gain_idx = settings.find("audio.wave_gain").?;
    const energy_gain_idx = settings.find("motion.energy_gain").?;
    const fps_idx = settings.find("window.fps_limit").?;
    const toggle_idx = settings.find("scene.halo").?;
    const radius_idx = settings.find("halo.radius").?;

    var mat: Matrix = .{};
    try std.testing.expectEqual(@as(?usize, null), mat.addOrUpdate(.bass, volume_idx, 0.5, false));
    try std.testing.expectEqual(@as(?usize, null), mat.addOrUpdate(.bass, wave_gain_idx, 0.5, false));
    try std.testing.expectEqual(@as(?usize, null), mat.addOrUpdate(.bass, energy_gain_idx, 0.5, false));
    try std.testing.expectEqual(@as(?usize, null), mat.addOrUpdate(.bass, fps_idx, 0.5, false));
    try std.testing.expectEqual(@as(?usize, null), mat.addOrUpdate(.bass, toggle_idx, 0.5, false));
    try std.testing.expect(mat.addOrUpdate(.pulse, radius_idx, 0.5, false) != null);
    // Switching channel via setTargetRoute never duplicates an existing (channel, target) route.
    _ = mat.addOrUpdate(.bass, radius_idx, 0.2, false);
    const updated = mat.setTargetRoute(radius_idx, .bass, 0.4, true).?;
    try std.testing.expectEqual(@as(usize, 2), mat.len);
    try std.testing.expectEqual(@as(usize, 1), updated);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), mat.routes[1].amount, 0.001);

    var scene: Scene = .{};
    defer scene.deinit();
    try std.testing.expect(scene.loadSource("return { config = { halo = { radius = 140 } } }", "lock.lua", false));
    try std.testing.expect(scene.owned[radius_idx]);

    var bus: Signals.Bus = .{};
    bus.update(0.05, .{ .pulse = 1.0 });

    var guard = mat.applyFrame(&bus, &scene);
    defer guard.restore();
    // Script owns halo.radius, so modulation must not override it.
    try std.testing.expectEqual(@as(f64, 140), settings.entries[radius_idx].get());
    try std.testing.expect(!mat.modulated[radius_idx]);
}

test "modulation invert flips signal polarity and snapshot round-trips cleanly" {
    const before = settings.snapshot();
    defer for (settings.entries, before) |entry, old| entry.set(old.value);

    const chroma_idx = settings.find("shader.chroma_factor").?;
    settings.entries[chroma_idx].set(0);

    var bus: Signals.Bus = .{};
    bus.update(0.05, .{ .pulse = 0 });

    var scene: Scene = .{};
    defer scene.deinit();

    var mat: Matrix = .{};
    _ = mat.addOrUpdate(.pulse, chroma_idx, 1.0, true);
    var guard = mat.applyFrame(&bus, &scene);
    // Inverted 0 pulse -> 1.0 * max (0.01).
    try std.testing.expectApproxEqAbs(settings.entries[chroma_idx].max, settings.entries[chroma_idx].get(), 1e-6);
    guard.restore();

    const snap = mat.snapshot(&bus);
    var mat2: Matrix = .{};
    var bus2: Signals.Bus = .{};
    mat2.applySnapshot(&bus2, &snap);
    try std.testing.expect(snap.eql(mat2.snapshot(&bus2)));
}
