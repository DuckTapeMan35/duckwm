const std = @import("std");
const graph_mod = @import("graph");
const core = @import("../core.zig");
const command = @import("../command.zig");
const animation = @import("../animation.zig");
const input_bar = @import("../input_bar.zig");
const util = @import("util.zig");
const types = @import("types");
const scopes = @import("../scopes.zig");
const workspace_settings = @import("../workspace_settings.zig");

const WM = core.WM;
const Graph = graph_mod.Graph;
const Node = graph_mod.Node;
const Value = command.Value;
const Gaps = command.Gaps;
const Args = util.Args;
const Allocator = std.mem.Allocator;

/// Repaint at commit: the scene picks up color changes, and a rollback repaints the old ones.
fn repaint(wm: *WM) !void {
    try wm.flush(wm.current_graph);
}

fn workspace_node(wm: *WM, id: command.NodeId) ?*Node {
    const n = wm.get_node_by_id(id) orelse return null;
    return if (n.content == .workspace) n else null;
}

// ---- default colors and width ----
pub fn set_default_focused_border_color(wm: *WM, args: Args(.set_default_focused_border_color), _: Allocator) !Value {
    wm.default_border_color_focused = args.color;
    try repaint(wm);
    return .nil;
}

pub fn set_default_unfocused_border_color(wm: *WM, args: Args(.set_default_unfocused_border_color), _: Allocator) !Value {
    wm.default_border_color_unfocused = args.color;
    try repaint(wm);
    return .nil;
}

pub fn set_default_urgent_border_color(wm: *WM, args: Args(.set_default_urgent_border_color), _: Allocator) !Value {
    wm.default_border_color_urgent = args.color;
    try repaint(wm);
    return .nil;
}

pub fn set_border_width(wm: *WM, args: Args(.set_border_width), _: Allocator) !Value {
    wm.border_width = @intCast(args.width);
    wm.backend.publish_frame_extents(args.width);
    wm.relayout();
    return .nil;
}

pub fn set_corner_radius(wm: *WM, args: Args(.set_corner_radius), _: Allocator) !Value {
    wm.corner_radius = args.radius;
    try repaint(wm);
    return .nil;
}

pub fn set_shadow(wm: *WM, args: Args(.set_shadow), _: Allocator) !Value {
    wm.shadow = .{
        .shadow = .{ .blur = args.blur, .spread = args.spread, .x = args.x, .y = args.y, .color = args.color },
        .unfocused_color = args.unfocused_color,
    };
    try repaint(wm);
    return .nil;
}

pub fn set_node_shadow(wm: *WM, args: Args(.set_node_shadow), _: Allocator) !Value {
    wm.journal.set_shadow(try util.node(wm, args.id), .{
        .shadow = .{ .blur = args.blur, .spread = args.spread, .x = args.x, .y = args.y, .color = args.color },
        .unfocused_color = args.unfocused_color,
    });
    try repaint(wm);
    return .nil;
}

pub fn clear_node_shadow(wm: *WM, args: Args(.clear_node_shadow), _: Allocator) !Value {
    wm.journal.set_shadow(try util.node(wm, args.id), null);
    try repaint(wm);
    return .nil;
}

pub fn set_blur(wm: *WM, args: Args(.set_blur), _: Allocator) !Value {
    if (args.passes < 1 or args.passes > 8 or !(args.offset > 0))
        return error.InvalidArgument;
    wm.backend.set_blur(args.passes, @floatCast(args.offset));
    try repaint(wm);
    return .nil;
}

fn blur_of(b: command.Blur) types.Blur {
    return switch (b) {
        inline else => |x| @field(types.Blur, @tagName(x)),
    };
}

pub fn set_default_blur(wm: *WM, args: Args(.set_default_blur), _: Allocator) !Value {
    wm.default_blur = blur_of(args.blur);
    try repaint(wm);
    return .nil;
}

pub fn set_node_blur(wm: *WM, args: Args(.set_node_blur), _: Allocator) !Value {
    wm.journal.set(try util.node(wm, args.id), "blur", blur_of(args.blur));
    try repaint(wm);
    return .nil;
}

pub fn clear_node_blur(wm: *WM, args: Args(.clear_node_blur), _: Allocator) !Value {
    wm.journal.set(try util.node(wm, args.id), "blur", null);
    try repaint(wm);
    return .nil;
}

// ---- layer surfaces (bars, wallpapers, notifications) ----
pub fn get_layer_namespace(wm: *WM, args: Args(.get_layer_namespace), arena: Allocator) !Value {
    const namespace = wm.backend.layer_namespace(args.id) orelse return .nil;
    return try util.text(arena, namespace);
}

pub fn set_layer_corners(wm: *WM, args: Args(.set_layer_corners), _: Allocator) !Value {
    wm.backend.set_layer_look(args.id, .{ .corners = args.radius });
    try repaint(wm);
    return .nil;
}

pub fn set_layer_shadow(wm: *WM, args: Args(.set_layer_shadow), _: Allocator) !Value {
    const shadow: types.Shadow = .{ .blur = args.blur, .spread = args.spread, .x = args.x, .y = args.y, .color = args.color };
    wm.backend.set_layer_look(args.id, .{ .shadow = shadow });
    try repaint(wm);
    return .nil;
}

pub fn set_layer_blur(wm: *WM, args: Args(.set_layer_blur), _: Allocator) !Value {
    wm.backend.set_layer_look(args.id, .{ .blur = blur_of(args.blur) });
    try repaint(wm);
    return .nil;
}

// ---- per-node colors ----
pub fn set_node_focused_border_color(wm: *WM, args: Args(.set_node_focused_border_color), _: Allocator) !Value {
    wm.journal.set(try util.node(wm, args.id), "border_color_focused", args.color);
    try repaint(wm);
    return .nil;
}

pub fn set_node_unfocused_border_color(wm: *WM, args: Args(.set_node_unfocused_border_color), _: Allocator) !Value {
    wm.journal.set(try util.node(wm, args.id), "border_color_unfocused", args.color);
    try repaint(wm);
    return .nil;
}

pub fn clear_node_focused_border_color(wm: *WM, args: Args(.clear_node_focused_border_color), _: Allocator) !Value {
    wm.journal.set(try util.node(wm, args.id), "border_color_focused", null);
    try repaint(wm);
    return .nil;
}

pub fn clear_node_unfocused_border_color(wm: *WM, args: Args(.clear_node_unfocused_border_color), _: Allocator) !Value {
    wm.journal.set(try util.node(wm, args.id), "border_color_unfocused", null);
    try repaint(wm);
    return .nil;
}

pub fn set_node_border_side_color(wm: *WM, args: Args(.set_node_border_side_color), _: Allocator) !Value {
    const n = try util.node(wm, args.id);
    const color: ?u32 = args.color;
    switch (args.side) {
        .top => wm.journal.set(n, "border_color_top", color),
        .bottom => wm.journal.set(n, "border_color_bottom", color),
        .left => wm.journal.set(n, "border_color_left", color),
        .right => wm.journal.set(n, "border_color_right", color),
    }
    try repaint(wm);
    return .nil;
}

pub fn clear_node_border_side_colors(wm: *WM, args: Args(.clear_node_border_side_colors), _: Allocator) !Value {
    const n = try util.node(wm, args.id);
    wm.journal.set(n, "border_color_top", null);
    wm.journal.set(n, "border_color_bottom", null);
    wm.journal.set(n, "border_color_left", null);
    wm.journal.set(n, "border_color_right", null);
    try repaint(wm);
    return .nil;
}

pub fn get_node_border_side_colors(wm: *WM, args: Args(.get_node_border_side_colors), arena: Allocator) !Value {
    const n = wm.get_node_by_id(args.id) orelse return .nil;
    var fields: std.ArrayListUnmanaged(Value.Field) = .empty;
    const sides = .{
        .{ "top", n.border_color_top },
        .{ "bottom", n.border_color_bottom },
        .{ "left", n.border_color_left },
        .{ "right", n.border_color_right },
    };
    inline for (sides) |s| {
        if (s[1]) |color| try fields.append(arena, .{ .key = s[0], .value = .{ .integer = color } });
    }
    return .{ .map = fields.items };
}

pub fn set_border_side_colors_focused_only(wm: *WM, args: Args(.set_border_side_colors_focused_only), _: Allocator) !Value {
    wm.border_side_colors_focused_only = args.enabled;
    try repaint(wm);
    return .nil;
}

pub fn set_indicator_color(wm: *WM, args: Args(.set_indicator_color), _: Allocator) !Value {
    wm.indicator_color = args.color;
    try repaint(wm);
    return .nil;
}

pub fn set_node_indicator(wm: *WM, args: Args(.set_node_indicator), _: Allocator) !Value {
    const n = try util.node(wm, args.id);
    const side: types.Side = switch (args.side) {
        inline else => |s| @field(types.Side, @tagName(s)),
    };
    wm.journal.set(n, "indicator_side", side);
    try repaint(wm);
    return .nil;
}

pub fn clear_node_indicator(wm: *WM, args: Args(.clear_node_indicator), _: Allocator) !Value {
    wm.journal.set(try util.node(wm, args.id), "indicator_side", null);
    try repaint(wm);
    return .nil;
}

// ---- gaps ----
fn set_graph_gaps(g: *Graph, gaps: Gaps) void {
    g.set(g, "gap_inner_h", gaps.inner_h);
    g.set(g, "gap_inner_v", gaps.inner_v);
    g.set(g, "gap_outer_h", gaps.outer_h);
    g.set(g, "gap_outer_v", gaps.outer_v);
}

fn set_gaps_recursive(g: *Graph, gaps: Gaps) void {
    set_graph_gaps(g, gaps);
    for (g.nodes.items) |n| {
        if (n.content == .workspace) set_gaps_recursive(n.content.workspace, gaps);
    }
}

pub fn set_gaps(wm: *WM, args: Args(.set_gaps), _: Allocator) !Value {
    const gaps: Gaps = .{
        .inner_h = args.inner_h,
        .inner_v = args.inner_v,
        .outer_h = args.outer_h,
        .outer_v = args.outer_v,
    };
    // Within a path: only its workspaces, kept for ones that join it later.
    if (scopes.current(wm) != scopes.everywhere) {
        try workspace_settings.add(wm, .{ .gaps = gaps });
        return .nil;
    }
    wm.default_gap_inner_h = gaps.inner_h;
    wm.default_gap_inner_v = gaps.inner_v;
    wm.default_gap_outer_h = gaps.outer_h;
    wm.default_gap_outer_v = gaps.outer_v;
    for (wm.outputs.items) |o| set_gaps_recursive(&o.root, gaps);
    workspace_settings.apply_all(wm); // the ones made within a path, laid over again
    wm.relayout();
    return .nil;
}

pub fn set_gaps_workspace(wm: *WM, args: Args(.set_gaps_workspace), _: Allocator) !Value {
    const n = workspace_node(wm, args.id) orelse return .nil;
    const sub = n.content.workspace;
    set_graph_gaps(sub, .{ .inner_h = args.inner_h, .inner_v = args.inner_v, .outer_h = args.outer_h, .outer_v = args.outer_v });
    if (sub == wm.current_graph) wm.relayout();
    return .nil;
}

// ---- previews ----
/// Repaint the visible previews in the current workspace after a global style change.
fn repaint_previews(wm: *WM) void {
    for (wm.current_graph.nodes.items) |n| {
        if (n.content == .workspace and !n.hidden) wm.repaint_preview(n);
    }
}

pub fn set_preview_colors(wm: *WM, args: Args(.set_preview_colors), _: Allocator) !Value {
    if (scopes.current(wm) != scopes.everywhere) {
        try workspace_settings.add(wm, .{ .preview_colors = .{ .bg = args.bg, .win_bg = args.win_bg, .border = args.border, .text = args.text } });
        return .nil;
    }
    wm.set_preview_colors(args.bg, args.win_bg, args.border, args.text);
    repaint_previews(wm);
    return .nil;
}

pub fn set_preview_colors_workspace(wm: *WM, args: Args(.set_preview_colors_workspace), _: Allocator) !Value {
    const n = workspace_node(wm, args.id) orelse return .nil;
    const sub = n.content.workspace;
    sub.set(sub, "preview_bg", args.bg);
    sub.set(sub, "preview_win_bg", args.win_bg);
    sub.set(sub, "preview_border", args.border);
    sub.set(sub, "preview_text", args.text);
    wm.repaint_preview(n);
    return .nil;
}

pub fn set_preview_font(wm: *WM, args: Args(.set_preview_font), _: Allocator) !Value {
    if (scopes.current(wm) != scopes.everywhere) {
        try workspace_settings.add(wm, .{ .preview_font = args.name });
        return .nil;
    }
    wm.set_preview_font(args.name);
    repaint_previews(wm);
    return .nil;
}

pub fn set_preview_font_workspace(wm: *WM, args: Args(.set_preview_font_workspace), _: Allocator) !Value {
    const n = workspace_node(wm, args.id) orelse return .nil;
    n.content.workspace.set_preview_font(args.name);
    wm.repaint_preview(n);
    return .nil;
}

pub fn set_preview_max_icon_size(wm: *WM, args: Args(.set_preview_max_icon_size), _: Allocator) !Value {
    wm.set_preview_max_icon_size(args.size);
    repaint_previews(wm);
    return .nil;
}

// ---- frames ----
pub fn set_argb_frames(wm: *WM, args: Args(.set_argb_frames), _: Allocator) !Value {
    wm.argb_frames = args.enabled;
    return .nil;
}

pub fn force_rgb_frames(wm: *WM, args: Args(.force_rgb_frames), _: Allocator) !Value {
    const owned = try wm.allocator.dupe(u8, args.class_name);
    errdefer wm.allocator.free(owned);
    try wm.rgb_frame_classes.append(wm.allocator, owned);
    return .nil;
}

// ---- animation ----
pub fn set_curve(wm: *WM, args: Args(.set_curve), _: Allocator) !Value {
    const table = if (args.curve) |c| switch (c) {
        .preset => |p| animation.preset(p),
        .bezier => |b| try animation.bezier(b.x1, b.y1, b.x2, b.y2),
        .samples => |s| try animation.from_samples(s.values),
    } else animation.preset(.ease_out);
    wm.backend.set_curve(.{ .duration_ms = args.duration_ms, .table = table });
    return .nil;
}

pub fn set_spring(wm: *WM, args: Args(.set_spring), _: Allocator) !Value {
    // wayluck would end the connection over these (invalid_spring).
    if (!(args.stiffness >= 0) or !(args.damping > 0)) return error.InvalidArgument;
    wm.backend.set_spring(.{ .stiffness = @floatCast(args.stiffness), .damping = @floatCast(args.damping) });
    return .nil;
}

pub fn set_workspace_slide(wm: *WM, args: Args(.set_workspace_slide), _: Allocator) !Value {
    wm.workspace_slide = args.direction;
    return .nil;
}

pub fn message(wm: *WM, args: Args(.message), _: Allocator) !Value {
    try input_bar.message(wm, args.text, args.timeout_ms);
    return .nil;
}
