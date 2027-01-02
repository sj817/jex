// Native ES Atomics built-in using Zig hardware atomic ops and std.Thread.Futex (AtomicsBuiltin).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Flow = _zls.Flow;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const AtomicsBuiltin = struct {
    const RmwOp = enum { add, sub, and_op, or_op, xor, xchg };
    var active_waiters = std.atomic.Value(u32).init(0);
    var notify_gen = std.atomic.Value(u64).init(0);
    const IntViewKind = enum { i8_k, u8_k, i16_k, u16_k, i32_k, u32_k };

    const Target = struct {
        bytes: []u8,
        elem_len: usize,
        kind: IntViewKind,
    };

    fn toI32(x: f64) i32 {
        if (!std.math.isFinite(x) or x == 0.0) return 0;
        const t = @trunc(x);
        const m = @mod(t, 4294967296.0);
        const u: u32 = if (m < 0.0)
            @intFromFloat(m + 4294967296.0)
        else
            @intFromFloat(m);
        return @bitCast(u);
    }

    fn toIntVal(comptime T: type, v: V) T {
        const x = if (v.isNum()) v.asNum() else 0.0;
        const bits32: u32 = @bitCast(toI32(x));
        return switch (T) {
            i8 => @bitCast(@as(u8, @truncate(bits32))),
            u8 => @truncate(bits32),
            i16 => @bitCast(@as(u16, @truncate(bits32))),
            u16 => @truncate(bits32),
            i32 => @bitCast(bits32),
            u32 => bits32,
            else => @compileError("unsupported Atomics integer type"),
        };
    }

    fn fromIntVal(comptime T: type, x: T) V {
        return num(switch (T) {
            i8, i16, i32 => @floatFromInt(@as(i64, x)),
            u8, u16, u32 => @floatFromInt(@as(u64, x)),
            else => @compileError("unsupported Atomics integer type"),
        });
    }

    fn resolveTarget(ta_v: V) ?Target {
        if (!ta_v.isCol()) {
            _ = Flow.throwError("TypeError", "Atomics requires an integer TypedArray");
            return null;
        }
        const col = ta_v.asCol();
        if (col.kind == .bytes) {
            const bs = col.data.bytes.?.slice();
            return .{ .bytes = bs, .elem_len = bs.len, .kind = .u8_k };
        }
        if (col.kind != .typed_array) {
            _ = Flow.throwError("TypeError", "Atomics requires an integer TypedArray");
            return null;
        }
        const ta = col.data.typed_array.?;
        const kind: IntViewKind = switch (ta.elem_kind) {
            .int8 => .i8_k,
            .uint8_clamped => .u8_k,
            .int16 => .i16_k,
            .uint16 => .u16_k,
            .int32 => .i32_k,
            .uint32 => .u32_k,
            else => {
                _ = Flow.throwError("TypeError", "Atomics requires integer TypedArray");
                return null;
            },
        };
        return .{ .bytes = ta.byteSlice(), .elem_len = ta.len, .kind = kind };
    }

    fn resolveIndex(idx_v: V, elem_len: usize) ?usize {
        if (!idx_v.isNum()) {
            _ = Flow.throwError("RangeError", "Invalid Atomics index");
            return null;
        }
        const x = idx_v.asNum();
        if (!std.math.isFinite(x)) {
            _ = Flow.throwError("RangeError", "Invalid Atomics index");
            return null;
        }
        const t = @trunc(x);
        if (t < 0 or t >= @as(f64, @floatFromInt(elem_len))) {
            _ = Flow.throwError("RangeError", "Atomics index out of bounds");
            return null;
        }
        return @intFromFloat(t);
    }

    fn ptrAt(comptime T: type, bytes: []u8, idx: usize) ?*T {
        const off = idx * @sizeOf(T);
        if (off + @sizeOf(T) > bytes.len) {
            _ = Flow.throwError("RangeError", "Atomics index out of bounds");
            return null;
        }
        const addr = @intFromPtr(bytes.ptr) + off;
        if (addr % @alignOf(T) != 0) {
            _ = Flow.throwError("RangeError", "Unaligned Atomics memory address");
            return null;
        }
        return @ptrFromInt(addr);
    }

    fn loadTyped(comptime T: type, bytes: []u8, idx: usize) V {
        const p = ptrAt(T, bytes, idx) orelse return .undef;
        return fromIntVal(T, @atomicLoad(T, p, .seq_cst));
    }

    fn storeTyped(comptime T: type, bytes: []u8, idx: usize, val_v: V) V {
        const p = ptrAt(T, bytes, idx) orelse return .undef;
        const val = toIntVal(T, val_v);
        @atomicStore(T, p, val, .seq_cst);
        return fromIntVal(T, val);
    }

    fn rmwTyped(comptime T: type, op: RmwOp, bytes: []u8, idx: usize, val_v: V) V {
        const p = ptrAt(T, bytes, idx) orelse return .undef;
        const val = toIntVal(T, val_v);
        const old: T = switch (op) {
            .add => @atomicRmw(T, p, .Add, val, .seq_cst),
            .sub => @atomicRmw(T, p, .Sub, val, .seq_cst),
            .and_op => @atomicRmw(T, p, .And, val, .seq_cst),
            .or_op => @atomicRmw(T, p, .Or, val, .seq_cst),
            .xor => @atomicRmw(T, p, .Xor, val, .seq_cst),
            .xchg => @atomicRmw(T, p, .Xchg, val, .seq_cst),
        };
        return fromIntVal(T, old);
    }

    fn cmpxchgTyped(comptime T: type, bytes: []u8, idx: usize, exp_v: V, rep_v: V) V {
        const p = ptrAt(T, bytes, idx) orelse return .undef;
        const exp = toIntVal(T, exp_v);
        const rep = toIntVal(T, rep_v);
        const prev = @cmpxchgStrong(T, p, exp, rep, .seq_cst, .seq_cst);
        return fromIntVal(T, prev orelse exp);
    }

    fn dispatchRmw(op: RmwOp, args: []const V) V {
        defer Builtins.release(args);
        const t = resolveTarget(Builtins.arg(args, 0)) orelse return .undef;
        const idx = resolveIndex(Builtins.arg(args, 1), t.elem_len) orelse return .undef;
        const val_v = Builtins.arg(args, 2);
        return switch (t.kind) {
            .i8_k => rmwTyped(i8, op, t.bytes, idx, val_v),
            .u8_k => rmwTyped(u8, op, t.bytes, idx, val_v),
            .i16_k => rmwTyped(i16, op, t.bytes, idx, val_v),
            .u16_k => rmwTyped(u16, op, t.bytes, idx, val_v),
            .i32_k => rmwTyped(i32, op, t.bytes, idx, val_v),
            .u32_k => rmwTyped(u32, op, t.bytes, idx, val_v),
        };
    }

    pub fn load(args: []const V) V {
        defer Builtins.release(args);
        const t = resolveTarget(Builtins.arg(args, 0)) orelse return .undef;
        const idx = resolveIndex(Builtins.arg(args, 1), t.elem_len) orelse return .undef;
        return switch (t.kind) {
            .i8_k => loadTyped(i8, t.bytes, idx),
            .u8_k => loadTyped(u8, t.bytes, idx),
            .i16_k => loadTyped(i16, t.bytes, idx),
            .u16_k => loadTyped(u16, t.bytes, idx),
            .i32_k => loadTyped(i32, t.bytes, idx),
            .u32_k => loadTyped(u32, t.bytes, idx),
        };
    }

    pub fn store(args: []const V) V {
        defer Builtins.release(args);
        const t = resolveTarget(Builtins.arg(args, 0)) orelse return .undef;
        const idx = resolveIndex(Builtins.arg(args, 1), t.elem_len) orelse return .undef;
        const val_v = Builtins.arg(args, 2);
        return switch (t.kind) {
            .i8_k => storeTyped(i8, t.bytes, idx, val_v),
            .u8_k => storeTyped(u8, t.bytes, idx, val_v),
            .i16_k => storeTyped(i16, t.bytes, idx, val_v),
            .u16_k => storeTyped(u16, t.bytes, idx, val_v),
            .i32_k => storeTyped(i32, t.bytes, idx, val_v),
            .u32_k => storeTyped(u32, t.bytes, idx, val_v),
        };
    }

    pub fn add(args: []const V) V {
        return dispatchRmw(.add, args);
    }

    pub fn sub(args: []const V) V {
        return dispatchRmw(.sub, args);
    }

    pub fn andOp(args: []const V) V {
        return dispatchRmw(.and_op, args);
    }

    pub fn orOp(args: []const V) V {
        return dispatchRmw(.or_op, args);
    }

    pub fn xor(args: []const V) V {
        return dispatchRmw(.xor, args);
    }

    pub fn exchange(args: []const V) V {
        return dispatchRmw(.xchg, args);
    }

    pub fn compareExchange(args: []const V) V {
        defer Builtins.release(args);
        const t = resolveTarget(Builtins.arg(args, 0)) orelse return .undef;
        const idx = resolveIndex(Builtins.arg(args, 1), t.elem_len) orelse return .undef;
        const exp_v = Builtins.arg(args, 2);
        const rep_v = Builtins.arg(args, 3);
        return switch (t.kind) {
            .i8_k => cmpxchgTyped(i8, t.bytes, idx, exp_v, rep_v),
            .u8_k => cmpxchgTyped(u8, t.bytes, idx, exp_v, rep_v),
            .i16_k => cmpxchgTyped(i16, t.bytes, idx, exp_v, rep_v),
            .u16_k => cmpxchgTyped(u16, t.bytes, idx, exp_v, rep_v),
            .i32_k => cmpxchgTyped(i32, t.bytes, idx, exp_v, rep_v),
            .u32_k => cmpxchgTyped(u32, t.bytes, idx, exp_v, rep_v),
        };
    }

    pub fn isLockFree(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (!a0.isNum()) return boolean(false);
        const x = @trunc(a0.asNum());
        const ok = x == 1.0 or x == 2.0 or x == 4.0 or x == 8.0;
        return boolean(ok);
    }

    fn resolveInt32Target(ta_v: V, idx_v: V) ?*u32 {
        const t = resolveTarget(ta_v) orelse return null;
        if (t.kind != .i32_k) {
            _ = Flow.throwError("TypeError", "Atomics.wait/notify requires Int32Array");
            return null;
        }
        const idx = resolveIndex(idx_v, t.elem_len) orelse return null;
        return ptrAt(u32, t.bytes, idx);
    }

    pub fn wait(args: []const V) V {
        defer Builtins.release(args);
        const p = resolveInt32Target(Builtins.arg(args, 0), Builtins.arg(args, 1)) orelse return .undef;
        const a2 = Builtins.arg(args, 2);
        const expected: u32 = @bitCast(toI32(if (a2.isNum()) a2.asNum() else 0.0));
        if (@atomicLoad(u32, p, .seq_cst) != expected) return str("not-equal");

        const tmo_v = Builtins.arg(args, 3);
        const gen_before = notify_gen.load(.seq_cst);
        _ = active_waiters.fetchAdd(1, .seq_cst);
        defer _ = active_waiters.fetchSub(1, .seq_cst);
        if (tmo_v.isUndef() or (tmo_v.isNum() and std.math.isPositiveInf(tmo_v.asNum()))) {
            global_io.futexWait(u32, p, expected) catch {};
            return str("ok");
        }
        const ms = if (tmo_v.isNum() and !std.math.isNan(tmo_v.asNum()))
            tmo_v.asNum()
        else
            0.0;
        if (ms <= 0.0) return str("timed-out");
        const max_ns: f64 = @floatFromInt(std.math.maxInt(u64));
        const ns_f = @min(ms * @as(f64, @floatFromInt(std.time.ns_per_ms)), max_ns);
        const timeout: std.Io.Timeout = .{
            .duration = .{ .raw = .fromNanoseconds(@intFromFloat(ns_f)), .clock = .awake },
        };
        global_io.futexWaitTimeout(u32, p, expected, timeout) catch return str("timed-out");
        if (notify_gen.load(.seq_cst) == gen_before) {
            return str("timed-out");
        }
        return str("ok");
    }

    pub fn notify(args: []const V) V {
        defer Builtins.release(args);
        const p = resolveInt32Target(Builtins.arg(args, 0), Builtins.arg(args, 1)) orelse return .undef;
        const cnt_v = Builtins.arg(args, 2);
        const count: u32 = blk: {
            if (cnt_v.isUndef() or (cnt_v.isNum() and std.math.isPositiveInf(cnt_v.asNum()))) {
                break :blk std.math.maxInt(u32);
            }
            const x = if (cnt_v.isNum() and !std.math.isNan(cnt_v.asNum()))
                @trunc(cnt_v.asNum())
            else
                0.0;
            if (x <= 0.0) break :blk 0;
            const max_u: f64 = @floatFromInt(std.math.maxInt(u32));
            break :blk @intFromFloat(@min(x, max_u));
        };
        if (count == 0) return num(0);
        const active = active_waiters.load(.seq_cst);
        if (active == 0) return num(0);
        const woken = @min(count, active);
        _ = notify_gen.fetchAdd(1, .seq_cst);
        global_io.futexWake(u32, p, woken);
        return num(@floatFromInt(woken));
    }
};
