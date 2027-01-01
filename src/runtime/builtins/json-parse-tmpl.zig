// JSON.parse template cache and numeric/hex parsing helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
// @jex-zls:end

pub const JsonParseTmpl = struct {
    pub const max_keys: usize = 32;
    pub const max_buf: usize = 768;
    pub const num_slots: usize = 16;
    pub const pow10_f64 =
        [_]f64{ 1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };

    pub const JsonObjTemplate = struct {
        valid: bool = false,
        shape_id: u32 = 0,
        key_count: u8 = 0,
        offs: [max_keys]u16 = .{0} ** max_keys,
        lens: [max_keys]u16 = .{0} ** max_keys,
        pred_shapes: [max_keys]u32 = .{0} ** max_keys,
        buf: [max_buf]u8 = undefined,

        pub inline fn prefix(self: *const JsonObjTemplate, k: usize) []const u8 {
            return self.buf[self.offs[k]..][0..self.lens[k]];
        }

        pub inline fn keySlice(self: *const JsonObjTemplate, k: usize) []const u8 {
            return self.buf[self.offs[k] + 1 ..][0 .. self.lens[k] - 3];
        }
    };

    pub var slots: [num_slots]JsonObjTemplate = [_]JsonObjTemplate{.{}} ** num_slots;
    pub var pins: [num_slots]u8 = .{0} ** num_slots;
    var ring_idx: usize = 0;
    var last_hit: usize = 0;

    pub inline fn findMatchIdx(src_at_key: []const u8) ?usize {
        if (slots[last_hit].valid and
            slots[last_hit].key_count > 0 and
            std.mem.startsWith(u8, src_at_key, slots[last_hit].prefix(0)))
        {
            return last_hit;
        }
        inline for (0..num_slots) |i| {
            if (slots[i].valid and
                slots[i].key_count > 0 and
                std.mem.startsWith(u8, src_at_key, slots[i].prefix(0)))
            {
                last_hit = i;
                return i;
            }
        }
        return null;
    }

    pub inline fn findMatch(src_at_key: []const u8) ?JsonObjTemplate {
        const first = last_hit;
        const s0 = &slots[first];
        if (s0.valid and s0.key_count > 0 and std.mem.startsWith(u8, src_at_key, s0.prefix(0))) {
            return s0.*;
        }

        inline for (0..num_slots) |i| {
            if (i != first) {
                const s = &slots[i];
                if (s.valid and s.key_count > 0 and std.mem.startsWith(u8, src_at_key, s.prefix(0))) {
                    last_hit = i;
                    return s.*;
                }
            }
        }

        return null;
    }

    pub fn record(shape_id: u32, keys_raw: []const []const u8, pred_shapes: []const u32) void {
        if (shape_id == 0 or keys_raw.len == 0 or keys_raw.len > max_keys) return;
        for (&slots, 0..) |*s, idx| {
            if (s.valid and s.shape_id == shape_id and s.key_count == keys_raw.len) {
                last_hit = idx;
                return;
            }
        }

        var slot = ring_idx;
        while (pins[slot] > 0) : (slot = (slot + 1) & (num_slots - 1)) {
            if (((slot + 1) & (num_slots - 1)) == ring_idx) return;
        }

        var next: JsonObjTemplate = .{
            .valid = true,
            .shape_id = shape_id,
            .key_count = @intCast(keys_raw.len),
        };
        var pos: usize = 0;

        for (keys_raw, 0..) |kb, k| {
            if (kb.len == 0 or std.mem.eql(u8, kb, "__proto__") or kb[0] == 0) return;
            if (pos + kb.len + 3 > max_buf) return;
            for (kb) |b| {
                if (b < 0x20 or b > 0x7e or b == '"' or b == '\\') return;
            }

            next.offs[k] = @intCast(pos);
            next.lens[k] = @intCast(kb.len + 3);
            next.pred_shapes[k] = pred_shapes[k];
            next.buf[pos] = '"';
            @memcpy(next.buf[pos + 1 ..][0..kb.len], kb);
            next.buf[pos + 1 + kb.len] = '"';
            next.buf[pos + 2 + kb.len] = ':';
            pos += kb.len + 3;
        }

        slots[slot] = next;
        last_hit = slot;
        ring_idx = (slot + 1) & (num_slots - 1);
    }

    pub fn parseNumF64(s: []const u8) f64 {
        if (s.len == 0 or s.len > 20) return std.fmt.parseFloat(f64, s) catch unreachable;
        var idx: usize = 0;
        const neg = s[0] == '-';
        if (neg) idx = 1;
        if (idx >= s.len or s[idx] < '0' or s[idx] > '9') return std.fmt.parseFloat(f64, s) catch unreachable;
        const rem = s.len - idx;
        if (rem <= 15 and (s[idx] != '0' or rem == 1)) int_blk: {
            var iacc: u64 = 0;
            for (s[idx..]) |b| {
                if (b < '0' or b > '9') break :int_blk;
                iacc = iacc * 10 + (b - '0');
            }
            const iv: f64 = @floatFromInt(iacc);
            return if (neg) -iv else iv;
        }
        var acc: u64 = 0;
        var digits: usize = 0;
        var dot: ?usize = null;

        while (idx < s.len) : (idx += 1) {
            const b = s[idx];
            if (b >= '0' and b <= '9') {
                digits += 1;
                if (digits > 15) return std.fmt.parseFloat(f64, s) catch unreachable;
                acc = acc * 10 + (b - '0');
            } else if (b == '.' and dot == null) {
                dot = digits;
            } else return std.fmt.parseFloat(f64, s) catch unreachable;
        }

        var f: f64 = @floatFromInt(acc);
        if (dot) |d| f /= pow10_f64[digits - d];
        return if (neg) -f else f;
    }

    pub fn hashShort(s: []const u8) u32 {
        var h: u32 = 0x811c9dc5;
        for (s) |b| h = (h ^ b) *% 0x01000193;
        return if (h == 0) 1 else h;
    }

    pub fn hex4(s: []const u8) error{SyntaxError}!u16 {
        var v: u16 = 0;
        for (s[0..4]) |c| {
            const d: u16 =
                if (c >= '0' and c <= '9')
                    c - '0'
                else if (c >= 'a' and c <= 'f')
                    c - 'a' + 10
                else if (c >= 'A' and c <= 'F')
                    c - 'A' + 10
                else
                    return error.SyntaxError;
            v = (v << 4) | d;
        }

        return v;
    }

    pub fn scanNumEnd(s: []const u8, start: usize) error{SyntaxError}!usize {
        var i = start;
        if (i < s.len and s[i] == '-') i += 1;
        if (i >= s.len) return error.SyntaxError;
        if (s[i] == '0') {
            i += 1;
        } else if (s[i] >= '1' and s[i] <= '9') {
            i += 1;
            while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
        } else return error.SyntaxError;

        if (i < s.len and s[i] == '.') {
            i += 1;
            const f0 = i;
            while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
            if (i == f0) return error.SyntaxError;
        }

        if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
            i += 1;
            if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
            const e0 = i;
            while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
            if (i == e0) return error.SyntaxError;
        }

        return i;
    }
};
