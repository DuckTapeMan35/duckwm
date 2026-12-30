const std = @import("std");
const types = @import("types");
const graph = @import("graph");
const core = @import("core.zig");
const output = @import("output.zig");

const WM = core.WM;
const Graph = graph.Graph;

pub const Shown = struct { parent: *const Graph, id: u32 };

pub fn show(wm: *WM, o: *output.Output, g: *const Graph) ?types.Side {
    const before = o.shown;
    o.shown = place_of(wm, g);
    const old = before orelse return null;
    const new = o.shown orelse return null;
    if (old.parent != new.parent or old.id == new.id) return null;
    const later = new.id > old.id;
    return switch (wm.workspace_slide) {
        .none => null,
        .horizontal => if (later) .right else .left,
        .vertical => if (later) .bottom else .top,
    };
}

fn place_of(wm: *WM, g: *const Graph) ?Shown {
    const node = g.parent_node orelse return null;
    const parent = node.owner_graph orelse return null;
    return .{ .parent = parent.workspace(), .id = wm.get_id_for_node(node) orelse return null };
}
