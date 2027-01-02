const types = @import("types");
const graph = @import("graph");
const core = @import("core.zig");
const output = @import("output.zig");
const preview = @import("preview.zig");
const scene = @import("scene.zig");

const WM = core.WM;
const Graph = graph.Graph;
const Node = graph.Node;

pub const Shown = struct { graph: *const Graph, parent: *const Graph, id: u32 };

pub fn show(wm: *WM, o: *output.Output, g: *const Graph) ?types.Switch {
    const before = o.shown;
    o.shown = place_of(wm, g);
    const old = before orelse return null;
    const new = o.shown orelse return null;
    if (old.id == new.id or wm.workspace_slide == .none) return null;
    if (old.parent == new.parent) {
        const later = new.id > old.id;
        return .{ .slide = switch (wm.workspace_slide) {
            .none => unreachable,
            .horizontal => if (later) .right else .left,
            .vertical => if (later) .bottom else .top,
        } };
    }
    if (child_holding(old.graph, g.parent_node.?)) |node| return zoom(wm, node, true);
    const left = wm.get_node_by_id(old.id) orelse return null;
    if (child_holding(g, left)) |node| return zoom(wm, node, false);
    return null;
}

fn place_of(wm: *WM, g: *const Graph) ?Shown {
    const node = g.parent_node orelse return null;
    const parent = node.owner_graph orelse return null;
    return .{
        .graph = g,
        .parent = parent.workspace(),
        .id = wm.get_id_for_node(node) orelse return null,
    };
}

fn child_holding(outer: *const Graph, node: *Node) ?*Node {
    var n = node;
    while (true) {
        const parent = (n.owner_graph orelse return null).workspace();
        if (parent == outer) return n;
        n = parent.parent_node orelse return null;
    }
}

fn zoom(wm: *WM, node: *Node, in: bool) ?types.Switch {
    const sub = node.content.workspace;
    const canvas = preview.bounds(sub) orelse output.work_area_of(wm, sub);
    return .{ .zoom = .{
        .in = in,
        .preview = node.preview_window orelse return null,
        .small = preview.place_of(canvas, node.width, node.height) orelse return null,
        .full = scene.on_screen(wm, sub, canvas),
    } };
}
