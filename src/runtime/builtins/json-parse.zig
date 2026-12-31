// JSON.parse fast UTF-8 SIMD recursive-descent parser and reviver.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Collection = _zls.Collection;
const JsonParseTmpl = _zls.JsonParseTmpl;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
const JsonTmpl = JsonParseTmpl;

pub const JsonParse = struct {
    const max_depth: usize = 512;
    const ParseErr = error{ SyntaxError, DepthExceeded };
    const hashShort = JsonTmpl.hashShort;
    const hex4 = JsonTmpl.hex4;
    const GlobalInternSlot = struct { len: u8 = 0, bytes: [12]u8 = undefined, val: V = V.undef };
    var g_intern: [64]GlobalInternSlot = [_]GlobalInternSlot{.{}} ** 64;
    var esc_scratch: std.ArrayList(u8) = .empty;

    pub fn cleanupIntern() void {
        esc_scratch.deinit(allocator);
        esc_scratch = .empty;
        if (comptime !use_arc) return;
        for (&g_intern) |*sl| if (!sl.val.isUndef()) {
            sl.val.drop();
            sl.* = .{};
        };
    }

    inline fn parseNum(s: []const u8) V {
        return num(JsonTmpl.parseNumF64(s));
    }

    fn FastParser(comptime static_in: bool) type {
        return struct {
            src: []const u8,
            pos: usize = 0,
            pred_hint: u32 = 0,
            pred_len: usize = 0,
            pred_shapes: [ShapeTable.max_dense_props]u32 = undefined,
            pred_keys: [ShapeTable.max_dense_props][]const u8 = undefined,

            fn loadPred(self: *@This(), hint: u32) bool {
                if (comptime static_in or !use_arc) return false;
                if (hint == 0) return false;
                if (hint == self.pred_hint) return self.pred_len > 0;
                self.pred_hint = hint;
                const n = ShapeTable.fillPredChain(hint, &self.pred_shapes);
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                if (n == 0 or ShapeTable.fillKeys(hint, kbuf[0..n]) != n) {
                    self.pred_len = 0;
                    return false;
                }
                for (0..n) |i| self.pred_keys[i] = kbuf[i].asStr().bytes;
                self.pred_len = n;
                return true;
            }

            inline fn skipWs(self: *@This()) void {
                while (self.pos < self.src.len) {
                    const b = self.src[self.pos];
                    if (b > ' ') return;
                    if (b != ' ' and b != '\t' and b != '\n' and b != '\r') return;
                    self.pos += 1;
                }
            }

            inline fn isShortAscii(b: []const u8) bool {
                var mask: u8 = 0;
                for (b) |ch| mask |= ch;
                return (mask & 0x80) == 0;
            }

            fn internStr(_: *@This(), bytes: []const u8) V {
                if (comptime static_in) return str(bytes);
                if (comptime !use_arc) return String.copy(bytes);
                if (bytes.len >= 3 and bytes.len <= 12) {
                    const sl = &g_intern[hashShort(bytes) & 63];
                    if (sl.len == bytes.len and std.mem.eql(u8, sl.bytes[0..bytes.len], bytes)) return sl.val.read();
                    if (isShortAscii(bytes)) {
                        const nv = String.copyAscii(bytes);
                        if (!sl.val.isUndef()) sl.val.drop();
                        sl.len = @intCast(bytes.len);
                        @memcpy(sl.bytes[0..bytes.len], bytes);
                        sl.val = nv.read();
                        return nv;
                    }
                }
                return String.copy(bytes);
            }

            fn parseStrEsc(self: *@This(), start: usize, first_bs: usize) ParseErr!V {
                var sbuf: [256]u8, var sn: usize, var spill, var is_ascii = .{ undefined, 0, false, true };
                const put = struct {
                    inline fn slice(sb: *[256]u8, n: *usize, sp: *bool, bytes: []const u8) void {
                        if (!sp.* and n.* + bytes.len <= sb.len) {
                            @memcpy(sb[n.*..][0..bytes.len], bytes);
                            n.* += bytes.len;
                            return;
                        }
                        if (!sp.*) {
                            esc_scratch.clearRetainingCapacity();
                            esc_scratch.appendSlice(allocator, sb[0..n.*]) catch @panic("out of memory");
                            sp.* = true;
                        }
                        esc_scratch.appendSlice(allocator, bytes) catch @panic("out of memory");
                    }
                    inline fn byte(sb: *[256]u8, n: *usize, sp: *bool, b: u8) void {
                        if (!sp.* and n.* < sb.len) {
                            sb[n.*] = b;
                            n.* += 1;
                        } else slice(sb, n, sp, &.{b});
                    }
                };
                const pfx = self.src[start..first_bs];
                for (pfx) |ch| if (ch >= 0x80) {
                    is_ascii = false;
                    break;
                };
                put.slice(&sbuf, &sn, &spill, pfx);
                var i = first_bs;
                while (i < self.src.len) {
                    const b = self.src[i];
                    if (b == '"') {
                        self.pos = i + 1;
                        const r = if (spill) esc_scratch.items else sbuf[0..sn];
                        return if (is_ascii) String.copyAscii(r) else String.copy(r);
                    }
                    if (b < 0x20) return error.SyntaxError;
                    if (b != '\\') {
                        if (b >= 0x80) is_ascii = false;
                        put.byte(&sbuf, &sn, &spill, b);
                        i += 1;
                        continue;
                    }
                    i += 1;
                    if (i >= self.src.len) return error.SyntaxError;
                    const esc = self.src[i];
                    i += 1;
                    switch (esc) {
                        '"', '\\', '/' => put.byte(&sbuf, &sn, &spill, esc),
                        'b' => put.byte(&sbuf, &sn, &spill, 0x08),
                        'f' => put.byte(&sbuf, &sn, &spill, 0x0C),
                        'n' => put.byte(&sbuf, &sn, &spill, '\n'),
                        'r' => put.byte(&sbuf, &sn, &spill, '\r'),
                        't' => put.byte(&sbuf, &sn, &spill, '\t'),
                        'u' => {
                            if (i + 4 > self.src.len) return error.SyntaxError;
                            var cp: u21 = try hex4(self.src[i..][0..4]);
                            i += 4;
                            if (cp >= 0xDC00 and cp <= 0xDFFF) return error.SyntaxError;
                            if (cp >= 0xD800 and cp <= 0xDBFF) {
                                if (i + 6 > self.src.len or self.src[i] != '\\' or self.src[i + 1] != 'u') return error.SyntaxError;
                                const lo = try hex4(self.src[i + 2 ..][0..4]);
                                if (lo < 0xDC00 or lo > 0xDFFF) return error.SyntaxError;
                                cp = 0x10000 + ((@as(u21, cp - 0xD800) << 10) | @as(u21, lo - 0xDC00));
                                i += 6;
                            }
                            if (cp >= 0x80) is_ascii = false;
                            var ubuf: [4]u8 = undefined;
                            put.slice(&sbuf, &sn, &spill, ubuf[0..(std.unicode.utf8Encode(cp, &ubuf) catch return error.SyntaxError)]);
                        },
                        else => return error.SyntaxError,
                    }
                }
                return error.SyntaxError;
            }

            const RawStr = struct { bytes: []const u8, val: ?V = null };
            fn readRawStr(self: *@This()) ParseErr!RawStr {
                if (self.pos >= self.src.len or self.src[self.pos] != '"') return error.SyntaxError;
                self.pos += 1;
                const start = self.pos;
                var i = start;
                const v_q: @Vector(16, u8), const v_bs: @Vector(16, u8), const v_sp: @Vector(16, u8) = .{ @splat('"'), @splat('\\'), @splat(0x20) };
                while (i + 16 <= self.src.len) : (i += 16) {
                    const chunk: @Vector(16, u8) = self.src[i..][0..16].*;
                    const hit: u16 = @bitCast((chunk == v_q) | (chunk == v_bs) | (chunk < v_sp));
                    if (hit != 0) {
                        const j = i + @ctz(hit);
                        if (self.src[j] == '"') {
                            self.pos = j + 1;
                            return .{ .bytes = self.src[start..j] };
                        }
                        if (self.src[j] == '\\') {
                            const v = try self.parseStrEsc(start, j);
                            return .{ .bytes = v.asStr().bytes, .val = v };
                        }
                        return error.SyntaxError;
                    }
                }
                while (i < self.src.len) : (i += 1) {
                    const b = self.src[i];
                    if (b == '"') {
                        self.pos = i + 1;
                        return .{ .bytes = self.src[start..i] };
                    }
                    if (b == '\\') {
                        const v = try self.parseStrEsc(start, i);
                        return .{ .bytes = v.asStr().bytes, .val = v };
                    }
                    if (b < 0x20) return error.SyntaxError;
                }
                return error.SyntaxError;
            }

            inline fn nextSep(self: *@This()) ParseErr!u8 {
                if (self.pos < self.src.len) {
                    const b0 = self.src[self.pos];
                    if (b0 == ',' or b0 == '}') {
                        self.pos += 1;
                        return b0;
                    }
                }
                self.skipWs();
                if (self.pos >= self.src.len) return error.SyntaxError;
                const b = self.src[self.pos];
                self.pos += 1;
                return b;
            }

            inline fn readLit(self: *@This(), comptime lit: []const u8, val: V) ParseErr!V {
                if (!std.mem.startsWith(u8, self.src[self.pos..], lit)) return error.SyntaxError;
                self.pos += lit.len;
                return val;
            }

            fn readNum(self: *@This()) ParseErr!V {
                const start = self.pos;
                const end = try JsonTmpl.scanNumEnd(self.src, start);
                self.pos = end;
                return parseNum(self.src[start..end]);
            }

            fn parseObject(self: *@This(), depth: usize, hint: u32) ParseErr!V {
                if (depth >= max_depth) return error.DepthExceeded;
                self.pos += 1;
                var keys_raw: [ShapeTable.max_dense_props][]const u8 = undefined;
                var vals: [ShapeTable.max_dense_props]V = undefined;
                var owned_keys: [ShapeTable.max_dense_props]?V = .{null} ** ShapeTable.max_dense_props;
                var count: usize = 0;
                var shape: u32 = ShapeTable.empty_obj_shape;
                var tmpl_shapes: [JsonTmpl.max_keys]u32 = undefined;
                var had_owned_key = false;
                var col: ?*Collection = null;
                errdefer if (col) |c| V.drop(V.makeCol(c)) else for (0..count) |k| {
                    if (owned_keys[k]) |ok| ok.drop();
                    vals[k].drop();
                };
                self.skipWs();
                if (self.pos < self.src.len and self.src[self.pos] == '}') {
                    self.pos += 1;
                    Collection.next_id += 1;
                    const c = Collection.create(.object, 0, Collection.next_id);
                    c.shape_id = shape;
                    if (Collection.use_dense_vals) c.setDense(true);
                    return V.makeCol(c);
                }

                var tmpl_done = false;
                if (Collection.use_dense_vals) {
                    if (JsonTmpl.findMatchIdx(self.src[self.pos..])) |ti| {
                        JsonTmpl.pins[ti] +|= 1;
                        defer JsonTmpl.pins[ti] -|= 1;
                        const tmpl = &JsonTmpl.slots[ti];
                        for (0..tmpl.key_count) |k| {
                            if (k > 0 and (self.pos >= self.src.len or self.src[self.pos] != '"')) self.skipWs();
                            const pfx = tmpl.prefix(k);
                            if (k > 0 and !std.mem.startsWith(u8, self.src[self.pos..], pfx)) break;
                            self.pos += pfx.len;
                            vals[count] = try self.parseVal(depth + 1);
                            keys_raw[count] = tmpl.keySlice(k);
                            shape = tmpl.pred_shapes[k];
                            tmpl_shapes[count] = shape;
                            count += 1;
                            const sep = try self.nextSep();
                            if (sep == '}') {
                                if (count == tmpl.key_count) {
                                    Collection.next_id += 1;
                                    const c = Collection.create(.object, count, Collection.next_id);
                                    c.shape_id = tmpl.shape_id;
                                    c.setDense(true);
                                    @memcpy(c.items, vals[0..count]);
                                    return V.makeCol(c);
                                }
                                tmpl_done = true;
                                break;
                            }
                            if (sep != ',') return error.SyntaxError;
                            if (self.pos >= self.src.len or self.src[self.pos] != '"') self.skipWs();
                        }
                    }
                }

                var pred_ok = if (count == 0 and !tmpl_done) self.loadPred(hint) else false;
                const pred_len = if (pred_ok) self.pred_len else 0;

                while (!tmpl_done) {
                    if (pred_ok and count < pred_len) {
                        const pk = self.pred_keys[count];
                        const p0 = self.pos;
                        if (p0 + pk.len + 3 <= self.src.len and self.src[p0] == '"' and self.src[p0 + 1 + pk.len] == '"' and self.src[p0 + 2 + pk.len] == ':' and std.mem.eql(u8, self.src[p0 + 1 ..][0..pk.len], pk)) {
                            self.pos = p0 + pk.len + 3;
                            const val = try self.parseVal(depth + 1);
                            keys_raw[count] = pk;
                            vals[count] = val;
                            shape = self.pred_shapes[count];
                            if (count < JsonTmpl.max_keys) tmpl_shapes[count] = shape;
                            count += 1;
                            const sep = try self.nextSep();
                            if (sep == '}') break;
                            if (sep != ',') return error.SyntaxError;
                            self.skipWs();
                            continue;
                        }
                    }

                    const ks = try self.readRawStr();
                    errdefer if (ks.val) |kv| kv.drop();
                    self.skipWs();
                    if (self.pos >= self.src.len or self.src[self.pos] != ':') return error.SyntaxError;
                    self.pos += 1;
                    const val = try self.parseVal(depth + 1);
                    if (col) |c| {
                        if (c.lookup(ks.bytes)) |slot| {
                            if (ks.val) |kv| kv.drop();
                            slot.replace(val);
                        } else c.appendPair(ks.val orelse self.internStr(ks.bytes), val);
                        if (c.items.len >= 64) c.shape_id = ShapeTable.dict_shape;
                    } else if (pred_ok and ks.val == null and count < pred_len and ShapeTable.matchPredBytes(self.pred_shapes[count], shape, ks.bytes)) {
                        keys_raw[count] = ks.bytes;
                        vals[count] = val;
                        shape = self.pred_shapes[count];
                        count += 1;
                    } else {
                        pred_ok = false;
                        var dup = false;
                        for (0..count) |i| {
                            const prev = keys_raw[i];
                            if (prev.len == ks.bytes.len and (prev.ptr == ks.bytes.ptr or std.mem.eql(u8, prev, ks.bytes))) {
                                if (ks.val) |kv| kv.drop();
                                vals[i].replace(val);
                                dup = true;
                                break;
                            }
                        }

                        if (!dup) {
                            if (count < ShapeTable.max_dense_props and (ks.bytes.len == 0 or ks.bytes[0] != 0)) {
                                const ns = if (shape != ShapeTable.dict_shape) ShapeTable.transition(shape, ks.bytes) else shape;
                                if (ks.val) |ok| {
                                    owned_keys[count] = ok;
                                    keys_raw[count] = ok.asStr().bytes;
                                    had_owned_key = true;
                                } else keys_raw[count] = ks.bytes;
                                if (count < JsonTmpl.max_keys) tmpl_shapes[count] = ns;
                                vals[count] = val;
                                shape = ns;
                                count += 1;
                            } else {
                                Collection.next_id += 1;
                                const c = Collection.createWithCap(.object, count * 2, if (count == ShapeTable.max_dense_props) 48 else count * 2 + 2, Collection.next_id);
                                for (0..count) |k| {
                                    c.items[k * 2] = owned_keys[k] orelse self.internStr(keys_raw[k]);
                                    owned_keys[k] = null;
                                    c.items[k * 2 + 1] = vals[k];
                                }

                                c.shape_id = shape;
                                col = c;
                                c.appendPair(ks.val orelse self.internStr(ks.bytes), val);
                            }
                        }
                    }

                    const sep = try self.nextSep();
                    if (sep == '}') break;
                    if (sep != ',') return error.SyntaxError;
                    self.skipWs();
                }

                if (col) |c| return V.makeCol(c);
                Collection.next_id += 1;
                if (Collection.use_dense_vals and shape != ShapeTable.dict_shape and count <= ShapeTable.max_dense_props) {
                    if (!had_owned_key and count >= 1 and count <= JsonTmpl.max_keys) {
                        JsonTmpl.record(shape, keys_raw[0..count], &tmpl_shapes);
                    }
                    const c = Collection.create(.object, count, Collection.next_id);
                    if (count > 0) @memcpy(c.items, vals[0..count]);
                    for (0..count) |k| if (owned_keys[k]) |ok| ok.drop();
                    c.shape_id = shape;
                    c.setDense(true);
                    return V.makeCol(c);
                }

                const c = Collection.create(.object, count * 2, Collection.next_id);
                for (0..count) |k| {
                    c.items[k * 2] = owned_keys[k] orelse self.internStr(keys_raw[k]);
                    c.items[k * 2 + 1] = vals[k];
                }

                c.shape_id = shape;
                return V.makeCol(c);
            }

            fn parseArray(self: *@This(), depth: usize) ParseErr!V {
                if (depth >= max_depth) return error.DepthExceeded;
                self.pos += 1;
                var arr_buf: [16]V = undefined;
                var arr_len: usize = 0;
                var arr_col: ?*Collection = null;
                errdefer if (arr_col) |c| V.drop(V.makeCol(c)) else for (arr_buf[0..arr_len]) |v| v.drop();
                self.skipWs();
                if (self.pos < self.src.len and self.src[self.pos] == ']') {
                    self.pos += 1;
                    Collection.next_id += 1;
                    return V.makeCol(Collection.create(.array, 0, Collection.next_id));
                }

                var hint: u32 = 0;
                var num_mode = self.pos < self.src.len and ((self.src[self.pos] >= '0' and self.src[self.pos] <= '9') or self.src[self.pos] == '-');
                while (true) {
                    const ch = if (self.pos < self.src.len) self.src[self.pos] else 0;
                    const item = if (num_mode and ((ch >= '0' and ch <= '9') or ch == '-')) try self.readNum() else blk: {
                        num_mode = false;
                        const is_obj = ch == '{';
                        const v = if (is_obj) try self.parseObject(depth + 1, hint) else try self.parseVal(depth + 1);
                        if (is_obj) hint = v.asCol().shape_id;
                        break :blk v;
                    };
                    if (arr_col) |c| c.pushItem(item) else if (arr_len < arr_buf.len) {
                        arr_buf[arr_len] = item;
                        arr_len += 1;
                    } else {
                        Collection.next_id += 1;
                        const rem = self.src.len - self.pos;
                        const est: usize = if (rem > 1024) @min(16384, rem / 48 + 16) else 64;
                        const c = Collection.createWithCap(.array, arr_len, @max(est, arr_len + 16), Collection.next_id);
                        @memcpy(c.items, arr_buf[0..arr_len]);
                        arr_col = c;
                        c.pushItem(item);
                    }

                    const sep = try self.nextSep();
                    if (sep == ']') break;
                    if (sep != ',') return error.SyntaxError;
                    self.skipWs();
                }

                if (arr_col) |c| return V.makeCol(c);
                Collection.next_id += 1;
                const c = Collection.create(.array, arr_len, Collection.next_id);
                if (arr_len > 0) @memcpy(c.items, arr_buf[0..arr_len]);
                return V.makeCol(c);
            }

            fn parseVal(self: *@This(), depth: usize) ParseErr!V {
                self.skipWs();
                if (self.pos >= self.src.len) return error.SyntaxError;
                switch (self.src[self.pos]) {
                    '{' => return self.parseObject(depth, 0),
                    '[' => return self.parseArray(depth),
                    '"' => {
                        const rs = try self.readRawStr();
                        return rs.val orelse self.internStr(rs.bytes);
                    },
                    't' => return self.readLit("true", boolean(true)),
                    'f' => return self.readLit("false", boolean(false)),
                    'n' => return self.readLit("null", V.nil),
                    '-', '0'...'9' => return self.readNum(),
                    else => return error.SyntaxError,
                }
            }
        };
    }

    fn parseSlice(text: []const u8, comptime static_in: bool) ParseErr!V {
        var p: FastParser(static_in) = .{ .src = text };
        const val = try p.parseVal(0);
        errdefer val.drop();
        p.skipWs();
        return if (p.pos == text.len) val else error.SyntaxError;
    }
};
