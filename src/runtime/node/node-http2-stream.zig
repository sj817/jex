// Native node:http2 state, server/session/stream wrappers, and push helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeHttp2 = _zls.NodeHttp2;
const NodeHttp2Codec = _zls.NodeHttp2Codec;
const NodeHttp2Helpers = _zls.NodeHttp2Helpers;
const NodeHttp2Io = _zls.NodeHttp2Io;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeHttp2Stream = struct {
    const eq = std.mem.eql;

    const H2Io = NodeHttp2Io;

    const StreamState = NodeHttp2.StreamState;
    const StAct = NodeHttp2.StAct;
    const isPushAllowed = NodeHttp2.isPushAllowed;
    const addEvMethods = NodeHttp2.addEvMethods;
    const findById = NodeHttp2.findById;
    const requireTarget = NodeHttp2.requireTarget;
    const meth = NodeHttp2.meth;
    const SessionState = NodeHttp2.SessionState;
    const makeSessionObj = NodeHttp2.makeSessionObj;
    const FieldGet = NodeHttp2.FieldGet;
    const sessionCore = NodeHttp2.sessionCore;
    const sessions = &NodeHttp2.sessions;

    const H2Help = NodeHttp2Helpers;

    const Codec = NodeHttp2Codec;

    const work_alloc = std.heap.smp_allocator;

    fn doPushStream(st: *StreamState, args: []const V) V {
        if (!isPushAllowed(st)) {
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_HTTP2_PUSH_DISABLED",
                "HTTP/2 client has disabled pushed streams",
            );
        }
        if (@mod(st.stream_id, 2) == 0) {
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_HTTP2_NESTED_PUSH",
                "Attempted to initiate a push stream from within a push stream",
            );
        }
        const pa = H2Help.parsePushArgs(args) orelse return .undef;

        const sess = findById(SessionState, sessions.items, st.sess_id) orelse
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_HTTP2_INVALID_SESSION",
                "The session has been destroyed",
            );

        const core = sess.core orelse return RtHelpers.throwCodeError(
            "Error",
            "ERR_HTTP2_INVALID_SESSION",
            "The session has been destroyed",
        );

        var mbuf: [16]u8 = undefined;

        var mlen: usize = 0;

        const def_scheme = if (st.scheme.len > 0)
            st.scheme
        else if (sess.f.is_tls) "https" else "http";

        const def_auth = if (st.authority.len > 0) st.authority else sess.authority;

        const pairs = Codec.buildH2Headers(pa.hdrs, true, def_scheme, def_auth, &mbuf, &mlen);

        const is_head = mlen > 0 and std.ascii.eqlIgnoreCase(mbuf[0..mlen], "HEAD");

        const es = is_head or H2Help.optEndStream(pa.opts, false);

        const headers_v = Codec.buildJsHeaders(pairs);

        const req_id = sess.next_push_req_id;
        sess.next_push_req_id += 1;
        sess.pending_pushes.append(
            allocator,
            .{ .req_id = req_id, .cb = pa.cb.read(), .headers_v = headers_v, .end_stream = es },
        ) catch @panic("out of memory");
        core.pushCmd(.{
            .kind = .push_promise,
            .local_id = st.stream_id,
            .headers = pairs,
            .code = @intCast(req_id),
        });

        return .undef;
    }

    fn StOp(comptime act: StAct) *const fn (Frame) V {
        return &struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);

                const st = requireTarget(StreamState, frame) orelse return .undef;

                switch (comptime act) {
                    .session => {
                        const sess = findById(
                            SessionState,
                            sessions.items,
                            st.sess_id,
                        ) orelse return .undef;

                        if (!sess.obj.isUndef()) {
                            return sess.obj.read();
                        }
                        return makeSessionObj(sess.id, sess.f.is_server);
                    },
                    .respond, .write_head => {
                        if (st.f.headers_sent) {
                            if (comptime act == .respond) {
                                return RtHelpers.throwCodeError(
                                    "Error",
                                    "ERR_HTTP2_HEADERS_SENT",
                                    "Response has already been initiated",
                                );
                            } else {
                                return frame.receiver.read();
                            }
                        }
                        if (st.f.closed or st.f.destroyed) {
                            if (comptime act == .respond) {
                                return RtHelpers.throwCodeError(
                                    "Error",
                                    "ERR_HTTP2_INVALID_STREAM",
                                    "The stream has been destroyed",
                                );
                            } else {
                                return frame.receiver.read();
                            }
                        }
                        if (sessionCore(st.sess_id)) |core| {
                            const pairs = Codec.buildH2Headers(
                                Builtins.arg(frame.args, if (comptime act == .respond)
                                    0
                                else
                                    1),
                                false,
                                "",
                                "",
                                null,
                                null,
                            );

                            if (comptime act == .write_head) {
                                Codec.overrideStatus(pairs, Builtins.arg(frame.args, 0));
                            }
                            const es = if (comptime act == .respond) H2Help.optEndStream(
                                Builtins.arg(frame.args, 1),
                                st.f.write_ended,
                            ) else false;
                            st.f.headers_sent = true;

                            if (es) st.f.write_ended = true;
                            core.pushCmd(.{
                                .kind = .resp,
                                .local_id = st.stream_id,
                                .headers = pairs,
                                .end_stream = es,
                            });
                        }
                        if (comptime act == .write_head) return frame.receiver.read();
                    },
                    .write, .end => {
                        const is_end = comptime act == .end;

                        const w = RtHelpers.parseWriteArgs(frame.args, is_end);

                        if (st.f.write_ended or st.f.closed or st.f.destroyed) {
                            if (comptime !is_end) {
                                return RtHelpers.throwCodeError(
                                    "Error",
                                    "ERR_STREAM_WRITE_AFTER_END",
                                    "write after end",
                                );
                            }
                            if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);

                            return frame.receiver.read();
                        }
                        var buf: std.ArrayList(u8) = .empty;
                        defer buf.deinit(allocator);

                        if (!H2Help.appendWriteChunk(&buf, w.chunk, w.enc)) return .undef;

                        const core = sessionCore(st.sess_id) orelse return if (is_end)
                            frame.receiver.read()
                        else
                            boolean(false);

                        if (st.f.is_server and !st.f.headers_sent) {
                            st.f.headers_sent = true;
                            core.pushCmd(.{
                                .kind = .resp,
                                .local_id = st.stream_id,
                                .headers = Codec.buildH2Headers(.undef, false, "", "", null, null),
                                .end_stream = false,
                            });
                        }
                        if (is_end) st.f.write_ended = true;
                        core.pushCmd(.{ .kind = .write, .local_id = st.stream_id, .data = RtHelpers.dupeBytes(
                            work_alloc,
                            buf.items,
                        ), .end_stream = is_end });

                        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);

                        if (is_end) {
                            return frame.receiver.read();
                        }
                        return boolean(true);
                    },
                    .close => {
                        const a0 = Builtins.arg(frame.args, 0);

                        const code = H2Help.parseU32Arg(a0);
                        H2Help.addCloseCb(
                            &st.listeners[3],
                            if (a0.isCall()) a0 else Builtins.arg(frame.args, 1),
                            st.f.closed,
                        );

                        if (!st.f.closed) {
                            st.rst_code = code;
                            st.f.write_ended = true;
                            st.f.local_rst = true;

                            if (sessionCore(st.sess_id)) |c| {
                                c.pushCmd(.{ .kind = .rst, .local_id = st.stream_id, .code = code });
                            }
                        }
                    },
                    .set_enc => {
                        const a0 = Builtins.arg(frame.args, 0);
                        st.encoding = if (a0.isUndef() or a0.isNil())
                            null
                        else
                            BufferBuiltin.parseEncoding(a0) orelse return Flow.throwError(
                                "TypeError",
                                "Unknown encoding",
                            );

                        return frame.receiver.read();
                    },
                    .push_allowed => return boolean(isPushAllowed(st)),
                    .push_stream => return doPushStream(st, frame.args),
                }
                return .undef;
            }
        }.call;
    }

    fn makeStreamObj(id: u64, is_server: bool) V {
        const obj = addEvMethods(StreamState, Collection.make(false, &.{
            str("\x00tag"),               str("Http2Stream"),      str("\x00id"),
            num(@floatFromInt(id)),       str("\x00g:id"),
            meth(
                FieldGet(StreamState, "stream_id"),
                0,
            ),
            str("\x00g:closed"),
            meth(
                FieldGet(
                    StreamState,
                    "closed",
                ),
                0,
            ),
            str("\x00g:destroyed"),
            meth(
                FieldGet(StreamState, "destroyed"),
                0,
            ),
            str("\x00g:headersSent"),
            meth(
                FieldGet(StreamState, "headers_sent"),
                0,
            ),
            str("\x00g:rstCode"),
            meth(
                FieldGet(
                    StreamState,
                    "rst_code",
                ),
                0,
            ),
            str("\x00g:endAfterHeaders"),
            meth(
                FieldGet(StreamState, "end_after_headers"),
                0,
            ),
            str("\x00g:writableEnded"),
            meth(
                FieldGet(
                    StreamState,
                    "write_ended",
                ),
                0,
            ),
            str("\x00g:session"),         meth(StOp(.session), 0), str("respond"),
            meth(StOp(.respond), 2),      str("write"),            meth(StOp(.write), 3),
            str("end"),                   meth(StOp(.end), 3),     str("close"),
            meth(StOp(.close), 2),        str("setEncoding"),      meth(StOp(.set_enc), 1),
        }));

        if (is_server) {
            obj.asCol().assignProp(str("\x00g:pushAllowed"), meth(StOp(.push_allowed), 0));
            obj.asCol().assignProp(str("pushStream"), meth(StOp(.push_stream), 3));
        }
        return obj;
    }
};
