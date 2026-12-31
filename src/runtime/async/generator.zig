// Native sync/async generator runtime and for-await-of async iterable adapters.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const AsyncFrame = _zls.AsyncFrame;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const PromiseBuiltin = _zls.PromiseBuiltin;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const GeneratorOps = struct {
    const eq = std.mem.eql;

    var iter_shape: u32 = 0;

    fn makeIterResult(val: V, done: bool) V {
        return ShapeTable.makeObjCached(&.{ str("value"), val, str("done"), boolean(done) }, &iter_shape);
    }

    fn startGen(
        comptime mode: AsyncFrame.GenMode,
        slot_count: usize,
        init_fn: *const fn (*Collection, Frame) void,
        step_fn: *const fn (*Collection) void,
        frame: Frame,
    ) V {
        if (!use_arc) {
            fail(if (mode == .sync_gen) "generators require ARC" else "Promise and async require ARC");
        }

        const af = AsyncFrame.allocGen(mode, slot_count, frame, null, step_fn);
        const af_v = Collection.initEmbeddedAsyncFrame(af);
        init_fn(af_v.asCol(), frame);
        if (pending != null) {
            af.gen_state = .completed;
            if (comptime mode == .sync_gen) {
                af.clearFrameOnly();
            } else {
                af.clear();
            }
            af_v.drop();
            return .undef;
        }

        return af_v;
    }

    fn startSync(slot_count: usize, init_fn: *const fn (*Collection, Frame) void, step_fn: *const fn (*Collection) void, frame: Frame) V {
        return startGen(.sync_gen, slot_count, init_fn, step_fn, frame);
    }

    fn startAsync(slot_count: usize, init_fn: *const fn (*Collection, Frame) void, step_fn: *const fn (*Collection) void, frame: Frame) V {
        return startGen(.async_gen, slot_count, init_fn, step_fn, frame);
    }

    pub const IterStep = struct { value: V, done: bool };

    inline fn syncStepInner(
        af_col: *Collection,
        af: *AsyncFrame,
        kind: AsyncFrame.ReqKind,
        arg: V,
        comptime with_guard: bool,
    ) IterStep {
        const st = af.gen_state;
        if (st == .suspended_yield) {
            af.resume_val.replace(arg);
            af.resume_throw = kind == .throw;
            af.resume_return = kind == .ret;
        } else if (st == .suspended_start) {
            if (kind == .ret) {
                af.gen_state = .completed;
                af.clearFrameOnly();
                return .{ .value = arg, .done = true };
            }

            if (kind == .throw) {
                af.gen_state = .completed;
                af.clearFrameOnly();
                pending = arg;
                return .{ .value = .undef, .done = true };
            }

            if (!arg.isUndef()) arg.drop();
        } else if (st == .executing) {
            arg.drop();
            _ = Flow.throwError("TypeError", "Generator is already running");
            return .{ .value = .undef, .done = true };
        } else {
            return switch (kind) {
                .next => blk: {
                    if (!arg.isUndef()) arg.drop();
                    break :blk .{ .value = .undef, .done = true };
                },
                .ret => .{ .value = arg, .done = true },
                .throw => blk: {
                    pending = arg;
                    break :blk .{ .value = .undef, .done = true };
                },
            };
        }

        const guard: ?V = if (comptime with_guard) af_col.read() else null;
        defer if (comptime with_guard) guard.?.drop();
        af.gen_state = .executing;
        af.did_yield = false;
        af.step_fn(af_col);
        if (pending != null) {
            af.gen_state = .completed;
            af.clearFrameOnly();
            return .{ .value = .undef, .done = true };
        }

        if (af.did_yield) {
            af.did_yield = false;
            af.gen_state = .suspended_yield;
            return .{ .value = af.takeYieldVal(), .done = false };
        }

        af.gen_state = .completed;
        return .{ .value = af.takeYieldVal(), .done = true };
    }

    pub fn syncStepRaw(af_col: *Collection, kind: AsyncFrame.ReqKind, arg: V) IterStep {
        return syncStepInner(af_col, af_col.data.async_frame.?, kind, arg, true);
    }

    fn syncStep(af_col: *Collection, kind: AsyncFrame.ReqKind, arg: V) V {
        const step = syncStepRaw(af_col, kind, arg);
        if (pending != null) {
            step.value.drop();
            return .undef;
        }

        return makeIterResult(step.value, step.done);
    }

    fn finishGen(af: *AsyncFrame, val: V, is_reject: bool) void {
        af.gen_state = .completed;
        if (af.gen_mode == .sync_gen) {
            af.clearFrameOnly();
            if (is_reject) {
                pending = val;
            } else {
                af.yield_val = val;
            }

            return;
        }

        const out = af.out;
        af.out = null;
        af.clearFrameOnly();
        if (out) |o| {
            if (is_reject) {
                PromiseBuiltin.rejectPromise(o, val);
            } else {
                PromiseBuiltin.resolvePromise(o, makeIterResult(val, true));
            }

            o.drop();
        } else val.drop();
        while (af.gen_queue.items.len > 0) {
            const req = af.gen_queue.orderedRemove(0);
            switch (req.kind) {
                .next => {
                    req.arg.drop();
                    PromiseBuiltin.resolvePromise(req.out, makeIterResult(.undef, true));
                },
                .ret => PromiseBuiltin.resolvePromise(req.out, makeIterResult(req.arg, true)),
                .throw => PromiseBuiltin.rejectPromise(req.out, req.arg),
            }

            req.out.drop();
        }
    }

    fn onYield(af_col: *Collection, val: V, next_pc: usize) void {
        const af = af_col.data.async_frame.?;
        af.pc = next_pc;
        if (af.gen_mode == .sync_gen) {
            af.yield_val.replace(val);
            af.did_yield = true;
            return;
        }

        af.gen_state = .suspended_yield;
        const out = af.out orelse {
            val.drop();
            return;
        };
        af.out = null;
        PromiseBuiltin.resolvePromise(out, makeIterResult(val, false));
        out.drop();
        if (af.gen_queue.items.len > 0) schedulePump(af_col);
    }

    fn pumpThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        pumpAsyncQueue(frame.env[0].asCol());
        return .undef;
    }

    fn schedulePump(af_col: *Collection) void {
        const cb = Callable.make(pumpThunk, 0, 0, &.{af_col.read()});
        Microtasks.enqueue(.{ .callback = cb });
    }

    fn pumpAsyncQueue(af_col: *Collection) void {
        const guard = af_col.read();
        defer guard.drop();
        const af = af_col.data.async_frame.?;
        while (af.gen_queue.items.len > 0) {
            if (af.gen_state == .executing or af.is_suspended) return;
            const req = af.gen_queue.orderedRemove(0);
            if (af.gen_state == .completed) {
                switch (req.kind) {
                    .next => {
                        req.arg.drop();
                        PromiseBuiltin.resolvePromise(req.out, makeIterResult(.undef, true));
                    },
                    .ret => PromiseBuiltin.resolvePromise(req.out, makeIterResult(req.arg, true)),
                    .throw => PromiseBuiltin.rejectPromise(req.out, req.arg),
                }

                req.out.drop();
                continue;
            }

            if (af.gen_state == .suspended_start and req.kind != .next) {
                af.gen_state = .completed;
                af.clearFrameOnly();
                if (req.kind == .ret) {
                    PromiseBuiltin.resolvePromise(req.out, makeIterResult(req.arg, true));
                } else {
                    PromiseBuiltin.rejectPromise(req.out, req.arg);
                }

                req.out.drop();
                continue;
            }

            if (af.gen_state == .suspended_start) {
                req.arg.drop();
                af.resume_val.replace(.undef);
                af.resume_throw = false;
                af.resume_return = false;
            } else {
                af.resume_val.replace(req.arg);
                af.resume_throw = req.kind == .throw;
                af.resume_return = req.kind == .ret;
            }

            af.out = req.out;
            af.gen_state = .executing;
            af.step_fn(af_col);
            if (af.gen_state == .executing or af.is_suspended) return;
        }
    }

    fn asyncEnqueue(af_col: *Collection, kind: AsyncFrame.ReqKind, arg: V) V {
        const af = af_col.data.async_frame.?;
        const out_v = Collection.makePromise();
        af.gen_queue.append(allocator, .{ .kind = kind, .arg = arg, .out = out_v.read().asCol() }) catch @panic("out of memory");
        if (af.gen_state != .executing and !af.is_suspended) pumpAsyncQueue(af_col);
        return out_v;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const af = base.asCol().data.async_frame.?;
        if (af.gen_mode == .async_fn) fail("unsupported method on async frame");
        const kind: AsyncFrame.ReqKind = if (comptime eq(u8, name, "next"))
            .next
        else if (comptime eq(u8, name, "return"))
            .ret
        else if (comptime eq(u8, name, "throw"))
            .throw
        else
            fail("unsupported generator method");
        const arg: V = if (args.len > 0) args[0].read() else .undef;
        if (af.gen_mode == .sync_gen) return syncStep(base.asCol(), kind, arg);
        return asyncEnqueue(base.asCol(), kind, arg);
    }

    fn selfIterThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return frame.env[0].read();
    }

    fn iterNextStep(iter_v: V) ?V {
        if (!iter_v.isCol()) return null;
        const c = iter_v.asCol();
        if (c.kind == .iterator) return c.data.iter.?.step();
        if (c.kind == .async_frame and c.data.async_frame.?.gen_mode == .sync_gen) {
            const step = syncStepRaw(c, .next, .undef);
            if (pending != null or step.done) {
                step.value.drop();
                return null;
            }

            return step.value;
        }

        if (c.kind == .object) {
            if (c.lookup("next")) |ns| {
                if (ns.isCall()) {
                    const res = ns.asCall().callWithReceiver(iter_v, &.{});
                    if (pending != null) {
                        res.drop();
                        return null;
                    }

                    defer res.drop();
                    if (!res.isCol() or res.asCol().kind != .object) {
                        _ = Flow.throwError("TypeError", "Iterator result is not an object");
                        return null;
                    }

                    if (res.asCol().lookup("done")) |d| if (d.truthy()) return null;
                    return if (res.asCol().lookup("value")) |v| v.read() else .undef;
                }
            }
        }

        return null;
    }

    fn syncDelegateInit(src: V) V {
        if (src.isCol() and src.asCol().kind == .async_frame and src.asCol().data.async_frame.?.gen_mode == .sync_gen) {
            return src;
        }

        return Collection.makeForOf(src);
    }

    fn unpackIterResult(res: V) IterStep {
        if (pending != null) {
            res.drop();
            return .{ .value = .undef, .done = true };
        }

        defer res.drop();
        if (!res.isCol() or res.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Iterator result is not an object");
            return .{ .value = .undef, .done = true };
        }

        const is_done = if (res.asCol().lookup("done")) |d| d.truthy() else false;
        const val: V = if (res.asCol().lookup("value")) |v| v.read() else .undef;
        return .{ .value = val, .done = is_done };
    }

    // Zero-allocation delegate step returning value/done directly.
    // Bypasses { value, done } object allocation and key lookups
    // for native sync generators with untouched own next/return/throw.
    noinline fn syncDelegateStepSlow(iter_v: V, mode: u8, input: V) IterStep {
        if (!iter_v.isCol()) {
            input.drop();
            return .{ .value = .undef, .done = true };
        }

        const c = iter_v.asCol();
        if (c.kind == .async_frame) {
            const af = c.data.async_frame.?;
            if (af.gen_mode == .sync_gen) {
                if (c.props) |pr| {
                    const mname: []const u8 = if (mode == 2) "throw" else if (mode == 1) "return" else "next";
                    if (pr.lookup(mname)) |sl| {
                        if (sl.isCall()) return unpackIterResult(sl.asCall().callWithReceiver(iter_v, &.{input}));
                        if (mode == 1) return .{ .value = input, .done = true };
                        if (mode == 2) {
                            pending = input;
                            return .{ .value = .undef, .done = true };
                        }

                        input.drop();
                        _ = Flow.throwError("TypeError", "Iterator next is not a function");
                        return .{ .value = .undef, .done = true };
                    }
                }

                const rk: AsyncFrame.ReqKind = if (mode == 2) .throw else if (mode == 1) .ret else .next;
                return syncStepInner(c, af, rk, input, false);
            }
        }

        const mname: []const u8 = if (mode == 2) "throw" else if (mode == 1) "return" else "next";
        if (c.kind == .iterator) {
            if (mode == 1) {
                c.data.iter.?.done = true;
                return .{ .value = input, .done = true };
            }

            if (mode == 2) {
                c.data.iter.?.done = true;
                pending = input;
                return .{ .value = .undef, .done = true };
            }

            input.drop();
            if (c.data.iter.?.step()) |v| return .{ .value = v, .done = false };
            return .{ .value = .undef, .done = true };
        }

        if (c.kind == .object) {
            if (c.lookup(mname)) |sl| {
                if (sl.isCall()) {
                    return unpackIterResult(sl.asCall().callWithReceiver(iter_v, &.{input}));
                }
            }

            if (mode == 1) return .{ .value = input, .done = true };
            if (mode == 2) {
                pending = input;
                return .{ .value = .undef, .done = true };
            }
        }

        input.drop();
        return .{ .value = .undef, .done = true };
    }

    pub fn syncDelegateStepRaw(iter_v: V, mode: u8, input: V) IterStep {
        if (mode == 0 and iter_v.isCol()) {
            @branchHint(.likely);
            const c = iter_v.asCol();
            if (c.kind == .async_frame and c.props == null) {
                @branchHint(.likely);
                const af = c.data.async_frame.?;
                if (af.gen_mode == .sync_gen) {
                    @branchHint(.likely);
                    const st = af.gen_state;
                    if (st == .suspended_yield) {
                        @branchHint(.likely);
                        if (!input.isUndef() or !af.resume_val.isUndef()) {
                            af.resume_val.replace(input);
                        }
                        af.resume_throw = false;
                        af.resume_return = false;
                    } else if (st == .suspended_start) {
                        if (!input.isUndef()) input.drop();
                    } else {
                        return syncDelegateStepSlow(iter_v, mode, input);
                    }

                    af.gen_state = .executing;
                    af.did_yield = false;
                    af.step_fn(c);
                    if (pending != null) {
                        @branchHint(.unlikely);
                        af.gen_state = .completed;
                        af.clearFrameOnly();
                        return .{ .value = .undef, .done = true };
                    }

                    if (af.did_yield) {
                        @branchHint(.likely);
                        af.did_yield = false;
                        af.gen_state = .suspended_yield;
                        return .{ .value = af.takeYieldVal(), .done = false };
                    }

                    af.gen_state = .completed;
                    return .{ .value = af.takeYieldVal(), .done = true };
                }
            }
        }

        return syncDelegateStepSlow(iter_v, mode, input);
    }

    fn syncDelegateStep(iter_v: V, mode: u8, input: V) V {
        const step = syncDelegateStepRaw(iter_v, mode, input);
        if (pending != null) {
            step.value.drop();
            return .undef;
        }

        return makeIterResult(step.value, step.done);
    }
};
