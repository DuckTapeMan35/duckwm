const std = @import("std");
const types = @import("types");
const wayland = @import("wayland");
const paint = @import("paint");
const pointer = @import("pointer.zig");
const windows = @import("windows.zig");
const outputs_ = @import("outputs.zig");
const sharing = @import("sharing.zig");
const keys = @import("keys.zig");
const previews = @import("previews.zig");
const workspaces = @import("workspaces.zig");
const layers = @import("layers.zig");
const seat = @import("seat.zig");
const effects = @import("effects.zig");
const outlines = @import("outlines.zig");

const xdg = wayland.client.xdg;
const wl = wayland.client.wl;
const wayluck = wayland.client.wayluck;

const State = @import("state.zig").State;

const manager_version = 1;

pub const Backend = struct {
    allocator: std.mem.Allocator,
    state: *State,
    pub const keeps_off_screen = true;

    // ---- lifecycle ----
    /// Connect, bind the manager, and wait for what wayluck has (outputs,
    /// windows) before core starts.
    pub fn init(allocator: std.mem.Allocator) !Backend {
        const display = wl.Display.connect(null) catch return error.CannotOpenDisplay;
        errdefer display.disconnect();
        const registry = try display.getRegistry();

        const s = try allocator.create(State);
        errdefer allocator.destroy(s);
        s.* = .{ .allocator = allocator, .display = display, .registry = registry };
        paint.init();

        registry.setListener(*State, registry_listener, s);
        if (display.roundtrip() != .SUCCESS) return error.RoundtripFailed;
        const manager = s.manager orelse return error.NotRunningUnderWayluck;
        manager.setListener(*State, manager_listener, s);
        while (!s.ready and !s.unavailable) {
            if (display.dispatch() != .SUCCESS) return error.RoundtripFailed;
        }
        if (s.unavailable) return error.AnotherWmRunning;

        const tx = try manager.transaction();
        tx.setListener(?*anyopaque, name_listener, null);
        manager.name(tx, "duckwm");
        tx.commit();

        return .{ .allocator = allocator, .state = s };
    }

    pub fn deinit(self: *Backend) void {
        const s = self.state;
        for (s.outputs.items) |o| {
            o.obj.destroy();
            s.allocator.destroy(o);
        }
        s.outputs.deinit(s.allocator);
        previews.destroy_all(s);
        var it = s.windows.valueIterator();
        while (it.next()) |w| {
            w.*.obj.destroy();
            s.allocator.destroy(w.*);
        }
        s.windows.deinit(s.allocator);
        s.fresh.deinit(s.allocator);
        s.scene.deinit(s.allocator);
        outlines.deinit(s);
        s.fonts.deinit(s.allocator);
        paint.deinit();
        sharing.deinit(s);
        workspaces.destroy_all(s);
        layers.destroy_all(s);
        keys.ungrab_all(s);
        s.bindings.deinit(s.allocator);
        pointer.ungrab_all(s);
        s.buttons.deinit(s.allocator);
        s.events.deinit(s.allocator);
        s.closing.deinit(s.allocator);
        seat.deinit(s);
        if (s.effects) |e| e.destroy();
        if (s.manager) |m| m.destroy();
        if (s.wm_base) |x| x.destroy();
        if (s.shm) |x| x.destroy();
        if (s.compositor) |x| x.destroy();
        s.display.disconnect();
        self.allocator.destroy(s);
    }

    pub fn start(self: *Backend) !void {
        _ = self; // everything happens in init
    }

    pub fn event_fd(self: *const Backend) i32 {
        return self.state.display.getFd();
    }

    pub fn next_event(self: *Backend) ?types.Event {
        const s = self.state;
        if (s.event_head == s.events.items.len) s.pump();
        if (s.event_head < s.events.items.len) {
            defer s.event_head += 1;
            return s.events.items[s.event_head];
        }
        s.events.clearRetainingCapacity();
        s.event_head = 0;
        return null;
    }

    pub fn flush_output(self: *const Backend) void {
        windows.commit(self.state);
        seat.commit(self.state);
        effects.commit(self.state);
        _ = self.state.display.flush();
    }

    pub fn sync(self: *const Backend) void {
        _ = self;
    }

    /// Nothing to ask wayluck for yet; it ends when it's closed.
    pub fn end_session(self: *Backend) void {
        _ = self;
    }

    pub fn poll_timeout(self: *const Backend) i32 {
        _ = self;
        return -1;
    }

    // ---- screen ----
    /// The first output's size (core asks before it reads outputs).
    pub fn screen_size(self: *const Backend) types.Size {
        const s = self.state;
        if (s.outputs.items.len == 0) return .{ .width = 1920, .height = 1080 };
        const r = s.outputs.items[0].rect;
        return .{ .width = r.width, .height = r.height };
    }

    pub fn reserved_insets(self: *const Backend) types.Insets {
        _ = self;
        return .{};
    }

    pub fn outputs(self: *Backend, buf: []types.OutputInfo) []types.OutputInfo {
        return outputs_.list(self.state, buf);
    }

    // ---- publishing ----
    /// wayluck works the work area out itself (from bars, and docks).
    pub fn publish_work_area(self: *const Backend, r: types.Rect) void {
        _ = self;
        _ = r;
    }

    pub fn publish_workspaces(self: *const Backend, list: []const types.PublishedWorkspace, current: u32) void {
        workspaces.publish(self.state, list, current);
    }

    /// wayluck lists windows itself.
    pub fn publish_window_list(self: *const Backend, hs: []const types.WindowHandle) void {
        _ = self;
        _ = hs;
    }

    pub fn publish_window_workspace(self: *const Backend, h: types.WindowHandle, i: u32) void {
        workspaces.publish_window(self.state, h, i);
    }

    /// Told with the window's place (fullscreen, in the transaction).
    pub fn publish_window_fullscreen(self: *const Backend, h: types.WindowHandle, on: bool) void {
        _ = self;
        _ = h;
        _ = on;
    }

    /// wayluck knows its borders' widths: it draws them.
    pub fn publish_frame_extents(self: *const Backend, bw: u32) void {
        _ = self;
        _ = bw;
    }

    // ---- windows ----
    pub fn window_info(self: *const Backend, h: types.WindowHandle) types.WindowInfo {
        const w = self.state.windows.get(h) orelse return .{};
        return w.info;
    }

    pub fn window_traits(self: *const Backend, h: types.WindowHandle) types.WindowTraits {
        const w = self.state.windows.get(h) orelse return .{};
        return windows.traits_of(w);
    }

    /// What its client asked for before core knew it.
    pub fn window_hints(self: *const Backend, h: types.WindowHandle) types.InitialHints {
        const w = self.state.windows.get(h) orelse return .{};
        return .{
            .fullscreen = w.wants_fullscreen,
            .output = w.fullscreen_on,
            .urgent = w.attention,
            .keep_above = w.hints.above,
            .fixed_size = windows.fixed_size(w),
            .fixed_aspect = w.hints.aspect,
        };
    }

    pub fn frame_window(self: *Backend, h: types.WindowHandle, opts: types.FrameOptions) !void {
        _ = self;
        _ = h;
        _ = opts;
    }

    pub fn unframe(self: *Backend, h: types.WindowHandle, keep: bool) void {
        _ = self;
        _ = h;
        _ = keep;
    }

    pub fn close_window(self: *Backend, h: types.WindowHandle) void {
        windows.close(self.state, h);
    }

    pub fn release_window(self: *Backend, h: types.WindowHandle) void {
        _ = self;
        _ = h;
    }

    pub fn switching(self: *Backend, id: u32, how: types.Switch) void {
        if (outputs_.find(self.state, id)) |o| o.switching = how;
    }

    pub fn apply_windows(self: *Backend, states: []const types.WindowState, fullscreen: ?types.WindowHandle) void {
        windows.apply(self.state, states, fullscreen);
    }

    pub fn apply_outlines(self: *Backend, list: []const types.Outline) void {
        outlines.set(self.state, list);
    }

    pub fn hide_window(self: *Backend, h: types.WindowHandle) void {
        windows.hide(self.state, h);
    }

    pub fn raise_window(self: *Backend, h: types.WindowHandle) void {
        windows.raise(self.state, h);
    }

    pub fn draw_borders(self: *Backend, h: types.WindowHandle, colors: types.BorderColors, width: u32, size: ?types.Size) void {
        _ = size;
        windows.border(self.state, h, colors, width);
    }

    pub fn set_input_focus(self: *Backend, h: ?types.WindowHandle, publish: bool) bool {
        _ = publish; // nothing to publish to yet
        return windows.focus(self.state, h);
    }

    // ---- WM-owned windows ----
    /// A toplevel of duckwm's own, placed as a window.
    pub fn create_preview_window(self: *Backend, opts: types.FrameOptions) !types.WindowHandle {
        _ = opts; // its border is wayluck's, from the scene
        return previews.create(self.state);
    }

    pub fn destroy_preview_window(self: *Backend, h: types.WindowHandle) void {
        previews.destroy(self.state, h);
    }

    pub fn draw_preview(self: *Backend, h: types.WindowHandle, size: types.Size, style: types.PreviewStyle, items: []const types.PreviewItem) void {
        previews.set_content(self.state, h, size, style, items);
    }

    pub fn show_error(self: *Backend, msg: []const u8) !void {
        _ = self;
        std.debug.print("duckwm error: {s}\n", .{msg});
    }

    pub fn hide_error(self: *Backend) bool {
        _ = self;
        return false;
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

    // ---- input: wayluck doesn't hand any to the window manager yet ----
    pub fn keysym_from_name(self: *const Backend, name: []const u8) ?types.Keysym {
        _ = self;
        return keys.keysym_from_name(name);
    }

    pub fn keysym_name(self: *const Backend, ks: types.Keysym, buf: []u8) ?[]const u8 {
        _ = self;
        return keys.keysym_name(ks, buf);
    }

    pub fn grab_key(self: *const Backend, k: types.KeyCombo) void {
        keys.grab(self.state, k);
    }

    pub fn ungrab_all_keys(self: *const Backend) void {
        keys.ungrab_all(self.state);
    }

    pub fn set_pointer_grabs(self: *Backend, grabs: []const types.PointerGrab) void {
        pointer.set_grabs(self.state, grabs);
    }

    pub fn set_click_to_focus(self: *Backend, enabled: bool) void {
        self.state.click_to_focus = enabled;
    }

    /// A drag starts: motion reaches core as pointer_motion until release.
    pub fn capture_pointer(self: *const Backend) void {
        pointer.capture(self.state);
    }

    pub fn release_pointer(self: *const Backend) void {
        pointer.release(self.state);
    }

    pub fn pointer_position(self: *const Backend) types.Point {
        return self.state.pointer_pos;
    }

    pub fn warp_pointer(self: *const Backend, p: types.Point) void {
        const s = self.state;
        s.pointer_pos = p;
        s.seat_changes.warp = p;
    }

    pub fn set_cursor_theme(self: *const Backend, theme: []const u8, size: u32) void {
        _ = self;
        _ = theme;
        _ = size;
    }

    pub fn set_keymap(self: *Backend, km: types.Keymap) bool {
        return keys.set_keymap(self.state, km);
    }

    pub fn set_layout_index(self: *Backend, index: u32) void {
        keys.set_layout(self.state, index);
    }

    /// The picker's workspaces (sharing.zig).
    pub fn offer_workspaces(self: *Backend, offers: []const types.WorkspaceOffer) void {
        sharing.offer(self.state, offers);
    }

    pub fn set_curve(self: *Backend, a: types.Curve) void {
        windows.set_curve(self.state, a);
    }

    pub fn set_spring(self: *Backend, spring: types.Spring) void {
        windows.set_spring(self.state, spring);
    }

    pub fn set_blur(self: *Backend, passes: u32, offset: f32) void {
        windows.set_blur(self.state, passes, offset);
    }

    pub fn layer_namespace(self: *const Backend, h: types.LayerHandle) ?[]const u8 {
        return layers.namespace(self.state, h);
    }

    pub fn set_layer_look(self: *Backend, h: types.LayerHandle, change: types.LayerChange) void {
        layers.set_look(self.state, h, change);
    }
};

/// wayluck checks duckwm is alive, as it does any client with toplevels.
fn wm_base_listener(wm_base: *xdg.WmBase, event: xdg.WmBase.Event, _: ?*anyopaque) void {
    switch (event) {
        .ping => |e| wm_base.pong(e.serial),
    }
}

/// Bind the manager when the registry announces it.
fn registry_listener(registry: *wl.Registry, event: wl.Registry.Event, s: *State) void {
    switch (event) {
        .global => |g| {
            if (std.mem.orderZ(u8, g.interface, wayluck.WmManagerV1.interface.name) == .eq) {
                s.manager = registry.bind(g.name, wayluck.WmManagerV1, @min(g.version, manager_version)) catch null;
            } else if (std.mem.orderZ(u8, g.interface, wl.Compositor.interface.name) == .eq) {
                s.compositor = registry.bind(g.name, wl.Compositor, @min(g.version, 4)) catch null;
            } else if (std.mem.orderZ(u8, g.interface, wl.Shm.interface.name) == .eq) {
                s.shm = registry.bind(g.name, wl.Shm, 1) catch null;
            } else if (std.mem.orderZ(u8, g.interface, xdg.WmBase.interface.name) == .eq) {
                s.wm_base = registry.bind(g.name, xdg.WmBase, 1) catch null;
                if (s.wm_base) |x| x.setListener(?*anyopaque, wm_base_listener, null);
            }
        },
        .global_remove => {},
    }
}

fn manager_listener(_: *wayluck.WmManagerV1, event: wayluck.WmManagerV1.Event, s: *State) void {
    switch (event) {
        .unavailable => s.unavailable = true,
        .output => |e| outputs_.add(s, e.id),
        .window => |e| windows.add(s, e.window, e.id),
        .ready => s.ready = true,
        .seat => |e| {
            s.seat = e.id;
            e.id.setListener(*State, seat_listener, s);
        },
        .effects => |e| s.effects = e.id,
        .picker_opened => s.push(.picker_opened),
        .picker_closed => s.push(.picker_closed),
        .share_workspace => |e| if (e.scene) |scene| sharing.share(s, e.output, scene) else e.output.destroy(),
        .layer => |e| layers.add(s, e.layer),
    }
}

fn seat_listener(_: *wayluck.WmSeatV1, event: wayluck.WmSeatV1.Event, s: *State) void {
    switch (event) {
        .pointer_position => |e| pointer.moved(s, .{ .x = e.x, .y = e.y }),
    }
}

fn name_listener(tx: *wayluck.WmTransactionV1, _: wayluck.WmTransactionV1.Event, _: ?*anyopaque) void {
    tx.destroy();
}
