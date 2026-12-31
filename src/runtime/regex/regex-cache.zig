// Global (pattern, flags) RegExp bytecode cache, 128-bit ASCII mask precompute, and regex_lit_* fast entry points.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const CharClass = _zls.CharClass;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const RegInst = _zls.RegInst;
const RegexAscii = _zls.RegexAscii;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexFlags = _zls.RegexFlags;
const RegexObject = _zls.RegexObject;
const RegexParser = _zls.RegexParser;
const RegexSet = _zls.RegexSet;
const RegexVm = _zls.RegexVm;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexCache = struct {
    const L1Slot = struct { pat_ptr: usize = 0, pat_len: usize = 0, flags_mask: u8 = 0, obj: ?*RegexObject = null };
    const FastMeta = struct { qc_len: u8 = 0, qc_mask: u32 = 0, qc_val: u32 = 0, anchor_off: u8 = 0, anchor_byte: u8 = 0, anchor_ic: bool = false, has_back_walk: bool = false, lead_rep_cls: u128 = 0 };
    const MetaSlot = struct { re_ptr: usize = 0, meta: FastMeta = .{} };
    pub const AotFn = *const fn ([]const u8, *[32]isize) i32;
    const AotSlot = struct { re_ptr: usize = 0, aot_fn: ?AotFn = null };
    pub var aot_lookup_fn: ?*const fn ([]const u8, []const u8) ?AotFn = if (@hasDecl(@import("root"), "jex_re_aot_lookup")) @import("root").jex_re_aot_lookup else null;
    var entries: std.StringHashMapUnmanaged(*RegexObject) = .empty;
    var l1_cache: [64]L1Slot = [_]L1Slot{.{}} ** 64;
    var meta_slots: [256]MetaSlot = [_]MetaSlot{.{}} ** 256;
    var aot_slots: [256]AotSlot = [_]AotSlot{.{}} ** 256;
    inline fn flagsMask(raw: []const u8) ?u8 {
        var m: u8 = 0;
        for (raw) |c| {
            const bit = std.mem.indexOfScalar(u8, "dgimsuvy", c) orelse return null;
            const mask: u8 = @as(u8, 1) << @intCast(bit);
            if ((m & mask) != 0) return null;
            m |= mask;
        }
        return if ((m & 96) == 96) null else m;
    }
    inline fn getMeta(re: *const RegexObject) FastMeta {
        const p = @intFromPtr(re);
        const sl = meta_slots[(p >> 4) & (meta_slots.len - 1)];
        return if (sl.re_ptr == p) sl.meta else .{};
    }
    inline fn getAot(re: *const RegexObject) ?AotFn {
        const p = @intFromPtr(re);
        const sl = aot_slots[(p >> 4) & (aot_slots.len - 1)];
        return if (sl.re_ptr == p) sl.aot_fn else null;
    }
    inline fn copyAotSlot(src: *const RegexObject, dst: *const RegexObject) void {
        const afn = getAot(src) orelse return;
        const p = @intFromPtr(dst);
        aot_slots[(p >> 4) & (aot_slots.len - 1)] = .{ .re_ptr = p, .aot_fn = afn };
    }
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
                    for (cls.ranges) |r| if ((cp >= r.lo and cp <= r.hi) or (alt != null and alt.? >= r.lo and alt.? <= r.hi)) {
                        hit = true;
                        break;
                    };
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
    fn instAsciiMask(obj: *const RegexObject, inst: RegInst) ?u128 {
        return switch (inst) {
            .char => |ch| blk: {
                if (ch >= 128) break :blk null;
                const b: u8 = @intCast(ch);
                var m: u128 = @as(u128, 1) << @intCast(b);
                if (obj.flags.ignore_case and ((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z'))) {
                    m |= @as(u128, 1) << @intCast(b ^ 0x20);
                }
                break :blk m;
            },
            .class => |cls_idx| obj.classes[cls_idx].ascii_mask,
            .shorthand => |sh| blk: {
                var m: u128 = 0;
                var cp: u8 = 0;
                while (cp < 128) : (cp += 1) {
                    if (RegexAscii.matchShorthand(sh, cp)) m |= @as(u128, 1) << @intCast(cp);
                }
                break :blk m;
            },
            else => null,
        };
    }
    fn maskToByteMV(mask: u128) ?struct { m: u8, v: u8 } {
        if (mask == 0) return null;
        var common_m: u8 = 0xFF;
        var common_v: u8 = 0;
        var first = true;
        var b: u8 = 0;
        while (b < 128) : (b += 1) {
            if (((mask >> @intCast(b)) & 1) == 0) continue;
            if (first) {
                common_v = b;
                first = false;
            } else {
                common_m &= ~(common_v ^ b);
                common_v &= common_m;
                if (common_m == 0) return .{ .m = 0, .v = 0 };
            }
        }
        return .{ .m = common_m, .v = common_v };
    }
    fn extractLinearPrefix(obj: *const RegexObject, start_pc: usize, out_m: *[4]u8, out_v: *[4]u8) u8 {
        var pc = start_pc;
        var len: u8 = 0;
        var steps: usize = 0;
        while (pc < obj.code.len and len < 4 and steps < 16) : (steps += 1) {
            switch (obj.code[pc]) {
                .save_start, .save_end => pc += 1,
                .jmp => |target| pc = target,
                .char, .class, .shorthand => |_, tag| {
                    const inst = obj.code[pc];
                    if (tag == .char and inst.char < 128) {
                        const b: u8 = @intCast(inst.char);
                        if (obj.flags.ignore_case and ((b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z'))) {
                            out_m[len] = 0xDF;
                            out_v[len] = b & 0xDF;
                        } else {
                            out_m[len] = 0xFF;
                            out_v[len] = b;
                        }
                    } else {
                        const bm = instAsciiMask(obj, inst) orelse break;
                        const mv = maskToByteMV(bm) orelse break;
                        out_m[len] = mv.m;
                        out_v[len] = mv.v;
                    }
                    len += 1;
                    pc += 1;
                },
                else => break,
            }
        }
        return len;
    }
    fn prepareQuickCheck(obj: *const RegexObject, meta: *FastMeta) void {
        var pc: usize = 0;
        while (pc < obj.code.len and (obj.code[pc] == .save_start or obj.code[pc] == .save_end)) pc += 1;
        if (pc >= obj.code.len) return;
        var m: [4]u8 = .{ 0, 0, 0, 0 };
        var v: [4]u8 = .{ 0, 0, 0, 0 };
        var min_len: u8 = 0;
        if (obj.code[pc] == .split) {
            var stack: [16]usize = undefined;
            var sp: usize = 0;
            stack[sp] = pc;
            sp += 1;
            var branches: usize = 0;
            while (sp > 0) {
                sp -= 1;
                const cur = stack[sp];
                if (cur < obj.code.len and obj.code[cur] == .split) {
                    if (sp + 2 > stack.len) return;
                    stack[sp] = obj.code[cur].split.b;
                    sp += 1;
                    stack[sp] = obj.code[cur].split.a;
                    sp += 1;
                    continue;
                }
                var bm: [4]u8 = .{ 0, 0, 0, 0 };
                var bv: [4]u8 = .{ 0, 0, 0, 0 };
                const blen = extractLinearPrefix(obj, cur, &bm, &bv);
                if (blen < 2 or branches >= 8) return;
                if (branches == 0) {
                    m = bm;
                    v = bv;
                    min_len = blen;
                } else {
                    min_len = @min(min_len, blen);
                    for (0..min_len) |k| {
                        var km = m[k] & bm[k];
                        km &= ~((v[k] ^ bv[k]) & km);
                        m[k] = km;
                        v[k] = v[k] & km;
                    }
                }
                branches += 1;
            }
            if (branches == 0) return;
        } else {
            min_len = extractLinearPrefix(obj, pc, &m, &v);
        }
        if (min_len >= 4 and @popCount(std.mem.readInt(u32, &m, .little)) >= 8) {
            meta.* = .{ .qc_len = 4, .qc_mask = std.mem.readInt(u32, &m, .little), .qc_val = std.mem.readInt(u32, &v, .little) };
        } else if (min_len >= 2 and @popCount(std.mem.readInt(u16, m[0..2], .little)) >= 6) {
            meta.* = .{ .qc_len = 2, .qc_mask = std.mem.readInt(u16, m[0..2], .little), .qc_val = std.mem.readInt(u16, v[0..2], .little) };
        }
    }
    fn prepareAnchorSkip(obj: *const RegexObject, meta: *FastMeta) void {
        var pc: usize = 0;
        while (pc < obj.code.len and (obj.code[pc] == .save_start or obj.code[pc] == .save_end)) pc += 1;
        if (pc + 1 >= obj.code.len or obj.code[pc] != .rep_init or obj.code[pc + 1] != .rep_step) return;
        const r = obj.code[pc + 1].rep_step;
        if (r.min == 0 or r.min > 7 or r.body + 1 >= obj.code.len) return;
        if (obj.code[r.body + 1] != .jmp or obj.code[r.body + 1].jmp != pc + 1) return;
        const rep_mask = instAsciiMask(obj, obj.code[r.body]) orelse return;
        var cur = r.after;
        var extra: usize = 0;
        while (cur < obj.code.len and r.min + extra <= 7) {
            switch (obj.code[cur]) {
                .save_start, .save_end => cur += 1,
                .char => |ch| {
                    if (ch >= 128) return;
                    const ab: u8 = @intCast(ch);
                    meta.anchor_off = @intCast(r.min + extra);
                    meta.anchor_byte = ab;
                    meta.anchor_ic = obj.flags.ignore_case and ((ab >= 'a' and ab <= 'z') or (ab >= 'A' and ab <= 'Z'));
                    if (extra == 0) {
                        meta.has_back_walk = true;
                        meta.lead_rep_cls = rep_mask;
                    }
                    return;
                },
                .class, .shorthand, .any => {
                    extra += 1;
                    cur += 1;
                },
                else => return,
            }
        }
    }
    fn prepareFastMeta(obj: *const RegexObject) void {
        if (obj.flags.isUnicode() or obj.flags.multiline or obj.fast_alt_mask != 0 or obj.code.len == 0) return;
        if (obj.code[0] == .anchor_start) return;
        var meta: FastMeta = .{};
        prepareQuickCheck(obj, &meta);
        if (meta.qc_len == 0) prepareAnchorSkip(obj, &meta);
        if (meta.qc_len != 0 or meta.anchor_off != 0) {
            const p = @intFromPtr(obj);
            meta_slots[(p >> 4) & (meta_slots.len - 1)] = .{ .re_ptr = p, .meta = meta };
        }
    }
    fn prepare(obj: *RegexObject) void {
        for (obj.classes) |*cls| {
            cls.ascii_mask = computeAsciiMask(cls.*, obj.flags.ignore_case);
        }
        prepareFastAlt(obj);
        prepareFastMeta(obj);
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
        if (aot_lookup_fn) |lu| if (lu(pat, flags)) |afn| {
            const p = @intFromPtr(obj);
            aot_slots[(p >> 4) & (aot_slots.len - 1)] = .{ .re_ptr = p, .aot_fn = afn };
        };
        const owned_key = allocator.dupe(u8, key.slice) catch @panic("out of memory");
        entries.put(allocator, owned_key, obj) catch @panic("out of memory");
        return obj;
    }
    fn getStatic(pat: []const u8, flags: []const u8) RegexParser.CompileErr!*RegexObject {
        const fm = flagsMask(flags) orelse return get(pat, flags);
        const p_ptr = @intFromPtr(pat.ptr);
        const idx = ((p_ptr >> 3) ^ (pat.len *% 0x9e3779b9) ^ (@as(usize, fm) *% 0x45d9f3b)) & (l1_cache.len - 1);
        const slot = &l1_cache[idx];
        if (slot.obj) |cached| if (slot.pat_ptr == p_ptr and slot.pat_len == pat.len and slot.flags_mask == fm) return cached;
        const obj = try get(pat, flags);
        slot.* = .{ .pat_ptr = p_ptr, .pat_len = pat.len, .flags_mask = fm, .obj = obj };
        return obj;
    }
    fn cleanup() void {
        l1_cache = [_]L1Slot{.{}} ** 64;
        meta_slots = [_]MetaSlot{.{}} ** 256;
        aot_slots = [_]AotSlot{.{}} ** 256;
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
        if (!re.flags.sticky) if (getAot(re)) |afn| {
            var caps: [32]isize = undefined;
            const r = afn(bytes, &caps);
            if (r != -2) return boolean(r >= 0);
        };
        if (RegexAscii.canUse(re, bytes)) return boolean(RegexAscii.testAt(re, bytes, 0, re.flags.sticky) != null);
        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();
        return boolean(RegexVm.testAt(re, ubuf.fill(bytes), 0, re.flags.sticky) != null);
    }
    fn buildAotMatch(in_v: V, bytes: []const u8, caps: *const [32]isize) V {
        var n: usize = 0;
        while (n < 15 and caps[(1 + n) * 2] != -2) : (n += 1) {}
        const arr = Collection.make(true, &.{});
        arr.asCol().allocItems(1 + n);
        const s0: usize = @intCast(caps[0]);
        const e0: usize = @intCast(caps[1]);
        arr.asCol().items[0] = String.sliceOf(in_v.asStr(), bytes[s0..e0]);
        for (0..n) |i| {
            const cs = caps[(1 + i) * 2];
            const ce = caps[(1 + i) * 2 + 1];
            arr.asCol().items[1 + i] = if (cs >= 0 and ce >= cs) String.sliceOf(in_v.asStr(), bytes[@intCast(cs)..@intCast(ce)]) else .undef;
        }
        const ex = arr.asCol().ensureArrayExtras();
        ex.match_index = s0;
        ex.match_input = in_v.read();
        ex.match_groups = null;
        return arr;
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
        if (!re.flags.sticky and !re.flags.has_indices and !re.has_named_groups) if (getAot(re)) |afn| {
            var caps: [32]isize = @splat(-2);
            const r = afn(bytes, &caps);
            if (r == -1) return V.nil;
            if (r >= 0 and caps[0] >= 0 and caps[1] >= caps[0]) return buildAotMatch(in_v, bytes, &caps);
        };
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
        if (getAot(re)) |afn| {
            var caps: [32]isize = undefined;
            const r = afn(bytes, &caps);
            if (r != -2) return if (r >= 0) Builtins.size(@intCast(r)) else num(-1);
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
        if (dispatchObjRegex(if (require_global) "replaceAll" else "replace", raw_recv, re, repl_v)) |res| return res;
        if (require_global and !re.flags.global)
            return Flow.throwError("TypeError", "String.prototype.replaceAll called with a non-global RegExp argument");
        var owned_recv: ?V = null;
        defer if (owned_recv) |v| v.drop();
        const recv_v: V = if (raw_recv.isStr()) raw_recv else blk: {
            var buf: [64]u8 = undefined;
            const s = String.copy(Builtins.asText(raw_recv, &buf));
            owned_recv = s;
            break :blk s;
        };
        const recv_bytes = recv_v.asStr().bytes;
        if (RegexAscii.canUse(re, recv_bytes) and !repl_v.isCall()) {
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
        if (dispatchObjRegex("split", raw_recv, re, if (limit_v.isUndef()) null else limit_v)) |res| return res;
        const raw_lim = if (limit_v.isUndef()) 4294967295.0 else Builtins.integer(limit_v);
        const limit: usize = if (std.math.isFinite(raw_lim)) @intFromFloat(@mod(raw_lim, 4294967296.0)) else 0;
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
        if (RegexAscii.canUse(re, recv_bytes)) return RegexAscii.split(recv_v, recv_bytes, re, limit);
        var ubuf: RegexBuiltin.UnitsBuf = .{};
        defer ubuf.deinit();
        return RegexBuiltin.stringSplit(ubuf.fill(recv_bytes), re, limit);
    }
};
