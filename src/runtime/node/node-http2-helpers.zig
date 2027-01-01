// Native node:http2 helper functions (NodeHttp2Helpers).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeHttp2Codec = _zls.NodeHttp2Codec;
const NodeHttp2Io = _zls.NodeHttp2Io;
const RtHelpers = _zls.RtHelpers;
const TlsRuntime = _zls.TlsRuntime;
const V = _zls.V;
const formatIp = _zls.formatIp;
const makeAddrObj = _zls.makeAddrObj;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeHttp2Helpers = struct {
    const eq = std.mem.eql;

    const PushArgs = struct { hdrs: V, opts: V, cb: V };

    const PendingPush = struct { req_id: i32, cb: V, headers_v: V, end_stream: bool };

    fn clearPendingPushes(list: *std.ArrayList(PendingPush)) void {
        for (list.items) |p| {
            p.cb.drop();
            p.headers_v.drop();
        }
        list.clearAndFree(allocator);
    }

    fn saveReqMeta(pairs: []const NodeHttp2Codec.HdrPair, authority: *[]u8, scheme: *[]u8) void {
        for (pairs) |p| {
            if (eq(u8, p.name, ":authority")) {
                RtHelpers.replaceStr(authority, p.value);
            } else if (eq(u8, p.name, "host") and authority.len == 0) {
                RtHelpers.replaceStr(authority, p.value);
            } else if (eq(u8, p.name, ":scheme")) {
                RtHelpers.replaceStr(scheme, p.value);
            }
        }
    }

    fn flushBuffered(
        buffered: *std.ArrayList([]u8),
        encoding: ?BufferEncoding,
        data_l: *NetEventList,
        end_l: *NetEventList,
        remote_ended: bool,
        end_emitted: *bool,
    ) void {
        while (buffered.items.len > 0 and pending == null and data_l.items.items.len > 0) {
            const raw = buffered.orderedRemove(0);
            const chunk_v = if (encoding) |enc| blk: {
                defer allocator.free(raw);
                break :blk BufferBuiltin.decodeBytes(raw, enc);
            } else BufferBuiltin.makeFromRaw(raw, true);
            defer chunk_v.drop();
            emitEv(data_l, &.{chunk_v});
        }
        if (pending == null and remote_ended and !end_emitted.* and buffered.items.len == 0) {
            end_emitted.* = true;
            emitEv(end_l, &.{});
        }
    }

    fn invokePushCb(cb: V, ps_obj: ?V, headers_v: V, err_code: u32) void {
        if (ps_obj) |obj| {
            var args = [3]V{ .nil, obj.read(), headers_v.read() };
            cb.asCall().call(&args).drop();
        } else {
            var args = [1]V{makeErrObj(pushErrCode(err_code), "Failed to initiate HTTP/2 push stream")};
            cb.asCall().call(&args).drop();
        }
        if (comptime feat.async_rt) {
            if (pending == null) {
                Microtasks.drainTick();
            }
        }
    }

    fn emitGoaway(list: *NetEventList, code: u32, last_sid: i32) void {
        const opq = BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true);
        defer opq.drop();
        emitEv(list, &.{ num(@floatFromInt(code)), num(@floatFromInt(last_sid)), opq });
    }

    fn emitStreamCloseEvents(
        listeners: []NetEventList,
        remote_ended: bool,
        local_rst: bool,
        code: u32,
    ) void {
        if (pending == null and !remote_ended and code != 0) emitEv(&listeners[5], &.{});
        if (pending == null and code != 0 and !local_rst and listeners[4].items.items.len > 0) {
            const ev = makeErrObj("ERR_HTTP2_STREAM_ERROR", "Stream closed with error code");
            defer ev.drop();
            emitEv(&listeners[4], &.{ev});
        }
        if (pending == null) emitEv(&listeners[3], &.{});
    }

    fn emitCompatReq(
        req_l: *NetEventList,
        st_id: u64,
        st_obj: V,
        headers_v: V,
        on_v: V,
        once_v: V,
        off_v: V,
        enc_v: V,
        wh_v: V,
        w_v: V,
        end_v: V,
    ) void {
        if (req_l.items.items.len == 0 or pending != null) return;
        const req_v = Collection.make(false, &.{
            str("\x00tag"),     str("Http2Stream"), str("\x00id"),         num(@floatFromInt(st_id)),
            str("httpVersion"), str("2.0"),         str("method"),
            if (headers_v.asCol().lookup(":method")) |sl|
                sl.read()
            else
                str("GET"),
            str("url"),
            if (headers_v.asCol().lookup(":path")) |sl|
                sl.read()
            else
                str("/"),
            str("headers"),     headers_v.read(),   str("stream"),         st_obj.read(),
            str("setEncoding"), enc_v,              str("on"),             on_v,
            str("once"),        once_v,             str("addListener"),    on_v,
            str("off"),         off_v,              str("removeListener"), off_v,
        });
        defer req_v.drop();
        const res_v = Collection.make(false, &.{
            str("\x00tag"), str("Http2Stream"), str("\x00id"),    num(@floatFromInt(st_id)),
            str("stream"),  st_obj.read(),      str("writeHead"), wh_v,
            str("write"),   w_v,                str("end"),       end_v,
        });
        defer res_v.drop();
        emitEv(req_l, &.{ req_v, res_v });
    }

    fn parseU32Arg(v: V) u32 {
        if (v.isNum() and std.math.isFinite(v.asNum()) and v.asNum() >= 0) {
            return @intFromFloat(@trunc(v.asNum()));
        }
        return 0;
    }

    fn optEndStream(opts: V, def: bool) bool {
        if (opts.isCol() and opts.asCol().kind == .object) {
            if (opts.asCol().lookup("endStream")) |sl| {
                if (!sl.*.isUndef()) {
                    return sl.truthy();
                }
            }
        }
        return def;
    }

    fn addCloseCb(list: *NetEventList, cb: V, done: bool) void {
        if (!cb.isCall()) return;
        if (done) RtHelpers.scheduleCallback(cb, null) else list.add(cb, true);
    }

    fn makeErrObj(code: []const u8, msg: []const u8) V {
        const ev = Collection.make(
            false,
            &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg), str("code"), str(code) },
        );
        ev.asCol().is_error = true;
        return ev;
    }

    fn emitEv(list: *NetEventList, borrowed: []const V) void {
        if (list.items.items.len == 0) return;
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        var i: usize = 0;
        while (i < list.items.items.len) {
            snap.append(allocator, list.items.items[i].cb.read()) catch @panic("out of memory");
            if (list.items.items[i].once) {
                list.items.orderedRemove(i).cb.drop();
            } else {
                i += 1;
            }
        }
        for (snap.items) |cb| {
            if (pending != null) return;
            var owned: [4]V = undefined;
            for (borrowed, 0..) |v, k| owned[k] = v.read();
            cb.asCall().call(owned[0..borrowed.len]).drop();
            if (comptime feat.async_rt) {
                if (pending == null) {
                    Microtasks.drainTick();
                }
            }
        }
    }

    fn appendWriteChunk(buf: *std.ArrayList(u8), chunk: V, enc: V) bool {
        if (!chunk.isStr())
            if (NodeHttp2Codec.extractBytesVal(chunk)) |raw| {
                buf.appendSlice(allocator, raw) catch @panic("out of memory");
                return true;
            };
        return RtHelpers.appendChunk(buf, chunk, enc);
    }

    fn failNull(comptime T: type, kind: []const u8, code: []const u8, msg: []const u8) ?T {
        _ = RtHelpers.throwCodeError(kind, code, msg);
        return null;
    }

    fn parsePushArgs(args: []const V) ?PushArgs {
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        const has_opts = !a1.isCall();
        const opts = if (has_opts) a1 else V.undef;
        const cb = if (has_opts) Builtins.arg(args, 2) else a1;
        if (!cb.isCall()) {
            return failNull(
                PushArgs,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        if (!opts.isUndef() and !opts.isNil() and (!opts.isCol() or opts.asCol().kind != .object))
            return failNull(
                PushArgs,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        if (!a0.isCol() or a0.asCol().kind != .object)
            return failNull(
                PushArgs,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"headers\" argument must be of type object",
            );
        return .{ .hdrs = a0, .opts = opts, .cb = cb };
    }

    fn pushErrCode(code: u32) []const u8 {
        return switch (code) {
            509 => "ERR_HTTP2_OUT_OF_STREAMS",
            510 => "ERR_HTTP2_INVALID_STREAM",
            528 => "ERR_HTTP2_PUSH_DISABLED",
            else => "ERR_HTTP2_ERROR",
        };
    }

    fn openServerTlsCfg(opts_v: V) ?*NodeHttp2Io.SharedTlsCfg {
        const T = *NodeHttp2Io.SharedTlsCfg;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return failNull(
                T,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        const key_sl = opts_v.asCol().lookup("key") orelse return failNull(
            T,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Missing TLS key option",
        );
        const cert_sl = opts_v.asCol().lookup("cert") orelse return failNull(
            T,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Missing TLS cert option",
        );
        const key_b = NodeHttp2Codec.extractBytesVal(key_sl.*) orelse return failNull(
            T,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Invalid TLS key option",
        );
        const cert_b = NodeHttp2Codec.extractBytesVal(cert_sl.*) orelse return failNull(
            T,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Invalid TLS cert option",
        );
        if (key_b.len == 0 or cert_b.len == 0) {
            return failNull(T, "Error", "ERR_TLS_CERT_ALTNAME_INVALID", "Empty TLS key or cert");
        }
        const raw = NodeHttp2Io.jex_tls_srv_cfg_new(cert_b.ptr, cert_b.len, key_b.ptr, key_b.len, "h2") orelse
            return failNull(
                T,
                "Error",
                "ERR_HTTP2_ERROR",
                "Failed to initialize HTTP/2 TLS server config",
            );
        return NodeHttp2Io.SharedTlsCfg.create(raw);
    }

    fn openClientTlsCfg(copts: *const NodeHttp2Codec.ConnectOpts) ?*NodeHttp2Io.SharedTlsCfg {
        var ca_pem: []const u8 = copts.ca_pem;
        if (ca_pem.len == 0 and copts.reject_unauth and feat.tls) {
            ca_pem = TlsRuntime.rootCertsPem();
        }
        const raw = NodeHttp2Io.jex_tls_cli_cfg_new(
            if (ca_pem.len > 0) ca_pem.ptr else null,
            ca_pem.len,
            if (copts.reject_unauth) 1 else 0,
            "h2",
        ) orelse return failNull(
            *NodeHttp2Io.SharedTlsCfg,
            "Error",
            "ERR_HTTP2_ERROR",
            "Failed to initialize HTTP/2 TLS client config",
        );
        return NodeHttp2Io.SharedTlsCfg.create(raw);
    }

    fn makeAddrObj(addr: std.Io.net.IpAddress) V {
        var buf: [64]u8 = undefined;
        const fam: []const u8 = if (addr == .ip4) "IPv4" else "IPv6";
        return Collection.make(
            false,
            &.{
                str("address"), RtHelpers.makeStr(NodeHttp2Io.formatIp(addr, &buf)),
                str("family"),  str(fam),
                str("port"),    num(@floatFromInt(addr.getPort())),
            },
        );
    }

    fn startAccept(
        args: []const V,
        err_list: *NetEventList,
        listen_list: *NetEventList,
    ) ?*NodeHttp2Io.AcceptCore {
        const T = *NodeHttp2Io.AcceptCore;
        const spec = RtHelpers.parseListenArgs(args) orelse return null;
        const addr = NodeHttp2Io.resolveHost(spec.host, spec.port) catch return failNull(
            T,
            "Error",
            "EADDRNOTAVAIL",
            "Invalid listen host",
        );
        const net_srv = addr.listen(global_io, .{ .reuse_address = true }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse)
                "EADDRINUSE"
            else
                "EADDRNOTAVAIL";
            if (err_list.items.items.len == 0) {
                return failNull(T, "Error", code, "Failed to listen on address");
            }
            const ev = makeErrObj(code, "Failed to listen on address");
            defer ev.drop();
            for (err_list.items.items) |it| RtHelpers.scheduleCallback(it.cb, ev);
            return null;
        };
        const ac = NodeHttp2Io.work_alloc.create(NodeHttp2Io.AcceptCore) catch @panic("out of memory");
        ac.* = .{ .bound_addr = net_srv.socket.address, .net_server = net_srv };
        ac.accept_thread = std.Thread.spawn(
            .{},
            NodeHttp2Io.AcceptCore.worker,
            .{ac},
        ) catch @panic("thread spawn failed");
        if (spec.cb) |cb| listen_list.add(cb, true);
        return ac;
    }
};
