const std = @import("std");
const types = @import("types");
const xkb = @import("xkbcommon");
const wayland = @import("wayland");
const seat = @import("seat.zig");

const wayluck = wayland.client.wayluck;
const State = @import("state.zig").State;

pub const Binding = struct {
    state: *State,
    obj: *wayluck.WmKeyBindingV1,
    combo: types.KeyCombo,
};

pub const known_mods: types.Mods = types.mod.shift | types.mod.ctrl | types.mod.alt |
    types.mod.mod3 | types.mod.super | types.mod.mod5;

pub fn grab(s: *State, k: types.KeyCombo) void {
    const manager = s.manager orelse return;
    const b = s.allocator.create(Binding) catch return;
    const obj = manager.bindKey(@intCast(k.keysym), @bitCast(k.mods & known_mods)) catch {
        s.allocator.destroy(b);
        return;
    };
    b.* = .{ .state = s, .obj = obj, .combo = k };
    obj.setListener(*Binding, listener, b);
    s.bindings.append(s.allocator, b) catch {
        obj.destroy();
        s.allocator.destroy(b);
    };
}

/// Give every key back to clients.
pub fn ungrab_all(s: *State) void {
    for (s.bindings.items) |b| {
        b.obj.destroy();
        s.allocator.destroy(b);
    }
    s.bindings.clearRetainingCapacity();
}

fn listener(_: *wayluck.WmKeyBindingV1, event: wayluck.WmKeyBindingV1.Event, b: *Binding) void {
    switch (event) {
        .pressed => b.state.push(.{ .key = b.combo }),
    }
}

// ---- the keyboard's layout ----
pub fn set_keymap(s: *State, km: types.Keymap) bool {
    const names = dupe_names(s.allocator, km) orelse return false;
    if (!xkb_makes(names)) {
        for (names) |n| s.allocator.free(n);
        return false;
    }
    seat.set_keymap(s, names);
    return true;
}

fn dupe_names(a: std.mem.Allocator, km: types.Keymap) ?[4][:0]u8 {
    var names: [4][:0]u8 = undefined;
    const from = [_][]const u8{ km.model, km.layout, km.variant, km.options };
    for (&names, from, 0..) |*n, v, i| {
        n.* = a.dupeSentinel(u8, v, 0) catch {
            for (names[0..i]) |made| a.free(made);
            return null;
        };
    }
    return names;
}

fn xkb_makes(names: [4][:0]u8) bool {
    const ctx = xkb.Context.new(.no_flags) orelse return false;
    defer ctx.unref();
    const opt = struct {
        fn f(v: [:0]const u8) ?[*:0]const u8 {
            return if (v.len == 0) null else v.ptr;
        }
    }.f;
    var rules: xkb.RuleNames = .{
        .rules = null,
        .model = opt(names[0]),
        .layout = opt(names[1]),
        .variant = opt(names[2]),
        .options = opt(names[3]),
    };
    const keymap = xkb.Keymap.newFromNames(ctx, &rules, .no_flags) orelse return false;
    keymap.unref();
    return true;
}

pub fn set_layout(s: *State, index: u32) void {
    s.seat_changes.layout = index;
}

// ---- key names ----
/// The keysym called name ("Return", "h"), or null if there's none.
pub fn keysym_from_name(name: []const u8) ?types.Keysym {
    var buf: [64]u8 = undefined;
    if (name.len >= buf.len) return null;
    @memcpy(buf[0..name.len], name);
    buf[name.len] = 0;
    const sym = xkb.Keysym.fromName(buf[0..name.len :0], .no_flags);
    if (sym == .NoSymbol) return null;
    return @intCast(@backingInt(sym));
}

/// The keysym's name written into buf, or null if it has none.
pub fn keysym_name(ks: types.Keysym, buf: []u8) ?[]const u8 {
    const sym: xkb.Keysym = @fromBackingInt(@intCast(ks));
    const n = sym.getName(buf.ptr, buf.len);
    if (n <= 0 or n >= buf.len) return null;
    return buf[0..@intCast(n)];
}
