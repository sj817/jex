// Extended Error subclasses, Object.* meta-operations, ES2024/ES2025 Map/Set helpers and RegExp.escape.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const LangOps = _zls.LangOps;
const ObjectExtraMeta = _zls.ObjectExtraMeta;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const SetExtra = _zls.SetExtra;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ObjectExtra = struct {
    const eq = std.mem.eql;

    fn isCyclic(v: V, target: *Collection) bool {
        if (comptime !(@hasDecl(feat, "strict_acyclic") and feat.strict_acyclic)) return false;

        const node = v.storage() orelse return false;
        Collection.epoch += 1;

        return node.reaches(target);
    }

    fn writeProp(c: *Collection, k: V, value: V, frozen_msg: []const u8, ext_msg: []const u8) bool {
        const existing = c.lookup(k.asStr().bytes);

        if ((existing != null and c.is_frozen) or (existing == null and !c.is_extensible)) {
            value.drop();

            const err_msg = if (existing != null) frozen_msg else ext_msg;
            _ = Flow.throwError("TypeError", err_msg);

            return false;
        }

        if (isCyclic(value, c)) fail("cyclic reference");

        if (existing) |dest| dest.replace(value) else c.appendPair(k.read(), value);

        return true;
    }

    fn setOrAppendProp(c: *Collection, key: V, value: V) void {
        defer key.drop();

        if (c.kind != .object) {
            value.drop();
            _ = Flow.throwError("TypeError", "Target must be a plain object");
            return;
        }

        const k = Objects.keyString(key);
        defer k.drop();
        _ = writeProp(
            c,
            k,
            value,
            "Cannot assign to read only property of object",
            "Cannot add property, object is not extensible",
        );
    }

    fn tryApplyAccessor(c: *Collection, owner: ?*Collection, key: V, desc_v: V) ?bool {
        const g = desc_v.asCol().lookup("get");

        const s = desc_v.asCol().lookup("set");

        if (g == null and s == null) return null;
        if (owner) |o| {
            if (o.kind == .array) {
                var items: [4]V = undefined;
                var n: usize = 0;
                var detached = false;
                inline for (.{ .{ "get", g }, .{ "set", s } }) |p| if (p[1]) |sl| {
                    const raw = sl.read();
                    const d = CallableProps.detachClosureFor(o, raw);
                    if (d != null) detached = true;
                    items[n] = str(p[0]);
                    items[n + 1] = d orelse raw;
                    n += 2;
                };
                if (!detached) Builtins.release(items[0..n]) else {
                    const tmp = Collection.make(false, items[0..n]);
                    defer tmp.drop();
                    return Es2025Extra.applyAccessorDesc(c, owner, key, tmp);
                }
            }
        }
        return Es2025Extra.applyAccessorDesc(c, owner, key, desc_v);
    }

    fn applyDescriptor(c: *Collection, owner: ?*Collection, key: V, desc_v: V) bool {
        if (!desc_v.isCol() or desc_v.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Property description must be an object");
            return false;
        }
        if (tryApplyAccessor(c, owner, key, desc_v)) |ok| return ok;
        const val_slot = desc_v.asCol().lookup("value");
        if (c.lookup(key.asStr().bytes) != null and val_slot == null) {
            if (c.is_frozen) {
                _ = Flow.throwError("TypeError", "Cannot redefine property");
                return false;
            }
            return true;
        }
        const val = if (val_slot) |slot| slot.read() else V.undef;
        return writeValueProp(c, owner, key, val);
    }

    fn writeValueProp(c: *Collection, owner: ?*Collection, key: V, raw_val: V) bool {
        var val = raw_val;
        if (CallableProps.detachClosureFor(owner orelse c, val)) |d| val = d;
        if (owner) |o| {
            if (isCyclic(val, o)) fail("cyclic reference");
        }

        if (comptime feat.lang_ops) {
            if (!c.is_frozen) {
                const kname = key.asStr().bytes;

                if (kname.len <= 125) {
                    var buf: [128]u8 = undefined;
                    inline for (.{ "\x00g:", "\x00s:" }) |prefix| {
                        @memcpy(buf[0..3], prefix);
                        @memcpy(buf[3 .. 3 + kname.len], kname);
                        _ = LangOps.removeRawKey(c, buf[0 .. 3 + kname.len]);
                    }
                } else {
                    inline for (.{ "\x00g:", "\x00s:" }) |prefix| {
                        const ak = std.mem.concat(allocator, u8, &.{ prefix, kname }) catch
                            @panic("out of memory");
                        defer allocator.free(ak);
                        _ = LangOps.removeRawKey(c, ak);
                    }
                }
            }
        }
        return writeProp(
            c,
            key,
            val,
            "Cannot redefine property",
            "Cannot define property, object is not extensible",
        );
    }

    pub fn defineValueFast(
        target: V,
        key: V,
        val: V,
        enumerable: bool,
        writable: bool,
        configurable: bool,
    ) V {
        _ = .{ enumerable, writable, configurable };
        if (!target.isCol() and !target.isCall()) {
            return Flow.throwError("TypeError", "Object.defineProperty called on non-object");
        }
        if (!use_arc) fail("Object.defineProperty requires ARC");
        const resolved = CallableProps.resolveMetaTarget(target, true) orelse {
            return Flow.throwError(
                "TypeError",
                "Object.defineProperty target must be a plain object",
            );
        };
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                resolved.props.assignProp(key.read(), val.read());
                if (pending == null) return target.read();
                return .undef;
            }
        }
        const k = Objects.keyString(key);
        defer k.drop();
        if (writeValueProp(resolved.props, resolved.owner, k, val.read())) return target.read();
        return .undef;
    }

    fn defineProperty(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (!obj.isCol() and !obj.isCall()) {
            return Flow.throwError("TypeError", "Object.defineProperty called on non-object");
        }
        const desc = Builtins.arg(args, 2);
        if (!desc.isCol() or desc.asCol().kind != .object) {
            return Flow.throwError("TypeError", "Property description must be an object");
        }
        if (!use_arc) fail("Object.defineProperty requires ARC");
        const target = CallableProps.resolveMetaTarget(obj, true) orelse {
            return Flow.throwError(
                "TypeError",
                "Object.defineProperty target must be a plain object",
            );
        };

        const raw_key = Builtins.arg(args, 1);
        if (comptime feat.symbol) {
            if (raw_key.isCol() and raw_key.asCol().kind == .symbol) {
                if (Es2025Extra.applySymbolDescriptor(target.props, raw_key, desc)) return obj.read();
                return .undef;
            }
        }
        const key = Objects.keyString(raw_key);
        defer key.drop();
        if (applyDescriptor(target.props, target.owner, key, desc)) return obj.read();
        return .undef;
    }

    fn applyPropsObject(dst: *Collection, props: *Collection) bool {
        if (props.kind == .object and !props.is_error) {
            if (props.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                const n = ShapeTable.fillKeys(props.shape_id, kbuf[0..props.items.len]);
                var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
                for (0..n) |i| {
                    pbuf[i * 2] = kbuf[i];
                    pbuf[i * 2 + 1] = props.items[i];
                }
                const order = Objects.ownIndices(pbuf[0 .. n * 2]);
                defer allocator.free(order);
                for (order) |pos| if (!applyDescriptor(dst, dst, pbuf[pos], pbuf[pos + 1])) return false;
                return Es2025Extra.applyPropsSymbols(dst, props);
            }
            const order = Objects.ownIndices(props.items);
            defer allocator.free(order);
            for (order) |pos| {
                if (!applyDescriptor(dst, dst, props.items[pos], props.items[pos + 1])) return false;
            }
            return Es2025Extra.applyPropsSymbols(dst, props);
        }
        if (props.kind == .array) {
            for (props.items, 0..) |desc, i| {
                const key = Objects.indexKey(i);
                defer key.drop();
                if (!applyDescriptor(dst, dst, key, desc)) return false;
            }
        }
        return true;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const proto = Builtins.arg(args, 0);
        if (!proto.isNil() and !proto.isCol() and !proto.isCall())
            return Flow.throwError("TypeError", "Object prototype may only be an Object or null");
        const res = Collection.make(false, &.{});
        if (proto.isCol() and !proto.asCol().is_class and proto.asCol().class_id != null) {
            res.asCol().class_id = proto.asCol().class_id;
        }
        if ((proto.isNil() or proto.isCol() or proto.isCall()) and !isCyclic(proto, res.asCol()))
            res.asCol().appendPair(str("\x00proto"), proto.read());
        const props = Builtins.arg(args, 1);
        if (props.isUndef()) return res;
        if (!props.isCol()) {
            res.drop();
            return Flow.throwError("TypeError", "Object.create propertiesObject must be an object");
        }
        if (applyPropsObject(res.asCol(), props.asCol())) return res;
        return SetExtra.abortSet(res);
    }

    fn getOwnPropertyNames(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        var pack: Pack = .{};
        defer pack.free();
        if (obj.isStr()) {
            const len = std.unicode.calcUtf16LeLen(obj.asStr().bytes) catch fail("invalid UTF-8");
            for (0..len) |i| pack.add(Objects.indexKey(i));
            pack.add(str("length"));
            return Collection.make(true, pack.values.items);
        }
        if (obj.isCall()) {
            CallableProps.getCallableOwnNames(obj.asCall(), false, &pack);
            return Collection.make(true, pack.values.items);
        }
        if (!obj.isCol()) return Collection.make(true, &.{});
        const c = obj.asCol();
        switch (c.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(c, false);
                defer allocator.free(keys);
                for (keys) |kv| pack.add(kv);
            },
            .array => {
                for (0..c.items.len) |i| pack.add(Objects.indexKey(i));
                pack.add(str("length"));
                if (c.arrayExtras()) |ex| {
                    if (ex.match_index != null) {
                        for ([_][]const u8{ "index", "input", "groups" }) |k| pack.add(str(k));
                    }
                }
            },
            .regexp => pack.add(str("lastIndex")),
            .bytes => if (comptime feat.binary) for (0..c.data.bytes.?.len) |i| pack.add(Objects.indexKey(i)),
            .typed_array => if (comptime feat.binary) {
                for (0..c.data.typed_array.?.len) |i| pack.add(Objects.indexKey(i));
            },
            .proxy => if (comptime feat.proxy) {
                const keys = ProxyOps.trapOwnKeys(obj) orelse return .undef;
                defer allocator.free(keys);
                for (keys) |kv| if (kv.isStr()) pack.add(kv) else kv.drop();
            },
            else => {},
        }
        return Collection.make(true, pack.values.items);
    }

    fn makeDescriptor(val: V, writable: bool, enumerable: bool, configurable: bool) V {
        return Collection.make(false, &.{
            str("value"),
            val,
            str("writable"),
            boolean(writable),
            str("enumerable"),
            boolean(enumerable),
            str("configurable"),
            boolean(configurable),
        });
    }

    fn getOwnPropertyDescriptor(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(obj)) {
                if (!obj.asCol().data.proxy.?.checkRevoked()) return .undef;
                const p_target = obj.asCol().data.proxy.?.target.read();
                return getOwnPropertyDescriptor(&.{ p_target, Builtins.arg(args, 1).read() });
            }
        }
        var buf: [64]u8 = undefined;
        const key = Collection.property(Builtins.arg(args, 1), &buf);
        if (obj.isStr()) {
            if (eq(u8, key, "length")) {
                const u16_len = std.unicode.calcUtf16LeLen(obj.asStr().bytes) catch fail("invalid UTF-8");
                return makeDescriptor(Builtins.size(u16_len), false, false, false);
            }
            if (Objects.arrayIndex(key)) |idx| {
                const s = Builtins.units(obj.asStr().bytes);
                defer allocator.free(s);
                if (idx < s.len) {
                    return makeDescriptor(Builtins.fromUnits(s[idx..][0..1]), false, true, false);
                }
            }
            return .undef;
        }
        if (obj.isCall()) return CallableProps.getCallableDesc(obj.asCall(), key);
        if (!obj.isCol()) return .undef;
        const c = obj.asCol();
        const wr = !c.is_frozen;
        const cfg = !c.is_sealed and !c.is_frozen;
        return switch (c.kind) {
            .object => blk: {
                if (key.len > 0 and key[0] == 0) break :blk .undef;
                if (c.lookup(key)) |slot| {
                    const val = CallableProps.rehydrateOwner(slot.*, obj);
                    break :blk makeDescriptor(val, wr, !LangOps.isErrorHiddenKey(c, key), cfg);
                }
                const g = LangOps.lookupAccessor(c, "\x00g:", key);
                const s = LangOps.lookupAccessor(c, "\x00s:", key);
                if (g != null or s != null) {
                    const get_v: V = if (g) |gv| gv.read() else .undef;
                    const set_v: V = if (s) |sv| sv.read() else .undef;
                    break :blk Collection.make(false, &.{
                        str("get"),
                        get_v,
                        str("set"),
                        set_v,
                        str("enumerable"),
                        boolean(true),
                        str("configurable"),
                        boolean(cfg),
                    });
                }
                break :blk .undef;
            },
            .array => blk: {
                if (eq(u8, key, "length")) {
                    break :blk makeDescriptor(Builtins.size(c.items.len), wr, false, false);
                }
                if (c.lookup(key)) |slot| {
                    break :blk makeDescriptor(slot.read(), wr, true, cfg);
                }
                if (c.arrayExtras()) |ex| {
                    if (ex.match_index) |idx| {
                        if (eq(u8, key, "index")) {
                            break :blk makeDescriptor(Builtins.size(idx), wr, true, cfg);
                        }
                        if (eq(u8, key, "input")) {
                            const inp: V = if (ex.match_input) |iv|
                                iv.read()
                            else
                                .undef;
                            break :blk makeDescriptor(inp, wr, true, cfg);
                        }
                        if (eq(u8, key, "groups")) {
                            const grp: V = if (ex.match_groups) |gv|
                                gv.read()
                            else
                                .undef;
                            break :blk makeDescriptor(grp, wr, true, cfg);
                        }
                    }
                }
                break :blk .undef;
            },
            .regexp => blk: {
                if (comptime !feat.regex) break :blk .undef;
                if (!eq(u8, key, "lastIndex")) break :blk .undef;
                break :blk makeDescriptor(num(c.data.regex.?.last_index), true, false, false);
            },
            .bytes => blk: {
                if (comptime !feat.binary) break :blk .undef;
                const idx = Objects.arrayIndex(key) orelse break :blk .undef;
                if (idx >= c.data.bytes.?.len) break :blk .undef;
                const byte_v = num(@floatFromInt(c.data.bytes.?.slice()[idx]));
                break :blk makeDescriptor(byte_v, true, true, true);
            },
            .typed_array => blk: {
                if (comptime !feat.binary) break :blk .undef;
                const idx = Objects.arrayIndex(key) orelse break :blk .undef;
                const ta = c.data.typed_array.?;
                if (idx >= ta.len) break :blk .undef;
                const elem_v = if (BigIntTypedArray.isBigIntKind(ta.elem_kind))
                    BigIntTypedArray.readElemV(ta, idx)
                else
                    num(ta.getElem(idx));
                break :blk makeDescriptor(elem_v, true, true, true);
            },
            else => .undef,
        };
    }
    const setIntegrity = ObjectExtraMeta.setIntegrity;
    const freeze = ObjectExtraMeta.freeze;
    const seal = ObjectExtraMeta.seal;
    const preventExtensions = ObjectExtraMeta.preventExtensions;
    const checkIntegrity = ObjectExtraMeta.checkIntegrity;
    const isFrozen = ObjectExtraMeta.isFrozen;
    const isSealed = ObjectExtraMeta.isSealed;
    const isExtensible = ObjectExtraMeta.isExtensible;
    const groupByImpl = ObjectExtraMeta.groupByImpl;
    const groupBy = ObjectExtraMeta.groupBy;
    const getPrototypeOf = ObjectExtraMeta.getPrototypeOf;
    const setPrototypeOf = ObjectExtraMeta.setPrototypeOf;
};
