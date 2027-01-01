// Stack iterators and spread/destructuring builders shared across runtime modules.
// The iterator owns or borrows its source. Re-read arrays and tables on each
// step because a loop body may mutate them. Strings advance by code point.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const ClassCache = _zls.ClassCache;
const Collection = _zls.Collection;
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
const fail = _zls.fail;
const num = _zls.num;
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
        if (v.isStr()) return true;
        if (!v.isCol()) return false;
        if (comptime feat.symbol) {
            if (v.asCol().kind == .object) {
                const c = v.asCol();
                if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot| return slot.isCall();
                if (c.class_id != null) {
                    if (ClassCache.lookupSymbol(c, SymbolRuntime.ITERATOR_ID, v)) |fn_v| {
                        defer fn_v.drop();
                        return fn_v.isCall();
                    }
                }
                return false;
            }
        }

        return switch (v.asCol().kind) {
            .array, .map, .set, .iterator, .bytes, .typed_array => true,
            .search_params, .headers, .form_data, .mime_params => true,
            .async_frame => blk: {
                if (comptime feat.async_rt) {
                    break :blk v.asCol().data.async_frame.?.gen_mode == .sync_gen;
                }
                break :blk false;
            },
            .proxy => blk: {
                if (comptime feat.proxy) break :blk ProxyHooks.canIterateProxy(v);
                break :blk false;
            },
            .object, .weak_map, .weak_set, .bigint, .symbol, .date, .regexp, .promise, .url => false,
            .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign => false,
            .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket => false,
            .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx => false,
            .test_mock, .fs_dir, .fs_handle, .mime_type, .http_request, .http_response => false,
            .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter => false,
            .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer => false,
            .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream => false,
            .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline => false,
            .web_stream => false,
        };
    }

    fn wrapIterObj(iter_obj: V) Iterator {
        if (iter_obj.isCol()) {
            const is_sync_gen = (comptime feat.async_rt) and
                iter_obj.asCol().kind == .async_frame and
                iter_obj.asCol().data.async_frame.?.gen_mode == .sync_gen;
            if (iter_obj.asCol().kind == .iterator or is_sync_gen) {
                return .{ .source = iter_obj, .owned = true };
            }
        }
        if (iter_obj.isCol() and iter_obj.asCol().kind == .object) {
            if (iter_obj.asCol().lookup("next")) |nslot| {
                if (nslot.isCall()) {
                    return .{ .source = iter_obj, .owned = true, .custom_next = nslot.asCall() };
                }
            }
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
        if (source.isCol()) {
            const c = source.asCol();
            if (c.kind == .array) return .{ .source = source, .owned = owned };
            if (comptime (feat.async_rt and feat.gen_rt)) {
                if (c.kind == .async_frame and c.props == null) {
                    if (c.data.async_frame) |af| {
                        if (af.gen_mode == .sync_gen) {
                            return .{ .source = source, .owned = owned };
                        }
                    }
                }
            }
        }

        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(source)) {
                return ProxyHooks.initProxy(source, owned);
            }
        }

        if (comptime feat.http_web) {
            if (source.isCol() and source.asCol().kind == .headers) {
                const arr = source.asCol().data.headers.?.makePairsArray(.entries);
                if (owned) source.drop();
                return .{ .source = arr, .owned = true };
            }

            if (source.isCol() and source.asCol().kind == .form_data) {
                const arr = source.asCol().data.form_data.?.makePairsArray(.entries);
                if (owned) source.drop();
                return .{ .source = arr, .owned = true };
            }
        }

        if (comptime feat.util_web) {
            if (source.isCol() and source.asCol().kind == .mime_params) {
                const it_col = MimeParamsObj.method("entries", source, &.{});
                if (owned) source.drop();
                return .{ .source = it_col, .owned = true };
            }
        }

        if (comptime feat.symbol) {
            if (source.isCol() and source.asCol().kind == .object) {
                const c = source.asCol();
                const it_fn: ?V = if (c.lookupSymbol(SymbolRuntime.ITERATOR_ID)) |slot|
                    slot.read()
                else if (c.class_id != null)
                    ClassCache.lookupSymbol(c, SymbolRuntime.ITERATOR_ID, source)
                else
                    null;
                if (it_fn) |fn_v| {
                    defer fn_v.drop();
                    if (fn_v.isCall()) {
                        const iter_obj = fn_v.asCall().callWithReceiver(source, &.{});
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
        if (source.isCol() and (source.asCol().kind == .map or source.asCol().kind == .set)) {
            source.asCol().data.table.?.iterators += 1;
            it.registered = true;
        }

        return it;
    }

    fn deinit(self: *Iterator) void {
        if (self.registered) {
            self.source.asCol().data.table.?.iterators -= 1;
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

            if (comptime feat.proxy) {
                if (ProxyOps.isProxy(step_v)) {
                    return ProxyHooks.nextStepProxy(step_v);
                }
            }

            if (!step_v.isCol() or step_v.asCol().kind != .object) {
                _ = Flow.throwError("TypeError", "Iterator result is not an object");
                return null;
            }

            if (step_v.asCol().lookup("done")) |d| {
                if (d.truthy()) {
                    return null;
                }
            }

            if (step_v.asCol().lookup("value")) |val| return val.read();
            return .undef;
        }

        const v = self.source;
        if (v.isCol()) {
            const c = v.asCol();
            if (c.kind == .array) {
                const i = self.index;
                if (i >= c.items.len) return null;
                self.index = i + 1;
                return c.items[i].read();
            }
        }

        if (v.isUndef()) return null;
        if (v.isStr()) {
            const bytes = v.asStr().bytes;
            if (self.index >= bytes.len) return null;
            const start = self.index;
            self.index += std.unicode.utf8ByteSequenceLength(bytes[start]) catch fail("invalid UTF-8");
            if (self.index > bytes.len) fail("invalid UTF-8");
            return String.sliceOf(v.asStr(), bytes[start..self.index]);
        }

        if (!v.isCol()) fail("expected iterable value");
        const c = v.asCol();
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
                if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) {
                    return BigIntTypedArray.readElemV(ta, self.index - 1);
                }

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
            .proxy => {
                if (comptime feat.proxy) return ProxyHooks.nextArrayProxy(self, v);
                return fail("expected iterable value");
            },
            .headers, .form_data, .mime_params => unreachable,
            .object, .weak_map, .weak_set, .bigint, .symbol, .date => fail("expected iterable value"),
            .regexp, .promise, .url, .text_codec, .crypto_hash => fail("expected iterable value"),
            .crypto_cipher, .console_obj, .crypto_key, .crypto_sign => fail("expected iterable value"),
            .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel => fail("expected iterable value"),
            .async_local, .web_socket, .message_channel => fail("expected iterable value"),
            .message_port, .broadcast_channel, .tls_socket, .test_ctx => fail("expected iterable value"),
            .test_mock, .fs_dir, .fs_handle, .mime_type => fail("expected iterable value"),
            .http_request, .http_response, .http_server => fail("expected iterable value"),
            .http_incoming, .http_server_res, .http_client_req => fail("expected iterable value"),
            .event_emitter, .web_event, .event_target, .abort_signal => fail("expected iterable value"),
            .abort_controller, .array_buffer, .data_view, .blob => fail("expected iterable value"),
            .string_decoder, .child_process, .child_stream => fail("expected iterable value"),
            .node_stream, .net_server, .net_socket, .net_blocklist => fail("expected iterable value"),
            .net_sockaddr, .dgram_socket, .readline, .web_stream => fail("expected iterable value"),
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
        const is_sym = if (comptime feat.symbol)
            raw_key.isCol() and raw_key.asCol().kind == .symbol
        else
            false;
        const key = if (is_sym or raw_key.isStr()) raw_key else blk: {
            defer raw_key.drop();

            break :blk Objects.keyString(raw_key);
        };
        var i: usize = 0;
        while (i < self.values.items.len) : (i += 2) {
            const cur = self.values.items[i];
            const match = if (is_sym)
                (cur.isCol() and cur.asCol().kind == .symbol and
                    cur.asCol().data.symbol.?.id == key.asCol().data.symbol.?.id)
            else
                (cur.isStr() and std.mem.eql(u8, key.asStr().bytes, cur.asStr().bytes));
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

        if (pending != null or v.isNil() or v.isUndef()) return;
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(v)) {
                return ProxyHooks.mergeProxy(self, v, excluded);
            }
        }

        if (!v.isCol() or v.asCol().kind != .object) fail("expected plain object spread");
        const c = v.asCol();
        const keys = Objects.ownVisibleKeys(c, c.is_error);
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }

        fields: for (keys) |kv| {
            for (excluded) |key| {
                if (key.isStr() and std.mem.eql(u8, key.asStr().bytes, kv.asStr().bytes)) {
                    continue :fields;
                }
            }
            const val = LangOps.readOwnProp(v, kv.asStr().bytes) orelse V.undef;
            if (pending != null) {
                val.drop();
                return;
            }

            self.field(kv.read(), val);
        }

        if (comptime feat.symbol) {
            const sym_c: ?*Collection = if (c.isDense())
                c.props
            else if (c.items.len == 0 and c.props != null)
                c.props
            else
                c;
            if (sym_c) |smc| {
                var si: usize = 0;
                while (si < smc.items.len) : (si += 2) {
                    if (smc.items[si].isCol() and smc.items[si].asCol().kind == .symbol) {
                        self.field(smc.items[si].read(), smc.items[si + 1].read());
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
            if (v.isCol() and v.asCol().kind == .array) return v;
            if (comptime feat.proxy) {
                if (ProxyOps.isProxy(v) and !v.asCol().data.proxy.?.checkRevoked()) {
                    v.drop();
                    return .undef;
                }
            }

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

        if (v.isCol() or v.isCall() or v.isStr()) return v;
        fail("invalid destructuring source");
    }
};
