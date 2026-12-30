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
    fn getObjectProp(base: V, self: *Collection, name: []const u8, ic: ?*PropIC) V {
        if (name.len > 0 and name[0] == 0) return .undef;
        if (self.lookup(name)) |slot| {
            if (ic) |cache| if (self.shape_id != 0) {
                const idx = self.slotIndex(slot);
                if (idx < std.math.maxInt(u32)) cache.* = .{ .shape_id = self.shape_id, .slot_idx = @intCast(idx) };
            };
            if (slot.* == .callable) if (slot.callable.env) |env| if (env.owner_slots != 0)
                return CallableProps.rehydrateOwner(slot.*, base);
            return slot.read();
        }
        if (comptime feat.obj_extra) if (self.has_weak and std.mem.eql(u8, name, "constructor")) if (Es2025Extra.lookupWeakCtor(self.id)) |wc| return wc;
        if (self.has_accessor) {
            if (LangOps.lookupAccessor(self, "\x00g:", name)) |g| return callGetter(base, g);
            if (LangOps.lookupAccessor(self, "\x00s:", name) != null) return .undef;
        }
        if (self.class_id != null) {
            var next = self.class_id;
            while (next) |id| : (next = Class.table[id].parent) {
                if (self.is_class and id != self.class_id.?) if (globalSlot(id).collection.lookup(name)) |slot| return slot.read();
                const gk: Class.Kind = if (self.is_class) .static_getter else .getter;
                if (Class.find(id, gk, name)) |m| {
                    const guard = base.read();
                    defer guard.drop();
                    return m.code(.{ .receiver = base, .args = &.{} });
                }
                const sk: Class.Kind = if (self.is_class) .static_setter else .setter;
                if (Class.find(id, sk, name) != null) return .undef;
                if (Class.find(id, if (self.is_class) .static_method else .method, name)) |m|
                    return .{ .callable = .{ .code = m.code, .arity = 0, .named = 0, .env = null } };
                if (!self.is_class and Class.table[id].builtin_error != null and std.mem.eql(u8, name, "name"))
                    return str(Class.table[id].builtin_error.?);
            }
            if (!self.is_class and std.mem.eql(u8, name, "constructor")) return globalSlot(self.class_id.?).read();
            if (comptime @hasDecl(Class, "ensurePrototype")) if (self.is_class and std.mem.eql(u8, name, "prototype")) return Class.ensurePrototype(self);
            if (Class.lookupDynProp(self, name, base)) |dv| return dv;
        }
        if (self.has_proto) if (CallableProps.lookupProtoProp(base, self, name)) |pv| return pv;
        return ShapeTable.fallbackProperty(self, name);
    }
    fn getCollectionProp(base: V, self: *Collection, name: []const u8, ic: ?*PropIC) V {
        return switch (self.kind) {
            .object => getObjectProp(base, self, name, ic),
            .array => blk: {
                if (getArrayProp(self, name)) |v| break :blk v;
                if (name.len > 0 and name[0] == 0) break :blk .undef;
                if (self.lookup(name)) |slot| {
                    if (slot.* == .callable) if (slot.callable.env) |env| if (env.owner_slots != 0)
                        break :blk CallableProps.rehydrateOwner(slot.*, base);
                    break :blk slot.read();
                }
                if (comptime @hasDecl(Class, "getArrayClassProp")) if (self.class_id != null) {
                    if (Class.getArrayClassProp(base, self, name)) |cv| break :blk cv;
                };
                break :blk ShapeTable.fallbackProperty(self, name);
            },
            .proxy => if (comptime feat.proxy) ProxyOps.trapGet(base, str(name), base) else unreachable,
            .symbol => if (comptime feat.symbol) SymbolRuntime.getProperty(self.data.symbol.?, name) else unreachable,
            .bigint => if (comptime feat.bigint) blk: {
                if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "valueOf")) fail("BigInt methods require direct calls");
                break :blk .undef;
            } else unreachable,
            .regexp => if (comptime feat.regex) blk: {
                if (std.mem.eql(u8, name, "toString")) fail("prototype property");
                const rv = RegexBuiltin.getProperty(self.data.regex.?, name);
                if (rv == .undef and self.props != null) if (CallableProps.lookupExpandoProp(self, name)) |ev| break :blk ev;
                break :blk rv;
            } else unreachable,
            .promise => blk: {
                if (std.mem.eql(u8, name, "then") or std.mem.eql(u8, name, "catch") or std.mem.eql(u8, name, "finally"))
                    fail("promise methods require direct calls");
                break :blk .undef;
            },
            .bytes => if (comptime feat.binary) BufferBuiltin.getProperty(self.data.bytes.?, name) else unreachable,
            .url => if (comptime feat.url) UrlBuiltin.getProperty(self.data.url.?, name) else unreachable,
            .search_params => if (comptime feat.url) UrlParamsBuiltin.getProperty(self.data.search_params.?, name) else unreachable,
            .text_codec => if (comptime feat.binary) TextCodecBuiltin.getProperty(self.data.text_codec.?, name) else unreachable,
            .crypto_hash => if (comptime feat.crypto) NodeCrypto.getProperty(self.data.crypto_hash.?, name) else unreachable,
            .weak_map, .weak_set => if (comptime feat.weak) WeakCollections.getProperty(name) else unreachable,
            .map, .set => if (std.mem.eql(u8, name, "size")) num(@floatFromInt(self.data.table.?.count)) else ShapeTable.fallbackProperty(self, name),
            .iterator, .date, .async_frame => ShapeTable.fallbackProperty(self, name),
            else => blk: {
                if (NodeDispatch.getExtendedProperty(self, name)) |res| {
                    if (res == .undef and self.props != null) if (CallableProps.lookupExpandoProp(self, name)) |ev| break :blk ev;
                    break :blk res;
                }
                break :blk ShapeTable.fallbackProperty(self, name);
            },
        };
    }
    fn getStrSlow(base: V, name: []const u8, ic: ?*PropIC) V {
        if (base == .collection) return getCollectionProp(base, base.collection, name, ic);
        if (base == .callable) return CallableProps.getProp(base, str(name));
        if (base == .str) {
            const sv = Builtins.stringProperty(base.str.bytes, name);
            if (sv != .undef or (comptime !feat.obj_extra)) return sv;
            const sp = Objects.protoSentinel(2, &.{});
            defer sp.drop();
            return if (sp.collection.lookup(name)) |sl| sl.read() else .undef;
        }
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
        fail("expected a string, array or plain object");
    }
    fn getBorrowed(base: V, key: V) V {
        defer key.drop();
        if (comptime feat.proxy) if (ProxyOps.isProxy(base)) return ProxyOps.trapGet(base, key, base);
        if (base == .callable) return CallableProps.getProp(base, key);
        if (comptime feat.symbol) if (key == .collection and key.collection.kind == .symbol) return ShapeTable.getSymbolProp(base, key.collection.data.symbol.?.id);
        var buf: [64]u8 = undefined;
        return getStrSlow(base, Collection.property(key, &buf), null);
    }
    const CycleHop = struct { edge: []const u8, next: *Collection, is_fn: bool, is_prop: bool };
    fn kindLabel(c: *const Collection) []const u8 {
        if (c.kind == .object) return if (c.is_class) "Class" else if (c.class_id != null) "Instance" else "Object";
        if (c.kind == .array) return if (c.owner_slots != 0 or c.props != null) "Closure" else "Array";
        return if (c.kind == .map) "Map" else if (c.kind == .set) "Set" else if (c.kind == .promise) "Promise" else @tagName(c.kind);
    }
    fn putFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) usize {
        const s = std.fmt.bufPrint(buf[pos..], fmt, args) catch fail("cyclic reference");
        return pos + s.len;
    }
    fn failFmt(buf: []u8, pos: usize, comptime fmt: []const u8, args: anytype) noreturn {
        const end = putFmt(buf, pos, fmt, args);
        fail(buf[0..end]);
    }
    fn putHop(buf: []u8, pos: usize, pre: []const u8, kind: []const u8, is_arr: bool, edge: []const u8) usize {
        if (edge.len == 0 or edge[0] == '[') return putFmt(buf, pos, "{s}{s}{s}", .{ pre, kind, edge });
        if (is_arr) return putFmt(buf, pos, "{s}{s}[{s}]", .{ pre, kind, edge });
        if (edge[0] != 0) return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, edge });
        if (edge.len >= 3 and (edge[1] == 'g' or edge[1] == 's') and edge[2] == ':') return putFmt(buf, pos, "{s}{s}.{s} {s}", .{ pre, kind, if (edge[1] == 'g') "get" else "set", edge[3..] });
        if (std.mem.indexOfScalar(u8, edge, ':')) |ci| if (std.mem.startsWith(u8, edge, "\x00#s") or std.mem.startsWith(u8, edge, "\x00p:")) return putFmt(buf, pos, "{s}{s}.#{s}", .{ pre, kind, edge[ci + 1 ..] });
        return putFmt(buf, pos, "{s}{s}.{s}", .{ pre, kind, if (std.mem.eql(u8, edge, "\x00proto")) "__proto__" else "[internal]" });
    }
    fn stepTo(v: V, target: *Collection, seen: []const u64) ?*Collection {
        const n = v.storage() orelse return null;
        if (n.id == target.id) return n;
        for (seen) |sid| if (sid == n.id) return null;
        Collection.epoch += 1;
        return if (n.reaches(target)) n else null;
    }
    fn findNextHop(cur: *Collection, target: *Collection, seen: []const u64, ibuf: *[24]u8) ?CycleHop {
        for ([_]?*Collection{ cur.props, if (cur.kind == .object) cur else null }) |mo| if (mo) |obj| {
            if (obj.id == target.id) return .{ .edge = "[props]", .next = obj, .is_fn = false, .is_prop = false };
            var i: usize = 0;
            while (i + 1 < obj.items.len) : (i += 2) {
                if (stepTo(obj.items[i + 1], target, seen)) |n| return .{ .edge = if (obj.items[i] == .str) obj.items[i].str.bytes else "[symbol]", .next = n, .is_fn = obj.items[i + 1] == .callable, .is_prop = true };
            }
        };
        if (cur.kind == .array) {
            for (cur.items, 0..) |val, idx| if (stepTo(val, target, seen)) |n| return .{ .edge = std.fmt.bufPrint(ibuf, "{d}", .{idx}) catch "[item]", .next = n, .is_fn = val == .callable, .is_prop = false };
            if (cur.data.array_extra) |ex| {
                if (ex.match_groups) |g| if (stepTo(g, target, seen)) |n| return .{ .edge = "groups", .next = n, .is_fn = false, .is_prop = true };
                if (ex.template_raw) |r| if (stepTo(r, target, seen)) |n| return .{ .edge = "raw", .next = n, .is_fn = false, .is_prop = true };
            }
        }
        if (cur.kind == .map or cur.kind == .set) for (cur.data.table.?.entries.items) |row| if (row.active) {
            for ([_]V{ row.key, row.value }) |v| if (stepTo(v, target, seen)) |n| return .{ .edge = "[entry]", .next = n, .is_fn = v == .callable, .is_prop = false };
        };
        return null;
    }
    fn failCycleImpl(owner_kind: []const u8, edge: []const u8, self: *Collection, node: *Collection, node_is_fn: bool) noreturn {
        var buf: [320]u8 = undefined;
        var pos = putHop(&buf, 0, "cyclic reference: ", owner_kind, self.kind == .array and !std.mem.eql(u8, owner_kind, "Function"), edge);
        if (node.id == self.id) failFmt(&buf, pos, " -> self", .{});
        var seen: [8]u64 = undefined;
        var cur = node;
        var cur_fn = node_is_fn or (cur.kind == .array and (cur.owner_slots != 0 or cur.props != null));
        for (0..seen.len) |d| {
            seen[d] = cur.id;
            const cur_kind = if (cur_fn) "Closure" else kindLabel(cur);
            var ibuf: [24]u8 = undefined;
            const hop = findNextHop(cur, self, seen[0 .. d + 1], &ibuf) orelse failFmt(&buf, pos, " -> {s} -> {s}", .{ cur_kind, owner_kind });
            pos = putHop(&buf, pos, " -> ", cur_kind, cur.kind == .array and !hop.is_prop, hop.edge);
            if (hop.next.id == self.id) fail(buf[0..pos]);
            cur = hop.next;
            cur_fn = hop.is_fn;
        }
        failFmt(&buf, pos, " -> {s}", .{owner_kind});
    }
    fn failCycleFrom(owner_kind: []const u8, edge: []const u8, self: *Collection, node: *Collection) noreturn {
        failCycleImpl(owner_kind, edge, self, node, false);
    }
    fn failCycle(self: *Collection, edge: []const u8, node: *Collection) noreturn {
        failCycleImpl(kindLabel(self), edge, self, node, false);
    }
    fn failCycleIdx(self: *Collection, idx: usize, node: *Collection, is_fn: bool) noreturn {
        var ibuf: [24]u8 = undefined;
        failCycleImpl(kindLabel(self), std.fmt.bufPrint(&ibuf, "{d}", .{idx}) catch "[item]", self, node, is_fn);
    }
    inline fn findCycleNode(self: *Collection, value: V) ?*Collection {
        const node = value.storage() orelse return null;
        if (node.id == self.id) return node;
        if (use_arc and self.refs == 1 and !self.has_weak and self.kind != .proxy) return null;
        if (node.props == null) switch (node.kind) {
            .array => if (node.items.len == 0 and node.data.array_extra == null) return null,
            .object => if (node.items.len == 0) return null,
            .date, .bigint, .symbol, .regexp, .bytes, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .net_blocklist, .net_sockaddr, .async_local, .test_ctx, .headers, .http_server_res, .array_buffer, .typed_array, .data_view, .blob, .string_decoder, .fs_dir, .fs_handle, .mime_params => return null,
            else => {},
        };
        Collection.epoch += 1;
        return if (node.reaches(self)) node else null;
    }
    fn checkCycleNamed(self: *Collection, edge: []const u8, value: V) void {
        if (findCycleNode(self, value)) |node| @call(.never_inline, failCycleImpl, .{ kindLabel(self), edge, self, node, value == .callable });
    }
    fn checkCycleIdx(self: *Collection, idx: usize, value: V) void {
        if (findCycleNode(self, value)) |node| @call(.never_inline, failCycleIdx, .{ self, idx, node, value == .callable });
    }
    fn checkCycle(self: *Collection, value: V) void {
        checkCycleNamed(self, "", value);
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
        const has_acc = (self.kind == .object and (LangOps.lookupAccessor(self, "\x00g:", prop) != null or LangOps.lookupAccessor(self, "\x00s:", prop) != null)) or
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
        const slot = self.lookup(prop) orelse (if (self.kind == .array and self.props != null) self.props.?.lookup(prop) else null) orelse fail("expected existing field");
        return V.step(slot, inc, prefix);
    }
    fn trySetAccessor(base: V, self: *Collection, prop_name: []const u8, value: V) bool {
        if ((self.kind != .object and (self.kind != .array or self.class_id == null)) or (prop_name.len > 0 and prop_name[0] == 0)) return false;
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
        if (self.kind == .object and self.has_proto and self.lookup(prop_name) == null and CallableProps.trySetProtoAccessor(base, self, prop_name, value)) return true;
        return false;
    }
    fn tryDefineSpecial(base: V, key: V, value: V) bool {
        if (base == .callable) {
            CallableProps.setProp(base, key, value);
            return true;
        }
        if (base != .collection) return false;
        const c = base.collection;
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
                defer value.drop();
                if (Objects.arrayIndex(Collection.property(key, &buf))) |idx| {
                    const s = c.data.bytes.?.slice();
                    if (idx < s.len) s[idx] = BufferBuiltin.toByte(value);
                }
                return true;
            },
            .typed_array => if (comptime feat.binary) {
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
                if (NodeHttpServer.resSetProperty(c.data.http_server_res.?, Collection.property(key, &buf), value)) {
                    value.drop();
                } else CallableProps.defineExpando(c, key, value);
                return true;
            },
            .http_incoming => if (comptime feat.http_node) {
                if (NodeHttpServer.incomingSetProperty(c.data.http_incoming.?, Collection.property(key, &buf), value)) {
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
        if (self.kind != .object or self.shape_id == 0 or self.is_frozen) return;
        if (std.mem.eql(u8, prop_name, "constructor") or idx >= std.math.maxInt(u32)) return;
        if (self.class_id) |cid| if (!Class.canCacheSet(cid)) return;
        ic.* = .{ .shape_id = self.shape_id, .slot_idx = @intCast(idx) };
    }
    fn definePropKey(base: V, key: ?V, prop_name: []const u8, value: V, ic: ?*PropIC) void {
        const self = base.collection;
        if (trySetAccessor(base, self, prop_name, value)) return;
        const slot = self.lookup(prop_name);
        if (self.is_frozen) {
            value.drop();
            _ = Flow.throwError("TypeError", "Cannot assign to read only property of object");
            return;
        }
        if (comptime feat.obj_extra) if (self.kind == .object and std.mem.eql(u8, prop_name, "constructor") and Es2025Extra.tryAssignWeakCtor(self, value)) {
            self.shape_id = 0;
            if (slot) |dest| dest.replace(.undef);
            return;
        };
        const stored = CallableProps.detachOwnerClosure(self, value) orelse value;
        checkCycleNamed(self, prop_name, stored);
        if (slot) |dest| {
            dest.replace(stored);
            if (ic) |cache| cacheSetSlot(self, prop_name, self.slotIndex(dest), cache);
            return;
        }
        if (self.kind == .array) return ShapeTable.defineArrayProp(self, prop_name, stored);
        if (!self.is_extensible) {
            stored.drop();
            _ = Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            return;
        }
        self.appendPair(if (key) |kv| Objects.keyString(kv) else str(prop_name), stored);
        if (ic) |cache| cacheSetSlot(self, prop_name, self.items.len - 1, cache);
    }
    fn setStrSlow(base: V, prop_name: []const u8, value: V, ic: ?*PropIC) void {
        if (base != .collection or (base.collection.kind != .object and base.collection.kind != .array)) {
            if (tryDefineSpecial(base, str(prop_name), value)) return;
            fail("expected an array or plain object");
        }
        definePropKey(base, null, prop_name, value, ic);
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
            checkCycleNamed(self, "[symbol]", value);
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
        definePropKey(base, key, Collection.property(key, &buf), value, null);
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
        checkCycleNamed(self, if (is_sym) "[symbol]" else key.str.bytes, value);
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
            .async_frame => if (comptime feat.async_rt) if (c.data.async_frame.?.gen_mode == .sync_gen) return src,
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
            .object => if (comptime feat.symbol) {
                const it_fn: ?V = if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| slot.read() else if (c.class_id != null) Class.lookupSymbol(c, SymbolRuntime.ITERATOR_ID, src) else null;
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
            },
            .proxy => if (comptime feat.proxy) return ProxyHooks.makeForOfProxy(src),
            else => {},
        }
        src.drop();
        fail("expected iterable value");
    }
};
