// Native node:perf_hooks (performance.timeOrigin), Timeout/Immediate handles, and node:timers/promises runtime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NumberBuiltin = _zls.NumberBuiltin;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var global_io: std.Io = undefined;
// @jex-zls:end

// @jex-rt:begin
pub const PerfHooks = struct {
    var time_origin_ms: f64 = 0;

    fn init() void {
        const now_ns = std.Io.Clock.real.now(global_io).nanoseconds;
        time_origin_ms = @as(f64, @floatFromInt(now_ns)) / 1_000_000.0;
    }

    fn timeOrigin() V {
        return num(time_origin_ms);
    }
};

pub const TimerHandles = struct {
    const HandleRef = struct { col: *Collection, id: u64 };

    fn cleanup() void {}

    fn getToPrimSym() V {
        return SymbolRuntime.makeWellKnown(SymbolRuntime.TO_PRIMITIVE_ID, "Symbol.toPrimitive");
    }

    fn getDisposeSym() V {
        return SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
    }

    fn statelessFn(comptime code: *const fn (Frame) V, comptime arity: u16) V {
        return V.makeCall(.{ .code = code, .arity = arity, .named = 0, .env = null });
    }

    fn extractHandleId(raw: V, comptime hidden_key: []const u8) ?u64 {
        if (raw.isNum()) {
            if (!std.math.isFinite(raw.asNum()) or raw.asNum() < 1.0) return null;
            return @intFromFloat(@trunc(raw.asNum()));
        }
        if (raw.isCol() and raw.asCol().kind == .object) {
            if (raw.asCol().lookup(hidden_key)) |slot| {
                if (slot.isNum() and std.math.isFinite(slot.asNum()) and slot.asNum() >= 1.0) {
                    return @intFromFloat(@trunc(slot.asNum()));
                }
            }
            return null;
        }
        if (raw.isStr()) {
            const n = NumberBuiltin.stringToNumber(raw.asStr().bytes);
            if (!std.math.isFinite(n) or n < 1.0) return null;
            return @intFromFloat(@trunc(n));
        }
        return null;
    }

    fn requireHandle(frame: Frame, comptime id_key: []const u8) ?HandleRef {
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Illegal invocation");
            return null;
        }
        const col = frame.receiver.asCol();
        const id_slot = col.lookup(id_key) orelse {
            _ = Flow.throwError("TypeError", "Illegal invocation");
            return null;
        };
        if (!id_slot.isNum() or !std.math.isFinite(id_slot.asNum()) or id_slot.asNum() < 1.0) {
            _ = Flow.throwError("TypeError", "Illegal invocation");
            return null;
        }
        return .{ .col = col, .id = @intFromFloat(@trunc(id_slot.asNum())) };
    }

    fn setRefSlot(col: *Collection, refed: bool) void {
        if (col.lookup("\x00refed")) |slot| slot.* = boolean(refed);
    }

    fn getRefSlot(col: *Collection) bool {
        if (col.lookup("\x00refed")) |slot| return slot.isBool() and slot.asBool();
        return false;
    }

    fn timeoutRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        setRefSlot(h.col, true);
        EventLoop.setTimerRef(h.id, true);
        return frame.receiver.read();
    }

    fn timeoutUnrefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        setRefSlot(h.col, false);
        EventLoop.setTimerRef(h.id, false);
        return frame.receiver.read();
    }

    fn timeoutHasRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        return boolean(getRefSlot(h.col));
    }

    fn timeoutRefreshFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        EventLoop.refreshTimer(h.id, getRefSlot(h.col));
        return frame.receiver.read();
    }

    fn timeoutToPrimitiveFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        return num(@floatFromInt(h.id));
    }

    fn timeoutDisposeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00timer_id") orelse return .undef;
        EventLoop.clearTimerById(h.id);
        return .undef;
    }

    fn immediateRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        setRefSlot(h.col, true);
        EventLoop.setImmediateRef(h.id, true);
        return frame.receiver.read();
    }

    fn immediateUnrefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        setRefSlot(h.col, false);
        EventLoop.setImmediateRef(h.id, false);
        return frame.receiver.read();
    }

    fn immediateHasRefFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        return boolean(getRefSlot(h.col));
    }

    fn immediateDisposeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const h = requireHandle(frame, "\x00imm_id") orelse return .undef;
        EventLoop.clearImmediateById(h.id);
        return .undef;
    }

    fn makeTimeoutObj(id: u64) V {
        const id_v = num(@floatFromInt(id));
        if (comptime feat.symbol) {
            return Collection.make(false, &.{
                str("\x00tag"),      str("Timeout"),
                str("\x00timer_id"), id_v,
                str("\x00refed"),    boolean(true),
                str("ref"),          statelessFn(timeoutRefFn, 0),
                str("unref"),        statelessFn(timeoutUnrefFn, 0),
                str("hasRef"),       statelessFn(timeoutHasRefFn, 0),
                str("refresh"),      statelessFn(timeoutRefreshFn, 0),
                getToPrimSym(),      statelessFn(timeoutToPrimitiveFn, 1),
                getDisposeSym(),     statelessFn(timeoutDisposeFn, 0),
            });
        }
        return Collection.make(false, &.{
            str("\x00tag"),      str("Timeout"),
            str("\x00timer_id"), id_v,
            str("\x00refed"),    boolean(true),
            str("ref"),          statelessFn(timeoutRefFn, 0),
            str("unref"),        statelessFn(timeoutUnrefFn, 0),
            str("hasRef"),       statelessFn(timeoutHasRefFn, 0),
            str("refresh"),      statelessFn(timeoutRefreshFn, 0),
        });
    }

    fn makeImmediateObj(id: u64) V {
        const id_v = num(@floatFromInt(id));
        if (comptime feat.symbol) {
            return Collection.make(false, &.{
                str("\x00tag"),    str("Immediate"),
                str("\x00imm_id"), id_v,
                str("\x00refed"),  boolean(true),
                str("ref"),        statelessFn(immediateRefFn, 0),
                str("unref"),      statelessFn(immediateUnrefFn, 0),
                str("hasRef"),     statelessFn(immediateHasRefFn, 0),
                getDisposeSym(),   statelessFn(immediateDisposeFn, 0),
            });
        }
        return Collection.make(false, &.{
            str("\x00tag"),    str("Immediate"),
            str("\x00imm_id"), id_v,
            str("\x00refed"),  boolean(true),
            str("ref"),        statelessFn(immediateRefFn, 0),
            str("unref"),      statelessFn(immediateUnrefFn, 0),
            str("hasRef"),     statelessFn(immediateHasRefFn, 0),
        });
    }
};
// @jex-rt:end
