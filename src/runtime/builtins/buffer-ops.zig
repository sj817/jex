// Buffer & Uint8Array static helpers and instance operations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const BufferExtra = _zls.BufferExtra;
const BufferVarInt = _zls.BufferVarInt;
const Builtins = _zls.Builtins;
const ByteView = _zls.ByteView;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const BufferOps = struct {
    const eq = std.mem.eql;

    fn isBuffer(args: []const V) V {
        defer Builtins.release(args);

        const v = Builtins.arg(args, 0);
        return boolean(v.isCol() and v.asCol().kind == .bytes and v.asCol().data.bytes.?.is_buffer);
    }

    fn byteLength(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (BinaryViews.extractBytes(first)) |bs| return Builtins.size(bs.len);
        if (!first.isStr()) {
            return Flow.throwError("TypeError", "Argument must be a string or Buffer");
        }

        const enc = BufferBuiltin.parseEncoding(Builtins.arg(args, 1)) orelse
            return Flow.throwError("TypeError", "Unknown encoding");
        const s = first.asStr();
        if (enc == .utf8) return Builtins.size(s.bytes.len);
        if ((enc == .ascii or enc == .latin1) and String.isAscii(s)) {
            return Builtins.size(s.bytes.len);
        }

        if (enc == .utf16le and String.isAscii(s)) return Builtins.size(s.bytes.len * 2);
        const bytes = BufferBuiltin.encodeString(s.bytes, enc);
        defer allocator.free(bytes);

        return Builtins.size(bytes.len);
    }

    fn compareSlices(a: []const u8, b: []const u8) f64 {
        return switch (std.mem.order(u8, a, b)) {
            .lt => -1.0,
            .eq => 0.0,
            .gt => 1.0,
        };
    }

    fn bufferCompare(args: []const V) V {
        defer Builtins.release(args);

        const a = Builtins.arg(args, 0);
        const b = Builtins.arg(args, 1);
        if (!a.isCol() or a.asCol().kind != .bytes or !b.isCol() or b.asCol().kind != .bytes)
            return Flow.throwError("TypeError", "Buffer.compare arguments must be Uint8Array or Buffer");
        return num(compareSlices(a.asCol().data.bytes.?.slice(), b.asCol().data.bytes.?.slice()));
    }

    fn bufferConcat(args: []const V) V {
        defer Builtins.release(args);

        const list = Builtins.arg(args, 0);
        if (!list.isCol() or list.asCol().kind != .array)
            return Flow.throwError("TypeError", "Buffer.concat list must be an array");
        var total: usize = 0;
        for (list.asCol().items) |item| {
            if (!item.isCol() or item.asCol().kind != .bytes)
                return Flow.throwError("TypeError", "Buffer.concat items must be Uint8Array or Buffer");
            total += item.asCol().data.bytes.?.len;
        }

        const raw_len = Builtins.arg(args, 1);
        if (!raw_len.isUndef()) {
            const n = NumberBuiltin.toNumber(raw_len);
            if (!std.math.isFinite(n) or n < 0 or n > @as(f64, @floatFromInt(BufferBuiltin.max_bytes)))
                return Flow.throwError("RangeError", "Invalid totalLength");
            total = @intFromFloat(@trunc(n));
        }

        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        @memset(out, 0);
        var pos: usize = 0;
        for (list.asCol().items) |item| {
            if (pos >= total) break;
            const s = item.asCol().data.bytes.?.slice();
            const chunk = @min(s.len, total - pos);
            @memcpy(out[pos..][0..chunk], s[0..chunk]);
            pos += chunk;
        }

        return BufferBuiltin.makeFromRaw(out, true);
    }

    fn uint8Of(args: []const V) V {
        defer Builtins.release(args);

        const out = allocator.alloc(u8, args.len) catch @panic("out of memory");
        for (args, 0..) |v, i| out[i] = BufferBuiltin.toByte(v);
        return BufferBuiltin.makeFromRaw(out, false);
    }

    fn uint8From(args: []const V) V {
        defer Builtins.release(args);

        const src = Builtins.arg(args, 0);
        if (src.isNil() or src.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const map_arg = Builtins.arg(args, 1);
        const map_fn: ?Callable = if (map_arg.isUndef()) null else if (map_arg.isCall())
            map_arg.asCall()
        else
            return Flow.throwError("TypeError", "Uint8Array.from mapFn must be a function");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        if (Iterator.canIterate(src)) {
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();

            var idx: usize = 0;
            while (iter.next()) |item| : (idx += 1) {
                defer item.drop();

                if (map_fn) |cb| {
                    const mapped = cb.callback(&.{ item, Builtins.size(idx) });
                    defer mapped.drop();

                    if (pending != null) return .undef;
                    out.append(allocator, BufferBuiltin.toByte(mapped)) catch @panic("out of memory");
                } else out.append(allocator, BufferBuiltin.toByte(item)) catch @panic("out of memory");
            }
        }

        return BufferBuiltin.makeFromRaw(out.toOwnedSlice(allocator) catch @panic("out of memory"), false);
    }

    fn fillSlice(target: []u8, fill_val: V, enc_arg: V) bool {
        if (target.len == 0) return false;
        if (fill_val.isStr()) {
            const enc = BufferBuiltin.parseEncoding(enc_arg) orelse {
                _ = Flow.throwError("TypeError", "Unknown encoding");
                return true;
            };
            const pat = BufferBuiltin.encodeString(fill_val.asStr().bytes, enc);
            defer allocator.free(pat);

            if (pat.len == 0) {
                @memset(target, 0);
                return false;
            }

            var pos: usize = 0;
            while (pos < target.len) {
                const chunk = @min(pat.len, target.len - pos);
                @memcpy(target[pos..][0..chunk], pat[0..chunk]);
                pos += chunk;
            }

            return false;
        }

        if (fill_val.isCol() and fill_val.asCol().kind == .bytes) {
            const pat = fill_val.asCol().data.bytes.?.slice();
            if (pat.len == 0) return false;
            var pos: usize = 0;
            while (pos < target.len) {
                const chunk = @min(pat.len, target.len - pos);
                @memcpy(target[pos..][0..chunk], pat[0..chunk]);
                pos += chunk;
            }

            return false;
        }

        @memset(target, BufferBuiltin.toByte(fill_val));
        return false;
    }

    fn joinBytes(bytes: []const u8, sep_arg: V) V {
        var sep_buf: [64]u8 = undefined;
        const sep = if (sep_arg.isUndef()) "," else Builtins.asText(sep_arg, &sep_buf);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        for (bytes, 0..) |b, i| {
            if (i > 0) out.appendSlice(allocator, sep) catch @panic("out of memory");
            var nbuf: [8]u8 = undefined;
            const txt = std.fmt.bufPrint(&nbuf, "{d}", .{b}) catch unreachable;
            out.appendSlice(allocator, txt) catch @panic("out of memory");
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn indexOfBytes(hay: []const u8, args: []const V, is_includes: bool) V {
        const needle_v = Builtins.arg(args, 0);
        const start = Builtins.position(Builtins.arg(args, 1), hay.len, 0, true);
        if (needle_v.isNum()) {
            const b = BufferBuiltin.toByte(needle_v);
            var found: ?usize = null;
            for (hay[start..], start..) |ch, i| {
                if (ch == b) {
                    found = i;
                    break;
                }
            }

            return if (is_includes) boolean(found != null) else if (found) |i| Builtins.size(i) else num(-1);
        }

        var owned_pat: ?[]u8 = null;
        defer if (owned_pat) |p| allocator.free(p);

        const pat: []const u8 = if (needle_v.isStr()) blk: {
            const enc = BufferBuiltin.parseEncoding(Builtins.arg(args, 2)) orelse
                return Flow.throwError("TypeError", "Unknown encoding");
            owned_pat = BufferBuiltin.encodeString(needle_v.asStr().bytes, enc);
            break :blk owned_pat.?;
        } else if (needle_v.isCol() and needle_v.asCol().kind == .bytes)
            needle_v.asCol().data.bytes.?.slice()
        else
            return Flow.throwError("TypeError", "indexOf value must be string, number or Buffer");
        if (pat.len == 0) {
            return if (is_includes) boolean(true) else Builtins.size(start);
        }

        const found = std.mem.findPos(u8, hay, start, pat);
        return if (is_includes) boolean(found != null) else if (found) |i| Builtins.size(i) else num(-1);
    }

    fn intMethod(comptime name: []const u8, slice: []u8, args: []const V) ?V {
        const width: usize = if (comptime eq(u8, name, "readUInt8") or eq(u8, name, "readInt8") or eq(u8, name, "writeUInt8"))
            1
        else if (comptime eq(u8, name, "readUInt16BE") or eq(u8, name, "readUInt16LE") or eq(u8, name, "writeUInt16BE") or eq(u8, name, "writeUInt16LE"))
            2
        else if (comptime eq(u8, name, "readUInt32BE") or eq(u8, name, "readUInt32LE") or eq(u8, name, "readInt32BE") or eq(u8, name, "readInt32LE") or eq(u8, name, "writeUInt32BE") or eq(u8, name, "writeUInt32LE"))
            4
        else
            return null;
        const raw_off = if (comptime eq(u8, name, "writeUInt8") or eq(u8, name, "writeUInt16BE") or eq(u8, name, "writeUInt16LE") or eq(u8, name, "writeUInt32BE") or eq(u8, name, "writeUInt32LE"))
            Builtins.arg(args, 1)
        else
            Builtins.arg(args, 0);
        const off_f = if (raw_off.isUndef()) 0.0 else Builtins.integer(raw_off);
        if (off_f < 0 or !std.math.isFinite(off_f) or off_f + @as(f64, @floatFromInt(width)) > @as(f64, @floatFromInt(slice.len)))
            return Flow.throwError("RangeError", "Index out of range");
        const off: usize = @intFromFloat(off_f);
        if (comptime eq(u8, name, "readUInt8")) return num(@floatFromInt(slice[off]));
        if (comptime eq(u8, name, "readInt8")) {
            return num(@floatFromInt(@as(i8, @bitCast(slice[off]))));
        }

        if (comptime eq(u8, name, "readUInt16BE")) {
            return num(@floatFromInt(std.mem.readInt(u16, slice[off..][0..2], .big)));
        }

        if (comptime eq(u8, name, "readUInt16LE")) {
            return num(@floatFromInt(std.mem.readInt(u16, slice[off..][0..2], .little)));
        }

        if (comptime eq(u8, name, "readUInt32BE")) {
            return num(@floatFromInt(std.mem.readInt(u32, slice[off..][0..4], .big)));
        }

        if (comptime eq(u8, name, "readUInt32LE")) {
            return num(@floatFromInt(std.mem.readInt(u32, slice[off..][0..4], .little)));
        }

        if (comptime eq(u8, name, "readInt32BE")) {
            return num(@floatFromInt(std.mem.readInt(i32, slice[off..][0..4], .big)));
        }

        if (comptime eq(u8, name, "readInt32LE")) {
            return num(@floatFromInt(std.mem.readInt(i32, slice[off..][0..4], .little)));
        }

        if (!use_arc) fail("buffer mutation requires ARC");
        const val_u32 = NumberBuiltin.toUint32(NumberBuiltin.toNumber(Builtins.arg(args, 0)));
        if (comptime eq(u8, name, "writeUInt8")) slice[off] = @truncate(val_u32);
        if (comptime eq(u8, name, "writeUInt16BE")) {
            std.mem.writeInt(u16, slice[off..][0..2], @truncate(val_u32), .big);
        }

        if (comptime eq(u8, name, "writeUInt16LE")) {
            std.mem.writeInt(u16, slice[off..][0..2], @truncate(val_u32), .little);
        }

        if (comptime eq(u8, name, "writeUInt32BE")) {
            std.mem.writeInt(u32, slice[off..][0..4], val_u32, .big);
        }

        if (comptime eq(u8, name, "writeUInt32LE")) {
            std.mem.writeInt(u32, slice[off..][0..4], val_u32, .little);
        }

        return Builtins.size(off + width);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.asCol();
        const view = c.data.bytes.?;
        const slice = view.slice();
        if (intMethod(name, slice, args)) |res| return res;
        if (BufferExtra.extraMethod(name, base, slice, args)) |res| return res;
        if (view.is_buffer) {
            if (BufferVarInt.method(name, slice, args)) |res| {
                return res;
            }
        }

        if (comptime eq(u8, name, "toString")) {
            if (!view.is_buffer) return joinBytes(slice, .undef);
            const enc = BufferBuiltin.parseEncoding(Builtins.arg(args, 0)) orelse
                return Flow.throwError("TypeError", "Unknown encoding");
            const start = Builtins.position(Builtins.arg(args, 1), slice.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 2), slice.len, slice.len, true);
            return BufferBuiltin.decodeBytes(slice[@min(start, end)..end], enc);
        }

        if (comptime eq(u8, name, "subarray") or eq(u8, name, "slice")) {
            const start = Builtins.position(Builtins.arg(args, 0), slice.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 1), slice.len, slice.len, true);
            const lo = @min(start, end);
            if (comptime eq(u8, name, "subarray")) {
                return Collection.makeBytes(view.subview(lo, end));
            }

            if (view.is_buffer) return Collection.makeBytes(view.subview(lo, end));
            return BufferBuiltin.makeFromRaw(allocator.dupe(u8, slice[lo..end]) catch @panic("out of memory"), false);
        }

        if (comptime eq(u8, name, "at")) {
            const idx = Builtins.at(Builtins.arg(args, 0), slice.len) orelse return .undef;
            return num(@floatFromInt(slice[idx]));
        }

        if (comptime eq(u8, name, "join")) return joinBytes(slice, Builtins.arg(args, 0));
        if (comptime eq(u8, name, "toJSON")) return BufferBuiltin.toJson(view);
        if (comptime eq(u8, name, "equals")) {
            const other = Builtins.arg(args, 0);
            if (!other.isCol() or other.asCol().kind != .bytes)
                return Flow.throwError("TypeError", "equals argument must be a Buffer or Uint8Array");
            return boolean(eq(u8, slice, other.asCol().data.bytes.?.slice()));
        }

        if (comptime eq(u8, name, "compare")) {
            const other = Builtins.arg(args, 0);
            if (!other.isCol() or other.asCol().kind != .bytes)
                return Flow.throwError("TypeError", "compare argument must be a Buffer or Uint8Array");
            return num(compareSlices(slice, other.asCol().data.bytes.?.slice()));
        }

        if (comptime eq(u8, name, "indexOf") or eq(u8, name, "includes"))
            return indexOfBytes(slice, args, comptime eq(u8, name, "includes"));
        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(c, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(c, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(c, .entries);
        return mutatingMethod(name, base, view, slice, args);
    }

    fn writeBytes(slice: []u8, text: []const u8, off: usize, max_len: usize, enc: BufferEncoding) V {
        const encoded = BufferBuiltin.encodeString(text, enc);
        defer allocator.free(encoded);

        var count = @min(encoded.len, @min(max_len, slice.len -| off));
        if (enc == .utf8 and count < encoded.len) {
            while (count > 0 and (encoded[count] & 0xC0) == 0x80) count -= 1;
        } else if (enc == .utf16le) {
            count -= count % 2;
        }

        if (count > 0) @memcpy(slice[off..][0..count], encoded[0..count]);
        return Builtins.size(count);
    }

    fn writeEncoded(slice: []u8, args: []const V, enc: BufferEncoding) V {
        if (!use_arc) fail("buffer mutation requires ARC");
        const s_arg = Builtins.arg(args, 0);
        if (!s_arg.isStr()) {
            return Flow.throwError("TypeError", "write argument must be a string");
        }

        const off = Builtins.position(Builtins.arg(args, 1), slice.len, 0, false);
        const rem = slice.len -| off;
        const max_len = if (args.len >= 3 and !args[2].isUndef()) Builtins.position(args[2], rem, rem, false) else rem;
        return writeBytes(slice, s_arg.asStr().bytes, off, max_len, enc);
    }

    fn mutatingMethod(comptime name: []const u8, base: V, view: *ByteView, slice: []u8, args: []const V) V {
        if (comptime eq(u8, name, "fill")) {
            if (!use_arc) fail("buffer mutation requires ARC");
            const val = Builtins.arg(args, 0);
            var start: usize = 0;
            var end: usize = slice.len;
            var enc_arg: V = .undef;
            if (args.len >= 2 and args[1].isStr()) {
                enc_arg = args[1];
            } else {
                start = Builtins.position(Builtins.arg(args, 1), slice.len, 0, true);
                end = Builtins.position(Builtins.arg(args, 2), slice.len, slice.len, true);
                enc_arg = Builtins.arg(args, 3);
            }

            if (start < end and fillSlice(slice[start..end], val, enc_arg)) return .undef;
            return base.read();
        }

        if (comptime eq(u8, name, "set")) {
            if (!use_arc) fail("buffer mutation requires ARC");
            const src = Builtins.arg(args, 0);
            const off_f = if (args.len > 1 and !args[1].isUndef()) Builtins.integer(args[1]) else 0.0;
            if (off_f < 0 or !std.math.isFinite(off_f) or off_f > @as(f64, @floatFromInt(slice.len))) {
                return Flow.throwError("RangeError", "Offset is out of bounds");
            }

            const off: usize = @intFromFloat(off_f);
            if (src.isCol() and src.asCol().kind == .bytes) {
                const sb = src.asCol().data.bytes.?.slice();
                if (sb.len > slice.len - off) {
                    return Flow.throwError("RangeError", "Offset is out of bounds");
                }

                if (src.asCol().data.bytes.?.storage == view.storage) {
                    const tmp = allocator.dupe(u8, sb) catch @panic("out of memory");
                    defer allocator.free(tmp);

                    @memcpy(slice[off..][0..sb.len], tmp);
                } else @memcpy(slice[off..][0..sb.len], sb);
                return .undef;
            }

            if (src.isCol() and src.asCol().kind == .array) {
                if (src.asCol().items.len > slice.len - off) {
                    return Flow.throwError("RangeError", "Offset is out of bounds");
                }

                for (src.asCol().items, 0..) |item, i| slice[off + i] = BufferBuiltin.toByte(item);
                return .undef;
            }

            return Flow.throwError("TypeError", "set source must be an array or Uint8Array");
        }

        if (comptime eq(u8, name, "copy")) {
            if (!use_arc) fail("buffer mutation requires ARC");
            const dst = Builtins.arg(args, 0);
            if (!dst.isCol() or dst.asCol().kind != .bytes)
                return Flow.throwError("TypeError", "copy target must be a Buffer or Uint8Array");
            const dslice = dst.asCol().data.bytes.?.slice();
            const t_start = Builtins.position(Builtins.arg(args, 1), dslice.len, 0, false);
            const s_start = Builtins.position(Builtins.arg(args, 2), slice.len, 0, false);
            const s_end = Builtins.position(Builtins.arg(args, 3), slice.len, slice.len, false);
            const count = @min(s_end -| s_start, dslice.len -| t_start);
            if (count > 0) {
                const tmp = allocator.dupe(u8, slice[s_start..][0..count]) catch @panic("out of memory");
                defer allocator.free(tmp);

                @memcpy(dslice[t_start..][0..count], tmp);
            }

            return Builtins.size(count);
        }

        if (comptime eq(u8, name, "write")) {
            if (!use_arc) fail("buffer mutation requires ARC");
            const s_arg = Builtins.arg(args, 0);
            if (!s_arg.isStr()) {
                return Flow.throwError("TypeError", "write argument must be a string");
            }

            var off: usize = 0;
            var max_len: usize = slice.len;
            var enc_arg: V = .undef;
            if (args.len >= 2 and args[1].isStr()) {
                enc_arg = args[1];
            } else {
                off = Builtins.position(Builtins.arg(args, 1), slice.len, 0, false);
                if (args.len >= 3 and args[2].isStr()) {
                    enc_arg = args[2];
                } else {
                    max_len = if (args.len >= 3 and !args[2].isUndef()) Builtins.position(args[2], slice.len -| off, slice.len -| off, false) else slice.len -| off;
                    enc_arg = Builtins.arg(args, 3);
                }
            }

            const enc = BufferBuiltin.parseEncoding(enc_arg) orelse
                return Flow.throwError("TypeError", "Unknown encoding");
            return writeBytes(slice, s_arg.asStr().bytes, off, max_len, enc);
        }

        fail("unsupported Buffer/Uint8Array method");
    }
};
