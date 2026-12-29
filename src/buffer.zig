// Native Uint8Array and Node-compatible Buffer backing storage, views and codecs.
const ByteStorage = struct {
    data: []u8,
    detached: bool = false,
    refs: if (use_arc) usize else void = if (use_arc) 1 else {},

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

const ByteView = struct {
    storage: *ByteStorage,
    offset: usize,
    logical_offset: usize = 0,
    len: usize,
    is_buffer: bool,

    fn slice(self: *const ByteView) []u8 {
        if (self.storage.detached or self.offset > self.storage.data.len or self.len > self.storage.data.len - self.offset) return &.{};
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

const BufferEncoding = enum { utf8, ascii, latin1, hex, base64, base64url, utf16le };

const BufferBuiltin = struct {
    const eq = std.mem.eql;
    const max_bytes: usize = 64 * 1024 * 1024;

    fn parseEncoding(v: V) ?BufferEncoding {
        if (v == .undef) return .utf8;
        if (v != .str) return null;
        var lower_buf: [16]u8 = undefined;
        const s = v.str.bytes;
        if (s.len > lower_buf.len) return null;
        for (s, 0..) |c, i| lower_buf[i] = std.ascii.toLower(c);
        const low = lower_buf[0..s.len];
        if (eq(u8, low, "utf8") or eq(u8, low, "utf-8")) return .utf8;
        if (eq(u8, low, "ascii")) return .ascii;
        if (eq(u8, low, "latin1") or eq(u8, low, "binary")) return .latin1;
        if (eq(u8, low, "hex")) return .hex;
        if (eq(u8, low, "base64")) return .base64;
        if (eq(u8, low, "base64url")) return .base64url;
        if (eq(u8, low, "utf16le") or eq(u8, low, "utf-16le") or eq(u8, low, "ucs2") or eq(u8, low, "ucs-2")) return .utf16le;
        return null;
    }

    fn hexNibble(c: u8) ?u8 {
        if (c >= '0' and c <= '9') return c - '0';
        if (c >= 'a' and c <= 'f') return c - 'a' + 10;
        if (c >= 'A' and c <= 'F') return c - 'A' + 10;
        return null;
    }

    fn b64Val(c: u8) ?u8 {
        if (c >= 'A' and c <= 'Z') return c - 'A';
        if (c >= 'a' and c <= 'z') return c - 'a' + 26;
        if (c >= '0' and c <= '9') return c - '0' + 52;
        if (c == '+' or c == '-') return 62;
        if (c == '/' or c == '_') return 63;
        return null;
    }

    fn encodeString(text: []const u8, enc: BufferEncoding) []u8 {
        switch (enc) {
            .utf8 => return allocator.dupe(u8, text) catch @panic("out of memory"),
            .ascii, .latin1 => {
                const units = Builtins.units(text);
                defer allocator.free(units);
                const out = allocator.alloc(u8, units.len) catch @panic("out of memory");
                for (units, 0..) |u, i| out[i] = @truncate(u);
                return out;
            },
            .hex => {
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);
                var i: usize = 0;
                while (i + 1 < text.len) : (i += 2) {
                    const hi = hexNibble(text[i]) orelse break;
                    const lo = hexNibble(text[i + 1]) orelse break;
                    out.append(allocator, (hi << 4) | lo) catch @panic("out of memory");
                }
                return out.toOwnedSlice(allocator) catch @panic("out of memory");
            },
            .base64, .base64url => {
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);
                var acc: u32 = 0;
                var bits: u5 = 0;
                for (text) |c| {
                    if (c == '=') break;
                    if (c == ' ' or c == '\t' or c == '\r' or c == '\n') continue;
                    const val = b64Val(c) orelse continue;
                    acc = (acc << 6) | val;
                    bits += 6;
                    if (bits >= 8) {
                        bits -= 8;
                        out.append(allocator, @truncate(acc >> bits)) catch @panic("out of memory");
                    }
                }
                return out.toOwnedSlice(allocator) catch @panic("out of memory");
            },
            .utf16le => {
                const units = Builtins.units(text);
                defer allocator.free(units);
                const out = allocator.alloc(u8, units.len * 2) catch @panic("out of memory");
                for (units, 0..) |u, i| std.mem.writeInt(u16, out[i * 2 ..][0..2], u, .little);
                return out;
            },
        }
    }

    fn decodeUtf8Lossy(bytes: []const u8) []u8 {
        if (std.unicode.utf8ValidateSlice(bytes)) return allocator.dupe(u8, bytes) catch @panic("out of memory");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < bytes.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(bytes[i]) catch {
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                i += 1;
                continue;
            };
            if (i + seq_len <= bytes.len and std.unicode.utf8ValidateSlice(bytes[i..][0..seq_len])) {
                out.appendSlice(allocator, bytes[i..][0..seq_len]) catch @panic("out of memory");
                i += seq_len;
            } else {
                out.appendSlice(allocator, "\xEF\xBF\xBD") catch @panic("out of memory");
                i += 1;
            }
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn decodeBytes(bytes: []const u8, enc: BufferEncoding) V {
        switch (enc) {
            .utf8 => return String.adopt(decodeUtf8Lossy(bytes)),
            .ascii => {
                const out = allocator.alloc(u8, bytes.len) catch @panic("out of memory");
                for (bytes, 0..) |b, i| out[i] = b & 0x7F;
                return String.adopt(out);
            },
            .latin1 => {
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);
                for (bytes) |b| {
                    var tmp: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(b, &tmp) catch unreachable;
                    out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
                }
                return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
            },
            .hex => {
                const hex_digits = "0123456789abcdef";
                const out = allocator.alloc(u8, bytes.len * 2) catch @panic("out of memory");
                for (bytes, 0..) |b, i| {
                    out[i * 2] = hex_digits[b >> 4];
                    out[i * 2 + 1] = hex_digits[b & 0x0F];
                }
                return String.adopt(out);
            },
            .base64 => {
                const n = std.base64.standard.Encoder.calcSize(bytes.len);
                const out = allocator.alloc(u8, n) catch @panic("out of memory");
                _ = std.base64.standard.Encoder.encode(out, bytes);
                return String.adopt(out);
            },
            .base64url => {
                const n = std.base64.url_safe_no_pad.Encoder.calcSize(bytes.len);
                const out = allocator.alloc(u8, n) catch @panic("out of memory");
                _ = std.base64.url_safe_no_pad.Encoder.encode(out, bytes);
                return String.adopt(out);
            },
            .utf16le => {
                const count = bytes.len / 2;
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(allocator);
                var i: usize = 0;
                while (i < count) : (i += 1) {
                    const u = std.mem.readInt(u16, bytes[i * 2 ..][0..2], .little);
                    var cp: u21 = u;
                    if (u >= 0xD800 and u <= 0xDBFF) {
                        if (i + 1 < count) {
                            const lo = std.mem.readInt(u16, bytes[(i + 1) * 2 ..][0..2], .little);
                            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                                cp = 0x10000 + (@as(u21, u - 0xD800) << 10) + @as(u21, lo - 0xDC00);
                                i += 1;
                            } else cp = 0xFFFD;
                        } else cp = 0xFFFD;
                    } else if (u >= 0xDC00 and u <= 0xDFFF) cp = 0xFFFD;
                    var tmp: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(cp, &tmp) catch unreachable;
                    out.appendSlice(allocator, tmp[0..n]) catch @panic("out of memory");
                }
                return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
            },
        }
    }

    fn toByte(v: V) u8 {
        return @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v)));
    }

    fn makeFromRaw(bytes: []u8, is_buffer: bool) V {
        const view = allocator.create(ByteView) catch @panic("out of memory");
        view.* = .{ .storage = ByteStorage.adopt(bytes), .offset = 0, .len = bytes.len, .is_buffer = is_buffer };
        return Collection.makeBytes(view);
    }

    fn viewFromArrayBuffer(ab: *ArrayBufferObj, args: []const V, is_buffer: bool) V {
        const total = ab.storage.data.len;
        const off = BinaryViews.parseOptInt(Builtins.arg(args, 1), total, "Start offset is outside the bounds of the buffer") orelse return .undef;
        const rem = total - off;
        const len_arg = Builtins.arg(args, 2);
        const count = if (len_arg == .undef) rem else BinaryViews.parseNonNegInt(len_arg, rem, "Invalid typed array length") orelse return .undef;
        const vs = BinaryViews.viewStorage(ab, off, count);
        const view = allocator.create(ByteView) catch @panic("out of memory");
        view.* = .{ .storage = vs.st, .offset = vs.off, .logical_offset = off, .len = count, .is_buffer = is_buffer };
        return Collection.makeBytes(view);
    }

    fn uint8New(args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        if (first == .undef or first == .nil) return makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), false);
        if (first == .collection and first.collection.kind == .array_buffer)
            return viewFromArrayBuffer(first.collection.array_buffer.?, args, false);
        if (first == .collection and first.collection.kind == .bytes) {
            return makeFromRaw(allocator.dupe(u8, first.collection.bytes.?.slice()) catch @panic("out of memory"), false);
        }
        if (Iterator.canIterate(first) and first != .str) {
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
        if (size_arg != .num) return Flow.throwError("TypeError", "Buffer size must be a number");
        const raw = size_arg.num;
        if (!std.math.isFinite(raw) or raw < 0 or raw > @as(f64, @floatFromInt(max_bytes)))
            return Flow.throwError("RangeError", "Invalid Buffer size");
        const len: usize = @intFromFloat(@trunc(raw));
        const view = allocator.create(ByteView) catch @panic("out of memory");
        view.* = .{ .storage = ByteStorage.alloc(len), .offset = 0, .len = len, .is_buffer = true };
        const res = Collection.makeBytes(view);
        if (allow_fill and args.len > 1 and args[1] != .undef and len > 0) {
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
        if (first == .str) {
            const enc = parseEncoding(Builtins.arg(args, 1)) orelse
                return Flow.throwError("TypeError", "Unknown encoding");
            return makeFromRaw(encodeString(first.str.bytes, enc), true);
        }
        if (first == .collection and first.collection.kind == .array_buffer)
            return viewFromArrayBuffer(first.collection.array_buffer.?, args, true);
        if (first == .collection and first.collection.kind == .bytes) {
            return makeFromRaw(allocator.dupe(u8, first.collection.bytes.?.slice()) catch @panic("out of memory"), true);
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
        return Flow.throwError("TypeError", "First argument must be a string, Buffer, Uint8Array, or iterable");
    }

    fn toJson(view: *const ByteView) V {
        const slice = view.slice();
        const arr = Collection.make(true, &.{});
        arr.collection.items = allocator.alloc(V, slice.len) catch @panic("out of memory");
        for (slice, 0..) |b, i| arr.collection.items[i] = num(@floatFromInt(b));
        return Collection.make(false, &.{ str("type"), str("Buffer"), str("data"), arr });
    }

    fn getProperty(view: *const ByteView, name: []const u8) V {
        if (eq(u8, name, "length") or eq(u8, name, "byteLength")) return Builtins.size(view.slice().len);
        if (eq(u8, name, "byteOffset")) return Builtins.size(if (view.storage.detached) 0 else view.logical_offset);
        if (eq(u8, name, "BYTES_PER_ELEMENT")) return num(1);
        if (eq(u8, name, "buffer")) return Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(view.storage));
        if (Objects.arrayIndex(name)) |idx| {
            const s = view.slice();
            return if (idx < s.len) num(@floatFromInt(s[idx])) else .undef;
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
};
