// Extended built-in call and collection dispatch for binary views, Blob, StringDecoder, zlib, child_process, timers/promises and perf_hooks.
const NodeDispatchExtra = struct {
    const eq = std.mem.eql;

    fn callBinaryZlib(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "arraybuffer_new")) return BinaryViews.arrayBufferNew(args);
        if (comptime eq(u8, name, "arraybuffer_isView")) return BinaryViews.isView(args);
        if (comptime eq(u8, name, "dataview_new")) return BinaryViews.dataViewNew(args);
        inline for (.{
            .{ "int8", TypedArrayObj.ElemKind.int8 },
            .{ "uint8_clamped", TypedArrayObj.ElemKind.uint8_clamped },
            .{ "int16", TypedArrayObj.ElemKind.int16 },
            .{ "uint16", TypedArrayObj.ElemKind.uint16 },
            .{ "int32", TypedArrayObj.ElemKind.int32 },
            .{ "uint32", TypedArrayObj.ElemKind.uint32 },
            .{ "float32", TypedArrayObj.ElemKind.float32 },
            .{ "float64", TypedArrayObj.ElemKind.float64 },
        }) |spec| {
            if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_new")) return BinaryViews.typedNew(spec[1], args);
            if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_from")) return BinaryViews.typedFrom(spec[1], args);
            if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_of")) return BinaryViews.typedOf(spec[1], args);
        }
        if (comptime eq(u8, name, "blob_new")) return BlobBuiltin.create(args, false);
        if (comptime eq(u8, name, "file_new")) return BlobBuiltin.create(args, true);
        if (comptime eq(u8, name, "string_decoder_new")) return StringDecoderBuiltin.create(args);
        if (comptime eq(u8, name, "buffer_kMaxLength")) {
            Builtins.release(args);
            return num(@floatFromInt(BufferBuiltin.max_bytes));
        }
        if (comptime eq(u8, name, "zlib_gzipSync")) return NodeZlib.compressSync(args, .gzip);
        if (comptime eq(u8, name, "zlib_gunzipSync")) return NodeZlib.decompressSync(args, .gzip);
        if (comptime eq(u8, name, "zlib_deflateSync")) return NodeZlib.compressSync(args, .zlib);
        if (comptime eq(u8, name, "zlib_inflateSync")) return NodeZlib.decompressSync(args, .zlib);
        if (comptime eq(u8, name, "zlib_deflateRawSync")) return NodeZlib.compressSync(args, .raw);
        if (comptime eq(u8, name, "zlib_inflateRawSync")) return NodeZlib.decompressSync(args, .raw);
        if (comptime eq(u8, name, "zlib_unzipSync")) return NodeZlib.decompressSync(args, null);
        if (comptime eq(u8, name, "zlib_crc32")) return NodeZlib.crc32(args);
        return null;
    }

    fn callChildTimersPerf(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "cp_execFileSync")) return NodeChildProcess.execFileSync(args);
        if (comptime eq(u8, name, "cp_spawnSync")) return NodeChildProcess.spawnSync(args);
        if (comptime eq(u8, name, "cp_execSync")) return NodeChildProcess.execSync(args);
        if (comptime eq(u8, name, "cp_spawn")) return NodeChildProcess.spawn(args);
        if (comptime eq(u8, name, "tp_setTimeout")) return TimersPromises.setTimeoutPromise(args);
        if (comptime eq(u8, name, "tp_setImmediate")) return TimersPromises.setImmediatePromise(args);
        if (comptime eq(u8, name, "perf_timeOrigin")) {
            Builtins.release(args);
            return PerfHooks.timeOrigin();
        }
        return null;
    }

    fn callStreamNetDns(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "stream_readable_new")) return NodeStream.create(.readable, args);
        if (comptime eq(u8, name, "stream_writable_new")) return NodeStream.create(.writable, args);
        if (comptime eq(u8, name, "stream_duplex_new")) return NodeStream.create(.duplex, args);
        if (comptime eq(u8, name, "stream_transform_new")) return NodeStream.create(.transform, args);
        if (comptime eq(u8, name, "stream_passthrough_new")) return NodeStream.create(.passthrough, args);
        if (comptime eq(u8, name, "stream_readable_from")) return NodeStream.readableFrom(args);
        if (comptime eq(u8, name, "stream_pipeline")) return StreamPipeline.pipeline(args, false);
        if (comptime eq(u8, name, "stream_pipeline_promise")) return StreamPipeline.pipeline(args, true);
        if (comptime eq(u8, name, "stream_finished")) return StreamPipeline.finished(args, false);
        if (comptime eq(u8, name, "stream_finished_promise")) return StreamPipeline.finished(args, true);
        if (comptime eq(u8, name, "net_isIP")) return NodeNet.isIP(args);
        if (comptime eq(u8, name, "net_isIPv4")) return NodeNet.isIPv4(args);
        if (comptime eq(u8, name, "net_isIPv6")) return NodeNet.isIPv6(args);
        if (comptime eq(u8, name, "net_createServer") or eq(u8, name, "net_server_new")) return NodeNet.createServer(args);
        if (comptime eq(u8, name, "net_connect")) return NodeNet.connect(args);
        if (comptime eq(u8, name, "net_socket_new")) return NodeNet.socketNew(args);
        if (comptime eq(u8, name, "dgram_createSocket")) return NodeDgram.createSocket(args);
        if (comptime eq(u8, name, "dns_lookup")) return NodeDns.lookup(args, false);
        if (comptime eq(u8, name, "dns_lookup_promise")) return NodeDns.lookup(args, true);
        if (comptime eq(u8, name, "dns_resolve")) return NodeDns.resolveFamily(args, null, false);
        if (comptime eq(u8, name, "dns_resolve_promise")) return NodeDns.resolveFamily(args, null, true);
        if (comptime eq(u8, name, "dns_resolve4")) return NodeDns.resolveFamily(args, .ip4, false);
        if (comptime eq(u8, name, "dns_resolve4_promise")) return NodeDns.resolveFamily(args, .ip4, true);
        if (comptime eq(u8, name, "dns_resolve6")) return NodeDns.resolveFamily(args, .ip6, false);
        if (comptime eq(u8, name, "dns_resolve6_promise")) return NodeDns.resolveFamily(args, .ip6, true);
        if (comptime eq(u8, name, "fs_createReadStream")) return NodeStreamIo.fsCreateReadStream(args);
        if (comptime eq(u8, name, "fs_createWriteStream")) return NodeStreamIo.fsCreateWriteStream(args);
        if (comptime eq(u8, name, "zlib_createGzip")) return NodeStreamIo.zlibCreateStream(args, .gzip);
        if (comptime eq(u8, name, "zlib_createGunzip")) return NodeStreamIo.zlibCreateStream(args, .gunzip);
        if (comptime eq(u8, name, "zlib_createDeflate")) return NodeStreamIo.zlibCreateStream(args, .deflate);
        if (comptime eq(u8, name, "zlib_createInflate")) return NodeStreamIo.zlibCreateStream(args, .inflate);
        if (comptime eq(u8, name, "zlib_createDeflateRaw")) return NodeStreamIo.zlibCreateStream(args, .deflate_raw);
        if (comptime eq(u8, name, "zlib_createInflateRaw")) return NodeStreamIo.zlibCreateStream(args, .inflate_raw);
        if (comptime eq(u8, name, "zlib_createUnzip")) return NodeStreamIo.zlibCreateStream(args, .unzip);
        if (comptime eq(u8, name, "rl_createInterface")) return NodeReadline.createInterface(args, false);
        if (comptime eq(u8, name, "rl_createInterface_promises")) return NodeReadline.createInterface(args, true);
        if (comptime eq(u8, name, "web_rstream_new")) return WebStreams.readableNew(args);
        if (comptime eq(u8, name, "web_wstream_new")) return WebStreams.writableNew(args);
        if (comptime eq(u8, name, "web_tstream_new")) return WebStreams.transformNew(args);
        if (comptime eq(u8, name, "formdata_new")) return FormDataBuiltin.create(args);
        if (comptime eq(u8, name, "https_request")) return NodeHttpsMod.httpsRequest(args, false);
        if (comptime eq(u8, name, "https_get")) return NodeHttpsMod.httpsRequest(args, true);
        if (comptime eq(u8, name, "mod_builtinModules")) return NodeHttpsMod.builtinModules(args);
        if (comptime eq(u8, name, "mod_isBuiltin")) return NodeHttpsMod.isBuiltin(args);
        return null;
    }

    fn callWebTtyConsolePuny(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "web_cstream_new")) return WebCompression.create(args, false);
        if (comptime eq(u8, name, "web_dstream_new")) return WebCompression.create(args, true);
        if (comptime eq(u8, name, "tty_isatty")) return NodeTty.isatty(args);
        if (comptime eq(u8, name, "console_obj_new")) return NodeConsole.create(args);
        if (comptime eq(u8, name, "punycode_version")) return NodePunycode.version(args);
        if (comptime eq(u8, name, "punycode_encode")) return NodePunycode.encode(args);
        if (comptime eq(u8, name, "punycode_decode")) return NodePunycode.decode(args);
        if (comptime eq(u8, name, "punycode_toASCII")) return NodePunycode.toASCII(args);
        if (comptime eq(u8, name, "punycode_toUnicode")) return NodePunycode.toUnicode(args);
        if (comptime eq(u8, name, "punycode_ucs2_decode")) return NodePunycode.ucs2Decode(args);
        if (comptime eq(u8, name, "punycode_ucs2_encode")) return NodePunycode.ucs2Encode(args);
        if (comptime eq(u8, name, "subtle_digest")) return WebCryptoSubtle.digest(args);
        if (comptime eq(u8, name, "subtle_generateKey")) return WebCryptoSubtle.generateKey(args);
        if (comptime eq(u8, name, "subtle_importKey")) return WebCryptoSubtle.importKey(args);
        if (comptime eq(u8, name, "subtle_exportKey")) return WebCryptoSubtle.exportKey(args);
        if (comptime eq(u8, name, "subtle_sign")) return WebCryptoSubtle.sign(args);
        if (comptime eq(u8, name, "subtle_verify")) return WebCryptoSubtle.verify(args);
        if (comptime eq(u8, name, "subtle_encrypt")) return WebCryptoSubtle.encrypt(args);
        if (comptime eq(u8, name, "subtle_decrypt")) return WebCryptoSubtle.decrypt(args);
        if (comptime eq(u8, name, "subtle_deriveBits")) return WebCryptoSubtle.deriveBits(args);
        if (comptime eq(u8, name, "subtle_deriveKey")) return WebCryptoSubtle.deriveKey(args);
        if (comptime eq(u8, name, "sc_text")) return NodeStreamConsumers.consume(args, .text);
        if (comptime eq(u8, name, "sc_json")) return NodeStreamConsumers.consume(args, .json);
        if (comptime eq(u8, name, "sc_buffer")) return NodeStreamConsumers.consume(args, .buffer);
        if (comptime eq(u8, name, "sc_arrayBuffer")) return NodeStreamConsumers.consume(args, .array_buffer);
        if (comptime eq(u8, name, "sc_blob")) return NodeStreamConsumers.consume(args, .blob);
        if (comptime eq(u8, name, "dc_channel")) return NodeDiagChannel.channel(args);
        if (comptime eq(u8, name, "dc_hasSubscribers")) return NodeDiagChannel.hasSubscribers(args);
        if (comptime eq(u8, name, "dc_subscribe")) return NodeDiagChannel.subscribe(args);
        if (comptime eq(u8, name, "dc_unsubscribe")) return NodeDiagChannel.unsubscribe(args);
        if (comptime eq(u8, name, "als_new")) return NodeAsyncHooks.createAls(args);
        if (comptime eq(u8, name, "ws_new")) return WebSocketBuiltin.create(args);
        if (comptime eq(u8, name, "fs_constants")) return NodeConstants.fsConstants(args);
        if (comptime eq(u8, name, "os_constants")) return NodeConstants.osConstants(args);
        if (comptime eq(u8, name, "zlib_constants")) return NodeConstants.zlibConstants(args);
        if (comptime eq(u8, name, "crypto_constants")) return NodeConstants.cryptoConstants(args);
        if (comptime eq(u8, name, "constants_all")) return NodeConstants.allConstants(args);
        if (comptime eq(u8, name, "crypto_diffieHellman")) return NodeCryptoEc.diffieHellman(args);
        if (comptime eq(u8, name, "dom_exception_new")) return DomExceptionBuiltin.create(args);
        if (comptime eq(u8, name, "mc_new")) return MessageChannelBuiltin.createChannel(args);
        if (comptime eq(u8, name, "wt_isMainThread")) return MessageChannelBuiltin.wtIsMainThread(args);
        if (comptime eq(u8, name, "wt_threadId")) return MessageChannelBuiltin.wtThreadId(args);
        if (comptime eq(u8, name, "tls_connect")) return NodeTls.connect(args);
        if (comptime eq(u8, name, "tls_rootCertificates")) return NodeTls.rootCertificates(args);
        if (comptime eq(u8, name, "tls_defaultMinVersion")) return NodeTls.defaultMinVersion(args);
        if (comptime eq(u8, name, "tls_defaultMaxVersion")) return NodeTls.defaultMaxVersion(args);
        if (comptime eq(u8, name, "test_run")) return NodeTest.testFn(args);
        if (comptime eq(u8, name, "test_run_skip")) return NodeTest.registerTest(args, .test_case, .skip);
        if (comptime eq(u8, name, "test_run_todo")) return NodeTest.registerTest(args, .test_case, .todo);
        if (comptime eq(u8, name, "test_describe")) return NodeTest.describeFn(args);
        if (comptime eq(u8, name, "test_describe_skip")) return NodeTest.registerTest(args, .suite, .skip);
        if (comptime eq(u8, name, "test_describe_todo")) return NodeTest.registerTest(args, .suite, .todo);
        if (comptime eq(u8, name, "test_before")) return NodeTest.beforeFn(args);
        if (comptime eq(u8, name, "test_after")) return NodeTest.afterFn(args);
        if (comptime eq(u8, name, "test_beforeEach")) return NodeTest.beforeEachFn(args);
        if (comptime eq(u8, name, "test_afterEach")) return NodeTest.afterEachFn(args);
        return null;
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (callBinaryZlib(name, args)) |res| return res;
        if (callChildTimersPerf(name, args)) |res| return res;
        if (callStreamNetDns(name, args)) |res| return res;
        return callWebTtyConsolePuny(name, args);
    }

    fn readExtended(self: *Collection) ?V {
        return switch (self.kind) {
            .array_buffer => blk: {
                const copy = Collection.create(.array_buffer, 0, self.id);
                copy.array_buffer = self.array_buffer.?.clone();
                break :blk .{ .collection = copy };
            },
            .typed_array => blk: {
                const copy = Collection.create(.typed_array, 0, self.id);
                copy.typed_array = self.typed_array.?.clone();
                break :blk .{ .collection = copy };
            },
            .data_view => blk: {
                const copy = Collection.create(.data_view, 0, self.id);
                copy.data_view = self.data_view.?.clone();
                break :blk .{ .collection = copy };
            },
            .blob => blk: {
                const copy = Collection.create(.blob, 0, self.id);
                copy.blob = self.blob.?.clone();
                break :blk .{ .collection = copy };
            },
            .form_data => blk: {
                const copy = Collection.create(.form_data, 0, self.id);
                copy.form_data = self.form_data.?.clone();
                break :blk .{ .collection = copy };
            },
            .crypto_key => blk: {
                const copy = Collection.create(.crypto_key, 0, self.id);
                copy.crypto_key = self.crypto_key.?.clone();
                break :blk .{ .collection = copy };
            },
            .string_decoder => fail("StringDecoder requires ARC"),
            .child_process, .child_stream => fail("child_process.spawn requires ARC"),
            .node_stream => fail("node:stream requires ARC"),
            .net_server, .net_socket => fail("node:net requires ARC"),
            .dgram_socket => fail("node:dgram requires ARC"),
            .readline => fail("node:readline requires ARC"),
            .web_stream => fail("Web Streams require ARC"),
            .crypto_cipher => fail("node:crypto Cipher requires ARC"),
            .console_obj => fail("node:console requires ARC"),
            .diag_channel => fail("node:diagnostics_channel requires ARC"),
            .async_local => fail("node:async_hooks requires ARC"),
            .web_socket => fail("WebSocket requires ARC"),
            .message_channel, .message_port => fail("MessageChannel requires ARC"),
            .tls_socket => fail("node:tls requires ARC"),
            .test_ctx => fail("node:test requires ARC"),
            else => null,
        };
    }

    fn dropExtended(self: *Collection) void {
        switch (self.kind) {
            .array_buffer => if (self.array_buffer) |ab| ab.deinit(),
            .typed_array => if (self.typed_array) |ta| ta.deinit(),
            .data_view => if (self.data_view) |dv| dv.deinit(),
            .blob => if (self.blob) |b| b.deinit(),
            .string_decoder => if (self.string_decoder) |sd| sd.deinit(),
            .child_process => if (self.child_process) |cp| cp.deinit(),
            .child_stream => if (self.child_stream) |cs| cs.deinit(),
            .node_stream => if (self.node_stream) |ns| ns.deinit(),
            .net_server => if (self.net_server) |ns| ns.deinit(),
            .net_socket => if (self.net_socket) |ns| ns.deinit(),
            .dgram_socket => if (self.dgram_socket) |ds| ds.deinit(),
            .readline => if (self.readline) |rl| rl.deinit(),
            .web_stream => if (self.web_stream) |ws| ws.deinit(),
            .form_data => if (self.form_data) |fd| fd.deinit(),
            .crypto_cipher => if (self.crypto_cipher) |c| c.deinit(),
            .console_obj => if (self.console_obj) |c| c.deinit(),
            .crypto_key => if (self.crypto_key) |k| k.deinit(),
            .diag_channel => if (self.diag_channel) |ch| ch.deinit(),
            .async_local => if (self.async_local) |a| a.deinit(),
            .web_socket => if (self.web_socket) |ws| ws.deinit(),
            .message_channel => if (self.message_channel) |mc| mc.deinit(),
            .message_port => if (self.message_port) |mp| mp.deinit(),
            .tls_socket => if (self.tls_socket) |ts| ts.deinit(),
            .test_ctx => if (self.test_ctx) |tc| tc.deinit(),
            else => unreachable,
        }
    }

    fn getExtendedProperty(self: *Collection, name: []const u8) ?V {
        return switch (self.kind) {
            .array_buffer => BinaryViews.abGetProperty(self.array_buffer.?, name),
            .typed_array => BinaryViews.taGetProperty(self.typed_array.?, name),
            .data_view => BinaryViews.dvGetProperty(self.data_view.?, name),
            .blob => BlobBuiltin.getProperty(self.blob.?, name),
            .string_decoder => StringDecoderBuiltin.getProperty(self.string_decoder.?, name),
            .child_process => NodeChildProcess.procGetProperty(self.child_process.?, name),
            .child_stream => NodeChildProcess.streamGetProperty(self.child_stream.?, name),
            .node_stream => NodeStream.getProperty(self.node_stream.?, name),
            .net_server => NodeNet.serverGetProperty(self.net_server.?, name),
            .net_socket => NodeNet.socketGetProperty(self.net_socket.?, name),
            .dgram_socket => NodeDgram.getProperty(self.dgram_socket.?, name),
            .readline => NodeReadline.getProperty(self.readline.?, name),
            .web_stream => WebStreams.getProperty(self.web_stream.?, name),
            .form_data => FormDataBuiltin.getProperty(self.form_data.?, name),
            .crypto_cipher => NodeCryptoCipher.getProperty(self.crypto_cipher.?, name),
            .console_obj => NodeConsole.getProperty(self.console_obj.?, name),
            .crypto_key => NodeCryptoAsym.keyGetProperty(self.crypto_key.?, name),
            .diag_channel => NodeDiagChannel.getProperty(self.diag_channel.?, name),
            .async_local => NodeAsyncHooks.getProperty(self.async_local.?, name),
            .web_socket => WebSocketBuiltin.getProperty(self.web_socket.?, name),
            .message_channel => MessageChannelBuiltin.channelGetProperty(self.message_channel.?, name),
            .message_port => MessageChannelBuiltin.portGetProperty(self.message_port.?, name),
            .tls_socket => NodeTls.socketGetProperty(self.tls_socket.?, name),
            .test_ctx => NodeTest.ctxGetProperty(self.test_ctx.?, name),
            else => null,
        };
    }

    fn reachesExtended(self: *Collection, target: *Collection) bool {
        return switch (self.kind) {
            .child_process => if (self.child_process) |cp| cp.reaches(target) else false,
            .child_stream => if (self.child_stream) |cs| cs.reaches(target) else false,
            .node_stream => if (self.node_stream) |ns| ns.reaches(target) else false,
            .net_server => if (self.net_server) |ns| ns.reaches(target) else false,
            .net_socket => if (self.net_socket) |ns| ns.reaches(target) else false,
            .dgram_socket => if (self.dgram_socket) |ds| ds.reaches(target) else false,
            .readline => if (self.readline) |rl| rl.reaches(target) else false,
            .web_stream => if (self.web_stream) |ws| ws.reaches(target) else false,
            .form_data => if (self.form_data) |fd| fd.reaches(target) else false,
            .console_obj => if (self.console_obj) |c| c.reaches(target) else false,
            .diag_channel => if (self.diag_channel) |ch| ch.reaches(target) else false,
            .web_socket => if (self.web_socket) |ws| ws.reaches(target) else false,
            .message_channel => if (self.message_channel) |mc| mc.reaches(target) else false,
            .message_port => if (self.message_port) |mp| mp.reaches(target) else false,
            .tls_socket => if (self.tls_socket) |ts| ts.reaches(target) else false,
            else => false,
        };
    }

    fn extendedMethod(comptime name: []const u8, base: V, args: []const V) V {
        return switch (base.collection.kind) {
            .array_buffer => BinaryViews.abMethod(name, base, args),
            .typed_array => BinaryViews.taMethod(name, base, args),
            .data_view => BinaryViews.dvMethod(name, base, args),
            .blob => BlobBuiltin.method(name, base, args),
            .string_decoder => StringDecoderBuiltin.method(name, base, args),
            .child_process => NodeChildProcess.procMethod(name, base, args),
            .child_stream => NodeChildProcess.streamMethod(name, base, args),
            .node_stream => NodeStream.method(name, base, args),
            .net_server => NodeNet.serverMethod(name, base, args),
            .net_socket => NodeNet.socketMethod(name, base, args),
            .dgram_socket => NodeDgram.method(name, base, args),
            .readline => NodeReadline.method(name, base, args),
            .web_stream => WebStreams.method(name, base, args),
            .form_data => FormDataBuiltin.method(name, base, args),
            .crypto_cipher => NodeCryptoCipher.method(name, base, args),
            .console_obj => NodeConsole.method(name, base, args),
            .crypto_key => NodeCryptoAsym.keyMethod(name, base, args),
            .diag_channel => NodeDiagChannel.method(name, base, args),
            .async_local => NodeAsyncHooks.method(name, base, args),
            .web_socket => WebSocketBuiltin.method(name, base, args),
            .message_port => MessageChannelBuiltin.portMethod(name, base, args),
            .tls_socket => NodeTls.socketMethod(name, base, args),
            .test_ctx => NodeTest.ctxMethod(name, base, args),
            else => unreachable,
        };
    }
};
