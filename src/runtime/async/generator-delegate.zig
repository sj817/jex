// Sync generator yield* delegation and iterator result unpacking helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const AsyncFrame = _zls.AsyncFrame;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const GeneratorOps = _zls.GeneratorOps;
const V = _zls.V;
var pending: ?V = null;
// @jex-zls:end
pub const GeneratorDelegate = struct {
    const eq = std.mem.eql;

    fn syncDelegateInit(src: V) V {
        if (src.isCol() and src.asCol().kind == .async_frame and
            src.asCol().data.async_frame.?.gen_mode == .sync_gen)
        {
            return src;
        }

        return Collection.makeForOf(src);
    }

    fn unpackIterResult(res: V) GeneratorOps.IterStep {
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
    noinline fn syncDelegateStepSlow(iter_v: V, mode: u8, input: V) GeneratorOps.IterStep {
        if (!iter_v.isCol()) {
            input.drop();
            return .{ .value = .undef, .done = true };
        }

        const c = iter_v.asCol();
        if (c.kind == .async_frame) {
            const af = c.data.async_frame.?;
            if (af.gen_mode == .sync_gen) {
                if (c.props) |pr| {
                    const mname: []const u8 = if (mode == 2)
                        "throw"
                    else if (mode == 1)
                        "return"
                    else
                        "next";
                    if (pr.lookup(mname)) |sl| {
                        if (sl.isCall()) {
                            return unpackIterResult(sl.asCall().callWithReceiver(iter_v, &.{input}));
                        }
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

                const rk: AsyncFrame.ReqKind = if (mode == 2)
                    .throw
                else if (mode == 1)
                    .ret
                else
                    .next;
                return GeneratorOps.syncStepInner(c, af, rk, input, false);
            }
        }

        const mname: []const u8 = if (mode == 2)
            "throw"
        else if (mode == 1)
            "return"
        else
            "next";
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

    pub fn syncDelegateStepRaw(iter_v: V, mode: u8, input: V) GeneratorOps.IterStep {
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

        return GeneratorOps.makeIterResult(step.value, step.done);
    }
};
