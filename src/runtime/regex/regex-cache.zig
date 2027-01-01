// Global (pattern, flags) RegExp bytecode cache,
// 128-bit ASCII mask precompute, and regex_lit_* fast entry points.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const RegexAscii = _zls.RegexAscii;
const RegexAsciiFast = _zls.RegexAsciiFast;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexCacheMeta = _zls.RegexCacheMeta;
const RegexFlags = _zls.RegexFlags;
const RegexObject = _zls.RegexObject;
const RegexParser = _zls.RegexParser;
const RegexPrefilter = _zls.RegexPrefilter;
const RegexVm = _zls.RegexVm;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexCache = struct {
    const L1Slot = struct {
        pat_ptr: usize = 0,
        pat_len: usize = 0,
        flags_mask: u8 = 0,
        obj: ?*RegexObject = null,
    };

    pub const FastMeta = RegexCacheMeta.FastMeta;
    pub const AotFn = *const fn ([]const u8, usize, bool, *[32]isize) i32;
    pub var aot_lookup_fn: ?*const fn ([]const u8, []const u8) ?AotFn =
        if (@hasDecl(@import("root"), "jex_re_aot_lookup"))
            @import("root").jex_re_aot_lookup
        else
            null;
    var entries: std.StringHashMapUnmanaged(*RegexObject) = .empty;
    var l1_cache: [64]L1Slot = [_]L1Slot{.{}} ** 64;

    inline fn flagsMask(raw: []const u8) ?u8 {
        var m: u8 = 0;
        for (raw) |c| {
            const bit = std.mem.indexOfScalar(u8, "dgimsuvy", c) orelse return null;
            const mask: u8 = @as(u8, 1) << @intCast(bit);
            if ((m & mask) != 0) return null;
            m |= mask;
        }

        if ((m & 96) == 96) return null;
        return m;
    }

    const getMeta = RegexCacheMeta.getMeta;
    const prepare = RegexCacheMeta.prepare;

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
        const pairs = .{
            .{ f.has_indices, 'd' },
            .{ f.global, 'g' },
            .{ f.ignore_case, 'i' },
            .{ f.multiline, 'm' },
            .{ f.dot_all, 's' },
            .{ f.unicode, 'u' },
            .{ f.unicode_sets, 'v' },
            .{ f.sticky, 'y' },
        };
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
                if (next == '\n') {
                    out.append(allocator, 'n') catch @panic("out of memory");
                } else if (next == '\r') {
                    out.append(allocator, 'r') catch @panic("out of memory");
                } else {
                    out.append(allocator, next) catch @panic("out of memory");
                }
                continue;
            }

            if (c == '[' and (unicode_sets or cls_depth == 0)) {
                cls_depth += 1;
            } else if (c == ']' and cls_depth > 0) cls_depth -= 1;
            if (c == '/' and cls_depth == 0) {
                out.appendSlice(allocator, "\\/") catch @panic("out of memory");
            } else if (c == '\n') {
                out.appendSlice(allocator, "\\n") catch @panic("out of memory");
            } else if (c == '\r') {
                out.appendSlice(allocator, "\\r") catch @panic("out of memory");
            } else if (c == 0x2028) {
                out.appendSlice(allocator, "\\u2028") catch @panic("out of memory");
            } else if (c == 0x2029) {
                out.appendSlice(allocator, "\\u2029") catch @panic("out of memory");
            } else {
                out.append(allocator, c) catch @panic("out of memory");
            }
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn buildKey(buf: *[256]u8, flags: []const u8, pat: []const u8) struct { slice: []const u8, heap: bool } {
        const total = flags.len + 1 + pat.len;
        const dst = if (total <= buf.len)
            buf[0..total]
        else
            allocator.alloc(u8, total) catch @panic("out of memory");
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
        RegexPrefilter.prepare(obj);
        if (aot_lookup_fn) |lu| obj.aot_fn = lu(pat, flags);
        const owned_key = allocator.dupe(u8, key.slice) catch @panic("out of memory");
        entries.put(allocator, owned_key, obj) catch @panic("out of memory");
        return obj;
    }

    fn getStatic(pat: []const u8, flags: []const u8) RegexParser.CompileErr!*RegexObject {
        const fm = flagsMask(flags) orelse return get(pat, flags);
        const p_ptr = @intFromPtr(pat.ptr);
        const mix = (p_ptr >> 3) ^ (pat.len *% 0x9e3779b9) ^ (@as(usize, fm) *% 0x45d9f3b);
        const idx = mix & (l1_cache.len - 1);
        const slot = &l1_cache[idx];
        if (slot.obj) |cached| {
            if (slot.pat_ptr == p_ptr and slot.pat_len == pat.len and slot.flags_mask == fm) {
                return cached;
            }
        }

        const obj = try get(pat, flags);
        slot.* = .{ .pat_ptr = p_ptr, .pat_len = pat.len, .flags_mask = fm, .obj = obj };
        return obj;
    }

    fn cleanup() void {
        l1_cache = [_]L1Slot{.{}} ** 64;
        RegexCacheMeta.reset();
        RegexPrefilter.reset();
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
        const pat_v = Builtins.arg(args, 0);
        const flags_v = Builtins.arg(args, 1);
        const pat = Builtins.asText(pat_v, &pbuf);
        const flags = Builtins.asText(flags_v, &fbuf);
        const is_static_pat = String.isStatic(pat_v);
        const res = if (is_static_pat) getStatic(pat, flags) else get(pat, flags);
        return res catch |err| switch (err) {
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
        if (!re.flags.sticky and !re.flags.global and RegexAscii.canUse(re, bytes)) {
            if (RegexPrefilter.testFast(re, bytes)) |hit| return boolean(hit);
        }

        if (re.capture_count <= 15 and RegexAscii.canUse(re, bytes)) {
            if (re.aot_fn) |afn| {
                var caps: [32]isize = undefined;
                const r = afn(bytes, 0, re.flags.sticky, &caps);
                if (r != -2) return boolean(r >= 0);
            }
        }

        if (RegexAscii.canUse(re, bytes)) {
            return boolean(RegexAscii.testAt(re, bytes, 0, re.flags.sticky) != null);
        }

        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();

        return boolean(RegexVm.testAt(re, ubuf.fill(bytes), 0, re.flags.sticky) != null);
    }

    inline fn buildAotMatchN(in_v: V, bytes: []const u8, caps: []const isize, n_groups: usize) V {
        const n: usize = @min(@as(usize, n_groups), @as(usize, 15));
        Collection.next_id += 1;
        const col = Collection.create(.array, @as(usize, 1) + n, Collection.next_id);
        const in_s = in_v.asStr();
        const s0: usize = @intCast(caps[0]);
        const e0: usize = @intCast(caps[1]);
        col.items[0] = if (s0 == 0 and e0 == bytes.len)
            in_v.read()
        else
            String.sliceAscii(in_s, bytes[s0..e0]);
        for (0..n) |i| {
            const cs = caps[(1 + i) * 2];
            const ce = caps[(1 + i) * 2 + 1];
            col.items[1 + i] = if (cs >= 0 and ce >= cs and @as(usize, @intCast(ce)) <= bytes.len)
                String.sliceAscii(in_s, bytes[@intCast(cs)..@intCast(ce)])
            else
                .undef;
        }

        const ex = col.ensureArrayExtras();
        ex.match_index = s0;
        ex.match_input = in_v.read();
        ex.match_groups = null;
        return V.makeCol(col);
    }

    pub inline fn buildAotMatchLean(in_v: V, bytes: []const u8, caps: []const isize, n_groups: usize) V {
        return buildAotMatchMasked(in_v, bytes, caps, n_groups, 0xFFFF);
    }

    pub inline fn buildAotMatchMasked(
        in_v: V,
        bytes: []const u8,
        caps: []const isize,
        n_groups: usize,
        used_mask: u32,
    ) V {
        const n: usize = @min(@as(usize, n_groups), @as(usize, 15));
        Collection.next_id += 1;
        const col = Collection.create(.array, @as(usize, 1) + n, Collection.next_id);
        const in_s = in_v.asStr();
        const s0: usize = @intCast(caps[0]);
        const e0: usize = @intCast(caps[1]);
        if ((used_mask & 1) == 0) {
            col.items[0] = .undef;
        } else if (s0 == 0 and e0 == bytes.len) {
            col.items[0] = in_v.read();
        } else {
            col.items[0] = String.sliceAscii(in_s, bytes[s0..e0]);
        }
        for (0..n) |i| {
            const k: u5 = @intCast(1 + i);
            if ((used_mask & (@as(u32, 1) << k)) == 0) {
                col.items[k] = .undef;
                continue;
            }
            const cs = caps[(1 + i) * 2];
            const ce = caps[(1 + i) * 2 + 1];
            col.items[k] = if (cs >= 0 and ce >= cs and @as(usize, @intCast(ce)) <= bytes.len)
                String.sliceAscii(in_s, bytes[@intCast(cs)..@intCast(ce)])
            else
                .undef;
        }
        return V.makeCol(col);
    }

    fn buildAotMatch(in_v: V, bytes: []const u8, caps: *const [32]isize) V {
        var n: usize = 0;
        while (n < 15 and caps[(1 + n) * 2] != -2) : (n += 1) {}
        return buildAotMatchN(in_v, bytes, caps, n);
    }

    fn litExec(args: []const V) V {
        defer Builtins.release(args);

        const re = getOrThrow(args) orelse return .undef;
        const raw_in = Builtins.arg(args, 2);
        var owned_in: ?V = null;
        defer if (owned_in) |v| v.drop();

        const in_v: V = if (raw_in.isStr()) raw_in else blk: {
            var buf: [64]u8 = undefined;
            const s = String.copy(Builtins.asText(raw_in, &buf));
            owned_in = s;
            break :blk s;
        };
        const bytes = in_v.asStr().bytes;
        if (!re.flags.has_indices and !re.has_named_groups and
            re.capture_count <= 15 and RegexAscii.canUse(re, bytes))
        {
            if (re.aot_fn) |afn| {
                var caps: [32]isize = undefined;
                const r = afn(bytes, 0, re.flags.sticky, &caps);
                if (r == -1) return V.nil;
                if (r >= 0 and caps[0] >= 0 and caps[1] >= caps[0] and
                    @as(usize, @intCast(caps[1])) <= bytes.len)
                {
                    return buildAotMatchN(in_v, bytes, &caps, re.capture_count);
                }
            }
        }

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
            if (recv.isCol() and recv.asCol().kind == .object) {
                const c = recv.asCol();
                if (c.lookup(method) != null or c.has_accessor or c.class_id != null or c.has_proto) {
                    var call_args: [2]V = undefined;
                    call_args[0] = Collection.makeRegex(re.clone());
                    const n: usize = if (extra) |ev| blk: {
                        call_args[1] = ev.read();
                        break :blk 2;
                    } else 1;
                    if (Builtins.dispatchDynamicMethod(method, recv.read(), call_args[0..n])) |res| {
                        return res;
                    }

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
        if (re.capture_count <= 15 and RegexAscii.canUse(re, bytes)) {
            if (re.aot_fn) |afn| {
                var caps: [32]isize = undefined;
                const r = afn(bytes, 0, false, &caps);
                if (r != -2) {
                    if (r >= 0) return Builtins.size(@intCast(r));
                    return num(-1);
                }
            }
        }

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
        const require_global = is_all_arg.isBool() and is_all_arg.asBool();
        const mname = if (require_global) "replaceAll" else "replace";
        if (dispatchObjRegex(mname, raw_recv, re, repl_v)) |res| {
            return res;
        }

        if (require_global and !re.flags.global) {
            const msg = "String.prototype.replaceAll called with a non-global RegExp argument";
            return Flow.throwError("TypeError", msg);
        }
        var owned_recv: ?V = null;
        defer if (owned_recv) |v| v.drop();

        const recv_v: V = if (raw_recv.isStr()) raw_recv else blk: {
            var buf: [64]u8 = undefined;
            const s = String.copy(Builtins.asText(raw_recv, &buf));
            owned_recv = s;
            break :blk s;
        };
        const recv_bytes = recv_v.asStr().bytes;
        if (RegexAsciiFast.tryReplaceAscii(
            re,
            recv_v,
            recv_bytes,
            repl_v,
            re.flags.global,
            false,
        )) |fast_res| {
            return fast_res;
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
        const lim_arg: ?V = if (limit_v.isUndef()) null else limit_v;
        if (dispatchObjRegex("split", raw_recv, re, lim_arg)) |res| {
            return res;
        }

        const raw_lim = if (limit_v.isUndef())
            4294967295.0
        else
            Builtins.integer(limit_v);
        const limit: usize = if (std.math.isFinite(raw_lim))
            @intFromFloat(@mod(raw_lim, 4294967296.0))
        else
            0;
        if (limit == 0) return Collection.make(true, &.{});
        var owned_recv: ?V = null;
        defer if (owned_recv) |v| v.drop();

        const recv_v: V = if (raw_recv.isStr()) raw_recv else blk: {
            var buf: [64]u8 = undefined;
            const s = String.copy(Builtins.asText(raw_recv, &buf));
            owned_recv = s;
            break :blk s;
        };
        const recv_bytes = recv_v.asStr().bytes;
        if (RegexAscii.canUse(re, recv_bytes)) {
            return RegexAsciiFast.split(recv_v, recv_bytes, re, limit);
        }

        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();

        return RegexBuiltin.stringSplit(ubuf.fill(recv_bytes), re, limit);
    }
};
