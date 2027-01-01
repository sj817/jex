// Native node:child_process IPC socket/server handle send preparation (NodeCpHandlePrep).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NodeCpHandle = _zls.NodeCpHandle;
const RtHelpers = _zls.RtHelpers;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeCpHandlePrep = struct {
    const is_windows = NodeCpHandle.is_windows;
    const WinHandle = NodeCpHandle.WinHandle;
    const WinApi = NodeCpHandle.WinApi;
    const Prepared = NodeCpHandle.Prepared;
    const kind_socket = NodeCpHandle.kind_socket;
    const kind_server = NodeCpHandle.kind_server;
    const acquireTargetProc = NodeCpHandle.acquireTargetProc;
    const dupToTarget = NodeCpHandle.dupToTarget;
    const revokeInTarget = NodeCpHandle.revokeInTarget;
    const encodeHeader = NodeCpHandle.encodeHeader;
    const stopSocketWorkerOnly = NodeCpHandle.stopSocketWorkerOnly;
    const stopServerAcceptOnly = NodeCpHandle.stopServerAcceptOnly;

    fn prepareSocketSend(
        handle_col: *Collection,
        keep_open: bool,
        target_pid: u32,
        cached_proc: ?WinHandle,
    ) ?Prepared {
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
            _ = RtHelpers.throwCodeError(
                "Error",
                "ERR_IPC_CHANNEL_CLOSED",
                "Failed to access peer process for handle transfer",
            );
            return null;
        };

        const dup_h = dupToTarget(src_h, tp.h) orelse {
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = RtHelpers.throwCodeError(
                "Error",
                "ERR_OPERATION_FAILED",
                "Failed to duplicate socket handle",
            );
            return null;
        };

        const hdr = encodeHeader(
            kind_socket,
            @intFromPtr(dup_h),
            half_open,
            is_unix,
            local_addr,
            remote_addr,
            &.{},
            &.{},
        ) orelse {
            revokeInTarget(tp.h, dup_h);
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = Flow.throwError("RangeError", "IPC handle metadata exceeds limit");
            return null;
        };

        const stopped_worker = if (!keep_open)
            stopSocketWorkerOnly(sock, src_h)
        else
            false;

        return .{
            .header = hdr,
            .handle_col = handle_col,
            .handle_kind = kind_socket,
            .keep_open = keep_open,
            .dup_h = dup_h,
            .target_proc = tp.h,
            .owns_target_proc = tp.owned,
            .stopped_worker = stopped_worker,
        };
    }

    fn prepareServerSend(
        handle_col: *Collection,
        keep_open: bool,
        target_pid: u32,
        cached_proc: ?WinHandle,
    ) ?Prepared {
        if (comptime !is_windows or !feat.net) unreachable;
        const srv = handle_col.data.net_server.?;
        if (!srv.f.listening or srv.f.closed or srv.net_server == null) {
            _ = RtHelpers.throwCodeError("Error", "ERR_SERVER_NOT_RUNNING", "Server is not running");
            return null;
        }

        const src_h = srv.net_server.?.socket.handle;
        const is_unix = srv.unix_path.len > 0;
        const tp = acquireTargetProc(target_pid, cached_proc) orelse {
            _ = RtHelpers.throwCodeError(
                "Error",
                "ERR_IPC_CHANNEL_CLOSED",
                "Failed to access peer process for handle transfer",
            );
            return null;
        };

        const dup_h = dupToTarget(src_h, tp.h) orelse {
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = RtHelpers.throwCodeError(
                "Error",
                "ERR_OPERATION_FAILED",
                "Failed to duplicate server handle",
            );
            return null;
        };

        const bound_opt: ?std.Io.net.IpAddress = if (is_unix)
            null
        else
            srv.bound_addr;
        const hdr = encodeHeader(
            kind_server,
            @intFromPtr(dup_h),
            srv.f.half_open,
            is_unix,
            bound_opt,
            null,
            srv.unix_path,
            srv.unix_fs_path,
        ) orelse {
            revokeInTarget(tp.h, dup_h);
            if (tp.owned) _ = WinApi.CloseHandle(tp.h);
            _ = Flow.throwError("RangeError", "IPC handle metadata exceeds limit");
            return null;
        };

        const stopped_accept = if (!keep_open) stopServerAcceptOnly(srv) else false;

        return .{
            .header = hdr,
            .handle_col = handle_col,
            .handle_kind = kind_server,
            .keep_open = keep_open,
            .dup_h = dup_h,
            .target_proc = tp.h,
            .owns_target_proc = tp.owned,
            .stopped_accept = stopped_accept,
        };
    }
};
