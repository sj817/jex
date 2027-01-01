// ES2025 disposable resource helpers and Object prototype methods.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Collections = _zls.Collections;
const DateBuiltin = _zls.DateBuiltin;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GlobalStatics = _zls.GlobalStatics;
const GlobalThisOps = _zls.GlobalThisOps;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const ObjectProtoOps = _zls.ObjectProtoOps;
const Objects = _zls.Objects;
const PromiseBuiltin = _zls.PromiseBuiltin;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Es2025Disposable = struct {
    const attachBoundCtor = Es2025Extra.attachBoundCtor;
    const makeSuppressed = Es2025Extra.makeSuppressed;
    const ta_arr_methods = Es2025Extra.ta_arr_methods;

    fn findDisposeMethod(c: *Collection, is_async: bool) ?Callable {
        if (comptime !feat.symbol) return null;
        if (is_async) {
            if (c.lookupSymbol(SymbolRuntime.ASYNC_DISPOSE_ID)) |slot| {
                if (!slot.*.isUndef() and !slot.*.isNil()) {
                    return if (slot.*.isCall())
                        slot.asCall()
                    else
                        null;
                }
            }
        }

        if (c.lookupSymbol(SymbolRuntime.DISPOSE_ID)) |slot| {
            return if (slot.*.isCall())
                slot.asCall()
            else
                null;
        }

        return null;
    }

    fn disposeTarget(val: V) ?*Collection {
        if (!val.isCol()) return null;
        return if (val.asCol().kind == .object)
            val.asCol()
        else
            val.asCol().props;
    }

    fn checkDisposable(val: V, is_async: bool) V {
        if (val.isNil() or val.isUndef()) return val;
        if (disposeTarget(val)) |target| {
            if (findDisposeMethod(target, is_async) != null) {
                return val;
            }
        }

        val.drop();
        return Flow.throwError("TypeError", "Object is not disposable");
    }

    fn disposeSync(val: V) void {
        if (val.isNil() or val.isUndef()) return;
        if (disposeTarget(val)) |target| {
            if (findDisposeMethod(target, false)) |cb| {
                cb.callWithReceiver(val, &.{}).drop();
            }
        }
    }

    fn disposeAsync(val: V) V {
        if (comptime !feat.async_rt) unreachable;
        if (val.isNil() or val.isUndef()) return PromiseBuiltin.resolveValue(.undef);
        if (disposeTarget(val)) |target| {
            if (findDisposeMethod(target, true)) |cb| {
                const r = cb.callWithReceiver(val, &.{});
                if (pending != null) {
                    r.drop();
                    const p = Collection.makePromise();
                    PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
                    return p;
                }

                return PromiseBuiltin.resolveValue(r);
            }
        }

        return PromiseBuiltin.resolveValue(.undef);
    }

    fn combineSuppressed(disp_err: V, prior_err: V) V {
        return makeSuppressed(str("An error was suppressed during disposal."), disp_err, prior_err);
    }

    pub fn objectCall(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        if (v.isCol() or v.isCall()) return v.read();
        return Collection.make(false, &.{});
    }

    pub fn bindCtorProto(args: []const V) V {
        defer Builtins.release(args);

        const fn_v = Builtins.arg(args, 0);
        const proto = Builtins.arg(args, 1);
        if (fn_v.isCall()) {
            const p = CallableProps.ensureProps(fn_v.asCall());
            if (p.lookup("prototype") == null) {
                CallableProps.appendRaw(p, str("prototype"), proto.read());
                attachBoundCtor(fn_v.asCall(), proto, p);
            }
        }

        return fn_v.read();
    }

    fn protoMethod(comptime name: []const u8) V {
        const S = struct {
            fn run(frame: Frame) V {
                const recv = frame.receiver.read();
                if (comptime feat.binary and Builtins.inList(ta_arr_methods, name)) {
                    if (recv.isCol() and (recv.asCol().kind == .typed_array or recv.asCol().kind == .bytes)) {
                        defer Builtins.release(frame.args);

                        const arr = Objects.arrayFrom(&.{recv});
                        defer arr.drop();

                        return Builtins.array(name, arr, arr.asCol(), frame.args);
                    }
                }

                return Builtins.method(name, recv, frame.args);
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = 1, .named = 0, .env = null });
    }

    fn objToString(frame: Frame) V {
        Builtins.release(frame.args);
        return ObjectProtoOps.toStringCall(&.{frame.receiver.read()});
    }

    fn objHasOwn(frame: Frame) V {
        const key = Builtins.arg(frame.args, 0).read();
        Builtins.release(frame.args);
        return ObjectProtoOps.hasOwnCall(&.{ frame.receiver.read(), key });
    }

    fn objValueOf(frame: Frame) V {
        Builtins.release(frame.args);
        return frame.receiver.read();
    }

    pub fn applyAccessorDesc(c: *Collection, owner: ?*Collection, key: V, desc_v: V) ?bool {
        const g_slot = desc_v.asCol().lookup("get");
        const s_slot = desc_v.asCol().lookup("set");
        if (g_slot == null and s_slot == null) return null;
        if (c.is_frozen) {
            _ = Flow.throwError("TypeError", "Cannot redefine property");
            return false;
        }

        const kname = key.asStr().bytes;
        if (!LangOps.hasOwnPublic(c, kname) and !c.is_extensible) {
            _ = Flow.throwError("TypeError", "Cannot define property, object is not extensible");
            return false;
        }

        inline for (.{
            .{ g_slot, "Getter must be a function" }, .{ s_slot, "Setter must be a function" },
        }) |pair| {
            if (pair[0]) |sl| {
                if (!sl.*.isUndef()) {
                    if (!sl.*.isCall()) {
                        _ = Flow.throwError("TypeError", pair[1]);
                        return false;
                    }

                    if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                        if (sl.storage()) |n| {
                            Collection.epoch += 1;
                            if (n.reaches(c) or (owner != null and n.reaches(owner.?))) {
                                fail("cyclic reference");
                            }
                        }
                    }
                }
            }
        }

        if (comptime feat.lang_ops) _ = LangOps.removeRawKey(c, kname);
        inline for (.{ .{ g_slot, "\x00g:" }, .{ s_slot, "\x00s:" } }) |pair| {
            if (pair[0]) |sl| {
                const ak = std.mem.concat(allocator, u8, &.{ pair[1], kname }) catch @panic("out of memory");
                if (c.lookup(ak)) |dest| {
                    allocator.free(ak);
                    dest.replace(sl.read());
                } else CallableProps.appendRaw(c, String.adopt(ak), sl.read());
            }
        }

        return true;
    }

    pub fn objCtor(frame: Frame) V {
        return objectCall(frame.args);
    }

    pub fn isObjectInstance(value: V) bool {
        if (value.isCall()) return true;
        if (!value.isCol()) return false;
        const k = value.asCol().kind;
        if (((comptime feat.bigint) and k == .bigint) or ((comptime feat.symbol) and k == .symbol)) {
            return false;
        }

        if (k != .object) return true;
        if (Objects.proto_sentinels[0]) |op| {
            if (value.asCol().id == op.id) {
                return false;
            }
        }

        var cur: ?*Collection = value.asCol();
        var depth: usize = 0;
        while (cur) |col| : (depth += 1) {
            if (depth >= 32) return false;
            const sl = col.lookup("\x00proto") orelse return true;
            if (sl.*.isNil()) return false;
            cur = CallableProps.nextProto(col);
        }

        return true;
    }

    fn objProtoGet(frame: Frame) V {
        Builtins.release(frame.args);
        return ObjectExtra.getPrototypeOf(&.{frame.receiver.read()});
    }

    fn objProtoSet(frame: Frame) V {
        const proto = Builtins.arg(frame.args, 0).read();
        Builtins.release(frame.args);
        const res = ObjectExtra.setPrototypeOf(&.{ frame.receiver.read(), proto });
        res.drop();
        return .undef;
    }

    fn objIsPrototypeOf(frame: Frame) V {
        const v = Builtins.arg(frame.args, 0);
        defer Builtins.release(frame.args);

        if (frame.receiver.isNil() or frame.receiver.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }

        if ((!v.isCol() and !v.isCall()) or !frame.receiver.isCol()) return boolean(false);
        const target_id = frame.receiver.asCol().id;
        var cur = ObjectExtra.getPrototypeOf(&.{v.read()});
        var depth: usize = 0;
        while (cur.isCol() and depth < 32) : (depth += 1) {
            if (cur.asCol().id == target_id) {
                cur.drop();
                return boolean(true);
            }

            cur = ObjectExtra.getPrototypeOf(&.{cur});
        }

        cur.drop();
        return boolean(false);
    }

    fn arrToString(frame: Frame) V {
        Builtins.release(frame.args);
        if (frame.receiver.isCol() and frame.receiver.asCol().kind == .array) {
            return Builtins.array("join", frame.receiver, frame.receiver.asCol(), &.{});
        }

        return ObjectProtoOps.toStringCall(&.{frame.receiver.read()});
    }

    fn tableSizeGetter(comptime kind: Collection.Kind, comptime err_msg: []const u8) *const fn (Frame) V {
        const S = struct {
            fn run(frame: Frame) V {
                Builtins.release(frame.args);
                if (frame.receiver.isCol() and frame.receiver.asCol().kind == kind) {
                    return num(@floatFromInt(frame.receiver.asCol().data.table.?.count));
                }

                return Flow.throwError("TypeError", err_msg);
            }
        };
        return S.run;
    }

    fn setCtorName(ctor: V, comptime name: []const u8) void {
        const p = CallableProps.ensureProps(ctor.asCall());
        if (p.lookup("name") == null) {
            CallableProps.appendRaw(p, str("name"), str(name));
        }
    }

    pub fn populateProto(comptime idx: usize, col: *Collection) void {
        if (comptime idx == 0) {
            inline for (.{
                .{ "toString", objToString, 0, 0 },
                .{ "toLocaleString", objToString, 0, 0 },
                .{ "hasOwnProperty", objHasOwn, 1, 0 },
                .{ "valueOf", objValueOf, 0, 0 },
                .{ "propertyIsEnumerable", objHasOwn, 1, 0 },
                .{ "isPrototypeOf", objIsPrototypeOf, 1, 0 },
                .{ "constructor", objCtor, 1, GlobalStatics.OBJ_ID },
                .{ "\x00g:__proto__", objProtoGet, 0, 0 },
                .{ "\x00s:__proto__", objProtoSet, 1, 0 },
            }) |e| {
                const fn_v = V.makeCall(.{ .code = e[1], .arity = e[2], .named = e[3], .env = null });
                if (comptime std.mem.eql(u8, e[0], "constructor")) setCtorName(fn_v, "Object");
                CallableProps.appendRaw(col, str(e[0]), fn_v);
            }
        } else if (comptime idx == 1) {
            inline for (.{
                "slice",
                "flat",
                "flatMap",
                "concat",
                "push",
                "pop",
                "shift",
                "unshift",
                "splice",
                "join",
                "indexOf",
                "lastIndexOf",
                "includes",
                "forEach",
                "map",
                "filter",
                "some",
                "every",
                "reduce",
                "reduceRight",
                "find",
                "findIndex",
                "reverse",
                "sort",
                "fill",
                "at",
                "keys",
                "values",
                "entries",
            }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(
                col,
                str("toString"),
                V.makeCall(.{ .code = arrToString, .arity = 0, .named = 0, .env = null }),
            );
            const c = GlobalStatics.wrapFn(Objects.arrayNew, 1, 2);
            setCtorName(c, "Array");
            CallableProps.appendRaw(col, str("constructor"), c);
        } else if (comptime idx == 2) {
            inline for (.{
                "slice",
                "split",
                "trim",
                "trimStart",
                "trimEnd",
                "toLowerCase",
                "toUpperCase",
                "indexOf",
                "lastIndexOf",
                "replace",
                "replaceAll",
                "charAt",
                "charCodeAt",
                "codePointAt",
                "substr",
                "substring",
                "startsWith",
                "endsWith",
                "includes",
                "padStart",
                "padEnd",
                "repeat",
                "concat",
                "at",
                "toString",
                "valueOf",
            }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            if (comptime feat.regex) {
                inline for (.{
                    "match", "search", "matchAll",
                }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            }

            const c = GlobalStatics.wrapFn(NumberBuiltin.stringCall, 1, 3);
            setCtorName(c, "String");
            CallableProps.appendRaw(col, str("constructor"), c);
        } else if (comptime idx == 3) {
            inline for (.{ "toString", "toFixed" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            const c = GlobalStatics.wrapFn(NumberBuiltin.numberCall, 1, 4);
            setCtorName(c, "Number");
            CallableProps.appendRaw(col, str("constructor"), c);
        } else if (comptime idx == 4) {
            inline for (.{
                "call", "apply", "bind", "toString",
            }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
        } else if (comptime idx == 5) {
            GlobalThisOps.populate(col);
        } else if (comptime idx == 6) {
            if (comptime feat.regex) {
                inline for (.{
                    "exec", "test", "toString",
                }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
                const c = V.makeCall(.{
                    .code = GlobalThisOps.regexCtor,
                    .arity = 2,
                    .named = GlobalStatics.BASE_ID + 10,
                    .env = null,
                });
                setCtorName(c, "RegExp");
                CallableProps.appendRaw(col, str("constructor"), c);
            }
        } else if (comptime idx == 7) {
            if (comptime feat.date) {
                inline for (.{
                    "toISOString", "getTime", "valueOf", "toString", "toJSON", "toUTCString",
                }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
                const c = GlobalStatics.wrapFn(DateBuiltin.dateNew, 7, 9);
                setCtorName(c, "Date");
                CallableProps.appendRaw(col, str("constructor"), c);
            }
        } else if (comptime idx == 8) {
            inline for (.{
                "get", "set", "has", "delete", "clear", "forEach", "keys", "values", "entries",
            }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(
                col,
                str("\x00g:size"),
                V.makeCall(.{
                    .code = tableSizeGetter(
                        .map,
                        "Method get Map.prototype.size called on incompatible receiver",
                    ),
                    .arity = 0,
                    .named = 0,
                    .env = null,
                }),
            );
            const c = GlobalStatics.wrapFn(Collections.mapNew, 0, 6);
            setCtorName(c, "Map");
            CallableProps.appendRaw(col, str("constructor"), c);
        } else if (comptime idx == 9) {
            inline for (.{
                "add", "has", "delete", "clear", "forEach", "keys", "values", "entries",
            }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(
                col,
                str("\x00g:size"),
                V.makeCall(.{
                    .code = tableSizeGetter(
                        .set,
                        "Method get Set.prototype.size called on incompatible receiver",
                    ),
                    .arity = 0,
                    .named = 0,
                    .env = null,
                }),
            );
            const c = GlobalStatics.wrapFn(Collections.setNew, 0, 7);
            setCtorName(c, "Set");
            CallableProps.appendRaw(col, str("constructor"), c);
        } else if (comptime idx == 10) {
            if (comptime feat.weak) {
                inline for (.{
                    "get", "set", "has", "delete",
                }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
                if (use_arc) {
                    const c = GlobalStatics.wrapFn(WeakCollections.weakMapNew, 0, 11);
                    setCtorName(c, "WeakMap");
                    CallableProps.appendRaw(col, str("constructor"), c);
                }
            }
        } else if (comptime idx == 11) {
            if (comptime feat.weak) {
                inline for (.{ "add", "has", "delete" }) |m| CallableProps.appendRaw(
                    col,
                    str(m),
                    protoMethod(m),
                );
                if (use_arc) {
                    const c = GlobalStatics.wrapFn(WeakCollections.weakSetNew, 0, 12);
                    setCtorName(c, "WeakSet");
                    CallableProps.appendRaw(col, str("constructor"), c);
                }
            }
        }
    }
};
