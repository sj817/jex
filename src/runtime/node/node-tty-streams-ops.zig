// Native node:tty ReadStream/WriteStream method callbacks and constructors (NodeTtyStreamsOps).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeTtyStreams = _zls.NodeTtyStreams;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeTtyStreamsOps = struct {
    const eq = NodeTtyStreams.eq;
    const isFdTty = NodeTtyStreams.isFdTty;
    const getFd = NodeTtyStreams.getFd;
    const getBool = NodeTtyStreams.getBool;
    const setField = NodeTtyStreams.setField;
    const applyRawMode = NodeTtyStreams.applyRawMode;
    const emitInternal = NodeTtyStreams.emitInternal;
    const destroyCommon = NodeTtyStreams.destroyCommon;
    const queryWindowSize = NodeTtyStreams.queryWindowSize;
    const colorDepth = NodeTtyStreams.colorDepth;
    const writeRawFd = NodeTtyStreams.writeRawFd;
    const writeAnsi = NodeTtyStreams.writeAnsi;
    const parseFdArg = NodeTtyStreams.parseFdArg;
    const attachEvMethods = NodeTtyStreams.attachEvMethods;
    fn setRawModeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const fd = getFd(frame.receiver);
        if (fd < 0) {
            return RtHelpers.throwCodeError("RangeError", "ERR_OUT_OF_RANGE", "Invalid file descriptor");
        }

        const mode = Builtins.arg(frame.args, 0).truthy();
        if (getBool(frame.receiver, "isTTY")) applyRawMode(fd, mode);
        setField(frame.receiver, "isRaw", boolean(mode));
        return frame.receiver.read();
    }

    fn pauseResumeFn(comptime is_pause: bool) *const fn (Frame) V {
        return struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                setField(frame.receiver, "\x00paused", boolean(is_pause));
                const ev_name = if (is_pause) "pause" else "resume";
                emitInternal(frame.receiver, ev_name, null);
                if (pending != null) {
                    return .undef;
                } else {
                    return frame.receiver.read();
                }
            }
        }.run;
    }

    fn isPausedFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return boolean(getBool(frame.receiver, "\x00paused"));
    }

    fn readDestroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (getBool(frame.receiver, "isRaw") and getBool(frame.receiver, "isTTY")) {
            applyRawMode(getFd(frame.receiver), false);
            setField(frame.receiver, "isRaw", boolean(false));
        }

        return destroyCommon(frame.receiver, "readable", Builtins.arg(frame.args, 0));
    }

    fn writeDestroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return destroyCommon(frame.receiver, "writable", Builtins.arg(frame.args, 0));
    }

    fn getWindowSizeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const sz = queryWindowSize(getFd(frame.receiver));
        const cols_v = num(@floatFromInt(sz.cols));
        const rows_v = num(@floatFromInt(sz.rows));
        setField(frame.receiver, "columns", cols_v);
        setField(frame.receiver, "rows", rows_v);
        return Collection.make(true, &.{ cols_v, rows_v });
    }

    fn getColorDepthFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const a0 = Builtins.arg(frame.args, 0);
        const env_obj: ?*Collection =
            if (a0.isUndef())
                null
            else if (a0.isCol() and a0.asCol().kind == .object)
                a0.asCol()
            else
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"env\" argument must be of type object",
                );
        return num(@floatFromInt(colorDepth(getBool(frame.receiver, "isTTY"), env_obj)));
    }

    fn hasColorsFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        var count: f64 = 16.0;
        var env_obj: ?*Collection = null;
        const a0 = Builtins.arg(frame.args, 0);
        const a1 = Builtins.arg(frame.args, 1);
        if (a0.isCol() and a0.asCol().kind == .object) {
            env_obj = a0.asCol();
        } else if (!a0.isUndef()) {
            if (!a0.isNum()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"count\" argument must be of type number",
                );
            }

            if (!std.math.isFinite(a0.asNum()) or a0.asNum() < 2.0) {
                return RtHelpers.throwCodeError(
                    "RangeError",
                    "ERR_OUT_OF_RANGE",
                    "The value of \"count\" is out of range",
                );
            }
            count = a0.asNum();
            if (!a1.isUndef()) {
                if (!a1.isCol() or a1.asCol().kind != .object) {
                    return RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"env\" argument must be of type object",
                    );
                }
                env_obj = a1.asCol();
            }
        }
        const max_colors: f64 =
            @floatFromInt(@as(u64, 1) << @as(u6, @intCast(colorDepth(getBool(frame.receiver, "isTTY"), env_obj))));
        return boolean(max_colors >= count);
    }

    fn parseCoord(v: V, label: []const u8) ?i64 {
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", label);
            return null;
        }
        if (!std.math.isFinite(v.asNum())) {
            _ = RtHelpers.throwCodeError("RangeError", "ERR_INVALID_ARG_VALUE", label);
            return null;
        }
        return @intFromFloat(@max(@min(@trunc(v.asNum()), 2147483647.0), 0.0));
    }

    fn cursorToFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const x_pos = parseCoord(
            Builtins.arg(frame.args, 0),
            "The \"x\" argument must be a finite number",
        ) orelse
            return .undef;
        const a1 = Builtins.arg(frame.args, 1);
        var y_opt: ?i64 = null;
        var cb: V = Builtins.arg(frame.args, 2);
        if (a1.isCall()) {
            cb = a1;
        } else if (!a1.isUndef() and !a1.isNil()) {
            y_opt = parseCoord(a1, "The \"y\" argument must be a finite number") orelse
                return .undef;
        }
        var buf: [64]u8 = undefined;
        const seq =
            if (y_opt) |y_pos|
                std.fmt.bufPrint(&buf, "\x1b[{d};{d}H", .{ y_pos + 1, x_pos + 1 }) catch unreachable
            else
                std.fmt.bufPrint(&buf, "\x1b[{d}G", .{x_pos + 1}) catch unreachable;
        return writeAnsi(frame.receiver, seq, cb);
    }

    fn toDelta(v: V) i64 {
        if (v.isUndef() or v.isNil()) return 0;
        const n = NumberBuiltin.toNumber(v);
        if (std.math.isFinite(n)) {
            return @intFromFloat(@max(@min(@trunc(n), 2147483647.0), -2147483647.0));
        } else {
            return 0;
        }
    }

    fn moveCursorFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const dx = toDelta(Builtins.arg(frame.args, 0));
        const dy = toDelta(Builtins.arg(frame.args, 1));
        var buf: [64]u8 = undefined;
        var pos: usize = 0;
        if (dx > 0) {
            pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}C", .{dx}) catch unreachable).len;
        } else if (dx < 0) pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}D", .{-dx}) catch unreachable).len;
        if (dy > 0) {
            pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}B", .{dy}) catch unreachable).len;
        } else if (dy < 0) pos += (std.fmt.bufPrint(buf[pos..], "\x1b[{d}A", .{-dy}) catch unreachable).len;
        return writeAnsi(frame.receiver, buf[0..pos], Builtins.arg(frame.args, 2));
    }

    fn clearLineFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const dv = Builtins.arg(frame.args, 0);
        const dir =
            if (dv.isUndef() or dv.isNil())
                @as(f64, 0.0)
            else
                NumberBuiltin.toNumber(dv);
        return writeAnsi(
            frame.receiver,
            if (dir < 0.0)
                "\x1b[1K"
            else if (dir > 0.0)
                "\x1b[0K"
            else
                "\x1b[2K",
            Builtins.arg(frame.args, 1),
        );
    }

    fn clearScreenDownFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return writeAnsi(frame.receiver, "\x1b[0J", Builtins.arg(frame.args, 0));
    }

    fn writeFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const chunk = Builtins.arg(frame.args, 0);
        const a1 = Builtins.arg(frame.args, 1);
        const enc_v: V = if (a1.isCall()) .undef else a1;
        const cb: V = if (a1.isCall()) a1 else Builtins.arg(frame.args, 2);
        var owned_bytes: ?[]u8 = null;
        defer if (owned_bytes) |ob| allocator.free(ob);
        const slice: []const u8 = blk: {
            if (chunk.isStr()) {
                if (comptime feat.binary) {
                    if (enc_v.isStr()) {
                        const enc = BufferBuiltin.parseEncoding(enc_v) orelse
                            return Flow.throwError("TypeError", "Unknown encoding");
                        if (enc != .utf8) {
                            owned_bytes = BufferBuiltin.encodeString(chunk.asStr().bytes, enc);
                            break :blk owned_bytes.?;
                        }
                    }
                }
                break :blk chunk.asStr().bytes;
            }
            if (comptime feat.binary) {
                if (chunk.isCol() and chunk.asCol().kind == .bytes) {
                    break :blk chunk.asCol().data.bytes.?.slice();
                }
                if (chunk.isCol() and
                    (chunk.asCol().kind == .typed_array or chunk.asCol().kind == .data_view))
                {
                    if (BinaryViews.extractBytes(chunk)) |b| break :blk b;
                }
            }
            return Flow.throwError(
                "TypeError",
                "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array",
            );
        };
        writeRawFd(getFd(frame.receiver), slice);
        if (cb.isCall()) cb.asCall().call(&.{}).drop();
        if (pending != null) {
            return .undef;
        } else {
            return boolean(true);
        }
    }

    fn statFn(code: *const fn (Frame) V, arity: u16) V {
        return V.makeCall(.{ .code = code, .arity = arity, .named = 0, .env = null });
    }

    fn readStreamNew(args: []const V) V {
        defer Builtins.release(args);
        const fd = parseFdArg(args) orelse return .undef;
        const obj = Collection.make(false, &.{
            str("\x00tag"),   str("TtyReadStream"),           str("\x00paused"), boolean(false),
            str("fd"),        num(@floatFromInt(fd)),         str("isTTY"),      boolean(isFdTty(fd)),
            str("isRaw"),     boolean(false),                 str("readable"),   boolean(true),
            str("destroyed"), boolean(false),                 str("setRawMode"), statFn(setRawModeFn, 1),
            str("pause"),     statFn(pauseResumeFn(true), 0), str("resume"),     statFn(pauseResumeFn(false), 0),
            str("isPaused"),  statFn(isPausedFn, 0),          str("destroy"),    statFn(readDestroyFn, 1),
        });
        attachEvMethods(obj.asCol());
        return obj;
    }

    fn writeStreamNew(args: []const V) V {
        defer Builtins.release(args);
        const fd = parseFdArg(args) orelse return .undef;
        const sz = queryWindowSize(fd);
        const obj = Collection.make(false, &.{
            str("\x00tag"),       str("TtyWriteStream"),       str("fd"),              num(@floatFromInt(fd)),
            str("isTTY"),         boolean(isFdTty(fd)),        str("columns"),         num(@floatFromInt(sz.cols)),
            str("rows"),          num(@floatFromInt(sz.rows)), str("writable"),        boolean(true),
            str("destroyed"),     boolean(false),              str("getWindowSize"),   statFn(getWindowSizeFn, 0),
            str("getColorDepth"), statFn(getColorDepthFn, 1),  str("hasColors"),       statFn(hasColorsFn, 2),
            str("cursorTo"),      statFn(cursorToFn, 3),       str("moveCursor"),      statFn(moveCursorFn, 3),
            str("clearLine"),     statFn(clearLineFn, 2),      str("clearScreenDown"), statFn(clearScreenDownFn, 1),
            str("write"),         statFn(writeFn, 3),          str("destroy"),         statFn(writeDestroyFn, 1),
        });
        attachEvMethods(obj.asCol());
        return obj;
    }
};
// @jex-rt:end
