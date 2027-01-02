const std = @import("std");
const types = @import("types");

/// One client window the test made up.
pub const Window = struct {
    info: types.WindowInfo = .{},
    traits: types.WindowTraits = .{},
    hints: types.InitialHints = .{},
    framed: bool = false,
    closed: bool = false,
};

/// A layer surface a test made, and what was set of it.
pub const Layer = struct {
    namespace: []const u8,
    corners: u32 = 0,
    shadow: ?types.Shadow = null,
    blur: types.Blur = .client,
};

pub const Backend = struct {
    allocator: std.mem.Allocator,
    screen: types.Size = .{ .width = 1920, .height = 1080 },

    /// Events for core, oldest first.
    events: std.ArrayListUnmanaged(types.Event) = .empty,
    event_head: usize = 0,

    windows: std.AutoHashMapUnmanaged(types.WindowHandle, Window) = .empty,
    /// Previews get handles far from the ones tests pick for windows.
    next_preview: types.WindowHandle = 1 << 32,

    // What core asked for most recently.
    scene: std.ArrayListUnmanaged(types.WindowState) = .empty,
    fullscreen: ?types.WindowHandle = null,
    outlines: std.ArrayListUnmanaged(types.Outline) = .empty,
    focused: ?types.WindowHandle = null,
    spring: ?types.Spring = null,
    switched: ?types.Switch = null,
    error_shown: bool = false,

    /// How many workspaces core published, and which is current.
    published: struct { count: u32, current: u32 } = .{ .count = 0, .current = 0 },
    published_on: std.ArrayListUnmanaged(types.PublishedWorkspace) = .empty,
    /// The workspace core published each window is on.
    window_workspaces: std.AutoHashMapUnmanaged(types.WindowHandle, u32) = .empty,

    /// Layer surfaces a test made (add_layer), and what was set of them.
    layers: std.AutoHashMapUnmanaged(types.LayerHandle, Layer) = .empty,

    /// The one output's connector name (tests rename it).
    output_name: []const u8 = "FAKE-1",

    /// Monitors a test plugged in, right of the first, in order.
    more: std.ArrayListUnmanaged(types.OutputInfo) = .empty,
    /// The first monitor is unplugged.
    first_gone: bool = false,

    pub const keeps_off_screen = true;

    // ---- what tests use ----
    /// Queue an event for core's next next_event.
    pub fn push(self: *Backend, ev: types.Event) void {
        self.events.append(self.allocator, ev) catch @panic("OOM");
    }

    /// A new client window: remembered, and its map request queued.
    pub fn map(self: *Backend, h: types.WindowHandle, w: Window) void {
        self.windows.put(self.allocator, h, w) catch @panic("OOM");
        self.push(.{ .map_request = .{
            .window = h,
            .size = .{ .width = 640, .height = 480 },
            .traits = w.traits,
        } });
    }

    /// The keysym keysym_from_name gives name: made up, but always the same.
    pub fn keysym(name: []const u8) types.Keysym {
        return @truncate(std.hash.Wyhash.hash(0, name));
    }

    /// The window's frame in the last scene, if it's in it.
    pub fn frame_of(self: *const Backend, h: types.WindowHandle) ?types.Rect {
        for (self.scene.items) |st| {
            if (st.handle == h) return st.frame;
        }
        return null;
    }

    // ---- lifecycle ----
    pub fn init(allocator: std.mem.Allocator) !Backend {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Backend) void {
        self.events.deinit(self.allocator);
        self.windows.deinit(self.allocator);
        self.scene.deinit(self.allocator);
        self.outlines.deinit(self.allocator);
        self.window_workspaces.deinit(self.allocator);
        self.layers.deinit(self.allocator);
        self.more.deinit(self.allocator);
        self.published_on.deinit(self.allocator);
    }

    /// A monitor plugged in, as output id, width by height: right of the others.
    pub fn plug(self: *Backend, id: u32, width: u32, height: u32) void {
        const r: types.Rect = .{ .x = 0, .y = 0, .width = width, .height = height };
        const info: types.OutputInfo = .{ .id = id, .rect = r, .usable = r, .name = .init("FAKE-MORE") };
        self.more.append(self.allocator, info) catch @panic("OOM");
        self.push(.reserved_area_changed);
    }

    /// Output id unplugged: those right of it close up, as wayluck lays them out.
    pub fn unplug(self: *Backend, id: u32) void {
        if (id == 1) self.first_gone = true;
        for (self.more.items, 0..) |o, i| if (o.id == id) {
            _ = self.more.orderedRemove(i);
            break;
        };
        self.push(.reserved_area_changed);
    }

    /// A layer surface called namespace showed up (as handle): core hears.
    pub fn add_layer(self: *Backend, handle: types.LayerHandle, namespace: []const u8) void {
        self.layers.put(self.allocator, handle, .{ .namespace = namespace }) catch @panic("OOM");
        self.push(.{ .layer_added = handle });
    }

    pub fn start(self: *Backend) !void {
        _ = self;
    }

    /// Never polled: tests drive the loop themselves.
    pub fn event_fd(self: *const Backend) i32 {
        _ = self;
        return -1;
    }

    pub fn next_event(self: *Backend) ?types.Event {
        if (self.event_head == self.events.items.len) {
            self.events.clearRetainingCapacity();
            self.event_head = 0;
            return null;
        }
        defer self.event_head += 1;
        return self.events.items[self.event_head];
    }

    pub fn flush_output(self: *const Backend) void {
        _ = self;
    }

    pub fn sync(self: *const Backend) void {
        _ = self;
    }

    pub fn end_session(self: *Backend) void {
        _ = self;
    }

    pub fn poll_timeout(self: *const Backend) i32 {
        _ = self;
        return -1;
    }

    // ---- screen ----
    pub fn screen_size(self: *const Backend) types.Size {
        return self.screen;
    }

    pub fn reserved_insets(self: *const Backend) types.Insets {
        _ = self;
        return .{};
    }

    /// The first monitor, the whole screen, unless it's unplugged; then those plugged in, left to right, tops lined up.
    pub fn outputs(self: *Backend, buf: []types.OutputInfo) []types.OutputInfo {
        var n: usize = 0;
        var x: i32 = 0;
        if (!self.first_gone) {
            const r: types.Rect = .{ .x = 0, .y = 0, .width = self.screen.width, .height = self.screen.height };
            buf[0] = .{ .id = 1, .rect = r, .usable = r, .name = .init(self.output_name) };
            n = 1;
            x = @intCast(self.screen.width);
        }
        for (self.more.items) |o| {
            if (n == buf.len) break;
            buf[n] = o;
            buf[n].rect.x = x;
            buf[n].usable.x = x;
            x += @intCast(o.rect.width);
            n += 1;
        }
        return buf[0..n];
    }

    // ---- publishing ----
    pub fn publish_work_area(self: *const Backend, r: types.Rect) void {
        _ = self;
        _ = r;
    }

    pub fn publish_workspaces(self: *Backend, list: []const types.PublishedWorkspace, current: u32) void {
        self.published = .{ .count = @intCast(list.len), .current = current };
        self.published_on.clearRetainingCapacity();
        self.published_on.appendSlice(self.allocator, list) catch @panic("OOM");
    }

    pub fn publish_window_list(self: *const Backend, hs: []const types.WindowHandle) void {
        _ = self;
        _ = hs;
    }

    pub fn publish_window_workspace(self: *Backend, h: types.WindowHandle, i: u32) void {
        self.window_workspaces.put(self.allocator, h, i) catch @panic("OOM");
    }

    pub fn publish_window_fullscreen(self: *const Backend, h: types.WindowHandle, on: bool) void {
        _ = self;
        _ = h;
        _ = on;
    }

    pub fn publish_frame_extents(self: *const Backend, bw: u32) void {
        _ = self;
        _ = bw;
    }

    // ---- windows ----
    pub fn window_info(self: *const Backend, h: types.WindowHandle) types.WindowInfo {
        return if (self.windows.get(h)) |w| w.info else .{};
    }

    pub fn window_traits(self: *const Backend, h: types.WindowHandle) types.WindowTraits {
        return if (self.windows.get(h)) |w| w.traits else .{};
    }

    pub fn window_hints(self: *const Backend, h: types.WindowHandle) types.InitialHints {
        return if (self.windows.get(h)) |w| w.hints else .{};
    }

    pub fn frame_window(self: *Backend, h: types.WindowHandle, opts: types.FrameOptions) !void {
        _ = opts;
        if (self.windows.getPtr(h)) |w| w.framed = true;
    }

    pub fn unframe(self: *Backend, h: types.WindowHandle, keep: bool) void {
        _ = keep;
        if (self.windows.getPtr(h)) |w| w.framed = false;
    }

    /// Recorded; the test decides whether the client goes (push window_gone).
    pub fn close_window(self: *Backend, h: types.WindowHandle) void {
        if (self.windows.getPtr(h)) |w| w.closed = true;
    }

    pub fn release_window(self: *Backend, h: types.WindowHandle) void {
        _ = self.windows.remove(h);
    }

    pub fn switching(self: *Backend, id: u32, how: types.Switch) void {
        _ = id;
        self.switched = how;
    }

    pub fn apply_windows(self: *Backend, states: []const types.WindowState, fullscreen: ?types.WindowHandle) void {
        self.scene.clearRetainingCapacity();
        self.scene.appendSlice(self.allocator, states) catch @panic("OOM");
        self.fullscreen = fullscreen;
    }

    pub fn apply_outlines(self: *Backend, list: []const types.Outline) void {
        self.outlines.clearRetainingCapacity();
        self.outlines.appendSlice(self.allocator, list) catch @panic("OOM");
    }

    pub fn hide_window(self: *Backend, h: types.WindowHandle) void {
        for (self.scene.items, 0..) |st, i| {
            if (st.handle == h) {
                _ = self.scene.orderedRemove(i);
                return;
            }
        }
    }

    pub fn raise_window(self: *Backend, h: types.WindowHandle) void {
        _ = self;
        _ = h;
    }

    pub fn draw_borders(self: *Backend, h: types.WindowHandle, colors: types.BorderColors, width: u32, size: ?types.Size) void {
        _ = self;
        _ = h;
        _ = colors;
        _ = width;
        _ = size;
    }

    pub fn set_input_focus(self: *Backend, h: ?types.WindowHandle, publish: bool) bool {
        _ = publish;
        self.focused = h;
        return true;
    }

    // ---- WM-owned windows ----
    pub fn create_preview_window(self: *Backend, opts: types.FrameOptions) !types.WindowHandle {
        _ = opts;
        defer self.next_preview += 1;
        return self.next_preview;
    }

    pub fn destroy_preview_window(self: *Backend, h: types.WindowHandle) void {
        _ = self;
        _ = h;
    }

    pub fn draw_preview(self: *Backend, h: types.WindowHandle, size: types.Size, style: types.PreviewStyle, items: []const types.PreviewItem) void {
        _ = self;
        _ = h;
        _ = size;
        _ = style;
        _ = items;
    }

    pub fn show_error(self: *Backend, msg: []const u8) !void {
        std.debug.print("duckwm error: {s}\n", .{msg});
        self.error_shown = true;
    }

    pub fn hide_error(self: *Backend) bool {
        defer self.error_shown = false;
        return self.error_shown;
    }

    pub fn show_prompt(self: *Backend, label: []const u8, text: []const u8, cursor: usize, block: bool) !void {
        _ = self;
        _ = label;
        _ = text;
        _ = cursor;
        _ = block;
    }

    pub fn show_message(self: *Backend, text: []const u8, timeout_ms: u32) !void {
        _ = self;
        _ = text;
        _ = timeout_ms;
    }

    pub fn hide_prompt(self: *Backend) void {
        _ = self;
    }

    // ---- input: nothing to grab ----

    /// Any name is a key: tests press keys by the names the config binds.
    pub fn keysym_from_name(self: *const Backend, name: []const u8) ?types.Keysym {
        _ = self;
        return keysym(name);
    }

    /// Hashed keysyms can't be turned back into names.
    pub fn keysym_name(self: *const Backend, ks: types.Keysym, buf: []u8) ?[]const u8 {
        _ = self;
        _ = ks;
        _ = buf;
        return null;
    }

    pub fn grab_key(self: *const Backend, k: types.KeyCombo) void {
        _ = self;
        _ = k;
    }

    pub fn ungrab_all_keys(self: *const Backend) void {
        _ = self;
    }

    pub fn set_pointer_grabs(self: *Backend, grabs: []const types.PointerGrab) void {
        _ = self;
        _ = grabs;
    }

    pub fn set_click_to_focus(self: *Backend, enabled: bool) void {
        _ = self;
        _ = enabled;
    }

    pub fn capture_pointer(self: *const Backend) void {
        _ = self;
    }

    pub fn release_pointer(self: *const Backend) void {
        _ = self;
    }

    pub fn pointer_position(self: *const Backend) types.Point {
        _ = self;
        return .{ .x = 0, .y = 0 };
    }

    pub fn warp_pointer(self: *const Backend, p: types.Point) void {
        _ = self;
        _ = p;
    }

    pub fn set_cursor_theme(self: *const Backend, theme: []const u8, size: u32) void {
        _ = self;
        _ = theme;
        _ = size;
    }

    pub fn set_keymap(self: *Backend, km: types.Keymap) bool {
        _ = self;
        _ = km;
        return true;
    }

    pub fn set_layout_index(self: *Backend, index: u32) void {
        _ = self;
        _ = index;
    }

    pub fn offer_workspaces(self: *Backend, offers: []const types.WorkspaceOffer) void {
        _ = self;
        _ = offers;
    }

    pub fn set_curve(self: *Backend, a: types.Curve) void {
        _ = self;
        _ = a;
    }

    pub fn set_spring(self: *Backend, spring: types.Spring) void {
        self.spring = spring;
    }

    pub fn set_blur(self: *Backend, passes: u32, offset: f32) void {
        _ = self;
        _ = passes;
        _ = offset;
    }

    pub fn layer_namespace(self: *const Backend, h: types.LayerHandle) ?[]const u8 {
        const layer = self.layers.get(h) orelse return null;
        return layer.namespace;
    }

    pub fn set_layer_look(self: *Backend, h: types.LayerHandle, change: types.LayerChange) void {
        const layer = self.layers.getPtr(h) orelse return;
        switch (change) {
            .corners => |r| layer.corners = r,
            .shadow => |s| layer.shadow = s,
            .blur => |b| layer.blur = b,
        }
    }
};
