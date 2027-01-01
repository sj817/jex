// Object enumeration and assign helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const ObjectsEnum = _zls.ObjectsEnum;
const Pack = _zls.Pack;
const ProxyHooks = _zls.ProxyHooks;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ObjectsEnumAssign = struct {
    const eq = std.mem.eql;
    const assignTargetProp = ObjectsEnum.assignTargetProp;
    const ownVisibleKeys = ObjectsEnum.ownVisibleKeys;
    const freeKeys = ObjectsEnum.freeKeys;
    const indexKey = ObjectsEnum.indexKey;
    const isPureShapeNoIndex = ObjectsEnum.isPureShapeNoIndex;
    const keyString = ObjectsEnum.keyString;

    fn objectFromEntries(args: []const V) V {
        defer Builtins.release(args);

        const src = Builtins.arg(args, 0);

        if (!Iterator.canIterate(src)) {
            if (pending != null) return .undef;

            return Flow.throwError("TypeError", "Object.fromEntries input is not iterable");
        }

        var pack: Pack = .{};
        defer pack.free();
        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();
        while (iter.next()) |pair| {
            defer pair.drop();

            const is_valid_pair = pair.isCol() and
                (pair.asCol().kind == .array or
                    pair.asCol().kind == .object or
                    ((comptime feat.proxy) and pair.asCol().kind == .proxy));

            if (!is_valid_pair) {
                Builtins.release(pack.values.items);

                return Flow.throwError("TypeError", "Iterator value is not an entry object");
            }

            const raw_key = Collection.getBorrowed(pair, num(0));
            defer raw_key.drop();

            if (pending != null) {
                Builtins.release(pack.values.items);

                return .undef;
            }

            const val = Collection.getBorrowed(pair, num(1));
            if (pending != null) {
                val.drop();
                Builtins.release(pack.values.items);
                return .undef;
            }
            pack.field(keyString(raw_key), val);
        }

        if (pending != null) {
            Builtins.release(pack.values.items);
            return .undef;
        }

        return Collection.make(false, pack.values.items);
    }

    fn objectAssign(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target.isNil() or target.isUndef())
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        const is_col_expando = target.isCol() and target.asCol().kind != .object and
            (!(comptime feat.proxy) or target.asCol().kind != .proxy);
        const expando_kind: u8 = ek_blk: {
            if (!is_col_expando) break :ek_blk 0;
            if (target.asCol().kind == .array) break :ek_blk 1;
            if ((comptime feat.regex) and target.asCol().kind == .regexp) break :ek_blk 2;
            break :ek_blk 3;
        };
        const dst: *Collection = if (target.isCall())
            CallableProps.ensureProps(target.asCall())
        else if (target.isCol())
            if (is_col_expando)
                CallableProps.ensureExpando(target.asCol())
            else
                target.asCol()
        else
            fail("Object.assign target must be a plain object or instance");
        const dst_owner: ?*Collection = if (target.isCall())
            target.asCall().env
        else
            target.asCol();
        for (args[1..]) |src| {
            if (src.isNil() or src.isUndef()) continue;
            if (src.isCall()) {
                const sc = CallableProps.getProps(src.asCall()) orelse continue;
                if (sc.id == dst.id) continue;
                const keys = ownVisibleKeys(sc, false);
                defer freeKeys(keys);
                for (keys) |kv| {
                    if (eq(u8, kv.asStr().bytes, "prototype")) continue;
                    const val = LangOps.readOwnProp(V.makeCol(sc), kv.asStr().bytes) orelse V.undef;
                    if (pending != null) {
                        val.drop();
                        return .undef;
                    }

                    if (!assignTargetProp(target, dst, dst_owner, expando_kind, kv.read(), val)) {
                        return .undef;
                    }
                }
                continue;
            }

            if (src.isStr()) {
                const s = Builtins.units(src.asStr().bytes);
                defer allocator.free(s);
                for (0..s.len) |i| {
                    const ch = Builtins.fromUnits(s[i..][0..1]);
                    if (!assignTargetProp(target, dst, dst_owner, expando_kind, indexKey(i), ch)) {
                        return .undef;
                    }
                }
                continue;
            }

            if (!src.isCol()) continue;
            const sc = src.asCol();
            switch (sc.kind) {
                .array => {
                    for (sc.items, 0..) |item, i| {
                        const ok = assignTargetProp(
                            target,
                            dst,
                            dst_owner,
                            expando_kind,
                            indexKey(i),
                            item.read(),
                        );
                        if (!ok) {
                            return .undef;
                        }
                    }

                    if (sc.arrayExtras()) |ex| {
                        if (ex.match_index) |idx| {
                            const idx_v = num(@floatFromInt(idx));
                            const ok_idx = assignTargetProp(
                                target,
                                dst,
                                dst_owner,
                                expando_kind,
                                str("index"),
                                idx_v,
                            );
                            if (!ok_idx) {
                                return .undef;
                            }
                            const inp_v: V = if (ex.match_input) |iv|
                                iv.read()
                            else
                                .undef;
                            const ok_inp = assignTargetProp(
                                target,
                                dst,
                                dst_owner,
                                expando_kind,
                                str("input"),
                                inp_v,
                            );
                            if (!ok_inp) {
                                return .undef;
                            }
                            const grp_v: V = if (ex.match_groups) |gv|
                                gv.read()
                            else
                                .undef;
                            const ok_grp = assignTargetProp(
                                target,
                                dst,
                                dst_owner,
                                expando_kind,
                                str("groups"),
                                grp_v,
                            );
                            if (!ok_grp) {
                                return .undef;
                            }
                        }
                    }
                },
                .object => {
                    if (sc.id == dst.id) continue;
                    const pure_dst = dst.kind == .object and !dst.has_accessor and !dst.has_proto;
                    if (pure_dst and isPureShapeNoIndex(sc)) {
                        if (sc.isDense()) {
                            var kbuf: [ShapeTable.max_dense_props]V = undefined;
                            _ = ShapeTable.fillKeys(sc.shape_id, kbuf[0..sc.items.len]);
                            for (sc.items, 0..) |val, k| {
                                const ok = assignTargetProp(
                                    target,
                                    dst,
                                    dst_owner,
                                    expando_kind,
                                    kbuf[k].read(),
                                    val.read(),
                                );
                                if (!ok) {
                                    return .undef;
                                }
                            }
                        } else {
                            var i: usize = 0;
                            while (i < sc.items.len) : (i += 2) {
                                const ok = assignTargetProp(
                                    target,
                                    dst,
                                    dst_owner,
                                    expando_kind,
                                    sc.items[i].read(),
                                    sc.items[i + 1].read(),
                                );
                                if (!ok) {
                                    return .undef;
                                }
                            }
                        }
                        continue;
                    }

                    const keys = ownVisibleKeys(sc, sc.is_error);
                    defer freeKeys(keys);
                    for (keys) |kv| {
                        const val = LangOps.readOwnProp(src, kv.asStr().bytes) orelse V.undef;
                        if (pending != null) {
                            val.drop();
                            return .undef;
                        }

                        const ok = assignTargetProp(
                            target,
                            dst,
                            dst_owner,
                            expando_kind,
                            kv.read(),
                            val,
                        );
                        if (!ok) return .undef;
                    }

                    if (comptime feat.symbol) {
                        const sym_c: ?*Collection = sym_blk: {
                            if (sc.isDense()) break :sym_blk sc.props;
                            if (sc.items.len == 0 and sc.props != null) break :sym_blk sc.props;
                            break :sym_blk sc;
                        };
                        if (sym_c) |smc| {
                            var si: usize = 0;
                            while (si < smc.items.len) : (si += 2) {
                                if (smc.items[si].isCol() and smc.items[si].asCol().kind == .symbol) {
                                    const ok = assignTargetProp(
                                        target,
                                        dst,
                                        dst_owner,
                                        expando_kind,
                                        smc.items[si].read(),
                                        smc.items[si + 1].read(),
                                    );
                                    if (!ok) return .undef;
                                }
                            }
                        }
                    }
                },
                .bytes => if (comptime feat.binary) {
                    for (sc.data.bytes.?.slice(), 0..) |b, i| {
                        const bv = num(@floatFromInt(b));
                        if (!assignTargetProp(target, dst, dst_owner, expando_kind, indexKey(i), bv)) {
                            return .undef;
                        }
                    }
                },
                .typed_array => if (comptime feat.binary) {
                    const ta = sc.data.typed_array.?;
                    for (0..ta.len) |i| {
                        const elem = if (BigIntTypedArray.isBigIntKind(ta.elem_kind))
                            BigIntTypedArray.readElemV(ta, i)
                        else
                            num(ta.getElem(i));
                        if (!assignTargetProp(target, dst, dst_owner, expando_kind, indexKey(i), elem)) {
                            return .undef;
                        }
                    }
                },
                .proxy => {
                    if (comptime feat.proxy) {
                        if (!ProxyHooks.assignFromProxy(dst, src)) {
                            return .undef;
                        }
                    }
                },
                .map,
                .set,
                .weak_map,
                .weak_set,
                .bigint,
                .symbol,
                .iterator,
                .date,
                .regexp,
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
                => {},
            }
        }

        return target.read();
    }
};
