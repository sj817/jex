// Extended collection GC reachability traversal (NodeDispatchExtraGc).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const feat = _zls.feat;
const Collection = _zls.Collection;
// @jex-zls:end

pub const NodeDispatchExtraGc = struct {
    inline fn dropOpt(ptr: anytype) void {
        if (ptr) |p| p.deinit();
    }

    fn dropIoBinary(self: *Collection) bool {
        switch (self.kind) {
            .array_buffer => if (comptime feat.binary) dropOpt(self.data.array_buffer),
            .typed_array => if (comptime feat.binary) dropOpt(self.data.typed_array),
            .data_view => if (comptime feat.binary) dropOpt(self.data.data_view),
            .blob => if (comptime feat.binary) dropOpt(self.data.blob),
            .string_decoder => if (comptime feat.binary) dropOpt(self.data.string_decoder),

            .child_process => if (comptime feat.child_proc) dropOpt(self.data.child_process),
            .child_stream => if (comptime feat.child_proc) dropOpt(self.data.child_stream),
            .node_stream => if (comptime feat.streams) dropOpt(self.data.node_stream),

            .net_server => if (comptime feat.net) dropOpt(self.data.net_server),
            .net_socket => if (comptime feat.net) dropOpt(self.data.net_socket),
            .dgram_socket => if (comptime feat.net) dropOpt(self.data.dgram_socket),
            .readline => if (comptime feat.streams) dropOpt(self.data.readline),
            .web_stream => if (comptime feat.streams) dropOpt(self.data.web_stream),
            .form_data => if (comptime feat.http_web) dropOpt(self.data.form_data),
            else => return false,
        }
        return true;
    }

    fn dropCryptoDiag(self: *Collection) bool {
        switch (self.kind) {
            .crypto_cipher => if (comptime feat.crypto) dropOpt(self.data.crypto_cipher),
            .console_obj => {
                if (comptime feat.util_web and feat.streams) dropOpt(self.data.console_obj);
            },
            .crypto_key => if (comptime feat.crypto_asym) dropOpt(self.data.crypto_key),
            .crypto_sign => if (comptime feat.crypto_asym) dropOpt(self.data.crypto_sign),
            .crypto_ecdh => if (comptime feat.crypto_asym) dropOpt(self.data.crypto_ecdh),
            .crypto_dh => if (comptime feat.crypto_asym) dropOpt(self.data.crypto_dh),
            .x509_cert => if (comptime feat.crypto_asym) dropOpt(self.data.x509_cert),

            .diag_channel => if (comptime feat.als_diag) dropOpt(self.data.diag_channel),
            .async_local => if (comptime feat.als_diag) dropOpt(self.data.async_local),

            .web_socket => if (comptime feat.ws) dropOpt(self.data.web_socket),
            .message_channel => if (comptime feat.mc) dropOpt(self.data.message_channel),
            .message_port => if (comptime feat.mc) dropOpt(self.data.message_port),
            .tls_socket => if (comptime feat.tls) dropOpt(self.data.tls_socket),
            else => return false,
        }
        return true;
    }

    fn dropMisc(self: *Collection) void {
        switch (self.kind) {
            .test_ctx => if (comptime feat.test_rt) dropOpt(self.data.test_ctx),
            .fs_dir => if (comptime feat.fs_os) dropOpt(self.data.fs_dir),
            .fs_handle => if (comptime feat.fs_os) dropOpt(self.data.fs_handle),

            .mime_type => if (comptime feat.util_web) dropOpt(self.data.mime_type),
            .mime_params => if (comptime feat.util_web) dropOpt(self.data.mime_params),
            .net_blocklist => if (comptime feat.net) dropOpt(self.data.net_blocklist),
            .net_sockaddr => if (comptime feat.net) dropOpt(self.data.net_sockaddr),
            .broadcast_channel => if (comptime feat.mc) dropOpt(self.data.broadcast_channel),
            .test_mock => if (comptime feat.test_rt) dropOpt(self.data.test_mock),
            else => unreachable,
        }
    }

    fn dropExtended(self: *Collection) void {
        if (dropIoBinary(self)) return;
        if (dropCryptoDiag(self)) return;
        dropMisc(self);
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
