const std = @import("std");
const types = @import("types");
const core = @import("core.zig");
const graph_mod = @import("graph");
const Graph = graph_mod.Graph;
const Node = graph_mod.Node;
const WM = core.WM;

const pad = 6;

/// Global preview settings; individual workspaces can override them.
pub const Defaults = struct {
    bg: u32 = 0xFF1a1a2e,
    win_bg: u32 = 0xFF16213e,
    border: u32 = 0xFF4488ff,
    text: u32 = 0xe0e0e0,
    max_icon_size: ?u32 = null,
    font_buf: [256]u8 = undefined,
    font_len: usize = 0,

    pub fn font(self: *const Defaults) []const u8 {
        return if (self.font_len == 0) "sans:pixelsize=9" else self.font_buf[0..self.font_len];
    }

    pub fn set_font(self: *Defaults, name: []const u8) void {
        const n = @min(name.len, self.font_buf.len);
        @memcpy(self.font_buf[0..n], name[0..n]);
        self.font_len = n;
    }
};

pub fn style(d: *const Defaults, sub: *Graph) types.PreviewStyle {
    return .{
        .bg = sub.preview_bg orelse d.bg,
        .win_bg = sub.preview_win_bg orelse d.win_bg,
        .border = sub.preview_border orelse d.border,
        .text = sub.preview_text orelse d.text,
        .font = if (sub.preview_font_len) |len| sub.preview_font_buf[0..len] else d.font(),
    };
}

/// where each tiled node of sub appears inside a w by h preview.
pub fn layout(
    gpa: std.mem.Allocator,
    sub: *Graph,
    w: u32,
    h: u32,
    max_icon: ?u32,
    out: *std.ArrayListUnmanaged(types.PreviewItem),
) !void {
    out.clearRetainingCapacity();

    const src = bounds(sub) orelse return;
    const dst = place_of(src, w, h) orelse return; // too small to show anything
    const scale = @as(f32, @floatFromInt(dst.width)) / @as(f32, @floatFromInt(src.width));

    for (sub.nodes.items) |node| {
        if (node.floating or node.content == .empty) continue;

        const rx: i32 = @intFromFloat(@as(f32, @floatFromInt(node.x - src.x)) * scale + pad);
        const ry: i32 = @intFromFloat(@as(f32, @floatFromInt(node.y - src.y)) * scale + pad);
        const rw: u32 = @max(4, @as(u32, @intFromFloat(@as(f32, @floatFromInt(node.width)) * scale)));
        const rh: u32 = @max(4, @as(u32, @intFromFloat(@as(f32, @floatFromInt(node.height)) * scale)));

        var icon: u32 = 0;
        if (rw > 8 and rh > 8) {
            icon = @max(8, @min(rw, rh) * 2 / 3);
            if (max_icon) |cap| icon = @min(icon, cap);
        }

        const full: []const u8 = switch (node.content) {
            .window => if (node.info.class_len > 0) node.info.class() else "?",
            .workspace => "ws",
            .group => "group",
            .empty => unreachable,
        };

        try out.append(gpa, .{
            .rect = .{ .x = rx, .y = ry, .width = rw, .height = rh },
            .window = switch (node.content) {
                .window => |win| win,
                else => null,
            },
            .label = if (rw < 40) first_codepoint(full) else full,
            .icon_size = icon,
        });
    }
}

pub fn bounds(sub: *const Graph) ?types.Rect {
    var x1: i32 = std.math.maxInt(i32);
    var y1: i32 = std.math.maxInt(i32);
    var x2: i32 = std.math.minInt(i32);
    var y2: i32 = std.math.minInt(i32);
    for (sub.nodes.items) |node| {
        if (node.floating or node.content == .empty) continue;
        x1 = @min(x1, node.x);
        y1 = @min(y1, node.y);
        x2 = @max(x2, node.x + @as(i32, @intCast(node.width)));
        y2 = @max(y2, node.y + @as(i32, @intCast(node.height)));
    }
    if (x2 <= x1 or y2 <= y1) return null;
    return .{ .x = x1, .y = y1, .width = @intCast(x2 - x1), .height = @intCast(y2 - y1) };
}

pub fn place_of(src: types.Rect, w: u32, h: u32) ?types.Rect {
    if (w <= 2 * pad or h <= 2 * pad) return null;
    const src_w: f32 = @floatFromInt(src.width);
    const src_h: f32 = @floatFromInt(src.height);
    const scale = @min(@as(f32, @floatFromInt(w - 2 * pad)) / src_w, @as(f32, @floatFromInt(h - 2 * pad)) / src_h);
    return .{
        .x = pad,
        .y = pad,
        .width = @max(1, @as(u32, @intFromFloat(@round(src_w * scale)))),
        .height = @max(1, @as(u32, @intFromFloat(@round(src_h * scale)))),
    };
}

fn first_codepoint(s: []const u8) []const u8 {
    if (s.len == 0) return s;
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch 1;
    return s[0..@min(n, s.len)];
}

pub fn repaint_preview(wm: *WM, node: *Node) void {
    if (node.content != .workspace) return;
    const pw = node.preview_window orelse return;
    const sub = node.content.workspace;
    layout(
        wm.allocator,
        sub,
        node.width,
        node.height,
        wm.preview_defaults.max_icon_size,
        &wm.preview_items,
    ) catch return;
    wm.backend.draw_preview(pw, .{ .width = node.width, .height = node.height }, style(
        &wm.preview_defaults,
        sub,
    ), wm.preview_items.items);
}
