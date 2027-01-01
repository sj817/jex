// Native DOMException builtin (DomExceptionBuiltinMod).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end

pub const DomExceptionBuiltinMod = struct {
    const eq = std.mem.eql;

    fn codeForName(name: []const u8) f64 {
        const table = .{
            .{ "IndexSizeError", 1.0 },
            .{ "HierarchyRequestError", 3.0 },
            .{ "WrongDocumentError", 4.0 },
            .{ "InvalidCharacterError", 5.0 },
            .{ "NoModificationAllowedError", 7.0 },
            .{ "NotFoundError", 8.0 },
            .{ "NotSupportedError", 9.0 },
            .{ "InUseAttributeError", 10.0 },
            .{ "InvalidStateError", 11.0 },
            .{ "SyntaxError", 12.0 },
            .{ "InvalidModificationError", 13.0 },
            .{ "NamespaceError", 14.0 },
            .{ "InvalidAccessError", 15.0 },
            .{ "TypeMismatchError", 17.0 },
            .{ "SecurityError", 18.0 },
            .{ "NetworkError", 19.0 },
            .{ "AbortError", 20.0 },
            .{ "URLMismatchError", 21.0 },
            .{ "QuotaExceededError", 22.0 },
            .{ "TimeoutError", 23.0 },
            .{ "InvalidNodeTypeError", 24.0 },
            .{ "DataCloneError", 25.0 },
        };
        inline for (table) |row| {
            if (eq(u8, name, row[0])) return row[1];
        }

        return 0.0;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const msg_arg = Builtins.arg(args, 0);
        const name_arg = Builtins.arg(args, 1);
        const message = if_blk_1: {
            if (msg_arg.isUndef()) {
                break :if_blk_1 str("");
            }
            break :if_blk_1 String.adopt(RtHelpers.toWebString(msg_arg));
        };
        const name = if_blk_2: {
            if (name_arg.isUndef()) {
                break :if_blk_2 str("Error");
            }
            break :if_blk_2 String.adopt(RtHelpers.toWebString(name_arg));
        };
        const code = codeForName(name.asStr().bytes);
        const val = Collection.make(false, &.{
            str("name"),    name,
            str("message"), message,
            str("code"),    num(code),
        });
        val.asCol().is_error = true;
        val.asCol().is_dom_exception = true;
        CallStack.attach(val.asCol());
        return val;
    }
};
