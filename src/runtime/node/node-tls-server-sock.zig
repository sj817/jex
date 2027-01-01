// TLS server socket wrapper and method bindings for node:tls.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeTlsServer = _zls.NodeTlsServer;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const TlsServerSock = struct {
    const TlsConn = NodeTlsServer.TlsConn;
    const SockOp = NodeTlsServer.SockOp;
    const Bio = NodeTlsServer.Bio;
    const findConn = NodeTlsServer.findConn;

    const sock_ev_names = NodeTlsServer.sock_ev_names;
    const sock_specs = NodeTlsServer.sock_specs;

    fn sockWriteEnd(co: ?*TlsConn, receiver: V, args: []const V, comptime is_end: bool) V {
        if (co == null or co.?.f.write_ended or co.?.f.destroyed) {
            if (is_end) return receiver.read();
            return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
        }
        const c = co.?;
        const w = RtHelpers.parseWriteArgs(args, is_end);
        var buf: std.ArrayList(u8) = .empty;

        defer buf.deinit(allocator);

        if (comptime feat.binary) {
            if (BinaryViews.extractBytes(w.chunk)) |raw| buf.appendSlice(allocator, raw) catch
                @panic("out of memory") else if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
        } else if (w.chunk.isStr()) {
            buf.appendSlice(allocator, w.chunk.asStr().bytes) catch @panic("out of memory");
        }

        if (is_end) c.f.write_ended = true;
        c.bio.mutex.lockUncancelable(global_io);
        if (buf.items.len > 0) {
            c.tx_queue.appendSlice(Bio.work_alloc, buf.items) catch @panic("out of memory");
        }

        if (is_end) c.bio.f.want_end = true;
        c.bio.cond.signal(global_io);
        c.bio.mutex.unlock(global_io);
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);

        if (is_end) {
            return receiver.read();
        } else {
            return boolean(true);
        }
    }

    fn SockFn(comptime op: SockOp) type {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                const co = findConn(frame);
                if (comptime op == .write or op == .end) {
                    return sockWriteEnd(co, frame.receiver, frame.args, comptime op == .end);
                }
                if (comptime op == .proto) {
                    if (co) |c| {
                        if (!c.f.destroyed and c.protocol.len > 0) {
                            return RtHelpers.makeStr(c.protocol);
                        }
                    }
                    return .nil;
                }
                if (comptime op == .addr) {
                    if (co) |c| return Bio.addrObj(c.srv.bound_addr);
                    return Collection.make(false, &.{});
                }
                const c = co orelse return frame.receiver.read();
                if (comptime op == .destroy) {
                    if (!c.f.destroyed) {
                        c.f = .{
                            .emitted = c.f.emitted,
                            .write_ended = true,
                            .destroyed = true,
                            .end_emitted = c.f.end_emitted,
                        };
                        if (!Builtins.arg(frame.args, 0).isUndef() and !Builtins.arg(frame.args, 0).isNil()) {
                            c.pending_err.replace(frame.args[0].read());
                        }
                        c.bio.requestStop();
                    }
                } else if (comptime op == .set_enc) {
                    if (comptime feat.binary) {
                        const a0 = Builtins.arg(frame.args, 0);
                        if (a0.isUndef() or a0.isNil()) {
                            c.encoding = null;
                        } else {
                            c.encoding = BufferBuiltin.parseEncoding(frame.args[0]) orelse
                                return Flow.throwError("TypeError", "Unknown encoding");
                        }
                    }
                } else {
                    const out = Bio.applyEvOp(
                        comptime @field(Bio.SrvOp, @tagName(op)),
                        frame.receiver,
                        frame.args,
                        &sock_ev_names,
                        &c.listeners,
                    );
                    if (pending == null and
                        (comptime op == .on or op == .once) and
                        Bio.eq(u8, frame.args[0].asStr().bytes, "data") and
                        c.flushData())
                    {}
                    return out;
                }
                return frame.receiver.read();
            }
        };
    }

    fn makeSocketObject(conn: *TlsConn) V {
        var rbuf: [64]u8 = undefined;
        var pairs: [38]V = undefined;
        pairs[0..14].* = .{
            str("\x00tag"),
            str("TlsServerSocket"),
            str("\x00id"),
            num(@floatFromInt(conn.id)),
            str("encrypted"),
            boolean(true),
            str("authorized"),
            boolean(false),
            str("alpnProtocol"),
            if (conn.alpn.len > 0) RtHelpers.makeStr(conn.alpn) else boolean(false),
            str("remoteAddress"),
            RtHelpers.makeStr(Bio.fmtIp(conn.remote_addr, &rbuf)),
            str("remotePort"),
            num(@floatFromInt(conn.remote_addr.getPort())),
        };
        inline for (sock_specs, 0..) |sp, i| pairs[14 + i * 2 ..][0..2].* =
            .{ str(sp[0]), Callable.make(SockFn(sp[1]).call, sp[2], 0x5453_0020 + i, &.{}) };
        return Collection.make(false, &pairs);
    }
};
