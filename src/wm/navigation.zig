const std = @import("std");
const graph = @import("graph");
const types = @import("types");
const core = @import("core.zig");
const focus = @import("focus.zig");
const registry = @import("registry.zig");
const output = @import("output.zig");
const groups = @import("groups.zig");
const scene = @import("scene.zig");
const float = @import("float.zig");
const workspace_settings = @import("workspace_settings.zig");

pub const WorkspaceSwitchMode = @import("protocol").WorkspaceSwitchMode;
const WM = core.WM;
const Graph = graph.Graph;
const Node = graph.Node;

pub fn free_graph(wm: *WM, g: *Graph) void {
    if (g.arranger_name.len > 0) {
        wm.allocator.free(g.arranger_name);
    }
    wm.drop_owned_binds(g);
    for (g.nodes.items) |node| {
        if (wm.focused == node) {
            wm.focused = null;
        }
        if (g.fullscreen_node == node) {
            g.fullscreen_node = null;
        }
        if (node.inner()) |sub| {
            free_graph(wm, sub);
            wm.allocator.destroy(sub);
        }
        // destroy any preview window
        if (node.preview_window) |pw| wm.backend.destroy_preview_window(pw);
        node.deinit(wm.allocator);
        wm.allocator.destroy(node);
    }
    g.nodes.deinit(wm.allocator);
    g.focus_edges.deinit(wm.allocator);
    g.allocator.free(g.arranger_state);
    g.arranger_state = "";
}

pub fn enter_workspace(wm: *WM, node: *Node) !void {
    if (node.content != .workspace) return error.NotWorkspace;
    const new = node.content.workspace;

    if (new == wm.current_graph) return;
    const old = wm.current_graph;

    // push parent
    try stack_push(wm, old);

    // switch
    wm.journal.set(wm, "current_graph", new);
    wm.journal.set(wm, "visible_graph", new);

    // re-layout and paint the new graph into place first
    try wm.resolve(new);
    try wm.flush(new);

    // focus something
    try wm.rebuild_focus_edges();
    if (focus.top_left_window(wm)) |n| {
        wm.set_focus(n);
    } else {
        wm.clear_focus();
    }
    sync_workspace_state(wm);
}

pub fn leave_workspace(wm: *WM) !void {
    if (wm.workspace_stack.items.len == 0) return;
    const target_idx = find_leave_target(wm) orelse return;
    const old = wm.current_graph;

    wm.clear_focus();

    while (wm.workspace_stack.items.len > target_idx + 1) _ = stack_pop(wm);
    const back = stack_pop(wm).?;
    wm.journal.set(wm, "current_graph", back);
    wm.journal.set(wm, "visible_graph", back);

    try wm.resolve(wm.current_graph);
    try wm.rebuild_focus_edges();
    try wm.flush(wm.current_graph);
    if (old.parent_node) |pn| {
        wm.repaint_preview(pn);
    }
    if (focus.top_left_window(wm)) |n| wm.set_focus(n) else {
        wm.clear_focus();
    }
    sync_workspace_state(wm);
}

pub fn activate_window(wm: *WM, node: *Node) !void {
    const target = (node.owner_graph orelse return).workspace();

    // dont yank the user to the "virtual" workspace scratchpads use
    if (target == wm.scratch_graph) {
        if (wm.get_id_for_node(node)) |id| try wm.show_scratchpad(id);
        return;
    }

    if (output.of(wm, target)) |o| output.focus(wm, o);

    if (target != wm.current_graph) {
        // get onto a shared ancestor of the target
        var target_anc = std.AutoHashMapUnmanaged(*Graph, void){};
        defer target_anc.deinit(wm.allocator);
        {
            var g: *Graph = target;
            while (true) {
                try target_anc.put(wm.allocator, g, {});
                const pn = g.parent_node orelse break;
                g = (pn.owner_graph orelse break).workspace();
            }
        }
        var guard: usize = 0;
        while (!target_anc.contains(wm.current_graph) and guard < 64) : (guard += 1) {
            const before = wm.current_graph;
            try leave_workspace(wm);
            if (wm.current_graph == before) break; // level-1 stall (common ancestor is root)
        }

        // walk down the parent_node chain into target
        var chain: std.ArrayListUnmanaged(*Node) = .empty;
        defer chain.deinit(wm.allocator);
        var g: *Graph = target;
        while (g != wm.current_graph) {
            const pn = g.parent_node orelse break;
            try chain.append(wm.allocator, pn);
            g = (pn.owner_graph orelse break).workspace();
        }
        var i = chain.items.len;
        while (i > 0) {
            i -= 1;
            try enter_workspace(wm, chain.items[i]);
        }
    }

    wm.set_focus(node);
    try wm.flush(wm.current_graph);
}

pub fn send_to_workspace(wm: *WM, node_id: u32, target_graph: *graph.Graph) !void {
    const node = wm.get_node_by_id(node_id) orelse return error.InvalidNode;
    const src_graph = node.owner_graph orelse return error.InvalidNode;
    if (src_graph == target_graph) return;

    // If the leaving window has focus, a neighbour takes it, as when one closes.
    // Picked now, while the focus edges still include it.
    const was_focused = wm.focused == node;
    const next: ?*Node = if (was_focused) neighbour_in(src_graph.workspace(), node) else null;

    src_graph.detach_node(node);
    try src_graph.replace_constraints(node, &.{});
    try target_graph.attach_node(node);

    if (wm.focused == node) wm.clear_focus();

    // Call source arranger in source graph context
    const saved_graph = wm.current_graph;
    wm.current_graph = src_graph;
    if (!node.floating) {
        wm.call_arranger(src_graph, .unmap, node_id, null);
    }
    if (src_graph.fullscreen_node == node) float.end_fullscreen(wm, src_graph, node);
    wm.resolve(src_graph) catch {};
    wm.rebuild_focus_edges() catch {};
    wm.flush(src_graph) catch {};

    // Call target arranger in target graph context
    wm.current_graph = target_graph;
    var target_prev_id: ?u32 = null;
    for (target_graph.nodes.items) |n| {
        if (n == node) continue;
        if (n.content != .empty) {
            if (wm.get_id_for_node(n)) |id| {
                target_prev_id = id;
                break;
            }
        }
    }

    if (!node.floating) {
        wm.call_arranger(target_graph, .map, node_id, target_prev_id);
    }

    // Hide frame if target is not visible (shared, it's laid out off screen)
    if (!output.is_visible(wm, target_graph)) {
        if (node.window()) |h| wm.backend.hide_window(h);
        if (scene.offered(wm, target_graph.workspace())) {
            wm.resolve(target_graph) catch {};
            wm.flush(target_graph) catch {};
        }
    } else {
        wm.resolve(target_graph) catch {};
        wm.rebuild_focus_edges() catch {};
        wm.flush(target_graph) catch {};
    }

    wm.current_graph = saved_graph;
    // Edges of the workspace showing (the ones rebuilt above were src's and target's).
    wm.rebuild_focus_edges() catch {};
    switch (node.content) {
        .window => |win| wm.sync_window_workspace(win),
        else => {},
    }
    sync_workspace_state(wm);
    const here = src_graph.within(wm.current_graph);
    // A group it left empty goes too (src_graph may be freed after this).
    groups.dissolve_if_empty(wm, src_graph);
    // The arranger didn't choose (only some do on unmap): fall back. Unless the
    // node itself has focus and is still on screen (moved into a group here).
    const moved_on = if (wm.focused) |f| f.owner_graph != src_graph else true;
    const kept = wm.focused == node and wm.is_shown(node);
    if (was_focused and moved_on and here and !kept) {
        const n = if (next) |x| (if (!x.dead and x.owner_graph != null and x.owner_graph.?.within(wm.current_graph)) x else null) else null;
        if (n orelse focus.top_left_window(wm)) |t| wm.set_focus(t);
    }
}

/// The graph whose workspaces are published: the current one's and its
/// siblings', numbered in its order.
fn published_parent(wm: *WM) *graph.Graph {
    return if (wm.current_graph.parent_node) |pn|
        if (pn.owner_graph) |og| og.workspace() else wm.root
    else
        wm.root;
}

/// g's workspaces, in the order of their ids (the order they were made):
/// the order they're numbered in, by keys, commands and pagers alike,
/// whatever their places in g.
pub fn sorted_workspaces(wm: *WM, g: *Graph, out: *std.ArrayListUnmanaged(*Node)) !void {
    out.clearRetainingCapacity();
    var it = groups.Nodes.init(g);
    while (it.next()) |n| {
        if (n.content == .workspace) try out.append(wm.allocator, n);
    }
    std.sort.heap(*Node, out.items, wm, by_id);
}

fn by_id(wm: *WM, a: *Node, b: *Node) bool {
    const id_a = wm.get_id_for_node(a) orelse return false;
    const id_b = wm.get_id_for_node(b) orelse return false;
    return id_a < id_b;
}

/// The workspaces published alongside those in parent, in order
fn published_with(wm: *WM, parent: *Graph, out: *std.ArrayListUnmanaged(*Node)) !void {
    const is_root = for (wm.outputs.items) |o| {
        if (&o.root == parent) break true;
    } else false;
    if (!is_root) return sorted_workspaces(wm, parent, out);
    out.clearRetainingCapacity();
    var each: std.ArrayListUnmanaged(*Node) = .empty;
    defer each.deinit(wm.allocator);
    for (wm.outputs.items) |o| {
        try sorted_workspaces(wm, &o.root, &each);
        try out.appendSlice(wm.allocator, each.items);
    }
}

/// The workspace published as index (sync_workspace_state).
pub fn published_workspace(wm: *WM, index: u32) ?*Node {
    var list: std.ArrayListUnmanaged(*Node) = .empty;
    defer list.deinit(wm.allocator);
    published_with(wm, published_parent(wm), &list) catch return null;
    return if (index < list.items.len) list.items[index] else null;
}

pub fn sync_workspace_state(wm: *WM) void {
    publish_workspaces(wm);

    var client_list: std.ArrayListUnmanaged(types.WindowHandle) = .empty;
    defer client_list.deinit(wm.allocator);
    var e_it = wm.window_to_node_id.iterator();
    while (e_it.next()) |entry| {
        const node = wm.node_registry.get(entry.value_ptr.*) orelse continue;
        if (node.content != .window) continue;
        client_list.append(wm.allocator, entry.key_ptr.*) catch {};
    }
    wm.backend.publish_window_list(client_list.items);
}

/// The workspaces at the current one's level (at the top, every output's),
/// each with its output and whether it's on screen, and which is current.
fn publish_workspaces(wm: *WM) void {
    var list: std.ArrayListUnmanaged(*Node) = .empty;
    defer list.deinit(wm.allocator);
    published_with(wm, published_parent(wm), &list) catch return;
    var published: std.ArrayListUnmanaged(types.PublishedWorkspace) = .empty;
    defer published.deinit(wm.allocator);
    var current: u32 = 0;
    for (list.items, 0..) |node, i| {
        const ws = node.content.workspace;
        if (ws == wm.current_graph) current = @intCast(i);
        const p: types.PublishedWorkspace = .{ .output = ws.output, .shown = output.is_visible(wm, ws) };
        published.append(wm.allocator, p) catch return;
    }
    // None yet: still one, shown, so pagers have a desktop.
    if (published.items.len == 0) {
        published.append(wm.allocator, .{ .output = wm.output.id, .shown = true }) catch return;
    }
    wm.backend.publish_workspaces(published.items, current);
}

pub fn sync_window_workspace(wm: *WM, win: types.WindowHandle) void {
    const node_id = wm.window_to_node_id.get(win) orelse return;
    const node = wm.node_registry.get(node_id) orelse return;
    const owner = (node.owner_graph orelse return).workspace();

    const parent_graph: *graph.Graph = if (owner.parent_node) |pn|
        (if (pn.owner_graph) |og| og.workspace() else wm.root)
    else
        wm.root;

    var list: std.ArrayListUnmanaged(*Node) = .empty;
    defer list.deinit(wm.allocator);
    published_with(wm, parent_graph, &list) catch return;
    for (list.items, 0..) |n, i| if (n.content.workspace == owner) {
        return wm.backend.publish_window_workspace(win, @intCast(i));
    };
}

pub fn create_workspace_graph(wm: *WM, level: u32) !*graph.Graph {
    const sub = try wm.allocator.create(graph.Graph);
    sub.* = graph.Graph.init(wm.allocator);
    sub.on_node_free = registry.on_node_freed;
    sub.on_node_free_ctx = wm;
    sub.id = try alloc_workspace_id(wm, level);
    sub.gap_inner_h = wm.default_gap_inner_h;
    sub.gap_inner_v = wm.default_gap_inner_v;
    sub.gap_outer_h = wm.default_gap_outer_h;
    sub.gap_outer_v = wm.default_gap_outer_v;
    sub.journal = &wm.journal;
    if (wm.default_arranger_name.len > 0 and sub.arranger_name.len == 0) {
        sub.arranger_name = try wm.allocator.dupe(u8, wm.default_arranger_name);
    }
    return sub;
}

pub fn create_workspace_node_with_preview(wm: *WM, owner_graph: *graph.Graph) !*Node {
    const sub = try create_workspace_graph(wm, owner_graph.id.level + 1);
    wm.journal.external(undo_free_graph, wm, @intFromPtr(sub));
    const node = try owner_graph.add_node(.{ .workspace = sub });
    sub.parent_node = node;
    sub.output = owner_graph.output;
    node.floating = false;
    node.hidden = true;
    node.preview_window = try wm.backend.create_preview_window(wm.frame_options(node));
    wm.journal.external(undo_destroy_preview, wm, node.preview_window.?);
    wm.repaint_preview(node);
    return node;
}

/// A workspace without a preview window, registered and ready to enter.
pub fn add_workspace_node(wm: *WM, parent: *graph.Graph) !*Node {
    const sub = try create_workspace_graph(wm, parent.id.level + 1);
    wm.journal.external(undo_free_graph, wm, @intFromPtr(sub));
    const node = try parent.add_node(.{ .workspace = sub });
    sub.parent_node = node;
    sub.output = parent.output;
    node.floating = false;
    _ = try wm.register_node(null, node);
    workspace_settings.apply_to(wm, node);
    return node;
}

/// Create the very first workspace node in the top-level graph.
/// This is called once in run so that Super+Ctrl+1 always works
/// and the screen is never empty.
pub fn create_initial_workspace(wm: *WM) !void {
    // Root container
    const root_node = try wm.current_graph.add_node(.empty);
    root_node.width = wm.get_work_area().width;
    root_node.height = wm.get_work_area().height;
    root_node.x = 0;
    root_node.y = 0;
    _ = try wm.register_node(null, root_node);

    // Workspace sub-graph
    const sub = try create_workspace_graph(wm, 1);

    const ws_node = try wm.current_graph.add_node(.{ .workspace = sub });
    sub.parent_node = ws_node;
    sub.output = wm.current_graph.output;
    ws_node.floating = false;
    const pw = try wm.backend.create_preview_window(wm.frame_options(ws_node));
    ws_node.preview_window = pw;
    _ = try wm.register_node(pw, ws_node);
    workspace_settings.apply_to(wm, ws_node);

    // Constraint to fill root
    const g = graph.Constraint{ .grid_cell = .{
        .col = 0,
        .row = 0,
        .cols = 1,
        .rows = 1,
        .container = root_node,
    } };
    try wm.current_graph.add_constraint(ws_node, g);

    // Resolve, paint, then enter
    try wm.resolve(wm.current_graph);
    try wm.rebuild_focus_edges();
    try wm.flush(wm.current_graph);
    wm.repaint_preview(ws_node); // paint while still on parent graph
    try enter_workspace(wm, ws_node);
}

fn alloc_workspace_id(wm: *WM, level: u32) !graph.GraphId {
    const entry = try wm.next_workspace_number.getOrPut(wm.allocator, level);
    if (!entry.found_existing) entry.value_ptr.* = 0;
    const number = entry.value_ptr.*;
    entry.value_ptr.* += 1;
    return .{ .level = level, .number = number };
}

fn find_leave_target(wm: *WM) ?usize {
    const current_level = wm.current_graph.id.level;
    var i = wm.workspace_stack.items.len;
    while (i > 0) {
        i -= 1;
        const g = wm.workspace_stack.items[i];
        if (g == wm.root) break;
        if (g.id.level < current_level) return i;
    }
    return null;
}

fn stack_push(wm: *WM, g: *Graph) !void {
    try wm.workspace_stack.append(wm.allocator, g);
    wm.journal.external(undo_stack_push, wm, 0);
}

fn stack_pop(wm: *WM) ?*Graph {
    const g = wm.workspace_stack.pop() orelse return null;
    wm.journal.external(undo_stack_pop, wm, @intFromPtr(g));
    return g;
}

fn undo_stack_push(ctx: *anyopaque, _: u64) void {
    const wm: *WM = @ptrCast(@alignCast(ctx));
    _ = wm.workspace_stack.pop();
}

fn undo_stack_pop(ctx: *anyopaque, arg: u64) void {
    const wm: *WM = @ptrCast(@alignCast(ctx));
    wm.workspace_stack.append(wm.allocator, @ptrFromInt(@as(usize, @intCast(arg)))) catch {};
}

fn undo_free_graph(ctx: *anyopaque, arg: u64) void {
    const wm: *WM = @ptrCast(@alignCast(ctx));
    const g: *graph.Graph = @ptrFromInt(@as(usize, @intCast(arg)));
    g.nodes.deinit(wm.allocator);
    g.focus_edges.deinit(wm.allocator);
    if (g.arranger_name.len > 0) wm.allocator.free(g.arranger_name);
    wm.allocator.destroy(g);
}

fn undo_destroy_preview(ctx: *anyopaque, arg: u64) void {
    const wm: *WM = @ptrCast(@alignCast(ctx));
    wm.backend.destroy_preview_window(arg);
}

/// The node focus would move to from n: along a focus edge, else any visible window.
fn neighbour_in(g: *Graph, n: *Node) ?*Node {
    for (g.focus_edges.items) |e| {
        if (e.from == n and e.to != n) return e.to;
    }
    var it = groups.Nodes.init(g);
    while (it.next()) |x| {
        if (x != n and !x.hidden and x.content == .window) return x;
    }
    return null;
}
