// JSON.stringify serializer helper.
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
const JsonBuiltin = _zls.JsonBuiltin;
const LangOps = _zls.LangOps;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NumberConv = _zls.NumberConv;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const JsonStringify = struct {
    const isRawJsonObj = JsonBuiltin.isRawJsonObj;
    const max_depth = JsonBuiltin.max_depth;
    const ShapeSerEntry = JsonBuiltin.ShapeSerEntry;
    const lookupShapeSer = JsonBuiltin.lookupShapeSer;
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
            if (v.isUndef() or v.isCall()) return true;
            return v.isCol() and (v.asCol().is_class or v.asCol().kind == .symbol or (if (comptime feat.proxy) v.asCol().kind == .proxy and v.asCol().data.proxy.?.is_callable else false));
        }
        fn writeIndent(self: *Serializer) void {
            if (self.gap.len == 0) return;
            self.putByte('\n');
            for (0..self.indent_depth) |_| self.putSlice(self.gap);
        }
        fn writeEscapedTail(self: *Serializer, s: []const u8, first_esc: usize) void {
            var i: usize = first_esc;
            var start: usize = 0;
            while (i < s.len) : (i += 1) {
                const b = s[i];
                if (b >= 0x20 and b != '"' and b != '\\') continue;
                if (i > start) self.putSlice(s[start..i]);
                if (std.mem.indexOfScalar(u8, "\"\\\x08\x0C\n\r\t", b)) |idx| {
                    self.putSlice(&.{ '\\', "\"\\bfnrt"[idx] });
                } else {
                    self.putSlice(&.{ '\\', 'u', '0', '0', "0123456789abcdef"[b >> 4], "0123456789abcdef"[b & 0xF] });
                }
                start = i + 1;
            }
            if (start < s.len) self.putSlice(s[start..]);
            self.putByte('"');
        }
        fn writeString(self: *Serializer, s: []const u8) void {
            self.out.ensureUnusedCapacity(allocator, s.len + 2) catch @panic("out of memory");
            self.out.appendAssumeCapacity('"');
            var i: usize = 0;
            const v_sp: @Vector(16, u8) = @splat(0x20);
            const v_q: @Vector(16, u8) = @splat('"');
            const v_bs: @Vector(16, u8) = @splat('\\');
            while (i + 16 <= s.len) : (i += 16) {
                const chunk: @Vector(16, u8) = s[i..][0..16].*;
                const hit: u16 = @bitCast((chunk < v_sp) | (chunk == v_q) | (chunk == v_bs));
                if (hit != 0) return self.writeEscapedTail(s, i + @ctz(hit));
            }
            while (i < s.len) : (i += 1) {
                const b = s[i];
                if (b < 0x20 or b == '"' or b == '\\') return self.writeEscapedTail(s, i);
            }
            self.out.appendSliceAssumeCapacity(s);
            self.out.appendAssumeCapacity('"');
        }

        fn writePrimitive(self: *Serializer, val: V) void {
            switch (val.view()) {
                .nil => self.putSlice("null"),
                .boolean => |b| self.putSlice(if (b) "true" else "false"),
                .str => |s| self.writeString(s.bytes),
                .num => |n| {
                    if (!std.math.isFinite(n)) return self.putSlice("null");
                    if (n == 0) return self.putByte('0');
                    if (n >= -9007199254740991.0 and n <= 9007199254740991.0 and @trunc(n) == n) {
                        var tmp: [24]u8 = undefined;
                        return self.putSlice(NumberConv.formatUint(@intFromFloat(@abs(n)), &tmp, n < 0));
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
            if (!v.isCol()) return false;
            const c = v.asCol();
            return switch (c.kind) {
                .date, .url, .x509_cert => true,
                .bytes => if (comptime feat.binary) c.data.bytes.?.is_buffer else false,
                .object => !c.is_class and (c.lookup("toJSON") != null or (c.class_id != null and findClassToJson(c.class_id.?))),
                else => false,
            };
        }

        fn prepareValue(self: *Serializer, key: []const u8, raw: V) ?V {
            var current = raw.read();
            if (current.isCol()) switch (current.asCol().kind) {
                .date => if (comptime feat.date) current.replace(DateBuiltin.toJson(current.asCol().data.time_ms)),
                .url => if (comptime feat.url) current.replace(UrlBuiltin.toJson(current.asCol().data.url.?)),
                .bytes => {
                    if (comptime feat.binary) {
                        if (current.asCol().data.bytes.?.is_buffer) {
                            current.replace(BufferBuiltin.toJson(current.asCol().data.bytes.?));
                        }
                    }
                },
                .x509_cert => if (comptime feat.crypto_asym) current.replace(String.adopt(NodeCryptoAsym.encodePem("CERTIFICATE", current.asCol().data.x509_cert.?.der))),
                else => {},
            };
            if (current.isCol() and current.asCol().kind == .object and !current.asCol().is_class) {
                if (current.asCol().lookup("toJSON")) |slot| {
                    if (slot.*.isCall()) {
                        const fn_v = CallableProps.rehydrateOwner(slot.*, current);
                        defer fn_v.drop();

                        const next = fn_v.asCall().callWithReceiver(current, &.{String.copy(key)});
                        current.drop();
                        current = Flow.checked(next) orelse return null;
                    }
                } else if (current.asCol().class_id) |cid| if (findClassToJson(cid)) {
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
            for (self.stack.items) |active_id| if (active_id == id) return !Flow.throwError("TypeError", "Converting circular structure to JSON").isUndef();
            if (self.stack.items.len >= max_depth) return !Flow.throwError("RangeError", "Maximum JSON depth exceeded").isUndef();

            self.stack.append(allocator, id) catch @panic("out of memory");
            return true;
        }

        fn isSimplePlainObject(c: *const Collection) bool {
            if (c.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                if (ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]) != c.items.len) return false;
                for (kbuf[0..c.items.len]) |kv| {
                    const kb = kv.asStr().bytes;
                    if (kb.len > 0 and (kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null))) return false;
                }
                return true;
            }

            var i: usize = 0;
            while (i < c.items.len) : (i += 2) {
                if (!c.items[i].isStr()) return false;
                const kb = c.items[i].asStr().bytes;
                if (kb.len > 0 and (kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null))) return false;
            }

            return true;
        }

        fn writeUnprepared(self: *Serializer, val: V) bool {
            if (!val.isCol()) {
                self.writePrimitive(val);
                return true;
            }

            const hold = if (use_arc) val.read() else val;
            defer if (use_arc) hold.drop();

            return self.writeValue(hold);
        }

        fn writeObjectCached(self: *Serializer, c: *Collection, ser_entry: *const ShapeSerEntry) bool {
            if (self.out.capacity - self.out.items.len < 640) self.out.ensureUnusedCapacity(allocator, 640) catch @panic("out of memory");
            self.out.appendAssumeCapacity('{');
            var wrote_any = false;
            for (c.items, 0..) |raw, k| {
                if (isOmitted(raw)) continue;
                const pfx = ser_entry.prefix(k);
                if (!self.needsPrepare(raw)) {
                    const slice = if (wrote_any) pfx else pfx[1..];
                    if (self.out.capacity - self.out.items.len < slice.len + 40) self.out.ensureUnusedCapacity(allocator, slice.len + 128) catch @panic("out of memory");
                    self.out.appendSliceAssumeCapacity(slice);
                    wrote_any = true;
                    if (!raw.isCol()) {
                        self.writePrimitiveFast(raw);
                    } else if (!self.writeUnprepared(raw)) return false;
                } else if (!self.writePreparedField(pfx[2 .. pfx.len - 2], raw, &wrote_any)) return false;
            }

            if (self.out.capacity == self.out.items.len) self.out.ensureUnusedCapacity(allocator, 1) catch @panic("out of memory");
            self.out.appendAssumeCapacity('}');
            return true;
        }

        inline fn writePrimitiveFast(self: *Serializer, val: V) void {
            switch (val.view()) {
                .nil => self.out.appendSliceAssumeCapacity("null"),
                .boolean => |b| self.out.appendSliceAssumeCapacity(if (b) "true" else "false"),
                .str => |s| {
                    const b = s.bytes;
                    if (b.len < 32 and self.out.capacity - self.out.items.len >= b.len + 2) {
                        for (b) |ch| if (ch < 0x20 or ch == '"' or ch == '\\') return self.writeString(b);
                        self.out.appendAssumeCapacity('"');
                        self.out.appendSliceAssumeCapacity(b);
                        self.out.appendAssumeCapacity('"');
                    } else self.writeString(b);
                },
                .num => |n| {
                    if (n >= -9007199254740991.0 and n <= 9007199254740991.0 and @trunc(n) == n) {
                        var tmp: [24]u8 = undefined;
                        self.out.appendSliceAssumeCapacity(if (n == 0) "0" else NumberConv.formatUint(@intFromFloat(@abs(n)), &tmp, n < 0));
                    } else self.writePrimitive(val);
                },
                else => unreachable,
            }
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
                        self.writeKeyPrefix(kbuf[k].asStr().bytes, &wrote_any);
                        if (!self.writeUnprepared(raw)) return false;
                    } else if (!self.writePreparedField(kbuf[k].asStr().bytes, raw, &wrote_any)) return false;
                }

                self.putByte('}');
                return true;
            }

            var i: usize = 0;
            while (i < c.items.len) : (i += 2) {
                const raw = c.items[i + 1];
                if (isOmitted(raw)) continue;
                if (!self.needsPrepare(raw)) {
                    self.writeKeyPrefix(c.items[i].asStr().bytes, &wrote_any);
                    if (!self.writeUnprepared(raw)) return false;
                } else {
                    const key_v = c.items[i].read();
                    defer key_v.drop();

                    if (!self.writePreparedField(key_v.asStr().bytes, raw, &wrote_any)) return false;
                }
            }

            self.putByte('}');
            return true;
        }

        fn writeArray(self: *Serializer, c: *Collection) bool {
            if (!self.pushAncestor(c.id)) return false;
            defer _ = self.stack.pop();

            const len = c.items.len;
            if (len > 0 and self.gap.len == 0) self.out.ensureUnusedCapacity(allocator, @min(len * 64 + 2, 4 << 20)) catch @panic("out of memory");

            self.putByte('[');
            self.indent_depth += 1;
            for (0..len) |i| {
                if (i > 0) self.putByte(',');
                if (self.gap.len > 0) self.writeIndent();
                const raw_elem: V = if (i < c.items.len) c.items[i] else V.undef;
                if (!self.needsPrepare(raw_elem)) {
                    if (isOmitted(raw_elem)) {
                        self.putSlice("null");
                    } else if (!self.writeUnprepared(raw_elem)) return false;
                    continue;
                }

                var idx_buf: [32]u8 = undefined;
                const elem = self.prepareValue(std.fmt.bufPrint(&idx_buf, "{d}", .{i}) catch unreachable, raw_elem) orelse return false;
                defer elem.drop();

                if (isOmitted(elem)) {
                    self.putSlice("null");
                } else if (!self.writeValue(elem)) return false;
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
            const raw_val = LangOps.readOwnProp(V.makeCol(c), key) orelse return true;
            defer raw_val.drop();

            return pending == null and self.writePreparedField(key, raw_val, wrote_any);
        }

        fn writeObject(self: *Serializer, c: *Collection) bool {
            if (!self.pushAncestor(c.id)) return false;
            defer _ = self.stack.pop();

            if (!c.is_error and !c.has_accessor and self.property_list == null and self.replacer_fn == null and self.gap.len == 0) {
                if (c.isDense() and c.shape_id != ShapeTable.dict_shape and c.items.len <= ShapeTable.max_dense_props) {
                    const ser_entry = lookupShapeSer(c.shape_id, c.items.len);
                    if (ser_entry.is_simple) return if (ser_entry.has_prefixes) self.writeObjectCached(c, ser_entry) else self.writeObjectFast(c);
                } else if (isSimplePlainObject(c)) return self.writeObjectFast(c);
            }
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

                for (keys) |key_v| if (!self.writeObjectField(c, key_v.asStr().bytes, &wrote_any)) return false;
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
            if (!self.pushAncestor(val.asCol().id)) return false;
            defer _ = self.stack.pop();

            const is_arr = ProxyOps.isArray(val);
            if (pending != null) return false;
            if (is_arr.isBool() and is_arr.asBool()) {
                const lv = ProxyOps.trapGet(val, str("length"), val);
                defer lv.drop();

                if (pending != null) return false;
                const n: usize = if (lv.isNum() and std.math.isFinite(lv.asNum()) and lv.asNum() > 0) @intFromFloat(@trunc(lv.asNum())) else 0;
                const tmp = Collection.make(true, &.{});
                defer tmp.drop();

                for (0..n) |i| {
                    const elem = ProxyOps.trapGet(val, num(@floatFromInt(i)), val);
                    tmp.asCol().pushItem(elem);
                    if (pending != null) return false;
                }

                return self.writeArray(tmp.asCol());
            }

            const kv = Objects.objectEnum(.keys, &.{val.read()});
            defer kv.drop();

            if (pending != null) return false;
            const tmp = Collection.make(false, &.{});
            defer tmp.drop();

            for (kv.asCol().items) |k| {
                const v = Flow.checked(ProxyOps.trapGet(val, k, val)) orelse return false;
                tmp.asCol().appendPair(k.read(), v);
            }

            return self.writeObject(tmp.asCol());
        }

        fn writeValue(self: *Serializer, val: V) bool {
            switch (val.view()) {
                .nil, .boolean, .num, .str => self.writePrimitive(val),
                .collection => |c| switch (c.kind) {
                    .bigint => return if (Flow.throwError("TypeError", "Do not know how to serialize a BigInt").isUndef()) false else false,
                    .symbol => unreachable,
                    .map, .set, .weak_map, .weak_set, .iterator, .date, .regexp, .promise, .async_frame, .url, .search_params, .text_codec, .crypto_hash, .crypto_cipher, .console_obj, .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert, .diag_channel, .async_local, .web_socket, .message_channel, .message_port, .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir, .fs_handle, .mime_type, .mime_params, .headers, .http_request, .http_response, .http_server, .http_incoming, .http_server_res, .http_client_req, .event_emitter, .web_event, .event_target, .abort_signal, .abort_controller, .array_buffer, .data_view, .blob, .string_decoder, .child_process, .child_stream, .node_stream, .net_server, .net_socket, .net_blocklist, .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => self.putSlice("{}"),
                    .array => return self.writeArray(c),
                    .object => if (isRawJsonObj(val)) self.putSlice(c.lookup("rawJSON").?.asStr().bytes) else return self.writeObject(c),
                    .proxy => return if (comptime feat.proxy) self.writeProxy(val) else unreachable,
                    .bytes, .typed_array => return if (comptime feat.binary) self.writeBinaryObject(c) else unreachable,
                },
                .undef, .callable => unreachable,
            }

            return true;
        }
    };
};
