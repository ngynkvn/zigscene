//! Owns transitions between file playback, the track queue, A/B looping, and live capture.
const Session = @This();
const std = @import("std");
const capture = @import("capture.zig");
const config = @import("../core/config.zig");
const playback = @import("playback.zig");
const processor = @import("processor.zig");
const Queue = @import("Queue.zig");
const rl = @import("raylib");

pub const Repeat = Queue.Repeat;
pub const LoopRange = Queue.LoopRange;
pub const max_queue_tracks = Queue.TrackQueue.max_tracks;
const queue_allocator = std.heap.c_allocator;

resume_file_after_capture: bool = false,
seek_drag: ?struct { was_playing: bool, target: ?f32 = null } = null,
applied_volume: f32 = -1,
notice: ?[:0]const u8 = null,
capture_devices: capture.Devices = .{},
selected_capture_mode: capture.Mode = .system,
capture_devices_loaded: bool = false,
queue: Queue.TrackQueue = .{},
loop: LoopRange = .{},

pub fn refreshCaptureDevices(self: *Session) void {
    self.capture_devices = capture.enumerate(self.selected_capture_mode);
    self.capture_devices_loaded = true;
}

pub fn selectCaptureMode(self: *Session, mode: capture.Mode) void {
    if (self.selected_capture_mode == mode) return;
    self.selected_capture_mode = mode;
    _ = capture.selectDevice(mode, -1);
    self.refreshCaptureDevices();
    if (capture.active) self.startSelectedCapture() catch {};
}

pub fn selectCaptureDevice(self: *Session, index: i32) void {
    if (capture.active and index == self.selectedCaptureDevice()) return;
    if (!capture.selectDevice(self.selected_capture_mode, index)) return;
    self.notice = null;
    if (capture.active) self.startSelectedCapture() catch {};
}

pub fn selectedCaptureDevice(self: *const Session) i32 {
    return capture.selectedIndex(self.selected_capture_mode);
}

fn syncLooping(self: *const Session) void {
    playback.setLooping(self.queue.shouldLoopStream(self.loop.active()));
}

fn activateLoadedFile(self: *Session) void {
    capture.stop();
    self.resume_file_after_capture = false;
    self.seek_drag = null;
    self.loop.clear();
    self.syncLooping();
    processor.selectSource(.file);
    playback.play();
}

pub fn playFile(self: *Session, path: []const u8) void {
    self.playFiles(&.{path});
}

/// Loads the first playable path and queues the remaining dropped paths.
/// Preserves the active source and queue when none of the paths can be opened.
pub fn playFiles(self: *Session, paths: []const []const u8) void {
    if (paths.len == 0) return;
    var first_ok: ?usize = null;
    for (paths, 0..) |path, i| {
        if (playback.loadFile(path)) {
            first_ok = i;
            break;
        }
    }
    const start = first_ok orelse {
        self.notice = "Could not open audio. Current source kept.";
        return;
    };
    const end = @min(paths.len, start + max_queue_tracks);
    self.queue.replace(queue_allocator, paths[start..end]) catch {
        self.queue.clear(queue_allocator);
    };
    self.notice = if (start > 0)
        "Skipped unreadable file(s)."
    else if (paths.len > end)
        "Queued first 64 tracks."
    else
        null;
    self.activateLoadedFile();
}

fn advance(self: *Session, forward: bool, automatic: bool) bool {
    if (capture.active or !self.hasFile()) return false;
    if (automatic and self.loop.active()) {
        playback.seek(self.loop.a.?);
        playback.resumePlayback();
        return true;
    }
    var skipped_any = false;
    while (true) {
        const target = if (forward) self.queue.nextIndex(automatic) else self.queue.prevIndex();
        const index = target orelse {
            if (skipped_any) self.notice = "Could not open queued track. Current track kept.";
            self.syncLooping();
            return false;
        };
        if (automatic and index == self.queue.current) {
            if (skipped_any) self.notice = "Skipped unreadable queued track.";
            self.syncLooping();
            playback.play();
            return true;
        }
        const path = self.queue.pathAt(index) orelse return false;
        if (playback.loadFile(path)) {
            self.queue.current = index;
            self.notice = if (skipped_any) "Skipped unreadable queued track." else null;
            self.activateLoadedFile();
            return true;
        }
        // Failed candidate leaves the active stream untouched; drop it from the queue.
        self.queue.removeAt(queue_allocator, index);
        skipped_any = true;
    }
}

pub fn nextTrack(self: *Session) void {
    _ = self.advance(true, false);
}

pub fn previousTrack(self: *Session) void {
    _ = self.advance(false, false);
}

pub fn cycleRepeat(self: *Session) void {
    self.queue.repeat = self.queue.repeat.next();
    self.syncLooping();
}

pub fn repeatMode(self: *const Session) Repeat {
    return self.queue.repeat;
}

pub fn queueLen(self: *const Session) usize {
    return self.queue.len;
}

pub fn queueIndex(self: *const Session) usize {
    return self.queue.current;
}

pub fn queueNameAt(self: *const Session, index: usize) ?[]const u8 {
    const path = self.queue.pathAt(index) orelse return null;
    return std.fs.path.basename(path);
}

pub fn selectTrack(self: *Session, index: usize) void {
    if (!capture.active and self.hasFile() and index == self.queue.current) return;
    const path = self.queue.pathAt(index) orelse return;
    if (playback.loadFile(path)) {
        self.queue.current = index;
        self.notice = null;
        self.activateLoadedFile();
    } else {
        // Never remove the queue entry backed by the still-playing stream.
        if (!(self.hasFile() and index == self.queue.current)) {
            self.queue.removeAt(queue_allocator, index);
        }
        self.notice = "Could not open queued track. Current source kept.";
        self.syncLooping();
    }
}

pub fn canNextTrack(self: *const Session) bool {
    return !capture.active and self.hasFile() and self.queue.canNext();
}

pub fn canPreviousTrack(self: *const Session) bool {
    return !capture.active and self.hasFile() and self.queue.canPrev();
}

pub fn stepLoop(self: *Session) void {
    if (capture.active or !self.hasFile()) return;
    self.loop.step(self.timePlayed(), self.timeLength());
    self.syncLooping();
}

pub fn clearLoop(self: *Session) void {
    if (self.loop.a == null and self.loop.b == null) return;
    self.loop.clear();
    self.syncLooping();
}

pub fn startCapture(self: *Session, mode: capture.Mode, device_index: i32) !void {
    if (@import("builtin").os.tag == .emscripten) {
        self.notice = "Live capture is unavailable here. Drop an audio file.";
        return error.CaptureUnsupported;
    }
    self.selected_capture_mode = mode;
    self.refreshCaptureDevices();
    if (!capture.selectDevice(mode, device_index)) {
        self.notice = "Capture device unavailable. Open Audio devices and refresh.";
        return error.CaptureFailed;
    }
    try self.startSelectedCapture();
}

// Commit a drag without briefly resuming the file before capture.
fn pauseForCapture(self: *Session) bool {
    if (self.isSeeking()) return self.commitSeek();
    if (!self.isFilePlaying()) return false;
    playback.pause();
    return true;
}

fn startSelectedCapture(self: *Session) !void {
    self.notice = null;
    const was_capturing = capture.active;
    if (was_capturing) capture.stop();
    const resume_file = if (was_capturing) self.resume_file_after_capture else self.pauseForCapture();
    processor.selectSource(.capture);
    capture.startSelected(self.selected_capture_mode) catch |err| {
        self.notice = if (err == error.CaptureUnsupported)
            "Live capture is unavailable here. Drop an audio file."
        else if (err == error.CaptureDeviceUnavailable)
            "Capture device disconnected. Open Audio devices and refresh."
        else
            "Capture failed. Open Audio devices and choose an input.";
        processor.selectSource(if (self.hasFile()) .file else .none);
        if (resume_file) playback.resumePlayback();
        self.resume_file_after_capture = false;
        return err;
    };
    self.resume_file_after_capture = resume_file;
}

pub fn stopCapture(self: *Session) void {
    if (!capture.active) return;
    capture.stop();
    processor.selectSource(if (self.hasFile()) .file else .none);
    if (self.resume_file_after_capture and self.hasFile()) playback.resumePlayback();
    self.resume_file_after_capture = false;
}

pub fn toggleCapture(self: *Session) void {
    if (capture.active) {
        self.stopCapture();
    } else {
        self.startSelectedCapture() catch {};
    }
}

pub fn togglePlayback(self: *Session) void {
    if (self.isSeeking() or capture.active or !self.hasFile()) return;
    if (self.isFilePlaying()) {
        playback.pause();
    } else {
        playback.resumePlayback();
    }
}

pub fn isSeeking(self: *const Session) bool {
    return self.seek_drag != null;
}

pub fn beginSeek(self: *Session) void {
    if (self.isSeeking() or capture.active or !self.hasFile()) return;
    const playing = self.isFilePlaying();
    if (playing) playback.pause();
    self.seek_drag = .{ .was_playing = playing };
}

/// Preview the drag without rewinding a compressed stream on every frame.
pub fn seekTo(self: *Session, seconds: f32) void {
    if (!std.math.isFinite(seconds)) return;
    self.beginSeek();
    if (self.seek_drag) |*drag| {
        if (drag.target == null) processor.selectSource(.file);
        drag.target = std.math.clamp(seconds, 0, self.timeLength());
    }
}

/// Return whether playback was running when the gesture started.
fn commitSeek(self: *Session) bool {
    const drag = self.seek_drag orelse return false;
    self.seek_drag = null;
    if (drag.target) |seconds| playback.seek(seconds);
    return drag.was_playing;
}

pub fn endSeek(self: *Session) void {
    if (self.commitSeek()) playback.resumePlayback();
}

pub fn update(self: *Session) void {
    if (@import("Picker.zig").poll()) |path| self.playFile(path);
    self.applyVolume();
    playback.pollPreview();
    if (self.isFilePlaying()) playback.UpdateMusicStream();
    if (!capture.active and !self.isSeeking() and self.hasFile()) {
        if (playback.takeTrackFinished()) {
            _ = self.advance(true, true);
        } else if (self.isFilePlaying()) {
            if (self.loop.wrapTarget(self.timePlayed())) |start| playback.seek(start);
        }
    }
}

/// Clamps the GUI value before it reaches raylib's global audio mixer.
pub fn normalizeVolume(value: f32) f32 {
    return std.math.clamp(value, 0, 1);
}

fn applyVolume(self: *Session) void {
    const volume = normalizeVolume(config.Audio.volume);
    config.Audio.volume = volume;
    if (volume == self.applied_volume) return;
    rl.SetMasterVolume(volume);
    self.applied_volume = volume;
}

pub fn shutdown(self: *Session) void {
    capture.stop();
    playback.shutdown();
    processor.selectSource(.none);
    self.queue.deinit(queue_allocator);
    self.* = .{};
}

pub fn listDevices() void {
    capture.listDevices();
}

pub fn captureActive(_: *const Session) bool {
    return capture.active;
}

pub fn captureMode(_: *const Session) capture.Mode {
    return capture.mode;
}

pub fn hasFile(_: *const Session) bool {
    return playback.hasFile();
}

pub fn isFilePlaying(self: *const Session) bool {
    return self.hasFile() and playback.IsMusicStreamPlaying();
}

pub fn filename(_: *const Session) []const u8 {
    return playback.filename;
}

pub fn timePlayed(self: *const Session) f32 {
    if (self.seek_drag) |drag| {
        if (drag.target) |seconds| return seconds;
    }
    return playback.GetMusicTimePlayed();
}

pub fn timeLength(_: *const Session) f32 {
    return playback.GetMusicTimeLength();
}

pub fn waveform(_: *const Session) *const @import("WaveformPreview.zig") {
    return &playback.waveform;
}

test "master volume stays within the mixer range" {
    try std.testing.expectEqual(@as(f32, 0), normalizeVolume(-0.1));
    try std.testing.expectEqual(@as(f32, 0.4), normalizeVolume(0.4));
    try std.testing.expectEqual(@as(f32, 1), normalizeVolume(1.1));
}

fn writeSilentWav(dir: std.Io.Dir, name: []const u8, frames: u32) !void {
    const wav = try @import("test_wav.zig").pcm16(frames, 1, 8000);
    defer std.testing.allocator.free(wav);
    try dir.writeFile(std.testing.io, .{ .sub_path = name, .data = wav });
}

test "session queues dropped files, skips invalid entries, and preserves active track on failure" {
    if (@import("builtin").os.tag == .emscripten) return;
    rl.SetTraceLogLevel(rl.LOG_NONE);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);
    rl.InitAudioDevice();
    defer rl.CloseAudioDevice();
    if (!rl.IsAudioDeviceReady()) return error.SkipZigTest;
    rl.SetMasterVolume(0);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSilentWav(tmp.dir, "one.wav", 16000);
    try writeSilentWav(tmp.dir, "two.wav", 16000);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "broken.wav", .data = "not a wav" });

    const one = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/one.wav", .{tmp.sub_path});
    defer std.testing.allocator.free(one);
    const two = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/two.wav", .{tmp.sub_path});
    defer std.testing.allocator.free(two);
    const broken = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/broken.wav", .{tmp.sub_path});
    defer std.testing.allocator.free(broken);

    var session: Session = .{};
    defer session.shutdown();

    // Dropping a broken file before valid tracks skips it and queues the rest.
    session.playFiles(&.{ broken, one, broken, two });
    try std.testing.expect(session.hasFile());
    try std.testing.expectEqualStrings("one.wav", session.filename());
    try std.testing.expectEqual(@as(usize, 3), session.queueLen());
    try std.testing.expectEqual(@as(usize, 0), session.queueIndex());
    try std.testing.expect(session.notice != null);

    // Next skips the broken queued track, removes it, and loads two.wav.
    session.nextTrack();
    try std.testing.expectEqualStrings("two.wav", session.filename());
    try std.testing.expectEqual(@as(usize, 2), session.queueLen());
    try std.testing.expectEqual(@as(usize, 1), session.queueIndex());

    // Dropping only invalid files preserves the active track and queue.
    session.playFiles(&.{broken});
    try std.testing.expectEqualStrings("two.wav", session.filename());
    try std.testing.expectEqual(@as(usize, 2), session.queueLen());
    try std.testing.expect(session.notice != null);

    // Repeat mode cycles and A/B loop clears when switching tracks.
    session.loop.setA(0.2, 2.0);
    session.loop.setB(1.0, 2.0);
    try std.testing.expect(session.loop.active());
    session.previousTrack();
    try std.testing.expectEqualStrings("one.wav", session.filename());
    try std.testing.expect(!session.loop.active());

    try std.testing.expectEqual(Repeat.all, session.repeatMode());
    session.cycleRepeat();
    try std.testing.expectEqual(Repeat.one, session.repeatMode());
    session.cycleRepeat();
    try std.testing.expectEqual(Repeat.off, session.repeatMode());
    try std.testing.expect(!session.canPreviousTrack());
    try std.testing.expect(session.canNextTrack());

    // Selecting the active track is a no-op and does not evict it; selecting another loads it.
    session.selectTrack(session.queueIndex());
    try std.testing.expectEqualStrings("one.wav", session.filename());
    try std.testing.expectEqual(@as(usize, 2), session.queueLen());
    session.selectTrack(1);
    try std.testing.expectEqualStrings("two.wav", session.filename());
    session.selectTrack(0);
    try std.testing.expectEqualStrings("one.wav", session.filename());

    // Stepping and clearing A/B loop on an active file works cleanly.
    session.stepLoop();
    try std.testing.expect(session.loop.a != null);
    try std.testing.expect(!session.loop.active());
    session.stepLoop();
    try std.testing.expect(session.loop.active());
    session.clearLoop();
    try std.testing.expectEqual(@as(?f32, null), session.loop.a);
    try std.testing.expectEqual(@as(?f32, null), session.loop.b);
}

test "turning off repeat after a wrap advances the queue on playback or resume" {
    if (@import("builtin").os.tag == .emscripten) return;
    rl.SetTraceLogLevel(rl.LOG_NONE);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);
    rl.InitAudioDevice();
    defer rl.CloseAudioDevice();
    if (!rl.IsAudioDeviceReady()) return error.SkipZigTest;
    rl.SetMasterVolume(0);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const wav = try @import("test_wav.zig").pcm16(44100, 1, 44100);
    defer std.testing.allocator.free(wav);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "loop.wav", .data = wav });
    const path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/loop.wav", .{tmp.sub_path});
    defer std.testing.allocator.free(path);

    for ([_]bool{ false, true }) |paused| {
        var session: Session = .{};
        defer session.shutdown();
        session.playFiles(&.{ path, path });
        session.cycleRepeat(); // Repeat 1
        session.seekTo(0.99);
        const start = session.timePlayed();
        try std.testing.expectApproxEqAbs(@as(f32, 0.99), start, 0.001);
        session.endSeek();
        try std.testing.expect(session.isFilePlaying());
        // Only skip a stationary clock. Movement without a wrap is a failure.
        var advanced = false;
        for (0..500) |_| {
            session.update();
            const position = session.timePlayed();
            if (position != start) advanced = true;
            if (position > 0.025 and position < 0.25) break;
            try std.Io.sleep(std.testing.io, .fromMilliseconds(10), .awake);
        } else {
            if (!advanced) return error.SkipZigTest;
            return error.RepeatDidNotWrap;
        }
        try std.testing.expectEqual(0, session.queueIndex());

        if (paused) session.togglePlayback();
        const before = session.timePlayed();
        session.cycleRepeat(); // No repeat
        try std.testing.expectEqual(!paused, session.isFilePlaying());
        if (paused) {
            try std.testing.expectApproxEqAbs(before, session.timePlayed(), 0.001);
            session.togglePlayback();
        }
        for (0..300) |_| {
            session.update();
            if (session.queueIndex() == 1) break;
            try std.Io.sleep(std.testing.io, .fromMilliseconds(10), .awake);
        }
        try std.testing.expectEqual(1, session.queueIndex());
        try std.testing.expect(session.isFilePlaying());
    }
}

test "scrubbing previews only the latest position and commits once to the same track" {
    if (@import("builtin").os.tag == .emscripten) return;
    rl.SetTraceLogLevel(rl.LOG_NONE);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);
    rl.InitAudioDevice();
    defer rl.CloseAudioDevice();
    if (!rl.IsAudioDeviceReady()) return error.SkipZigTest;
    rl.SetMasterVolume(0);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeSilentWav(tmp.dir, "drag.wav", 80_000);
    const path = try std.fmt.allocPrint(std.testing.allocator, ".zig-cache/tmp/{s}/drag.wav", .{tmp.sub_path});
    defer std.testing.allocator.free(path);

    var session: Session = .{};
    defer session.shutdown();
    session.playFiles(&.{ path, path });
    session.togglePlayback();
    const initial = playback.GetMusicTimePlayed();
    session.seekTo(20);
    try std.testing.expectApproxEqAbs(@as(f32, 10), session.timePlayed(), 0.001);
    session.seekTo(-1);
    try std.testing.expectEqual(0, session.timePlayed());
    session.seekTo(6);
    session.seekTo(3);
    session.seekTo(std.math.nan(f32));
    session.playFile("missing-scrub-target.wav");
    try std.testing.expectEqual(3, session.timePlayed());
    try std.testing.expectEqual(initial, playback.GetMusicTimePlayed());
    session.endSeek();
    try std.testing.expect(!session.isFilePlaying());
    try std.testing.expectApproxEqAbs(@as(f32, 3), playback.GetMusicTimePlayed(), 0.001);

    // Capture takes over the paused file and inherits the intent to resume.
    session.togglePlayback();
    session.seekTo(5);
    try std.testing.expect(session.pauseForCapture());
    try std.testing.expect(!session.isFilePlaying());
    try std.testing.expectApproxEqAbs(@as(f32, 5), playback.GetMusicTimePlayed(), 0.001);
    playback.seek(4);
    session.endSeek(); // Late pointer release must not replay the last gesture.
    try std.testing.expectApproxEqAbs(@as(f32, 4), playback.GetMusicTimePlayed(), 0.001);
    try std.testing.expect(!session.isFilePlaying());

    session.togglePlayback();
    session.seekTo(8);
    try std.testing.expect(!session.isFilePlaying());
    session.nextTrack();
    session.endSeek();
    try std.testing.expectEqual(1, session.queueIndex());
    try std.testing.expect(session.isFilePlaying());
    try std.testing.expect(session.timePlayed() < 2);
}
