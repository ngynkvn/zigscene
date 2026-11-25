//! Session track queue, repeat mode, and A/B loop range without raylib state.
const std = @import("std");

pub const Repeat = enum {
    all,
    one,
    off,

    pub fn next(self: Repeat) Repeat {
        return switch (self) {
            .all => .one,
            .one => .off,
            .off => .all,
        };
    }

    pub fn label(self: Repeat) [:0]const u8 {
        return switch (self) {
            .all => "Repeat all",
            .one => "Repeat 1",
            .off => "No repeat",
        };
    }

    pub fn compactLabel(self: Repeat) [:0]const u8 {
        return switch (self) {
            .all => "All",
            .one => "Rep 1",
            .off => "Off",
        };
    }
};

/// Fixed-capacity track list with heap-owned paths so `Session` stays small on
/// browser stacks.
pub const TrackQueue = struct {
    pub const max_tracks = 64;

    entries: [max_tracks][]u8 = undefined,
    len: usize = 0,
    current: usize = 0,
    repeat: Repeat = .all,

    pub fn deinit(self: *TrackQueue, gpa: std.mem.Allocator) void {
        self.clear(gpa);
    }

    pub fn clear(self: *TrackQueue, gpa: std.mem.Allocator) void {
        for (self.entries[0..self.len]) |path| gpa.free(path);
        self.len = 0;
        self.current = 0;
    }

    pub fn replace(self: *TrackQueue, gpa: std.mem.Allocator, paths: []const []const u8) !void {
        const count = @min(paths.len, max_tracks);
        var next_entries: [max_tracks][]u8 = undefined;
        var built: usize = 0;
        errdefer for (next_entries[0..built]) |path| gpa.free(path);
        for (paths[0..count]) |path| {
            next_entries[built] = try gpa.dupe(u8, path);
            built += 1;
        }
        self.clear(gpa);
        @memcpy(self.entries[0..built], next_entries[0..built]);
        self.len = built;
        self.current = 0;
    }

    pub fn currentPath(self: *const TrackQueue) ?[]const u8 {
        if (self.len == 0 or self.current >= self.len) return null;
        return self.entries[self.current];
    }

    pub fn pathAt(self: *const TrackQueue, index: usize) ?[]const u8 {
        if (index >= self.len) return null;
        return self.entries[index];
    }

    /// Removes one entry (e.g. an unreadable file) and keeps `current` pointing
    /// at the same surviving track whenever possible.
    pub fn removeAt(self: *TrackQueue, gpa: std.mem.Allocator, index: usize) void {
        if (index >= self.len) return;
        gpa.free(self.entries[index]);
        if (index + 1 < self.len) {
            std.mem.copyForwards([]u8, self.entries[index .. self.len - 1], self.entries[index + 1 .. self.len]);
        }
        self.len -= 1;
        if (self.len == 0) {
            self.current = 0;
        } else if (index < self.current) {
            self.current -= 1;
        } else if (self.current >= self.len) {
            self.current = self.len - 1;
        }
    }

    /// Next track index for manual skip (`automatic == false`) or natural end of
    /// track (`automatic == true`).
    pub fn nextIndex(self: *const TrackQueue, automatic: bool) ?usize {
        if (self.len == 0) return null;
        if (automatic) {
            return switch (self.repeat) {
                .one => self.current,
                .all => (self.current + 1) % self.len,
                .off => if (self.current + 1 < self.len) self.current + 1 else null,
            };
        }
        if (self.len <= 1) return null;
        if (self.current + 1 < self.len) return self.current + 1;
        return if (self.repeat == .all) 0 else null;
    }

    /// Previous track index for manual skip.
    pub fn prevIndex(self: *const TrackQueue) ?usize {
        if (self.len <= 1) return null;
        if (self.current > 0) return self.current - 1;
        return if (self.repeat == .all) self.len - 1 else null;
    }

    pub fn canNext(self: *const TrackQueue) bool {
        return self.nextIndex(false) != null;
    }

    pub fn canPrev(self: *const TrackQueue) bool {
        return self.prevIndex() != null;
    }

    /// True when raylib's native stream looping can handle repeat seamlessly
    /// without advancing to another queued track.
    pub fn shouldLoopStream(self: *const TrackQueue, loop_active: bool) bool {
        if (loop_active) return false;
        return self.repeat == .one or (self.repeat == .all and self.len <= 1);
    }
};

/// Optional A/B loop bounds for the active track, in seconds.
pub const LoopRange = struct {
    pub const min_span_seconds: f32 = 0.25;

    a: ?f32 = null,
    b: ?f32 = null,

    pub fn active(self: LoopRange) bool {
        return self.a != null and self.b != null;
    }

    pub fn clear(self: *LoopRange) void {
        self.a = null;
        self.b = null;
    }

    pub fn setA(self: *LoopRange, seconds: f32, duration: f32) void {
        if (!std.math.isFinite(seconds) or !std.math.isFinite(duration) or duration <= min_span_seconds) return;
        const clamped = std.math.clamp(seconds, 0, duration - min_span_seconds);
        self.a = clamped;
        if (self.b) |end| {
            if (end < clamped + min_span_seconds) self.b = null;
        }
    }

    pub fn setB(self: *LoopRange, seconds: f32, duration: f32) void {
        if (!std.math.isFinite(seconds) or !std.math.isFinite(duration) or duration <= min_span_seconds) return;
        const clamped = std.math.clamp(seconds, 0, duration);
        const start = self.a orelse {
            self.a = 0;
            self.b = std.math.clamp(clamped, min_span_seconds, duration);
            return;
        };
        if (clamped >= start + min_span_seconds) {
            self.b = clamped;
        } else if (start - clamped >= min_span_seconds) {
            self.a = clamped;
            self.b = start;
        } else {
            const end = @min(duration, start + min_span_seconds);
            self.a = @max(0, end - min_span_seconds);
            self.b = end;
        }
    }

    /// Cycles none -> A set -> A/B active -> cleared.
    pub fn step(self: *LoopRange, seconds: f32, duration: f32) void {
        if (self.a == null) {
            self.setA(seconds, duration);
        } else if (self.b == null) {
            self.setB(seconds, duration);
        } else {
            self.clear();
        }
    }

    /// Returns `a` once playback reaches or passes `b`.
    pub fn wrapTarget(self: LoopRange, played: f32) ?f32 {
        const start = self.a orelse return null;
        const end = self.b orelse return null;
        if (!std.math.isFinite(played)) return null;
        return if (played >= end) start else null;
    }
};

test "track queue replaces, navigates, wraps, and respects repeat modes" {
    var queue: TrackQueue = .{};
    defer queue.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(?usize, null), queue.nextIndex(false));
    try std.testing.expectEqual(@as(?usize, null), queue.prevIndex());

    try queue.replace(std.testing.allocator, &.{ "a.wav", "b.wav", "c.wav" });
    try std.testing.expectEqual(@as(usize, 3), queue.len);
    try std.testing.expectEqualStrings("a.wav", queue.currentPath().?);
    try std.testing.expect(!queue.shouldLoopStream(false));

    // Default repeat (.all) wraps in both directions.
    try std.testing.expectEqual(@as(?usize, 2), queue.prevIndex());
    try std.testing.expectEqual(@as(?usize, 1), queue.nextIndex(false));
    queue.current = 2;
    try std.testing.expectEqual(@as(?usize, 0), queue.nextIndex(false));
    try std.testing.expectEqual(@as(?usize, 0), queue.nextIndex(true));

    // Repeat one keeps auto-advance on the current track and uses native stream looping.
    queue.repeat = .one;
    try std.testing.expect(queue.shouldLoopStream(false));
    try std.testing.expect(!queue.shouldLoopStream(true));
    try std.testing.expectEqual(@as(?usize, 2), queue.nextIndex(true));
    try std.testing.expectEqual(@as(?usize, null), queue.nextIndex(false));
    try std.testing.expectEqual(@as(?usize, 1), queue.prevIndex());

    // Repeat off stops at boundaries and disables native looping.
    queue.repeat = .off;
    try std.testing.expect(!queue.shouldLoopStream(false));
    try std.testing.expectEqual(@as(?usize, null), queue.nextIndex(true));
    try std.testing.expectEqual(@as(?usize, null), queue.nextIndex(false));
    queue.current = 0;
    try std.testing.expectEqual(@as(?usize, null), queue.prevIndex());
    try std.testing.expectEqual(@as(?usize, 1), queue.nextIndex(true));
}

test "single-track queue loops natively under repeat all and one only" {
    var queue: TrackQueue = .{};
    defer queue.deinit(std.testing.allocator);
    try queue.replace(std.testing.allocator, &.{"solo.wav"});
    try std.testing.expect(!queue.canNext());
    try std.testing.expect(!queue.canPrev());
    queue.repeat = .all;
    try std.testing.expect(queue.shouldLoopStream(false));
    try std.testing.expect(!queue.shouldLoopStream(true));
    queue.repeat = .one;
    try std.testing.expect(queue.shouldLoopStream(false));
    queue.repeat = .off;
    try std.testing.expect(!queue.shouldLoopStream(false));
}

test "removing a failed queued track preserves the active track index" {
    var queue: TrackQueue = .{};
    defer queue.deinit(std.testing.allocator);
    try queue.replace(std.testing.allocator, &.{ "bad.wav", "keep.wav", "broken.wav", "good.wav" });
    queue.current = 1;
    queue.removeAt(std.testing.allocator, 0);
    try std.testing.expectEqual(@as(usize, 0), queue.current);
    try std.testing.expectEqualStrings("keep.wav", queue.currentPath().?);
    queue.removeAt(std.testing.allocator, 1);
    try std.testing.expectEqual(@as(usize, 2), queue.len);
    try std.testing.expectEqualStrings("keep.wav", queue.currentPath().?);
    try std.testing.expectEqualStrings("good.wav", queue.pathAt(1).?);
}

test "A/B loop steps, clamps, swaps reversed points, and triggers wrap" {
    var loop: LoopRange = .{};
    // Too short or invalid durations are ignored.
    loop.step(0.1, 0.2);
    try std.testing.expectEqual(@as(?f32, null), loop.a);

    // Normal cycle: A -> B -> Clear.
    loop.step(2.0, 10.0);
    try std.testing.expectEqual(@as(?f32, 2.0), loop.a);
    try std.testing.expect(!loop.active());
    loop.step(6.0, 10.0);
    try std.testing.expect(loop.active());
    try std.testing.expectEqual(@as(?f32, 6.0), loop.b);
    try std.testing.expectEqual(@as(?f32, null), loop.wrapTarget(5.9));
    try std.testing.expectEqual(@as(?f32, 2.0), loop.wrapTarget(6.0));
    try std.testing.expectEqual(@as(?f32, 2.0), loop.wrapTarget(7.5));
    loop.step(4.0, 10.0);
    try std.testing.expect(!loop.active());
    try std.testing.expectEqual(@as(?f32, null), loop.a);

    // Setting B earlier than A swaps them so the range stays ordered.
    loop.setA(7.0, 10.0);
    loop.setB(3.0, 10.0);
    try std.testing.expectEqual(@as(?f32, 3.0), loop.a);
    try std.testing.expectEqual(@as(?f32, 7.0), loop.b);

    // Setting B too close to A enforces minimum span within track duration.
    loop.clear();
    loop.setA(9.9, 10.0);
    loop.setB(9.95, 10.0);
    try std.testing.expectApproxEqAbs(@as(f32, 9.75), loop.a.?, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 10.0), loop.b.?, 0.0001);
}
