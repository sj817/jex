// Stack iterators and spread/destructuring builders shared across runtime modules.
// The iterator owns or borrows its source. Re-read arrays and tables on each
// step because a loop body may mutate them. Strings advance by code point.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const ArrayExtra = _zls.ArrayExtra;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const GeneratorOps = _zls.GeneratorOps;
const LangOps = _zls.LangOps;
const MimeParamsObj = _zls.MimeParamsObj;
const Objects = _zls.Objects;
const ProxyHooks = _zls.ProxyHooks;
const ProxyOps = _zls.ProxyOps;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Iterator = struct {
    source: V,
    index: usize = 0,
    registered: bool = false,
    owned: bool = true,
    custom_next: ?Callable = null,

    fn canIterate(v: V) bool {
        if (v == .str) return true;
        if (v != .collection) return false;
        if (comptime feat.symbol) if (v.collection.kind == .object) {
            if (v.collection.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| return slot.* == .callable;
            return false;
        };
        return switch (v.collection.kind) {
            .array, .map, .set, .iterator, .bytes, .typed_array, .search_params, .headers, .form_data, .mime_params => true,
            .async_frame => if (comptime feat.async_rt) v.collection.data.async_frame.?.gen_mode == .sync_gen else false,
            .proxy => if (comptime feat.proxy) ProxyHooks.canIterateProxy(v) else false,
            .object, .weak_map, .weak_set, .bigint, .symbol, .date, .regexp, .promise, .url, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream => false,
        };
    }
    fn wrapIterObj(iter_obj: V) Iterator {
        if (iter_obj == .collection and (iter_obj.collection.kind == .iterator or ((comptime feat.async_rt) and iter_obj.collection.kind == .async_frame and iter_obj.collection.data.async_frame.?.gen_mode == .sync_gen)))
            return .{ .source = iter_obj, .owned = true };
        if (iter_obj == .collection and iter_obj.collection.kind == .object) {
            if (iter_obj.collection.lookup("next")) |nslot| if (nslot.* == .callable)
                return .{ .source = iter_obj, .owned = true, .custom_next = nslot.callable };
        }
        iter_obj.drop();
        _ = Flow.throwError("TypeError", "Symbol.iterator did not return an iterator");
        return .{ .source = .undef, .owned = false };
    }
    fn init(source: V) Iterator {
        return initMode(source, true);
    }
    fn initBorrowed(source: V) Iterator {
        return initMode(source, false);
    }
    fn initMode(source: V, owned: bool) Iterator {
        if (comptime feat.proxy) if (ProxyOps.isProxy(source)) return ProxyHooks.initProxy(source, owned);
        if (comptime feat.http_web) {
            if (source == .collection and source.collection.kind == .headers) {
                const arr = source.collection.data.headers.?.makePairsArray(.entries);
                if (owned) source.drop();
                return .{ .source = arr, .owned = true };
            }
            if (source == .collection and source.collection.kind == .form_data) {
                const arr = source.collection.data.form_data.?.makePairsArray(.entries);
                if (owned) source.drop();
                return .{ .source = arr, .owned = true };
            }
        }
        if (comptime feat.util_web) {
            if (source == .collection and source.collection.kind == .mime_params) {
                const it_col = MimeParamsObj.method("entries", source, &.{});
                if (owned) source.drop();
                return .{ .source = it_col, .owned = true };
            }
        }
        if (comptime feat.symbol) {
            if (source == .collection and source.collection.kind == .object) {
                if (source.collection.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| {
                    if (slot.* == .callable) {
                        const iter_obj = slot.callable.callWithReceiver(source, &.{});
                        if (owned) source.drop();
                        if (pending != null) {
                            iter_obj.drop();
                            return .{ .source = .undef, .owned = false };
                        }
                        return wrapIterObj(iter_obj);
                    }
                }
            }
        }
        var it = Iterator{ .source = source, .owned = owned };
        if (source == .collection and (source.collection.kind == .map or source.collection.kind == .set)) {
            source.collection.data.table.?.iterators += 1;
            it.registered = true;
        }
        return it;
    }
    fn deinit(self: *Iterator) void {
        if (self.registered) {
            self.source.collection.data.table.?.iterators -= 1;
            self.registered = false;
        }
        if (self.owned) self.source.drop();
    }
    fn next(self: *Iterator) ?V {
        if (pending != null) return null;
        if (self.custom_next) |nf| {
            const step_v = nf.callWithReceiver(self.source, &.{});
            if (pending != null) {
                step_v.drop();
                return null;
            }
            defer step_v.drop();
            if (comptime feat.proxy) if (ProxyOps.isProxy(step_v)) return ProxyHooks.nextStepProxy(step_v);
            if (step_v != .collection or step_v.collection.kind != .object) {
                _ = Flow.throwError("TypeError", "Iterator result is not an object");
                return null;
            }
            if (step_v.collection.lookup("done")) |d| if (d.truthy()) return null;
            return if (step_v.collection.lookup("value")) |val| val.read() else .undef;
        }
        const v = self.source;
        if (v == .undef) return null;
        if (v == .str) {
            const bytes = v.str.bytes;
            if (self.index >= bytes.len) return null;
            const start = self.index;
            self.index += std.unicode.utf8ByteSequenceLength(bytes[start]) catch fail("invalid UTF-8");
            return String.sliceOf(v.str, bytes[start..self.index]);
        }
        if (v != .collection) fail("expected iterable value");
        const c = v.collection;
        switch (c.kind) {
            .array => {
                if (self.index >= c.items.len) return null;
                self.index += 1;
                return c.items[self.index - 1].read();
            },
            .bytes => {
                if (comptime !feat.binary) unreachable;
                const slice = c.data.bytes.?.slice();
                if (self.index >= slice.len) return null;
                self.index += 1;
                return num(@floatFromInt(slice[self.index - 1]));
            },
            .typed_array => {
                if (comptime !feat.binary) unreachable;
                const ta = c.data.typed_array.?;
                if (self.index >= ta.len) return null;
                self.index += 1;
                if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) return BigIntTypedArray.readElemV(ta, self.index - 1);
                return num(ta.getElem(self.index - 1));
            },
            .map, .set => {
                const table = c.data.table.?;
                while (self.index < table.entries.items.len) {
                    const row = table.entries.items[self.index];
                    self.index += 1;
                    if (!row.active) continue;
                    if (c.kind == .set) return row.key.read();
                    return Collection.make(true, &.{ row.key.read(), row.value.read() });
                }
                return null;
            },
            .search_params => {
                if (comptime !feat.url) unreachable;
                const pairs = c.data.search_params.?.entries.items;
                if (self.index >= pairs.len) return null;
                const row = pairs[self.index];
                self.index += 1;
                const k = String.adopt(allocator.dupe(u8, row.key) catch @panic("out of memory"));
                const val = String.adopt(allocator.dupe(u8, row.value) catch @panic("out of memory"));
                return Collection.make(true, &.{ k, val });
            },
            .iterator => return c.data.iter.?.step(),
            .async_frame => return if (comptime (feat.async_rt and feat.gen_rt)) blk: {
                const af = c.data.async_frame.?;
                if (af.gen_mode == .sync_gen) {
                    const step = GeneratorOps.syncStepRaw(c, .next, .undef);
                    if (pending != null or step.done) {
                        step.value.drop();
                        break :blk null;
                    }
                    break :blk step.value;
                }
                break :blk GeneratorOps.iterNextStep(v);
            } else fail("expected iterable value"),
            .proxy => return if (comptime feat.proxy) ProxyHooks.nextArrayProxy(self, v) else fail("expected iterable value"),
            .headers, .form_data, .mime_params => unreachable,
            .object, .weak_map, .weak_set, .bigint, .symbol, .date, .regexp, .promise, .url, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream => fail("expected iterable value"),
        }
    }
};

// Builders transfer their elements into the final collection or call.
// Only the temporary backing buffer is released after that transfer.
pub const Pack = struct {
    values: std.ArrayList(V) = .empty,
    fn free(self: *Pack) void {
        self.values.deinit(allocator);
    }
    fn add(self: *Pack, v: V) void {
        self.values.append(allocator, v) catch @panic("out of memory");
    }
    fn expand(self: *Pack, v: V) void {
        if (pending != null) {
            v.drop();
            return;
        }
        var iter = Iterator.init(v);
        defer iter.deinit();
        while (iter.next()) |item| self.add(item);
    }
    fn field(self: *Pack, raw_key: V, value: V) void {
        const is_sym = if (comptime feat.symbol) raw_key == .collection and raw_key.collection.kind == .symbol else false;
        const key = if (is_sym or raw_key == .str) raw_key else blk: {
            defer raw_key.drop();
            break :blk Objects.keyString(raw_key);
        };
        var i: usize = 0;
        while (i < self.values.items.len) : (i += 2) {
            const cur = self.values.items[i];
            const match = if (is_sym)
                (cur == .collection and cur.collection.kind == .symbol and cur.collection.data.symbol.?.id == key.collection.data.symbol.?.id)
            else
                (cur == .str and std.mem.eql(u8, key.str.bytes, cur.str.bytes));
            if (match) {
                key.drop();
                self.values.items[i + 1].replace(value);
                return;
            }
        }
        self.add(key);
        self.add(value);
    }
    fn merge(self: *Pack, v: V, excluded: []const V) void {
        defer v.drop();
        if (pending != null or v == .nil or v == .undef) return;
        if (comptime feat.proxy) if (ProxyOps.isProxy(v)) return ProxyHooks.mergeProxy(self, v, excluded);
        if (v != .collection or v.collection.kind != .object) fail("expected plain object spread");
        const c = v.collection;
        const keys = Objects.ownVisibleKeys(c, c.is_error);
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }
        fields: for (keys) |kv| {
            for (excluded) |key| if (key == .str and std.mem.eql(u8, key.str.bytes, kv.str.bytes)) continue :fields;
            const val = LangOps.readOwnProp(v, kv.str.bytes) orelse .undef;
            if (pending != null) {
                val.drop();
                return;
            }
            self.field(kv.read(), val);
        }
        if (comptime feat.symbol) {
            if (!c.isDense()) {
                var si: usize = 0;
                while (si < c.items.len) : (si += 2) {
                    if (c.items[si] == .collection and c.items[si].collection.kind == .symbol) {
                        self.field(c.items[si].read(), c.items[si + 1].read());
                    }
                }
            }
        }
    }
    fn omit(v: V, keys: []const V) V {
        defer Builtins.release(keys);
        var pack: Pack = .{};
        defer pack.free();
        pack.merge(v, keys);
        if (pending != null) {
            Builtins.release(pack.values.items);
            return .undef;
        }
        return Collection.make(false, pack.values.items);
    }
    fn rest(args: []const V, start: usize) V {
        var pack: Pack = .{};
        defer pack.free();
        for (args[@min(start, args.len)..]) |item| pack.add(item.read());
        return Collection.make(true, pack.values.items);
    }
    fn pattern(v: V, array: bool) V {
        if (array) {
            if (v == .collection and v.collection.kind == .array) return v;
            if (comptime feat.proxy) if (ProxyOps.isProxy(v) and !v.collection.data.proxy.?.checkRevoked()) {
                v.drop();
                return .undef;
            };
            if (Iterator.canIterate(v)) {
                var pack: Pack = .{};
                defer pack.free();
                pack.expand(v);
                if (pending != null) {
                    Builtins.release(pack.values.items);
                    return .undef;
                }
                return Collection.make(true, pack.values.items);
            }
            if (pending != null) {
                v.drop();
                return .undef;
            }
            fail("invalid destructuring source");
        }
        if (v == .collection or v == .callable or v == .str) return v;
        fail("invalid destructuring source");
    }
};

pub const BuiltinArray = struct {
    const eq = std.mem.eql;
    const arg = Builtins.arg;
    const release = Builtins.release;
    const size = Builtins.size;
    const asText = Builtins.asText;
    const position = Builtins.position;
    const at = Builtins.at;

    // Capture the initial length, never a backing slice. A callback can
    // reallocate the array or remove the item currently being processed.
    fn iterate(comptime name: []const u8, a: *Collection, args: []const V) V {
        if (arg(args, 0) != .callable) fail("array callback must be a function");
        const fn_value = args[0].callable;
        const original = V{ .collection = a };
        const len = a.items.len;
        var start: usize = 0;
        var acc: V = .undef;
        if (comptime eq(u8, name, "reduce")) {
            if (args.len > 1) acc = args[1].read() else {
                if (len == 0) fail("empty reduce without initial value");
                acc = a.items[0].read();
                start = 1;
            }
        }
        var output_items: std.ArrayList(V) = .empty;
        defer output_items.deinit(allocator);
        for (start..len) |i| {
            const finding = comptime eq(u8, name, "find") or eq(u8, name, "findIndex");
            if (i >= a.items.len and !finding) {
                if (comptime eq(u8, name, "map")) fail("sparse map output");
                continue;
            }
            const item: V = if (i < a.items.len) a.items[i].read() else .undef;
            defer item.drop();
            if (comptime eq(u8, name, "reduce")) {
                const next = fn_value.callback(&.{ acc, item, size(i), original });
                acc.replace(next);
                if (pending != null) {
                    acc.drop();
                    return .undef;
                }
                continue;
            }
            const value = fn_value.callback(&.{ item, size(i), original });
            if (pending != null) {
                value.drop();
                release(output_items.items);
                return .undef;
            }
            if (comptime eq(u8, name, "map")) {
                output_items.append(allocator, value) catch @panic("out of memory");
            } else if (comptime eq(u8, name, "forEach")) {
                value.drop();
            } else {
                const pass = value.truth();
                if (comptime eq(u8, name, "filter")) {
                    if (pass) output_items.append(allocator, item.read()) catch @panic("out of memory");
                } else if (comptime eq(u8, name, "every")) {
                    if (!pass) return boolean(false);
                } else if (pass) {
                    if (comptime eq(u8, name, "some")) return boolean(true);
                    if (comptime eq(u8, name, "find")) return item.read();
                    return size(i);
                }
            }
        }
        if (comptime eq(u8, name, "map") or eq(u8, name, "filter")) return Collection.make(true, output_items.items);
        if (comptime eq(u8, name, "some")) return boolean(false);
        if (comptime eq(u8, name, "every")) return boolean(true);
        if (comptime eq(u8, name, "findIndex")) return num(-1);
        return acc;
    }
    fn uintDecLen(u: u64) usize {
        if (u < 10) return 1;
        if (u < 100) return 2;
        if (u < 1000) return 3;
        if (u < 10000) return 4;
        if (u < 100000) return 5;
        if (u < 1000000) return 6;
        if (u < 10000000) return 7;
        if (u < 100000000) return 8;
        return 9;
    }
    fn writeUintDec(dst: []u8, u_in: u64) usize {
        if (u_in == 0) {
            dst[0] = '0';
            return 1;
        }
        var buf: [16]u8 = undefined;
        var i: usize = buf.len;
        var u = u_in;
        while (u > 0) {
            i -= 1;
            buf[i] = @intCast('0' + (u % 10));
            u /= 10;
        }
        const n = buf.len - i;
        @memcpy(dst[0..n], buf[i..]);
        return n;
    }
    fn joinPrimLen(v: V, tmp: *[64]u8) ?usize {
        return switch (v) {
            .nil, .undef => 0,
            .str => |st| st.bytes.len,
            .boolean => |b| if (b) 4 else 5,
            .num => |x| blk: {
                if (x == 0) break :blk 1;
                if (x > 0 and x <= 999999999 and @floor(x) == x) break :blk uintDecLen(@intFromFloat(x));
                break :blk asText(v, tmp).len;
            },
            .collection, .callable => null,
        };
    }
    fn joinWritePrim(dst: []u8, v: V, tmp: *[64]u8) usize {
        return switch (v) {
            .nil, .undef => 0,
            .str => |st| blk: {
                if (st.bytes.len > 0) @memcpy(dst[0..st.bytes.len], st.bytes);
                break :blk st.bytes.len;
            },
            .boolean => |b| blk: {
                const t: []const u8 = if (b) "true" else "false";
                @memcpy(dst[0..t.len], t);
                break :blk t.len;
            },
            .num => |x| blk: {
                if (x == 0) {
                    dst[0] = '0';
                    break :blk 1;
                }
                if (x > 0 and x <= 999999999 and @floor(x) == x) break :blk writeUintDec(dst, @intFromFloat(x));
                const t = asText(v, tmp);
                @memcpy(dst[0..t.len], t);
                break :blk t.len;
            },
            .collection, .callable => unreachable,
        };
    }
    fn joinFill(dst: []u8, items: []const V, sep: []const u8, tmp: *[64]u8) usize {
        var pos: usize = 0;
        for (items, 0..) |v, i| {
            if (i > 0 and sep.len > 0) {
                @memcpy(dst[pos..][0..sep.len], sep);
                pos += sep.len;
            }
            pos += joinWritePrim(dst[pos..], v, tmp);
        }
        return pos;
    }
    fn joinFast(items: []const V, sep: []const u8) ?V {
        var total = std.math.mul(usize, sep.len, items.len - 1) catch return null;
        var tmp: [64]u8 = undefined;
        for (items) |v| {
            const n = joinPrimLen(v, &tmp) orelse return null;
            total = std.math.add(usize, total, n) catch return null;
        }
        if (total == 0) return str("");
        if (total == 1) {
            var one: [1]u8 = undefined;
            const pos = joinFill(&one, items, sep, &tmp);
            return String.copy(one[0..pos]);
        }
        if (use_arc) {
            const mem = String.allocInline(total);
            _ = joinFill(mem.dst, items, sep, &tmp);
            return .{ .str = .{ .bytes = mem.dst, .owner = mem.owner } };
        }
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        _ = joinFill(out, items, sep, &tmp);
        return String.adopt(out);
    }
    fn joinFallback(items: []const V, sep: []const u8) V {
        var est = std.math.mul(usize, sep.len, items.len - 1) catch @panic("out of memory");
        for (items) |v| est +|= if (v == .str) v.str.bytes.len else if (v == .nil or v == .undef) 0 else 8;
        var buf: std.ArrayList(u8) = .empty;
        buf.ensureTotalCapacity(allocator, @min(est, 1024 * 1024)) catch @panic("out of memory");
        for (items, 0..) |v, i| {
            if (i > 0) buf.appendSlice(allocator, sep) catch @panic("out of memory");
            if (v == .nil or v == .undef) continue;
            var tmp: [64]u8 = undefined;
            buf.appendSlice(allocator, asText(v, &tmp)) catch @panic("out of memory");
        }
        if (buf.items.len <= 1) {
            const res = String.copy(buf.items);
            buf.deinit(allocator);
            return res;
        }
        return String.adopt(buf.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn array(comptime name: []const u8, base: V, a: *Collection, args: []const V) V {
        inline for (.{ "map", "filter", "reduce", "forEach", "some", "every", "find", "findIndex" }) |method_name| {
            if (comptime eq(u8, name, method_name)) return iterate(name, a, args);
        }
        if (ArrayExtra.method(name, base, a, args)) |res| return res;
        const items = a.items;
        const first = arg(args, 0);
        if (comptime eq(u8, name, "at")) {
            const i = at(first, items.len) orelse return .undef;
            return items[i].read();
        }
        if (comptime eq(u8, name, "slice")) {
            const start = position(first, items.len, 0, true);
            const end = position(arg(args, 1), items.len, items.len, true);
            const result = Collection.make(true, &.{});
            result.collection.allocItems(end -| start);
            for (result.collection.items, 0..) |*slot, i| slot.* = items[start + i].read();
            return result;
        }
        if (comptime eq(u8, name, "indexOf") or eq(u8, name, "includes")) {
            const includes = comptime eq(u8, name, "includes");
            const start = position(arg(args, 1), items.len, 0, true);
            for (items[start..], start..) |v, i| {
                if (v.same(first) or (includes and v == .num and first == .num and std.math.isNan(v.num) and std.math.isNan(first.num)))
                    return if (includes) boolean(true) else size(i);
            }
            return if (includes) boolean(false) else num(-1);
        }
        if (comptime eq(u8, name, "join")) {
            if (items.len == 0) return str("");
            var sep_buf: [64]u8 = undefined;
            const sep = if (first == .undef) "," else asText(first, &sep_buf);
            if (items.len == 1) return if (items[0] == .nil or items[0] == .undef) str("") else if (items[0] == .str) items[0].read() else String.copy(asText(items[0], &sep_buf));
            if (joinFast(items, sep)) |res| return res;
            return joinFallback(items, sep);
        }
        if (comptime eq(u8, name, "push")) {
            if (a.is_frozen or !a.is_extensible) return Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            for (args) |v| CollectionOps.checkCycle(a, v);
            const old_len = a.items.len;
            a.resizeItems(old_len + args.len);
            for (args, old_len..) |v, i| a.items[i] = v.read();
            return size(a.items.len);
        }
        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(a, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(a, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(a, .entries);
        if (comptime eq(u8, name, "pop")) {
            if (a.is_frozen or a.is_sealed) return Flow.throwError("TypeError", "Cannot delete property of frozen or sealed array");
            if (items.len == 0) return .undef;
            const last = items[items.len - 1];
            a.resizeItems(items.len - 1);
            return last;
        }
        fail("unsupported array method");
    }
};
