// Extended String.prototype and String.* built-in operations.
const StringExtra = struct {
    const eq = std.mem.eql;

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

    fn repeat(bytes: []const u8, args: []const V) V {
        const raw = Builtins.integer(Builtins.arg(args, 0));
        if (raw < 0 or !std.math.isFinite(raw))
            return Flow.throwError("RangeError", "Invalid count value");
        const count: usize = @intFromFloat(raw);
        if (count == 0 or bytes.len == 0) return str("");
        const total = std.math.mul(usize, bytes.len, count) catch
            return Flow.throwError("RangeError", "Invalid string length");
        if (total > 64 * 1024 * 1024)
            return Flow.throwError("RangeError", "Invalid string length");
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        for (0..count) |i| @memcpy(out[i * bytes.len ..][0..bytes.len], bytes);
        return String.adopt(out);
    }

    fn lastIndexOf(s: []const u16, args: []const V) V {
        var buf: [64]u8 = undefined;
        const needle = Builtins.units(Builtins.asText(Builtins.arg(args, 0), &buf));
        defer allocator.free(needle);
        const pos_arg = Builtins.arg(args, 1);
        const limit: usize = blk: {
            if (pos_arg == .undef) break :blk s.len;
            const n = pos_arg.numeric();
            if (std.math.isNan(n)) break :blk s.len;
            const t = @trunc(n);
            if (t <= 0) break :blk 0;
            if (t >= @as(f64, @floatFromInt(s.len))) break :blk s.len;
            break :blk @intFromFloat(t);
        };
        if (needle.len == 0) return Builtins.size(@min(limit, s.len));
        if (needle.len > s.len) return num(-1);
        var i: usize = @min(limit, s.len - needle.len);
        while (true) {
            if (std.mem.eql(u16, s[i..][0..needle.len], needle)) return Builtins.size(i);
            if (i == 0) break;
            i -= 1;
        }
        return num(-1);
    }

    fn concat(bytes: []const u8, args: []const V) V {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, bytes) catch @panic("out of memory");
        for (args) |arg| {
            var buf: [64]u8 = undefined;
            out.appendSlice(allocator, Builtins.asText(arg, &buf)) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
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
            return RegexBuiltin.stringReplace(base, s, search_arg.collection.regex.?, Builtins.arg(args, 1), all);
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
        const bytes = base.str.bytes;
        if (comptime eq(u8, name, "trimStart") or eq(u8, name, "trimLeft"))
            return Builtins.fromUnits(std.mem.trimStart(u16, s, &NumberBuiltin.spaces));
        if (comptime eq(u8, name, "trimEnd") or eq(u8, name, "trimRight"))
            return Builtins.fromUnits(std.mem.trimEnd(u16, s, &NumberBuiltin.spaces));
        if (comptime eq(u8, name, "padStart")) return pad(s, args, true);
        if (comptime eq(u8, name, "padEnd")) return pad(s, args, false);
        if (comptime eq(u8, name, "repeat")) return repeat(bytes, args);
        if (comptime eq(u8, name, "lastIndexOf")) return lastIndexOf(s, args);
        if (comptime eq(u8, name, "concat")) return concat(bytes, args);
        if (comptime eq(u8, name, "codePointAt")) return codePointAt(s, args);
        if (comptime eq(u8, name, "replace")) return replace(base, s, args, false);
        if (comptime eq(u8, name, "replaceAll")) return replace(base, s, args, true);
        if (comptime feat.regex) {
            if (comptime eq(u8, name, "search")) return RegexBuiltin.stringSearch(s, args);
            if (comptime eq(u8, name, "match")) return RegexBuiltin.stringMatch(base, s, args);
            if (comptime eq(u8, name, "matchAll")) return RegexBuiltin.stringMatchAll(base, args);
        }
        if (comptime eq(u8, name, "isWellFormed")) return boolean(true);
        if (comptime eq(u8, name, "toWellFormed")) return base.read();
        if (comptime feat.obj_extra) if (comptime eq(u8, name, "substr")) return NumberFmt.substr(s, args);
        if (comptime eq(u8, name, "toString") or eq(u8, name, "valueOf")) return base.read();
        return null;
    }

    fn fromCharCode(args: []const V) V {
        defer Builtins.release(args);
        var buf = allocator.alloc(u16, args.len) catch @panic("out of memory");
        defer allocator.free(buf);
        for (args, 0..) |v, i| buf[i] = @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(v)));
        return Builtins.fromUnits(buf);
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
