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
    const max_pool: usize = 1024;
    var pool: [max_pool]*PromiseState = undefined;
    var pool_len: usize = 0;
    status: PromiseStatus = .pending,
    value: V = .undef,
    handled: bool = false,
    reactions: std.ArrayList(Reaction) = .empty,
    fn alloc() *PromiseState {
        if (pool_len > 0) {
            pool_len -= 1;
            return pool[pool_len];
        }
        const ps = allocator.create(PromiseState) catch @panic("out of memory");
        ps.* = .{};
        return ps;
    }
    fn deinit(self: *PromiseState) void {
        const val = self.value;
        self.value = .undef;
        val.drop();
        for (self.reactions.items) |r| r.deinit();
        if (!Microtasks.pool_closed and pool_len < max_pool) {
            self.status = .pending;
            self.handled = false;
            if (self.reactions.capacity > 8) {
                self.reactions.deinit(allocator);
                self.reactions = .empty;
            } else self.reactions.clearRetainingCapacity();
            pool[pool_len] = self;
            pool_len += 1;
            return;
        }
        self.reactions.deinit(allocator);
        allocator.destroy(self);
    }
    fn drainPool() void {
        while (pool_len > 0) {
            pool_len -= 1;
            pool[pool_len].reactions.deinit(allocator);
            allocator.destroy(pool[pool_len]);
        }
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
        var q = self.gen_queue;
        self.gen_queue = .empty;
        for (q.items) |req| {
            req.arg.drop();
            req.out.drop();
        }
        q.deinit(allocator);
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
    fn takeResumeFlag(self: *AsyncFrame, flag: *bool) ?V {
        if (!flag.*) return null;
        flag.* = false;
        return self.takeResumeVal();
    }
    fn takeResumeThrow(self: *AsyncFrame) ?V {
        return self.takeResumeFlag(&self.resume_throw);
    }
    fn takeResumeReturn(self: *AsyncFrame) ?V {
        return self.takeResumeFlag(&self.resume_return);
    }
    fn takeResumeVal(self: *AsyncFrame) V {
        const val = self.resume_val;
        self.resume_val = .undef;
        return val;
    }
    fn takeYieldVal(self: *AsyncFrame) V {
        const val = self.yield_val;
        self.yield_val = .undef;
        return val;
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
            return out_v;
        }
        if (pending != null) {
            af_v.collection.data.async_frame.?.finishReject(Flow.caught());
            return out_v;
        }
        step_fn(af_v.collection);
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
    const NextTickEntry = struct {
        cb: V,
        als_ctx: ?*AsyncCtxSnapshot = null,
        fn drop(self: NextTickEntry) void {
            self.cb.drop();
            if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(self.als_ctx);
        }
    };
    var queue: std.ArrayList(QueuedJob) = .empty;
    var head: usize = 0;
    var next_ticks: std.ArrayList(NextTickEntry) = .empty;
    var nt_head: usize = 0;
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
        const snap = if (comptime feat.als_diag) if (job == .callback) AsyncLocalRuntime.capture() else null else null;
        queue.append(allocator, .{ .job = job, .als_ctx = snap }) catch @panic("out of memory");
    }
    fn enqueueNextTick(cb: V) void {
        next_ticks.append(allocator, .{ .cb = cb, .als_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.capture() else null }) catch @panic("out of memory");
    }
    fn trackUnhandled(p: *Collection) void {
        if (p.data.promise.?.handled) return;
        unhandled.append(allocator, p.read().collection) catch @panic("out of memory");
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
        defer if (comptime feat.als_diag) {
            AsyncLocalRuntime.restore(prev_ctx);
            AsyncLocalRuntime.dropSnap(r.als_ctx);
        };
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
        if (r.on_fulfilled) |f| if (is_reject) f.drop();
        if (r.on_rejected) |f| if (!is_reject) f.drop();
        if (handler) |fn_v| {
            defer fn_v.drop();
            const res = fn_v.callable.call(&.{value});
            if (process_exiting) {
                res.drop();
                if (child) |c| c.drop();
                return;
            }
            if (pending != null) {
                res.drop();
                const err = Flow.caught();
                if (child) |c| {
                    PromiseBuiltin.rejectPromise(c, err);
                    c.drop();
                } else err.drop();
                return;
            }
            if (child) |c| {
                PromiseBuiltin.resolvePromise(c, res);
                c.drop();
            } else res.drop();
        } else if (child) |c| {
            if (is_reject) PromiseBuiltin.rejectPromise(c, value) else PromiseBuiltin.resolvePromise(c, value);
            c.drop();
        } else value.drop();
    }
    fn runAdopt(source: *Collection, target: *Collection) void {
        defer source.drop();
        defer target.drop();
        PromiseBuiltin.attachReaction(source, .{ .child = target.read().collection });
    }
    fn hasPending() bool {
        return nt_head < next_ticks.items.len or head < queue.items.len;
    }
    fn drainNextTicks() void {
        while (!process_exiting and nt_head < next_ticks.items.len) {
            const item = next_ticks.items[nt_head];
            nt_head += 1;
            if (nt_head == next_ticks.items.len) {
                nt_head = 0;
                next_ticks.clearRetainingCapacity();
            }
            defer item.drop();
            const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(item.als_ctx) else null;
            defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
            item.cb.callable.call(&.{}).drop();
            if (process_exiting or pending != null) break;
        }
    }
    fn drainTick() void {
        while (!process_exiting and hasPending()) {
            drainNextTicks();
            if (process_exiting or pending != null or head >= queue.items.len) break;
            const entry_q = queue.items[head];
            head += 1;
            if (head == queue.items.len) {
                head = 0;
                queue.clearRetainingCapacity();
            }
            switch (entry_q.job) {
                .callback => |cb| {
                    defer cb.drop();
                    defer if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(entry_q.als_ctx);
                    const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(entry_q.als_ctx) else null;
                    defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
                    cb.callable.call(&.{}).drop();
                    if (process_exiting or pending != null) break;
                },
                .reaction => |rj| runReaction(rj.reaction, rj.value, rj.is_reject),
                .adopt => |ad| runAdopt(ad.source, ad.target),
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
        while (nt_head < next_ticks.items.len) : (nt_head += 1) next_ticks.items[nt_head].drop();
        nt_head = 0;
        next_ticks.deinit(allocator);
        next_ticks = .empty;
        while (head < queue.items.len) : (head += 1) queue.items[head].drop();
        head = 0;
        queue.deinit(allocator);
        queue = .empty;
        while (suspended.items.len > 0) {
            const af = suspended.pop().?;
            af.is_suspended = false;
            af.clear();
        }
        suspended.deinit(allocator);
        suspended = .empty;
        for (unhandled.items) |p| p.drop();
        unhandled.deinit(allocator);
        unhandled = .empty;
        PromiseState.drainPool();
        AsyncFrame.drainPool();
    }
};
const PromiseBuiltin = struct {
    const eq = std.mem.eql;
    inline fn makePromise() V {
        return Collection.makePtr(.promise, "promise", PromiseState.alloc());
    }
    fn makeResolvers(p: *Collection) struct { resolve: V, reject: V } {
        const settled = Collection.make(true, &.{boolean(false)});
        defer settled.drop();
        return .{ .resolve = Callable.make(resolveFn, 1, 0, &.{ p.read(), settled.read() }), .reject = Callable.make(rejectFn, 1, 0, &.{ p.read(), settled.read() }) };
    }
    fn settleFn(frame: Frame, comptime is_reject: bool) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const settled = frame.env[1].collection;
        if (settled.items[0].boolean) {
            val.drop();
            return .undef;
        }
        settled.items[0] = boolean(true);
        if (is_reject) rejectPromise(frame.env[0].collection, val) else resolvePromise(frame.env[0].collection, val);
        return .undef;
    }
    fn resolveFn(frame: Frame) V {
        return settleFn(frame, false);
    }
    fn rejectFn(frame: Frame) V {
        return settleFn(frame, true);
    }
    fn checkCycle(p: *Collection, val: V) void {
        if (val.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(p)) {
                val.drop();
                fail("cyclic reference");
            }
        }
    }
    fn dispatchReactions(ps: *PromiseState, is_reject: bool) void {
        for (ps.reactions.items) |r| Microtasks.enqueue(.{ .reaction = .{ .reaction = r, .value = ps.value.read(), .is_reject = is_reject } });
        ps.reactions.clearRetainingCapacity();
    }
    fn resolvePromise(p: *Collection, val: V) void {
        const ps = p.data.promise.?;
        if (ps.status != .pending) {
            val.drop();
            return;
        }
        if (val == .collection and val.collection.id == p.id) {
            val.drop();
            return rejectPromise(p, Flow.makeNamedError("TypeError", str("Chaining cycle detected for promise")));
        }
        if (val == .collection and val.collection.kind == .promise) {
            const src = val.collection;
            Collection.epoch += 1;
            if (p.reaches(src)) {
                val.drop();
                return rejectPromise(p, Flow.makeNamedError("TypeError", str("Chaining cycle detected for promise")));
            }
            return Microtasks.enqueue(.{ .adopt = .{ .source = src, .target = p.read().collection } });
        }
        checkCycle(p, val);
        ps.status = .fulfilled;
        ps.value = val;
        dispatchReactions(ps, false);
    }
    fn rejectPromise(p: *Collection, reason: V) void {
        const ps = p.data.promise.?;
        if (ps.status != .pending) {
            reason.drop();
            return;
        }
        checkCycle(p, reason);
        ps.status = .rejected;
        ps.value = reason;
        if (ps.reactions.items.len == 0) Microtasks.trackUnhandled(p) else {
            ps.handled = true;
            dispatchReactions(ps, true);
        }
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
        if (comptime eq(u8, name, "then")) return thenMethod(base, args);
        if (comptime eq(u8, name, "catch")) return thenMethod(base, &.{ .undef, Builtins.arg(args, 0) });
        if (comptime eq(u8, name, "finally")) return finallyMethod(base, args);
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
