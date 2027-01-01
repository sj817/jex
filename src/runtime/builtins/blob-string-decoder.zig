// StringDecoder runtime object and chunk decoder.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const BlobStringDecoderChunk = struct {
    pub const StringDecoderObjImpl = struct {
        enc: BufferEncoding,
        pending_buf: [4]u8 = @splat(0),
        pending_len: usize = 0,

        fn deinit(self: *StringDecoderObjImpl) void {
            allocator.destroy(self);
        }

        fn clone(self: *const StringDecoderObjImpl) *StringDecoderObjImpl {
            const copy = allocator.create(StringDecoderObjImpl) catch @panic("out of memory");
            copy.* = self.*;
            return copy;
        }
    };

    pub const StringDecoderBuiltin = struct {
        const eq = std.mem.eql;

        fn encodingName(enc: BufferEncoding) []const u8 {
            return switch (enc) {
                .utf8 => "utf8",
                .ascii => "ascii",
                .latin1 => "latin1",
                .hex => "hex",
                .base64 => "base64",
                .base64url => "base64url",
                .utf16le => "utf16le",
            };
        }

        fn create(args: []const V) V {
            defer Builtins.release(args);

            const enc = BufferBuiltin.parseEncoding(Builtins.arg(args, 0)) orelse
                return RtHelpers.throwCodeError("TypeError", "ERR_UNKNOWN_ENCODING", "Unknown encoding");
            const sd = allocator.create(StringDecoderObjImpl) catch @panic("out of memory");
            sd.* = .{ .enc = enc };
            return Collection.makeStringDecoder(sd);
        }

        fn getProperty(sd: *const StringDecoderObjImpl, name: []const u8) V {
            if (eq(u8, name, "encoding")) return str(encodingName(sd.enc));
            if (eq(u8, name, "write") or eq(u8, name, "end")) {
                fail("StringDecoder methods require direct calls");
            }

            return .undef;
        }

        fn isCont(b: u8) bool {
            return b >= 0x80 and b <= 0xBF;
        }

        fn isValidSecond(b0: u8, b1: u8) bool {
            if (b0 == 0xE0) return b1 >= 0xA0 and b1 <= 0xBF;
            if (b0 == 0xED) return b1 >= 0x80 and b1 <= 0x9F;
            if (b0 == 0xF0) return b1 >= 0x90 and b1 <= 0xBF;
            if (b0 == 0xF4) return b1 >= 0x80 and b1 <= 0x8F;
            return isCont(b1);
        }

        fn utf8TrailingIncomplete(bytes: []const u8) usize {
            if (bytes.len == 0) return 0;
            const b_last = bytes[bytes.len - 1];
            if (b_last >= 0xC2 and b_last <= 0xF4) return 1;
            if (bytes.len >= 2) {
                const b0 = bytes[bytes.len - 2];
                if (b0 >= 0xE0 and b0 <= 0xF4 and isValidSecond(b0, b_last)) return 2;
            }

            if (bytes.len >= 3) {
                const b0 = bytes[bytes.len - 3];
                const b1 = bytes[bytes.len - 2];
                if (b0 >= 0xF0 and b0 <= 0xF4 and isValidSecond(b0, b1) and isCont(b_last)) {
                    return 3;
                }
            }

            return 0;
        }

        fn decodeSlice(bytes: []const u8, enc: BufferEncoding) V {
            if (bytes.len == 0) return str("");
            if (enc == .utf8) {
                const decoded = TextCodecBuiltin.decodeUtf8(bytes, false).?;
                return if (decoded.len == 0)
                    str("")
                else
                    String.adopt(decoded);
            }

            return BufferBuiltin.decodeBytes(bytes, enc);
        }

        fn decodeChunk(sd: *StringDecoderObjImpl, input: []const u8, is_end: bool) V {
            if (sd.enc == .ascii or sd.enc == .latin1 or sd.enc == .hex) {
                sd.pending_len = 0;
                return decodeSlice(input, sd.enc);
            }

            var combined_buf: ?[]u8 = null;
            defer if (combined_buf) |buf| allocator.free(buf);

            const combined: []const u8 = if (sd.pending_len == 0) input else blk: {
                const total = sd.pending_len + input.len;
                const buf = allocator.alloc(u8, total) catch @panic("out of memory");
                @memcpy(buf[0..sd.pending_len], sd.pending_buf[0..sd.pending_len]);
                if (input.len > 0) @memcpy(buf[sd.pending_len..], input);
                combined_buf = buf;
                break :blk buf;
            };
            if (is_end) {
                sd.pending_len = 0;
                return decodeSlice(combined, sd.enc);
            }

            const hold: usize = if (sd.enc == .utf8)
                utf8TrailingIncomplete(combined)
            else
                combined.len % 3;
            const emit_len = combined.len - hold;
            sd.pending_len = hold;
            if (hold > 0) @memcpy(sd.pending_buf[0..hold], combined[emit_len..]);
            return decodeSlice(combined[0..emit_len], sd.enc);
        }

        fn extractView(v: V) ?[]const u8 {
            if (!v.isCol()) return null;
            return switch (v.asCol().kind) {
                .bytes => v.asCol().data.bytes.?.slice(),
                .typed_array => v.asCol().data.typed_array.?.byteSlice(),
                .data_view => v.asCol().data.data_view.?.slice(),
                else => null,
            };
        }

        fn method(comptime name: []const u8, base: V, args: []const V) V {
            const sd = base.asCol().data.string_decoder.?;
            if (comptime eq(u8, name, "write")) {
                if (!use_arc) fail("StringDecoder mutation requires ARC");
                const first = Builtins.arg(args, 0);
                if (first.isStr()) return first.read();
                const bytes = extractView(first) orelse return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"buf\" argument must be an instance of Buffer, TypedArray, DataView, or string",
                );
                return decodeChunk(sd, bytes, false);
            }

            if (comptime eq(u8, name, "end")) {
                if (!use_arc) fail("StringDecoder mutation requires ARC");
                const first = Builtins.arg(args, 0);
                if (first.isUndef()) return decodeChunk(sd, &.{}, true);
                if (first.isStr()) {
                    if (sd.pending_len == 0) return first.read();
                    const tail = decodeChunk(sd, &.{}, true);
                    defer tail.drop();

                    return String.concat(tail.asStr().bytes, first.asStr().bytes);
                }

                const bytes = extractView(first) orelse return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"buf\" argument must be an instance of Buffer, TypedArray, DataView, or string",
                );
                return decodeChunk(sd, bytes, true);
            }

            fail("unsupported StringDecoder method");
        }

        fn ctorThunk(frame: Frame) V {
            const sd_v = create(frame.args);
            if (pending != null) return .undef;
            if (use_arc and frame.receiver.isCol() and frame.receiver.asCol().kind == .object) {
                Collection.define(frame.receiver, str("\x00sd"), sd_v.read());
                Collection.define(
                    frame.receiver,
                    str("encoding"),
                    str(encodingName(sd_v.asCol().data.string_decoder.?.enc)),
                );
            }

            return sd_v;
        }

        fn invokeProto(comptime name: []const u8, frame: Frame) V {
            defer Builtins.release(frame.args);

            if (frame.receiver.isCol()) {
                const c = frame.receiver.asCol();
                if (c.kind == .string_decoder) return method(name, frame.receiver, frame.args);
                if (c.kind == .object) {
                    if (c.lookup("\x00sd")) |sl|
                        if (sl.*.isCol() and sl.asCol().kind == .string_decoder)
                            return method(name, sl.*, frame.args);
                    const sd = allocator.create(StringDecoderObjImpl) catch @panic("out of memory");
                    sd.* = .{ .enc = .utf8 };
                    const fresh = Collection.makeStringDecoder(sd);
                    defer fresh.drop();

                    return method(name, fresh, frame.args);
                }
            }

            return Flow.throwError("TypeError", "StringDecoder method called on incompatible receiver");
        }

        fn writeThunk(frame: Frame) V {
            return invokeProto("write", frame);
        }

        fn endThunk(frame: Frame) V {
            return invokeProto("end", frame);
        }

        fn ctorObject(args: []const V) V {
            Builtins.release(args);
            const ctor = Callable.make(ctorThunk, 1, 0, &.{});
            const proto = Collection.make(false, &.{
                str("write"), Callable.make(writeThunk, 1, 0, &.{}),
                str("end"),   Callable.make(endThunk, 1, 0, &.{}),
            });
            const p = CallableProps.ensureProps(ctor.asCall());
            p.appendPair(str("prototype"), proto);
            return ctor;
        }
    };
};
