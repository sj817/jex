// Buffer & Uint8Array static helpers and instance operations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferOpsRw = _zls.BufferOpsRw;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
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
        const map_fn: ?Callable = if (map_arg.isUndef())
            null
        else if (map_arg.isCall())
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
        const sep = if (sep_arg.isUndef())
            ","
        else
            Builtins.asText(sep_arg, &sep_buf);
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

            return if (is_includes)
                boolean(found != null)
            else if (found) |i|
                Builtins.size(i)
            else
                num(-1);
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
            return if (is_includes)
                boolean(true)
            else
                Builtins.size(start);
        }

        const found = std.mem.findPos(u8, hay, start, pat);
        return if (is_includes)
            boolean(found != null)
        else if (found) |i|
            Builtins.size(i)
        else
            num(-1);
    }

    const intMethod = BufferOpsRw.intMethod;
    const method = BufferOpsRw.method;
    const writeBytes = BufferOpsRw.writeBytes;
    const writeEncoded = BufferOpsRw.writeEncoded;
    const mutatingMethod = BufferOpsRw.mutatingMethod;
};
