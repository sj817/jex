// Native WHATWG Web Stream extras (QueuingStrategy, TextEncoderStream, TextDecoderStream) and Web
// Event subclasses (MessageEvent, CloseEvent).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Iterator = _zls.Iterator;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const V = _zls.V;
const WebStreamOps = _zls.WebStreamOps;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const WebExtras = struct {
    const eq = std.mem.eql;

    const EventFlags = struct { bubbles: bool = false, cancelable: bool = false, composed: bool = false };

    fn byteLengthSizeThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const chunk = Builtins.arg(frame.args, 0);
        if (!chunk.isCol()) return .undef;
        const c = chunk.asCol();
        return switch (c.kind) {
            .array_buffer => if (comptime feat.binary)
                Builtins.size(if (c.data.array_buffer.?.detached)
                    0
                else
                    c.data.array_buffer.?.storage.data.len)
            else
                .undef,
            .bytes => if (comptime feat.binary)
                Builtins.size(c.data.bytes.?.len)
            else
                .undef,
            .typed_array => if (comptime feat.binary)
                Builtins.size(c.data.typed_array.?.byteLen())
            else
                .undef,
            .data_view => if (comptime feat.binary)
                Builtins.size(c.data.data_view.?.byte_len)
            else
                .undef,
            .object => if (c.lookup("byteLength")) |slot| slot.read() else .undef,
            else => .undef,
        };
    }

    fn countSizeThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return num(1);
    }

    fn makeStrategy(args: []const V, comptime tag_name: []const u8, cb: *const fn (Frame) V, arity: usize) V {
        defer Builtins.release(args);
        const init_v = Builtins.arg(args, 0);
        if (!init_v.isCol() or init_v.asCol().kind != .object) {
            return Flow.throwError("TypeError", tag_name ++ " constructor requires an init object");
        }

        const hwm_slot = init_v.asCol().lookup("highWaterMark") orelse return Flow.throwError(
            "TypeError",
            tag_name ++ " requires highWaterMark",
        );
        if (hwm_slot.*.isUndef() or hwm_slot.*.isCol() or hwm_slot.*.isCall()) {
            return Flow.throwError("TypeError", tag_name ++ " highWaterMark must be a number");
        }

        return Collection.make(false, &.{
            str("\x00tag"),       str(tag_name),
            str("highWaterMark"), num(NumberBuiltin.toNumber(hwm_slot.*)),
            str("size"),          Callable.make(cb, arity, 0, &.{}),
        });
    }

    fn byteLengthStrategyNew(args: []const V) V {
        return makeStrategy(args, "ByteLengthQueuingStrategy", byteLengthSizeThunk, 1);
    }

    fn countStrategyNew(args: []const V) V {
        return makeStrategy(args, "CountQueuingStrategy", countSizeThunk, 0);
    }

    fn textEncTransformFn(frame: Frame) V {
        if (comptime !feat.streams or !feat.binary) unreachable;
        defer Builtins.release(frame.args);
        const text = RtHelpers.toWebString(Builtins.arg(frame.args, 0));
        if (text.len == 0) {
            allocator.free(text);
            return .undef;
        }

        const bytes_v = BufferBuiltin.makeFromRaw(text, false);
        defer bytes_v.drop();
        return WebStreamOps.ctrlEnqueue(Builtins.arg(frame.args, 1).asCol().data.web_stream.?, bytes_v);
    }

    fn textEncoderStreamNew(args: []const V) V {
        if (comptime !feat.streams or !feat.binary) unreachable;
        if (!use_arc) fail("Web Streams require ARC");
        defer Builtins.release(args);
        const transformer = Collection.make(
            false,
            &.{ str("transform"), Callable.make(textEncTransformFn, 2, 0, &.{}) },
        );
        const ts_v = WebStreams.transformNew(&.{transformer});
        if (pending != null) {
            ts_v.drop();
            return .undef;
        }

        defer ts_v.drop();
        const ts = ts_v.asCol().data.web_stream.?;
        return Collection.make(false, &.{
            str("\x00tag"),  str("TextEncoderStream"),
            str("encoding"), str("utf-8"),
            str("readable"), ts.t_readable.?.read(),
            str("writable"), ts.t_writable.?.read(),
        });
    }

    fn textDecEmit(ctrl_v: V, out_v: V) V {
        if (comptime !feat.streams or !feat.binary) unreachable;
        defer out_v.drop();
        if (pending != null) return .undef;
        if (out_v.isStr() and out_v.asStr().bytes.len > 0) {
            return WebStreamOps.ctrlEnqueue(ctrl_v.asCol().data.web_stream.?, out_v);
        }

        return .undef;
    }

    fn textDecTransformFn(frame: Frame) V {
        if (comptime !feat.streams or !feat.binary) unreachable;
        defer Builtins.release(frame.args);
        const opt = Collection.make(false, &.{ str("stream"), boolean(true) });
        defer opt.drop();
        return textDecEmit(
            Builtins.arg(frame.args, 1),
            TextCodecBuiltin.decode(
                frame.env[0].asCol().data.text_codec.?,
                &.{ Builtins.arg(frame.args, 0), opt },
            ),
        );
    }

    fn textDecFlushFn(frame: Frame) V {
        if (comptime !feat.streams or !feat.binary) unreachable;
        defer Builtins.release(frame.args);
        return textDecEmit(
            Builtins.arg(frame.args, 0),
            TextCodecBuiltin.decode(frame.env[0].asCol().data.text_codec.?, &.{}),
        );
    }

    fn textDecoderStreamNew(args: []const V) V {
        if (comptime !feat.streams or !feat.binary) unreachable;
        if (!use_arc) fail("Web Streams require ARC");
        const dec_v = TextCodecBuiltin.decoderNew(args);
        if (pending != null) {
            dec_v.drop();
            return .undef;
        }

        defer dec_v.drop();
        const tc = dec_v.asCol().data.text_codec.?;
        const transformer = Collection.make(false, &.{
            str("transform"), Callable.make(textDecTransformFn, 2, 0, &.{dec_v.read()}),
            str("flush"),     Callable.make(textDecFlushFn, 1, 0, &.{dec_v.read()}),
        });
        const ts_v = WebStreams.transformNew(&.{transformer});
        if (pending != null) {
            ts_v.drop();
            return .undef;
        }

        defer ts_v.drop();
        const ts = ts_v.asCol().data.web_stream.?;
        return Collection.make(false, &.{
            str("\x00tag"),   str("TextDecoderStream"),
            str("encoding"),
            str(if (tc.label == .utf8)
                "utf-8"
            else
                "windows-1252"),
            str("fatal"),     boolean(tc.fatal),
            str("ignoreBOM"), boolean(tc.ignore_bom),
            str("readable"),  ts.t_readable.?.read(),
            str("writable"),  ts.t_writable.?.read(),
        });
    }

    fn preventDefaultThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (!use_arc) fail("Event mutation requires ARC");
        if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) {
            const c = frame.receiver.asCol();
            if (c.lookup("cancelable")) |cs| {
                if (cs.truthy()) {
                    if (c.lookup("defaultPrevented")) |dp| dp.replace(boolean(true));
                }
            }
        }

        return .undef;
    }

    fn stopPropThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (!use_arc) fail("Event mutation requires ARC");
        if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object) {
            if (frame.receiver.asCol().lookup("cancelBubble")) |cb| cb.replace(boolean(true));
        }

        return .undef;
    }

    fn readEventInitFlags(obj: *Collection) EventFlags {
        return .{
            .bubbles = if (obj.lookup("bubbles")) |s| s.truthy() else false,
            .cancelable = if (obj.lookup("cancelable")) |s| s.truthy() else false,
            .composed = if (obj.lookup("composed")) |s| s.truthy() else false,
        };
    }

    fn optStr(obj: *Collection, key: []const u8) V {
        if (obj.lookup(key)) |s| {
            if (!s.*.isUndef()) return String.adopt(RtHelpers.toWebString(s.*));
        }

        return str("");
    }

    fn optVal(obj: *Collection, key: []const u8) V {
        if (obj.lookup(key)) |s| {
            if (!s.*.isUndef()) return s.read();
        }

        return .nil;
    }

    fn collectPorts(init_obj: *Collection) ?V {
        const slot = init_obj.lookup("ports") orelse return Collection.make(true, &.{});
        if (slot.*.isUndef()) return Collection.make(true, &.{});
        if (!Iterator.canIterate(slot.*) or slot.*.isStr()) {
            _ = Flow.throwError("TypeError", "MessageEventInit ports must be iterable");
            return null;
        }

        var pack: Pack = .{};
        defer pack.free();
        var iter = Iterator.initBorrowed(slot.*);
        defer iter.deinit();
        while (iter.next()) |item| pack.add(item);
        if (pending != null) {
            Builtins.release(pack.values.items);
            return null;
        }

        return Collection.make(true, pack.values.items);
    }

    fn finishWebEvent(pack: *Pack, flags: EventFlags) V {
        const common = [_]V{
            str("bubbles"),                  boolean(flags.bubbles),
            str("cancelable"),               boolean(flags.cancelable),
            str("composed"),                 boolean(flags.composed),
            str("defaultPrevented"),         boolean(false),
            str("cancelBubble"),             boolean(false),
            str("target"),                   V.nil,
            str("currentTarget"),            V.nil,
            str("preventDefault"),           Callable.make(preventDefaultThunk, 0, 0, &.{}),
            str("stopPropagation"),          Callable.make(stopPropThunk, 0, 0, &.{}),
            str("stopImmediatePropagation"), Callable.make(stopPropThunk, 0, 0, &.{}),
        };
        for (common) |item| pack.add(item);
        return Collection.make(false, pack.values.items);
    }

    fn messageEventNew(args: []const V) V {
        if (comptime !feat.events) unreachable;
        defer Builtins.release(args);
        if (args.len < 1) {
            return Flow.throwError("TypeError", "MessageEvent constructor requires at least 1 argument");
        }

        const init_v = Builtins.arg(args, 1);
        var flags = EventFlags{};
        var data_v: V = .nil;
        var origin_v: V = str("");
        var last_id_v: V = str("");
        var source_v: V = .nil;
        var ports_v: V = .undef;
        var ok = false;
        defer if (!ok) {
            for ([_]V{ data_v, origin_v, last_id_v, source_v, ports_v }) |v| v.drop();
        };
        if (!init_v.isUndef() and !init_v.isNil()) {
            if (!init_v.isCol() or init_v.asCol().kind != .object) {
                return Flow.throwError("TypeError", "MessageEventInit must be an object");
            }

            const obj = init_v.asCol();
            flags = readEventInitFlags(obj);
            data_v = optVal(obj, "data");
            origin_v = optStr(obj, "origin");
            last_id_v = optStr(obj, "lastEventId");
            source_v = optVal(obj, "source");
            ports_v = collectPorts(obj) orelse return .undef;
        } else ports_v = Collection.make(true, &.{});
        var pack: Pack = .{};
        defer pack.free();
        for ([_]V{
            str("\x00tag"),     str("MessageEvent"),
            str("type"),        String.adopt(RtHelpers.toWebString(args[0])),
            str("data"),        data_v,
            str("origin"),      origin_v,
            str("lastEventId"), last_id_v,
            str("source"),      source_v,
            str("ports"),       ports_v,
        }) |item| pack.add(item);
        ok = true;
        return finishWebEvent(&pack, flags);
    }

    fn closeEventNew(args: []const V) V {
        if (comptime !feat.events) unreachable;
        defer Builtins.release(args);
        if (args.len < 1) {
            return Flow.throwError("TypeError", "CloseEvent constructor requires at least 1 argument");
        }

        const init_v = Builtins.arg(args, 1);
        var flags = EventFlags{};
        var code_v: f64 = 0;
        var reason_v: V = str("");
        var was_clean = false;
        if (!init_v.isUndef() and !init_v.isNil()) {
            if (!init_v.isCol() or init_v.asCol().kind != .object) {
                return Flow.throwError("TypeError", "CloseEventInit must be an object");
            }

            const obj = init_v.asCol();
            flags = readEventInitFlags(obj);
            if (obj.lookup("code")) |s| {
                if (!s.*.isUndef()) {
                    code_v = @floatFromInt(@as(
                        u16,
                        @truncate(NumberBuiltin.toUint32(NumberBuiltin.toNumber(s.*))),
                    ));
                }
            }

            reason_v = optStr(obj, "reason");
            if (obj.lookup("wasClean")) |s| was_clean = s.truthy();
        }

        var pack: Pack = .{};
        defer pack.free();
        for ([_]V{
            str("\x00tag"),  str("CloseEvent"),
            str("type"),     String.adopt(RtHelpers.toWebString(args[0])),
            str("code"),     num(code_v),
            str("reason"),   reason_v,
            str("wasClean"), boolean(was_clean),
        }) |item| pack.add(item);
        return finishWebEvent(&pack, flags);
    }

    fn isTagged(comptime tag_name: []const u8, v: V) V {
        defer v.drop();
        if (v.isCol() and v.asCol().kind == .object) {
            if (v.asCol().lookup("\x00tag")) |slot| {
                return boolean(slot.*.isStr() and eq(u8, slot.asStr().bytes, tag_name));
            }
        }

        return boolean(false);
    }
};
