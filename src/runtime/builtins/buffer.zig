// Native Uint8Array and Node-compatible Buffer backing storage, views and codecs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BufferAlloc = _zls.BufferAlloc;
const BufferOps = _zls.BufferOps;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ByteStorage = struct {
    data: []u8,
    detached: bool = false,
    refs: if (use_arc)
        usize
    else
        void = if (use_arc)
        1
    else {},

    fn alloc(len: usize) *ByteStorage {
        const st = allocator.create(ByteStorage) catch @panic("out of memory");
        const buf = allocator.alloc(u8, len) catch @panic("out of memory");
        @memset(buf, 0);
        st.* = .{ .data = buf };
        return st;
    }

    fn adopt(bytes: []u8) *ByteStorage {
        const st = allocator.create(ByteStorage) catch @panic("out of memory");
        st.* = .{ .data = bytes };
        return st;
    }

    fn retain(self: *ByteStorage) *ByteStorage {
        if (use_arc) {
            self.refs += 1;
            return self;
        }

        return adopt(allocator.dupe(u8, self.data) catch @panic("out of memory"));
    }

    fn release(self: *ByteStorage) void {
        if (use_arc) {
            self.refs -= 1;
            if (self.refs != 0) return;
        }

        allocator.free(self.data);
        allocator.destroy(self);
    }
};

pub const ByteView = struct {
    storage: *ByteStorage,
    offset: usize,
    logical_offset: usize = 0,
    len: usize,
    is_buffer: bool,

    fn slice(self: *const ByteView) []u8 {
        const out_of_bounds = self.offset > self.storage.data.len or
            self.len > self.storage.data.len - self.offset;
        if (self.storage.detached or out_of_bounds) {
            return &.{};
        }

        return self.storage.data[self.offset..][0..self.len];
    }

    fn cloneCopy(self: *const ByteView) *ByteView {
        const view = allocator.create(ByteView) catch @panic("out of memory");
        const raw = allocator.dupe(u8, self.slice()) catch @panic("out of memory");
        view.* = .{
            .storage = ByteStorage.adopt(raw),
            .offset = 0,
            .logical_offset = self.logical_offset,
            .len = raw.len,
            .is_buffer = self.is_buffer,
        };
        return view;
    }

    fn subview(self: *const ByteView, start: usize, end: usize) *ByteView {
        const view = allocator.create(ByteView) catch @panic("out of memory");
        const count = end -| start;
        if (use_arc) {
            view.* = .{
                .storage = self.storage.retain(),
                .offset = self.offset + start,
                .logical_offset = self.logical_offset + start,
                .len = count,
                .is_buffer = self.is_buffer,
            };
        } else {
            const raw = allocator.dupe(u8, self.slice()[start..][0..count]) catch @panic("out of memory");
            view.* = .{
                .storage = ByteStorage.adopt(raw),
                .offset = 0,
                .logical_offset = self.logical_offset + start,
                .len = count,
                .is_buffer = self.is_buffer,
            };
        }

        return view;
    }

    fn deinit(self: *ByteView) void {
        self.storage.release();
        allocator.destroy(self);
    }
};

pub const BufferEncoding = enum { utf8, ascii, latin1, hex, base64, base64url, utf16le };

pub const BufferBuiltin = struct {
    const eq = std.mem.eql;

    const max_bytes: usize = 2 * 1024 * 1024 * 1024;

    fn parseEncoding(v: V) ?BufferEncoding {
        if (v.isUndef()) return .utf8;
        if (!v.isStr()) return null;
        var lower_buf: [16]u8 = undefined;
        const s = v.asStr().bytes;
        if (s.len > lower_buf.len) return null;
        for (s, 0..) |c, i| lower_buf[i] = std.ascii.toLower(c);
        const low = lower_buf[0..s.len];
        if (eq(u8, low, "utf8") or eq(u8, low, "utf-8")) return .utf8;
        if (eq(u8, low, "ascii")) return .ascii;
        if (eq(u8, low, "latin1") or eq(u8, low, "binary")) return .latin1;
        if (eq(u8, low, "hex")) return .hex;
        if (eq(u8, low, "base64")) return .base64;
        if (eq(u8, low, "base64url")) return .base64url;
        if (eq(u8, low, "utf16le") or eq(
            u8,
            low,
            "utf-16le",
        ) or eq(u8, low, "ucs2") or eq(u8, low, "ucs-2")) {
            return .utf16le;
        }

        return null;
    }

    pub inline fn hexNibble(c: u8) ?u8 {
        const v = hex_lut[c];

        return if (v < 16)
            v
        else
            null;
    }

    inline fn isAscii64(bytes: []const u8) bool {
        var i: usize = 0;

        while (i + 8 <= bytes.len) : (i += 8) {
            if ((std.mem.readInt(u64, bytes[i..][0..8], .little) & 0x8080808080808080) != 0) {
                return false;
            }
        }

        while (i < bytes.len) : (i += 1) {
            if (bytes[i] >= 0x80) return false;
        }

        return true;
    }

    fn toByte(v: V) u8 {
        return @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v)));
    }

    fn makeFromRaw(bytes: []u8, is_buffer: bool) V {
        const view = allocator.create(ByteView) catch @panic("out of memory");
        view.* = .{
            .storage = ByteStorage.adopt(bytes),
            .offset = 0,
            .len = bytes.len,
            .is_buffer = is_buffer,
        };
        return Collection.makeBytes(view);
    }

    fn viewFromArrayBuffer(ab: *ArrayBufferObj, args: []const V, is_buffer: bool) V {
        const total = ab.storage.data.len;
        const off = BinaryViews.parseOptInt(
            Builtins.arg(args, 1),
            total,
            "Start offset is outside the bounds of the buffer",
        ) orelse return .undef;
        const rem = total - off;
        const len_arg = Builtins.arg(args, 2);
        const count = if (len_arg.isUndef())
            rem
        else
            BinaryViews.parseNonNegInt(len_arg, rem, "Invalid typed array length") orelse return .undef;
        const vs = BinaryViews.viewStorage(ab, off, count);
        const view = allocator.create(ByteView) catch @panic("out of memory");
        view.* = .{
            .storage = vs.st,
            .offset = vs.off,
            .logical_offset = off,
            .len = count,
            .is_buffer = is_buffer,
        };
        return Collection.makeBytes(view);
    }

    fn uint8New(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (first.isUndef() or first.isNil()) {
            return makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), false);
        }

        if (first.isCol() and first.asCol().kind == .array_buffer)
            return viewFromArrayBuffer(first.asCol().data.array_buffer.?, args, false);
        if (first.isCol() and first.asCol().kind == .bytes) {
            return makeFromRaw(
                allocator.dupe(u8, first.asCol().data.bytes.?.slice()) catch @panic("out of memory"),
                false,
            );
        }

        if (Iterator.canIterate(first) and !first.isStr()) {
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);

            var iter = Iterator.initBorrowed(first);
            defer iter.deinit();

            while (iter.next()) |item| {
                defer item.drop();

                out.append(allocator, toByte(item)) catch @panic("out of memory");
            }

            return makeFromRaw(out.toOwnedSlice(allocator) catch @panic("out of memory"), false);
        }

        const raw = Builtins.integer(first);
        if (raw < 0 or !std.math.isFinite(raw) or raw > @as(f64, @floatFromInt(max_bytes)))
            return Flow.throwError("RangeError", "Invalid typed array length");
        const len: usize = @intFromFloat(raw);
        const view = allocator.create(ByteView) catch @panic("out of memory");
        view.* = .{ .storage = ByteStorage.alloc(len), .offset = 0, .len = len, .is_buffer = false };
        return Collection.makeBytes(view);
    }

    fn bufferAlloc(args: []const V, allow_fill: bool) V {
        defer Builtins.release(args);

        const size_arg = Builtins.arg(args, 0);
        if (!size_arg.isNum()) {
            return Flow.throwError("TypeError", "Buffer size must be a number");
        }

        const raw = size_arg.asNum();
        if (!std.math.isFinite(raw) or raw < 0 or raw > @as(f64, @floatFromInt(max_bytes)))
            return Flow.throwError("RangeError", "Invalid Buffer size");
        const len: usize = @intFromFloat(@trunc(raw));
        const view = allocator.create(ByteView) catch @panic("out of memory");
        view.* = .{ .storage = ByteStorage.alloc(len), .offset = 0, .len = len, .is_buffer = true };
        const res = Collection.makeBytes(view);
        if (allow_fill and args.len > 1 and !args[1].isUndef() and len > 0) {
            const fill_err = BufferOps.fillSlice(view.slice(), args[1], Builtins.arg(args, 2));
            if (fill_err) {
                res.drop();
                return .undef;
            }
        }

        return res;
    }

    fn bufferFrom(args: []const V) V {
        defer Builtins.release(args);

        const first = Builtins.arg(args, 0);
        if (first.isStr()) {
            const enc = parseEncoding(Builtins.arg(args, 1)) orelse
                return Flow.throwError("TypeError", "Unknown encoding");
            return makeFromRaw(encodeString(first.asStr().bytes, enc), true);
        }

        if (first.isCol() and first.asCol().kind == .array_buffer)
            return viewFromArrayBuffer(first.asCol().data.array_buffer.?, args, true);
        if (first.isCol() and first.asCol().kind == .bytes) {
            return makeFromRaw(
                allocator.dupe(u8, first.asCol().data.bytes.?.slice()) catch @panic("out of memory"),
                true,
            );
        }

        if (Iterator.canIterate(first)) {
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);

            var iter = Iterator.initBorrowed(first);
            defer iter.deinit();

            while (iter.next()) |item| {
                defer item.drop();

                out.append(allocator, toByte(item)) catch @panic("out of memory");
            }

            return makeFromRaw(out.toOwnedSlice(allocator) catch @panic("out of memory"), true);
        }

        return Flow.throwError(
            "TypeError",
            "First argument must be a string, Buffer, Uint8Array, or iterable",
        );
    }

    fn toJson(view: *const ByteView) V {
        const slice = view.slice();
        const arr = Collection.make(true, &.{});
        arr.asCol().allocItems(slice.len);
        for (slice, 0..) |b, i| arr.asCol().items[i] = num(@floatFromInt(b));
        return Collection.make(false, &.{ str("type"), str("Buffer"), str("data"), arr });
    }

    fn getProperty(view: *const ByteView, name: []const u8) V {
        if (eq(u8, name, "length") or eq(u8, name, "byteLength")) {
            return Builtins.size(view.slice().len);
        }

        if (eq(u8, name, "byteOffset")) {
            return Builtins.size(if (view.storage.detached)
                0
            else
                view.logical_offset);
        }

        if (eq(u8, name, "BYTES_PER_ELEMENT")) return num(1);
        if (eq(u8, name, "buffer")) {
            return Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(view.storage));
        }

        if (Objects.arrayIndex(name)) |idx| {
            const s = view.slice();
            return if (idx < s.len)
                num(@floatFromInt(s[idx]))
            else
                .undef;
        }

        const members = [_][]const u8{
            "subarray",     "slice",         "fill",          "set",           "copy",
            "write",        "equals",        "compare",       "indexOf",       "includes",
            "at",           "join",          "toJSON",        "toString",      "keys",
            "values",       "entries",       "readUInt8",     "readInt8",      "readUInt16BE",
            "readUInt16LE", "readUInt32BE",  "readUInt32LE",  "readInt32BE",   "readInt32LE",
            "writeUInt8",   "writeUInt16BE", "writeUInt16LE", "writeUInt32BE", "writeUInt32LE",
        };
        for (members) |m| if (eq(u8, name, m)) fail("buffer methods require direct calls");
        return .undef;
    }

    const allocAsciiString = BufferAlloc.allocAsciiString;
    const b64_lut = BufferAlloc.b64_lut;
    const decodeBase64Lut = BufferAlloc.decodeBase64Lut;
    const decodeBytes = BufferAlloc.decodeBytes;
    const decodeHexLut = BufferAlloc.decodeHexLut;
    const decodeUtf8Lossy = BufferAlloc.decodeUtf8Lossy;
    const encodeString = BufferAlloc.encodeString;
    const hex_lut = BufferAlloc.hex_lut;
};
