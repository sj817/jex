// Native node:stream zlib transform and pipe destination helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeStream = _zls.NodeStream;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const NodeZlib = _zls.NodeZlib;
const NodeZlibExtra = _zls.NodeZlibExtra;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamIoPipe = struct {
    const ZlibStreamMode = NodeStreamIo.ZlibStreamMode;
    const eq = std.mem.eql;

    fn zlibTransformHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const chunks = frame.env[0].asCol();
        const chunk_v = Builtins.arg(frame.args, 0);
        const cb = Builtins.arg(frame.args, 2);
        if (chunk_v.isCol() and chunk_v.asCol().kind == .bytes and chunk_v.asCol().data.bytes.?.len > 0) {
            chunks.pushItem(chunk_v.read());
        }
        cb.asCall().call(&.{}).drop();

        return .undef;
    }

    fn concatAndClearChunks(chunks: *Collection) V {
        var total: usize = 0;
        for (chunks.items) |item| total += item.asCol().data.bytes.?.len;
        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        var pos: usize = 0;
        for (chunks.items) |item| {
            const slice = item.asCol().data.bytes.?.slice();
            @memcpy(out[pos..][0..slice.len], slice);
            pos += slice.len;
            item.drop();
        }
        chunks.freeItems();

        return BufferBuiltin.makeFromRaw(out, true);
    }

    fn zlibFlushImpl(frame: Frame, comptime mode: ZlibStreamMode) V {
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 0);
        const combined = concatAndClearChunks(frame.env[0].asCol());
        const is_decompress =
            comptime (mode == .gunzip or mode == .inflate or
                mode == .inflate_raw or mode == .unzip or mode == .zstd_decompress);

        if (comptime is_decompress) {
            if (combined.asCol().data.bytes.?.len == 0) {
                combined.drop();
                cb.asCall().call(&.{}).drop();

                return .undef;
            }
        }
        const res = switch (mode) {
            .gzip => NodeZlib.compressSync(&.{ combined, frame.env[1].read() }, .gzip),
            .deflate => NodeZlib.compressSync(&.{ combined, frame.env[1].read() }, .zlib),
            .deflate_raw => NodeZlib.compressSync(&.{ combined, frame.env[1].read() }, .raw),
            .gunzip => NodeZlib.decompressSync(&.{combined}, .gzip),
            .inflate => NodeZlib.decompressSync(&.{combined}, .zlib),
            .inflate_raw => NodeZlib.decompressSync(&.{combined}, .raw),
            .unzip => NodeZlib.decompressSync(&.{combined}, null),
            .zstd_compress => NodeZlibExtra.zstdCompressSync(&.{combined}),
            .zstd_decompress => NodeZlibExtra.zstdDecompressSync(&.{combined}),
        };
        if (pending != null) {
            res.drop();
            cb.asCall().call(&.{Flow.caught()}).drop();

            return .undef;
        }
        cb.asCall().call(&.{ V.nil, res }).drop();
        return .undef;
    }

    fn zlibFlushFor(comptime mode: ZlibStreamMode) *const fn (Frame) V {
        return struct {
            fn flush(frame: Frame) V {
                return zlibFlushImpl(frame, mode);
            }
        }.flush;
    }

    fn extractLevelOpt(opts_arg: V) V {
        if (opts_arg.isCol() and opts_arg.asCol().kind == .object) {
            if (opts_arg.asCol().lookup("level")) |lv| {
                if (!lv.*.isUndef()) {
                    return Collection.make(false, &.{ str("level"), lv.read() });
                }
            }
        }
        return .undef;
    }

    fn zlibCreateStream(args: []const V, comptime mode: ZlibStreamMode) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const opts_arg = Builtins.arg(args, 0);
        const is_compress = comptime (mode == .gzip or mode == .deflate or mode == .deflate_raw);
        if (comptime is_compress) {
            if (NodeZlib.parseCompressOptions(opts_arg) == null) return .undef;
        } else if (!opts_arg.isUndef() and
            !opts_arg.isNil() and
            (!opts_arg.isCol() or opts_arg.asCol().kind != .object))
        {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        var enc: ?BufferEncoding = null;
        if (opts_arg.isCol() and opts_arg.asCol().kind == .object) {
            if (opts_arg.asCol().lookup("encoding")) |sl| {
                if (!sl.*.isUndef() and !sl.*.isNil()) {
                    enc = BufferBuiltin.parseEncoding(sl.*) orelse
                        return RtHelpers.throwCodeError(
                            "TypeError",
                            "ERR_UNKNOWN_ENCODING",
                            "Unknown encoding",
                        );
                }
            }
        }
        const saved_opts: V = b147: {
            if (comptime is_compress) break :b147 extractLevelOpt(opts_arg);
            break :b147 .undef;
        };
        defer saved_opts.drop();
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .transform, .encoding = enc };
        const chunks = Collection.make(true, &.{});
        defer chunks.drop();
        s.transform_hook = Callable.make(zlibTransformHook, 3, 0, &.{chunks.read()});
        s.flush_hook = Callable.make(zlibFlushFor(mode), 1, 0, &.{ chunks.read(), saved_opts.read() });
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        const res = Collection.makeNodeStream(s);
        const ztag = switch (mode) {
            .gzip => "ZlibGzip",
            .gunzip => "ZlibGunzip",
            .deflate => "ZlibDeflate",
            .inflate => "ZlibInflate",
            .deflate_raw => "ZlibDeflateRaw",
            .inflate_raw => "ZlibInflateRaw",
            .unzip => "ZlibUnzip",
            .zstd_compress => "ZlibZstdCompress",
            .zstd_decompress => "ZlibZstdDecompress",
        };
        CallableProps.ensureExpando(res.asCol()).appendPair(str("\x00tag"), str(ztag));
        return res;
    }

    const stream_methods = [_][]const u8{
        "on",           "addListener",    "once",               "prependListener", "prependOnceListener",
        "off",          "removeListener", "removeAllListeners", "listenerCount",   "listeners",
        "rawListeners", "eventNames",     "emit",               "push",            "read",
        "pause",        "resume",         "pipe",               "unpipe",          "setEncoding",
        "write",        "end",            "destroy",            "cork",            "uncork",
    };

    fn makeMethodThunk(comptime name: []const u8, comptime idx: usize) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .node_stream)
                    return Flow.throwError("TypeError", "Stream method called on incompatible receiver");
                return NodeStream.method(name, frame.receiver, frame.args);
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = 0, .named = @intCast(0x5354_0001 + idx), .env = null });
    }

    fn lookupMethodThunk(name: []const u8) ?V {
        inline for (stream_methods, 0..) |m, idx| {
            if (eq(u8, name, m)) return makeMethodThunk(m, idx);
        }
        return null;
    }

    fn isPipeDest(v: V) bool {
        if (!v.isCol()) return false;
        if (v.asCol().kind == .node_stream) return v.asCol().data.node_stream.?.isWritable();
        if (comptime feat.http_node) {
            if (v.asCol().kind == .http_server_res or v.asCol().kind == .http_client_req) return true;
        }
        return false;
    }

    fn pipeEmitDest(dest_col: *Collection, ev_name: []const u8, src_col: *Collection) void {
        if (dest_col.kind == .node_stream) {
            _ = NodeStream.emitInternal(dest_col, ev_name, &.{V.makeCol(src_col)});
            return;
        }
        if (comptime feat.http_node) {
            if (dest_col.kind == .http_client_req) {
                _ = NodeHttpClient.emitReqEvent(dest_col, ev_name, &.{V.makeCol(src_col)});
                return;
            }
        }
        if (comptime feat.http_node) {
            if (dest_col.kind == .http_server_res) {
                const dest_v = V.makeCol(dest_col);
                if (dest_col.props) |p| {
                    if (CallableProps.lookupMethodVal(dest_v, p, "emit")) |fv| {
                        CallableProps.invokeVal(fv, dest_v.read(), &.{ str(ev_name), src_col.read() }).drop();
                        return;
                    }
                }
                if (comptime @hasDecl(NodeHttpServer, "emitResEvent")) {
                    _ = NodeHttpServer.emitResEvent(dest_col, ev_name, &.{V.makeCol(src_col)});
                }
            }
        }
    }

    fn pipeWriteDest(src_col: *Collection, dest_col: *Collection, chunk: V) void {
        if (pending != null) return;
        if (dest_col.kind == .node_stream) {
            const ds = dest_col.data.node_stream.?;
            if (ds.destroyed or ds.writable_ended) return;
            _ = NodeStreamOps.writeChunk(dest_col, chunk, .undef, null);
            _ = NodeStream.catchToDestroy(dest_col);
            return;
        }
        if (comptime feat.http_node) {
            if (dest_col.kind == .http_client_req) {
                if (NodeHttpClient.isReqEnded(dest_col)) return;
                Builtins.method("write", (V.makeCol(dest_col)).read(), &.{chunk.read()}).drop();
                _ = NodeStream.catchToDestroy(src_col);
                return;
            }
        }
        if (comptime feat.http_node) {
            if (dest_col.kind == .http_server_res) {
                if (comptime @hasDecl(NodeHttpServer, "isResEnded")) {
                    if (NodeHttpServer.isResEnded(dest_col)) return;
                } else if (dest_col.data.http_server_res.?.writable_ended) return;
                const dest_v = V.makeCol(dest_col);
                Builtins.method("write", dest_v.read(), &.{chunk.read()}).drop();
                _ = NodeStream.catchToDestroy(src_col);
            }
        }
    }

    fn pipeEndDest(dest_col: *Collection) void {
        if (pending != null) return;
        if (dest_col.kind == .node_stream) {
            const ds = dest_col.data.node_stream.?;
            if (!ds.destroyed and !ds.writable_ended) {
                NodeStreamOps.endOp(dest_col, &.{}).drop();
                _ = NodeStream.catchToDestroy(dest_col);
            }
            return;
        }
        if (comptime feat.http_node) {
            if (dest_col.kind == .http_client_req) {
                if (!NodeHttpClient.isReqEnded(dest_col)) {
                    Builtins.method("end", (V.makeCol(dest_col)).read(), &.{}).drop();
                }
                return;
            }
        }
        if (comptime feat.http_node) {
            if (dest_col.kind == .http_server_res) {
                const ended = if (comptime @hasDecl(NodeHttpServer, "isResEnded"))
                    NodeHttpServer.isResEnded(dest_col)
                else
                    dest_col.data.http_server_res.?.writable_ended;
                if (!ended) {
                    const dest_v = V.makeCol(dest_col);
                    Builtins.method("end", dest_v.read(), &.{}).drop();
                }
            }
        }
    }
};
// @jex-rt:end
