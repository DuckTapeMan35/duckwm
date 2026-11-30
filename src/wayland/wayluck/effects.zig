const std = @import("std");
const types = @import("types");
const wayland = @import("wayland");
const wayluck = wayland.client.wayluck;
const wl = wayland.client.wl;
const State = @import("state.zig").State;

pub const Changes = struct {
    in_flight: bool = false,
    animation: ?union(enum) { curve: types.Curve, spring: types.Spring } = null,
    blur: ?struct { passes: u32, offset: f32 } = null,
};

pub fn commit(s: *State) void {
    const c = &s.effects_changes;
    if (c.in_flight or (c.animation == null and c.blur == null)) return;
    const manager = s.manager orelse return;
    const effects = s.effects orelse return;
    const tx = manager.transaction() catch return;
    tx.setListener(*State, listener, s);
    if (c.animation) |a| switch (a) {
        .curve => |curve| {
            var table = curve.table;
            var array: wl.Array = .{
                .size = @sizeOf(types.CurveTable),
                .alloc = @sizeOf(types.CurveTable),
                .data = &table,
            };
            effects.curve(tx, curve.duration_ms, &array);
        },
        .spring => |spring| effects.spring(
            tx,
            wl.Fixed.fromDouble(spring.stiffness),
            wl.Fixed.fromDouble(spring.damping),
        ),
    };
    if (c.blur) |b| effects.blur(tx, b.passes, wl.Fixed.fromDouble(b.offset));
    tx.commit();
    c.* = .{ .in_flight = true };
}

fn listener(tx: *wayluck.WmTransactionV1, event: wayluck.WmTransactionV1.Event, s: *State) void {
    s.effects_changes.in_flight = false;
    switch (event) {
        .applied => {},
        .failed => |e| std.debug.print("duckwm: wayluck didn't apply the effects: {s}\n", .{e.reason}),
    }
    tx.destroy();
}
