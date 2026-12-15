//! Shared in-memory WAV fixture for playback, queue and preview tests.
const std = @import("std");

/// Caller owns the zero-filled 16-bit PCM file and can overwrite the payload.
pub fn pcm16(frames: usize, channels: u16, sample_rate: u32) ![]u8 {
    const stride = channels * 2;
    const wav = try std.testing.allocator.alloc(u8, 44 + frames * stride);
    @memcpy(wav[0..4], "RIFF");
    std.mem.writeInt(u32, wav[4..8], @intCast(wav.len - 8), .little);
    @memcpy(wav[8..16], "WAVEfmt ");
    std.mem.writeInt(u32, wav[16..20], 16, .little);
    std.mem.writeInt(u16, wav[20..22], 1, .little);
    std.mem.writeInt(u16, wav[22..24], channels, .little);
    std.mem.writeInt(u32, wav[24..28], sample_rate, .little);
    std.mem.writeInt(u32, wav[28..32], sample_rate * stride, .little);
    std.mem.writeInt(u16, wav[32..34], stride, .little);
    std.mem.writeInt(u16, wav[34..36], 16, .little);
    @memcpy(wav[36..40], "data");
    std.mem.writeInt(u32, wav[40..44], @intCast(wav.len - 44), .little);
    @memset(wav[44..], 0);
    return wav;
}
