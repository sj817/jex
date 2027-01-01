// Promise state, reaction types, and FIFO microtask queue.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AsyncCtxSnapshot = _zls.AsyncCtxSnapshot;
const AsyncFrame = _zls.AsyncFrame;
const AsyncLocalRuntime = _zls.AsyncLocalRuntime;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const PromiseBuiltin = _zls.PromiseBuiltin;
const ResolverPool = _zls.ResolverPool;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
var process_exiting: bool = false;
// @jex-zls:end
pub const PromiseStatus = enum { pending, fulfilled, rejected };

pub const Reaction = struct {
    on_fulfilled: ?V = null,
    on_rejected: ?V = null,
    child: ?*Collection = null,
    async_frame: ?*Collection = null,
    als_ctx: ?*AsyncCtxSnapshot = null,

    fn deinit(self: Reaction) void {
        if (self.on_fulfilled) |f| f.drop();
        if (self.on_rejected) |f| f.drop();
        if (self.child) |c| c.drop();
        if (self.async_frame) |af| af.drop();
        if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(self.als_ctx);
    }
};

pub const PromiseState = struct {
    const max_pool: usize = 256;
    var free_head: ?*PromiseState = null;
    var free_len: usize = 0;
    next_free: ?*PromiseState = null,
    status: PromiseStatus = .pending,
    value: V = .undef,
    handled: bool = false,
    resolver_slot: u32 = ResolverPool.no_slot,
    reactions: std.ArrayList(Reaction) = .empty,

    fn alloc() *PromiseState {
        if (free_head) |ps| {
            free_head = ps.next_free;
            free_len -= 1;
            ps.next_free = null;
            return ps;
        }

        const ps = allocator.create(PromiseState) catch @panic("out of memory");
        ps.* = .{};
        return ps;
    }

    fn deinit(self: *PromiseState) void {
        self.value.replace(.undef);
        for (self.reactions.items) |r| r.deinit();
        if (!Microtasks.pool_closed and free_len < max_pool) {
            if (self.reactions.capacity > 8) {
                self.reactions.deinit(allocator);
                self.reactions = .empty;
            } else self.reactions.clearRetainingCapacity();
            self.* = .{ .next_free = free_head, .reactions = self.reactions };
            free_head = self;
            free_len += 1;
            return;
        }

        self.reactions.deinit(allocator);
        allocator.destroy(self);
    }

    fn drainPool() void {
        while (free_head) |ps| {
            free_head = ps.next_free;
            ps.reactions.deinit(allocator);
            allocator.destroy(ps);
        }

        free_len = 0;
    }
};

pub const Microtasks = struct {
    const Job = union(enum) {
        callback: V,
        reaction: struct { reaction: Reaction, value: V, is_reject: bool },
        adopt: struct { source: *Collection, target: *Collection },

        fn drop(self: Job) void {
            switch (self) {
                .callback => |cb| cb.drop(),
                .reaction => |rj| {
                    rj.reaction.deinit();
                    rj.value.drop();
                },
                .adopt => |ad| {
                    ad.source.drop();
                    ad.target.drop();
                },
            }
        }
    };

    const QueuedJob = struct {
        job: Job,
        als_ctx: ?*AsyncCtxSnapshot = null,

        fn drop(self: QueuedJob) void {
            self.job.drop();
            if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(self.als_ctx);
        }
    };

    const Kfifo = struct {
        buf: []QueuedJob = &.{},
        head: usize = 0,
        tail: usize = 0,

        fn grow(q: *Kfifo) void {
            const cap = q.buf.len;
            const new_cap = if (cap == 0) 64 else cap << 1;
            const nb = allocator.alloc(QueuedJob, new_cap) catch @panic("out of memory");
            if (cap > 0) {
                const n = q.tail -% q.head;
                const st = q.head & (cap - 1);
                const f = @min(n, cap - st);
                @memcpy(nb[0..f], q.buf[st .. st + f]);
                if (n > f) @memcpy(nb[f..n], q.buf[0 .. n - f]);
                allocator.free(q.buf);
                q.* = .{ .buf = nb, .head = 0, .tail = n };
                return;
            }

            q.buf = nb;
        }

        inline fn push(q: *Kfifo, item: QueuedJob) void {
            if (q.buf.len == 0 or (q.tail -% q.head) == q.buf.len) q.grow();
            q.buf[q.tail & (q.buf.len - 1)] = item;
            q.tail +%= 1;
        }

        inline fn pop(q: *Kfifo) ?QueuedJob {
            if (q.head == q.tail) return null;
            const item = q.buf[q.head & (q.buf.len - 1)];
            q.head +%= 1;
            if (q.head == q.tail) q.* = .{ .buf = q.buf };
            return item;
        }

        fn deinit(q: *Kfifo) void {
            while (q.pop()) |item| item.drop();
            if (q.buf.len > 0) allocator.free(q.buf);
            q.* = .{};
        }
    };
    var queue: Kfifo = .{};
    var next_ticks: Kfifo = .{};
    var unhandled: std.ArrayList(*Collection) = .empty;
    var suspended: std.ArrayList(*AsyncFrame) = .empty;
    var pool_closed: bool = false;

    fn registerSuspended(af: *AsyncFrame) void {
        if (af.is_suspended) return;
        af.is_suspended = true;
        suspended.append(allocator, af) catch @panic("out of memory");
    }

    fn unregisterSuspended(af: *AsyncFrame) void {
        if (!af.is_suspended) return;
        af.is_suspended = false;
        for (suspended.items, 0..) |item, i| if (item == af) {
            _ = suspended.swapRemove(i);
            return;
        };
    }

    fn enqueue(job: Job) void {
        const als_ctx = if (comptime feat.als_diag) blk: {
            if (job == .callback) break :blk AsyncLocalRuntime.capture();
            break :blk null;
        } else null;
        queue.push(.{ .job = job, .als_ctx = als_ctx });
    }

    fn enqueueNextTick(cb: V) void {
        const ctx = if (comptime feat.als_diag)
            AsyncLocalRuntime.capture()
        else
            null;
        next_ticks.push(.{ .job = .{ .callback = cb }, .als_ctx = ctx });
    }

    fn trackUnhandled(p: *Collection) void {
        if (!p.data.promise.?.handled) {
            unhandled.append(allocator, p.read().asCol()) catch @panic("out of memory");
        }
    }

    fn markHandled(p: *Collection) void {
        const ps = p.data.promise.?;
        if (ps.handled) return;
        ps.handled = true;
        for (unhandled.items, 0..) |item, i| if (item.id == p.id) {
            unhandled.orderedRemove(i).drop();
            return;
        };
    }

    fn runReaction(r: Reaction, value: V, is_reject: bool) void {
        const prev_ctx = if (comptime feat.als_diag)
            AsyncLocalRuntime.enter(r.als_ctx)
        else
            null;
        defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
        defer if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(r.als_ctx);
        if (r.async_frame) |af_col| {
            defer af_col.drop();
            const af = af_col.data.async_frame.?;
            unregisterSuspended(af);
            af.resume_val.replace(value);
            af.resume_throw = is_reject;
            af.step_fn(af_col);
            return;
        }

        const child = r.child;
        const handler = if (is_reject) r.on_rejected else r.on_fulfilled;
        const unused = if (is_reject) r.on_fulfilled else r.on_rejected;
        if (unused) |f| f.drop();
        const out = if (handler) |fn_v| blk: {
            defer fn_v.drop();
            const res = fn_v.asCall().call(&.{value});
            if (process_exiting) {
                res.drop();
                return if (child) |c| c.drop();
            }

            if (pending == null) break :blk .{ res, false };
            res.drop();
            break :blk .{ Flow.caught(), true };
        } else .{ value, is_reject };
        const col = child orelse return out[0].drop();
        defer col.drop();
        if (out[1]) {
            PromiseBuiltin.rejectPromise(col, out[0]);
        } else {
            PromiseBuiltin.resolvePromise(col, out[0]);
        }
    }

    fn hasPending() bool {
        return next_ticks.head != next_ticks.tail or queue.head != queue.tail;
    }

    fn runCallback(entry_q: QueuedJob) void {
        defer entry_q.drop();
        const prev_ctx = if (comptime feat.als_diag)
            AsyncLocalRuntime.enter(entry_q.als_ctx)
        else
            null;
        defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
        entry_q.job.callback.asCall().call(&.{}).drop();
    }

    fn drainNextTicks() void {
        while (!process_exiting and pending == null) runCallback(next_ticks.pop() orelse break);
    }

    fn drainTick() void {
        while (!process_exiting and hasPending()) {
            drainNextTicks();
            if (process_exiting or pending != null) break;
            const entry_q = queue.pop() orelse break;
            switch (entry_q.job) {
                .callback => {
                    runCallback(entry_q);
                    if (process_exiting or pending != null) break;
                },
                .reaction => |rj| runReaction(rj.reaction, rj.value, rj.is_reject),
                .adopt => |ad| {
                    defer ad.source.drop();
                    defer ad.target.drop();
                    PromiseBuiltin.attachReaction(ad.source, .{ .child = ad.target.read().asCol() });
                },
            }
        }
    }

    fn finishAndCleanup() void {
        if (!process_exiting and pending == null) {
            for (unhandled.items) |p| {
                if (!p.data.promise.?.handled) {
                    pending = p.data.promise.?.value.read();
                    break;
                }
            }
        }
        cleanup();
    }

    fn cleanup() void {
        pool_closed = true;
        next_ticks.deinit();
        queue.deinit();
        while (suspended.pop()) |af| {
            af.is_suspended = false;
            af.clear();
        }

        suspended.deinit(allocator);
        suspended = .empty;
        for (unhandled.items) |p| p.drop();
        unhandled.deinit(allocator);
        unhandled = .empty;
        ResolverPool.cleanup();
        PromiseState.drainPool();
        AsyncFrame.drainPool();
    }
};

// @jex-rt:end
