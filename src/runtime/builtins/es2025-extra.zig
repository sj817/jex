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
const Es2025Disposable = _zls.Es2025Disposable;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GlobalStatics = _zls.GlobalStatics;
const LangOps = _zls.LangOps;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const SetExtra = _zls.SetExtra;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Es2025Extra = struct {
    pub const objCtor = Es2025Disposable.objCtor;
    pub const isObjectInstance = Es2025Disposable.isObjectInstance;
    pub const objectCall = Es2025Disposable.objectCall;
    pub const populateProto = Es2025Disposable.populateProto;
    pub const bindCtorProto = Es2025Disposable.bindCtorProto;
    pub const applyAccessorDesc = Es2025Disposable.applyAccessorDesc;
    fn isError(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        return boolean(v.isCol() and v.asCol().is_error);
    }

    const makeDesc = ObjectExtra.makeDescriptor;

    fn makeSuppressed(text: V, err_v: V, sup_v: V) V {
        const value = Collection.make(false, &.{ str("name"), str("SuppressedError"), str("message"), text, str("error"), err_v, str("suppressed"), sup_v });
        value.asCol().is_error = true;
        CallStack.attach(value.asCol());
        return value;
    }

    fn makeSuppressedError(args: []const V) V {
        defer Builtins.release(args);

        const msg_v = Builtins.arg(args, 2);
        const text = if (msg_v.isUndef()) str("") else if (msg_v.isStr()) msg_v.read() else plus(str(""), msg_v.read());
        if (pending != null) {
            text.drop();
            return .undef;
        }

        return makeSuppressed(text, Builtins.arg(args, 0).read(), Builtins.arg(args, 1).read());
    }

    fn applySymbolDescriptor(dst: *Collection, sk: V, desc_v: V) bool {
        if (!desc_v.isCol() or desc_v.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Property description must be an object");
            return false;
        }

        const val_slot = desc_v.asCol().lookup("value");
        if (dst.lookupSymbol(sk.asCol().data.symbol.?.id) != null and val_slot == null) {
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
            if (props.items[si].isCol() and props.items[si].asCol().kind == .symbol) {
                if (!applySymbolDescriptor(dst, props.items[si], props.items[si + 1])) {
                    return false;
                }
            }
        }

        return true;
    }

    fn defineProperties(args: []const V) V {
        defer Builtins.release(args);

        const target = Builtins.arg(args, 0);
        if (!target.isCol() and !target.isCall()) {
            return Flow.throwError("TypeError", "Object.defineProperties called on non-object");
        }

        const props = Builtins.arg(args, 1);
        if (props.isNil() or props.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }

        if (!use_arc) fail("Object.defineProperties requires ARC");
        const resolved = CallableProps.resolveMetaTarget(target, true) orelse return Flow.throwError("TypeError", "Object.defineProperties target must be a plain object");
        if (comptime !feat.obj_extra) unreachable;
        if (props.isStr()) {
            return if (props.asStr().bytes.len > 0) Flow.throwError("TypeError", "Property description must be an object") else target.read();
        }

        if (!props.isCol()) return target.read();
        const pc = props.asCol();
        switch (pc.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(pc, pc.is_error);
                defer {
                    Builtins.release(keys);
                    allocator.free(keys);
                }

                for (keys) |kv| {
                    const desc_v = LangOps.readOwnProp(props, kv.asStr().bytes) orelse V.undef;
                    defer desc_v.drop();

                    if (pending != null or !ObjectExtra.applyDescriptor(resolved.props, resolved.owner, kv, desc_v) or pending != null) {
                        return .undef;
                    }
                }

                if (!applyPropsSymbols(resolved.props, pc)) return .undef;
            },
            .array => for (pc.items, 0..) |desc_v, i| {
                const kv = Objects.indexKey(i);
                defer kv.drop();

                if (!ObjectExtra.applyDescriptor(resolved.props, resolved.owner, kv, desc_v) or pending != null) {
                    return .undef;
                }
            },
            .bytes => {
                if (comptime feat.binary) {
                    if (pc.data.bytes.?.len > 0) {
                        return Flow.throwError("TypeError", "Property description must be an object");
                    }
                }
            },
            .typed_array => {
                if (comptime feat.binary) {
                    if (pc.data.typed_array.?.len > 0) {
                        return Flow.throwError("TypeError", "Property description must be an object");
                    }
                }
            },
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
            const k = kv.asStr().bytes;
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
            const sym_c: ?*Collection = if (c.isDense()) c.props else if (c.items.len == 0 and c.props != null) c.props else c;
            if (sym_c) |smc| {
                var si: usize = 0;
                while (si < smc.items.len) : (si += 2) if (smc.items[si].isCol() and smc.items[si].asCol().kind == .symbol) {
                    pack.add(smc.items[si].read());
                    pack.add(makeDesc(smc.items[si + 1].read(), wr, true, cfg));
                };
            }
        }
    }

    fn getOwnPropertyDescriptors(args: []const V) V {
        defer Builtins.release(args);

        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }

        var pack: Pack = .{};
        defer pack.free();

        if (obj.isStr()) {
            const s = Builtins.units(obj.asStr().bytes);
            defer allocator.free(s);

            for (0..s.len) |i| {
                pack.add(Objects.indexKey(i));
                pack.add(makeDesc(Builtins.fromUnits(s[i..][0..1]), false, true, false));
            }

            pack.add(str("length"));
            pack.add(makeDesc(Builtins.size(s.len), false, false, false));
            return Collection.make(false, pack.values.items);
        }

        if (!obj.isCol()) return Collection.make(false, &.{});
        const c = obj.asCol();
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
                if (c.arrayExtras()) |ex| {
                    if (ex.match_index) |idx| {
                        pack.add(str("index"));
                        pack.add(makeDesc(Builtins.size(idx), wr, true, cfg));
                        pack.add(str("input"));
                        pack.add(makeDesc(if (ex.match_input) |iv| iv.read() else .undef, wr, true, cfg));
                        pack.add(str("groups"));
                        pack.add(makeDesc(if (ex.match_groups) |gv| gv.read() else .undef, wr, true, cfg));
                    }
                }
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

    const ta_arr_methods = "|map|forEach|every|some|filter|reduce|join|slice|indexOf|find|findIndex|includes|" ++ if (feat.array_extra) "reduceRight|lastIndexOf|flat|flatMap|" else "";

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
                return V.makeCall(.{ .code = e.code, .arity = e.arity, .named = 0, .env = e.env.read().asCol(), .fn_kind = e.fn_kind });
            }
        }

        return null;
    }

    fn detachProtoCtor(owner_env: *Collection, value: V) bool {
        if (!use_arc or !value.isCol() or value.asCol().kind != .object) return false;
        const proto = value.asCol();
        const ctor_slot = proto.lookup("constructor") orelse return false;
        if (!ctor_slot.*.isCall()) return false;
        const c = ctor_slot.asCall();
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
        if (!use_arc or !value.isCall()) return false;
        const c = value.asCall();
        const p = CallableProps.getProps(c) orelse return false;
        const ps = p.lookup("prototype") orelse return false;
        if (!ps.*.isCol() or ps.asCol().id != proto.id) return false;
        registerWeakCtor(proto, c);
        value.drop();
        return true;
    }

    fn attachBoundCtor(c: Callable, proto: V, p: *Collection) void {
        if (!proto.isCol()) return;
        const pid = proto.asCol().id;
        inline for (.{ .{ 1, .arr }, .{ 2, .str_t }, .{ 3, .num_t }, .{ 7, .date } }) |m| {
            if (Objects.proto_sentinels[m[0]]) |s| {
                if (pid == s.id) {
                    return GlobalStatics.attachCommon(p, m[1]);
                }
            }
        }

        if (Objects.proto_sentinels[8]) |s| {
            if (pid == s.id) {
                return CallableProps.appendRaw(p, str("groupBy"), GlobalStatics.wrapFn(SetExtra.mapGroupBy, 2, 185));
            }
        }

        if (comptime feat.regex) {
            if (Objects.proto_sentinels[6]) |s| {
                if (pid == s.id) {
                    return CallableProps.appendRaw(p, str("escape"), GlobalStatics.wrapFn(RegexEscape.escape, 1, 186));
                }
            }
        }

        if (Objects.proto_sentinels[0]) |s| {
            if (pid == s.id and pending == null) {
                const probe = c.call(&.{});
                if (pending != null) {
                    probe.drop();
                    Flow.caught().drop();
                    if (comptime feat.binary) {
                        const b2 = c.call(&.{str("")});
                        if (pending != null) {
                            Flow.caught().drop();
                        } else if (b2.isCol() and b2.asCol().kind == .bytes) GlobalStatics.attachCommon(p, .buf);
                        b2.drop();
                    }

                    return;
                }

                defer probe.drop();

                if (probe.isCol()) {
                    if (probe.asCol().kind == .object) {
                        GlobalStatics.attachObject(p);
                    } else if ((comptime feat.symbol) and probe.asCol().kind == .symbol) GlobalStatics.attachCommon(p, .sym) else if ((comptime feat.binary) and probe.asCol().kind == .bytes) GlobalStatics.attachCommon(p, .u8a);
                }
            }
        }
    }
};

pub const RegexEscape = struct {
    const hex = "0123456789abcdef";

    fn appendHex(out: *std.ArrayList(u8), c: u21) void {
        if (c < 0x100) {
            out.appendSlice(allocator, &.{ '\\', 'x', hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory");
        } else {
            out.appendSlice(allocator, &.{ '\\', 'u', hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF], hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory");
        }
    }

    fn escapeChar(out: *std.ArrayList(u8), cp: u21, slice: []const u8, is_first: bool) void {
        if (is_first and ((cp >= '0' and cp <= '9') or (cp >= 'A' and cp <= 'Z') or (cp >= 'a' and cp <= 'z'))) {
            return appendHex(out, cp);
        }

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
        if (!v.isStr()) {
            return Flow.throwError("TypeError", "RegExp.escape requires a string argument");
        }

        const bytes = v.asStr().bytes;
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

    const applyAccessorDesc = Es2025Disposable.applyAccessorDesc;
    const arrToString = Es2025Disposable.arrToString;
    const bindCtorProto = Es2025Disposable.bindCtorProto;
    const checkDisposable = Es2025Disposable.checkDisposable;
    const combineSuppressed = Es2025Disposable.combineSuppressed;
    const disposeAsync = Es2025Disposable.disposeAsync;
    const disposeSync = Es2025Disposable.disposeSync;
    const disposeTarget = Es2025Disposable.disposeTarget;
    const findDisposeMethod = Es2025Disposable.findDisposeMethod;
    const isObjectInstance = Es2025Disposable.isObjectInstance;
    const objCtor = Es2025Disposable.objCtor;
    const objHasOwn = Es2025Disposable.objHasOwn;
    const objIsPrototypeOf = Es2025Disposable.objIsPrototypeOf;
    const objProtoGet = Es2025Disposable.objProtoGet;
    const objProtoSet = Es2025Disposable.objProtoSet;
    const objToString = Es2025Disposable.objToString;
    const objValueOf = Es2025Disposable.objValueOf;
    const objectCall = Es2025Disposable.objectCall;
    const populateProto = Es2025Disposable.populateProto;
    const protoMethod = Es2025Disposable.protoMethod;
    const tableSizeGetter = Es2025Disposable.tableSizeGetter;
};
