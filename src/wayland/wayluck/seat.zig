const std = @import("std");
const types = @import("types");
const wayland = @import("wayland");
const wayluck = wayland.client.wayluck;
const State = @import("state.zig").State;

pub const Changes = struct {
    in_flight: bool = false,
    focus: ?struct { to: ?types.WindowHandle } = null,
    keymap: ?[4][:0]u8 = null,
    layout: ?u32 = null,
    grab: ?bool = null,
    warp: ?types.Point = null,

    fn none(c: Changes) bool {
        return c.focus == null and c.keymap == null and c.layout == null and
            c.grab == null and c.warp == null;
    }
};

pub fn set_keymap(s: *State, names: [4][:0]u8) void {
    if (s.seat_changes.keymap) |old| free(s, old);
    s.seat_changes.keymap = names;
}

pub fn commit(s: *State) void {
    const c = &s.seat_changes;
    if (c.in_flight or c.none()) return;
    const manager = s.manager orelse return;
    const seat = s.seat orelse return;
    const tx = manager.transaction() catch return;
    tx.setListener(*State, listener, s);
    if (c.focus) |f| {
        const w = if (f.to) |h| s.windows.get(h) else null;
        seat.focus(tx, if (w) |x| x.obj else null);
    }
    if (c.keymap) |names| {
        seat.keymap(tx, names[0], names[1], names[2], names[3]);
        free(s, names);
    }
    if (c.layout) |index| seat.layout(tx, index);
    if (c.grab) |grabbed| seat.grabPointer(tx, @intFromBool(grabbed));
    if (c.warp) |p| seat.warpPointer(tx, p.x, p.y);
    tx.commit();
    c.* = .{ .in_flight = true };
}

pub fn deinit(s: *State) void {
    if (s.seat_changes.keymap) |names| free(s, names);
    if (s.seat) |seat| seat.destroy();
}

fn free(s: *State, names: [4][:0]u8) void {
    for (names) |n| s.allocator.free(n);
}

fn listener(tx: *wayluck.WmTransactionV1, event: wayluck.WmTransactionV1.Event, s: *State) void {
    s.seat_changes.in_flight = false;
    switch (event) {
        .applied => {},
        .failed => |e| std.debug.print("duckwm: wayluck didn't apply the seat's changes: {s}\n", .{e.reason}),
    }
    tx.destroy();
}
