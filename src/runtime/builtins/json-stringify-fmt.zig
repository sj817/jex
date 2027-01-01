// JSON.stringify string escaping and numeric formatting helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const CallableProps = _zls.CallableProps;
const Class = _zls.Class;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const JsonBuiltin = _zls.JsonBuiltin;
const JsonFast = _zls.JsonFast;
const JsonStringify = _zls.JsonStringify;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NumberConv = _zls.NumberConv;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const JsonStringifyFmt = struct {
    const lookupShapeSer = JsonFast.lookupShapeSer;
    const isOmitted = JsonStringify.Serializer.isOmitted;
    const ShapeSerEntry = JsonFast.ShapeSerEntry;
    pub const esc_lut: [256]u8 = blk: {
        var t: [256]u8 = @splat(0);
        for (0..0x20) |c| t[c] = 1;
        t['"'], t['\\'], t[0x08], t[0x0C], t['\n'], t['\r'], t['\t'] =
            .{ '"', '\\', 'b', 'f', 'n', 'r', 't' };
        break :blk t;
    };
    pub fn writeEscapedTail(self: anytype, s: []const u8, first_esc: usize) void {
        var i: usize, var start: usize = .{ first_esc, 0 };
        const v_sp: @Vector(16, u8) = @splat(0x20);
        const v_q: @Vector(16, u8) = @splat('"');
        const v_bs: @Vector(16, u8) = @splat('\\');
        const v_hi: @Vector(16, u8) = @splat(0x7F);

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
            if (e != 1) {
                self.putSlice(&.{ '\\', e });
            } else {
                self.putSlice(&.{ '\\', 'u', '0', '0', "0123456789abcdef"[b >> 4], "0123456789abcdef"[b & 0xF] });
            }
            i += 1;
            start = i;
        }

        if (start < s.len) self.putSlice(s[start..]);
        self.putByte('"');
    }

    pub fn writeString(self: anytype, s: []const u8) void {
        self.out.ensureUnusedCapacity(allocator, s.len + 2) catch @panic("out of memory");
        self.out.appendAssumeCapacity('"');
        var i: usize = 0;
        const v_sp: @Vector(16, u8) = @splat(0x20);
        const v_q: @Vector(16, u8) = @splat('"');
        const v_bs: @Vector(16, u8) = @splat('\\');
        const v_hi: @Vector(16, u8) = @splat(0x7F);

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

    pub inline fn writeI32Assume(self: anytype, iv: i32) void {
        if (iv >= 0 and iv <= 99999) return JsonBuiltin.writeSmallU32Assume(&self.out, @intCast(iv));
        var buf: [16]u8 = undefined;
        self.out.appendSliceAssumeCapacity(String.formatI32(iv, &buf));
    }

    pub inline fn writeNumFast(self: anytype, n: f64, val: V, comptime checked: bool) void {
        if (n >= -2147483648.0 and n <= 2147483647.0) {
            const iv: i32 = @intFromFloat(n);
            if (@as(f64, @floatFromInt(iv)) == n) {
                if (comptime !checked) {
                    self.out.ensureUnusedCapacity(allocator, 12) catch @panic("out of memory");
                }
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

    pub fn writePrimitive(self: anytype, val: V) void {
        switch (val.view()) {
            .nil => self.putSlice("null"),
            .boolean => |b| self.putSlice(if (b) "true" else "false"),
            .str => |s| self.writeString(s.bytes),
            .num => |n| self.writeNumFast(n, val, false),
            else => unreachable,
        }
    }

    pub fn writeKeyPrefix(self: anytype, key: []const u8, wrote_any: *bool) void {
        if (wrote_any.*) self.putByte(',');
        wrote_any.* = true;
        if (self.gap.len > 0) self.writeIndent();
        self.writeString(key);
        self.putSlice(if (self.gap.len > 0) ": " else ":");
    }

    pub fn findClassToJson(slot: usize) bool {
        var c: ?usize = slot;
        while (c) |id| : (c = Class.table[id].parent) {
            if (Class.find(id, .method, "toJSON") != null) return true;
        }
        return false;
    }

    pub inline fn needsPrepare(self: anytype, v: V) bool {
        if (self.replacer_fn != null) return true;
        if (!v.isCol()) return false;
        const c = v.asCol();
        return switch (c.kind) {
            .date, .url, .x509_cert => true,
            .bytes => blk: {
                if (comptime feat.binary) break :blk c.data.bytes.?.is_buffer;
                break :blk false;
            },
            .object => !c.is_class and
                (c.lookup("toJSON") != null or (c.class_id != null and findClassToJson(c.class_id.?))),
            else => false,
        };
    }

    pub fn prepareValue(self: anytype, key: []const u8, raw: V) ?V {
        var current = raw.read();
        if (current.isCol()) switch (current.asCol().kind) {
            .date => if (comptime feat.date)
                current.replace(DateBuiltin.toJson(current.asCol().data.time_ms)),
            .url => if (comptime feat.url) current.replace(UrlBuiltin.toJson(current.asCol().data.url.?)),
            .bytes => if (comptime feat.binary) {
                if (current.asCol().data.bytes.?.is_buffer) {
                    current.replace(BufferBuiltin.toJson(current.asCol().data.bytes.?));
                }
            },
            .x509_cert => if (comptime feat.crypto_asym) {
                const der = current.asCol().data.x509_cert.?.der;
                current.replace(String.adopt(NodeCryptoAsym.encodePem("CERTIFICATE", der)));
            },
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
            } else if (current.asCol().class_id) |cid| {
                if (findClassToJson(cid)) {
                    current = Flow.checked(Class.call("toJSON", cid, current, &.{String.copy(key)})) orelse
                        return null;
                }
            }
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

    pub inline fn pushAncestor(self: anytype, id: u64) bool {
        return JsonBuiltin.pushAncestor(&self.stack_buf, &self.stack_len, id);
    }

    const isSimplePlainObject = JsonBuiltin.isSimplePlainObject;

    pub fn writeUnprepared(self: anytype, val: V) bool {
        if (!val.isCol()) return blk: {
            self.writePrimitive(val);
            break :blk true;
        };
        const hold = if (use_arc) val.read() else val;
        defer if (use_arc) hold.drop();
        return self.writeValue(hold);
    }

    pub inline fn colNeedsPrepare(c: *Collection) bool {
        return switch (c.kind) {
            .array => false,
            .object => !c.is_class and
                (c.lookup("toJSON") != null or (c.class_id != null and findClassToJson(c.class_id.?))),
            .date, .url, .x509_cert => true,
            .bytes => blk: {
                if (comptime feat.binary) break :blk c.data.bytes.?.is_buffer;
                break :blk false;
            },
            else => false,
        };
    }

    pub inline fn putCachedPrefix(self: anytype, pfx: []const u8, wrote_any: *bool) void {
        const slice = if (wrote_any.*) pfx else pfx[1..];
        if (self.out.capacity - self.out.items.len < slice.len + 48) {
            self.out.ensureUnusedCapacity(allocator, slice.len + 128) catch @panic("out of memory");
        }
        self.out.appendSliceAssumeCapacity(slice);
        wrote_any.* = true;
    }

    pub fn writeObjectCached(self: anytype, c: *Collection, ser_entry: *const ShapeSerEntry) bool {
        if (!ser_entry.is_ascii) self.out_ascii = false;
        const need_cap: usize = @max(640, c.items.len * 64 + 64);
        if (self.out.capacity - self.out.items.len < need_cap) {
            self.out.ensureUnusedCapacity(allocator, need_cap) catch @panic("out of memory");
        }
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
};
