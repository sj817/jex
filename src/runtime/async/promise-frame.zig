// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const Microtasks = _zls.Microtasks;
const PromiseBuiltin = _zls.PromiseBuiltin;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
var process_exiting: bool = false;
// @jex-zls:end
pub const AsyncFrame = struct {
    const inline_slots_n: usize = 96;
    const inline_env_n: usize = 8;
    const max_pool: usize = 1024;
    var pool: [max_pool]*AsyncFrame = undefined;
    var pool_len: usize = 0;

    const GenMode = enum { async_fn, sync_gen, async_gen };

    const GenState = enum { suspended_start, executing, suspended_yield, completed };

    const ReqKind = enum { next, ret, throw };

    const GenReq = struct { kind: ReqKind, arg: V, out: *Collection };
    shell: Collection = undefined,
    slots: []V,
    env: []V,
    slots_buf: []V = &.{},
    env_buf: []V = &.{},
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

    fn ensureBuf(buf: *[]V, need: usize, comptime pre_clear: bool) []V {
        if (buf.len < need) {
            if (buf.len > 0) allocator.free(buf.*);
            buf.* = allocator.alloc(V, std.mem.alignForward(usize, need, 16)) catch @panic("out of memory");
            if (comptime pre_clear) @memset(buf.*, .undef);
        }

        return buf.*[0..need];
    }

    fn allocGen(
        comptime mode: GenMode,
        slot_count: usize,
        frame: Frame,
        out: ?*Collection,
        step_fn: *const fn (*Collection) void,
    ) *AsyncFrame {
        const af = if (pool_len > 0) blk: {
            @branchHint(.likely);
            pool_len -= 1;
            break :blk pool[pool_len];
        } else blk: {
            @branchHint(.unlikely);
            const p = allocator.create(AsyncFrame) catch @panic("out of memory");
            p.slots_buf = &.{};
            p.env_buf = &.{};
            p.receiver = .undef;
            p.out = null;
            p.resume_val = .undef;
            p.yield_val = .undef;
            p.resume_throw = false;
            p.resume_return = false;
            p.is_suspended = false;
            p.did_yield = false;
            p.gen_mode = mode;
            p.gen_queue = .empty;
            @memset(&p.inline_slots, .undef);
            break :blk p;
        };

        if (slot_count <= inline_slots_n) {
            @branchHint(.likely);
            af.slots = af.inline_slots[0..slot_count];
        } else {
            af.slots = ensureBuf(&af.slots_buf, slot_count, true);
        }

        if (frame.env.len == 0) {
            af.env = &.{};
        } else {
            af.env = if (frame.env.len <= inline_env_n)
                af.inline_env[0..frame.env.len]
            else
                ensureBuf(&af.env_buf, frame.env.len, false);
            for (frame.env, 0..) |v, i| af.env[i] = v.read();
        }

        if (!frame.receiver.isUndef()) {
            af.receiver = frame.receiver.read();
        }

        if (comptime mode != .sync_gen) {
            af.out = if (out) |o| o.read().asCol() else null;
        }

        af.pc = 0;
        af.step_fn = step_fn;
        if (af.gen_mode != mode) {
            af.gen_mode = mode;
        }

        af.gen_state = if (comptime mode == .async_fn)
            .executing
        else
            .suspended_start;
        return af;
    }

    fn alloc(
        slot_count: usize,
        frame: Frame,
        out: ?*Collection,
        step_fn: *const fn (*Collection) void,
    ) *AsyncFrame {
        return allocGen(.async_fn, slot_count, frame, out, step_fn);
    }

    fn destroyFrame(self: *AsyncFrame) void {
        self.gen_queue.deinit(allocator);
        inline for (.{ self.slots_buf, self.env_buf }) |b| {
            if (b.len > 0) {
                allocator.free(b);
            }
        }
        allocator.destroy(self);
    }

    fn drainPool() void {
        while (pool_len > 0) {
            pool_len -= 1;
            pool[pool_len].destroyFrame();
        }
    }

    fn clearFrameOnly(self: *AsyncFrame) void {
        if (self.slots.len == 0 and
            self.env.len == 0 and
            self.receiver.isUndef() and
            self.resume_val.isUndef() and
            self.yield_val.isUndef() and
            !self.resume_throw and
            !self.resume_return and
            !self.did_yield)
        {
            return;
        }

        const slots = self.slots;
        self.slots = &.{};
        for (slots) |*s| {
            const v = s.*;
            if (!v.isUndef()) {
                s.* = .undef;
                v.drop();
            }
        }
        const env = self.env;
        self.env = &.{};
        for (env) |e| e.drop();
        if (!self.receiver.isUndef()) {
            const r = self.receiver;
            self.receiver = .undef;
            r.drop();
        }

        if (!self.resume_val.isUndef()) {
            const rv = self.resume_val;
            self.resume_val = .undef;
            rv.drop();
        }

        if (!self.yield_val.isUndef()) {
            const yv = self.yield_val;
            self.yield_val = .undef;
            yv.drop();
        }
        self.resume_throw = false;
        self.resume_return = false;
        self.is_suspended = false;
        self.did_yield = false;
    }

    fn clear(self: *AsyncFrame) void {
        self.clearFrameOnly();
        if (self.out) |o| {
            self.out = null;
            o.drop();
        }

        if (self.gen_queue.items.len > 0) {
            for (self.gen_queue.items) |req| {
                req.arg.drop();
                req.out.drop();
            }

            self.gen_queue.clearRetainingCapacity();
        }
    }

    fn deinit(self: *AsyncFrame) void {
        if (self.gen_mode == .sync_gen and self.gen_state == .completed and self.yield_val.isUndef()) {
            @branchHint(.likely);
            if (!Microtasks.pool_closed and pool_len < max_pool) {
                pool[pool_len] = self;
                pool_len += 1;
                return;
            }
            self.destroyFrame();
            return;
        }
        if (self.gen_mode == .sync_gen) {
            self.clearFrameOnly();
        } else {
            Microtasks.unregisterSuspended(self);
            self.clear();
        }
        if (!Microtasks.pool_closed and pool_len < max_pool) {
            pool[pool_len] = self;
            pool_len += 1;
            return;
        }

        self.destroyFrame();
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
        if (is_reject) {
            PromiseBuiltin.rejectPromise(out, val);
        } else {
            PromiseBuiltin.resolvePromise(out, val);
        }

        out.drop();
    }

    fn finishResolve(self: *AsyncFrame, val: V) void {
        self.finish(val, false);
    }

    fn finishReject(self: *AsyncFrame, err: V) void {
        self.finish(err, true);
    }

    fn start(
        slot_count: usize,
        init_fn: *const fn (*Collection, Frame) void,
        step_fn: *const fn (*Collection) void,
        frame: Frame,
    ) V {
        if (!use_arc) fail("Promise and async require ARC");
        const out_v = PromiseBuiltin.makePromise();
        const af_v = Collection.initEmbeddedAsyncFrame(alloc(slot_count, frame, out_v.asCol(), step_fn));
        defer af_v.drop();
        init_fn(af_v.asCol(), frame);
        if (process_exiting) {
            af_v.asCol().data.async_frame.?.clear();
        } else if (pending != null) {
            af_v.asCol().data.async_frame.?.finishReject(Flow.caught());
        } else step_fn(af_v.asCol());
        return out_v;
    }
};
