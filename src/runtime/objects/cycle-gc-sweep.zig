// Intrusive Bacon-Rajan local cycle collector with CallableObj trial refcounts.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const CycleGc = _zls.CycleGc;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const CycleGcSweep = struct {
    const BLACK = CycleGc.BLACK;
    const GRAY = CycleGc.GRAY;
    const WHITE = CycleGc.WHITE;
    const PURPLE = CycleGc.PURPLE;
    const color = CycleGc.color;
    const setColor = CycleGc.setColor;
    const inPurple = CycleGc.inPurple;
    const setInPurple = CycleGc.setInPurple;
    const markGrayRoot = CycleGc.markGrayRoot;
    const scan = CycleGc.scan;
    const scanBlack = CycleGc.scanBlack;
    const clearMeta = CycleGc.clearMeta;
    const collectWhite = CycleGc.collectWhite;

    inline fn dropOpt(comptime T: type, slot: *?T) void {
        if (slot.*) |x| {
            slot.* = null;
            x.drop();
        }
    }

    inline fn dropSlot(slot: *V) void {
        const old = slot.*;
        slot.* = .undef;
        old.drop();
    }

    fn breakEdges(self: *Collection) void {
        dropOpt(*Collection, &self.props);

        switch (self.kind) {
            .array => {
                if (self.data.array_extra) |ex| {
                    dropOpt(V, &ex.match_groups);
                    dropOpt(V, &ex.template_raw);
                }
                for (self.items) |*slot| dropSlot(slot);
            },
            .object => {
                if (self.isDense()) {
                    for (self.items) |*slot| dropSlot(slot);
                } else {
                    var i: usize = 1;
                    while (i < self.items.len) : (i += 2) dropSlot(&self.items[i]);
                }
            },
            .map, .set => if (self.data.table) |tbl| {
                for (tbl.entries.items) |*row| if (row.active) {
                    row.active = false;
                    dropSlot(&row.key);
                    dropSlot(&row.value);
                };
            },
            .proxy => if (comptime feat.proxy) {
                if (self.data.proxy) |p| p.revoke();
            },
            .iterator => if (self.data.iter) |st| {
                if (st.target) |t| {
                    st.target = null;
                    st.done = true;
                    t.drop();
                }
            },
            .promise => if (comptime feat.async_rt) {
                if (self.data.promise) |ps| {
                    dropSlot(&ps.value);
                    for (ps.reactions.items) |*r| {
                        dropOpt(V, &r.on_fulfilled);
                        dropOpt(V, &r.on_rejected);
                        dropOpt(*Collection, &r.child);
                        dropOpt(*Collection, &r.async_frame);
                    }
                }
            },
            .async_frame => if (comptime feat.async_rt) {
                if (self.data.async_frame) |af| {
                    for (af.slots) |*slot| dropSlot(slot);
                    for (af.env) |*slot| dropSlot(slot);
                    dropSlot(&af.receiver);
                    dropSlot(&af.resume_val);
                    dropSlot(&af.yield_val);
                    dropOpt(*Collection, &af.out);
                    for (af.gen_queue.items) |*req| dropSlot(&req.arg);
                }
            },
            .http_request => if (comptime feat.http_web) {
                if (self.data.http_request) |r| dropOpt(*Collection, &r.signal_col);
            },
            .abort_signal => if (comptime feat.events) {
                if (self.data.abort_signal) |sig| {
                    dropSlot(&sig.reason);
                    for (sig.listeners.items) |*item| dropSlot(&item.listener);
                    for (sig.dependents.items) |dep| dep.drop();
                    sig.dependents.clearRetainingCapacity();
                }
            },
            .event_emitter => if (comptime feat.events) {
                if (self.data.event_emitter) |ee| {
                    for (ee.listeners.items) |*item| dropSlot(&item.fn_val);
                }
            },
            .event_target => if (comptime feat.events) {
                if (self.data.event_target) |et| {
                    for (et.entries.items) |*item| dropSlot(&item.listener);
                }
            },
            .web_event => if (comptime feat.events) {
                if (self.data.web_event) |ev| {
                    dropSlot(&ev.detail);
                    if (!ev.target_borrowed) dropSlot(&ev.target);
                    if (!ev.current_borrowed) dropSlot(&ev.current_target);
                }
            },

            else => {},
        }
    }

    pub fn collectCycles() void {
        if (CycleGc.collecting) return;

        const n_static = CycleGc.purple_len;
        const n_dyn = CycleGc.purple_dyn.items.len;
        if (n_static == 0 and n_dyn == 0) return;

        CycleGc.collecting = true;
        defer CycleGc.collecting = false;

        var roots: std.ArrayListUnmanaged(*Collection) = .empty;
        defer roots.deinit(allocator);

        roots.ensureTotalCapacity(allocator, n_static + n_dyn) catch @panic("out of memory");
        for (CycleGc.purple_buf[0..n_static]) |c| roots.appendAssumeCapacity(c);
        for (CycleGc.purple_dyn.items) |c| roots.appendAssumeCapacity(c);
        CycleGc.purple_len = 0;
        CycleGc.purple_dyn.clearRetainingCapacity();

        CycleGc.trial_rc.clearRetainingCapacity();
        CycleGc.call_touched.clearRetainingCapacity();
        CycleGc.white_buf.clearRetainingCapacity();

        var gray_roots: std.ArrayListUnmanaged(*Collection) = .empty;
        defer gray_roots.deinit(allocator);

        for (roots.items) |c| {
            if (inPurple(c) and color(c) == PURPLE and c.refs > 0) {
                markGrayRoot(c);
                gray_roots.append(allocator, c) catch @panic("out of memory");
            } else {
                setInPurple(c, false);
            }
        }

        for (gray_roots.items) |c| scan(c);

        var g_it = CycleGc.trial_rc.keyIterator();
        while (g_it.next()) |kp| {
            const c = kp.*;
            if (color(c) == GRAY) scanBlack(c);
        }

        for (roots.items) |c| setInPurple(c, false);
        for (gray_roots.items) |c| {
            if (color(c) == WHITE) collectWhite(c);
        }

        for (CycleGc.call_touched.items) |o| o.pad = 0;
        CycleGc.call_touched.clearRetainingCapacity();
        CycleGc.trial_rc.clearRetainingCapacity();

        for (CycleGc.white_buf.items) |w| {
            w.refs += 1;
            setColor(w, WHITE);
        }
        for (CycleGc.white_buf.items) |w| breakEdges(w);
        const scanned_roots = roots.items.len;
        const freed_roots = CycleGc.white_buf.items.len;
        for (CycleGc.white_buf.items) |w| {
            clearMeta(w);
            w.drop();
        }
        CycleGc.white_buf.clearRetainingCapacity();

        var next_threshold = CycleGc.threshold;
        if (freed_roots * 10 < scanned_roots) {
            next_threshold = @min(CycleGc.max_threshold, next_threshold * 2);
        } else if (freed_roots * 2 >= scanned_roots) {
            next_threshold = @max(CycleGc.min_threshold, next_threshold / 2);
        }
        if (Collection.created > Collection.destroyed) {
            const live_floor = @max(
                CycleGc.min_threshold,
                (Collection.created - Collection.destroyed) / 4,
            );
            next_threshold = @max(next_threshold, live_floor);
        }
        CycleGc.threshold = @min(next_threshold, CycleGc.max_threshold);
    }

    pub fn drainAll() void {
        var pass: usize = 0;
        while ((CycleGc.purple_len > 0 or CycleGc.purple_dyn.items.len > 0) and pass < 32) : (pass += 1) {
            collectCycles();
        }
    }

    pub fn cleanup() void {
        CycleGc.purple_dyn.deinit(allocator);
        CycleGc.purple_dyn = .empty;
        CycleGc.trial_rc.deinit(allocator);
        CycleGc.trial_rc = .empty;
        CycleGc.call_touched.deinit(allocator);
        CycleGc.call_touched = .empty;
        CycleGc.white_buf.deinit(allocator);
        CycleGc.white_buf = .empty;
        CycleGc.purple_len = 0;
        CycleGc.threshold = CycleGc.min_threshold;
        CycleGc.collecting = false;
    }
};
