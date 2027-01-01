// 256-bit ASCII start-byte bitmap prefilter and anchored schema micro-pattern direct scanner.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const RegexObject = _zls.RegexObject;
const Shorthand = _zls.Shorthand;
// @jex-zls:end

pub const RegexPrefilter = struct {
    pub const max_lit_branches: usize = 8;
    pub const max_lit_len: usize = 16;
    var next_uid: u32 = 1;

    pub const FastSchemaKind = enum(u8) {
        none = 0,
        lit_union = 1,
        prefix_class_plus = 2,
        exact_prefix_class_plus = 3,
    };

    pub const Prefilter = struct {
        has_prefilter: bool = false,
        allows_empty: bool = false,
        start_bitmap: [4]u64 = .{ 0, 0, 0, 0 },
        any_has_bitmap: bool = false,
        any_allows_empty: bool = false,
        any_start_bitmap: [4]u64 = .{ 0, 0, 0, 0 },
        kind: FastSchemaKind = .none,
        lit_count: u8 = 0,
        lit_allows_empty: bool = false,
        lit_lens: [max_lit_branches]u8 = .{ 0, 0, 0, 0, 0, 0, 0, 0 },
        lits: [max_lit_branches][max_lit_len]u8 = undefined,
        prefix_len: u8 = 0,
        prefix_bytes: [4]u8 = .{ 0, 0, 0, 0 },
        prefix_bitmap: [4]u64 = .{ 0, 0, 0, 0 },
        body_bitmap: [4]u64 = .{ 0, 0, 0, 0 },
        ignore_case: bool = false,
    };

    const Slot = struct {
        uid: u32 = 0,
        pf: Prefilter = .{},
    };

    var slots: [256]Slot = [_]Slot{.{}} ** 256;

    pub fn reset() void {
        slots = [_]Slot{.{}} ** 256;
    }

    inline fn allocUid() u32 {
        const id = next_uid;
        next_uid +%= 1;
        if (next_uid == 0) next_uid = 1;
        return id;
    }

    inline fn setBit(bm: *[4]u64, b: u8) void {
        bm[b >> 6] |= (@as(u64, 1) << @as(u6, @truncate(b)));
    }

    inline fn hasBit(bm: [4]u64, b: u8) bool {
        return ((bm[b >> 6] >> @as(u6, @truncate(b))) & 1) != 0;
    }

    inline fn isWordByte(b: u8) bool {
        return (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z') or (b >= '0' and b <= '9') or b == '_';
    }

    inline fn isSpaceByte(b: u8) bool {
        return (b >= 0x09 and b <= 0x0D) or b == 0x20;
    }

    inline fn matchShorthand(kind: Shorthand, b: u8) bool {
        return switch (kind) {
            .digit => b >= '0' and b <= '9',
            .not_digit => !(b >= '0' and b <= '9'),
            .word => isWordByte(b),
            .not_word => !isWordByte(b),
            .space => isSpaceByte(b),
            .not_space => !isSpaceByte(b),
        };
    }

    inline fn bitmapAny(bm: [4]u64) bool {
        return (bm[0] | bm[1] | bm[2] | bm[3]) != 0;
    }

    fn setAllBits(bm: *[4]u64) void {
        bm.* = .{ ~@as(u64, 0), ~@as(u64, 0), ~@as(u64, 0), ~@as(u64, 0) };
    }

    fn setHighBits(bm: *[4]u64) void {
        bm[2] = ~@as(u64, 0);
        bm[3] = ~@as(u64, 0);
    }

    fn orMask128(bm: *[4]u64, mask: u128) void {
        bm[0] |= @truncate(mask);
        bm[1] |= @truncate(mask >> 64);
    }

    fn collectStartBytes(re: *const RegexObject, start_pc: usize, bm: *[4]u64, allows_empty: *bool, visited: *u128, depth: u8) bool {
        if (depth > 24) return false;
        var pc = start_pc;
        var steps: usize = 0;
        while (pc < re.code.len and steps < 64) : (steps += 1) {
            if (pc >= 128) return false;
            const inst = re.code[pc];
            switch (inst) {
                .save_start, .save_end, .anchor_start => pc += 1,
                .jmp => |target| {
                    if (target >= 128) return false;
                    const vbit: u128 = @as(u128, 1) << @as(u7, @intCast(target));
                    if ((visited.* & vbit) != 0) return true;
                    visited.* |= vbit;
                    pc = target;
                },
                .anchor_end, .match => {
                    allows_empty.* = true;
                    return true;
                },
                .char => |ch| {
                    if (ch >= 128) return false;
                    const b: u8 = @intCast(ch);
                    setBit(bm, b);
                    if (re.flags.ignore_case) {
                        const is_alpha = (b >= 'a' and b <= 'z') or (b >= 'A' and b <= 'Z');
                        if (is_alpha) setBit(bm, b ^ 0x20);
                    }

                    return true;
                },
                .class => |cls_idx| {
                    if (cls_idx >= re.classes.len) return false;
                    const cls = re.classes[cls_idx];
                    orMask128(bm, cls.ascii_mask);
                    if (cls.negated) setHighBits(bm);
                    return true;
                },
                .shorthand => |sh| {
                    var cp: u8 = 0;
                    while (cp < 128) : (cp += 1) {
                        if (matchShorthand(sh, cp)) setBit(bm, cp);
                    }

                    if (sh == .not_digit or sh == .not_word or sh == .not_space) {
                        setHighBits(bm);
                    }

                    return true;
                },
                .split => |s| {
                    const vbit: u128 = @as(u128, 1) << @as(u7, @intCast(pc));
                    if ((visited.* & vbit) != 0) return true;
                    visited.* |= vbit;
                    if (!collectStartBytes(re, s.a, bm, allows_empty, visited, depth + 1)) {
                        return false;
                    }

                    return collectStartBytes(re, s.b, bm, allows_empty, visited, depth + 1);
                },
                .rep_init => pc += 1,
                .rep_step => |r| {
                    const vbit: u128 = @as(u128, 1) << @as(u7, @intCast(pc));
                    if ((visited.* & vbit) != 0) return true;
                    visited.* |= vbit;
                    var body_empty = false;
                    if (!collectStartBytes(re, r.body, bm, &body_empty, visited, depth + 1)) {
                        return false;
                    }

                    if (r.min == 0 or body_empty) {
                        return collectStartBytes(re, r.after, bm, allows_empty, visited, depth + 1);
                    }

                    return true;
                },
                .any, .word_boundary, .backref, .lookahead, .lookbehind => return false,
            }
        }

        return false;
    }

    fn isMetaChar(c: u8) bool {
        return switch (c) {
            '^', '$', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '.', '\\' => true,
            else => false,
        };
    }

    fn tryParseLitUnion(pat: []const u8, pf: *Prefilter) bool {
        if (pat.len < 4 or pat[0] != '^' or pat[pat.len - 1] != '$') return false;
        var inner = pat[1 .. pat.len - 1];
        if (inner.len >= 3 and std.mem.startsWith(u8, inner, "(?:") and inner[inner.len - 1] == ')') {
            inner = inner[3 .. inner.len - 1];
        } else {
            return false;
        }

        var count: u8 = 0;
        var has_empty = false;
        var start: usize = 0;
        var i: usize = 0;
        while (true) {
            if (i == inner.len or inner[i] == '|') {
                const seg = inner[start..i];
                if (seg.len == 0) {
                    has_empty = true;
                } else {
                    if (seg.len > max_lit_len or count >= max_lit_branches) return false;
                    @memcpy(pf.lits[count][0..seg.len], seg);
                    pf.lit_lens[count] = @intCast(seg.len);
                    count += 1;
                }

                if (i == inner.len) break;
                start = i + 1;
                i += 1;
                continue;
            }

            const c = inner[i];
            if (c >= 128 or isMetaChar(c)) return false;
            i += 1;
        }

        if (count == 0) return false;
        pf.kind = .lit_union;
        pf.lit_count = count;
        pf.lit_allows_empty = has_empty;
        return true;
    }

    fn parseSimpleAsciiClass(pat: []const u8, pos: *usize, out_bm: *[4]u64) bool {
        var i = pos.*;
        if (i >= pat.len or pat[i] != '[') return false;
        i += 1;
        if (i >= pat.len or pat[i] == '^') return false;
        var bm: [4]u64 = .{ 0, 0, 0, 0 };
        var count: usize = 0;
        while (i < pat.len and pat[i] != ']') {
            var lo: u8 = 0;
            if (pat[i] == '\\') {
                i += 1;
                if (i >= pat.len) return false;
                const esc = pat[i];
                if (esc == 'd') {
                    var d: u8 = '0';
                    while (d <= '9') : (d += 1) setBit(&bm, d);
                    count += 10;
                    i += 1;
                    continue;
                }

                if (esc == '-' or esc == ']' or esc == '\\') lo = esc else return false;

                i += 1;
            } else {
                if (pat[i] >= 128) return false;
                lo = pat[i];
                i += 1;
            }

            if (i + 1 < pat.len and pat[i] == '-' and pat[i + 1] != ']') {
                i += 1;
                var hi: u8 = 0;
                if (pat[i] == '\\') {
                    i += 1;
                    if (i >= pat.len) return false;
                    const esc = pat[i];
                    if (esc == '-' or esc == ']' or esc == '\\') hi = esc else return false;

                    i += 1;
                } else {
                    if (pat[i] >= 128) return false;
                    hi = pat[i];
                    i += 1;
                }

                if (hi < lo) return false;
                var ch: u16 = lo;
                while (ch <= hi) : (ch += 1) {
                    setBit(&bm, @intCast(ch));
                }

                count += 1;
            } else {
                setBit(&bm, lo);
                count += 1;
            }
        }

        if (i >= pat.len or pat[i] != ']' or count == 0) return false;
        out_bm.* = bm;
        pos.* = i + 1;
        return true;
    }

    fn tryParseClassPlus(pat: []const u8, pf: *Prefilter) bool {
        if (pat.len < 5 or pat[0] != '^' or pat[pat.len - 1] != '$') return false;
        var pos: usize = 1;
        var first_bm: [4]u64 = .{ 0, 0, 0, 0 };
        if (parseSimpleAsciiClass(pat, &pos, &first_bm)) {
            if (pos < pat.len and pat[pos] == '+' and pos + 1 == pat.len - 1) {
                pf.kind = .prefix_class_plus;
                pf.prefix_bitmap = .{ 0, 0, 0, 0 };
                pf.body_bitmap = first_bm;
                return true;
            }

            if (pos < pat.len and pat[pos] == '?') {
                pos += 1;
                var body_bm: [4]u64 = .{ 0, 0, 0, 0 };
                if (parseSimpleAsciiClass(pat, &pos, &body_bm)) {
                    if (pos < pat.len and pat[pos] == '+' and pos + 1 == pat.len - 1) {
                        pf.kind = .prefix_class_plus;
                        pf.prefix_bitmap = first_bm;
                        pf.body_bitmap = body_bm;
                        return true;
                    }
                }
            }

            return false;
        }

        pos = 1;
        var plen: u8 = 0;
        var pbytes: [4]u8 = .{ 0, 0, 0, 0 };
        while (pos < pat.len and pat[pos] != '[') {
            const c = pat[pos];
            if (c >= 128 or isMetaChar(c) or plen >= 4) return false;
            pbytes[plen] = c;
            plen += 1;
            pos += 1;
        }

        if (plen == 0) return false;
        var body_bm: [4]u64 = .{ 0, 0, 0, 0 };
        if (!parseSimpleAsciiClass(pat, &pos, &body_bm)) return false;
        if (pos >= pat.len or pat[pos] != '+' or pos + 1 != pat.len - 1) return false;
        pf.kind = .exact_prefix_class_plus;
        pf.prefix_len = plen;
        pf.prefix_bytes = pbytes;
        pf.body_bitmap = body_bm;
        return true;
    }

    fn buildAnyStart(re: *const RegexObject, pf: *Prefilter) void {
        if (re.code.len == 2 and re.code[0] == .class and re.code[1] == .match) {
            const cls = re.classes[re.code[0].class];
            var abm: [4]u64 = .{ 0, 0, 0, 0 };
            orMask128(&abm, cls.ascii_mask);
            if (cls.negated) setHighBits(&abm);
            pf.any_has_bitmap = true;
            pf.any_allows_empty = false;
            pf.any_start_bitmap = abm;
            return;
        }

        var abm: [4]u64 = .{ 0, 0, 0, 0 };
        var aempty = false;
        var avis: u128 = 0;
        if (collectStartBytes(re, 0, &abm, &aempty, &avis, 0)) {
            pf.any_has_bitmap = true;
            pf.any_allows_empty = aempty;
            pf.any_start_bitmap = abm;
        }
    }

    pub fn build(re: *const RegexObject) Prefilter {
        var pf: Prefilter = .{ .ignore_case = re.flags.ignore_case };
        if (re.flags.isUnicode() or re.flags.multiline or re.code.len == 0) return pf;
        buildAnyStart(re, &pf);
        var pc: usize = 0;
        while (pc < re.code.len and (re.code[pc] == .save_start or re.code[pc] == .save_end)) pc += 1;
        if (pc >= re.code.len or re.code[pc] != .anchor_start) return pf;
        var bm: [4]u64 = .{ 0, 0, 0, 0 };
        var allows_empty = false;
        var visited: u128 = 0;
        if (collectStartBytes(re, pc + 1, &bm, &allows_empty, &visited, 0)) {
            pf.has_prefilter = true;
            pf.allows_empty = allows_empty;
            pf.start_bitmap = bm;
        } else {
            setAllBits(&pf.start_bitmap);
            pf.has_prefilter = false;
        }

        if (!re.flags.ignore_case) {
            if (!tryParseLitUnion(re.source, &pf)) {
                _ = tryParseClassPlus(re.source, &pf);
            }
        }

        return pf;
    }

    pub fn prepare(re: *RegexObject) void {
        if (re.flags.isUnicode() or re.flags.multiline or re.source.len == 0) return;
        if (re.pf_uid == 0) re.pf_uid = allocUid();
        slots[re.pf_uid & (slots.len - 1)] = .{ .uid = re.pf_uid, .pf = build(re) };
    }

    inline fn getOrBuild(re: *const RegexObject) Prefilter {
        const uid = re.pf_uid;
        if (uid == 0) return .{};
        const sl = &slots[uid & (slots.len - 1)];
        if (sl.uid == uid) return sl.pf;
        const pf = build(re);
        sl.* = .{ .uid = uid, .pf = pf };
        return pf;
    }

    pub inline fn anyStartBitmap(re: *const RegexObject) ?[4]u64 {
        if (re.flags.isUnicode() or re.flags.multiline) return null;
        const pf = getOrBuild(re);
        if (!pf.any_has_bitmap or pf.any_allows_empty) return null;
        return pf.any_start_bitmap;
    }

    pub inline fn hasStartBit(bm: [4]u64, b: u8) bool {
        return hasBit(bm, b);
    }

    pub fn findFirstStartByte(re: *const RegexObject, bytes: []const u8, from: usize) ?usize {
        const bm = anyStartBitmap(re) orelse return from;
        var i = from;
        while (i < bytes.len) : (i += 1) {
            if (hasBit(bm, bytes[i])) return i;
        }
        return null;
    }

    pub inline fn rejectStart(re: *const RegexObject, bytes: []const u8) bool {
        if (re.flags.global or re.flags.sticky or re.flags.multiline or re.flags.isUnicode()) return false;
        const pf = getOrBuild(re);
        if (!pf.has_prefilter) return false;
        if (bytes.len == 0) return !pf.allows_empty;
        const b0 = bytes[0];
        return b0 < 128 and !hasBit(pf.start_bitmap, b0);
    }

    inline fn eqlBytesFast(a: []const u8, b: []const u8) bool {
        if (a.len != b.len) return false;
        if (a.len == 4) return std.mem.readInt(u32, a[0..4], .little) == std.mem.readInt(u32, b[0..4], .little);
        if (a.len == 8) return std.mem.readInt(u64, a[0..8], .little) == std.mem.readInt(u64, b[0..8], .little);
        return std.mem.eql(u8, a, b);
    }

    pub fn testFast(re: *const RegexObject, bytes: []const u8) ?bool {
        if (re.flags.global or re.flags.sticky or re.flags.multiline or re.flags.isUnicode()) return null;
        const pf = getOrBuild(re);
        if (pf.has_prefilter) {
            if (bytes.len == 0) return pf.allows_empty;
            const b0 = bytes[0];
            if (b0 < 128 and !hasBit(pf.start_bitmap, b0)) return false;
        }

        switch (pf.kind) {
            .none => return null,
            .lit_union => {
                if (bytes.len == 0) return pf.lit_allows_empty;
                if (bytes.len > max_lit_len) return false;
                for (0..pf.lit_count) |i| {
                    if (eqlBytesFast(bytes, pf.lits[i][0..pf.lit_lens[i]])) return true;
                }

                return false;
            },
            .prefix_class_plus => {
                if (bytes.len == 0) return false;
                var idx: usize = 0;
                if (bitmapAny(pf.prefix_bitmap) and hasBit(pf.prefix_bitmap, bytes[0])) {
                    idx = 1;
                    if (idx >= bytes.len) return false;
                }

                for (bytes[idx..]) |b| if (!hasBit(pf.body_bitmap, b)) return false;
                return true;
            },
            .exact_prefix_class_plus => {
                const plen: usize = pf.prefix_len;
                if (bytes.len <= plen or !std.mem.eql(u8, bytes[0..plen], pf.prefix_bytes[0..plen])) return false;
                for (bytes[plen..]) |b| if (!hasBit(pf.body_bitmap, b)) return false;
                return true;
            },
        }
    }
};
