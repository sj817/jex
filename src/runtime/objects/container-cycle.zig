// Collection property lookup, mutation, reachability and field update operations.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Collection = _zls.Collection;
const CycleDiag = _zls.CycleDiag;
const NodeDispatch = _zls.NodeDispatch;
const V = _zls.V;
// @jex-zls:end
pub const ContainerCycle = struct {
    const kindLabel = CycleDiag.kindLabel;
    const failCycleImpl = CycleDiag.failCycleImpl;
    const failCycleFrom = CycleDiag.failCycleFrom;
    const failCycle = CycleDiag.failCycle;
    const failCycleIdx = CycleDiag.failCycleIdx;

    inline fn findCycleNode(self: *Collection, value: V) ?*Collection {
        const node = value.storage() orelse return null;
        if (node.id == self.id) return node;
        if (use_arc and self.refs == 1 and !self.has_weak and self.kind != .proxy) return null;
        if (node.props == null) switch (node.kind) {
            .array => if (node.data.array_extra == null) {
                if (node.items.len == 0) return null;
                if (node.items.len <= 16) {
                    var has_child = false;
                    for (node.items) |it| if (it.storage() != null) {
                        has_child = true;
                        break;
                    };
                    if (!has_child) return null;
                }
            },
            .object => {
                if (node.items.len == 0) return null;
                if (node.items.len <= 32) {
                    var has_child = false;
                    if (node.isDense()) {
                        for (node.items) |it| if (it.storage() != null) {
                            has_child = true;
                            break;
                        };
                    } else {
                        var i: usize = 1;
                        while (i < node.items.len) : (i += 2) if (node.items[i].storage() != null) {
                            has_child = true;
                            break;
                        };
                    }
                    if (!has_child) return null;
                }
            },
            .date,
            .bigint,
            .symbol,
            .regexp,
            .bytes,
            .url,
            .search_params,
            .text_codec,
            .crypto_hash,
            .crypto_cipher,
            .crypto_key,
            .crypto_sign,
            .crypto_ecdh,
            => return null,
            .crypto_dh,
            .x509_cert,
            .net_blocklist,
            .net_sockaddr,
            .async_local,
            .test_ctx,
            .headers,
            .http_server_res,
            .array_buffer,
            .typed_array,
            .data_view,
            .blob,
            .string_decoder,
            .fs_dir,
            .fs_handle,
            .mime_params,
            => return null,
            else => {},
        };

        Collection.epoch += 1;
        if (node.reaches(self)) return node;
        return null;
    }

    fn checkCycleNamed(self: *Collection, edge: []const u8, value: V) void {
        if (comptime !(@hasDecl(feat, "strict_acyclic") and feat.strict_acyclic)) return;
        if (findCycleNode(self, value)) |node| {
            @call(.never_inline, failCycleImpl, .{ kindLabel(self), edge, self, node, value.isCall() });
        }
    }

    fn checkCycleIdx(self: *Collection, idx: usize, value: V) void {
        if (comptime !(@hasDecl(feat, "strict_acyclic") and feat.strict_acyclic)) return;
        if (findCycleNode(self, value)) |node| {
            @call(.never_inline, failCycleIdx, .{ self, idx, node, value.isCall() });
        }
    }

    fn checkCycle(self: *Collection, value: V) void {
        if (comptime !(@hasDecl(feat, "strict_acyclic") and feat.strict_acyclic)) return;
        checkCycleNamed(self, "", value);
    }

    inline fn valReaches(v: V, target: *Collection) bool {
        if (v.storage()) |n| return n.reaches(target);
        return false;
    }

    fn reachesArray(self: *Collection, target: *Collection) bool {
        if (self.data.array_extra) |ex| {
            if (ex.match_groups) |grp| {
                if (valReaches(grp, target)) return true;
            }
            if (ex.template_raw) |raw| {
                if (valReaches(raw, target)) return true;
            }
        }
        for (self.items) |child| if (valReaches(child, target)) return true;
        return false;
    }

    fn reachesObject(self: *Collection, target: *Collection) bool {
        if (self.isDense()) {
            for (self.items) |it| if (valReaches(it, target)) return true;
            return false;
        }
        var i: usize = 1;
        while (i < self.items.len) : (i += 2) {
            if (valReaches(self.items[i], target)) return true;
        }
        return false;
    }

    fn reachesPromise(self: *Collection, target: *Collection) bool {
        if (comptime !feat.async_rt) return false;
        const ps = self.data.promise orelse return false;
        if (valReaches(ps.value, target)) return true;
        for (ps.reactions.items) |r| {
            if (r.on_fulfilled) |f| {
                if (valReaches(f, target)) return true;
            }
            if (r.on_rejected) |f| {
                if (valReaches(f, target)) return true;
            }
            if (r.child) |c| {
                if (c.reaches(target)) return true;
            }
            if (r.async_frame) |af_c| {
                if (af_c.reaches(target)) return true;
            }
        }
        return false;
    }

    fn reachesAsyncFrame(self: *Collection, target: *Collection) bool {
        if (comptime !feat.async_rt) return false;
        const af = self.data.async_frame orelse return false;
        for (af.slots) |v| if (valReaches(v, target)) return true;
        for (af.env) |v| if (valReaches(v, target)) return true;
        if (valReaches(af.receiver, target)) return true;
        if (valReaches(af.resume_val, target)) return true;
        if (valReaches(af.yield_val, target)) return true;
        if (af.out) |o| {
            if (o.reaches(target)) return true;
        }
        for (af.gen_queue.items) |req| {
            if (valReaches(req.arg, target) or req.out.reaches(target)) return true;
        }

        return false;
    }

    fn reaches(self: *Collection, target: *Collection) bool {
        if (self.id == target.id) return true;

        const ep = Collection.epoch & Collection.VISITED_MASK;
        if ((self.visited & Collection.VISITED_MASK) == ep) return false;
        self.visited = (self.visited & Collection.HAS_REF_BIT) | ep;

        if (self.props) |p| {
            if (p.reaches(target)) return true;
        }

        return switch (self.kind) {
            .array => reachesArray(self, target),
            .object => reachesObject(self, target),
            .map, .set => blk: {
                for (self.data.table.?.entries.items) |row| if (row.active) {
                    if (valReaches(row.key, target) or valReaches(row.value, target)) break :blk true;
                };
                break :blk false;
            },
            .weak_map, .weak_set => (comptime feat.weak) and
                (if (self.data.weak_table) |wt| wt.reaches(target) else false),
            .proxy => (comptime feat.proxy) and
                (if (self.data.proxy) |p| p.reaches(target) else false),
            .iterator => if (self.data.iter) |st|
                (!st.done and if (st.target) |t| t.reaches(target) else false)
            else
                false,
            .promise => reachesPromise(self, target),
            .async_frame => reachesAsyncFrame(self, target),
            .http_request,
            .http_response,
            .http_server,
            .http_incoming,
            .http_client_req,
            .event_emitter,
            .web_event,
            .event_target,
            .abort_signal,
            .abort_controller,
            .child_process,
            .child_stream,
            .node_stream,
            .net_server,
            => NodeDispatch.reachesExtended(self, target),
            .net_socket,
            .dgram_socket,
            .readline,
            .web_stream,
            .form_data,
            .console_obj,
            .diag_channel,
            .web_socket,
            .message_channel,
            .message_port,
            .broadcast_channel,
            .tls_socket,
            .test_mock,
            .mime_type,
            => NodeDispatch.reachesExtended(self, target),
            else => false,
        };
    }
};
