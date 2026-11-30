//! Managed pool of RGBA8 RenderTexture2D targets for TOP graph nodes and
//! ping-pong Feedback history buffers. Zero GPU leaks across resize, delete, and exit.
const rl = @import("../raylib.zig");
const Graph = @import("Graph.zig").Graph;
const max_nodes = @import("Graph.zig").max_nodes;

const TexturePool = @This();

const Slot = struct {
    rt: ?rl.RenderTexture2D = null,
    node_id: u16 = 0,
};

outputs: [max_nodes]Slot = @splat(.{}),
feedback: [max_nodes]Slot = @splat(.{}),
width: i32 = 0,
height: i32 = 0,

pub fn deinit(self: *TexturePool) void {
    for (&self.outputs) |*slot| unloadSlot(slot);
    for (&self.feedback) |*slot| unloadSlot(slot);
    self.width = 0;
    self.height = 0;
}

fn unloadSlot(slot: *Slot) void {
    if (slot.rt) |rt| rl.UnloadRenderTexture(rt);
    slot.* = .{};
}

pub fn ensureSize(self: *TexturePool, width: i32, height: i32) void {
    const w = @max(1, width);
    const h = @max(1, height);
    if (self.width == w and self.height == h) return;
    self.deinit();
    self.width = w;
    self.height = h;
}

fn findOrAlloc(self: *TexturePool, table: *[max_nodes]Slot, node_id: u16, clear_on_new: bool) ?*rl.RenderTexture2D {
    if (self.width <= 0 or self.height <= 0 or node_id == 0) return null;
    for (table) |*slot| {
        if (slot.node_id == node_id and slot.rt != null) return &slot.rt.?;
    }
    for (table) |*slot| {
        if (slot.rt == null) {
            const rt = rl.LoadRenderTexture(self.width, self.height);
            if (!rl.rl.IsRenderTextureValid(rt)) {
                rl.UnloadRenderTexture(rt);
                return null;
            }
            if (clear_on_new) {
                rl.BeginTextureMode(rt);
                rl.rl.ClearBackground(.{ .r = 0, .g = 0, .b = 0, .a = 0 });
                rl.EndTextureMode();
            }
            slot.* = .{ .rt = rt, .node_id = node_id };
            return &slot.rt.?;
        }
    }
    return null;
}

pub fn acquireOutput(self: *TexturePool, node_id: u16) ?rl.RenderTexture2D {
    const ptr = self.findOrAlloc(&self.outputs, node_id, false) orelse return null;
    return ptr.*;
}

pub fn acquireFeedback(self: *TexturePool, node_id: u16) ?rl.RenderTexture2D {
    const ptr = self.findOrAlloc(&self.feedback, node_id, true) orelse return null;
    return ptr.*;
}

/// Ping-pong swaps a Feedback node's current output FBO with its previous-frame buffer
/// in O(1) without copying pixels. Returns the newly stored (current-frame) texture.
pub fn swapFeedback(self: *TexturePool, node_id: u16) ?rl.Texture2D {
    var out_slot: ?*Slot = null;
    var fb_slot: ?*Slot = null;
    for (&self.outputs) |*s| if (s.node_id == node_id and s.rt != null) {
        out_slot = s;
        break;
    };
    for (&self.feedback) |*s| if (s.node_id == node_id and s.rt != null) {
        fb_slot = s;
        break;
    };
    if (out_slot == null or fb_slot == null) return null;
    const tmp = out_slot.?.rt;
    out_slot.?.rt = fb_slot.?.rt;
    fb_slot.?.rt = tmp;
    return fb_slot.?.rt.?.texture;
}

/// Frees any GPU render targets belonging to nodes removed from the graph.
pub fn prune(self: *TexturePool, graph: *const Graph) void {
    for (&self.outputs) |*slot| {
        if (slot.rt != null and graph.findById(slot.node_id) == null) unloadSlot(slot);
    }
    for (&self.feedback) |*slot| {
        const idx = graph.findById(slot.node_id);
        if (slot.rt != null and (idx == null or graph.nodes[idx.?].kind != .fx_feedback)) unloadSlot(slot);
    }
}
