// Native node:tty ReadStream and WriteStream runtime classes (zero-GC, ARC + no-ARC safe).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsFdTable = _zls.FsFdTable;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtra = _zls.NodeEventsExtra;
const NodeTtyStreamsOps = _zls.NodeTtyStreamsOps;
const ProcessBuiltin = _zls.ProcessBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var global_io: std.Io = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeTtyStreams = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const is_win = builtin.os.tag == .windows;

    const WinSize = struct { cols: u32, rows: u32 };

    const WinApi = if (is_win) struct {
        const COORD = extern struct { X: i16, Y: i16 };

        const SMALL_RECT = extern struct {
            Left: i16,
            Top: i16,
            Right: i16,
            Bottom: i16,
        };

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
        extern "kernel32" fn GetConsoleScreenBufferInfo(
            hConsoleOutput: *anyopaque,
            lpInfo: *CONSOLE_SCREEN_BUFFER_INFO,
        ) callconv(.winapi) i32;

        fn stdHandle(fd: i32) ?*anyopaque {
            const id: u32 = switch (fd) {
                0 => 0xFFFFFFF6,
                1 => 0xFFFFFFF5,
                2 => 0xFFFFFFF4,
                else => return null,
            };
            const h = GetStdHandle(id) orelse return null;
            if (h == @as(*anyopaque, @ptrFromInt(@as(usize, @bitCast(@as(isize, -1)))))) {
                return null;
            } else {
                return h;
            }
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
        for (&saved_modes) |*s| {
            if (s.active and s.fd == fd) return s;
        }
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
        for (&saved_modes) |*s| {
            if (s.active) applyRawMode(s.fd, false);
        }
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
            const cols: u32 =
                if (w > 0)
                    @intCast(w)
                else if (info.dwSize.X > 0)
                    @intCast(info.dwSize.X)
                else
                    return null;
            const rows: u32 =
                if (hh > 0)
                    @intCast(hh)
                else if (info.dwSize.Y > 0)
                    @intCast(info.dwSize.Y)
                else
                    return null;
            return .{ .cols = cols, .rows = rows };
        }
        var ws: std.posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
        const ok = if (comptime builtin.os.tag == .linux)
            std.os.linux.ioctl(@intCast(fd), std.os.linux.T.IOCGWINSZ, @intFromPtr(&ws)) == 0
        else if (comptime @hasDecl(std.c, "T") and @hasDecl(std.c.T, "IOCGWINSZ"))
            std.c.ioctl(@intCast(fd), @as(c_int, @bitCast(@as(u32, @truncate(std.c.T.IOCGWINSZ)))), &ws) == 0
        else
            false;
        if (ok and ws.col > 0 and ws.row > 0) {
            return .{ .cols = ws.col, .rows = ws.row };
        } else {
            return null;
        }
    }

    fn parseEnvDim(key: []const u8, fallback: u32) u32 {
        const raw = ProcessBuiltin.envMap().get(key) orelse return fallback;
        const val = std.fmt.parseInt(u32, std.mem.trim(u8, raw, " \t\r\n"), 10) catch return fallback;
        return if (val > 0) val else fallback;
    }

    fn queryWindowSize(fd: i32) WinSize {
        return queryOsWindowSize(fd) orelse
            .{ .cols = parseEnvDim("COLUMNS", 80), .rows = parseEnvDim("LINES", 24) };
    }

    fn readEnvVal(env_obj: ?*Collection, key: []const u8, buf: *[64]u8) ?[]const u8 {
        if (env_obj) |obj| {
            const sl = obj.lookup(key) orelse return null;
            if (sl.isUndef() or sl.isNil()) return null;
            if (sl.isStr()) {
                return sl.asStr().bytes;
            } else {
                return Builtins.asText(sl.*, buf);
            }
        }
        return ProcessBuiltin.envMap().get(key);
    }

    fn hasCi(hay: []const u8, needle: []const u8) bool {
        if (needle.len == 0 or needle.len > hay.len) return false;
        var i: usize = 0;
        while (i + needle.len <= hay.len) : (i += 1) {
            if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return true;
        }
        return false;
    }

    fn colorDepth(is_tty: bool, env_obj: ?*Collection) u8 {
        var b: [64]u8 = undefined;
        if (readEnvVal(env_obj, "FORCE_COLOR", &b)) |fc| {
            if (eq(u8, fc, "0") or std.ascii.eqlIgnoreCase(fc, "false")) return 1;
            if (eq(u8, fc, "2")) return 8;
            if (eq(u8, fc, "3")) return 24;
            return 4;
        }
        if (readEnvVal(env_obj, "NODE_DISABLE_COLORS", &b)) |v| {
            if (v.len > 0) return 1;
        }
        if (readEnvVal(env_obj, "NO_COLOR", &b)) |v| {
            if (v.len > 0) return 1;
        }
        var tbuf: [64]u8 = undefined;
        const term = readEnvVal(env_obj, "TERM", &tbuf);
        if (term) |t| {
            if (std.ascii.eqlIgnoreCase(t, "dumb")) return 1;
        }
        if (readEnvVal(env_obj, "COLORTERM", &b)) |ct| {
            if (std.ascii.eqlIgnoreCase(ct, "truecolor") or std.ascii.eqlIgnoreCase(ct, "24bit")) {
                return 24;
            }
        }
        if (readEnvVal(env_obj, "WT_SESSION", &b)) |wt| {
            if (wt.len > 0) return 24;
        }
        if (readEnvVal(env_obj, "TERM_PROGRAM", &b)) |tp| {
            if (std.ascii.eqlIgnoreCase(tp, "Apple_Terminal")) return 8;
            for ([_][]const u8{ "iTerm.app", "Hyper", "vscode", "WezTerm", "Alacritty", "ghostty" }) |p| {
                if (std.ascii.eqlIgnoreCase(tp, p)) return 24;
            }
        }
        if (term) |t| {
            if (hasCi(t, "direct") or hasCi(t, "truecolor")) return 24;
            if (hasCi(t, "256color") or hasCi(t, "256")) return 8;
            const pats = [_][]const u8{
                "xterm", "screen", "vt100", "vt220", "rxvt", "color", "ansi", "cygwin", "linux",
            };
            for (pats) |pat| {
                if (hasCi(t, pat)) return 4;
            }
        }
        return if (is_tty) 8 else 1;
    }

    fn parseFdArg(args: []const V) ?i32 {
        const v = Builtins.arg(args, 0);
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fd\" argument must be of type number",
            );
            return null;
        }
        if (!std.math.isFinite(v.asNum()) or
            @trunc(v.asNum()) != v.asNum() or
            v.asNum() < 0.0 or
            v.asNum() > 2147483647.0)
        {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"fd\" is out of range. It must be >= 0",
            );
            return null;
        }
        return @intFromFloat(v.asNum());
    }

    fn getFd(recv: V) i32 {
        if (recv.isCol() and recv.asCol().kind == .object) {
            if (recv.asCol().lookup("fd")) |sl| {
                const ok = sl.isNum() and std.math.isFinite(sl.asNum()) and
                    sl.asNum() >= 0.0 and sl.asNum() <= 2147483647.0;
                if (ok) return @intFromFloat(@trunc(sl.asNum()));
            }
        }
        return -1;
    }

    fn getBool(recv: V, key: []const u8) bool {
        return recv.isCol() and recv.asCol().kind == .object and
            (if (recv.asCol().lookup(key)) |sl| sl.truthy() else false);
    }

    fn setField(recv: V, key: []const u8, val: V) void {
        if (recv.isCol() and recv.asCol().kind == .object) {
            if (recv.asCol().lookup(key)) |sl| {
                sl.replace(val);
            } else {
                CallableProps.appendRaw(recv.asCol(), str(key), val);
            }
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
        if (comptime feat.fs_os) {
            if (FsFdTable.table.getPtr(fd)) |ent| {
                if (ent.writable) _ = FsFdTable.writeBytesAt(ent, bytes, null);
                return;
            }
        }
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
            if (recv.isCol() and recv.asCol().kind == .object) {
                if (recv.asCol().lookup("write")) |sl| {
                    if (sl.isCall() and sl.asCall().code != &writeFn) {
                        overridden = true;
                        const sv = RtHelpers.makeStr(seq);
                        defer sv.drop();
                        sl.asCall().callWithReceiver(recv, &.{sv.read()}).drop();
                    }
                }
            }
            if (!overridden) writeRawFd(getFd(recv), seq);
            if (pending != null) return .undef;
        }
        if (cb.isCall()) cb.asCall().call(&.{}).drop();
        if (pending != null) {
            return .undef;
        } else {
            return boolean(true);
        }
    }

    fn evFn(comptime name: []const u8, arity: u16) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (comptime feat.events and use_arc) {
                    const ee_col = NodeEventsExtra.ensureEmitterCol(frame.receiver) orelse
                        return Flow.throwError("TypeError", "Illegal invocation");
                    return NodeEvents.emitterSubMethod(name, frame.receiver, V.makeCol(ee_col), frame.args);
                }
                if (comptime eq(u8, name, "emit")) return boolean(false);
                if (comptime eq(u8, name, "listenerCount")) return num(0);
                if (comptime eq(u8, name, "listeners") or
                    eq(u8, name, "rawListeners") or
                    eq(u8, name, "eventNames"))
                    return Collection.make(true, &.{});
                if (comptime eq(u8, name, "getMaxListeners")) return num(10);
                return frame.receiver.read();
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = arity, .named = 0, .env = null });
    }

    fn emitInternal(recv: V, ev_name: []const u8, err_opt: ?V) void {
        if (comptime feat.events and use_arc) {
            if (NodeEvents.unwrapEmitterCol(recv)) |ec| {
                if (err_opt) |ev| {
                    _ = NodeEvents.emitterSubMethod("emit", recv, V.makeCol(ec), &.{ str(ev_name), ev });
                } else {
                    _ = NodeEvents.emitterSubMethod("emit", recv, V.makeCol(ec), &.{str(ev_name)});
                }
            }
        }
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
        if (comptime feat.events and use_arc) {
            _ = NodeEventsExtra.attachEmitterOn(col);
        }
    }

    fn destroyCommon(recv: V, flag_key: []const u8, err_v: V) V {
        if (!getBool(recv, "destroyed")) {
            setField(recv, flag_key, boolean(false));
            setField(recv, "destroyed", boolean(true));
            if (!err_v.isUndef() and !err_v.isNil()) emitInternal(recv, "error", err_v);
            if (pending == null) emitInternal(recv, "close", null);
        }
        if (pending != null) {
            return .undef;
        } else {
            return recv.read();
        }
    }

    const setRawModeFn = NodeTtyStreamsOps.setRawModeFn;
    const pauseResumeFn = NodeTtyStreamsOps.pauseResumeFn;
    const isPausedFn = NodeTtyStreamsOps.isPausedFn;
    const readDestroyFn = NodeTtyStreamsOps.readDestroyFn;
    const writeDestroyFn = NodeTtyStreamsOps.writeDestroyFn;
    const getWindowSizeFn = NodeTtyStreamsOps.getWindowSizeFn;
    const getColorDepthFn = NodeTtyStreamsOps.getColorDepthFn;
    const hasColorsFn = NodeTtyStreamsOps.hasColorsFn;
    const cursorToFn = NodeTtyStreamsOps.cursorToFn;
    const moveCursorFn = NodeTtyStreamsOps.moveCursorFn;
    const clearLineFn = NodeTtyStreamsOps.clearLineFn;
    const clearScreenDownFn = NodeTtyStreamsOps.clearScreenDownFn;
    const writeFn = NodeTtyStreamsOps.writeFn;
    const readStreamNew = NodeTtyStreamsOps.readStreamNew;
    const writeStreamNew = NodeTtyStreamsOps.writeStreamNew;
};
// @jex-rt:end
