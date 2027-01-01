// Native node:tty, node:console (Console class), and node:punycode runtime built-ins.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const ConsoleExtra = _zls.ConsoleExtra;
const EventLoop = _zls.EventLoop;
const NodeReadline = _zls.NodeReadline;
const NodeStreamOps = _zls.NodeStreamOps;
const NodeUtil = _zls.NodeUtil;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeTty = struct {
    const builtin = @import("builtin");

    const WinTty = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetConsoleMode(hConsoleHandle: *anyopaque, lpMode: *u32) callconv(.winapi) i32;
    } else struct {};

    fn isatty(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isNum()) return boolean(false);
        const n = v.asNum();

        if (!std.math.isFinite(n) or @trunc(n) != n or n < 0 or n > 2147483647.0) {
            return boolean(false);
        }
        const fd: i32 = @intFromFloat(n);

        if (builtin.os.tag == .windows) {
            const std_id: u32 = switch (fd) {
                0 => 0xFFFFFFF6,
                1 => 0xFFFFFFF5,
                2 => 0xFFFFFFF4,
                else => return boolean(false),
            };
            const handle = WinTty.GetStdHandle(std_id) orelse return boolean(false);

            const invalid: *anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
            if (handle == invalid) return boolean(false);
            var mode: u32 = 0;
            return boolean(WinTty.GetConsoleMode(handle, &mode) != 0);
        } else {
            return boolean(std.c.isatty(@intCast(fd)) != 0);
        }
    }
};

pub const ConsoleObj = struct {
    const TimerEntry = struct { label: []u8, start_ns: i96 };

    stdout_col: *Collection,
    stderr_col: *Collection,
    timers: std.ArrayList(TimerEntry) = .empty,
    counts: std.ArrayList(ConsoleExtra.CountEntry) = .empty,
    group_depth: usize = 0,

    fn findTimer(self: *const ConsoleObj, label: []const u8) ?usize {
        for (self.timers.items, 0..) |t, i| {
            if (std.mem.eql(u8, t.label, label)) return i;
        }
        return null;
    }

    fn deinit(self: *ConsoleObj) void {
        self.stdout_col.drop();
        self.stderr_col.drop();
        for (self.timers.items) |t| allocator.free(t.label);
        self.timers.deinit(allocator);
        for (self.counts.items) |ct| allocator.free(ct.label);
        self.counts.deinit(allocator);
        allocator.destroy(self);
    }

    fn reaches(self: *const ConsoleObj, target: *Collection) bool {
        return self.stdout_col.reaches(target) or self.stderr_col.reaches(target);
    }
};

pub const NodeConsole = struct {
    const eq = std.mem.eql;

    fn create(args: []const V) V {
        if (!use_arc) fail("node:console requires ARC");
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        var out_v: V = .undef;
        var err_v: V = .undef;
        if (a0.isCol() and a0.asCol().kind == .object and !a0.asCol().is_class) {
            if (a0.asCol().lookup("stdout")) |sl| out_v = sl.*;
            if (a0.asCol().lookup("stderr")) |sl| err_v = sl.*;
        } else {
            out_v = a0;
            err_v = Builtins.arg(args, 1);
        }
        if (!NodeReadline.isWritableOutput(out_v)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_CONSOLE_WRITABLE_STREAM",
                "Console expects a writable stream instance",
            );
        }
        const err_col: *Collection = if (err_v.isUndef())
            out_v.asCol()
        else if (NodeReadline.isWritableOutput(err_v))
            err_v.asCol()
        else
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_CONSOLE_WRITABLE_STREAM",
                "Console expects a writable stream instance",
            );
        const c = allocator.create(ConsoleObj) catch @panic("out of memory");
        c.* = .{
            .stdout_col = out_v.asCol().read().asCol(),
            .stderr_col = err_col.read().asCol(),
        };
        return Collection.makeConsoleObj(c);
    }

    fn getProperty(c: *const ConsoleObj, name: []const u8) V {
        _ = c;
        const members = [_][]const u8{
            "log",    "info",           "debug",    "warn",    "error", "dir",
            "assert", "time",           "timeLog",  "timeEnd", "count", "countReset",
            "group",  "groupCollapsed", "groupEnd", "table",
        };
        for (members) |m| {
            if (eq(u8, name, m)) fail("Console methods require direct calls");
        }
        return .undef;
    }

    fn formatBorrowed(args: []const V) V {
        if (args.len == 0) return str("");
        if (args.len <= 16) {
            var owned: [16]V = undefined;
            for (args, 0..) |v, i| owned[i] = v.read();
            return NodeUtil.format(owned[0..args.len]);
        }
        const owned = allocator.alloc(V, args.len) catch @panic("out of memory");
        defer allocator.free(owned);
        for (args, 0..) |v, i| owned[i] = v.read();
        return NodeUtil.format(owned);
    }

    fn writeLineTo(c: *const ConsoleObj, target_col: *Collection, text: []const u8) void {
        const indented: ?[]u8 =
            if (c.group_depth > 0)
                ConsoleExtra.indentTextAlloc(c.group_depth, text)
            else
                null;
        defer if (indented) |s| allocator.free(s);
        const payload = indented orelse text;
        const line = allocator.alloc(u8, payload.len + 1) catch @panic("out of memory");
        defer allocator.free(line);
        @memcpy(line[0..payload.len], payload);
        line[payload.len] = '\n';
        NodeReadline.writeToOutput(target_col, line);
        if (pending == null and target_col.kind == .node_stream) {
            const ns = target_col.data.node_stream.?;
            if (ns.isReadable() and ns.flowing and !ns.paused and !ns.destroyed) {
                NodeStreamOps.drainReadable(target_col);
            }
        }
    }

    fn warnTimerTo(
        c: *const ConsoleObj,
        target_col: *Collection,
        label: []const u8,
        suffix: []const u8,
    ) void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, "Timer '") catch @panic("out of memory");
        out.appendSlice(allocator, label) catch @panic("out of memory");
        out.appendSlice(allocator, suffix) catch @panic("out of memory");
        writeLineTo(c, target_col, out.items);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.asCol().data.console_obj.?;
        if (comptime eq(u8, name, "log") or eq(u8, name, "info") or eq(u8, name, "debug")) {
            const txt = formatBorrowed(args);
            defer txt.drop();
            writeLineTo(c, c.stdout_col, txt.asStr().bytes);
            return .undef;
        }
        if (comptime eq(u8, name, "warn") or eq(u8, name, "error")) {
            const txt = formatBorrowed(args);
            defer txt.drop();
            writeLineTo(c, c.stderr_col, txt.asStr().bytes);
            return .undef;
        }
        if (comptime eq(u8, name, "dir")) {
            const txt = NodeUtil.inspectToString(Builtins.arg(args, 0), true);
            defer txt.drop();
            writeLineTo(c, c.stdout_col, txt.asStr().bytes);
            return .undef;
        }
        if (comptime eq(u8, name, "assert")) {
            if (args.len > 0 and args[0].truthy()) return .undef;
            if (args.len <= 1) {
                writeLineTo(c, c.stderr_col, "Assertion failed");
                return .undef;
            }
            const rest = formatBorrowed(args[1..]);
            defer rest.drop();
            const line = String.concat("Assertion failed: ", rest.asStr().bytes);
            defer line.drop();
            writeLineTo(c, c.stderr_col, line.asStr().bytes);
            return .undef;
        }
        if (comptime eq(u8, name, "time")) {
            const label = WebGlobals.timerLabel(Builtins.arg(args, 0));
            if (c.findTimer(label) != null) {
                warnTimerTo(c, c.stderr_col, label, "' already exists");
                allocator.free(label);
                return .undef;
            }
            c.timers.append(allocator, .{ .label = label, .start_ns = EventLoop.monotonicNs() }) catch
                @panic("out of memory");
            return .undef;
        }
        if (comptime eq(u8, name, "timeLog")) {
            const label = WebGlobals.timerLabel(Builtins.arg(args, 0));
            defer allocator.free(label);
            const idx = c.findTimer(label) orelse {
                warnTimerTo(c, c.stderr_col, label, "' does not exist");
                return .undef;
            };
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);
            WebGlobals.formatElapsed(label, c.timers.items[idx].start_ns, &out);
            if (args.len > 1) {
                const extra = formatBorrowed(args[1..]);
                defer extra.drop();
                out.append(allocator, ' ') catch @panic("out of memory");
                out.appendSlice(allocator, extra.asStr().bytes) catch @panic("out of memory");
            }
            writeLineTo(c, c.stdout_col, out.items);
            return .undef;
        }
        if (comptime eq(u8, name, "timeEnd")) {
            const label = WebGlobals.timerLabel(Builtins.arg(args, 0));
            defer allocator.free(label);
            const idx = c.findTimer(label) orelse {
                warnTimerTo(c, c.stderr_col, label, "' does not exist");
                return .undef;
            };
            const slot = c.timers.orderedRemove(idx);
            defer allocator.free(slot.label);
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);
            WebGlobals.formatElapsed(label, slot.start_ns, &out);
            writeLineTo(c, c.stdout_col, out.items);
            return .undef;
        }
        if (comptime eq(u8, name, "count")) return ConsoleExtra.objCount(c, args);
        if (comptime eq(u8, name, "countReset")) return ConsoleExtra.objCountReset(c, args);
        if (comptime eq(u8, name, "group") or eq(u8, name, "groupCollapsed")) {
            return ConsoleExtra.objGroup(c, args);
        }
        if (comptime eq(u8, name, "groupEnd")) return ConsoleExtra.objGroupEnd(c);
        if (comptime eq(u8, name, "table")) return ConsoleExtra.objTable(c, args);
        fail("unsupported Console method");
    }
};
// @jex-rt:end
