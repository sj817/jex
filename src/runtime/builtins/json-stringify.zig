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
        stack_buf: [max_depth]u64 = undefined,
        stack_len: usize = 0,
        indent_depth: usize = 0,
        out_ascii: bool = true,

        fn deinit(self: *Serializer) void {
            self.out.deinit(allocator);
        }
        inline fn putByte(self: *Serializer, b: u8) void {
            self.out.append(allocator, b) catch @panic("out of memory");
        }
        inline fn putSlice(self: *Serializer, s: []const u8) void {
            self.out.appendSlice(allocator, s) catch @panic("out of memory");
        }
        inline fn isOmitted(v: V) bool {
            return v.isUndef() or v.isCall() or (v.isCol() and (v.asCol().is_class or v.asCol().kind == .symbol or (if (comptime feat.proxy) v.asCol().kind == .proxy and v.asCol().data.proxy.?.is_callable else false)));
        }
        fn writeIndent(self: *Serializer) void {
            if (self.gap.len == 0) return;
            self.putByte('\n');
            for (0..self.indent_depth) |_| self.putSlice(self.gap);
        }
        const esc_lut: [256]u8 = blk: {
            var t: [256]u8 = @splat(0);
            for (0..0x20) |c| t[c] = 1;
            t['"'], t['\\'], t[0x08], t[0x0C], t['\n'], t['\r'], t['\t'] = .{ '"', '\\', 'b', 'f', 'n', 'r', 't' };
            break :blk t;
        };
        fn writeEscapedTail(self: *Serializer, s: []const u8, first_esc: usize) void {
            var i: usize, var start: usize = .{ first_esc, 0 };
            const v_sp: @Vector(16, u8), const v_q: @Vector(16, u8), const v_bs: @Vector(16, u8), const v_hi: @Vector(16, u8) = .{ @splat(0x20), @splat('"'), @splat('\\'), @splat(0x80) };
            while (i < s.len) {
                while (i + 16 <= s.len) : (i += 16) {
                    const chunk: @Vector(16, u8) = s[i..][0..16].*;
                    if (self.out_ascii and @as(u16, @bitCast(chunk >= v_hi)) != 0) self.out_ascii = false;
                    const hit: u16 = @bitCast((chunk < v_sp) | (chunk == v_q) | (chunk == v_bs));
                    if (hit != 0) {
                        i += @ctz(hit);
                        break;
                    }
                }
                if (i >= s.len) break;
                const b = s[i];
                if (b >= 0x80) self.out_ascii = false;
                const e = esc_lut[b];
                if (e == 0) i += 1;
                if (e == 0) continue;
                if (i > start) self.putSlice(s[start..i]);
                if (e != 1) self.putSlice(&.{ '\\', e }) else self.putSlice(&.{ '\\', 'u', '0', '0', "0123456789abcdef"[b >> 4], "0123456789abcdef"[b & 0xF] });
                i += 1;
                start = i;
            }
            if (start < s.len) self.putSlice(s[start..]);
            self.putByte('"');
        }

        fn writeString(self: *Serializer, s: []const u8) void {
            self.out.ensureUnusedCapacity(allocator, s.len + 2) catch @panic("out of memory");
            self.out.appendAssumeCapacity('"');
            var i: usize = 0;
            const v_sp: @Vector(16, u8), const v_q: @Vector(16, u8), const v_bs: @Vector(16, u8), const v_hi: @Vector(16, u8) = .{ @splat(0x20), @splat('"'), @splat('\\'), @splat(0x80) };
            while (i + 16 <= s.len) : (i += 16) {
                const chunk: @Vector(16, u8) = s[i..][0..16].*;
                if (self.out_ascii and @as(u16, @bitCast(chunk >= v_hi)) != 0) self.out_ascii = false;
                const hit: u16 = @bitCast((chunk < v_sp) | (chunk == v_q) | (chunk == v_bs));
                if (hit != 0) return self.writeEscapedTail(s, i + @ctz(hit));
            }
            while (i < s.len) : (i += 1) {
                const b = s[i];
                if (b >= 0x80) self.out_ascii = false;
                if (b < 0x20 or b == '"' or b == '\\') return self.writeEscapedTail(s, i);
            }
            self.out.appendSliceAssumeCapacity(s);
            self.out.appendAssumeCapacity('"');
        }
        inline fn writeI32Assume(self: *Serializer, iv: i32) void {
            if (iv >= 0 and iv <= 99999) return JsonBuiltin.writeSmallU32Assume(&self.out, @intCast(iv));
            var buf: [16]u8 = undefined;
            self.out.appendSliceAssumeCapacity(String.formatI32(iv, &buf));
        }
        inline fn writeNumFast(self: *Serializer, n: f64, val: V, comptime checked: bool) void {
            if (n >= -2147483648.0 and n <= 2147483647.0) {
                const iv: i32 = @intFromFloat(n);
                if (@as(f64, @floatFromInt(iv)) == n) {
                    if (comptime !checked) self.out.ensureUnusedCapacity(allocator, 12) catch @panic("out of memory");
                    return self.writeI32Assume(iv);
                }
            }
            if (!std.math.isFinite(n)) return self.putSlice("null");
            if (n >= -9007199254740991.0 and n <= 9007199254740991.0 and @trunc(n) == n) {
                var tmp: [24]u8 = undefined;
                return self.putSlice(NumberConv.formatUint(@intFromFloat(@abs(n)), &tmp, n < 0));
            }
            var buf: [64]u8 = undefined;
            self.putSlice(val.text(&buf));
        }

        fn writePrimitive(self: *Serializer, val: V) void {
            switch (val.view()) {
                .nil => self.putSlice("null"),
                .boolean => |b| self.putSlice(if (b) "true" else "false"),
                .str => |s| self.writeString(s.bytes),
                .num => |n| self.writeNumFast(n, val, false),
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
            var c: ?usize = slot;
            while (c) |id| : (c = Class.table[id].parent) if (Class.find(id, .method, "toJSON") != null) return true;
            return false;
        }

        inline fn needsPrepare(self: *const Serializer, v: V) bool {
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
                .bytes => if (comptime feat.binary) {
                    if (current.asCol().data.bytes.?.is_buffer) current.replace(BufferBuiltin.toJson(current.asCol().data.bytes.?));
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

        inline fn pushAncestor(self: *Serializer, id: u64) bool {
            return JsonBuiltin.pushAncestor(&self.stack_buf, &self.stack_len, id);
        }

        const isSimplePlainObject = JsonBuiltin.isSimplePlainObject;

        fn writeUnprepared(self: *Serializer, val: V) bool {
            if (!val.isCol()) return blk: {
                self.writePrimitive(val);
                break :blk true;
            };
            const hold = if (use_arc) val.read() else val;
            defer if (use_arc) hold.drop();
            return self.writeValue(hold);
        }

        inline fn colNeedsPrepare(c: *Collection) bool {
            return switch (c.kind) {
                .array => false,
                .object => !c.is_class and (c.lookup("toJSON") != null or (c.class_id != null and findClassToJson(c.class_id.?))),
                .date, .url, .x509_cert => true,
                .bytes => if (comptime feat.binary) c.data.bytes.?.is_buffer else false,
                else => false,
            };
        }

        inline fn putCachedPrefix(self: *Serializer, pfx: []const u8, wrote_any: *bool) void {
            const slice = if (wrote_any.*) pfx else pfx[1..];
            if (self.out.capacity - self.out.items.len < slice.len + 48) self.out.ensureUnusedCapacity(allocator, slice.len + 128) catch @panic("out of memory");
            self.out.appendSliceAssumeCapacity(slice);
            wrote_any.* = true;
        }
        fn writeObjectCached(self: *Serializer, c: *Collection, ser_entry: *const ShapeSerEntry) bool {
            if (!ser_entry.is_ascii) self.out_ascii = false;
            const need_cap: usize = @max(640, c.items.len * 64 + 64);
            if (self.out.capacity - self.out.items.len < need_cap) self.out.ensureUnusedCapacity(allocator, need_cap) catch @panic("out of memory");
            self.out.appendAssumeCapacity('{');
            var wrote_any = false;
            for (c.items, 0..) |raw, k| {
                if (!raw.isCol()) {
                    if (raw.isUndef() or raw.isCall()) continue;
                    self.putCachedPrefix(ser_entry.prefix(k), &wrote_any);
                    self.writePrimitiveFast(raw);
                    continue;
                }
                if (isOmitted(raw)) continue;
                const pfx = ser_entry.prefix(k);
                const rc = raw.asCol();
                if (rc.kind == .object and !rc.is_class and !rc.is_error and !rc.has_accessor and !rc.has_proto and rc.class_id == null and rc.isDense() and rc.shape_id != ShapeTable.dict_shape and rc.items.len <= ShapeTable.max_dense_props) {
                    const sub = lookupShapeSer(rc.shape_id, rc.items.len);
                    if (sub.no_to_json) {
                        self.putCachedPrefix(pfx, &wrote_any);
                        if (sub.is_simple and sub.has_prefixes) {
                            if (!self.pushAncestor(rc.id)) return false;
                            defer self.stack_len -= 1;
                            if (!self.writeObjectCached(rc, sub)) return false;
                        } else if (!self.writeObject(rc)) return false;
                        continue;
                    }
                }
                if (!colNeedsPrepare(rc)) {
                    self.putCachedPrefix(pfx, &wrote_any);
                    if (rc.kind == .array and !self.writeArray(rc)) return false;
                    if (rc.kind != .array and !self.writeValue(raw)) return false;
                } else if (!self.writePreparedField(pfx[2 .. pfx.len - 2], raw, &wrote_any)) return false;
            }
            self.putByte('}');
            return true;
        }

        inline fn writeShortStr(self: *Serializer, s: String) void {
            const b, const ka = .{ s.bytes, String.isAsciiKnown(s) or s.ascii_lit };
            self.out.appendAssumeCapacity('"');
            for (b, 0..) |ch, i| {
                if (!ka and ch >= 0x80) self.out_ascii = false;
                if (ch >= 0x20 and ch != '"' and ch != '\\') continue;
                if (i > 0) self.out.appendSliceAssumeCapacity(b[0..i]);
                for (b[i..]) |c| {
                    if (!ka and c >= 0x80) self.out_ascii = false;
                    const e = esc_lut[c];
                    if (e == 0) self.out.appendAssumeCapacity(c) else if (e != 1) self.out.appendSliceAssumeCapacity(&.{ '\\', e }) else self.out.appendSliceAssumeCapacity(&.{ '\\', 'u', '0', '0', "0123456789abcdef"[c >> 4], "0123456789abcdef"[c & 0xF] });
                }
                return self.out.appendAssumeCapacity('"');
            }
            self.out.appendSliceAssumeCapacity(b);
            self.out.appendAssumeCapacity('"');
        }
        inline fn writePrimitiveFast(self: *Serializer, val: V) void {
            switch (val.view()) {
                .nil => self.out.appendSliceAssumeCapacity("null"),
                .boolean => |b| self.out.appendSliceAssumeCapacity(if (b) "true" else "false"),
                .str => |s| if (s.bytes.len < 48 and self.out.capacity - self.out.items.len >= s.bytes.len * 6 + 2) self.writeShortStr(s) else self.writeString(s.bytes),
                .num => |n| self.writeNumFast(n, val, true),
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
            defer self.stack_len -= 1;
            const len = c.items.len;
            if (len > 0 and self.gap.len == 0) self.out.ensureUnusedCapacity(allocator, @min(len * 64 + 2, 4 << 20)) catch @panic("out of memory");

            const dense_fast = self.gap.len == 0 and self.replacer_fn == null;
            self.putByte('[');
            self.indent_depth += 1;
            for (c.items, 0..) |raw_elem, idx| {
                if (idx > 0) self.putByte(',');
                if (dense_fast and !raw_elem.isCol()) {
                    if (raw_elem.isUndef() or raw_elem.isCall()) self.putSlice("null") else {
                        if (self.out.capacity - self.out.items.len < 40) self.out.ensureUnusedCapacity(allocator, 128) catch @panic("out of memory");
                        self.writePrimitiveFast(raw_elem);
                    }
                    continue;
                }
                if (self.gap.len > 0) self.writeIndent();
                if (!self.needsPrepare(raw_elem)) {
                    if (isOmitted(raw_elem)) self.putSlice("null") else if (!self.writeUnprepared(raw_elem)) return false;
                    continue;
                }
                var idx_buf: [32]u8 = undefined;
                const elem = self.prepareValue(std.fmt.bufPrint(&idx_buf, "{d}", .{idx}) catch unreachable, raw_elem) orelse return false;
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
            const raw_val = LangOps.readOwnProp(V.makeCol(c), key) orelse return true;
            defer raw_val.drop();
            return pending == null and self.writePreparedField(key, raw_val, wrote_any);
        }

        fn writeObject(self: *Serializer, c: *Collection) bool {
            if (!self.pushAncestor(c.id)) return false;
            defer self.stack_len -= 1;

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
                defer allocator.free(keys);
                defer Builtins.release(keys);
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
            if (self.property_list) |allow| {
                for (allow) |a| if (std.mem.eql(u8, a, key)) return self.writePreparedField(key, raw, wrote_any);
                return true;
            }
            return self.writePreparedField(key, raw, wrote_any);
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
            defer self.stack_len -= 1;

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
                    tmp.asCol().pushItem(ProxyOps.trapGet(val, num(@floatFromInt(i)), val));
                    if (pending != null) return false;
                }

                return self.writeArray(tmp.asCol());
            }

            const kv = Objects.objectEnum(.keys, &.{val.read()});
            defer kv.drop();
            if (pending != null) return false;
            const tmp = Collection.make(false, &.{});
            defer tmp.drop();
            for (kv.asCol().items) |k| tmp.asCol().appendPair(k.read(), Flow.checked(ProxyOps.trapGet(val, k, val)) orelse return false);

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
                    .object => if (isRawJsonObj(val)) {
                        const raw_s = c.lookup("rawJSON").?.asStr();
                        if (self.out_ascii and !String.isAscii(raw_s)) self.out_ascii = false;
                        self.putSlice(raw_s.bytes);
                    } else return self.writeObject(c),
                    .proxy => return if (comptime feat.proxy) self.writeProxy(val) else unreachable,
                    .bytes, .typed_array => return if (comptime feat.binary) self.writeBinaryObject(c) else unreachable,
                },
                .undef, .callable => unreachable,
            }

            return true;
        }
    };
};
