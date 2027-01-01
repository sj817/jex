// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const StringExtra = _zls.StringExtra;
const V = _zls.V;
// @jex-zls:end

pub const MethodIC = struct {
    const empty: u32 = std.math.maxInt(u32);
    pub const BuiltinOp = enum(u8) {
        unresolved = 0,
        none = 1,
        arr_push = 2,
        arr_pop = 3,
        arr_slice = 4,
        str_slice = 5,
        str_sub = 6,
        str_char_code_at = 7,
        str_index_of = 8,
        str_starts_with = 9,
        str_ends_with = 10,
        str_includes = 11,
        str_split = 12,
        str_trim = 13,
        str_char_at = 14,
        str_at = 15,
        map_get = 16,
        map_set = 17,
        set_has = 18,
        set_add = 19,
    };

    shapes: [8]u32 align(32) = @splat(empty),
    slots: [8]u32 = @splat(0),
    codes: [8]?*const fn (Frame) V = @splat(null),
    mono_shape: u32 = 0,
    epoch: u32 = 0,
    mono_poly: bool = false,
    next: u8 = 0,
    builtin_op: u8 = 0,

    pub fn builtinOp(self: *MethodIC, comptime name: []const u8) BuiltinOp {
        if (self.builtin_op == 0) {
            const op: BuiltinOp = comptime resolveBuiltinOp(name);
            self.builtin_op = @intFromEnum(op);
            return op;
        }

        return @enumFromInt(self.builtin_op);
    }

    pub fn resolveBuiltinOp(comptime name: []const u8) BuiltinOp {
        const map = .{
            .{ "push", BuiltinOp.arr_push },     .{ "pop", .arr_pop },                 .{ "slice", .arr_slice },
            .{ "substring", .str_sub },          .{ "substr", .str_sub },              .{ "charAt", .str_char_at },
            .{ "at", .str_at },                  .{ "charCodeAt", .str_char_code_at }, .{ "indexOf", .str_index_of },
            .{ "startsWith", .str_starts_with }, .{ "endsWith", .str_ends_with },      .{ "includes", .str_includes },
            .{ "split", .str_split },            .{ "trim", .str_trim },               .{ "get", .map_get },
            .{ "set", .map_set },                .{ "has", .set_has },                 .{ "add", .set_add },
        };
        inline for (map) |e| if (std.mem.eql(u8, name, e[0])) return e[1];
        return .none;
    }

    pub fn dispatchStrMode(
        op: BuiltinOp,
        comptime name: []const u8,
        base: V,
        args: []const V,
        comptime drop_base: bool,
    ) V {
        if (comptime !feat.obj_extra and std.mem.eql(u8, name, "substr")) {
            return Builtins.method(name, if (drop_base) base else base.read(), args);
        }

        defer if (drop_base) base.drop();
        defer Builtins.release(args);

        switch (op) {
            .str_trim => return StringExtra.trimUtf8(name, base),
            .str_char_at => if (args.len <= 1) {
                const a0 = if (args.len == 1) args[0] else V.undef;
                return StringExtra.charAtFast(base, a0);
            },
            .str_at => if (args.len <= 1) {
                const a0 = if (args.len == 1) args[0] else V.undef;
                return StringExtra.atFast(base, a0);
            },
            .str_starts_with, .str_ends_with, .str_includes => if (args.len <= 1 or args[1].isUndef()) {
                return StringExtra.searchUtf8NoPos(name, base.asStr().bytes, Builtins.arg(args, 0));
            },
            .arr_slice, .str_slice, .str_sub, .str_char_code_at, .str_index_of => {
                if (String.isAscii(base.asStr())) {
                    if (StringExtra.unitMethod(u8, name, base, base.asStr().bytes, args)) |res| {
                        return res;
                    }
                }
            },
            else => {},
        }
        return Builtins.string(name, base, args);
    }

    fn clampSliceIdx(f: f64, len_i: i64) i64 {
        const len_f: f64 = @floatFromInt(len_i);
        if (std.math.isNan(f) or f <= -len_f) return 0;
        if (f >= len_f) return len_i;
        const t: i64 = @intFromFloat(@trunc(f));
        return if (f < 0) len_i + t else t;
    }

    pub fn tryArrayFastMode(
        comptime name: []const u8,
        c: *Collection,
        base: V,
        args: []const V,
        comptime drop_base: bool,
    ) ?V {
        const bad = c.kind != .array or c.props != null or c.class_id != null or
            c.is_frozen or c.is_sealed or !c.is_extensible;
        if (bad) return null;
        if (comptime std.mem.eql(u8, name, "push")) {
            if (args.len == 1) {
                const v = args[0];
                const sc_ok = !v.isCol() and (!v.isCall() or v.asCall().env == null);
                const cl_ok = use_arc and v.isCol() and c.refs == 1 and !c.has_weak and v.asCol().id != c.id;
                if (sc_ok or cl_ok) {
                    if (c.items.len >= c.cap) c.reserveItems(c.items.len + 1);
                    c.items = c.items.ptr[0 .. c.items.len + 1];
                    c.items[c.items.len - 1] = v;
                    const new_len = c.items.len;
                    if (drop_base) base.drop();
                    return V.makeNum(@floatFromInt(new_len));
                }
            }
        } else if (comptime std.mem.eql(u8, name, "pop")) {
            if (args.len == 0 and c.items.len > 0 and c.data.array_extra == null) {
                const out = c.items[c.items.len - 1];
                c.items = c.items.ptr[0 .. c.items.len - 1];
                if (drop_base) base.drop();
                return out;
            }
        } else if (comptime std.mem.eql(u8, name, "slice")) {
            if (args.len <= 2 and c.data.array_extra == null) {
                const len_i: i64 = @intCast(c.items.len);
                var st: i64 = 0;
                var en: i64 = len_i;
                if (args.len >= 1 and !args[0].isUndef()) {
                    if (!args[0].isNum()) return null;
                    const f = args[0].asNum();
                    st = clampSliceIdx(f, len_i);
                }
                if (args.len >= 2 and !args[1].isUndef()) {
                    if (!args[1].isNum()) return null;
                    const f = args[1].asNum();
                    en = clampSliceIdx(f, len_i);
                }
                if (st >= en) {
                    if (drop_base) base.drop();
                    return Collection.make(true, &.{});
                }
                const s_u: usize = @intCast(st);
                const e_u: usize = @intCast(en);
                const out = Collection.make(true, &.{});
                out.asCol().allocItems(e_u - s_u);
                for (out.asCol().items, c.items[s_u..e_u]) |*dst, src| dst.* = src.read();
                if (drop_base) base.drop();
                return out;
            }
        }
        return null;
    }

    pub inline fn isStrOp(op: BuiltinOp) bool {
        return switch (op) {
            .arr_slice,
            .str_slice,
            .str_sub,
            .str_char_code_at,
            .str_index_of,
            .str_starts_with,
            => true,
            .str_ends_with,
            .str_includes,
            .str_split,
            .str_trim,
            .str_char_at,
            .str_at,
            => true,
            else => false,
        };
    }

    pub inline fn tryMapSetFastMode(
        comptime op: BuiltinOp,
        c: *Collection,
        base: V,
        args: []const V,
        comptime drop_base: bool,
    ) ?V {
        if (c.props != null or c.has_proto or c.class_id != null) return null;
        if (comptime op == .map_get) {
            if (c.kind != .map) return null;
            defer Builtins.release(args);
            defer if (drop_base) base.drop();
            return c.data.table.?.get(Builtins.arg(args, 0));
        } else if (comptime op == .map_set) {
            if (c.kind != .map or !use_arc) return null;
            defer Builtins.release(args);
            c.data.table.?.set(c, Builtins.arg(args, 0), Builtins.arg(args, 1), false);
            if (drop_base) return base;
            return base.read();
        } else if (comptime op == .set_has) {
            if (c.kind != .set) return null;
            defer Builtins.release(args);
            defer if (drop_base) base.drop();
            return V.makeBool(c.data.table.?.has(Builtins.arg(args, 0)));
        } else if (comptime op == .set_add) {
            if (c.kind != .set or !use_arc) return null;
            defer Builtins.release(args);
            c.data.table.?.set(c, Builtins.arg(args, 0), .undef, true);
            if (drop_base) return base;
            return base.read();
        }
        return null;
    }

    inline fn lookup(self: *const MethodIC, shape: u32, ep: u32) ?usize {
        if (self.epoch != ep or shape == 0 or shape == ShapeTable.dict_shape) return null;
        const v_shapes: @Vector(8, u32) = self.shapes;
        const mask: u8 = @bitCast(v_shapes == @as(@Vector(8, u32), @splat(shape)));
        if (mask != 0) return @ctz(mask);
        return null;
    }

    inline fn noteMono(self: *MethodIC, shape: u32, idx: usize) void {
        if (idx == 0 and !self.mono_poly and (self.mono_shape == 0 or self.mono_shape == shape)) {
            self.mono_shape = shape;
        } else if (self.mono_shape != shape or idx != 0) {
            self.mono_shape, self.mono_poly = .{ 0, true };
        }
    }

    fn record(self: *MethodIC, shape: u32, slot_idx: u32, code: ?*const fn (Frame) V, ep: u32) void {
        if (shape == 0 or shape == empty) return;

        if (self.epoch != ep) {
            self.shapes, self.mono_shape, self.mono_poly, self.epoch = .{ @splat(empty), 0, false, ep };
        }
        inline for (0..8) |i| if (self.shapes[i] == empty or self.shapes[i] == shape) {
            self.shapes[i], self.slots[i], self.codes[i] = .{ shape, slot_idx, code };
            self.noteMono(shape, i);
            return;
        };

        const v: usize = self.next & 7;
        self.next +%= 1;
        self.shapes[v], self.slots[v], self.codes[v] = .{ shape, slot_idx, code };
        self.noteMono(shape, v);
    }
};
