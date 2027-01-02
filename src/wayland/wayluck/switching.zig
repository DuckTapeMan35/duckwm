const std = @import("std");
const types = @import("types");
const wayland = @import("wayland");
const windows = @import("windows.zig");
const outputs = @import("outputs.zig");
const previews = @import("previews.zig");
const sharing = @import("sharing.zig");
const outlines = @import("outlines.zig");

const wayluck = wayland.client.wayluck;
const State = @import("state.zig").State;
const Window = windows.Window;

const Span = struct { from: i32, to: i32 };

/// Where windows are drawn at one end of a switch, from where they are.
pub const Map = struct {
    scale: f64 = 1,
    x: f64 = 0,
    y: f64 = 0,
    /// Those off screen too.
    all: bool = false,

    fn between(from: types.Rect, to: types.Rect) Map {
        const scale = @as(f64, @floatFromInt(to.width)) / @as(f64, @floatFromInt(from.width));
        return .{
            .scale = scale,
            .x = @as(f64, @floatFromInt(to.x)) - @as(f64, @floatFromInt(from.x)) * scale,
            .y = @as(f64, @floatFromInt(to.y)) - @as(f64, @floatFromInt(from.y)) * scale,
            .all = true,
        };
    }

    pub fn moves(m: Map, o: *const outputs.Output, r: types.Rect) bool {
        return m.all or on_screen(o, r);
    }

    pub fn of(m: Map, r: types.Rect) types.Rect {
        return .{
            .x = @intFromFloat(@round(@as(f64, @floatFromInt(r.x)) * m.scale + m.x)),
            .y = @intFromFloat(@round(@as(f64, @floatFromInt(r.y)) * m.scale + m.y)),
            .width = @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(r.width)) * m.scale)))),
            .height = @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(r.height)) * m.scale)))),
        };
    }
};

const Ends = struct { start: Map, end: Map, above: bool = false };

pub fn leave(
    s: *State,
    tx: *wayluck.WmTransactionV1,
    o: *outputs.Output,
    scene: *wayluck.WmSceneV1,
    coming: []const types.WindowState,
) ?Map {
    const how = o.switching orelse return null;
    o.switching = null;
    const ends = switch (how) {
        .slide => |side| slide_ends(s, o, scene, coming, side),
        .zoom => |z| zoom_ends(s, o, scene, coming, z) orelse return null,
    };

    var going: std.ArrayListUnmanaged(*Window) = .empty;
    defer going.deinit(s.allocator);
    var it = s.windows.valueIterator();
    while (it.next()) |w| if (leaving(s, scene, w.*)) |r| {
        if (ends.end.moves(o, r)) going.append(s.allocator, w.*) catch return ends.start;
    };
    std.mem.sort(*Window, going.items, {}, windows.below);
    for (going.items) |w| {
        const r = ends.end.of(w.sent.at.?.rect);
        w.obj.leaveTo(tx, r.x, r.y, @intCast(r.width), @intCast(r.height), @intFromBool(ends.above));
        w.sent.at = null;
    }
    var drawn = s.drawn_outlines.valueIterator();
    while (drawn.next()) |x| if (outline_leaving(s, scene, x.*)) |at| {
        if (!ends.end.moves(o, at)) continue;
        const r = ends.end.of(at);
        x.*.obj.leaveTo(tx, r.x, r.y, @intCast(r.width), @intCast(r.height));
        x.*.sent.at = null;
    };
    return ends.start;
}

fn slide_ends(
    s: *State,
    o: *const outputs.Output,
    scene: *wayluck.WmSceneV1,
    coming: []const types.WindowState,
    side: types.Side,
) Ends {
    var old = span(screen(o), side);
    var it = s.windows.valueIterator();
    while (it.next()) |w| if (leaving(s, scene, w.*)) |r| widen(&old, o, r, side);
    var drawn = s.drawn_outlines.valueIterator();
    while (drawn.next()) |x| if (outline_leaving(s, scene, x.*)) |r| widen(&old, o, r, side);

    var new = span(screen(o), side);
    for (coming) |st| {
        const w = s.windows.get(st.handle) orelse continue;
        if (enters(w, scene)) widen(&new, o, windows.rect_in(o, st), side);
    }
    for (s.outlines.items) |ol| {
        if (outputs.of(s, ol.clip) != o) continue;
        const x = outlines.drawn(s, ol.key) orelse continue;
        if (outlines.enters(x, scene)) widen(&new, o, outlines.rect_in(o, ol), side);
    }

    const by: f64 = @floatFromInt(switch (side) {
        .right, .bottom => old.to - new.from,
        .left, .top => old.from - new.to,
    });
    return switch (side) {
        .left, .right => .{ .start = .{ .x = by }, .end = .{ .x = -by } },
        .top, .bottom => .{ .start = .{ .y = by }, .end = .{ .y = -by } },
    };
}

fn zoom_ends(
    s: *State,
    o: *const outputs.Output,
    scene: *wayluck.WmSceneV1,
    coming: []const types.WindowState,
    z: @FieldType(types.Switch, "zoom"),
) ?Ends {
    const preview = s.previews.get(z.preview) orelse return null;
    const at = if (z.in) at: {
        const at = preview.window.sent.at orelse return null;
        if (at.scene != scene) return null;
        break :at at.rect;
    } else windows.rect_in(o, windows.find(coming, z.preview) orelse return null);

    const in = previews.fit(z.small, preview.laid_out, .{ .width = at.width, .height = at.height });
    if (in.width == 0) return null;
    const small: types.Rect = .{ .x = at.x + in.x, .y = at.y + in.y, .width = in.width, .height = in.height };
    const full: types.Rect = .{
        .x = z.full.x - o.rect.x,
        .y = z.full.y - o.rect.y,
        .width = z.full.width,
        .height = z.full.height,
    };
    const into: Map = .between(full, small);
    const out: Map = .between(small, full);
    return if (z.in) .{ .start = into, .end = out } else .{ .start = out, .end = into, .above = true };
}

pub fn enters(w: *const Window, scene: *wayluck.WmSceneV1) bool {
    const at = w.sent.at orelse return true;
    return at.scene != scene;
}

pub fn on_screen(o: *const outputs.Output, r: types.Rect) bool {
    const x = span(r, .right);
    const y = span(r, .bottom);
    return x.to > 0 and x.from < o.rect.width and y.to > 0 and y.from < o.rect.height;
}

fn leaving(s: *State, scene: *wayluck.WmSceneV1, w: *const Window) ?types.Rect {
    const at = w.sent.at orelse return null;
    if (at.scene != scene) return null;
    if (windows.find(s.scene.items, w.handle) != null or sharing.holds(s, w.handle)) return null;
    return at.rect;
}

fn outline_leaving(s: *State, scene: *wayluck.WmSceneV1, x: *const outlines.Outline) ?types.Rect {
    const at = x.sent.at orelse return null;
    if (at.scene != scene or outlines.wanted(s, x.key)) return null;
    return at.rect;
}

fn screen(o: *const outputs.Output) types.Rect {
    return .{ .x = 0, .y = 0, .width = o.rect.width, .height = o.rect.height };
}

fn span(r: types.Rect, side: types.Side) Span {
    return switch (side) {
        .left, .right => .{ .from = r.x, .to = r.x + @as(i32, @intCast(r.width)) },
        .top, .bottom => .{ .from = r.y, .to = r.y + @as(i32, @intCast(r.height)) },
    };
}

fn widen(a: *Span, o: *const outputs.Output, r: types.Rect, side: types.Side) void {
    if (!on_screen(o, r)) return;
    const b = span(r, side);
    a.from = @min(a.from, b.from);
    a.to = @max(a.to, b.to);
}
