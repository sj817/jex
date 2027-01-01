// JSON.rawJSON, shape serializer cache, and plain-object fast helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const JsonBuiltin = _zls.JsonBuiltin;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const StubCache = _zls.StubCache;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const JsonFast = struct {
    const max_depth = JsonBuiltin.max_depth;
    fn isRawJsonObj(v: V) bool {
        if (!v.isCol() or v.asCol().kind != .object or !v.asCol().is_frozen or !v.asCol().has_proto) {
            return false;
        }

        const tag = v.asCol().lookup("\x00tag") orelse return false;
        return tag.*.isStr() and std.mem.eql(u8, tag.asStr().bytes, "RawJSON");
    }

    fn isRawJSON(args: []const V) V {
        defer Builtins.release(args);

        return boolean(isRawJsonObj(Builtins.arg(args, 0)));
    }

    fn isValidRawPrimitive(bytes: []const u8) bool {
        var sc = std.json.Scanner.initCompleteInput(allocator, bytes);
        defer sc.deinit();

        const kind = sc.peekNextTokenType() catch return false;
        if (kind == .object_begin or kind == .array_begin or kind == .end_of_document) {
            return false;
        }

        sc.skipValue() catch |e| {
            if (e == error.OutOfMemory) @panic("out of memory");
            return false;
        };
        const tail = sc.next() catch |e| {
            if (e == error.OutOfMemory) @panic("out of memory");
            return false;
        };
        return tail == .end_of_document;
    }

    fn rawJSON(args: []const V) V {
        defer Builtins.release(args);

        const a0 = Builtins.arg(args, 0);
        if (comptime feat.symbol) {
            if (a0.isCol() and a0.asCol().kind == .symbol) {
                return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
            }
        }

        const ok_col = !a0.isCol() or ((comptime feat.bigint) and a0.asCol().kind == .bigint) or
            ((comptime feat.binary) and a0.asCol().kind == .bytes);
        if (a0.isCall() or !ok_col) return Flow.throwError("SyntaxError", "Invalid raw JSON");
        const s_v =
            if (a0.isStr())
                a0.read()
            else
                NumberBuiltin.stringCall(&.{a0.read()});
        const bytes = s_v.asStr().bytes;
        if (bytes.len == 0 or
            std.mem.indexOfScalar(u8, " \t\r\n", bytes[0]) != null or
            std.mem.indexOfScalar(u8, " \t\r\n", bytes[bytes.len - 1]) != null or
            !isValidRawPrimitive(bytes))
        {
            s_v.drop();
            return Flow.throwError("SyntaxError", "Invalid raw JSON");
        }

        const obj = Collection.make(
            false,
            &.{ str("\x00tag"), str("RawJSON"), str("\x00proto"), .nil, str("rawJSON"), s_v },
        );
        obj.asCol().is_frozen = true;
        obj.asCol().is_sealed = true;
        obj.asCol().is_extensible = false;
        return obj;
    }

    const max_ser_prefix_bytes: usize = 1024;
    const ShapeSerEntry = struct {
        shape_id: u32 = 0,
        key_count: u8 = 0,
        is_simple: bool = false,
        has_prefixes: bool = false,
        is_ascii: bool = true,
        valid: bool = false,
        no_to_json: bool = false,
        epoch: u32 = 0,
        offs: [ShapeTable.max_dense_props]u16 = .{0} ** ShapeTable.max_dense_props,
        lens: [ShapeTable.max_dense_props]u16 = .{0} ** ShapeTable.max_dense_props,
        buf: [max_ser_prefix_bytes]u8 = undefined,

        inline fn prefix(self: *const ShapeSerEntry, k: usize) []const u8 {
            return self.buf[self.offs[k]..][0..self.lens[k]];
        }
    };

    var shape_ser_cache: [128]ShapeSerEntry = [_]ShapeSerEntry{.{}} ** 128;

    fn lookupShapeSer(shape_id: u32, count: usize) *ShapeSerEntry {
        const ep = StubCache.curEpoch();
        const ser_entry = &shape_ser_cache[shape_id & 127];
        if (ser_entry.valid and
            ser_entry.shape_id == shape_id and
            ser_entry.key_count == count and
            ser_entry.epoch == ep)
        {
            return ser_entry;
        }
        ser_entry.valid = true;
        ser_entry.shape_id = shape_id;
        ser_entry.key_count = @intCast(count);
        ser_entry.is_simple = false;
        ser_entry.has_prefixes = false;
        ser_entry.is_ascii = true;
        ser_entry.no_to_json = false;
        ser_entry.epoch = ep;

        var kbuf: [ShapeTable.max_dense_props]V = undefined;
        if (ShapeTable.fillKeys(shape_id, kbuf[0..count]) != count) return ser_entry;
        var pos: usize = 0;
        var fit = true;
        var has_tj = false;

        for (kbuf[0..count], 0..) |kv, k| {
            const kb = kv.asStr().bytes;
            if (std.mem.eql(u8, kb, "toJSON")) has_tj = true;
            if (kb.len > 0 and
                (kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null)))
            {
                return ser_entry;
            }
            if (!fit or pos + kb.len + 4 > max_ser_prefix_bytes) {
                fit = false;
                continue;
            }

            const start = pos;
            ser_entry.buf[pos] = ',';
            ser_entry.buf[pos + 1] = '"';
            pos += 2;
            for (kb) |b| {
                if (b < 0x20 or b == '"' or b == '\\') {
                    fit = false;
                    break;
                }

                if (b >= 0x80) ser_entry.is_ascii = false;
                ser_entry.buf[pos] = b;
                pos += 1;
            }

            if (!fit) continue;
            ser_entry.buf[pos] = '"';
            ser_entry.buf[pos + 1] = ':';
            pos += 2;
            ser_entry.offs[k] = @intCast(start);
            ser_entry.lens[k] = @intCast(pos - start);
        }

        ser_entry.is_simple = true;
        ser_entry.has_prefixes = fit;
        ser_entry.no_to_json = !has_tj;
        return ser_entry;
    }

    inline fn writeSmallU32Assume(out: *std.ArrayList(u8), u: u32) void {
        const d2 = String.digits2;
        if (u < 10) return out.appendAssumeCapacity(@intCast('0' + u));
        if (u < 100) return out.appendSliceAssumeCapacity(d2[u * 2 ..][0..2]);
        if (u < 1000) {
            out.appendAssumeCapacity(@intCast('0' + u / 100));
            return out.appendSliceAssumeCapacity(d2[(u % 100) * 2 ..][0..2]);
        }
        if (u < 10000) {
            out.appendSliceAssumeCapacity(d2[(u / 100) * 2 ..][0..2]);
            return out.appendSliceAssumeCapacity(d2[(u % 100) * 2 ..][0..2]);
        }
        const rem = u % 10000;
        out.appendAssumeCapacity(@intCast('0' + u / 10000));
        out.appendSliceAssumeCapacity(d2[(rem / 100) * 2 ..][0..2]);
        out.appendSliceAssumeCapacity(d2[(rem % 100) * 2 ..][0..2]);
    }

    fn isSimplePlainObject(c: *const Collection) bool {
        if (c.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            if (ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]) != c.items.len) return false;
            for (kbuf[0..c.items.len]) |kv| {
                const kb = kv.asStr().bytes;
                if (kb.len == 0) continue;
                if (kb[0] == 0) return false;
                if (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null) return false;
            }
            return true;
        }
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) {
            if (!c.items[i].isStr()) return false;
            const kb = c.items[i].asStr().bytes;
            if (kb.len > 0 and
                (kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null)))
            {
                return false;
            }
        }
        return true;
    }

    fn pushAncestor(stack_buf: *[max_depth]u64, stack_len: *usize, id: u64) bool {
        for (stack_buf[0..stack_len.*]) |active_id| {
            if (active_id == id) {
                return !Flow.throwError("TypeError", "Converting circular structure to JSON").isUndef();
            }
        }
        if (stack_len.* >= max_depth) {
            return !Flow.throwError("RangeError", "Maximum JSON depth exceeded").isUndef();
        }
        stack_buf[stack_len.*] = id;
        stack_len.* += 1;
        return true;
    }
};
