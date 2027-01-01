// Native node:fs FileHandle web stream and readLines helpers (FsHandleExtraOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const FsFdTable = _zls.FsFdTable;
const FsFileHandleObj = _zls.FsFileHandleObj;
const FsHandleExtra = _zls.FsHandleExtra;
const NodeFs = _zls.NodeFs;
const NodeReadline = _zls.NodeReadline;
const NodeStream = _zls.NodeStream;
const NodeStreamIo = _zls.NodeStreamIo;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const FsHandleExtraOps = struct {
    const appendFileHandle = FsHandleExtra.appendFileHandle;

    const createReadStream = FsHandleExtra.createReadStream;

    const createWriteStream = FsHandleExtra.createWriteStream;

    const eq = FsHandleExtra.eq;

    const handleStreamCloseFn = FsHandleExtra.handleStreamCloseFn;

    const makeEbadfVal = FsHandleExtra.makeEbadfVal;

    const readvHandle = FsHandleExtra.readvHandle;
    const writevHandle = FsHandleExtra.writevHandle;

    pub fn handleWebPullFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (comptime !feat.streams) unreachable;
        const st = frame.env[0].asCol();
        const ctrl_ws = Builtins.arg(frame.args, 0).asCol().data.web_stream.?;
        const fh = st.items[0].asCol().data.fs_handle.?;
        const ent_opt = if (fh.closed) null else FsFdTable.table.getPtr(fh.fd);
        if (ent_opt == null or !ent_opt.?.readable) {
            const err_v = makeEbadfVal("read");
            defer err_v.drop();
            _ = WebStreamOps.ctrlError(ctrl_ws, err_v);
            return .undef;
        }
        const ent = ent_opt.?;
        const chunk_size: usize = @intFromFloat(st.items[2].asNum());
        const buf = allocator.alloc(u8, chunk_size) catch @panic("out of memory");
        const n = ent.file.readPositionalAll(global_io, buf, ent.pos) catch |err| {
            allocator.free(buf);
            const err_v = NodeStreamIo.makeFsError(err, "read", "");
            defer err_v.drop();
            _ = WebStreamOps.ctrlError(ctrl_ws, err_v);
            return .undef;
        };

        if (n == 0) {
            allocator.free(buf);
            if (st.items[1].asBool()) FsFileHandleObj.closeHandle(fh);
            if (ctrl_ws.owner) |o| WebStreams.requestCloseReadable(o.data.web_stream.?);
            return .undef;
        }
        ent.pos += @as(u64, @intCast(n));
        const chunk_bytes = if_blk_1: {
            if (n == buf.len) {
                break :if_blk_1 buf;
            }
            break :if_blk_1 allocator.realloc(buf, n) catch @panic("out of memory");
        };
        const chunk_v = BufferBuiltin.makeFromRaw(chunk_bytes, false);

        defer chunk_v.drop();
        _ = WebStreamOps.ctrlEnqueue(ctrl_ws, chunk_v);
        return .undef;
    }

    pub fn handleWebCancelFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = frame.env[0].asCol();
        if (st.items[1].asBool()) {
            FsFileHandleObj.closeHandle(st.items[0].asCol().data.fs_handle.?);
        }
        return .undef;
    }

    pub fn readableWebStream(base: V, self: *FsFileHandleObj, args: []const V) V {
        if (comptime !feat.streams) {
            fail("FileHandle.readableWebStream requires stream runtime");
        } else {
            if (!use_arc) fail("Web Streams require ARC");
            if (self.closed) return FsFdTable.throwEbadf("read");
            _ = FsFdTable.getEntry(self.fd, "read", true, false) orelse return .undef;
            const opt_v = Builtins.arg(args, 0);
            var is_bytes = false;
            var chunk_size: usize = 16384;
            if (!opt_v.isUndef() and !opt_v.isNil()) {
                if (!opt_v.isCol() or opt_v.asCol().kind != .object) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options\" argument must be of type object",
                    );
                }
                if (opt_v.asCol().lookup("type")) |sl| {
                    if (!sl.*.isUndef()) {
                        if (sl.*.isStr() and eq(u8, sl.asStr().bytes, "bytes")) {
                            is_bytes = true;
                        } else {
                            return RtHelpers.throwCodeError(
                                "TypeError",
                                "ERR_INVALID_ARG_VALUE",
                                "The argument 'options.type' must be 'bytes' or undefined",
                            );
                        }
                    }
                }
                var hwm_opt: ?u64 = null;
                if (!NodeStreamIo.parseOptInt(opt_v.asCol(), "highWaterMark", false, &hwm_opt)) {
                    return .undef;
                }
                if (hwm_opt) |hwm| {
                    chunk_size = @max(
                        @as(usize, @intCast(@min(hwm, @as(u64, NodeStreamIo.max_chunk_size)))),
                        1,
                    );
                }
            }
            const auto_close = NodeStream.optBool(opt_v, "autoClose", false);
            const st = Collection.make(
                true,
                &.{ base.read(), boolean(auto_close), num(@floatFromInt(chunk_size)) },
            );
            defer st.drop();
            const pull_fn = Callable.make(handleWebPullFn, 1, 0, &.{st.read()});
            const cancel_fn = Callable.make(handleWebCancelFn, 1, 0, &.{st.read()});
            const src = if (is_bytes)
                Collection.make(
                    false,
                    &.{ str("type"), str("bytes"), str("pull"), pull_fn, str("cancel"), cancel_fn },
                )
            else
                Collection.make(false, &.{ str("pull"), pull_fn, str("cancel"), cancel_fn });
            return WebStreams.readableNew(&.{src});
        }
    }

    pub fn readLines(base: V, self: *FsFileHandleObj, args: []const V) V {
        if (comptime !feat.streams) {
            fail("FileHandle.readLines requires stream runtime");
        } else {
            if (!use_arc) fail("node:readline requires ARC");
            if (self.closed) return FsFdTable.throwEbadf("read");
            const auto_close = NodeStream.optBool(Builtins.arg(args, 0), "autoClose", true);
            const rs_v = createReadStream(base, self, args, .utf8);
            if (pending != null) {
                rs_v.drop();
                return .undef;
            }
            const rl_v = NodeReadline.createInterface(&.{rs_v}, true);
            if (pending != null) {
                rl_v.drop();
                return .undef;
            }
            if (auto_close) {
                const st = Collection.make(true, &.{ base.read(), boolean(true) });
                defer st.drop();
                const close_cb = Callable.make(handleStreamCloseFn, 0, 0, &.{st.read()});
                defer close_cb.drop();
                rl_v.asCol().data.readline.?.listeners[1].add(close_cb, true);
            }
            return rl_v;
        }
    }

    pub fn handleMethod(comptime name: []const u8, base: V, self: *FsFileHandleObj, args: []const V) V {
        if (comptime !feat.async_rt) {
            fail("Promise and async require async runtime");
        } else {
            if (comptime eq(u8, name, "readv")) {
                return NodeFs.wrapAsync(readvHandle(self, args));
            }
            if (comptime eq(u8, name, "writev")) {
                return NodeFs.wrapAsync(writevHandle(self, args));
            }
            if (comptime eq(u8, name, "utimes")) {
                return NodeFs.wrapAsync(
                    if (self.closed)
                        FsFdTable.throwEbadf("futime")
                    else
                        FsFdTable.futimesFd(
                            self.fd,
                            Builtins.arg(args, 0),
                            Builtins.arg(args, 1),
                        ),
                );
            }
            if (comptime eq(u8, name, "appendFile")) {
                return NodeFs.wrapAsync(appendFileHandle(self, args));
            }
            if (comptime eq(u8, name, "createReadStream")) {
                return createReadStream(base, self, args, null);
            }
            if (comptime eq(u8, name, "createWriteStream")) {
                return createWriteStream(base, self, args);
            }
            if (comptime eq(u8, name, "readableWebStream")) {
                return readableWebStream(base, self, args);
            }
            if (comptime eq(u8, name, "readLines")) return readLines(base, self, args);
            fail("unsupported FileHandle method");
        }
    }
};
