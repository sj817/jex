// Extended built-in dispatch: binary/zlib, child_process/timers/perf, stream/net/dns.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const BinaryViews = _zls.BinaryViews;
const BlobBuiltin = _zls.BlobBuiltin;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEs2025 = _zls.BufferEs2025;
const BufferExtra = _zls.BufferExtra;
const Builtins = _zls.Builtins;
const FormDataBuiltin = _zls.FormDataBuiltin;
const NodeChildProcess = _zls.NodeChildProcess;
const NodeCpAsync = _zls.NodeCpAsync;
const NodeDispatchExtra = _zls.NodeDispatchExtra;
const NodeHttpsMod = _zls.NodeHttpsMod;
const NodeReadline = _zls.NodeReadline;
const NodeReadlineExtra = _zls.NodeReadlineExtra;
const NodeStream = _zls.NodeStream;
const NodeStreamExtra = _zls.NodeStreamExtra;
const NodeStreamIo = _zls.NodeStreamIo;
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
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WebExtras = _zls.WebExtras;
const WebStreams = _zls.WebStreams;
const num = _zls.num;
// @jex-zls:end

pub const NodeDispatchExtraCalls = struct {
    const eq = std.mem.eql;

    pub fn callBinaryZlib(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.binary) {
            if (comptime eq(u8, name, "arraybuffer_new")) {
                return BinaryViews.arrayBufferNew(args);
            }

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
                if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_new")) {
                    return BinaryViews.typedNew(spec[1], args);
                }
                if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_from")) {
                    return BinaryViews.typedFrom(spec[1], args);
                }
                if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_of")) {
                    return BinaryViews.typedOf(spec[1], args);
                }
            }
            if (comptime feat.bigint) {
                inline for (.{
                    .{ "bigint64", TypedArrayObj.ElemKind.bigint64 },
                    .{ "biguint64", TypedArrayObj.ElemKind.biguint64 },
                }) |spec| {
                    if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_new")) {
                        return BigIntTypedArray.createNew(spec[1], args);
                    }
                    if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_from")) {
                        return BigIntTypedArray.fromIter(spec[1], args);
                    }
                    if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_of")) {
                        return BigIntTypedArray.ofArgs(spec[1], args);
                    }
                }
            }
            if (comptime eq(u8, name, "buffer_isAscii")) return BufferExtra.isAscii(args);
            if (comptime eq(u8, name, "buffer_isUtf8")) return BufferExtra.isUtf8(args);
            if (comptime eq(u8, name, "buffer_resolveObjectURL")) {
                return ObjectUrlRegistry.resolveObjectURL(args);
            }
            if (comptime eq(u8, name, "buffer_transcode")) return BufferEs2025.transcode(args);
            if (comptime eq(u8, name, "buffer_allocUnsafeSlow")) {
                return BufferEs2025.allocUnsafeSlow(args);
            }
            if (comptime eq(u8, name, "buffer_copyBytesFrom")) {
                return BufferEs2025.copyBytesFrom(args);
            }
            if (comptime eq(u8, name, "buffer_kStringMaxLength")) {
                Builtins.release(args);
                return num(@floatFromInt(BufferEs2025.k_string_max_length));
            }
            if (comptime eq(u8, name, "buffer_constants")) {
                return BufferEs2025.constantsObj(args);
            }
            if (comptime eq(u8, name, "blob_new")) return BlobBuiltin.create(args, false);
            if (comptime eq(u8, name, "file_new")) return BlobBuiltin.create(args, true);
            if (comptime eq(u8, name, "string_decoder_new")) {
                return StringDecoderBuiltin.create(args);
            }
            if (comptime eq(u8, name, "string_decoder_ctor")) {
                return StringDecoderBuiltin.ctorObject(args);
            }
            if (comptime eq(u8, name, "buffer_kMaxLength")) {
                Builtins.release(args);
                return num(@floatFromInt(BufferBuiltin.max_bytes));
            }
        }

        if (comptime feat.zlib) {
            if (comptime eq(u8, name, "zlib_gzipSync")) {
                return NodeZlib.compressSync(args, .gzip);
            }
            if (comptime eq(u8, name, "zlib_gunzipSync")) {
                return NodeZlib.decompressSync(args, .gzip);
            }
            if (comptime eq(u8, name, "zlib_deflateSync")) {
                return NodeZlib.compressSync(args, .zlib);
            }
            if (comptime eq(u8, name, "zlib_inflateSync")) {
                return NodeZlib.decompressSync(args, .zlib);
            }
            if (comptime eq(u8, name, "zlib_deflateRawSync")) {
                return NodeZlib.compressSync(args, .raw);
            }
            if (comptime eq(u8, name, "zlib_inflateRawSync")) {
                return NodeZlib.decompressSync(args, .raw);
            }
            if (comptime eq(u8, name, "zlib_unzipSync")) {
                return NodeZlib.decompressSync(args, null);
            }
            if (comptime eq(u8, name, "zlib_zstdCompressSync")) {
                return NodeZlibExtra.zstdCompressSync(args);
            }
            if (comptime eq(u8, name, "zlib_zstdDecompressSync")) {
                return NodeZlibExtra.zstdDecompressSync(args);
            }
            if (comptime eq(u8, name, "zlib_crc32")) return NodeZlib.crc32(args);
            if (NodeZlibExtra.callAsync(name, args)) |res| return res;
        }

        if (comptime feat.v8) {
            if (comptime eq(u8, name, "v8_serialize")) return NodeV8.serialize(args);
            if (comptime eq(u8, name, "v8_deserialize")) return NodeV8.deserialize(args);
            if (comptime eq(u8, name, "v8_getHeapStatistics")) {
                return NodeV8.getHeapStatistics(args);
            }
            if (comptime eq(u8, name, "v8_getHeapSpaceStatistics")) {
                return NodeV8.getHeapSpaceStatistics(args);
            }
            if (comptime eq(u8, name, "v8_cachedDataVersionTag")) {
                return NodeV8.cachedDataVersionTag(args);
            }
        }

        return null;
    }

    pub fn callChildTimersPerf(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.child_proc) {
            if (comptime eq(u8, name, "cp_execFileSync")) {
                return NodeChildProcess.execFileSync(args);
            }
            if (comptime eq(u8, name, "cp_spawnSync")) return NodeChildProcess.spawnSync(args);
            if (comptime eq(u8, name, "cp_execSync")) return NodeChildProcess.execSync(args);
            if (comptime eq(u8, name, "cp_spawn")) return NodeChildProcess.spawn(args);
            if (comptime eq(u8, name, "cp_exec")) return NodeCpAsync.exec(args);
            if (comptime eq(u8, name, "cp_execFile")) return NodeCpAsync.execFile(args);
        }

        if (comptime feat.async_rt and feat.events) {
            if (comptime eq(u8, name, "tp_setTimeout")) {
                return TimersPromises.setTimeoutPromise(args);
            }
            if (comptime eq(u8, name, "tp_setInterval")) {
                return TimersPromises.setIntervalPromise(args);
            }
            if (comptime eq(u8, name, "tp_setImmediate")) {
                return TimersPromises.setImmediatePromise(args);
            }
            if (comptime eq(u8, name, "tp_scheduler_wait")) {
                return TimersPromises.schedulerWait(args);
            }
            if (comptime eq(u8, name, "tp_scheduler_yield")) {
                return TimersPromises.schedulerYield(args);
            }
        }

        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "perf_timeOrigin")) {
                Builtins.release(args);
                return PerfHooks.timeOrigin();
            }
            if (comptime eq(u8, name, "perf_mark")) return PerfEntries.mark(args);
            if (comptime eq(u8, name, "perf_measure")) return PerfEntries.measure(args);
            if (comptime eq(u8, name, "perf_getEntries")) return PerfEntries.getEntries(args);
            if (comptime eq(u8, name, "perf_getEntriesByName")) {
                return PerfEntries.getEntriesByName(args);
            }
            if (comptime eq(u8, name, "perf_getEntriesByType")) {
                return PerfEntries.getEntriesByType(args);
            }
            if (comptime eq(u8, name, "perf_clearMarks")) return PerfEntries.clearMarks(args);
            if (comptime eq(u8, name, "perf_clearMeasures")) {
                return PerfEntries.clearMeasures(args);
            }
            if (comptime eq(u8, name, "perf_observer_new")) {
                return PerfObserverOps.create(args);
            }
            if (comptime eq(u8, name, "perf_observer_supported")) {
                return PerfObserverOps.supportedEntryTypes(args);
            }
        }

        return null;
    }

    pub fn callStreamNetDns(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.streams) {
            if (comptime eq(u8, name, "stream_readable_new")) {
                return NodeStream.create(.readable, args);
            }
            if (comptime eq(u8, name, "stream_writable_new")) {
                return NodeStream.create(.writable, args);
            }
            if (comptime eq(u8, name, "stream_duplex_new")) {
                return NodeStream.create(.duplex, args);
            }
            if (comptime eq(u8, name, "stream_transform_new")) {
                return NodeStream.create(.transform, args);
            }
            if (comptime eq(u8, name, "stream_passthrough_new")) {
                return NodeStream.create(.passthrough, args);
            }
            if (comptime eq(u8, name, "stream_readable_from")) {
                return NodeStream.readableFrom(args);
            }
            if (comptime eq(u8, name, "stream_readable_toWeb")) {
                return StreamWebInterop.readableToWeb(args);
            }
            if (comptime eq(u8, name, "stream_readable_fromWeb")) {
                return StreamWebInterop.readableFromWeb(args);
            }
            if (comptime eq(u8, name, "stream_writable_toWeb")) {
                return StreamWebInterop.writableToWeb(args);
            }
            if (comptime eq(u8, name, "stream_writable_fromWeb")) {
                return StreamWebInterop.writableFromWeb(args);
            }
            if (comptime eq(u8, name, "stream_duplex_from")) {
                return StreamWebInterop.duplexFrom(args);
            }
            if (comptime eq(u8, name, "stream_duplex_toWeb")) {
                return StreamWebInterop.duplexToWeb(args);
            }
            if (comptime eq(u8, name, "stream_duplex_fromWeb")) {
                return StreamWebInterop.duplexFromWeb(args);
            }
            if (comptime eq(u8, name, "stream_isErrored")) {
                return StreamWebInterop.isErrored(args);
            }
            if (comptime eq(u8, name, "stream_isReadable")) {
                return StreamWebInterop.isReadable(args);
            }
            if (comptime eq(u8, name, "stream_isWritable")) {
                return StreamWebInterop.isWritable(args);
            }
            if (comptime eq(u8, name, "stream_isDestroyed")) {
                return StreamWebInterop.isDestroyed(args);
            }
            if (comptime eq(u8, name, "stream_isDisturbed")) {
                return StreamWebInterop.isDisturbed(args);
            }
            if (comptime eq(u8, name, "stream_pipeline")) {
                return StreamPipeline.pipeline(args, false);
            }
            if (comptime eq(u8, name, "stream_pipeline_promise")) {
                return StreamPipeline.pipeline(args, true);
            }
            if (comptime eq(u8, name, "stream_finished")) {
                return StreamPipeline.finished(args, false);
            }
            if (comptime eq(u8, name, "stream_finished_promise")) {
                return StreamPipeline.finished(args, true);
            }
            if (comptime eq(u8, name, "stream_compose")) return NodeStreamExtra.compose(args);
            if (comptime eq(u8, name, "stream_addAbortSignal")) {
                return NodeStreamExtra.addAbortSignal(args);
            }
            if (comptime eq(u8, name, "stream_duplexPair")) {
                return NodeStreamExtra.duplexPair(args);
            }
            if (comptime eq(u8, name, "stream_destroy")) {
                return NodeStreamExtra.destroyStream(args);
            }
            if (comptime eq(u8, name, "stream_getDefaultHwm")) {
                return NodeStreamExtra.getDefaultHighWaterMark(args);
            }
            if (comptime eq(u8, name, "stream_setDefaultHwm")) {
                return NodeStreamExtra.setDefaultHighWaterMark(args);
            }
            if (comptime feat.fs_os) {
                if (comptime eq(u8, name, "fs_createReadStream")) {
                    return NodeStreamIo.fsCreateReadStream(args);
                }
                if (comptime eq(u8, name, "fs_createWriteStream")) {
                    return NodeStreamIo.fsCreateWriteStream(args);
                }
            }
            if (comptime feat.zlib) {
                if (comptime eq(u8, name, "zlib_createGzip")) {
                    return NodeStreamIo.zlibCreateStream(args, .gzip);
                }
                if (comptime eq(u8, name, "zlib_createGunzip")) {
                    return NodeStreamIo.zlibCreateStream(args, .gunzip);
                }
                if (comptime eq(u8, name, "zlib_createDeflate")) {
                    return NodeStreamIo.zlibCreateStream(args, .deflate);
                }
                if (comptime eq(u8, name, "zlib_createInflate")) {
                    return NodeStreamIo.zlibCreateStream(args, .inflate);
                }
                if (comptime eq(u8, name, "zlib_createDeflateRaw")) {
                    return NodeStreamIo.zlibCreateStream(args, .deflate_raw);
                }
                if (comptime eq(u8, name, "zlib_createInflateRaw")) {
                    return NodeStreamIo.zlibCreateStream(args, .inflate_raw);
                }
                if (comptime eq(u8, name, "zlib_createUnzip")) {
                    return NodeStreamIo.zlibCreateStream(args, .unzip);
                }
                if (comptime eq(u8, name, "zlib_createZstdCompress")) {
                    return NodeStreamIo.zlibCreateStream(args, .zstd_compress);
                }
                if (comptime eq(u8, name, "zlib_createZstdDecompress")) {
                    return NodeStreamIo.zlibCreateStream(args, .zstd_decompress);
                }
            }
            if (comptime eq(u8, name, "rl_createInterface")) {
                return NodeReadline.createInterface(args, false);
            }
            if (comptime eq(u8, name, "rl_createInterface_promises")) {
                return NodeReadline.createInterface(args, true);
            }

            if (comptime eq(u8, name, "rl_clearLine")) {
                return NodeReadlineExtra.clearLine(args);
            }

            if (comptime eq(u8, name, "rl_clearScreenDown")) {
                return NodeReadlineExtra.clearScreenDown(args);
            }

            if (comptime eq(u8, name, "rl_cursorTo")) return NodeReadlineExtra.cursorTo(args);
            if (comptime eq(u8, name, "rl_moveCursor")) {
                return NodeReadlineExtra.moveCursor(args);
            }

            if (comptime eq(u8, name, "rl_emitKeypressEvents")) {
                return NodeReadlineExtra.emitKeypressEvents(args);
            }

            if (comptime eq(u8, name, "web_rstream_new")) return WebStreams.readableNew(args);
            if (comptime eq(u8, name, "web_wstream_new")) return WebStreams.writableNew(args);
            if (comptime eq(u8, name, "web_tstream_new")) return WebStreams.transformNew(args);
            if (comptime eq(u8, name, "web_tenc_stream_new")) {
                return WebExtras.textEncoderStreamNew(args);
            }

            if (comptime eq(u8, name, "web_tdec_stream_new")) {
                return WebExtras.textDecoderStreamNew(args);
            }

            if (comptime eq(u8, name, "qs_bytelength_new")) {
                return WebExtras.byteLengthStrategyNew(args);
            }

            if (comptime eq(u8, name, "qs_count_new")) return WebExtras.countStrategyNew(args);
        }

        if (comptime feat.net) {
            if (NodeDispatchExtra.callNetDns(name, args)) |res| return res;
        }

        if (comptime feat.http_web) {
            if (comptime eq(u8, name, "formdata_new")) return FormDataBuiltin.create(args);
        }

        if (comptime feat.http_node) {
            if (comptime eq(u8, name, "https_request")) {
                return NodeHttpsMod.httpsRequest(args, false);
            }

            if (comptime eq(u8, name, "https_get")) {
                return NodeHttpsMod.httpsRequest(args, true);
            }
        }

        if (comptime feat.mod_builtin) {
            if (comptime eq(u8, name, "mod_builtinModules")) {
                return NodeHttpsMod.builtinModules(args);
            }

            if (comptime eq(u8, name, "mod_isBuiltin")) return NodeHttpsMod.isBuiltin(args);
        }

        return null;
    }
};
