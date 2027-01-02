// Native node:util extra APIs: styleText, deprecate, and getSystemErrorName.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const NodeTty = _zls.NodeTty;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProxyOps = _zls.ProxyOps;
const RtHelpers = _zls.RtHelpers;
const SharedArrayBufferBuiltin = _zls.SharedArrayBufferBuiltin;
const String = _zls.String;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const NodeUtilExtra = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;

    const StyleSpec = struct { name: []const u8, open: []const u8, close: []const u8 };

    const ErrRow = struct { code: i64, name: []const u8 };

    const styles = [_]StyleSpec{
        .{ .name = "reset", .open = "0", .close = "0" },
        .{ .name = "bold", .open = "1", .close = "22" },
        .{ .name = "dim", .open = "2", .close = "22" },
        .{ .name = "italic", .open = "3", .close = "23" },
        .{ .name = "underline", .open = "4", .close = "24" },
        .{ .name = "blink", .open = "5", .close = "25" },
        .{ .name = "inverse", .open = "7", .close = "27" },
        .{ .name = "hidden", .open = "8", .close = "28" },
        .{ .name = "strikethrough", .open = "9", .close = "29" },
        .{ .name = "doubleunderline", .open = "21", .close = "24" },
        .{ .name = "framed", .open = "51", .close = "54" },
        .{ .name = "overlined", .open = "53", .close = "55" },
        .{ .name = "black", .open = "30", .close = "39" },
        .{ .name = "red", .open = "31", .close = "39" },
        .{ .name = "green", .open = "32", .close = "39" },
        .{ .name = "yellow", .open = "33", .close = "39" },
        .{ .name = "blue", .open = "34", .close = "39" },
        .{ .name = "magenta", .open = "35", .close = "39" },
        .{ .name = "cyan", .open = "36", .close = "39" },
        .{ .name = "white", .open = "37", .close = "39" },
        .{ .name = "gray", .open = "90", .close = "39" },
        .{ .name = "grey", .open = "90", .close = "39" },
        .{ .name = "blackBright", .open = "90", .close = "39" },
        .{ .name = "redBright", .open = "91", .close = "39" },
        .{ .name = "greenBright", .open = "92", .close = "39" },
        .{ .name = "yellowBright", .open = "93", .close = "39" },
        .{ .name = "blueBright", .open = "94", .close = "39" },
        .{ .name = "magentaBright", .open = "95", .close = "39" },
        .{ .name = "cyanBright", .open = "96", .close = "39" },
        .{ .name = "whiteBright", .open = "97", .close = "39" },
        .{ .name = "bgBlack", .open = "40", .close = "49" },
        .{ .name = "bgRed", .open = "41", .close = "49" },
        .{ .name = "bgGreen", .open = "42", .close = "49" },
        .{ .name = "bgYellow", .open = "43", .close = "49" },
        .{ .name = "bgBlue", .open = "44", .close = "49" },
        .{ .name = "bgMagenta", .open = "45", .close = "49" },
        .{ .name = "bgCyan", .open = "46", .close = "49" },
        .{ .name = "bgWhite", .open = "47", .close = "49" },
        .{ .name = "bgGray", .open = "100", .close = "49" },
        .{ .name = "bgGrey", .open = "100", .close = "49" },
        .{ .name = "bgBlackBright", .open = "100", .close = "49" },
        .{ .name = "bgRedBright", .open = "101", .close = "49" },
        .{ .name = "bgGreenBright", .open = "102", .close = "49" },
        .{ .name = "bgYellowBright", .open = "103", .close = "49" },
        .{ .name = "bgBlueBright", .open = "104", .close = "49" },
        .{ .name = "bgMagentaBright", .open = "105", .close = "49" },
        .{ .name = "bgCyanBright", .open = "106", .close = "49" },
        .{ .name = "bgWhiteBright", .open = "107", .close = "49" },
    };

    const win_errors = [_]ErrRow{
        .{ .code = -4093, .name = "E2BIG" },           .{ .code = -4092, .name = "EACCES" },
        .{ .code = -4091, .name = "EADDRINUSE" },      .{ .code = -4090, .name = "EADDRNOTAVAIL" },
        .{ .code = -4089, .name = "EAFNOSUPPORT" },    .{ .code = -4088, .name = "EAGAIN" },
        .{ .code = -4084, .name = "EALREADY" },        .{ .code = -4083, .name = "EBADF" },
        .{ .code = -4082, .name = "EBUSY" },           .{ .code = -4081, .name = "ECANCELED" },
        .{ .code = -4079, .name = "ECONNABORTED" },    .{ .code = -4078, .name = "ECONNREFUSED" },
        .{ .code = -4077, .name = "ECONNRESET" },      .{ .code = -4076, .name = "EDESTADDRREQ" },
        .{ .code = -4075, .name = "EEXIST" },          .{ .code = -4074, .name = "EFAULT" },
        .{ .code = -4073, .name = "EHOSTUNREACH" },    .{ .code = -4072, .name = "EINTR" },
        .{ .code = -4071, .name = "EINVAL" },          .{ .code = -4070, .name = "EIO" },
        .{ .code = -4069, .name = "EISCONN" },         .{ .code = -4068, .name = "EISDIR" },
        .{ .code = -4067, .name = "ELOOP" },           .{ .code = -4066, .name = "EMFILE" },
        .{ .code = -4065, .name = "EMSGSIZE" },        .{ .code = -4064, .name = "ENAMETOOLONG" },
        .{ .code = -4063, .name = "ENETDOWN" },        .{ .code = -4062, .name = "ENETUNREACH" },
        .{ .code = -4061, .name = "ENFILE" },          .{ .code = -4060, .name = "ENOBUFS" },
        .{ .code = -4059, .name = "ENODEV" },          .{ .code = -4058, .name = "ENOENT" },
        .{ .code = -4057, .name = "ENOMEM" },          .{ .code = -4055, .name = "ENOSPC" },
        .{ .code = -4054, .name = "ENOSYS" },          .{ .code = -4053, .name = "ENOTCONN" },
        .{ .code = -4052, .name = "ENOTDIR" },         .{ .code = -4051, .name = "ENOTEMPTY" },
        .{ .code = -4050, .name = "ENOTSOCK" },        .{ .code = -4048, .name = "EPERM" },
        .{ .code = -4047, .name = "EPIPE" },           .{ .code = -4046, .name = "EPROTO" },
        .{ .code = -4045, .name = "EPROTONOSUPPORT" }, .{ .code = -4044, .name = "EPROTOTYPE" },
        .{ .code = -4043, .name = "EROFS" },           .{ .code = -4041, .name = "ESPIPE" },
        .{ .code = -4040, .name = "ESRCH" },           .{ .code = -4039, .name = "ETIMEDOUT" },
        .{ .code = -4037, .name = "EXDEV" },           .{ .code = -4036, .name = "EFBIG" },
        .{ .code = -4035, .name = "ENOPROTOOPT" },     .{ .code = -4034, .name = "ERANGE" },
        .{ .code = -4033, .name = "ENXIO" },           .{ .code = -4032, .name = "EMLINK" },
        .{ .code = -4029, .name = "ENOTTY" },          .{ .code = -4027, .name = "EILSEQ" },
        .{ .code = -4026, .name = "EOVERFLOW" },       .{ .code = -4022, .name = "ENOEXEC" },
    };

    const posix_errors = [_]ErrRow{
        .{ .code = -1, .name = "EPERM" },
        .{ .code = -2, .name = "ENOENT" },
        .{ .code = -3, .name = "ESRCH" },
        .{ .code = -4, .name = "EINTR" },
        .{ .code = -5, .name = "EIO" },
        .{ .code = -6, .name = "ENXIO" },
        .{ .code = -7, .name = "E2BIG" },
        .{ .code = -8, .name = "ENOEXEC" },
        .{ .code = -9, .name = "EBADF" },
        .{ .code = -10, .name = "ECHILD" },
        .{ .code = -11, .name = "EAGAIN" },
        .{ .code = -12, .name = "ENOMEM" },
        .{ .code = -13, .name = "EACCES" },
        .{ .code = -14, .name = "EFAULT" },
        .{ .code = -16, .name = "EBUSY" },
        .{ .code = -17, .name = "EEXIST" },
        .{ .code = -18, .name = "EXDEV" },
        .{ .code = -19, .name = "ENODEV" },
        .{ .code = -20, .name = "ENOTDIR" },
        .{ .code = -21, .name = "EISDIR" },
        .{ .code = -22, .name = "EINVAL" },
        .{ .code = -23, .name = "ENFILE" },
        .{ .code = -24, .name = "EMFILE" },
        .{ .code = -25, .name = "ENOTTY" },
        .{ .code = -27, .name = "EFBIG" },
        .{ .code = -28, .name = "ENOSPC" },
        .{ .code = -29, .name = "ESPIPE" },
        .{ .code = -30, .name = "EROFS" },
        .{ .code = -31, .name = "EMLINK" },
        .{ .code = -32, .name = "EPIPE" },
        .{ .code = -34, .name = "ERANGE" },
        .{ .code = -36, .name = "ENAMETOOLONG" },
        .{ .code = -38, .name = "ENOSYS" },
        .{ .code = -39, .name = "ENOTEMPTY" },
        .{ .code = -40, .name = "ELOOP" },
        .{ .code = -110, .name = "ETIMEDOUT" },
        .{ .code = -111, .name = "ECONNREFUSED" },
    };

    fn findStyle(name: []const u8) ?StyleSpec {
        for (styles) |sp| {
            if (eq(u8, sp.name, name)) return sp;
        }

        return null;
    }

    fn shouldEnableStyle() bool {
        if (ProcessBuiltin.envMap().get("NO_COLOR")) |v| {
            if (v.len > 0) return false;
        }

        if (ProcessBuiltin.envMap().get("NODE_DISABLE_COLORS") != null) return false;

        if (ProcessBuiltin.envMap().get("FORCE_COLOR")) |v| return !eq(u8, v, "0");
        const tty_v = NodeTty.isatty(&.{num(1)});

        defer tty_v.drop();

        return tty_v.asBool();
    }

    fn parseValidateStream(opts_v: V) ?bool {
        if (opts_v.isUndef()) return true;

        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );

            return null;
        }
        const slot = opts_v.asCol().lookup("validateStream") orelse return true;

        if (slot.*.isUndef()) return true;

        if (!slot.*.isBool()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options.validateStream\" property must be of type boolean",
            );
            return null;
        }

        return slot.asBool();
    }

    fn collectFormats(fmt_v: V, out: *std.ArrayList(StyleSpec)) bool {
        if (fmt_v.isStr()) {
            const sp = findStyle(fmt_v.asStr().bytes) orelse {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'format' is invalid",
                );
                return false;
            };
            out.append(allocator, sp) catch @panic("out of memory");
            return true;
        }
        if (!fmt_v.isCol() or fmt_v.asCol().kind != .array) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"format\" argument must be of type string or an instance of Array",
            );
            return false;
        }
        for (fmt_v.asCol().items) |item| {
            if (!item.isStr()) {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"format\" argument must be of type string or an instance of Array",
                );
                return false;
            }
            const sp = findStyle(item.asStr().bytes) orelse {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'format' is invalid",
                );
                return false;
            };
            out.append(allocator, sp) catch @panic("out of memory");
        }
        return true;
    }

    fn styleText(args: []const V) V {
        defer Builtins.release(args);
        const text_v = Builtins.arg(args, 1);
        if (!text_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"text\" argument must be of type string",
            );
        }
        const validate_stream = parseValidateStream(Builtins.arg(args, 2)) orelse return .undef;
        var specs: std.ArrayList(StyleSpec) = .empty;
        defer specs.deinit(allocator);
        if (!collectFormats(Builtins.arg(args, 0), &specs)) return .undef;
        if (specs.items.len == 0 or (validate_stream and !shouldEnableStyle())) {
            return text_v.read();
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (specs.items) |sp| {
            out.appendSlice(allocator, "\x1b[") catch @panic("out of memory");
            out.appendSlice(allocator, sp.open) catch @panic("out of memory");
            out.append(allocator, 'm') catch @panic("out of memory");
        }
        out.appendSlice(allocator, text_v.asStr().bytes) catch @panic("out of memory");
        var i = specs.items.len;
        while (i > 0) {
            i -= 1;
            out.appendSlice(allocator, "\x1b[") catch @panic("out of memory");
            out.appendSlice(allocator, specs.items[i].close) catch @panic("out of memory");
            out.append(allocator, 'm') catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn deprecateWrapper(frame: Frame) V {
        const state = frame.env[3].asCol();
        if (!state.items[0].asBool()) {
            state.items[0] = boolean(true);
            var out: std.ArrayList(u8) = .empty;
            defer out.deinit(allocator);
            if (frame.env[2].isStr() and frame.env[2].asStr().bytes.len > 0) {
                out.append(allocator, '[') catch @panic("out of memory");
                out.appendSlice(allocator, frame.env[2].asStr().bytes) catch @panic("out of memory");
                out.appendSlice(allocator, "] ") catch @panic("out of memory");
            }
            out.appendSlice(allocator, "DeprecationWarning: ") catch @panic("out of memory");
            out.appendSlice(allocator, frame.env[1].asStr().bytes) catch @panic("out of memory");
            WebGlobals.writeLine(out.items, true);
        }
        return frame.env[0].asCall().call(frame.args);
    }

    fn deprecate(args: []const V) V {
        if (!use_arc) fail("util.deprecate requires ARC");
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        if (!fn_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fn\" argument must be of type function",
            );
        }
        const msg_v = Builtins.arg(args, 1);
        if (!msg_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"msg\" argument must be of type string",
            );
        }
        const code_v = Builtins.arg(args, 2);
        if (!code_v.isUndef() and !code_v.isStr()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"code\" argument must be of type string",
            );
        }
        const state = Collection.make(true, &.{boolean(false)});
        return Callable.make(deprecateWrapper, 64, 0, &.{ fn_v.read(), msg_v.read(), code_v.read(), state });
    }

    fn getSystemErrorName(args: []const V) V {
        defer Builtins.release(args);
        const err_v = Builtins.arg(args, 0);
        if (!err_v.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"err\" argument must be of type number",
            );
        }
        const x = err_v.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x >= 0.0 or x < -9007199254740991.0) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"err\" is out of range. It must be a negative integer.",
            );
        }
        const err_i: i64 = @intFromFloat(x);
        const table: []const ErrRow =
            if (builtin.os.tag == .windows)
                &win_errors
            else
                &posix_errors;
        for (table) |row| {
            if (row.code == err_i) return str(row.name);
        }
        const msg = std.fmt.allocPrint(allocator, "Unknown system error {d}", .{err_i}) catch
            @panic("out of memory");
        return String.adopt(msg);
    }
};

pub const NodeUtilTypesExtra = struct {
    const eq = std.mem.eql;

    fn isTyped(v: V, comptime kind: TypedArrayObj.ElemKind) bool {
        if (comptime !feat.binary) return false;
        return v.isCol() and v.asCol().kind == .typed_array and
            v.asCol().data.typed_array.?.elem_kind == kind;
    }

    fn checkValue(comptime name: []const u8, v: V) ?bool {
        if (comptime eq(u8, name, "isWeakMap")) {
            if (comptime feat.weak) return v.isCol() and v.asCol().kind == .weak_map;
            return false;
        }
        if (comptime eq(u8, name, "isWeakSet")) {
            if (comptime feat.weak) return v.isCol() and v.asCol().kind == .weak_set;
            return false;
        }
        if (comptime eq(u8, name, "isAsyncFunction")) {
            return v.isCall() and (v.asCall().fn_kind == .async_fn or v.asCall().fn_kind == .async_gen_fn);
        }
        if (comptime eq(u8, name, "isGeneratorFunction")) {
            return v.isCall() and (v.asCall().fn_kind == .gen_fn or v.asCall().fn_kind == .async_gen_fn);
        }
        if (comptime eq(u8, name, "isGeneratorObject")) {
            return if (comptime feat.async_rt) v.isCol() and v.asCol().kind == .async_frame and
                (v.asCol().data.async_frame.?.gen_mode == .sync_gen or
                    v.asCol().data.async_frame.?.gen_mode == .async_gen) else false;
        }
        if (comptime eq(u8, name, "isMapIterator")) {
            return v.isCol() and v.asCol().kind == .iterator and
                if (v.asCol().data.iter.?.target) |t| t.kind == .map else false;
        }
        if (comptime eq(u8, name, "isSetIterator")) {
            return v.isCol() and v.asCol().kind == .iterator and
                if (v.asCol().data.iter.?.target) |t| t.kind == .set else false;
        }
        inline for (.{
            .{ "isInt8Array", TypedArrayObj.ElemKind.int8 },
            .{ "isUint8ClampedArray", TypedArrayObj.ElemKind.uint8_clamped },
            .{ "isInt16Array", TypedArrayObj.ElemKind.int16 },
            .{ "isUint16Array", TypedArrayObj.ElemKind.uint16 },
            .{ "isInt32Array", TypedArrayObj.ElemKind.int32 },
            .{ "isUint32Array", TypedArrayObj.ElemKind.uint32 },
            .{ "isFloat16Array", TypedArrayObj.ElemKind.float16 },
            .{ "isFloat32Array", TypedArrayObj.ElemKind.float32 },
            .{ "isFloat64Array", TypedArrayObj.ElemKind.float64 },
        }) |spec| {
            if (comptime eq(u8, name, spec[0])) return isTyped(v, spec[1]);
        }
        if (comptime eq(u8, name, "isKeyObject")) {
            if (comptime feat.crypto_asym) {
                return v.isCol() and v.asCol().kind == .crypto_key and
                    !v.asCol().data.crypto_key.?.is_web_key;
            } else {
                return false;
            }
        }
        if (comptime eq(u8, name, "isCryptoKey")) {
            if (comptime feat.crypto_asym) {
                return v.isCol() and v.asCol().kind == .crypto_key and v.asCol().data.crypto_key.?.is_web_key;
            } else {
                return false;
            }
        }
        if (comptime eq(u8, name, "isProxy")) {
            if (comptime feat.proxy) return ProxyOps.isProxy(v);
            return false;
        }
        if (comptime eq(u8, name, "isSharedArrayBuffer")) {
            if (comptime feat.binary) return SharedArrayBufferBuiltin.isSharedArrayBuffer(v);
            return false;
        }
        if (comptime eq(u8, name, "isArgumentsObject") or eq(u8, name, "isExternal") or
            eq(u8, name, "isModuleNamespaceObject"))
        {
            return false;
        }
        return null;
    }

    fn check(comptime name: []const u8, args: []const V) V {
        defer Builtins.release(args);
        return boolean(checkValue(name, Builtins.arg(args, 0)) orelse false);
    }
};
