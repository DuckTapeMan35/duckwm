const std = @import("std");
const types = @import("types");
const wayland = @import("wayland");
const outputs = @import("outputs.zig");
const switching = @import("switching.zig");

const wayluck = wayland.client.wayluck;
const State = @import("state.zig").State;

pub const Outline = struct {
    key: u64,
    obj: *wayluck.WmOutlineV1,
    /// null: not told yet, or in no scene.
    sent: struct {
        at: ?struct { scene: *wayluck.WmSceneV1, rect: types.Rect } = null,
        line: ?struct { width: u32, color: u32, radius: u32 } = null,
        clip: ?types.Rect = null,
    } = .{},
};

pub fn set(s: *State, list: []const types.Outline) void {
    s.outlines.clearRetainingCapacity();
    s.outlines.appendSlice(s.allocator, list) catch {};
    s.dirty = true;
}

pub fn place(
    s: *State,
    tx: *wayluck.WmTransactionV1,
    scene: *wayluck.WmSceneV1,
    o: *const outputs.Output,
    start: ?switching.Map,
) void {
    var restack = false;
    for (s.outlines.items) |ol| {
        if (outputs.of(s, ol.clip) != o) continue;
        const outline = drawn(s, ol.key) orelse continue;
        const sent = &outline.sent;
        const rect = rect_in(o, ol);
        const coming = enters(outline, scene);
        restack = restack or coming or !std.meta.eql(sent.at.?.rect, rect);
        if (restack) {
            outline.obj.place(tx, scene, rect.x, rect.y, @intCast(rect.width), @intCast(rect.height));
            sent.at = .{ .scene = scene, .rect = rect };
        }
        if (start) |from| if (coming and from.moves(o, rect)) {
            const r = from.of(rect);
            outline.obj.startFrom(tx, r.x, r.y, @intCast(r.width), @intCast(r.height));
        };

        const opaque_ = 0xff000000;
        const line: @TypeOf(sent.line.?) = .{
            .width = ol.width,
            .color = ol.color | opaque_,
            .radius = ol.corner_radius,
        };
        if (!std.meta.eql(sent.line, line)) outline.obj.line(tx, line.width, line.color, line.radius);
        sent.line = line;
        const clip = clip_of(o, ol);
        if (!std.meta.eql(sent.clip, clip)) {
            outline.obj.clip(tx, clip.x, clip.y, @intCast(clip.width), @intCast(clip.height));
        }
        sent.clip = clip;
    }
}

pub fn hide_gone(s: *State, tx: *wayluck.WmTransactionV1) void {
    var it = s.drawn_outlines.valueIterator();
    while (it.next()) |x| {
        if (x.*.sent.at == null or wanted(s, x.*.key)) continue;
        x.*.obj.hide(tx);
        x.*.sent.at = null;
    }
}

pub fn forget_scene(s: *State, scene: *wayluck.WmSceneV1) void {
    var it = s.drawn_outlines.valueIterator();
    while (it.next()) |x| if (x.*.sent.at) |at| {
        if (at.scene == scene) x.*.sent.at = null;
    };
}

pub fn deinit(s: *State) void {
    var it = s.drawn_outlines.valueIterator();
    while (it.next()) |x| {
        x.*.obj.destroy();
        s.allocator.destroy(x.*);
    }
    s.drawn_outlines.deinit(s.allocator);
    s.outlines.deinit(s.allocator);
}

pub fn drawn(s: *State, key: u64) ?*Outline {
    if (s.drawn_outlines.get(key)) |outline| return outline;
    const m = s.manager orelse return null;
    const outline = s.allocator.create(Outline) catch return null;
    const obj = m.outline() catch {
        s.allocator.destroy(outline);
        return null;
    };
    outline.* = .{ .key = key, .obj = obj };
    s.drawn_outlines.put(s.allocator, key, outline) catch {
        obj.destroy();
        s.allocator.destroy(outline);
        return null;
    };
    return outline;
}

pub fn wanted(s: *State, key: u64) bool {
    for (s.outlines.items) |ol| if (ol.key == key) return true;
    return false;
}

pub fn enters(outline: *const Outline, scene: *wayluck.WmSceneV1) bool {
    const at = outline.sent.at orelse return true;
    return at.scene != scene;
}

pub fn rect_in(o: *const outputs.Output, ol: types.Outline) types.Rect {
    return .{
        .x = ol.rect.x - o.rect.x,
        .y = ol.rect.y - o.rect.y,
        .width = ol.rect.width,
        .height = ol.rect.height,
    };
}

fn clip_of(o: *const outputs.Output, ol: types.Outline) types.Rect {
    const none: types.Rect = .{ .x = 0, .y = 0, .width = 0, .height = 0 };
    const c = ol.clip;
    // The screen's edges cut it anyway: as a clip, they'd move with it.
    if (c.width == 0 or std.meta.eql(c, on_screen_part(o, ol.rect))) return none;
    return .{ .x = c.x - ol.rect.x, .y = c.y - ol.rect.y, .width = c.width, .height = c.height };
}

fn on_screen_part(o: *const outputs.Output, r: types.Rect) types.Rect {
    const x = @max(r.x, o.rect.x);
    const y = @max(r.y, o.rect.y);
    const right = @min(r.x + @as(i32, @intCast(r.width)), o.rect.x + @as(i32, @intCast(o.rect.width)));
    const bottom = @min(r.y + @as(i32, @intCast(r.height)), o.rect.y + @as(i32, @intCast(o.rect.height)));
    return .{ .x = x, .y = y, .width = @intCast(@max(0, right - x)), .height = @intCast(@max(0, bottom - y)) };
}
