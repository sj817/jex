// Native JSON.parse and JSON.stringify with JS semantics.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const JsonParse = _zls.JsonParse;
const LangOps = _zls.LangOps;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const JsonBuiltin = struct {
    const max_depth: usize = 512;
    const ParseErr = JsonParse.ParseErr;
    const parseSlice = JsonParse.parseSlice;
    const parseStatic = JsonParse.parseStatic;
    const parse = JsonParse.parse;
    const Serializer = struct {
        out: std.ArrayList(u8) = .empty,
        gap: []const u8,
        replacer_fn: ?Callable = null,
        property_list: ?[]const []const u8 = null,
        stack: std.ArrayList(u64) = .empty,
        indent_depth: usize = 0,
        fn deinit(self: *Serializer) void {
            self.out.deinit(allocator);
            self.stack.deinit(allocator);
        }
        inline fn putByte(self: *Serializer, b: u8) void {
            self.out.append(allocator, b) catch @panic("out of memory");
        }
        inline fn putSlice(self: *Serializer, s: []const u8) void {
            self.out.appendSlice(allocator, s) catch @panic("out of memory");
        }
        fn isOmitted(v: V) bool {
            if (v == .undef or v == .callable) return true;
            return v == .collection and (v.collection.is_class or v.collection.kind == .symbol or (if (comptime feat.proxy) v.collection.kind == .proxy and v.collection.data.proxy.?.is_callable else false));
        }
        fn writeIndent(self: *Serializer) void {
            if (self.gap.len == 0) return;
            self.putByte('\n');
            for (0..self.indent_depth) |_| self.putSlice(self.gap);
        }
        fn writeString(self: *Serializer, s: []const u8) void {
            self.out.ensureUnusedCapacity(allocator, s.len + 2) catch @panic("out of memory");
            self.out.appendAssumeCapacity('"');
            var i: usize = 0;
            const lo: u64 = 0x0101010101010101;
            while (i + 8 <= s.len) : (i += 8) {
                const w = std.mem.readInt(u64, s[i..][0..8], .little);
                if ((((w -% (0x20 * lo)) & ~w) | (((w ^ (0x22 * lo)) -% lo) & ~(w ^ (0x22 * lo))) | (((w ^ (0x5c * lo)) -% lo) & ~(w ^ (0x5c * lo)))) & 0x8080808080808080 != 0) break;
            }
            var start: usize = 0;
            while (i < s.len) : (i += 1) {
                const b = s[i];
                if (b >= 0x20 and b != '"' and b != '\\') continue;
                if (i > start) self.putSlice(s[start..i]);
                if (std.mem.indexOfScalar(u8, "\"\\\x08\x0C\n\r\t", b)) |idx| self.putSlice(&.{ '\\', "\"\\bfnrt"[idx] }) else self.putSlice(&.{ '\\', 'u', '0', '0', "0123456789abcdef"[b >> 4], "0123456789abcdef"[b & 0xF] });
                start = i + 1;
            }
            if (start == 0) self.out.appendSliceAssumeCapacity(s) else if (start < s.len) self.putSlice(s[start..]);
            self.putByte('"');
        }
        fn writePrimitive(self: *Serializer, val: V) void {
            switch (val) {
                .nil => self.putSlice("null"),
                .boolean => |b| self.putSlice(if (b) "true" else "false"),
                .str => |s| self.writeString(s.bytes),
                .num => |n| {
                    if (!std.math.isFinite(n)) return self.putSlice("null");
                    if (n == 0) return self.putByte('0');
                    if (n >= -9007199254740991.0 and n <= 9007199254740991.0 and @trunc(n) == n) {
                        var tmp: [24]u8 = undefined;
                        return self.putSlice(std.fmt.bufPrint(&tmp, "{d}", .{@as(i64, @intFromFloat(n))}) catch unreachable);
                    }
                    var buf: [64]u8 = undefined;
                    self.putSlice(val.text(&buf));
                },
                else => unreachable,
            }
        }
        fn writeKeyPrefix(self: *Serializer, key: []const u8, wrote_any: *bool) void {
            if (wrote_any.*) self.putByte(',');
            wrote_any.* = true;
            if (self.gap.len > 0) self.writeIndent();
            self.writeString(key);
            self.putSlice(if (self.gap.len > 0) ": " else ":");
        }
        fn findClassToJson(slot: usize) bool {
            var cursor: ?usize = slot;
            while (cursor) |id| : (cursor = Class.table[id].parent) {
                if (Class.find(id, .method, "toJSON") != null) return true;
            }
            return false;
        }
        fn needsPrepare(self: *const Serializer, v: V) bool {
            if (self.replacer_fn != null) return true;
            if (v != .collection) return false;
            const c = v.collection;
            return switch (c.kind) {
                .date, .url, .x509_cert => true,
                .bytes => if (comptime feat.binary) c.data.bytes.?.is_buffer else false,
                .object => !c.is_class and (c.lookup("toJSON") != null or (c.class_id != null and findClassToJson(c.class_id.?))),
                else => false,
            };
        }
        fn prepareValue(self: *Serializer, key: []const u8, raw: V) ?V {
            var current = raw.read();
            if (current == .collection) switch (current.collection.kind) {
                .date => if (comptime feat.date) current.replace(DateBuiltin.toJson(current.collection.data.time_ms)),
                .url => if (comptime feat.url) current.replace(UrlBuiltin.toJson(current.collection.data.url.?)),
                .bytes => if (comptime feat.binary) if (current.collection.data.bytes.?.is_buffer) current.replace(BufferBuiltin.toJson(current.collection.data.bytes.?)),
                .x509_cert => if (comptime feat.crypto_asym) current.replace(String.adopt(NodeCryptoAsym.encodePem("CERTIFICATE", current.collection.data.x509_cert.?.der))),
                else => {},
            };
            if (current == .collection and current.collection.kind == .object and !current.collection.is_class) {
                if (current.collection.lookup("toJSON")) |slot| {
                    if (slot.* == .callable) {
                        const fn_v = CallableProps.rehydrateOwner(slot.*, current);
                        defer fn_v.drop();
                        const next = fn_v.callable.callWithReceiver(current, &.{String.copy(key)});
                        current.drop();
                        current = Flow.checked(next) orelse return null;
                    }
                } else if (current.collection.class_id) |cid| if (findClassToJson(cid)) {
                    current = Flow.checked(Class.call("toJSON", cid, current, &.{String.copy(key)})) orelse return null;
                };
            }
            if (self.replacer_fn) |rf| {
                const key_v = String.copy(key);
                defer key_v.drop();
                const next = rf.callback(&.{ key_v, current });
                current.drop();
                current = Flow.checked(next) orelse return null;
            }
            return current;
        }
        fn pushAncestor(self: *Serializer, id: u64) bool {
            for (self.stack.items) |active_id| if (active_id == id) return Flow.throwError("TypeError", "Converting circular structure to JSON") != .undef;
            if (self.stack.items.len >= max_depth) return Flow.throwError("RangeError", "Maximum JSON depth exceeded") != .undef;
            self.stack.append(allocator, id) catch @panic("out of memory");
            return true;
        }
        fn isSimplePlainObject(c: *const Collection) bool {
            if (c.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                if (ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]) != c.items.len) return false;
                for (kbuf[0..c.items.len]) |kv| {
                    const kb = kv.str.bytes;
                    if (kb.len > 0 and (kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null))) return false;
                }
                return true;
            }
            var i: usize = 0;
            while (i < c.items.len) : (i += 2) {
                if (c.items[i] != .str) return false;
                const kb = c.items[i].str.bytes;
                if (kb.len > 0 and (kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null))) return false;
            }
            return true;
        }
        fn writeUnprepared(self: *Serializer, val: V) bool {
            if (val != .collection) {
                self.writePrimitive(val);
                return true;
            }
            const hold = if (use_arc) val.read() else val;
            defer if (use_arc) hold.drop();
            return self.writeValue(hold);
        }
        fn writeObjectFast(self: *Serializer, c: *Collection) bool {
            self.putByte('{');
            var wrote_any = false;
            if (c.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                _ = ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]);
                for (c.items, 0..) |raw, k| {
                    if (isOmitted(raw)) continue;
                    if (!self.needsPrepare(raw)) {
                        self.writeKeyPrefix(kbuf[k].str.bytes, &wrote_any);
                        if (!self.writeUnprepared(raw)) return false;
                    } else if (!self.writePreparedField(kbuf[k].str.bytes, raw, &wrote_any)) return false;
                }
                self.putByte('}');
                return true;
            }
            var i: usize = 0;
            while (i < c.items.len) : (i += 2) {
                const raw = c.items[i + 1];
                if (isOmitted(raw)) continue;
                if (!self.needsPrepare(raw)) {
                    self.writeKeyPrefix(c.items[i].str.bytes, &wrote_any);
                    if (!self.writeUnprepared(raw)) return false;
                } else {
                    const key_v = c.items[i].read();
                    defer key_v.drop();
                    if (!self.writePreparedField(key_v.str.bytes, raw, &wrote_any)) return false;
                }
            }
            self.putByte('}');
            return true;
        }
        fn writeArray(self: *Serializer, c: *Collection) bool {
            if (!self.pushAncestor(c.id)) return false;
            defer _ = self.stack.pop();
            const len = c.items.len;
            if (len > 0 and self.gap.len == 0) self.out.ensureUnusedCapacity(allocator, @min(len * 64 + 2, 1 << 20)) catch @panic("out of memory");
            self.putByte('[');
            self.indent_depth += 1;
            for (0..len) |i| {
                if (i > 0) self.putByte(',');
                if (self.gap.len > 0) self.writeIndent();
                const raw_elem: V = if (i < c.items.len) c.items[i] else .undef;
                if (!self.needsPrepare(raw_elem)) {
                    if (isOmitted(raw_elem)) self.putSlice("null") else if (!self.writeUnprepared(raw_elem)) return false;
                    continue;
                }
                var idx_buf: [32]u8 = undefined;
                const elem = self.prepareValue(std.fmt.bufPrint(&idx_buf, "{d}", .{i}) catch unreachable, raw_elem) orelse return false;
                defer elem.drop();
                if (isOmitted(elem)) self.putSlice("null") else if (!self.writeValue(elem)) return false;
            }
            self.indent_depth -= 1;
            if (len > 0 and self.gap.len > 0) self.writeIndent();
            self.putByte(']');
            return true;
        }
        fn writePreparedField(self: *Serializer, key: []const u8, raw_val: V, wrote_any: *bool) bool {
            const prop = self.prepareValue(key, raw_val) orelse return false;
            defer prop.drop();
            if (isOmitted(prop)) return true;
            self.writeKeyPrefix(key, wrote_any);
            return self.writeValue(prop);
        }
        fn writeObjectField(self: *Serializer, c: *Collection, key: []const u8, wrote_any: *bool) bool {
            const raw_val = LangOps.readOwnProp(.{ .collection = c }, key) orelse return true;
            defer raw_val.drop();
            return pending == null and self.writePreparedField(key, raw_val, wrote_any);
        }
        fn writeObject(self: *Serializer, c: *Collection) bool {
            if (!self.pushAncestor(c.id)) return false;
            defer _ = self.stack.pop();
            if (!c.is_error and !c.has_accessor and self.property_list == null and self.replacer_fn == null and self.gap.len == 0 and isSimplePlainObject(c))
                return self.writeObjectFast(c);
            self.putByte('{');
            self.indent_depth += 1;
            var wrote_any = false;
            if (self.property_list) |allow| {
                for (allow) |key| if (!LangOps.isErrorHiddenKey(c, key) and !self.writeObjectField(c, key, &wrote_any)) return false;
            } else {
                const keys = Objects.ownVisibleKeys(c, c.is_error);
                defer {
                    Builtins.release(keys);
                    allocator.free(keys);
                }
                for (keys) |key_v| if (!self.writeObjectField(c, key_v.str.bytes, &wrote_any)) return false;
            }
            self.indent_depth -= 1;
            if (wrote_any) self.writeIndent();
            self.putByte('}');
            return true;
        }
        fn writeIndexedField(self: *Serializer, i: usize, raw: V, wrote_any: *bool) bool {
            var kbuf: [32]u8 = undefined;
            const key = std.fmt.bufPrint(&kbuf, "{d}", .{i}) catch unreachable;
            if (self.property_list) |allow| for (allow) |a| {
                if (std.mem.eql(u8, a, key)) return self.writePreparedField(key, raw, wrote_any);
            } else return self.writePreparedField(key, raw, wrote_any);
            return true;
        }
        fn writeBinaryObject(self: *Serializer, c: *Collection) bool {
            self.putByte('{');
            self.indent_depth += 1;
            var wrote_any = false;
            const len = if (c.kind == .bytes) c.data.bytes.?.slice().len else c.data.typed_array.?.len;
            for (0..len) |i| {
                const elem = if (c.kind == .bytes) num(@floatFromInt(c.data.bytes.?.slice()[i])) else if (BigIntTypedArray.isBigIntKind(c.data.typed_array.?.elem_kind)) BigIntTypedArray.readElemV(c.data.typed_array.?, i) else num(c.data.typed_array.?.getElem(i));
                defer elem.drop();
                if (!self.writeIndexedField(i, elem, &wrote_any)) return false;
            }
            self.indent_depth -= 1;
            if (wrote_any) self.writeIndent();
            self.putByte('}');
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
                const tmp = Collection.make(true, &.{});
                defer tmp.drop();
                for (0..n) |i| {
                    const elem = ProxyOps.trapGet(val, num(@floatFromInt(i)), val);
                    tmp.collection.pushItem(elem);
                    if (pending != null) return false;
                }
                return self.writeArray(tmp.collection);
            }
            const kv = Objects.objectEnum(.keys, &.{val.read()});
            defer kv.drop();
            if (pending != null) return false;
            const tmp = Collection.make(false, &.{});
            defer tmp.drop();
            for (kv.collection.items) |k| {
                const v = Flow.checked(ProxyOps.trapGet(val, k, val)) orelse return false;
                tmp.collection.appendPair(k.read(), v);
            }
            return self.writeObject(tmp.collection);
        }
        fn writeValue(self: *Serializer, val: V) bool {
            switch (val) {
                .nil, .boolean, .num, .str => self.writePrimitive(val),
                .collection => |c| switch (c.kind) {
                    .bigint => return if (Flow.throwError("TypeError", "Do not know how to serialize a BigInt") == .undef) false else false,
                    .symbol => unreachable,
                    .map, .set, .weak_map, .weak_set, .iterator, .date, .regexp, .promise, .async_frame, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params, .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => self.putSlice("{}"),
                    .array => return self.writeArray(c),
                    .object => if (isRawJsonObj(val)) self.putSlice(c.lookup("rawJSON").?.str.bytes) else return self.writeObject(c),
                    .proxy => return if (comptime feat.proxy) self.writeProxy(val) else unreachable,
                    .bytes, .typed_array => return if (comptime feat.binary) self.writeBinaryObject(c) else unreachable,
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
        if (space == .num and !std.math.isNan(space.num) and space.num >= 1) {
            gap = "          "[0..if (space.num >= 10) @as(usize, 10) else @intFromFloat(@trunc(space.num))];
        } else if (space == .str and space.str.bytes.len > 0) {
            if (Builtins.isAscii(space.str.bytes)) {
                gap = space.str.bytes[0..@min(space.str.bytes.len, 10)];
            } else {
                const units = Builtins.units(space.str.bytes);
                defer allocator.free(units);
                gap_owned = std.unicode.utf16LeToUtf8Alloc(allocator, units[0..@min(units.len, 10)]) catch fail("isolated UTF-16 surrogate");
                gap = gap_owned.?;
            }
        }
        var replacer_fn: ?Callable = null;
        var allow_list: std.ArrayList([]const u8) = .empty;
        defer {
            for (allow_list.items) |s| allocator.free(s);
            allow_list.deinit(allocator);
        }
        const rep = Builtins.arg(args, 1);
        const has_allow = rep == .collection and rep.collection.kind == .array;
        if (rep == .callable) replacer_fn = rep.callable else if (has_allow) {
            items_loop: for (rep.collection.items) |item| {
                var num_buf: [64]u8 = undefined;
                const key_slice = if (item == .str) item.str.bytes else if (item == .num) Builtins.asText(item, &num_buf) else continue;
                for (allow_list.items) |ex| if (std.mem.eql(u8, ex, key_slice)) continue :items_loop;
                allow_list.append(allocator, allocator.dupe(u8, key_slice) catch @panic("out of memory")) catch @panic("out of memory");
            }
        }
        var ser: Serializer = .{ .gap = gap, .replacer_fn = replacer_fn, .property_list = if (has_allow) allow_list.items else null };
        defer ser.deinit();
        const arg0 = Builtins.arg(args, 0);
        const prep = ser.needsPrepare(arg0);
        const root = if (prep) (ser.prepareValue("", arg0) orelse return .undef) else arg0;
        defer if (prep) root.drop();
        if (Serializer.isOmitted(root)) return .undef;
        if (root == .collection) ser.out.ensureTotalCapacity(allocator, 128) catch @panic("out of memory");
        if (!ser.writeValue(root)) return .undef;
        return if (ser.out.items.len <= 1) String.copy(ser.out.items) else String.adopt(ser.out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn isRawJsonObj(v: V) bool {
        if (v != .collection or v.collection.kind != .object or !v.collection.is_frozen or !v.collection.has_proto) return false;
        const tag = v.collection.lookup("\x00tag") orelse return false;
        return tag.* == .str and std.mem.eql(u8, tag.str.bytes, "RawJSON");
    }
    fn isRawJSON(args: []const V) V {
        defer Builtins.release(args);
        return boolean(isRawJsonObj(Builtins.arg(args, 0)));
    }
    fn isValidRawPrimitive(bytes: []const u8) bool {
        var sc = std.json.Scanner.initCompleteInput(allocator, bytes);
        defer sc.deinit();
        const kind = sc.peekNextTokenType() catch return false;
        if (kind == .object_begin or kind == .array_begin or kind == .end_of_document) return false;
        sc.skipValue() catch |e| return if (e == error.OutOfMemory) @panic("out of memory") else false;
        const tail = sc.next() catch |e| return if (e == error.OutOfMemory) @panic("out of memory") else false;
        return tail == .end_of_document;
    }
    fn rawJSON(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (comptime feat.symbol) if (a0 == .collection and a0.collection.kind == .symbol) return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
        const ok_col = a0 != .collection or ((comptime feat.bigint) and a0.collection.kind == .bigint) or ((comptime feat.binary) and a0.collection.kind == .bytes);
        if (a0 == .callable or !ok_col) return Flow.throwError("SyntaxError", "Invalid raw JSON");
        const s_v = if (a0 == .str) a0.read() else NumberBuiltin.stringCall(&.{a0.read()});
        const bytes = s_v.str.bytes;
        if (bytes.len == 0 or std.mem.indexOfScalar(u8, " \t\r\n", bytes[0]) != null or std.mem.indexOfScalar(u8, " \t\r\n", bytes[bytes.len - 1]) != null or !isValidRawPrimitive(bytes)) {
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
