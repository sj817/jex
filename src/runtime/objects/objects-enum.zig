// Object enumeration and assign helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const IterMode = _zls.IterMode;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const Pack = _zls.Pack;
const ProxyHooks = _zls.ProxyHooks;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ObjectsEnum = struct {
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

    inline fn isPlainKey(kb: []const u8) bool {
        return kb.len > 0 and kb[0] != 0 and (kb[0] < '0' or kb[0] > '9' or arrayIndex(kb) == null);
    }

    inline fn isPureShapeNoIndex(c: *const Collection) bool {
        if (c.shape_id == 0 or c.is_error or c.has_accessor or c.has_proto) return false;
        if (c.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            if (ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]) != c.items.len) {
                return false;
            }
            for (kbuf[0..c.items.len]) |kv| {
                if (!isPlainKey(kv.asStr().bytes)) return false;
            }
            return true;
        }
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) {
            if (!c.items[i].isStr()) return false;
            if (!isPlainKey(c.items[i].asStr().bytes)) return false;
        }
        return true;
    }

    fn freeKeys(keys: []V) void {
        Builtins.release(keys);
        allocator.free(keys);
    }

    fn assignChecked(dst: *Collection, dst_owner: ?*Collection, key: V, val: V) bool {
        if (dst_owner) |o| {
            if (o.id != dst.id) {
                CollectionOps.checkCycleNamed(o, if (key.isStr()) key.asStr().bytes else "[symbol]", val);
            }
        }
        dst.assignProp(key, val);
        return pending == null;
    }

    fn assignTargetProp(target: V, dst: *Collection, dst_owner: ?*Collection, expando_kind: u8, key: V, val: V) bool {
        if (expando_kind != 0 and key.isStr()) {
            const kb = key.asStr().bytes;
            const special = (expando_kind == 1 and (eq(u8, kb, "length") or arrayIndex(kb) != null)) or
                (expando_kind == 2 and eq(u8, kb, "lastIndex"));
            if (special) {
                Collection.setBorrowed(target, key, val);
                return pending == null;
            }
        }
        return assignChecked(dst, dst_owner, key, val);
    }
    // ECMA-262 OrdinaryOwnPropertyKeys (string keys only): array indices ascending, then insertion order.
    fn ownVisibleKeys(c: *const Collection, skip_error_hidden: bool) []V {
        const items = c.items;
        if (items.len == 0) return allocator.alloc(V, 0) catch @panic("out of memory");
        if (!skip_error_hidden and isPureShapeNoIndex(c)) {
            if (c.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                _ = ShapeTable.fillKeys(c.shape_id, kbuf[0..items.len]);
                const out = allocator.alloc(V, items.len) catch @panic("out of memory");
                for (out, 0..) |*slot, k| slot.* = RtHelpers.makeStr(kbuf[k].asStr().bytes);
                return out;
            }
            const out = allocator.alloc(V, items.len >> 1) catch @panic("out of memory");
            for (out, 0..) |*slot, k| slot.* = RtHelpers.makeStr(items[k << 1].asStr().bytes);
            return out;
        }
        var seen: std.ArrayList([]const u8) = .empty;
        defer seen.deinit(allocator);
        var numeric_count: usize = 0;
        var dkbuf: [ShapeTable.max_dense_props]V = undefined;
        if (c.isDense()) {
            const kn = ShapeTable.fillKeys(c.shape_id, dkbuf[0..items.len]);
            for (dkbuf[0..kn]) |kv| {
                const kname = LangOps.ownKeyName(kv.asStr().bytes) orelse continue;
                if (skip_error_hidden and LangOps.isErrorHiddenKey(c, kname)) continue;
                seen.append(allocator, kname) catch @panic("out of memory");
                if (arrayIndex(kname) != null) numeric_count += 1;
            }
        }
        var i: usize = if (c.isDense()) items.len else 0;
        while (i < items.len) : (i += 2) {
            if (!items[i].isStr()) continue;
            const kname = LangOps.ownKeyName(items[i].asStr().bytes) orelse continue;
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
            if (!items[i].isStr()) continue;
            if (items[i].asStr().bytes.len > 0 and items[i].asStr().bytes[0] == 0) continue;
            str_count += 1;
            if (arrayIndex(items[i].asStr().bytes) != null) numeric_count += 1;
        }
        const order = allocator.alloc(usize, str_count) catch @panic("out of memory");
        const indices: []IndexPair = if (numeric_count > 0) allocator.alloc(IndexPair, numeric_count) catch @panic("out of memory") else &.{};
        defer if (numeric_count > 0) allocator.free(indices);
        var ni: usize = 0;
        var si: usize = numeric_count;
        i = 0;
        while (i < items.len) : (i += 2) {
            if (!items[i].isStr()) continue;
            if (items[i].asStr().bytes.len > 0 and items[i].asStr().bytes[0] == 0) continue;
            if (numeric_count > 0) {
                if (arrayIndex(items[i].asStr().bytes)) |idx| {
                    indices[ni] = .{ .index = idx, .pos = i };
                    ni += 1;
                    continue;
                }
            }
            order[si] = i;
            si += 1;
        }
        if (numeric_count > 0) {
            std.mem.sort(IndexPair, indices, {}, lessIndex);
            for (indices, 0..) |pair, k| order[k] = pair.pos;
        }
        return order;
    }

    fn indexKey(i: usize) V {
        var buf: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d}", .{i}) catch unreachable;
        return String.adopt(allocator.dupe(u8, text) catch @panic("out of memory"));
    }

    fn keyString(v: V) V {
        if (v.isStr()) return v.read();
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

    fn enumKeys(comptime mode: IterMode, owner: V, c: *const Collection, skip_proto: bool, skip_err: bool, out_items: *std.ArrayList(V)) bool {
        const keys = ownVisibleKeys(c, skip_err);
        defer freeKeys(keys);
        for (keys) |kv| {
            if (skip_proto and eq(u8, kv.asStr().bytes, "prototype")) continue;
            if (comptime mode == .keys) {
                out_items.append(allocator, kv.read()) catch @panic("out of memory");
            } else {
                const val = LangOps.readOwnProp(owner, kv.asStr().bytes) orelse V.undef;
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
        if (obj.isNil() or obj.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        if (obj.isStr()) {
            const s = Builtins.units(obj.asStr().bytes);
            defer allocator.free(s);
            for (0..s.len) |i| pushEnum(mode, &out_items, if (mode == .values) .undef else indexKey(i), if (mode == .keys) .undef else Builtins.fromUnits(s[i..][0..1]));
            return Collection.make(true, out_items.items);
        }
        if (obj.isCall()) {
            const p = CallableProps.getProps(obj.asCall()) orelse return Collection.make(true, &.{});
            return if (enumKeys(mode, V.makeCol(p), p, true, false, &out_items)) Collection.make(true, out_items.items) else .undef;
        }
        if (!obj.isCol()) return Collection.make(true, &.{});
        const c = obj.asCol();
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
                    const count = if (c.isDense()) c.items.len else c.items.len >> 1;
                    if (count == 0) return Collection.make(true, &.{});
                    const arr = Collection.make(true, &.{});
                    arr.asCol().allocItems(count);
                    if (c.isDense()) {
                        var kbuf: [ShapeTable.max_dense_props]V = undefined;
                        if (mode != .values) {
                            _ = ShapeTable.fillKeys(c.shape_id, kbuf[0..count]);
                        }

                        for (arr.asCol().items, 0..) |*slot, k| slot.* = switch (mode) {
                            .keys => kbuf[k].read(),
                            .values => c.items[k].read(),
                            .entries => Collection.make(true, &.{ kbuf[k].read(), c.items[k].read() }),
                        };
                    } else for (arr.asCol().items, 0..) |*slot, k| {
                        const i = k << 1;
                        slot.* = switch (mode) {
                            .keys => c.items[i].read(),
                            .values => c.items[i + 1].read(),
                            .entries => Collection.make(true, &.{ c.items[i].read(), c.items[i + 1].read() }),
                        };
                    }

                    return arr;
                }

                if (!enumKeys(mode, obj, c, false, c.is_error, &out_items)) return .undef;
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
            .proxy => {
                if (comptime feat.proxy) {
                    if (!ProxyHooks.proxyEnum(mode, obj, &out_items)) {
                        return .undef;
                    }
                }
            },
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
            if (!pair.isCol() or (pair.asCol().kind != .array and pair.asCol().kind != .object and !((comptime feat.proxy) and pair.asCol().kind == .proxy))) {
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
        if (target.isNil() or target.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const is_col_expando = target.isCol() and target.asCol().kind != .object and (!(comptime feat.proxy) or target.asCol().kind != .proxy);
        const expando_kind: u8 = if (!is_col_expando) 0 else if (target.asCol().kind == .array) 1 else if ((comptime feat.regex) and target.asCol().kind == .regexp) 2 else 3;
        const dst: *Collection = if (target.isCall())
            CallableProps.ensureProps(target.asCall())
        else if (target.isCol())
            (if (is_col_expando) CallableProps.ensureExpando(target.asCol()) else target.asCol())
        else
            fail("Object.assign target must be a plain object or instance");
        const dst_owner: ?*Collection = if (target.isCall()) target.asCall().env else target.asCol();
        for (args[1..]) |src| {
            if (src.isNil() or src.isUndef()) continue;
            if (src.isCall()) {
                const sc = CallableProps.getProps(src.asCall()) orelse continue;
                if (sc.id == dst.id) continue;
                const keys = ownVisibleKeys(sc, false);
                defer freeKeys(keys);
                for (keys) |kv| {
                    if (eq(u8, kv.asStr().bytes, "prototype")) continue;
                    const val = LangOps.readOwnProp(V.makeCol(sc), kv.asStr().bytes) orelse V.undef;
                    if (pending != null) {
                        val.drop();
                        return .undef;
                    }

                    if (!assignTargetProp(target, dst, dst_owner, expando_kind, kv.read(), val)) return .undef;
                }
                continue;
            }

            if (src.isStr()) {
                const s = Builtins.units(src.asStr().bytes);
                defer allocator.free(s);
                for (0..s.len) |i| {
                    if (!assignTargetProp(target, dst, dst_owner, expando_kind, indexKey(i), Builtins.fromUnits(s[i..][0..1]))) return .undef;
                }
                continue;
            }

            if (!src.isCol()) continue;
            const sc = src.asCol();
            switch (sc.kind) {
                .array => {
                    for (sc.items, 0..) |item, i| {
                        if (!assignTargetProp(target, dst, dst_owner, expando_kind, indexKey(i), item.read())) return .undef;
                    }

                    if (sc.arrayExtras()) |ex| {
                        if (ex.match_index) |idx| {
                            if (!assignTargetProp(target, dst, dst_owner, expando_kind, str("index"), num(@floatFromInt(idx)))) return .undef;
                            if (!assignTargetProp(target, dst, dst_owner, expando_kind, str("input"), if (ex.match_input) |iv| iv.read() else .undef)) return .undef;
                            if (!assignTargetProp(target, dst, dst_owner, expando_kind, str("groups"), if (ex.match_groups) |gv| gv.read() else .undef)) return .undef;
                        }
                    }
                },
                .object => {
                    if (sc.id == dst.id) continue;
                    if (dst.kind == .object and !dst.has_accessor and !dst.has_proto and isPureShapeNoIndex(sc)) {
                        if (sc.isDense()) {
                            var kbuf: [ShapeTable.max_dense_props]V = undefined;
                            _ = ShapeTable.fillKeys(sc.shape_id, kbuf[0..sc.items.len]);
                            for (sc.items, 0..) |val, k| if (!assignTargetProp(target, dst, dst_owner, expando_kind, kbuf[k].read(), val.read())) return .undef;
                        } else {
                            var i: usize = 0;
                            while (i < sc.items.len) : (i += 2) if (!assignTargetProp(target, dst, dst_owner, expando_kind, sc.items[i].read(), sc.items[i + 1].read())) return .undef;
                        }
                        continue;
                    }

                    const keys = ownVisibleKeys(sc, sc.is_error);
                    defer freeKeys(keys);
                    for (keys) |kv| {
                        const val = LangOps.readOwnProp(src, kv.asStr().bytes) orelse V.undef;
                        if (pending != null) {
                            val.drop();
                            return .undef;
                        }

                        if (!assignTargetProp(target, dst, dst_owner, expando_kind, kv.read(), val)) return .undef;
                    }

                    if (comptime feat.symbol) {
                        const sym_c: ?*Collection = if (sc.isDense()) sc.props else if (sc.items.len == 0 and sc.props != null) sc.props else sc;
                        if (sym_c) |smc| {
                            var si: usize = 0;
                            while (si < smc.items.len) : (si += 2) if (smc.items[si].isCol() and smc.items[si].asCol().kind == .symbol) {
                                if (!assignTargetProp(target, dst, dst_owner, expando_kind, smc.items[si].read(), smc.items[si + 1].read())) return .undef;
                            };
                        }
                    }
                },
                .bytes => if (comptime feat.binary) {
                    for (sc.data.bytes.?.slice(), 0..) |b, i| {
                        if (!assignTargetProp(target, dst, dst_owner, expando_kind, indexKey(i), num(@floatFromInt(b)))) return .undef;
                    }
                },
                .typed_array => if (comptime feat.binary) {
                    const ta = sc.data.typed_array.?;
                    for (0..ta.len) |i| {
                        const elem = if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, i) else num(ta.getElem(i));
                        if (!assignTargetProp(target, dst, dst_owner, expando_kind, indexKey(i), elem)) return .undef;
                    }
                },
                .proxy => {
                    if (comptime feat.proxy) {
                        if (!ProxyHooks.assignFromProxy(dst, src)) {
                            return .undef;
                        }
                    }
                },
                .map, .set, .weak_map, .weak_set, .bigint, .symbol, .iterator, .date, .regexp, .promise, .async_frame, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params, .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => {},
            }
        }

        return target.read();
    }
};
