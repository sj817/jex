// Native ES2015 Reflect.*, Function/Object prototype methods,
// Annex B escape/unescape, and global navigator.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const Objects = _zls.Objects;
const ProxyOps = _zls.ProxyOps;
const ReflectOps = _zls.ReflectOps;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const FuncProtoOps = struct {
    const eq = std.mem.eql;

    fn copySlice(src: []const V) []V {
        const out = allocator.alloc(V, src.len) catch @panic("out of memory");
        for (src, 0..) |v, i| out[i] = v.read();
        return out;
    }

    fn boundThunk(frame: Frame) V {
        const orig_fn = frame.env[0];
        const bound_this = frame.env[1];
        const bound_args = frame.env[2].asCol().items;
        if (bound_args.len == 0) {
            return orig_fn.asCall().callWithReceiver(bound_this, frame.args);
        }
        const combined = allocator.alloc(V, bound_args.len + frame.args.len) catch @panic("out of memory");
        defer allocator.free(combined);
        for (bound_args, 0..) |v, i| combined[i] = v.read();
        @memcpy(combined[bound_args.len..], frame.args);
        return orig_fn.asCall().callWithReceiver(bound_this, combined);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        if (!base.isCall()) fail("Function.prototype method requires a callable target");
        if (comptime eq(u8, name, "call")) {
            const this_arg = Builtins.arg(args, 0);
            if (args.len <= 1) return base.asCall().callWithReceiver(this_arg, &.{});
            const owned = copySlice(args[1..]);
            defer allocator.free(owned);
            return base.asCall().callWithReceiver(this_arg, owned);
        }
        if (comptime eq(u8, name, "apply")) {
            const this_arg = Builtins.arg(args, 0);
            const arr = Builtins.arg(args, 1);
            if (arr.isNil() or arr.isUndef()) {
                return base.asCall().callWithReceiver(this_arg, &.{});
            }
            const owned = ReflectOps.createListFromArrayLike(arr) orelse return .undef;
            defer allocator.free(owned);
            return base.asCall().callWithReceiver(this_arg, owned);
        }
        if (comptime eq(u8, name, "bind")) {
            const this_arg = Builtins.arg(args, 0).read();
            const rest = if (args.len > 1) args[1..] else &.{};
            const copied = copySlice(rest);
            defer allocator.free(copied);
            const env_vals = &.{ base.read(), this_arg, Collection.make(true, copied) };
            return Callable.make(boundThunk, base.asCall().arity -| rest.len, 0, env_vals);
        }
        if (comptime eq(u8, name, "toString")) return str("function () { [native code] }");
        fail("unsupported Function.prototype method");
    }
};
pub const ObjectProtoOps = struct {
    const ta_names = [_][]const u8{
        "Int8Array",      "Uint8ClampedArray", "Int16Array",   "Uint16Array",  "Int32Array",
        "Uint32Array",    "Float16Array",      "Float32Array", "Float64Array", "BigInt64Array",
        "BigUint64Array",
    };

    const ws_names = [_][]const u8{
        "ReadableStream",
        "WritableStream",
        "TransformStream",
        "CompressionStream",
        "DecompressionStream",
        "ReadableStreamDefaultReader",
        "WritableStreamDefaultWriter",
        "ReadableStreamDefaultController",
        "WritableStreamDefaultController",
        "TransformStreamDefaultController",
    };

    fn collectionTag(c: *Collection) []const u8 {
        return switch (c.kind) {
            .array => "Array",
            .object => blk: {
                if (comptime feat.symbol) {
                    if (c.lookupSymbol(SymbolRuntime.TO_STRING_TAG_ID)) |s| {
                        if (s.*.isStr()) break :blk s.asStr().bytes;
                    }
                }

                if (c.lookup("\x00tag")) |s| {
                    if (s.*.isStr()) break :blk s.asStr().bytes;
                }

                if (c.is_class) break :blk "Function";
                if (c.is_dom_exception) break :blk "DOMException";
                break :blk if (c.is_error) "Error" else "Object";
            },
            .map => "Map",
            .set => "Set",
            .weak_map => "WeakMap",
            .weak_set => "WeakSet",
            .bigint => "BigInt",
            .symbol => "Symbol",
            .date => "Date",
            .regexp => "RegExp",
            .promise => "Promise",

            .async_frame => af_blk: {
                if (comptime !feat.async_rt) break :af_blk "Object";
                if (c.data.async_frame.?.gen_mode == .async_gen) break :af_blk "AsyncGenerator";
                break :af_blk "Generator";
            },
            .bytes => "Uint8Array",
            .array_buffer => "ArrayBuffer",
            .data_view => "DataView",

            .typed_array => ta_blk: {
                if (comptime !feat.binary) break :ta_blk "Object";
                break :ta_blk ta_names[@intFromEnum(c.data.typed_array.?.elem_kind)];
            },
            .url => "URL",
            .search_params => "URLSearchParams",
            .text_codec => tc_blk: {
                if (comptime !feat.binary) break :tc_blk "Object";
                if (c.data.text_codec.?.mode == .encoder) break :tc_blk "TextEncoder";
                break :tc_blk "TextDecoder";
            },
            .headers => "Headers",
            .http_request => "Request",
            .http_response => "Response",
            .form_data => "FormData",
            .blob => bl_blk: {
                if (comptime !feat.binary) break :bl_blk "Object";
                break :bl_blk if (c.data.blob.?.is_file) "File" else "Blob";
            },
            .web_event => we_blk: {
                if (comptime !feat.events) break :we_blk "Object";
                if (c.data.web_event.?.is_custom) break :we_blk "CustomEvent";
                break :we_blk "Event";
            },
            .event_target => "EventTarget",
            .abort_signal => "AbortSignal",
            .abort_controller => "AbortController",
            .web_stream => ws_blk: {
                if (comptime !feat.streams) break :ws_blk "Object";
                break :ws_blk ws_names[@intFromEnum(c.data.web_stream.?.kind)];
            },
            .web_socket => "WebSocket",
            .message_channel => "MessageChannel",
            .message_port => "MessagePort",
            .broadcast_channel => "BroadcastChannel",
            .crypto_key => "CryptoKey",
            .proxy => px_blk: {
                if (comptime !feat.proxy) break :px_blk "Object";
                if (c.data.proxy.?.is_callable) break :px_blk "Function";
                break :px_blk "Object";
            },
            else => "Object",
        };
    }

    fn proxyToString(v: V) V {
        if (comptime feat.proxy) {
            const is_arr = ProxyOps.isArray(v);
            if (pending != null) return .undef;
            const fallback: []const u8 = if (is_arr.truthy())
                "Array"
            else if (v.asCol().data.proxy.?.is_callable)
                "Function"
            else
                "Object";
            if (comptime feat.symbol) {
                const sym = SymbolRuntime.makeWellKnown(SymbolRuntime.TO_STRING_TAG_ID, "Symbol.toStringTag");
                defer sym.drop();
                const tag_v = ProxyOps.trapGet(v, sym, v);
                defer tag_v.drop();
                if (pending != null) return .undef;
                if (tag_v.isStr()) {
                    const parts = &.{ "[object ", tag_v.asStr().bytes, "]" };
                    return String.adopt(std.mem.concat(allocator, u8, parts) catch @panic("out of memory"));
                }
            }

            const parts = &.{ "[object ", fallback, "]" };
            return String.adopt(std.mem.concat(allocator, u8, parts) catch @panic("out of memory"));
        } else unreachable;
    }

    fn toStringCall(args: []const V) V {
        defer Builtins.release(args);
        const arg0 = Builtins.arg(args, 0);
        return switch (arg0.view()) {
            .undef => str("[object Undefined]"),
            .nil => str("[object Null]"),
            .boolean => str("[object Boolean]"),
            .num => str("[object Number]"),
            .str => str("[object String]"),
            .callable => |cb| switch (cb.fn_kind) {
                .normal => str("[object Function]"),
                .async_fn => str("[object AsyncFunction]"),
                .gen_fn => str("[object GeneratorFunction]"),
                .async_gen_fn => str("[object AsyncGeneratorFunction]"),
            },
            .collection => |c| blk: {
                if (comptime feat.proxy) {
                    if (c.kind == .proxy) break :blk proxyToString(arg0);
                }
                const parts = &.{ "[object ", collectionTag(c), "]" };
                break :blk String.adopt(std.mem.concat(allocator, u8, parts) catch @panic("out of memory"));
            },
        };
    }

    const hasOwnCall = Objects.objectHasOwn;
};
