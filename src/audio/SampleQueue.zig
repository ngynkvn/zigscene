//! Bounded stereo PCM queue shared by audio callbacks and the render thread.
//! Callbacks never wait for the consumer or allocate memory.
const std = @import("std");
const N = @import("../core/config.zig").Audio.buffer_size;
const channels = @import("../core/config.zig").Audio.channels;
const Queue = @This();

const buffered_blocks = 8;
pub const capacity_frames = N * buffered_blocks;
pub const Source = enum { none, file, capture };

mutex: std.atomic.Mutex = .unlocked,
source: Source = .none,
samples: [capacity_frames * channels]f32 = undefined,
read_frame: usize = 0,
write_frame: usize = 0,
frame_count: usize = 0,

pub fn submit(self: *Queue, from: Source, stereo: []const f32) void {
    std.debug.assert(stereo.len % channels == 0);
    if (!self.mutex.tryLock()) return;
    defer self.mutex.unlock();
    if (from != self.source) return;

    // A callback can exceed the entire queue. Only its newest frames can
    // survive, so bound the work under the lock to the queue's capacity.
    const frames: usize = @min(stereo.len / channels, capacity_frames);
    const recent = stereo[stereo.len - frames * channels ..];
    const first: usize = @min(frames, capacity_frames - self.write_frame);
    @memcpy(self.samples[self.write_frame * channels ..][0 .. first * channels], recent[0 .. first * channels]);
    @memcpy(self.samples[0 .. (frames - first) * channels], recent[first * channels ..]);
    self.write_frame = (self.write_frame + frames) % capacity_frames;
    const total = self.frame_count + frames;
    if (total > capacity_frames) {
        self.read_frame = (self.read_frame + total - capacity_frames) % capacity_frames;
    }
    self.frame_count = @min(total, capacity_frames);
}

/// Take a bounded snapshot ending at the newest complete block. Discard old
/// whole blocks when the renderer falls behind; retain the partial block so
/// callback boundaries do not change the analysis window alignment.
pub fn popLatestBlocks(self: *Queue, blocks: [][N * channels]f32) usize {
    if (blocks.len == 0 or !self.mutex.tryLock()) return 0;
    defer self.mutex.unlock();
    const available = self.frame_count / N;
    const count = @min(available, blocks.len);
    const skipped = (available - count) * N;
    self.read_frame = (self.read_frame + skipped) % capacity_frames;
    self.frame_count -= skipped;
    for (blocks[0..count]) |*block| self.readBlock(block);
    return count;
}

fn readBlock(self: *Queue, block: *[N * channels]f32) void {
    const first: usize = @min(N, capacity_frames - self.read_frame);
    @memcpy(block[0 .. first * channels], self.samples[self.read_frame * channels ..][0 .. first * channels]);
    @memcpy(block[first * channels ..], self.samples[0 .. (N - first) * channels]);
    self.read_frame = (self.read_frame + N) % capacity_frames;
    self.frame_count -= N;
}

pub fn selectSource(self: *Queue, source: Source) void {
    while (!self.mutex.tryLock()) std.atomic.spinLoopHint();
    defer self.mutex.unlock();
    self.read_frame = 0;
    self.write_frame = 0;
    self.frame_count = 0;
    self.source = source;
}

/// Drain the ring through the production batch reader, checking all complete
/// stereo frames in order. A partial callback must remain pending.
fn expectBlocks(queue: *Queue, expected: []const f32) !void {
    var blocks: [buffered_blocks][N * channels]f32 = undefined;
    const count = queue.popLatestBlocks(&blocks);
    try std.testing.expectEqual(expected.len, count * N * channels);
    for (blocks[0..count], 0..) |*block, i| {
        try std.testing.expectEqualSlices(f32, expected[i * block.len ..][0..block.len], block);
    }
    try std.testing.expectEqual(@as(usize, 0), queue.popLatestBlocks(&blocks));
}

test "partial callbacks produce one complete analysis block" {
    var queue: Queue = .{};
    queue.selectSource(.file);
    const first: [N]f32 = @splat(0.25);
    const second: [N]f32 = @splat(0.75);
    queue.submit(.file, &first);
    try expectBlocks(&queue, &.{});
    queue.submit(.file, &second);
    try expectBlocks(&queue, &(first ++ second));
}

test "overflow keeps the newest frames" {
    var queue: Queue = .{};
    queue.selectSource(.capture);
    const old: [capacity_frames * channels]f32 = @splat(1);
    const recent: [N * channels]f32 = @splat(2);
    queue.submit(.capture, &old);
    queue.submit(.capture, &recent);
    try expectBlocks(&queue, &(old[N * channels ..].* ++ recent));
}

test "source switch discards queued frames" {
    var queue: Queue = .{};
    const old: [N * channels]f32 = @splat(1);
    const recent: [N * channels]f32 = @splat(2);
    queue.selectSource(.file);
    queue.submit(.file, &old);
    queue.selectSource(.capture);
    queue.submit(.file, &old);
    try expectBlocks(&queue, &.{});
    queue.submit(.capture, &recent);
    try expectBlocks(&queue, &recent);
}

test "wrapped submissions and reads preserve stereo sample order" {
    var queue: Queue = .{};
    queue.selectSource(.file);
    var samples: [(capacity_frames + N) * channels]f32 = undefined;
    for (&samples, 0..) |*sample, i| sample.* = @floatFromInt(i);

    // Leave the write cursor partway through the final block of the ring.
    const initial = capacity_frames - N / 2;
    queue.submit(.file, samples[0 .. initial * channels]);
    const consumed = (buffered_blocks - 1) * N * channels;
    try expectBlocks(&queue, samples[0..consumed]);
    queue.submit(.file, samples[initial * channels ..]);
    try expectBlocks(&queue, samples[consumed..]);
}

test "partial overflow discards exactly the oldest frames" {
    var queue: Queue = .{};
    queue.selectSource(.file);
    var samples: [(capacity_frames + N / 2) * channels]f32 = undefined;
    for (&samples, 0..) |*sample, i| sample.* = @floatFromInt(i);
    queue.submit(.file, samples[0 .. capacity_frames * channels]);
    queue.submit(.file, samples[capacity_frames * channels ..]);
    const retained = samples[N / 2 * channels ..];
    try expectBlocks(&queue, retained);
}

test "oversized submission retains only its newest frames" {
    var queue: Queue = .{};
    queue.selectSource(.capture);
    var samples: [(capacity_frames + N / 2) * channels]f32 = undefined;
    for (&samples, 0..) |*sample, i| sample.* = @floatFromInt(i);
    // Start with pending data and a cursor that is not block-aligned.
    queue.submit(.capture, samples[0 .. channels * 3]);
    queue.submit(.capture, &samples);
    queue.submit(.capture, &.{});
    const retained = samples[samples.len - capacity_frames * channels ..];
    try expectBlocks(&queue, retained);
    queue.submit(.capture, samples[0 .. N * channels]);
    try expectBlocks(&queue, samples[0 .. N * channels]);
}

test "bounded snapshot catches up through a wrap and preserves partial frames" {
    var queue: Queue = .{};
    queue.selectSource(.capture);
    var input: [capacity_frames * channels]f32 = undefined;
    for (&input, 0..) |*sample, i| sample.* = @floatFromInt(i);
    // Start at a non-aligned cursor, then wrap the next submission.
    queue.submit(.capture, input[0 .. (3 * N + N / 2) * channels]);
    try expectBlocks(&queue, input[0 .. 3 * N * channels]);
    queue.submit(.capture, input[0 .. 6 * N * channels]);
    var latest: [4][N * channels]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 4), queue.popLatestBlocks(&latest));
    for (latest, 0..) |actual, i| {
        const start = (N + N / 2 + i * N) * channels;
        try std.testing.expectEqualSlices(f32, input[start..][0..actual.len], &actual);
    }
    try std.testing.expectEqual(@as(usize, 0), queue.popLatestBlocks(&latest));
    queue.submit(.capture, input[6 * N * channels ..][0 .. N / 2 * channels]);
    try expectBlocks(&queue, input[(5 * N + N / 2) * channels ..][0 .. N * channels]);
}
