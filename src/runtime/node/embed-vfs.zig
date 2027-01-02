// Read-only .rodata virtual filesystem for --embed assets.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
// @jex-zls:end

pub const EmbedVfs = struct {
    pub const EmbedEntry = struct {
        path: []const u8,
        bytes: []const u8,
    };

    // Replaced at codegen/build time when --embed is passed; zero bytes by default.
    pub var entries: []const EmbedEntry = &.{};

    pub const max_norm_bytes: usize = 1024;

    pub fn isEmbedCandidate(path: []const u8) bool {
        return std.mem.startsWith(u8, path, "/$embed") or
            std.mem.startsWith(u8, path, "$embed/") or
            std.mem.startsWith(u8, path, "./$embed/");
    }

    pub fn normalizePath(raw: []const u8, buf: []u8) ?[]const u8 {
        if (raw.len == 0 or raw.len >= buf.len) return null;
        var out_len: usize = 0;
        if (out_len >= buf.len) return null;
        buf[out_len] = '/';
        out_len += 1;

        var i: usize = 0;
        while (i < raw.len) {
            while (i < raw.len and (raw[i] == '/' or raw[i] == '\\')) : (i += 1) {}
            if (i >= raw.len) break;
            const start = i;
            while (i < raw.len and raw[i] != '/' and raw[i] != '\\') : (i += 1) {}
            const part = raw[start..i];
            if (std.mem.eql(u8, part, ".")) continue;
            if (std.mem.eql(u8, part, "..")) return null;
            if (out_len > 1) {
                if (out_len >= buf.len) return null;
                buf[out_len] = '/';
                out_len += 1;
            }
            if (out_len + part.len > buf.len) return null;
            @memcpy(buf[out_len .. out_len + part.len], part);
            out_len += part.len;
        }
        return buf[0..out_len];
    }

    pub fn lookupFile(raw_path: []const u8) ?[]const u8 {
        if (entries.len == 0) return null;
        var norm_buf: [max_norm_bytes]u8 = undefined;
        const norm = normalizePath(raw_path, &norm_buf) orelse return null;

        var lo: usize = 0;
        var hi: usize = entries.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const order = std.mem.order(u8, entries[mid].path, norm);
            if (order == .eq) return entries[mid].bytes;
            if (order == .lt) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }

        for (entries) |item| {
            if (std.mem.eql(u8, item.path, norm)) return item.bytes;
        }
        return null;
    }

    pub fn exists(raw_path: []const u8) bool {
        if (entries.len == 0) return false;
        if (lookupFile(raw_path) != null) return true;
        return isDirectory(raw_path);
    }

    pub fn isDirectory(raw_path: []const u8) bool {
        if (entries.len == 0) return false;
        var norm_buf: [max_norm_bytes]u8 = undefined;
        const norm = normalizePath(raw_path, &norm_buf) orelse return false;
        for (entries) |item| {
            if (std.mem.eql(u8, norm, "/")) return true;
            if (item.path.len > norm.len and
                std.mem.startsWith(u8, item.path, norm) and
                item.path[norm.len] == '/')
            {
                return true;
            }
        }
        return false;
    }

    pub fn listDir(raw_dir: []const u8, alloc: std.mem.Allocator) ?[][]const u8 {
        if (entries.len == 0) return null;
        var norm_buf: [max_norm_bytes]u8 = undefined;
        const norm = normalizePath(raw_dir, &norm_buf) orelse return null;

        var list: std.ArrayList([]const u8) = .empty;
        defer list.deinit(alloc);
        for (entries) |item| {
            var rest: []const u8 = "";
            if (std.mem.eql(u8, norm, "/")) {
                if (item.path.len <= 1) continue;
                rest = item.path[1..];
            } else if (item.path.len > norm.len and
                std.mem.startsWith(u8, item.path, norm) and
                item.path[norm.len] == '/')
            {
                rest = item.path[norm.len + 1 ..];
            } else {
                continue;
            }
            const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
            const name = rest[0..slash];
            if (name.len == 0) continue;
            var dup = false;
            for (list.items) |prev| {
                if (std.mem.eql(u8, prev, name)) {
                    dup = true;
                    break;
                }
            }
            if (!dup) {
                list.append(alloc, name) catch @panic("out of memory");
            }
        }
        if (list.items.len == 0) return null;
        return list.toOwnedSlice(alloc) catch @panic("out of memory");
    }
};
