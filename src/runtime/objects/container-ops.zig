// Collection property lookup, mutation, reachability and field update operations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
const ContainerCycle = _zls.ContainerCycle;
const ContainerSet = _zls.ContainerSet;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const NodeCrypto = _zls.NodeCrypto;
const NodeDispatch = _zls.NodeDispatch;
const Objects = _zls.Objects;
const PropIC = _zls.PropIC;
const PropIndex = _zls.PropIndex;
const ProxyHooks = _zls.ProxyHooks;
const ProxyOps = _zls.ProxyOps;
const RegexBuiltin = _zls.RegexBuiltin;
const ShapeTable = _zls.ShapeTable;
const StringMethodsThunk = _zls.StringMethodsThunk;
const SymbolRuntime = _zls.SymbolRuntime;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlParamsBuiltin = _zls.UrlParamsBuiltin;
const V = _zls.V;
const WeakCollections = _zls.WeakCollections;
const fail = _zls.fail;
const globalSlot = _zls.globalSlot;
const num = _zls.num;
const str = _zls.str;
var pending: ?V = null;
// @jex-zls:end
pub const CollectionOps = struct {
    const callGetter = PropIndex.callGetter;
    const callSetter = PropIndex.callSetter;

    fn getArrayProp(self: *Collection, name: []const u8) ?V {
        if (std.mem.eql(u8, name, "length")) return num(@floatFromInt(self.items.len));
        if (self.data.array_extra) |ex| {
            if (std.mem.eql(u8, name, "raw")) {
                if (ex.template_raw) |raw| return raw.read();
            }
            if (ex.match_index) |idx| {
                if (std.mem.eql(u8, name, "index")) return num(@floatFromInt(idx));
                if (std.mem.eql(u8, name, "input")) {
                    if (ex.match_input) |inp| return inp.read();
                    return .undef;
                }
                if (std.mem.eql(u8, name, "groups")) {
                    if (ex.match_groups) |grp| return grp.read();
                    return .undef;
                }
            }
        }
        if (self.props) |p| {
            if (p.lookup(name)) |slot| return slot.read();
        }
        return null;
    }

    fn getObjectProp(base: V, self: *Collection, name: []const u8, ic: ?*PropIC) V {
        if (name.len > 0 and name[0] == 0) return .undef;
        if (self.lookup(name)) |slot| {
            if (ic) |cache| {
                if (self.shape_id != 0 and (!Collection.use_dense_vals or self.isDense())) {
                    const idx = self.slotIndex(slot);
                    if (idx < std.math.maxInt(u32)) {
                        const can_set = if (self.class_id) |cid|
                            Class.canCacheSet(cid)
                        else
                            true;
                        cache.recordKey(self.shape_id, @intCast(idx), name, can_set);
                    }
                }
            }
            if (slot.isCall()) {
                if (slot.asCall().env) |env| {
                    if (env.owner_slots != 0) return CallableProps.rehydrateOwner(slot.*, base);
                }
            }
            return slot.read();
        }
        if (comptime feat.obj_extra) {
            if (self.has_weak and std.mem.eql(u8, name, "constructor")) {
                if (Es2025Extra.lookupWeakCtor(self.id)) |wc| return wc;
            }
        }

        if (self.has_accessor) {
            if (LangOps.lookupAccessor(self, "\x00g:", name)) |g| return callGetter(base, g);
            if (LangOps.lookupAccessor(self, "\x00s:", name) != null) return .undef;
        }

        if (self.has_proto) {
            if (CallableProps.lookupProtoProp(base, self, name)) |pv| return pv;
            return ShapeTable.fallbackProperty(self, name);
        }
        if (self.class_id != null) {
            var next = self.class_id;
            while (next) |id| : (next = Class.table[id].parent) {
                if (self.is_class and id != self.class_id.?) {
                    if (globalSlot(id).asCol().lookup(name)) |slot| return slot.read();
                }
                const gk: Class.Kind = if (self.is_class)
                    .static_getter
                else
                    .getter;
                if (Class.find(id, gk, name)) |m| {
                    const guard = base.read();
                    defer guard.drop();
                    return m.code(.{ .receiver = base, .args = &.{} });
                }
                const sk: Class.Kind = if (self.is_class)
                    .static_setter
                else
                    .setter;
                if (Class.find(id, sk, name) != null) return .undef;
                const mk: Class.Kind = if (self.is_class)
                    .static_method
                else
                    .method;
                if (Class.find(id, mk, name)) |m|
                    return V.makeCall(.{ .code = m.code, .arity = 64, .named = 0, .env = null });
                if (!self.is_class and Class.table[id].builtin_error != null and
                    std.mem.eql(u8, name, "name"))
                    return str(Class.table[id].builtin_error.?);
            }

            if (!self.is_class and std.mem.eql(u8, name, "constructor")) {
                return globalSlot(self.class_id.?).read();
            }
            if (comptime @hasDecl(Class, "ensurePrototype")) {
                if (self.is_class and std.mem.eql(u8, name, "prototype")) {
                    return Class.ensurePrototype(self);
                }
            }
            if (ClassCache.lookupDynProp(self, name, base)) |dv| return dv;
        }
        if (ic) |cache| return ShapeTable.fallbackOrRecordAbsent(self, name, cache);
        return ShapeTable.fallbackProperty(self, name);
    }

    fn getCollectionProp(base: V, self: *Collection, name: []const u8, ic: ?*PropIC) V {
        return switch (self.kind) {
            .object => getObjectProp(base, self, name, ic),
            .array => blk: {
                if (getArrayProp(self, name)) |v| break :blk v;
                if (name.len > 0 and name[0] == 0) break :blk .undef;
                if (self.lookup(name)) |slot| {
                    if (slot.isCall()) {
                        if (slot.asCall().env) |env| {
                            if (env.owner_slots != 0) {
                                break :blk CallableProps.rehydrateOwner(slot.*, base);
                            }
                        }
                    }
                    break :blk slot.read();
                }
                if (comptime @hasDecl(Class, "getArrayClassProp")) {
                    if (self.class_id != null) {
                        if (Class.getArrayClassProp(base, self, name)) |cv| break :blk cv;
                    }
                }
                break :blk ShapeTable.fallbackProperty(self, name);
            },

            .proxy => blk: {
                if (comptime feat.proxy) break :blk ProxyOps.trapGet(base, str(name), base);
                unreachable;
            },
            .symbol => blk: {
                if (comptime feat.symbol) break :blk SymbolRuntime.getProperty(self.data.symbol.?, name);
                unreachable;
            },
            .bigint => if (comptime feat.bigint) blk: {
                if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "valueOf")) {
                    fail("BigInt methods require direct calls");
                }
                break :blk .undef;
            } else unreachable,
            .regexp => if (comptime feat.regex) blk: {
                if (std.mem.eql(u8, name, "toString")) {
                    const S = struct {
                        fn run(frame: Frame) V {
                            defer Builtins.release(frame.args);
                            if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .regexp) {
                                return Flow.throwError(
                                    "TypeError",
                                    "RegExp.prototype.toString requires a RegExp receiver",
                                );
                            }
                            return RegexBuiltin.formatRegex(frame.receiver.asCol().data.regex.?);
                        }
                    };
                    break :blk V.makeCall(.{ .code = S.run, .arity = 0, .named = 0x5245_5801, .env = null });
                }
                const rv = RegexBuiltin.getProperty(self.data.regex.?, name);
                if (rv.isUndef() and self.props != null) {
                    if (CallableProps.lookupExpandoProp(self, name)) |ev| break :blk ev;
                }
                break :blk rv;
            } else unreachable,
            .promise => blk: {
                if (std.mem.eql(u8, name, "then") or
                    std.mem.eql(u8, name, "catch") or
                    std.mem.eql(u8, name, "finally"))
                    fail("promise methods require direct calls");
                break :blk .undef;
            },

            .bytes => blk: {
                if (comptime feat.binary) break :blk BufferBuiltin.getProperty(self.data.bytes.?, name);
                unreachable;
            },

            .url => blk: {
                if (comptime feat.url) break :blk UrlBuiltin.getProperty(self.data.url.?, name);
                unreachable;
            },
            .search_params => blk: {
                if (comptime feat.url) {
                    break :blk UrlParamsBuiltin.getProperty(self.data.search_params.?, name);
                }
                unreachable;
            },
            .text_codec => blk: {
                if (comptime feat.binary) {
                    break :blk TextCodecBuiltin.getProperty(self.data.text_codec.?, name);
                }
                unreachable;
            },
            .crypto_hash => blk: {
                if (comptime feat.crypto) break :blk NodeCrypto.getProperty(self.data.crypto_hash.?, name);
                unreachable;
            },
            .weak_map, .weak_set => blk: {
                if (comptime feat.weak) break :blk WeakCollections.getProperty(name);
                unreachable;
            },
            .map, .set => blk: {
                if (std.mem.eql(u8, name, "size")) {
                    break :blk num(@floatFromInt(self.data.table.?.count));
                }
                break :blk ShapeTable.fallbackProperty(self, name);
            },
            .iterator, .date, .async_frame => ShapeTable.fallbackProperty(self, name),
            else => blk: {
                if (NodeDispatch.getExtendedProperty(self, name)) |res| {
                    if (res.isUndef() and self.props != null) {
                        if (CallableProps.lookupExpandoProp(self, name)) |ev| break :blk ev;
                    }
                    break :blk res;
                }
                break :blk ShapeTable.fallbackProperty(self, name);
            },
        };
    }

    fn getStrSlow(base: V, name: []const u8, ic: ?*PropIC) V {
        if (base.isCol()) return getCollectionProp(base, base.asCol(), name, ic);
        if (base.isCall()) return CallableProps.getProp(base, str(name));
        if (base.isStr()) {
            const sv = Builtins.stringProperty(base.asStr(), name);
            if (!sv.isUndef()) return sv;
            if (comptime @hasDecl(@import("root"), "StringMethodsThunk")) {
                if (std.mem.eql(u8, name, "constructor")) {
                    if (@import("root").StringMethodsThunk.lookupPrimCtor(base)) |ctor| return ctor;
                } else if (@import("root").StringMethodsThunk.lookupStringMethod(name)) |m| {
                    return m;
                }
            }
            if (comptime !feat.obj_extra) return .undef;
            const sp = Objects.protoSentinel(2, &.{});
            defer sp.drop();
            if (sp.asCol().lookup(name)) |sl| return sl.read();
            return .undef;
        }
        if (base.isNil() or base.isUndef()) {
            const msg = if (base.isNil())
                "Cannot read properties of null"
            else
                "Cannot read properties of undefined";
            return Flow.throwError("TypeError", msg);
        }
        if (base.isNum() or base.isBool()) {
            if (comptime @hasDecl(@import("root"), "StringMethodsThunk")) {
                if (std.mem.eql(u8, name, "constructor")) {
                    if (@import("root").StringMethodsThunk.lookupPrimCtor(base)) |ctor| return ctor;
                }
            }
            if (comptime feat.obj_extra) {
                if (base.isNum()) {
                    const np = Objects.protoSentinel(3, &.{});
                    defer np.drop();
                    if (np.asCol().lookup(name)) |sl| return sl.read();
                }
                const op = Objects.protoSentinel(0, &.{});
                defer op.drop();
                if (op.asCol().lookup(name)) |sl| return sl.read();
            }
            return .undef;
        }
        fail("expected a string, array or plain object");
    }

    fn getBorrowed(base: V, key: V) V {
        defer key.drop();
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(base)) return ProxyOps.trapGet(base, key, base);
        }

        if (base.isCall()) return CallableProps.getProp(base, key);
        if (key.isNum() and base.isCol()) {
            const c = base.asCol();
            if (c.kind == .array) {
                if (ShapeTable.arrayIdx(key.asNum(), c.items.len)) |idx| {
                    return c.items[idx].read();
                }

                const kn = key.asNum();
                if (kn >= 0.0 and kn < 4294967295.0 and @trunc(kn) == kn and c.props == null) {
                    return .undef;
                }
            } else if ((comptime feat.binary) and (c.kind == .typed_array or c.kind == .bytes)) {
                return ShapeTable.getNumBorrowed(base, key.asNum());
            }
        } else if (key.isNum() and base.isStr()) return ShapeTable.getNumBorrowed(base, key.asNum());
        if (comptime feat.symbol) {
            if (key.isCol() and key.asCol().kind == .symbol) {
                return ShapeTable.getSymbolProp(base, key.asCol().data.symbol.?.id);
            }
        }

        var buf: [64]u8 = undefined;
        return getStrSlow(base, Collection.property(key, &buf), null);
    }

    const findCycleNode = ContainerCycle.findCycleNode;
    const checkCycleNamed = ContainerCycle.checkCycleNamed;
    const checkCycleIdx = ContainerCycle.checkCycleIdx;
    const checkCycle = ContainerCycle.checkCycle;
    const reaches = ContainerCycle.reaches;
    const trySetAccessor = ContainerSet.trySetAccessor;
    const tryDefineSpecial = ContainerSet.tryDefineSpecial;
    const cacheSetSlot = ContainerSet.cacheSetSlot;
    const dropTypeErr = ContainerSet.dropTypeErr;
    const definePropKey = ContainerSet.definePropKey;
    const setStrSlow = ContainerSet.setStrSlow;
    const define = ContainerSet.define;
    const assignProp = ContainerSet.assignProp;
    const makeForOf = ContainerSet.makeForOf;

    fn stepField(base: V, key: V, inc: bool, prefix: bool) V {
        defer base.drop();
        defer key.drop();
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(base)) {
                return ProxyHooks.stepFieldProxy(base, key, inc, prefix);
            }
        }

        if (comptime feat.regex) {
            if (base.isCol() and base.asCol().kind == .regexp and
                std.mem.eql(u8, key.asStr().bytes, "lastIndex"))
            {
                const old = base.asCol().data.regex.?.last_index;
                const next = if (inc) old + 1 else old - 1;
                base.asCol().data.regex.?.last_index = next;
                return num(if (prefix) next else old);
            }
        }

        if (base.isCall()) {
            var kbuf: [64]u8 = undefined;
            const p = CallableProps.getProps(base.asCall()) orelse fail("expected existing field");
            const slot = p.lookup(Collection.property(key, &kbuf)) orelse fail("expected existing field");
            if (p.is_frozen) {
                return Flow.throwError("TypeError", "Cannot assign to read only property of object");
            }

            return V.step(slot, inc, prefix);
        }

        if (!base.isCol() or (base.asCol().kind != .object and base.asCol().kind != .array)) {
            fail("expected object");
        }

        const self = base.asCol();
        var pbuf: [64]u8 = undefined;
        const prop = Collection.property(key, &pbuf);
        const has_obj_acc = self.kind == .object and
            (LangOps.lookupAccessor(self, "\x00g:", prop) != null or
                LangOps.lookupAccessor(self, "\x00s:", prop) != null);
        const has_acc = has_obj_acc or
            acc_blk: {
                const cid = self.class_id orelse break :acc_blk false;
                break :acc_blk Class.findAccessor(cid, self.is_class, false, prop) != null or
                    Class.findAccessor(cid, self.is_class, true, prop) != null;
            };
        if (has_acc) {
            const cur = getBorrowed(base, key.read());
            if (pending != null) {
                cur.drop();
                return .undef;
            }

            const old_n = cur.number();
            const next_v = num(if (inc) old_n + 1 else old_n - 1);
            define(base, key.read(), next_v);
            if (pending != null) return .undef;
            if (prefix) return next_v;
            return num(old_n);
        }

        if (self.is_frozen) {
            return Flow.throwError("TypeError", "Cannot assign to read only property of object");
        }

        const slot = self.lookup(prop) orelse arr_blk: {
            if (self.kind == .array and self.props != null) {
                break :arr_blk self.props.?.lookup(prop);
            }
            break :arr_blk null;
        } orelse fail("expected existing field");
        return V.step(slot, inc, prefix);
    }
};
