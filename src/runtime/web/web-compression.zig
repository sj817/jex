// Native WHATWG CompressionStream and DecompressionStream built-in implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeZlib = _zls.NodeZlib;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebCompression = struct {
    const flate = std.compress.flate;
    const eq = std.mem.eql;

    fn parseFormat(v: V) ?flate.Container {
        if (!v.isStr()) return null;
        if (eq(u8, v.asStr().bytes, "gzip")) return .gzip;
        if (eq(u8, v.asStr().bytes, "deflate")) return .zlib;
        if (eq(u8, v.asStr().bytes, "deflate-raw")) return .raw;
        return null;
    }

    fn transformHook(frame: Frame) V {
        defer Builtins.release(frame.args);
        const chunk = Builtins.arg(frame.args, 0);
        const bytes = BinaryViews.extractBytes(chunk) orelse
            return Flow.throwError(
                "TypeError",
                "The provided value is not of type '(ArrayBuffer or ArrayBufferView)'",
            );
        if (bytes.len == 0) return .undef;
        const copy = allocator.dupe(u8, bytes) catch @panic("out of memory");
        const buf_v = BufferBuiltin.makeFromRaw(copy, false);
        frame.env[0].asCol().pushItem(buf_v);
        return .undef;
    }

    fn concatAndClear(chunks: *Collection) V {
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

    fn flushImpl(frame: Frame, comptime container: flate.Container, comptime is_decompress: bool) V {
        defer Builtins.release(frame.args);
        const ctrl = Builtins.arg(frame.args, 0);
        const rs_col = ctrl.asCol().data.web_stream.?.owner.?;
        const combined = concatAndClear(frame.env[0].asCol());
        if (comptime is_decompress) {
            if (combined.asCol().data.bytes.?.len == 0) {
                combined.drop();
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "Z_BUF_ERROR",
                    "Unexpected end of compressed data",
                );
            }
        }

        const out_v = if (comptime is_decompress)
            NodeZlib.decompressSync(&.{combined}, container)
        else
            NodeZlib.compressSync(&.{combined}, container);
        if (pending != null) {
            out_v.drop();
            if (comptime is_decompress) {
                if (pending.?.isCol()) {
                    if (pending.?.asCol().lookup("name")) |slot| slot.replace(str("TypeError"));
                }
            }

            return .undef;
        }

        const rs = rs_col.data.web_stream.?;
        if (out_v.asCol().data.bytes.?.len > 0 and rs.r_state == .readable and !rs.r_close_requested) {
            out_v.asCol().data.bytes.?.is_buffer = false;
            WebStreams.enqueueChunk(rs, out_v);
        } else {
            out_v.drop();
        }

        WebStreams.requestCloseReadable(rs);
        return .undef;
    }

    fn flushFor(comptime container: flate.Container, comptime is_decompress: bool) *const fn (Frame) V {
        return struct {
            fn flush(frame: Frame) V {
                return flushImpl(frame, container, is_decompress);
            }
        }.flush;
    }

    fn create(args: []const V, comptime is_decompress: bool) V {
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const container = parseFormat(Builtins.arg(args, 0)) orelse
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Unsupported compression format",
            );
        const rs = WebStreamObj.create(.readable);
        rs.r_started = true;
        const rs_v = Collection.makeWebStream(rs);
        const ws = WebStreamObj.create(.writable);
        ws.w_started = true;
        const ws_v = Collection.makeWebStream(ws);
        const chunks = Collection.make(true, &.{});
        defer chunks.drop();
        const xform_fn = Callable.make(transformHook, 2, 0, &.{chunks.read()});
        defer xform_fn.drop();
        const flush_cb: *const fn (Frame) V = switch (container) {
            .gzip => flushFor(.gzip, is_decompress),
            .zlib => flushFor(.zlib, is_decompress),
            .raw => flushFor(.raw, is_decompress),
        };
        const flush_fn = Callable.make(flush_cb, 1, 0, &.{chunks.read()});
        defer flush_fn.drop();
        WebStreamOps.attachTransformHooks(ws, rs_v.asCol(), xform_fn, flush_fn);
        const ts = WebStreamObj.create(if (is_decompress)
            .decompression
        else
            .compression);
        ts.t_readable = rs_v.asCol();
        ts.t_writable = ws_v.asCol();
        return Collection.makeWebStream(ts);
    }
};
