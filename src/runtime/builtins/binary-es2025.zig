// ES2024/ES2025 binary extensions: resizable/transferable ArrayBuffer, ObjectURL registry, and
// node:buffer helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BlobObj = _zls.BlobObj;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ArrayBufferTransfer = struct {
    fn parseIndex(v: V, max_val: usize, msg: []const u8) ?usize {
        const raw = NumberBuiltin.toNumber(v);
        const n = if (std.math.isNan(raw)) 0.0 else @trunc(raw);
        if (!std.math.isFinite(n) or n < 0.0 or n > @as(f64, @floatFromInt(max_val))) {
            _ = Flow.throwError("RangeError", msg);
            return null;
        }

        return if (n == 0.0)
            0
        else
            @as(usize, @intFromFloat(n));
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        const len: usize = if (first.isUndef())
            0
        else
            parseIndex(first, BufferBuiltin.max_bytes, "Invalid ArrayBuffer length") orelse return .undef;
        var resizable = false;
        var max_len: usize = 0;
        const opts = Builtins.arg(args, 1);
        if (opts.isCol() and opts.asCol().kind == .object) {
            const max_v = CollectionOps.getBorrowed(opts, str("maxByteLength"));
            defer max_v.drop();

            if (pending != null) return .undef;
            if (!max_v.isUndef()) {
                const parsed = parseIndex(
                    max_v,
                    BufferBuiltin.max_bytes,
                    "Invalid ArrayBuffer maxByteLength",
                ) orelse return .undef;
                if (parsed < len) {
                    return Flow.throwError(
                        "RangeError",
                        "maxByteLength must be greater than or equal to byteLength",
                    );
                }

                resizable = true;
                max_len = parsed;
            }
        }

        const ab = ArrayBufferObj.create(len);
        ab.resizable = resizable;
        ab.max_byte_len = max_len;
        return Collection.makeArrayBuffer(ab);
    }

    fn resize(base: V, args: []const V) V {
        if (!use_arc) fail("ArrayBuffer.resize requires ARC");
        const ab = base.asCol().data.array_buffer.?;
        if (!ab.resizable) return Flow.throwError("TypeError", "ArrayBuffer is not resizable");
        if (ab.detached) {
            return Flow.throwError("TypeError", "Cannot resize a detached ArrayBuffer");
        }

        const new_len = parseIndex(
            Builtins.arg(args, 0),
            ab.max_byte_len,
            "Invalid ArrayBuffer resize length",
        ) orelse return .undef;
        const new_slice = allocator.alloc(u8, new_len) catch @panic("out of memory");
        @memset(new_slice, 0);
        const copy_len = @min(ab.storage.data.len, new_len);
        if (copy_len > 0) @memcpy(new_slice[0..copy_len], ab.storage.data[0..copy_len]);
        allocator.free(ab.storage.data);
        ab.storage.data = new_slice;
        return .undef;
    }

    fn transfer(base: V, args: []const V, fixed: bool) V {
        if (!use_arc) fail("ArrayBuffer.transfer requires ARC");
        const ab = base.asCol().data.array_buffer.?;
        if (ab.detached) {
            return Flow.throwError("TypeError", "Cannot transfer a detached ArrayBuffer");
        }

        const old_bytes = ab.storage.data;
        const keep_resizable = !fixed and ab.resizable;
        const limit = if (keep_resizable)
            ab.max_byte_len
        else
            BufferBuiltin.max_bytes;
        const new_len: usize = if (args.len == 0 or args[0].isUndef())
            old_bytes.len
        else
            parseIndex(args[0], limit, "Invalid ArrayBuffer length") orelse return .undef;
        const new_st = ByteStorage.alloc(new_len);
        const copy_len = @min(old_bytes.len, new_len);
        if (copy_len > 0) @memcpy(new_st.data[0..copy_len], old_bytes[0..copy_len]);
        const new_ab = ArrayBufferObj.wrap(new_st);
        if (keep_resizable) {
            new_ab.resizable = true;
            new_ab.max_byte_len = ab.max_byte_len;
        } else {
            new_ab.resizable = false;
            new_ab.max_byte_len = new_len;
        }

        ab.storage.release();
        ab.storage = ByteStorage.alloc(0);
        ab.detached = true;
        ab.max_byte_len = 0;
        return Collection.makeArrayBuffer(new_ab);
    }
};

pub const ObjectUrlRegistry = struct {
    const Entry = struct { id: []u8, bytes: []u8, content_type: []u8 };
    var entries: std.ArrayList(Entry) = .empty;

    fn freeEntry(e: Entry) void {
        allocator.free(e.id);
        if (e.bytes.len > 0) allocator.free(e.bytes);
        if (e.content_type.len > 0) allocator.free(e.content_type);
    }

    fn findIndex(id: []const u8) ?usize {
        for (entries.items, 0..) |e, i| if (std.mem.eql(u8, e.id, id)) return i;
        return null;
    }

    fn createObjectURL(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (!first.isCol() or first.asCol().kind != .blob)
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"obj\" argument must be an instance of Blob",
            );
        const b = first.asCol().data.blob.?;
        var rand: [16]u8 = undefined;
        global_io.randomSecure(&rand) catch global_io.random(&rand);
        rand[6] = (rand[6] & 0x0f) | 0x40;
        rand[8] = (rand[8] & 0x3f) | 0x80;
        const prefix = "blob:nodedata:";
        const hex = "0123456789abcdef";
        const id = allocator.alloc(u8, prefix.len + 36) catch @panic("out of memory");
        @memcpy(id[0..prefix.len], prefix);
        var pos: usize = prefix.len;
        for (rand, 0..) |byte, i| {
            if (i == 4 or i == 6 or i == 8 or i == 10) {
                id[pos] = '-';
                pos += 1;
            }

            id[pos] = hex[byte >> 4];
            id[pos + 1] = hex[byte & 0x0f];
            pos += 2;
        }

        entries.append(allocator, .{
            .id = id,
            .bytes = BlobObj.dupeBytes(b.data),
            .content_type = BlobObj.dupeBytes(b.mime),
        }) catch @panic("out of memory");
        return String.adopt(allocator.dupe(u8, id) catch @panic("out of memory"));
    }

    fn revokeObjectURL(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (first.isStr()) {
            if (findIndex(first.asStr().bytes)) |idx| freeEntry(entries.swapRemove(idx));
        }

        return .undef;
    }

    fn resolveObjectURL(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (!first.isStr()) return .undef;
        const idx = findIndex(first.asStr().bytes) orelse return .undef;
        const e = entries.items[idx];
        const b = allocator.create(BlobObj) catch @panic("out of memory");
        b.* = .{
            .data = BlobObj.dupeBytes(e.bytes),
            .mime = BlobObj.dupeBytes(e.content_type),
            .is_file = false,
            .name = &.{},
            .last_modified = 0,
        };
        return Collection.makeBlob(b);
    }

    fn cleanup() void {
        for (entries.items) |e| freeEntry(e);
        entries.deinit(allocator);
        entries = .empty;
    }
};

pub const BufferEs2025 = struct {
    const eq = std.mem.eql;
    const k_string_max_length: usize = 536870888;
    const TranscodeEnc = enum { ascii, latin1, utf8, utf16le };

    fn taCopyWithin(base: V, ta: *TypedArrayObj, args: []const V) V {
        if (!use_arc) fail("TypedArray mutation requires ARC");
        const to = Builtins.position(Builtins.arg(args, 0), ta.len, 0, true);
        const from = Builtins.position(Builtins.arg(args, 1), ta.len, 0, true);
        const end = Builtins.position(Builtins.arg(args, 2), ta.len, ta.len, true);
        const count = @min(end -| from, ta.len -| to);
        const es = TypedArrayObj.elemSize(ta.elem_kind);
        const s = ta.byteSlice();
        if (count > 0 and s.len >= (to + count) * es and s.len >= (from + count) * es) {
            const src_b = s[from * es ..][0 .. count * es];
            const dst_b = s[to * es ..][0 .. count * es];
            if (to < from) {
                std.mem.copyForwards(u8, dst_b, src_b);
            } else if (to > from) {
                std.mem.copyBackwards(u8, dst_b, src_b);
            }
        }

        return base.read();
    }

    fn allocUnsafeSlow(args: []const V) V {
        return BufferBuiltin.bufferAlloc(args, false);
    }

    fn parseCopyArg(v: V, fallback: usize, msg: []const u8) ?usize {
        if (v.isUndef()) return fallback;
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
            return null;
        }

        const x = v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < 0.0 or x > 9_007_199_254_740_991.0) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", msg);
            return null;
        }

        if (x == 0.0) return 0;
        if (x >= @as(f64, @floatFromInt(std.math.maxInt(usize)))) {
            return std.math.maxInt(usize);
        }

        return @as(usize, @intFromFloat(x));
    }

    fn copyBytesFrom(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (!first.isCol() or (first.asCol().kind != .bytes and first.asCol().kind != .typed_array))
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"view\" argument must be an instance of TypedArray",
            );
        const len: usize = if (first.asCol().kind == .bytes)
            first.asCol().data.bytes.?.len
        else
            first.asCol().data.typed_array.?.len;
        const es: usize = if (first.asCol().kind == .bytes)
            1
        else
            TypedArrayObj.elemSize(first.asCol().data.typed_array.?.elem_kind);
        const raw: []const u8 = if (first.asCol().kind == .bytes)
            first.asCol().data.bytes.?.slice()
        else
            first.asCol().data.typed_array.?.byteSlice();
        const offset = parseCopyArg(Builtins.arg(args, 1), 0, "Invalid offset") orelse return .undef;
        const rem = len -| offset;
        const req_len = parseCopyArg(Builtins.arg(args, 2), rem, "Invalid length") orelse return .undef;
        const count = @min(req_len, rem);
        if (count == 0 or offset >= len) {
            return BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true);
        }

        const byte_off = offset * es;
        const byte_len = count * es;
        if (byte_off > raw.len or byte_len > raw.len - byte_off)
            return BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true);
        return BufferBuiltin.makeFromRaw(
            allocator.dupe(u8, raw[byte_off..][0..byte_len]) catch @panic("out of memory"),
            true,
        );
    }

    fn parseTranscodeEnc(v: V) ?TranscodeEnc {
        if (!v.isStr()) return null;
        var buf: [16]u8 = undefined;
        const s = v.asStr().bytes;
        if (s.len == 0 or s.len > buf.len) return null;
        for (s, 0..) |c, i| buf[i] = std.ascii.toLower(c);
        const low = buf[0..s.len];
        if (eq(u8, low, "ascii")) return .ascii;
        if (eq(u8, low, "latin1") or eq(u8, low, "binary")) return .latin1;
        if (eq(u8, low, "utf8") or eq(u8, low, "utf-8")) return .utf8;
        if (eq(u8, low, "utf16le") or eq(
            u8,
            low,
            "utf-16le",
        ) or eq(u8, low, "ucs2") or eq(u8, low, "ucs-2")) {
            return .utf16le;
        }

        return null;
    }

    fn encodeCodepoint(out: *std.ArrayList(u8), to_enc: TranscodeEnc, cp: u21) void {
        switch (to_enc) {
            .ascii => out.append(allocator, if (cp <= 0x7F)
                @as(u8, @intCast(cp))
            else
                '?') catch @panic("out of memory"),
            .latin1 => out.append(allocator, if (cp <= 0xFF)
                @as(u8, @intCast(cp))
            else
                '?') catch @panic("out of memory"),
            .utf8 => {
                var tmp: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
                out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
            },
            .utf16le => {
                if (cp <= 0xFFFF) {
                    var tmp: [2]u8 = undefined;
                    std.mem.writeInt(u16, &tmp, @intCast(cp), .little);
                    out.appendSlice(allocator, &tmp) catch @panic("out of memory");
                } else {
                    const adj = cp - 0x10000;
                    const hi: u16 = 0xD800 + @as(u16, @intCast(adj >> 10));
                    const lo: u16 = 0xDC00 + @as(u16, @intCast(adj & 0x3FF));
                    var tmp: [4]u8 = undefined;
                    std.mem.writeInt(u16, tmp[0..2], hi, .little);
                    std.mem.writeInt(u16, tmp[2..4], lo, .little);
                    out.appendSlice(allocator, &tmp) catch @panic("out of memory");
                }
            },
        }
    }

    fn decodeAndEncode(
        out: *std.ArrayList(u8),
        source: []const u8,
        from_enc: TranscodeEnc,
        to_enc: TranscodeEnc,
    ) void {
        switch (from_enc) {
            .ascii => for (source) |b| encodeCodepoint(out, to_enc, if (b <= 0x7F)
                b
            else
                0xFFFD),
            .latin1 => for (source) |b| encodeCodepoint(out, to_enc, b),
            .utf8 => {
                const valid = TextCodecBuiltin.decodeUtf8(source, false).?;
                defer allocator.free(valid);

                var i: usize = 0;
                while (i < valid.len) {
                    const n = std.unicode.utf8ByteSequenceLength(valid[i]) catch unreachable;
                    const cp = std.unicode.utf8Decode(valid[i..][0..n]) catch unreachable;
                    encodeCodepoint(out, to_enc, cp);
                    i += n;
                }
            },
            .utf16le => {
                const count = source.len / 2;
                var i: usize = 0;
                while (i < count) : (i += 1) {
                    const u = std.mem.readInt(u16, source[i * 2 ..][0..2], .little);
                    var cp: u21 = u;
                    if (u >= 0xD800 and u <= 0xDBFF) {
                        if (i + 1 < count) {
                            const lo = std.mem.readInt(u16, source[(i + 1) * 2 ..][0..2], .little);
                            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                cp = 0x10000 + (@as(u21, u - 0xD800) << 10) + @as(u21, lo - 0xDC00);
                                i += 1;
                            } else cp = 0xFFFD;
                        } else cp = 0xFFFD;
                    } else if (u >= 0xDC00 and u <= 0xDFFF) {
                        cp = 0xFFFD;
                    }

                    encodeCodepoint(out, to_enc, cp);
                }

                if (source.len % 2 != 0) encodeCodepoint(out, to_enc, 0xFFFD);
            },
        }
    }

    fn transcode(args: []const V) V {
        defer Builtins.release(args);

        const source = BinaryViews.extractBytes(Builtins.arg(args, 0)) orelse
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"source\" argument must be an instance of Buffer or Uint8Array",
            );
        const from_v = Builtins.arg(args, 1);
        if (!from_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fromEnc\" argument must be of type string",
            );
        }

        const from_enc = parseTranscodeEnc(from_v) orelse return RtHelpers.throwCodeError(
            "TypeError",
            "ERR_UNKNOWN_ENCODING",
            "Unknown encoding",
        );
        const to_v = Builtins.arg(args, 2);
        if (!to_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"toEnc\" argument must be of type string",
            );
        }

        const to_enc = parseTranscodeEnc(to_v) orelse return RtHelpers.throwCodeError(
            "TypeError",
            "ERR_UNKNOWN_ENCODING",
            "Unknown encoding",
        );
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        decodeAndEncode(&out, source, from_enc, to_enc);
        return BufferBuiltin.makeFromRaw(out.toOwnedSlice(allocator) catch @panic("out of memory"), true);
    }

    fn constantsObj(args: []const V) V {
        defer Builtins.release(args);

        return Collection.make(false, &.{
            str("MAX_LENGTH"),        Builtins.size(BufferBuiltin.max_bytes),
            str("MAX_STRING_LENGTH"), Builtins.size(k_string_max_length),
        });
    }
};
