// Native node:v8 heap statistics, cachedDataVersionTag and structured binary serialize/deserialize.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BigIntObj = _zls.BigIntObj;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const DataViewObj = _zls.DataViewObj;
const Flow = _zls.Flow;
const Pack = _zls.Pack;
const RegexBuiltin = _zls.RegexBuiltin;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;
var pending: ?V = null;
// @jex-zls:end
pub const NodeV8 = struct {
    const max_depth: usize = 256;
    const header_b0: u8 = 0xFF;
    const header_b1: u8 = 0x0F;

    fn getHeapStatistics(args: []const V) V {
        defer Builtins.release(args);
        const used_u: u64 = @intCast(live_bytes);
        const peak_u: u64 = @intCast(@max(peak_bytes, live_bytes));

        const total_u: u64 = peak_u + 65536;
        const limit_u: u64 = @max(@as(u64, 2147483648), total_u);
        const avail_u: u64 = limit_u - used_u;
        return Collection.make(false, &.{
            str("total_heap_size"),             num(@floatFromInt(total_u)),
            str("total_heap_size_executable"),  num(0),
            str("total_physical_size"),         num(@floatFromInt(total_u)),
            str("total_available_size"),        num(@floatFromInt(avail_u)),
            str("used_heap_size"),              num(@floatFromInt(used_u)),
            str("heap_size_limit"),             num(@floatFromInt(limit_u)),
            str("malloced_memory"),             num(@floatFromInt(used_u)),
            str("peak_malloced_memory"),        num(@floatFromInt(peak_u)),
            str("does_zap_garbage"),            num(0),
            str("number_of_native_contexts"),   num(1),
            str("number_of_detached_contexts"), num(0),
            str("total_global_handles_size"),   num(8192),
            str("used_global_handles_size"),    num(0),
            str("external_memory"),             num(0),
        });
    }

    fn makeHeapSpace(name: []const u8, sz: u64, used: u64, avail: u64, phys: u64) V {
        return Collection.make(false, &.{
            str("space_name"),           str(name),
            str("space_size"),           num(@floatFromInt(sz)),
            str("space_used_size"),      num(@floatFromInt(used)),
            str("space_available_size"), num(@floatFromInt(avail)),
            str("physical_space_size"),  num(@floatFromInt(phys)),
        });
    }

    fn getHeapSpaceStatistics(args: []const V) V {
        defer Builtins.release(args);
        const used_u: u64 = @intCast(live_bytes);
        const old_sz: u64 = @as(u64, @intCast(@max(peak_bytes, live_bytes))) + 65536;

        const ro = makeHeapSpace("read_only_space", 65536, 65536, 0, 65536);
        const young = makeHeapSpace("new_space", 1048576, 0, 1048576, 1048576);
        const old = makeHeapSpace("old_space", old_sz, used_u, old_sz - used_u, old_sz);
        return Collection.make(true, &.{ ro, young, old });
    }

    fn cachedDataVersionTag(args: []const V) V {
        defer Builtins.release(args);
        return num(1785034753.0);
    }

    fn serError(msg: []const u8) bool {
        _ = Flow.throwError("Error", msg);
        return false;
    }

    fn writeByte(out: *std.ArrayList(u8), b: u8) void {
        out.append(allocator, b) catch @panic("out of memory");
    }

    fn writeU32(out: *std.ArrayList(u8), val: u32) void {
        var buf: [4]u8 = undefined;
        std.mem.writeInt(u32, &buf, val, .little);
        out.appendSlice(allocator, &buf) catch @panic("out of memory");
    }

    fn writeU64(out: *std.ArrayList(u8), val: u64) void {
        var buf: [8]u8 = undefined;
        std.mem.writeInt(u64, &buf, val, .little);
        out.appendSlice(allocator, &buf) catch @panic("out of memory");
    }

    fn writeBytes(out: *std.ArrayList(u8), bytes: []const u8) bool {
        if (bytes.len > std.math.maxInt(u32)) return serError("could not be cloned.");
        writeU32(out, @intCast(bytes.len));
        out.appendSlice(allocator, bytes) catch @panic("out of memory");

        return true;
    }

    fn writeErrorObj(out: *std.ArrayList(u8), c: *Collection, depth: usize) bool {
        const name_b: []const u8 =
            if (c.lookup("name")) |ns|
                (if (ns.*.isStr()) ns.asStr().bytes else "Error")
            else
                "Error";
        const msg_b: []const u8 =
            if (c.lookup("message")) |ms|
                (if (ms.*.isStr()) ms.asStr().bytes else "")
            else
                "";
        writeByte(out, 0x10);

        if (!writeBytes(out, name_b)) return false;
        if (!writeBytes(out, msg_b)) return false;
        if (c.lookup("cause")) |cs| {
            writeByte(out, 1);

            return writeVal(out, cs.*, depth + 1);
        }
        writeByte(out, 0);
        return true;
    }

    fn writePlainObject(out: *std.ArrayList(u8), c: *Collection, depth: usize) bool {
        if (c.is_class) return serError("could not be cloned.");
        if (c.is_error) return writeErrorObj(out, c, depth);
        if (c.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;

            const n = ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]);
            if (n > std.math.maxInt(u32)) return serError("could not be cloned.");
            writeByte(out, 0x0A);
            writeU32(out, @intCast(n));
            for (0..n) |i| {
                if (!writeBytes(out, kbuf[i].asStr().bytes)) return false;
                if (!writeVal(out, c.items[i], depth + 1)) return false;
            }
            return true;
        }
        var pair_count: usize = 0;
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) {
            if (c.items[i].isStr()) pair_count += 1;
        }
        if (pair_count > std.math.maxInt(u32)) return serError("could not be cloned.");
        writeByte(out, 0x0A);
        writeU32(out, @intCast(pair_count));
        i = 0;
        while (i < c.items.len) : (i += 2) {
            if (!c.items[i].isStr()) continue;
            if (!writeBytes(out, c.items[i].asStr().bytes)) return false;
            if (!writeVal(out, c.items[i + 1], depth + 1)) return false;
        }
        return true;
    }

    fn writeCollection(out: *std.ArrayList(u8), c: *Collection, depth: usize) bool {
        switch (c.kind) {
            .bigint => if (comptime feat.bigint) {
                const dec = c.data.bigint.?.toDecimalAlloc();
                defer allocator.free(dec);
                writeByte(out, 0x06);
                return writeBytes(out, dec);
            } else return serError("could not be cloned."),
            .date => {
                writeByte(out, 0x07);
                writeU64(out, @bitCast(c.data.time_ms));
                return true;
            },
            .regexp => if (comptime feat.regex) {
                const re = c.data.regex.?;
                writeByte(out, 0x08);
                if (!writeBytes(out, re.source)) return false;
                return writeBytes(out, re.flags_str);
            } else return serError("could not be cloned."),
            .array => {
                if (c.items.len > std.math.maxInt(u32)) {
                    return serError("could not be cloned.");
                }
                writeByte(out, 0x09);
                writeU32(out, @intCast(c.items.len));
                for (c.items) |item| {
                    if (!writeVal(out, item, depth + 1)) return false;
                }
                return true;
            },
            .object => return writePlainObject(out, c, depth),
            .map, .set => {
                const table = c.data.table.?;
                if (table.count > std.math.maxInt(u32)) {
                    return serError("could not be cloned.");
                }
                writeByte(out, if (c.kind == .map) 0x0B else 0x0C);
                writeU32(out, @intCast(table.count));
                for (table.entries.items) |row| {
                    if (!row.active) continue;
                    if (!writeVal(out, row.key, depth + 1)) return false;
                    if (c.kind == .map and !writeVal(out, row.value, depth + 1)) return false;
                }
                return true;
            },
            .array_buffer => {
                const ab = c.data.array_buffer.?;
                if (ab.resizable) {
                    writeByte(out, 0x12);
                    writeU32(out, @intCast(ab.max_byte_len));
                    return writeBytes(out, ab.sliceBytes());
                }
                writeByte(out, 0x0D);
                return writeBytes(out, ab.sliceBytes());
            },
            .bytes => {
                const view = c.data.bytes.?;
                writeByte(out, 0x0E);
                writeByte(out, if (view.is_buffer) 1 else 0);
                return writeBytes(out, view.slice());
            },
            .typed_array => {
                const ta = c.data.typed_array.?;
                writeByte(out, 0x0F);
                writeByte(out, @intFromEnum(ta.elem_kind));
                return writeBytes(out, ta.byteSlice());
            },
            .data_view => {
                writeByte(out, 0x11);
                return writeBytes(out, c.data.data_view.?.slice());
            },
            else => return serError("could not be cloned."),
        }
    }

    fn writeVal(out: *std.ArrayList(u8), v: V, depth: usize) bool {
        if (depth > max_depth) return serError("Maximum serialization depth exceeded");
        switch (v.view()) {
            .undef => writeByte(out, 0x00),
            .nil => writeByte(out, 0x01),
            .boolean => |b| writeByte(out, if (b) 0x03 else 0x02),
            .num => |n| {
                writeByte(out, 0x04);
                writeU64(out, @bitCast(n));
            },
            .str => |s| {
                writeByte(out, 0x05);
                return writeBytes(out, s.bytes);
            },
            .collection => |c| return writeCollection(out, c, depth),
            .callable => return serError("could not be cloned."),
        }
        return true;
    }

    fn serialize(args: []const V) V {
        defer Builtins.release(args);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, &.{ header_b0, header_b1 }) catch @panic("out of memory");
        if (!writeVal(&out, Builtins.arg(args, 0), 0)) return .undef;
        return BufferBuiltin.makeFromRaw(out.toOwnedSlice(allocator) catch @panic("out of memory"), true);
    }

    fn failDeser() ?V {
        _ = Flow.throwError("Error", "Unable to deserialize cloned data.");
        return null;
    }

    fn readU8(raw: []const u8, pos: *usize) ?u8 {
        if (pos.* >= raw.len) return null;
        const b = raw[pos.*];
        pos.* += 1;
        return b;
    }

    fn readU32(raw: []const u8, pos: *usize) ?u32 {
        if (raw.len - pos.* < 4) return null;
        const val = std.mem.readInt(u32, raw[pos.*..][0..4], .little);
        pos.* += 4;
        return val;
    }

    fn readU64(raw: []const u8, pos: *usize) ?u64 {
        if (raw.len - pos.* < 8) return null;
        const val = std.mem.readInt(u64, raw[pos.*..][0..8], .little);
        pos.* += 8;
        return val;
    }

    fn readSlice(raw: []const u8, pos: *usize) ?[]const u8 {
        const n = readU32(raw, pos) orelse return null;
        if (n > raw.len - pos.*) return null;
        const out = raw[pos.*..][0..n];
        pos.* += n;
        return out;
    }

    fn decodeArray(raw: []const u8, pos: *usize, depth: usize) ?V {
        const count = readU32(raw, pos) orelse return failDeser();
        if (count > raw.len - pos.*) return failDeser();
        var pack: Pack = .{};
        defer pack.free();
        for (0..count) |_| {
            const item = decodeVal(raw, pos, depth + 1) orelse {
                Builtins.release(pack.values.items);
                return null;
            };
            pack.add(item);
        }
        return Collection.make(true, pack.values.items);
    }

    fn decodeObject(raw: []const u8, pos: *usize, depth: usize) ?V {
        const count = readU32(raw, pos) orelse return failDeser();
        if (count > (raw.len - pos.*) / 5) return failDeser();
        var pack: Pack = .{};
        defer pack.free();
        for (0..count) |_| {
            const k_bytes = readSlice(raw, pos) orelse {
                Builtins.release(pack.values.items);
                return failDeser();
            };
            const val = decodeVal(raw, pos, depth + 1) orelse {
                Builtins.release(pack.values.items);
                return null;
            };
            pack.field(RtHelpers.makeStr(k_bytes), val);
        }
        return Collection.make(false, pack.values.items);
    }

    fn decodeTable(raw: []const u8, pos: *usize, depth: usize, is_map: bool) ?V {
        const count = readU32(raw, pos) orelse return failDeser();
        const min_entry: usize = if (is_map) 2 else 1;
        if (count > (raw.len - pos.*) / min_entry) return failDeser();
        const res = Collection.makeTable(if (is_map) .map else .set);
        for (0..count) |_| {
            const k = decodeVal(raw, pos, depth + 1) orelse {
                res.drop();
                return null;
            };
            defer k.drop();
            if (is_map) {
                const val = decodeVal(raw, pos, depth + 1) orelse {
                    res.drop();
                    return null;
                };
                defer val.drop();
                res.asCol().data.table.?.set(res.asCol(), k, val, false);
            } else {
                res.asCol().data.table.?.set(res.asCol(), k, .undef, true);
            }
        }
        return res;
    }

    fn decodeError(raw: []const u8, pos: *usize, depth: usize) ?V {
        const name_b = readSlice(raw, pos) orelse return failDeser();
        const msg_b = readSlice(raw, pos) orelse return failDeser();
        const has_cause = readU8(raw, pos) orelse return failDeser();
        if (has_cause > 1) return failDeser();
        var pack: Pack = .{};
        defer pack.free();
        pack.add(str("name"));
        pack.add(RtHelpers.makeStr(name_b));
        pack.add(str("message"));
        pack.add(RtHelpers.makeStr(msg_b));
        if (has_cause == 1) {
            const cause = decodeVal(raw, pos, depth + 1) orelse {
                Builtins.release(pack.values.items);
                return null;
            };
            pack.add(str("cause"));
            pack.add(cause);
        }
        const obj = Collection.make(false, pack.values.items);
        obj.asCol().is_error = true;
        return obj;
    }

    fn decodeBinary(tag_b: u8, raw: []const u8, pos: *usize) ?V {
        if (tag_b == 0x0D) {
            const bytes = readSlice(raw, pos) orelse return failDeser();
            const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
            return Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(copy)));
        }
        if (tag_b == 0x12) {
            const max_len = readU32(raw, pos) orelse return failDeser();
            const bytes = readSlice(raw, pos) orelse return failDeser();
            if (max_len < bytes.len or max_len > BufferBuiltin.max_bytes) return failDeser();
            const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
            const ab = ArrayBufferObj.wrap(ByteStorage.adopt(copy));
            ab.resizable = true;
            ab.max_byte_len = max_len;
            return Collection.makeArrayBuffer(ab);
        }
        if (tag_b == 0x0E) {
            const flag = readU8(raw, pos) orelse return failDeser();
            if (flag > 1) return failDeser();
            const bytes = readSlice(raw, pos) orelse return failDeser();
            const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
            return BufferBuiltin.makeFromRaw(copy, flag == 1);
        }
        if (tag_b == 0x0F) {
            const kind_b = readU8(raw, pos) orelse return failDeser();
            const kind_count = @typeInfo(TypedArrayObj.ElemKind).@"enum".fields.len;
            if (kind_b >= kind_count) return failDeser();
            const kind: TypedArrayObj.ElemKind = @enumFromInt(kind_b);
            const bytes = readSlice(raw, pos) orelse return failDeser();
            const es = TypedArrayObj.elemSize(kind);
            if (bytes.len % es != 0) return failDeser();
            const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
            const st = ByteStorage.adopt(copy);
            return Collection.makeTypedArray(TypedArrayObj.initObj(st, 0, 0, bytes.len / es, kind));
        }
        const bytes = readSlice(raw, pos) orelse return failDeser();
        const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
        return Collection.makeDataView(DataViewObj.initObj(ByteStorage.adopt(copy), 0, 0, copy.len));
    }

    fn decodeVal(raw: []const u8, pos: *usize, depth: usize) ?V {
        if (depth > max_depth) return failDeser();
        const tag_b = readU8(raw, pos) orelse return failDeser();
        return switch (tag_b) {
            0x00 => .undef,
            0x01 => .nil,
            0x02 => boolean(false),
            0x03 => boolean(true),
            0x04 => num(@bitCast(readU64(raw, pos) orelse return failDeser())),
            0x05 => RtHelpers.makeStr(readSlice(raw, pos) orelse return failDeser()),
            0x06 => if (comptime feat.bigint) blk: {
                const s = readSlice(raw, pos) orelse break :blk failDeser();
                if (s.len == 0) break :blk failDeser();
                const obj = BigIntObj.fromStringBase(s) orelse break :blk failDeser();
                break :blk BigIntBuiltin.make(obj);
            } else failDeser(),
            0x07 => Collection.makeDate(@bitCast(readU64(raw, pos) orelse return failDeser())),
            0x08 => if (comptime feat.regex) blk: {
                const pat = readSlice(raw, pos) orelse break :blk failDeser();
                const flags = readSlice(raw, pos) orelse break :blk failDeser();
                const re_v = RegexBuiltin.create(
                    &.{ RtHelpers.makeStr(pat), RtHelpers.makeStr(flags) },
                    true,
                );
                if (pending != null) {
                    Flow.caught().drop();
                    re_v.drop();
                    break :blk failDeser();
                }
                break :blk re_v;
            } else failDeser(),
            0x09 => decodeArray(raw, pos, depth),
            0x0A => decodeObject(raw, pos, depth),
            0x0B => decodeTable(raw, pos, depth, true),
            0x0C => decodeTable(raw, pos, depth, false),
            0x0D, 0x0E, 0x0F, 0x11, 0x12 => decodeBinary(tag_b, raw, pos),
            0x10 => decodeError(raw, pos, depth),
            else => failDeser(),
        };
    }

    fn deserialize(args: []const V) V {
        defer Builtins.release(args);
        const raw = BinaryViews.extractBytes(Builtins.arg(args, 0)) orelse
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"buffer\" argument must be an instance of Buffer, TypedArray, or DataView",
            );
        if (raw.len < 2 or raw[0] != header_b0 or raw[1] != header_b1)
            return Flow.throwError("Error", "Unable to deserialize cloned data.");
        var pos: usize = 2;
        return decodeVal(raw, &pos, 0) orelse .undef;
    }
};
