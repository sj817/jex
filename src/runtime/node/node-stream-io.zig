// Native streaming file I/O (fs.createReadStream / fs.createWriteStream) and streaming zlib transforms.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeFs = _zls.NodeFs;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeStream = _zls.NodeStream;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeStreamOps = _zls.NodeStreamOps;
const NodeZlib = _zls.NodeZlib;
const NodeZlibExtra = _zls.NodeZlibExtra;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeStreamIo = struct {
    const eq = std.mem.eql;
    const ZlibStreamMode = enum { gzip, gunzip, deflate, inflate, deflate_raw, inflate_raw, unzip, zstd_compress, zstd_decompress };
    const default_chunk_size: usize = 65536;
    const max_chunk_size: usize = 1048576;
    const max_safe_int: f64 = 9007199254740991.0;
    const ReadOpts = struct { enc: ?BufferEncoding = null, start: u64 = 0, end_f: f64 = -1.0, chunk_size: usize = default_chunk_size };
    const WriteOpts = struct { enc: ?BufferEncoding = null, append: bool = false, exclusive: bool = false };

    fn fsErrCode(err: anyerror) []const u8 {
        if (err == error.NameTooLong) return "ENAMETOOLONG";
        return NodeFs.errCode(err);
    }
    fn makeFsError(err: anyerror, op: []const u8, path: []const u8) V {
        const code = fsErrCode(err);
        const msg = std.fmt.allocPrint(allocator, "{s}: {s} '{s}'", .{ code, op, path }) catch @panic("out of memory");
        const value = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    str(code),
            str("path"),    String.adopt(allocator.dupe(u8, path) catch @panic("out of memory")),
        });
        value.asCol().is_error = true;
        return value;
    }
    fn parseEncodingOpt(opt: V, ok: *bool) ?BufferEncoding {
        ok.* = true;
        if (opt.isUndef() or opt.isNil()) return null;
        if (opt.isStr()) {
            return BufferBuiltin.parseEncoding(opt) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                ok.* = false;
                return null;
            };
        }
        if (!opt.isCol() or opt.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type string or an instance of Object");
            ok.* = false;
            return null;
        }
        if (opt.asCol().lookup("encoding")) |sl| if (!sl.*.isUndef() and !sl.*.isNil()) {
            return BufferBuiltin.parseEncoding(sl.*) orelse {
                _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
                ok.* = false;
                return null;
            };
        };
        return null;
    }
    fn parseOptInt(obj: *Collection, key: []const u8, allow_inf: bool, out: *?u64) bool {
        out.* = null;
        const sl = obj.lookup(key) orelse return true;
        if (sl.*.isUndef()) return true;
        if (!sl.*.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The option value must be of type number");
            return false;
        }
        const v = sl.asNum();
        if (allow_inf and std.math.isInf(v) and v > 0.0) return true;
        if (!std.math.isFinite(v) or @trunc(v) != v or v < 0.0 or v > max_safe_int) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The option value is out of range");
            return false;
        }
        out.* = @intFromFloat(v);
        return true;
    }
    fn parseReadOpts(opt: V) ?ReadOpts {
        var ok = true;
        var res: ReadOpts = .{ .enc = parseEncodingOpt(opt, &ok) };
        if (!ok) return null;
        if (!opt.isCol() or opt.asCol().kind != .object) return res;
        const obj = opt.asCol();
        var start_opt: ?u64 = null;
        var end_opt: ?u64 = null;
        var hwm_opt: ?u64 = null;
        if (!parseOptInt(obj, "start", false, &start_opt)) return null;
        if (!parseOptInt(obj, "end", true, &end_opt)) return null;
        if (!parseOptInt(obj, "highWaterMark", false, &hwm_opt)) return null;
        if (start_opt) |s| res.start = s;
        if (end_opt) |e| {
            if (res.start > e) {
                _ = RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "The value of \"start\" is out of range. It must be <= \"end\"");
                return null;
            }
            res.end_f = @floatFromInt(e);
        }
        if (hwm_opt) |hwm| res.chunk_size = @max(@as(usize, @intCast(@min(hwm, @as(u64, max_chunk_size)))), 1);
        return res;
    }
    fn parseWriteOpts(opt: V) ?WriteOpts {
        var ok = true;
        var res: WriteOpts = .{ .enc = parseEncodingOpt(opt, &ok) };
        if (!ok) return null;
        if (!opt.isCol() or opt.asCol().kind != .object) return res;
        const sl = opt.asCol().lookup("flags") orelse return res;
        if (sl.*.isUndef()) return res;
        if (!sl.*.isStr()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"flags\" property must be of type string");
            return null;
        }
        const f = sl.asStr().bytes;
        if (eq(u8, f, "w") or eq(u8, f, "w+")) return res;
        if (eq(u8, f, "wx") or eq(u8, f, "wx+")) {
            res.exclusive = true;
            return res;
        }
        if (eq(u8, f, "a") or eq(u8, f, "a+")) {
            res.append = true;
            return res;
        }
        if (eq(u8, f, "ax") or eq(u8, f, "ax+")) {
            res.append = true;
            res.exclusive = true;
            return res;
        }
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_VALUE", "Invalid file flags");
        return null;
    }
    fn failReadStream(col: *Collection, st: *Collection, err: anyerror, op: []const u8, path: []const u8) void {
        st.items[4] = boolean(true);
        const err_v = makeFsError(err, op, path);
        defer err_v.drop();
        NodeStream.destroyInternal(col, err_v);
    }
    fn openReadableFile(col: *Collection, st: *Collection, path: []const u8) ?std.Io.File {
        const file = std.Io.Dir.cwd().openFile(global_io, path, .{}) catch |err| {
            if (err == error.AccessDenied) {
                if (std.Io.Dir.cwd().statFile(global_io, path, .{})) |info| {
                    if (info.kind == .directory) {
                        failReadStream(col, st, error.IsDir, "read", path);
                        return null;
                    }
                } else |_| {}
            }
            failReadStream(col, st, err, "open", path);
            return null;
        };
        if (!st.items[5].asBool()) {
            if (file.stat(global_io)) |info| {
                if (info.kind == .directory) {
                    file.close(global_io);
                    failReadStream(col, st, error.IsDir, "read", path);
                    return null;
                }
            } else |_| {}
            st.items[5] = boolean(true);
        }
        return file;
    }
    fn fsReadOpenProbe(frame: Frame) V {
        defer Builtins.release(frame.args);
        const col = frame.env[0].asCol();
        const st = frame.env[1].asCol();
        if (col.data.node_stream.?.destroyed or st.items[4].asBool() or st.items[5].asBool()) return .undef;
        const file = openReadableFile(col, st, st.items[0].asStr().bytes) orelse return .undef;
        file.close(global_io);
        _ = NodeStream.emitInternal(col, "open", &.{num(3)});
        return .undef;
    }
    fn fsReadHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const col = frame.receiver.asCol();
        const st = frame.env[0].asCol();
        if (st.items[4].asBool() or col.data.node_stream.?.destroyed) return .undef;
        const path = st.items[0].asStr().bytes;
        const offset: u64 = @intFromFloat(st.items[1].asNum());
        const has_end = st.items[2].asNum() >= 0.0;
        const end_pos: u64 = if (has_end) @intFromFloat(st.items[2].asNum()) else 0;
        const chunk_size: usize = @intFromFloat(st.items[3].asNum());
        if (has_end and offset > end_pos) {
            st.items[4] = boolean(true);
            _ = NodeStream.pushInternal(col, .nil, .undef);
            return .undef;
        }
        var to_read: usize = chunk_size;
        if (has_end) {
            const rem: u64 = (end_pos - offset) + 1;
            if (rem < to_read) to_read = @intCast(rem);
        }
        const file = openReadableFile(col, st, path) orelse return .undef;
        defer file.close(global_io);
        const buf = allocator.alloc(u8, to_read) catch @panic("out of memory");
        const n = file.readPositionalAll(global_io, buf, offset) catch |err| {
            allocator.free(buf);
            failReadStream(col, st, err, "read", path);
            return .undef;
        };
        if (n == 0) {
            allocator.free(buf);
            st.items[4] = boolean(true);
            _ = NodeStream.pushInternal(col, .nil, .undef);
            return .undef;
        }
        const chunk_bytes = if (n == buf.len) buf else allocator.realloc(buf, n) catch @panic("out of memory");
        const next_off: u64 = offset + @as(u64, @intCast(n));
        st.items[1] = num(@floatFromInt(next_off));
        const buf_v = BufferBuiltin.makeFromRaw(chunk_bytes, true);
        defer buf_v.drop();
        _ = NodeStream.pushInternal(col, buf_v, .undef);
        if (n < to_read or (has_end and next_off > end_pos)) {
            st.items[4] = boolean(true);
            _ = NodeStream.pushInternal(col, .nil, .undef);
        }
        return .undef;
    }
    fn fsCreateReadStream(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const path_v = Builtins.arg(args, 0);
        if (!path_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be of type string");
        const opt_v = Builtins.arg(args, 1);
        const spec = parseReadOpts(opt_v) orelse return .undef;
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .readable, .encoding = spec.enc, .emit_close = NodeStream.optBool(opt_v, "emitClose", true) };
        const st = Collection.make(true, &.{ path_v.read(), num(@floatFromInt(spec.start)), num(spec.end_f), num(@floatFromInt(spec.chunk_size)), boolean(false), boolean(false) });
        defer st.drop();
        s.read_hook = Callable.make(fsReadHook, 1, 0, &.{st.read()});
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        const col_v = Collection.makeNodeStream(s);
        const probe = Callable.make(fsReadOpenProbe, 0, 0, &.{ col_v.read(), st.read() });
        defer probe.drop();
        StreamRuntime.scheduleCb(probe, null);
        return col_v;
    }
    fn writeFileChunk(st: *Collection, bytes: []const u8) ?V {
        const path = st.items[0].asStr().bytes;
        const append_mode = st.items[1].asBool();
        const opened_once = st.items[2].asBool();
        const exclusive = st.items[3].asBool();
        const truncate = !opened_once and !append_mode;
        const excl = !opened_once and exclusive;
        const file = std.Io.Dir.cwd().createFile(global_io, path, .{ .read = true, .truncate = truncate, .exclusive = excl }) catch |err| return makeFsError(err, "open", path);
        defer file.close(global_io);
        st.items[2] = boolean(true);
        if (bytes.len == 0) return null;
        const off: u64 = if (truncate) 0 else (file.length(global_io) catch |err| return makeFsError(err, "stat", path));
        file.writePositionalAll(global_io, bytes, off) catch |err| return makeFsError(err, "write", path);
        return null;
    }
    fn fsWriteOpenProbe(frame: Frame) V {
        defer Builtins.release(frame.args);
        const col = frame.env[0].asCol();
        const st = frame.env[1].asCol();
        if (col.data.node_stream.?.destroyed or st.items[2].asBool()) return .undef;
        if (writeFileChunk(st, &.{})) |err_v| {
            defer err_v.drop();
            NodeStream.destroyInternal(col, err_v);
            return .undef;
        }
        _ = NodeStream.emitInternal(col, "open", &.{num(3)});
        return .undef;
    }
    fn fsWriteHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const chunk_v = Builtins.arg(frame.args, 0);
        const cb = Builtins.arg(frame.args, 2);
        const bytes = BinaryViews.extractBytes(chunk_v) orelse if (chunk_v.isStr()) chunk_v.asStr().bytes else &.{};
        if (writeFileChunk(st, bytes)) |err_v| cb.asCall().call(&.{err_v}).drop() else cb.asCall().call(&.{}).drop();
        return .undef;
    }
    fn fsFinalHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        const cb = Builtins.arg(frame.args, 0);
        if (!st.items[2].asBool()) {
            if (writeFileChunk(st, &.{})) |err_v| {
                cb.asCall().call(&.{err_v}).drop();
                return .undef;
            }
        }
        cb.asCall().call(&.{}).drop();
        return .undef;
    }
    fn fsCreateWriteStream(args: []const V) V {
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const path_v = Builtins.arg(args, 0);
        if (!path_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be of type string");
        const opt_v = Builtins.arg(args, 1);
        const spec = parseWriteOpts(opt_v) orelse return .undef;
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .writable, .encoding = spec.enc, .emit_close = NodeStream.optBool(opt_v, "emitClose", true) };
        const st = Collection.make(true, &.{ path_v.read(), boolean(spec.append), boolean(false), boolean(spec.exclusive) });
        defer st.drop();
        s.write_hook = Callable.make(fsWriteHook, 3, 0, &.{st.read()});
        s.final_hook = Callable.make(fsFinalHook, 1, 0, &.{st.read()});
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        const col_v = Collection.makeNodeStream(s);
        const probe = Callable.make(fsWriteOpenProbe, 0, 0, &.{ col_v.read(), st.read() });
        defer probe.drop();
        StreamRuntime.scheduleCb(probe, null);
        return col_v;
    }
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
        const is_decompress = comptime (mode == .gunzip or mode == .inflate or mode == .inflate_raw or mode == .unzip or mode == .zstd_decompress);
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
            if (opts_arg.asCol().lookup("level")) |lv| if (!lv.*.isUndef()) {
                return Collection.make(false, &.{ str("level"), lv.read() });
            };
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
        } else if (!opts_arg.isUndef() and !opts_arg.isNil() and (!opts_arg.isCol() or opts_arg.asCol().kind != .object)) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        }
        var enc: ?BufferEncoding = null;
        if (opts_arg.isCol() and opts_arg.asCol().kind == .object) {
            if (opts_arg.asCol().lookup("encoding")) |sl| if (!sl.*.isUndef() and !sl.*.isNil()) {
                enc = BufferBuiltin.parseEncoding(sl.*) orelse return RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            };
        }
        const saved_opts: V = if (comptime is_compress) extractLevelOpt(opts_arg) else .undef;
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
        return .{ .callable = .{ .code = S.run, .arity = 0, .named = @intCast(0x5354_0001 + idx), .env = null } };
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
        if (comptime feat.http_node) if (v.asCol().kind == .http_server_res or v.asCol().kind == .http_client_req) return true;
        return false;
    }

    fn pipeEmitDest(dest_col: *Collection, ev_name: []const u8, src_col: *Collection) void {
        if (dest_col.kind == .node_stream) {
            _ = NodeStream.emitInternal(dest_col, ev_name, &.{.{ .collection = src_col }});
            return;
        }
        if (comptime feat.http_node) if (dest_col.kind == .http_client_req) {
            _ = NodeHttpClient.emitReqEvent(dest_col, ev_name, &.{.{ .collection = src_col }});
            return;
        };
        if (comptime feat.http_node) if (dest_col.kind == .http_server_res) {
            const dest_v = V{ .collection = dest_col };
            if (dest_col.props) |p| {
                if (CallableProps.lookupMethodVal(dest_v, p, "emit")) |fv| {
                    CallableProps.invokeVal(fv, dest_v.read(), &.{ str(ev_name), src_col.read() }).drop();
                    return;
                }
            }
            if (comptime @hasDecl(NodeHttpServer, "emitResEvent")) {
                _ = NodeHttpServer.emitResEvent(dest_col, ev_name, &.{.{ .collection = src_col }});
            }
        };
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
        if (comptime feat.http_node) if (dest_col.kind == .http_client_req) {
            if (NodeHttpClient.isReqEnded(dest_col)) return;
            Builtins.method("write", (V{ .collection = dest_col }).read(), &.{chunk.read()}).drop();
            _ = NodeStream.catchToDestroy(src_col);
            return;
        };
        if (comptime feat.http_node) if (dest_col.kind == .http_server_res) {
            if (comptime @hasDecl(NodeHttpServer, "isResEnded")) {
                if (NodeHttpServer.isResEnded(dest_col)) return;
            } else if (dest_col.data.http_server_res.?.writable_ended) return;
            const dest_v = V{ .collection = dest_col };
            Builtins.method("write", dest_v.read(), &.{chunk.read()}).drop();
            _ = NodeStream.catchToDestroy(src_col);
        };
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
        if (comptime feat.http_node) if (dest_col.kind == .http_client_req) {
            if (!NodeHttpClient.isReqEnded(dest_col)) Builtins.method("end", (V{ .collection = dest_col }).read(), &.{}).drop();
            return;
        };
        if (comptime feat.http_node) if (dest_col.kind == .http_server_res) {
            const ended = if (comptime @hasDecl(NodeHttpServer, "isResEnded"))
                NodeHttpServer.isResEnded(dest_col)
            else
                dest_col.data.http_server_res.?.writable_ended;
            if (!ended) {
                const dest_v = V{ .collection = dest_col };
                Builtins.method("end", dest_v.read(), &.{}).drop();
            }
        };
    }
};
