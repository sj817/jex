// Native node:zlib Brotli codec (sync, async callback, and streaming Transform; gated by feat.brotli).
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
const Microtasks = _zls.Microtasks;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeZlib = _zls.NodeZlib;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeZlibBrotli = struct {
    const BrotliEncoderState = opaque {};
    const BrotliDecoderState = opaque {};

    const BROTLI_OPERATION_PROCESS: c_int = 0;
    const BROTLI_OPERATION_FLUSH: c_int = 1;
    const BROTLI_OPERATION_FINISH: c_int = 2;

    const BROTLI_DECODER_RESULT_ERROR: c_int = 0;
    const BROTLI_DECODER_RESULT_SUCCESS: c_int = 1;
    const BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT: c_int = 2;
    const BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT: c_int = 3;

    const chunk_buf_size: usize = 16384;
    const empty_byte: [1]u8 = .{0};

    extern "c" fn BrotliEncoderCreateInstance(
        alloc_func: ?*const anyopaque,
        free_func: ?*const anyopaque,
        opaque_ptr: ?*anyopaque,
    ) ?*BrotliEncoderState;
    extern "c" fn BrotliEncoderDestroyInstance(state: *BrotliEncoderState) void;
    extern "c" fn BrotliEncoderSetParameter(state: *BrotliEncoderState, param: c_int, value: u32) c_int;
    extern "c" fn BrotliEncoderCompressStream(
        state: *BrotliEncoderState,
        op: c_int,
        available_in: *usize,
        next_in: *[*]const u8,
        available_out: *usize,
        next_out: *[*]u8,
        total_out: ?*usize,
    ) c_int;
    extern "c" fn BrotliEncoderIsFinished(state: *BrotliEncoderState) c_int;

    extern "c" fn BrotliDecoderCreateInstance(
        alloc_func: ?*const anyopaque,
        free_func: ?*const anyopaque,
        opaque_ptr: ?*anyopaque,
    ) ?*BrotliDecoderState;
    extern "c" fn BrotliDecoderDestroyInstance(state: *BrotliDecoderState) void;
    extern "c" fn BrotliDecoderSetParameter(state: *BrotliDecoderState, param: c_int, value: u32) c_int;
    extern "c" fn BrotliDecoderDecompressStream(
        state: *BrotliDecoderState,
        available_in: *usize,
        next_in: *[*]const u8,
        available_out: *usize,
        next_out: *[*]u8,
        total_out: ?*usize,
    ) c_int;
    extern "c" fn BrotliDecoderIsFinished(state: *const BrotliDecoderState) c_int;
    extern "c" fn BrotliDecoderGetErrorCode(state: *const BrotliDecoderState) c_int;

    const CodecHandle = union(enum) {
        enc: *BrotliEncoderState,
        dec: *BrotliDecoderState,
    };

    const StreamEntry = struct {
        id: u64,
        state: CodecHandle,
        had_input: bool = false,
    };

    var stream_states: std.ArrayList(StreamEntry) = .empty;
    var next_stream_id: u64 = 1;

    fn destroyHandle(handle: CodecHandle) void {
        switch (handle) {
            .enc => |e| BrotliEncoderDestroyInstance(e),
            .dec => |d| BrotliDecoderDestroyInstance(d),
        }
    }

    fn throwBrotliDecodeError(dec: *const BrotliDecoderState, msg: []const u8) V {
        const err_code = BrotliDecoderGetErrorCode(dec);
        const value = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), str(msg),
            str("code"),    str("Z_DATA_ERROR"),
            str("errno"),   num(@floatFromInt(err_code)),
        });
        value.asCol().is_error = true;
        pending = value;
        return .undef;
    }

    fn parseParamKey(key_v: V) ?c_int {
        if (key_v.isStr()) {
            if (key_v.asStr().bytes.len == 0) return null;
            return std.fmt.parseInt(c_int, key_v.asStr().bytes, 10) catch null;
        }
        if (key_v.isNum()) {
            const n = key_v.asNum();
            if (!std.math.isFinite(n) or @trunc(n) != n) return null;
            const lo: f64 = @floatFromInt(std.math.minInt(c_int));
            const hi: f64 = @floatFromInt(std.math.maxInt(c_int));
            if (n < lo or n > hi) return null;
            return @intFromFloat(n);
        }
        return null;
    }

    fn parseParamValue(val_v: V) ?u32 {
        if (val_v.isBool()) {
            if (val_v.asBool()) return 1;
            return 0;
        }
        if (val_v.isNum()) {
            const n = val_v.asNum();
            if (!std.math.isFinite(n) or @trunc(n) != n or n < 0.0 or n > 4294967295.0) {
                _ = RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "Brotli parameter value is out of range",
                );
                return null;
            }
            return @intFromFloat(n);
        }
        _ = RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Brotli parameter value must be a number or boolean",
        );
        return null;
    }

    fn applyParams(handle: CodecHandle, opts_arg: V) bool {
        if (opts_arg.isUndef() or opts_arg.isNil()) return true;
        if (!opts_arg.isCol() or opts_arg.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
            return false;
        }
        const params_slot = opts_arg.asCol().lookup("params") orelse return true;
        if (params_slot.*.isUndef() or params_slot.*.isNil()) return true;
        if (!params_slot.*.isCol() or params_slot.*.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.params\" property must be of type object",
            );
            return false;
        }
        params_slot.*.asCol().ensurePairs();
        const items = params_slot.*.asCol().items;
        var i: usize = 0;
        while (i + 1 < items.len) : (i += 2) {
            const key_v = items[i];
            const val_v = items[i + 1];
            if (!key_v.isStr() and !key_v.isNum()) continue;
            if (key_v.isStr() and key_v.asStr().bytes.len > 0 and key_v.asStr().bytes[0] == 0) {
                continue;
            }
            if (val_v.isUndef()) continue;
            const param = parseParamKey(key_v) orelse {
                _ = RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_BROTLI_INVALID_PARAM",
                    "Invalid Brotli parameter key",
                );
                return false;
            };
            const val = parseParamValue(val_v) orelse return false;
            const ok = switch (handle) {
                .enc => |e| BrotliEncoderSetParameter(e, param, val),
                .dec => |d| BrotliDecoderSetParameter(d, param, val),
            };
            if (ok == 0) {
                _ = RtHelpers.throwCodeError("RangeError", "ERR_BROTLI_INVALID_PARAM", "Invalid Brotli parameter");
                return false;
            }
        }
        return true;
    }

    fn encodePump(enc: *BrotliEncoderState, input: []const u8, op: c_int, out: *std.ArrayList(u8)) bool {
        var avail_in: usize = input.len;
        var next_in: [*]const u8 = if (input.len > 0) input.ptr else &empty_byte;
        var scratch: [chunk_buf_size]u8 = undefined;
        while (true) {
            var avail_out: usize = scratch.len;
            var next_out: [*]u8 = &scratch;
            if (BrotliEncoderCompressStream(enc, op, &avail_in, &next_in, &avail_out, &next_out, null) == 0) {
                _ = NodeZlib.throwZlibError("Z_DATA_ERROR", "Brotli compression failed");
                return false;
            }
            const written = scratch.len - avail_out;
            if (written > 0) {
                if (written > BufferBuiltin.max_bytes - out.items.len) {
                    _ = NodeZlib.throwZlibError(
                        "Z_BUF_ERROR",
                        "Compressed output exceeds maximum buffer size",
                    );
                    return false;
                }
                out.appendSlice(allocator, scratch[0..written]) catch @panic("out of memory");
            }
            if (op == BROTLI_OPERATION_FINISH) {
                if (BrotliEncoderIsFinished(enc) != 0) break;
            } else if (avail_in == 0 and avail_out > 0) {
                break;
            }
        }
        return true;
    }

    fn decodePump(
        dec: *BrotliDecoderState,
        input: []const u8,
        require_finish: bool,
        out: *std.ArrayList(u8),
    ) bool {
        var avail_in: usize = input.len;
        var next_in: [*]const u8 = if (input.len > 0) input.ptr else &empty_byte;
        var scratch: [chunk_buf_size]u8 = undefined;
        while (true) {
            var avail_out: usize = scratch.len;
            var next_out: [*]u8 = &scratch;
            const res = BrotliDecoderDecompressStream(dec, &avail_in, &next_in, &avail_out, &next_out, null);
            const written = scratch.len - avail_out;
            if (written > 0) {
                if (written > BufferBuiltin.max_bytes - out.items.len) {
                    _ = NodeZlib.throwZlibError(
                        "Z_BUF_ERROR",
                        "Decompressed output exceeds maximum buffer size",
                    );
                    return false;
                }
                out.appendSlice(allocator, scratch[0..written]) catch @panic("out of memory");
            }
            if (res == BROTLI_DECODER_RESULT_SUCCESS) break;
            if (res == BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT) continue;
            if (res == BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT) {
                if (require_finish) {
                    _ = throwBrotliDecodeError(dec, "Brotli decompression failed: unexpected end of file");
                    return false;
                }
                break;
            }
            _ = throwBrotliDecodeError(dec, "Brotli decompression failed");
            return false;
        }
        if (require_finish and BrotliDecoderIsFinished(dec) == 0) {
            _ = throwBrotliDecodeError(dec, "Brotli decompression failed: unexpected end of file");
            return false;
        }
        return true;
    }

    fn compressSync(args: []const V) V {
        defer Builtins.release(args);
        const input = NodeZlib.extractInput(Builtins.arg(args, 0)) orelse return .undef;
        const enc = BrotliEncoderCreateInstance(null, null, null) orelse
            return NodeZlib.throwZlibError("Z_MEM_ERROR", "Failed to initialize Brotli encoder");
        defer BrotliEncoderDestroyInstance(enc);
        if (!applyParams(.{ .enc = enc }, Builtins.arg(args, 1))) return .undef;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        if (!encodePump(enc, input, BROTLI_OPERATION_FINISH, &out)) return .undef;
        const bytes = out.toOwnedSlice(allocator) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn decompressSync(args: []const V) V {
        defer Builtins.release(args);
        const input = NodeZlib.extractInput(Builtins.arg(args, 0)) orelse return .undef;
        const dec = BrotliDecoderCreateInstance(null, null, null) orelse
            return NodeZlib.throwZlibError("Z_MEM_ERROR", "Failed to initialize Brotli decoder");
        defer BrotliDecoderDestroyInstance(dec);
        if (!applyParams(.{ .dec = dec }, Builtins.arg(args, 1))) return .undef;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        if (!decodePump(dec, input, true, &out)) return .undef;
        const bytes = out.toOwnedSlice(allocator) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(bytes, true);
    }

    fn cbThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb = frame.env[0];
        const count = frame.env.len - 1;
        var call_args: [2]V = undefined;
        for (frame.env[1..], 0..) |v, i| call_args[i] = v.read();
        cb.asCall().call(call_args[0..count]).drop();
        return .undef;
    }

    fn runAsync(args: []const V, comptime is_decompress: bool) V {
        if (comptime !feat.async_rt) unreachable;
        if (!use_arc) fail("callback zlib APIs require ARC");
        defer Builtins.release(args);
        if (args.len == 0 or !args[args.len - 1].isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        const cb = args[args.len - 1];
        const prefix = args[0 .. args.len - 1];
        const cloned = allocator.alloc(V, prefix.len) catch @panic("out of memory");
        defer allocator.free(cloned);
        for (prefix, 0..) |v, i| cloned[i] = v.read();
        const res =
            if (comptime is_decompress)
                decompressSync(cloned)
            else
                compressSync(cloned);
        if (pending != null) {
            const err_v = Flow.caught();
            res.drop();
            Microtasks.enqueue(.{ .callback = Callable.make(cbThunk, 0, 0, &.{ cb.read(), err_v }) });
        } else {
            Microtasks.enqueue(.{ .callback = Callable.make(cbThunk, 0, 0, &.{ cb.read(), V.nil, res }) });
        }
        return .undef;
    }

    fn compressAsync(args: []const V) V {
        return runAsync(args, false);
    }

    fn decompressAsync(args: []const V) V {
        return runAsync(args, true);
    }

    fn findStream(id: u64) ?*StreamEntry {
        for (stream_states.items) |*slot| {
            if (slot.id == id) return slot;
        }
        return null;
    }

    fn takeStream(id: u64) ?StreamEntry {
        for (stream_states.items, 0..) |slot, idx| {
            if (slot.id == id) return stream_states.swapRemove(idx);
        }
        return null;
    }

    fn closeStream(id: u64) void {
        if (takeStream(id)) |slot| destroyHandle(slot.state);
    }

    fn finishStreamCb(cb: V, out: *std.ArrayList(u8)) void {
        if (out.items.len > 0) {
            const owned = out.toOwnedSlice(allocator) catch @panic("out of memory");
            cb.asCall().call(&.{ V.nil, BufferBuiltin.makeFromRaw(owned, true) }).drop();
        } else {
            cb.asCall().call(&.{}).drop();
        }
    }

    fn transformHook(frame: Frame) V {
        if (comptime !feat.streams) unreachable;
        defer Builtins.release(frame.args);
        const chunk_v = Builtins.arg(frame.args, 0);
        const cb = Builtins.arg(frame.args, 2);
        const id: u64 = @intFromFloat(frame.env[0].asNum());
        const slot = findStream(id) orelse {
            cb.asCall().call(&.{}).drop();
            return .undef;
        };
        const bytes: []const u8 = BinaryViews.extractBytes(chunk_v) orelse
            if (chunk_v.isStr()) chunk_v.asStr().bytes else &.{};
        if (bytes.len == 0) {
            cb.asCall().call(&.{}).drop();
            return .undef;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const ok = switch (slot.state) {
            .enc => |enc| encodePump(enc, bytes, BROTLI_OPERATION_PROCESS, &out),
            .dec => |dec| blk: {
                slot.had_input = true;
                break :blk decodePump(dec, bytes, false, &out);
            },
        };
        if (!ok or pending != null) {
            closeStream(id);
            cb.asCall().call(&.{Flow.caught()}).drop();
            return .undef;
        }
        finishStreamCb(cb, &out);
        return .undef;
    }

    fn flushHook(frame: Frame) V {
        if (comptime !feat.streams) unreachable;
        defer Builtins.release(frame.args);
        const cb = Builtins.arg(frame.args, 0);
        const id: u64 = @intFromFloat(frame.env[0].asNum());
        const slot = takeStream(id) orelse {
            cb.asCall().call(&.{}).drop();
            return .undef;
        };
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const ok = switch (slot.state) {
            .enc => |enc| blk: {
                defer BrotliEncoderDestroyInstance(enc);
                break :blk encodePump(enc, &.{}, BROTLI_OPERATION_FINISH, &out);
            },
            .dec => |dec| blk: {
                defer BrotliDecoderDestroyInstance(dec);
                if (!slot.had_input or BrotliDecoderIsFinished(dec) != 0) break :blk true;
                break :blk decodePump(dec, &.{}, true, &out);
            },
        };
        if (!ok or pending != null) {
            cb.asCall().call(&.{Flow.caught()}).drop();
            return .undef;
        }
        finishStreamCb(cb, &out);
        return .undef;
    }

    fn parseStreamEncoding(opts_arg: V, enc_out: *?BufferEncoding) bool {
        enc_out.* = null;
        if (!opts_arg.isCol() or opts_arg.asCol().kind != .object) return true;
        const sl = opts_arg.asCol().lookup("encoding") orelse return true;
        if (sl.*.isUndef() or sl.*.isNil()) return true;
        enc_out.* = BufferBuiltin.parseEncoding(sl.*) orelse {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            return false;
        };
        return true;
    }

    fn createStream(args: []const V, comptime is_decompress: bool) V {
        if (comptime !feat.streams) unreachable;
        if (!use_arc) fail("node:stream requires ARC");
        defer Builtins.release(args);
        const opts_arg = Builtins.arg(args, 0);
        if (!opts_arg.isUndef() and
            !opts_arg.isNil() and
            (!opts_arg.isCol() or opts_arg.asCol().kind != .object))
        {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        var enc_opt: ?BufferEncoding = null;
        if (!parseStreamEncoding(opts_arg, &enc_opt)) return .undef;
        const handle: CodecHandle = if (comptime is_decompress) blk: {
            const dec = BrotliDecoderCreateInstance(null, null, null) orelse
                return NodeZlib.throwZlibError("Z_MEM_ERROR", "Failed to initialize Brotli decoder");
            break :blk .{ .dec = dec };
        } else blk: {
            const enc = BrotliEncoderCreateInstance(null, null, null) orelse
                return NodeZlib.throwZlibError("Z_MEM_ERROR", "Failed to initialize Brotli encoder");
            break :blk .{ .enc = enc };
        };
        if (!applyParams(handle, opts_arg)) {
            destroyHandle(handle);
            return .undef;
        }
        const id = next_stream_id;
        next_stream_id += 1;
        stream_states.append(allocator, .{ .id = id, .state = handle }) catch @panic("out of memory");
        const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
        s.* = .{ .role = .transform, .encoding = enc_opt };
        s.transform_hook = Callable.make(transformHook, 3, 0, &.{num(@floatFromInt(id))});
        s.flush_hook = Callable.make(flushHook, 1, 0, &.{num(@floatFromInt(id))});
        StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
        const res = Collection.makeNodeStream(s);
        const tag = if (comptime is_decompress)
            "ZlibBrotliDecompress"
        else
            "ZlibBrotliCompress";
        CallableProps.ensureExpando(res.asCol()).appendPair(str("\x00tag"), str(tag));
        return res;
    }

    fn createCompress(args: []const V) V {
        return createStream(args, false);
    }

    fn createDecompress(args: []const V) V {
        return createStream(args, true);
    }

    fn cleanup() void {
        for (stream_states.items) |slot| destroyHandle(slot.state);
        stream_states.deinit(allocator);
        stream_states = .empty;
    }
};
