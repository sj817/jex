// Native node:path module with full POSIX and Win32 semantics.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodePathOps = _zls.NodePathOps;
const String = _zls.String;
const V = _zls.V;
const ascii_chars = _zls.ascii_chars;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodePath = struct {
    const builtin = @import("builtin");
    const native_win = builtin.os.tag == .windows;

    fn isSep(c: u8, win: bool) bool {
        return c == '/' or (win and c == '\\');
    }

    fn sepChar(win: bool) u8 {
        if (win) {
            return '\\';
        }

        return '/';
    }

    fn sepStr(win: bool) V {
        return str(if (win) "\\" else "/");
    }

    fn delimStr(win: bool) V {
        return str(if (win) ";" else ":");
    }

    fn isDrive(p: []const u8) bool {
        return p.len >= 2 and std.ascii.isAlphabetic(p[0]) and p[1] == ':';
    }

    fn rootLen(p: []const u8, win: bool) usize {
        if (p.len == 0) return 0;

        if (!win) return @intFromBool(p[0] == '/');
        if (isDrive(p)) {
            if (p.len >= 3 and isSep(p[2], true)) return 3;
            return 2;
        }
        if (p.len >= 2 and isSep(p[0], true) and isSep(p[1], true)) {
            var i: usize = 2;
            while (i < p.len and !isSep(p[i], true)) i += 1;
            if (i < p.len) {
                i += 1;
                while (i < p.len and !isSep(p[i], true)) i += 1;
                if (i < p.len) {
                    return i + 1;
                }
                return i;
            }
            return p.len;
        }
        return @intFromBool(isSep(p[0], true));
    }

    fn isAbsSlice(p: []const u8, win: bool) bool {
        return p.len > 0 and
            blk: {
                if (!win) break :blk p[0] == '/';
                break :blk isSep(p[0], true) or (isDrive(p) and p.len >= 3 and isSep(p[2], true));
            };
    }

    fn throwArgType(msg: []const u8) V {
        const v = Collection.make(false, &.{
            str("name"),
            str("TypeError"),
            str("message"),
            str(msg),
            str("code"),
            str("ERR_INVALID_ARG_TYPE"),
        });
        v.asCol().is_error = true;
        pending = v;
        return .undef;
    }

    fn requireStr(args: []const V, i: usize) ?[]const u8 {
        const v = Builtins.arg(args, i);
        if (!v.isStr()) {
            _ = throwArgType("The \"path\" argument must be of type string");
            return null;
        }
        return v.asStr().bytes;
    }
    const sbo_cap: usize = 512;

    fn finishStr(s: []const u8) V {
        if (s.len == 0) return str("");
        if (s.len == 1 and s[0] < 128) return str(ascii_chars[s[0]..][0..1]);
        if (comptime use_arc) {
            const mem = String.allocInline(s.len);
            @memcpy(mem.dst, s);
            return String.finishInline(
                mem,
                s.len,
                if (Builtins.isAscii(s)) 1 else 2,
            );
        }
        return String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }

    fn normalizeCore(p: []const u8, win: bool, out: []u8, seg_stack: []usize) ?usize {
        if (p.len == 0) {
            if (out.len == 0) return null;
            return p_blk: {
                out[0] = '.';
                break :p_blk 1;
            };
        }
        const rlen = rootLen(p, win);
        if (rlen > out.len) return null;
        const abs = isAbsSlice(p, win);
        const trailing = isSep(p[p.len - 1], win);
        const sc = sepChar(win);
        for (p[0..rlen], 0..) |c, idx| out[idx] = if (win and c == '/') '\\' else c;
        var pos: usize = rlen;
        var top: usize = 0;
        var i: usize = rlen;
        while (i < p.len) {
            while (i < p.len and isSep(p[i], win)) i += 1;
            const st_i = i;
            while (i < p.len and !isSep(p[i], win)) i += 1;
            const seg = p[st_i..i];
            if (seg.len == 0 or (seg.len == 1 and seg[0] == '.')) continue;
            if (seg.len == 2 and seg[0] == '.' and seg[1] == '.') {
                if (top > 0) {
                    const s0 = seg_stack[top - 1];
                    if (!(pos - s0 == 2 and out[s0] == '.' and out[s0 + 1] == '.')) {
                        top -= 1;
                        pos = if (top == 0) rlen else s0 - 1;
                        continue;
                    }
                }
                if (abs) continue;
            }
            if (top >= seg_stack.len or pos + @intFromBool(top > 0) + seg.len > out.len) {
                return null;
            }
            if (top > 0) {
                out[pos] = sc;
                pos += 1;
            }
            seg_stack[top] = pos;
            top += 1;
            @memcpy(out[pos..][0..seg.len], seg);
            pos += seg.len;
        }
        if (pos == 0) {
            if (out.len == 0) return null;
            out[0] = '.';
            pos = 1;
        }
        const tail: ?u8 = b153: {
            if (win and rlen == 2 and pos == 2 and !trailing) {
                break :b153 sc;
            } else if (trailing and !isSep(out[pos - 1], win) and !(rlen == 2 and pos == 2)) {
                break :b153 sc;
            } else {
                break :b153 null;
            }
        };
        if (tail) |tc| {
            if (pos >= out.len) return null;
            out[pos] = tc;
            pos += 1;
        }
        return pos;
    }

    fn normalizeIntoBuf(p: []const u8, win: bool, out: []u8) ?usize {
        var segs: [64]usize = undefined;
        return normalizeCore(p, win, out, &segs);
    }

    fn normalizeSlice(p: []const u8, win: bool) []u8 {
        var max_segs: usize = 1;
        for (p) |c| {
            max_segs += @intFromBool(isSep(c, win));
        }
        const segs = allocator.alloc(usize, max_segs) catch @panic("out of memory");
        defer allocator.free(segs);
        const buf = allocator.alloc(u8, p.len + 2) catch @panic("out of memory");
        const n = normalizeCore(p, win, buf, segs).?;
        if (n == buf.len) return buf;
        defer allocator.free(buf);
        return allocator.dupe(u8, buf[0..n]) catch @panic("out of memory");
    }

    fn isAbsolute(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        return boolean(isAbsSlice(p, win));
    }

    fn normalize(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        const p = requireStr(args, 0) orelse return .undef;
        var buf: [sbo_cap]u8 = undefined;
        if (normalizeIntoBuf(p, win, &buf)) |n| return finishStr(buf[0..n]);
        return String.adopt(normalizeSlice(p, win));
    }

    fn join(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        if (args.len == 0) return str(".");
        const sc = sepChar(win);
        var raw: [sbo_cap]u8 = undefined;
        var norm: [sbo_cap]u8 = undefined;
        var rpos: usize = 0;
        var fits = true;
        for (args) |arg| {
            if (!arg.isStr()) {
                return throwArgType("The \"path\" argument must be of type string");
            }
            const b_s = arg.asStr().bytes;
            if (b_s.len == 0) continue;
            if (fits and rpos + @intFromBool(rpos > 0) + b_s.len <= sbo_cap) {
                if (rpos > 0) {
                    raw[rpos] = sc;
                    rpos += 1;
                }
                @memcpy(raw[rpos..][0..b_s.len], b_s);
                rpos += b_s.len;
            } else fits = false;
        }
        if (fits) {
            if (rpos == 0) return str(".");
            if (normalizeIntoBuf(raw[0..rpos], win, &norm)) |n| return finishStr(norm[0..n]);
            return String.adopt(normalizeSlice(raw[0..rpos], win));
        }
        var jn: std.ArrayList(u8) = .empty;
        defer jn.deinit(allocator);
        for (args) |arg| if (arg.asStr().bytes.len > 0) {
            if (jn.items.len > 0) jn.append(allocator, sc) catch @panic("out of memory");
            jn.appendSlice(allocator, arg.asStr().bytes) catch @panic("out of memory");
        };
        if (jn.items.len == 0) {
            return str(".");
        }
        return String.adopt(normalizeSlice(jn.items, win));
    }

    fn pickWinDrive(parts: []const []const u8, drive: [2]u8, cbuf: *[std.Io.Dir.max_path_bytes]u8) [2]u8 {
        if (drive[0] != 0) return drive;
        var k: usize = parts.len;
        while (k > 0) {
            k -= 1;
            if (isDrive(parts[k])) return .{ parts[k][0], ':' };
        }
        if (native_win) {
            const n = std.process.currentPath(global_io, cbuf) catch 0;
            if (n >= 2 and isDrive(cbuf[0..n])) return .{ cbuf[0], ':' };
        }
        return .{ 'C', ':' };
    }

    fn collectResolveParts(parts: []const []const u8, win: bool, keep: [][]const u8) ?struct {
        count: usize,
        abs: bool,
        drive: [2]u8,
    } {
        var kcount: usize = 0;
        var abs = false;
        var drive: [2]u8 = .{ 0, 0 };
        var i: usize = parts.len;
        while (i > 0 and !abs) {
            i -= 1;
            const pt = parts[i];
            if (pt.len == 0) continue;
            if (win and isDrive(pt)) {
                if (drive[0] == 0) {
                    drive = .{ pt[0], ':' };
                } else if (std.ascii.toLower(drive[0]) != std.ascii.toLower(pt[0])) continue;
            }
            if (kcount >= keep.len) return null;
            keep[kcount] = pt;
            kcount += 1;
            abs = isAbsSlice(pt, win);
        }
        return .{ .count = kcount, .abs = abs, .drive = drive };
    }

    fn resolveAssemble(
        parts: []const []const u8,
        win: bool,
        keep: []const []const u8,
        abs: bool,
        drive: [2]u8,
        raw: []u8,
    ) ?usize {
        const sc = sepChar(win);
        var rpos: usize = 0;
        var cbuf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        if (!abs) {
            const cwd_bytes: []const u8 =
                if (win == native_win)
                    cbuf[0..(std.process.currentPath(global_io, &cbuf) catch 0)]
                else if (win) "C:\\" else "/";
            if (cwd_bytes.len > raw.len) return null;
            @memcpy(raw[0..cwd_bytes.len], cwd_bytes);
            rpos = cwd_bytes.len;
        } else if (win and keep.len > 0 and isSep(
            keep[keep.len - 1][0],
            true,
        ) and !(keep[keep.len - 1].len >= 2 and isSep(keep[keep.len - 1][1], true))) {
            const drv = pickWinDrive(parts, drive, &cbuf);
            if (raw.len < 2) return null;
            raw[0] = drv[0];
            raw[1] = drv[1];
            rpos = 2;
        }
        var j: usize = keep.len;
        while (j > 0) {
            j -= 1;
            const add_sep = rpos > 0 and !(win and rpos == 2 and isDrive(raw[0..2]) and j == keep.len - 1);
            if (rpos + @intFromBool(add_sep) + keep[j].len > raw.len) return null;
            if (add_sep) {
                raw[rpos] = sc;
                rpos += 1;
            }
            @memcpy(raw[rpos..][0..keep[j].len], keep[j]);
            rpos += keep[j].len;
        }
        return rpos;
    }

    fn resolveSlice(parts: []const []const u8, win: bool) []u8 {
        const keep_buf = allocator.alloc([]const u8, parts.len) catch @panic("out of memory");
        defer allocator.free(keep_buf);
        const info = collectResolveParts(parts, win, keep_buf).?;
        const keep = keep_buf[0..info.count];
        var cap: usize = std.Io.Dir.max_path_bytes + 4;
        for (keep) |k| cap += k.len + 1;
        const raw_buf = allocator.alloc(u8, cap) catch @panic("out of memory");
        defer allocator.free(raw_buf);
        const out =
            normalizeSlice(raw_buf[0..resolveAssemble(
                parts,
                win,
                keep,
                info.abs,
                info.drive,
                raw_buf,
            ).?], win);
        const rlen = rootLen(out, win);
        if (out.len <= rlen or !isSep(out[out.len - 1], win)) return out;
        defer allocator.free(out);
        return allocator.dupe(u8, out[0 .. out.len - 1]) catch @panic("out of memory");
    }

    fn resolve(args: []const V, comptime win: bool) V {
        defer Builtins.release(args);
        var sp: [32][]const u8 = undefined;
        const hp: ?[][]const u8 = if (args.len > sp.len) allocator.alloc([]const u8, args.len) catch
            @panic("out of memory") else null;
        defer if (hp) |x| allocator.free(x);
        const parts = hp orelse sp[0..args.len];
        for (args, 0..) |arg, i| {
            if (!arg.isStr()) {
                return throwArgType("The \"path\" argument must be of type string");
            }
            parts[i] = arg.asStr().bytes;
        }
        var keep_buf: [32][]const u8 = undefined;
        var raw: [sbo_cap]u8 = undefined;
        var norm: [sbo_cap]u8 = undefined;
        if (collectResolveParts(parts, win, &keep_buf)) |info| {
            if (resolveAssemble(parts, win, keep_buf[0..info.count], info.abs, info.drive, &raw)) |rn| {
                if (normalizeIntoBuf(raw[0..rn], win, &norm)) |n| {
                    const rlen = rootLen(norm[0..n], win);
                    const trim_end: usize = if (n > rlen and isSep(norm[n - 1], win))
                        n - 1
                    else
                        n;
                    return finishStr(norm[0..trim_end]);
                }
            }
        }
        return String.adopt(resolveSlice(parts, win));
    }

    pub const parseParts = NodePathOps.parseParts;
    pub const segEql = NodePathOps.segEql;
    pub const normalizeSlashes = NodePathOps.normalizeSlashes;
    pub const globMatchBraces = NodePathOps.globMatchBraces;
    pub const dirname = NodePathOps.dirname;
    pub const basename = NodePathOps.basename;
    pub const extname = NodePathOps.extname;
    pub const parse = NodePathOps.parse;
    pub const format = NodePathOps.format;
    pub const relative = NodePathOps.relative;
    pub const toNamespacedPath = NodePathOps.toNamespacedPath;
    pub const matchesGlob = NodePathOps.matchesGlob;
};
