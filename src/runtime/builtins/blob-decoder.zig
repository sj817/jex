// Native WHATWG Blob / File and Node.js node:string_decoder (StringDecoder).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BlobStringDecoderChunk = _zls.BlobStringDecoderChunk;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const V = _zls.V;
const WebStreams = _zls.WebStreams;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const BlobObj = struct {
    data: []u8,
    mime: []u8,
    is_file: bool = false,
    name: []u8 = &.{},
    last_modified: f64 = 0,

    fn dupeBytes(s: []const u8) []u8 {
        return if (s.len == 0)
            &.{}
        else
            allocator.dupe(u8, s) catch @panic("out of memory");
    }

    fn deinit(self: *BlobObj) void {
        if (self.data.len > 0) allocator.free(self.data);
        if (self.mime.len > 0) allocator.free(self.mime);
        if (self.name.len > 0) allocator.free(self.name);
        allocator.destroy(self);
    }

    fn clone(self: *const BlobObj) *BlobObj {
        const b = allocator.create(BlobObj) catch @panic("out of memory");
        b.* = .{
            .data = dupeBytes(self.data),
            .mime = dupeBytes(self.mime),
            .is_file = self.is_file,
            .name = dupeBytes(self.name),
            .last_modified = self.last_modified,
        };
        return b;
    }
};

pub const BlobBuiltin = struct {
    const eq = std.mem.eql;
    const is_windows = @import("builtin").os.tag == .windows;

    fn normalizeType(raw: []const u8) []u8 {
        if (raw.len == 0) return &.{};
        for (raw) |c| {
            if (c < 0x20 or c > 0x7E) return &.{};
        }

        const out = allocator.alloc(u8, raw.len) catch @panic("out of memory");
        for (raw, 0..) |c, i| out[i] = std.ascii.toLower(c);
        return out;
    }

    fn appendNativeLineEndings(out: *std.ArrayList(u8), s: []const u8) void {
        const sep: []const u8 = if (is_windows) "\r\n" else "\n";
        var i: usize = 0;
        while (i < s.len) {
            if (s[i] == '\r') {
                out.appendSlice(allocator, sep) catch @panic("out of memory");
                if (i + 1 < s.len and s[i + 1] == '\n') {
                    i += 2;
                } else {
                    i += 1;
                }
            } else if (s[i] == '\n') {
                out.appendSlice(allocator, sep) catch @panic("out of memory");
                i += 1;
            } else {
                out.append(allocator, s[i]) catch @panic("out of memory");
                i += 1;
            }
        }
    }

    fn appendPart(out: *std.ArrayList(u8), part: V, native_endings: bool) void {
        if (BinaryViews.extractBytes(part)) |bytes| {
            out.appendSlice(allocator, bytes) catch @panic("out of memory");
            return;
        }

        if (part.isCol() and part.asCol().kind == .blob) {
            out.appendSlice(allocator, part.asCol().data.blob.?.data) catch @panic("out of memory");
            return;
        }

        const text = RtHelpers.toWebString(part);
        defer allocator.free(text);

        if (native_endings) {
            appendNativeLineEndings(out, text);
        } else {
            out.appendSlice(allocator, text) catch @panic("out of memory");
        }
    }

    const ParsedOpts = struct {
        mime: []u8 = &.{},
        native_endings: bool = false,
        last_modified: ?f64 = null,
    };

    fn parseOptions(opts_arg: V, is_file: bool) ?ParsedOpts {
        var res = ParsedOpts{};
        if (opts_arg.isUndef() or opts_arg.isNil()) return res;
        if (!opts_arg.isCol() or opts_arg.asCol().kind != .object) {
            _ = Flow.throwError("TypeError", "Blob options must be an object");
            return null;
        }

        const obj = opts_arg.asCol();
        if (obj.lookup("type")) |slot| {
            if (!slot.*.isUndef()) {
                const raw = RtHelpers.toWebString(slot.*);
                defer allocator.free(raw);

                res.mime = normalizeType(raw);
            }
        }

        if (obj.lookup("endings")) |slot| {
            if (!slot.*.isUndef()) {
                const raw = RtHelpers.toWebString(slot.*);
                defer allocator.free(raw);

                if (eq(u8, raw, "native")) {
                    res.native_endings = true;
                } else if (!eq(u8, raw, "transparent")) {
                    if (res.mime.len > 0) allocator.free(res.mime);
                    _ = Flow.throwError("TypeError", "Invalid endings option");
                    return null;
                }
            }
        }

        if (is_file) {
            if (obj.lookup("lastModified")) |slot| {
                if (!slot.*.isUndef()) {
                    const lm = NumberBuiltin.toNumber(slot.*);
                    res.last_modified = if (!std.math.isFinite(lm))
                        0.0
                    else
                        @trunc(lm) + 0.0;
                }
            }
        }

        return res;
    }

    fn create(args: []const V, is_file: bool) V {
        defer Builtins.release(args);

        if (is_file and args.len < 2)
            return Flow.throwError("TypeError", "File constructor requires at least 2 arguments");
        const parts_arg = Builtins.arg(args, 0);
        const opts_arg = Builtins.arg(args, if (is_file) 2 else 1);
        if (!parts_arg.isUndef() and (!Iterator.canIterate(parts_arg) or parts_arg.isStr()))
            return Flow.throwError("TypeError", "Blob parts must be an iterable");
        const opts = parseOptions(opts_arg, is_file) orelse return .undef;
        var ok = false;
        defer if (!ok and opts.mime.len > 0) allocator.free(opts.mime);

        const file_name: []u8 = if (is_file)
            RtHelpers.toWebString(args[1])
        else
            &.{};
        defer if (!ok and file_name.len > 0) allocator.free(file_name);

        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);

        if (!parts_arg.isUndef()) {
            var iter = Iterator.initBorrowed(parts_arg);
            defer iter.deinit();

            while (iter.next()) |item| {
                defer item.drop();

                appendPart(&buf, item, opts.native_endings);
            }
        }

        const lm: f64 = if (!is_file)
            0.0
        else
            opts.last_modified orelse if (comptime feat.date)
                DateBuiltin.dateNow(&.{}).asNum()
            else
                0.0;
        const data: []u8 = if (buf.items.len == 0)
            &.{}
        else
            buf.toOwnedSlice(allocator) catch @panic("out of memory");
        const b = allocator.create(BlobObj) catch @panic("out of memory");
        b.* = .{
            .data = data,
            .mime = opts.mime,
            .is_file = is_file,
            .name = file_name,
            .last_modified = lm,
        };
        ok = true;
        return Collection.makeBlob(b);
    }

    fn dupStr(s: []const u8) V {
        return if (s.len == 0)
            str("")
        else
            String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }

    fn getProperty(b: *const BlobObj, name: []const u8) V {
        if (eq(u8, name, "size")) return Builtins.size(b.data.len);
        if (eq(u8, name, "type")) return dupStr(b.mime);
        if (b.is_file) {
            if (eq(u8, name, "name")) return dupStr(b.name);
            if (eq(u8, name, "lastModified")) return num(b.last_modified);
        }

        if (eq(u8, name, "slice") or eq(u8, name, "text") or eq(u8, name, "bytes") or eq(
            u8,
            name,
            "arrayBuffer",
        ) or eq(u8, name, "stream"))
            fail("Blob methods require direct calls");
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const b = base.asCol().data.blob.?;
        if (comptime eq(u8, name, "slice")) {
            const start = Builtins.position(Builtins.arg(args, 0), b.data.len, 0, true);
            const end = Builtins.position(Builtins.arg(args, 1), b.data.len, b.data.len, true);
            const lo = @min(start, end);
            const ct_arg = Builtins.arg(args, 2);
            var mime: []u8 = &.{};
            if (!ct_arg.isUndef()) {
                const raw = RtHelpers.toWebString(ct_arg);
                defer allocator.free(raw);

                mime = normalizeType(raw);
            }

            const out = allocator.create(BlobObj) catch @panic("out of memory");
            out.* = .{
                .data = BlobObj.dupeBytes(b.data[lo..end]),
                .mime = mime,
                .is_file = false,
                .name = &.{},
                .last_modified = 0,
            };
            return Collection.makeBlob(out);
        }

        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "text")) {
                if (!use_arc) fail("Promise and async require ARC");
                const p = Collection.makePromise();
                const has_bom = b.data.len >= 3 and b.data[0] == 0xEF and
                    b.data[1] == 0xBB and b.data[2] == 0xBF;
                const body = if (has_bom)
                    b.data[3..]
                else
                    b.data;
                const decoded = TextCodecBuiltin.decodeUtf8(body, false).?;
                PromiseBuiltin.resolvePromise(p.asCol(), if (decoded.len == 0)
                    str("")
                else
                    String.adopt(decoded));
                return p;
            }

            if (comptime eq(u8, name, "bytes")) {
                if (!use_arc) fail("Promise and async require ARC");
                const p = Collection.makePromise();
                const copy = allocator.dupe(u8, b.data) catch @panic("out of memory");
                PromiseBuiltin.resolvePromise(p.asCol(), BufferBuiltin.makeFromRaw(copy, false));
                return p;
            }

            if (comptime eq(u8, name, "arrayBuffer")) {
                if (!use_arc) fail("Promise and async require ARC");
                const p = Collection.makePromise();
                const copy = allocator.dupe(u8, b.data) catch @panic("out of memory");
                const ab = allocator.create(ArrayBufferObj) catch @panic("out of memory");
                ab.* = .{ .storage = ByteStorage.adopt(copy) };
                PromiseBuiltin.resolvePromise(p.asCol(), Collection.makeArrayBuffer(ab));
                return p;
            }
        }

        if (comptime feat.streams) {
            if (comptime eq(u8, name, "stream")) {
                if (!use_arc) fail("Web Streams require ARC");
                return WebStreams.fromBytes(b.data);
            }
        }

        fail("unsupported Blob method");
    }
};

pub const StringDecoderObj = BlobStringDecoderChunk.StringDecoderObjImpl;
pub const StringDecoderBuiltin = BlobStringDecoderChunk.StringDecoderBuiltin;
