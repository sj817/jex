// Windows PE Import Directory scanner and host-exe import rewriter for N-API addons.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const NodeNapi = _zls.NodeNapi;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeNapiPe = struct {
    const builtin = @import("builtin");
    const max_addon_bytes: usize = 128 * 1024 * 1024;
    const SectionInfo = struct {
        hdr_off: usize,
        vaddr: u32,
        vsize: u32,
        raw_ptr: u32,
        raw_size: u32,
    };

    const PeInfo = struct {
        pe_off: usize,
        opt_off: usize,
        num_sections: u16,
        sec_table_off: usize,
        sec_align: u32,
        file_align: u32,
        size_of_image_off: usize,
        import_rva: u32,
        import_size: u32,
    };

    fn readU16(bytes: []const u8, off: usize) ?u16 {
        if (off + 2 > bytes.len) return null;
        return std.mem.readInt(u16, bytes[off..][0..2], .little);
    }

    fn readU32(bytes: []const u8, off: usize) ?u32 {
        if (off + 4 > bytes.len) return null;
        return std.mem.readInt(u32, bytes[off..][0..4], .little);
    }

    fn writeU32(bytes: []u8, off: usize, val: u32) void {
        std.mem.writeInt(u32, bytes[off..][0..4], val, .little);
    }

    fn alignUp(val: u32, alignment: u32) u32 {
        if (alignment <= 1) return val;
        const mask = alignment - 1;
        return (val + mask) & ~mask;
    }

    fn parsePe(bytes: []const u8) ?PeInfo {
        if (bytes.len < 0x40) return null;
        if (bytes[0] != 'M' or bytes[1] != 'Z') return null;
        const pe_off = @as(usize, readU32(bytes, 0x3C) orelse return null);
        if (pe_off + 24 > bytes.len) return null;
        if (!std.mem.eql(u8, bytes[pe_off..][0..4], "PE\x00\x00")) return null;
        const num_sec = readU16(bytes, pe_off + 6) orelse return null;
        const opt_size = readU16(bytes, pe_off + 20) orelse return null;
        const opt_off = pe_off + 24;
        if (opt_off + opt_size > bytes.len) return null;
        const magic = readU16(bytes, opt_off) orelse return null;
        const dir_off: usize = switch (magic) {
            0x20B => opt_off + 112,
            0x10B => opt_off + 96,
            else => return null,
        };
        const rva_count = readU32(bytes, dir_off - 4) orelse return null;
        if (rva_count < 2) return null;
        const import_rva = readU32(bytes, dir_off + 8) orelse return null;
        const import_size = readU32(bytes, dir_off + 12) orelse return null;
        const sec_align = readU32(bytes, opt_off + 32) orelse return null;
        const file_align = readU32(bytes, opt_off + 36) orelse return null;
        return .{
            .pe_off = pe_off,
            .opt_off = opt_off,
            .num_sections = num_sec,
            .sec_table_off = opt_off + opt_size,
            .sec_align = sec_align,
            .file_align = file_align,
            .size_of_image_off = opt_off + 56,
            .import_rva = import_rva,
            .import_size = import_size,
        };
    }

    fn getSection(bytes: []const u8, info: PeInfo, idx: u16) ?SectionInfo {
        const off = info.sec_table_off + @as(usize, idx) * 40;
        if (off + 40 > bytes.len) return null;
        return .{
            .hdr_off = off,
            .vsize = readU32(bytes, off + 8) orelse return null,
            .vaddr = readU32(bytes, off + 12) orelse return null,
            .raw_size = readU32(bytes, off + 16) orelse return null,
            .raw_ptr = readU32(bytes, off + 20) orelse return null,
        };
    }

    fn rvaToOffset(bytes: []const u8, info: PeInfo, rva: u32) ?usize {
        var i: u16 = 0;
        while (i < info.num_sections) : (i += 1) {
            const sec = getSection(bytes, info, i) orelse return null;
            const span = @max(sec.vsize, sec.raw_size);
            if (rva >= sec.vaddr and rva < sec.vaddr + span) {
                const delta = rva - sec.vaddr;
                if (delta >= sec.raw_size) return null;
                const file_off = @as(usize, sec.raw_ptr) + @as(usize, delta);
                if (file_off >= bytes.len) return null;
                return file_off;
            }
        }
        return null;
    }

    fn cstrSlice(bytes: []const u8, off: usize) ?[]const u8 {
        if (off >= bytes.len) return null;
        var end = off;
        while (end < bytes.len and bytes[end] != 0) : (end += 1) {}
        if (end >= bytes.len) return null;
        return bytes[off..end];
    }

    fn isNodeDllName(name: []const u8) bool {
        if (name.len == 8 and
            std.ascii.startsWithIgnoreCase(name, "node.") and
            std.ascii.endsWithIgnoreCase(name, ".exe"))
        {
            return true;
        }

        if (name.len == 11 and
            std.ascii.startsWithIgnoreCase(name, "libnode.") and
            std.ascii.endsWithIgnoreCase(name, ".dll"))
        {
            return true;
        }

        return false;
    }

    fn hasNodeImport(bytes: []const u8, info: PeInfo) bool {
        if (info.import_rva == 0 or info.import_size < 20) return false;
        const base = rvaToOffset(bytes, info, info.import_rva) orelse return false;
        var pos = base;
        while (pos + 20 <= bytes.len) : (pos += 20) {
            const name_rva = readU32(bytes, pos + 12) orelse break;
            if (name_rva == 0) break;
            const name_off = rvaToOffset(bytes, info, name_rva) orelse continue;
            const name = cstrSlice(bytes, name_off) orelse continue;
            if (isNodeDllName(name)) return true;
        }
        return false;
    }

    fn findSlackRva(bytes: []u8, info: PeInfo, needed: usize) ?struct { rva: u32, off: usize } {
        var i: u16 = 0;
        while (i < info.num_sections) : (i += 1) {
            const sec = getSection(bytes, info, i) orelse continue;
            if (sec.raw_size <= sec.vsize) continue;
            const slack = @as(usize, sec.raw_size - sec.vsize);
            if (slack < needed) continue;
            const start_off = @as(usize, sec.raw_ptr) + @as(usize, sec.vsize);
            if (start_off + needed > bytes.len) continue;
            var all_zero = true;
            for (bytes[start_off .. start_off + needed]) |b| {
                if (b != 0) {
                    all_zero = false;
                    break;
                }
            }
            if (!all_zero) continue;
            const new_vsize = sec.vsize + @as(u32, @intCast(needed));
            writeU32(bytes, sec.hdr_off + 8, new_vsize);
            return .{ .rva = sec.vaddr + sec.vsize, .off = start_off };
        }
        return null;
    }

    fn rewriteImports(raw: []const u8, info: PeInfo, host_name: []const u8) ?[]u8 {
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(allocator);
        buf.appendSlice(allocator, raw) catch return null;
        const needed = host_name.len + 1;
        const base = rvaToOffset(buf.items, info, info.import_rva) orelse return null;
        var pos = base;
        var patched = false;
        while (pos + 20 <= buf.items.len) : (pos += 20) {
            const name_rva = readU32(buf.items, pos + 12) orelse break;
            if (name_rva == 0) break;
            const name_off = rvaToOffset(buf.items, info, name_rva) orelse continue;
            const orig_len = (cstrSlice(buf.items, name_off) orelse continue).len;
            if (!isNodeDllName(buf.items[name_off .. name_off + orig_len])) continue;
            if (host_name.len <= orig_len) {
                @memcpy(buf.items[name_off .. name_off + host_name.len], host_name);
                @memset(buf.items[name_off + host_name.len .. name_off + orig_len + 1], 0);
                patched = true;
                continue;
            }
            if (findSlackRva(buf.items, info, needed)) |slot| {
                @memcpy(buf.items[slot.off .. slot.off + host_name.len], host_name);
                buf.items[slot.off + host_name.len] = 0;
                writeU32(buf.items, pos + 12, slot.rva);
                patched = true;
                continue;
            }
            if (info.num_sections == 0) return null;
            const last = getSection(buf.items, info, info.num_sections - 1) orelse return null;
            const write_rva = last.vaddr + last.raw_size;
            const write_off = @as(usize, last.raw_ptr) + @as(usize, last.raw_size);
            if (write_off > buf.items.len) return null;
            const grow = @as(u32, @intCast(needed));
            const new_raw_size = alignUp(last.raw_size + grow, info.file_align);
            const target_len = @as(usize, last.raw_ptr) + @as(usize, new_raw_size);
            if (buf.items.len < target_len) {
                buf.appendNTimes(allocator, 0, target_len - buf.items.len) catch return null;
            }
            @memcpy(buf.items[write_off .. write_off + host_name.len], host_name);
            buf.items[write_off + host_name.len] = 0;
            writeU32(buf.items, last.hdr_off + 16, new_raw_size);
            const new_vsize = @max(last.vsize, last.raw_size + grow);
            writeU32(buf.items, last.hdr_off + 8, new_vsize);
            writeU32(buf.items, info.size_of_image_off, alignUp(last.vaddr + new_vsize, info.sec_align));
            writeU32(buf.items, pos + 12, write_rva);
            patched = true;
        }
        if (!patched) {
            buf.deinit(allocator);
            return null;
        }
        return buf.toOwnedSlice(allocator) catch null;
    }

    fn getHostBasename() ?[]u8 {
        if (comptime builtin.os.tag != .windows) return null;
        var wbuf: [32768]u16 = undefined;
        const n = NodeNapi.WinDl.GetModuleFileNameW(null, &wbuf, wbuf.len);
        if (n == 0 or n >= wbuf.len) return null;
        const full = std.unicode.wtf16LeToWtf8Alloc(allocator, wbuf[0..n]) catch return null;
        defer allocator.free(full);
        var start: usize = full.len;
        while (start > 0 and full[start - 1] != '\\' and full[start - 1] != '/') {
            start -= 1;
        }
        return allocator.dupe(u8, full[start..]) catch null;
    }

    fn hashCacheKey(raw: []const u8, host_name: []const u8) [16]u8 {
        var hasher = std.crypto.hash.sha2.Sha256.init(.{});
        hasher.update(host_name);
        hasher.update("\x00");
        hasher.update(raw);
        var digest: [32]u8 = undefined;
        hasher.final(&digest);
        const hex_chars = "0123456789abcdef";
        var out: [16]u8 = undefined;
        for (0..8) |i| {
            out[i * 2] = hex_chars[digest[i] >> 4];
            out[i * 2 + 1] = hex_chars[digest[i] & 0x0f];
        }
        return out;
    }

    fn makeCachePath(orig_path: []const u8, key: [16]u8) ?[]u8 {
        if (comptime builtin.os.tag == .windows) {
            var env_buf: [2048]u16 = undefined;
            const env_name = std.unicode.utf8ToUtf16LeStringLiteral("LOCALAPPDATA");
            const len = NodeNapi.WinDl.GetEnvironmentVariableW(env_name, &env_buf, env_buf.len);
            if (len > 0 and len < env_buf.len) {
                if (std.unicode.wtf16LeToWtf8Alloc(allocator, env_buf[0..len])) |base| {
                    defer allocator.free(base);
                    const dir = std.fmt.allocPrint(allocator, "{s}\\jex\\napi-cache", .{base}) catch null;
                    if (dir) |d| {
                        defer allocator.free(d);
                        std.Io.Dir.cwd().createDirPath(global_io, d) catch {};
                        return std.fmt.allocPrint(allocator, "{s}\\{s}.node", .{ d, key }) catch null;
                    }
                } else |_| {}
            }
        }
        var slash: usize = orig_path.len;
        while (slash > 0 and orig_path[slash - 1] != '\\' and orig_path[slash - 1] != '/') {
            slash -= 1;
        }
        const dir = if (slash == 0) "." else orig_path[0..slash];
        return std.fmt.allocPrint(allocator, "{s}.jex-napi-{s}.node", .{ dir, key }) catch null;
    }

    fn prepareWindowsPath(filename: []const u8) ?[]u8 {
        if (comptime builtin.os.tag != .windows) return null;
        const cwd = std.Io.Dir.cwd();
        const raw = cwd.readFileAlloc(
            global_io,
            filename,
            allocator,
            .limited(max_addon_bytes),
        ) catch return null;
        defer allocator.free(raw);
        const info = parsePe(raw) orelse return null;
        if (!hasNodeImport(raw, info)) return null;
        const host_name = getHostBasename() orelse return null;
        defer allocator.free(host_name);
        if (isNodeDllName(host_name)) return null;
        const key = hashCacheKey(raw, host_name);
        const cache_path = makeCachePath(filename, key) orelse return null;
        if (cwd.statFile(global_io, cache_path, .{})) |_| {
            return cache_path;
        } else |_| {}
        const patched = rewriteImports(raw, info, host_name) orelse {
            allocator.free(cache_path);
            return null;
        };
        defer allocator.free(patched);
        cwd.writeFile(global_io, .{ .sub_path = cache_path, .data = patched }) catch {
            allocator.free(cache_path);
            return null;
        };
        return cache_path;
    }

    fn failDlopenFmt(comptime fmt: []const u8, fmt_args: anytype) ?*anyopaque {
        const msg = std.fmt.allocPrint(allocator, fmt, fmt_args) catch @panic("out of memory");
        _ = NodeNapi.throwDlopenFailed(msg);
        return null;
    }

    fn loadWinPath(path_utf8: []const u8, display_name: []const u8) ?*anyopaque {
        const wpath = std.unicode.wtf8ToWtf16LeAllocZ(allocator, path_utf8) catch {
            return failDlopenFmt("Invalid addon path: {s}", .{display_name});
        };
        defer allocator.free(wpath);
        for (wpath) |*ch| {
            if (ch.* == '/') ch.* = '\\';
        }
        return NodeNapi.WinDl.LoadLibraryW(wpath.ptr) orelse
            failDlopenFmt(
                "Cannot load native addon '{s}' (Win32 error {d})",
                .{ display_name, NodeNapi.WinDl.GetLastError() },
            );
    }

    fn openNativeLib(filename: []const u8, flags: c_int) ?*anyopaque {
        if (std.mem.indexOfScalar(u8, filename, 0) != null) {
            return failDlopenFmt("Invalid addon path containing null byte: {s}", .{filename});
        }
        if (comptime builtin.os.tag == .windows) {
            if (prepareWindowsPath(filename)) |cache_path| {
                defer allocator.free(cache_path);
                return loadWinPath(cache_path, filename);
            }
            return loadWinPath(filename, filename);
        }
        const cpath = allocator.dupeZ(u8, filename) catch @panic("out of memory");
        defer allocator.free(cpath);
        return NodeNapi.PosixDl.dlopen(cpath.ptr, flags) orelse
            failDlopenFmt(
                "Cannot load native addon '{s}': {s}",
                .{
                    filename,
                    err_blk: {
                        if (NodeNapi.PosixDl.dlerror()) |e| break :err_blk std.mem.span(e);
                        break :err_blk "dlopen failed";
                    },
                },
            );
    }

    fn lookupRegisterSymbol(lib: *anyopaque) ?NodeNapi.NapiRegisterFn {
        const raw: ?*anyopaque = blk: {
            if (comptime builtin.os.tag == .windows) {
                break :blk NodeNapi.WinDl.GetProcAddress(lib, "napi_register_module_v1");
            }
            break :blk NodeNapi.PosixDl.dlsym(lib, "napi_register_module_v1");
        };
        if (raw) |ptr| {
            return @ptrCast(@alignCast(ptr));
        }
        return null;
    }
};
