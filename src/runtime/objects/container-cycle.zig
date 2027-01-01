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

        if (node.reaches(self)) {
            return node;
        }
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

    fn reaches(self: *Collection, target: *Collection) bool {
        if (self.id == target.id) return true;
        if (self.visited == Collection.epoch) return false;
        self.visited = Collection.epoch;
        if (self.props) |p| {
            if (p.reaches(target)) return true;
        }
        switch (self.kind) {
            .array => {
                if (self.data.array_extra) |ex| {
                    if (ex.match_groups) |grp| {
                        if (grp.storage()) |n| {
                            if (n.reaches(target)) return true;
                        }
                    }
                    if (ex.template_raw) |raw| {
                        if (raw.storage()) |n| {
                            if (n.reaches(target)) return true;
                        }
                    }
                }
                for (self.items) |child| {
                    if (child.storage()) |n| {
                        if (n.reaches(target)) return true;
                    }
                }
            },
            .object => {
                if (self.isDense()) {
                    for (self.items) |it| {
                        if (it.storage()) |n| {
                            if (n.reaches(target)) return true;
                        }
                    }
                } else {
                    var i: usize = 1;

                    while (i < self.items.len) : (i += 2) {
                        if (self.items[i].storage()) |n| {
                            if (n.reaches(target)) return true;
                        }
                    }
                }
            },
            .map, .set => for (self.data.table.?.entries.items) |row| if (row.active) {
                if (row.key.storage()) |n| {
                    if (n.reaches(target)) return true;
                }
                if (row.value.storage()) |n| {
                    if (n.reaches(target)) return true;
                }
            },
            .weak_map, .weak_set => {
                if (comptime feat.weak) {
                    if (self.data.weak_table) |wt| {
                        if (wt.reaches(target)) {
                            return true;
                        }
                    }
                }
            },
            .proxy => {
                if (comptime feat.proxy) {
                    if (self.data.proxy) |p| {
                        if (p.reaches(target)) {
                            return true;
                        }
                    }
                }
            },
            .iterator => {
                if (self.data.iter) |st| {
                    if (!st.done) {
                        if (st.target) |t| {
                            if (t.reaches(target)) {
                                return true;
                            }
                        }
                    }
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
            => {},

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
            => if (NodeDispatch.reachesExtended(self, target)) return true,
            .promise => if (comptime feat.async_rt)
                if (self.data.promise) |ps| {
                    if (ps.value.storage()) |n| {
                        if (n.reaches(target)) return true;
                    }
                    for (ps.reactions.items) |r| {
                        if (r.on_fulfilled) |f| {
                            if (f.storage()) |n| {
                                if (n.reaches(target)) return true;
                            }
                        }
                        if (r.on_rejected) |f| {
                            if (f.storage()) |n| {
                                if (n.reaches(target)) return true;
                            }
                        }

                        if (r.child) |c| {
                            if (c.reaches(target)) return true;
                        }

                        if (r.async_frame) |af_c| {
                            if (af_c.reaches(target)) return true;
                        }
                    }
                },
            .async_frame => if (comptime feat.async_rt)
                if (self.data.async_frame) |af| {
                    for (af.slots) |v| {
                        if (v.storage()) |n| {
                            if (n.reaches(target)) return true;
                        }
                    }

                    for (af.env) |v| {
                        if (v.storage()) |n| {
                            if (n.reaches(target)) return true;
                        }
                    }
                    if (af.receiver.storage()) |n| {
                        if (n.reaches(target)) return true;
                    }

                    if (af.resume_val.storage()) |n| {
                        if (n.reaches(target)) return true;
                    }

                    if (af.yield_val.storage()) |n| {
                        if (n.reaches(target)) return true;
                    }

                    if (af.out) |o| {
                        if (o.reaches(target)) return true;
                    }

                    for (af.gen_queue.items) |req| {
                        if (req.arg.storage()) |n| {
                            if (n.reaches(target)) return true;
                        }

                        if (req.out.reaches(target)) return true;
                    }
                },
        }

        return false;
    }
};
