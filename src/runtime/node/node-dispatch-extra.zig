// Extended built-in dispatch lifecycle, properties, reachability, and method forwarding.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BlobBuiltin = _zls.BlobBuiltin;
const BroadcastChannelBuiltin = _zls.BroadcastChannelBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoDhObj = _zls.CryptoDhObj;
const CryptoEcdhObj = _zls.CryptoEcdhObj;
const FormDataBuiltin = _zls.FormDataBuiltin;
const FsDirObj = _zls.FsDirObj;
const FsFileHandleObj = _zls.FsFileHandleObj;
const MessageChannelBuiltin = _zls.MessageChannelBuiltin;
const MimeParamsObj = _zls.MimeParamsObj;
const MimeTypeObj = _zls.MimeTypeObj;
const NetBlockListObj = _zls.NetBlockListObj;
const NodeAsyncHooks = _zls.NodeAsyncHooks;
const NodeChildProcess = _zls.NodeChildProcess;
const NodeConsole = _zls.NodeConsole;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoSign = _zls.NodeCryptoSign;
const NodeDgram = _zls.NodeDgram;
const NodeDiagChannel = _zls.NodeDiagChannel;
const NodeDispatchExtraCalls = _zls.NodeDispatchExtraCalls;
const NodeDispatchExtraWeb = _zls.NodeDispatchExtraWeb;
const NodeNet = _zls.NodeNet;
const NodeReadline = _zls.NodeReadline;
const NodeStream = _zls.NodeStream;
const NodeTest = _zls.NodeTest;
const NodeTestMock = _zls.NodeTestMock;
const NodeTls = _zls.NodeTls;
const StringDecoderBuiltin = _zls.StringDecoderBuiltin;
const V = _zls.V;
const WebSocketBuiltin = _zls.WebSocketBuiltin;
const WebStreams = _zls.WebStreams;
const X509CertObj = _zls.X509CertObj;
const fail = _zls.fail;
// @jex-zls:end

pub const NodeDispatchExtra = struct {
    const eq = std.mem.eql;

    const callBinaryZlib = NodeDispatchExtraCalls.callBinaryZlib;

    const callChildTimersPerf = NodeDispatchExtraCalls.callChildTimersPerf;

    const callStreamNetDns = NodeDispatchExtraCalls.callStreamNetDns;

    const callWebTtyConsolePuny = NodeDispatchExtraWeb.callWebTtyConsolePuny;

    const callNetDns = NodeDispatchExtraWeb.callNetDns;

    const call = NodeDispatchExtraWeb.call;

    fn readExtended(self: *Collection) ?V {
        return switch (self.kind) {
            .array_buffer => if (comptime feat.binary) blk: {
                const copy = Collection.create(.array_buffer, 0, self.id);
                copy.data = .{ .array_buffer = self.data.array_buffer.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .typed_array => if (comptime feat.binary) blk: {
                const copy = Collection.create(.typed_array, 0, self.id);
                copy.data = .{ .typed_array = self.data.typed_array.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .data_view => if (comptime feat.binary) blk: {
                const copy = Collection.create(.data_view, 0, self.id);
                copy.data = .{ .data_view = self.data.data_view.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .blob => if (comptime feat.binary) blk: {
                const copy = Collection.create(.blob, 0, self.id);
                copy.data = .{ .blob = self.data.blob.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .form_data => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.form_data, 0, self.id);
                copy.data = .{ .form_data = self.data.form_data.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .crypto_key => if (comptime feat.crypto_asym) blk: {
                const copy = Collection.create(.crypto_key, 0, self.id);
                copy.data = .{ .crypto_key = self.data.crypto_key.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .x509_cert => if (comptime feat.crypto_asym) blk: {
                const copy = Collection.create(.x509_cert, 0, self.id);
                copy.data = .{ .x509_cert = self.data.x509_cert.?.clone() };

                break :blk V.makeCol(copy);
            } else unreachable,
            .mime_type => if (comptime feat.util_web) blk: {
                const copy = Collection.create(.mime_type, 0, self.id);

                copy.data = .{ .mime_type = self.data.mime_type.?.clone() };

                break :blk V.makeCol(copy);
            } else unreachable,
            .mime_params => if (comptime feat.util_web) blk: {
                const copy = Collection.create(.mime_params, 0, self.id);

                copy.data = .{ .mime_params = self.data.mime_params.?.clone() };

                break :blk V.makeCol(copy);
            } else unreachable,
            .net_blocklist => if (comptime feat.net) blk: {
                const copy = Collection.create(.net_blocklist, 0, self.id);

                copy.data = .{ .net_blocklist = self.data.net_blocklist.?.clone() };

                break :blk V.makeCol(copy);
            } else unreachable,
            .net_sockaddr => if (comptime feat.net) blk: {
                const copy = Collection.create(.net_sockaddr, 0, self.id);

                copy.data = .{ .net_sockaddr = self.data.net_sockaddr.?.clone() };

                break :blk V.makeCol(copy);
            } else unreachable,
            .weak_map, .weak_set => fail("WeakMap and WeakSet require ARC"),
            .fs_dir => fail("fs.Dir requires ARC"),
            .fs_handle => fail("FileHandle requires ARC"),
            .string_decoder => fail("StringDecoder requires ARC"),
            .child_process, .child_stream => fail("child_process.spawn requires ARC"),
            .node_stream => fail("node:stream requires ARC"),
            .net_server, .net_socket => fail("node:net requires ARC"),
            .dgram_socket => fail("node:dgram requires ARC"),
            .readline => fail("node:readline requires ARC"),
            .web_stream => fail("Web Streams require ARC"),
            .crypto_cipher => fail("node:crypto Cipher requires ARC"),
            .crypto_sign => fail("crypto Sign/Verify requires ARC"),
            .crypto_ecdh => fail("crypto ECDH requires ARC"),
            .crypto_dh => fail("crypto DiffieHellman requires ARC"),
            .console_obj => fail("node:console requires ARC"),
            .diag_channel => fail("node:diagnostics_channel requires ARC"),
            .async_local => fail("node:async_hooks requires ARC"),
            .web_socket => fail("WebSocket requires ARC"),
            .message_channel, .message_port => fail("MessageChannel requires ARC"),
            .broadcast_channel => fail("BroadcastChannel requires ARC"),
            .tls_socket => fail("node:tls requires ARC"),
            .test_ctx, .test_mock => fail("node:test requires ARC"),
            else => null,
        };
    }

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

    fn getExtendedProperty(self: *Collection, name: []const u8) ?V {
        return switch (self.kind) {
            .array_buffer => if (comptime feat.binary) BinaryViews.abGetProperty(self.data.array_buffer.?, name) else unreachable,
            .typed_array => if (comptime feat.binary) BinaryViews.taGetProperty(self.data.typed_array.?, name) else unreachable,
            .data_view => if (comptime feat.binary) BinaryViews.dvGetProperty(self.data.data_view.?, name) else unreachable,
            .blob => if (comptime feat.binary) BlobBuiltin.getProperty(self.data.blob.?, name) else unreachable,
            .string_decoder => if (comptime feat.binary) StringDecoderBuiltin.getProperty(self.data.string_decoder.?, name) else unreachable,
            .child_process => if (comptime feat.child_proc) NodeChildProcess.procGetProperty(self.data.child_process.?, name) else unreachable,
            .child_stream => if (comptime feat.child_proc) NodeChildProcess.streamGetProperty(self.data.child_stream.?, name) else unreachable,
            .node_stream => if (comptime feat.streams) NodeStream.getProperty(self.data.node_stream.?, name) else unreachable,
            .net_server => if (comptime feat.net) NodeNet.serverGetProperty(self.data.net_server.?, name) else unreachable,
            .net_socket => if (comptime feat.net) NodeNet.socketGetProperty(self.data.net_socket.?, name) else unreachable,
            .dgram_socket => if (comptime feat.net) NodeDgram.getProperty(self.data.dgram_socket.?, name) else unreachable,
            .readline => if (comptime feat.streams) NodeReadline.getProperty(self.data.readline.?, name) else unreachable,
            .web_stream => if (comptime feat.streams) WebStreams.getProperty(self.data.web_stream.?, name) else unreachable,
            .form_data => if (comptime feat.http_web) FormDataBuiltin.getProperty(self.data.form_data.?, name) else unreachable,
            .crypto_cipher => if (comptime feat.crypto) NodeCryptoCipher.getProperty(self.data.crypto_cipher.?, name) else unreachable,
            .console_obj => if (comptime feat.util_web and feat.streams) NodeConsole.getProperty(self.data.console_obj.?, name) else unreachable,
            .crypto_key => if (comptime feat.crypto_asym) NodeCryptoAsym.keyGetProperty(self.data.crypto_key.?, name) else unreachable,
            .crypto_sign => if (comptime feat.crypto_asym) NodeCryptoSign.getProperty(self.data.crypto_sign.?, name) else unreachable,
            .crypto_ecdh => if (comptime feat.crypto_asym) CryptoEcdhObj.getProperty(name) else unreachable,
            .crypto_dh => if (comptime feat.crypto_asym) CryptoDhObj.getProperty(name) else unreachable,
            .x509_cert => if (comptime feat.crypto_asym) self.data.x509_cert.?.getProperty(name) else unreachable,
            .diag_channel => if (comptime feat.als_diag) NodeDiagChannel.getProperty(self.data.diag_channel.?, name) else unreachable,
            .async_local => if (comptime feat.als_diag) NodeAsyncHooks.getProperty(self.data.async_local.?, name) else unreachable,
            .web_socket => if (comptime feat.ws) WebSocketBuiltin.getProperty(self.data.web_socket.?, name) else unreachable,
            .message_channel => if (comptime feat.mc) MessageChannelBuiltin.channelGetProperty(self.data.message_channel.?, name) else unreachable,
            .message_port => if (comptime feat.mc) MessageChannelBuiltin.portGetProperty(self.data.message_port.?, name) else unreachable,
            .tls_socket => if (comptime feat.tls) NodeTls.socketGetProperty(self.data.tls_socket.?, name) else unreachable,
            .test_ctx => if (comptime feat.test_rt) NodeTest.ctxGetProperty(self.data.test_ctx.?, name) else unreachable,
            .fs_dir => if (comptime feat.fs_os) self.data.fs_dir.?.getProperty(name) else unreachable,
            .fs_handle => if (comptime feat.fs_os) self.data.fs_handle.?.getProperty(name) else unreachable,
            .mime_type => if (comptime feat.util_web) self.data.mime_type.?.getProperty(name) else unreachable,
            .mime_params => if (comptime feat.util_web) self.data.mime_params.?.getProperty(name) else unreachable,
            .net_blocklist => if (comptime feat.net) self.data.net_blocklist.?.getProperty(name) else unreachable,
            .net_sockaddr => if (comptime feat.net) self.data.net_sockaddr.?.getProperty(name) else unreachable,
            .broadcast_channel => if (comptime feat.mc) BroadcastChannelBuiltin.getProperty(self.data.broadcast_channel.?, name) else unreachable,
            .test_mock => if (comptime feat.test_rt) NodeTestMock.getProperty(self.data.test_mock.?, name) else unreachable,
            else => null,
        };
    }

    fn reachesExtended(self: *Collection, target: *Collection) bool {
        return switch (self.kind) {
            .child_process => if (comptime feat.child_proc) (if (self.data.child_process) |cp| cp.reaches(target) else false) else false,
            .child_stream => if (comptime feat.child_proc) (if (self.data.child_stream) |cs| cs.reaches(target) else false) else false,
            .node_stream => if (comptime feat.streams) (if (self.data.node_stream) |ns| ns.reaches(target) else false) else false,
            .net_server => if (comptime feat.net) (if (self.data.net_server) |ns| ns.reaches(target) else false) else false,
            .net_socket => if (comptime feat.net) (if (self.data.net_socket) |ns| ns.reaches(target) else false) else false,
            .dgram_socket => if (comptime feat.net) (if (self.data.dgram_socket) |ds| ds.reaches(target) else false) else false,
            .readline => if (comptime feat.streams) (if (self.data.readline) |rl| rl.reaches(target) else false) else false,
            .web_stream => if (comptime feat.streams) (if (self.data.web_stream) |ws| ws.reaches(target) else false) else false,
            .form_data => if (comptime feat.http_web) (if (self.data.form_data) |fd| fd.reaches(target) else false) else false,
            .console_obj => if (comptime feat.util_web and feat.streams) (if (self.data.console_obj) |c| c.reaches(target) else false) else false,
            .diag_channel => if (comptime feat.als_diag) (if (self.data.diag_channel) |ch| ch.reaches(target) else false) else false,
            .web_socket => if (comptime feat.ws) (if (self.data.web_socket) |ws| ws.reaches(target) else false) else false,
            .message_channel => if (comptime feat.mc) (if (self.data.message_channel) |mc| mc.reaches(target) else false) else false,
            .message_port => if (comptime feat.mc) (if (self.data.message_port) |mp| mp.reaches(target) else false) else false,
            .tls_socket => if (comptime feat.tls) (if (self.data.tls_socket) |ts| ts.reaches(target) else false) else false,
            .mime_type => if (comptime feat.util_web) (if (self.data.mime_type) |m| m.reaches(target) else false) else false,
            .broadcast_channel => if (comptime feat.mc) (if (self.data.broadcast_channel) |bc| bc.reaches(target) else false) else false,
            .test_mock => if (comptime feat.test_rt) (if (self.data.test_mock) |tm| tm.reaches(target) else false) else false,
            else => false,
        };
    }

    const extra_methods = .{
        .{ .array_buffer, feat.binary, BinaryViews, "abMethod", "|resize|slice|transfer|transferToFixedLength|" },
        .{ .typed_array, feat.binary, BinaryViews, "taMethod", "|at|copyWithin|entries|every|fill|filter|find|findIndex|forEach|includes|indexOf|join|keys|lastIndexOf|map|reduce|reverse|set|slice|some|sort|subarray|toReversed|toSorted|toString|values|" },
        .{ .data_view, feat.binary, BinaryViews, "dvMethod", "@dv" },
        .{ .blob, feat.binary, BlobBuiltin, "method", "|arrayBuffer|bytes|slice|stream|text|" },
        .{ .string_decoder, feat.binary, StringDecoderBuiltin, "method", "|end|write|" },
        .{ .child_process, feat.child_proc, NodeChildProcess, "procMethod", "|kill|off|on|once|ref|removeListener|unref|" },
        .{ .child_stream, feat.child_proc, NodeChildProcess, "streamMethod", "|end|on|write|" },
        .{ .node_stream, feat.streams, NodeStream, "method", "|addListener|cork|destroy|emit|end|eventNames|isPaused|listenerCount|listeners|off|on|once|pause|pipe|prependListener|prependOnceListener|push|rawListeners|read|removeAllListeners|removeListener|resume|setEncoding|uncork|unpipe|write|" },
        .{ .net_server, feat.net, NodeNet, "serverMethod", "|address|close|listen|off|on|once|removeListener|" },
        .{ .net_socket, feat.net, NodeNet, "socketMethod", "|connect|destroy|end|off|on|once|removeListener|setEncoding|write|" },
        .{ .dgram_socket, feat.net, NodeDgram, "method", "|addMembership|address|bind|close|dropMembership|getRecvBufferSize|getSendBufferSize|off|on|once|removeListener|send|setBroadcast|setMulticastInterface|setMulticastLoopback|setMulticastTTL|setRecvBufferSize|setSendBufferSize|setTTL|" },
        .{ .readline, feat.streams, NodeReadline, "method", "|addListener|close|off|on|once|pause|question|removeAllListeners|removeListener|resume|write|" },
        .{ .web_stream, feat.streams, WebStreams, "method", "|abort|cancel|close|enqueue|error|getReader|getWriter|pipeThrough|pipeTo|read|releaseLock|respond|respondWithNewView|tee|terminate|write|" },
        .{ .form_data, feat.http_web, FormDataBuiltin, "method", "|append|delete|entries|forEach|get|getAll|has|keys|set|values|" },
        .{ .crypto_cipher, feat.crypto, NodeCryptoCipher, "method", "|final|getAuthTag|setAAD|setAuthTag|setAutoPadding|update|" },
        .{ .console_obj, feat.util_web and feat.streams, NodeConsole, "method", "|assert|count|countReset|debug|dir|error|group|groupCollapsed|groupEnd|info|log|table|time|timeEnd|timeLog|warn|" },
        .{ .crypto_key, feat.crypto_asym, NodeCryptoAsym, "keyMethod", "|equals|export|" },
        .{ .crypto_sign, feat.crypto_asym, NodeCryptoSign, "method", "|sign|update|verify|" },
        .{ .crypto_ecdh, feat.crypto_asym, CryptoEcdhObj, "method", "|computeSecret|generateKeys|getPrivateKey|getPublicKey|setPrivateKey|" },
        .{ .crypto_dh, feat.crypto_asym, CryptoDhObj, "method", "|computeSecret|generateKeys|getGenerator|getPrime|getPrivateKey|getPublicKey|setPrivateKey|setPublicKey|" },
        .{ .x509_cert, feat.crypto_asym, X509CertObj, "method", "|checkIssued|toJSON|toString|verify|" },
        .{ .diag_channel, feat.als_diag, NodeDiagChannel, "method", "|publish|subscribe|unsubscribe|" },
        .{ .async_local, feat.als_diag, NodeAsyncHooks, "method", "|disable|enterWith|exit|getStore|run|" },
        .{ .web_socket, feat.ws, WebSocketBuiltin, "method", "|addEventListener|close|removeEventListener|send|" },
        .{ .message_port, feat.mc, MessageChannelBuiltin, "portMethod", "|addEventListener|addListener|close|dispatchEvent|listenerCount|off|on|once|postMessage|ref|removeAllListeners|removeEventListener|removeListener|start|unref|" },
        .{ .tls_socket, feat.tls, NodeTls, "socketMethod", "|addListener|destroy|end|getProtocol|off|on|once|removeAllListeners|removeListener|setEncoding|write|" },
        .{ .test_ctx, feat.test_rt, NodeTest, "ctxMethod", "|diagnostic|plan|skip|test|todo|" },
        .{ .fs_dir, feat.fs_os, FsDirObj, "method", "|close|closeSync|read|readSync|" },
        .{ .fs_handle, feat.fs_os, FsFileHandleObj, "method", "|appendFile|chmod|chown|close|createReadStream|createWriteStream|datasync|read|readableWebStream|readFile|readLines|readv|stat|sync|truncate|utimes|write|writeFile|writev|" },
        .{ .mime_type, feat.util_web, MimeTypeObj, "method", "|toJSON|toString|" },
        .{ .mime_params, feat.util_web, MimeParamsObj, "method", "|delete|entries|get|has|keys|set|toString|values|" },
        .{ .net_blocklist, feat.net, NetBlockListObj, "method", "|addAddress|addRange|addSubnet|check|" },
        .{ .broadcast_channel, feat.mc, BroadcastChannelBuiltin, "method", "|addEventListener|close|dispatchEvent|postMessage|ref|removeEventListener|unref|" },
        .{ .test_mock, feat.test_rt, NodeTestMock, "method", "|callCount|mockImplementation|mockImplementationOnce|resetCalls|restore|" },
    };

    fn matchMethod(comptime spec: []const u8, comptime name: []const u8) bool {
        if (comptime eq(u8, spec, "@dv")) {
            return comptime name.len >= 7 and (std.mem.startsWith(u8, name, "get") or std.mem.startsWith(u8, name, "set")) and
                Builtins.inList("|Int8|Uint8|Int16|Uint16|Int32|Uint32|Float16|Float32|Float64|BigInt64|BigUint64|", name[3..]);
        }

        return comptime Builtins.inList(spec, name);
    }

    fn hasExtendedMethod(comptime name: []const u8) bool {
        inline for (extra_methods) |sp| if (comptime sp[1] and matchMethod(sp[4], name)) return true;

        return false;
    }

    fn extendedMethod(comptime name: []const u8, base: V, args: []const V) V {
        const k = base.asCol().kind;

        inline for (extra_methods) |sp| {
            if (comptime sp[1] and matchMethod(sp[4], name)) {
                if (k == sp[0]) return @field(sp[2], sp[3])(name, base, args);
            }
        }

        Builtins.failMethod();
    }
};
