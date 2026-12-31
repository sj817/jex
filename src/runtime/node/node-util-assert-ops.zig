// Native node:util extra helpers and node:assert implementation (NodeUtilAssertOps, NodeAssert).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Class = _zls.Class;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeUtil = _zls.NodeUtil;
const NodeUtilTypesExtra = _zls.NodeUtilTypesExtra;
const PromiseBuiltin = _zls.PromiseBuiltin;
const PromiseComb = _zls.PromiseComb;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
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
                    if (j < s.len and s[j] >= (if (next == '[') @as(u8, 0x40) else 0x30) and s[j] <= 0x7E) {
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
        return if (!orig.isCall()) typeErr("The \"original\" argument must be of type function") else Callable.make(promisifyWrapper, 64, 0, &.{orig.read()});
    }

    fn callbackifyDone(frame: Frame) V {
        defer frame.releaseExtra(1);
        const v = Builtins.arg(frame.args, 0);
        if (frame.env[1].asBool()) frame.env[0].asCall().call(&.{ V.nil, v }).drop() else frame.env[0].asCall().call(&.{v}).drop();
        return .undef;
    }

    fn callbackifyWrapper(frame: Frame) V {
        if (frame.args.len == 0 or !frame.args[frame.args.len - 1].isCall()) {
            Builtins.release(frame.args);
            return typeErr("The last argument must be of type function");
        }
        const cb = frame.args[frame.args.len - 1];
        defer cb.drop();
        const res = Flow.checked(frame.env[0].asCall().call(frame.args[0 .. frame.args.len - 1])) orelse return .undef;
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
        return if (!orig.isCall()) typeErr("The \"original\" argument must be of type function") else Callable.make(callbackifyWrapper, 64, 0, &.{orig.read()});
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
            return boolean(if (comptime feat.binary) c.kind == .typed_array and c.data.typed_array.?.elem_kind == .bigint64 else false);
        }
        if (comptime eq(u8, name, "isBigUint64Array")) {
            return boolean(if (comptime feat.binary) c.kind == .typed_array and c.data.typed_array.?.elem_kind == .biguint64 else false);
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

pub const NodeAssert = struct {
    fn makeAssertionError(actual: V, expected: V, op: []const u8, msg_arg: V, default_msg: []const u8) V {
        if (!msg_arg.isUndef() and msg_arg.isCol() and msg_arg.asCol().is_error) {
            return msg_arg.read();
        }
        const msg_v: V = if (msg_arg.isUndef()) String.adopt(allocator.dupe(u8, default_msg) catch @panic("out of memory")) else if (msg_arg.isStr()) msg_arg.read() else NodeUtil.inspectToString(msg_arg, false);
        const err = Collection.make(false, &.{
            str("name"),
            str("AssertionError"),
            str("code"),
            str("ERR_ASSERTION"),
            str("message"),
            msg_v,
            str("actual"),
            actual.read(),
            str("expected"),
            expected.read(),
            str("operator"),
            str(op),
            str("generatedMessage"),
            boolean(msg_arg.isUndef()),
        });
        err.asCol().is_error = true;
        return err;
    }

    fn throwAssertion(actual: V, expected: V, op: []const u8, msg_arg: V, default_msg: []const u8) V {
        pending = makeAssertionError(actual, expected, op, msg_arg, default_msg);
        return .undef;
    }

    fn ok(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) {
            return throwAssertion(.undef, boolean(true), "==", .undef, "No value argument passed to `assert.ok()`");
        }
        if (!args[0].truthy()) {
            return throwAssertion(args[0], boolean(true), "==", Builtins.arg(args, 1), "The expression evaluated to a falsy value");
        }
        return .undef;
    }

    fn equal(args: []const V, strict: bool, negated: bool) V {
        defer Builtins.release(args);
        const a = Builtins.arg(args, 0);
        const b = Builtins.arg(args, 1);
        if ((if (strict) V.sameValue(a, b) else NodeUtil.loosePrimEq(a, b)) != negated) {
            return .undef;
        }
        return throwAssertion(a, b, if (strict) (if (negated) "notStrictEqual" else "strictEqual") else (if (negated) "!=" else "=="), Builtins.arg(args, 2), if (negated) "Expected values not to be equal" else "Expected values to be equal");
    }

    fn deep(args: []const V, strict: bool, negated: bool) V {
        defer Builtins.release(args);
        const a = Builtins.arg(args, 0);
        const b = Builtins.arg(args, 1);
        if (NodeUtil.deepEqual(a, b, strict) != negated) return .undef;
        return throwAssertion(a, b, if (strict) (if (negated) "notDeepStrictEqual" else "deepStrictEqual") else (if (negated) "notDeepEqual" else "deepEqual"), Builtins.arg(args, 2), if (negated) "Expected values not to be deeply equal" else "Expected values to be deeply equal");
    }

    fn regexMatches(re: *const RegexObject, text: []const u8) bool {
        if (comptime !feat.regex) return false;
        const units = Builtins.units(text);
        defer allocator.free(units);
        const m = RegexVm.execAt(re, units, 0, re.flags.sticky) orelse return false;
        m.deinit();
        return true;
    }

    fn validateError(err: V, validator: V) bool {
        if (validator.isUndef()) return true;
        if (validator.isCol()) return switch (validator.asCol().kind) {
            .regexp => blk: {
                const s = NodeUtil.inspectToString(err, false);
                defer s.drop();
                break :blk regexMatches(validator.asCol().data.regex.?, s.asStr().bytes);
            },
            .object => blk: {
                if (validator.asCol().is_class) {
                    break :blk Class.instance(err.read(), validator.read()).truth();
                }
                if (!err.isCol() or err.asCol().kind != .object) break :blk false;
                const vc = validator.asCol();
                if (vc.isDense()) {
                    var kbuf: [ShapeTable.max_dense_props]V = undefined;
                    const n = ShapeTable.fillKeys(vc.shape_id, kbuf[0..vc.items.len]);
                    for (0..n) |i| {
                        const slot = err.asCol().lookup(kbuf[i].asStr().bytes) orelse break :blk false;
                        const exp = vc.items[i];
                        if (!(if (exp.isCol() and exp.asCol().kind == .regexp and slot.*.isStr()) regexMatches(exp.asCol().data.regex.?, slot.*.asStr().bytes) else NodeUtil.deepEqual(slot.*, exp, true))) {
                            break :blk false;
                        }
                    }
                    break :blk true;
                }
                var i: usize = 0;
                while (i < vc.items.len) : (i += 2) {
                    if (!vc.items[i].isStr()) continue;
                    const slot = err.asCol().lookup(vc.items[i].asStr().bytes) orelse break :blk false;
                    const exp = vc.items[i + 1];
                    if (!(if (exp.isCol() and exp.asCol().kind == .regexp and slot.*.isStr()) regexMatches(exp.asCol().data.regex.?, slot.*.asStr().bytes) else NodeUtil.deepEqual(slot.*, exp, true))) {
                        break :blk false;
                    }
                }
                break :blk true;
            },
            else => false,
        };
        if (!validator.isCall()) return false;
        const res = validator.asCall().call(&.{err.read()});
        defer res.drop();
        return pending == null and res.truthy();
    }

    fn checkCaught(err: V, validator: V, msg: V, expect: bool, op_ok: []const u8, op_bad: []const u8) ?V {
        const matched = validateError(err, validator);
        if (pending != null) return Flow.caught();
        if (expect) return if (matched) null else makeAssertionError(err, validator, op_ok, msg, "The error did not match expected criteria");
        return if (matched) makeAssertionError(err, .undef, op_bad, msg, "Got unwanted exception") else err.read();
    }

    fn parseErrorArgs(args: []const V) ?struct { val: V, msg: V } {
        const a1 = Builtins.arg(args, 1);
        const a2 = Builtins.arg(args, 2);
        if (a1.isStr() and a2.isUndef()) return .{ .val = .undef, .msg = a1 };
        return if (a1.isStr()) null else .{ .val = a1, .msg = a2 };
    }

    fn throwsCheck(args: []const V, expect_throw: bool) V {
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        if (!fn_v.isCall()) {
            return NodeUtil.typeErr("The \"fn\" argument must be of type function");
        }
        const ea = parseErrorArgs(args) orelse return NodeUtil.typeErr("The \"error\" argument must be an instance of RegExp, Function, or Object");
        fn_v.asCall().call(&.{}).drop();
        if (pending == null) return if (expect_throw) throwAssertion(.undef, ea.val, "throws", ea.msg, "Missing expected exception") else .undef;
        const err = Flow.caught();
        defer err.drop();
        if (checkCaught(err, ea.val, ea.msg, expect_throw, "throws", "doesNotThrow")) |out_err| {
            pending = out_err;
        }
        return .undef;
    }

    fn rejectsDone(frame: Frame) V {
        defer frame.releaseExtra(1);
        const val = Builtins.arg(frame.args, 0);
        defer val.drop();
        const out_p = frame.env[0].asCol();
        const expect_reject = frame.env[1].asBool();
        const out_err: ?V = if (frame.env[4].asBool()) checkCaught(val, frame.env[2], frame.env[3], expect_reject, "rejects", "doesNotReject") else if (expect_reject) makeAssertionError(.undef, frame.env[2], "rejects", frame.env[3], "Missing expected rejection") else null;
        if (out_err) |e| PromiseBuiltin.rejectPromise(out_p, e) else PromiseBuiltin.resolvePromise(out_p, .undef);
        return .undef;
    }

    fn rejectedCode(code: []const u8, msg: []const u8) V {
        const out_p = Collection.makePromise();
        const err = Collection.make(false, &.{ str("name"), str("TypeError"), str("message"), str(msg), str("code"), str(code) });
        err.asCol().is_error = true;
        PromiseBuiltin.rejectPromise(out_p.asCol(), err);
        return out_p;
    }

    fn rejectsCheck(args: []const V, expect_reject: bool) V {
        if (!use_arc) fail("Promise and async require ARC");
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        const ea = parseErrorArgs(args) orelse return rejectedCode("ERR_INVALID_ARG_TYPE", "The \"error\" argument must be an instance of RegExp, Function, or Object");
        const target_p: V = if (first.isCall()) blk: {
            const res = first.asCall().call(&.{});
            if (pending != null) {
                res.drop();
                const p = Collection.makePromise();
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
                break :blk p;
            }
            if (res.isCol() and res.asCol().kind == .promise) break :blk res;
            res.drop();
            return rejectedCode("ERR_INVALID_RETURN_VALUE", "Expected instance of Promise to be returned from the \"asyncFn\" function");
        } else if (first.isCol() and first.asCol().kind == .promise) first.read() else return rejectedCode("ERR_INVALID_ARG_TYPE", "The \"asyncFn\" argument must be of type function or an instance of Promise");
        defer target_p.drop();
        const out_p = Collection.makePromise();
        PromiseBuiltin.attachReaction(target_p.asCol(), .{
            .on_fulfilled = Callable.make(rejectsDone, 1, 0, &.{ out_p.read(), boolean(expect_reject), ea.val.read(), ea.msg.read(), boolean(false) }),
            .on_rejected = Callable.make(rejectsDone, 1, 0, &.{ out_p.read(), boolean(expect_reject), ea.val.read(), ea.msg.read(), boolean(true) }),
        });
        return out_p;
    }

    fn matchCheck(args: []const V, expect_match: bool) V {
        defer Builtins.release(args);
        const text = Builtins.arg(args, 0);
        const rx = Builtins.arg(args, 1);
        const msg = Builtins.arg(args, 2);
        if (!rx.isCol() or rx.asCol().kind != .regexp) {
            return NodeUtil.typeErr("The \"regexp\" argument must be an instance of RegExp");
        }
        const op = if (expect_match) "match" else "doesNotMatch";
        if (!text.isStr()) {
            return throwAssertion(text, rx, op, msg, "The \"string\" argument must be of type string");
        }
        if (regexMatches(rx.asCol().data.regex.?, text.asStr().bytes) != expect_match) {
            return throwAssertion(text, rx, op, msg, if (expect_match) "The input did not match the regular expression" else "The input was expected to not match the regular expression");
        }
        return .undef;
    }

    fn failCall(args: []const V) V {
        defer Builtins.release(args);
        return throwAssertion(.undef, .undef, "fail", Builtins.arg(args, 0), "Failed");
    }

    fn ifError(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (!val.isNil() and !val.isUndef()) {
            return throwAssertion(val, .nil, "ifError", .undef, "ifError got unwanted exception");
        }
        return .undef;
    }
};
// @jex-rt:end
