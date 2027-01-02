const std = @import("std");
const types = @import("types");
const harness = @import("harness.zig");
const wm_mod = @import("wm");
const Harness = harness.Harness;

fn overlaps(a: types.Rect, b: types.Rect) bool {
    const ax1 = a.x + @as(i32, @intCast(a.width));
    const ay1 = a.y + @as(i32, @intCast(a.height));
    const bx1 = b.x + @as(i32, @intCast(b.width));
    const by1 = b.y + @as(i32, @intCast(b.height));
    return a.x < bx1 and b.x < ax1 and a.y < by1 and b.y < ay1;
}

fn frame_of(b: anytype, handle: types.WindowHandle) ?types.Rect {
    for (b.scene.items) |st| {
        if (st.handle == handle) return st.frame;
    }
    return null;
}

test "three windows tile without overlapping, and focus moves left" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();

    h.map(1);
    h.map(2);
    h.map(3);

    const b = h.backend();
    try std.testing.expectEqual(@as(usize, 3), b.scene.items.len);
    const frames = [_]types.Rect{ b.frame_of(1).?, b.frame_of(2).?, b.frame_of(3).? };
    for (frames, 0..) |f, i| {
        try std.testing.expect(f.width > 0 and f.height > 0);
        for (frames[i + 1 ..]) |g| try std.testing.expect(!overlaps(f, g));
    }

    // The newest window has focus; focus_left lands on another one.
    try std.testing.expectEqual(@as(?types.WindowHandle, 3), h.focused());
    try h.wm.focus_left();
    h.step();
    try std.testing.expect(h.focused() != null and h.focused().? != 3);
    try std.testing.expectEqual(h.focused(), b.focused);
}

test "killing a nested workspace removes its node" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;

    h.map(1);
    h.key(M, "w"); // new nested workspace, beside window 1
    h.key(M, "e"); // enter it
    h.map(2);
    h.key(M, "Escape"); // back up
    try h.wm.focus_right(); // onto the workspace's preview
    h.step();
    try std.testing.expect(h.wm.focused.?.content == .workspace);

    h.key(M | types.mod.shift, "q");

    // Only window 1 is left, and it has the whole screen again.
    for (h.wm.current_graph.nodes.items) |n| try std.testing.expect(n.content != .workspace);
    try std.testing.expectEqual(@as(usize, 1), h.backend().scene.items.len);
    const f = h.backend().frame_of(1).?;
    try std.testing.expectEqual(h.backend().screen.width, f.width);
    try std.testing.expectEqual(@as(?types.WindowHandle, 1), h.focused());
}

// ---- wm.arrange (src/lua/arrange.lua) ----

test "wm.arrange: tile puts a new window after the focused one, 55/45" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.arrange.set_default(wm.arrange.tile)
    );
    defer h.deinit();
    h.map(1);
    h.map(2);
    h.map(3);
    const b = h.backend();
    const W = b.screen.width;
    // Master 1 on the left, the stack 2, 3 on the right.
    try std.testing.expectEqual(@as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(W)) * 0.55))), b.frame_of(1).?.width);
    try std.testing.expect(b.frame_of(2).?.y < b.frame_of(3).?.y);

    // Focus 1 and open 4: it goes second, the master's old place in the
    // order being just after it, so it heads the stack.
    h.wm.set_focus(h.wm.node_registry.get(h.wm.window_to_node_id.get(1).?).?);
    h.step();
    h.map(4);
    try std.testing.expect(b.frame_of(4).?.x > b.frame_of(1).?.x);
    try std.testing.expect(b.frame_of(4).?.y < b.frame_of(2).?.y);
}

test "wm.arrange: rows, columns and rectangles in a config's own arranger" {
    var h = try Harness.init(std.testing.allocator,
        \\local A = wm.arrange
        \\local left, rest = A.area({ work_area = { width = 1000, height = 500 } }):cut("left", 0.25)
        \\assert(left.width == 250 and rest.x == 250 and rest.width == 750)
        \\assert(#A.rect(0, 0, 100, 10):split("h", 3) == 3)
        \\A.set_default(A.arranger("columns", function(s)
        \\    return A.reply(s, A.row(table.unpack(A.windows(s))))
        \\end))
    );
    defer h.deinit();
    h.map(1);
    h.map(2);
    const b = h.backend();
    try std.testing.expectEqual(b.frame_of(1).?.y, b.frame_of(2).?.y);
    try std.testing.expect(b.frame_of(1).?.x < b.frame_of(2).?.x);
}

test "wm.arrange: a failing arranger is reported, and falls back to a grid" {
    var h = try Harness.init(std.testing.allocator,
        \\failures = 0
        \\wm.arrange.on_error = function(name, err)
        \\    assert(name == "broken" and tostring(err):find("nope"))
        \\    failures = failures + 1
        \\end
        \\wm.arrange.set_default(wm.arrange.arranger("broken", function(s) error("nope") end))
    );
    defer h.deinit();
    h.map(1);
    h.map(2);
    const b = h.backend();
    try std.testing.expect(b.frame_of(1).?.width > 0 and b.frame_of(2).?.width > 0);
    try std.testing.expect(!overlaps(b.frame_of(1).?, b.frame_of(2).?));

    // Reported through on_error (replaced above, so nothing is printed).
    const lua = h.wm.lua.?;
    _ = lua.getGlobal("failures");
    defer lua.pop(1);
    try std.testing.expect(try lua.toInteger(-1) > 0);
}

test "the default config's layouts, on wm.arrange, each lay out three windows" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    h.map(1);
    h.map(2);
    h.map(3);
    const b = h.backend();
    // The default (fair), then Super+Shift+N through fair, grid, dwindle,
    // scroller2d and manual. scroller2d shows one screen-wide window at a
    // time, the others off screen: skipped.
    for (0..6) |i| {
        if (i > 0) h.key(M | types.mod.shift, "n");
        if (i == 4) continue;
        const frames = [_]types.Rect{ b.frame_of(1).?, b.frame_of(2).?, b.frame_of(3).? };
        for (frames, 0..) |f, j| {
            try std.testing.expect(f.width > 0 and f.height > 0);
            for (frames[j + 1 ..]) |g| try std.testing.expect(!overlaps(f, g));
        }
    }
    h.map(4); // manual takes a new window too
    try std.testing.expect(b.frame_of(4).?.width > 0);
}

test "the default config's group keys" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    const C = types.mod.ctrl;
    h.map(1);
    h.key(M | C, "g"); // 1 in a group
    h.map(2); // opens in it
    const id1 = h.wm.window_to_node_id.get(1).?;
    const id2 = h.wm.window_to_node_id.get(2).?;
    const n1 = h.wm.node_registry.get(id1).?;
    const n2 = h.wm.node_registry.get(id2).?;
    try std.testing.expect(n1.owner_graph == n2.owner_graph);
    try std.testing.expect(n1.owner_graph != h.wm.current_graph); // not the workspace: the group

    h.key(M, "a"); // the group itself
    try std.testing.expect(h.wm.focused.?.content == .group);
    h.key(M | C, "a"); // back in
    try std.testing.expect(h.wm.focused.?.content == .window);

    h.key(M | C, "u"); // 2 out of the group
    try std.testing.expect(h.wm.node_registry.get(id2).?.owner_graph == h.wm.current_graph);

    // From 1, still in it: the group goes, 1 back in the workspace.
    h.wm.set_focus(h.wm.node_registry.get(id1).?);
    h.step();
    h.key(M | C | types.mod.shift, "g");
    for (h.wm.current_graph.nodes.items) |n| try std.testing.expect(n.content != .group);
    try std.testing.expectEqual(@as(usize, 2), h.backend().scene.items.len);
}

fn rect_of(h: *Harness, w: types.WindowHandle) types.Rect {
    const n = h.wm.node_registry.get(h.wm.window_to_node_id.get(w).?).?;
    return .{ .x = n.x, .y = n.y, .width = n.width, .height = n.height };
}

test "the default config's pinwheel: arms around the centre, turning with it" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    for (1..6) |w| h.map(w);
    // fair, then Super+Shift+N six times: fair, grid, dwindle, scroller2d, manual, pinwheel.
    for (0..6) |_| h.key(M | types.mod.shift, "n");
    try std.testing.expectEqualStrings("pinwheel", h.wm.current_graph.arranger_name);

    const W: i32 = @intCast(h.backend().screen.width);
    const H: i32 = @intCast(h.backend().screen.height);
    const c = rect_of(&h, 1);
    const cr = c.x + @as(i32, @intCast(c.width));
    const cb = c.y + @as(i32, @intCast(c.height));
    const top = rect_of(&h, 2);
    const right = rect_of(&h, 3);
    const bottom = rect_of(&h, 4);
    const left = rect_of(&h, 5);
    // Each arm runs along one side of the centre and past its corner.
    try std.testing.expectEqual(types.Rect{ .x = 0, .y = 0, .width = @intCast(cr), .height = @intCast(c.y) }, top);
    try std.testing.expectEqual(types.Rect{ .x = cr, .y = 0, .width = @intCast(W - cr), .height = @intCast(cb) }, right);
    try std.testing.expectEqual(types.Rect{ .x = c.x, .y = cb, .width = @intCast(W - c.x), .height = @intCast(H - cb) }, bottom);
    try std.testing.expectEqual(types.Rect{ .x = 0, .y = c.y, .width = @intCast(c.x), .height = @intCast(H - c.y) }, left);

    // Widen the centre to the right: the top arm grows, the right arm shrinks.
    try h.wm.resize_edge(h.wm.node_registry.get(h.wm.window_to_node_id.get(1).?).?, .Right, 100);
    h.step();
    const c2 = rect_of(&h, 1);
    try std.testing.expectEqual(c.width + 100, c2.width);
    try std.testing.expectEqual(c2.x + @as(i32, @intCast(c2.width)), rect_of(&h, 3).x);
    try std.testing.expectEqual(c.x + @as(i32, @intCast(c.width)) + 100, @as(i32, @intCast(rect_of(&h, 2).width)));

    // A sixth window joins the top arm, beside the second.
    h.map(6);
    try std.testing.expectEqual(rect_of(&h, 2).y, rect_of(&h, 6).y);
    try std.testing.expect(!overlaps(rect_of(&h, 2), rect_of(&h, 6)));
}

// ---- names ----
test "names: set, read back, cleared, and undone with a failed transaction" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.bind(wm.MOD_SUPER, "n", function() wm.set_name(wm.get_focused(), "chat") end)
        \\wm.bind(wm.MOD_SUPER, "c", function() wm.set_name(wm.get_focused(), nil) end)
        \\wm.bind(wm.MOD_SUPER, "s", function()
        \\    slash_refused = not pcall(wm.set_name, wm.get_focused(), "a/b")
        \\end)
    );
    defer h.deinit();
    const S = types.mod.super;
    h.map(1);
    const n = h.wm.node_registry.get(h.wm.window_to_node_id.get(1).?).?;
    try std.testing.expectEqualStrings("", n.name);

    h.key(S, "n");
    try std.testing.expectEqualStrings("chat", n.name);
    // Journaled like the rest: a transaction that fails puts it back.
    const m = h.wm.tx_begin();
    try n.owner_graph.?.replace_bytes(&n.name, "other");
    h.wm.tx_end(m, false);
    try std.testing.expectEqualStrings("chat", n.name);

    h.key(S, "s"); // no '/' in a name
    try std.testing.expectEqualStrings("chat", n.name);
    const lua = h.wm.lua.?;
    _ = lua.getGlobal("slash_refused");
    defer lua.pop(1);
    try std.testing.expect(lua.toBoolean(-1));
    h.key(S, "c");
    try std.testing.expectEqualStrings("", n.name);
    h.key(S, "n"); // named when it's destroyed: freed with it (the test allocator checks)
}

test "names: outputs are named after their connector" {
    var h = try Harness.init(std.testing.allocator,
        \\local o = wm.get_outputs()[1]
        \\assert(o.name == "FAKE-1", tostring(o.name))
        \\assert(wm.get_output_states()[1].name == "FAKE-1")
    );
    defer h.deinit();
    try std.testing.expectEqualStrings("FAKE-1", h.wm.output.name.slice());
}

test "names: paths find nodes through named workspaces, groups and outputs" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.bind(wm.MOD_SUPER, "p", function()
        \\    local ws
        \\    for _, w in ipairs(wm.get_workspace_states()) do
        \\        if w.state == "focused" then ws = w.id end
        \\    end
        \\    local w1, w2 = table.unpack(wm.get_all_windows())
        \\    wm.set_name(ws, "web")
        \\    wm.set_name(w1, "chat")
        \\    -- Same place, same name: refused.
        \\    assert(not pcall(wm.set_name, w2, "chat"))
        \\    -- In a named group it's another place.
        \\    local g = wm.create_group({ w2 })
        \\    wm.set_name(g, "side")
        \\    wm.set_name(w2, "chat")
        \\
        \\    assert(wm.find("web/chat") == w1)
        \\    assert(wm.find("FAKE-1/web/chat") == w1)
        \\    assert(wm.find("side/chat") == w2)
        \\    assert(wm.find("FAKE-1/web/side/chat") == w2)
        \\    assert(wm.find("web") == ws)
        \\    assert(not pcall(wm.find, "chat"), "two of them: ambiguous")
        \\    assert(not pcall(wm.find, "web//chat"))
        \\    assert(wm.find("FAKE-1") == nil, "an output, not a node")
        \\    assert(wm.find("nope") == nil)
        \\    -- Unnamed in between doesn't count, named in between does.
        \\    assert(wm.find("web/side") == g)
        \\    assert(wm.find("FAKE-1/chat") == nil)
        \\
        \\    assert(wm.get_path(w2) == "FAKE-1/web/side/chat")
        \\    assert(wm.get_path(ws) == "FAKE-1/web")
        \\    wm.set_name(w1, nil)
        \\    assert(wm.get_path(w1) == "FAKE-1/web", "unnamed: where it is")
        \\    paths_ok = true
        \\end)
    );
    defer h.deinit();
    h.map(1);
    h.map(2);
    h.key(types.mod.super, "p");
    const lua = h.wm.lua.?;
    _ = lua.getGlobal("paths_ok");
    defer lua.pop(1);
    try std.testing.expect(lua.toBoolean(-1));
}

fn lua_string(h: *Harness, name: [:0]const u8) []const u8 {
    const lua = h.wm.lua.?;
    _ = lua.getGlobal(name);
    defer lua.pop(1);
    return lua.toString(-1) catch "";
}

test "names: binds made within a path apply with focus there, the nearest first" {
    var h = try Harness.init(std.testing.allocator,
        \\local S = wm.MOD_SUPER
        \\local function hit(s) return function() last = s end end
        \\wm.bind(S, "k", hit("global"))
        \\wm.within("web", function()
        \\    wm.bind(S, "k", hit("web"))
        \\    wm.within("chat", function() wm.bind(S, "k", hit("web/chat")) end)
        \\end)
        \\wm.within("FAKE-1", function()
        \\    wm.bind(S, "j", hit("output"))
        \\    wm.bind(S, "k", hit("output")) -- further from the focus than web
        \\end)
        \\assert(not pcall(wm.within, "a//b", function() end))
        \\-- An error inside still ends the scope.
        \\assert(not pcall(wm.within, "x", function() error("boom") end))
        \\wm.bind(S, "l", hit("everywhere"))
        \\
        \\wm.bind(S, "w", function()
        \\    for _, w in ipairs(wm.get_workspace_states()) do
        \\        if w.state == "focused" then wm.set_name(w.id, "web") end
        \\    end
        \\end)
        \\wm.bind(S, "c", function() wm.set_name(wm.get_focused(), "chat") end)
    );
    defer h.deinit();
    const S = types.mod.super;
    try std.testing.expectEqual(@as(u32, 0), h.wm.lua_scope);

    h.key(S, "k"); // nothing named yet: the output's
    try std.testing.expectEqualStrings("output", lua_string(&h, "last"));
    h.key(S, "l");
    try std.testing.expectEqualStrings("everywhere", lua_string(&h, "last"));

    h.map(1);
    h.map(2);
    h.key(S, "w"); // the workspace is web now
    h.key(S, "k");
    try std.testing.expectEqualStrings("web", lua_string(&h, "last"));
    h.key(S, "c"); // and the focused window is web/chat
    h.key(S, "k");
    try std.testing.expectEqualStrings("web/chat", lua_string(&h, "last"));
    h.key(S, "j"); // only the output has one
    try std.testing.expectEqualStrings("output", lua_string(&h, "last"));

    // On the other, unnamed window: web's again.
    const n1 = h.wm.node_registry.get(h.wm.window_to_node_id.get(1).?).?;
    const n2 = h.wm.node_registry.get(h.wm.window_to_node_id.get(2).?).?;
    h.wm.set_focus(if (n1.name.len == 0) n1 else n2);
    h.step();
    h.key(S, "k");
    try std.testing.expectEqualStrings("web", lua_string(&h, "last"));
}

test "names: rules added within a path only run for windows there" {
    var h = try Harness.init(std.testing.allocator,
        \\local S = wm.MOD_SUPER
        \\web_maps, all_maps = 0, 0
        \\wm.within("web", function()
        \\    wm.add_rule(function(ev) if ev == "pre_map" then web_maps = web_maps + 1 end end)
        \\end)
        \\wm.add_rule(function(ev) if ev == "pre_map" then all_maps = all_maps + 1 end end)
        \\wm.bind(S, "w", function()
        \\    for _, w in ipairs(wm.get_workspace_states()) do
        \\        if w.state == "focused" then wm.set_name(w.id, "web") end
        \\    end
        \\end)
    );
    defer h.deinit();
    const lua = h.wm.lua.?;
    h.map(1); // the workspace has no name yet
    h.key(types.mod.super, "w");
    h.map(2); // in web
    _ = lua.getGlobal("web_maps");
    _ = lua.getGlobal("all_maps");
    defer lua.pop(2);
    try std.testing.expectEqual(@as(i64, 1), try lua.toInteger(-2));
    try std.testing.expectEqual(@as(i64, 2), try lua.toInteger(-1));
}

test "names: gaps and preview settings made within a path, for its workspaces" {
    var h = try Harness.init(std.testing.allocator,
        \\local S = wm.MOD_SUPER
        \\wm.set_gaps(4, 4, 4, 4)
        \\wm.within("FAKE-1", function() wm.set_gaps(1, 1, 1, 1) end)
        \\wm.within("web", function()
        \\    wm.set_gaps(10, 10, 20, 20)
        \\    wm.set_preview_font("Mono 9")
        \\end)
        \\wm.bind(S, "w", function()
        \\    for _, w in ipairs(wm.get_workspace_states()) do
        \\        if w.state == "focused" then wm.set_name(w.id, "web") end
        \\    end
        \\end)
        \\wm.bind(S, "g", function() wm.set_gaps(5, 5, 5, 5) end)
    );
    defer h.deinit();
    const g = h.wm.current_graph;
    // On FAKE-1, not in web yet.
    try std.testing.expectEqual(@as(u32, 1), g.gap_inner_h);
    try std.testing.expectEqual(@as(?usize, null), g.preview_font_len);

    h.key(types.mod.super, "w"); // named web: web's, nearer than FAKE-1's
    try std.testing.expectEqual(@as(u32, 10), g.gap_inner_h);
    try std.testing.expectEqual(@as(u32, 20), g.gap_outer_v);
    try std.testing.expectEqualStrings("Mono 9", g.preview_font_buf[0..g.preview_font_len.?]);

    h.key(types.mod.super, "g"); // gaps for everything: web's laid over again
    try std.testing.expectEqual(@as(u32, 10), g.gap_inner_h);
    try std.testing.expectEqual(@as(u32, 5), h.wm.default_gap_inner_h);
}

test "names: set_scope and get_scope, per client and for the config" {
    var h = try Harness.init(std.testing.allocator,
        \\assert(wm.get_scope() == nil)
        \\wm.within("web", function()
        \\    assert(wm.get_scope() == "web")
        \\    wm.within("chat", function() assert(wm.get_scope() == "web/chat") end)
        \\end)
        \\assert(wm.get_scope() == nil)
        \\wm.set_scope("FAKE-1")
        \\assert(wm.get_scope() == "FAKE-1")
        \\wm.set_scope(nil)
        \\scope_ok = true
    );
    defer h.deinit();
    const lua = h.wm.lua.?;
    _ = lua.getGlobal("scope_ok");
    try std.testing.expect(lua.toBoolean(-1));
    lua.pop(1);

    // A client, as ipc runs its requests: its scope is its own.
    const wm = h.wm;
    try wm.ipc_state.clients.append(wm.allocator, .{ .fd = -1, .id = 7 });
    const Command = wm_mod.command.Command;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var results: [3]wm_mod.command.Value = undefined;
    wm.callback_source = .{ .client = 7 };
    try wm_mod.command.run(wm, &[_]Command{
        .{ .set_scope = .{ .path = "FAKE-1" } },
        .{ .set_gaps = .{ .inner_h = 9, .inner_v = 9, .outer_h = 9, .outer_v = 9 } },
        .get_scope,
    }, a, &results);
    try std.testing.expectEqualStrings("FAKE-1", results[2].str);
    try std.testing.expectEqual(@as(u32, 9), wm.current_graph.gap_inner_h);
    try std.testing.expectEqual(@as(u32, 0), wm.default_gap_inner_h); // not everywhere

    // The config's scope is untouched by the client's.
    wm.callback_source = .lua;
    try std.testing.expectEqual(@as(u32, 0), wm_mod.scopes.current(wm));
    wm.callback_source = .none;

    // Gone: its settings go with it.
    wm.drop_client_callbacks(7);
    try std.testing.expectEqual(@as(usize, 0), wm.workspace_settings.items.len);
}

test "get_scene: what's on screen, with each window's path" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.arrange.set_default(wm.arrange.tile)
        \\wm.bind(wm.MOD_SUPER, "s", function()
        \\    local s = wm.get_scene()
        \\    scene_serial = s.serial
        \\    scene_count = #s.windows
        \\    local w = s.windows[1]
        \\    assert(w.type == "window" and w.width > 0 and w.tiled and w.clip, "a tiled window")
        \\    assert(s.focused ~= nil and s.fullscreen == nil)
        \\    wm.set_name(w.id, "term")
        \\    -- Paths are the names now: a transaction sees its own.
        \\    assert(wm.get_scene().windows[1].path == "FAKE-1/term")
        \\    assert(wm.get_scene().serial == s.serial, "no new scene inside a transaction")
        \\end)
        \\wm.bind(wm.MOD_SUPER, "p", function()
        \\    scene_path = wm.get_scene().windows[1].path
        \\end)
    );
    defer h.deinit();
    const lua = h.wm.lua.?;
    h.map(1);
    h.map(2);
    h.key(types.mod.super, "s");
    _ = lua.getGlobal("scene_count");
    try std.testing.expectEqual(@as(i64, 2), try lua.toInteger(-1));
    lua.pop(1);
    _ = lua.getGlobal("scene_serial");
    const serial = try lua.toInteger(-1);
    lua.pop(1);
    try std.testing.expect(serial > 0);
    try std.testing.expect(h.wm.scene_serial >= @as(u64, @intCast(serial)));

    h.key(types.mod.super, "p");
    try std.testing.expectEqualStrings("FAKE-1/term", lua_string(&h, "scene_path"));
}

test "get_layout: any workspace or group, by id, with names" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.arrange.set_default(wm.arrange.tile)
        \\wm.bind(wm.MOD_SUPER, "l", function()
        \\    local w1, w2 = table.unpack(wm.get_all_windows())
        \\    local g = wm.create_group({ w2 })
        \\    wm.set_name(g, "side")
        \\    wm.set_name(w2, "chat")
        \\
        \\    local here = wm.get_layout()
        \\    assert(here.id ~= nil, "the workspace's own id")
        \\    local inner = wm.get_layout(g)
        \\    assert(inner.id == g and inner.path == "FAKE-1/side")
        \\    assert(#inner.windows == 1 and inner.windows[1] == w2)
        \\    assert(inner.by_id[w2].name == "chat")
        \\    -- The workspace, by its id, is the same as the current one.
        \\    assert(#wm.get_layout(here.id).nodes == #here.nodes)
        \\    assert(not pcall(wm.get_layout, w1), "a window has no layout")
        \\    layout_ok = true
        \\end)
    );
    defer h.deinit();
    h.map(1);
    h.map(2);
    h.key(types.mod.super, "l");
    const lua = h.wm.lua.?;
    _ = lua.getGlobal("layout_ok");
    defer lua.pop(1);
    try std.testing.expect(lua.toBoolean(-1));
}

test "subscribe and unsubscribe; the config's go when it reloads" {
    var h = try Harness.init(std.testing.allocator,
        \\local a = wm.subscribe("scene", function() end)
        \\local b = wm.subscribe("focus", function() end)
        \\assert(a ~= b)
        \\assert(not pcall(wm.subscribe, "nope", function() end), "not a topic")
        \\wm.unsubscribe(a)
        \\assert(not pcall(wm.unsubscribe, a), "already gone")
    );
    defer h.deinit();
    try std.testing.expectEqual(@as(usize, 1), h.wm.subscriptions.items.len);
    try std.testing.expectEqual(wm_mod.subscriptions.Subscription, @TypeOf(h.wm.subscriptions.items[0]));
    wm_mod.subscriptions.drop(h.wm, null); // what a reload does first
    try std.testing.expectEqual(@as(usize, 0), h.wm.subscriptions.items.len);
}

test "subscribers hear about scenes and focus after each commit" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.arrange.set_default(wm.arrange.tile)
        \\scenes, last_serial, focus_ids = 0, 0, {}
        \\wm.subscribe("scene", function(topic, serial)
        \\    assert(topic == "scene")
        \\    scenes = scenes + 1
        \\    last_serial = serial
        \\end)
        \\wm.subscribe("focus", function(_, _, id)
        \\    focus_ids[#focus_ids + 1] = id or 0
        \\    -- A transaction of its own: it can change things.
        \\    if id then wm.set_name(id, "seen" .. id) end
        \\end)
    );
    defer h.deinit();
    const lua = h.wm.lua.?;
    h.map(1);
    h.map(2);

    _ = lua.getGlobal("scenes");
    try std.testing.expect(try lua.toInteger(-1) >= 2);
    lua.pop(1);
    _ = lua.getGlobal("last_serial");
    try std.testing.expectEqual(@as(i64, @intCast(h.wm.scene_serial)), try lua.toInteger(-1));
    lua.pop(1);

    // Told once per change, and the subscriber's own change stuck.
    const id2 = h.wm.window_to_node_id.get(2).?;
    try std.testing.expectEqual(@as(?u32, id2), h.wm.told_focus);
    const n2 = h.wm.node_registry.get(id2).?;
    const want = try std.fmt.allocPrint(std.testing.allocator, "seen{d}", .{id2});
    defer std.testing.allocator.free(want);
    try std.testing.expectEqualStrings(want, n2.name);
    const before = h.wm.told_serial;
    h.step(); // nothing changed: nothing told
    try std.testing.expectEqual(before, h.wm.told_serial);

    // A client's subscription: an Event queued on its connection, not a call.
    const wm = h.wm;
    try wm.ipc_state.clients.append(wm.allocator, .{ .fd = -1, .id = 7 });
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var results: [1]wm_mod.command.Value = undefined;
    wm.callback_source = .{ .client = 7 };
    try wm_mod.command.run(wm, &.{.{ .subscribe = .{ .topic = .focus, .callback = .{ .id = 42 } } }}, arena.allocator(), &results);
    wm.callback_source = .none;
    wm.set_focus(wm.node_registry.get(wm.window_to_node_id.get(1).?).?);
    h.step();
    const out = wm.ipc_state.clients.items[0].out.items;
    try std.testing.expect(out.len > 4);
    const msg = try wm_mod.protocol.wire.decode_server_message(out[4..], arena.allocator());
    try std.testing.expectEqual(@as(u64, 42), msg.event.callback);
    try std.testing.expectEqual(@as(?u32, wm.window_to_node_id.get(1).?), msg.event.notice.id);
}

test "subscribers hear about names once committed, and about outputs" {
    var h = try Harness.init(std.testing.allocator,
        \\renamed, outputs = {}, 0
        \\wm.subscribe("names", function(_, _, id) renamed[#renamed + 1] = wm.get_name(id) or "-" end)
        \\wm.subscribe("outputs", function() outputs = outputs + 1 end)
        \\wm.bind(wm.MOD_SUPER, "n", function()
        \\    wm.set_name(wm.get_focused(), "a")
        \\    wm.set_name(wm.get_focused(), "a") -- the same again: not a change
        \\end)
    );
    defer h.deinit();
    const lua = h.wm.lua.?;
    const wm = h.wm;
    h.map(1);
    h.key(types.mod.super, "n");

    // A rename rolled back is never told.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var results: [2]wm_mod.command.Value = undefined;
    const id1 = wm.window_to_node_id.get(1).?;
    try std.testing.expectError(error.UnknownSubscription, wm_mod.command.run(wm, &.{
        .{ .set_name = .{ .id = id1, .name = "b" } },
        .{ .unsubscribe = .{ .id = 999 } }, // fails: the whole batch is undone
    }, arena.allocator(), &results));
    h.step();

    _ = lua.getGlobal("renamed");
    try std.testing.expectEqual(@as(usize, 1), lua.lenRaw(-1));
    _ = lua.getIndexRaw(-1, 1);
    try std.testing.expectEqualStrings("a", try lua.toString(-1));
    lua.pop(2);

    // A monitor renamed (river names them late).
    h.backend().output_name = "DP-1";
    h.backend().push(.reserved_area_changed);
    h.step();
    try std.testing.expectEqualStrings("DP-1", wm.output.name.slice());
    _ = lua.getGlobal("outputs");
    defer lua.pop(1);
    try std.testing.expectEqual(@as(i64, 1), try lua.toInteger(-1));
}

test "a group keeps its place after a resize by hand away from it" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    const S = types.mod.shift;
    const C = types.mod.ctrl;
    // pinwheel: one row of columns
    for (0..5) |_| h.key(M | S, "n");
    h.map(1);
    h.map(2);
    h.key(M | C, "g");
    // back on 1, so 3 and 4 open outside the group
    h.wm.set_focus(h.wm.node_registry.get(h.wm.window_to_node_id.get(1).?).?);
    h.step();
    h.map(3);
    h.map(4);
    const b = h.backend();
    const before = frame_of(b, 2).?;

    // Alt + right drag on 4, by its left edge, which the group doesn't touch.
    const x = frame_of(b, 4).?.x;
    const press: types.PointerButton = .{ .window = 4, .button = types.button.right, .mods = types.mod.alt, .pos = .{ .x = x + 5, .y = 500 } };
    b.push(.{ .button_press = press });
    h.step();
    b.push(.{ .pointer_motion = .{ .x = x - 55, .y = 500 } });
    h.step();
    var release = press;
    release.pos.x = x - 55;
    b.push(.{ .button_release = release });
    h.step();

    try std.testing.expectEqual(before, frame_of(b, 2).?);
}

test "a bar or pager asking for a workspace by its number shows it" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;

    const first = h.wm.current_graph;
    h.key(M, "2");
    const second = h.wm.current_graph;
    try std.testing.expect(second != first);

    // Numbered as published: from 0.
    h.backend().push(.{ .workspace_request = 0 });
    h.step();
    try std.testing.expectEqual(first, h.wm.current_graph);
    // Asking for the one shown changes nothing (no going back, as a key would).
    h.backend().push(.{ .workspace_request = 0 });
    h.step();
    try std.testing.expectEqual(first, h.wm.current_graph);
    // No such workspace: nothing either.
    h.backend().push(.{ .workspace_request = 7 });
    h.step();
    try std.testing.expectEqual(first, h.wm.current_graph);
    h.backend().push(.{ .workspace_request = 1 });
    h.step();
    try std.testing.expectEqual(second, h.wm.current_graph);
}

test "a pager asking for a window to be on a workspace sends it there" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;

    h.map(1);
    h.key(M, "2");
    const second = h.wm.current_graph;
    h.key(M, "1");

    h.backend().push(.{ .window_workspace_request = .{ .window = 1, .workspace = 1 } });
    h.step();
    const node = h.wm.node_registry.get(h.wm.window_to_node_id.get(1).?).?;
    try std.testing.expectEqual(second, node.owner_graph.?.workspace());
}

test "workspaces are published numbered as keys number them, whatever their places" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;

    const first = h.wm.current_graph;
    h.map(1);
    h.key(M, "2");
    const second = h.wm.current_graph;
    h.key(M, "3");
    // Their places in their graph change (as they do in a group, say):
    // their numbers don't.
    const parent = h.wm.current_graph.parent_node.?.owner_graph.?.workspace();
    std.mem.reverse(@TypeOf(parent.nodes.items[0]), parent.nodes.items);
    h.wm.sync_workspace_state();
    h.step();
    try std.testing.expectEqual(@as(u32, 3), h.backend().published.count);
    try std.testing.expectEqual(@as(u32, 2), h.backend().published.current);

    h.backend().push(.{ .workspace_request = 0 });
    h.step();
    try std.testing.expectEqual(first, h.wm.current_graph);
    try std.testing.expectEqual(@as(?u32, 0), h.backend().window_workspaces.get(1));
    h.backend().push(.{ .window_workspace_request = .{ .window = 1, .workspace = 1 } });
    h.step();
    const node = h.wm.node_registry.get(h.wm.window_to_node_id.get(1).?).?;
    try std.testing.expectEqual(second, node.owner_graph.?.workspace());
    try std.testing.expectEqual(@as(?u32, 1), h.backend().window_workspaces.get(1));
}

test "layer surfaces: rules hear of them, by namespace, and set their look" {
    var h = try Harness.init(std.testing.allocator,
        \\layers_heard, within_heard = 0, 0
        \\wm.within("web", function()
        \\    wm.add_rule(function(ev) if ev == "layer" then within_heard = within_heard + 1 end end)
        \\end)
        \\wm.add_rule(function(ev, id)
        \\    if ev ~= "layer" then return end
        \\    layers_heard = layers_heard + 1
        \\    if wm.get_layer_namespace(id) == "waybar" then
        \\        wm.set_layer_corners(id, 8)
        \\        wm.set_layer_shadow(id, 10, 0, 0, 4, 0x80000000)
        \\        wm.set_layer_blur(id, "on")
        \\    end
        \\end)
    );
    defer h.deinit();
    const lua = h.wm.lua.?;

    h.backend().add_layer(7, "waybar");
    h.backend().add_layer(8, "wallpaper");
    h.step();
    _ = lua.getGlobal("layers_heard");
    _ = lua.getGlobal("within_heard");
    defer lua.pop(2);
    // Every rule added everywhere, once each; none added within a path.
    try std.testing.expectEqual(@as(i64, 2), try lua.toInteger(-2));
    try std.testing.expectEqual(@as(i64, 0), try lua.toInteger(-1));

    const bar = h.backend().layers.get(7).?;
    try std.testing.expectEqual(@as(u32, 8), bar.corners);
    try std.testing.expectEqual(types.Shadow{ .blur = 10, .y = 4, .color = 0x80000000 }, bar.shadow.?);
    try std.testing.expectEqual(types.Blur.on, bar.blur);
    // Only the one the rule picked.
    const wallpaper = h.backend().layers.get(8).?;
    try std.testing.expectEqual(@as(u32, 0), wallpaper.corners);
    try std.testing.expect(wallpaper.shadow == null);
}

test "set_spring reaches the backend; a spring wayluck would refuse doesn't" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.set_spring(400, 0.5)
        \\assert(not pcall(wm.set_spring, 400, 0), "no damping")
        \\assert(not pcall(wm.set_spring, -1, 1), "negative stiffness")
        \\assert(not pcall(wm.set_spring, 0/0, 1), "not a number")
    );
    defer h.deinit();
    try std.testing.expectEqual(types.Spring{ .stiffness = 400, .damping = 0.5 }, h.backend().spring.?);
}

test "set_workspace_slide takes a direction, and nothing else" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.set_workspace_slide("vertical")
        \\assert(not pcall(wm.set_workspace_slide, "sideways"), "no such direction")
    );
    defer h.deinit();
    try std.testing.expectEqual(.vertical, h.wm.workspace_slide);
}

// ---- monitors ----
test "monitors: a floating window stays where it was on its monitor when one left of it goes" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.bind(wm.MOD_SUPER, "l", function() wm.focus_output("right") end)
        \\wm.bind(wm.MOD_SUPER, "f", function() wm.toggle_floating() end)
    );
    defer h.deinit();
    const b = h.backend();
    const W: i32 = @intCast(b.screen.width);
    b.plug(2, 800, 600);
    h.step();
    // On the second monitor, floating.
    h.key(types.mod.super, "l");
    h.map(1);
    h.key(types.mod.super, "f");
    const before = b.frame_of(1).?;
    try std.testing.expect(before.x >= W);

    // The first goes: the second is where it was, and the window with it.
    b.unplug(1);
    h.step();
    const after = b.frame_of(1).?;
    try std.testing.expectEqual(before.x - W, after.x);
    try std.testing.expectEqual(before.y, after.y);
}

test "monitors: every monitor's workspaces are published, each on its own, the one shown there shown" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.bind(wm.MOD_SUPER, "l", function() wm.focus_output("right") end)
    );
    defer h.deinit();
    const b = h.backend();
    b.plug(2, 800, 600);
    h.step();
    const p = b.published_on.items;
    try std.testing.expectEqual(@as(usize, 2), p.len);
    try std.testing.expectEqual(@as(u32, 1), p[0].output);
    try std.testing.expectEqual(@as(u32, 2), p[1].output);
    try std.testing.expect(p[0].shown and p[1].shown);
    try std.testing.expectEqual(@as(u32, 0), b.published.current);

    // Focus moving over changes which is current, not the list.
    h.key(types.mod.super, "l");
    try std.testing.expectEqual(@as(u32, 2), b.published.count);
    try std.testing.expectEqual(@as(u32, 1), b.published.current);
}

test "monitors: asked for a workspace on another monitor, that monitor is focused" {
    var h = try Harness.init(std.testing.allocator, null);
    defer h.deinit();
    const b = h.backend();
    b.plug(2, 800, 600);
    h.step();
    // A bar asks for the second monitor's workspace (published second).
    b.push(.{ .workspace_request = 1 });
    h.step();
    try std.testing.expectEqual(@as(u32, 2), h.wm.output.id);
    try std.testing.expectEqual(@as(u32, 1), b.published.current);
}

test "monitors: a window that starts fullscreen on a monitor maps there" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const b = h.backend();
    b.plug(2, 800, 600);
    h.step();
    h.map(1);
    const first = b.frame_of(1).?;
    b.map(2, .{ .hints = .{ .fullscreen = true, .output = 2 } });
    h.step();
    const W: i32 = @intCast(b.screen.width);
    try std.testing.expectEqual(types.Rect{ .x = W, .y = 0, .width = 800, .height = 600 }, b.frame_of(2).?);
    try std.testing.expectEqual(@as(?types.WindowHandle, 2), h.focused());
    try std.testing.expectEqual(first, b.frame_of(1).?);
}

test "monitors: a window asking to be fullscreen on another monitor goes there" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const b = h.backend();
    b.plug(2, 800, 600);
    h.step();
    h.map(1);
    h.map(2);
    b.push(.{ .state_request = .{ .window = 2, .action = .add, .fullscreen = true, .attention = false, .output = 2 } });
    h.step();
    const W: i32 = @intCast(b.screen.width);
    try std.testing.expectEqual(types.Rect{ .x = W, .y = 0, .width = 800, .height = 600 }, b.frame_of(2).?);
    try std.testing.expectEqual(@as(?types.WindowHandle, 2), h.focused());
}

test "monitors: a window asking to be fullscreen is so on its own monitor, whichever is focused" {
    var h = try Harness.init(std.testing.allocator,
        \\wm.bind(wm.MOD_SUPER, "l", function() wm.focus_output("right") end)
    );
    defer h.deinit();
    const b = h.backend();
    b.plug(2, 800, 600);
    h.step();
    h.map(1);
    h.key(types.mod.super, "l");
    b.push(.{ .state_request = .{ .window = 1, .action = .add, .fullscreen = true, .attention = false } });
    h.step();
    const f = b.frame_of(1).?;
    try std.testing.expectEqual(types.Rect{ .x = 0, .y = 0, .width = b.screen.width, .height = b.screen.height }, f);
}

test "scroller2d keeps the windows off screen in the scene, a screen apart" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    for (0..4) |_| h.key(M | types.mod.shift, "n");
    h.map(1);
    h.map(2);
    const b = h.backend();
    const before = [_]types.Rect{ b.frame_of(1).?, b.frame_of(2).? };
    try std.testing.expect(before[0].x < 0 and before[1].x >= 0);

    h.key(M, "h");
    const after = [_]types.Rect{ b.frame_of(1).?, b.frame_of(2).? };
    try std.testing.expect(after[0].x >= 0 and after[1].x >= 1920);
    try std.testing.expectEqual(after[0].x - before[0].x, after[1].x - before[1].x);
}

test "switching workspaces slides the new one in from its side, as set_workspace_slide says" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    const b = h.backend();
    h.map(1);
    try std.testing.expectEqual(null, b.switched);

    h.key(M, "2");
    try std.testing.expectEqual(types.Switch{ .slide = .right }, b.switched.?);
    h.key(M, "1");
    try std.testing.expectEqual(types.Switch{ .slide = .left }, b.switched.?);

    h.wm.workspace_slide = .vertical;
    h.key(M, "2");
    try std.testing.expectEqual(types.Switch{ .slide = .bottom }, b.switched.?);
    h.key(M, "1");
    try std.testing.expectEqual(types.Switch{ .slide = .top }, b.switched.?);

    h.wm.workspace_slide = .none;
    b.switched = null;
    h.key(M, "2");
    try std.testing.expectEqual(null, b.switched);
}

test "a fullscreen window sent to a workspace is tiled there with the others" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    const b = h.backend();
    h.map(1);
    h.key(M, "2");
    h.map(2);
    h.key(M, "1");
    h.key(M, "F11");
    try std.testing.expectEqual(1, b.fullscreen);

    h.key(M | types.mod.shift, "2");
    try std.testing.expectEqual(null, b.fullscreen);
    try std.testing.expect(!overlaps(b.frame_of(1).?, b.frame_of(2).?));
}

test "a window outside its group isn't shown" {
    var h = try Harness.init(std.testing.allocator, harness.default_config ++
        \\
        \\wm.bind(M, "F9", function()
        \\    L.register(wm.get_group(wm.get_focused()), LAYOUTS[4])
        \\end)
    );
    defer h.deinit();
    const M = types.mod.super;
    h.map(1);
    h.map(2);
    h.key(M | types.mod.ctrl, "g");
    h.key(M, "F9");
    h.map(3);
    h.map(4);
    try std.testing.expectEqual(null, h.backend().frame_of(4));
}

test "a group off screen keeps its outline, a screen away" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    const b = h.backend();
    for (0..4) |_| h.key(M | types.mod.shift, "n");
    h.map(1);
    h.map(2);
    h.key(M | types.mod.ctrl, "g");
    try std.testing.expectEqual(1, b.outlines.items.len);
    const before = b.outlines.items[0].rect;
    h.key(M, "h");
    try std.testing.expectEqual(1, b.outlines.items.len);
    try std.testing.expect(b.outlines.items[0].rect.x >= before.x + 1900);
}

test "going in and out of a nested workspace zooms between its preview and the screen" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    const b = h.backend();
    h.map(1);
    h.key(M, "w");
    h.key(M, "l");
    h.key(M, "e");
    const in = b.switched.?.zoom;
    try std.testing.expect(in.in);
    try std.testing.expect(in.small.width < in.full.width / 2);

    h.map(2);
    h.key(M, "Escape");
    const out = b.switched.?.zoom;
    try std.testing.expect(!out.in);
    try std.testing.expectEqual(in.preview, out.preview);
    try std.testing.expect(b.frame_of(out.preview) != null);

    h.wm.workspace_slide = .none;
    b.switched = null;
    h.key(M, "e");
    try std.testing.expectEqual(null, b.switched);
}

test "a preview off screen stays in the scene, as windows do" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    const b = h.backend();
    for (0..4) |_| h.key(M | types.mod.shift, "n");
    h.map(1);
    h.key(M, "w");
    h.key(M, "l");
    h.key(M, "e");
    const preview = b.switched.?.zoom.preview;
    h.key(M, "Escape");
    h.key(M, "h");
    try std.testing.expect(b.frame_of(1).?.x >= 0);
    try std.testing.expect(b.frame_of(preview).?.x >= 1900);
}

fn focus_on(h: *Harness, w: types.WindowHandle) !void {
    try h.wm.activate_window(h.wm.node_registry.get(h.wm.window_to_node_id.get(w).?).?);
    h.step();
}

test "a workspace gets focus back where it was, or where it was before that" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    h.map(1);
    h.map(2);
    h.map(3);
    for ([_]types.WindowHandle{ 1, 2, 3, 2 }) |w| try focus_on(&h, w);
    h.key(M, "2");
    h.map(4);
    h.key(M, "1");
    try std.testing.expectEqual(2, h.focused());

    h.key(M, "2");
    h.backend().push(.{ .window_gone = 2 });
    h.step();
    h.key(M, "1");
    try std.testing.expectEqual(3, h.focused());
}

test "a group focused as one gets focus back as one" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    const M = types.mod.super;
    h.map(1);
    h.map(2);
    h.key(M | types.mod.ctrl, "g");
    h.key(M, "h");
    h.key(M, "l");
    try std.testing.expect(h.wm.focused.?.content == .group);
    h.key(M, "2");
    h.key(M, "1");
    try std.testing.expect(h.wm.focused.?.content == .group);
}

test "hiding a scratchpad gives focus back to the window that had it" {
    var h = try Harness.init(std.testing.allocator, harness.default_config);
    defer h.deinit();
    for (1..5) |w| h.map(@intCast(w));
    const pad = h.wm.window_to_node_id.get(4).?;
    try h.wm.toggle_scratchpad(pad);
    try focus_on(&h, 2);
    try h.wm.toggle_scratchpad(pad);
    h.step();
    try std.testing.expectEqual(4, h.focused());

    try h.wm.toggle_scratchpad(pad);
    h.step();
    try std.testing.expectEqual(2, h.focused());
}
