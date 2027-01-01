// Extended node:fs FileHandle methods and fs.Dir / FileHandle well-known symbol helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterOps = _zls.AsyncIterOps;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const FsDirObj = _zls.FsDirObj;
const FsFdTable = _zls.FsFdTable;
const FsFileHandleObj = _zls.FsFileHandleObj;
const FsHandleExtraOps = _zls.FsHandleExtraOps;
const NodeFs = _zls.NodeFs;
const NodeFs37 = _zls.NodeFs37;
const NodeStream = _zls.NodeStream;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeStreamObj = _zls.NodeStreamObj;
const StreamBp = _zls.StreamBp;
const StreamRuntime = _zls.StreamRuntime;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const FsHandleExtra = struct {
    pub const eq = std.mem.eql;

    fn isHandleMethodName(name: []const u8) bool {
        const members = [_][]const u8{
            "read",
            "write",
            "readv",
            "writev",
            "readFile",
            "writeFile",
            "appendFile",
            "stat",
            "truncate",
            "sync",
            "datasync",
            "chmod",
            "chown",
            "utimes",
            "close",
            "createReadStream",
            "createWriteStream",
            "readableWebStream",
            "readLines",
        };

        for (members) |m| if (eq(u8, name, m)) return true;

        return false;
    }

    fn selfIterFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        return frame.receiver.read();
    }

    fn handleAsyncDisposeFn(frame: Frame) V {
        defer Builtins.release(frame.args);

        if (comptime !feat.async_rt) {
            fail("Promise and async require async runtime");
        } else {
            if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .fs_handle) {
                return Flow.throwError(
                    "TypeError",
                    "FileHandle[Symbol.asyncDispose] called on incompatible receiver",
                );
            }
            FsFileHandleObj.closeHandle(frame.receiver.asCol().data.fs_handle.?);

            return NodeFs.wrapAsync(.undef);
        }
    }

    fn attachHandleSymbols(col: *Collection) void {
        if (comptime !feat.symbol) return;
        const adisp = SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_DISPOSE_ID, "Symbol.asyncDispose");
        col.props = Collection.make(false, &.{
            adisp,
            V.makeCall(.{ .code = handleAsyncDisposeFn, .arity = 0, .named = 0, .env = null }),
        }).asCol();
    }

    fn dirDisposeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .fs_dir) {
            return Flow.throwError("TypeError", "Dir[Symbol.dispose] called on incompatible receiver");
        }
        frame.receiver.asCol().data.fs_dir.?.closed = true;
        return .undef;
    }

    fn dirAsyncDisposeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.async_rt) {
            fail("Promise and async require async runtime");
        } else {
            if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .fs_dir) {
                return Flow.throwError(
                    "TypeError",
                    "Dir[Symbol.asyncDispose] called on incompatible receiver",
                );
            }
            frame.receiver.asCol().data.fs_dir.?.closed = true;
            return NodeFs.wrapAsync(.undef);
        }
    }

    fn dirIterNextFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.async_rt) {
            fail("Promise and async require async runtime");
        } else {
            const d = frame.env[0].asCol().data.fs_dir.?;
            const ent = FsDirObj.readSyncImpl(d);
            if (pending != null) {
                ent.drop();
                return AsyncIterOps.rejectedPromise(Flow.caught());
            }
            if (ent.isNil()) {
                d.closed = true;
                return AsyncIterOps.resolvedResult(.undef, true);
            }
            return AsyncIterOps.resolvedResult(ent, false);
        }
    }

    fn dirIterReturnFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.async_rt) {
            fail("Promise and async require async runtime");
        } else {
            frame.env[0].asCol().data.fs_dir.?.closed = true;
            return AsyncIterOps.resolvedResult(Builtins.arg(frame.args, 0).read(), true);
        }
    }

    fn dirAsyncIterFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.async_rt) {
            fail("Promise and async require async runtime");
        } else {
            if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .fs_dir) {
                return Flow.throwError(
                    "TypeError",
                    "Dir[Symbol.asyncIterator] called on incompatible receiver",
                );
            }
            const next_fn = Callable.make(dirIterNextFn, 0, 0, &.{frame.receiver.read()});
            const ret_fn = Callable.make(dirIterReturnFn, 1, 0, &.{frame.receiver.read()});
            if (comptime feat.symbol) {
                const sym = SymbolRuntime.makeWellKnown(
                    SymbolRuntime.ASYNC_ITERATOR_ID,
                    "Symbol.asyncIterator",
                );
                return Collection.make(false, &.{
                    str("next"),   next_fn,
                    str("return"), ret_fn,
                    sym,           V.makeCall(.{ .code = selfIterFn, .arity = 0, .named = 0, .env = null }),
                });
            }
            return Collection.make(false, &.{ str("next"), next_fn, str("return"), ret_fn });
        }
    }

    fn attachDirSymbols(col: *Collection) void {
        if (comptime !feat.symbol) return;
        const disp = SymbolRuntime.makeWellKnown(SymbolRuntime.DISPOSE_ID, "Symbol.dispose");
        const adisp = SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_DISPOSE_ID, "Symbol.asyncDispose");
        const aiter = SymbolRuntime.makeWellKnown(SymbolRuntime.ASYNC_ITERATOR_ID, "Symbol.asyncIterator");
        col.props = Collection.make(false, &.{
            disp,  V.makeCall(.{ .code = dirDisposeFn, .arity = 0, .named = 0, .env = null }),
            adisp, V.makeCall(.{ .code = dirAsyncDisposeFn, .arity = 0, .named = 0, .env = null }),
            aiter, V.makeCall(.{ .code = dirAsyncIterFn, .arity = 0, .named = 0, .env = null }),
        }).asCol();
    }

    pub fn readvHandle(self: *FsFileHandleObj, args: []const V) V {
        if (self.closed) return FsFdTable.throwEbadf("readv");
        const bufs_v = Builtins.arg(args, 0);
        const pos_v = Builtins.arg(args, 1);
        const n_v = NodeFs37.readvSync(&.{ num(@floatFromInt(self.fd)), bufs_v.read(), pos_v.read() });
        if (pending != null) {
            n_v.drop();
            return .undef;
        }
        return Collection.make(false, &.{ str("bytesRead"), n_v, str("buffers"), bufs_v.read() });
    }

    pub fn writevHandle(self: *FsFileHandleObj, args: []const V) V {
        if (self.closed) return FsFdTable.throwEbadf("writev");
        const bufs_v = Builtins.arg(args, 0);
        const pos_v = Builtins.arg(args, 1);
        const n_v = NodeFs37.writevSync(&.{ num(@floatFromInt(self.fd)), bufs_v.read(), pos_v.read() });
        if (pending != null) {
            n_v.drop();
            return .undef;
        }
        return Collection.make(false, &.{ str("bytesWritten"), n_v, str("buffers"), bufs_v.read() });
    }

    pub fn appendFileHandle(self: *FsFileHandleObj, args: []const V) V {
        if (self.closed) return FsFdTable.throwEbadf("write");
        const ent = FsFdTable.getEntry(self.fd, "write", false, true) orelse return .undef;
        const eof = ent.file.length(global_io) catch |err| return NodeFs.throwFsError(err, "stat", "");
        const data_v = Builtins.arg(args, 0);
        if (FsFdTable.extractWritableBytes(data_v)) |raw| {
            const n = FsFdTable.writeBytesAt(ent, raw, eof) orelse return .undef;
            ent.pos = eof + @as(u64, @intCast(n));
            return .undef;
        }
        if (data_v.isStr()) {
            const n = FsFdTable.writeStringAt(
                ent,
                data_v.asStr().bytes,
                Builtins.arg(args, 1),
                eof,
            ) orelse return .undef;
            ent.pos = eof + @as(u64, @intCast(n));
            return .undef;
        }
        return Flow.throwError(
            "TypeError",
            "The \"data\" argument must be a string, Buffer, TypedArray, or DataView",
        );
    }

    pub fn makeEbadfVal(op: []const u8) V {
        const msg = std.fmt.allocPrint(
            allocator,
            "EBADF: bad file descriptor, {s}",
            .{op},
        ) catch @panic("out of memory");
        const value = Collection.make(
            false,
            &.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str("EBADF") },
        );
        value.asCol().is_error = true;
        return value;
    }

    pub fn handleStreamCloseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[1].asBool()) {
            FsFileHandleObj.closeHandle(st.items[0].asCol().data.fs_handle.?);
        }
        return .undef;
    }

    fn handleReadHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.streams) unreachable;
        const col = frame.receiver.asCol();
        const st = frame.env[0].asCol();
        if (st.items[5].asBool() or col.data.node_stream.?.destroyed) return .undef;
        const fh = st.items[0].asCol().data.fs_handle.?;
        const ent_opt = if (fh.closed) null else FsFdTable.table.getPtr(fh.fd);
        if (ent_opt == null or !ent_opt.?.readable) {
            st.items[5] = boolean(true);
            const err_v = makeEbadfVal("read");
            defer err_v.drop();
            NodeStream.destroyInternal(col, err_v);
            return .undef;
        }
        const ent = ent_opt.?;
        const offset: u64 = @intFromFloat(st.items[2].asNum());
        const has_end = st.items[3].asNum() >= 0.0;
        const end_pos: u64 = if (has_end) @intFromFloat(st.items[3].asNum()) else 0;
        const chunk_size: usize = @intFromFloat(st.items[4].asNum());

        if (has_end and offset > end_pos) {
            st.items[5] = boolean(true);
            if (st.items[1].asBool()) FsFileHandleObj.closeHandle(fh);
            _ = NodeStream.pushInternal(col, .nil, .undef);
            return .undef;
        }
        var to_read: usize = chunk_size;
        if (has_end) {
            const rem: u64 = (end_pos - offset) + 1;
            if (rem < to_read) to_read = @intCast(rem);
        }
        const buf = allocator.alloc(u8, to_read) catch @panic("out of memory");
        const n = ent.file.readPositionalAll(global_io, buf, offset) catch |err| {
            allocator.free(buf);
            st.items[5] = boolean(true);
            const err_v = NodeStreamIo.makeFsError(err, "read", "");
            defer err_v.drop();
            NodeStream.destroyInternal(col, err_v);
            return .undef;
        };

        if (n == 0) {
            allocator.free(buf);
            st.items[5] = boolean(true);
            if (st.items[1].asBool()) FsFileHandleObj.closeHandle(fh);
            _ = NodeStream.pushInternal(col, .nil, .undef);
            return .undef;
        }
        const chunk_bytes = if_blk_1: {
            if (n == buf.len) {
                break :if_blk_1 buf;
            }
            break :if_blk_1 allocator.realloc(buf, n) catch @panic("out of memory");
        };
        const next_off: u64 = offset + @as(u64, @intCast(n));
        st.items[2] = num(@floatFromInt(next_off));

        if (!st.items[6].asBool()) ent.pos = next_off;
        const buf_v = BufferBuiltin.makeFromRaw(chunk_bytes, true);
        defer buf_v.drop();
        _ = NodeStream.pushInternal(col, buf_v, .undef);
        if (n < to_read or (has_end and next_off > end_pos)) {
            st.items[5] = boolean(true);
            if (st.items[1].asBool()) FsFileHandleObj.closeHandle(fh);
            _ = NodeStream.pushInternal(col, .nil, .undef);
        }

        return .undef;
    }

    pub fn createReadStream(
        base: V,
        self: *FsFileHandleObj,
        args: []const V,
        default_enc: ?BufferEncoding,
    ) V {
        if (comptime !feat.streams) {
            fail("FileHandle.createReadStream requires stream runtime");
        } else {
            if (!use_arc) fail("node:stream requires ARC");
            if (self.closed) return FsFdTable.throwEbadf("read");
            const ent = FsFdTable.getEntry(self.fd, "read", true, false) orelse return .undef;
            const opt_v = Builtins.arg(args, 0);
            var spec = NodeStreamIo.parseReadOpts(opt_v) orelse return .undef;
            if (spec.enc == null and default_enc != null) spec.enc = default_enc;
            const has_start = opt_v.isCol() and opt_v.asCol().kind == .object and blk: {
                const sl = opt_v.asCol().lookup("start") orelse break :blk false;
                break :blk !sl.*.isUndef();
            };
            const start_pos: u64 = if (has_start) spec.start else ent.pos;
            const auto_close = NodeStream.optBool(opt_v, "autoClose", true);
            const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
            const emit_close = NodeStream.optBool(opt_v, "emitClose", true);
            s.* = .{
                .role = .readable,
                .encoding = spec.enc,
                .readable_hwm = spec.chunk_size,
                .emit_close = emit_close,
            };
            const st = Collection.make(true, &.{
                base.read(),
                boolean(auto_close),
                num(@floatFromInt(start_pos)),
                num(spec.end_f),
                num(@floatFromInt(spec.chunk_size)),
                boolean(false),
                boolean(has_start),
            });
            defer st.drop();
            s.read_hook = Callable.make(handleReadHook, 1, 0, &.{st.read()});
            const close_cb = Callable.make(handleStreamCloseFn, 0, 0, &.{st.read()});
            defer close_cb.drop();
            s.addListener("close", close_cb, true);
            StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
            return Collection.makeNodeStream(s);
        }
    }

    fn handleWriteHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.streams) unreachable;
        const st = frame.env[0].asCol();
        const chunk_v = Builtins.arg(frame.args, 0);
        const cb = Builtins.arg(frame.args, 2);
        const fh = st.items[0].asCol().data.fs_handle.?;
        const ent_opt = if (fh.closed) null else FsFdTable.table.getPtr(fh.fd);
        if (ent_opt == null or !ent_opt.?.writable) {
            cb.asCall().call(&.{makeEbadfVal("write")}).drop();
            return .undef;
        }
        const fallback: []const u8 = if (chunk_v.isStr())
            chunk_v.asStr().bytes
        else
            &.{};
        const bytes = BinaryViews.extractBytes(chunk_v) orelse fallback;
        const pos_opt: ?u64 = if (st.items[2].asNum() >= 0.0)
            @as(u64, @intFromFloat(st.items[2].asNum()))
        else
            null;
        const n = FsFdTable.writeBytesAt(ent_opt.?, bytes, pos_opt) orelse {
            cb.asCall().call(&.{Flow.caught()}).drop();
            return .undef;
        };
        if (pos_opt) |p| st.items[2] = num(@floatFromInt(p + @as(u64, @intCast(n))));
        cb.asCall().call(&.{}).drop();
        return .undef;
    }

    fn handleFinalHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.streams) unreachable;
        const st = frame.env[0].asCol();
        const cb = Builtins.arg(frame.args, 0);
        if (st.items[1].asBool()) {
            FsFileHandleObj.closeHandle(st.items[0].asCol().data.fs_handle.?);
        }
        cb.asCall().call(&.{}).drop();
        return .undef;
    }

    pub fn createWriteStream(base: V, self: *FsFileHandleObj, args: []const V) V {
        if (comptime !feat.streams) {
            fail("FileHandle.createWriteStream requires stream runtime");
        } else {
            if (!use_arc) fail("node:stream requires ARC");
            if (self.closed) return FsFdTable.throwEbadf("write");
            _ = FsFdTable.getEntry(self.fd, "write", false, true) orelse return .undef;
            const opt_v = Builtins.arg(args, 0);
            var ok = true;
            const enc = NodeStreamIo.parseEncodingOpt(opt_v, &ok);
            if (!ok) return .undef;
            var start_opt: ?u64 = null;
            if (opt_v.isCol() and opt_v.asCol().kind == .object) {
                if (!NodeStreamIo.parseOptInt(opt_v.asCol(), "start", false, &start_opt)) {
                    return .undef;
                }
            }
            const auto_close = NodeStream.optBool(opt_v, "autoClose", true);
            const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
            s.* = .{ .role = .writable, .encoding = enc, .emit_close = NodeStream.optBool(
                opt_v,
                "emitClose",
                true,
            ) };
            if (!StreamBp.applyNodeHwmOptions(s, opt_v)) {
                s.clearCallbacks();
                allocator.destroy(s);
                return .undef;
            }
            const pos_f: f64 = if (start_opt) |sp| @floatFromInt(sp) else -1.0;
            const st = Collection.make(true, &.{ base.read(), boolean(auto_close), num(pos_f) });
            defer st.drop();
            s.write_hook = Callable.make(handleWriteHook, 3, 0, &.{st.read()});
            s.final_hook = Callable.make(handleFinalHook, 1, 0, &.{st.read()});
            const close_cb = Callable.make(handleStreamCloseFn, 0, 0, &.{st.read()});
            defer close_cb.drop();
            s.addListener("close", close_cb, true);
            StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
            return Collection.makeNodeStream(s);
        }
    }

    const handleWebPullFn = FsHandleExtraOps.handleWebPullFn;
    const handleWebCancelFn = FsHandleExtraOps.handleWebCancelFn;
    const readableWebStream = FsHandleExtraOps.readableWebStream;
    const readLines = FsHandleExtraOps.readLines;
    const handleMethod = FsHandleExtraOps.handleMethod;
};
