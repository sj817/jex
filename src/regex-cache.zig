// Global (pattern, flags) RegExp bytecode cache, 128-bit ASCII mask precompute, and regex_lit_* fast entry points.
const RegexCache = struct {
    var entries: std.StringHashMapUnmanaged(*RegexObject) = .empty;

    fn parseFlags(raw: []const u8) ?struct { flags: RegexFlags, str: []u8 } {
        var f: RegexFlags = .{};
        for (raw) |c| {
            const slot: *bool = switch (c) {
                'd' => &f.has_indices,
                'g' => &f.global,
                'i' => &f.ignore_case,
                'm' => &f.multiline,
                's' => &f.dot_all,
                'u' => &f.unicode,
                'v' => &f.unicode_sets,
                'y' => &f.sticky,
                else => return null,
            };
            if (slot.*) return null;
            slot.* = true;
        }
        if (f.unicode and f.unicode_sets) return null;
        const pairs = .{ .{ f.has_indices, 'd' }, .{ f.global, 'g' }, .{ f.ignore_case, 'i' }, .{ f.multiline, 'm' }, .{ f.dot_all, 's' }, .{ f.unicode, 'u' }, .{ f.unicode_sets, 'v' }, .{ f.sticky, 'y' } };
        var buf: [8]u8 = undefined;
        var len: usize = 0;
        inline for (pairs) |pair| {
            if (pair[0]) {
                buf[len] = pair[1];
                len += 1;
            }
        }
        return .{ .flags = f, .str = allocator.dupe(u8, buf[0..len]) catch @panic("out of memory") };
    }

    fn escapeSource(raw: []const u8, unicode_sets: bool) []u8 {
        if (raw.len == 0) return allocator.dupe(u8, "(?:)") catch @panic("out of memory");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var cls_depth: usize = 0;
        var i: usize = 0;
        while (i < raw.len) : (i += 1) {
            const c = raw[i];
            if (c == '\\' and i + 1 < raw.len) {
                out.append(allocator, '\\') catch @panic("out of memory");
                i += 1;
                const next = raw[i];
                if (next == '\n') out.append(allocator, 'n') catch @panic("out of memory") else if (next == '\r') out.append(allocator, 'r') catch @panic("out of memory") else out.append(allocator, next) catch @panic("out of memory");
                continue;
            }
            if (c == '[' and (unicode_sets or cls_depth == 0)) cls_depth += 1 else if (c == ']' and cls_depth > 0) cls_depth -= 1;
            if (c == '/' and cls_depth == 0) out.appendSlice(allocator, "\\/") catch @panic("out of memory") else if (c == '\n') out.appendSlice(allocator, "\\n") catch @panic("out of memory") else if (c == '\r') out.appendSlice(allocator, "\\r") catch @panic("out of memory") else out.append(allocator, c) catch @panic("out of memory");
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn computeAsciiMask(cls: CharClass, ignore_case: bool) u128 {
        var mask: u128 = 0;
        var cp: u32 = 0;
        while (cp < 128) : (cp += 1) {
            const b: u8 = @intCast(cp);
            var hit = false;
            if (cls.exact) {
                hit = RegexSet.contains(cls.ranges, cp);
            } else {
                hit = (cls.digit and (b >= '0' and b <= '9')) or
                    (cls.not_digit and !(b >= '0' and b <= '9')) or
                    (cls.word and RegexAscii.isWordByte(b)) or
                    (cls.not_word and !RegexAscii.isWordByte(b)) or
                    (cls.space and RegexAscii.isSpaceByte(b)) or
                    (cls.not_space and !RegexAscii.isSpaceByte(b));
                if (!hit) {
                    const alt: ?u32 = if (ignore_case) RegexVm.altFold(cp) else null;
                    for (cls.ranges) |r| {
                        if ((cp >= r.lo and cp <= r.hi) or (alt != null and alt.? >= r.lo and alt.? <= r.hi)) {
                            hit = true;
                            break;
                        }
                    }
                }
                if (cls.negated) hit = !hit;
            }
            if (hit) mask |= (@as(u128, 1) << @intCast(b));
        }
        return mask;
    }

    fn prepareFastAlt(obj: *RegexObject) void {
        if (obj.flags.ignore_case or obj.flags.isUnicode() or obj.capture_count != 0 or obj.classes.len != 1) return;
        const pat = obj.source;
        if (pat.len < 5 or pat[0] != '[') return;
        var pos: usize = 1;
        while (pos < pat.len) : (pos += 1) {
            if (pat[pos] == '\\') {
                pos += 1;
                if (pos >= pat.len) return;
            } else if (pat[pos] == ']') break;
        }
        if (pos + 2 >= pat.len or pat[pos] != ']' or pat[pos + 1] != '|') return;
        pos += 2;
        const base_mask = obj.classes[0].ascii_mask;
        var alt_mask = base_mask;
        var prefs: [4][12]u8 = undefined;
        var lens: [4]u8 = .{ 0, 0, 0, 0 };
        var count: u8 = 0;
        while (pos <= pat.len) {
            var buf: [12]u8 = undefined;
            var len: usize = 0;
            var opt_idx: ?usize = null;
            while (pos < pat.len and pat[pos] != '|') {
                var c = pat[pos];
                pos += 1;
                if (c == '\\') {
                    if (pos >= pat.len) return;
                    const e = pat[pos];
                    pos += 1;
                    c = switch (e) {
                        'n' => '\n',
                        'r' => '\r',
                        't' => '\t',
                        'f' => 0x0C,
                        'v' => 0x0B,
                        '/', '.', '-', '\\', '^', '$', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|' => e,
                        else => return,
                    };
                } else if (c >= 128 or std.mem.indexOfScalar(u8, "^$*+?()[]{}", c) != null) return;
                if (len >= 12) return;
                buf[len] = c;
                len += 1;
                if (pos < pat.len and pat[pos] == '?') {
                    if (opt_idx != null or len == 1) return;
                    opt_idx = len - 1;
                    pos += 1;
                }
            }
            if (len < 2) return;
            if ((base_mask & (@as(u128, 1) << @intCast(buf[0]))) != 0) return;
            if (opt_idx) |oi| {
                if (len - 1 < 2 or count + 2 > 4) return;
                var w: usize = 0;
                for (0..len) |k| if (k != oi) {
                    prefs[count][w] = buf[k];
                    w += 1;
                };
                lens[count] = @intCast(w);
                alt_mask |= (@as(u128, 1) << @intCast(prefs[count][0]));
                count += 1;
            }
            if (count >= 4) return;
            @memcpy(prefs[count][0..len], buf[0..len]);
            lens[count] = @intCast(len);
            alt_mask |= (@as(u128, 1) << @intCast(buf[0]));
            count += 1;
            if (pos >= pat.len) break;
            pos += 1;
        }
        if (count == 0) return;
        obj.fast_base_mask = base_mask;
        obj.fast_alt_mask = alt_mask;
        obj.fast_pref_count = count;
        obj.fast_pref_lens = lens;
        obj.fast_prefs = prefs;
    }

    fn prepare(obj: *RegexObject) void {
        for (obj.classes) |*cls| {
            cls.ascii_mask = computeAsciiMask(cls.*, obj.flags.ignore_case);
        }
        prepareFastAlt(obj);
    }

    fn buildKey(buf: *[256]u8, flags: []const u8, pat: []const u8) struct { slice: []const u8, heap: bool } {
        const total = flags.len + 1 + pat.len;
        const dst = if (total <= buf.len) buf[0..total] else allocator.alloc(u8, total) catch @panic("out of memory");
        @memcpy(dst[0..flags.len], flags);
        dst[flags.len] = 0;
        @memcpy(dst[flags.len + 1 ..], pat);
        return .{ .slice = dst, .heap = total > buf.len };
    }

    fn get(pat: []const u8, flags: []const u8) RegexParser.CompileErr!*RegexObject {
        var kbuf: [256]u8 = undefined;
        const key = buildKey(&kbuf, flags, pat);
        defer if (key.heap) allocator.free(key.slice);
        if (entries.get(key.slice)) |cached| return cached;
        const obj = try RegexParser.compileResult(pat, flags);
        prepare(obj);
        const owned_key = allocator.dupe(u8, key.slice) catch @panic("out of memory");
        entries.put(allocator, owned_key, obj) catch @panic("out of memory");
        return obj;
    }

    fn cleanup() void {
        var it = entries.iterator();
        while (it.next()) |item| {
            allocator.free(item.key_ptr.*);
            item.value_ptr.*.deinit();
        }
        entries.deinit(allocator);
        entries = .empty;
    }

    fn getOrThrow(args: []const V) ?*RegexObject {
        var pbuf: [64]u8 = undefined;
        var fbuf: [64]u8 = undefined;
        const pat = Builtins.asText(Builtins.arg(args, 0), &pbuf);
        const flags = Builtins.asText(Builtins.arg(args, 1), &fbuf);
        return get(pat, flags) catch |err| switch (err) {
            error.InvalidFlags => {
                _ = Flow.throwError("SyntaxError", "Invalid flags supplied to RegExp constructor");
                return null;
            },
            error.InvalidPattern => {
                _ = Flow.throwError("SyntaxError", "Invalid regular expression");
                return null;
            },
        };
    }

    fn litTest(args: []const V) V {
        defer Builtins.release(args);
        const re = getOrThrow(args) orelse return .undef;
        const raw_recv = Builtins.arg(args, 2);
        if (dispatchObjRegex("search", raw_recv, re, null)) |res| return res;
        var buf: [64]u8 = undefined;
        const bytes = Builtins.asText(raw_recv, &buf);
        if (RegexAscii.canUse(re, bytes)) return boolean(RegexAscii.testAt(re, bytes, 0, re.flags.sticky) != null);
        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();
        return boolean(RegexVm.testAt(re, ubuf.fill(bytes), 0, re.flags.sticky) != null);
    }

    fn litExec(args: []const V) V {
        defer Builtins.release(args);
        const re = getOrThrow(args) orelse return .undef;
        const raw_in = Builtins.arg(args, 2);
        var owned_in: ?V = null;
        defer if (owned_in) |v| v.drop();
        const in_v: V = if (raw_in == .str) raw_in else blk: {
            var buf: [64]u8 = undefined;
            const s = String.copy(Builtins.asText(raw_in, &buf));
            owned_in = s;
            break :blk s;
        };
        const bytes = in_v.str.bytes;
        if (RegexAscii.canUse(re, bytes)) {
            const found = RegexAscii.execAt(re, bytes, 0, re.flags.sticky) orelse return V.nil;
            defer found.deinit();
            return RegexBuiltin.buildMatchArrayAscii(in_v, bytes, found);
        }
        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();
        const units = ubuf.fill(bytes);
        const found = RegexVm.execAt(re, units, 0, re.flags.sticky) orelse return V.nil;
        defer found.deinit();
        return RegexBuiltin.buildMatchArray(in_v, units, found);
    }

    fn dispatchObjRegex(method: []const u8, recv: V, re: *RegexObject, extra: ?V) ?V {
        if (comptime use_arc) {
            if (recv == .collection and recv.collection.kind == .object) {
                const c = recv.collection;
                if (c.lookup(method) != null or c.has_accessor or c.class_id != null or c.has_proto) {
                    var call_args: [2]V = undefined;
                    call_args[0] = Collection.makeRegex(re.clone());
                    const n: usize = if (extra) |ev| blk: {
                        call_args[1] = ev.read();
                        break :blk 2;
                    } else 1;
                    if (Builtins.dispatchDynamicMethod(method, recv.read(), call_args[0..n])) |res| return res;
                    Builtins.release(call_args[0..n]);
                    recv.drop();
                }
            }
        }
        return null;
    }

    fn litSearch(args: []const V) V {
        defer Builtins.release(args);
        const re = getOrThrow(args) orelse return .undef;
        var buf: [64]u8 = undefined;
        const bytes = Builtins.asText(Builtins.arg(args, 2), &buf);
        if (RegexAscii.canUse(re, bytes)) {
            const sp = RegexAscii.testAt(re, bytes, 0, false) orelse return num(-1);
            return Builtins.size(sp.start);
        }
        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();
        const sp = RegexVm.testAt(re, ubuf.fill(bytes), 0, false) orelse return num(-1);
        return Builtins.size(sp.start);
    }

    fn litReplace(args: []const V) V {
        defer Builtins.release(args);
        const re = getOrThrow(args) orelse return .undef;
        const raw_recv = Builtins.arg(args, 2);
        const repl_v = Builtins.arg(args, 3);
        const is_all_arg = Builtins.arg(args, 4);
        const require_global = is_all_arg == .boolean and is_all_arg.boolean;
        if (dispatchObjRegex(if (require_global) "replaceAll" else "replace", raw_recv, re, repl_v)) |res| return res;
        if (require_global and !re.flags.global)
            return Flow.throwError("TypeError", "String.prototype.replaceAll called with a non-global RegExp argument");
        var owned_recv: ?V = null;
        defer if (owned_recv) |v| v.drop();
        const recv_v: V = if (raw_recv == .str) raw_recv else blk: {
            var buf: [64]u8 = undefined;
            const s = String.copy(Builtins.asText(raw_recv, &buf));
            owned_recv = s;
            break :blk s;
        };
        const recv_bytes = recv_v.str.bytes;
        if (RegexAscii.canUse(re, recv_bytes) and repl_v != .callable) {
            var rbuf: [64]u8 = undefined;
            const rep_bytes = Builtins.asText(repl_v, &rbuf);
            if (std.mem.indexOfScalar(u8, rep_bytes, '$') == null) {
                return RegexAscii.replacePlain(recv_v, recv_bytes, re, rep_bytes, re.flags.global);
            }
        }
        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();
        const units = ubuf.fill(recv_bytes);
        const cloned = re.clone();
        defer cloned.deinit();
        return RegexBuiltin.stringReplace(recv_v, units, cloned, repl_v, false);
    }

    fn litSplit(args: []const V) V {
        defer Builtins.release(args);
        const re = getOrThrow(args) orelse return .undef;
        const raw_recv = Builtins.arg(args, 2);
        const limit_v = Builtins.arg(args, 3);
        if (dispatchObjRegex("split", raw_recv, re, if (limit_v == .undef) null else limit_v)) |res| return res;
        const raw_lim = if (limit_v == .undef) 4294967295.0 else Builtins.integer(limit_v);
        const limit: usize = if (std.math.isFinite(raw_lim)) @intFromFloat(@mod(raw_lim, 4294967296.0)) else 0;
        if (limit == 0) return Collection.make(true, &.{});
        var owned_recv: ?V = null;
        defer if (owned_recv) |v| v.drop();
        const recv_v: V = if (raw_recv == .str) raw_recv else blk: {
            var buf: [64]u8 = undefined;
            const s = String.copy(Builtins.asText(raw_recv, &buf));
            owned_recv = s;
            break :blk s;
        };
        const recv_bytes = recv_v.str.bytes;
        if (RegexAscii.canUse(re, recv_bytes)) return RegexAscii.split(recv_v, recv_bytes, re, limit);
        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();
        return RegexBuiltin.stringSplit(ubuf.fill(recv_bytes), re, limit);
    }
};
