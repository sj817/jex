// Native Object.* and Array.from / Array.of built-ins plus ECMA-262 own key order.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Es2025Extra = _zls.Es2025Extra;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const ObjectsEnum = _zls.ObjectsEnum;
const Pack = _zls.Pack;
const ProxyOps = _zls.ProxyOps;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Objects = struct {
    const eq = std.mem.eql;
    const arrayIndex = ObjectsEnum.arrayIndex;
    const freeKeys = ObjectsEnum.freeKeys;
    const assignChecked = ObjectsEnum.assignChecked;
    const ownVisibleKeys = ObjectsEnum.ownVisibleKeys;
    const ownIndices = ObjectsEnum.ownIndices;
    const indexKey = ObjectsEnum.indexKey;
    const keyString = ObjectsEnum.keyString;
    const objectEnum = ObjectsEnum.objectEnum;
    const objectFromEntries = ObjectsEnum.objectFromEntries;
    const objectAssign = ObjectsEnum.objectAssign;

    fn objectHasOwn(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const key_v = Builtins.arg(args, 1);
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(obj)) {
                const p = obj.asCol().data.proxy.?;
                if (!p.checkRevoked()) return .undef;
                return objectHasOwn(&.{ p.target.read(), key_v.read() });
            }
        }
        if (comptime feat.symbol) {
            if (key_v.isCol() and key_v.asCol().kind == .symbol) {
                if (obj.isCall()) {
                    const p = CallableProps.getProps(obj.asCall()) orelse return boolean(false);
                    return boolean(p.lookupSymbol(key_v.asCol().data.symbol.?.id) != null);
                }
                const sym_id = key_v.asCol().data.symbol.?.id;
                const found = obj.isCol() and obj.asCol().kind == .object and
                    obj.asCol().lookupSymbol(sym_id) != null;
                return boolean(found);
            }
        }
        var buf: [64]u8 = undefined;
        const key = Collection.property(key_v, &buf);
        if (obj.isCall()) {
            if (eq(u8, key, "length") or eq(u8, key, "name")) return boolean(true);
            const p = CallableProps.getProps(obj.asCall()) orelse return boolean(false);
            return boolean(LangOps.hasOwnPublic(p, key));
        }
        if (obj.isStr()) {
            if (eq(u8, key, "length")) return boolean(true);
            if (arrayIndex(key)) |idx| {
                const len = std.unicode.calcUtf16LeLen(obj.asStr().bytes) catch fail("invalid UTF-8");
                return boolean(idx < len);
            }
            return boolean(false);
        }
        if (!obj.isCol()) return boolean(false);
        return switch (obj.asCol().kind) {
            .array => blk: {
                if (eq(u8, key, "length") or obj.asCol().lookup(key) != null) {
                    break :blk boolean(true);
                }
                const ex = obj.asCol().arrayExtras() orelse break :blk boolean(false);
                if (ex.match_index == null) break :blk boolean(false);
                break :blk boolean(
                    eq(u8, key, "index") or eq(u8, key, "input") or eq(u8, key, "groups"),
                );
            },
            .object => boolean(LangOps.hasOwnPublic(obj.asCol(), key)),

            .regexp => boolean(eq(u8, key, "lastIndex")),

            .bytes => blk: {
                if (comptime !feat.binary) break :blk boolean(false);
                const idx = arrayIndex(key) orelse break :blk boolean(false);
                break :blk boolean(idx < obj.asCol().data.bytes.?.len);
            },

            .typed_array => blk: {
                if (comptime !feat.binary) break :blk boolean(false);
                const idx = arrayIndex(key) orelse break :blk boolean(false);
                break :blk boolean(idx < obj.asCol().data.typed_array.?.len);
            },

            .map,
            .set,
            .weak_map,
            .weak_set,
            .bigint,
            .symbol,
            .iterator,
            .date,
            .promise,
            .async_frame,
            .url,
            .search_params,
            .text_codec,
            .crypto_hash,
            .crypto_cipher,
            .console_obj,
            .crypto_key,
            .crypto_sign,
            .crypto_ecdh,
            .crypto_dh,
            .x509_cert,
            .diag_channel,
            .async_local,
            .web_socket,
            .message_channel,
            .message_port,
            .broadcast_channel,
            .tls_socket,
            .test_ctx,
            .test_mock,
            .fs_dir,
            .fs_handle,
            .mime_type,
            .mime_params,
            .proxy,
            .headers,
            .http_request,
            .http_response,
            .http_server,
            .http_incoming,
            .http_server_res,
            .http_client_req,
            .event_emitter,
            .web_event,
            .event_target,
            .abort_signal,
            .abort_controller,
            .array_buffer,
            .data_view,
            .blob,
            .string_decoder,
            .child_process,
            .child_stream,
            .node_stream,
            .net_server,
            .net_socket,
            .net_blocklist,
            .net_sockaddr,
            .dgram_socket,
            .readline,
            .web_stream,
            .form_data,
            => boolean(false),
        };
    }

    fn objectIs(args: []const V) V {
        defer Builtins.release(args);
        return boolean(Builtins.arg(args, 0).sameValue(Builtins.arg(args, 1)));
    }

    fn arrayOf(args: []const V) V {
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer pack.free();
        for (args) |item| pack.add(item.read());
        return Collection.make(true, pack.values.items);
    }

    fn appendMapped(out_items: *std.ArrayList(V), item: V, idx: usize, map_fn: ?Callable) bool {
        if (map_fn) |cb| {
            defer item.drop();
            const mapped = cb.callback(&.{ item, Builtins.size(idx) });
            if (pending != null) {
                mapped.drop();
                Builtins.release(out_items.items);
                return false;
            }
            out_items.append(allocator, mapped) catch @panic("out of memory");
        } else {
            out_items.append(allocator, item) catch @panic("out of memory");
        }
        return true;
    }

    fn arrayFrom(args: []const V) V {
        defer Builtins.release(args);
        const src = Builtins.arg(args, 0);
        if (src.isNil() or src.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");

        const map_arg = Builtins.arg(args, 1);
        const map_fn: ?Callable = if (map_arg.isUndef())
            null
        else if (map_arg.isCall())
            map_arg.asCall()
        else
            return Flow.throwError("TypeError", "Array.from mapFn must be a function");
        if (args.len > 2 and !args[2].isUndef()) fail("Array.from thisArg is not supported");
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        if (Iterator.canIterate(src)) {
            var iter = Iterator.initBorrowed(src);
            defer iter.deinit();
            var idx: usize = 0;
            while (iter.next()) |item| : (idx += 1) {
                if (!appendMapped(&out_items, item, idx, map_fn)) return .undef;
            }
            if (pending != null) {
                Builtins.release(out_items.items);
                return .undef;
            }
        } else if (pending != null) {
            return .undef;
        } else if (src.isCol() and
            (src.asCol().kind == .object or
                ((comptime feat.proxy) and src.asCol().kind == .proxy)))
        {
            const len_v = Collection.getBorrowed(src, str("length"));
            defer len_v.drop();
            if (pending != null) return .undef;
            const raw = if (len_v.isUndef()) 0.0 else Builtins.integer(len_v);
            const len: usize = if (raw <= 0 or !std.math.isFinite(raw))
                0
            else
                @intFromFloat(@min(raw, 4294967295.0));
            for (0..len) |i| {
                const item = Collection.getBorrowed(src, Builtins.size(i));
                if (pending != null) {
                    item.drop();
                    Builtins.release(out_items.items);
                    return .undef;
                }
                if (!appendMapped(&out_items, item, i, map_fn)) return .undef;
            }
        }
        return Collection.make(true, out_items.items);
    }
    var proto_sentinels: [12]?*Collection = .{null} ** 12;

    fn protoSentinel(comptime idx: usize, args: []const V) V {
        defer Builtins.release(args);
        if (proto_sentinels[idx] == null) {
            const v = Collection.make(false, &.{});
            if (comptime feat.obj_extra) Es2025Extra.populateProto(idx, v.asCol());
            proto_sentinels[idx] = v.asCol();
        }
        return V.makeCol(proto_sentinels[idx].?).read();
    }

    fn protoBuiltin(comptime name: []const u8, args: []const V) ?V {
        const names = .{
            "proto_object",   "proto_array",     "proto_string",  "proto_number",
            "proto_function", "global_this_obj", "proto_regexp",  "proto_date",
            "proto_map",      "proto_set",       "proto_weakmap", "proto_weakset",
        };
        inline for (names, 0..) |pn, idx| {
            if (comptime std.mem.eql(u8, name, pn)) return protoSentinel(idx, args);
        }

        if (comptime feat.obj_extra and std.mem.eql(u8, name, "proto_bind_ctor")) {
            return Es2025Extra.bindCtorProto(args);
        }

        return null;
    }

    fn cleanup() void {
        if (comptime feat.obj_extra) Es2025Extra.cleanupWeakCtors();
        for (&proto_sentinels) |*slot| {
            if (slot.*) |c| {
                slot.* = null;
                c.drop();
            }
        }
    }

    fn templateObj(args: []const V) V {
        const cooked = Builtins.arg(args, 0);
        const raw = Builtins.arg(args, 1);
        if (args.len > 2) Builtins.release(args[2..]);
        raw.asCol().is_frozen = true;
        raw.asCol().is_sealed = true;
        raw.asCol().is_extensible = false;
        cooked.asCol().ensureArrayExtras().template_raw = raw;
        cooked.asCol().is_frozen = true;
        cooked.asCol().is_sealed = true;
        cooked.asCol().is_extensible = false;
        return cooked;
    }

    fn arrayNew(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return Collection.make(true, &.{});
        if (args.len == 1 and args[0].isNum()) {
            const n = args[0].asNum();
            if (!std.math.isFinite(n) or n < 0 or n > 4294967295.0 or @trunc(n) != n)
                return Flow.throwError("RangeError", "Invalid array length");
            const len: usize = @intFromFloat(n);
            const arr = Collection.make(true, &.{});
            if (len > 0) {
                arr.asCol().allocItems(len);
                @memset(arr.asCol().items, .undef);
            }

            return arr;
        }

        var pack: Pack = .{};
        defer pack.free();
        for (args) |item| pack.add(item.read());
        return Collection.make(true, pack.values.items);
    }
};
