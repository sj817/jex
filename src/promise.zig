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
    status: PromiseStatus = .pending,
    value: V = .undef,
    handled: bool = false,
    reactions: std.ArrayList(Reaction) = .empty,

    fn deinit(self: *PromiseState) void {
        self.value.drop();
        for (self.reactions.items) |r| r.deinit();
        self.reactions.deinit(allocator);
        allocator.destroy(self);
    }
};

const AsyncFrame = struct {
    const GenMode = enum { async_fn, sync_gen, async_gen };
    const GenState = enum { suspended_start, executing, suspended_yield, completed };
    const ReqKind = enum { next, ret, throw };
    const GenReq = struct { kind: ReqKind, arg: V, out: *Collection };

    slots: []V,
    env: []V,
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
        allocator.free(self.slots);
        allocator.free(self.env);
        allocator.destroy(self);
    }
    fn takeResumeThrow(self: *AsyncFrame) ?V {
        if (!self.resume_throw) return null;
        self.resume_throw = false;
        const err = self.resume_val;
        self.resume_val = .undef;
        return err;
    }
    fn takeResumeReturn(self: *AsyncFrame) ?V {
        if (!self.resume_return) return null;
        self.resume_return = false;
        const val = self.resume_val;
        self.resume_val = .undef;
        return val;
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
    fn finishResolve(self: *AsyncFrame, val: V) void {
        if (self.gen_mode != .async_fn) return GeneratorOps.finishGen(self, val, false);
        const out = self.out orelse {
            val.drop();
            return;
        };
        self.out = null;
        self.clear();
        PromiseBuiltin.resolvePromise(out, val);
        out.drop();
    }
    fn finishReject(self: *AsyncFrame, err: V) void {
        if (self.gen_mode != .async_fn) return GeneratorOps.finishGen(self, err, true);
        const out = self.out orelse {
            err.drop();
            return;
        };
        self.out = null;
        self.clear();
        PromiseBuiltin.rejectPromise(out, err);
        out.drop();
    }
    fn start(
        slot_count: usize,
        init_fn: *const fn (*Collection, Frame) void,
        step_fn: *const fn (*Collection) void,
        frame: Frame,
    ) V {
        if (!use_arc) fail("Promise and async require ARC");
        const out_v = Collection.makePromise();
        const af_v = Collection.makeAsyncFrame(slot_count, frame, out_v.collection, step_fn);
        defer af_v.drop();
        init_fn(af_v.collection, frame);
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

    fn registerSuspended(af: *AsyncFrame) void {
        if (af.is_suspended) return;
        af.is_suspended = true;
        suspended.append(allocator, af) catch @panic("out of memory");
    }
    fn unregisterSuspended(af: *AsyncFrame) void {
        if (!af.is_suspended) return;
        af.is_suspended = false;
        for (suspended.items, 0..) |item, i| {
            if (item == af) {
                _ = suspended.swapRemove(i);
                return;
            }
        }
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
        var i: usize = 0;
        while (i < unhandled.items.len) : (i += 1) {
            if (unhandled.items[i].id == p.id) {
                const removed = unhandled.orderedRemove(i);
                removed.drop();
                return;
            }
        }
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
            if (pending != null) {
                res.drop();
                const err = Flow.caught();
                if (child) |c| {
                    defer c.drop();
                    PromiseBuiltin.rejectPromise(c, err);
                } else err.drop();
                return;
            }
            if (child) |c| {
                defer c.drop();
                PromiseBuiltin.resolvePromise(c, res);
            } else res.drop();
        } else {
            if (child) |c| {
                defer c.drop();
                if (is_reject) PromiseBuiltin.rejectPromise(c, value) else PromiseBuiltin.resolvePromise(c, value);
            } else value.drop();
        }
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
        while (nt_head < next_ticks.items.len) {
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
            if (pending != null) break;
        }
    }
    fn drainTick() void {
        while (hasPending()) {
            drainNextTicks();
            if (pending != null or head >= queue.items.len) break;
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
                    if (pending != null) break;
                },
                .reaction => |rj| runReaction(rj.reaction, rj.value, rj.is_reject),
                .adopt => |ad| runAdopt(ad.source, ad.target),
            }
        }
    }
    fn finishAndCleanup() void {
        if (pending == null) {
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
    }
};

const PromiseBuiltin = struct {
    const eq = std.mem.eql;

    fn makeResolvers(p: *Collection) struct { resolve: V, reject: V } {
        const settled = Collection.make(true, &.{boolean(false)});
        defer settled.drop();
        return .{
            .resolve = Callable.make(resolveFn, 1, 0, &.{ p.read(), settled.read() }),
            .reject = Callable.make(rejectFn, 1, 0, &.{ p.read(), settled.read() }),
        };
    }
    fn resolveFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const settled = frame.env[1].collection;
        if (settled.items[0].boolean) {
            val.drop();
            return .undef;
        }
        settled.items[0] = boolean(true);
        resolvePromise(frame.env[0].collection, val);
        return .undef;
    }
    fn rejectFn(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        const settled = frame.env[1].collection;
        if (settled.items[0].boolean) {
            reason.drop();
            return .undef;
        }
        settled.items[0] = boolean(true);
        rejectPromise(frame.env[0].collection, reason);
        return .undef;
    }
    fn resolvePromise(p: *Collection, val: V) void {
        const ps = p.data.promise.?;
        if (ps.status != .pending) {
            val.drop();
            return;
        }
        if (val == .collection and val.collection.id == p.id) {
            val.drop();
            rejectPromise(p, Flow.makeNamedError("TypeError", str("Chaining cycle detected for promise")));
            return;
        }
        if (val == .collection and val.collection.kind == .promise) {
            const src = val.collection;
            Collection.epoch += 1;
            if (p.reaches(src)) {
                val.drop();
                rejectPromise(p, Flow.makeNamedError("TypeError", str("Chaining cycle detected for promise")));
                return;
            }
            Microtasks.enqueue(.{ .adopt = .{ .source = src, .target = p.read().collection } });
            return;
        }
        if (val.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(p)) {
                val.drop();
                fail("cyclic reference");
            }
        }
        ps.status = .fulfilled;
        ps.value = val;
        for (ps.reactions.items) |r| {
            Microtasks.enqueue(.{ .reaction = .{ .reaction = r, .value = ps.value.read(), .is_reject = false } });
        }
        ps.reactions.clearRetainingCapacity();
    }
    fn rejectPromise(p: *Collection, reason: V) void {
        const ps = p.data.promise.?;
        if (ps.status != .pending) {
            reason.drop();
            return;
        }
        if (reason.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(p)) {
                reason.drop();
                fail("cyclic reference");
            }
        }
        ps.status = .rejected;
        ps.value = reason;
        if (ps.reactions.items.len == 0) {
            Microtasks.trackUnhandled(p);
        } else {
            ps.handled = true;
            for (ps.reactions.items) |r| {
                Microtasks.enqueue(.{ .reaction = .{ .reaction = r, .value = ps.value.read(), .is_reject = true } });
            }
            ps.reactions.clearRetainingCapacity();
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
        const p = Collection.makePromise();
        resolvePromise(p.collection, val);
        return p;
    }
    fn awaitValue(af_col: *Collection, val: V) void {
        const p = resolveValue(val);
        defer p.drop();
        attachReaction(p.collection, .{ .async_frame = af_col.read().collection });
    }
    fn newPromise(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const exec = Builtins.arg(args, 0);
        if (exec != .callable) return Flow.throwError("TypeError", "Promise resolver is not a function");
        const p = Collection.makePromise();
        const pair = makeResolvers(p.collection);
        const res = exec.callable.call(&.{ pair.resolve, pair.reject });
        res.drop();
        if (pending != null) rejectPromise(p.collection, Flow.caught());
        return p;
    }
    fn thenMethod(base: V, args: []const V) V {
        const on_f = Builtins.arg(args, 0);
        const on_r = Builtins.arg(args, 1);
        const child = Collection.makePromise();
        attachReaction(base.collection, .{
            .on_fulfilled = if (on_f == .callable) on_f.read() else null,
            .on_rejected = if (on_r == .callable) on_r.read() else null,
            .child = child.read().collection,
        });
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
    fn finallyFulfill(frame: Frame) V {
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
        const thunk = Callable.make(valueThunk, 0, 0, &.{val});
        defer thunk.drop();
        return thenMethod(wrapped, &.{thunk});
    }
    fn finallyReject(frame: Frame) V {
        defer frame.releaseExtra(1);
        const reason = Builtins.arg(frame.args, 0);
        const res = frame.env[0].callable.call(&.{});
        if (pending != null) {
            res.drop();
            reason.drop();
            return .undef;
        }
        const wrapped = resolveValue(res);
        defer wrapped.drop();
        const thunk = Callable.make(throwThunk, 0, 0, &.{reason});
        defer thunk.drop();
        return thenMethod(wrapped, &.{thunk});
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
