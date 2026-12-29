// Collection property lookup, mutation, reachability and field update operations.
const CollectionOps = struct {
    fn getBorrowed(base: V, key: V) V {
        defer key.drop();
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) return ProxyOps.trapGet(base, key, base);
        if (base == .callable) return CallableProps.getProp(base, key);
        if (comptime feat.symbol) {
            if (key == .collection and key.collection.kind == .symbol) {
                const sid = key.collection.symbol.?.id;
                if (base == .collection and base.collection.kind == .object) {
                    if (base.collection.lookupSymbol(sid)) |slot| return slot.read();
                    if (CallableProps.lookupProtoSymbol(base.collection, sid)) |slot| return slot.read();
                } else if (base == .collection) if (base.collection.props) |p| {
                    if (p.lookupSymbol(sid)) |slot| return slot.read();
                    if (CallableProps.lookupProtoSymbol(p, sid)) |slot| return slot.read();
                };
                if (comptime feat.async_rt) if (base == .collection and base.collection.kind == .async_frame) {
                    const gm = base.collection.async_frame.?.gen_mode;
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
        if (base != .collection) fail("expected a string, array or plain object");
        const self = base.collection;
        if (comptime feat.symbol) if (self.kind == .symbol) return SymbolRuntime.getProperty(self.symbol.?, name);
        if (comptime feat.bigint) if (self.kind == .bigint) {
            if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "valueOf")) fail("BigInt methods require direct calls");
            return .undef;
        };
        if (self.kind == .array) {
            if (std.mem.eql(u8, name, "length")) return num(@floatFromInt(self.items.len));
            if (std.mem.eql(u8, name, "raw")) if (self.template_raw) |raw| return raw.read();
            if (self.match_index) |idx| {
                if (std.mem.eql(u8, name, "index")) return num(@floatFromInt(idx));
                if (std.mem.eql(u8, name, "input")) return if (self.match_input) |inp| inp.read() else .undef;
                if (std.mem.eql(u8, name, "groups")) return if (self.match_groups) |grp| grp.read() else .undef;
            }
        }
        if (self.kind == .regexp) {
            if (comptime !feat.regex) unreachable;
            if (std.mem.eql(u8, name, "toString")) fail("prototype property");
            return RegexBuiltin.getProperty(self.regex.?, name);
        }
        if (self.kind == .promise) {
            if (std.mem.eql(u8, name, "then") or std.mem.eql(u8, name, "catch") or std.mem.eql(u8, name, "finally"))
                fail("promise methods require direct calls");
            return .undef;
        }
        if (comptime feat.binary) if (self.kind == .bytes) return BufferBuiltin.getProperty(self.bytes.?, name);
        if (comptime feat.url) {
            if (self.kind == .url) return UrlBuiltin.getProperty(self.url.?, name);
            if (self.kind == .search_params) return UrlParamsBuiltin.getProperty(self.search_params.?, name);
        }
        if (comptime feat.binary) if (self.kind == .text_codec) return TextCodecBuiltin.getProperty(self.text_codec.?, name);
        if (comptime feat.crypto) if (self.kind == .crypto_hash) return NodeCrypto.getProperty(self.crypto_hash.?, name);
        if (comptime feat.weak) if (self.kind == .weak_map or self.kind == .weak_set) return WeakCollections.getProperty(name);
        if (NodeDispatch.getExtendedProperty(self, name)) |res| {
            if (res == .undef and self.props != null) {
                if (CallableProps.lookupExpandoProp(self, name)) |ev| return ev;
            }
            return res;
        }
        if ((self.kind == .map or self.kind == .set) and std.mem.eql(u8, name, "size")) return num(@floatFromInt(self.table.?.count));
        if (name.len > 0 and name[0] == 0) return .undef;
        if (self.lookup(name)) |slot| return slot.read();
        if (LangOps.lookupAccessor(self, "\x00g:", name)) |g| {
            return if (g.* == .callable) g.callable.callWithReceiver(base, &.{}) else .undef;
        }
        if (LangOps.lookupAccessor(self, "\x00s:", name) != null) return .undef;
        if (self.class_id != null) {
            var next = self.class_id;
            while (next) |id| : (next = Class.table[id].parent) {
                if (self.is_class and id != self.class_id.?) {
                    if (globalSlot(id).collection.lookup(name)) |slot| return slot.read();
                }
                const gk: Class.Kind = if (self.is_class) .static_getter else .getter;
                if (Class.find(id, gk, name)) |m| return m.code(.{ .receiver = base, .args = &.{} });
                const sk: Class.Kind = if (self.is_class) .static_setter else .setter;
                if (Class.find(id, sk, name) != null) return .undef;
                if (Class.find(id, if (self.is_class) .static_method else .method, name) != null)
                    fail("class methods require direct calls");
                if (!self.is_class and Class.table[id].builtin_error != null and std.mem.eql(u8, name, "name"))
                    return str(Class.table[id].builtin_error.?);
            }
        }
        if (self.kind == .object) {
            if (CallableProps.lookupProtoProp(base, self, name)) |pv| return pv;
        }
        return fallbackProperty(self, name);
    }

    fn fallbackProperty(self: *Collection, name: []const u8) V {
        const inherited = [_][]const u8{ "toString", "valueOf", "constructor", "__proto__", "isPrototypeOf", "propertyIsEnumerable", "toLocaleString", "hasOwnProperty" };
        for (inherited) |s| if (std.mem.eql(u8, name, s)) fail("prototype property");
        if (self.kind == .map or self.kind == .set or self.kind == .iterator) {
            const members = [_][]const u8{ "set", "get", "has", "delete", "clear", "add", "keys", "values", "entries", "forEach", "next" };
            for (members) |s| if (std.mem.eql(u8, name, s)) fail("collection methods require direct calls");
            return .undef;
        }
        if (self.kind == .date) {
            const date_members = [_][]const u8{
                "getTime",         "setTime",            "toISOString",     "toUTCString",
                "toDateString",    "toTimeString",       "toJSON",          "getTimezoneOffset",
                "getFullYear",     "getUTCFullYear",     "getMonth",        "getUTCMonth",
                "getDate",         "getUTCDate",         "getDay",          "getUTCDay",
                "getHours",        "getUTCHours",        "getMinutes",      "getUTCMinutes",
                "getSeconds",      "getUTCSeconds",      "getMilliseconds", "getUTCMilliseconds",
                "setFullYear",     "setUTCFullYear",     "setMonth",        "setUTCMonth",
                "setDate",         "setUTCDate",         "setHours",        "setUTCHours",
                "setMinutes",      "setUTCMinutes",      "setSeconds",      "setUTCSeconds",
                "setMilliseconds", "setUTCMilliseconds",
            };
            for (date_members) |s| if (std.mem.eql(u8, name, s)) fail("date methods require direct calls");
            return .undef;
        }
        if (self.kind == .array and name.len > 0 and std.ascii.isAlphabetic(name[0])) fail("unsupported array property");
        return .undef;
    }

    fn reaches(self: *Collection, target: *Collection) bool {
        if (self.id == target.id) return true;
        if (self.visited == Collection.epoch) return false;
        self.visited = Collection.epoch;
        if (self.props) |p| if (p.reaches(target)) return true;
        switch (self.kind) {
            .array, .object => {
                if (self.match_groups) |grp| if (grp.storage()) |node| if (node.reaches(target)) return true;
                if (self.template_raw) |raw| if (raw.storage()) |node| if (node.reaches(target)) return true;
                for (self.items) |child| {
                    if (child.storage()) |node| if (node.reaches(target)) return true;
                }
            },
            .map, .set => {
                for (self.table.?.entries.items) |row| {
                    if (!row.active) continue;
                    if (row.key.storage()) |node| if (node.reaches(target)) return true;
                    if (row.value.storage()) |node| if (node.reaches(target)) return true;
                }
            },
            .weak_map, .weak_set => {
                if (comptime feat.weak) if (self.weak_table) |wt| if (wt.reaches(target)) return true;
            },
            .proxy => {
                if (comptime feat.proxy) if (self.proxy) |p| if (p.reaches(target)) return true;
            },
            .iterator => {
                if (self.iter) |state| {
                    if (!state.done) if (state.target) |t| if (t.reaches(target)) return true;
                }
            },
            .date, .bigint, .symbol, .regexp, .bytes, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .net_blocklist, .net_sockaddr, .async_local, .test_ctx, .headers, .http_server_res, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .fs_dir, .fs_handle, .mime_params => {},
            .http_request, .http_response, .http_server, .http_incoming, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .dgram_socket, .readline, .web_stream, .form_data, .console_obj, .diag_channel, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_mock, .mime_type => if (NodeDispatch.reachesExtended(self, target)) return true,
            .promise => {
                if (comptime feat.async_rt) if (self.promise) |ps| {
                    if (ps.value.storage()) |node| if (node.reaches(target)) return true;
                    for (ps.reactions.items) |r| {
                        if (r.on_fulfilled) |f| if (f.storage()) |node| if (node.reaches(target)) return true;
                        if (r.on_rejected) |f| if (f.storage()) |node| if (node.reaches(target)) return true;
                        if (r.child) |c| if (c.reaches(target)) return true;
                        if (r.async_frame) |af_c| if (af_c.reaches(target)) return true;
                    }
                };
            },
            .async_frame => {
                if (comptime feat.async_rt) if (self.async_frame) |af| {
                    for (af.slots) |v| if (v.storage()) |node| if (node.reaches(target)) return true;
                    for (af.env) |v| if (v.storage()) |node| if (node.reaches(target)) return true;
                    if (af.receiver.storage()) |node| if (node.reaches(target)) return true;
                    if (af.resume_val.storage()) |node| if (node.reaches(target)) return true;
                    if (af.yield_val.storage()) |node| if (node.reaches(target)) return true;
                    if (af.out) |o| if (o.reaches(target)) return true;
                    for (af.gen_queue.items) |req| {
                        if (req.arg.storage()) |node| if (node.reaches(target)) return true;
                        if (req.out.reaches(target)) return true;
                    }
                };
            },
        }
        return false;
    }

    fn stepField(base: V, key: V, inc: bool, prefix: bool) V {
        defer base.drop();
        defer key.drop();
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) return ProxyHooks.stepFieldProxy(base, key, inc, prefix);
        if (comptime feat.regex) if (base == .collection and base.collection.kind == .regexp and std.mem.eql(u8, key.str.bytes, "lastIndex")) {
            const old = base.collection.regex.?.last_index;
            const next = if (inc) old + 1 else old - 1;
            base.collection.regex.?.last_index = next;
            return num(if (prefix) next else old);
        };
        if (base == .callable) {
            const p = CallableProps.getProps(base.callable) orelse fail("expected existing field");
            const slot = p.lookup(key.str.bytes) orelse fail("expected existing field");
            if (p.is_frozen) return Flow.throwError("TypeError", "Cannot assign to read only property of object");
            return V.step(slot, inc, prefix);
        }
        if (base != .collection or base.collection.kind != .object) fail("expected object");
        const self = base.collection;
        const prop = key.str.bytes;
        const has_acc = LangOps.lookupAccessor(self, "\x00g:", prop) != null or LangOps.lookupAccessor(self, "\x00s:", prop) != null or
            (if (self.class_id) |cid| (Class.findAccessor(cid, self.is_class, false, prop) != null or Class.findAccessor(cid, self.is_class, true, prop) != null) else false);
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
        if (LangOps.lookupAccessor(self, "\x00s:", prop_name)) |s| {
            if (s.* == .callable) s.callable.callWithReceiver(base, &.{value}).drop() else value.drop();
            return true;
        }
        if (LangOps.lookupAccessor(self, "\x00g:", prop_name) != null) {
            value.drop();
            _ = Flow.throwError("TypeError", "Cannot set property which has only a getter");
            return true;
        }
        if (self.class_id) |cid| {
            if (Class.findAccessor(cid, self.is_class, true, prop_name)) |m| {
                m.code(.{ .receiver = base, .args = &.{value} }).drop();
                return true;
            }
            if (Class.findAccessor(cid, self.is_class, false, prop_name) != null) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot set property which has only a getter");
                return true;
            }
        }
        if (self.lookup(prop_name) == null and CallableProps.trySetProtoAccessor(base, self, prop_name, value)) return true;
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
            base.collection.regex.?.last_index = NumberBuiltin.toNumber(value);
            return true;
        };
        if (comptime feat.binary) {
            if (base == .collection and base.collection.kind == .bytes) {
                defer value.drop();
                var buf: [64]u8 = undefined;
                if (Objects.arrayIndex(Collection.property(key, &buf))) |idx| {
                    const s = base.collection.bytes.?.slice();
                    if (idx < s.len) s[idx] = BufferBuiltin.toByte(value);
                }
                return true;
            }
            if (base == .collection and base.collection.kind == .typed_array) {
                defer value.drop();
                var buf: [64]u8 = undefined;
                BinaryViews.taSetProperty(base.collection.typed_array.?, Collection.property(key, &buf), value);
                return true;
            }
        }
        if (comptime feat.url) if (base == .collection and base.collection.kind == .url) {
            defer value.drop();
            var buf: [64]u8 = undefined;
            UrlBuiltin.setProperty(base.collection.url.?, Collection.property(key, &buf), value);
            return true;
        };
        if (comptime feat.http_node) {
            if (base == .collection and base.collection.kind == .http_server_res) {
                var buf: [64]u8 = undefined;
                if (NodeHttpServer.resSetProperty(base.collection.http_server_res.?, Collection.property(key, &buf), value)) {
                    value.drop();
                    return true;
                }
                CallableProps.defineExpando(base.collection, key, value);
                return true;
            }
            if (base == .collection and (base.collection.kind == .http_incoming or base.collection.kind == .http_server)) {
                if (base.collection.kind == .http_incoming) {
                    var buf: [64]u8 = undefined;
                    if (NodeHttpServer.incomingSetProperty(base.collection.http_incoming.?, Collection.property(key, &buf), value)) {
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
            base.collection.mime_type.?.setProperty(Collection.property(key, &buf), value);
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
            const sslot = self.lookupSymbol(key.collection.symbol.?.id);
            if (self.is_frozen) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot assign to read only property of object");
                return;
            }
            if (value.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(self)) fail("cyclic reference");
            }
            if (sslot) |dest| return dest.replace(value);
            if (!self.is_extensible) {
                value.drop();
                _ = Flow.throwError("TypeError", "Cannot add property, object is not extensible");
                return;
            }
            const len = self.items.len;
            self.items = allocator.realloc(self.items, len + 2) catch @panic("out of memory");
            self.items[len] = key.read();
            self.items[len + 1] = value;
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
        if (value.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(self)) fail("cyclic reference");
        }
        if (slot) |dest| return dest.replace(value);
        if (self.kind == .array) fail("write requires an existing property or array index");
        if (!self.is_extensible) {
            value.drop();
            _ = Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            return;
        }
        const k = Objects.keyString(key);
        const len = self.items.len;
        self.items = allocator.realloc(self.items, len + 2) catch @panic("out of memory");
        self.items[len] = k;
        self.items[len + 1] = value;
    }

    fn assignProp(self: *Collection, key: V, value: V) void {
        defer key.drop();
        if (comptime feat.proxy) if (self.kind == .proxy) return ProxyHooks.defineProxy(.{ .collection = self }, key, value);
        if (self.kind != .object) fail("Object.assign target must be a plain object or instance");
        const is_sym = if (comptime feat.symbol) key == .collection and key.collection.kind == .symbol else false;
        const existing = if (is_sym) self.lookupSymbol(key.collection.symbol.?.id) else self.lookup(key.str.bytes);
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
        if (value.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(self)) fail("cyclic reference");
        }
        if (existing) |dest| return dest.replace(value);
        const len = self.items.len;
        self.items = allocator.realloc(self.items, len + 2) catch @panic("out of memory");
        self.items[len] = key.read();
        self.items[len + 1] = value;
    }
};
