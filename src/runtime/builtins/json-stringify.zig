// JSON.stringify serializer helper.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const JsonBuiltin = _zls.JsonBuiltin;
const JsonFast = _zls.JsonFast;
const JsonStringifyFmt = _zls.JsonStringifyFmt;
const LangOps = _zls.LangOps;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const JsonStringify = struct {
    const isSimplePlainObject = JsonFast.isSimplePlainObject;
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

        const needsPrepare = JsonStringifyFmt.needsPrepare;
        const prepareValue = JsonStringifyFmt.prepareValue;
        const pushAncestor = JsonStringifyFmt.pushAncestor;
        const putCachedPrefix = JsonStringifyFmt.putCachedPrefix;
        const writeUnprepared = JsonStringifyFmt.writeUnprepared;
        const writeObjectCached = JsonStringifyFmt.writeObjectCached;

        fn deinit(self: *Serializer) void {
            self.out.deinit(allocator);
        }

        inline fn putByte(self: *Serializer, b: u8) void {
            self.out.append(allocator, b) catch @panic("out of memory");
        }

        inline fn putSlice(self: *Serializer, s: []const u8) void {
            self.out.appendSlice(allocator, s) catch @panic("out of memory");
        }

        inline fn isCallableProxy(c: *const Collection) bool {
            if (comptime feat.proxy) {
                return c.kind == .proxy and c.data.proxy.?.is_callable;
            }
            return false;
        }

        fn isOmitted(v: V) bool {
            return v.isUndef() or v.isCall() or
                (v.isCol() and
                    (v.asCol().is_class or v.asCol().kind == .symbol or isCallableProxy(v.asCol())));
        }

        fn writeIndent(self: *Serializer) void {
            if (self.gap.len == 0) return;
            self.putByte('\n');
            for (0..self.indent_depth) |_| self.putSlice(self.gap);
        }
        const esc_lut = JsonStringifyFmt.esc_lut;
        const writeEscapedTail = JsonStringifyFmt.writeEscapedTail;
        const writeString = JsonStringifyFmt.writeString;
        const writeI32Assume = JsonStringifyFmt.writeI32Assume;
        const writeNumFast = JsonStringifyFmt.writeNumFast;
        const writePrimitive = JsonStringifyFmt.writePrimitive;
        const writeKeyPrefix = JsonStringifyFmt.writeKeyPrefix;

        const findClassToJson = JsonStringifyFmt.findClassToJson;
        const hasToJsonOrClass = JsonStringifyFmt.hasToJsonOrClass;
        const prepare = JsonStringifyFmt.prepare;
        const writeVal = JsonStringifyFmt.writeVal;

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
                    if (e == 0) {
                        self.out.appendAssumeCapacity(c);
                    } else if (e != 1) {
                        self.out.appendSliceAssumeCapacity(&.{ '\\', e });
                    } else {
                        const hex = "0123456789abcdef";
                        const seq = [_]u8{ '\\', 'u', '0', '0', hex[c >> 4], hex[c & 0xF] };
                        self.out.appendSliceAssumeCapacity(&seq);
                    }
                }
                return self.out.appendAssumeCapacity('"');
            }
            self.out.appendSliceAssumeCapacity(b);
            self.out.appendAssumeCapacity('"');
        }

        inline fn writePrimitiveFast(self: *Serializer, val: V) void {
            switch (val.view()) {
                .nil => self.out.appendSliceAssumeCapacity("null"),
                .boolean => |b| {
                    const lit = if (b) "true" else "false";
                    self.out.appendSliceAssumeCapacity(lit);
                },
                .str => |s| {
                    if (s.bytes.len < 48 and self.out.capacity - self.out.items.len >= s.bytes.len * 6 + 2) {
                        self.writeShortStr(s);
                    } else {
                        self.writeString(s.bytes);
                    }
                },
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
            if (len > 0 and self.gap.len == 0) {
                self.out.ensureUnusedCapacity(allocator, @min(len * 64 + 2, 4 << 20)) catch
                    @panic("out of memory");
            }

            const dense_fast = self.gap.len == 0 and self.replacer_fn == null;
            var last_shape: u32 = 0;
            var last_ser_entry: ?*const ShapeSerEntry = null;
            self.putByte('[');
            self.indent_depth += 1;
            for (c.items, 0..) |raw_elem, idx| {
                if (idx > 0) self.putByte(',');
                if (dense_fast and !raw_elem.isCol()) {
                    if (raw_elem.isUndef() or raw_elem.isCall()) {
                        self.putSlice("null");
                    } else {
                        if (self.out.capacity - self.out.items.len < 40) {
                            self.out.ensureUnusedCapacity(allocator, 128) catch @panic("out of memory");
                        }
                        self.writePrimitiveFast(raw_elem);
                    }
                    continue;
                }
                if (dense_fast and self.property_list == null and raw_elem.isCol()) {
                    const rc = raw_elem.asCol();
                    if (rc.kind == .object and
                        !rc.is_class and
                        !rc.is_error and
                        !rc.has_accessor and
                        !rc.has_proto and
                        rc.class_id == null and
                        rc.isDense() and
                        rc.shape_id != ShapeTable.dict_shape and
                        rc.items.len <= ShapeTable.max_dense_props)
                    {
                        const ser_entry = if (rc.shape_id == last_shape and last_ser_entry != null)
                            last_ser_entry.?
                        else blk: {
                            const e = lookupShapeSer(rc.shape_id, rc.items.len);
                            last_shape = rc.shape_id;
                            last_ser_entry = e;
                            break :blk e;
                        };
                        if (ser_entry.is_simple and ser_entry.has_prefixes) {
                            if (!self.pushAncestor(rc.id)) return false;
                            defer self.stack_len -= 1;
                            if (!self.writeObjectCached(rc, ser_entry)) return false;
                            continue;
                        }
                    }
                }
                if (self.gap.len > 0) self.writeIndent();
                if (!self.needsPrepare(raw_elem)) {
                    if (isOmitted(raw_elem)) {
                        self.putSlice("null");
                    } else if (!self.writeUnprepared(raw_elem)) return false;
                    continue;
                }
                var idx_buf: [32]u8 = undefined;
                const elem = self.prepareValue(
                    std.fmt.bufPrint(&idx_buf, "{d}", .{idx}) catch unreachable,
                    raw_elem,
                ) orelse
                    return false;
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
            defer self.stack_len -= 1;

            if (!c.is_error and
                !c.has_accessor and
                self.property_list == null and
                self.replacer_fn == null and
                self.gap.len == 0)
            {
                if (c.isDense() and
                    c.shape_id != ShapeTable.dict_shape and
                    c.items.len <= ShapeTable.max_dense_props)
                {
                    const ser_entry = lookupShapeSer(c.shape_id, c.items.len);
                    if (ser_entry.is_simple) {
                        if (ser_entry.has_prefixes) {
                            return self.writeObjectCached(c, ser_entry);
                        }
                        return self.writeObjectFast(c);
                    } else {
                        return self.writeObjectFast(c);
                    }
                } else if (isSimplePlainObject(c)) return self.writeObjectFast(c);
            }
            self.putByte('{');
            self.indent_depth += 1;
            var wrote_any = false;
            if (self.property_list) |allow| {
                for (allow) |key| {
                    if (!LangOps.isErrorHiddenKey(c, key) and
                        !self.writeObjectField(c, key, &wrote_any)) return false;
                }
            } else {
                const keys = Objects.ownVisibleKeys(c, c.is_error);
                defer allocator.free(keys);
                defer Builtins.release(keys);
                for (keys) |key_v| {
                    if (!self.writeObjectField(c, key_v.asStr().bytes, &wrote_any)) return false;
                }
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
                for (allow) |a| {
                    if (std.mem.eql(u8, a, key)) return self.writePreparedField(key, raw, wrote_any);
                }
                return true;
            }
            return self.writePreparedField(key, raw, wrote_any);
        }

        fn writeBinaryObject(self: *Serializer, c: *Collection) bool {
            self.putByte('{');
            self.indent_depth += 1;
            var wrote_any = false;
            const len =
                if (c.kind == .bytes)
                    c.data.bytes.?.slice().len
                else
                    c.data.typed_array.?.len;
            for (0..len) |i| {
                const elem =
                    if (c.kind == .bytes)
                        num(@floatFromInt(c.data.bytes.?.slice()[i]))
                    else if (BigIntTypedArray.isBigIntKind(c.data.typed_array.?.elem_kind))
                        BigIntTypedArray.readElemV(c.data.typed_array.?, i)
                    else
                        num(c.data.typed_array.?.getElem(i));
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
                const n: usize =
                    if (lv.isNum() and std.math.isFinite(lv.asNum()) and lv.asNum() > 0)
                        @intFromFloat(@trunc(lv.asNum()))
                    else
                        0;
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
            for (kv.asCol().items) |k| {
                const pv = Flow.checked(ProxyOps.trapGet(val, k, val)) orelse return false;
                tmp.asCol().appendPair(k.read(), pv);
            }

            return self.writeObject(tmp.asCol());
        }

        fn writeValue(self: *Serializer, val: V) bool {
            switch (val.view()) {
                .nil, .boolean, .num, .str => self.writePrimitive(val),
                .collection => |c| switch (c.kind) {
                    .bigint => {
                        _ = Flow.throwError("TypeError", "Do not know how to serialize a BigInt");
                        return false;
                    },
                    .symbol => unreachable,
                    .map, .set, .weak_map, .weak_set, .iterator => self.putSlice("{}"),
                    .date, .regexp, .promise, .async_frame, .url => self.putSlice("{}"),
                    .search_params, .text_codec, .crypto_hash => self.putSlice("{}"),
                    .crypto_cipher, .console_obj => self.putSlice("{}"),
                    .crypto_key, .crypto_sign, .crypto_ecdh, .crypto_dh, .x509_cert => self.putSlice("{}"),
                    .diag_channel, .async_local, .web_socket => self.putSlice("{}"),
                    .message_channel, .message_port => self.putSlice("{}"),
                    .broadcast_channel, .tls_socket, .test_ctx, .test_mock, .fs_dir => self.putSlice("{}"),
                    .fs_handle, .mime_type, .mime_params, .headers, .http_request => self.putSlice("{}"),
                    .http_response, .http_server, .http_incoming => self.putSlice("{}"),
                    .http_server_res, .http_client_req => self.putSlice("{}"),
                    .event_emitter, .web_event, .event_target => self.putSlice("{}"),
                    .abort_signal, .abort_controller => self.putSlice("{}"),
                    .array_buffer, .data_view, .blob, .string_decoder, .child_process => self.putSlice("{}"),
                    .child_stream, .node_stream, .net_server => self.putSlice("{}"),
                    .net_socket, .net_blocklist => self.putSlice("{}"),
                    .net_sockaddr, .dgram_socket, .readline, .web_stream, .form_data => self.putSlice("{}"),
                    .array => return self.writeArray(c),
                    .object => if (isRawJsonObj(val)) {
                        const raw_s = c.lookup("rawJSON").?.asStr();
                        if (self.out_ascii and !String.isAscii(raw_s)) self.out_ascii = false;
                        self.putSlice(raw_s.bytes);
                    } else return self.writeObject(c),
                    .proxy => {
                        if (comptime feat.proxy) return self.writeProxy(val);
                        unreachable;
                    },
                    .bytes, .typed_array => {
                        if (comptime feat.binary) return self.writeBinaryObject(c);
                        unreachable;
                    },
                },
                .undef, .callable => unreachable,
            }

            return true;
        }
    };
};
