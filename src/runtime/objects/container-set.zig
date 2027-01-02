// Collection property lookup, mutation, reachability and field update operations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BroadcastChannelBuiltin = _zls.BroadcastChannelBuiltin;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const ClassArray = _zls.ClassArray;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const ContainerCycle = _zls.ContainerCycle;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const IterState = _zls.IterState;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const MessageChannelBuiltin = _zls.MessageChannelBuiltin;
const MimeParamsObj = _zls.MimeParamsObj;
const NodeHttpServer = _zls.NodeHttpServer;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const PropIC = _zls.PropIC;
const PropIndex = _zls.PropIndex;
const ProtoSlackIC = _zls.ProtoSlackIC;
const ProxyHooks = _zls.ProxyHooks;
const ShapeTable = _zls.ShapeTable;
const SymbolRuntime = _zls.SymbolRuntime;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const WebSocketBuiltin = _zls.WebSocketBuiltin;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ContainerSet = struct {
    const callGetter = PropIndex.callGetter;
    const callSetter = PropIndex.callSetter;
    const checkCycleNamed = ContainerCycle.checkCycleNamed;
    const checkCycleIdx = ContainerCycle.checkCycleIdx;
    const checkCycle = ContainerCycle.checkCycle;

    fn trySetAccessor(base: V, self: *Collection, prop_name: []const u8, value: V) bool {
        const is_bad_kind = self.kind != .object and (self.kind != .array or self.class_id == null);
        if (is_bad_kind or (prop_name.len > 0 and prop_name[0] == 0)) {
            return false;
        }
        if (!self.has_accessor and self.class_id == null and !self.has_proto) return false;
        if (self.kind == .object and self.has_accessor) {
            if (LangOps.lookupAccessor(self, "\x00s:", prop_name)) |s| {
                callSetter(base, s, value);
                return true;
            }
            if (LangOps.lookupAccessor(self, "\x00g:", prop_name) != null) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot set property which has only a getter");
                return true;
            }
        }
        if (self.kind == .object and self.has_proto and self.lookup(prop_name) == null) {
            return CallableProps.trySetProtoAccessor(base, self, prop_name, value);
        }
        if (self.class_id) |cid| {
            if (Class.findAccessor(cid, self.is_class, true, prop_name)) |m| {
                const guard = base.read();
                defer guard.drop();
                m.code(.{ .receiver = base, .args = &.{value} }).drop();
                return true;
            }
            if (Class.findAccessor(cid, self.is_class, false, prop_name) != null) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot set property which has only a getter");
                return true;
            }
        }
        return false;
    }

    fn tryDefineSpecial(base: V, key: V, value: V) bool {
        if (base.isCall()) {
            CallableProps.setProp(base, key, value);
            return true;
        }
        if (!base.isCol()) return false;
        const c = base.asCol();
        if (c.kind == .array or c.kind == .object) return false;
        var buf: [64]u8 = undefined;
        _ = &buf;
        switch (c.kind) {
            .proxy => if (comptime feat.proxy) {
                ProxyHooks.defineProxy(base, key, value);
                return true;
            },
            .regexp => if (comptime feat.regex) {
                if (std.mem.eql(u8, Collection.property(key, &buf), "lastIndex")) {
                    defer value.drop();
                    c.data.regex.?.last_index = NumberBuiltin.toNumber(value);
                } else CallableProps.defineExpando(c, key, value);
                return true;
            },
            .bytes => if (comptime feat.binary) {
                if (key.isNum()) {
                    ShapeTable.setNumBorrowed(base, key.asNum(), value);
                    return true;
                }
                defer value.drop();
                if (Objects.arrayIndex(Collection.property(key, &buf))) |idx| {
                    const s = c.data.bytes.?.slice();
                    if (idx < s.len) s[idx] = BufferBuiltin.toByte(value);
                }
                return true;
            },
            .typed_array => if (comptime feat.binary) {
                if (key.isNum()) {
                    ShapeTable.setNumBorrowed(base, key.asNum(), value);
                    return true;
                }
                defer value.drop();
                BinaryViews.taSetProperty(c.data.typed_array.?, Collection.property(key, &buf), value);
                return true;
            },
            .url => if (comptime feat.url) {
                defer value.drop();
                UrlBuiltin.setProperty(c.data.url.?, Collection.property(key, &buf), value);
                return true;
            },
            .http_server_res => if (comptime feat.http_node) {
                const prop = Collection.property(key, &buf);
                if (NodeHttpServer.resSetProperty(c.data.http_server_res.?, prop, value)) {
                    value.drop();
                } else CallableProps.defineExpando(c, key, value);
                return true;
            },
            .http_incoming => if (comptime feat.http_node) {
                const prop = Collection.property(key, &buf);
                if (NodeHttpServer.incomingSetProperty(c.data.http_incoming.?, prop, value)) {
                    value.drop();
                } else CallableProps.defineExpando(c, key, value);
                return true;
            },
            .http_server => if (comptime feat.http_node) {
                CallableProps.defineExpando(c, key, value);
                return true;
            },
            .event_emitter => if (comptime feat.events) {
                CallableProps.defineExpando(c, key, value);
                return true;
            },
            .web_socket => if (comptime feat.ws) {
                defer value.drop();
                WebSocketBuiltin.setProperty(c, Collection.property(key, &buf), value);
                return true;
            },
            .message_port => if (comptime feat.mc) {
                defer value.drop();
                MessageChannelBuiltin.portSetProperty(c, Collection.property(key, &buf), value);
                return true;
            },
            .broadcast_channel => if (comptime feat.mc) {
                defer value.drop();
                BroadcastChannelBuiltin.setProperty(c, Collection.property(key, &buf), value);
                return true;
            },
            .mime_type => if (comptime feat.util_web) {
                defer value.drop();
                c.data.mime_type.?.setProperty(Collection.property(key, &buf), value);
                return true;
            },
            else => return false,
        }
        return false;
    }

    fn cacheSetSlot(self: *Collection, prop_name: []const u8, idx: usize, ic: *PropIC) void {
        const bad_dense = Collection.use_dense_vals and !self.isDense();
        if (self.kind != .object or self.shape_id == 0 or self.is_frozen or bad_dense) {
            return;
        }
        if (std.mem.eql(u8, prop_name, "constructor") or idx >= std.math.maxInt(u32)) return;
        if (self.class_id) |cid| {
            if (!Class.canCacheSet(cid)) return;
        }
        ic.recordKey(self.shape_id, @intCast(idx), prop_name, true);
    }

    fn dropTypeErr(v: V, msg: []const u8) void {
        v.drop();
        _ = Flow.throwError("TypeError", msg);
    }

    fn definePropKey(base: V, key: ?V, prop_name: []const u8, value: V, ic: ?*PropIC) void {
        const self = base.asCol();
        if (trySetAccessor(base, self, prop_name, value)) return;
        const slot = self.lookup(prop_name);
        if (self.is_frozen) {
            return dropTypeErr(value, "Cannot assign to read only property of object");
        }

        if (comptime feat.obj_extra) {
            if (self.kind == .object and std.mem.eql(u8, prop_name, "constructor") and value.isCall()) {
                const matched = Es2025Extra.tryAssignWeakCtor(self, value) or blk: {
                    const ep = CallableProps.getEnvProto(value.asCall()) orelse break :blk false;
                    if (!ep.isCol() or ep.asCol().id != self.id) break :blk false;

                    Es2025Extra.registerWeakCtor(self, value.asCall());
                    value.drop();
                    break :blk true;
                };

                if (matched) {
                    self.ensurePairs();
                    self.shape_id = 0;
                    if (slot) |dest| dest.replace(.undef);
                    return;
                }
            }
        }

        const stored = CallableProps.detachOwnerClosure(self, value) orelse value;
        checkCycleNamed(self, prop_name, stored);
        if (slot) |dest| {
            dest.replace(stored);
            ProtoSlackIC.bumpIfProtoObj(self);
            if (ic) |cache| cacheSetSlot(self, prop_name, self.slotIndex(dest), cache);
            return;
        }

        if (self.kind == .array) return ShapeTable.defineArrayProp(self, prop_name, stored);
        if (!self.is_extensible) {
            return dropTypeErr(stored, "Cannot add property, object is not extensible");
        }

        const old_shape = self.shape_id;
        const prev_len = self.items.len;
        const was_dense = self.isDense();
        const k_v = if (key) |kv| Objects.keyString(kv) else str(prop_name);
        self.appendPair(k_v, stored);
        ProtoSlackIC.bumpIfProtoObj(self);
        if (ic) |cache| {
            cacheSetSlot(self, prop_name, self.items.len - 1, cache);
            if (was_dense and self.items.len == prev_len + 1) {
                ShapeTable.recordWriteTrans(self, old_shape, prev_len, prop_name, cache);
            }
        }
    }

    fn setStrSlow(base: V, prop_name: []const u8, value: V, ic: ?*PropIC) void {
        if (!base.isCol() or (base.asCol().kind != .object and base.asCol().kind != .array)) {
            if (tryDefineSpecial(base, str(prop_name), value)) return;
            fail("expected an array or plain object");
        }
        definePropKey(base, null, prop_name, value, ic);
    }

    fn define(base: V, key: V, value: V) void {
        defer key.drop();
        if (tryDefineSpecial(base, key, value)) return;
        if (!base.isCol() or (base.asCol().kind != .array and base.asCol().kind != .object))
            fail("expected an array or plain object");
        const self = base.asCol();
        if (key.isNum() and self.kind == .array and !self.is_frozen) {
            if (ShapeTable.arrayIdx(key.asNum(), self.items.len)) |idx| {
                if (ShapeTable.setArrayFast(self, idx, value)) return;
            }
        }

        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                if (self.kind != .object) {
                    fail("write requires an existing property or array index");
                }

                const sslot = self.lookupSymbol(key.asCol().data.symbol.?.id);
                if (self.is_frozen) {
                    return dropTypeErr(value, "Cannot assign to read only property of object");
                }
                checkCycleNamed(self, "[symbol]", value);
                if (sslot) |dest| return dest.replace(value);
                if (!self.is_extensible) {
                    return dropTypeErr(value, "Cannot add property, object is not extensible");
                }
                self.appendPair(key.read(), value);
                return;
            }
        }

        var buf: [64]u8 = undefined;
        definePropKey(base, key, Collection.property(key, &buf), value, null);
    }

    fn assignProp(self: *Collection, key: V, value: V) void {
        defer key.drop();
        if (comptime feat.proxy) {
            if (self.kind == .proxy) {
                return ProxyHooks.defineProxy(V.makeCol(self), key, value);
            }
        }

        if (self.kind != .object) {
            fail("Object.assign target must be a plain object or instance");
        }

        const is_sym = if (comptime feat.symbol)
            key.isCol() and key.asCol().kind == .symbol
        else
            false;
        const existing = if (is_sym)
            self.lookupSymbol(key.asCol().data.symbol.?.id)
        else
            self.lookup(key.asStr().bytes);
        if (self.is_frozen) {
            return dropTypeErr(value, "Cannot assign to read only property of object");
        }

        if (existing == null and !self.is_extensible) {
            return dropTypeErr(value, "Cannot add property, object is not extensible");
        }
        checkCycleNamed(self, if (is_sym) "[symbol]" else key.asStr().bytes, value);
        if (existing) |dest| return dest.replace(value);
        self.appendPair(key.read(), value);
    }

    pub fn unwrapCallParent(parent: V, pv: V) ?usize {
        if (pv.asCol().class_id) |cid| return cid;
        const env = parent.asCall().env orelse return null;
        for (env.items) |it| {
            if (it.isCol() and it.asCol().is_class) return it.asCol().class_id;
        }
        return null;
    }

    pub fn initBuiltinBase(err_name: []const u8, receiver: V, args: []const V) void {
        if (std.mem.eql(u8, err_name, "Array")) {
            ClassArray.initBuiltinArray(receiver, args);
            return;
        }

        if (std.mem.eql(u8, err_name, "Map") or std.mem.eql(u8, err_name, "Set")) {
            defer Builtins.release(args);
            const src = Builtins.arg(args, 0);
            if (src.isUndef() or src.isNil()) return;
            const is_map = std.mem.eql(u8, err_name, "Map");
            if (!Iterator.canIterate(src)) {
                const msg = if (is_map)
                    "Map input is not iterable"
                else
                    "Set input is not iterable";
                _ = Flow.throwError("TypeError", msg);
                return;
            }
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();
            const col = receiver.asCol();
            const tbl = col.data.table.?;
            while (iter.next()) |item| {
                defer item.drop();
                if (!is_map) {
                    tbl.set(col, item, .undef, true);
                    continue;
                }
                if (!item.isCol() or (item.asCol().kind != .array and item.asCol().kind != .object)) {
                    _ = Flow.throwError("TypeError", "Iterator value is not an entry object");
                    return;
                }
                const k = Collection.getBorrowed(item, num(0));
                defer k.drop();
                const v = Collection.getBorrowed(item, num(1));
                defer v.drop();
                tbl.set(col, k, v, false);
            }
            return;
        }

        LangOps.initBuiltinError(err_name, receiver, args);
    }

    fn makeForOf(src: V) V {
        if (src.isStr()) {
            Collection.next_id += 1;
            const self = Collection.create(.iterator, 0, Collection.next_id);
            const state = allocator.create(IterState) catch @panic("out of memory");
            state.* = .{ .str_v = src };
            self.data = .{ .iter = state };
            return V.makeCol(self);
        }

        if (!src.isCol()) {
            src.drop();
            fail("expected iterable value");
        }

        const c = src.asCol();
        switch (c.kind) {
            .iterator => return src,
            .async_frame => {
                if (comptime feat.async_rt) {
                    if (c.data.async_frame.?.gen_mode == .sync_gen) {
                        return src;
                    }
                }
            },
            .array, .set, .bytes, .typed_array => {
                defer src.drop();
                return Collection.makeIterator(c, .values);
            },
            .map, .search_params => {
                defer src.drop();
                return Collection.makeIterator(c, .entries);
            },
            .headers => {
                defer src.drop();
                if (comptime !feat.http_web) unreachable;
                const arr = c.data.headers.?.makePairsArray(.entries);
                defer arr.drop();
                return Collection.makeIterator(arr.asCol(), .values);
            },
            .form_data => {
                defer src.drop();
                if (comptime !feat.http_web) unreachable;
                const arr = c.data.form_data.?.makePairsArray(.entries);
                defer arr.drop();
                return Collection.makeIterator(arr.asCol(), .values);
            },
            .mime_params => {
                defer src.drop();
                if (comptime !feat.util_web) unreachable;
                return MimeParamsObj.method("entries", src, &.{});
            },
            .object => if (comptime feat.symbol) {
                const it_fn: ?V = it_blk: {
                    if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| {
                        break :it_blk slot.read();
                    }
                    if (c.class_id != null) {
                        break :it_blk ClassCache.lookupSymbol(c, SymbolRuntime.ITERATOR_ID, src);
                    }
                    break :it_blk null;
                };
                if (it_fn) |fn_v| {
                    defer fn_v.drop();
                    if (fn_v.isCall()) {
                        const iter_obj = fn_v.asCall().callWithReceiver(src, &.{});
                        src.drop();
                        if (pending != null) {
                            iter_obj.drop();
                            return .undef;
                        }

                        return iter_obj;
                    }
                }
            },
            .proxy => if (comptime feat.proxy) return ProxyHooks.makeForOfProxy(src),
            else => {},
        }
        src.drop();
        fail("expected iterable value");
    }
};
