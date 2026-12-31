// Extended built-in call and collection dispatch for binary views, Blob, StringDecoder, zlib, child_process, timers/promises and perf_hooks.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AsyncHooksRuntime = _zls.AsyncHooksRuntime;
const AsyncResourceOps = _zls.AsyncResourceOps;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BinaryViews = _zls.BinaryViews;
const BlobBuiltin = _zls.BlobBuiltin;
const BroadcastChannelBuiltin = _zls.BroadcastChannelBuiltin;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEs2025 = _zls.BufferEs2025;
const BufferExtra = _zls.BufferExtra;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CryptoDhObj = _zls.CryptoDhObj;
const CryptoEcdhObj = _zls.CryptoEcdhObj;
const DomExceptionBuiltin = _zls.DomExceptionBuiltin;
const FormDataBuiltin = _zls.FormDataBuiltin;
const FsDirObj = _zls.FsDirObj;
const FsFileHandleObj = _zls.FsFileHandleObj;
const MessageChannelBuiltin = _zls.MessageChannelBuiltin;
const MimeParamsObj = _zls.MimeParamsObj;
const MimeTypeObj = _zls.MimeTypeObj;
const NetBlockListObj = _zls.NetBlockListObj;
const NetSocketAddrObj = _zls.NetSocketAddrObj;
const NodeAsyncHooks = _zls.NodeAsyncHooks;
const NodeChildProcess = _zls.NodeChildProcess;
const NodeConsole = _zls.NodeConsole;
const NodeConstants = _zls.NodeConstants;
const NodeCpAsync = _zls.NodeCpAsync;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeCryptoSign = _zls.NodeCryptoSign;
const NodeDgram = _zls.NodeDgram;
const NodeDiagChannel = _zls.NodeDiagChannel;
const NodeDns = _zls.NodeDns;
const NodeDnsExtra = _zls.NodeDnsExtra;
const NodeDnsRecords = _zls.NodeDnsRecords;
const NodeHttpsMod = _zls.NodeHttpsMod;
const NodeNet = _zls.NodeNet;
const NodeNetWt39 = _zls.NodeNetWt39;
const NodePunycode = _zls.NodePunycode;
const NodeReadline = _zls.NodeReadline;
const NodeReadlineExtra = _zls.NodeReadlineExtra;
const NodeStream = _zls.NodeStream;
const NodeStreamConsumers = _zls.NodeStreamConsumers;
const NodeStreamExtra = _zls.NodeStreamExtra;
const NodeStreamIo = _zls.NodeStreamIo;
const NodeTest = _zls.NodeTest;
const NodeTestMock = _zls.NodeTestMock;
const NodeTls = _zls.NodeTls;
const NodeTty = _zls.NodeTty;
const NodeTtyStreams = _zls.NodeTtyStreams;
const NodeV8 = _zls.NodeV8;
const NodeZlib = _zls.NodeZlib;
const NodeZlibExtra = _zls.NodeZlibExtra;
const ObjectUrlRegistry = _zls.ObjectUrlRegistry;
const PerfEntries = _zls.PerfEntries;
const PerfHooks = _zls.PerfHooks;
const PerfObserverOps = _zls.PerfObserverOps;
const StreamPipeline = _zls.StreamPipeline;
const StreamWebInterop = _zls.StreamWebInterop;
const StringDecoderBuiltin = _zls.StringDecoderBuiltin;
const TimersPromises = _zls.TimersPromises;
const TracingChannelOps = _zls.TracingChannelOps;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WebCompression = _zls.WebCompression;
const WebCryptoExtra = _zls.WebCryptoExtra;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const WebExtras = _zls.WebExtras;
const WebSocketBuiltin = _zls.WebSocketBuiltin;
const WebStreams = _zls.WebStreams;
const WorkerBuiltin = _zls.WorkerBuiltin;
const X509CertObj = _zls.X509CertObj;
const fail = _zls.fail;
const num = _zls.num;
// @jex-zls:end
pub const NodeDispatchExtra = struct {
    const eq = std.mem.eql;

    fn callBinaryZlib(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.binary) {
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
                .{ "float16", TypedArrayObj.ElemKind.float16 },
                .{ "float32", TypedArrayObj.ElemKind.float32 },
                .{ "float64", TypedArrayObj.ElemKind.float64 },
            }) |spec| {
                if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_new")) return BinaryViews.typedNew(spec[1], args);
                if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_from")) return BinaryViews.typedFrom(spec[1], args);
                if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_of")) return BinaryViews.typedOf(spec[1], args);
            }
            if (comptime feat.bigint) {
                inline for (.{
                    .{ "bigint64", TypedArrayObj.ElemKind.bigint64 },
                    .{ "biguint64", TypedArrayObj.ElemKind.biguint64 },
                }) |spec| {
                    if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_new")) return BigIntTypedArray.createNew(spec[1], args);
                    if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_from")) return BigIntTypedArray.fromIter(spec[1], args);
                    if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_of")) return BigIntTypedArray.ofArgs(spec[1], args);
                }
            }
            if (comptime eq(u8, name, "buffer_isAscii")) return BufferExtra.isAscii(args);
            if (comptime eq(u8, name, "buffer_isUtf8")) return BufferExtra.isUtf8(args);
            if (comptime eq(u8, name, "buffer_resolveObjectURL")) return ObjectUrlRegistry.resolveObjectURL(args);
            if (comptime eq(u8, name, "buffer_transcode")) return BufferEs2025.transcode(args);
            if (comptime eq(u8, name, "buffer_allocUnsafeSlow")) return BufferEs2025.allocUnsafeSlow(args);
            if (comptime eq(u8, name, "buffer_copyBytesFrom")) return BufferEs2025.copyBytesFrom(args);
            if (comptime eq(u8, name, "buffer_kStringMaxLength")) {
                Builtins.release(args);
                return num(@floatFromInt(BufferEs2025.k_string_max_length));
            }
            if (comptime eq(u8, name, "buffer_constants")) return BufferEs2025.constantsObj(args);
            if (comptime eq(u8, name, "blob_new")) return BlobBuiltin.create(args, false);
            if (comptime eq(u8, name, "file_new")) return BlobBuiltin.create(args, true);
            if (comptime eq(u8, name, "string_decoder_new")) return StringDecoderBuiltin.create(args);
            if (comptime eq(u8, name, "string_decoder_ctor")) return StringDecoderBuiltin.ctorObject(args);
            if (comptime eq(u8, name, "buffer_kMaxLength")) {
                Builtins.release(args);
                return num(@floatFromInt(BufferBuiltin.max_bytes));
            }
        }
        if (comptime feat.zlib) {
            if (comptime eq(u8, name, "zlib_gzipSync")) return NodeZlib.compressSync(args, .gzip);
            if (comptime eq(u8, name, "zlib_gunzipSync")) return NodeZlib.decompressSync(args, .gzip);
            if (comptime eq(u8, name, "zlib_deflateSync")) return NodeZlib.compressSync(args, .zlib);
            if (comptime eq(u8, name, "zlib_inflateSync")) return NodeZlib.decompressSync(args, .zlib);
            if (comptime eq(u8, name, "zlib_deflateRawSync")) return NodeZlib.compressSync(args, .raw);
            if (comptime eq(u8, name, "zlib_inflateRawSync")) return NodeZlib.decompressSync(args, .raw);
            if (comptime eq(u8, name, "zlib_unzipSync")) return NodeZlib.decompressSync(args, null);
            if (comptime eq(u8, name, "zlib_zstdCompressSync")) return NodeZlibExtra.zstdCompressSync(args);
            if (comptime eq(u8, name, "zlib_zstdDecompressSync")) return NodeZlibExtra.zstdDecompressSync(args);
            if (comptime eq(u8, name, "zlib_crc32")) return NodeZlib.crc32(args);
            if (NodeZlibExtra.callAsync(name, args)) |res| return res;
        }
        if (comptime feat.v8) {
            if (comptime eq(u8, name, "v8_serialize")) return NodeV8.serialize(args);
            if (comptime eq(u8, name, "v8_deserialize")) return NodeV8.deserialize(args);
            if (comptime eq(u8, name, "v8_getHeapStatistics")) return NodeV8.getHeapStatistics(args);
            if (comptime eq(u8, name, "v8_getHeapSpaceStatistics")) return NodeV8.getHeapSpaceStatistics(args);
            if (comptime eq(u8, name, "v8_cachedDataVersionTag")) return NodeV8.cachedDataVersionTag(args);
        }
        return null;
    }

    fn callChildTimersPerf(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.child_proc) {
            if (comptime eq(u8, name, "cp_execFileSync")) return NodeChildProcess.execFileSync(args);
            if (comptime eq(u8, name, "cp_spawnSync")) return NodeChildProcess.spawnSync(args);
            if (comptime eq(u8, name, "cp_execSync")) return NodeChildProcess.execSync(args);
            if (comptime eq(u8, name, "cp_spawn")) return NodeChildProcess.spawn(args);
            if (comptime eq(u8, name, "cp_exec")) return NodeCpAsync.exec(args);
            if (comptime eq(u8, name, "cp_execFile")) return NodeCpAsync.execFile(args);
        }
        if (comptime feat.async_rt and feat.events) {
            if (comptime eq(u8, name, "tp_setTimeout")) return TimersPromises.setTimeoutPromise(args);
            if (comptime eq(u8, name, "tp_setInterval")) return TimersPromises.setIntervalPromise(args);
            if (comptime eq(u8, name, "tp_setImmediate")) return TimersPromises.setImmediatePromise(args);
            if (comptime eq(u8, name, "tp_scheduler_wait")) return TimersPromises.schedulerWait(args);
            if (comptime eq(u8, name, "tp_scheduler_yield")) return TimersPromises.schedulerYield(args);
        }
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "perf_timeOrigin")) {
                Builtins.release(args);
                return PerfHooks.timeOrigin();
            }
            if (comptime eq(u8, name, "perf_mark")) return PerfEntries.mark(args);
            if (comptime eq(u8, name, "perf_measure")) return PerfEntries.measure(args);
            if (comptime eq(u8, name, "perf_getEntries")) return PerfEntries.getEntries(args);
            if (comptime eq(u8, name, "perf_getEntriesByName")) return PerfEntries.getEntriesByName(args);
            if (comptime eq(u8, name, "perf_getEntriesByType")) return PerfEntries.getEntriesByType(args);
            if (comptime eq(u8, name, "perf_clearMarks")) return PerfEntries.clearMarks(args);
            if (comptime eq(u8, name, "perf_clearMeasures")) return PerfEntries.clearMeasures(args);
            if (comptime eq(u8, name, "perf_observer_new")) return PerfObserverOps.create(args);
            if (comptime eq(u8, name, "perf_observer_supported")) return PerfObserverOps.supportedEntryTypes(args);
        }
        return null;
    }

    fn callStreamNetDns(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.streams) {
            if (comptime eq(u8, name, "stream_readable_new")) return NodeStream.create(.readable, args);
            if (comptime eq(u8, name, "stream_writable_new")) return NodeStream.create(.writable, args);
            if (comptime eq(u8, name, "stream_duplex_new")) return NodeStream.create(.duplex, args);
            if (comptime eq(u8, name, "stream_transform_new")) return NodeStream.create(.transform, args);
            if (comptime eq(u8, name, "stream_passthrough_new")) return NodeStream.create(.passthrough, args);
            if (comptime eq(u8, name, "stream_readable_from")) return NodeStream.readableFrom(args);
            if (comptime eq(u8, name, "stream_readable_toWeb")) return StreamWebInterop.readableToWeb(args);
            if (comptime eq(u8, name, "stream_readable_fromWeb")) return StreamWebInterop.readableFromWeb(args);
            if (comptime eq(u8, name, "stream_writable_toWeb")) return StreamWebInterop.writableToWeb(args);
            if (comptime eq(u8, name, "stream_writable_fromWeb")) return StreamWebInterop.writableFromWeb(args);
            if (comptime eq(u8, name, "stream_duplex_from")) return StreamWebInterop.duplexFrom(args);
            if (comptime eq(u8, name, "stream_duplex_toWeb")) return StreamWebInterop.duplexToWeb(args);
            if (comptime eq(u8, name, "stream_duplex_fromWeb")) return StreamWebInterop.duplexFromWeb(args);
            if (comptime eq(u8, name, "stream_isErrored")) return StreamWebInterop.isErrored(args);
            if (comptime eq(u8, name, "stream_isReadable")) return StreamWebInterop.isReadable(args);
            if (comptime eq(u8, name, "stream_isWritable")) return StreamWebInterop.isWritable(args);
            if (comptime eq(u8, name, "stream_isDestroyed")) return StreamWebInterop.isDestroyed(args);
            if (comptime eq(u8, name, "stream_isDisturbed")) return StreamWebInterop.isDisturbed(args);
            if (comptime eq(u8, name, "stream_pipeline")) return StreamPipeline.pipeline(args, false);
            if (comptime eq(u8, name, "stream_pipeline_promise")) return StreamPipeline.pipeline(args, true);
            if (comptime eq(u8, name, "stream_finished")) return StreamPipeline.finished(args, false);
            if (comptime eq(u8, name, "stream_finished_promise")) return StreamPipeline.finished(args, true);
            if (comptime eq(u8, name, "stream_compose")) return NodeStreamExtra.compose(args);
            if (comptime eq(u8, name, "stream_addAbortSignal")) return NodeStreamExtra.addAbortSignal(args);
            if (comptime eq(u8, name, "stream_duplexPair")) return NodeStreamExtra.duplexPair(args);
            if (comptime eq(u8, name, "stream_destroy")) return NodeStreamExtra.destroyStream(args);
            if (comptime eq(u8, name, "stream_getDefaultHwm")) return NodeStreamExtra.getDefaultHighWaterMark(args);
            if (comptime eq(u8, name, "stream_setDefaultHwm")) return NodeStreamExtra.setDefaultHighWaterMark(args);
            if (comptime feat.fs_os) {
                if (comptime eq(u8, name, "fs_createReadStream")) return NodeStreamIo.fsCreateReadStream(args);
                if (comptime eq(u8, name, "fs_createWriteStream")) return NodeStreamIo.fsCreateWriteStream(args);
            }
            if (comptime feat.zlib) {
                if (comptime eq(u8, name, "zlib_createGzip")) return NodeStreamIo.zlibCreateStream(args, .gzip);
                if (comptime eq(u8, name, "zlib_createGunzip")) return NodeStreamIo.zlibCreateStream(args, .gunzip);
                if (comptime eq(u8, name, "zlib_createDeflate")) return NodeStreamIo.zlibCreateStream(args, .deflate);
                if (comptime eq(u8, name, "zlib_createInflate")) return NodeStreamIo.zlibCreateStream(args, .inflate);
                if (comptime eq(u8, name, "zlib_createDeflateRaw")) return NodeStreamIo.zlibCreateStream(args, .deflate_raw);
                if (comptime eq(u8, name, "zlib_createInflateRaw")) return NodeStreamIo.zlibCreateStream(args, .inflate_raw);
                if (comptime eq(u8, name, "zlib_createUnzip")) return NodeStreamIo.zlibCreateStream(args, .unzip);
                if (comptime eq(u8, name, "zlib_createZstdCompress")) return NodeStreamIo.zlibCreateStream(args, .zstd_compress);
                if (comptime eq(u8, name, "zlib_createZstdDecompress")) return NodeStreamIo.zlibCreateStream(args, .zstd_decompress);
            }
            if (comptime eq(u8, name, "rl_createInterface")) return NodeReadline.createInterface(args, false);
            if (comptime eq(u8, name, "rl_createInterface_promises")) return NodeReadline.createInterface(args, true);
            if (comptime eq(u8, name, "rl_clearLine")) return NodeReadlineExtra.clearLine(args);
            if (comptime eq(u8, name, "rl_clearScreenDown")) return NodeReadlineExtra.clearScreenDown(args);
            if (comptime eq(u8, name, "rl_cursorTo")) return NodeReadlineExtra.cursorTo(args);
            if (comptime eq(u8, name, "rl_moveCursor")) return NodeReadlineExtra.moveCursor(args);
            if (comptime eq(u8, name, "rl_emitKeypressEvents")) return NodeReadlineExtra.emitKeypressEvents(args);
            if (comptime eq(u8, name, "web_rstream_new")) return WebStreams.readableNew(args);
            if (comptime eq(u8, name, "web_wstream_new")) return WebStreams.writableNew(args);
            if (comptime eq(u8, name, "web_tstream_new")) return WebStreams.transformNew(args);
            if (comptime eq(u8, name, "web_tenc_stream_new")) return WebExtras.textEncoderStreamNew(args);
            if (comptime eq(u8, name, "web_tdec_stream_new")) return WebExtras.textDecoderStreamNew(args);
            if (comptime eq(u8, name, "qs_bytelength_new")) return WebExtras.byteLengthStrategyNew(args);
            if (comptime eq(u8, name, "qs_count_new")) return WebExtras.countStrategyNew(args);
        }
        if (comptime feat.net) {
            if (callNetDns(name, args)) |res| return res;
        }
        if (comptime feat.http_web) {
            if (comptime eq(u8, name, "formdata_new")) return FormDataBuiltin.create(args);
        }
        if (comptime feat.http_node) {
            if (comptime eq(u8, name, "https_request")) return NodeHttpsMod.httpsRequest(args, false);
            if (comptime eq(u8, name, "https_get")) return NodeHttpsMod.httpsRequest(args, true);
        }
        if (comptime feat.mod_builtin) {
            if (comptime eq(u8, name, "mod_builtinModules")) return NodeHttpsMod.builtinModules(args);
            if (comptime eq(u8, name, "mod_isBuiltin")) return NodeHttpsMod.isBuiltin(args);
        }
        return null;
    }

    fn callWebTtyConsolePuny(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.zlib and feat.streams) {
            if (comptime eq(u8, name, "web_cstream_new")) return WebCompression.create(args, false);
            if (comptime eq(u8, name, "web_dstream_new")) return WebCompression.create(args, true);
        }
        if (comptime feat.util_web) {
            if (comptime eq(u8, name, "tty_isatty")) return NodeTty.isatty(args);
            if (comptime eq(u8, name, "tty_read_stream_new")) return NodeTtyStreams.readStreamNew(args);
            if (comptime eq(u8, name, "tty_write_stream_new")) return NodeTtyStreams.writeStreamNew(args);
            if (comptime feat.streams) if (comptime eq(u8, name, "console_obj_new")) return NodeConsole.create(args);
            if (comptime eq(u8, name, "punycode_version")) return NodePunycode.version(args);
            if (comptime eq(u8, name, "punycode_encode")) return NodePunycode.encode(args);
            if (comptime eq(u8, name, "punycode_decode")) return NodePunycode.decode(args);
            if (comptime eq(u8, name, "punycode_toASCII")) return NodePunycode.toASCII(args);
            if (comptime eq(u8, name, "punycode_toUnicode")) return NodePunycode.toUnicode(args);
            if (comptime eq(u8, name, "punycode_ucs2_decode")) return NodePunycode.ucs2Decode(args);
            if (comptime eq(u8, name, "punycode_ucs2_encode")) return NodePunycode.ucs2Encode(args);
        }
        if (comptime feat.crypto_asym) {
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
            if (comptime eq(u8, name, "subtle_wrapKey")) return WebCryptoExtra.wrapKey(args);
            if (comptime eq(u8, name, "subtle_unwrapKey")) return WebCryptoExtra.unwrapKey(args);
            if (comptime eq(u8, name, "crypto_diffieHellman")) return NodeCryptoEc.diffieHellman(args);
        }
        if (comptime feat.als_diag) {
            if (comptime feat.streams and feat.json) {
                if (comptime eq(u8, name, "sc_text")) return NodeStreamConsumers.consume(args, .text);
                if (comptime eq(u8, name, "sc_json")) return NodeStreamConsumers.consume(args, .json);
                if (comptime eq(u8, name, "sc_buffer")) return NodeStreamConsumers.consume(args, .buffer);
                if (comptime eq(u8, name, "sc_arrayBuffer")) return NodeStreamConsumers.consume(args, .array_buffer);
                if (comptime eq(u8, name, "sc_blob")) return NodeStreamConsumers.consume(args, .blob);
                if (comptime eq(u8, name, "sc_bytes")) return NodeStreamConsumers.consume(args, .bytes);
            }
            if (comptime eq(u8, name, "dc_channel")) return NodeDiagChannel.channel(args);
            if (comptime eq(u8, name, "dc_hasSubscribers")) return NodeDiagChannel.hasSubscribers(args);
            if (comptime eq(u8, name, "dc_subscribe")) return NodeDiagChannel.subscribe(args);
            if (comptime eq(u8, name, "dc_unsubscribe")) return NodeDiagChannel.unsubscribe(args);
            if (comptime eq(u8, name, "dc_tracingChannel")) return TracingChannelOps.create(args);
            if (comptime eq(u8, name, "als_new")) return NodeAsyncHooks.createAls(args);
            if (comptime eq(u8, name, "als_snapshot")) return NodeAsyncHooks.snapshot(args);
            if (comptime eq(u8, name, "als_bind")) return NodeAsyncHooks.bind(args);
            if (comptime eq(u8, name, "als_executionAsyncId")) return AsyncHooksRuntime.executionAsyncId(args);
            if (comptime eq(u8, name, "als_triggerAsyncId")) return AsyncHooksRuntime.triggerAsyncId(args);
            if (comptime eq(u8, name, "als_executionAsyncResource")) return AsyncHooksRuntime.executionAsyncResource(args);
            if (comptime eq(u8, name, "als_createHook")) return AsyncHooksRuntime.createHook(args);
            if (comptime eq(u8, name, "als_asyncWrapProviders")) return AsyncHooksRuntime.asyncWrapProviders(args);
            if (comptime eq(u8, name, "als_resource_new")) return AsyncResourceOps.create(args);
            if (comptime eq(u8, name, "als_resource_bind")) return AsyncResourceOps.staticBind(args);
        }
        if (comptime feat.ws) if (comptime eq(u8, name, "ws_new")) return WebSocketBuiltin.create(args);
        if (comptime feat.constants) {
            if (comptime eq(u8, name, "fs_constants")) return NodeConstants.fsConstants(args);
            if (comptime eq(u8, name, "os_constants")) return NodeConstants.osConstants(args);
            if (comptime eq(u8, name, "zlib_constants")) return NodeConstants.zlibConstants(args);
            if (comptime eq(u8, name, "crypto_constants")) return NodeConstants.cryptoConstants(args);
            if (comptime eq(u8, name, "constants_all")) return NodeConstants.allConstants(args);
            if (comptime eq(u8, name, "dom_exception_new")) return DomExceptionBuiltin.create(args);
        }
        if (comptime feat.mc) {
            if (comptime eq(u8, name, "mc_new")) return MessageChannelBuiltin.createChannel(args);
            if (comptime eq(u8, name, "bc_new")) return BroadcastChannelBuiltin.create(args);
            if (comptime eq(u8, name, "wt_isMainThread")) return MessageChannelBuiltin.wtIsMainThread(args);
            if (comptime eq(u8, name, "wt_threadId")) return MessageChannelBuiltin.wtThreadId(args);
            if (comptime eq(u8, name, "wt_worker_new")) return WorkerBuiltin.newWorker(args);
            if (comptime eq(u8, name, "wt_workerData")) return NodeNetWt39.workerData(args);
            if (comptime eq(u8, name, "wt_parentPort")) return NodeNetWt39.parentPort(args);
            if (comptime eq(u8, name, "wt_resourceLimits")) return NodeNetWt39.resourceLimits(args);
            if (comptime eq(u8, name, "wt_SHARE_ENV")) return NodeNetWt39.shareEnvSymbol(args);
            if (comptime eq(u8, name, "wt_workerEntryName")) return NodeNetWt39.workerEntryName(args);
        }
        if (comptime feat.tls) {
            if (comptime eq(u8, name, "tls_connect")) return NodeTls.connect(args);
            if (comptime eq(u8, name, "tls_rootCertificates")) return NodeTls.rootCertificates(args);
            if (comptime eq(u8, name, "tls_defaultMinVersion")) return NodeTls.defaultMinVersion(args);
            if (comptime eq(u8, name, "tls_defaultMaxVersion")) return NodeTls.defaultMaxVersion(args);
        }
        if (comptime feat.test_rt) {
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
            if (comptime eq(u8, name, "test_mock_fn")) return NodeTestMock.fnCall(args);
            if (comptime eq(u8, name, "test_mock_method")) return NodeTestMock.methodCall(args);
            if (comptime eq(u8, name, "test_mock_reset")) return NodeTestMock.reset(args);
            if (comptime eq(u8, name, "test_mock_restoreAll")) return NodeTestMock.restoreAll(args);
        }
        return null;
    }

    fn callNetDns(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "net_isIP")) return NodeNet.isIP(args);
        if (comptime eq(u8, name, "net_isIPv4")) return NodeNet.isIPv4(args);
        if (comptime eq(u8, name, "net_isIPv6")) return NodeNet.isIPv6(args);
        if (comptime eq(u8, name, "net_createServer") or eq(u8, name, "net_server_new")) return NodeNet.createServer(args);
        if (comptime eq(u8, name, "net_connect")) return NodeNet.connect(args);
        if (comptime eq(u8, name, "net_socket_new")) return NodeNet.socketNew(args);
        if (comptime eq(u8, name, "net_blocklist_new")) return NetBlockListObj.create(args);
        if (comptime eq(u8, name, "net_blocklist_isBlockList")) return NetBlockListObj.isBlockList(args);
        if (comptime eq(u8, name, "net_sockaddr_new")) return NetSocketAddrObj.create(args);
        if (comptime eq(u8, name, "net_sockaddr_parse")) return NetSocketAddrObj.parseStatic(args);
        if (comptime eq(u8, name, "dgram_createSocket")) return NodeDgram.createSocket(args);
        if (comptime eq(u8, name, "dns_lookup")) return NodeDns.lookup(args, false);
        if (comptime eq(u8, name, "dns_lookup_promise")) return NodeDns.lookup(args, true);
        if (comptime eq(u8, name, "dns_resolve")) return NodeDnsRecords.resolveDynamic(args, false, null);
        if (comptime eq(u8, name, "dns_resolve_promise")) return NodeDnsRecords.resolveDynamic(args, true, null);
        if (comptime eq(u8, name, "dns_resolve4")) return NodeDnsRecords.resolveTyped(args, .A, false, null);
        if (comptime eq(u8, name, "dns_resolve4_promise")) return NodeDnsRecords.resolveTyped(args, .A, true, null);
        if (comptime eq(u8, name, "dns_resolve6")) return NodeDnsRecords.resolveTyped(args, .AAAA, false, null);
        if (comptime eq(u8, name, "dns_resolve6_promise")) return NodeDnsRecords.resolveTyped(args, .AAAA, true, null);
        if (comptime eq(u8, name, "dns_getServers")) return NodeDnsExtra.getServers(args);
        if (comptime eq(u8, name, "dns_setServers")) return NodeDnsExtra.setServers(args);
        if (comptime eq(u8, name, "dns_getDefaultResultOrder")) return NodeDnsExtra.getDefaultResultOrder(args);
        if (comptime eq(u8, name, "dns_setDefaultResultOrder")) return NodeDnsExtra.setDefaultResultOrder(args);
        if (comptime eq(u8, name, "dns_resolver_new")) return NodeDnsExtra.createResolver(args, false);
        if (comptime eq(u8, name, "dns_promises_resolver_new")) return NodeDnsExtra.createResolver(args, true);
        if (comptime eq(u8, name, "dns_lookupService")) return NodeDnsExtra.lookupService(args, false);
        if (comptime eq(u8, name, "dns_lookupService_promise")) return NodeDnsExtra.lookupService(args, true);
        if (comptime eq(u8, name, "dns_const_ADDRCONFIG")) {
            Builtins.release(args);
            return num(1024);
        }
        if (comptime eq(u8, name, "dns_const_V4MAPPED")) {
            Builtins.release(args);
            return num(2048);
        }
        if (comptime eq(u8, name, "dns_const_ALL")) {
            Builtins.release(args);
            return num(256);
        }
        if (comptime std.mem.startsWith(u8, name, "dns_err_")) return NodeDnsExtra.errorConst(name[8..], args);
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
            .array_buffer => if (comptime feat.binary) blk: {
                const copy = Collection.create(.array_buffer, 0, self.id);
                copy.data = .{ .array_buffer = self.data.array_buffer.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .typed_array => if (comptime feat.binary) blk: {
                const copy = Collection.create(.typed_array, 0, self.id);
                copy.data = .{ .typed_array = self.data.typed_array.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .data_view => if (comptime feat.binary) blk: {
                const copy = Collection.create(.data_view, 0, self.id);
                copy.data = .{ .data_view = self.data.data_view.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .blob => if (comptime feat.binary) blk: {
                const copy = Collection.create(.blob, 0, self.id);
                copy.data = .{ .blob = self.data.blob.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .form_data => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.form_data, 0, self.id);
                copy.data = .{ .form_data = self.data.form_data.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .crypto_key => if (comptime feat.crypto_asym) blk: {
                const copy = Collection.create(.crypto_key, 0, self.id);
                copy.data = .{ .crypto_key = self.data.crypto_key.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .x509_cert => if (comptime feat.crypto_asym) blk: {
                const copy = Collection.create(.x509_cert, 0, self.id);
                copy.data = .{ .x509_cert = self.data.x509_cert.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .mime_type => if (comptime feat.util_web) blk: {
                const copy = Collection.create(.mime_type, 0, self.id);
                copy.data = .{ .mime_type = self.data.mime_type.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .mime_params => if (comptime feat.util_web) blk: {
                const copy = Collection.create(.mime_params, 0, self.id);
                copy.data = .{ .mime_params = self.data.mime_params.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .net_blocklist => if (comptime feat.net) blk: {
                const copy = Collection.create(.net_blocklist, 0, self.id);
                copy.data = .{ .net_blocklist = self.data.net_blocklist.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .net_sockaddr => if (comptime feat.net) blk: {
                const copy = Collection.create(.net_sockaddr, 0, self.id);
                copy.data = .{ .net_sockaddr = self.data.net_sockaddr.?.clone() };
                break :blk .{ .collection = copy };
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
            .array_buffer => if (comptime feat.binary) if (self.data.array_buffer) |ab| ab.deinit(),
            .typed_array => if (comptime feat.binary) if (self.data.typed_array) |ta| ta.deinit(),
            .data_view => if (comptime feat.binary) if (self.data.data_view) |dv| dv.deinit(),
            .blob => if (comptime feat.binary) if (self.data.blob) |b| b.deinit(),
            .string_decoder => if (comptime feat.binary) if (self.data.string_decoder) |sd| sd.deinit(),
            .child_process => if (comptime feat.child_proc) if (self.data.child_process) |cp| cp.deinit(),
            .child_stream => if (comptime feat.child_proc) if (self.data.child_stream) |cs| cs.deinit(),
            .node_stream => if (comptime feat.streams) if (self.data.node_stream) |ns| ns.deinit(),
            .net_server => if (comptime feat.net) if (self.data.net_server) |ns| ns.deinit(),
            .net_socket => if (comptime feat.net) if (self.data.net_socket) |ns| ns.deinit(),
            .dgram_socket => if (comptime feat.net) if (self.data.dgram_socket) |ds| ds.deinit(),
            .readline => if (comptime feat.streams) if (self.data.readline) |rl| rl.deinit(),
            .web_stream => if (comptime feat.streams) if (self.data.web_stream) |ws| ws.deinit(),
            .form_data => if (comptime feat.http_web) if (self.data.form_data) |fd| fd.deinit(),
            .crypto_cipher => if (comptime feat.crypto) if (self.data.crypto_cipher) |c| c.deinit(),
            .console_obj => if (comptime feat.util_web and feat.streams) if (self.data.console_obj) |c| c.deinit(),
            .crypto_key => if (comptime feat.crypto_asym) if (self.data.crypto_key) |k| k.deinit(),
            .crypto_sign => if (comptime feat.crypto_asym) if (self.data.crypto_sign) |s| s.deinit(),
            .crypto_ecdh => if (comptime feat.crypto_asym) if (self.data.crypto_ecdh) |e| e.deinit(),
            .crypto_dh => if (comptime feat.crypto_asym) if (self.data.crypto_dh) |d| d.deinit(),
            .x509_cert => if (comptime feat.crypto_asym) if (self.data.x509_cert) |x| x.deinit(),
            .diag_channel => if (comptime feat.als_diag) if (self.data.diag_channel) |ch| ch.deinit(),
            .async_local => if (comptime feat.als_diag) if (self.data.async_local) |a| a.deinit(),
            .web_socket => if (comptime feat.ws) if (self.data.web_socket) |ws| ws.deinit(),
            .message_channel => if (comptime feat.mc) if (self.data.message_channel) |mc| mc.deinit(),
            .message_port => if (comptime feat.mc) if (self.data.message_port) |mp| mp.deinit(),
            .tls_socket => if (comptime feat.tls) if (self.data.tls_socket) |ts| ts.deinit(),
            .test_ctx => if (comptime feat.test_rt) if (self.data.test_ctx) |tc| tc.deinit(),
            .fs_dir => if (comptime feat.fs_os) if (self.data.fs_dir) |d| d.deinit(),
            .fs_handle => if (comptime feat.fs_os) if (self.data.fs_handle) |h| h.deinit(),
            .mime_type => if (comptime feat.util_web) if (self.data.mime_type) |m| m.deinit(),
            .mime_params => if (comptime feat.util_web) if (self.data.mime_params) |p| p.deinit(),
            .net_blocklist => if (comptime feat.net) if (self.data.net_blocklist) |b| b.deinit(),
            .net_sockaddr => if (comptime feat.net) if (self.data.net_sockaddr) |s| s.deinit(),
            .broadcast_channel => if (comptime feat.mc) if (self.data.broadcast_channel) |bc| bc.deinit(),
            .test_mock => if (comptime feat.test_rt) if (self.data.test_mock) |tm| tm.deinit(),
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
            .child_process => if (comptime feat.child_proc) if (self.data.child_process) |cp| cp.reaches(target) else false else false,
            .child_stream => if (comptime feat.child_proc) if (self.data.child_stream) |cs| cs.reaches(target) else false else false,
            .node_stream => if (comptime feat.streams) if (self.data.node_stream) |ns| ns.reaches(target) else false else false,
            .net_server => if (comptime feat.net) if (self.data.net_server) |ns| ns.reaches(target) else false else false,
            .net_socket => if (comptime feat.net) if (self.data.net_socket) |ns| ns.reaches(target) else false else false,
            .dgram_socket => if (comptime feat.net) if (self.data.dgram_socket) |ds| ds.reaches(target) else false else false,
            .readline => if (comptime feat.streams) if (self.data.readline) |rl| rl.reaches(target) else false else false,
            .web_stream => if (comptime feat.streams) if (self.data.web_stream) |ws| ws.reaches(target) else false else false,
            .form_data => if (comptime feat.http_web) if (self.data.form_data) |fd| fd.reaches(target) else false else false,
            .console_obj => if (comptime feat.util_web and feat.streams) if (self.data.console_obj) |c| c.reaches(target) else false else false,
            .diag_channel => if (comptime feat.als_diag) if (self.data.diag_channel) |ch| ch.reaches(target) else false else false,
            .web_socket => if (comptime feat.ws) if (self.data.web_socket) |ws| ws.reaches(target) else false else false,
            .message_channel => if (comptime feat.mc) if (self.data.message_channel) |mc| mc.reaches(target) else false else false,
            .message_port => if (comptime feat.mc) if (self.data.message_port) |mp| mp.reaches(target) else false else false,
            .tls_socket => if (comptime feat.tls) if (self.data.tls_socket) |ts| ts.reaches(target) else false else false,
            .mime_type => if (comptime feat.util_web) if (self.data.mime_type) |m| m.reaches(target) else false else false,
            .broadcast_channel => if (comptime feat.mc) if (self.data.broadcast_channel) |bc| bc.reaches(target) else false else false,
            .test_mock => if (comptime feat.test_rt) if (self.data.test_mock) |tm| tm.reaches(target) else false else false,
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
        const k = base.collection.kind;
        inline for (extra_methods) |sp| {
            if (comptime sp[1] and matchMethod(sp[4], name)) {
                if (k == sp[0]) return @field(sp[2], sp[3])(name, base, args);
            }
        }
        Builtins.failMethod();
    }
};
