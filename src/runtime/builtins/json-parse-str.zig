// JSON.parse string escape decoding and array parsing helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const JsonParse = _zls.JsonParse;
const String = _zls.String;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const JsonParseStr = struct {
    pub fn parseStrEsc(self: anytype, start: usize, first_bs: usize) JsonParse.ParseErr!V {
        var sbuf: [256]u8, var sn: usize, var spill, var is_ascii = .{ undefined, 0, false, true };

        const put = struct {
            inline fn slice(sb: *[256]u8, n: *usize, sp: *bool, bytes: []const u8) void {
                if (!sp.* and n.* + bytes.len <= sb.len) {
                    @memcpy(sb[n.*..][0..bytes.len], bytes);
                    n.* += bytes.len;
                    return;
                }
                if (!sp.*) {
                    JsonParse.esc_scratch.clearRetainingCapacity();
                    JsonParse.esc_scratch.appendSlice(allocator, sb[0..n.*]) catch @panic("out of memory");
                    sp.* = true;
                }
                JsonParse.esc_scratch.appendSlice(allocator, bytes) catch @panic("out of memory");
            }

            inline fn byte(sb: *[256]u8, n: *usize, sp: *bool, b: u8) void {
                if (!sp.* and n.* < sb.len) {
                    sb[n.*] = b;
                    n.* += 1;
                } else slice(sb, n, sp, &.{b});
            }
        };

        const pfx = self.src[start..first_bs];
        for (pfx) |ch| if (ch >= 0x80) {
            is_ascii = false;
            break;
        };
        put.slice(&sbuf, &sn, &spill, pfx);

        var i = first_bs;
        while (i < self.src.len) {
            const b = self.src[i];

            if (b == '"') {
                self.pos = i + 1;
                const r = if (spill) JsonParse.esc_scratch.items else sbuf[0..sn];
                if (is_ascii) {
                    return String.copyAscii(r);
                } else {
                    return String.copy(r);
                }
            }
            if (b < 0x20) return error.SyntaxError;
            if (b != '\\') {
                if (b >= 0x80) is_ascii = false;
                put.byte(&sbuf, &sn, &spill, b);
                i += 1;
                continue;
            }
            i += 1;
            if (i >= self.src.len) return error.SyntaxError;
            const esc = self.src[i];
            i += 1;

            switch (esc) {
                '"', '\\', '/' => put.byte(&sbuf, &sn, &spill, esc),
                'b' => put.byte(&sbuf, &sn, &spill, 0x08),
                'f' => put.byte(&sbuf, &sn, &spill, 0x0C),
                'n' => put.byte(&sbuf, &sn, &spill, '\n'),
                'r' => put.byte(&sbuf, &sn, &spill, '\r'),
                't' => put.byte(&sbuf, &sn, &spill, '\t'),
                'u' => {
                    if (i + 4 > self.src.len) return error.SyntaxError;
                    var cp: u21 = try JsonParse.hex4(self.src[i..][0..4]);
                    i += 4;
                    if (cp >= 0xDC00 and cp <= 0xDFFF) return error.SyntaxError;
                    if (cp >= 0xD800 and cp <= 0xDBFF) {
                        if (i + 6 > self.src.len or self.src[i] != '\\' or self.src[i + 1] != 'u') {
                            return error.SyntaxError;
                        }
                        const lo = try JsonParse.hex4(self.src[i + 2 ..][0..4]);
                        if (lo < 0xDC00 or lo > 0xDFFF) return error.SyntaxError;
                        cp = 0x10000 + ((@as(u21, cp - 0xD800) << 10) | @as(u21, lo - 0xDC00));
                        i += 6;
                    }
                    if (cp >= 0x80) is_ascii = false;
                    var ubuf: [4]u8 = undefined;
                    put.slice(
                        &sbuf,
                        &sn,
                        &spill,
                        ubuf[0..(std.unicode.utf8Encode(cp, &ubuf) catch return error.SyntaxError)],
                    );
                },
                else => return error.SyntaxError,
            }
        }
        return error.SyntaxError;
    }

    pub fn parseArray(self: anytype, depth: usize) JsonParse.ParseErr!V {
        if (depth >= JsonParse.max_depth) return error.DepthExceeded;
        self.pos += 1;

        var arr_buf: [16]V = undefined;

        var arr_len: usize = 0;

        var arr_col: ?*Collection = null;

        errdefer {
            if (arr_col) |c| {
                V.drop(V.makeCol(c));
            } else {
                for (arr_buf[0..arr_len]) |v| v.drop();
            }
        }
        self.skipWs();
        if (self.pos < self.src.len and self.src[self.pos] == ']') {
            self.pos += 1;
            Collection.next_id += 1;
            return V.makeCol(Collection.create(.array, 0, Collection.next_id));
        }

        var hint: u32 = 0;
        var num_mode = self.pos < self.src.len and
            ((self.src[self.pos] >= '0' and self.src[self.pos] <= '9') or self.src[self.pos] == '-');

        while (true) {
            const ch =
                if (self.pos < self.src.len)
                    self.src[self.pos]
                else
                    0;
            const is_num_ch = num_mode and ((ch >= '0' and ch <= '9') or ch == '-');
            const item = if (is_num_ch)
                try self.readNum()
            else blk: {
                num_mode = false;
                const is_obj = ch == '{';
                const v =
                    if (is_obj)
                        try self.parseObject(depth + 1, hint)
                    else
                        try self.parseVal(depth + 1);
                if (is_obj) hint = v.asCol().shape_id;
                break :blk v;
            };
            if (arr_col) |c| {
                c.pushItem(item);
            } else if (arr_len < arr_buf.len) {
                arr_buf[arr_len] = item;
                arr_len += 1;
            } else {
                Collection.next_id += 1;
                const rem = self.src.len - self.pos;
                const est: usize =
                    if (rem > 1024)
                        @min(16384, rem / 48 + 16)
                    else
                        64;
                const c = Collection.createWithCap(
                    .array,
                    arr_len,
                    @max(est, arr_len + 16),
                    Collection.next_id,
                );
                @memcpy(c.items, arr_buf[0..arr_len]);
                arr_col = c;
                c.pushItem(item);
            }

            const sep = try self.nextSep();
            if (sep == ']') break;
            if (sep != ',') return error.SyntaxError;
            self.skipWs();
        }

        if (arr_col) |c| return V.makeCol(c);
        Collection.next_id += 1;
        const c = Collection.create(.array, arr_len, Collection.next_id);
        if (arr_len > 0) @memcpy(c.items, arr_buf[0..arr_len]);
        return V.makeCol(c);
    }
};
