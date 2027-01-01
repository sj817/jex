// Precomputed ASCII masks, fast-alt prefixes, and quick-check metadata for RegExp cache.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CharClass = _zls.CharClass;
const RegInst = _zls.RegInst;
const RegexAscii = _zls.RegexAscii;
const RegexObject = _zls.RegexObject;
const RegexSet = _zls.RegexSet;
const RegexVm = _zls.RegexVm;
// @jex-zls:end
pub const RegexCacheMeta = struct {
    const FastMeta = struct {
        qc_len: u8 = 0,
        qc_mask: u32 = 0,
        qc_val: u32 = 0,
        anchor_off: u8 = 0,
        anchor_byte: u8 = 0,
        anchor_ic: bool = false,
        has_back_walk: bool = false,
        lead_rep_cls: u128 = 0,
    };
    const MetaSlot = struct { re_ptr: usize = 0, meta: FastMeta = .{} };
    var meta_slots: [256]MetaSlot = [_]MetaSlot{.{}} ** 256;

    inline fn getMeta(re: *const RegexObject) FastMeta {
        const p = @intFromPtr(re);
        const sl = meta_slots[(p >> 4) & (meta_slots.len - 1)];
        return if (sl.re_ptr == p) sl.meta else .{};
    }

    fn reset() void {
        meta_slots = [_]MetaSlot{.{}} ** 256;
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
                        const hit_alt = alt != null and alt.? >= r.lo and alt.? <= r.hi;
                        if ((cp >= r.lo and cp <= r.hi) or hit_alt) {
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
        if (obj.flags.ignore_case or obj.flags.isUnicode() or
            obj.capture_count != 0 or obj.classes.len != 1)
        {
            return;
        }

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
            meta.* = .{
                .qc_len = 4,
                .qc_mask = std.mem.readInt(u32, &m, .little),
                .qc_val = std.mem.readInt(u32, &v, .little),
            };
        } else if (min_len >= 2 and @popCount(std.mem.readInt(u16, m[0..2], .little)) >= 6) {
            meta.* = .{
                .qc_len = 2,
                .qc_mask = std.mem.readInt(u16, m[0..2], .little),
                .qc_val = std.mem.readInt(u16, v[0..2], .little),
            };
        }
    }

    fn prepareAnchorSkip(obj: *const RegexObject, meta: *FastMeta) void {
        var pc: usize = 0;
        while (pc < obj.code.len and (obj.code[pc] == .save_start or obj.code[pc] == .save_end)) pc += 1;
        if (pc + 1 >= obj.code.len or obj.code[pc] != .rep_init or obj.code[pc + 1] != .rep_step) {
            return;
        }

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
                    const is_alpha = (ab >= 'a' and ab <= 'z') or (ab >= 'A' and ab <= 'Z');
                    meta.anchor_ic = obj.flags.ignore_case and is_alpha;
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
        if (obj.flags.isUnicode() or obj.flags.multiline or obj.fast_alt_mask != 0 or obj.code.len == 0) {
            return;
        }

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
};
