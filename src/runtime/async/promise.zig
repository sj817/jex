// Native ECMAScript Promise, FIFO microtask queue, and AsyncFrame runtime.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncLocalRuntime = _zls.AsyncLocalRuntime;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const PromiseState = _zls.PromiseState;
const Reaction = _zls.Reaction;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ResolverPool = struct {
    const no_slot: u32 = std.math.maxInt(u32);

    const Slot = struct { p: ?*Collection = null, gen: u32 = 0, next: u32 = no_slot };
    var slots: std.ArrayList(Slot) = .empty;
    var free_head: u32 = no_slot;
    var next_gen: u32 = 1;

    fn alloc(p: *Collection) [2]V {
        const gen = next_gen;
        next_gen = if (next_gen == no_slot) 1 else next_gen + 1;
        const i = if (free_head != no_slot)
            free_head
        else
            @as(u32, @intCast(slots.items.len));
        if (free_head != no_slot) {
            free_head = slots.items[i].next;
        } else {
            slots.append(allocator, .{}) catch @panic("out of memory");
        }

        slots.items[i] = .{ .p = p.read().asCol(), .gen = gen };
        p.data.promise.?.resolver_slot = i;
        return .{ num(@floatFromInt(i)), num(@floatFromInt(gen)) };
    }

    fn take(i: u32, gen: u32) ?*Collection {
        if (i >= slots.items.len or slots.items[i].gen != gen) return null;
        const p = slots.items[i].p orelse return null;
        slots.items[i] = .{ .next = free_head };
        free_head = i;
        p.data.promise.?.resolver_slot = no_slot;
        return p;
    }

    fn release(ps: *PromiseState) void {
        if (ps.resolver_slot != no_slot) {
            if (take(ps.resolver_slot, slots.items[ps.resolver_slot].gen)) |p| p.drop();
        }
    }

    fn cleanup() void {
        for (slots.items) |sl| if (sl.p) |p| release(p.data.promise.?);
        slots.deinit(allocator);
        slots = .empty;
        free_head = no_slot;
    }
};

pub const PromiseBuiltin = struct {
    inline fn makePromise() V {
        return Collection.makePtr(.promise, "promise", PromiseState.alloc());
    }

    fn makeResolvers(p: *Collection) struct { resolve: V, reject: V } {
        const env = ResolverPool.alloc(p);
        return .{
            .resolve = Callable.make(resolveFn, 1, 0, &env),
            .reject = Callable.make(rejectFn, 1, 0, &env),
        };
    }

    fn settleFn(frame: Frame, comptime is_reject: bool) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const slot_idx: u32 = @intFromFloat(frame.env[0].asNum());
        const slot_gen: u32 = @intFromFloat(frame.env[1].asNum());
        const p = ResolverPool.take(slot_idx, slot_gen) orelse {
            val.drop();
            return .undef;
        };
        defer p.drop();
        if (is_reject) {
            rejectPromise(p, val);
        } else {
            resolvePromise(p, val);
        }

        return .undef;
    }

    fn resolveFn(frame: Frame) V {
        return settleFn(frame, false);
    }

    fn rejectFn(frame: Frame) V {
        return settleFn(frame, true);
    }

    fn checkCycle(p: *Collection, val: V) void {
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            const node = val.storage() orelse return;
            Collection.epoch += 1;
            if (node.reaches(p)) {
                val.drop();
                fail("cyclic reference");
            }
        }
    }

    fn dispatchReactions(ps: *PromiseState, is_reject: bool) void {
        for (ps.reactions.items) |r| {
            Microtasks.enqueue(.{
                .reaction = .{ .reaction = r, .value = ps.value.read(), .is_reject = is_reject },
            });
        }
        ps.reactions.clearRetainingCapacity();
    }

    fn commit(p: *Collection, val: V, is_reject: bool) void {
        const ps = p.data.promise.?;
        checkCycle(p, val);
        ps.status = if (is_reject) .rejected else .fulfilled;
        ps.value = val;
        if (is_reject and ps.reactions.items.len == 0) {
            Microtasks.trackUnhandled(p);
        } else {
            if (is_reject) ps.handled = true;
            dispatchReactions(ps, is_reject);
        }

        ResolverPool.release(ps);
    }

    fn resolvePromise(p: *Collection, val: V) void {
        const ps = p.data.promise.?;
        if (ps.status != .pending) return val.drop();
        if (val.isCol() and val.asCol().kind == .promise) {
            Collection.epoch += 1;
            if (val.asCol().id == p.id or p.reaches(val.asCol())) {
                val.drop();
                const err = Flow.makeNamedError("TypeError", str("Chaining cycle detected for promise"));
                return rejectPromise(p, err);
            }

            Microtasks.enqueue(.{ .adopt = .{ .source = val.asCol(), .target = p.read().asCol() } });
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
                if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                    if (af.out) |out_p| {
                        Collection.epoch += 1;
                        if (out_p.reaches(p)) {
                            r.deinit();
                            fail("cyclic reference");
                        }
                    }
                }

                Microtasks.registerSuspended(af);
            }

            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                if (r.child) |child_p| {
                    Collection.epoch += 1;
                    if (child_p.reaches(p)) {
                        r.deinit();
                        fail("cyclic reference");
                    }
                }
            }

            ps.reactions.append(allocator, r) catch @panic("out of memory");
            return;
        }

        if (ps.status == .rejected) Microtasks.markHandled(p);
        Microtasks.enqueue(.{
            .reaction = .{ .reaction = r, .value = ps.value.read(), .is_reject = ps.status == .rejected },
        });
    }

    fn resolveValue(val: V) V {
        if (val.isCol() and val.asCol().kind == .promise) return val;
        const p = makePromise();
        resolvePromise(p.asCol(), val);
        return p;
    }

    fn awaitValue(af_col: *Collection, val: V) void {
        if (!val.isCol() or val.asCol().kind != .promise) {
            var r: Reaction = .{ .async_frame = af_col.read().asCol() };
            if (comptime feat.als_diag) r.als_ctx = AsyncLocalRuntime.capture();
            return Microtasks.enqueue(.{ .reaction = .{ .reaction = r, .value = val, .is_reject = false } });
        }

        defer val.drop();
        attachReaction(val.asCol(), .{ .async_frame = af_col.read().asCol() });
    }

    fn newPromise(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const exec = Builtins.arg(args, 0);
        if (!exec.isCall()) {
            return Flow.throwError("TypeError", "Promise resolver is not a function");
        }

        const p = makePromise();
        const pair = makeResolvers(p.asCol());
        exec.asCall().call(&.{ pair.resolve, pair.reject }).drop();
        if (pending != null) rejectPromise(p.asCol(), Flow.caught());
        return p;
    }

    fn thenMethod(base: V, args: []const V) V {
        const on_f = Builtins.arg(args, 0);
        const on_r = Builtins.arg(args, 1);
        const child = makePromise();
        const on_ful: ?V = if (on_f.isCall()) on_f.read() else null;
        const on_rej: ?V = if (on_r.isCall()) on_r.read() else null;
        attachReaction(base.asCol(), .{
            .on_fulfilled = on_ful,
            .on_rejected = on_rej,
            .child = child.read().asCol(),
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

    fn finallyHandler(frame: Frame, comptime thunk_fn: *const fn (Frame) V) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        const res = frame.env[0].asCall().call(&.{});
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
        if (!cb.isCall()) return thenMethod(base, &.{ cb, cb });
        const on_f = Callable.make(finallyFulfill, 1, 0, &.{cb.read()});
        defer on_f.drop();
        const on_r = Callable.make(finallyReject, 1, 0, &.{cb.read()});
        defer on_r.drop();
        return thenMethod(base, &.{ on_f, on_r });
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime std.mem.eql(u8, name, "then")) return thenMethod(base, args);
        if (comptime std.mem.eql(u8, name, "catch")) {
            return thenMethod(base, &.{ .undef, Builtins.arg(args, 0) });
        }

        if (comptime std.mem.eql(u8, name, "finally")) return finallyMethod(base, args);
        fail("unsupported Promise method");
    }

    fn queueMicrotask(args: []const V) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", "queueMicrotask callback must be a function");
        }

        Microtasks.enqueue(.{ .callback = cb.read() });
        return .undef;
    }
};
// @jex-rt:end
