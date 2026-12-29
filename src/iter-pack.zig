// Stack iterators and spread/destructuring builders shared across runtime modules.
// The iterator owns or borrows its source. Re-read arrays and tables on each
// step because a loop body may mutate them. Strings advance by code point.
const Iterator = struct {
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
            .async_frame => if (comptime feat.async_rt) v.collection.async_frame.?.gen_mode == .sync_gen else false,
            .proxy => if (comptime feat.proxy) ProxyHooks.canIterateProxy(v) else false,
            .object, .weak_map, .weak_set, .bigint, .symbol, .date, .regexp, .promise, .url, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream => false,
        };
    }
    fn wrapIterObj(iter_obj: V) Iterator {
        if (iter_obj == .collection and (iter_obj.collection.kind == .iterator or ((comptime feat.async_rt) and iter_obj.collection.kind == .async_frame and iter_obj.collection.async_frame.?.gen_mode == .sync_gen)))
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
                const arr = source.collection.headers.?.makePairsArray(.entries);
                if (owned) source.drop();
                return .{ .source = arr, .owned = true };
            }
            if (source == .collection and source.collection.kind == .form_data) {
                const arr = source.collection.form_data.?.makePairsArray(.entries);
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
            source.collection.table.?.iterators += 1;
            it.registered = true;
        }
        return it;
    }
    fn deinit(self: *Iterator) void {
        if (self.registered) {
            self.source.collection.table.?.iterators -= 1;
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
            return String.adopt(allocator.dupe(u8, bytes[start..self.index]) catch @panic("out of memory"));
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
                const slice = c.bytes.?.slice();
                if (self.index >= slice.len) return null;
                self.index += 1;
                return num(@floatFromInt(slice[self.index - 1]));
            },
            .typed_array => {
                if (comptime !feat.binary) unreachable;
                const ta = c.typed_array.?;
                if (self.index >= ta.len) return null;
                self.index += 1;
                if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) return BigIntTypedArray.readElemV(ta, self.index - 1);
                return num(ta.getElem(self.index - 1));
            },
            .map, .set => {
                const table = c.table.?;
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
                const pairs = c.search_params.?.entries.items;
                if (self.index >= pairs.len) return null;
                const row = pairs[self.index];
                self.index += 1;
                const k = String.adopt(allocator.dupe(u8, row.key) catch @panic("out of memory"));
                const val = String.adopt(allocator.dupe(u8, row.value) catch @panic("out of memory"));
                return Collection.make(true, &.{ k, val });
            },
            .iterator => return c.iter.?.step(),
            .async_frame => return if (comptime feat.async_rt) GeneratorOps.iterNextStep(v) else fail("expected iterable value"),
            .proxy => return if (comptime feat.proxy) ProxyHooks.nextArrayProxy(self, v) else fail("expected iterable value"),
            .headers, .form_data, .mime_params => unreachable,
            .object, .weak_map, .weak_set, .bigint, .symbol, .date, .regexp, .promise, .url, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream => fail("expected iterable value"),
        }
    }
};

// Builders transfer their elements into the final collection or call.
// Only the temporary backing buffer is released after that transfer.
const Pack = struct {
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
                (cur == .collection and cur.collection.kind == .symbol and cur.collection.symbol.?.id == key.collection.symbol.?.id)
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
            var si: usize = 0;
            while (si < c.items.len) : (si += 2) {
                if (c.items[si] == .collection and c.items[si].collection.kind == .symbol) {
                    self.field(c.items[si].read(), c.items[si + 1].read());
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
            if (comptime feat.proxy) if (ProxyOps.isProxy(v) and !v.collection.proxy.?.checkRevoked()) {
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
        if (v == .collection and (v.collection.kind == .object or v.collection.kind == .proxy or v.collection.kind == .map or v.collection.kind == .set or v.collection.kind == .regexp or v.collection.kind == .bytes or v.collection.kind == .url or v.collection.kind == .search_params or v.collection.kind == .text_codec or v.collection.kind == .http_request or v.collection.kind == .http_response or v.collection.kind == .http_server or v.collection.kind == .http_incoming or v.collection.kind == .http_server_res or v.collection.kind == .web_event or v.collection.kind == .abort_signal or v.collection.kind == .abort_controller or v.collection.kind == .array_buffer or v.collection.kind == .typed_array or v.collection.kind == .data_view or v.collection.kind == .blob or v.collection.kind == .string_decoder or v.collection.kind == .child_process or v.collection.kind == .node_stream or v.collection.kind == .net_server or v.collection.kind == .net_socket or v.collection.kind == .net_sockaddr or v.collection.kind == .net_blocklist or v.collection.kind == .dgram_socket or v.collection.kind == .readline or v.collection.kind == .web_stream or v.collection.kind == .form_data or v.collection.kind == .x509_cert or v.collection.kind == .broadcast_channel or v.collection.kind == .message_channel or v.collection.kind == .message_port or v.collection.kind == .crypto_key or v.collection.kind == .tls_socket or v.collection.kind == .fs_dir or v.collection.kind == .fs_handle or v.collection.kind == .mime_type or v.collection.kind == .mime_params or (v.collection.kind == .array and v.collection.match_index != null)))
            return v;
        fail("invalid destructuring source");
    }
};
