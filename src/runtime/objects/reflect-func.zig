// Native ES2015 Reflect.*, Function.prototype.{call,apply,bind}, Object.prototype.{toString,hasOwnProperty}, Annex B escape/unescape, and global navigator.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Collections = _zls.Collections;
const DateBuiltin = _zls.DateBuiltin;
const ErrorExtra = _zls.ErrorExtra;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GlobalStatics = _zls.GlobalStatics;
const JsonBuiltin = _zls.JsonBuiltin;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const PromiseBuiltin = _zls.PromiseBuiltin;
const ProxyOps = _zls.ProxyOps;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexEscape = _zls.RegexEscape;
const SetExtra = _zls.SetExtra;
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
pub const ReflectOps = struct {
    const eq = std.mem.eql;
    fn isObjectTarget(v: V) bool {
        if (!v.isCol()) return false;
        if ((comptime feat.bigint) and v.asCol().kind == .bigint) return false;
        if ((comptime feat.symbol) and v.asCol().kind == .symbol) return false;
        return true;
    }
    fn isObjectOrFn(v: V) bool {
        return isObjectTarget(v) or v.isCall();
    }
    const makeDesc = ObjectExtra.makeDescriptor;
    fn createListFromArrayLike(list_v: V) ?[]V {
        if (!isObjectTarget(list_v)) {
            _ = Flow.throwError("TypeError", "CreateListFromArrayLike called on non-object");
            return null;
        }
        const c = list_v.asCol();
        if (c.kind == .array) {
            const out = allocator.alloc(V, c.items.len) catch @panic("out of memory");
            for (c.items, 0..) |item, i| out[i] = item.read();
            return out;
        }
        const len_v = CollectionOps.getBorrowed(list_v, str("length"));
        defer len_v.drop();
        if (pending != null) return null;
        const raw = if (len_v.isUndef()) 0.0 else Builtins.integer(len_v);
        const len: usize = if (raw <= 0 or !std.math.isFinite(raw)) 0 else @intFromFloat(@min(raw, 65536.0));
        const out = allocator.alloc(V, len) catch @panic("out of memory");
        for (0..len) |i| {
            out[i] = CollectionOps.getBorrowed(list_v, Builtins.size(i));
            if (pending != null) {
                Builtins.release(out[0 .. i + 1]);
                allocator.free(out);
                return null;
            }
        }
        return out;
    }
    fn get(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) return Flow.throwError("TypeError", "Reflect.get called on non-object");
        const prop = Builtins.arg(args, 1);
        if (comptime feat.proxy) if (ProxyOps.isProxy(target)) return ProxyOps.trapGet(target, prop, if (args.len >= 3) args[2] else target);
        const is_sym = if (comptime feat.symbol) prop.isCol() and prop.asCol().kind == .symbol else false;
        if (target.isCall()) return CallableProps.getProp(target, prop);
        if (args.len >= 3 and !is_sym and target.asCol().kind == .object) {
            var buf: [64]u8 = undefined;
            const name = Collection.property(prop, &buf);
            const c = target.asCol();
            if ((name.len == 0 or name[0] != 0) and c.lookup(name) == null) {
                if (LangOps.lookupAccessor(c, "\x00g:", name)) |g| return if (g.*.isCall()) g.asCall().callWithReceiver(args[2], &.{}) else .undef;
                if (c.class_id) |cid| if (Class.findAccessor(cid, c.is_class, false, name)) |m| return m.code(.{ .receiver = args[2], .args = &.{} });
            }
        }
        return CollectionOps.getBorrowed(target, prop.read());
    }
    fn setObject(target: V, prop: V, val: V, recv: V) V {
        const c = target.asCol();
        if (comptime feat.symbol) if (prop.isCol() and prop.asCol().kind == .symbol) {
            if (c.is_frozen or (c.lookupSymbol(prop.asCol().data.symbol.?.id) == null and !c.is_extensible)) return boolean(false);
            CollectionOps.define(target, prop.read(), val.read());
            return if (pending != null) .undef else boolean(true);
        };
        var buf: [64]u8 = undefined;
        const name = Collection.property(prop, &buf);
        if (name.len == 0 or name[0] != 0) {
            if (LangOps.lookupAccessor(c, "\x00s:", name)) |s| {
                if (s.*.isCall()) s.asCall().callWithReceiver(recv, &.{val.read()}).drop();
                return if (pending != null) .undef else boolean(true);
            }
            if (LangOps.lookupAccessor(c, "\x00g:", name) != null) return boolean(false);
            if (c.class_id) |cid| {
                if (Class.findAccessor(cid, c.is_class, true, name)) |m| {
                    m.code(.{ .receiver = recv, .args = &.{val.read()} }).drop();
                    return if (pending != null) .undef else boolean(true);
                }
                if (Class.findAccessor(cid, c.is_class, false, name) != null) return boolean(false);
            }
        }
        if (c.is_frozen or (c.lookup(name) == null and !c.is_extensible)) return boolean(false);
        CollectionOps.define(target, prop.read(), val.read());
        return if (pending != null) .undef else boolean(true);
    }
    fn setArray(c: *Collection, prop: V, val: V) V {
        if (c.is_frozen) return boolean(false);
        if (comptime feat.symbol) if (prop.isCol() and prop.asCol().kind == .symbol) return boolean(false);
        var buf: [64]u8 = undefined;
        const idx = Objects.arrayIndex(Collection.property(prop, &buf)) orelse return boolean(false);
        if (val.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(c)) fail("cyclic reference");
        }
        if (idx < c.items.len) {
            c.items[idx].replace(val.read());
            return boolean(true);
        }
        if (!c.is_extensible) return boolean(false);
        const old_len = c.items.len;
        c.resizeItems(@as(usize, idx) + 1);
        for (old_len..idx) |i| c.items[i] = .undef;
        c.items[idx] = val.read();
        return boolean(true);
    }
    fn set(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) return Flow.throwError("TypeError", "Reflect.set called on non-object");
        if (!use_arc) fail("Reflect.set requires ARC");
        const prop = Builtins.arg(args, 1);
        const val = Builtins.arg(args, 2);
        if (comptime feat.proxy) if (ProxyOps.isProxy(target)) {
            const ok = ProxyOps.trapSet(target, prop, val, if (args.len >= 4) args[3] else target);
            return if (pending != null) .undef else boolean(ok);
        };
        if (target.isCall()) {
            const p = CallableProps.ensureProps(target.asCall());
            if (p.is_frozen) return boolean(false);
            CallableProps.setProp(target, prop, val.read());
            return if (pending != null) .undef else boolean(true);
        }
        if (target.asCol().kind == .object) return setObject(target, prop, val, if (args.len >= 4) args[3] else target);
        if (target.asCol().kind == .array) return setArray(target.asCol(), prop, val);
        if (target.asCol().is_frozen) return boolean(false);
        if (comptime feat.symbol) if (prop.isCol() and prop.asCol().kind == .symbol) return boolean(false);
        CollectionOps.define(target, prop.read(), val.read());
        return if (pending != null) .undef else boolean(true);
    }
    fn has(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) return Flow.throwError("TypeError", "Reflect.has called on non-object");
        const prop = Builtins.arg(args, 1);
        if (comptime feat.proxy) if (ProxyOps.isProxy(target)) {
            const ok = ProxyOps.trapHas(target, prop);
            return if (pending != null) .undef else boolean(ok);
        };
        if (comptime feat.lang_ops) return LangOps.hasProp(prop.read(), target.read());
        if (comptime feat.symbol) if (prop.isCol() and prop.asCol().kind == .symbol) {
            return boolean(target.isCol() and target.asCol().kind == .object and target.asCol().lookupSymbol(prop.asCol().data.symbol.?.id) != null);
        };
        var buf: [64]u8 = undefined;
        const k = Collection.property(prop, &buf);
        if (target.isCall()) return boolean(eq(u8, k, "length") or eq(u8, k, "name") or eq(u8, k, "call") or eq(u8, k, "apply") or eq(u8, k, "bind"));
        const c = target.asCol();
        return boolean(if (c.kind == .object) LangOps.hasOwnPublic(c, k) else if (c.kind == .array) (eq(u8, k, "length") or c.lookup(k) != null) else false);
    }
    fn deleteProperty(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) return Flow.throwError("TypeError", "Reflect.deleteProperty called on non-object");
        if (!use_arc) fail("Reflect.deleteProperty requires ARC");
        if (comptime feat.proxy) if (ProxyOps.isProxy(target)) {
            const ok = ProxyOps.trapDeleteProperty(target, Builtins.arg(args, 1));
            return if (pending != null) .undef else boolean(ok);
        };
        if (comptime !feat.lang_ops) return boolean(if (target.isCol()) (!target.asCol().is_frozen and !target.asCol().is_sealed) else true);
        const res = LangOps.deleteProp(target.read(), Builtins.arg(args, 1).read());
        if (pending != null) {
            res.drop();
            Flow.caught().drop();
            return boolean(false);
        }
        return res;
    }
    fn ownKeys(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) return Flow.throwError("TypeError", "Reflect.ownKeys called on non-object");
        if (comptime feat.proxy) if (ProxyOps.isProxy(target)) {
            const keys = ProxyOps.trapOwnKeys(target) orelse return .undef;
            defer allocator.free(keys);
            return Collection.make(true, keys);
        };
        var pack: Pack = .{};
        defer pack.free();
        if (target.isCall()) {
            CallableProps.getCallableOwnNames(target.asCall(), true, &pack);
            return Collection.make(true, pack.values.items);
        }
        const c = target.asCol();
        switch (c.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(c, false);
                defer allocator.free(keys);
                for (keys) |kv| pack.add(kv);
                if (comptime feat.symbol) if (!c.isDense()) {
                    var si: usize = 0;
                    while (si < c.items.len) : (si += 2) if (c.items[si].isCol() and c.items[si].asCol().kind == .symbol) pack.add(c.items[si].read());
                };
            },
            .array => {
                for (0..c.items.len) |i| pack.add(Objects.indexKey(i));
                pack.add(str("length"));
                if (c.arrayExtras()) |ex| if (ex.match_index != null) for ([_][]const u8{ "index", "input", "groups" }) |k| pack.add(str(k));
            },
            .regexp => pack.add(str("lastIndex")),
            .bytes => if (comptime feat.binary) for (0..c.data.bytes.?.len) |i| pack.add(Objects.indexKey(i)),
            .typed_array => if (comptime feat.binary) for (0..c.data.typed_array.?.len) |i| pack.add(Objects.indexKey(i)),
            else => {},
        }
        return Collection.make(true, pack.values.items);
    }
    fn apply(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        const is_proxy = (comptime feat.proxy) and ProxyOps.isProxy(target);
        if (if (is_proxy) !target.asCol().data.proxy.?.is_callable else !target.isCall()) return Flow.throwError("TypeError", "Reflect.apply target is not callable");
        const owned = createListFromArrayLike(Builtins.arg(args, 2)) orelse return .undef;
        defer allocator.free(owned);
        return if (is_proxy) ProxyOps.trapApply(target, Builtins.arg(args, 1), owned) else target.asCall().callWithReceiver(Builtins.arg(args, 1), owned);
    }
    fn construct(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (comptime feat.proxy) if (ProxyOps.isProxy(target)) {
            const new_target = if (args.len >= 3) args[2] else target;
            if (!target.asCol().data.proxy.?.is_constructible) return Flow.throwError("TypeError", "Reflect.construct target is not a constructor");
            if (args.len >= 3 and !ProxyOps.isConstructibleTarget(new_target)) return Flow.throwError("TypeError", "Reflect.construct newTarget is not a constructor");
            const owned = createListFromArrayLike(Builtins.arg(args, 1)) orelse return .undef;
            defer allocator.free(owned);
            return ProxyOps.trapConstruct(target, owned, new_target);
        };
        if (!target.isCall() and (!target.isCol() or !target.asCol().is_class)) return Flow.throwError("TypeError", "Reflect.construct requires a class constructor");
        const owned = createListFromArrayLike(Builtins.arg(args, 1)) orelse return .undef;
        defer allocator.free(owned);
        return Class.invoke(.{ .kind = .construct, .slot = 0, .base = target.read(), .key = "" }, owned);
    }
    fn definePlain(target: V, key: V, existing: bool, val_slot: ?*V) V {
        const c = target.asCol();
        if (existing and val_slot == null) return boolean(!c.is_frozen);
        if (c.is_frozen or (!existing and !c.is_extensible)) return boolean(false);
        CollectionOps.define(target, key.read(), if (val_slot) |s| s.read() else .undef);
        return boolean(pending == null);
    }
    fn defineProperty(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) return Flow.throwError("TypeError", "Reflect.defineProperty called on non-object");
        const desc = Builtins.arg(args, 2);
        if (!desc.isCol() or desc.asCol().kind != .object) return Flow.throwError("TypeError", "Property description must be an object");
        if (!use_arc) fail("Reflect.defineProperty requires ARC");
        const resolved = CallableProps.resolveMetaTarget(target, true) orelse return boolean(false);
        const c = resolved.props;
        const key_v = Builtins.arg(args, 1);
        const val_slot = desc.asCol().lookup("value");
        if (comptime feat.symbol) if (key_v.isCol() and key_v.asCol().kind == .symbol) return definePlain(.{ .collection = c }, key_v, c.lookupSymbol(key_v.asCol().data.symbol.?.id) != null, val_slot);
        const key = Objects.keyString(key_v);
        defer key.drop();
        const ok = ObjectExtra.applyDescriptor(c, resolved.owner, key, desc);
        if (pending != null) {
            Flow.caught().drop();
            return boolean(false);
        }
        return boolean(ok);
    }
    fn getOwnPropertyDescriptor(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) return Flow.throwError("TypeError", "Reflect.getOwnPropertyDescriptor called on non-object");
        const key_v = Builtins.arg(args, 1);
        if (comptime feat.symbol) if (key_v.isCol() and key_v.asCol().kind == .symbol) {
            const p = if (target.isCall()) (CallableProps.getProps(target.asCall()) orelse return .undef) else if (target.asCol().kind == .object) target.asCol() else return .undef;
            return if (p.lookupSymbol(key_v.asCol().data.symbol.?.id)) |s| makeDesc(s.read(), !p.is_frozen, true, !p.is_sealed and !p.is_frozen) else .undef;
        };
        if (target.isCall()) {
            var buf: [64]u8 = undefined;
            return CallableProps.getCallableDesc(target.asCall(), Collection.property(key_v, &buf));
        }
        return ObjectExtra.getOwnPropertyDescriptor(&.{ target.read(), key_v.read() });
    }
    fn call(comptime name: []const u8, args: []const V) V {
        inline for (.{ .{ "get", get }, .{ "set", set }, .{ "has", has }, .{ "deleteProperty", deleteProperty }, .{ "ownKeys", ownKeys }, .{ "apply", apply }, .{ "construct", construct }, .{ "defineProperty", defineProperty }, .{ "getOwnPropertyDescriptor", getOwnPropertyDescriptor } }) |e| {
            if (comptime eq(u8, name, e[0])) return e[1](args);
        }
        const target = Builtins.arg(args, 0);
        if (!isObjectOrFn(target)) {
            Builtins.release(args);
            return Flow.throwError("TypeError", "Reflect." ++ name ++ " called on non-object");
        }
        if (comptime eq(u8, name, "getPrototypeOf")) {
            if (comptime feat.proxy) if (ProxyOps.isProxy(target)) {
                defer Builtins.release(args);
                return ProxyOps.trapGetPrototypeOf(target);
            };
            return ObjectExtra.getPrototypeOf(args);
        }
        if (comptime eq(u8, name, "setPrototypeOf")) {
            const proto = Builtins.arg(args, 1);
            if (!proto.isNil() and !isObjectOrFn(proto)) {
                Builtins.release(args);
                return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
            }
            if (comptime feat.proxy) if (ProxyOps.isProxy(target)) {
                defer Builtins.release(args);
                const ok = ProxyOps.trapSetPrototypeOf(target, proto);
                return if (pending != null) .undef else boolean(ok);
            };
            ObjectExtra.setPrototypeOf(args).drop();
            if (pending != null) {
                Flow.caught().drop();
                return boolean(false);
            }
            return boolean(true);
        }
        if (comptime eq(u8, name, "isExtensible") or eq(u8, name, "preventExtensions")) {
            defer Builtins.release(args);
            if (comptime eq(u8, name, "isExtensible")) return boolean(if (target.isCol()) target.asCol().is_extensible else true);
            if (target.isCol()) target.asCol().is_extensible = false;
            return boolean(true);
        }
        fail("unsupported Reflect method");
    }
};
pub const FuncProtoOps = struct {
    const eq = std.mem.eql;
    fn copySlice(src: []const V) []V {
        const out = allocator.alloc(V, src.len) catch @panic("out of memory");
        for (src, 0..) |v, i| out[i] = v.read();
        return out;
    }
    fn boundThunk(frame: Frame) V {
        const orig_fn = frame.env[0];
        const bound_this = frame.env[1];
        const bound_args = frame.env[2].asCol().items;
        if (bound_args.len == 0) return orig_fn.asCall().callWithReceiver(bound_this, frame.args);
        const combined = allocator.alloc(V, bound_args.len + frame.args.len) catch @panic("out of memory");
        defer allocator.free(combined);
        for (bound_args, 0..) |v, i| combined[i] = v.read();
        @memcpy(combined[bound_args.len..], frame.args);
        return orig_fn.asCall().callWithReceiver(bound_this, combined);
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (!base.isCall()) fail("Function.prototype method requires a callable target");
        if (comptime eq(u8, name, "call")) {
            const this_arg = Builtins.arg(args, 0);
            if (args.len <= 1) return base.asCall().callWithReceiver(this_arg, &.{});
            const owned = copySlice(args[1..]);
            defer allocator.free(owned);
            return base.asCall().callWithReceiver(this_arg, owned);
        }
        if (comptime eq(u8, name, "apply")) {
            const this_arg = Builtins.arg(args, 0);
            const arr = Builtins.arg(args, 1);
            if (arr.isNil() or arr.isUndef()) return base.asCall().callWithReceiver(this_arg, &.{});
            const owned = ReflectOps.createListFromArrayLike(arr) orelse return .undef;
            defer allocator.free(owned);
            return base.asCall().callWithReceiver(this_arg, owned);
        }
        if (comptime eq(u8, name, "bind")) {
            const this_arg = Builtins.arg(args, 0).read();
            const rest = if (args.len > 1) args[1..] else &.{};
            const copied = copySlice(rest);
            defer allocator.free(copied);
            return Callable.make(boundThunk, base.asCall().arity -| rest.len, 0, &.{ base.read(), this_arg, Collection.make(true, copied) });
        }
        if (comptime eq(u8, name, "toString")) return str("function () { [native code] }");
        fail("unsupported Function.prototype method");
    }
};
pub const ObjectProtoOps = struct {
    const ta_names = [_][]const u8{ "Int8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array", "Float16Array", "Float32Array", "Float64Array", "BigInt64Array", "BigUint64Array" };
    const ws_names = [_][]const u8{ "ReadableStream", "WritableStream", "TransformStream", "CompressionStream", "DecompressionStream", "ReadableStreamDefaultReader", "WritableStreamDefaultWriter", "ReadableStreamDefaultController", "WritableStreamDefaultController", "TransformStreamDefaultController" };
    fn collectionTag(c: *Collection) []const u8 {
        return switch (c.kind) {
            .array => "Array",
            .object => blk: {
                if (comptime feat.symbol) if (c.lookupSymbol(SymbolRuntime.TO_STRING_TAG_ID)) |s| if (s.*.isStr()) break :blk s.asStr().bytes;
                if (c.lookup("\x00tag")) |s| if (s.*.isStr()) break :blk s.asStr().bytes;
                if (c.is_class) break :blk "Function";
                if (c.is_dom_exception) break :blk "DOMException";
                break :blk if (c.is_error) "Error" else "Object";
            },
            .map => "Map",
            .set => "Set",
            .weak_map => "WeakMap",
            .weak_set => "WeakSet",
            .bigint => "BigInt",
            .symbol => "Symbol",
            .date => "Date",
            .regexp => "RegExp",
            .promise => "Promise",
            .async_frame => if (comptime feat.async_rt) (if (c.data.async_frame.?.gen_mode == .async_gen) "AsyncGenerator" else "Generator") else "Object",
            .bytes => "Uint8Array",
            .array_buffer => "ArrayBuffer",
            .data_view => "DataView",
            .typed_array => if (comptime feat.binary) ta_names[@intFromEnum(c.data.typed_array.?.elem_kind)] else "Object",
            .url => "URL",
            .search_params => "URLSearchParams",
            .text_codec => if (comptime feat.binary) (if (c.data.text_codec.?.mode == .encoder) "TextEncoder" else "TextDecoder") else "Object",
            .headers => "Headers",
            .http_request => "Request",
            .http_response => "Response",
            .form_data => "FormData",
            .blob => if (comptime feat.binary) (if (c.data.blob.?.is_file) "File" else "Blob") else "Object",
            .web_event => if (comptime feat.events) (if (c.data.web_event.?.is_custom) "CustomEvent" else "Event") else "Object",
            .event_target => "EventTarget",
            .abort_signal => "AbortSignal",
            .abort_controller => "AbortController",
            .web_stream => if (comptime feat.streams) ws_names[@intFromEnum(c.data.web_stream.?.kind)] else "Object",
            .web_socket => "WebSocket",
            .message_channel => "MessageChannel",
            .message_port => "MessagePort",
            .broadcast_channel => "BroadcastChannel",
            .crypto_key => "CryptoKey",
            .proxy => if (comptime feat.proxy) (if (c.data.proxy.?.is_callable) "Function" else "Object") else "Object",
            else => "Object",
        };
    }
    fn proxyToString(v: V) V {
        if (comptime feat.proxy) {
            const is_arr = ProxyOps.isArray(v);
            if (pending != null) return .undef;
            const fallback: []const u8 = if (is_arr.truthy()) "Array" else if (v.asCol().data.proxy.?.is_callable) "Function" else "Object";
            if (comptime feat.symbol) {
                const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.TO_STRING_TAG_ID, "Symbol.toStringTag");
                defer sym.drop();
                const tag_v = ProxyOps.trapGet(v, sym, v);
                defer tag_v.drop();
                if (pending != null) return .undef;
                if (tag_v.isStr()) return String.adopt(std.mem.concat(allocator, u8, &.{ "[object ", tag_v.asStr().bytes, "]" }) catch @panic("out of memory"));
            }
            return String.adopt(std.mem.concat(allocator, u8, &.{ "[object ", fallback, "]" }) catch @panic("out of memory"));
        } else unreachable;
    }
    fn toStringCall(args: []const V) V {
        defer Builtins.release(args);
        const arg0 = Builtins.arg(args, 0);
        return switch (arg0) {
            .undef => str("[object Undefined]"),
            .nil => str("[object Null]"),
            .boolean => str("[object Boolean]"),
            .num => str("[object Number]"),
            .str => str("[object String]"),
            .callable => |cb| switch (cb.fn_kind) {
                .normal => str("[object Function]"),
                .async_fn => str("[object AsyncFunction]"),
                .gen_fn => str("[object GeneratorFunction]"),
                .async_gen_fn => str("[object AsyncGeneratorFunction]"),
            },
            .collection => |c| blk: {
                if (comptime feat.proxy) if (c.kind == .proxy) break :blk proxyToString(arg0);
                break :blk String.adopt(std.mem.concat(allocator, u8, &.{ "[object ", collectionTag(c), "]" }) catch @panic("out of memory"));
            },
        };
    }
    const hasOwnCall = Objects.objectHasOwn;
};
pub const LegacyGlobals = struct {
    const hex_upper = "0123456789ABCDEF";
    fn isEscapeSafe(u: u16) bool {
        return (u >= 'A' and u <= 'Z') or (u >= 'a' and u <= 'z') or (u >= '0' and u <= '9') or u == '@' or u == '*' or u == '_' or u == '+' or u == '-' or u == '.' or u == '/';
    }
    fn hexVal(u: u16) ?u16 {
        return if (u >= '0' and u <= '9') u - '0' else if (u >= 'a' and u <= 'f') u - 'a' + 10 else if (u >= 'A' and u <= 'F') u - 'A' + 10 else null;
    }
    fn toStringArg(v: V) ?V {
        if (comptime feat.symbol) if (v.isCol() and v.asCol().kind == .symbol) {
            _ = Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
            return null;
        };
        return NumberBuiltin.stringCall(&.{v.read()});
    }
    fn escape(args: []const V) V {
        defer Builtins.release(args);
        const s_v = toStringArg(Builtins.arg(args, 0)) orelse return .undef;
        defer s_v.drop();
        const units = Builtins.units(s_v.asStr().bytes);
        defer allocator.free(units);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (units) |u| {
            if (isEscapeSafe(u)) out.append(allocator, @intCast(u)) catch @panic("out of memory") else if (u < 0x100) out.appendSlice(allocator, &.{ '%', hex_upper[(u >> 4) & 0xF], hex_upper[u & 0xF] }) catch @panic("out of memory") else out.appendSlice(allocator, &.{ '%', 'u', hex_upper[(u >> 12) & 0xF], hex_upper[(u >> 8) & 0xF], hex_upper[(u >> 4) & 0xF], hex_upper[u & 0xF] }) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn unescape(args: []const V) V {
        defer Builtins.release(args);
        const s_v = toStringArg(Builtins.arg(args, 0)) orelse return .undef;
        defer s_v.drop();
        const units = Builtins.units(s_v.asStr().bytes);
        defer allocator.free(units);
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < units.len) {
            if (units[i] == '%') {
                if (i + 5 < units.len and units[i + 1] == 'u') {
                    if (hexVal(units[i + 2])) |h0| if (hexVal(units[i + 3])) |h1| if (hexVal(units[i + 4])) |h2| if (hexVal(units[i + 5])) |h3| {
                        out.append(allocator, (h0 << 12) | (h1 << 8) | (h2 << 4) | h3) catch @panic("out of memory");
                        i += 6;
                        continue;
                    };
                } else if (i + 2 < units.len) {
                    if (hexVal(units[i + 1])) |h0| if (hexVal(units[i + 2])) |h1| {
                        out.append(allocator, (h0 << 4) | h1) catch @panic("out of memory");
                        i += 3;
                        continue;
                    };
                }
            }
            out.append(allocator, units[i]) catch @panic("out of memory");
            i += 1;
        }
        return Builtins.fromUnits(out.items);
    }
};
pub const NavigatorOps = struct {
    const eq = std.mem.eql;
    const os_tag = @import("builtin").os.tag;
    fn getProperty(comptime prop: []const u8, args: []const V) V {
        defer Builtins.release(args);
        if (comptime eq(u8, prop, "hardwareConcurrency")) return num(@floatFromInt(std.Thread.getCpuCount() catch 1));
        if (comptime eq(u8, prop, "platform")) return str(if (os_tag == .windows) "Win32" else if (os_tag == .macos) "MacIntel" else "Linux x86_64");
        if (comptime eq(u8, prop, "userAgent")) return str("Node.js/24");
        if (comptime eq(u8, prop, "language")) return str("en-US");
        if (comptime eq(u8, prop, "languages")) return Collection.make(true, &.{str("en-US")});
        return .undef;
    }
};
pub const GlobalThisOps = struct {
    const BASE_ID = GlobalStatics.BASE_ID;
    const wrapFn = GlobalStatics.wrapFn;
    fn wrapNamed(comptime is_math: bool, comptime name: []const u8, comptime id: u32) V {
        const S = struct {
            fn run(frame: Frame) V {
                return if (comptime is_math) Builtins.math(name, frame.args) else ErrorExtra.makeSpecificError(name, frame.args);
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = 1, .named = BASE_ID + id, .env = null } };
    }
    fn regexCtor(frame: Frame) V {
        return RegexBuiltin.create(frame.args, true);
    }
    fn getGlobal(frame: Frame) V {
        Builtins.release(frame.args);
        return Objects.protoSentinel(5, &.{});
    }
    fn addCtor(col: *Collection, comptime name: []const u8, ctor: V, comptime proto_idx: usize) *Collection {
        CallableProps.appendRaw(col, str(name), ctor);
        const p = CallableProps.ensureProps(ctor.asCall());
        if (p.lookup("prototype") == null) CallableProps.appendRaw(p, str("prototype"), Objects.protoSentinel(proto_idx, &.{}));
        return p;
    }
    fn populate(col: *Collection) void {
        const put = CallableProps.appendRaw;
        const gfn: V = .{ .callable = .{ .code = getGlobal, .arity = 0, .named = 0, .env = null } };
        inline for (.{ .{ "\x00g:globalThis", gfn }, .{ "\x00g:global", gfn }, .{ "Infinity", num(std.math.inf(f64)) }, .{ "NaN", num(std.math.nan(f64)) }, .{ "undefined", .undef } }) |e| put(col, str(e[0]), e[1]);
        inline for (.{ .{ "isFinite", NumberBuiltin.globalIsFinite, 1, 20 }, .{ "isNaN", NumberBuiltin.globalIsNaN, 1, 21 }, .{ "parseInt", NumberBuiltin.parseInt, 2, 22 }, .{ "parseFloat", NumberBuiltin.parseFloat, 1, 23 }, .{ "escape", LegacyGlobals.escape, 1, 24 }, .{ "unescape", LegacyGlobals.unescape, 1, 25 } }) |f| put(col, str(f[0]), wrapFn(f[1], f[2], f[3]));
        GlobalStatics.attachObject(addCtor(col, "Object", .{ .callable = .{ .code = Es2025Extra.objCtor, .arity = 1, .named = GlobalStatics.OBJ_ID, .env = null } }, 0));
        inline for (.{ .{ "Array", Objects.arrayNew, 1, 2, 1, .arr }, .{ "String", NumberBuiltin.stringCall, 1, 3, 2, .str_t }, .{ "Number", NumberBuiltin.numberCall, 1, 4, 3, .num_t } }) |c| GlobalStatics.attachCommon(addCtor(col, c[0], wrapFn(c[1], c[2], c[3]), c[4]), c[5]);
        _ = addCtor(col, "Boolean", wrapFn(NumberBuiltin.booleanCall, 1, 5), 0);
        put(addCtor(col, "Map", wrapFn(Collections.mapNew, 0, 6), 8), str("groupBy"), wrapFn(SetExtra.mapGroupBy, 2, 185));
        _ = addCtor(col, "Set", wrapFn(Collections.setNew, 0, 7), 9);
        inline for (.{ "Error", "TypeError", "RangeError", "SyntaxError", "ReferenceError", "URIError", "EvalError" }, 0..) |en, i| {
            const ep = addCtor(col, en, wrapNamed(false, en, 30 + i), 0);
            if (comptime std.mem.eql(u8, en, "Error")) put(ep, str("isError"), wrapFn(Es2025Extra.isError, 1, 39));
        }
        if (comptime feat.symbol) GlobalStatics.attachCommon(addCtor(col, "Symbol", wrapFn(SymbolRuntime.call, 0, 8), 0), .sym);
        if (comptime feat.date) GlobalStatics.attachCommon(addCtor(col, "Date", wrapFn(DateBuiltin.dateNew, 7, 9), 7), .date);
        if (comptime feat.regex) put(addCtor(col, "RegExp", .{ .callable = .{ .code = regexCtor, .arity = 2, .named = BASE_ID + 10, .env = null } }, 6), str("escape"), wrapFn(RegexEscape.escape, 1, 186));
        if ((comptime feat.weak) and use_arc) {
            _ = addCtor(col, "WeakMap", wrapFn(WeakCollections.weakMapNew, 0, 11), 10);
            _ = addCtor(col, "WeakSet", wrapFn(WeakCollections.weakSetNew, 0, 12), 11);
        }
        if (comptime feat.binary) {
            GlobalStatics.attachCommon(addCtor(col, "Uint8Array", wrapFn(BufferBuiltin.uint8New, 1, 13), 0), .u8a);
            put(addCtor(col, "ArrayBuffer", wrapFn(BinaryViews.arrayBufferNew, 1, 14), 0), str("isView"), wrapFn(BinaryViews.isView, 1, 187));
            _ = addCtor(col, "DataView", wrapFn(BinaryViews.dataViewNew, 1, 15), 0);
            GlobalStatics.attachCommon(addCtor(col, "Buffer", wrapFn(BufferBuiltin.bufferFrom, 1, 16), 0), .buf);
        }
        if ((comptime feat.async_rt) and use_arc) GlobalStatics.attachCommon(addCtor(col, "Promise", wrapFn(PromiseBuiltin.newPromise, 1, 17), 0), .prom);
        if (comptime feat.json) {
            const j = Collection.make(false, &.{});
            inline for (.{ .{ "parse", JsonBuiltin.parse, 2, 190 }, .{ "stringify", JsonBuiltin.stringify, 3, 191 }, .{ "rawJSON", JsonBuiltin.rawJSON, 1, 192 }, .{ "isRawJSON", JsonBuiltin.isRawJSON, 1, 193 } }) |e| put(j.asCol(), str(e[0]), wrapFn(e[1], e[2], e[3]));
            put(col, str("JSON"), j);
        }
        const m = Collection.make(false, &.{});
        inline for (.{ .{ "E", std.math.e }, .{ "LN2", std.math.ln2 }, .{ "LN10", std.math.ln10 }, .{ "LOG2E", std.math.log2e }, .{ "LOG10E", std.math.log10e }, .{ "PI", std.math.pi }, .{ "SQRT1_2", std.math.sqrt1_2 }, .{ "SQRT2", std.math.sqrt2 } }) |c| put(m.asCol(), str(c[0]), num(c[1]));
        inline for (.{ "abs", "ceil", "floor", "round", "trunc", "sign", "sqrt", "pow", "min", "max", "sin", "cos", "tan", "asin", "acos", "atan", "atan2", "exp", "log", "log2", "log10", "random", "hypot", "imul", "clz32", "fround", "cbrt", "expm1", "log1p", "sinh", "cosh", "tanh", "asinh", "acosh", "atanh" }, 0..) |fn_n, i| put(m.asCol(), str(fn_n), wrapNamed(true, fn_n, 200 + i));
        put(col, str("Math"), m);
    }
};
