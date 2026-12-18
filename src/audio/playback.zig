const std = @import("std");
const builtin = @import("builtin");
const native = builtin.os.tag != .emscripten;

const rl = @import("raylib");
const processor = @import("processor.zig");
const WaveformPreview = @import("WaveformPreview.zig");
const allocator = @import("../core/memory.zig").allocator;

var music = rl.Music{};
var worker_started = false;
var stream_stopped = false;
var track_finished = std.atomic.Value(bool).init(false);
extern fn zigscene_refill_start(callback: *const fn () callconv(.c) void) bool;
extern fn zigscene_refill_lock() void;
extern fn zigscene_refill_unlock() void;
extern fn zigscene_refill_stop() void;

fn lock() void {
    if (native and worker_started) zigscene_refill_lock();
}
fn unlock() void {
    if (native and worker_started) zigscene_refill_unlock();
}
fn refill() callconv(.c) void {
    if (rl.IsMusicStreamPlaying(music)) {
        rl.UpdateMusicStream(music);
        if (!rl.IsMusicStreamPlaying(music)) {
            stream_stopped = true;
            track_finished.store(true, .release);
        }
    }
}
fn stopWorker() void {
    if (native and worker_started) zigscene_refill_stop();
    worker_started = false;
}

pub fn hasFile() bool {
    return rl.IsMusicValid(music);
}
pub fn setLooping(enabled: bool) void {
    lock();
    defer unlock();
    if (!hasFile() or music.looping == enabled) return;
    if (enabled or stream_stopped) {
        music.looping = enabled;
        return;
    }
    // raylib counts decoded frames across loops, including buffered audio
    // past EOF. Simply clearing looping can underflow its frames-left count
    // and prevent queue advance. Refill from the audible position without
    // changing the analysis source (the file may be paused for capture).
    const was_playing = rl.IsMusicStreamPlaying(music);
    if (was_playing) rl.PauseMusicStream(music);
    const position = rl.GetMusicTimePlayed(music);
    music.looping = false;
    positionStream(position, was_playing);
    if (was_playing) rl.ResumeMusicStream(music);
}
pub fn takeTrackFinished() bool {
    return track_finished.swap(false, .acq_rel);
}
pub fn play() void {
    lock();
    defer unlock();
    stream_stopped = false;
    track_finished.store(false, .release);
    rl.PlayMusicStream(music);
    rl.UpdateMusicStream(music);
}
pub fn pause() void {
    lock();
    defer unlock();
    track_finished.store(false, .release);
    rl.PauseMusicStream(music);
}
pub fn resumePlayback() void {
    lock();
    defer unlock();
    if (!hasFile()) return;
    track_finished.store(false, .release);
    // A non-looping stream that reached EOF was stopped by raylib, so
    // `ResumeMusicStream` alone would leave it stopped.
    if (stream_stopped) {
        stream_stopped = false;
        rl.PlayMusicStream(music);
    }
    rl.UpdateMusicStream(music);
    rl.ResumeMusicStream(music);
}
pub fn seek(seconds: f32) void {
    lock();
    defer unlock();
    if (!hasFile() or !std.math.isFinite(seconds)) return;
    stream_stopped = false;
    track_finished.store(false, .release);
    const was_playing = rl.IsMusicStreamPlaying(music);
    // Ignore callbacks from the old position while the decoder is repositioned.
    processor.selectSource(.none);
    positionStream(seconds, was_playing);
    processor.selectSource(.file);
    if (was_playing) rl.ResumeMusicStream(music);
}

// With the refill lock held, reset the cursor that SeekMusicStream leaves
// untouched. Play marks both buffers empty, so no old audio can escape.
fn positionStream(seconds: f32, prefill: bool) void {
    rl.PlayMusicStream(music);
    rl.PauseMusicStream(music);
    rl.SeekMusicStream(music, seekTime(seconds, music.frameCount, music.stream.sampleRate));
    // raylib subtracts a full buffer even for a short tail. Leave paused
    // seeks unbuffered until resume so the displayed position stays exact.
    if (prefill) rl.UpdateMusicStream(music);
}

fn seekTime(seconds: f32, frames: u32, sample_rate: u32) f32 {
    if (frames == 0 or sample_rate == 0) return 0;
    const rate: f32 = @floatFromInt(sample_rate);
    var target = std.math.clamp(seconds, 0, @as(f32, @floatFromInt(frames - 1)) / rate);
    // On long tracks one f32 step can span several frames. Check the
    // product raylib casts to u32 against the exact frame count.
    while (@as(f64, target * rate) >= @as(f64, @floatFromInt(frames))) {
        target = std.math.nextAfter(f32, target, 0);
    }
    return target;
}

test "seek targets round back to frames strictly before EOF" {
    // raylib multiplies f32 seconds by sample rate before casting to an integer.
    for ([_]u32{ 1, 44_100, 26_460_000, 26_460_043, std.math.maxInt(u32) }) |frames| {
        const end = seekTime(1e6, frames, 44_100);
        const target: f64 = end * 44_100;
        const count: f64 = @floatFromInt(frames);
        try std.testing.expect(target < count);
        try std.testing.expectApproxEqAbs(count - 1, target, @max(1, count * 2 * std.math.floatEps(f32)));
    }
    try std.testing.expectEqual(0, seekTime(-1, 44_100, 44_100));
    try std.testing.expectEqual(0.5, seekTime(0.5, 44_100, 44_100));
}

var processor_attached = false;
var fnbuff: [256]u8 = @splat(0);
pub var filename: []u8 = fnbuff[0..0];
pub var waveform: WaveformPreview = .{};

fn truncateUtf8(text: []const u8, max_bytes: usize) []const u8 {
    if (text.len <= max_bytes) return text;
    var len = max_bytes;
    while (len > 0 and (text[len] & 0xc0) == 0x80) len -= 1;
    return text[0..len];
}

pub fn loadFile(path: []const u8) bool {
    // Validate first: a bad drop must not destroy the active stream or preview.
    const path_z = allocator.dupeSentinel(u8, path, 0) catch return false;
    defer allocator.free(path_z);
    const candidate = rl.LoadMusicStream(path_z.ptr);
    if (!rl.IsMusicValid(candidate)) return false;
    stopWorker();
    if (rl.IsMusicValid(music)) rl.UnloadMusicStream(music);
    music = candidate;
    stream_stopped = true;
    track_finished.store(false, .release);
    abandonPreview();
    waveform.clear();
    const cfilename = rl.GetFileName(path_z.ptr);
    const truncated = truncateUtf8(std.mem.span(cfilename), 160);
    @memcpy(fnbuff[0..truncated.len], truncated);
    filename = fnbuff[0..truncated.len];
    startPreview(path_z);
    if (!processor_attached) {
        rl.AttachAudioMixedProcessor(processor.audioStreamCallback);
        processor_attached = true;
    }
    if (native) {
        worker_started = zigscene_refill_start(refill);
        if (!worker_started) std.debug.print("Audio refill worker unavailable; falling back to frame updates.\n", .{});
    }
    return true;
}

const PreviewDecoder = opaque {};
// Keep these values in sync with the C bridge in preview_decoder.c.
const PreviewFormat = enum(c_int) {
    mp3,
    wav,
    ogg,
    flac,

    fn fromPath(path: []const u8) ?PreviewFormat {
        const extension = std.fs.path.extension(path);
        if (std.ascii.eqlIgnoreCase(extension, ".mp3")) return .mp3;
        if (std.ascii.eqlIgnoreCase(extension, ".wav")) return .wav;
        if (std.ascii.eqlIgnoreCase(extension, ".ogg")) return .ogg;
        if (std.ascii.eqlIgnoreCase(extension, ".flac")) return .flac;
        return null;
    }
};
extern fn zigscene_preview_open(path: [*:0]const u8, kind: PreviewFormat, frames: *u64, channels: *c_uint, rate: *c_uint) ?*PreviewDecoder;
extern fn zigscene_preview_read(decoder: *PreviewDecoder, out: [*]f32, capacity: c_uint) c_uint;
extern fn zigscene_preview_close(decoder: *PreviewDecoder) void;

const Cancellation = std.atomic.Value(bool);
fn buildWaveform(path: [*:0]const u8, out: *WaveformPreview) void {
    buildCancelable(path, out, null);
}
fn cancelled(cancel: ?*const Cancellation) bool {
    return if (cancel) |flag| flag.load(.acquire) else false;
}

/// Common native formats decode in fixed chunks; other formats use raylib's whole-file loader.
fn buildCancelable(path: [*:0]const u8, out: *WaveformPreview, cancel: ?*const Cancellation) void {
    if (cancelled(cancel)) return;
    if (if (native) PreviewFormat.fromPath(std.mem.span(path)) else null) |format| {
        var frames: u64 = 0;
        var channels: c_uint = 0;
        var rate: c_uint = 0;
        const decoder = zigscene_preview_open(path, format, &frames, &channels, &rate) orelse return;
        defer zigscene_preview_close(decoder);
        var builder = WaveformPreview.Builder.init(out, allocator, frames, channels, rate) catch return;
        defer builder.deinit();
        var samples: [8192]f32 = undefined;
        while (builder.frames < frames and !cancelled(cancel)) {
            const count = zigscene_preview_read(decoder, &samples, samples.len);
            if (count == 0) break;
            builder.append(samples[0 .. @as(usize, count) * channels]);
        }
        return;
    }
    if (!cancelled(cancel)) buildWaveformFallback(path, out);
}

fn buildWaveformFallback(path: [*:0]const u8, out: *WaveformPreview) void {
    const wave = rl.LoadWave(path);
    if (!rl.IsWaveValid(wave)) return;
    defer rl.UnloadWave(wave);
    const sample_count = @as(usize, wave.frameCount) * @as(usize, wave.channels);
    // 32-bit waves are already float (MP3 decodes this way); skip a full-size copy.
    if (wave.sampleSize == 32) {
        const samples: [*]const f32 = @ptrCast(@alignCast(wave.data));
        return out.build(samples[0..sample_count], wave.channels, wave.sampleRate);
    }
    const samples = rl.LoadWaveSamples(wave);
    if (samples == null) return;
    defer rl.UnloadWaveSamples(samples);
    out.build(samples[0..sample_count], wave.channels, wave.sampleRate);
}

const PreviewRequest = struct {
    path: [:0]u8,
    build: *const fn ([*:0]const u8, *WaveformPreview, ?*const Cancellation) void,

    fn deinit(request: PreviewRequest) void {
        allocator.free(request.path);
    }
};

/// Only one decode runs at a time. The render thread owns the job's lifetime;
/// the worker publishes its result before the render thread joins and frees it.
const PreviewJob = struct {
    done: std.atomic.Value(bool) = .init(false),
    request: PreviewRequest,
    thread: std.Thread = undefined,
    abandoned: bool = false,
    cancel: Cancellation = .init(false),
    preview: WaveformPreview = .{},

    fn run(job: *PreviewJob) void {
        job.request.build(job.request.path.ptr, &job.preview, &job.cancel);
        job.done.store(true, .release);
    }

    fn destroy(job: *PreviewJob) void {
        job.request.deinit();
        allocator.destroy(job);
    }
};
const can_spawn = native and !builtin.single_threaded;
var preview_job: ?*PreviewJob = null;
// Replaced on each track change; queued tracks hold only a path, never decoded PCM.
var pending_preview: ?PreviewRequest = null;

fn startPreview(path: [:0]const u8) void {
    if (can_spawn) {
        if (spawnPreview(path, buildCancelable)) return;
        // Never start a synchronous decode alongside an abandoned worker.
        if (preview_job != null) {
            std.debug.print("Waveform preview unavailable for this track.\n", .{});
            return;
        }
        std.debug.print("Waveform preview thread unavailable; building it inline.\n", .{});
    }
    buildWaveform(path.ptr, &waveform);
}

fn spawnPreview(path: [:0]const u8, build: *const fn ([*:0]const u8, *WaveformPreview, ?*const Cancellation) void) bool {
    abandonPreview();
    const request: PreviewRequest = .{
        .path = allocator.dupeSentinel(u8, path, 0) catch return false,
        .build = build,
    };
    if (preview_job != null) {
        pending_preview = request;
        return true;
    }
    if (launchPreview(request)) return true;
    request.deinit();
    return false;
}

/// Takes ownership of the request only if the worker starts successfully.
fn launchPreview(request: PreviewRequest) bool {
    std.debug.assert(preview_job == null);
    const job = allocator.create(PreviewJob) catch return false;
    job.* = .{ .request = request };
    job.thread = std.Thread.spawn(.{}, PreviewJob.run, .{job}) catch {
        allocator.destroy(job);
        return false;
    };
    preview_job = job;
    return true;
}

fn abandonPreview() void {
    if (pending_preview) |request| request.deinit();
    pending_preview = null;
    if (preview_job) |job| {
        job.abandoned = true;
        job.cancel.store(true, .release);
    }
}

fn stopPreview() void {
    if (!can_spawn) return;
    abandonPreview();
    if (preview_job) |job| {
        job.thread.join();
        job.destroy();
        preview_job = null;
    }
}

/// Adopts a finished background preview. Call once per frame.
pub fn pollPreview() void {
    if (!can_spawn) return;
    const job = preview_job orelse return;
    if (!job.done.load(.acquire)) return;
    job.thread.join();
    preview_job = null;
    if (!job.abandoned) {
        const revision = waveform.revision;
        waveform = job.preview;
        waveform.revision = revision +% 1;
    }
    job.destroy();
    if (pending_preview) |request| {
        pending_preview = null;
        if (!launchPreview(request)) {
            // The previous worker has been joined, so the fallback is also bounded.
            request.build(request.path.ptr, &waveform, null);
            request.deinit();
        }
    }
}

pub fn previewPending() bool {
    return pending_preview != null or (if (preview_job) |job| !job.abandoned else false);
}

pub fn shutdown() void {
    stopWorker();
    if (processor_attached) {
        rl.DetachAudioMixedProcessor(processor.audioStreamCallback);
        processor_attached = false;
    }
    if (rl.IsMusicValid(music)) rl.UnloadMusicStream(music);
    music = .{};
    stream_stopped = false;
    track_finished.store(false, .release);
    stopPreview();
    waveform.clear();
}
pub fn GetMusicTimePlayed() f32 {
    lock();
    defer unlock();
    return rl.GetMusicTimePlayed(music);
}
pub fn GetMusicTimeLength() f32 {
    lock();
    defer unlock();
    return rl.GetMusicTimeLength(music);
}
pub fn IsMusicStreamPlaying() bool {
    lock();
    defer unlock();
    return rl.IsMusicStreamPlaying(music);
}
pub fn UpdateMusicStream() void {
    // Browsers and failed worker starts retain the single-threaded path.
    if (!worker_started) refill();
}

const preview_test = struct {
    var release = std.atomic.Value(bool).init(false);
    var started = std.atomic.Value(usize).init(0);
    var skipped_started = std.atomic.Value(bool).init(false);

    fn build(path: [*:0]const u8, out: *WaveformPreview, _: ?*const Cancellation) void {
        _ = started.fetchAdd(1, .monotonic);
        if (std.mem.eql(u8, std.mem.span(path), "skipped.wav")) skipped_started.store(true, .release);
        while (!release.load(.acquire)) std.atomic.spinLoopHint();
        if (std.mem.eql(u8, std.mem.span(path), "latest.wav")) {
            out.build(&.{0.75}, 1, 44100);
        } else {
            out.build(&.{ 0.5, -1, 0.25 }, 1, 44100);
        }
    }

    fn reset() void {
        release.store(false, .release);
        started.store(0, .monotonic);
        skipped_started.store(false, .release);
    }

    fn cleanup() void {
        release.store(true, .release);
        stopPreview();
        waveform.clear();
    }
};

test "background preview is adopted once it finishes" {
    if (!can_spawn) return;
    preview_test.reset();
    defer preview_test.cleanup();
    waveform.clear();
    const revision = waveform.revision;
    try std.testing.expect(spawnPreview("song.wav", preview_test.build));
    pollPreview();
    try std.testing.expect(previewPending());
    try std.testing.expectEqual(@as(usize, 0), waveform.len);
    preview_test.release.store(true, .release);
    while (previewPending()) pollPreview();
    try std.testing.expectEqual(@as(usize, 3), waveform.len);
    try std.testing.expectEqual(@as(f32, 1), waveform.bins[1].peak);
    try std.testing.expect(waveform.revision != revision);
    waveform.clear();
}

test "an abandoned preview never replaces the next track's waveform" {
    if (!can_spawn) return;
    preview_test.reset();
    defer preview_test.cleanup();
    waveform.clear();
    try std.testing.expect(spawnPreview("old.wav", preview_test.build));
    abandonPreview();
    try std.testing.expect(!previewPending());
    preview_test.release.store(true, .release);
    while (preview_job != null) pollPreview();
    try std.testing.expectEqual(@as(usize, 0), waveform.len);
}

test "rapid track replacement keeps one decoder and only the latest pending preview" {
    if (!can_spawn) return;
    preview_test.reset();
    defer preview_test.cleanup();
    waveform.clear();
    const revision = waveform.revision;
    try std.testing.expect(spawnPreview("old.wav", preview_test.build));
    while (preview_test.started.load(.monotonic) == 0) std.atomic.spinLoopHint();
    const original_job = preview_job.?;
    for (0..100) |_| {
        try std.testing.expect(spawnPreview("skipped.wav", preview_test.build));
        pollPreview();
        try std.testing.expect(preview_job.? == original_job);
    }
    try std.testing.expect(spawnPreview("latest.wav", preview_test.build));
    try std.testing.expectEqual(@as(usize, 1), preview_test.started.load(.monotonic));
    try std.testing.expect(previewPending());
    preview_test.release.store(true, .release);
    while (previewPending()) pollPreview();
    try std.testing.expectEqual(@as(usize, 2), preview_test.started.load(.monotonic));
    try std.testing.expect(!preview_test.skipped_started.load(.acquire));
    try std.testing.expectEqual(@as(usize, 1), waveform.len);
    try std.testing.expectEqual(@as(f32, 0.75), waveform.bins[0].peak);
    try std.testing.expectEqual(revision +% 1, waveform.revision);
    try std.testing.expect(preview_job == null and pending_preview == null);
}

test "preview shutdown joins the active decoder and discards the pending track" {
    if (!can_spawn) return;
    preview_test.reset();
    defer preview_test.cleanup();
    waveform.clear();
    try std.testing.expect(spawnPreview("old.wav", preview_test.build));
    try std.testing.expect(spawnPreview("skipped.wav", preview_test.build));
    preview_test.release.store(true, .release);
    stopPreview();
    try std.testing.expect(preview_job == null and pending_preview == null);
    try std.testing.expect(!previewPending());
    try std.testing.expectEqual(@as(usize, 1), preview_test.started.load(.monotonic));
    try std.testing.expectEqual(@as(usize, 0), waveform.len);
    // Starting again must not retain stale requests or a joined thread handle.
    try std.testing.expect(spawnPreview("latest.wav", preview_test.build));
    while (previewPending()) pollPreview();
    try std.testing.expectEqual(@as(f32, 0.75), waveform.bins[0].peak);
    try std.testing.expect(!preview_test.skipped_started.load(.acquire));
}

extern fn test_refill_worker() c_int;
test "native refill worker survives render stalls and serializes controls" {
    if (native) try std.testing.expectEqual(@as(c_int, 0), test_refill_worker());
}

test "seeking after playback resets the buffer cursor and preserves pause" {
    if (!native) return;
    rl.SetTraceLogLevel(rl.LOG_NONE);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);
    rl.InitAudioDevice();
    defer rl.CloseAudioDevice();
    if (!rl.IsAudioDeviceReady()) return error.SkipZigTest;
    rl.SetMasterVolume(0);
    // A silent ten-second WAV exercises the real decoder and audio clock.
    const wav = try @import("test_wav.zig").pcm16(80000, 1, 8000);
    defer std.testing.allocator.free(wav);
    music = rl.LoadMusicStreamFromMemory(".wav", wav.ptr, @intCast(wav.len));
    defer shutdown();
    try std.testing.expect(hasFile());
    play();
    for (0..500) |_| {
        UpdateMusicStream();
        if (GetMusicTimePlayed() > 0.075) break;
        try std.Io.sleep(std.testing.io, .fromMilliseconds(10), .awake);
    }
    const clock_advanced = GetMusicTimePlayed() > 0.075;
    const previous_music = music;
    try std.testing.expect(!loadFile(".zig-cache/missing-track-for-test.wav"));
    try std.testing.expectEqual(previous_music.stream.buffer, music.stream.buffer);
    try std.testing.expect(IsMusicStreamPlaying());
    // Some headless/null devices initialize successfully without consuming PCM.
    // The cursor regression requires a running audio clock.
    if (!clock_advanced) return error.SkipZigTest;
    pause();
    try std.testing.expect(GetMusicTimePlayed() > 0.075);
    processor.selectSource(.file);
    // Seed both displayed analysis and pending PCM from the old position.
    var old_audio: [@import("../core/config.zig").Audio.buffer_size * 2]f32 = @splat(0.5);
    processor.audioStreamCallback(&old_audio, @intCast(old_audio.len / 2));
    try std.testing.expect(processor.update(0));
    try std.testing.expect(processor.current.rms_energy > 0);
    processor.audioStreamCallback(&old_audio, @intCast(old_audio.len / 2));
    seek(4);
    try std.testing.expectEqual(@as(f32, 0), processor.current.rms_energy);
    try std.testing.expect(!processor.update(0));
    for (processor.curr_buffer) |value| try std.testing.expectEqual(@as(f32, 0), value);
    for (processor.spectrum) |value| try std.testing.expectEqual(@as(f32, 0), value);
    try std.testing.expect(!IsMusicStreamPlaying());
    try std.testing.expectApproxEqAbs(@as(f32, 4), GetMusicTimePlayed(), 0.001);
    seek(2);
    try std.testing.expect(!IsMusicStreamPlaying());
    try std.testing.expectApproxEqAbs(@as(f32, 2), GetMusicTimePlayed(), 0.001);
    seek(-1);
    try std.testing.expectEqual(@as(f32, 0), GetMusicTimePlayed());
    setLooping(true);
    seek(20);
    const tail = GetMusicTimePlayed();
    try std.testing.expect(tail > 9.99 and tail < 10);
    setLooping(false);
    try std.testing.expect(!IsMusicStreamPlaying());
    try std.testing.expectApproxEqAbs(tail, GetMusicTimePlayed(), 0.001);
    seek(4);
    resumePlayback();
    try std.testing.expect(IsMusicStreamPlaying());
    seek(2);
    try std.testing.expect(IsMusicStreamPlaying());
}

fn expectMatchingPreviews(expected: *const WaveformPreview, actual: *const WaveformPreview) !void {
    try std.testing.expectEqual(expected.len, actual.len);
    for (expected.bins[0..expected.len], actual.bins[0..actual.len]) |want, got| {
        try std.testing.expectEqual(want.peak, got.peak);
        try std.testing.expectEqual(want.sample_count, got.sample_count);
        try std.testing.expectApproxEqAbs(want.square_sum, got.square_sum, 1e-10);
        try std.testing.expectApproxEqAbs(want.rms(), got.rms(), 1e-7);
        for (want.band_square_sum, got.band_square_sum) |x, y| try std.testing.expectApproxEqAbs(x, y, 1e-10);
    }
}

test "streaming WAV preview matches raylib decoding and handles missing files" {
    if (!native) return;
    // raylib logs to stdout, which Zig uses for its test-runner protocol.
    rl.SetTraceLogLevel(rl.LOG_NONE);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fmt.allocPrintSentinel(std.testing.allocator, ".zig-cache/tmp/{s}/preview.wav", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(path);
    const frames = 9007;
    const wav = try @import("test_wav.zig").pcm16(frames, 2, 44100);
    defer std.testing.allocator.free(wav);
    for (0..frames * 2) |i| std.mem.writeInt(i16, wav[44 + i * 2 ..][0..2], @intCast(@as(i32, @intCast(i % 1000)) * 60 - 30000), .little);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "preview.wav", .data = wav });
    var actual: WaveformPreview = .{};
    var expected: WaveformPreview = .{};
    buildWaveform(path, &actual);
    buildWaveformFallback(path, &expected);
    try std.testing.expectEqual(@as(usize, WaveformPreview.bin_count), actual.len);
    try expectMatchingPreviews(&expected, &actual);
    try tmp.dir.deleteFile(std.testing.io, "preview.wav");
    actual.clear();
    buildWaveform(path, &actual);
    try std.testing.expectEqual(@as(usize, 0), actual.len);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "preview.wav", .data = "invalid wave" });
    buildWaveform(path, &actual);
    try std.testing.expectEqual(@as(usize, 0), actual.len);
}

test "streaming FLAC preview matches whole-file decoding across chunks" {
    if (!native) return;
    try std.testing.expectEqual(@as(?PreviewFormat, .flac), PreviewFormat.fromPath("preview.flac"));
    try std.testing.expectEqual(@as(?PreviewFormat, .flac), PreviewFormat.fromPath("preview.FLAC"));

    rl.SetTraceLogLevel(rl.LOG_NONE);
    defer rl.SetTraceLogLevel(rl.LOG_INFO);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const mixed_case = try std.fmt.allocPrintSentinel(std.testing.allocator, ".zig-cache/tmp/{s}/preview.FlAc", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(mixed_case);
    const reference = try std.fmt.allocPrintSentinel(std.testing.allocator, ".zig-cache/tmp/{s}/reference.flac", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(reference);
    // Synthetic tones in 9,007 stereo frames at 48 kHz, encoded as 24-bit FLAC.
    const flac = @embedFile("testdata/preview.flac");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "reference.flac", .data = flac });
    var expected: WaveformPreview = .{};
    buildWaveformFallback(reference, &expected);
    // LoadWave accepts only .flac or .FLAC, so successful mixed-case decoding proves we streamed.
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "preview.FlAc", .data = flac });

    var actual: WaveformPreview = .{};
    buildWaveform(mixed_case, &actual);
    try std.testing.expectEqual(@as(usize, WaveformPreview.bin_count), actual.len);
    var sample_count: usize = 0;
    for (actual.bins[0..actual.len]) |bin| sample_count += bin.sample_count;
    try std.testing.expectEqual(@as(usize, 9007 * 2), sample_count);
    try expectMatchingPreviews(&expected, &actual);

    try tmp.dir.deleteFile(std.testing.io, "preview.FlAc");
    actual.clear();
    buildWaveform(mixed_case, &actual);
    try std.testing.expectEqual(@as(usize, 0), actual.len);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "preview.FlAc", .data = "invalid FLAC" });
    buildWaveform(mixed_case, &actual);
    try std.testing.expectEqual(@as(usize, 0), actual.len);
}

test "preview cancellation reaches the worker before shutdown joins" {
    if (!can_spawn) return;
    const Probe = struct {
        fn build(_: [*:0]const u8, _: *WaveformPreview, cancel: ?*const Cancellation) void {
            while (!cancelled(cancel)) std.atomic.spinLoopHint();
        }
    };
    try std.testing.expect(spawnPreview("cancel.wav", Probe.build));
    stopPreview();
    try std.testing.expect(preview_job == null);
}

test "filename truncation stays on UTF-8 codepoint boundaries" {
    // 3-byte UTF-8 character 'é' is 2 bytes (0xC3 0xA9); '♪' is 3 bytes (0xE2 0x99 0xAA).
    const title = "ab\xe2\x99\xaa\xe2\x99\xaa";
    try std.testing.expectEqualStrings("ab", truncateUtf8(title, 3));
    try std.testing.expectEqualStrings("ab", truncateUtf8(title, 4));
    try std.testing.expectEqualStrings("ab\xe2\x99\xaa", truncateUtf8(title, 5));
    try std.testing.expectEqualStrings(title, truncateUtf8(title, 16));
}
