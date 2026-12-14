//! Headless analysis API. The caller owns one analyzer per audio stream.
const Reference = @import("analysis/Analyzer.zig");
pub const Block = Reference.Block;
pub const Settings = Reference.Settings;
pub const Result = Reference.Result;
pub const max_blocks = Reference.max_blocks;
pub const audio_hold_seconds = Reference.audio_hold_seconds;
pub const Analyzer = Reference;
pub const backend = "zig";
