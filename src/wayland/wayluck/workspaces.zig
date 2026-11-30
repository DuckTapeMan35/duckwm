const std = @import("std");
const types = @import("types");
const wayland = @import("wayland");
const outputs = @import("outputs.zig");

const wayluck = wayland.client.wayluck;
const State = @import("state.zig").State;

pub const Workspace = struct {
    state: *State,
    obj: *wayluck.WmWorkspaceV1,
    number: ?u32 = null,
    output: ?u32 = null,
    active: ?bool = null,
};

pub const Published = struct {
    list: std.ArrayListUnmanaged(types.PublishedWorkspace) = .empty,
    current: u32 = 0,
};

pub fn publish(s: *State, list: []const types.PublishedWorkspace, current: u32) void {
    var published = s.published orelse Published{};
    published.list.clearRetainingCapacity();
    published.list.appendSlice(s.allocator, list) catch {};
    published.current = current;
    s.published = published;
    s.dirty = true;
}

pub fn publish_window(s: *State, h: types.WindowHandle, index: u32) void {
    const w = s.windows.get(h) orelse return;
    w.workspace = index;
    s.dirty = true;
}

pub fn tell(s: *State, tx: *wayluck.WmTransactionV1) void {
    const manager = s.manager orelse return;
    const published = s.published orelse return;
    while (s.workspaces.items.len > published.list.items.len) {
        const ws = s.workspaces.pop().?;
        var it = s.windows.valueIterator();
        while (it.next()) |w| if (w.*.sent.workspace == ws.obj) {
            w.*.sent.workspace = null;
        };
        ws.obj.destroy();
        s.allocator.destroy(ws);
    }
    while (s.workspaces.items.len < published.list.items.len) {
        const obj = manager.workspace() catch return;
        const ws = s.allocator.create(Workspace) catch return obj.destroy();
        ws.* = .{ .state = s, .obj = obj };
        s.workspaces.append(s.allocator, ws) catch {
            s.allocator.destroy(ws);
            return obj.destroy();
        };
        obj.setListener(*Workspace, listener, ws);
    }
    for (s.workspaces.items, published.list.items, 0..) |ws, p, i| {
        var number: u32 = 1;
        for (published.list.items[0..i]) |q| {
            if (q.output == p.output) number += 1;
        }
        if (ws.number != number) {
            var buf: [12]u8 = undefined;
            const name = std.mem.printSentinel(&buf, "{d}", .{number}, 0) catch unreachable;
            ws.obj.name(tx, name);
            ws.number = number;
        }
        if (ws.output != p.output) {
            const on = if (outputs.find(s, p.output)) |o| o.obj else null;
            ws.obj.output(tx, on);
            ws.output = p.output;
        }
        if (ws.active != p.shown) ws.obj.state(tx, .{ .active = p.shown });
        ws.active = p.shown;
    }
    var it = s.windows.valueIterator();
    while (it.next()) |wp| {
        const w = wp.*;
        const index = w.workspace orelse continue;
        if (index >= s.workspaces.items.len) continue;
        const obj = s.workspaces.items[index].obj;
        if (w.sent.workspace == obj) continue;
        w.obj.workspace(tx, obj);
        w.sent.workspace = obj;
    }
}

pub fn forget_sent(s: *State) void {
    for (s.workspaces.items) |ws| {
        ws.number = null;
        ws.output = null;
        ws.active = null;
    }
}

pub fn number_of(s: *State, obj: *wayluck.WmWorkspaceV1) ?u32 {
    for (s.workspaces.items, 0..) |ws, i| if (ws.obj == obj) return @intCast(i);
    return null;
}

pub fn destroy_all(s: *State) void {
    for (s.workspaces.items) |ws| {
        ws.obj.destroy();
        s.allocator.destroy(ws);
    }
    s.workspaces.deinit(s.allocator);
    if (s.published) |*p| p.list.deinit(s.allocator);
}

fn listener(obj: *wayluck.WmWorkspaceV1, event: wayluck.WmWorkspaceV1.Event, ws: *Workspace) void {
    const s = ws.state;
    switch (event) {
        .activate_request => if (number_of(s, obj)) |n| s.push(.{ .workspace_request = n }),
    }
}
