// Native ECMAScript Promise, FIFO microtask queue, and AsyncFrame runtime.
const PromiseStatus = enum { pending, fulfilled, rejected };
const Reaction = struct {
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
const PromiseState = struct {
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
const AsyncFrame = struct {
    const inline_slots_n: usize = 16;
    const inline_env_n: usize = 4;
    const max_pool: usize = 512;
    var pool: [max_pool]*AsyncFrame = undefined;
    var pool_len: usize = 0;
    const GenMode = enum { async_fn, sync_gen, async_gen };
    const GenState = enum { suspended_start, executing, suspended_yield, completed };
    const ReqKind = enum { next, ret, throw };
    const GenReq = struct { kind: ReqKind, arg: V, out: *Collection };
    slots: []V,
    env: []V,
    slots_inline: bool = false,
    env_inline: bool = false,
    inline_slots: [inline_slots_n]V = undefined,
    inline_env: [inline_env_n]V = undefined,
    receiver: V = .undef,
    out: ?*Collection = null,
    pc: usize = 0,
    resume_val: V = .undef,
    resume_throw: bool = false,
    resume_return: bool = false,
    is_suspended: bool = false,
    gen_mode: GenMode = .async_fn,
    gen_state: GenState = .executing,
    yield_val: V = .undef,
    did_yield: bool = false,
    gen_queue: std.ArrayList(GenReq) = .empty,
    step_fn: *const fn (*Collection) void,
    fn alloc(slot_count: usize, frame: Frame, out: ?*Collection, step_fn: *const fn (*Collection) void) *AsyncFrame {
        const af = if (pool_len > 0) blk: {
            pool_len -= 1;
            break :blk pool[pool_len];
        } else allocator.create(AsyncFrame) catch @panic("out of memory");
        const s_inl = slot_count <= inline_slots_n;
        const e_inl = frame.env.len <= inline_env_n;
        af.* = .{ .slots = &.{}, .env = &.{}, .slots_inline = s_inl, .env_inline = e_inl, .receiver = frame.receiver.read(), .out = if (out) |o| o.read().collection else null, .step_fn = step_fn };
        af.slots = if (s_inl) af.inline_slots[0..slot_count] else allocator.alloc(V, slot_count) catch @panic("out of memory");
        @memset(af.slots, .undef);
        af.env = if (e_inl) af.inline_env[0..frame.env.len] else allocator.alloc(V, frame.env.len) catch @panic("out of memory");
        for (frame.env, 0..) |v, i| af.env[i] = v.read();
        return af;
    }
    fn drainPool() void {
        while (pool_len > 0) {
            pool_len -= 1;
            allocator.destroy(pool[pool_len]);
        }
    }
    fn clearFrameOnly(self: *AsyncFrame) void {
        for (self.slots) |*s| s.replace(.undef);
        for (self.env) |*e| e.replace(.undef);
        self.receiver.replace(.undef);
        self.resume_val.replace(.undef);
        self.yield_val.replace(.undef);
        self.resume_throw = false;
        self.resume_return = false;
        self.did_yield = false;
    }
    fn clear(self: *AsyncFrame) void {
        self.clearFrameOnly();
        if (self.out) |o| {
            self.out = null;
            o.drop();
        }
        for (self.gen_queue.items) |req| {
            req.arg.drop();
            req.out.drop();
        }
        self.gen_queue.deinit(allocator);
        self.gen_queue = .empty;
    }
    fn deinit(self: *AsyncFrame) void {
        Microtasks.unregisterSuspended(self);
        self.clear();
        if (!self.slots_inline) allocator.free(self.slots);
        if (!self.env_inline) allocator.free(self.env);
        if (!Microtasks.pool_closed and pool_len < max_pool) {
            pool[pool_len] = self;
            pool_len += 1;
            return;
        }
        allocator.destroy(self);
    }
    fn takeFlag(flag: *bool, slot: *V) ?V {
        if (!flag.*) return null;
        flag.* = false;
        return takeVal(slot);
    }
    fn takeVal(slot: *V) V {
        defer slot.* = .undef;
        return slot.*;
    }
    fn takeResumeThrow(self: *AsyncFrame) ?V {
        return takeFlag(&self.resume_throw, &self.resume_val);
    }
    fn takeResumeReturn(self: *AsyncFrame) ?V {
        return takeFlag(&self.resume_return, &self.resume_val);
    }
    fn takeResumeVal(self: *AsyncFrame) V {
        return takeVal(&self.resume_val);
    }
    fn takeYieldVal(self: *AsyncFrame) V {
        return takeVal(&self.yield_val);
    }
    fn finish(self: *AsyncFrame, val: V, is_reject: bool) void {
        if (self.gen_mode != .async_fn) return GeneratorOps.finishGen(self, val, is_reject);
        const out = self.out orelse {
            val.drop();
            return;
        };
        self.out = null;
        self.clear();
        if (is_reject) PromiseBuiltin.rejectPromise(out, val) else PromiseBuiltin.resolvePromise(out, val);
        out.drop();
    }
    fn finishResolve(self: *AsyncFrame, val: V) void {
        self.finish(val, false);
    }
    fn finishReject(self: *AsyncFrame, err: V) void {
        self.finish(err, true);
    }
    fn start(slot_count: usize, init_fn: *const fn (*Collection, Frame) void, step_fn: *const fn (*Collection) void, frame: Frame) V {
        if (!use_arc) fail("Promise and async require ARC");
        const out_v = PromiseBuiltin.makePromise();
        const af_v = Collection.makePtr(.async_frame, "async_frame", alloc(slot_count, frame, out_v.collection, step_fn));
        defer af_v.drop();
        init_fn(af_v.collection, frame);
        if (process_exiting) {
            af_v.collection.data.async_frame.?.clear();
        } else if (pending != null) {
            af_v.collection.data.async_frame.?.finishReject(Flow.caught());
        } else step_fn(af_v.collection);
        return out_v;
    }
};
const Microtasks = struct {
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
            const nb = allocator.alloc(QueuedJob, if (cap == 0) 64 else cap << 1) catch @panic("out of memory");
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
        queue.push(.{ .job = job, .als_ctx = if (comptime feat.als_diag) if (job == .callback) AsyncLocalRuntime.capture() else null else null });
    }
    fn enqueueNextTick(cb: V) void {
        next_ticks.push(.{ .job = .{ .callback = cb }, .als_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.capture() else null });
    }
    fn trackUnhandled(p: *Collection) void {
        if (!p.data.promise.?.handled) unhandled.append(allocator, p.read().collection) catch @panic("out of memory");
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
        const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(r.als_ctx) else null;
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
        if (if (is_reject) r.on_fulfilled else r.on_rejected) |f| f.drop();
        const out = if (handler) |fn_v| blk: {
            defer fn_v.drop();
            const res = fn_v.callable.call(&.{value});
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
        if (out[1]) PromiseBuiltin.rejectPromise(col, out[0]) else PromiseBuiltin.resolvePromise(col, out[0]);
    }
    fn hasPending() bool {
        return next_ticks.head != next_ticks.tail or queue.head != queue.tail;
    }
    fn runCallback(entry_q: QueuedJob) void {
        defer entry_q.drop();
        const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(entry_q.als_ctx) else null;
        defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
        entry_q.job.callback.callable.call(&.{}).drop();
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
                    PromiseBuiltin.attachReaction(ad.source, .{ .child = ad.target.read().collection });
                },
            }
        }
    }
    fn finishAndCleanup() void {
        if (!process_exiting and pending == null) for (unhandled.items) |p| if (!p.data.promise.?.handled) {
            pending = p.data.promise.?.value.read();
            break;
        };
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
const ResolverPool = struct {
    const no_slot: u32 = std.math.maxInt(u32);
    const Slot = struct { p: ?*Collection = null, gen: u32 = 0, next: u32 = no_slot };
    var slots: std.ArrayList(Slot) = .empty;
    var free_head: u32 = no_slot;
    var next_gen: u32 = 1;
    fn alloc(p: *Collection) [2]V {
        const gen = next_gen;
        next_gen = if (next_gen == no_slot) 1 else next_gen + 1;
        const i = if (free_head != no_slot) free_head else @as(u32, @intCast(slots.items.len));
        if (free_head != no_slot) free_head = slots.items[i].next else slots.append(allocator, .{}) catch @panic("out of memory");
        slots.items[i] = .{ .p = p.read().collection, .gen = gen };
        p.data.promise.?.resolver_slot = i;
        return .{ num(@floatFromInt(i)), num(@floatFromInt(gen)) };
    }
    fn take(i: u32, gen: u32) ?*Collection {
        const p = if (i < slots.items.len and slots.items[i].gen == gen) slots.items[i].p orelse return null else return null;
        slots.items[i] = .{ .next = free_head };
        free_head = i;
        p.data.promise.?.resolver_slot = no_slot;
        return p;
    }
    fn release(ps: *PromiseState) void {
        if (ps.resolver_slot != no_slot) if (take(ps.resolver_slot, slots.items[ps.resolver_slot].gen)) |p| p.drop();
    }
    fn cleanup() void {
        for (slots.items) |sl| if (sl.p) |p| release(p.data.promise.?);
        slots.deinit(allocator);
        slots = .empty;
        free_head = no_slot;
    }
};
const PromiseBuiltin = struct {
    inline fn makePromise() V {
        return Collection.makePtr(.promise, "promise", PromiseState.alloc());
    }
    fn makeResolvers(p: *Collection) struct { resolve: V, reject: V } {
        const env = ResolverPool.alloc(p);
        return .{ .resolve = Callable.make(resolveFn, 1, 0, &env), .reject = Callable.make(rejectFn, 1, 0, &env) };
    }
    fn settleFn(frame: Frame, comptime is_reject: bool) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const p = ResolverPool.take(@intFromFloat(frame.env[0].num), @intFromFloat(frame.env[1].num)) orelse {
            val.drop();
            return .undef;
        };
        defer p.drop();
        if (is_reject) rejectPromise(p, val) else resolvePromise(p, val);
        return .undef;
    }
    fn resolveFn(frame: Frame) V {
        return settleFn(frame, false);
    }
    fn rejectFn(frame: Frame) V {
        return settleFn(frame, true);
    }
    fn checkCycle(p: *Collection, val: V) void {
        const node = val.storage() orelse return;
        Collection.epoch += 1;
        if (node.reaches(p)) {
            val.drop();
            fail("cyclic reference");
        }
    }
    fn dispatchReactions(ps: *PromiseState, is_reject: bool) void {
        for (ps.reactions.items) |r| Microtasks.enqueue(.{ .reaction = .{ .reaction = r, .value = ps.value.read(), .is_reject = is_reject } });
        ps.reactions.clearRetainingCapacity();
    }
    fn commit(p: *Collection, val: V, is_reject: bool) void {
        const ps = p.data.promise.?;
        checkCycle(p, val);
        ps.status = if (is_reject) .rejected else .fulfilled;
        ps.value = val;
        if (is_reject and ps.reactions.items.len == 0) Microtasks.trackUnhandled(p) else {
            if (is_reject) ps.handled = true;
            dispatchReactions(ps, is_reject);
        }
        ResolverPool.release(ps);
    }
    fn resolvePromise(p: *Collection, val: V) void {
        const ps = p.data.promise.?;
        if (ps.status != .pending) return val.drop();
        if (val == .collection and val.collection.kind == .promise) {
            Collection.epoch += 1;
            if (val.collection.id == p.id or p.reaches(val.collection)) {
                val.drop();
                return rejectPromise(p, Flow.makeNamedError("TypeError", str("Chaining cycle detected for promise")));
            }
            Microtasks.enqueue(.{ .adopt = .{ .source = val.collection, .target = p.read().collection } });
            return ResolverPool.release(ps);
        }
        commit(p, val, false);
    }
    fn rejectPromise(p: *Collection, reason: V) void {
        if (p.data.promise.?.status != .pending) return reason.drop();
        commit(p, reason, true);
    }
    fn attachReaction(p: *Collection, r_in: Reaction) void {
        var r = r_in;
        if (comptime feat.als_diag) r.als_ctx = AsyncLocalRuntime.capture();
        const ps = p.data.promise.?;
        if (ps.status == .pending) {
            if (r.async_frame) |af_col| {
                const af = af_col.data.async_frame.?;
                if (af.out) |out_p| {
                    Collection.epoch += 1;
                    if (out_p.reaches(p)) {
                        r.deinit();
                        fail("cyclic reference");
                    }
                }
                Microtasks.registerSuspended(af);
            }
            ps.reactions.append(allocator, r) catch @panic("out of memory");
            return;
        }
        if (ps.status == .rejected) Microtasks.markHandled(p);
        Microtasks.enqueue(.{ .reaction = .{ .reaction = r, .value = ps.value.read(), .is_reject = ps.status == .rejected } });
    }
    fn resolveValue(val: V) V {
        if (val == .collection and val.collection.kind == .promise) return val;
        const p = makePromise();
        resolvePromise(p.collection, val);
        return p;
    }
    fn awaitValue(af_col: *Collection, val: V) void {
        if (val != .collection or val.collection.kind != .promise) {
            var r: Reaction = .{ .async_frame = af_col.read().collection };
            if (comptime feat.als_diag) r.als_ctx = AsyncLocalRuntime.capture();
            return Microtasks.enqueue(.{ .reaction = .{ .reaction = r, .value = val, .is_reject = false } });
        }
        defer val.drop();
        attachReaction(val.collection, .{ .async_frame = af_col.read().collection });
    }
    fn newPromise(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const exec = Builtins.arg(args, 0);
        if (exec != .callable) return Flow.throwError("TypeError", "Promise resolver is not a function");
        const p = makePromise();
        const pair = makeResolvers(p.collection);
        exec.callable.call(&.{ pair.resolve, pair.reject }).drop();
        if (pending != null) rejectPromise(p.collection, Flow.caught());
        return p;
    }
    fn thenMethod(base: V, args: []const V) V {
        const on_f = Builtins.arg(args, 0);
        const on_r = Builtins.arg(args, 1);
        const child = makePromise();
        attachReaction(base.collection, .{ .on_fulfilled = if (on_f == .callable) on_f.read() else null, .on_rejected = if (on_r == .callable) on_r.read() else null, .child = child.read().collection });
        return child;
    }
    fn valueThunk(frame: Frame) V {
        defer frame.releaseExtra(0);
        return frame.env[0].read();
    }
    fn throwThunk(frame: Frame) V {
        defer frame.releaseExtra(0);
        pending = frame.env[0].read();
        return .undef;
    }
    fn finallyHandler(frame: Frame, comptime thunk_fn: *const fn (Frame) V) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const res = frame.env[0].callable.call(&.{});
        if (pending != null) {
            res.drop();
            val.drop();
            return .undef;
        }
        const wrapped = resolveValue(res);
        defer wrapped.drop();
        const thunk = Callable.make(thunk_fn, 0, 0, &.{val});
        defer thunk.drop();
        return thenMethod(wrapped, &.{thunk});
    }
    fn finallyFulfill(frame: Frame) V {
        return finallyHandler(frame, valueThunk);
    }
    fn finallyReject(frame: Frame) V {
        return finallyHandler(frame, throwThunk);
    }
    fn finallyMethod(base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) return thenMethod(base, &.{ cb, cb });
        const on_f = Callable.make(finallyFulfill, 1, 0, &.{cb.read()});
        defer on_f.drop();
        const on_r = Callable.make(finallyReject, 1, 0, &.{cb.read()});
        defer on_r.drop();
        return thenMethod(base, &.{ on_f, on_r });
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime std.mem.eql(u8, name, "then")) return thenMethod(base, args);
        if (comptime std.mem.eql(u8, name, "catch")) return thenMethod(base, &.{ .undef, Builtins.arg(args, 0) });
        if (comptime std.mem.eql(u8, name, "finally")) return finallyMethod(base, args);
        fail("unsupported Promise method");
    }
    fn queueMicrotask(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) return Flow.throwError("TypeError", "queueMicrotask callback must be a function");
        Microtasks.enqueue(.{ .callback = cb.read() });
        return .undef;
    }
};
