// Extended collection GC reachability traversal (NodeDispatchExtraGc).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const feat = _zls.feat;
const Collection = _zls.Collection;
// @jex-zls:end

pub const NodeDispatchExtraGc = struct {
    fn dropExtended(self: *Collection) void {
        switch (self.kind) {
            .array_buffer => if (comptime feat.binary) {
                if (self.data.array_buffer) |ab| {
                    ab.deinit();
                }
            },

            .typed_array => if (comptime feat.binary) {
                if (self.data.typed_array) |ta| {
                    ta.deinit();
                }
            },

            .data_view => if (comptime feat.binary) {
                if (self.data.data_view) |dv| {
                    dv.deinit();
                }
            },

            .blob => if (comptime feat.binary) {
                if (self.data.blob) |b| {
                    b.deinit();
                }
            },

            .string_decoder => if (comptime feat.binary) {
                if (self.data.string_decoder) |sd| {
                    sd.deinit();
                }
            },

            .child_process => if (comptime feat.child_proc) {
                if (self.data.child_process) |cp| {
                    cp.deinit();
                }
            },

            .child_stream => if (comptime feat.child_proc) {
                if (self.data.child_stream) |cs| {
                    cs.deinit();
                }
            },

            .node_stream => if (comptime feat.streams) {
                if (self.data.node_stream) |ns| {
                    ns.deinit();
                }
            },

            .net_server => if (comptime feat.net) {
                if (self.data.net_server) |ns| {
                    ns.deinit();
                }
            },

            .net_socket => if (comptime feat.net) {
                if (self.data.net_socket) |ns| {
                    ns.deinit();
                }
            },

            .dgram_socket => if (comptime feat.net) {
                if (self.data.dgram_socket) |ds| {
                    ds.deinit();
                }
            },

            .readline => if (comptime feat.streams) {
                if (self.data.readline) |rl| {
                    rl.deinit();
                }
            },

            .web_stream => if (comptime feat.streams) {
                if (self.data.web_stream) |ws| {
                    ws.deinit();
                }
            },

            .form_data => if (comptime feat.http_web) {
                if (self.data.form_data) |fd| {
                    fd.deinit();
                }
            },

            .crypto_cipher => if (comptime feat.crypto) {
                if (self.data.crypto_cipher) |c| {
                    c.deinit();
                }
            },

            .console_obj => if (comptime feat.util_web and feat.streams) {
                if (self.data.console_obj) |c| {
                    c.deinit();
                }
            },

            .crypto_key => if (comptime feat.crypto_asym) {
                if (self.data.crypto_key) |k| {
                    k.deinit();
                }
            },

            .crypto_sign => if (comptime feat.crypto_asym) {
                if (self.data.crypto_sign) |s| {
                    s.deinit();
                }
            },

            .crypto_ecdh => if (comptime feat.crypto_asym) {
                if (self.data.crypto_ecdh) |e| {
                    e.deinit();
                }
            },

            .crypto_dh => if (comptime feat.crypto_asym) {
                if (self.data.crypto_dh) |d| {
                    d.deinit();
                }
            },
            .x509_cert => if (comptime feat.crypto_asym) {
                if (self.data.x509_cert) |x| {
                    x.deinit();
                }
            },
            .diag_channel => if (comptime feat.als_diag) {
                if (self.data.diag_channel) |ch| {
                    ch.deinit();
                }
            },
            .async_local => if (comptime feat.als_diag) {
                if (self.data.async_local) |a| {
                    a.deinit();
                }
            },
            .web_socket => if (comptime feat.ws) {
                if (self.data.web_socket) |ws| {
                    ws.deinit();
                }
            },
            .message_channel => if (comptime feat.mc) {
                if (self.data.message_channel) |mc| {
                    mc.deinit();
                }
            },
            .message_port => if (comptime feat.mc) {
                if (self.data.message_port) |mp| {
                    mp.deinit();
                }
            },
            .tls_socket => if (comptime feat.tls) {
                if (self.data.tls_socket) |ts| {
                    ts.deinit();
                }
            },
            .test_ctx => if (comptime feat.test_rt) {
                if (self.data.test_ctx) |tc| {
                    tc.deinit();
                }
            },
            .fs_dir => if (comptime feat.fs_os) {
                if (self.data.fs_dir) |d| {
                    d.deinit();
                }
            },
            .fs_handle => if (comptime feat.fs_os) {
                if (self.data.fs_handle) |h| {
                    h.deinit();
                }
            },
            .mime_type => if (comptime feat.util_web) {
                if (self.data.mime_type) |m| {
                    m.deinit();
                }
            },
            .mime_params => if (comptime feat.util_web) {
                if (self.data.mime_params) |p| {
                    p.deinit();
                }
            },
            .net_blocklist => if (comptime feat.net) {
                if (self.data.net_blocklist) |b| {
                    b.deinit();
                }
            },
            .net_sockaddr => if (comptime feat.net) {
                if (self.data.net_sockaddr) |s| {
                    s.deinit();
                }
            },
            .broadcast_channel => if (comptime feat.mc) {
                if (self.data.broadcast_channel) |bc| {
                    bc.deinit();
                }
            },
            .test_mock => if (comptime feat.test_rt) {
                if (self.data.test_mock) |tm| {
                    tm.deinit();
                }
            },
            else => unreachable,
        }
    }

    fn reachesExtended(self: *Collection, target: *Collection) bool {
        return switch (self.kind) {
            .child_process => if (comptime feat.child_proc)
                (if (self.data.child_process) |cp| cp.reaches(target) else false)
            else
                false,
            .child_stream => if (comptime feat.child_proc)
                (if (self.data.child_stream) |cs| cs.reaches(target) else false)
            else
                false,
            .node_stream => if (comptime feat.streams)
                (if (self.data.node_stream) |ns| ns.reaches(target) else false)
            else
                false,
            .net_server => if (comptime feat.net)
                (if (self.data.net_server) |ns| ns.reaches(target) else false)
            else
                false,
            .net_socket => if (comptime feat.net)
                (if (self.data.net_socket) |ns| ns.reaches(target) else false)
            else
                false,
            .dgram_socket => if (comptime feat.net)
                (if (self.data.dgram_socket) |ds| ds.reaches(target) else false)
            else
                false,
            .readline => if (comptime feat.streams)
                (if (self.data.readline) |rl| rl.reaches(target) else false)
            else
                false,
            .web_stream => if (comptime feat.streams)
                (if (self.data.web_stream) |ws| ws.reaches(target) else false)
            else
                false,
            .form_data => if (comptime feat.http_web)
                (if (self.data.form_data) |fd| fd.reaches(target) else false)
            else
                false,
            .console_obj => if (comptime feat.util_web and feat.streams)
                (if (self.data.console_obj) |c| c.reaches(target) else false)
            else
                false,
            .diag_channel => if (comptime feat.als_diag)
                (if (self.data.diag_channel) |ch| ch.reaches(target) else false)
            else
                false,
            .web_socket => if (comptime feat.ws)
                (if (self.data.web_socket) |ws| ws.reaches(target) else false)
            else
                false,
            .message_channel => if (comptime feat.mc)
                (if (self.data.message_channel) |mc| mc.reaches(target) else false)
            else
                false,
            .message_port => if (comptime feat.mc)
                (if (self.data.message_port) |mp| mp.reaches(target) else false)
            else
                false,
            .tls_socket => if (comptime feat.tls)
                (if (self.data.tls_socket) |ts| ts.reaches(target) else false)
            else
                false,
            .mime_type => if (comptime feat.util_web)
                (if (self.data.mime_type) |m| m.reaches(target) else false)
            else
                false,
            .broadcast_channel => if (comptime feat.mc)
                (if (self.data.broadcast_channel) |bc| bc.reaches(target) else false)
            else
                false,
            .test_mock => if (comptime feat.test_rt)
                (if (self.data.test_mock) |tm| tm.reaches(target) else false)
            else
                false,
            else => false,
        };
    }
};
