// Predicate and type-check helpers for Ops.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const LangOps = _zls.LangOps;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeStreamObj = _zls.NodeStreamObj;
const TextCodec = _zls.TextCodec;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WebStreamObj = _zls.WebStreamObj;
const boolean = _zls.boolean;
const num = _zls.num;
const plus = _zls.plus;
const str = _zls.str;
const strLit = _zls.strLit;
var pending: ?V = null;
// @jex-zls:end
pub const OpsPred = struct {
    pub fn isError(value: V) V {
        defer value.drop();
        return boolean(value.isCol() and value.asCol().is_error);
    }

    pub fn isDomException(value: V) V {
        defer value.drop();
        return boolean(value.isCol() and value.asCol().is_dom_exception);
    }

    pub fn isEventTarget(value: V) V {
        defer value.drop();
        if (!value.isCol()) {
            return boolean(false);
        }
        const k = value.asCol().kind;
        return boolean(
            k == .event_target or
                k == .message_port or
                k == .broadcast_channel or
                k == .abort_signal or
                k == .web_socket,
        );
    }

    pub fn isKind(comptime kind: Collection.Kind, value: V) V {
        defer value.drop();
        if (!value.isCol()) {
            return boolean(false);
        }
        if (value.asCol().kind == kind) {
            return boolean(true);
        }
        if (comptime kind == .event_emitter and feat.events) {
            if (value.asCol().kind == .object and value.asCol().lookup("\x00ee") != null) {
                return boolean(true);
            }
        }
        return boolean(false);
    }

    pub fn isEvent(comptime custom_only: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.events) {
            return boolean(false);
        }
        if (value.isCol() and value.asCol().kind == .web_event) {
            return boolean(!custom_only or value.asCol().data.web_event.?.is_custom);
        }
        if (!custom_only and value.isCol() and value.asCol().kind == .object) {
            if (value.asCol().lookup("\x00tag")) |t| {
                if (t.isStr()) {
                    const bytes = t.asStr().bytes;
                    if (std.mem.eql(u8, bytes, "MessageEvent") or std.mem.eql(u8, bytes, "CloseEvent")) {
                        return boolean(true);
                    }
                }
            }
        }
        return boolean(false);
    }

    pub fn isTagged(comptime tag_name: []const u8, value: V) V {
        defer value.drop();
        if (comptime feat.http_node) {
            if (NodeHttpAgent.isHttpClassInstance(tag_name, value)) {
                return boolean(true);
            }
        }
        if (value.isCol()) {
            const p = if (value.asCol().kind == .object)
                value.asCol()
            else
                value.asCol().props;
            if (p) |props| {
                if (props.lookup("\x00tag")) |t| {
                    if (t.isStr() and std.mem.eql(u8, t.asStr().bytes, tag_name)) {
                        return boolean(true);
                    }
                }
            }
        }
        return boolean(false);
    }

    pub fn isBufferInstance(value: V) V {
        defer value.drop();
        if (comptime !feat.binary) {
            return boolean(false);
        }
        return boolean(
            value.isCol() and
                value.asCol().kind == .bytes and
                value.asCol().data.bytes.?.is_buffer,
        );
    }

    pub fn isTextCodec(comptime is_encoder: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.binary) {
            return boolean(false);
        }
        const expected = if (is_encoder)
            TextCodec.Mode.encoder
        else
            TextCodec.Mode.decoder;
        return boolean(
            value.isCol() and
                value.asCol().kind == .text_codec and
                value.asCol().data.text_codec.?.mode == expected,
        );
    }

    pub fn isBlob(comptime file_only: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.binary) {
            return boolean(false);
        }
        return boolean(
            value.isCol() and
                value.asCol().kind == .blob and
                (!file_only or value.asCol().data.blob.?.is_file),
        );
    }

    pub fn isTypedArray(comptime kind: TypedArrayObj.ElemKind, value: V) V {
        defer value.drop();
        if (comptime !feat.binary) {
            return boolean(false);
        }
        return boolean(
            value.isCol() and
                value.asCol().kind == .typed_array and
                value.asCol().data.typed_array.?.elem_kind == kind,
        );
    }

    pub fn isStream(comptime role: NodeStreamObj.Role, value: V) V {
        defer value.drop();
        if (comptime !feat.streams) {
            return boolean(false);
        }
        return boolean(
            value.isCol() and
                value.asCol().kind == .node_stream and
                value.asCol().data.node_stream.?.matchesRole(role),
        );
    }

    pub fn isWebStream(comptime kind: WebStreamObj.Kind, value: V) V {
        defer value.drop();
        if (comptime !feat.streams) {
            return boolean(false);
        }
        return boolean(
            value.isCol() and
                value.asCol().kind == .web_stream and
                value.asCol().data.web_stream.?.kind == kind,
        );
    }

    pub fn isCryptoKey(value: V) V {
        defer value.drop();
        if (comptime !feat.crypto_asym) {
            return boolean(false);
        }
        return boolean(
            value.isCol() and
                value.asCol().kind == .crypto_key and
                value.asCol().data.crypto_key.?.is_web_key,
        );
    }

    pub fn isObjectInstance(value: V) V {
        defer value.drop();
        if (value.isCall()) {
            return boolean(true);
        }
        if (!value.isCol()) {
            return boolean(false);
        }
        const k = value.asCol().kind;
        return boolean(k != .bigint and k != .symbol);
    }

    pub fn typeNameBorrowed(value: V) V {
        return switch (value.view()) {
            .nil => strLit("object"),
            .undef => strLit("undefined"),
            .str => strLit("string"),
            .boolean => strLit("boolean"),
            .num => strLit("number"),
            .collection => |obj| blk: {
                if (comptime feat.bigint) {
                    if (obj.kind == .bigint) break :blk strLit("bigint");
                }
                if (comptime feat.symbol) {
                    if (obj.kind == .symbol) break :blk strLit("symbol");
                }
                if (comptime feat.proxy) {
                    if (obj.kind == .proxy) {
                        if (obj.data.proxy.?.is_callable) {
                            break :blk strLit("function");
                        }
                        break :blk strLit("object");
                    }
                }
                if (obj.is_class) {
                    break :blk strLit("function");
                }
                break :blk strLit("object");
            },
            .callable => strLit("function"),
        };
    }

    pub fn typeName(value: V) V {
        defer value.drop();
        return typeNameBorrowed(value);
    }

    pub fn makeNamedError(name: []const u8, message: V) V {
        const text = if (message.isUndef())
            strLit("")
        else if (message.isStr())
            message
        else
            plus(strLit(""), message);
        const value = Collection.make(false, &.{ strLit("name"), str(name), strLit("message"), text });
        value.asCol().is_error = true;
        CallStack.attach(value.asCol());
        return value;
    }

    pub fn makeError(message: V) V {
        return makeNamedError("Error", message);
    }

    pub fn throwError(name: []const u8, msg: []const u8) V {
        const e = makeNamedError(name, str(msg));
        if (pending == null) {
            pending = e;
        } else {
            e.drop();
        }
        return .undef;
    }

    pub fn report(value: V) void {
        defer value.drop();
        var buf: [64]u8 = undefined;
        if (value.isCol() and value.asCol().is_error) {
            const name_s: ?[]const u8 = if (value.asCol().lookup("name")) |sl|
                (if (sl.isStr()) sl.asStr().bytes else null)
            else
                LangOps.builtinErrorName(value.asCol());
            const message = if (value.asCol().lookup("message")) |sl|
                sl.*
            else
                V.undef;
            if (name_s != null and message.isStr()) {
                return std.debug.print("Uncaught {s}: {s}\n", .{ name_s.?, message.asStr().bytes });
            }
        }
        const text = switch (value.view()) {
            .collection => "[object]",
            .callable => "[function]",
            else => value.text(&buf),
        };
        std.debug.print("Uncaught {s}\n", .{text});
    }
};
