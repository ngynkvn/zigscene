//! Live audio, motion, LFO, and custom band-envelope signal bus (CHOP-lite).
const rust = @import("../rust.zig");
const std = @import("std");

pub const history_len: usize = 64;
const max_dt_seconds: f32 = 0.1;
const history_hz = 30;

pub const Channel = enum(u8) {
    rms,
    bass,
    mid,
    high,
    peak,
    energy,
    pulse,
    lfo1,
    lfo2,
    env1,
    env2,

    pub const all = std.enums.values(Channel);
    pub const count = all.len;

    pub fn id(self: Channel) [:0]const u8 {
        return switch (self) {
            .rms => "audio.rms",
            .bass => "audio.bass",
            .mid => "audio.mid",
            .high => "audio.high",
            .peak => "audio.peak",
            .energy => "motion.energy",
            .pulse => "motion.pulse",
            .lfo1 => "lfo.1",
            .lfo2 => "lfo.2",
            .env1 => "env.1",
            .env2 => "env.2",
        };
    }

    pub fn label(self: Channel) [:0]const u8 {
        return switch (self) {
            .rms => "RMS",
            .bass => "Bass",
            .mid => "Mid",
            .high => "High",
            .peak => "Peak",
            .energy => "Energy",
            .pulse => "Beat",
            .lfo1 => "LFO 1",
            .lfo2 => "LFO 2",
            .env1 => "Env 1",
            .env2 => "Env 2",
        };
    }

    pub fn shortTag(self: Channel) [:0]const u8 {
        return switch (self) {
            .rms => "RM",
            .bass => "BS",
            .mid => "MD",
            .high => "HI",
            .peak => "PK",
            .energy => "EN",
            .pulse => "BT",
            .lfo1 => "L1",
            .lfo2 => "L2",
            .env1 => "E1",
            .env2 => "E2",
        };
    }

    pub fn fromId(name: []const u8) ?Channel {
        for (all) |ch| {
            if (std.mem.eql(u8, ch.id(), name)) return ch;
        }
        return null;
    }
};

pub const LfoShape = enum(u8) {
    sine,
    triangle,
    saw,
    square,

    pub fn next(self: LfoShape) LfoShape {
        return switch (self) {
            .sine => .triangle,
            .triangle => .saw,
            .saw => .square,
            .square => .sine,
        };
    }

    pub fn label(self: LfoShape) [:0]const u8 {
        return switch (self) {
            .sine => "Sine",
            .triangle => "Tri",
            .saw => "Saw",
            .square => "Square",
        };
    }
};

pub const LfoConfig = struct {
    shape: LfoShape = .sine,
    rate_hz: f32 = 0.5,

    pub fn clamped(self: LfoConfig) LfoConfig {
        return .{
            .shape = self.shape,
            .rate_hz = if (std.math.isFinite(self.rate_hz)) std.math.clamp(self.rate_hz, 0.05, 8.0) else 0.5,
        };
    }
};

pub const Lfo = struct {
    config: LfoConfig = .{},
    phase: f32 = 0,
    output: f32 = 0.5,

    pub fn step(self: *Lfo, dt: f32) f32 {
        self.config = self.config.clamped();
        const safe_dt = if (std.math.isFinite(dt)) std.math.clamp(dt, 0, max_dt_seconds) else 0;
        self.phase = @mod(self.phase + safe_dt * self.config.rate_hz, 1.0);
        self.output = switch (self.config.shape) {
            .sine => 0.5 + 0.5 * @sin(self.phase * std.math.tau),
            .triangle => 1.0 - @abs(self.phase * 2.0 - 1.0),
            .saw => self.phase,
            .square => if (self.phase < 0.5) @as(f32, 1.0) else 0.0,
        };
        return self.output;
    }
};

pub const EnvelopeSource = enum(u8) {
    rms,
    bass,
    mid,
    high,
    peak,

    pub fn next(self: EnvelopeSource) EnvelopeSource {
        return switch (self) {
            .rms => .bass,
            .bass => .mid,
            .mid => .high,
            .high => .peak,
            .peak => .rms,
        };
    }

    pub fn label(self: EnvelopeSource) [:0]const u8 {
        return switch (self) {
            .rms => "RMS",
            .bass => "Bass",
            .mid => "Mid",
            .high => "High",
            .peak => "Peak",
        };
    }
};

pub const EnvelopeConfig = struct {
    source: EnvelopeSource = .bass,
    gain: f32 = 1.6,
    attack: f32 = 0.02,
    release: f32 = 0.22,

    pub fn clamped(self: EnvelopeConfig) EnvelopeConfig {
        return .{
            .source = self.source,
            .gain = if (std.math.isFinite(self.gain)) std.math.clamp(self.gain, 0.2, 6.0) else 1.6,
            .attack = if (std.math.isFinite(self.attack)) std.math.clamp(self.attack, 0.005, 0.5) else 0.02,
            .release = if (std.math.isFinite(self.release)) std.math.clamp(self.release, 0.02, 1.5) else 0.22,
        };
    }
};

pub const BandEnvelope = struct {
    config: EnvelopeConfig = .{},
    value: f32 = 0,

    pub fn step(self: *BandEnvelope, dt: f32, input: f32) f32 {
        self.config = self.config.clamped();
        const safe_dt = if (std.math.isFinite(dt)) std.math.clamp(dt, 0, max_dt_seconds) else 0;
        const raw = if (std.math.isFinite(input)) @max(0, input) else 0;
        const target = std.math.clamp(raw * self.config.gain, 0, 1);
        const tau = if (target > self.value) self.config.attack else self.config.release;
        const blend = 1.0 - @exp(-safe_dt / @max(tau, 0.001));
        self.value = std.math.clamp(self.value + (target - self.value) * blend, 0, 1);
        return self.value;
    }
};

pub const AudioInput = struct {
    rms: f32 = 0,
    bands: [3]f32 = .{ 0, 0, 0 },
    peak: f32 = 0,
    energy: f32 = 0,
    pulse: f32 = 0,
};

pub const ConfigSnapshot = struct {
    lfos: [2]LfoConfig = .{
        .{ .shape = .sine, .rate_hz = 0.5 },
        .{ .shape = .triangle, .rate_hz = 1.25 },
    },
    envelopes: [2]EnvelopeConfig = .{
        .{ .source = .bass, .gain = 1.8, .attack = 0.015, .release = 0.18 },
        .{ .source = .high, .gain = 2.0, .attack = 0.03, .release = 0.35 },
    },

    pub fn eql(a: ConfigSnapshot, b: ConfigSnapshot) bool {
        return std.meta.eql(a, b);
    }
};

pub const Bus = struct {
    values: [Channel.count]f32 = @splat(0),
    history: [Channel.count][history_len]f32 = @splat(@splat(0)),
    cursor: usize = 0,
    sample_phase: f64 = 0,
    /// Shared clock for bus and operator histories, including slow frames.
    history_steps: usize = 0,
    lfos: [2]Lfo = .{
        .{ .config = (ConfigSnapshot{}).lfos[0] },
        .{ .config = (ConfigSnapshot{}).lfos[1] },
    },
    envelopes: [2]BandEnvelope = .{
        .{ .config = (ConfigSnapshot{}).envelopes[0] },
        .{ .config = (ConfigSnapshot{}).envelopes[1] },
    },

    pub fn resetConfig(self: *Bus) void {
        self.applyConfig(.{});
    }

    pub fn snapshotConfig(self: *const Bus) ConfigSnapshot {
        return .{
            .lfos = .{ self.lfos[0].config.clamped(), self.lfos[1].config.clamped() },
            .envelopes = .{ self.envelopes[0].config.clamped(), self.envelopes[1].config.clamped() },
        };
    }

    pub fn applyConfig(self: *Bus, cfg: ConfigSnapshot) void {
        for (&self.lfos, cfg.lfos) |*lfo, c| lfo.config = c.clamped();
        for (&self.envelopes, cfg.envelopes) |*env, c| env.config = c.clamped();
    }

    fn normalize(raw: f32, scale: f32) f32 {
        if (!std.math.isFinite(raw) or raw <= 0) return 0;
        return std.math.clamp(1.0 - @exp(-raw * scale), 0, 1);
    }

    pub fn update(self: *Bus, dt: f32, input: AudioInput) void {
        const safe_dt = if (std.math.isFinite(dt)) std.math.clamp(dt, 0, max_dt_seconds) else 0;
        if (rust.enabled) self.updateRust(safe_dt, input) else self.updateReference(safe_dt, input);
        self.advanceHistory(safe_dt);
    }

    fn updateRust(self: *Bus, dt: f32, input: AudioInput) void {
        var lfos: [2]rust.Lfo = undefined;
        var envs: [2]rust.Envelope = undefined;
        for (&self.lfos, &lfos) |*lfo, *state| {
            lfo.config = lfo.config.clamped();
            state.* = .{ .shape = @backingInt(lfo.config.shape), .rate = lfo.config.rate_hz, .phase = lfo.phase };
        }
        for (&self.envelopes, &envs) |*env, *state| {
            env.config = env.config.clamped();
            const c = env.config;
            state.* = .{ .source = @backingInt(c.source), .gain = c.gain, .attack = c.attack, .release = c.release, .value = env.value };
        }
        rust.zs_signals(dt, &.{ input.rms, input.bands[0], input.bands[1], input.bands[2], input.peak, input.energy, input.pulse }, &lfos, &envs, &self.values);
        for (&self.lfos, lfos, 0..) |*lfo, state, i| {
            lfo.phase = state.phase;
            lfo.output = self.values[@backingInt(Channel.lfo1) + i];
        }
        for (&self.envelopes, envs) |*env, state| env.value = state.value;
    }

    fn updateReference(self: *Bus, safe_dt: f32, input: AudioInput) void {
        const rms_norm = normalize(input.rms, 6.0);
        const bass_norm = normalize(input.bands[0], 5.0);
        const mid_norm = normalize(input.bands[1], 6.0);
        const high_norm = normalize(input.bands[2], 8.0);
        const peak_norm = if (std.math.isFinite(input.peak)) std.math.clamp(input.peak, 0, 1) else 0;
        const energy_norm = if (std.math.isFinite(input.energy)) std.math.clamp(input.energy / 1.5, 0, 1) else 0;
        const pulse_norm = if (std.math.isFinite(input.pulse)) std.math.clamp(input.pulse, 0, 1) else 0;

        self.set(.rms, rms_norm);
        self.set(.bass, bass_norm);
        self.set(.mid, mid_norm);
        self.set(.high, high_norm);
        self.set(.peak, peak_norm);
        self.set(.energy, energy_norm);
        self.set(.pulse, pulse_norm);
        self.set(.lfo1, self.lfos[0].step(safe_dt));
        self.set(.lfo2, self.lfos[1].step(safe_dt));

        const env_inputs = [_]f32{ rms_norm, bass_norm, mid_norm, high_norm, peak_norm };
        self.set(.env1, self.envelopes[0].step(safe_dt, env_inputs[@backingInt(self.envelopes[0].config.source)]));
        self.set(.env2, self.envelopes[1].step(safe_dt, env_inputs[@backingInt(self.envelopes[1].config.source)]));
    }

    fn advanceHistory(self: *Bus, safe_dt: f32) void {
        self.sample_phase += @as(f64, safe_dt) * history_hz;
        self.history_steps = @intFromFloat(self.sample_phase);
        self.sample_phase -= @floatFromInt(self.history_steps);
        for (0..self.history_steps) |_| self.recordHistory();
    }

    fn recordHistory(self: *Bus) void {
        for (0..Channel.count) |i| {
            self.history[i][self.cursor] = self.values[i];
        }
        self.cursor = (self.cursor + 1) % history_len;
    }

    fn set(self: *Bus, channel: Channel, val: f32) void {
        self.values[@backingInt(channel)] = std.math.clamp(val, 0, 1);
    }

    pub fn value(self: *const Bus, channel: Channel) f32 {
        return self.values[@backingInt(channel)];
    }

    /// Returns historical samples in chronological order (0 = oldest, history_len - 1 = newest).
    pub fn historyAt(self: *const Bus, channel: Channel, index: usize) f32 {
        const slot = (self.cursor + (index % history_len)) % history_len;
        return self.history[@backingInt(channel)][slot];
    }
};

pub var bus: Bus = .{};

test "signal channels have unique stable IDs and round-trip lookup" {
    for (Channel.all, 0..) |ch, i| {
        try std.testing.expectEqual(ch, Channel.fromId(ch.id()).?);
        for (Channel.all[i + 1 ..]) |other| {
            try std.testing.expect(!std.mem.eql(u8, ch.id(), other.id()));
        }
    }
    try std.testing.expectEqual(@as(?Channel, null), Channel.fromId("unknown.signal"));
}

test "LFO shapes stay bounded in [0, 1] and advance smoothly with dt" {
    inline for (std.meta.tags(LfoShape)) |shape| {
        var lfo: Lfo = .{ .config = .{ .shape = shape, .rate_hz = 1.0 } };
        var saw_high = false;
        var saw_low = false;
        for (0..100) |_| {
            const v = lfo.step(0.01);
            try std.testing.expect(std.math.isFinite(v) and v >= 0 and v <= 1);
            if (v > 0.75) saw_high = true;
            if (v < 0.25) saw_low = true;
        }
        try std.testing.expect(saw_high and saw_low);
    }
}

test "band envelopes track attack and release and sanitize NaN input" {
    var env: BandEnvelope = .{ .config = .{ .source = .bass, .gain = 1.0, .attack = 0.02, .release = 0.2 } };
    const hit = env.step(0.02, 0.8);
    try std.testing.expect(hit > 0.4 and hit <= 0.8);
    const decayed = env.step(0.05, 0);
    try std.testing.expect(decayed < hit and decayed > 0);
    const after_nan = env.step(std.math.nan(f32), std.math.nan(f32));
    try std.testing.expect(std.math.isFinite(after_nan) and after_nan >= 0 and after_nan <= 1);
}

test "signal bus normalizes audio, updates envelopes and LFOs, and records chronological history" {
    var b: Bus = .{};
    b.update(0.05, .{ .rms = 0.4, .bands = .{ 0.5, 0.2, 0.1 }, .peak = 0.7, .energy = 0.75, .pulse = 1.0 });
    try std.testing.expect(b.value(.rms) > 0.5);
    try std.testing.expect(b.value(.bass) > b.value(.high));
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), b.value(.peak), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), b.value(.energy), 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 1.0), b.value(.pulse), 0.001);
    try std.testing.expect(b.value(.env1) > 0);
    // Latest recorded history entry reflects the recorded bass value.
    try std.testing.expectApproxEqAbs(b.value(.bass), b.historyAt(.bass, history_len - 1), 0.001);
}

test "signal history covers the same time span across rendering rates" {
    for ([_]usize{ 10, 30, 60, 144 }) |fps| {
        var b: Bus = .{};
        for (0..fps) |_| b.update(1 / @as(f32, @floatFromInt(fps)), .{ .peak = 1 });
        try std.testing.expectEqual(@as(usize, history_hz), b.cursor);
        try std.testing.expectEqual(@as(f32, 1), b.historyAt(.peak, history_len - history_hz));
        try std.testing.expectEqual(@as(f32, 0), b.historyAt(.peak, history_len - history_hz - 1));
    }
}

test "Rust channels, envelopes, phases and signal history match Zig" {
    if (!rust.enabled) return error.SkipZigTest;
    var a: Bus = .{};
    var b = a;
    for (0..480) |i| {
        const t: f32 = @floatFromInt(i);
        const dt: f32 = if (i % 7 == 0) 0.1 else 1.0 / 60.0;
        const audio: AudioInput = .{ .rms = @sin(t), .bands = .{ @cos(t), 0.4, @sin(t / 5) }, .energy = t / 100, .pulse = @sin(t), .peak = if (i % 3 == 0) std.math.inf(f32) else 0.75 };
        a.lfos[0].config.shape = @fromBackingInt(@intCast(i % 4));
        a.envelopes[0].config.source = @fromBackingInt(@intCast(i % 5));
        b.applyConfig(a.snapshotConfig());
        a.update(dt, audio);
        b.updateReference(dt, audio);
        b.advanceHistory(dt);
        try std.testing.expectEqualSlices(f32, &b.values, &a.values);
    }
    try std.testing.expectEqualDeep(b, a);
}
