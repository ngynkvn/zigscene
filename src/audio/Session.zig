//! Owns transitions between file playback and live capture.
const Session = @This();
const std = @import("std");
const capture = @import("capture.zig");
const config = @import("../core/config.zig");
const playback = @import("playback.zig");
const processor = @import("processor.zig");
const rl = @import("../raylib.zig");

resume_file_after_capture: bool = false,
resume_file_after_seek: bool = false,
seeking: bool = false,
applied_volume: f32 = -1,
notice: ?[:0]const u8 = null,
capture_devices: capture.Devices = .{},
selected_capture_mode: capture.Mode = .system,
capture_devices_loaded: bool = false,

pub fn refreshCaptureDevices(self: *Session) void {
    self.capture_devices = capture.enumerate(self.selected_capture_mode);
    self.capture_devices_loaded = true;
}

pub fn selectCaptureMode(self: *Session, mode: capture.Mode) void {
    if (capture.active or self.selected_capture_mode == mode) return;
    self.selected_capture_mode = mode;
    _ = capture.selectDevice(mode, -1);
    self.refreshCaptureDevices();
}

pub fn selectCaptureDevice(self: *Session, index: i32) void {
    if (capture.active) return;
    if (capture.selectDevice(self.selected_capture_mode, index)) self.notice = null;
}

pub fn selectedCaptureDevice(self: *const Session) i32 {
    return capture.selectedIndex(self.selected_capture_mode);
}

pub fn playFile(self: *Session, path: []const u8) void {
    if (!playback.loadFile(path)) {
        self.notice = "Could not open audio. Current source kept.";
        return;
    }
    self.notice = null;
    capture.stop();
    self.resume_file_after_capture = false;
    self.resume_file_after_seek = false;
    self.seeking = false;
    processor.selectSource(.file);
    playback.play();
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

fn startSelectedCapture(self: *Session) !void {
    self.notice = null;
    const was_capturing = capture.active;
    if (was_capturing) capture.stop();
    const resume_file = if (was_capturing) self.resume_file_after_capture else if (self.seeking) self.resume_file_after_seek else self.isFilePlaying();
    if (!was_capturing and !self.seeking and resume_file) playback.pause();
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
        self.seeking = false;
        return err;
    };
    self.resume_file_after_capture = resume_file;
    self.seeking = false;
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
    if (self.seeking or capture.active or !self.hasFile()) return;
    if (self.isFilePlaying()) {
        playback.pause();
    } else {
        playback.resumePlayback();
    }
}

pub fn beginSeek(self: *Session) void {
    if (self.seeking or capture.active or !self.hasFile()) return;
    self.resume_file_after_seek = self.isFilePlaying();
    self.seeking = true;
    if (self.resume_file_after_seek) playback.pause();
}

pub fn seekTo(self: *Session, seconds: f32) void {
    if (!self.seeking) self.beginSeek();
    if (self.seeking) playback.seek(seconds);
}

pub fn endSeek(self: *Session) void {
    if (!self.seeking) return;
    self.seeking = false;
    if (self.resume_file_after_seek and !capture.active and self.hasFile()) playback.resumePlayback();
    self.resume_file_after_seek = false;
}

pub fn update(self: *Session) void {
    if (@import("Picker.zig").poll()) |path| self.playFile(path);
    self.applyVolume();
    playback.pollPreview();
    if (self.isFilePlaying()) playback.UpdateMusicStream();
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

pub fn timePlayed(_: *const Session) f32 {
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
