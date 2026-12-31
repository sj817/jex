// JSON.parse fast UTF-8 SIMD recursive-descent parser and reviver.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Collection = _zls.Collection;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const JsonParse = struct {
    const max_depth: usize = 512;
    const ParseErr = error{ SyntaxError, DepthExceeded };
    const pow10_f64 = [_]f64{ 1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };

    fn parseNum(s: []const u8) V {
        if (s.len == 0 or s.len > 20) return num(std.fmt.parseFloat(f64, s) catch unreachable);
        var idx: usize = 0;
        const neg = s[0] == '-';
        if (neg) idx = 1;
        if (idx >= s.len or s[idx] < '0' or s[idx] > '9') return num(std.fmt.parseFloat(f64, s) catch unreachable);
        var acc: u64 = 0;
        var digits: usize = 0;
        var dot: ?usize = null;
        while (idx < s.len) : (idx += 1) {
            const b = s[idx];
            if (b >= '0' and b <= '9') {
                digits += 1;
                if (digits > 15) return num(std.fmt.parseFloat(f64, s) catch unreachable);
                acc = acc * 10 + (b - '0');
            } else if (b == '.' and dot == null) {
                dot = digits;
            } else return num(std.fmt.parseFloat(f64, s) catch unreachable);
        }

        var f: f64 = @floatFromInt(acc);
        if (dot) |d| f /= pow10_f64[digits - d];
        return num(if (neg) -f else f);
    }

    const InternSlot = struct { hash: u32 = 0, len: u8 = 0, val: V = V.undef };

    fn hashShort(s: []const u8) u32 {
        var h: u32 = 0x811c9dc5;
        for (s) |b| h = (h ^ b) *% 0x01000193;
        return if (h == 0) 1 else h;
    }

    fn hex4(s: []const u8) ParseErr!u16 {
        var v: u16 = 0;
        for (s[0..4]) |c| {
            const d: u16 = if (c >= '0' and c <= '9') c - '0' else if (c >= 'a' and c <= 'f') c - 'a' + 10 else if (c >= 'A' and c <= 'F') c - 'A' + 10 else return error.SyntaxError;
            v = (v << 4) | d;
        }
        return v;
    }

    fn FastParser(comptime static_in: bool) type {
        return struct {
            src: []const u8,
            pos: usize = 0,
            pred_hint: u32 = 0,
            pred_len: usize = 0,
            pred_shapes: [ShapeTable.max_dense_props]u32 = undefined,
            pred_keys: [ShapeTable.max_dense_props][]const u8 = undefined,
            intern: [64]InternSlot = [_]InternSlot{.{}} ** 64,

            fn loadPred(self: *@This(), hint: u32) bool {
                if (comptime static_in or !use_arc) return false;
                if (hint == 0) return false;
                if (hint == self.pred_hint) return self.pred_len > 0;
                self.pred_hint = hint;
                const n = ShapeTable.fillPredChain(hint, &self.pred_shapes);
                if (n == 0) {
                    self.pred_len = 0;
                    return false;
                }
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                if (ShapeTable.fillKeys(hint, kbuf[0..n]) != n) {
                    self.pred_len = 0;
                    return false;
                }
                for (0..n) |i| self.pred_keys[i] = kbuf[i].asStr().bytes;
                self.pred_len = n;
                return true;
            }

            fn deinit(self: *@This()) void {
                if (comptime !static_in and use_arc) {
                    for (&self.intern) |*sl| {
                        if (sl.hash != 0) sl.val.drop();
                    }
                }
            }

            inline fn skipWs(self: *@This()) void {
                while (self.pos < self.src.len) {
                    const b = self.src[self.pos];
                    if (b != ' ' and b != '\t' and b != '\n' and b != '\r') return;
                    self.pos += 1;
                }
            }

            fn internStr(self: *@This(), bytes: []const u8) V {
                if (comptime static_in) return str(bytes);
                if (comptime !use_arc) return String.copy(bytes);
                if (bytes.len >= 3 and bytes.len <= 16) {
                    const h = hashShort(bytes);
                    const sl = &self.intern[h & 63];
                    if (sl.hash == h and sl.len == bytes.len and std.mem.eql(u8, sl.val.asStr().bytes, bytes)) {
                        return sl.val.read();
                    }

                    const nv = String.copy(bytes);
                    if (sl.hash != 0) sl.val.drop();
                    sl.* = .{ .hash = h, .len = @intCast(bytes.len), .val = nv.read() };
                    return nv;
                }

                return String.copy(bytes);
            }

            fn parseStrEsc(self: *@This(), start: usize, first_bs: usize) ParseErr![]u8 {
                var out: std.ArrayList(u8) = .empty;
                errdefer out.deinit(allocator);
                out.appendSlice(allocator, self.src[start..first_bs]) catch @panic("out of memory");
                var i = first_bs;
                while (i < self.src.len) {
                    const b = self.src[i];
                    if (b == '"') {
                        self.pos = i + 1;
                        return out.toOwnedSlice(allocator) catch @panic("out of memory");
                    }

                    if (b < 0x20) return error.SyntaxError;
                    if (b != '\\') {
                        out.append(allocator, b) catch @panic("out of memory");
                        i += 1;
                        continue;
                    }

                    i += 1;
                    if (i >= self.src.len) return error.SyntaxError;
                    const esc = self.src[i];
                    i += 1;
                    switch (esc) {
                        '"', '\\', '/' => out.append(allocator, esc) catch @panic("out of memory"),
                        'b' => out.append(allocator, 0x08) catch @panic("out of memory"),
                        'f' => out.append(allocator, 0x0C) catch @panic("out of memory"),
                        'n' => out.append(allocator, '\n') catch @panic("out of memory"),
                        'r' => out.append(allocator, '\r') catch @panic("out of memory"),
                        't' => out.append(allocator, '\t') catch @panic("out of memory"),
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

                            var ubuf: [4]u8 = undefined;
                            const ulen = std.unicode.utf8Encode(cp, &ubuf) catch return error.SyntaxError;
                            out.appendSlice(allocator, ubuf[0..ulen]) catch @panic("out of memory");
                        },
                        else => return error.SyntaxError,
                    }
                }

                return error.SyntaxError;
            }

            const RawStr = struct { bytes: []const u8, owned: bool };

            fn readRawStr(self: *@This()) ParseErr!RawStr {
                if (self.pos >= self.src.len or self.src[self.pos] != '"') return error.SyntaxError;
                self.pos += 1;
                const start = self.pos;
                var i = start;
                const v_q: @Vector(16, u8) = @splat('"');
                const v_bs: @Vector(16, u8) = @splat('\\');
                const v_sp: @Vector(16, u8) = @splat(0x20);
                while (i + 16 <= self.src.len) : (i += 16) {
                    const chunk: @Vector(16, u8) = self.src[i..][0..16].*;
                    const hit: u16 = @bitCast((chunk == v_q) | (chunk == v_bs) | (chunk < v_sp));
                    if (hit != 0) {
                        const j = i + @ctz(hit);
                        if (self.src[j] == '"') {
                            self.pos = j + 1;
                            return .{ .bytes = self.src[start..j], .owned = false };
                        }

                        if (self.src[j] == '\\') return .{ .bytes = try self.parseStrEsc(start, j), .owned = true };
                        return error.SyntaxError;
                    }
                }

                while (i < self.src.len) : (i += 1) {
                    const b = self.src[i];
                    if (b == '"') {
                        self.pos = i + 1;
                        return .{ .bytes = self.src[start..i], .owned = false };
                    }

                    if (b == '\\') return .{ .bytes = try self.parseStrEsc(start, i), .owned = true };
                    if (b < 0x20) return error.SyntaxError;
                }

                return error.SyntaxError;
            }

            fn readNum(self: *@This()) ParseErr!V {
                const start = self.pos;
                const s = self.src;
                var i = start;
                if (i < s.len and s[i] == '-') i += 1;
                if (i >= s.len) return error.SyntaxError;
                if (s[i] == '0') {
                    i += 1;
                } else if (s[i] >= '1' and s[i] <= '9') {
                    i += 1;
                    while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
                } else return error.SyntaxError;

                if (i < s.len and s[i] == '.') {
                    i += 1;
                    const f0 = i;
                    while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
                    if (i == f0) return error.SyntaxError;
                }

                if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
                    i += 1;
                    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
                    const e0 = i;
                    while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
                    if (i == e0) return error.SyntaxError;
                }

                self.pos = i;
                return parseNum(s[start..i]);
            }

            fn parseObject(self: *@This(), depth: usize, hint: u32) ParseErr!V {
                if (depth >= max_depth) return error.DepthExceeded;
                self.pos += 1;
                var keys_raw: [ShapeTable.max_dense_props][]const u8 = undefined;
                var vals: [ShapeTable.max_dense_props]V = undefined;
                var owned_keys: [ShapeTable.max_dense_props]?V = .{null} ** ShapeTable.max_dense_props;
                var count: usize = 0;
                var shape: u32 = ShapeTable.empty_obj_shape;
                var pred_ok = self.loadPred(hint);
                const pred_len = if (pred_ok) self.pred_len else 0;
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

                while (true) {
                    if (pred_ok and count < pred_len) {
                        const pk = self.pred_keys[count];
                        const p0 = self.pos;
                        if (p0 + pk.len + 3 <= self.src.len and self.src[p0] == '"' and self.src[p0 + 1 + pk.len] == '"' and self.src[p0 + 2 + pk.len] == ':' and std.mem.eql(u8, self.src[p0 + 1 ..][0..pk.len], pk)) {
                            self.pos = p0 + pk.len + 3;
                            const val = try self.parseVal(depth + 1);
                            keys_raw[count] = pk;
                            vals[count] = val;
                            shape = self.pred_shapes[count];
                            count += 1;
                            self.skipWs();
                            if (self.pos >= self.src.len) return error.SyntaxError;
                            const sep = self.src[self.pos];
                            self.pos += 1;
                            if (sep == '}') break;
                            if (sep != ',') return error.SyntaxError;
                            self.skipWs();
                            continue;
                        }
                    }

                    const ks = try self.readRawStr();
                    errdefer if (ks.owned) allocator.free(@constCast(ks.bytes));
                    self.skipWs();
                    if (self.pos >= self.src.len or self.src[self.pos] != ':') return error.SyntaxError;
                    self.pos += 1;
                    const val = try self.parseVal(depth + 1);
                    if (col) |c| {
                        if (c.lookup(ks.bytes)) |slot| {
                            if (ks.owned) allocator.free(@constCast(ks.bytes));
                            slot.replace(val);
                        } else c.appendPair(if (ks.owned) String.adopt(@constCast(ks.bytes)) else self.internStr(ks.bytes), val);
                        if (c.items.len >= 64) c.shape_id = ShapeTable.dict_shape;
                    } else if (pred_ok and !ks.owned and count < pred_len and ShapeTable.matchPredBytes(self.pred_shapes[count], shape, ks.bytes)) {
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
                                if (ks.owned) allocator.free(@constCast(ks.bytes));
                                vals[i].replace(val);
                                dup = true;
                                break;
                            }
                        }

                        if (!dup) {
                            if (count < ShapeTable.max_dense_props and (ks.bytes.len == 0 or ks.bytes[0] != 0)) {
                                const ns = if (shape != ShapeTable.dict_shape) ShapeTable.transition(shape, ks.bytes) else shape;
                                if (ks.owned) {
                                    const ok = String.adopt(@constCast(ks.bytes));
                                    owned_keys[count] = ok;
                                    keys_raw[count] = ok.asStr().bytes;
                                } else keys_raw[count] = ks.bytes;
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
                                c.appendPair(if (ks.owned) String.adopt(@constCast(ks.bytes)) else self.internStr(ks.bytes), val);
                            }
                        }
                    }

                    self.skipWs();
                    if (self.pos >= self.src.len) return error.SyntaxError;
                    const sep = self.src[self.pos];
                    self.pos += 1;
                    if (sep == '}') break;
                    if (sep != ',') return error.SyntaxError;
                    self.skipWs();
                }

                if (col) |c| return V.makeCol(c);
                Collection.next_id += 1;
                if (Collection.use_dense_vals and shape != ShapeTable.dict_shape and count <= ShapeTable.max_dense_props) {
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
                while (true) {
                    const is_obj = self.pos < self.src.len and self.src[self.pos] == '{';
                    const item = if (is_obj) try self.parseObject(depth + 1, hint) else try self.parseVal(depth + 1);
                    if (is_obj) hint = item.asCol().shape_id;
                    if (arr_col) |c| {
                        c.pushItem(item);
                    } else if (arr_len < arr_buf.len) {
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

                    self.skipWs();
                    if (self.pos >= self.src.len) return error.SyntaxError;
                    const sep = self.src[self.pos];
                    self.pos += 1;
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
                        return if (rs.owned) String.adopt(@constCast(rs.bytes)) else self.internStr(rs.bytes);
                    },
                    't' => {
                        if (self.pos + 4 <= self.src.len and std.mem.eql(u8, self.src[self.pos..][0..4], "true")) {
                            self.pos += 4;
                            return boolean(true);
                        }
                        return error.SyntaxError;
                    },
                    'f' => {
                        if (self.pos + 5 <= self.src.len and std.mem.eql(u8, self.src[self.pos..][0..5], "false")) {
                            self.pos += 5;
                            return boolean(false);
                        }
                        return error.SyntaxError;
                    },
                    'n' => {
                        if (self.pos + 4 <= self.src.len and std.mem.eql(u8, self.src[self.pos..][0..4], "null")) {
                            self.pos += 4;
                            return V.nil;
                        }
                        return error.SyntaxError;
                    },
                    '-', '0'...'9' => return self.readNum(),
                    else => return error.SyntaxError,
                }
            }
        };
    }

    fn parseSlice(text: []const u8, comptime static_in: bool) ParseErr!V {
        var p: FastParser(static_in) = .{ .src = text };
        defer p.deinit();
        const val = try p.parseVal(0);
        errdefer val.drop();
        p.skipWs();
        return if (p.pos == text.len) val else error.SyntaxError;
    }
};
