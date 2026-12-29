// Native JSON.parse and JSON.stringify backed by Zig std.json with JS semantics.
// Embedded into the generated Zig program alongside runtime.zig and collections.zig.
const JsonBuiltin = struct {
    const max_depth: usize = 512;

    fn fromStdJson(val: std.json.Value, depth: usize) ?V {
        if (depth > max_depth) {
            _ = Flow.throwError("RangeError", "Maximum JSON depth exceeded");
            return null;
        }
        return switch (val) {
            .null => V.nil,
            .bool => |b| boolean(b),
            .integer => |i| num(@floatFromInt(i)),
            .float => |f| num(f),
            .number_string => |s| num(std.fmt.parseFloat(f64, s) catch unreachable),
            .string => |s| String.adopt(allocator.dupe(u8, s) catch @panic("out of memory")),
            .array => |arr| blk: {
                var pack: Pack = .{};
                defer pack.free();
                for (arr.items) |item| {
                    const converted = fromStdJson(item, depth + 1) orelse {
                        Builtins.release(pack.values.items);
                        return null;
                    };
                    pack.add(converted);
                }
                break :blk Collection.make(true, pack.values.items);
            },
            .object => |obj| blk: {
                var pack: Pack = .{};
                defer pack.free();
                var it = obj.iterator();
                while (it.next()) |pair| {
                    const converted = fromStdJson(pair.value_ptr.*, depth + 1) orelse {
                        Builtins.release(pack.values.items);
                        return null;
                    };
                    const key = String.adopt(allocator.dupe(u8, pair.key_ptr.*) catch @panic("out of memory"));
                    pack.add(key);
                    pack.add(converted);
                }
                break :blk Collection.make(false, pack.values.items);
            },
        };
    }

    fn removeObjectKey(c: *Collection, key_bytes: []const u8) void {
        if (c.is_frozen or c.is_sealed) return;
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) {
            if (c.items[i] == .str and std.mem.eql(u8, c.items[i].str.bytes, key_bytes)) {
                c.items[i].drop();
                c.items[i + 1].drop();
                const tail = c.items.len - (i + 2);
                if (tail > 0) std.mem.copyForwards(V, c.items[i .. i + tail], c.items[i + 2 ..]);
                c.items = allocator.realloc(c.items, c.items.len - 2) catch @panic("out of memory");
                return;
            }
        }
    }

    fn setObjectKey(c: *Collection, key_v: V, val_v: V) void {
        if (c.is_frozen) {
            val_v.drop();
            return;
        }
        if (use_arc) if (val_v.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(c)) fail("cyclic reference");
        };
        if (c.lookup(key_v.str.bytes)) |slot| {
            slot.replace(val_v);
            return;
        }
        if (!c.is_extensible) {
            val_v.drop();
            return;
        }
        const len = c.items.len;
        c.items = allocator.realloc(c.items, len + 2) catch @panic("out of memory");
        c.items[len] = key_v.read();
        c.items[len + 1] = val_v;
    }

    fn setArrayElem(c: *Collection, idx: usize, val_v: V) void {
        if (idx < c.items.len) {
            if (c.is_frozen) {
                val_v.drop();
                return;
            }
            if (use_arc) if (val_v.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(c)) fail("cyclic reference");
            };
            c.items[idx].replace(val_v);
            return;
        }
        if (val_v == .undef or c.is_frozen or !c.is_extensible) {
            val_v.drop();
            return;
        }
        if (use_arc) if (val_v.storage()) |node| {
            Collection.epoch += 1;
            if (node.reaches(c)) fail("cyclic reference");
        };
        const old_len = c.items.len;
        c.items = allocator.realloc(c.items, idx + 1) catch @panic("out of memory");
        @memset(c.items[old_len..idx], .undef);
        c.items[idx] = val_v;
    }

    fn reviveWalk(reviver: Callable, holder: V, key: V, depth: usize) V {
        if (depth > max_depth + 2) return Flow.throwError("RangeError", "Maximum JSON depth exceeded");
        const val = Collection.getBorrowed(holder, key.read());
        if (pending != null) {
            val.drop();
            return .undef;
        }
        if (val == .collection and val.collection.kind == .array) {
            const c = val.collection;
            const len = c.items.len;
            for (0..len) |i| {
                const idx_key = Objects.indexKey(i);
                defer idx_key.drop();
                const new_el = reviveWalk(reviver, val, idx_key, depth + 1);
                if (pending != null) {
                    new_el.drop();
                    val.drop();
                    return .undef;
                }
                if (new_el == .undef) {
                    if (i < c.items.len and !c.is_frozen and !c.is_sealed) c.items[i].replace(.undef);
                } else {
                    setArrayElem(c, i, new_el);
                }
            }
        } else if (val == .collection and val.collection.kind == .object and !val.collection.is_class) {
            const c = val.collection;
            const keys = Objects.ownVisibleKeys(c, c.is_error);
            defer {
                Builtins.release(keys);
                allocator.free(keys);
            }
            for (keys) |k| {
                const new_v = reviveWalk(reviver, val, k, depth + 1);
                if (pending != null) {
                    new_v.drop();
                    val.drop();
                    return .undef;
                }
                if (new_v == .undef) {
                    removeObjectKey(c, k.str.bytes);
                } else {
                    setObjectKey(c, k, new_v);
                }
            }
        }
        return reviver.callWithReceiver(holder, &.{ key.read(), val });
    }

    fn parse(args: []const V) V {
        defer Builtins.release(args);
        const input = Builtins.arg(args, 0);
        if (input == .undef) return Flow.throwError("SyntaxError", "Unexpected end of JSON input");
        if (input == .collection or input == .callable) fail("JSON.parse expects a string");
        var buf: [64]u8 = undefined;
        const text = Builtins.asText(input, &buf);
        const parsed_val = blk: {
            const parsed = std.json.parseFromSlice(std.json.Value, allocator, text, .{
                .duplicate_field_behavior = .use_last,
                .parse_numbers = false,
            }) catch |err| switch (err) {
                error.OutOfMemory => @panic("out of memory"),
                else => return Flow.throwError("SyntaxError", "Invalid JSON"),
            };
            defer parsed.deinit();
            break :blk fromStdJson(parsed.value, 0) orelse return .undef;
        };
        if (args.len >= 2 and args[1] == .callable) {
            const root = Collection.make(false, &.{ str(""), parsed_val });
            defer root.drop();
            const out = reviveWalk(args[1].callable, root, str(""), 0);
            if (pending != null) {
                out.drop();
                return .undef;
            }
            return out;
        }
        return parsed_val;
    }

    const Serializer = struct {
        writer: *std.Io.Writer,
        gap: []const u8,
        replacer_fn: ?Callable = null,
        property_list: ?[]const []const u8 = null,
        stack: std.ArrayList(u64) = .empty,
        indent_depth: usize = 0,

        fn deinit(self: *Serializer) void {
            self.stack.deinit(allocator);
        }
        fn isOmitted(v: V) bool {
            if (comptime feat.proxy) if (v == .collection and v.collection.kind == .proxy and v.collection.proxy.?.is_callable) return true;
            return v == .undef or v == .callable or (v == .collection and (v.collection.is_class or v.collection.kind == .symbol));
        }
        fn writeIndent(self: *Serializer) void {
            if (self.gap.len == 0) return;
            self.writer.writeByte('\n') catch @panic("out of memory");
            for (0..self.indent_depth) |_| self.writer.writeAll(self.gap) catch @panic("out of memory");
        }
        fn findClassToJson(slot: usize) bool {
            var cursor: ?usize = slot;
            while (cursor) |id| : (cursor = Class.table[id].parent) {
                if (Class.find(id, .method, "toJSON") != null) return true;
            }
            return false;
        }
        fn prepareValue(self: *Serializer, key: []const u8, raw: V) ?V {
            var current = raw.read();
            if (comptime feat.date) if (current == .collection and current.collection.kind == .date) {
                const next = DateBuiltin.toJson(current.collection.time_ms);
                current.drop();
                current = next;
            };
            if (comptime feat.url) if (current == .collection and current.collection.kind == .url) {
                const next = UrlBuiltin.toJson(current.collection.url.?);
                current.drop();
                current = next;
            };
            if (comptime feat.binary) if (current == .collection and current.collection.kind == .bytes and current.collection.bytes.?.is_buffer) {
                const next = BufferBuiltin.toJson(current.collection.bytes.?);
                current.drop();
                current = next;
            };
            if (comptime feat.crypto_asym) if (current == .collection and current.collection.kind == .x509_cert) {
                const next = String.adopt(NodeCryptoAsym.encodePem("CERTIFICATE", current.collection.x509_cert.?.der));
                current.drop();
                current = next;
            };
            if (current == .collection and current.collection.kind == .object and !current.collection.is_class) {
                if (current.collection.lookup("toJSON")) |slot| {
                    if (slot.* == .callable) {
                        const fn_v = slot.read();
                        defer fn_v.drop();
                        const key_v = String.adopt(allocator.dupe(u8, key) catch @panic("out of memory"));
                        const next = fn_v.callable.call(&.{key_v});
                        current.drop();
                        if (pending != null) {
                            next.drop();
                            return null;
                        }
                        current = next;
                    }
                } else if (current.collection.class_id) |cid| {
                    if (findClassToJson(cid)) {
                        const key_v = String.adopt(allocator.dupe(u8, key) catch @panic("out of memory"));
                        const next = Class.call("toJSON", cid, current, &.{key_v});
                        if (pending != null) {
                            next.drop();
                            return null;
                        }
                        current = next;
                    }
                }
            }
            if (self.replacer_fn) |rf| {
                const key_v = String.adopt(allocator.dupe(u8, key) catch @panic("out of memory"));
                defer key_v.drop();
                const next = rf.callback(&.{ key_v, current });
                current.drop();
                if (pending != null) {
                    next.drop();
                    return null;
                }
                current = next;
            }
            return current;
        }
        fn pushAncestor(self: *Serializer, id: u64) bool {
            for (self.stack.items) |active_id| {
                if (active_id == id) {
                    _ = Flow.throwError("TypeError", "Converting circular structure to JSON");
                    return false;
                }
            }
            if (self.stack.items.len >= max_depth) {
                _ = Flow.throwError("RangeError", "Maximum JSON depth exceeded");
                return false;
            }
            self.stack.append(allocator, id) catch @panic("out of memory");
            return true;
        }
        fn writeArray(self: *Serializer, c: *Collection) bool {
            if (!self.pushAncestor(c.id)) return false;
            defer _ = self.stack.pop();
            const len = c.items.len;
            if (len == 0) {
                self.writer.writeAll("[]") catch @panic("out of memory");
                return true;
            }
            self.writer.writeByte('[') catch @panic("out of memory");
            self.indent_depth += 1;
            for (0..len) |i| {
                if (i > 0) self.writer.writeByte(',') catch @panic("out of memory");
                self.writeIndent();
                var idx_buf: [32]u8 = undefined;
                const idx_key = std.fmt.bufPrint(&idx_buf, "{d}", .{i}) catch unreachable;
                const raw_elem: V = if (i < c.items.len) c.items[i] else .undef;
                const elem = self.prepareValue(idx_key, raw_elem) orelse return false;
                defer elem.drop();
                if (isOmitted(elem)) {
                    self.writer.writeAll("null") catch @panic("out of memory");
                } else if (!self.writeValue(elem)) return false;
            }
            self.indent_depth -= 1;
            self.writeIndent();
            self.writer.writeByte(']') catch @panic("out of memory");
            return true;
        }
        fn writeObjectField(self: *Serializer, c: *Collection, key: []const u8, wrote_any: *bool) bool {
            const raw_val = LangOps.readOwnProp(.{ .collection = c }, key) orelse return true;
            defer raw_val.drop();
            if (pending != null) return false;
            const prop = self.prepareValue(key, raw_val) orelse return false;
            defer prop.drop();
            if (isOmitted(prop)) return true;
            if (wrote_any.*) self.writer.writeByte(',') catch @panic("out of memory");
            wrote_any.* = true;
            self.writeIndent();
            std.json.Stringify.encodeJsonString(key, .{}, self.writer) catch @panic("out of memory");
            self.writer.writeAll(if (self.gap.len > 0) ": " else ":") catch @panic("out of memory");
            return self.writeValue(prop);
        }
        fn writeObject(self: *Serializer, c: *Collection) bool {
            if (!self.pushAncestor(c.id)) return false;
            defer _ = self.stack.pop();
            self.writer.writeByte('{') catch @panic("out of memory");
            self.indent_depth += 1;
            var wrote_any = false;
            if (self.property_list) |allow| {
                for (allow) |key| {
                    if (LangOps.isErrorHiddenKey(c, key)) continue;
                    if (!self.writeObjectField(c, key, &wrote_any)) return false;
                }
            } else {
                const keys = Objects.ownVisibleKeys(c, c.is_error);
                defer {
                    Builtins.release(keys);
                    allocator.free(keys);
                }
                for (keys) |key_v| {
                    if (!self.writeObjectField(c, key_v.str.bytes, &wrote_any)) return false;
                }
            }
            self.indent_depth -= 1;
            if (wrote_any) self.writeIndent();
            self.writer.writeByte('}') catch @panic("out of memory");
            return true;
        }
        fn allowsKey(self: *const Serializer, key: []const u8) bool {
            const allow = self.property_list orelse return true;
            for (allow) |a| if (std.mem.eql(u8, a, key)) return true;
            return false;
        }
        fn writeIndexedField(self: *Serializer, i: usize, raw: V, wrote_any: *bool) bool {
            var kbuf: [32]u8 = undefined;
            const key = std.fmt.bufPrint(&kbuf, "{d}", .{i}) catch unreachable;
            if (!self.allowsKey(key)) return true;
            const prop = self.prepareValue(key, raw) orelse return false;
            defer prop.drop();
            if (isOmitted(prop)) return true;
            if (wrote_any.*) self.writer.writeByte(',') catch @panic("out of memory");
            wrote_any.* = true;
            self.writeIndent();
            std.json.Stringify.encodeJsonString(key, .{}, self.writer) catch @panic("out of memory");
            self.writer.writeAll(if (self.gap.len > 0) ": " else ":") catch @panic("out of memory");
            return self.writeValue(prop);
        }
        fn writeBytesObject(self: *Serializer, slice: []const u8) bool {
            self.writer.writeByte('{') catch @panic("out of memory");
            self.indent_depth += 1;
            var wrote_any = false;
            for (slice, 0..) |b, i| if (!self.writeIndexedField(i, num(@floatFromInt(b)), &wrote_any)) return false;
            self.indent_depth -= 1;
            if (wrote_any) self.writeIndent();
            self.writer.writeByte('}') catch @panic("out of memory");
            return true;
        }
        fn writeTypedArrayObject(self: *Serializer, ta: *const TypedArrayObj) bool {
            self.writer.writeByte('{') catch @panic("out of memory");
            self.indent_depth += 1;
            var wrote_any = false;
            for (0..ta.len) |i| {
                const elem = if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, i) else num(ta.getElem(i));
                defer elem.drop();
                if (!self.writeIndexedField(i, elem, &wrote_any)) return false;
            }
            self.indent_depth -= 1;
            if (wrote_any) self.writeIndent();
            self.writer.writeByte('}') catch @panic("out of memory");
            return true;
        }
        fn writeProxy(self: *Serializer, val: V) bool {
            if (!self.pushAncestor(val.collection.id)) return false;
            defer _ = self.stack.pop();
            const is_arr = ProxyOps.isArray(val);
            if (pending != null) return false;
            if (is_arr == .boolean and is_arr.boolean) {
                const lv = ProxyOps.trapGet(val, str("length"), val);
                defer lv.drop();
                if (pending != null) return false;
                const n: usize = if (lv == .num and std.math.isFinite(lv.num) and lv.num > 0) @intFromFloat(@trunc(lv.num)) else 0;
                const items = allocator.alloc(V, n) catch @panic("out of memory");
                defer allocator.free(items);
                for (0..n) |i| {
                    items[i] = ProxyOps.trapGet(val, num(@floatFromInt(i)), val);
                    if (pending != null) {
                        Builtins.release(items[0 .. i + 1]);
                        return false;
                    }
                }
                const tmp = Collection.make(true, items);
                defer tmp.drop();
                return self.writeArray(tmp.collection);
            }
            const kv = Objects.objectEnum(.keys, &.{val.read()});
            defer kv.drop();
            if (pending != null) return false;
            const pairs = allocator.alloc(V, kv.collection.items.len * 2) catch @panic("out of memory");
            defer allocator.free(pairs);
            for (kv.collection.items, 0..) |k, i| {
                const v = ProxyOps.trapGet(val, k, val);
                if (pending != null) {
                    v.drop();
                    Builtins.release(pairs[0 .. i * 2]);
                    return false;
                }
                pairs[i * 2] = k.read();
                pairs[i * 2 + 1] = v;
            }
            const tmp = Collection.make(false, pairs);
            defer tmp.drop();
            return self.writeObject(tmp.collection);
        }
        fn writeValue(self: *Serializer, val: V) bool {
            switch (val) {
                .nil => self.writer.writeAll("null") catch @panic("out of memory"),
                .boolean => |b| self.writer.writeAll(if (b) "true" else "false") catch @panic("out of memory"),
                .num => |n| {
                    if (!std.math.isFinite(n)) {
                        self.writer.writeAll("null") catch @panic("out of memory");
                    } else if (n == 0) {
                        self.writer.writeByte('0') catch @panic("out of memory");
                    } else {
                        var buf: [64]u8 = undefined;
                        self.writer.writeAll(val.text(&buf)) catch @panic("out of memory");
                    }
                },
                .str => |s| std.json.Stringify.encodeJsonString(s.bytes, .{}, self.writer) catch @panic("out of memory"),
                .collection => |c| switch (c.kind) {
                    .bigint => {
                        _ = Flow.throwError("TypeError", "Do not know how to serialize a BigInt");
                        return false;
                    },
                    .symbol => unreachable,
                    .map, .set, .weak_map, .weak_set, .iterator, .date, .regexp, .promise, .async_frame, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params, .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => self.writer.writeAll("{}") catch @panic("out of memory"),
                    .array => return self.writeArray(c),
                    .object => {
                        if (isRawJsonObj(val)) {
                            self.writer.writeAll(c.lookup("rawJSON").?.str.bytes) catch @panic("out of memory");
                            return true;
                        }
                        return self.writeObject(c);
                    },
                    .proxy => return if (comptime feat.proxy) self.writeProxy(val) else unreachable,
                    .bytes => return if (comptime feat.binary) self.writeBytesObject(c.bytes.?.slice()) else unreachable,
                    .typed_array => return if (comptime feat.binary) self.writeTypedArrayObject(c.typed_array.?) else unreachable,
                },
                .undef, .callable => unreachable,
            }
            return true;
        }
    };

    fn stringify(args: []const V) V {
        defer Builtins.release(args);
        var gap_owned: ?[]u8 = null;
        defer if (gap_owned) |g| allocator.free(g);
        var gap: []const u8 = "";
        const space = Builtins.arg(args, 2);
        if (space == .num) {
            if (!std.math.isNan(space.num) and space.num >= 1) {
                const count: usize = if (space.num >= 10) 10 else @intFromFloat(@trunc(space.num));
                gap = "          "[0..count];
            }
        } else if (space == .str and space.str.bytes.len > 0) {
            const units = Builtins.units(space.str.bytes);
            defer allocator.free(units);
            const cap = @min(units.len, 10);
            gap_owned = std.unicode.utf16LeToUtf8Alloc(allocator, units[0..cap]) catch fail("isolated UTF-16 surrogate");
            gap = gap_owned.?;
        }

        var replacer_fn: ?Callable = null;
        var allow_list: std.ArrayList([]const u8) = .empty;
        var allow_owned: std.ArrayList([]u8) = .empty;
        defer {
            for (allow_owned.items) |s| allocator.free(s);
            allow_owned.deinit(allocator);
            allow_list.deinit(allocator);
        }
        const rep = Builtins.arg(args, 1);
        var has_allow = false;
        if (rep == .callable) {
            replacer_fn = rep.callable;
        } else if (rep == .collection and rep.collection.kind == .array) {
            has_allow = true;
            for (rep.collection.items) |item| {
                var num_buf: [64]u8 = undefined;
                const key_slice: []const u8 = switch (item) {
                    .str => |s| s.bytes,
                    .num => Builtins.asText(item, &num_buf),
                    else => continue,
                };
                var dup = false;
                for (allow_list.items) |existing| {
                    if (std.mem.eql(u8, existing, key_slice)) {
                        dup = true;
                        break;
                    }
                }
                if (dup) continue;
                const owned = allocator.dupe(u8, key_slice) catch @panic("out of memory");
                allow_owned.append(allocator, owned) catch @panic("out of memory");
                allow_list.append(allocator, owned) catch @panic("out of memory");
            }
        }

        var out_buf: std.Io.Writer.Allocating = .init(allocator);
        defer out_buf.deinit();
        var ser: Serializer = .{
            .writer = &out_buf.writer,
            .gap = gap,
            .replacer_fn = replacer_fn,
            .property_list = if (has_allow) allow_list.items else null,
        };
        defer ser.deinit();

        const root = ser.prepareValue("", Builtins.arg(args, 0)) orelse return .undef;
        defer root.drop();
        if (Serializer.isOmitted(root)) return .undef;
        if (!ser.writeValue(root)) return .undef;
        return String.adopt(out_buf.toOwnedSlice() catch @panic("out of memory"));
    }

    fn isJsonSpace(b: u8) bool {
        return b == ' ' or b == '\t' or b == '\r' or b == '\n';
    }
    fn isRawJsonObj(v: V) bool {
        if (v != .collection or v.collection.kind != .object) return false;
        const tag = v.collection.lookup("\x00tag") orelse return false;
        return tag.* == .str and std.mem.eql(u8, tag.str.bytes, "RawJSON");
    }
    fn isRawJSON(args: []const V) V {
        defer Builtins.release(args);
        return boolean(isRawJsonObj(Builtins.arg(args, 0)));
    }
    fn rawJSON(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (comptime feat.symbol) if (a0 == .collection and a0.collection.kind == .symbol)
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
        const ok_col = a0 != .collection or ((comptime feat.bigint) and a0.collection.kind == .bigint) or ((comptime feat.binary) and a0.collection.kind == .bytes);
        if (a0 == .callable or !ok_col) return Flow.throwError("SyntaxError", "Invalid raw JSON");
        const s_v = if (a0 == .str) a0.read() else NumberBuiltin.stringCall(&.{a0.read()});
        const bytes = s_v.str.bytes;
        if (bytes.len == 0 or isJsonSpace(bytes[0]) or isJsonSpace(bytes[bytes.len - 1])) {
            s_v.drop();
            return Flow.throwError("SyntaxError", "Invalid raw JSON");
        }
        const parsed = std.json.parseFromSlice(std.json.Value, allocator, bytes, .{ .parse_numbers = false }) catch |err| {
            s_v.drop();
            if (err == error.OutOfMemory) @panic("out of memory");
            return Flow.throwError("SyntaxError", "Invalid raw JSON");
        };
        defer parsed.deinit();
        if (parsed.value == .object or parsed.value == .array) {
            s_v.drop();
            return Flow.throwError("SyntaxError", "Invalid raw JSON");
        }
        const obj = Collection.make(false, &.{ str("\x00tag"), str("RawJSON"), str("\x00proto"), .nil, str("rawJSON"), s_v });
        obj.collection.is_frozen = true;
        obj.collection.is_sealed = true;
        obj.collection.is_extensible = false;
        return obj;
    }
};
