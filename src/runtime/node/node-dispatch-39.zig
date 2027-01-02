// Stage 11 (alpha.39) builtin dispatcher for FS, Process, Util, PerfHooks,
// HTTP Agent, Net, WorkerThreads, and Crypto ML-KEM.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Callable = _zls.Callable;
const Frame = _zls.Frame;
const IntlBuiltin = _zls.IntlBuiltin;
const NodeCpIpc = _zls.NodeCpIpc;
const NodeCryptoMlKem = _zls.NodeCryptoMlKem;
const NodeCryptoPkcs12 = _zls.NodeCryptoPkcs12;
const NodeCryptoRsa = _zls.NodeCryptoRsa;
const NodeDnsRecords = _zls.NodeDnsRecords;
const NodeFfi = _zls.NodeFfi;
const NodeFs39 = _zls.NodeFs39;
const NodeHttp2 = _zls.NodeHttp2;
const NodeHttp2Constants = _zls.NodeHttp2Constants;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpsServer = _zls.NodeHttpsServer;
const NodeModuleHooks = _zls.NodeModuleHooks;
const NodeNapi = _zls.NodeNapi;
const NodeNetWt39 = _zls.NodeNetWt39;
const NodeProcessBinding = _zls.NodeProcessBinding;
const NodeSqlite = _zls.NodeSqlite;
const NodeSqliteExtra = _zls.NodeSqliteExtra;
const NodeTest = _zls.NodeTest;
const NodeTestPro = _zls.NodeTestPro;
const NodeTlsServer = _zls.NodeTlsServer;
const NodeUtil39 = _zls.NodeUtil39;
const NodeZlibBrotli = _zls.NodeZlibBrotli;
const PerfHist = _zls.PerfHist;
const ProcessExtra39 = _zls.ProcessExtra39;
const V = _zls.V;
// @jex-zls:end

pub const NodeDispatch39 = struct {
    const eq = std.mem.eql;

    fn callFs(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.fs_os) return null;

        if (comptime eq(u8, name, "fs_fchmodSync")) return NodeFs39.fchmodSync(args);

        if (comptime eq(u8, name, "fs_fdatasyncSync")) return NodeFs39.fdatasyncSync(args);

        if (comptime eq(u8, name, "fs_chownSync")) return NodeFs39.chownSync(args);
        if (comptime eq(u8, name, "fs_fchownSync")) return NodeFs39.fchownSync(args);
        if (comptime eq(u8, name, "fs_lchownSync")) return NodeFs39.lchownSync(args);
        if (comptime eq(u8, name, "fs_lutimesSync")) return NodeFs39.lutimesSync(args);
        if (comptime eq(u8, name, "fsp_chown")) return NodeFs39.fspChown(args);
        if (comptime eq(u8, name, "fsp_lchown")) return NodeFs39.fspLchown(args);
        if (comptime eq(u8, name, "fsp_lutimes")) return NodeFs39.fspLutimes(args);
        if (comptime eq(u8, name, "fs_cb_fchmod")) return NodeFs39.cbFchmod(args);
        if (comptime eq(u8, name, "fs_cb_fdatasync")) return NodeFs39.cbFdatasync(args);
        if (comptime eq(u8, name, "fs_cb_chown")) return NodeFs39.cbChown(args);
        if (comptime eq(u8, name, "fs_cb_fchown")) return NodeFs39.cbFchown(args);
        if (comptime eq(u8, name, "fs_cb_lchown")) return NodeFs39.cbLchown(args);
        if (comptime eq(u8, name, "fs_cb_lutimes")) return NodeFs39.cbLutimes(args);
        if (comptime eq(u8, name, "fs_cb_readv")) return NodeFs39.cbReadv(args);
        if (comptime eq(u8, name, "fs_cb_writev")) return NodeFs39.cbWritev(args);
        if (comptime eq(u8, name, "fs_cb_glob")) return NodeFs39.cbGlob(args);
        if (comptime eq(u8, name, "fs_cb_exists")) return NodeFs39.cbExists(args);
        return null;
    }

    fn callProcUtilPerf(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "error_captureStackTrace")) {
            return CallStack.captureStackTrace(args);
        }
        if (comptime eq(u8, name, "error_get_stackTraceLimit")) {
            return CallStack.getLimit(args);
        }
        if (comptime eq(u8, name, "error_set_stackTraceLimit")) {
            return CallStack.setLimit(args);
        }

        if (comptime eq(u8, name, "error_get_prepareStackTrace")) {
            return CallStack.getPrepareStackTrace(args);
        }
        if (comptime eq(u8, name, "error_set_prepareStackTrace")) {
            return CallStack.setPrepareStackTrace(args);
        }
        if (comptime eq(u8, name, "util_getCallSites")) return CallStack.getCallSites(args);
        if (comptime feat.proc_more) {
            if (comptime eq(u8, name, "process_loadEnvFile")) {
                return ProcessExtra39.loadEnvFile(args);
            }
            if (comptime eq(u8, name, "process_kill")) return ProcessExtra39.kill(args);
            if (comptime eq(u8, name, "process_umask")) return ProcessExtra39.umask(args);
            if (comptime eq(u8, name, "process_abort")) return ProcessExtra39.abort(args);
            if (comptime eq(u8, name, "process_getActiveResourcesInfo")) {
                return ProcessExtra39.getActiveResourcesInfo(args);
            }
            if (comptime eq(u8, name, "process_setUncaughtExceptionCaptureCallback")) {
                return ProcessExtra39.setUncaughtExceptionCaptureCallback(args);
            }
            if (comptime eq(u8, name, "process_hasUncaughtExceptionCaptureCallback")) {
                return ProcessExtra39.hasUncaughtExceptionCaptureCallback(args);
            }
            if (comptime eq(u8, name, "process_allowedNodeEnvironmentFlags")) {
                return ProcessExtra39.allowedNodeEnvironmentFlags(args);
            }
            if (comptime eq(u8, name, "process_object")) {
                return ProcessExtra39.makeProcessObject(args);
            }
            if (comptime eq(u8, name, "process_stdout_columns")) {
                return ProcessExtra39.stdColumns(1, args);
            }
            if (comptime eq(u8, name, "process_stdout_rows")) {
                return ProcessExtra39.stdRows(1, args);
            }
            if (comptime eq(u8, name, "process_stdout_hasColors")) {
                return ProcessExtra39.stdHasColors(1, args);
            }
            if (comptime eq(u8, name, "process_stderr_columns")) {
                return ProcessExtra39.stdColumns(2, args);
            }
            if (comptime eq(u8, name, "process_stderr_rows")) {
                return ProcessExtra39.stdRows(2, args);
            }
            if (comptime eq(u8, name, "process_stderr_hasColors")) {
                return ProcessExtra39.stdHasColors(2, args);
            }
            if (comptime eq(u8, name, "process_defaultApp")) {
                Builtins.release(args);
                return .undef;
            }
        }

        if (comptime feat.process_binding) {
            if (comptime eq(u8, name, "process_binding")) {
                return NodeProcessBinding.binding(args);
            }
            if (comptime eq(u8, name, "process_sourceMapsEnabled")) {
                return NodeProcessBinding.sourceMapsEnabled(args);
            }
            if (comptime eq(u8, name, "process_setSourceMapsEnabled")) {
                return NodeProcessBinding.setSourceMapsEnabled(args);
            }
        }

        if (comptime feat.napi) {
            if (comptime eq(u8, name, "process_dlopen")) return NodeNapi.dlopen(args);
        }
        if (comptime feat.util_web) {
            if (comptime eq(u8, name, "util_isArray")) return NodeUtil39.isArray(args);
            if (comptime eq(u8, name, "util_inherits")) return NodeUtil39.inherits(args);
            if (comptime eq(u8, name, "util_convertProcessSignalToExitCode")) {
                return NodeUtil39.convertProcessSignalToExitCode(args);
            }
            if (comptime eq(u8, name, "util_diff")) return NodeUtil39.diff(args);
            if (comptime eq(u8, name, "util_markPromiseAsHandled")) {
                return NodeUtil39.markPromiseAsHandled(args);
            }
            if (comptime eq(u8, name, "util_debounce")) return NodeUtil39.debounce(args);
            if (comptime eq(u8, name, "util_throttle")) return NodeUtil39.throttle(args);
        }

        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "perf_eventLoopUtilization")) {
                return PerfHist.eventLoopUtilization(args);
            }
            if (comptime eq(u8, name, "perf_timerify")) return PerfHist.timerify(args);
            if (comptime eq(u8, name, "perf_createHistogram")) {
                return PerfHist.createHistogram(args);
            }
            if (comptime eq(u8, name, "perf_monitorEventLoopDelay")) {
                return PerfHist.monitorEventLoopDelay(args);
            }
        }

        return null;
    }

    fn callNetHttpCrypto(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.http_node) {
            if (comptime feat.tls and feat.mbedtls) {
                if (comptime eq(u8, name, "https_createServer")) {
                    return NodeHttpsServer.createServer(args);
                }
            }
            if (comptime eq(u8, name, "http_agent_new")) {
                return NodeHttpAgent.newAgent(false, args);
            }
            if (comptime eq(u8, name, "https_agent_new")) {
                return NodeHttpAgent.newAgent(true, args);
            }
            if (comptime eq(u8, name, "http_globalAgent")) {
                Builtins.release(args);
                return NodeHttpAgent.globalAgent(false);
            }
            if (comptime eq(u8, name, "https_globalAgent")) {
                Builtins.release(args);
                return NodeHttpAgent.globalAgent(true);
            }
        }

        if (comptime feat.net or feat.mc) {
            if (comptime eq(u8, name, "net_getDefaultAutoSelectFamily")) {
                return NodeNetWt39.getDefaultAutoSelectFamily(args);
            }
            if (comptime eq(u8, name, "net_setDefaultAutoSelectFamily")) {
                return NodeNetWt39.setDefaultAutoSelectFamily(args);
            }
            if (comptime eq(u8, name, "net_getDefaultAutoSelectFamilyAttemptTimeout")) {
                return NodeNetWt39.getDefaultAutoSelectFamilyAttemptTimeout(args);
            }
            if (comptime eq(u8, name, "net_setDefaultAutoSelectFamilyAttemptTimeout")) {
                return NodeNetWt39.setDefaultAutoSelectFamilyAttemptTimeout(args);
            }
            if (comptime eq(u8, name, "wt_getEnvironmentData")) {
                return NodeNetWt39.getEnvironmentData(args);
            }
            if (comptime eq(u8, name, "wt_setEnvironmentData")) {
                return NodeNetWt39.setEnvironmentData(args);
            }
            if (comptime eq(u8, name, "wt_receiveMessageOnPort")) {
                return NodeNetWt39.receiveMessageOnPort(args);
            }
            if (comptime eq(u8, name, "wt_markAsUncloneable")) {
                return NodeNetWt39.markAsUncloneable(args);
            }
            if (comptime eq(u8, name, "wt_markAsUntransferable")) {
                return NodeNetWt39.markAsUntransferable(args);
            }
            if (comptime eq(u8, name, "wt_isMarkedAsUntransferable")) {
                return NodeNetWt39.isMarkedAsUntransferable(args);
            }
        }

        if (comptime feat.crypto or feat.crypto_asym) {
            if (comptime eq(u8, name, "crypto_randomUUIDv7")) {
                return NodeCryptoMlKem.randomUUIDv7(args);
            }
            if (comptime eq(u8, name, "crypto_getCipherInfo")) {
                return NodeCryptoMlKem.getCipherInfo(args);
            }
            if (comptime eq(u8, name, "crypto_getFips")) return NodeCryptoMlKem.getFips(args);
            if (comptime eq(u8, name, "crypto_setFips")) return NodeCryptoMlKem.setFips(args);
            if (comptime eq(u8, name, "crypto_secureHeapUsed")) {
                return NodeCryptoMlKem.secureHeapUsed(args);
            }
            if (comptime eq(u8, name, "crypto_encapsulate")) {
                return NodeCryptoMlKem.encapsulate(args);
            }
            if (comptime eq(u8, name, "crypto_decapsulate")) {
                return NodeCryptoMlKem.decapsulate(args);
            }
            if (comptime feat.mbedtls) {
                if (comptime eq(u8, name, "crypto_publicEncrypt")) {
                    return NodeCryptoRsa.publicEncrypt(args);
                }
                if (comptime eq(u8, name, "crypto_privateDecrypt")) {
                    return NodeCryptoRsa.privateDecrypt(args);
                }
                if (comptime eq(u8, name, "crypto_privateEncrypt")) {
                    return NodeCryptoRsa.privateEncrypt(args);
                }
                if (comptime eq(u8, name, "crypto_publicDecrypt")) {
                    return NodeCryptoRsa.publicDecrypt(args);
                }
                if (comptime feat.crypto_asym) {
                    if (comptime eq(u8, name, "crypto_parsePKCS12")) {
                        return NodeCryptoPkcs12.parsePKCS12(args);
                    }
                }
            }
        }

        if (comptime feat.tls and feat.mbedtls) {
            if (comptime eq(u8, name, "tls_createServer")) {
                return NodeTlsServer.createServer(args);
            }
        }
        if (comptime feat.http2) {
            if (comptime eq(u8, name, "http2_createServer")) {
                return NodeHttp2.createServer(args);
            }
            if (comptime eq(u8, name, "http2_createSecureServer")) {
                return NodeHttp2.createSecureServer(args);
            }
            if (comptime eq(u8, name, "http2_connect")) return NodeHttp2.connect(args);
            if (comptime eq(u8, name, "http2_constants")) {
                return NodeHttp2Constants.constants(args);
            }
            if (comptime eq(u8, name, "http2_getDefaultSettings")) {
                return NodeHttp2Constants.getDefaultSettings(args);
            }
        }

        return null;
    }

    fn callDnsRecords(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.net) return null;
        if (comptime eq(u8, name, "dns_resolveTxt")) {
            return NodeDnsRecords.resolveTyped(args, .TXT, false, null);
        }
        if (comptime eq(u8, name, "dns_resolveTxt_promise")) {
            return NodeDnsRecords.resolveTyped(args, .TXT, true, null);
        }
        if (comptime eq(u8, name, "dns_resolveMx")) {
            return NodeDnsRecords.resolveTyped(args, .MX, false, null);
        }

        if (comptime eq(u8, name, "dns_resolveMx_promise")) {
            return NodeDnsRecords.resolveTyped(args, .MX, true, null);
        }
        if (comptime eq(u8, name, "dns_resolveSrv")) {
            return NodeDnsRecords.resolveTyped(args, .SRV, false, null);
        }
        if (comptime eq(u8, name, "dns_resolveSrv_promise")) {
            return NodeDnsRecords.resolveTyped(args, .SRV, true, null);
        }

        if (comptime eq(u8, name, "dns_resolveCname")) {
            return NodeDnsRecords.resolveTyped(args, .CNAME, false, null);
        }
        if (comptime eq(u8, name, "dns_resolveCname_promise")) {
            return NodeDnsRecords.resolveTyped(args, .CNAME, true, null);
        }
        if (comptime eq(u8, name, "dns_resolveNs")) {
            return NodeDnsRecords.resolveTyped(args, .NS, false, null);
        }

        if (comptime eq(u8, name, "dns_resolveNs_promise")) {
            return NodeDnsRecords.resolveTyped(args, .NS, true, null);
        }
        if (comptime eq(u8, name, "dns_resolvePtr")) {
            return NodeDnsRecords.resolveTyped(args, .PTR, false, null);
        }
        if (comptime eq(u8, name, "dns_resolvePtr_promise")) {
            return NodeDnsRecords.resolveTyped(args, .PTR, true, null);
        }

        if (comptime eq(u8, name, "dns_resolveSoa")) {
            return NodeDnsRecords.resolveTyped(args, .SOA, false, null);
        }
        if (comptime eq(u8, name, "dns_resolveSoa_promise")) {
            return NodeDnsRecords.resolveTyped(args, .SOA, true, null);
        }
        if (comptime eq(u8, name, "dns_resolveCaa")) {
            return NodeDnsRecords.resolveTyped(args, .CAA, false, null);
        }

        if (comptime eq(u8, name, "dns_resolveCaa_promise")) {
            return NodeDnsRecords.resolveTyped(args, .CAA, true, null);
        }
        if (comptime eq(u8, name, "dns_resolveAny")) {
            return NodeDnsRecords.resolveTyped(args, .ANY, false, null);
        }
        if (comptime eq(u8, name, "dns_resolveAny_promise")) {
            return NodeDnsRecords.resolveTyped(args, .ANY, true, null);
        }

        if (comptime eq(u8, name, "dns_reverse")) {
            return NodeDnsRecords.reverse(args, false, null);
        }
        if (comptime eq(u8, name, "dns_reverse_promise")) {
            return NodeDnsRecords.reverse(args, true, null);
        }
        return null;
    }

    fn procSendThunk(frame: Frame) V {
        if (comptime !feat.cp_ipc) unreachable;
        return NodeCpIpc.processSend(frame.args);
    }

    fn callTestAndIpc(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.test_rt) {
            if (comptime eq(u8, name, "test_run_only")) return NodeTest.testOnly(args);
            if (comptime eq(u8, name, "test_describe_only")) {
                return NodeTest.describeOnly(args);
            }
            if (comptime eq(u8, name, "test_run_expectFailure")) {
                return NodeTest.testExpectFailure(args);
            }
            if (comptime eq(u8, name, "test_describe_expectFailure")) {
                return NodeTest.describeExpectFailure(args);
            }
            if (comptime eq(u8, name, "test_snapshot_setDefaultSerializers")) {
                return NodeTestPro.setDefaultSnapshotSerializers(args);
            }
            if (comptime eq(u8, name, "test_snapshot_setResolvePath")) {
                return NodeTestPro.setResolveSnapshotPath(args);
            }
            if (comptime eq(u8, name, "test_rep_tap")) return NodeTestPro.tapReporter(args);
            if (comptime eq(u8, name, "test_rep_spec")) return NodeTestPro.specReporter(args);
            if (comptime eq(u8, name, "test_rep_dot")) return NodeTestPro.dotReporter(args);
        }

        if (comptime feat.cp_ipc) {
            if (comptime eq(u8, name, "cp_fork")) return NodeCpIpc.fork(args);
            if (comptime eq(u8, name, "process_send")) return NodeCpIpc.processSend(args);
            if (comptime eq(u8, name, "process_connected")) {
                return NodeCpIpc.processConnected(args);
            }
            if (comptime eq(u8, name, "process_disconnect")) {
                return NodeCpIpc.processDisconnect(args);
            }
            if (comptime eq(u8, name, "process_get_send")) {
                Builtins.release(args);
                if (NodeCpIpc.processHasChannel()) {
                    return Callable.make(procSendThunk, 1, 0x464b_0099, &.{});
                }
                return .undef;
            }
        }

        return null;
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (callFs(name, args)) |res| return res;
        if (callProcUtilPerf(name, args)) |res| return res;
        if (callDnsRecords(name, args)) |res| return res;
        if (callTestAndIpc(name, args)) |res| return res;
        if (comptime feat.intl) {
            if (comptime eq(u8, name, "intl_getCanonicalLocales")) {
                return IntlBuiltin.getCanonicalLocales(args);
            }
            if (comptime eq(u8, name, "intl_supportedValuesOf")) {
                return IntlBuiltin.supportedValuesOf(args);
            }
            if (comptime eq(u8, name, "intl_NumberFormat_new")) {
                return IntlBuiltin.newNumberFormat(args);
            }
            if (comptime eq(u8, name, "intl_DateTimeFormat_new")) {
                return IntlBuiltin.newDateTimeFormat(args);
            }
            if (comptime eq(u8, name, "intl_Collator_new")) {
                return IntlBuiltin.newCollator(args);
            }
            if (comptime eq(u8, name, "intl_PluralRules_new")) {
                return IntlBuiltin.newPluralRules(args);
            }
            if (comptime eq(u8, name, "intl_Segmenter_new")) {
                return IntlBuiltin.newSegmenter(args);
            }
            if (comptime eq(u8, name, "intl_RelativeTimeFormat_new")) {
                return IntlBuiltin.newRelativeTimeFormat(args);
            }
            if (comptime eq(u8, name, "intl_ListFormat_new")) {
                return IntlBuiltin.newListFormat(args);
            }
            if (comptime eq(u8, name, "intl_DisplayNames_new")) {
                return IntlBuiltin.newDisplayNames(args);
            }
        }

        if (comptime feat.ffi) {
            if (comptime eq(u8, name, "ffi_dlopen")) return NodeFfi.dlopen(args);
            if (comptime eq(u8, name, "ffi_callSymbol")) return NodeFfi.callSymbolV(args);
            if (comptime eq(u8, name, "ffi_close")) return NodeFfi.closeV(args);
        }
        if (comptime feat.sqlite) {
            if (comptime eq(u8, name, "sqlite_database_new")) {
                return NodeSqlite.newDatabaseSync(args);
            }
            if (comptime eq(u8, name, "sqlite_constants")) return NodeSqlite.constants(args);
            if (comptime eq(u8, name, "sqlite_backup")) return NodeSqliteExtra.backup(args);
        }
        if (comptime feat.brotli) {
            if (comptime eq(u8, name, "zlib_brotliCompressSync")) {
                return NodeZlibBrotli.compressSync(args);
            }
            if (comptime eq(u8, name, "zlib_brotliDecompressSync")) {
                return NodeZlibBrotli.decompressSync(args);
            }
            if (comptime feat.async_rt) {
                if (comptime eq(u8, name, "zlib_brotliCompress")) {
                    return NodeZlibBrotli.compressAsync(args);
                }
                if (comptime eq(u8, name, "zlib_brotliDecompress")) {
                    return NodeZlibBrotli.decompressAsync(args);
                }
            }

            if (comptime feat.streams) {
                if (comptime eq(u8, name, "zlib_createBrotliCompress")) {
                    return NodeZlibBrotli.createCompress(args);
                }

                if (comptime eq(u8, name, "zlib_createBrotliDecompress")) {
                    return NodeZlibBrotli.createDecompress(args);
                }
            }
        }

        if (comptime feat.mod_builtin) {
            if (NodeModuleHooks.dispatch(name, args)) |res| {
                return res;
            }
        }

        return callNetHttpCrypto(name, args);
    }
};
