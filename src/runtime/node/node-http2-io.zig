// Native node:http2 IO core, connection state, and worker lifecycle.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const EventLoop = _zls.EventLoop;
const NodeHttp2Codec = _zls.NodeHttp2Codec;
const NodeHttp2IoCbs = _zls.NodeHttp2IoCbs;
const NodeHttp2IoCore = _zls.NodeHttp2IoCore;
const RtHelpers = _zls.RtHelpers;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeHttp2Io = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;
    const work_alloc = std.heap.smp_allocator;
    const HdrPair = NodeHttp2Codec.HdrPair;
    const poll_timeout_ms: i32 = 5;
    const empty_byte: [1]u8 = .{0};

    const JexH2Header =
        extern struct { name: [*]const u8, name_len: usize, value: [*]const u8, value_len: usize };

    const JexH2Callbacks = extern struct {
        on_header: ?*const fn (?*anyopaque, i32, [*]const u8, usize, [*]const u8, usize) callconv(.c) void,
        on_headers_done: ?*const fn (?*anyopaque, i32, c_int) callconv(.c) void,
        on_data: ?*const fn (?*anyopaque, i32, [*]const u8, usize) callconv(.c) void,
        on_end_stream: ?*const fn (?*anyopaque, i32) callconv(.c) void,
        on_close: ?*const fn (?*anyopaque, i32, u32) callconv(.c) void,
        on_goaway: ?*const fn (?*anyopaque, i32, u32) callconv(.c) void,
        on_push_promise: ?*const fn (?*anyopaque, i32, i32) callconv(.c) void,
        on_settings: ?*const fn (?*anyopaque, c_int) callconv(.c) void,
    };
    const JexTlsSendFn = *const fn (?*anyopaque, [*]const u8, usize) callconv(.c) c_int;
    const JexTlsRecvFn = *const fn (?*anyopaque, [*]u8, usize) callconv(.c) c_int;

    extern "c" fn jex_h2_free(p: ?*anyopaque) void;
    extern "c" fn jex_h2_session_new(
        is_server: c_int,
        enable_push: c_int,
        cbs: *const JexH2Callbacks,
        user_data: ?*anyopaque,
    ) ?*anyopaque;
    extern "c" fn jex_h2_session_free(ptr: ?*anyopaque) void;
    extern "c" fn jex_h2_session_recv(ptr: *anyopaque, data: [*]const u8, len: usize) i64;
    extern "c" fn jex_h2_session_take_out(ptr: *anyopaque, out_ptr: *?[*]u8, out_len: *usize) c_int;
    extern "c" fn jex_h2_submit_request(
        ptr: *anyopaque,
        hdrs: [*]const JexH2Header,
        nhdrs: usize,
        end_stream: c_int,
    ) i32;
    extern "c" fn jex_h2_submit_response(
        ptr: *anyopaque,
        stream_id: i32,
        hdrs: [*]const JexH2Header,
        nhdrs: usize,
        end_stream: c_int,
    ) c_int;
    extern "c" fn jex_h2_submit_push_promise(
        ptr: *anyopaque,
        stream_id: i32,
        hdrs: [*]const JexH2Header,
        nhdrs: usize,
    ) i32;
    extern "c" fn jex_h2_remote_push_enabled(ptr: *anyopaque) c_int;
    extern "c" fn jex_h2_stream_write(
        ptr: *anyopaque,
        stream_id: i32,
        data: [*]const u8,
        len: usize,
        end_stream: c_int,
    ) c_int;
    extern "c" fn jex_h2_submit_rst_stream(ptr: *anyopaque, stream_id: i32, error_code: u32) c_int;
    extern "c" fn jex_h2_submit_goaway(ptr: *anyopaque, error_code: u32) c_int;
    extern "c" fn jex_h2_session_want_io(ptr: *anyopaque) c_int;

    extern "c" fn jex_tls_srv_cfg_new(
        cert_pem: [*]const u8,
        cert_len: usize,
        key_pem: [*]const u8,
        key_len: usize,
        alpn_csv: ?[*:0]const u8,
    ) ?*anyopaque;
    extern "c" fn jex_tls_cli_cfg_new(
        ca_pem: ?[*]const u8,
        ca_len: usize,
        verify_peer: c_int,
        alpn_csv: ?[*:0]const u8,
    ) ?*anyopaque;
    extern "c" fn jex_tls_cfg_free(ptr: ?*anyopaque) void;
    extern "c" fn jex_tls_conn_new(
        cfg_ptr: *anyopaque,
        sni_host: ?[*:0]const u8,
        send_fn: JexTlsSendFn,
        recv_fn: JexTlsRecvFn,
        io_ctx: ?*anyopaque,
    ) ?*anyopaque;
    extern "c" fn jex_tls_conn_handshake(ptr: *anyopaque) c_int;
    extern "c" fn jex_tls_conn_read_once(ptr: *anyopaque, buf: [*]u8, len: usize) c_int;
    extern "c" fn jex_tls_conn_pending(ptr: ?*anyopaque) usize;
    extern "c" fn jex_tls_conn_write(ptr: *anyopaque, buf: [*]const u8, len: usize) c_int;
    extern "c" fn jex_tls_conn_close(ptr: ?*anyopaque) void;
    extern "c" fn jex_tls_conn_alpn(ptr: ?*anyopaque) ?[*:0]const u8;
    extern "c" fn jex_tls_conn_free(ptr: ?*anyopaque) void;

    const CmdKind = enum { req, resp, push_promise, write, rst, goaway, close };

    const EvKind =
        enum {
            connected,
            headers,
            data,
            end_stream,
            stream_close,
            goaway,
            push_promise,
            push_result,
            remote_settings,
            err,
            sess_close,
        };

    const SidMapRow = struct { local_id: i32, real_id: i32 };

    const PendingHdrGroup = struct { stream_id: i32, items: std.ArrayList(HdrPair) = .empty };
    const WinEvHandle = if (builtin.os.tag == .windows)
        ?std.os.windows.HANDLE
    else
        void;

    fn wakeLoop() void {
        if (comptime @hasDecl(EventLoop, "wake")) EventLoop.wake();
    }

    fn freePayload(hdrs: []HdrPair, data: []u8) void {
        NodeHttp2Codec.freePairs(work_alloc, hdrs);
        RtHelpers.freeBytes(work_alloc, data);
    }

    fn takeList(comptime T: type, mtx: *std.Io.Mutex, list: *std.ArrayList(T)) std.ArrayList(T) {
        mtx.lockUncancelable(global_io);
        const batch = list.*;
        list.* = .empty;
        mtx.unlock(global_io);
        return batch;
    }

    fn pushList(comptime T: type, mtx: *std.Io.Mutex, list: *std.ArrayList(T), item: T) void {
        mtx.lockUncancelable(global_io);
        defer mtx.unlock(global_io);
        list.append(work_alloc, item) catch @panic("out of memory");
    }

    const Cmd = struct {
        kind: CmdKind,
        local_id: i32 = 0,
        headers: []HdrPair = &.{},
        data: []u8 = &.{},
        end_stream: bool = false,
        code: u32 = 0,
    };

    const Ev = struct {
        kind: EvKind,
        stream_id: i32 = 0,
        headers: []HdrPair = &.{},
        data: []u8 = &.{},
        end_stream: bool = false,
        code: u32 = 0,
        last_sid: i32 = 0,
    };

    const SharedTlsCfg = struct {
        ptr: *anyopaque,
        refs: std.atomic.Value(u32) = .init(1),
        fn create(ptr: *anyopaque) *SharedTlsCfg {
            const self = work_alloc.create(SharedTlsCfg) catch @panic("out of memory");
            self.* = .{ .ptr = ptr };
            return self;
        }

        fn retain(self: *SharedTlsCfg) *SharedTlsCfg {
            _ = self.refs.fetchAdd(1, .acq_rel);
            return self;
        }

        fn release(self: *SharedTlsCfg) void {
            if (self.refs.fetchSub(1, .acq_rel) != 1) return;
            jex_tls_cfg_free(self.ptr);
            work_alloc.destroy(self);
        }
    };

    const ConnCore = NodeHttp2IoCore.ConnCore;

    const onHeaderCb = NodeHttp2IoCbs.onHeaderCb;
    const onHeadersDoneCb = NodeHttp2IoCbs.onHeadersDoneCb;
    const onDataCb = NodeHttp2IoCbs.onDataCb;
    const onEndStreamCb = NodeHttp2IoCbs.onEndStreamCb;
    const onCloseCb = NodeHttp2IoCbs.onCloseCb;
    const onGoawayCb = NodeHttp2IoCbs.onGoawayCb;
    const onPushPromiseCb = NodeHttp2IoCbs.onPushPromiseCb;
    const onSettingsCb = NodeHttp2IoCbs.onSettingsCb;
    const tlsSendCb = NodeHttp2IoCbs.tlsSendCb;
    const tlsRecvCb = NodeHttp2IoCbs.tlsRecvCb;
    const AcceptCore = NodeHttp2IoCbs.AcceptCore;
    const writeTcp = NodeHttp2IoCbs.writeTcp;
    const tcpRecvTimed = NodeHttp2IoCbs.tcpRecvTimed;
    const resolveHost = NodeHttp2IoCbs.resolveHost;
    const wakeLoopback = NodeHttp2IoCbs.wakeLoopback;
    const formatIp = NodeHttp2IoCbs.formatIp;
};
