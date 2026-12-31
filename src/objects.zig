// Native Object.* and Array.from / Array.of built-ins plus ECMA-262 own key order.
const Objects = struct {
    const eq = std.mem.eql;
    const IndexPair = struct { index: u32, pos: usize };

    fn arrayIndex(key: []const u8) ?u32 {
        if (key.len == 0 or key.len > 10) return null;
        if (key.len > 1 and key[0] == '0') return null;
        for (key) |c| if (c < '0' or c > '9') return null;
        const n = std.fmt.parseInt(u64, key, 10) catch return null;
        return if (n < 0xFFFFFFFF) @intCast(n) else null;
    }
    fn lessIndex(_: void, a: IndexPair, b: IndexPair) bool {
        return a.index < b.index;
    }
    inline fn isPureShapeNoIndex(c: *const Collection) bool {
        if (c.shape_id == 0 or c.is_error or c.has_accessor or c.has_proto) return false;
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) {
            if (c.items[i] != .str) return false;
            const kb = c.items[i].str.bytes;
            if (kb.len == 0 or kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and arrayIndex(kb) != null)) return false;
        }
        return true;
    }
    fn freeKeys(keys: []V) void {
        Builtins.release(keys);
        allocator.free(keys);
    }
    fn assignChecked(dst: *Collection, dst_owner: ?*Collection, key: V, val: V) bool {
        if (dst_owner) |o| if (val.storage()) |n| {
            Collection.epoch += 1;
            if (n.reaches(o)) fail("cyclic reference");
        };
        dst.assignProp(key, val);
        return pending == null;
    }
    // ECMA-262 OrdinaryOwnPropertyKeys (string keys only): array indices ascending, then insertion order.
    fn ownVisibleKeys(c: *const Collection, skip_error_hidden: bool) []V {
        const items = c.items;
        if (items.len == 0) return allocator.alloc(V, 0) catch @panic("out of memory");
        if (!skip_error_hidden and isPureShapeNoIndex(c)) {
            const out = allocator.alloc(V, items.len >> 1) catch @panic("out of memory");
            for (out, 0..) |*slot, k| slot.* = RtHelpers.makeStr(items[k << 1].str.bytes);
            return out;
        }
        var seen: std.ArrayList([]const u8) = .empty;
        defer seen.deinit(allocator);
        var numeric_count: usize = 0;
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            if (items[i] != .str) continue;
            const kname = LangOps.ownKeyName(items[i].str.bytes) orelse continue;
            if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kname)) continue;
            var dup = false;
            for (seen.items) |prev| if (eq(u8, prev, kname)) {
                dup = true;
                break;
            };
            if (dup) continue;
            seen.append(allocator, kname) catch @panic("out of memory");
            if (arrayIndex(kname) != null) numeric_count += 1;
        }
        const out = allocator.alloc(V, seen.items.len) catch @panic("out of memory");
        if (numeric_count == 0) {
            for (seen.items, 0..) |kname, k| out[k] = RtHelpers.makeStr(kname);
            return out;
        }
        const indices = allocator.alloc(IndexPair, numeric_count) catch @panic("out of memory");
        defer allocator.free(indices);
        var ni: usize = 0;
        var si: usize = numeric_count;
        for (seen.items, 0..) |kname, idx_pos| {
            if (arrayIndex(kname)) |idx| {
                indices[ni] = .{ .index = idx, .pos = idx_pos };
                ni += 1;
            } else {
                out[si] = RtHelpers.makeStr(kname);
                si += 1;
            }
        }
        std.mem.sort(IndexPair, indices, {}, lessIndex);
        for (indices, 0..) |pair, k| out[k] = RtHelpers.makeStr(seen.items[pair.pos]);
        return out;
    }
    fn ownIndices(items: []const V) []usize {
        var str_count: usize = 0;
        var numeric_count: usize = 0;
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            if (items[i] != .str) continue;
            if (items[i].str.bytes.len > 0 and items[i].str.bytes[0] == 0) continue;
            str_count += 1;
            if (arrayIndex(items[i].str.bytes) != null) numeric_count += 1;
        }
        const order = allocator.alloc(usize, str_count) catch @panic("out of memory");
        if (numeric_count == 0) {
            var k: usize = 0;
            i = 0;
            while (i < items.len) : (i += 2) {
                if (items[i] != .str) continue;
                if (items[i].str.bytes.len > 0 and items[i].str.bytes[0] == 0) continue;
                order[k] = i;
                k += 1;
            }
            return order;
        }
        const indices = allocator.alloc(IndexPair, numeric_count) catch @panic("out of memory");
        defer allocator.free(indices);
        var ni: usize = 0;
        var si: usize = numeric_count;
        i = 0;
        while (i < items.len) : (i += 2) {
            if (items[i] != .str) continue;
            if (items[i].str.bytes.len > 0 and items[i].str.bytes[0] == 0) continue;
            if (arrayIndex(items[i].str.bytes)) |idx| {
                indices[ni] = .{ .index = idx, .pos = i };
                ni += 1;
            } else {
                order[si] = i;
                si += 1;
            }
        }
        std.mem.sort(IndexPair, indices, {}, lessIndex);
        for (indices, 0..) |pair, k| order[k] = pair.pos;
        return order;
    }
    fn indexKey(i: usize) V {
        var buf: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable;
        return String.adopt(allocator.dupe(u8, text) catch @panic("out of memory"));
    }
    fn keyString(v: V) V {
        if (v == .str) return v.read();
        var buf: [64]u8 = undefined;
        const text = Collection.property(v, &buf);
        return String.adopt(allocator.dupe(u8, text) catch @panic("out of memory"));
    }
    inline fn pushEnum(comptime mode: IterMode, out: *std.ArrayList(V), key: V, val: V) void {
        const item: V = switch (mode) {
            .keys => key,
            .values => val,
            .entries => Collection.make(true, &.{ key, val }),
        };
        out.append(allocator, item) catch @panic("out of memory");
    }
    fn enumCallable(comptime mode: IterMode, c: Callable, out_items: *std.ArrayList(V)) bool {
        const p = CallableProps.getProps(c) orelse return true;
        const keys = ownVisibleKeys(p, false);
        defer freeKeys(keys);
        for (keys) |kv| {
            if (eq(u8, kv.str.bytes, "prototype")) continue;
            if (comptime mode == .keys) {
                out_items.append(allocator, kv.read()) catch @panic("out of memory");
            } else {
                const val = LangOps.readOwnProp(.{ .collection = p }, kv.str.bytes) orelse .undef;
                if (pending != null) {
                    val.drop();
                    Builtins.release(out_items.items);
                    return false;
                }
                const item: V = if (comptime mode == .values) val else Collection.make(true, &.{ kv.read(), val });
                out_items.append(allocator, item) catch @panic("out of memory");
            }
        }
        return true;
    }
    fn objectEnum(comptime mode: IterMode, args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        if (obj == .str) {
            const s = Builtins.units(obj.str.bytes);
            defer allocator.free(s);
            for (0..s.len) |i| pushEnum(mode, &out_items, if (mode == .values) .undef else indexKey(i), if (mode == .keys) .undef else Builtins.fromUnits(s[i..][0..1]));
            return Collection.make(true, out_items.items);
        }
        if (obj == .callable) {
            return if (enumCallable(mode, obj.callable, &out_items)) Collection.make(true, out_items.items) else .undef;
        }
        if (obj != .collection) return Collection.make(true, &.{});
        const c = obj.collection;
        switch (c.kind) {
            .array => {
                for (c.items, 0..) |val, i| pushEnum(mode, &out_items, if (mode == .values) .undef else indexKey(i), if (mode == .keys) .undef else val.read());
                if (c.arrayExtras()) |ex| {
                    if (ex.match_index) |idx| {
                        const inp: V = if (ex.match_input) |iv| iv.read() else .undef;
                        defer inp.drop();
                        const grp: V = if (ex.match_groups) |gv| gv.read() else .undef;
                        defer grp.drop();
                        const extras = [_]struct { k: []const u8, v: V }{
                            .{ .k = "index", .v = num(@floatFromInt(idx)) },
                            .{ .k = "input", .v = inp },
                            .{ .k = "groups", .v = grp },
                        };
                        for (extras) |ex_item| pushEnum(mode, &out_items, str(ex_item.k), if (mode == .keys) .undef else ex_item.v.read());
                    }
                }
            },
            .object => {
                if (isPureShapeNoIndex(c)) {
                    const count = c.items.len >> 1;
                    if (count == 0) return Collection.make(true, &.{});
                    const arr = Collection.make(true, &.{});
                    arr.collection.allocItems(count);
                    for (arr.collection.items, 0..) |*slot, k| {
                        const i = k << 1;
                        slot.* = switch (mode) {
                            .keys => c.items[i].read(),
                            .values => c.items[i + 1].read(),
                            .entries => Collection.make(true, &.{ c.items[i].read(), c.items[i + 1].read() }),
                        };
                    }
                    return arr;
                }
                const keys = ownVisibleKeys(c, c.is_error);
                defer freeKeys(keys);
                for (keys) |kv| {
                    if (comptime mode == .keys) {
                        out_items.append(allocator, kv.read()) catch @panic("out of memory");
                    } else {
                        const val = LangOps.readOwnProp(obj, kv.str.bytes) orelse .undef;
                        if (pending != null) {
                            val.drop();
                            Builtins.release(out_items.items);
                            return .undef;
                        }
                        const item: V = if (comptime mode == .values) val else Collection.make(true, &.{ kv.read(), val });
                        out_items.append(allocator, item) catch @panic("out of memory");
                    }
                }
            },
            .bytes => if (comptime feat.binary) {
                for (c.data.bytes.?.slice(), 0..) |b, i| pushEnum(mode, &out_items, if (mode == .values) .undef else indexKey(i), if (mode == .keys) .undef else num(@floatFromInt(b)));
            },
            .typed_array => if (comptime feat.binary) {
                const ta = c.data.typed_array.?;
                for (0..ta.len) |i| {
                    const v = if (mode == .keys) V.undef else if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, i) else num(ta.getElem(i));
                    pushEnum(mode, &out_items, if (mode == .values) .undef else indexKey(i), v);
                }
            },
            .proxy => if (comptime feat.proxy) if (!ProxyHooks.proxyEnum(mode, obj, &out_items)) return .undef,
            .map, .set, .weak_map, .weak_set, .bigint, .symbol, .iterator, .date, .regexp, .promise, .async_frame, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params, .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => {},
        }
        return Collection.make(true, out_items.items);
    }
    fn objectFromEntries(args: []const V) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (!Iterator.canIterate(src)) {
            if (pending != null) return .undef;
            return Flow.throwError("TypeError", "Object.fromEntries input is not iterable");
        }
        var pack: Pack = .{};
        defer pack.free();
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |pair| {
            defer pair.drop();
            if (pair != .collection or (pair.collection.kind != .array and pair.collection.kind != .object and !((comptime feat.proxy) and pair.collection.kind == .proxy))) {
                Builtins.release(pack.values.items);
                return Flow.throwError("TypeError", "Iterator value is not an entry object");
            }
            const raw_key = Collection.getBorrowed(pair, num(0));
            defer raw_key.drop();
            if (pending != null) {
                Builtins.release(pack.values.items);
                return .undef;
            }
            const val = Collection.getBorrowed(pair, num(1));
            if (pending != null) {
                val.drop();
                Builtins.release(pack.values.items);
                return .undef;
            }
            pack.field(keyString(raw_key), val);
        }
        if (pending != null) {
            Builtins.release(pack.values.items);
            return .undef;
        }
        return Collection.make(false, pack.values.items);
    }
    fn objectAssign(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target == .nil or target == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const dst: *Collection = if (target == .callable)
            CallableProps.ensureProps(target.callable)
        else if (target == .collection and (target.collection.kind == .object or ((comptime feat.proxy) and target.collection.kind == .proxy)))
            target.collection
        else
            fail("Object.assign target must be a plain object or instance");
        const dst_owner: ?*Collection = if (target == .callable) target.callable.env else target.collection;
        for (args[1..]) |src| {
            if (src == .nil or src == .undef) continue;
            if (src == .callable) {
                const sc = CallableProps.getProps(src.callable) orelse continue;
                if (sc.id == dst.id) continue;
                const keys = ownVisibleKeys(sc, false);
                defer freeKeys(keys);
                for (keys) |kv| {
                    if (eq(u8, kv.str.bytes, "prototype")) continue;
                    const val = LangOps.readOwnProp(.{ .collection = sc }, kv.str.bytes) orelse .undef;
                    if (pending != null) {
                        val.drop();
                        return .undef;
                    }
                    if (!assignChecked(dst, dst_owner, kv.read(), val)) return .undef;
                }
                continue;
            }
            if (src == .str) {
                const s = Builtins.units(src.str.bytes);
                defer allocator.free(s);
                for (0..s.len) |i| {
                    dst.assignProp(indexKey(i), Builtins.fromUnits(s[i..][0..1]));
                    if (pending != null) return .undef;
                }
                continue;
            }
            if (src != .collection) continue;
            const sc = src.collection;
            switch (sc.kind) {
                .array => {
                    for (sc.items, 0..) |item, i| {
                        dst.assignProp(indexKey(i), item.read());
                        if (pending != null) return .undef;
                    }
                    if (sc.arrayExtras()) |ex| if (ex.match_index) |idx| {
                        dst.assignProp(str("index"), num(@floatFromInt(idx)));
                        if (pending != null) return .undef;
                        dst.assignProp(str("input"), if (ex.match_input) |iv| iv.read() else .undef);
                        if (pending != null) return .undef;
                        dst.assignProp(str("groups"), if (ex.match_groups) |gv| gv.read() else .undef);
                        if (pending != null) return .undef;
                    };
                },
                .object => {
                    if (sc.id == dst.id) continue;
                    if (dst.kind == .object and !dst.has_accessor and !dst.has_proto and isPureShapeNoIndex(sc)) {
                        var i: usize = 0;
                        while (i < sc.items.len) : (i += 2) if (!assignChecked(dst, dst_owner, sc.items[i].read(), sc.items[i + 1].read())) return .undef;
                        continue;
                    }
                    const keys = ownVisibleKeys(sc, sc.is_error);
                    defer freeKeys(keys);
                    for (keys) |kv| {
                        const val = LangOps.readOwnProp(src, kv.str.bytes) orelse .undef;
                        if (pending != null) {
                            val.drop();
                            return .undef;
                        }
                        if (!assignChecked(dst, dst_owner, kv.read(), val)) return .undef;
                    }
                    if (comptime feat.symbol) {
                        var si: usize = 0;
                        while (si < sc.items.len) : (si += 2) {
                            if (sc.items[si] == .collection and sc.items[si].collection.kind == .symbol) {
                                dst.assignProp(sc.items[si].read(), sc.items[si + 1].read());
                                if (pending != null) return .undef;
                            }
                        }
                    }
                },
                .bytes => if (comptime feat.binary) {
                    for (sc.data.bytes.?.slice(), 0..) |b, i| {
                        dst.assignProp(indexKey(i), num(@floatFromInt(b)));
                        if (pending != null) return .undef;
                    }
                },
                .typed_array => if (comptime feat.binary) {
                    const ta = sc.data.typed_array.?;
                    for (0..ta.len) |i| {
                        const elem = if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, i) else num(ta.getElem(i));
                        dst.assignProp(indexKey(i), elem);
                        if (pending != null) return .undef;
                    }
                },
                .proxy => if (comptime feat.proxy) if (!ProxyHooks.assignFromProxy(dst, src)) return .undef,
                .map, .set, .weak_map, .weak_set, .bigint, .symbol, .iterator, .date, .regexp, .promise, .async_frame, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params, .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => {},
            }
        }
        return target.read();
    }
    fn objectHasOwn(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const key_v = Builtins.arg(args, 1);
        if (comptime feat.proxy) if (ProxyOps.isProxy(obj)) {
            const p = obj.collection.data.proxy.?;
            if (!p.checkRevoked()) return .undef;
            return objectHasOwn(&.{ p.target.read(), key_v.read() });
        };
        if (comptime feat.symbol) if (key_v == .collection and key_v.collection.kind == .symbol) {
            if (obj == .callable) {
                const p = CallableProps.getProps(obj.callable) orelse return boolean(false);
                return boolean(p.lookupSymbol(key_v.collection.data.symbol.?.id) != null);
            }
            return boolean(obj == .collection and obj.collection.kind == .object and obj.collection.lookupSymbol(key_v.collection.data.symbol.?.id) != null);
        };
        var buf: [64]u8 = undefined;
        const key = Collection.property(key_v, &buf);
        if (obj == .callable) {
            if (eq(u8, key, "length") or eq(u8, key, "name")) return boolean(true);
            const p = CallableProps.getProps(obj.callable) orelse return boolean(false);
            return boolean(LangOps.hasOwnPublic(p, key));
        }
        if (obj == .str) {
            if (eq(u8, key, "length")) return boolean(true);
            if (arrayIndex(key)) |idx| {
                const len = std.unicode.calcUtf16LeLen(obj.str.bytes) catch fail("invalid UTF-8");
                return boolean(idx < len);
            }
            return boolean(false);
        }
        if (obj != .collection) return boolean(false);
        return switch (obj.collection.kind) {
            .array => boolean(eq(u8, key, "length") or obj.collection.lookup(key) != null or ((if (obj.collection.arrayExtras()) |ex| ex.match_index != null else false) and (eq(u8, key, "index") or eq(u8, key, "input") or eq(u8, key, "groups")))),
            .object => boolean(LangOps.hasOwnPublic(obj.collection, key)),
            .regexp => boolean(eq(u8, key, "lastIndex")),
            .bytes => if (comptime feat.binary) boolean(if (arrayIndex(key)) |idx| idx < obj.collection.data.bytes.?.len else false) else boolean(false),
            .typed_array => if (comptime feat.binary) boolean(if (arrayIndex(key)) |idx| idx < obj.collection.data.typed_array.?.len else false) else boolean(false),
            .map, .set, .weak_map, .weak_set, .bigint, .symbol, .iterator, .date, .promise, .async_frame, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params, .proxy, .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => boolean(false),
        };
    }
    fn objectIs(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0).sameValue(Builtins.arg(args, 1)));
    }
    fn arrayOf(args: []const V) V {
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer pack.free();
        for (args) |item| pack.add(item.read());
        return Collection.make(true, pack.values.items);
    }
    fn appendMapped(out_items: *std.ArrayList(V), item: V, idx: usize, map_fn: ?Callable) bool {
        if (map_fn) |cb| {
            defer item.drop();
            const mapped = cb.callback(&.{ item, Builtins.size(idx) });
            if (pending != null) {
                mapped.drop();
                Builtins.release(out_items.items);
                return false;
            }
            out_items.append(allocator, mapped) catch @panic("out of memory");
        } else {
            out_items.append(allocator, item) catch @panic("out of memory");
        }
        return true;
    }
    fn arrayFrom(args: []const V) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src == .nil or src == .undef)
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const map_arg = Builtins.arg(args, 1);
        const map_fn: ?Callable = if (map_arg == .undef) null else if (map_arg == .callable)
            map_arg.callable
        else
            return Flow.throwError("TypeError", "Array.from mapFn must be a function");
        if (args.len > 2 and args[2] != .undef) fail("Array.from thisArg is not supported");
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        if (Iterator.canIterate(src)) {
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();
            var idx: usize = 0;
            while (iter.next()) |item| : (idx += 1) {
                if (!appendMapped(&out_items, item, idx, map_fn)) return .undef;
            }
            if (pending != null) {
                Builtins.release(out_items.items);
                return .undef;
            }
        } else if (pending != null) {
            return .undef;
        } else if (src == .collection and (src.collection.kind == .object or ((comptime feat.proxy) and src.collection.kind == .proxy))) {
            const len_v = Collection.getBorrowed(src, str("length"));
            defer len_v.drop();
            if (pending != null) return .undef;
            const raw = if (len_v == .undef) 0.0 else Builtins.integer(len_v);
            const len: usize = if (raw <= 0 or !std.math.isFinite(raw)) 0 else @intFromFloat(@min(raw, 4294967295.0));
            for (0..len) |i| {
                const item = Collection.getBorrowed(src, Builtins.size(i));
                if (pending != null) {
                    item.drop();
                    Builtins.release(out_items.items);
                    return .undef;
                }
                if (!appendMapped(&out_items, item, i, map_fn)) return .undef;
            }
        }
        return Collection.make(true, out_items.items);
    }
    var proto_sentinels: [12]?*Collection = .{null} ** 12;
    fn protoSentinel(comptime idx: usize, args: []const V) V {
        defer Builtins.release(args);
        if (proto_sentinels[idx] == null) {
            const v = Collection.make(false, &.{});
            if (comptime feat.obj_extra) Es2025Extra.populateProto(idx, v.collection);
            proto_sentinels[idx] = v.collection;
        }
        return (V{ .collection = proto_sentinels[idx].? }).read();
    }
    fn protoBuiltin(comptime name: []const u8, args: []const V) ?V {
        const names = .{
            "proto_object",   "proto_array",     "proto_string",  "proto_number",
            "proto_function", "global_this_obj", "proto_regexp",  "proto_date",
            "proto_map",      "proto_set",       "proto_weakmap", "proto_weakset",
        };
        inline for (names, 0..) |pn, idx| {
            if (comptime std.mem.eql(u8, name, pn)) return protoSentinel(idx, args);
        }
        if (comptime feat.obj_extra and std.mem.eql(u8, name, "proto_bind_ctor")) return Es2025Extra.bindCtorProto(args);
        return null;
    }
    fn cleanup() void {
        if (comptime feat.obj_extra) Es2025Extra.cleanupWeakCtors();
        for (&proto_sentinels) |*slot| {
            if (slot.*) |c| {
                slot.* = null;
                c.drop();
            }
        }
    }
    fn templateObj(args: []const V) V {
        const cooked = Builtins.arg(args, 0);
        const raw = Builtins.arg(args, 1);
        if (args.len > 2) Builtins.release(args[2..]);
        raw.collection.is_frozen = true;
        raw.collection.is_sealed = true;
        raw.collection.is_extensible = false;
        cooked.collection.ensureArrayExtras().template_raw = raw;
        cooked.collection.is_frozen = true;
        cooked.collection.is_sealed = true;
        cooked.collection.is_extensible = false;
        return cooked;
    }
    fn arrayNew(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return Collection.make(true, &.{});
        if (args.len == 1 and args[0] == .num) {
            const n = args[0].num;
            if (!std.math.isFinite(n) or n < 0 or n > 4294967295.0 or @trunc(n) != n)
                return Flow.throwError("RangeError", "Invalid array length");
            const len: usize = @intFromFloat(n);
            const arr = Collection.make(true, &.{});
            if (len > 0) {
                arr.collection.allocItems(len);
                @memset(arr.collection.items, .undef);
            }
            return arr;
        }
        var pack: Pack = .{};
        defer pack.free();
        for (args) |item| pack.add(item.read());
        return Collection.make(true, pack.values.items);
    }
};
