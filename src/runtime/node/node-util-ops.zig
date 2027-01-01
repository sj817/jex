// node:util helper operations (stripVT, promisify, callbackify, typeCheck).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeUtil = _zls.NodeUtil;
const NodeUtilTypesExtra = _zls.NodeUtilTypesExtra;
const PromiseBuiltin = _zls.PromiseBuiltin;
const PromiseComb = _zls.PromiseComb;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeUtilAssertOps = struct {
    const eq = NodeUtil.eq;
    const push = NodeUtil.push;
    const pushCh = NodeUtil.pushCh;
    const pushDrop = NodeUtil.pushDrop;
    const pushFmt = NodeUtil.pushFmt;
    const typeErr = NodeUtil.typeErr;

    fn stripVT(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isStr()) return typeErr("The \"str\" argument must be of type string");

        const s = v.asStr().bytes;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;

        while (i < s.len) {
            if (s[i] == 0x1B and i + 1 < s.len) {
                const next = s[i + 1];
                if (std.mem.indexOfScalar(u8, "]PX^_", next) != null) {
                    var j = i + 2;
                    while (j < s.len) : (j += 1) {
                        if (next == ']' and s[j] == 0x07) {
                            i = j + 1;
                            break;
                        }
                        if (s[j] == 0x1B and j + 1 < s.len and s[j + 1] == '\\') {
                            i = j + 2;
                            break;
                        }
                    }
                    if (j < s.len) continue;
                } else {
                    var j = if (next == '[') i + 2 else i + 1;
                    if (next == '[') {
                        while (j < s.len and s[j] >= 0x30 and s[j] <= 0x3F) : (j += 1) {}
                    }
                    while (j < s.len and s[j] >= 0x20 and s[j] <= 0x2F) : (j += 1) {}
                    const lo: u8 = if (next == '[') 0x40 else 0x30;
                    if (j < s.len and s[j] >= lo and s[j] <= 0x7E) {
                        i = j + 1;
                        continue;
                    }
                }
            }
            pushCh(&out, s[i]);
            i += 1;
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn promisifyCb(frame: Frame) V {
        defer frame.releaseExtra(2);
        const err = Builtins.arg(frame.args, 0);
        const val = Builtins.arg(frame.args, 1);
        if (!err.isNil() and !err.isUndef()) {
            val.drop();
            PromiseBuiltin.rejectPromise(frame.env[0].asCol(), err);
        } else PromiseBuiltin.resolvePromise(frame.env[0].asCol(), val);
        return .undef;
    }

    fn promisifyWrapper(frame: Frame) V {
        const p = Collection.makePromise();
        const call_args = allocator.alloc(V, frame.args.len + 1) catch @panic("out of memory");
        defer allocator.free(call_args);
        @memcpy(call_args[0..frame.args.len], frame.args);
        call_args[frame.args.len] = Callable.make(promisifyCb, 2, 0, &.{p.read()});
        frame.env[0].asCall().call(call_args).drop();
        if (pending != null) PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
        return p;
    }

    fn promisify(args: []const V) V {
        if (!use_arc) fail("util.promisify requires ARC");
        defer Builtins.release(args);
        const orig = Builtins.arg(args, 0);
        if (!orig.isCall()) {
            return typeErr("The \"original\" argument must be of type function");
        } else {
            return Callable.make(promisifyWrapper, 64, 0, &.{orig.read()});
        }
    }

    fn callbackifyDone(frame: Frame) V {
        defer frame.releaseExtra(1);
        const v = Builtins.arg(frame.args, 0);
        if (frame.env[1].asBool()) {
            frame.env[0].asCall().call(&.{ V.nil, v }).drop();
        } else {
            frame.env[0].asCall().call(&.{v}).drop();
        }
        return .undef;
    }

    fn callbackifyWrapper(frame: Frame) V {
        if (frame.args.len == 0 or !frame.args[frame.args.len - 1].isCall()) {
            Builtins.release(frame.args);
            return typeErr("The last argument must be of type function");
        }
        const cb = frame.args[frame.args.len - 1];
        defer cb.drop();
        const res = Flow.checked(frame.env[0].asCall().call(frame.args[0 .. frame.args.len - 1])) orelse
            return .undef;
        const p = PromiseComb.resolve(&.{res});
        defer p.drop();
        PromiseBuiltin.attachReaction(p.asCol(), .{
            .on_fulfilled = Callable.make(callbackifyDone, 1, 0, &.{ cb.read(), boolean(true) }),
            .on_rejected = Callable.make(callbackifyDone, 1, 0, &.{ cb.read(), boolean(false) }),
        });
        return .undef;
    }

    fn callbackify(args: []const V) V {
        if (!use_arc) fail("util.callbackify requires ARC");
        defer Builtins.release(args);
        const orig = Builtins.arg(args, 0);
        if (!orig.isCall()) {
            return typeErr("The \"original\" argument must be of type function");
        } else {
            return Callable.make(callbackifyWrapper, 64, 0, &.{orig.read()});
        }
    }

    fn typeCheck(comptime name: []const u8, args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (NodeUtilTypesExtra.checkValue(name, v)) |hit| return boolean(hit);
        if (!v.isCol()) return boolean(false);
        const c = v.asCol();
        if (comptime eq(u8, name, "isNativeError")) return boolean(c.is_error);
        if (comptime eq(u8, name, "isUint8Array")) return boolean(c.kind == .bytes);
        if (comptime eq(u8, name, "isBigInt64Array")) {
            const ok = if (comptime feat.binary)
                c.kind == .typed_array and c.data.typed_array.?.elem_kind == .bigint64
            else
                false;
            return boolean(ok);
        }
        if (comptime eq(u8, name, "isBigUint64Array")) {
            const ok = if (comptime feat.binary)
                c.kind == .typed_array and c.data.typed_array.?.elem_kind == .biguint64
            else
                false;
            return boolean(ok);
        }
        if (comptime eq(u8, name, "isTypedArray")) {
            return boolean(c.kind == .bytes or c.kind == .typed_array);
        }
        if (comptime eq(u8, name, "isArrayBufferView")) {
            return boolean(c.kind == .bytes or c.kind == .typed_array or c.kind == .data_view);
        }
        if (comptime eq(u8, name, "isArrayBuffer") or eq(u8, name, "isAnyArrayBuffer")) {
            return boolean(c.kind == .array_buffer);
        }
        if (comptime eq(u8, name, "isDataView")) return boolean(c.kind == .data_view);
        inline for (.{
            .{ "isDate", .date },
            .{ "isRegExp", .regexp },
            .{ "isMap", .map },
            .{ "isSet", .set },
            .{ "isPromise", .promise },
        }) |k|
            if (comptime eq(u8, name, k[0])) return boolean(c.kind == k[1]);
        return boolean(false);
    }
};
