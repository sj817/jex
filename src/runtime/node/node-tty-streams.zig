// Native node:tty ReadStream and WriteStream runtime classes (zero-GC, ARC + no-ARC safe).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsFdTable = _zls.FsFdTable;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtra = _zls.NodeEventsExtra;
const NumberBuiltin = _zls.NumberBuiltin;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeTtyStreams = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const is_win = builtin.os.tag == .windows;
    const WinSize = struct { cols: u32, rows: u32 };

    const WinApi = if (is_win) struct {
        const COORD = extern struct { X: i16, Y: i16 };
        const SMALL_RECT = extern struct { Left: i16, Top: i16, Right: i16, Bottom: i16 };
        const CONSOLE_SCREEN_BUFFER_INFO = extern struct {
            dwSize: COORD,
            dwCursorPosition: COORD,
            wAttributes: u16,
            srWindow: SMALL_RECT,
            dwMaximumWindowSize: COORD,
        };
        const raw_clear_mask: u32 = 0x0001 | 0x0002 | 0x0004;
        extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetConsoleMode(hConsoleHandle: *anyopaque, lpMode: *u32) callconv(.winapi) i32;
        extern "kernel32" fn SetConsoleMode(hConsoleHandle: *anyopaque, dwMode: u32) callconv(.winapi) i32;
        extern "kernel32" fn GetConsoleScreenBufferInfo(hConsoleOutput: *anyopaque, lpInfo: *CONSOLE_SCREEN_BUFFER_INFO) callconv(.winapi) i32;
        fn stdHandle(fd: i32) ?*anyopaque {
            const id: u32 = switch (fd) {
                0 => 0xFFFFFFF6,
                1 => 0xFFFFFFF5,
                2 => 0xFFFFFFF4,
                else => return null,
            };
            const h = GetStdHandle(id) orelse return null;
            return if (h == @as(*anyopaque, @ptrFromInt(@as(usize, @bitCast(@as(isize, -1)))))) null else h;
        }
    } else struct {};

    const SavedMode = struct {
        active: bool = false,
        fd: i32 = -1,
        mode: if (is_win) u32 else std.posix.termios = undefined,
    };
    var saved_modes: [8]SavedMode = @splat(.{});

    fn isFdTty(fd: i32) bool {
        if (fd < 0) return false;
        if (comptime is_win) {
            const h = WinApi.stdHandle(fd) orelse return false;
            var mode: u32 = 0;
            return WinApi.GetConsoleMode(h, &mode) != 0;
        }
        return std.c.isatty(@intCast(fd)) != 0;
    }
    fn findSaved(fd: i32) ?*SavedMode {
        for (&saved_modes) |*s| if (s.active and s.fd == fd) return s;
        return null;
    }
    fn saveSlot(fd: i32, mode: if (is_win) u32 else std.posix.termios) void {
        if (findSaved(fd) != null) return;
        for (&saved_modes) |*s| if (!s.active) {
            s.* = .{ .active = true, .fd = fd, .mode = mode };
            return;
        };
    }
    fn applyRawMode(fd: i32, raw: bool) void {
        if (fd < 0) return;
        if (comptime is_win) {
            const h = WinApi.stdHandle(fd) orelse return;
            if (raw) {
                var cur: u32 = 0;
                if (WinApi.GetConsoleMode(h, &cur) == 0) return;
                saveSlot(fd, cur);
                _ = WinApi.SetConsoleMode(h, cur & ~WinApi.raw_clear_mask);
            } else if (findSaved(fd)) |slot| {
                _ = WinApi.SetConsoleMode(h, slot.mode);
                slot.active = false;
            }
            return;
        }
        const pfd: std.posix.fd_t = @intCast(fd);
        if (raw) {
            const orig = std.posix.tcgetattr(pfd) catch return;
            saveSlot(fd, orig);
            var t = orig;
            t.iflag.BRKINT = false;
            t.iflag.ICRNL = false;
            t.iflag.INPCK = false;
            t.iflag.ISTRIP = false;
            t.iflag.IXON = false;
            t.lflag.ECHO = false;
            t.lflag.ICANON = false;
            t.lflag.IEXTEN = false;
            t.lflag.ISIG = false;
            t.cc[@intFromEnum(std.posix.V.MIN)] = 1;
            t.cc[@intFromEnum(std.posix.V.TIME)] = 0;
            std.posix.tcsetattr(pfd, .NOW, t) catch {};
        } else if (findSaved(fd)) |slot| {
            std.posix.tcsetattr(pfd, .NOW, slot.mode) catch {};
            slot.active = false;
        }
    }
    fn cleanup() void {
        for (&saved_modes) |*s| if (s.active) applyRawMode(s.fd, false);
    }
    fn queryOsWindowSize(fd: i32) ?WinSize {
        if (fd < 0) return null;
        if (comptime is_win) {
            if (fd != 1 and fd != 2) return null;
            const h = WinApi.stdHandle(fd) orelse return null;
            var info: WinApi.CONSOLE_SCREEN_BUFFER_INFO = undefined;
            if (WinApi.GetConsoleScreenBufferInfo(h, &info) == 0) return null;
            const w: i32 = @as(i32, info.srWindow.Right) - @as(i32, info.srWindow.Left) + 1;
            const hh: i32 = @as(i32, info.srWindow.Bottom) - @as(i32, info.srWindow.Top) + 1;
            const cols: u32 = if (w > 0) @intCast(w) else if (info.dwSize.X > 0) @intCast(info.dwSize.X) else return null;
            const rows: u32 = if (hh > 0) @intCast(hh) else if (info.dwSize.Y > 0) @intCast(info.dwSize.Y) else return null;
            return .{ .cols = cols, .rows = rows };
        }
        var ws: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
        const ok = if (comptime builtin.os.tag == .linux)
            std.os.linux.ioctl(@intCast(fd), std.os.linux.T.IOCGWINSZ, @intFromPtr(&ws)) == 0
        else if (comptime @hasDecl(std.c, "T") and @hasDecl(std.c.T, "IOCGWINSZ"))
            std.c.ioctl(@intCast(fd), @as(c_int, @bitCast(@as(u32, @truncate(std.c.T.IOCGWINSZ)))), &ws) == 0
        else
            false;
        return if (ok and ws.col > 0 and ws.row > 0) .{ .cols = ws.col, .rows = ws.row } else null;
    }
    fn parseEnvDim(key: []const u8, fallback: u32) u32 {
        const raw = ProcessBuiltin.envMap().get(key) orelse return fallback;
        const val = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return fallback;
        return if (val > 0) val else fallback;
    }
    fn queryWindowSize(fd: i32) WinSize {
        return queryOsWindowSize(fd) orelse .{ .cols = parseEnvDim("COLUMNS", 80), .rows = parseEnvDim("LINES", 24) };
    }
    fn readEnvVal(env_obj: ?*Collection, key: []const u8, buf: *[64]u8) ?[]const u8 {
        if (env_obj) |obj| {
            const sl = obj.lookup(key) orelse return null;
            if (sl.* == .undef or sl.* == .nil) return null;
            return if (sl.* == .str) sl.str.bytes else Builtins.asText(sl.*, buf);
        }
        return ProcessBuiltin.envMap().get(key);
    }
    fn hasCi(hay: []const u8, needle: []const u8) bool {
        if (needle.len == 0 or needle.len > hay.len) return false;
        var i: usize = 0;
        while (i + needle.len <= hay.len) : (i += 1) if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return true;
        return false;
    }
    fn colorDepth(is_tty: bool, env_obj: ?*Collection) u8 {
        var b: [64]u8 = undefined;
        if (readEnvVal(env_obj, "FORCE_COLOR", &b)) |fc| {
            if (eq(u8, fc, "0") or std.ascii.eqlIgnoreCase(fc, "false")) return 1;
            return if (eq(u8, fc, "2")) 8 else if (eq(u8, fc, "3")) 24 else 4;
        }
        if (readEnvVal(env_obj, "NODE_DISABLE_COLORS", &b)) |v| if (v.len > 0) return 1;
        if (readEnvVal(env_obj, "NO_COLOR", &b)) |v| if (v.len > 0) return 1;
        var tbuf: [64]u8 = undefined;
        const term = readEnvVal(env_obj, "TERM", &tbuf);
        if (term) |t| if (std.ascii.eqlIgnoreCase(t, "dumb")) return 1;
        if (readEnvVal(env_obj, "COLORTERM", &b)) |ct| {
            if (std.ascii.eqlIgnoreCase(ct, "truecolor") or std.ascii.eqlIgnoreCase(ct, "24bit")) return 24;
        }
        if (readEnvVal(env_obj, "WT_SESSION", &b)) |wt| if (wt.len > 0) return 24;
        if (readEnvVal(env_obj, "TERM_PROGRAM", &b)) |tp| {
            if (std.ascii.eqlIgnoreCase(tp, "Apple_Terminal")) return 8;
            for ([_][]const u8{ "iTerm.app", "Hyper", "vscode", "WezTerm", "Alacritty", "ghostty" }) |p| {
                if (std.ascii.eqlIgnoreCase(tp, p)) return 24;
            }
        }
        if (term) |t| {
            if (hasCi(t, "direct") or hasCi(t, "truecolor")) return 24;
            if (hasCi(t, "256color") or hasCi(t, "256")) return 8;
            for ([_][]const u8{ "xterm", "screen", "vt100", "vt220", "rxvt", "color", "ansi", "cygwin", "linux" }) |pat| {
                if (hasCi(t, pat)) return 4;
            }
        }
        return if (is_tty) 8 else 1;
    }
    fn parseFdArg(args: []const V) ?i32 {
        const v = Builtins.arg(args, 0);
        if (v != .num) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"fd\" argument must be of type number");
            return null;
        }
        if (!std.math.isFinite(v.num) or @trunc(v.num) != v.num or v.num < 0.0 or v.num > 2147483647.0) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"fd\" is out of range. It must be >= 0");
            return null;
        }
        return @intFromFloat(v.num);
    }
    fn getFd(recv: V) i32 {
        if (recv == .collection and recv.collection.kind == .object) {
            if (recv.collection.lookup("fd")) |sl| if (sl.* == .num and std.math.isFinite(sl.num) and sl.num >= 0.0 and sl.num <= 2147483647.0)
                return @intFromFloat(@trunc(sl.num));
        }
        return -1;
    }
    fn getBool(recv: V, key: []const u8) bool {
        return recv == .collection and recv.collection.kind == .object and (if (recv.collection.lookup(key)) |sl| sl.truthy() else false);
    }
    fn setField(recv: V, key: []const u8, val: V) void {
        if (recv == .collection and recv.collection.kind == .object) {
            if (recv.collection.lookup(key)) |sl| sl.replace(val) else CallableProps.appendRaw(recv.collection, str(key), val);
        } else val.drop();
    }
    fn writeRawFd(fd: i32, bytes: []const u8) void {
        if (bytes.len == 0) return;
        if (fd == 1) {
            output.writeAll(bytes) catch @panic("stdout");
            output.flush() catch @panic("stdout");
            return;
        }
        if (fd == 2) {
            var sbuf: [1024]u8 = undefined;
            var err_w = std.Io.File.Writer.init(.stderr(), global_io, &sbuf);
            err_w.interface.writeAll(bytes) catch @panic("stderr");
            err_w.interface.flush() catch @panic("stderr");
            return;
        }
        if (fd < 3) return;
        if (comptime feat.fs_os) if (FsFdTable.table.getPtr(fd)) |ent| {
            if (ent.writable) _ = FsFdTable.writeBytesAt(ent, bytes, null);
            return;
        };
        if (comptime !is_win) {
            var off: usize = 0;
            while (off < bytes.len) {
                const rc = std.posix.system.write(@intCast(fd), bytes[off..].ptr, bytes.len - off);
                if (std.posix.errno(rc) == .INTR) continue;
                if (std.posix.errno(rc) != .SUCCESS or rc <= 0) break;
                off += @intCast(rc);
            }
        }
    }
    fn writeAnsi(recv: V, seq: []const u8, cb: V) V {
        if (seq.len > 0) {
            var overridden = false;
            if (recv == .collection and recv.collection.kind == .object) {
                if (recv.collection.lookup("write")) |sl| if (sl.* == .callable and sl.callable.code != &writeFn) {
                    overridden = true;
                    const sv = RtHelpers.makeStr(seq);
                    defer sv.drop();
                    sl.callable.callWithReceiver(recv, &.{sv.read()}).drop();
                };
            }
            if (!overridden) writeRawFd(getFd(recv), seq);
            if (pending != null) return .undef;
        }
        if (cb == .callable) cb.callable.call(&.{}).drop();
        return if (pending != null) .undef else boolean(true);
    }
    fn evFn(comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (comptime feat.events) if (use_arc) {
                    const ee_col = NodeEventsExtra.ensureEmitterCol(frame.receiver) orelse
                        return Flow.throwError("TypeError", "Illegal invocation");
                    return NodeEvents.emitterSubMethod(name, frame.receiver, .{ .collection = ee_col }, frame.args);
                };
                if (comptime eq(u8, name, "emit")) return boolean(false);
                if (comptime eq(u8, name, "listenerCount")) return num(0);
                if (comptime eq(u8, name, "listeners") or eq(u8, name, "rawListeners") or eq(u8, name, "eventNames"))
                    return Collection.make(true, &.{});
                if (comptime eq(u8, name, "getMaxListeners")) return num(10);
                return frame.receiver.read();
            }
        };
        return .{ .callable = .{ .code = S.run, .arity = arity, .named = 0, .env = null } };
    }
    fn emitInternal(recv: V, ev_name: []const u8, err_opt: ?V) void {
        if (comptime feat.events) if (use_arc) if (NodeEvents.unwrapEmitterCol(recv)) |ec| {
            if (err_opt) |ev| {
                _ = NodeEvents.emitterSubMethod("emit", recv, .{ .collection = ec }, &.{ str(ev_name), ev });
            } else {
                _ = NodeEvents.emitterSubMethod("emit", recv, .{ .collection = ec }, &.{str(ev_name)});
            }
        };
    }
    fn attachEvMethods(col: *Collection) void {
        const on_f = evFn("on", 2);
        const off_f = evFn("off", 2);
        CallableProps.appendRaw(col, str("on"), on_f);
        CallableProps.appendRaw(col, str("addListener"), on_f);
        CallableProps.appendRaw(col, str("off"), off_f);
        CallableProps.appendRaw(col, str("removeListener"), off_f);
        inline for (.{
            .{ "once", 2 },               .{ "prependListener", 2 }, .{ "prependOnceListener", 2 },
            .{ "removeAllListeners", 1 }, .{ "emit", 1 },            .{ "listeners", 1 },
            .{ "rawListeners", 1 },       .{ "listenerCount", 1 },   .{ "eventNames", 0 },
            .{ "setMaxListeners", 1 },    .{ "getMaxListeners", 0 },
        }) |sp| CallableProps.appendRaw(col, str(sp[0]), evFn(sp[0], sp[1]));
        if (comptime feat.events) if (use_arc) {
            _ = NodeEventsExtra.attachEmitterOn(col);
        };
    }
    fn destroyCommon(recv: V, flag_key: []const u8, err_v: V) V {
        if (!getBool(recv, "destroyed")) {
            setField(recv, flag_key, boolean(false));
            setField(recv, "destroyed", boolean(true));
            if (err_v != .undef and err_v != .nil) emitInternal(recv, "error", err_v);
            if (pending == null) emitInternal(recv, "close", null);
        }
        return if (pending != null) .undef else recv.read();
    }
    fn setRawModeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const fd = getFd(frame.receiver);
        if (fd < 0) return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Invalid file descriptor");
        const mode = Builtins.arg(frame.args, 0).truthy();
        if (getBool(frame.receiver, "isTTY")) applyRawMode(fd, mode);
        setField(frame.receiver, "isRaw", boolean(mode));
        return frame.receiver.read();
    }
    fn pauseResumeFn(comptime is_pause: bool) *const fn (Frame) V {
        return struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                setField(frame.receiver, "\x00paused", boolean(is_pause));
                emitInternal(frame.receiver, if (is_pause) "pause" else "resume", null);
                return if (pending != null) .undef else frame.receiver.read();
            }
        }.run;
    }
    fn isPausedFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return boolean(getBool(frame.receiver, "\x00paused"));
    }
    fn readDestroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (getBool(frame.receiver, "isRaw") and getBool(frame.receiver, "isTTY")) {
            applyRawMode(getFd(frame.receiver), false);
            setField(frame.receiver, "isRaw", boolean(false));
        }
        return destroyCommon(frame.receiver, "readable", Builtins.arg(frame.args, 0));
    }
    fn writeDestroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return destroyCommon(frame.receiver, "writable", Builtins.arg(frame.args, 0));
    }
    fn getWindowSizeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const sz = queryWindowSize(getFd(frame.receiver));
        const cols_v = num(@floatFromInt(sz.cols));
        const rows_v = num(@floatFromInt(sz.rows));
        setField(frame.receiver, "columns", cols_v);
        setField(frame.receiver, "rows", rows_v);
        return Collection.make(true, &.{ cols_v, rows_v });
    }
    fn getColorDepthFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const a0 = Builtins.arg(frame.args, 0);
        const env_obj: ?*Collection = if (a0 == .undef) null else if (a0 == .collection and a0.collection.kind == .object) a0.collection else return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"env\" argument must be of type object");
        return num(@floatFromInt(colorDepth(getBool(frame.receiver, "isTTY"), env_obj)));
    }
    fn hasColorsFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        var count: f64 = 16.0;
        var env_obj: ?*Collection = null;
        const a0 = Builtins.arg(frame.args, 0);
        const a1 = Builtins.arg(frame.args, 1);
        if (a0 == .collection and a0.collection.kind == .object) {
            env_obj = a0.collection;
        } else if (a0 != .undef) {
            if (a0 != .num) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"count\" argument must be of type number");
            if (!std.math.isFinite(a0.num) or a0.num < 2.0) return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"count\" is out of range");
            count = a0.num;
            if (a1 != .undef) {
                if (a1 != .collection or a1.collection.kind != .object) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"env\" argument must be of type object");
                env_obj = a1.collection;
            }
        }
        const max_colors: f64 = @floatFromInt(@as(u64, 1) << @as(u6, @intCast(colorDepth(getBool(frame.receiver, "isTTY"), env_obj))));
        return boolean(max_colors >= count);
    }
    fn parseCoord(v: V, label: []const u8) ?i64 {
        if (v != .num) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", label);
            return null;
        }
        if (!std.math.isFinite(v.num)) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_INVALID_ARG_VALUE", label);
            return null;
        }
        return @intFromFloat(@max(@min(@trunc(v.num), 2147483647.0), 0.0));
    }
    fn cursorToFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const x_pos = parseCoord(Builtins.arg(frame.args, 0), "The \"x\" argument must be a finite number") orelse return .undef;
        const a1 = Builtins.arg(frame.args, 1);
        var y_opt: ?i64 = null;
        var cb: V = Builtins.arg(frame.args, 2);
        if (a1 == .callable) cb = a1 else if (a1 != .undef and a1 != .nil) y_opt = parseCoord(a1, "The \"y\" argument must be a finite number") orelse return .undef;
        var buf: [64]u8 = undefined;
        const seq = if (y_opt) |y_pos| std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ y_pos + 1, x_pos + 1 }) catch unreachable else std.fmt.bufPrint(&buf, "\x1b[{d}G", .{x_pos + 1}) catch unreachable;
        return writeAnsi(frame.receiver, seq, cb);
    }
    fn toDelta(v: V) i64 {
        if (v == .undef or v == .nil) return 0;
        const n = NumberBuiltin.toNumber(v);
        return if (std.math.isFinite(n)) @intFromFloat(@max(@min(@trunc(n), 2147483647.0), -2147483647.0)) else 0;
    }
    fn moveCursorFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const dx = toDelta(Builtins.arg(frame.args, 0));
        const dy = toDelta(Builtins.arg(frame.args, 1));
        var buf: [64]u8 = undefined;
        var pos: usize = 0;
        if (dx > 0) pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}C", .{dx}) catch unreachable).len else if (dx < 0) pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}D", .{-dx}) catch unreachable).len;
        if (dy > 0) pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}B", .{dy}) catch unreachable).len else if (dy < 0) pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}A", .{-dy}) catch unreachable).len;
        return writeAnsi(frame.receiver, buf[0..pos], Builtins.arg(frame.args, 2));
    }
    fn clearLineFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const dv = Builtins.arg(frame.args, 0);
        const dir = if (dv == .undef or dv == .nil) @as(f64, 0.0) else NumberBuiltin.toNumber(dv);
        return writeAnsi(frame.receiver, if (dir < 0.0) "\x1b[1K" else if (dir > 0.0) "\x1b[0K" else "\x1b[2K", Builtins.arg(frame.args, 1));
    }
    fn clearScreenDownFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return writeAnsi(frame.receiver, "\x1b[0J", Builtins.arg(frame.args, 0));
    }
    fn writeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const chunk = Builtins.arg(frame.args, 0);
        const a1 = Builtins.arg(frame.args, 1);
        const enc_v: V = if (a1 == .callable) .undef else a1;
        const cb: V = if (a1 == .callable) a1 else Builtins.arg(frame.args, 2);
        var owned_bytes: ?[]u8 = null;
        defer if (owned_bytes) |ob| allocator.free(ob);
        const slice: []const u8 = blk: {
            if (chunk == .str) {
                if (comptime feat.binary) if (enc_v == .str) {
                    const enc = BufferBuiltin.parseEncoding(enc_v) orelse return Flow.throwError("TypeError", "Unknown encoding");
                    if (enc != .utf8) {
                        owned_bytes = BufferBuiltin.encodeString(chunk.str.bytes, enc);
                        break :blk owned_bytes.?;
                    }
                };
                break :blk chunk.str.bytes;
            }
            if (comptime feat.binary) {
                if (chunk == .collection and chunk.collection.kind == .bytes) break :blk chunk.collection.data.bytes.?.slice();
                if (chunk == .collection and (chunk.collection.kind == .typed_array or chunk.collection.kind == .data_view)) {
                    if (BinaryViews.extractBytes(chunk)) |b| break :blk b;
                }
            }
            return Flow.throwError("TypeError", "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array");
        };
        writeRawFd(getFd(frame.receiver), slice);
        if (cb == .callable) cb.callable.call(&.{}).drop();
        return if (pending != null) .undef else boolean(true);
    }
    fn statFn(code: *const fn (Frame) V, arity: u16) V {
        return .{ .callable = .{ .code = code, .arity = arity, .named = 0, .env = null } };
    }
    fn readStreamNew(args: []const V) V {
        defer Builtins.release(args);
        const fd = parseFdArg(args) orelse return .undef;
        const obj = Collection.make(false, &.{
            str("\x00tag"),   str("TtyReadStream"),           str("\x00paused"), boolean(false),
            str("fd"),        num(@floatFromInt(fd)),         str("isTTY"),      boolean(isFdTty(fd)),
            str("isRaw"),     boolean(false),                 str("readable"),   boolean(true),
            str("destroyed"), boolean(false),                 str("setRawMode"), statFn(setRawModeFn, 1),
            str("pause"),     statFn(pauseResumeFn(true), 0), str("resume"),     statFn(pauseResumeFn(false), 0),
            str("isPaused"),  statFn(isPausedFn, 0),          str("destroy"),    statFn(readDestroyFn, 1),
        });
        attachEvMethods(obj.collection);
        return obj;
    }
    fn writeStreamNew(args: []const V) V {
        defer Builtins.release(args);
        const fd = parseFdArg(args) orelse return .undef;
        const sz = queryWindowSize(fd);
        const obj = Collection.make(false, &.{
            str("\x00tag"),       str("TtyWriteStream"),       str("fd"),              num(@floatFromInt(fd)),
            str("isTTY"),         boolean(isFdTty(fd)),        str("columns"),         num(@floatFromInt(sz.cols)),
            str("rows"),          num(@floatFromInt(sz.rows)), str("writable"),        boolean(true),
            str("destroyed"),     boolean(false),              str("getWindowSize"),   statFn(getWindowSizeFn, 0),
            str("getColorDepth"), statFn(getColorDepthFn, 1),  str("hasColors"),       statFn(hasColorsFn, 2),
            str("cursorTo"),      statFn(cursorToFn, 3),       str("moveCursor"),      statFn(moveCursorFn, 3),
            str("clearLine"),     statFn(clearLineFn, 2),      str("clearScreenDown"), statFn(clearScreenDownFn, 1),
            str("write"),         statFn(writeFn, 3),          str("destroy"),         statFn(writeDestroyFn, 1),
        });
        attachEvMethods(obj.collection);
        return obj;
    }
};
