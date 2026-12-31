// Native handle passing (net.Socket and net.Server) over child_process IPC.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const JsonBuiltin = _zls.JsonBuiltin;
const NetRuntime = _zls.NetRuntime;
const NetServerObj = _zls.NetServerObj;
const NetSocketObj = _zls.NetSocketObj;
const NetUnix = _zls.NetUnix;
const NodeCpIpc = _zls.NodeCpIpc;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const netWakeLoop = _zls.netWakeLoop;
const wakeLoopbackAddr = _zls.wakeLoopbackAddr;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeCpHandle = struct {
    const work_alloc = std.heap.smp_allocator;
    const is_windows = @import("builtin").os.tag == .windows;
    const WinHandle = if (is_windows) std.os.windows.HANDLE else void;
    const kind_socket: u8 = 1;
    const kind_server: u8 = 2;
    const flag_half_open: u8 = 0x01;
    const flag_is_unix: u8 = 0x02;
    const addr_wire_len: usize = 23;
    const fixed_extra_len: usize = 8 + 1 + addr_wire_len * 2 + 2 + 2;
    const frame_prefix_len: usize = 3;
    const max_unix_path_len: usize = 4096;

    comptime {
        if (fixed_extra_len != 59) @compileError("IPC handle extra header size mismatch");
    }

    const WinApi = if (is_windows) struct {
        const process_dup_handle: u32 = 0x0040;
        const dup_close_source: u32 = 0x0001;
        const dup_same_access: u32 = 0x0002;
        extern "kernel32" fn OpenProcess(dwDesiredAccess: u32, bInheritHandle: i32, dwProcessId: u32) callconv(.winapi) ?std.os.windows.HANDLE;
        extern "kernel32" fn DuplicateHandle(sP: std.os.windows.HANDLE, sH: std.os.windows.HANDLE, tP: ?std.os.windows.HANDLE, tH: ?*std.os.windows.HANDLE, acc: u32, inh: i32, opt: u32) callconv(.winapi) i32;
        extern "kernel32" fn CloseHandle(hObj: std.os.windows.HANDLE) callconv(.winapi) i32;
        extern "kernel32" fn CancelIoEx(hFile: std.os.windows.HANDLE, lpOverlapped: ?*anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn Sleep(dwMs: u32) callconv(.winapi) void;
    } else struct {};

    pub const SendOpts = struct { handle: ?*Collection = null, keep_open: bool = false, cb: ?V = null };
    pub const Adopted = struct { msg: V, handle: V };
    const Prepared = struct {
        header: []u8 = &.{},
        handle_col: *Collection,
        handle_kind: u8,
        keep_open: bool,
        dup_h: WinHandle,
        target_proc: WinHandle,
        owns_target_proc: bool = false,
        stopped_worker: bool = false,
        stopped_accept: bool = false,
    };
    const DecodedMeta = struct {
        kind: u8,
        raw_h: u64,
        half_open: bool,
        is_unix: bool,
        addr0: ?std.Io.net.IpAddress,
        addr1: ?std.Io.net.IpAddress,
        unix_path: []const u8,
        unix_fs_path: []const u8,
        json_bytes: []const u8,
    };

    fn isSendHandle(v: V) bool {
        return v.isCol() and (v.asCol().kind == .net_socket or v.asCol().kind == .net_server);
    }
    fn isPlainObj(v: V) bool {
        return v.isCol() and v.asCol().kind == .object;
    }
    fn parseOptsObj(v: V, keep_open: *bool) bool {
        if (v.isUndef() or v.isNil()) return true;
        if (!isPlainObj(v)) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            return false;
        }
        if (v.asCol().lookup("keepOpen")) |ko| if (!ko.*.isUndef()) {
            keep_open.* = ko.truthy();
        };
        return true;
    }
    fn parseTrailingCb(v: V, cb: *?V) bool {
        if (v.isUndef() or v.isNil()) return true;
        if (!v.isCall()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            return false;
        }
        cb.* = v;
        return true;
    }
    pub fn parseSendArgs(extra: []const V) ?SendOpts {
        var out: SendOpts = .{};
        if (extra.len == 0) return out;
        const a1 = extra[0];
        const a2 = if (extra.len > 1) extra[1] else .undef;
        const a3 = if (extra.len > 2) extra[2] else .undef;
        if (a1.isCall()) {
            out.cb = a1;
            return out;
        }
        if (isPlainObj(a1)) {
            if (!parseOptsObj(a1, &out.keep_open) or !parseTrailingCb(a2, &out.cb)) return null;
            return out;
        }
        if (isSendHandle(a1)) {
            out.handle = a1.asCol();
        } else if (!a1.isUndef() and !a1.isNil()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HANDLE_TYPE", "This handle type can't be sent");
            return null;
        }
        if (a2.isCall()) {
            out.cb = a2;
            return out;
        }
        if (!parseOptsObj(a2, &out.keep_open) or !parseTrailingCb(a3, &out.cb)) return null;
        return out;
    }

    fn encodeAddr(out: *[addr_wire_len]u8, addr_opt: ?std.Io.net.IpAddress) void {
        @memset(out, 0);
        const addr = addr_opt orelse return;
        switch (addr) {
            .ip4 => |a4| {
                out[0] = 4;
                std.mem.writeInt(u16, out[1..3], a4.port, .little);
                @memcpy(out[3..7], &a4.bytes);
            },
            .ip6 => |a6| {
                out[0] = 6;
                std.mem.writeInt(u16, out[1..3], a6.port, .little);
                @memcpy(out[3..19], &a6.bytes);
                std.mem.writeInt(u32, out[19..23], a6.interface.index, .little);
            },
        }
    }
    fn decodeAddr(raw: *const [addr_wire_len]u8) ?std.Io.net.IpAddress {
        const port = std.mem.readInt(u16, raw[1..3], .little);
        return switch (raw[0]) {
            4 => .{ .ip4 = .{ .bytes = raw[3..7].*, .port = port } },
            6 => .{ .ip6 = .{ .port = port, .bytes = raw[3..19].*, .interface = .{ .index = std.mem.readInt(u32, raw[19..23], .little) } } },
            else => null,
        };
    }
    fn encodeHeader(kind: u8, raw_h: u64, half_open: bool, is_unix: bool, addr0: ?std.Io.net.IpAddress, addr1: ?std.Io.net.IpAddress, unix_path: []const u8, unix_fs_path: []const u8) ?[]u8 {
        if (unix_path.len > max_unix_path_len or unix_fs_path.len > max_unix_path_len) return null;
        const extra_len: usize = fixed_extra_len + unix_path.len + unix_fs_path.len;
        const buf = work_alloc.alloc(u8, frame_prefix_len + extra_len) catch @panic("out of memory");
        buf[0] = kind;
        std.mem.writeInt(u16, buf[1..3], @intCast(extra_len), .little);
        const ex = buf[frame_prefix_len..];
        std.mem.writeInt(u64, ex[0..8], raw_h, .little);
        ex[8] = (if (half_open) flag_half_open else 0) | (if (is_unix) flag_is_unix else 0);
        encodeAddr(ex[9 .. 9 + addr_wire_len], addr0);
        encodeAddr(ex[9 + addr_wire_len .. 9 + addr_wire_len * 2], addr1);
        std.mem.writeInt(u16, ex[55..57], @intCast(unix_path.len), .little);
        std.mem.writeInt(u16, ex[57..59], @intCast(unix_fs_path.len), .little);
        if (unix_path.len > 0) @memcpy(ex[59 .. 59 + unix_path.len], unix_path);
        if (unix_fs_path.len > 0) @memcpy(ex[59 + unix_path.len .. 59 + unix_path.len + unix_fs_path.len], unix_fs_path);
        return buf;
    }
    fn decodeWire(raw: []const u8) ?DecodedMeta {
        if (raw.len < frame_prefix_len + fixed_extra_len) return null;
        const extra_len: usize = std.mem.readInt(u16, raw[1..3], .little);
        if (extra_len < fixed_extra_len or frame_prefix_len + extra_len > raw.len) return null;
        const ex = raw[frame_prefix_len .. frame_prefix_len + extra_len];
        const up_len: usize = std.mem.readInt(u16, ex[55..57], .little);
        const uf_len: usize = std.mem.readInt(u16, ex[57..59], .little);
        if (fixed_extra_len + up_len + uf_len > ex.len) return null;
        return .{
            .kind = raw[0],
            .raw_h = std.mem.readInt(u64, ex[0..8], .little),
            .half_open = (ex[8] & flag_half_open) != 0,
            .is_unix = (ex[8] & flag_is_unix) != 0,
            .addr0 = decodeAddr(ex[9 .. 9 + addr_wire_len]),
            .addr1 = decodeAddr(ex[9 + addr_wire_len .. 9 + addr_wire_len * 2]),
            .unix_path = ex[59 .. 59 + up_len],
            .unix_fs_path = ex[59 + up_len .. 59 + up_len + uf_len],
            .json_bytes = raw[frame_prefix_len + extra_len ..],
        };
    }

    fn closeRawHandle(raw_h: u64) void {
        if (comptime !is_windows) return;
        if (raw_h == 0) return;
        const h: std.os.windows.HANDLE = @ptrFromInt(@as(usize, @intCast(raw_h)));
        _ = WinApi.CloseHandle(h);
    }
    pub fn discardRawHandle(raw: []const u8) void {
        if (comptime !is_windows) return;
        const meta = decodeWire(raw) orelse return;
        closeRawHandle(meta.raw_h);
    }
    fn acquireTargetProc(target_pid: u32, cached_proc: ?WinHandle) ?struct { h: WinHandle, owned: bool } {
        if (comptime !is_windows) unreachable;
        if (cached_proc) |h| return .{ .h = h, .owned = false };
        if (target_pid == 0) return null;
        const h = WinApi.OpenProcess(WinApi.process_dup_handle, 0, target_pid) orelse return null;
        return .{ .h = h, .owned = true };
    }
    fn dupToTarget(src_h: WinHandle, target_proc: WinHandle) ?WinHandle {
        if (comptime !is_windows) unreachable;
        var dup_h: std.os.windows.HANDLE = undefined;
        if (WinApi.DuplicateHandle(std.os.windows.GetCurrentProcess(), src_h, target_proc, &dup_h, 0, 0, WinApi.dup_same_access) == 0) return null;
        return dup_h;
    }
    fn revokeInTarget(target_proc: WinHandle, dup_h: WinHandle) void {
        if (comptime !is_windows) unreachable;
        _ = WinApi.DuplicateHandle(target_proc, dup_h, null, null, 0, 0, WinApi.dup_close_source);
    }
    fn stopSocketWorkerOnly(sock: *NetSocketObj, src_h: WinHandle) bool {
        if (comptime !is_windows or !feat.net) unreachable;
        if (sock.worker_thread == null) return false;
        sock.stopping.store(true, .release);
        while (!sock.reader_done.load(.acquire)) {
            _ = WinApi.CancelIoEx(src_h, null);
            if (sock.reader_done.load(.acquire)) break;
            WinApi.Sleep(1);
        }
        if (sock.worker_thread) |t| {
            sock.worker_thread = null;
            t.join();
        }
        return true;
    }
    fn stopServerAcceptOnly(srv: *NetServerObj) bool {
        if (comptime !feat.net) unreachable else {
            const t = srv.accept_thread orelse return false;
            srv.stopping.store(true, .release);
            const dummy = if (srv.unix_fs_path.len > 0) NetUnix.wakeUnixServer(srv.unix_fs_path) else wakeLoopbackAddr(srv.bound_addr).connect(global_io, .{ .mode = .stream, .protocol = .tcp }) catch null;
            t.join();
            srv.accept_thread = null;
            if (dummy) |d| d.close(global_io);
            return true;
        }
    }

    fn prepareSocketSend(handle_col: *Collection, keep_open: bool, target_pid: u32, cached_proc: ?WinHandle) ?Prepared {
        if (comptime !is_windows or !feat.net) unreachable;
        const sock = handle_col.data.net_socket.?;
        sock.io_mutex.lockUncancelable(global_io);
        if (sock.f.destroyed or !sock.connected or sock.stream == null) {
            sock.io_mutex.unlock(global_io);
            _ = RtHelpers.throwCodeError("Error", "ERR_SOCKET_CLOSED", "Socket is closed");
            return null;
        }
        const src_h = sock.stream.?.socket.handle;
        const local_addr = sock.local_addr;
        const remote_addr = sock.remote_addr;
        const half_open = sock.f.half_open;
        const is_unix = sock.f.is_unix;
        sock.io_mutex.unlock(global_io);
        const tp = acquireTargetProc(target_pid, cached_proc) orelse {
            _ = RtHelpers.throwCodeError("Error", "ERR_IPC_CHANNEL_CLOSED", "Failed to access peer process for handle transfer");
            return null;
        };
        const dup_h = dupToTarget(src_h, tp.h) orelse {
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = RtHelpers.throwCodeError("Error", "ERR_OPERATION_FAILED", "Failed to duplicate socket handle");
            return null;
        };
        const hdr = encodeHeader(kind_socket, @intFromPtr(dup_h), half_open, is_unix, local_addr, remote_addr, &.{}, &.{}) orelse {
            revokeInTarget(tp.h, dup_h);
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = Flow.throwError("RangeError", "IPC handle metadata exceeds limit");
            return null;
        };
        const stopped_worker = if (!keep_open) stopSocketWorkerOnly(sock, src_h) else false;
        return .{ .header = hdr, .handle_col = handle_col, .handle_kind = kind_socket, .keep_open = keep_open, .dup_h = dup_h, .target_proc = tp.h, .owns_target_proc = tp.owned, .stopped_worker = stopped_worker };
    }
    fn prepareServerSend(handle_col: *Collection, keep_open: bool, target_pid: u32, cached_proc: ?WinHandle) ?Prepared {
        if (comptime !is_windows or !feat.net) unreachable;
        const srv = handle_col.data.net_server.?;
        if (!srv.f.listening or srv.f.closed or srv.net_server == null) {
            _ = RtHelpers.throwCodeError("Error", "ERR_SERVER_NOT_RUNNING", "Server is not running");
            return null;
        }
        const src_h = srv.net_server.?.socket.handle;
        const is_unix = srv.unix_path.len > 0;
        const tp = acquireTargetProc(target_pid, cached_proc) orelse {
            _ = RtHelpers.throwCodeError("Error", "ERR_IPC_CHANNEL_CLOSED", "Failed to access peer process for handle transfer");
            return null;
        };
        const dup_h = dupToTarget(src_h, tp.h) orelse {
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = RtHelpers.throwCodeError("Error", "ERR_OPERATION_FAILED", "Failed to duplicate server handle");
            return null;
        };
        const bound_opt: ?std.Io.net.IpAddress = if (is_unix) null else srv.bound_addr;
        const hdr = encodeHeader(kind_server, @intFromPtr(dup_h), srv.f.half_open, is_unix, bound_opt, null, srv.unix_path, srv.unix_fs_path) orelse {
            revokeInTarget(tp.h, dup_h);
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = Flow.throwError("RangeError", "IPC handle metadata exceeds limit");
            return null;
        };
        const stopped_accept = if (!keep_open) stopServerAcceptOnly(srv) else false;
        return .{ .header = hdr, .handle_col = handle_col, .handle_kind = kind_server, .keep_open = keep_open, .dup_h = dup_h, .target_proc = tp.h, .owns_target_proc = tp.owned, .stopped_accept = stopped_accept };
    }
    fn prepareSend(handle_col: *Collection, keep_open: bool, target_pid: u32, cached_proc: if (is_windows) ?WinHandle else void) ?Prepared {
        if (comptime !feat.net) {
            _ = .{ handle_col, keep_open, target_pid, cached_proc };
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HANDLE_TYPE", "This handle type can't be sent");
            return null;
        } else if (comptime !is_windows) {
            _ = .{ handle_col, keep_open, target_pid, cached_proc };
            _ = RtHelpers.throwCodeError("Error", "ERR_OPERATION_FAILED", "Handle passing over IPC is not yet supported on this platform");
            return null;
        } else return switch (handle_col.kind) {
            .net_socket => prepareSocketSend(handle_col, keep_open, target_pid, cached_proc),
            .net_server => prepareServerSend(handle_col, keep_open, target_pid, cached_proc),
            else => {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_HANDLE_TYPE", "This handle type can't be sent");
                return null;
            },
        };
    }

    fn commitSend(prep: *Prepared) void {
        RtHelpers.freeBytes(work_alloc, prep.header);
        prep.header = &.{};
        if (comptime is_windows) {
            if (prep.owns_target_proc) {
                _ = WinApi.CloseHandle(prep.target_proc);
                prep.owns_target_proc = false;
            }
        }
        if (comptime feat.net) {
            if (prep.keep_open) return;
            if (prep.handle_kind == kind_socket) {
                const sock = prep.handle_col.data.net_socket.?;
                sock.io_mutex.lockUncancelable(global_io);
                const old_stream = sock.stream;
                sock.stream = null;
                sock.connected = false;
                sock.io_mutex.unlock(global_io);
                sock.stopping.store(true, .release);
                if (old_stream) |s| s.close(global_io);
                sock.markClosed();
                sock.reader_done.store(true, .release);
                NetRuntime.addActive(&NetRuntime.active_sockets, prep.handle_col);
                netWakeLoop();
            } else if (prep.handle_kind == kind_server) {
                const srv = prep.handle_col.data.net_server.?;
                if (srv.net_server) |*ns| ns.deinit(global_io);
                srv.net_server = null;
                if (srv.unix_fs_path.len > 0) {
                    NetServerObj.work_alloc.free(srv.unix_fs_path);
                    srv.unix_fs_path = &.{};
                }
                srv.f = .{ .half_open = srv.f.half_open, .closed = true };
                NetRuntime.addActive(&NetRuntime.active_servers, prep.handle_col);
                netWakeLoop();
            }
        }
    }
    fn abortSend(prep: *Prepared) void {
        RtHelpers.freeBytes(work_alloc, prep.header);
        prep.header = &.{};
        if (comptime is_windows) {
            revokeInTarget(prep.target_proc, prep.dup_h);
            if (prep.owns_target_proc) {
                _ = WinApi.CloseHandle(prep.target_proc);
                prep.owns_target_proc = false;
            }
        }
        if (comptime feat.net) {
            if (prep.stopped_accept and prep.handle_kind == kind_server) {
                const srv = prep.handle_col.data.net_server.?;
                if (srv.net_server != null and !srv.f.closed and srv.accept_thread == null) {
                    srv.stopping.store(false, .release);
                    srv.accept_thread = std.Thread.spawn(.{}, NetServerObj.acceptWorker, .{srv}) catch @panic("thread spawn failed");
                }
            } else if (prep.stopped_worker and prep.handle_kind == kind_socket) {
                const sock = prep.handle_col.data.net_socket.?;
                if (sock.stream != null and !sock.f.destroyed and sock.worker_thread == null) {
                    inline for (.{ &sock.target_host, &sock.target_unix_path }) |p| {
                        RtHelpers.freeBytes(NetSocketObj.work_alloc, p.*);
                        p.* = &.{};
                    }
                    sock.stopping.store(false, .release);
                    sock.reader_done.store(false, .release);
                    sock.worker_thread = std.Thread.spawn(.{}, NetSocketObj.socketWorker, .{sock}) catch @panic("thread spawn failed");
                }
            }
        }
    }
    pub fn sendHandle(pipe: *NodeCpIpc.IpcPipe, f: *NodeCpIpc.StateFlags, json_bytes: []const u8, opts: SendOpts, target_pid: u32, target_proc: if (is_windows) ?WinHandle else void) V {
        var prep = prepareSend(opts.handle.?, opts.keep_open, target_pid, target_proc) orelse return .undef;
        if (prep.header.len + json_bytes.len > NodeCpIpc.max_frame_len) {
            abortSend(&prep);
            return Flow.throwError("RangeError", "IPC message exceeds maximum frame size");
        }
        pipe.w_mtx.lockUncancelable(global_io);
        const ok = if (pipe.out_h) |h| NodeCpIpc.writeFrame(h, prep.header, json_bytes, true) else false;
        pipe.w_mtx.unlock(global_io);
        if (ok) commitSend(&prep) else abortSend(&prep);
        return NodeCpIpc.finishSend(ok, f, opts.cb);
    }

    fn adoptSocket(dup_h: WinHandle, meta: DecodedMeta) V {
        if (comptime !is_windows or !feat.net) unreachable;
        const stream: std.Io.net.Stream = .{ .socket = .{ .handle = dup_h, .address = meta.addr1 orelse .{ .ip4 = .loopback(0) } } };
        const sock = allocator.create(NetSocketObj) catch @panic("out of memory");
        sock.* = .{ .f = .{ .half_open = meta.half_open, .has_conn = true, .readable = true, .writable = true, .is_unix = meta.is_unix }, .remote_addr = meta.addr1, .local_addr = meta.addr0, .stream = stream, .connected = true };
        NetRuntime.all_sockets.append(allocator, sock) catch @panic("out of memory");
        const sock_v = Collection.makeNetSocket(sock);
        NetRuntime.addActive(&NetRuntime.active_sockets, sock_v.asCol());
        return sock_v;
    }
    fn adoptServer(dup_h: WinHandle, meta: DecodedMeta) V {
        if (comptime !is_windows or !feat.net) unreachable;
        const bound: std.Io.net.IpAddress = meta.addr0 orelse .{ .ip4 = .loopback(0) };
        const net_srv: std.Io.net.Server = .{
            .socket = .{ .handle = dup_h, .address = bound },
            .options = if (std.Io.net.Server.AcceptOptions != void) .{ .mode = .stream, .protocol = if (meta.is_unix) null else .tcp } else {},
        };
        const srv = allocator.create(NetServerObj) catch @panic("out of memory");
        srv.* = .{ .f = .{ .half_open = meta.half_open, .listening = true }, .bound_addr = bound, .unix_path = RtHelpers.dupeBytes(allocator, meta.unix_path), .unix_fs_path = RtHelpers.dupeBytes(NetServerObj.work_alloc, meta.unix_fs_path), .net_server = net_srv };
        NetRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");
        const srv_v = Collection.makeNetServer(srv);
        NetRuntime.addActive(&NetRuntime.active_servers, srv_v.asCol());
        return srv_v;
    }
    pub fn decodeAndAdopt(raw: []const u8) ?Adopted {
        const meta = decodeWire(raw) orelse return null;
        if (comptime !is_windows or !feat.net) {
            closeRawHandle(meta.raw_h);
            return null;
        }
        if (comptime !feat.json) fail("child_process IPC requires JSON runtime");
        if (meta.raw_h == 0) return null;
        const msg_v = JsonBuiltin.parse(&.{RtHelpers.makeStr(meta.json_bytes)});
        if (pending != null) {
            msg_v.drop();
            closeRawHandle(meta.raw_h);
            return null;
        }
        const dup_h: std.os.windows.HANDLE = @ptrFromInt(@as(usize, @intCast(meta.raw_h)));
        const handle_v = if (meta.kind == kind_socket) adoptSocket(dup_h, meta) else if (meta.kind == kind_server) adoptServer(dup_h, meta) else {
            msg_v.drop();
            closeRawHandle(meta.raw_h);
            return null;
        };
        return .{ .msg = msg_v, .handle = handle_v };
    }
    pub fn startAdopted(handle_v: V) void {
        if (comptime feat.net) {
            if (!handle_v.isCol()) return;
            if (handle_v.asCol().kind == .net_socket) {
                const sock = handle_v.asCol().data.net_socket.?;
                if (pending != null or sock.f.destroyed or sock.stream == null) {
                    sock.reader_done.store(true, .release);
                } else if (sock.worker_thread == null) {
                    sock.worker_thread = std.Thread.spawn(.{}, NetSocketObj.socketWorker, .{sock}) catch @panic("thread spawn failed");
                }
            } else if (handle_v.asCol().kind == .net_server) {
                const srv = handle_v.asCol().data.net_server.?;
                if (pending == null and srv.f.listening and !srv.f.closed and srv.net_server != null and srv.accept_thread == null) {
                    srv.accept_thread = std.Thread.spawn(.{}, NetServerObj.acceptWorker, .{srv}) catch @panic("thread spawn failed");
                }
            }
        }
    }
};
