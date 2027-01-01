// SearchParams data model, percent encoding, and form serialization.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlObject = _zls.UrlObject;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const SearchParams = struct {
    const Pair = struct { key: []u8, value: []u8 };
    const hex_upper = "0123456789ABCDEF";

    const EncodeSet = enum { c0, fragment, query, special_query, path, userinfo, file_path };

    entries: std.ArrayList(Pair) = .empty,
    owner_url: ?*UrlObject = null,

    fn create() *SearchParams {
        const sp = allocator.create(SearchParams) catch @panic("out of memory");
        sp.* = .{};
        return sp;
    }

    fn deinit(self: *SearchParams) void {
        self.clearPairs();
        self.entries.deinit(allocator);
        allocator.destroy(self);
    }

    fn clone(self: *const SearchParams) *SearchParams {
        const copy = create();
        for (self.entries.items) |pair| copy.appendCopy(pair.key, pair.value);
        return copy;
    }

    fn clearPairs(self: *SearchParams) void {
        for (self.entries.items) |pair| {
            allocator.free(pair.key);
            allocator.free(pair.value);
        }

        self.entries.clearRetainingCapacity();
    }

    fn appendCopy(self: *SearchParams, key: []const u8, value: []const u8) void {
        const k = allocator.dupe(u8, key) catch @panic("out of memory");
        const v = allocator.dupe(u8, value) catch @panic("out of memory");
        self.entries.append(allocator, .{ .key = k, .value = v }) catch @panic("out of memory");
    }

    fn needsEncode(b: u8, mode: EncodeSet) bool {
        if (b <= 0x1F or b > 0x7E) return true;
        return switch (mode) {
            .c0 => false,
            .fragment => b == ' ' or b == '"' or b == '<' or b == '>' or b == '`',
            .query => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>',
            .special_query => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or b == '\'',
            .path => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or b == '?' or b == '`' or
                b == '{' or b == '}',
            .file_path => b == '%' or b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or
                b == '?' or b == '`' or b == '{' or b == '}' or b == '[' or b == ']' or b == '^' or b == '|',
            .userinfo => b == ' ' or b == '"' or b == '#' or b == '<' or b == '>' or b == '?' or
                b == '`' or b == '{' or b == '}' or b == '/' or b == ':' or b == ';' or b == '=' or
                b == '@' or b == '[' or b == '\\' or b == ']' or b == '^' or b == '|',
        };
    }

    fn percentEncode(raw: []const u8, mode: EncodeSet) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (raw) |b| {
            if (needsEncode(b, mode)) {
                out.appendSlice(
                    allocator,
                    &.{ '%', hex_upper[b >> 4], hex_upper[b & 0x0F] },
                ) catch @panic("out of memory");
            } else out.append(allocator, b) catch @panic("out of memory");
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn decodePercent(raw: []const u8, plus_as_space: bool) []u8 {
        var bytes: std.ArrayList(u8) = .empty;
        defer bytes.deinit(allocator);
        var i: usize = 0;
        while (i < raw.len) {
            if (plus_as_space and raw[i] == '+') {
                bytes.append(allocator, ' ') catch @panic("out of memory");
                i += 1;
            } else if (raw[i] == '%' and i + 2 < raw.len) {
                if (BufferBuiltin.hexNibble(raw[i + 1])) |hi| {
                    if (BufferBuiltin.hexNibble(raw[i + 2])) |lo| {
                        bytes.append(allocator, (hi << 4) | lo) catch @panic("out of memory");
                        i += 3;
                        continue;
                    }
                }

                bytes.append(allocator, '%') catch @panic("out of memory");
                i += 1;
            } else {
                bytes.append(allocator, raw[i]) catch @panic("out of memory");
                i += 1;
            }
        }

        return TextCodecBuiltin.decodeUtf8(bytes.items, false).?;
    }

    fn parseQueryInto(self: *SearchParams, raw: []const u8) void {
        const s = if (raw.len > 0 and raw[0] == '?') raw[1..] else raw;
        if (s.len == 0) return;
        var pos: usize = 0;
        while (pos <= s.len) {
            const end = if (std.mem.indexOfScalar(u8, s[pos..], '&')) |rel|
                pos + rel
            else
                s.len;
            const seg = s[pos..end];
            if (seg.len > 0) {
                const eq_pos = std.mem.indexOfScalar(u8, seg, '=');
                const raw_k = if (eq_pos) |idx| seg[0..idx] else seg;
                const raw_v = if (eq_pos) |idx| seg[idx + 1 ..] else "";
                self.entries.append(allocator, .{
                    .key = decodePercent(raw_k, true),
                    .value = decodePercent(raw_v, true),
                }) catch @panic("out of memory");
            }

            if (end == s.len) break;
            pos = end + 1;
        }
    }

    fn isFormSafe(b: u8) bool {
        return (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or
            b == '*' or b == '-' or b == '.' or b == '_';
    }

    fn appendFormEncoded(out: *std.ArrayList(u8), bytes: []const u8) void {
        for (bytes) |b| {
            if (b == ' ') {
                out.append(allocator, '+') catch @panic("out of memory");
            } else if (isFormSafe(b)) {
                out.append(allocator, b) catch @panic("out of memory");
            } else {
                out.appendSlice(
                    allocator,
                    &.{ '%', hex_upper[b >> 4], hex_upper[b & 0x0F] },
                ) catch @panic("out of memory");
            }
        }
    }

    fn serialize(self: *const SearchParams) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (self.entries.items, 0..) |pair, idx| {
            if (idx > 0) out.append(allocator, '&') catch @panic("out of memory");
            appendFormEncoded(&out, pair.key);
            out.append(allocator, '=') catch @panic("out of memory");
            appendFormEncoded(&out, pair.value);
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn syncOwner(self: *SearchParams) void {
        if (self.owner_url) |u| u.syncFromParams(self);
    }
};

// @jex-rt:end
