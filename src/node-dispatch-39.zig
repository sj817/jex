// Stage 11 (alpha.39) builtin dispatcher for FS, Process, Util, PerfHooks, HTTP Agent, Net, WorkerThreads, and Crypto ML-KEM.
const NodeDispatch39 = struct {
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
        if (comptime feat.proc_more) {
            if (comptime eq(u8, name, "process_loadEnvFile")) return ProcessExtra39.loadEnvFile(args);
            if (comptime eq(u8, name, "process_kill")) return ProcessExtra39.kill(args);
            if (comptime eq(u8, name, "process_umask")) return ProcessExtra39.umask(args);
            if (comptime eq(u8, name, "process_abort")) return ProcessExtra39.abort(args);
            if (comptime eq(u8, name, "process_getActiveResourcesInfo")) return ProcessExtra39.getActiveResourcesInfo(args);
            if (comptime eq(u8, name, "process_setUncaughtExceptionCaptureCallback")) return ProcessExtra39.setUncaughtExceptionCaptureCallback(args);
            if (comptime eq(u8, name, "process_hasUncaughtExceptionCaptureCallback")) return ProcessExtra39.hasUncaughtExceptionCaptureCallback(args);
            if (comptime eq(u8, name, "process_allowedNodeEnvironmentFlags")) return ProcessExtra39.allowedNodeEnvironmentFlags(args);
        }
        if (comptime feat.util_web) {
            if (comptime eq(u8, name, "util_isArray")) return NodeUtil39.isArray(args);
            if (comptime eq(u8, name, "util_inherits")) return NodeUtil39.inherits(args);
            if (comptime eq(u8, name, "util_convertProcessSignalToExitCode")) return NodeUtil39.convertProcessSignalToExitCode(args);
            if (comptime eq(u8, name, "util_diff")) return NodeUtil39.diff(args);
            if (comptime eq(u8, name, "util_markPromiseAsHandled")) return NodeUtil39.markPromiseAsHandled(args);
            if (comptime eq(u8, name, "util_debounce")) return NodeUtil39.debounce(args);
            if (comptime eq(u8, name, "util_throttle")) return NodeUtil39.throttle(args);
        }
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "perf_eventLoopUtilization")) return PerfHist.eventLoopUtilization(args);
            if (comptime eq(u8, name, "perf_timerify")) return PerfHist.timerify(args);
            if (comptime eq(u8, name, "perf_createHistogram")) return PerfHist.createHistogram(args);
            if (comptime eq(u8, name, "perf_monitorEventLoopDelay")) return PerfHist.monitorEventLoopDelay(args);
        }
        return null;
    }

    fn callNetHttpCrypto(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.http_node) {
            if (comptime eq(u8, name, "http_agent_new")) return NodeHttpAgent.newAgent(false, args);
            if (comptime eq(u8, name, "https_agent_new")) return NodeHttpAgent.newAgent(true, args);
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
            if (comptime eq(u8, name, "net_getDefaultAutoSelectFamily")) return NodeNetWt39.getDefaultAutoSelectFamily(args);
            if (comptime eq(u8, name, "net_setDefaultAutoSelectFamily")) return NodeNetWt39.setDefaultAutoSelectFamily(args);
            if (comptime eq(u8, name, "net_getDefaultAutoSelectFamilyAttemptTimeout")) return NodeNetWt39.getDefaultAutoSelectFamilyAttemptTimeout(args);
            if (comptime eq(u8, name, "net_setDefaultAutoSelectFamilyAttemptTimeout")) return NodeNetWt39.setDefaultAutoSelectFamilyAttemptTimeout(args);
            if (comptime eq(u8, name, "wt_getEnvironmentData")) return NodeNetWt39.getEnvironmentData(args);
            if (comptime eq(u8, name, "wt_setEnvironmentData")) return NodeNetWt39.setEnvironmentData(args);
            if (comptime eq(u8, name, "wt_receiveMessageOnPort")) return NodeNetWt39.receiveMessageOnPort(args);
            if (comptime eq(u8, name, "wt_markAsUncloneable")) return NodeNetWt39.markAsUncloneable(args);
            if (comptime eq(u8, name, "wt_markAsUntransferable")) return NodeNetWt39.markAsUntransferable(args);
            if (comptime eq(u8, name, "wt_isMarkedAsUntransferable")) return NodeNetWt39.isMarkedAsUntransferable(args);
        }
        if (comptime feat.crypto or feat.crypto_asym) {
            if (comptime eq(u8, name, "crypto_randomUUIDv7")) return NodeCryptoMlKem.randomUUIDv7(args);
            if (comptime eq(u8, name, "crypto_getCipherInfo")) return NodeCryptoMlKem.getCipherInfo(args);
            if (comptime eq(u8, name, "crypto_getFips")) return NodeCryptoMlKem.getFips(args);
            if (comptime eq(u8, name, "crypto_setFips")) return NodeCryptoMlKem.setFips(args);
            if (comptime eq(u8, name, "crypto_secureHeapUsed")) return NodeCryptoMlKem.secureHeapUsed(args);
            if (comptime eq(u8, name, "crypto_encapsulate")) return NodeCryptoMlKem.encapsulate(args);
            if (comptime eq(u8, name, "crypto_decapsulate")) return NodeCryptoMlKem.decapsulate(args);
        }
        return null;
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (callFs(name, args)) |res| return res;
        if (callProcUtilPerf(name, args)) |res| return res;
        return callNetHttpCrypto(name, args);
    }
};
