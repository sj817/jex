// Extended String.prototype and String.* built-in operations.
const StringExtra = struct {
    const eq = std.mem.eql;
    const ascii_ws = " \t\n\r\x0b\x0c";

    fn changeCase(base: V, comptime lower: bool) V {
        const bytes = base.str.bytes;
        var changed = false;
        for (bytes) |byte| {
            if (!std.ascii.isAscii(byte)) fail("case conversion requires ASCII");
            if (if (lower) (byte >= 'A' and byte <= 'Z') else (byte >= 'a' and byte <= 'z')) changed = true;
        }
        if (!changed) return base.read();
        var stack: [256]u8 = undefined;
        const dst = if (bytes.len <= 256) stack[0..bytes.len] else allocator.alloc(u8, bytes.len) catch @panic("out of memory");
        for (bytes, 0..) |b, i| dst[i] = if (lower) std.ascii.toLower(b) else std.ascii.toUpper(b);
        return if (bytes.len <= 256) String.copy(dst) else String.adopt(dst);
    }

    fn pad(s: []const u16, args: []const V, at_start: bool) V {
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw <= @as(f64, @floatFromInt(s.len)) or !std.math.isFinite(raw)) return Builtins.fromUnits(s);
        const target: usize = @intFromFloat(@min(raw, 64 * 1024 * 1024));
        const pad_arg = Builtins.arg(args, 1);
        var buf: [64]u8 = undefined;
        const filler = if (pad_arg == .undef) Builtins.units(" ") else Builtins.units(Builtins.asText(pad_arg, &buf));
        defer allocator.free(filler);
        if (filler.len == 0) return Builtins.fromUnits(s);
        const fill_len = target - s.len;
        var out = allocator.alloc(u16, target) catch @panic("out of memory");
        defer allocator.free(out);
        const pad_slice = if (at_start) out[0..fill_len] else out[s.len..target];
        const body_slice = if (at_start) out[fill_len..target] else out[0..s.len];
        @memcpy(body_slice, s);
        var pos: usize = 0;
        while (pos < fill_len) {
            const chunk = @min(filler.len, fill_len - pos);
            @memcpy(pad_slice[pos..][0..chunk], filler[0..chunk]);
            pos += chunk;
        }
        return Builtins.fromUnits(out);
    }

    fn repeat(base: V, args: []const V) V {
        const bytes = base.str.bytes;
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw < 0 or !std.math.isFinite(raw))
            return Flow.throwError("RangeError", "Invalid count value");
        const count: usize = @intFromFloat(raw);
        if (count == 0 or bytes.len == 0) return str("");
        if (count == 1) return base.read();
        const total = std.math.mul(usize, bytes.len, count) catch
            return Flow.throwError("RangeError", "Invalid string length");
        if (total > 64 * 1024 * 1024)
            return Flow.throwError("RangeError", "Invalid string length");
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        for (0..count) |i| @memcpy(out[i * bytes.len ..][0..bytes.len], bytes);
        return String.adopt(out);
    }

    fn lastIndexLimit(pos_arg: V, len: usize) usize {
        if (pos_arg == .undef) return len;
        const n = pos_arg.numeric();
        if (std.math.isNan(n)) return len;
        const t = @trunc(n);
        if (t <= 0) return 0;
        if (t >= @as(f64, @floatFromInt(len))) return len;
        return @intFromFloat(t);
    }

    fn concat(base: V, args: []const V) V {
        const bytes = base.str.bytes;
        if (args.len == 0) return base.read();
        if (args.len == 1) {
            var buf: [64]u8 = undefined;
            const right = Builtins.asText(args[0], &buf);
            return if (right.len == 0) base.read() else String.concat(bytes, right);
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, bytes) catch @panic("out of memory");
        for (args) |arg| {
            var buf: [64]u8 = undefined;
            out.appendSlice(allocator, Builtins.asText(arg, &buf)) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    inline fn sliceValue(comptime T: type, sub: []const T) V {
        return if (T == u8) String.copy(sub) else Builtins.fromUnits(sub);
    }

    fn splitSeq(comptime T: type, base: V, data: []const T, sep: []const T, limit: usize) V {
        if (sep.len == 0) {
            const n = @min(data.len, limit);
            const res = Collection.make(true, &.{});
            res.collection.allocItems(n);
            for (0..n) |i| res.collection.items[i] = if (T == u8) str(ascii_chars[data[i]..][0..1]) else Builtins.fromUnits(data[i..][0..1]);
            return res;
        }
        var fields: std.ArrayList(V) = .empty;
        defer fields.deinit(allocator);
        var iter = std.mem.splitSequence(T, data, sep);
        while (iter.next()) |field| {
            fields.append(allocator, if (field.len == data.len) base.read() else sliceValue(T, field)) catch @panic("out of memory");
            if (fields.items.len == limit) break;
        }
        return Collection.make(true, fields.items);
    }

    fn splitImpl(comptime T: type, base: V, data: []const T, first: V, second: V) ?V {
        if (comptime T == u8 and feat.regex) if (first == .collection and first.collection.kind == .regexp) return null;
        const raw = if (second == .undef) 4294967295.0 else Builtins.integer(second);
        const limit: usize = if (std.math.isFinite(raw)) @intFromFloat(@mod(raw, 4294967296.0)) else 0;
        if (limit == 0) return Collection.make(true, &.{});
        if (first == .undef) return Collection.make(true, &.{base.read()});
        if (comptime T == u16 and feat.regex) if (first == .collection and first.collection.kind == .regexp)
            return RegexBuiltin.stringSplit(data, first.collection.data.regex.?, limit);
        var sbuf: [64]u8 = undefined;
        const sep_bytes = Builtins.asText(first, &sbuf);
        if (T == u8) return if (Builtins.isAscii(sep_bytes)) splitSeq(u8, base, data, sep_bytes, limit) else null;
        const sep = Builtins.units(sep_bytes);
        defer allocator.free(sep);
        return splitSeq(u16, base, data, sep, limit);
    }

    fn searchImpl(comptime T: type, comptime name: []const u8, data: []const T, first: V, second: V) V {
        if (comptime eq(u8, name, "startsWith") or eq(u8, name, "endsWith") or eq(u8, name, "includes")) {
            if (first == .collection and first.collection.kind == .regexp)
                return Flow.throwError("TypeError", "First argument must not be a regular expression");
        }
        var buf: [64]u8 = undefined;
        const raw_needle = Builtins.asText(first, &buf);
        const needle_u16: []const u16 = if (T == u16) Builtins.units(raw_needle) else &.{};
        defer if (T == u16) allocator.free(needle_u16);
        const needle: []const T = if (T == u8) raw_needle else needle_u16;
        if (comptime eq(u8, name, "lastIndexOf")) {
            const limit = lastIndexLimit(second, data.len);
            if (T == u8 and !Builtins.isAscii(raw_needle)) return num(-1);
            if (needle.len == 0) return Builtins.size(@min(limit, data.len));
            if (needle.len > data.len) return num(-1);
            return if (std.mem.findLast(T, data[0 .. @min(limit, data.len - needle.len) + needle.len], needle)) |i| Builtins.size(i) else num(-1);
        }
        const pos = Builtins.position(second, data.len, if (comptime eq(u8, name, "endsWith")) data.len else 0, false);
        if (T == u8 and !Builtins.isAscii(raw_needle)) return if (comptime eq(u8, name, "indexOf")) num(-1) else boolean(false);
        if (comptime eq(u8, name, "startsWith")) return boolean(std.mem.startsWith(T, data[pos..], needle));
        if (comptime eq(u8, name, "endsWith")) return boolean(std.mem.endsWith(T, data[0..pos], needle));
        const found = if (needle.len == 0) pos else std.mem.findPos(T, data, pos, needle);
        return if (comptime eq(u8, name, "includes")) boolean(found != null) else if (found) |i| Builtins.size(i) else num(-1);
    }

    fn asciiReplace(base: V, bytes: []const u8, first: V, second: V, all: bool) ?V {
        if (comptime feat.regex) if (first == .collection and first.collection.kind == .regexp) return null;
        if (second == .callable) return null;
        var sbuf: [64]u8 = undefined;
        const needle = Builtins.asText(first, &sbuf);
        var rbuf: [64]u8 = undefined;
        const rep = Builtins.asText(second, &rbuf);
        if (!Builtins.isAscii(needle) or std.mem.indexOfScalar(u8, rep, '$') != null) return null;
        if (needle.len == 0) return if (!all) String.concat(rep, bytes) else null;
        const hit = std.mem.findPos(u8, bytes, 0, needle) orelse return base.read();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.ensureTotalCapacity(allocator, bytes.len + rep.len) catch @panic("out of memory");
        var cursor: usize = 0;
        var pos: ?usize = hit;
        while (pos) |p| {
            out.appendSlice(allocator, bytes[cursor..p]) catch @panic("out of memory");
            out.appendSlice(allocator, rep) catch @panic("out of memory");
            cursor = p + needle.len;
            pos = if (all) std.mem.findPos(u8, bytes, cursor, needle) else null;
        }
        out.appendSlice(allocator, bytes[cursor..]) catch @panic("out of memory");
        return if (out.items.len <= 1) String.copy(out.items) else String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn unitMethod(comptime T: type, comptime name: []const u8, base: V, data: []const T, args: []const V) ?V {
        const first = Builtins.arg(args, 0);
        const second = Builtins.arg(args, 1);
        if (comptime eq(u8, name, "trim") or eq(u8, name, "trimStart") or eq(u8, name, "trimLeft") or eq(u8, name, "trimEnd") or eq(u8, name, "trimRight")) {
            const ws = if (T == u8) ascii_ws else &NumberBuiltin.spaces;
            const t = if (comptime eq(u8, name, "trim"))
                std.mem.trim(T, data, ws)
            else if (comptime eq(u8, name, "trimStart") or eq(u8, name, "trimLeft"))
                std.mem.trimStart(T, data, ws)
            else
                std.mem.trimEnd(T, data, ws);
            return if (t.len == data.len) base.read() else sliceValue(T, t);
        }
        if (comptime eq(u8, name, "slice") or eq(u8, name, "substring")) {
            const is_slice = comptime eq(u8, name, "slice");
            const s0 = Builtins.position(first, data.len, 0, is_slice);
            const s1 = Builtins.position(second, data.len, data.len, is_slice);
            const a = if (is_slice) s0 else @min(s0, s1);
            const b = @max(s0, s1);
            return if (a == 0 and b == data.len) base.read() else sliceValue(T, data[a..b]);
        }
        if (comptime eq(u8, name, "at")) {
            const i = Builtins.at(first, data.len) orelse return V.undef;
            return if (T == u8) str(ascii_chars[data[i]..][0..1]) else Builtins.fromUnits(data[i..][0..1]);
        }
        if (comptime eq(u8, name, "charAt") or eq(u8, name, "charCodeAt") or (T == u8 and eq(u8, name, "codePointAt"))) {
            const n = Builtins.integer(first);
            if (n < 0 or n >= @as(f64, @floatFromInt(data.len)))
                return if (comptime eq(u8, name, "charAt")) str("") else if (comptime eq(u8, name, "charCodeAt")) num(Builtins.nan) else V.undef;
            const u = data[@intFromFloat(n)];
            return if (comptime eq(u8, name, "charAt")) (if (T == u8) str(ascii_chars[u..][0..1]) else Builtins.fromUnits(&.{u})) else Builtins.size(u);
        }
        if (comptime eq(u8, name, "split")) return splitImpl(T, base, data, first, second);
        if (comptime T == u8 and (eq(u8, name, "replace") or eq(u8, name, "replaceAll")))
            return asciiReplace(base, data, first, second, comptime eq(u8, name, "replaceAll"));
        if (comptime eq(u8, name, "startsWith") or eq(u8, name, "endsWith") or eq(u8, name, "includes") or eq(u8, name, "indexOf") or eq(u8, name, "lastIndexOf"))
            return searchImpl(T, name, data, first, second);
        return null;
    }

    fn codePointAt(s: []const u16, args: []const V) V {
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw < 0 or raw >= @as(f64, @floatFromInt(s.len))) return .undef;
        const i: usize = @intFromFloat(raw);
        const first: u32 = s[i];
        if (first >= 0xD800 and first <= 0xDBFF and i + 1 < s.len) {
            const second: u32 = s[i + 1];
            if (second >= 0xDC00 and second <= 0xDFFF) {
                const cp = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00);
                return num(@floatFromInt(cp));
            }
        }
        return num(@floatFromInt(first));
    }

    fn appendSubstitution(out: *std.ArrayList(u16), s: []const u16, pos: usize, match_len: usize, rep: []const u16) void {
        var i: usize = 0;
        while (i < rep.len) : (i += 1) {
            if (rep[i] != '$' or i + 1 >= rep.len) {
                out.append(allocator, rep[i]) catch @panic("out of memory");
                continue;
            }
            const next = rep[i + 1];
            if (next == '$') {
                out.append(allocator, '$') catch @panic("out of memory");
                i += 1;
            } else if (next == '&') {
                out.appendSlice(allocator, s[pos..][0..match_len]) catch @panic("out of memory");
                i += 1;
            } else if (next == '`') {
                out.appendSlice(allocator, s[0..pos]) catch @panic("out of memory");
                i += 1;
            } else if (next == '\'') {
                out.appendSlice(allocator, s[pos + match_len ..]) catch @panic("out of memory");
                i += 1;
            } else {
                out.append(allocator, '$') catch @panic("out of memory");
            }
        }
    }

    fn applyReplace(out: *std.ArrayList(u16), s: []const u16, orig: V, pos: usize, match_len: usize, rep_arg: V, rep_units: ?[]const u16) bool {
        if (rep_units) |ru| {
            appendSubstitution(out, s, pos, match_len, ru);
            return true;
        }
        const matched = Builtins.fromUnits(s[pos..][0..match_len]);
        defer matched.drop();
        const res = rep_arg.callable.callback(&.{ matched, Builtins.size(pos), orig });
        defer res.drop();
        if (pending != null) return false;
        var buf: [64]u8 = undefined;
        const piece = Builtins.units(Builtins.asText(res, &buf));
        defer allocator.free(piece);
        out.appendSlice(allocator, piece) catch @panic("out of memory");
        return true;
    }

    fn replace(base: V, s: []const u16, args: []const V, all: bool) V {
        const search_arg = Builtins.arg(args, 0);
        if (comptime feat.regex) if (search_arg == .collection and search_arg.collection.kind == .regexp)
            return RegexBuiltin.stringReplace(base, s, search_arg.collection.data.regex.?, Builtins.arg(args, 1), all);
        var sbuf: [64]u8 = undefined;
        const needle = Builtins.units(Builtins.asText(search_arg, &sbuf));
        defer allocator.free(needle);
        const rep_arg = Builtins.arg(args, 1);
        var rep_units: ?[]u16 = null;
        defer if (rep_units) |ru| allocator.free(ru);
        if (rep_arg != .callable) {
            var rbuf: [64]u8 = undefined;
            rep_units = Builtins.units(Builtins.asText(rep_arg, &rbuf));
        }
        var out: std.ArrayList(u16) = .empty;
        defer out.deinit(allocator);
        if (needle.len == 0) {
            if (!all) {
                if (!applyReplace(&out, s, base, 0, 0, rep_arg, rep_units)) return .undef;
                out.appendSlice(allocator, s) catch @panic("out of memory");
                return Builtins.fromUnits(out.items);
            }
            for (0..s.len) |i| {
                if (!applyReplace(&out, s, base, i, 0, rep_arg, rep_units)) return .undef;
                out.append(allocator, s[i]) catch @panic("out of memory");
            }
            if (!applyReplace(&out, s, base, s.len, 0, rep_arg, rep_units)) return .undef;
            return Builtins.fromUnits(out.items);
        }
        var cursor: usize = 0;
        while (std.mem.findPos(u16, s, cursor, needle)) |pos| {
            out.appendSlice(allocator, s[cursor..pos]) catch @panic("out of memory");
            if (!applyReplace(&out, s, base, pos, needle.len, rep_arg, rep_units)) return .undef;
            cursor = pos + needle.len;
            if (!all) break;
        }
        out.appendSlice(allocator, s[cursor..]) catch @panic("out of memory");
        return Builtins.fromUnits(out.items);
    }

    fn method(comptime name: []const u8, base: V, s: []const u16, args: []const V) ?V {
        if (comptime eq(u8, name, "padStart")) return pad(s, args, true);
        if (comptime eq(u8, name, "padEnd")) return pad(s, args, false);
        if (comptime eq(u8, name, "codePointAt")) return codePointAt(s, args);
        if (comptime eq(u8, name, "replace")) return replace(base, s, args, false);
        if (comptime eq(u8, name, "replaceAll")) return replace(base, s, args, true);
        if (comptime feat.regex) {
            if (comptime eq(u8, name, "search")) return RegexBuiltin.stringSearch(s, args);
            if (comptime eq(u8, name, "match")) return RegexBuiltin.stringMatch(base, s, args);
            if (comptime eq(u8, name, "matchAll")) return RegexBuiltin.stringMatchAll(base, args);
        }
        if (comptime feat.obj_extra) if (comptime eq(u8, name, "substr")) return NumberFmt.substr(s, args);
        return null;
    }

    fn fromCharCode(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return str("");
        var stack: [256]u8 = undefined;
        const out = if (args.len <= 256) stack[0..args.len] else allocator.alloc(u8, args.len) catch @panic("out of memory");
        for (args, 0..) |v, i| {
            const c: u16 = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v)));
            if (c >= 128) {
                const buf = allocator.alloc(u16, args.len) catch @panic("out of memory");
                defer allocator.free(buf);
                for (out[0..i], 0..) |b, j| buf[j] = b;
                if (args.len > 256) allocator.free(out);
                buf[i] = c;
                for (args[i + 1 ..], i + 1..) |v2, j| buf[j] = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v2)));
                return Builtins.fromUnits(buf);
            }
            out[i] = @intCast(c);
        }
        return if (args.len <= 256) String.copy(out) else String.adopt(out);
    }

    fn fromCodePoint(args: []const V) V {
        defer Builtins.release(args);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (args) |v| {
            const n = NumberBuiltin.toNumber(v);
            if (!std.math.isFinite(n) or @trunc(n) != n or n < 0 or n > 0x10FFFF)
                return Flow.throwError("RangeError", "Invalid code point");
            const cp: u21 = @intFromFloat(n);
            if (cp >= 0xD800 and cp <= 0xDFFF) fail("isolated UTF-16 surrogate");
            var enc: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(cp, &enc) catch fail("invalid code point");
            out.appendSlice(allocator, enc[0..len]) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};
