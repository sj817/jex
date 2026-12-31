// ES2025 runtime helpers: Error.isError, SuppressedError, Object.defineProperties, Object.getOwnPropertyDescriptors, and using/await-using disposal.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Collections = _zls.Collections;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GlobalStatics = _zls.GlobalStatics;
const GlobalThisOps = _zls.GlobalThisOps;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const ObjectProtoOps = _zls.ObjectProtoOps;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const SetExtra = _zls.SetExtra;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Es2025Extra = struct {
    fn isError(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v == .collection and v.collection.is_error);
    }

    const makeDesc = ObjectExtra.makeDescriptor;

    fn makeSuppressed(text: V, err_v: V, sup_v: V) V {
        const value = Collection.make(false, &.{ str("name"), str("SuppressedError"), str("message"), text, str("error"), err_v, str("suppressed"), sup_v });
        value.collection.is_error = true;
        CallStack.attach(value.collection);
        return value;
    }
    fn makeSuppressedError(args: []const V) V {
        defer Builtins.release(args);
        const msg_v = Builtins.arg(args, 2);
        const text = if (msg_v == .undef) str("") else if (msg_v == .str) msg_v.read() else plus(str(""), msg_v.read());
        if (pending != null) {
            text.drop();
            return .undef;
        }
        return makeSuppressed(text, Builtins.arg(args, 0).read(), Builtins.arg(args, 1).read());
    }

    fn applySymbolDescriptor(dst: *Collection, sk: V, desc_v: V) bool {
        if (desc_v != .collection or desc_v.collection.kind != .object) {
            _ = Flow.throwError("TypeError", "Property description must be an object");
            return false;
        }
        const val_slot = desc_v.collection.lookup("value");
        if (dst.lookupSymbol(sk.collection.data.symbol.?.id) != null and val_slot == null) {
            if (!dst.is_frozen) return true;
            _ = Flow.throwError("TypeError", "Cannot redefine property");
            return false;
        }
        dst.assignProp(sk.read(), if (val_slot) |slot| slot.read() else .undef);
        return pending == null;
    }

    fn applyPropsSymbols(dst: *Collection, props: *Collection) bool {
        if (comptime !feat.symbol) return true;
        if (props.isDense()) return true;
        var si: usize = 0;
        while (si < props.items.len) : (si += 2) {
            if (props.items[si] == .collection and props.items[si].collection.kind == .symbol) {
                if (!applySymbolDescriptor(dst, props.items[si], props.items[si + 1])) return false;
            }
        }
        return true;
    }
    fn defineProperties(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target != .collection and target != .callable) return Flow.throwError("TypeError", "Object.defineProperties called on non-object");
        const props = Builtins.arg(args, 1);
        if (props == .nil or props == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        if (!use_arc) fail("Object.defineProperties requires ARC");
        const resolved = CallableProps.resolveMetaTarget(target, true) orelse return Flow.throwError("TypeError", "Object.defineProperties target must be a plain object");
        if (comptime !feat.obj_extra) unreachable;
        if (props == .str) return if (props.str.bytes.len > 0) Flow.throwError("TypeError", "Property description must be an object") else target.read();
        if (props != .collection) return target.read();
        const pc = props.collection;
        switch (pc.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(pc, pc.is_error);
                defer {
                    Builtins.release(keys);
                    allocator.free(keys);
                }
                for (keys) |kv| {
                    const desc_v = LangOps.readOwnProp(props, kv.str.bytes) orelse .undef;
                    defer desc_v.drop();
                    if (pending != null or !ObjectExtra.applyDescriptor(resolved.props, resolved.owner, kv, desc_v) or pending != null) return .undef;
                }
                if (!applyPropsSymbols(resolved.props, pc)) return .undef;
            },
            .array => for (pc.items, 0..) |desc_v, i| {
                const kv = Objects.indexKey(i);
                defer kv.drop();
                if (!ObjectExtra.applyDescriptor(resolved.props, resolved.owner, kv, desc_v) or pending != null) return .undef;
            },
            .bytes => if (comptime feat.binary) if (pc.data.bytes.?.len > 0) return Flow.throwError("TypeError", "Property description must be an object"),
            .typed_array => if (comptime feat.binary) if (pc.data.typed_array.?.len > 0) return Flow.throwError("TypeError", "Property description must be an object"),
            else => {},
        }
        return target.read();
    }

    fn collectObjectDescs(c: *Collection, pack: *Pack, wr: bool, cfg: bool) void {
        const keys = Objects.ownVisibleKeys(c, false);
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }
        for (keys) |kv| {
            const k = kv.str.bytes;
            if (c.lookup(k)) |slot| {
                pack.add(kv.read());
                pack.add(makeDesc(slot.read(), wr, !LangOps.isErrorHiddenKey(c, k), cfg));
                continue;
            }
            const g = LangOps.lookupAccessor(c, "\x00g:", k);
            const s = LangOps.lookupAccessor(c, "\x00s:", k);
            if (g != null or s != null) {
                pack.add(kv.read());
                pack.add(Collection.make(false, &.{
                    str("get"),          if (g) |gv| gv.read() else .undef,
                    str("set"),          if (s) |sv| sv.read() else .undef,
                    str("enumerable"),   boolean(true),
                    str("configurable"), boolean(cfg),
                }));
            }
        }
        if (comptime feat.symbol) {
            if (!c.isDense()) {
                var si: usize = 0;
                while (si < c.items.len) : (si += 2) {
                    if (c.items[si] == .collection and c.items[si].collection.kind == .symbol) {
                        pack.add(c.items[si].read());
                        pack.add(makeDesc(c.items[si + 1].read(), wr, true, cfg));
                    }
                }
            }
        }
    }

    fn getOwnPropertyDescriptors(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var pack: Pack = .{};
        defer pack.free();
        if (obj == .str) {
            const s = Builtins.units(obj.str.bytes);
            defer allocator.free(s);
            for (0..s.len) |i| {
                pack.add(Objects.indexKey(i));
                pack.add(makeDesc(Builtins.fromUnits(s[i..][0..1]), false, true, false));
            }
            pack.add(str("length"));
            pack.add(makeDesc(Builtins.size(s.len), false, false, false));
            return Collection.make(false, pack.values.items);
        }
        if (obj != .collection) return Collection.make(false, &.{});
        const c = obj.collection;
        const wr = !c.is_frozen;
        const cfg = !c.is_sealed and !c.is_frozen;
        switch (c.kind) {
            .object => collectObjectDescs(c, &pack, wr, cfg),
            .array => {
                for (c.items, 0..) |item, i| {
                    pack.add(Objects.indexKey(i));
                    pack.add(makeDesc(item.read(), wr, true, cfg));
                }
                pack.add(str("length"));
                pack.add(makeDesc(Builtins.size(c.items.len), wr, false, false));
                if (c.arrayExtras()) |ex| if (ex.match_index) |idx| {
                    pack.add(str("index"));
                    pack.add(makeDesc(Builtins.size(idx), wr, true, cfg));
                    pack.add(str("input"));
                    pack.add(makeDesc(if (ex.match_input) |iv| iv.read() else .undef, wr, true, cfg));
                    pack.add(str("groups"));
                    pack.add(makeDesc(if (ex.match_groups) |gv| gv.read() else .undef, wr, true, cfg));
                };
            },
            .regexp => if (comptime feat.regex) {
                pack.add(str("lastIndex"));
                pack.add(makeDesc(num(c.data.regex.?.last_index), true, false, false));
            },
            .bytes => if (comptime feat.binary) {
                for (c.data.bytes.?.slice(), 0..) |b, i| {
                    pack.add(Objects.indexKey(i));
                    pack.add(makeDesc(num(@floatFromInt(b)), true, true, true));
                }
            },
            .typed_array => if (comptime feat.binary) {
                const ta = c.data.typed_array.?;
                for (0..ta.len) |i| {
                    const val = if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, i) else num(ta.getElem(i));
                    pack.add(Objects.indexKey(i));
                    pack.add(makeDesc(val, true, true, true));
                }
            },
            else => {},
        }
        return Collection.make(false, pack.values.items);
    }

    fn findDisposeMethod(c: *Collection, is_async: bool) ?Callable {
        if (comptime !feat.symbol) return null;
        if (is_async) if (c.lookupSymbol(SymbolRuntime.ASYNC_DISPOSE_ID)) |slot| {
            if (slot.* != .undef and slot.* != .nil) return if (slot.* == .callable) slot.callable else null;
        };
        if (c.lookupSymbol(SymbolRuntime.DISPOSE_ID)) |slot| return if (slot.* == .callable) slot.callable else null;
        return null;
    }
    fn disposeTarget(val: V) ?*Collection {
        if (val != .collection) return null;
        return if (val.collection.kind == .object) val.collection else val.collection.props;
    }
    fn checkDisposable(val: V, is_async: bool) V {
        if (val == .nil or val == .undef) return val;
        if (disposeTarget(val)) |target| if (findDisposeMethod(target, is_async) != null) return val;
        val.drop();
        return Flow.throwError("TypeError", "Object is not disposable");
    }
    fn disposeSync(val: V) void {
        if (val == .nil or val == .undef) return;
        if (disposeTarget(val)) |target| if (findDisposeMethod(target, false)) |cb| cb.callWithReceiver(val, &.{}).drop();
    }

    fn disposeAsync(val: V) V {
        if (comptime !feat.async_rt) unreachable;
        if (val == .nil or val == .undef) return PromiseBuiltin.resolveValue(.undef);
        if (disposeTarget(val)) |target| if (findDisposeMethod(target, true)) |cb| {
            const r = cb.callWithReceiver(val, &.{});
            if (pending != null) {
                r.drop();
                const p = Collection.makePromise();
                PromiseBuiltin.rejectPromise(p.collection, Flow.caught());
                return p;
            }
            return PromiseBuiltin.resolveValue(r);
        };
        return PromiseBuiltin.resolveValue(.undef);
    }

    fn combineSuppressed(disp_err: V, prior_err: V) V {
        return makeSuppressed(str("An error was suppressed during disposal."), disp_err, prior_err);
    }
    fn objectCall(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v == .collection or v == .callable) return v.read();
        return Collection.make(false, &.{});
    }

    fn bindCtorProto(args: []const V) V {
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        const proto = Builtins.arg(args, 1);
        if (fn_v == .callable) {
            const p = CallableProps.ensureProps(fn_v.callable);
            if (p.lookup("prototype") == null) {
                CallableProps.appendRaw(p, str("prototype"), proto.read());
                attachBoundCtor(fn_v.callable, proto, p);
            }
        }
        return fn_v.read();
    }

    const ta_arr_methods = "|map|forEach|every|some|filter|reduce|join|slice|indexOf|find|findIndex|includes|" ++ if (feat.array_extra) "reduceRight|lastIndexOf|flat|flatMap|" else "";
    fn protoMethod(comptime name: []const u8) V {
        const S = struct {
            fn run(frame: Frame) V {
                const recv = frame.receiver.read();
                if (comptime feat.binary and Builtins.inList(ta_arr_methods, name)) if (recv == .collection and (recv.collection.kind == .typed_array or recv.collection.kind == .bytes)) {
                    defer Builtins.release(frame.args);
                    const arr = Objects.arrayFrom(&.{recv});
                    defer arr.drop();
                    return Builtins.array(name, arr, arr.collection, frame.args);
                };
                return Builtins.method(name, recv, frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = 1, .named = 0, .env = null } };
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
    fn applyAccessorDesc(c: *Collection, owner: ?*Collection, key: V, desc_v: V) ?bool {
        const g_slot = desc_v.collection.lookup("get");
        const s_slot = desc_v.collection.lookup("set");
        if (g_slot == null and s_slot == null) return null;
        if (c.is_frozen) {
            _ = Flow.throwError("TypeError", "Cannot redefine property");
            return false;
        }
        const kname = key.str.bytes;
        if (!LangOps.hasOwnPublic(c, kname) and !c.is_extensible) {
            _ = Flow.throwError("TypeError", "Cannot define property, object is not extensible");
            return false;
        }
        inline for (.{ .{ g_slot, "Getter must be a function" }, .{ s_slot, "Setter must be a function" } }) |pair| {
            if (pair[0]) |sl| if (sl.* != .undef) {
                if (sl.* != .callable) {
                    _ = Flow.throwError("TypeError", pair[1]);
                    return false;
                }
                if (sl.storage()) |n| {
                    Collection.epoch += 1;
                    if (n.reaches(c) or (owner != null and n.reaches(owner.?))) fail("cyclic reference");
                }
            };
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

    fn objCtor(frame: Frame) V {
        return objectCall(frame.args);
    }
    fn isObjectInstance(value: V) bool {
        if (value == .callable) return true;
        if (value != .collection) return false;
        const k = value.collection.kind;
        if (((comptime feat.bigint) and k == .bigint) or ((comptime feat.symbol) and k == .symbol)) return false;
        if (k != .object) return true;
        if (Objects.proto_sentinels[0]) |op| if (value.collection.id == op.id) return false;
        var cur: ?*Collection = value.collection;
        var depth: usize = 0;
        while (cur) |col| : (depth += 1) {
            if (depth >= 32) return false;
            const sl = col.lookup("\x00proto") orelse return true;
            if (sl.* == .nil) return false;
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
        if (frame.receiver == .nil or frame.receiver == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        if ((v != .collection and v != .callable) or frame.receiver != .collection) return boolean(false);
        const target_id = frame.receiver.collection.id;
        var cur = ObjectExtra.getPrototypeOf(&.{v.read()});
        var depth: usize = 0;
        while (cur == .collection and depth < 32) : (depth += 1) {
            if (cur.collection.id == target_id) {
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
        if (frame.receiver == .collection and frame.receiver.collection.kind == .array) {
            return Builtins.array("join", frame.receiver, frame.receiver.collection, &.{});
        }
        return ObjectProtoOps.toStringCall(&.{frame.receiver.read()});
    }

    fn tableSizeGetter(comptime kind: Collection.Kind, comptime err_msg: []const u8) *const fn (Frame) V {
        const S = struct {
            fn run(frame: Frame) V {
                Builtins.release(frame.args);
                if (frame.receiver == .collection and frame.receiver.collection.kind == kind) {
                    return num(@floatFromInt(frame.receiver.collection.data.table.?.count));
                }
                return Flow.throwError("TypeError", err_msg);
            }
        };
        return S.run;
    }

    fn populateProto(comptime idx: usize, col: *Collection) void {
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
            }) |e| CallableProps.appendRaw(col, str(e[0]), .{ .callable = .{ .code = e[1], .arity = e[2], .named = e[3], .env = null } });
        } else if (comptime idx == 1) {
            inline for (.{ "slice", "flat", "flatMap", "concat", "push", "pop", "shift", "unshift", "splice", "join", "indexOf", "lastIndexOf", "includes", "forEach", "map", "filter", "some", "every", "reduce", "reduceRight", "find", "findIndex", "reverse", "sort", "fill", "at", "keys", "values", "entries" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(col, str("toString"), .{ .callable = .{ .code = arrToString, .arity = 0, .named = 0, .env = null } });
            CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(Objects.arrayNew, 1, 2));
        } else if (comptime idx == 2) {
            inline for (.{ "slice", "split", "trim", "trimStart", "trimEnd", "toLowerCase", "toUpperCase", "indexOf", "lastIndexOf", "replace", "replaceAll", "charAt", "charCodeAt", "codePointAt", "substr", "substring", "startsWith", "endsWith", "includes", "padStart", "padEnd", "repeat", "concat", "at", "toString", "valueOf" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            if (comptime feat.regex) inline for (.{ "match", "search", "matchAll" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(NumberBuiltin.stringCall, 1, 3));
        } else if (comptime idx == 3) {
            inline for (.{ "toString", "toFixed" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(NumberBuiltin.numberCall, 1, 4));
        } else if (comptime idx == 4) {
            inline for (.{ "call", "apply", "bind", "toString" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
        } else if (comptime idx == 5) {
            GlobalThisOps.populate(col);
        } else if (comptime idx == 6) {
            if (comptime feat.regex) {
                inline for (.{ "exec", "test", "toString" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
                CallableProps.appendRaw(col, str("constructor"), .{ .callable = .{ .code = GlobalThisOps.regexCtor, .arity = 2, .named = GlobalStatics.BASE_ID + 10, .env = null } });
            }
        } else if (comptime idx == 7) {
            if (comptime feat.date) {
                inline for (.{ "toISOString", "getTime", "valueOf", "toString", "toJSON", "toUTCString" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
                CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(DateBuiltin.dateNew, 7, 9));
            }
        } else if (comptime idx == 8) {
            inline for (.{ "get", "set", "has", "delete", "clear", "forEach", "keys", "values", "entries" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(col, str("\x00g:size"), .{ .callable = .{ .code = tableSizeGetter(.map, "Method get Map.prototype.size called on incompatible receiver"), .arity = 0, .named = 0, .env = null } });
            CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(Collections.mapNew, 0, 6));
        } else if (comptime idx == 9) {
            inline for (.{ "add", "has", "delete", "clear", "forEach", "keys", "values", "entries" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
            CallableProps.appendRaw(col, str("\x00g:size"), .{ .callable = .{ .code = tableSizeGetter(.set, "Method get Set.prototype.size called on incompatible receiver"), .arity = 0, .named = 0, .env = null } });
            CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(Collections.setNew, 0, 7));
        } else if (comptime idx == 10) {
            if (comptime feat.weak) {
                inline for (.{ "get", "set", "has", "delete" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
                if (use_arc) CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(WeakCollections.weakMapNew, 0, 11));
            }
        } else if (comptime idx == 11) {
            if (comptime feat.weak) {
                inline for (.{ "add", "has", "delete" }) |m| CallableProps.appendRaw(col, str(m), protoMethod(m));
                if (use_arc) CallableProps.appendRaw(col, str("constructor"), GlobalStatics.wrapFn(WeakCollections.weakSetNew, 0, 12));
            }
        }
    }
    const WeakCtor = struct {
        proto_id: u64,
        env: *Collection,
        code: *const fn (Frame) V,
        arity: u16,
        fn_kind: Callable.FnKind,
    };
    var weak_ctors: std.ArrayList(WeakCtor) = .empty;
    fn cleanupWeakCtors() void {
        weak_ctors.deinit(allocator);
        weak_ctors = .empty;
    }
    fn onProtoFreed(id: u64) void {
        var i: usize = weak_ctors.items.len;
        while (i > 0) {
            i -= 1;
            const e = weak_ctors.items[i];
            if (e.proto_id == id or e.env.id == id) _ = weak_ctors.swapRemove(i);
        }
    }
    fn registerWeakCtor(proto: *Collection, c: Callable) void {
        const env = c.env orelse return;
        for (weak_ctors.items) |*e| {
            if (e.proto_id == proto.id) {
                e.* = .{ .proto_id = proto.id, .env = env, .code = c.code, .arity = c.arity, .fn_kind = c.fn_kind };
                proto.has_weak = true;
                env.has_weak = true;
                return;
            }
        }
        weak_ctors.append(allocator, .{ .proto_id = proto.id, .env = env, .code = c.code, .arity = c.arity, .fn_kind = c.fn_kind }) catch @panic("out of memory");
        proto.has_weak = true;
        env.has_weak = true;
    }
    fn lookupWeakCtor(proto_id: u64) ?V {
        for (weak_ctors.items) |e| {
            if (e.proto_id == proto_id) {
                return .{ .callable = .{ .code = e.code, .arity = e.arity, .named = 0, .env = e.env.read().collection, .fn_kind = e.fn_kind } };
            }
        }
        return null;
    }
    fn detachProtoCtor(owner_env: *Collection, value: V) bool {
        if (!use_arc or value != .collection or value.collection.kind != .object) return false;
        const proto = value.collection;
        const ctor_slot = proto.lookup("constructor") orelse return false;
        if (ctor_slot.* != .callable) return false;
        const c = ctor_slot.callable;
        const c_env = c.env orelse return false;
        if (c_env.id != owner_env.id) return false;
        const saved = ctor_slot.*;
        ctor_slot.* = .undef;
        Collection.epoch += 1;
        if (proto.reaches(owner_env)) {
            ctor_slot.* = saved;
            return false;
        }
        registerWeakCtor(proto, c);
        if (comptime feat.lang_ops) _ = LangOps.removeRawKey(proto, "constructor");
        saved.drop();
        return true;
    }
    fn tryAssignWeakCtor(proto: *Collection, value: V) bool {
        if (!use_arc or value != .callable) return false;
        const c = value.callable;
        const p = CallableProps.getProps(c) orelse return false;
        const ps = p.lookup("prototype") orelse return false;
        if (ps.* != .collection or ps.collection.id != proto.id) return false;
        registerWeakCtor(proto, c);
        value.drop();
        return true;
    }
    fn attachBoundCtor(c: Callable, proto: V, p: *Collection) void {
        if (proto != .collection) return;
        const pid = proto.collection.id;
        inline for (.{ .{ 1, .arr }, .{ 2, .str_t }, .{ 3, .num_t }, .{ 7, .date } }) |m| {
            if (Objects.proto_sentinels[m[0]]) |s| if (pid == s.id) return GlobalStatics.attachCommon(p, m[1]);
        }
        if (Objects.proto_sentinels[8]) |s| if (pid == s.id) return CallableProps.appendRaw(p, str("groupBy"), GlobalStatics.wrapFn(SetExtra.mapGroupBy, 2, 185));
        if (comptime feat.regex) if (Objects.proto_sentinels[6]) |s| if (pid == s.id) return CallableProps.appendRaw(p, str("escape"), GlobalStatics.wrapFn(RegexEscape.escape, 1, 186));
        if (Objects.proto_sentinels[0]) |s| if (pid == s.id and pending == null) {
            const probe = c.call(&.{});
            if (pending != null) {
                probe.drop();
                Flow.caught().drop();
                if (comptime feat.binary) {
                    const b2 = c.call(&.{str("")});
                    if (pending != null) Flow.caught().drop() else if (b2 == .collection and b2.collection.kind == .bytes) GlobalStatics.attachCommon(p, .buf);
                    b2.drop();
                }
                return;
            }
            defer probe.drop();
            if (probe == .collection) {
                if (probe.collection.kind == .object) GlobalStatics.attachObject(p) else if ((comptime feat.symbol) and probe.collection.kind == .symbol) GlobalStatics.attachCommon(p, .sym) else if ((comptime feat.binary) and probe.collection.kind == .bytes) GlobalStatics.attachCommon(p, .u8a);
            }
        };
    }
};
pub const RegexEscape = struct {
    const hex = "0123456789abcdef";
    fn appendHex(out: *std.ArrayList(u8), c: u21) void {
        if (c < 0x100) out.appendSlice(allocator, &.{ '\\', 'x', hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory") else out.appendSlice(allocator, &.{ '\\', 'u', hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF], hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory");
    }
    fn escapeChar(out: *std.ArrayList(u8), cp: u21, slice: []const u8, is_first: bool) void {
        if (is_first and ((cp >= '0' and cp <= '9') or (cp >= 'A' and cp <= 'Z') or (cp >= 'a' and cp <= 'z'))) return appendHex(out, cp);
        switch (cp) {
            '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/' => out.appendSlice(allocator, &.{ '\\', @as(u8, @intCast(cp)) }) catch @panic("out of memory"),
            0x09...0x0D => out.appendSlice(allocator, &.{ '\\', "tnvfr"[@as(usize, cp - 0x09)] }) catch @panic("out of memory"),
            ',', '-', '=', '<', '>', '#', '&', '!', '%', ':', ';', '@', '~', '\'', '`', '"', 0x0020, 0x00A0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => appendHex(out, cp),
            else => out.appendSlice(allocator, slice) catch @panic("out of memory"),
        }
    }
    fn escape(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v != .str) return Flow.throwError("TypeError", "RegExp.escape requires a string argument");
        const bytes = v.str.bytes;
        if (bytes.len == 0) return str("");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var pos: usize = 0;
        while (pos < bytes.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(bytes[pos]) catch fail("invalid UTF-8");
            if (pos + seq_len > bytes.len) fail("invalid UTF-8");
            const slice = bytes[pos .. pos + seq_len];
            const cp = std.unicode.utf8Decode(slice) catch fail("invalid UTF-8");
            escapeChar(&out, cp, slice, pos == 0);
            pos += seq_len;
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};
