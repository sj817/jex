// JSON.parse fast UTF-8 SIMD recursive-descent parser and reviver.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Collection = _zls.Collection;
const JsonParseStr = _zls.JsonParseStr;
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
    pub const builtin = @import("builtin");
    const vec_w: usize = if (builtin.cpu.arch == .x86_64) 32 else 16;
    const max_depth: usize = 512;
    const ParseErr = error{ SyntaxError, DepthExceeded };
    const hashShort = JsonTmpl.hashShort;
    const hex4 = JsonTmpl.hex4;
    const RawStr = struct { bytes: []const u8, val: ?V = null };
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

    inline fn isShortAscii(b: []const u8) bool {
        var mask: u8 = 0;
        for (b) |ch| mask |= ch;
        return (mask & 0x80) == 0;
    }

    fn internStrImpl(comptime static_in: bool, bytes: []const u8) V {
        if (comptime static_in) return str(bytes);
        if (comptime !use_arc) return String.copy(bytes);
        if (bytes.len >= 3 and bytes.len <= 12) {
            const sl = &g_intern[hashShort(bytes) & 63];
            if (sl.len == bytes.len and std.mem.eql(u8, sl.bytes[0..bytes.len], bytes)) {
                return sl.val.read();
            }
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

    inline fn scanJsonStr(comptime W: usize, src: []const u8, from: usize) usize {
        const Vec, const Mask = .{ @Vector(W, u8), std.meta.Int(.unsigned, W) };
        const v_q: Vec, const v_bs: Vec, const v_sp: Vec = .{ @splat('"'), @splat('\\'), @splat(0x20) };
        var i = from;
        while (i + W <= src.len) : (i += W) {
            const c: Vec = src[i..][0..W].*;
            const hit: Mask = @bitCast((c == v_q) | (c == v_bs) | (c < v_sp));
            if (hit != 0) return i + @ctz(hit);
        }
        return i;
    }

    inline fn scanWsVec(comptime W: usize, src: []const u8, from: usize) usize {
        const Vec, const Mask = .{ @Vector(W, u8), std.meta.Int(.unsigned, W) };
        const v_sp: Vec, const v_tb: Vec = .{ @splat(' '), @splat('\t') };
        const v_nl: Vec, const v_cr: Vec = .{ @splat('\n'), @splat('\r') };
        var i = from;
        while (i + W <= src.len) : (i += W) {
            const c: Vec = src[i..][0..W].*;
            const ws = (c == v_sp) | (c == v_tb) | (c == v_nl) | (c == v_cr);
            const non_ws: Mask = ~@as(Mask, @bitCast(ws));
            if (non_ws != 0) return i + @ctz(non_ws);
        }
        return i;
    }

    fn readRawStrImpl(self: anytype) ParseErr!RawStr {
        if (self.pos >= self.src.len or self.src[self.pos] != '"') return error.SyntaxError;
        self.pos += 1;
        const start = self.pos;
        var i = scanJsonStr(vec_w, self.src, start);
        if (comptime vec_w == 32) i = scanJsonStr(16, self.src, i);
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

    fn tryParseObjectTmpl(
        self: anytype,
        depth: usize,
        keys_raw: *[ShapeTable.max_dense_props][]const u8,
        vals: *[ShapeTable.max_dense_props]V,
        tmpl_shapes: *[JsonTmpl.max_keys]u32,
        count: *usize,
        shape: *u32,
        tmpl_done: *bool,
    ) ParseErr!?V {
        if (!Collection.use_dense_vals) return null;
        if (JsonTmpl.findMatchIdx(self.src[self.pos..])) |ti| {
            JsonTmpl.pins[ti] +|= 1;
            defer JsonTmpl.pins[ti] -|= 1;
            const tmpl = &JsonTmpl.slots[ti];
            for (0..tmpl.key_count) |k| {
                if (k > 0 and (self.pos >= self.src.len or self.src[self.pos] != '"')) {
                    self.skipWs();
                }
                const pfx = tmpl.prefix(k);
                if (k > 0 and !std.mem.startsWith(u8, self.src[self.pos..], pfx)) break;
                self.pos += pfx.len;
                vals[count.*] = try self.parseVal(depth + 1);
                keys_raw[count.*] = tmpl.keySlice(k);
                shape.* = tmpl.pred_shapes[k];
                tmpl_shapes[count.*] = shape.*;
                count.* += 1;
                const sep = try self.nextSep();
                if (sep == '}') {
                    if (count.* == tmpl.key_count) {
                        Collection.next_id += 1;
                        const c = Collection.create(.object, count.*, Collection.next_id);
                        c.shape_id = tmpl.shape_id;
                        c.setDense(true);
                        @memcpy(c.items, vals[0..count.*]);
                        return V.makeCol(c);
                    }
                    tmpl_done.* = true;
                    break;
                }
                if (sep != ',') return error.SyntaxError;
                if (self.pos >= self.src.len or self.src[self.pos] != '"') self.skipWs();
            }
        }
        return null;
    }

    fn finishObject(
        self: anytype,
        col: ?*Collection,
        count: usize,
        shape: u32,
        had_owned_key: bool,
        keys_raw: *const [ShapeTable.max_dense_props][]const u8,
        vals: *const [ShapeTable.max_dense_props]V,
        owned_keys: *const [ShapeTable.max_dense_props]?V,
        tmpl_shapes: *const [JsonTmpl.max_keys]u32,
    ) V {
        if (col) |c| return V.makeCol(c);
        Collection.next_id += 1;
        if (Collection.use_dense_vals and
            shape != ShapeTable.dict_shape and
            count <= ShapeTable.max_dense_props)
        {
            if (!had_owned_key and count >= 1 and count <= JsonTmpl.max_keys) {
                JsonTmpl.record(shape, keys_raw[0..count], tmpl_shapes);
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

    fn insertObjectField(
        self: anytype,
        col: *?*Collection,
        pred_ok: *bool,
        pred_len: usize,
        keys_raw: *[ShapeTable.max_dense_props][]const u8,
        vals: *[ShapeTable.max_dense_props]V,
        owned_keys: *[ShapeTable.max_dense_props]?V,
        tmpl_shapes: *[JsonTmpl.max_keys]u32,
        count: *usize,
        shape: *u32,
        had_owned_key: *bool,
        ks: RawStr,
        val: V,
    ) void {
        if (col.*) |c| {
            if (c.lookup(ks.bytes)) |slot| {
                if (ks.val) |kv| kv.drop();
                slot.replace(val);
            } else c.appendPair(ks.val orelse self.internStr(ks.bytes), val);
            if (c.items.len >= ShapeTable.max_dense_props * 2) c.shape_id = ShapeTable.dict_shape;
            return;
        }
        if (pred_ok.* and
            ks.val == null and
            count.* < pred_len and
            ShapeTable.matchPredBytes(self.pred_shapes[count.*], shape.*, ks.bytes))
        {
            keys_raw[count.*] = ks.bytes;
            vals[count.*] = val;
            shape.* = self.pred_shapes[count.*];
            count.* += 1;
            return;
        }
        pred_ok.* = false;
        for (0..count.*) |i| {
            const prev = keys_raw[i];
            if (prev.len == ks.bytes.len and
                (prev.ptr == ks.bytes.ptr or std.mem.eql(u8, prev, ks.bytes)))
            {
                if (ks.val) |kv| kv.drop();
                vals[i].replace(val);
                return;
            }
        }
        if (count.* < ShapeTable.max_dense_props and (ks.bytes.len == 0 or ks.bytes[0] != 0)) {
            const ns =
                if (shape.* != ShapeTable.dict_shape)
                    ShapeTable.transition(shape.*, ks.bytes)
                else
                    shape.*;
            if (ks.val) |ok| {
                owned_keys[count.*] = ok;
                keys_raw[count.*] = ok.asStr().bytes;
                had_owned_key.* = true;
            } else keys_raw[count.*] = ks.bytes;
            if (count.* < JsonTmpl.max_keys) tmpl_shapes[count.*] = ns;
            vals[count.*] = val;
            shape.* = ns;
            count.* += 1;
            return;
        }
        Collection.next_id += 1;
        const c = Collection.createWithCap(.object, count.* * 2, count.* * 2 + 16, Collection.next_id);
        for (0..count.*) |k| {
            c.items[k * 2] = owned_keys[k] orelse self.internStr(keys_raw[k]);
            owned_keys[k] = null;
            c.items[k * 2 + 1] = vals[k];
        }
        c.shape_id = shape.*;
        col.* = c;
        c.appendPair(ks.val orelse self.internStr(ks.bytes), val);
    }

    fn parseObjectImpl(self: anytype, depth: usize, hint: u32) ParseErr!V {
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
        if (try tryParseObjectTmpl(
            self,
            depth,
            &keys_raw,
            &vals,
            &tmpl_shapes,
            &count,
            &shape,
            &tmpl_done,
        )) |obj| {
            return obj;
        }

        var pred_ok = if (count == 0 and !tmpl_done) self.loadPred(hint) else false;
        const pred_len = if (pred_ok) self.pred_len else 0;

        while (!tmpl_done) {
            if (pred_ok and count < pred_len) {
                const pk = self.pred_keys[count];
                const p0 = self.pos;
                if (p0 + pk.len + 3 <= self.src.len and
                    self.src[p0] == '"' and
                    self.src[p0 + 1 + pk.len] == '"' and
                    self.src[p0 + 2 + pk.len] == ':' and
                    std.mem.eql(u8, self.src[p0 + 1 ..][0..pk.len], pk))
                {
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
            insertObjectField(
                self,
                &col,
                &pred_ok,
                pred_len,
                &keys_raw,
                &vals,
                &owned_keys,
                &tmpl_shapes,
                &count,
                &shape,
                &had_owned_key,
                ks,
                val,
            );
            const sep = try self.nextSep();
            if (sep == '}') break;
            if (sep != ',') return error.SyntaxError;
            self.skipWs();
        }

        return finishObject(
            self,
            col,
            count,
            shape,
            had_owned_key,
            &keys_raw,
            &vals,
            &owned_keys,
            &tmpl_shapes,
        );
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
                if (self.pos >= self.src.len or self.src[self.pos] > ' ') return;
                var i = scanWsVec(vec_w, self.src, self.pos);
                if (comptime vec_w == 32) i = scanWsVec(16, self.src, i);
                while (i < self.src.len) : (i += 1) {
                    const b = self.src[i];
                    if (b > ' ' or (b != ' ' and b != '\t' and b != '\n' and b != '\r')) break;
                }
                self.pos = i;
            }

            fn internStr(_: *@This(), bytes: []const u8) V {
                return internStrImpl(static_in, bytes);
            }

            fn parseStrEsc(self: *@This(), start: usize, first_bs: usize) ParseErr!V {
                return JsonParseStr.parseStrEsc(self, start, first_bs);
            }

            fn readRawStr(self: *@This()) ParseErr!RawStr {
                return readRawStrImpl(self);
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
                return parseObjectImpl(self, depth, hint);
            }

            fn parseArray(self: *@This(), depth: usize) ParseErr!V {
                return JsonParseStr.parseArray(self, depth);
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
