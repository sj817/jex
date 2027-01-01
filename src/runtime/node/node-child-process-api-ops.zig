// Native node:child_process object and stream property/method dispatch (ChildProcessApiOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const ChildProcessObj = _zls.ChildProcessObj;
const ChildProcessRuntime = _zls.ChildProcessRuntime;
const ChildStreamObj = _zls.ChildStreamObj;
const CpSpawnExtra = _zls.CpSpawnExtra;
const Flow = _zls.Flow;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const ChildProcessApiOps = struct {
    const eq = std.mem.eql;

    fn procGetProperty(cp: *const ChildProcessObj, name: []const u8) V {
        if (eq(u8, name, "pid")) return num(@floatFromInt(cp.pid));
        if (eq(u8, name, "exitCode")) {
            if (cp.exit_code) |c| return num(@floatFromInt(c));
            return .nil;
        }

        if (eq(u8, name, "signalCode")) {
            if (cp.signal_code) |s| return str(s);
            return .nil;
        }

        if (eq(u8, name, "killed")) return boolean(cp.killed);
        if (eq(u8, name, "stdio")) return cp.stdio_col.read();
        inline for (.{ .{ "stdin", 0 }, .{ "stdout", 1 }, .{ "stderr", 2 } }) |p| {
            if (eq(u8, name, p[0])) return cp.stdio_col.items[p[1]].read();
        }

        for ([_][]const u8{ "on", "once", "off", "removeListener", "kill", "ref", "unref" }) |m| {
            if (eq(u8, name, m)) fail("ChildProcess methods require direct calls");
        }

        return .undef;
    }

    fn procMethod(comptime name: []const u8, base: V, args: []const V) V {
        const cp = base.asCol().data.child_process.?;
        if (comptime eq(u8, name, "on") or
            eq(u8, name, "once") or
            eq(u8, name, "off") or
            eq(u8, name, "removeListener"))
        {
            return NetEventList.applyMethod(name, base, args, &ChildProcessObj.ev_names, &cp.listeners);
        }

        if (comptime eq(u8, name, "kill")) {
            cp.killed = true;
            if (cp.stdioCol(0)) |c| c.data.child_stream.?.closeStdin();
            if (cp.job) |job| job.terminate();
            return boolean(true);
        }

        if (comptime eq(u8, name, "unref") or eq(u8, name, "ref")) {
            cp.refed = comptime eq(u8, name, "ref");
            if (cp.job) |job| job.refed = cp.refed;
            if (!cp.refed) ChildProcessRuntime.wakeLoop();
            return base.read();
        }
        fail("unsupported ChildProcess method");
    }

    fn streamGetProperty(_: *const ChildStreamObj, name: []const u8) V {
        if (eq(u8, name, "on") or eq(u8, name, "write") or eq(u8, name, "end")) {
            fail("ChildProcess stream methods require direct calls");
        }

        return .undef;
    }

    fn streamMethod(comptime name: []const u8, base: V, args: []const V) V {
        const st = base.asCol().data.child_stream.?;
        if (comptime eq(u8, name, "on")) {
            const ev = Builtins.arg(args, 0);
            const cb = Builtins.arg(args, 1);
            if (!ev.isStr() or !cb.isCall()) {
                return Flow.throwError("TypeError", "Stream.on requires event name and callback");
            }
            if (st.kind != .stdin and eq(u8, ev.asStr().bytes, "data")) {
                st.data_listeners.append(allocator, cb.read()) catch @panic("out of memory");
                st.flushBuffered();
            } else if (st.kind != .stdin and eq(u8, ev.asStr().bytes, "end") and !st.ended) {
                st.end_listeners.append(allocator, cb.read()) catch @panic("out of memory");
            }
            return base.read();
        }

        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            const is_end = comptime eq(u8, name, "end");
            if (st.kind != .stdin and st.kind != .duplex) {
                return Flow.throwError("TypeError", "Stream is not writable");
            }
            if (st.write_ended) {
                if (is_end) return base.read();
                return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
            }
            const w = RtHelpers.parseWriteArgs(args, is_end);
            var buf: std.ArrayList(u8) = .empty;
            defer buf.deinit(allocator);
            if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
            if (st.kind == .stdin) {
                if (buf.items.len > 0) {
                    if (st.stdin_file) |f| {
                        f.writeStreamingAll(global_io, buf.items) catch {};
                    }
                }
                if (is_end) st.closeStdin();
            } else if (st.extra_job) |job| {
                if (buf.items.len > 0) {
                    CpSpawnExtra.writeExtra(job.extra_handles[st.extra_fd], buf.items);
                }
                if (is_end) CpSpawnExtra.endExtra(job.extra_handles[st.extra_fd]);
                if (is_end) st.write_ended = true;
            } else if (is_end) st.write_ended = true;
            if (w.cb) |cb| Microtasks.enqueue(.{ .callback = cb.read() });
            if (is_end) return base.read();
            return boolean(true);
        }
        fail("unsupported ChildProcess stream method");
    }
};
