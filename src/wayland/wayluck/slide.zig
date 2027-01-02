const types = @import("types");
const wayland = @import("wayland");
const windows = @import("windows.zig");
const outputs = @import("outputs.zig");
const sharing = @import("sharing.zig");
const outlines = @import("outlines.zig");

const wayluck = wayland.client.wayluck;
const State = @import("state.zig").State;
const Window = windows.Window;

const Span = struct { from: i32, to: i32 };

pub fn leave(
    s: *State,
    tx: *wayluck.WmTransactionV1,
    o: *outputs.Output,
    scene: *wayluck.WmSceneV1,
    coming: []const types.WindowState,
) ?types.Point {
    const side = o.slide orelse return null;
    o.slide = null;

    var old = span(screen(o), side);
    var it = s.windows.valueIterator();
    while (it.next()) |w| if (leaving(s, o, scene, w.*)) |r| widen(&old, span(r, side));
    var drawn = s.drawn_outlines.valueIterator();
    while (drawn.next()) |x| if (outline_leaving(s, o, scene, x.*)) |r| widen(&old, span(r, side));
    var new = span(screen(o), side);
    for (coming) |st| {
        const w = s.windows.get(st.handle) orelse continue;
        const r = windows.rect_in(o, st);
        if (enters(w, scene) and on_screen(o, r)) widen(&new, span(r, side));
    }

    for (s.outlines.items) |ol| {
        if (outputs.of(s, ol.clip) != o) continue;
        const x = outlines.drawn(s, ol.key) orelse continue;
        const r = outlines.rect_in(o, ol);
        if (outlines.enters(x, scene) and on_screen(o, r)) widen(&new, span(r, side));
    }

    const by: types.Point = switch (side) {
        .right => .{ .x = old.to - new.from, .y = 0 },
        .left => .{ .x = old.from - new.to, .y = 0 },
        .bottom => .{ .x = 0, .y = old.to - new.from },
        .top => .{ .x = 0, .y = old.from - new.to },
    };
    it = s.windows.valueIterator();
    while (it.next()) |w| if (leaving(s, o, scene, w.*)) |r| {
        w.*.obj.leaveTo(tx, r.x - by.x, r.y - by.y, @intCast(r.width), @intCast(r.height), 0);
        w.*.sent.at = null;
    };
    drawn = s.drawn_outlines.valueIterator();
    while (drawn.next()) |x| if (outline_leaving(s, o, scene, x.*)) |r| {
        x.*.obj.leaveTo(tx, r.x - by.x, r.y - by.y, @intCast(r.width), @intCast(r.height));
        x.*.sent.at = null;
    };
    return by;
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

fn leaving(s: *State, o: *const outputs.Output, scene: *wayluck.WmSceneV1, w: *const Window) ?types.Rect {
    const at = w.sent.at orelse return null;
    if (at.scene != scene or !on_screen(o, at.rect)) return null;
    if (windows.find(s.scene.items, w.handle) != null or sharing.holds(s, w.handle)) return null;
    return at.rect;
}

fn outline_leaving(
    s: *State,
    o: *const outputs.Output,
    scene: *wayluck.WmSceneV1,
    x: *const outlines.Outline,
) ?types.Rect {
    const at = x.sent.at orelse return null;
    if (at.scene != scene or !on_screen(o, at.rect) or outlines.wanted(s, x.key)) return null;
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

fn widen(a: *Span, b: Span) void {
    a.from = @min(a.from, b.from);
    a.to = @max(a.to, b.to);
}
