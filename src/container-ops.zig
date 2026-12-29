// Collection property lookup, mutation, reachability and field update operations.
const CollectionOps = struct {
    const callGetter = PropIndex.callGetter;
    const callSetter = PropIndex.callSetter;

    fn getArrayProp(self: *Collection, name: []const u8) ?V {
        if (std.mem.eql(u8, name, "length")) return num(@floatFromInt(self.items.len));
        if (self.data.array_extra) |ex| {
            if (std.mem.eql(u8, name, "raw")) if (ex.template_raw) |raw| return raw.read();
            if (ex.match_index) |idx| {
                if (std.mem.eql(u8, name, "index")) return num(@floatFromInt(idx));
                if (std.mem.eql(u8, name, "input")) return if (ex.match_input) |inp| inp.read() else .undef;
                if (std.mem.eql(u8, name, "groups")) return if (ex.match_groups) |grp| grp.read() else .undef;
            }
        }
        if (self.props) |p| if (p.lookup(name)) |slot| return slot.read();
        return null;
    }

    fn getBorrowed(base: V, key: V) V {
        defer key.drop();
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) return ProxyOps.trapGet(base, key, base);
        if (base == .callable) return CallableProps.getProp(base, key);
        if (comptime feat.symbol) {
            if (key == .collection and key.collection.kind == .symbol) {
                const sid = key.collection.data.symbol.?.id;
                if (base == .collection and base.collection.kind == .object) {
                    if (base.collection.lookupSymbol(sid)) |slot| return slot.read();
                    if (base.collection.class_id != null) {
                        if (Class.lookupSymbol(base.collection, sid, base)) |sv| return sv;
                    }
                    if (CallableProps.lookupProtoSymbol(base.collection, sid)) |slot| return slot.read();
                } else if (base == .collection) if (base.collection.props) |p| {
                    if (p.lookupSymbol(sid)) |slot| return slot.read();
                    if (CallableProps.lookupProtoSymbol(p, sid)) |slot| return slot.read();
                };
                if (comptime feat.async_rt) if (base == .collection and base.collection.kind == .async_frame) {
                    const gm = base.collection.data.async_frame.?.gen_mode;
                    if ((gm == .sync_gen and sid == SymbolRuntime.ITERATOR_ID) or (gm == .async_gen and sid == SymbolRuntime.ASYNC_ITERATOR_ID)) {
                        return Callable.make(GeneratorOps.selfIterThunk, 0, 0, &.{base.read()});
                    }
                };
                return .undef;
            }
        }
        var buf: [64]u8 = undefined;
        const name = Collection.property(key, &buf);
        if (base == .str) return Builtins.stringProperty(base.str.bytes, name);
        if (base == .nil or base == .undef) return Flow.throwError("TypeError", if (base == .nil) "Cannot read properties of null" else "Cannot read properties of undefined");
        if (base == .num or base == .boolean) {
            if (comptime feat.obj_extra) {
                if (base == .num) {
                    const np = Objects.protoSentinel(3, &.{});
                    defer np.drop();
                    if (np.collection.lookup(name)) |sl| return sl.read();
                }
                const op = Objects.protoSentinel(0, &.{});
                defer op.drop();
                if (op.collection.lookup(name)) |sl| return sl.read();
            }
            return .undef;
        }
        if (base != .collection) fail("expected a string, array or plain object");
        const self = base.collection;
        if (comptime feat.symbol) if (self.kind == .symbol) return SymbolRuntime.getProperty(self.data.symbol.?, name);
        if (comptime feat.bigint) if (self.kind == .bigint) {
            if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "valueOf")) fail("BigInt methods require direct calls");
            return .undef;
        };
        if (self.kind == .array) {
            if (getArrayProp(self, name)) |v| return v;
        }
        if (self.kind == .regexp) {
            if (comptime !feat.regex) unreachable;
            if (std.mem.eql(u8, name, "toString")) fail("prototype property");
            return RegexBuiltin.getProperty(self.data.regex.?, name);
        }
        if (self.kind == .promise) {
            if (std.mem.eql(u8, name, "then") or std.mem.eql(u8, name, "catch") or std.mem.eql(u8, name, "finally"))
                fail("promise methods require direct calls");
            return .undef;
        }
        if (comptime feat.binary) if (self.kind == .bytes) return BufferBuiltin.getProperty(self.data.bytes.?, name);
        if (comptime feat.url) {
            if (self.kind == .url) return UrlBuiltin.getProperty(self.data.url.?, name);
            if (self.kind == .search_params) return UrlParamsBuiltin.getProperty(self.data.search_params.?, name);
        }
        if (comptime feat.binary) if (self.kind == .text_codec) return TextCodecBuiltin.getProperty(self.data.text_codec.?, name);
        if (comptime feat.crypto) if (self.kind == .crypto_hash) return NodeCrypto.getProperty(self.data.crypto_hash.?, name);
        if (comptime feat.weak) if (self.kind == .weak_map or self.kind == .weak_set) return WeakCollections.getProperty(name);
        if (NodeDispatch.getExtendedProperty(self, name)) |res| {
            if (res == .undef and self.props != null) {
                if (CallableProps.lookupExpandoProp(self, name)) |ev| return ev;
            }
            return res;
        }
        if ((self.kind == .map or self.kind == .set) and std.mem.eql(u8, name, "size")) return num(@floatFromInt(self.data.table.?.count));
        if (name.len > 0 and name[0] == 0) return .undef;
        if (self.lookup(name)) |slot| {
            if (slot.* == .callable) if (slot.callable.env) |env| if (env.owner_slots != 0)
                return CallableProps.rehydrateOwner(slot.*, base);
            return slot.read();
        }
        if (comptime feat.obj_extra) if (self.has_weak and std.mem.eql(u8, name, "constructor")) {
            if (Es2025Extra.lookupWeakCtor(self.id)) |wc| return wc;
        };
        if (self.has_accessor) {
            if (LangOps.lookupAccessor(self, "\x00g:", name)) |g| return callGetter(base, g);
            if (LangOps.lookupAccessor(self, "\x00s:", name) != null) return .undef;
        }
        if (self.class_id != null) {
            var next = self.class_id;
            while (next) |id| : (next = Class.table[id].parent) {
                if (self.is_class and id != self.class_id.?) {
                    if (globalSlot(id).collection.lookup(name)) |slot| return slot.read();
                }
                const gk: Class.Kind = if (self.is_class) .static_getter else .getter;
                if (Class.find(id, gk, name)) |m| {
                    const guard = base.read();
                    defer guard.drop();
                    return m.code(.{ .receiver = base, .args = &.{} });
                }
                const sk: Class.Kind = if (self.is_class) .static_setter else .setter;
                if (Class.find(id, sk, name) != null) return .undef;
                if (Class.find(id, if (self.is_class) .static_method else .method, name) != null)
                    fail("class methods require direct calls");
                if (!self.is_class and Class.table[id].builtin_error != null and std.mem.eql(u8, name, "name"))
                    return str(Class.table[id].builtin_error.?);
            }
            if (Class.lookupDynProp(self, name, base)) |dv| return dv;
        }
        if (self.kind == .object and self.has_proto) {
            if (CallableProps.lookupProtoProp(base, self, name)) |pv| return pv;
        }
        return fallbackProperty(self, name);
    }

    fn fallbackProperty(self: *Collection, name: []const u8) V {
        if (self.kind == .object and self.has_proto) {
            if (self.lookup("\x00proto")) |ps| if (ps.* == .nil) return .undef;
        }
        if (comptime feat.obj_extra) {
            if (std.mem.eql(u8, name, "__proto__")) return ObjectExtra.getPrototypeOf(&.{(V{ .collection = self }).read()});
            if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "hasOwnProperty") or std.mem.eql(u8, name, "valueOf") or std.mem.eql(u8, name, "propertyIsEnumerable")) {
                const proto = Objects.protoSentinel(0, &.{});
                defer proto.drop();
                if (proto.collection.lookup(name)) |sl| return sl.read();
            }
        }
        const inherited = [_][]const u8{ "toString", "valueOf", "constructor", "__proto__", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "hasOwnProperty" };
        for (inherited) |s| if (std.mem.eql(u8, name, s)) return .undef;
        if (self.kind == .map or self.kind == .set or self.kind == .iterator) {
            const members = [_][]const u8{ "set", "get", "has", "delete", "clear", "add", "keys", "values", "entries", "forEach", "next" };
            for (members) |s| if (std.mem.eql(u8, name, s)) fail("collection methods require direct calls");
            return .undef;
        }
        if (self.kind == .date) {
            const dm = [_][]const u8{
                "getTime",     "setTime",        "toISOString", "toUTCString",   "toDateString",    "toTimeString",       "toJSON",          "getTimezoneOffset",
                "getFullYear", "getUTCFullYear", "getMonth",    "getUTCMonth",   "getDate",         "getUTCDate",         "getDay",          "getUTCDay",
                "getHours",    "getUTCHours",    "getMinutes",  "getUTCMinutes", "getSeconds",      "getUTCSeconds",      "getMilliseconds", "getUTCMilliseconds",
                "setFullYear", "setUTCFullYear", "setMonth",    "setUTCMonth",   "setDate",         "setUTCDate",         "setHours",        "setUTCHours",
                "setMinutes",  "setUTCMinutes",  "setSeconds",  "setUTCSeconds", "setMilliseconds", "setUTCMilliseconds",
            };
            for (dm) |s| if (std.mem.eql(u8, name, s)) fail("date methods require direct calls");
            return .undef;
        }
        return .undef;
    }

    fn checkCycle(self: *Collection, value: V) void {
        const node = value.storage() orelse return;
        if (node.id == self.id) fail("cyclic reference");
        if (use_arc and self.refs == 1 and !self.has_weak and self.kind != .proxy) return;
        if (node.props == null) switch (node.kind) {
            .array => if (node.items.len == 0 and node.data.array_extra == null) return,
            .object => if (node.items.len == 0) return,
            .date, .bigint, .symbol, .regexp, .bytes, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .net_blocklist, .net_sockaddr, .async_local, .test_ctx, .headers, .http_server_res, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .fs_dir, .fs_handle, .mime_params => return,
            else => {},
        };
        Collection.epoch += 1;
        if (node.reaches(self)) fail("cyclic reference");
    }

    fn reaches(self: *Collection, target: *Collection) bool {
        if (self.id == target.id) return true;
        if (self.visited == Collection.epoch) return false;
        self.visited = Collection.epoch;
        if (self.props) |p| if (p.reaches(target)) return true;
        switch (self.kind) {
            .array, .object => {
                if (self.kind == .array) if (self.data.array_extra) |ex| {
                    if (ex.match_groups) |grp| if (grp.storage()) |n| if (n.reaches(target)) return true;
                    if (ex.template_raw) |raw| if (raw.storage()) |n| if (n.reaches(target)) return true;
                };
                for (self.items) |child| if (child.storage()) |n| if (n.reaches(target)) return true;
            },
            .map, .set => for (self.data.table.?.entries.items) |row| if (row.active) {
                if (row.key.storage()) |n| if (n.reaches(target)) return true;
                if (row.value.storage()) |n| if (n.reaches(target)) return true;
            },
            .weak_map, .weak_set => if (comptime feat.weak) if (self.data.weak_table) |wt| if (wt.reaches(target)) return true,
            .proxy => if (comptime feat.proxy) if (self.data.proxy) |p| if (p.reaches(target)) return true,
            .iterator => if (self.data.iter) |st| if (!st.done) if (st.target) |t| if (t.reaches(target)) return true,
            .date, .bigint, .symbol, .regexp, .bytes, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .net_blocklist, .net_sockaddr, .async_local, .test_ctx, .headers, .http_server_res, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .fs_dir, .fs_handle, .mime_params => {},
            .http_request, .http_response, .http_server, .http_incoming, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .dgram_socket, .readline, .web_stream, .form_data, .console_obj, .diag_channel, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_mock, .mime_type => if (NodeDispatch.reachesExtended(self, target)) return true,
            .promise => if (comptime feat.async_rt) if (self.data.promise) |ps| {
                if (ps.value.storage()) |n| if (n.reaches(target)) return true;
                for (ps.reactions.items) |r| {
                    if (r.on_fulfilled) |f| if (f.storage()) |n| if (n.reaches(target)) return true;
                    if (r.on_rejected) |f| if (f.storage()) |n| if (n.reaches(target)) return true;
                    if (r.child) |c| if (c.reaches(target)) return true;
                    if (r.async_frame) |af_c| if (af_c.reaches(target)) return true;
                }
            },
            .async_frame => if (comptime feat.async_rt) if (self.data.async_frame) |af| {
                for (af.slots) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
                for (af.env) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
                if (af.receiver.storage()) |n| if (n.reaches(target)) return true;
                if (af.resume_val.storage()) |n| if (n.reaches(target)) return true;
                if (af.yield_val.storage()) |n| if (n.reaches(target)) return true;
                if (af.out) |o| if (o.reaches(target)) return true;
                for (af.gen_queue.items) |req| {
                    if (req.arg.storage()) |n| if (n.reaches(target)) return true;
                    if (req.out.reaches(target)) return true;
                }
            },
        }
        return false;
    }

    fn stepField(base: V, key: V, inc: bool, prefix: bool) V {
        defer base.drop();
        defer key.drop();
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) return ProxyHooks.stepFieldProxy(base, key, inc, prefix);
        if (comptime feat.regex) if (base == .collection and base.collection.kind == .regexp and std.mem.eql(u8, key.str.bytes, "lastIndex")) {
            const old = base.collection.data.regex.?.last_index;
            const next = if (inc) old + 1 else old - 1;
            base.collection.data.regex.?.last_index = next;
            return num(if (prefix) next else old);
        };
        if (base == .callable) {
            var kbuf: [64]u8 = undefined;
            const p = CallableProps.getProps(base.callable) orelse fail("expected existing field");
            const slot = p.lookup(Collection.property(key, &kbuf)) orelse fail("expected existing field");
            if (p.is_frozen) return Flow.throwError("TypeError", "Cannot assign to read only property of object");
            return V.step(slot, inc, prefix);
        }
        if (base != .collection or (base.collection.kind != .object and base.collection.kind != .array)) fail("expected object");
        const self = base.collection;
        var pbuf: [64]u8 = undefined;
        const prop = Collection.property(key, &pbuf);
        const has_acc = self.kind == .object and (LangOps.lookupAccessor(self, "\x00g:", prop) != null or LangOps.lookupAccessor(self, "\x00s:", prop) != null or
            (if (self.class_id) |cid| (Class.findAccessor(cid, self.is_class, false, prop) != null or Class.findAccessor(cid, self.is_class, true, prop) != null) else false));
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
            return if (prefix) next_v else num(old_n);
        }
        if (self.is_frozen) return Flow.throwError("TypeError", "Cannot assign to read only property of object");
        const slot = self.lookup(prop) orelse fail("expected existing field");
        return V.step(slot, inc, prefix);
    }

    fn trySetAccessor(base: V, self: *Collection, prop_name: []const u8, value: V) bool {
        if (self.kind != .object or (prop_name.len > 0 and prop_name[0] == 0)) return false;
        if (!self.has_accessor and self.class_id == null and !self.has_proto) return false;
        if (self.has_accessor) {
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
        if (self.has_proto and self.lookup(prop_name) == null and CallableProps.trySetProtoAccessor(base, self, prop_name, value)) return true;
        return false;
    }

    fn tryDefineSpecial(base: V, key: V, value: V) bool {
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) {
            ProxyHooks.defineProxy(base, key, value);
            return true;
        };
        if (base == .callable) {
            CallableProps.setProp(base, key, value);
            return true;
        }
        if (comptime feat.regex) if (base == .collection and base.collection.kind == .regexp) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            if (!std.mem.eql(u8, Collection.property(key, &buf), "lastIndex")) fail("write requires lastIndex on RegExp");
            base.collection.data.regex.?.last_index = NumberBuiltin.toNumber(value);
            return true;
        };
        if (comptime feat.binary) {
            if (base == .collection and base.collection.kind == .bytes) {
                defer value.drop();
                var buf: [64]u8 = undefined;
                if (Objects.arrayIndex(Collection.property(key, &buf))) |idx| {
                    const s = base.collection.data.bytes.?.slice();
                    if (idx < s.len) s[idx] = BufferBuiltin.toByte(value);
                }
                return true;
            }
            if (base == .collection and base.collection.kind == .typed_array) {
                defer value.drop();
                var buf: [64]u8 = undefined;
                BinaryViews.taSetProperty(base.collection.data.typed_array.?, Collection.property(key, &buf), value);
                return true;
            }
        }
        if (comptime feat.url) if (base == .collection and base.collection.kind == .url) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            UrlBuiltin.setProperty(base.collection.data.url.?, Collection.property(key, &buf), value);
            return true;
        };
        if (comptime feat.http_node) {
            if (base == .collection and base.collection.kind == .http_server_res) {
                var buf: [64]u8 = undefined;
                if (NodeHttpServer.resSetProperty(base.collection.data.http_server_res.?, Collection.property(key, &buf), value)) {
                    value.drop();
                    return true;
                }
                CallableProps.defineExpando(base.collection, key, value);
                return true;
            }
            if (base == .collection and (base.collection.kind == .http_incoming or base.collection.kind == .http_server)) {
                if (base.collection.kind == .http_incoming) {
                    var buf: [64]u8 = undefined;
                    if (NodeHttpServer.incomingSetProperty(base.collection.data.http_incoming.?, Collection.property(key, &buf), value)) {
                        value.drop();
                        return true;
                    }
                }
                CallableProps.defineExpando(base.collection, key, value);
                return true;
            }
        }
        if (comptime feat.events) if (base == .collection and base.collection.kind == .event_emitter) {
            CallableProps.defineExpando(base.collection, key, value);
            return true;
        };
        if (comptime feat.ws) if (base == .collection and base.collection.kind == .web_socket) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            WebSocketBuiltin.setProperty(base.collection, Collection.property(key, &buf), value);
            return true;
        };
        if (comptime feat.mc) {
            if (base == .collection and base.collection.kind == .message_port) {
                defer value.drop();
                var buf: [64]u8 = undefined;
                MessageChannelBuiltin.portSetProperty(base.collection, Collection.property(key, &buf), value);
                return true;
            }
            if (base == .collection and base.collection.kind == .broadcast_channel) {
                defer value.drop();
                var buf: [64]u8 = undefined;
                BroadcastChannelBuiltin.setProperty(base.collection, Collection.property(key, &buf), value);
                return true;
            }
        }
        if (comptime feat.util_web) if (base == .collection and base.collection.kind == .mime_type) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            base.collection.data.mime_type.?.setProperty(Collection.property(key, &buf), value);
            return true;
        };
        return false;
    }

    fn define(base: V, key: V, value: V) void {
        defer key.drop();
        if (tryDefineSpecial(base, key, value)) return;
        if (base != .collection or (base.collection.kind != .array and base.collection.kind != .object))
            fail("expected an array or plain object");
        const self = base.collection;
        if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) {
            if (self.kind != .object) fail("write requires an existing property or array index");
            const sslot = self.lookupSymbol(key.collection.data.symbol.?.id);
            if (self.is_frozen) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot assign to read only property of object");
                return;
            }
            checkCycle(self, value);
            if (sslot) |dest| return dest.replace(value);
            if (!self.is_extensible) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot add property, object is not extensible");
                return;
            }
            self.appendPair(key.read(), value);
            return;
        };
        var buf: [64]u8 = undefined;
        const prop_name = Collection.property(key, &buf);
        if (trySetAccessor(base, self, prop_name, value)) return;
        const slot = self.lookup(prop_name);
        if (self.is_frozen) {
            value.drop();
            _ = Flow.throwError("TypeError", "Cannot assign to read only property of object");
            return;
        }
        if (comptime feat.obj_extra) if (self.kind == .object and std.mem.eql(u8, prop_name, "constructor") and Es2025Extra.tryAssignWeakCtor(self, value)) {
            if (slot) |dest| dest.replace(.undef);
            return;
        };
        const stored = CallableProps.detachOwnerClosure(self, value) orelse value;
        checkCycle(self, stored);
        if (slot) |dest| return dest.replace(stored);
        if (self.kind == .array) {
            if (std.mem.eql(u8, prop_name, "length")) {
                defer stored.drop();
                const n = NumberBuiltin.toNumber(stored);
                if (!std.math.isFinite(n) or n < 0 or n > 4294967295.0 or @trunc(n) != n) {
                    _ = Flow.throwError("RangeError", "Invalid array length");
                    return;
                }
                const new_len: usize = @intFromFloat(n);
                if (new_len < self.items.len) {
                    for (self.items[new_len..]) |it| it.drop();
                    self.resizeItems(new_len);
                } else if (new_len > self.items.len) {
                    const old_len = self.items.len;
                    self.resizeItems(new_len);
                    @memset(self.items[old_len..], .undef);
                }
                return;
            }
            if (Objects.arrayIndex(prop_name)) |idx| {
                if (idx >= 1_048_576) {
                    stored.drop();
                    fail("write requires an existing property or array index");
                }
                if (!self.is_extensible) {
                    stored.drop();
                    _ = Flow.throwError("TypeError", "Cannot add property, object is not extensible");
                    return;
                }
                const old_len = self.items.len;
                const new_len = @as(usize, idx) + 1;
                self.resizeItems(new_len);
                if (idx > old_len) @memset(self.items[old_len..idx], .undef);
                self.items[idx] = stored;
                return;
            }
            stored.drop();
            fail("write requires an existing property or array index");
        }
        if (!self.is_extensible) {
            stored.drop();
            _ = Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            return;
        }
        self.appendPair(Objects.keyString(key), stored);
    }

    fn assignProp(self: *Collection, key: V, value: V) void {
        defer key.drop();
        if (comptime feat.proxy) if (self.kind == .proxy) return ProxyHooks.defineProxy(.{ .collection = self }, key, value);
        if (self.kind != .object) fail("Object.assign target must be a plain object or instance");
        const is_sym = if (comptime feat.symbol) key == .collection and key.collection.kind == .symbol else false;
        const existing = if (is_sym) self.lookupSymbol(key.collection.data.symbol.?.id) else self.lookup(key.str.bytes);
        if (self.is_frozen) {
            value.drop();
            _ = Flow.throwError("TypeError", "Cannot assign to read only property of object");
            return;
        }
        if (existing == null and !self.is_extensible) {
            value.drop();
            _ = Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            return;
        }
        checkCycle(self, value);
        if (existing) |dest| return dest.replace(value);
        self.appendPair(key.read(), value);
    }

    fn makeForOf(src: V) V {
        if (src == .str) {
            Collection.next_id += 1;
            const self = Collection.create(.iterator, 0, Collection.next_id);
            const state = allocator.create(IterState) catch @panic("out of memory");
            state.* = .{ .str_v = src };
            self.data = .{ .iter = state };
            return .{ .collection = self };
        }
        if (src != .collection) {
            src.drop();
            fail("expected iterable value");
        }
        const c = src.collection;
        switch (c.kind) {
            .iterator => return src,
            .async_frame => {
                if (comptime feat.async_rt) if (c.data.async_frame.?.gen_mode == .sync_gen) return src;
                src.drop();
                fail("expected iterable value");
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
                return Collection.makeIterator(arr.collection, .values);
            },
            .form_data => {
                defer src.drop();
                if (comptime !feat.http_web) unreachable;
                const arr = c.data.form_data.?.makePairsArray(.entries);
                defer arr.drop();
                return Collection.makeIterator(arr.collection, .values);
            },
            .mime_params => {
                defer src.drop();
                if (comptime !feat.util_web) unreachable;
                return MimeParamsObj.method("entries", src, &.{});
            },
            .object => {
                if (comptime feat.symbol) {
                    const it_fn: ?V = if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot|
                        slot.read()
                    else if (c.class_id != null)
                        Class.lookupSymbol(c, SymbolRuntime.ITERATOR_ID, src)
                    else
                        null;
                    if (it_fn) |fn_v| {
                        defer fn_v.drop();
                        if (fn_v == .callable) {
                            const iter_obj = fn_v.callable.callWithReceiver(src, &.{});
                            src.drop();
                            if (pending != null) {
                                iter_obj.drop();
                                return .undef;
                            }
                            return iter_obj;
                        }
                    }
                }
                src.drop();
                fail("expected iterable value");
            },
            .proxy => if (comptime feat.proxy) return ProxyHooks.makeForOfProxy(src) else {
                src.drop();
                fail("expected iterable value");
            },
            else => {
                src.drop();
                fail("expected iterable value");
            },
        }
    }
};
