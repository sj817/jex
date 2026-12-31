// Built-in call dispatcher for process, node:os, node:path, node:fs and node:fs/promises.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AbortBuiltin = _zls.AbortBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const ConsoleExtra = _zls.ConsoleExtra;
const CryptoDhObj = _zls.CryptoDhObj;
const CryptoEcdhObj = _zls.CryptoEcdhObj;
const CryptoPrime = _zls.CryptoPrime;
const FetchBuiltin = _zls.FetchBuiltin;
const FsDirObj = _zls.FsDirObj;
const FsFdTable = _zls.FsFdTable;
const FsFileHandleObj = _zls.FsFileHandleObj;
const HeadersBuiltin = _zls.HeadersBuiltin;
const HttpValidation = _zls.HttpValidation;
const MimeTypeObj = _zls.MimeTypeObj;
const NodeAssert = _zls.NodeAssert;
const NodeAssertExtra = _zls.NodeAssertExtra;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoAsync = _zls.NodeCryptoAsync;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoSign = _zls.NodeCryptoSign;
const NodeDispatch39 = _zls.NodeDispatch39;
const NodeDispatchExtra = _zls.NodeDispatchExtra;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtra = _zls.NodeEventsExtra;
const NodeFs = _zls.NodeFs;
const NodeFs37 = _zls.NodeFs37;
const NodeFsCb = _zls.NodeFsCb;
const NodeFsExtra = _zls.NodeFsExtra;
const NodeFsHigh = _zls.NodeFsHigh;
const NodeFsWatch = _zls.NodeFsWatch;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeOs = _zls.NodeOs;
const NodeOsExtra = _zls.NodeOsExtra;
const NodeParseArgs = _zls.NodeParseArgs;
const NodePath = _zls.NodePath;
const NodeQuerystring = _zls.NodeQuerystring;
const NodeUtil = _zls.NodeUtil;
const NodeUtilExtra = _zls.NodeUtilExtra;
const NodeUtilMore = _zls.NodeUtilMore;
const ObjectUrlRegistry = _zls.ObjectUrlRegistry;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const ProcessMore = _zls.ProcessMore;
const RequestBuiltin = _zls.RequestBuiltin;
const ResponseBuiltin = _zls.ResponseBuiltin;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlExtra = _zls.UrlExtra;
const UrlParamsBuiltin = _zls.UrlParamsBuiltin;
const UrlPatternOps = _zls.UrlPatternOps;
const UtilAborted = _zls.UtilAborted;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const WebExtras = _zls.WebExtras;
const WebGlobals = _zls.WebGlobals;
const X509CertObj = _zls.X509CertObj;
const fail = _zls.fail;
const str = _zls.str;
// @jex-zls:end
pub const NodeDispatch = struct {
    const eq = std.mem.eql;

    fn callProcessOs(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "process_argv")) {
            Builtins.release(args);
            return ProcessBuiltin.getArgv();
        }
        if (comptime eq(u8, name, "process_env")) {
            Builtins.release(args);
            return ProcessBuiltin.getEnvObject();
        }
        if (comptime eq(u8, name, "process_env_get")) return ProcessBuiltin.envGet(args);
        if (comptime eq(u8, name, "process_env_set")) return ProcessBuiltin.envSet(args);
        if (comptime eq(u8, name, "process_platform")) {
            Builtins.release(args);
            return str(ProcessBuiltin.platformName());
        }
        if (comptime eq(u8, name, "process_arch")) {
            Builtins.release(args);
            return str(ProcessBuiltin.archName());
        }
        if (comptime eq(u8, name, "process_pid")) {
            Builtins.release(args);
            return ProcessBuiltin.getPid();
        }
        if (comptime eq(u8, name, "process_version")) {
            Builtins.release(args);
            return ProcessBuiltin.getVersion();
        }
        if (comptime eq(u8, name, "process_versions")) {
            Builtins.release(args);
            return ProcessBuiltin.getVersions();
        }
        if (comptime eq(u8, name, "process_execPath")) {
            Builtins.release(args);
            return ProcessBuiltin.getExecPath();
        }
        if (comptime eq(u8, name, "process_title")) {
            Builtins.release(args);
            return ProcessBuiltin.getTitle();
        }
        if (comptime eq(u8, name, "process_cwd")) return ProcessBuiltin.cwd(args);
        if (comptime eq(u8, name, "process_chdir")) return ProcessBuiltin.chdir(args);
        if (comptime eq(u8, name, "process_exit")) return ProcessBuiltin.exit(args);
        if (comptime eq(u8, name, "process_nextTick")) return ProcessBuiltin.nextTick(args);
        if (comptime eq(u8, name, "process_uptime")) return ProcessBuiltin.uptime(args);
        if (comptime eq(u8, name, "process_hrtime")) return ProcessBuiltin.hrtime(args);
        if (comptime eq(u8, name, "process_memoryUsage")) return ProcessBuiltin.memoryUsage(args);
        if (comptime eq(u8, name, "process_get_exitCode")) {
            Builtins.release(args);
            return ProcessExtra.getExitCode();
        }
        if (comptime eq(u8, name, "process_set_exitCode")) return ProcessExtra.setExitCode(args);
        if (comptime eq(u8, name, "process_cpuUsage")) return ProcessExtra.cpuUsage(args);
        if (comptime eq(u8, name, "process_resourceUsage")) return ProcessExtra.resourceUsage(args);
        if (comptime eq(u8, name, "process_stdin_isTTY")) {
            Builtins.release(args);
            return ProcessExtra.stdIsTty(0);
        }
        if (comptime eq(u8, name, "process_stdout_isTTY")) {
            Builtins.release(args);
            return ProcessExtra.stdIsTty(1);
        }
        if (comptime eq(u8, name, "process_stderr_isTTY")) {
            Builtins.release(args);
            return ProcessExtra.stdIsTty(2);
        }
        if (comptime eq(u8, name, "process_stdout_write")) return ProcessBuiltin.writeStream(args, false);
        if (comptime eq(u8, name, "process_stderr_write")) return ProcessBuiltin.writeStream(args, true);
        if (comptime feat.events) if (ProcessEvents.call(name, args)) |res| return res;
        if (comptime feat.proc_more) if (ProcessMore.call(name, args)) |res| return res;
        if (comptime feat.fs_os) {
            if (comptime eq(u8, name, "os_EOL")) {
                Builtins.release(args);
                return NodeOs.eol();
            }
            if (comptime eq(u8, name, "os_devNull")) {
                Builtins.release(args);
                return NodeOs.devNull();
            }
            if (comptime eq(u8, name, "os_platform")) return NodeOs.platform(args);
            if (comptime eq(u8, name, "os_arch")) return NodeOs.arch(args);
            if (comptime eq(u8, name, "os_type")) return NodeOs.osType(args);
            if (comptime eq(u8, name, "os_endianness")) return NodeOs.endianness(args);
            if (comptime eq(u8, name, "os_tmpdir")) return NodeOs.tmpdir(args);
            if (comptime eq(u8, name, "os_homedir")) return NodeOs.homedir(args);
            if (comptime eq(u8, name, "os_hostname")) return NodeOs.hostname(args);
            if (comptime eq(u8, name, "os_availableParallelism")) return NodeOs.availableParallelism(args);
            if (comptime eq(u8, name, "os_cpus")) return NodeOs.cpus(args);
            if (comptime eq(u8, name, "os_totalmem")) return NodeOs.totalmem(args);
            if (comptime eq(u8, name, "os_freemem")) return NodeOs.freemem(args);
            if (comptime eq(u8, name, "os_uptime")) return NodeOs.uptime(args);
            if (comptime eq(u8, name, "os_release")) return NodeOs.release(args);
            if (comptime eq(u8, name, "os_version")) return NodeOs.version(args);
            if (comptime eq(u8, name, "os_machine")) return NodeOs.machine(args);
            if (comptime eq(u8, name, "os_loadavg")) return NodeOs.loadavg(args);
            if (comptime eq(u8, name, "os_userInfo")) return NodeOs.userInfo(args);
            if (comptime eq(u8, name, "os_networkInterfaces")) return NodeOsExtra.networkInterfaces(args);
            if (comptime eq(u8, name, "os_getPriority")) return NodeOsExtra.getPriority(args);
            if (comptime eq(u8, name, "os_setPriority")) return NodeOsExtra.setPriority(args);
        }
        return null;
    }

    fn callPathMode(comptime suffix: []const u8, comptime win: bool, args: []const V) ?V {
        if (comptime !feat.fs_os) return null;
        if (comptime eq(u8, suffix, "sep")) {
            Builtins.release(args);
            return NodePath.sepStr(win);
        }
        if (comptime eq(u8, suffix, "delimiter")) {
            Builtins.release(args);
            return NodePath.delimStr(win);
        }
        if (comptime eq(u8, suffix, "isAbsolute")) return NodePath.isAbsolute(args, win);
        if (comptime eq(u8, suffix, "normalize")) return NodePath.normalize(args, win);
        if (comptime eq(u8, suffix, "join")) return NodePath.join(args, win);
        if (comptime eq(u8, suffix, "resolve")) return NodePath.resolve(args, win);
        if (comptime eq(u8, suffix, "dirname")) return NodePath.dirname(args, win);
        if (comptime eq(u8, suffix, "basename")) return NodePath.basename(args, win);
        if (comptime eq(u8, suffix, "extname")) return NodePath.extname(args, win);
        if (comptime eq(u8, suffix, "parse")) return NodePath.parse(args, win);
        if (comptime eq(u8, suffix, "format")) return NodePath.format(args, win);
        if (comptime eq(u8, suffix, "relative")) return NodePath.relative(args, win);
        if (comptime eq(u8, suffix, "toNamespacedPath")) return NodePath.toNamespacedPath(args, win);
        if (comptime eq(u8, suffix, "matchesGlob")) return NodePath.matchesGlob(args, win);
        return null;
    }

    fn callFsExtended(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "fs_openSync")) return FsFdTable.openSync(args);
        if (comptime eq(u8, name, "fs_closeSync")) return FsFdTable.closeSync(args);
        if (comptime eq(u8, name, "fs_readSync")) return FsFdTable.readSync(args);
        if (comptime eq(u8, name, "fs_writeSync")) return FsFdTable.writeSync(args);
        if (comptime eq(u8, name, "fs_readvSync")) return NodeFs37.readvSync(args);
        if (comptime eq(u8, name, "fs_writevSync")) return NodeFs37.writevSync(args);
        if (comptime eq(u8, name, "fs_mkdtempDisposableSync")) return NodeFs37.mkdtempDisposableSync(args);
        if (comptime eq(u8, name, "fs_fstatSync")) return FsFdTable.fstatSync(args);
        if (comptime eq(u8, name, "fs_fsyncSync")) return FsFdTable.fsyncSync(args);
        if (comptime eq(u8, name, "fs_ftruncateSync")) return FsFdTable.ftruncateSync(args);
        if (comptime eq(u8, name, "fs_futimesSync")) return FsFdTable.futimesSync(args);
        if (comptime eq(u8, name, "fs_opendirSync")) return FsDirObj.opendirSync(args);
        if (comptime eq(u8, name, "fs_cpSync")) return NodeFsHigh.cpSync(args);
        if (comptime eq(u8, name, "fs_globSync")) return NodeFsHigh.globSync(args);
        if (comptime eq(u8, name, "fs_linkSync")) return NodeFsHigh.linkSync(args);
        if (comptime eq(u8, name, "fs_statfsSync")) return NodeFsHigh.statfsSync(args);
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "fs_watch")) return NodeFsWatch.watchSync(args);
            if (comptime eq(u8, name, "fsp_watch")) return NodeFsWatch.watchPromise(args);
            if (comptime eq(u8, name, "fs_watchFile")) return NodeFs37.watchFile(args);
            if (comptime eq(u8, name, "fs_unwatchFile")) return NodeFs37.unwatchFile(args);
            if (comptime eq(u8, name, "fs_openAsBlob")) return NodeFs37.openAsBlob(args);
            if (comptime eq(u8, name, "fsp_mkdtempDisposable")) return NodeFs37.fspMkdtempDisposable(args);
            if (comptime eq(u8, name, "fsp_open")) return FsFileHandleObj.fspOpen(args);
            if (comptime eq(u8, name, "fsp_opendir")) return FsDirObj.fspOpendir(args);
            if (comptime eq(u8, name, "fsp_cp")) return NodeFs.wrapAsync(NodeFsHigh.cpSync(args));
            if (comptime eq(u8, name, "fsp_glob")) return NodeFs.wrapAsync(NodeFsHigh.globSync(args));
            if (comptime eq(u8, name, "fsp_link")) return NodeFs.wrapAsync(NodeFsHigh.linkSync(args));
            if (comptime eq(u8, name, "fsp_statfs")) return NodeFs.wrapAsync(NodeFsHigh.statfsSync(args));
        }
        return null;
    }

    fn callFs(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.fs_os) return null;
        if (comptime feat.async_rt) if (NodeFsCb.call(name, args)) |res| return res;
        if (callFsExtended(name, args)) |res| return res;
        if (comptime eq(u8, name, "fs_readFileSync")) return NodeFs.readFileSync(args);
        if (comptime eq(u8, name, "fs_writeFileSync")) return NodeFs.writeFileSync(args);
        if (comptime eq(u8, name, "fs_appendFileSync")) return NodeFs.appendFileSync(args);
        if (comptime eq(u8, name, "fs_existsSync")) return NodeFs.existsSync(args);
        if (comptime eq(u8, name, "fs_accessSync")) return NodeFs.accessSync(args);
        if (comptime eq(u8, name, "fs_statSync")) return NodeFs.statSync(args);
        if (comptime eq(u8, name, "fs_lstatSync")) return NodeFs.lstatSync(args);
        if (comptime eq(u8, name, "fs_readdirSync")) return NodeFs.readdirSync(args);
        if (comptime eq(u8, name, "fs_mkdirSync")) return NodeFs.mkdirSync(args);
        if (comptime eq(u8, name, "fs_mkdtempSync")) return NodeFsExtra.mkdtempSync(args);
        if (comptime eq(u8, name, "fs_unlinkSync")) return NodeFs.unlinkSync(args);
        if (comptime eq(u8, name, "fs_rmdirSync")) return NodeFs.rmdirSync(args);
        if (comptime eq(u8, name, "fs_rmSync")) return NodeFs.rmSync(args);
        if (comptime eq(u8, name, "fs_renameSync")) return NodeFs.renameSync(args);
        if (comptime eq(u8, name, "fs_copyFileSync")) return NodeFs.copyFileSync(args);
        if (comptime eq(u8, name, "fs_realpathSync")) return NodeFs.realpathSync(args);
        if (comptime eq(u8, name, "fs_symlinkSync")) return NodeFsExtra.symlinkSync(args);
        if (comptime eq(u8, name, "fs_readlinkSync")) return NodeFsExtra.readlinkSync(args);
        if (comptime eq(u8, name, "fs_truncateSync")) return NodeFsExtra.truncateSync(args);
        if (comptime eq(u8, name, "fs_chmodSync")) return NodeFsExtra.chmodSync(args);
        if (comptime eq(u8, name, "fs_utimesSync")) return NodeFsExtra.utimesSync(args);
        if (comptime feat.async_rt) {
            if (comptime eq(u8, name, "fsp_readFile")) return NodeFs37.fspReadFile(args);
            if (comptime eq(u8, name, "fsp_writeFile")) return NodeFs37.fspWriteFile(args);
            if (comptime eq(u8, name, "fsp_appendFile")) return NodeFs.wrapAsync(NodeFs.appendFileSync(args));
            if (comptime eq(u8, name, "fsp_access")) return NodeFs.wrapAsync(NodeFs.accessSync(args));
            if (comptime eq(u8, name, "fsp_stat")) return NodeFs37.fspStat(args, true);
            if (comptime eq(u8, name, "fsp_lstat")) return NodeFs37.fspStat(args, false);
            if (comptime eq(u8, name, "fsp_readdir")) return NodeFs.wrapAsync(NodeFs.readdirSync(args));
            if (comptime eq(u8, name, "fsp_mkdir")) return NodeFs.wrapAsync(NodeFs.mkdirSync(args));
            if (comptime eq(u8, name, "fsp_mkdtemp")) return NodeFs.wrapAsync(NodeFsExtra.mkdtempSync(args));
            if (comptime eq(u8, name, "fsp_unlink")) return NodeFs.wrapAsync(NodeFs.unlinkSync(args));
            if (comptime eq(u8, name, "fsp_rmdir")) return NodeFs.wrapAsync(NodeFs.rmdirSync(args));
            if (comptime eq(u8, name, "fsp_rm")) return NodeFs.wrapAsync(NodeFs.rmSync(args));
            if (comptime eq(u8, name, "fsp_rename")) return NodeFs.wrapAsync(NodeFs.renameSync(args));
            if (comptime eq(u8, name, "fsp_copyFile")) return NodeFs.wrapAsync(NodeFs.copyFileSync(args));
            if (comptime eq(u8, name, "fsp_realpath")) return NodeFs.wrapAsync(NodeFs.realpathSync(args));
            if (comptime eq(u8, name, "fsp_symlink")) return NodeFs.wrapAsync(NodeFsExtra.symlinkSync(args));
            if (comptime eq(u8, name, "fsp_readlink")) return NodeFs.wrapAsync(NodeFsExtra.readlinkSync(args));
            if (comptime eq(u8, name, "fsp_truncate")) return NodeFs.wrapAsync(NodeFsExtra.truncateSync(args));
            if (comptime eq(u8, name, "fsp_chmod")) return NodeFs.wrapAsync(NodeFsExtra.chmodSync(args));
            if (comptime eq(u8, name, "fsp_utimes")) return NodeFs.wrapAsync(NodeFsExtra.utimesSync(args));
        }
        return null;
    }

    fn callUrlCrypto(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.url) {
            if (comptime eq(u8, name, "url_new")) return UrlBuiltin.create(args);
            if (comptime eq(u8, name, "url_canParse")) return UrlBuiltin.canParse(args);
            if (comptime eq(u8, name, "url_parse")) return UrlBuiltin.parseStatic(args);
            if (comptime eq(u8, name, "url_createObjectURL")) return ObjectUrlRegistry.createObjectURL(args);
            if (comptime eq(u8, name, "url_revokeObjectURL")) return ObjectUrlRegistry.revokeObjectURL(args);
            if (comptime eq(u8, name, "url_pattern_new")) return UrlPatternOps.create(args);
            if (comptime eq(u8, name, "url_domainToASCII")) return UrlExtra.domainToASCII(args);
            if (comptime eq(u8, name, "url_domainToUnicode")) return UrlExtra.domainToUnicode(args);
            if (comptime eq(u8, name, "url_format")) return UrlExtra.format(args);
            if (comptime eq(u8, name, "url_urlToHttpOptions")) return UrlExtra.urlToHttpOptions(args);
            if (comptime eq(u8, name, "url_parse_legacy")) return UrlExtra.parseLegacy(args);
            if (comptime eq(u8, name, "url_resolve_legacy")) return UrlExtra.resolveLegacy(args);
            if (comptime eq(u8, name, "url_legacy_new")) return UrlExtra.newLegacyUrl(args);
            if (comptime feat.fs_os) {
                if (comptime eq(u8, name, "url_fileURLToPath")) return UrlBuiltin.fileURLToPath(args);
                if (comptime eq(u8, name, "url_fileURLToPathBuffer")) return UrlExtra.fileURLToPathBuffer(args);
                if (comptime eq(u8, name, "url_pathToFileURL")) return UrlBuiltin.pathToFileURL(args);
            }
            if (comptime eq(u8, name, "urlparams_new")) return UrlParamsBuiltin.create(args);
        }
        if (comptime feat.binary) {
            if (comptime eq(u8, name, "text_encoder_new")) return TextCodecBuiltin.encoderNew(args);
            if (comptime eq(u8, name, "text_decoder_new")) return TextCodecBuiltin.decoderNew(args);
        }
        if (comptime feat.crypto) {
            if (comptime eq(u8, name, "crypto_createHash")) return NodeCrypto.createHash(args);
            if (comptime eq(u8, name, "crypto_createHmac")) return NodeCrypto.createHmac(args);
            if (comptime eq(u8, name, "crypto_createCipheriv")) return NodeCryptoCipher.createCipheriv(args, false);
            if (comptime eq(u8, name, "crypto_createDecipheriv")) return NodeCryptoCipher.createCipheriv(args, true);
            if (comptime eq(u8, name, "crypto_hash")) return NodeCrypto.oneShotHash(args);
            if (comptime eq(u8, name, "crypto_randomBytes")) return if (comptime feat.async_rt) NodeCryptoAsync.randomBytesMaybeAsync(args) else NodeCrypto.randomBytes(args);
            if (comptime eq(u8, name, "crypto_randomInt")) return NodeCrypto.randomInt(args);
            if (comptime eq(u8, name, "crypto_randomUUID")) return NodeCrypto.randomUUID(args);
            if (comptime eq(u8, name, "crypto_timingSafeEqual")) return NodeCrypto.timingSafeEqual(args);
            if (comptime eq(u8, name, "crypto_pbkdf2Sync")) return NodeCrypto.pbkdf2Sync(args);
            if (comptime eq(u8, name, "crypto_scryptSync")) return NodeCryptoCipher.scryptSync(args);
            if (comptime eq(u8, name, "crypto_hkdfSync")) return NodeCryptoCipher.hkdfSync(args);
            if (comptime eq(u8, name, "crypto_argon2Sync")) return NodeCryptoAsync.argon2Sync(args);
            if (comptime eq(u8, name, "crypto_getHashes")) return NodeCrypto.getHashes(args);
            if (comptime eq(u8, name, "crypto_getCiphers")) return NodeCryptoCipher.getCiphers(args);
            if (comptime feat.async_rt) {
                if (comptime eq(u8, name, "crypto_pbkdf2")) return NodeCryptoAsync.pbkdf2(args);
                if (comptime eq(u8, name, "crypto_scrypt")) return NodeCryptoAsync.scrypt(args);
                if (comptime eq(u8, name, "crypto_hkdf")) return NodeCryptoAsync.hkdf(args);
                if (comptime eq(u8, name, "crypto_argon2")) return NodeCryptoAsync.argon2(args);
                if (comptime eq(u8, name, "crypto_randomFill")) return NodeCryptoAsync.randomFill(args);
            }
        }
        if (comptime feat.crypto_asym) {
            if (comptime eq(u8, name, "crypto_generateKeyPairSync")) return NodeCryptoAsym.generateKeyPairSync(args);
            if (comptime eq(u8, name, "crypto_generateKeySync")) return NodeCryptoSign.generateKeySync(args);
            if (comptime eq(u8, name, "crypto_createSecretKey")) return NodeCryptoSign.createSecretKey(args);
            if (comptime eq(u8, name, "crypto_createPublicKey")) return NodeCryptoAsym.createPublicKey(args);
            if (comptime eq(u8, name, "crypto_createPrivateKey")) return NodeCryptoAsym.createPrivateKey(args);
            if (comptime eq(u8, name, "crypto_createSign")) return NodeCryptoSign.createSign(args);
            if (comptime eq(u8, name, "crypto_createVerify")) return NodeCryptoSign.createVerify(args);
            if (comptime eq(u8, name, "crypto_randomFillSync")) return NodeCryptoSign.randomFillSync(args);
            if (comptime eq(u8, name, "crypto_getCurves")) return NodeCryptoSign.getCurves(args);
            if (comptime eq(u8, name, "crypto_sign")) return NodeCryptoAsym.signOneShot(args);
            if (comptime eq(u8, name, "crypto_verify")) return NodeCryptoAsym.verifyOneShot(args);
            if (comptime eq(u8, name, "crypto_createECDH")) return CryptoEcdhObj.create(args);
            if (comptime eq(u8, name, "crypto_ecdh_convertKey")) return CryptoEcdhObj.convertKey(args);
            if (comptime eq(u8, name, "crypto_createDiffieHellman")) return CryptoDhObj.createDiffieHellman(args);
            if (comptime eq(u8, name, "crypto_getDiffieHellman")) return CryptoDhObj.getDiffieHellman(args);
            if (comptime eq(u8, name, "crypto_generatePrimeSync")) return CryptoPrime.generatePrimeSync(args);
            if (comptime eq(u8, name, "crypto_checkPrimeSync")) return CryptoPrime.checkPrimeSync(args);
            if (comptime eq(u8, name, "crypto_keyObject_from")) return CryptoPrime.keyObjectFrom(args);
            if (comptime eq(u8, name, "crypto_x509_new")) return X509CertObj.create(args);
            if (comptime feat.async_rt) {
                if (comptime eq(u8, name, "crypto_generateKey")) return NodeCryptoAsync.generateKey(args);
                if (comptime eq(u8, name, "crypto_generateKeyPair")) return NodeCryptoAsync.generateKeyPair(args);
                if (comptime eq(u8, name, "crypto_generatePrime")) return NodeCryptoAsync.generatePrime(args);
                if (comptime eq(u8, name, "crypto_checkPrime")) return NodeCryptoAsync.checkPrime(args);
            }
        }
        return null;
    }

    fn callHttp(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.http_web) {
            if (comptime eq(u8, name, "headers_new")) return HeadersBuiltin.create(args);
            if (comptime eq(u8, name, "request_new")) return RequestBuiltin.create(args);
            if (comptime eq(u8, name, "response_new")) return ResponseBuiltin.create(args);
            if (comptime eq(u8, name, "response_json")) return ResponseBuiltin.jsonStatic(args);
            if (comptime eq(u8, name, "response_redirect")) return ResponseBuiltin.redirectStatic(args);
            if (comptime eq(u8, name, "response_error")) return ResponseBuiltin.errorStatic(args);
        }
        if (comptime feat.fetch) {
            if (comptime eq(u8, name, "global_fetch")) return FetchBuiltin.fetch(args);
        }
        if (comptime feat.http_node) {
            if (comptime eq(u8, name, "http_STATUS_CODES")) {
                Builtins.release(args);
                return NodeHttpClient.statusCodes();
            }
            if (comptime eq(u8, name, "http_METHODS")) {
                Builtins.release(args);
                return NodeHttpClient.methodsList();
            }
            if (comptime eq(u8, name, "http_maxHeaderSize")) return HttpValidation.maxHeaderSize(args);
            if (comptime eq(u8, name, "http_validateHeaderName")) return HttpValidation.validateHeaderName(args);
            if (comptime eq(u8, name, "http_validateHeaderValue")) return HttpValidation.validateHeaderValue(args);
            if (comptime eq(u8, name, "http_createServer")) return NodeHttpServer.createServer(args);
            if (comptime eq(u8, name, "http_request")) return NodeHttpClient.request(args, false);
            if (comptime eq(u8, name, "http_get")) return NodeHttpClient.request(args, true);
        }
        return null;
    }

    fn callEventsGlobals(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.events) {
            if (comptime eq(u8, name, "events_emitter_new")) return NodeEvents.emitterNew(args);
            if (comptime eq(u8, name, "events_emitter_proto")) return NodeEventsExtra.emitterProto(args);
            if (comptime eq(u8, name, "events_once")) return NodeEvents.onceStatic(args);
            if (comptime eq(u8, name, "events_on")) return NodeEventsExtra.onAsync(args);
            if (comptime eq(u8, name, "events_getEventListeners")) return NodeEventsExtra.getEventListeners(args);
            if (comptime eq(u8, name, "events_setMaxListeners")) return NodeEventsExtra.setMaxListeners(args);
            if (comptime eq(u8, name, "events_getMaxListeners")) return NodeEventsExtra.getMaxListeners(args);
            if (comptime eq(u8, name, "events_listenerCount_static")) return NodeEventsExtra.listenerCountStatic(args);
            if (comptime eq(u8, name, "events_defaultMaxListeners")) return NodeEventsExtra.getDefaultMaxListeners(args);
            if (comptime eq(u8, name, "events_errorMonitor")) return NodeEventsExtra.errorMonitor(args);
            if (comptime eq(u8, name, "events_captureRejectionSymbol")) return NodeEventsExtra.captureRejectionSymbol(args);
            if (comptime eq(u8, name, "events_captureRejections")) return NodeEventsExtra.captureRejectionsVal(args);
            if (comptime eq(u8, name, "events_addAbortListener")) return NodeEventsExtra.addAbortListener(args);
            if (comptime eq(u8, name, "event_new")) return WebEventsBuiltin.eventNew(args, false);
            if (comptime eq(u8, name, "custom_event_new")) return WebEventsBuiltin.eventNew(args, true);
            if (comptime eq(u8, name, "message_event_new")) return WebExtras.messageEventNew(args);
            if (comptime eq(u8, name, "close_event_new")) return WebExtras.closeEventNew(args);
            if (comptime eq(u8, name, "event_target_new")) return WebEventsBuiltin.targetNew(args);
            if (comptime eq(u8, name, "abort_controller_new")) return AbortBuiltin.controllerNew(args);
            if (comptime eq(u8, name, "abortsignal_abort")) return AbortBuiltin.signalAbortStatic(args);
            if (comptime eq(u8, name, "abortsignal_timeout")) return AbortBuiltin.signalTimeoutStatic(args);
            if (comptime eq(u8, name, "abortsignal_any")) return AbortBuiltin.signalAnyStatic(args);
        }
        if (comptime feat.util_web) {
            if (comptime feat.crypto) if (comptime eq(u8, name, "crypto_getRandomValues")) return WebGlobals.getRandomValues(args);
            if (comptime eq(u8, name, "global_encodeURI")) return WebGlobals.encodeUri(args, false);
            if (comptime eq(u8, name, "global_decodeURI")) return WebGlobals.decodeUri(args, false);
            if (comptime eq(u8, name, "global_encodeURIComponent")) return WebGlobals.encodeUri(args, true);
            if (comptime eq(u8, name, "global_decodeURIComponent")) return WebGlobals.decodeUri(args, true);
            if (comptime eq(u8, name, "global_atob")) return WebGlobals.atob(args);
            if (comptime eq(u8, name, "global_btoa")) return WebGlobals.btoa(args);
            if (comptime eq(u8, name, "global_structuredClone")) return WebGlobals.structuredClone(args);
            if (comptime feat.url) {
                if (comptime eq(u8, name, "qs_parse")) return NodeQuerystring.parse(args);
                if (comptime eq(u8, name, "qs_stringify")) return NodeQuerystring.stringify(args);
                if (comptime eq(u8, name, "qs_escape")) return NodeQuerystring.escape(args);
                if (comptime eq(u8, name, "qs_unescape")) return NodeQuerystring.unescape(args);
            }
            if (comptime eq(u8, name, "console_error") or eq(u8, name, "console_warn")) return WebGlobals.consoleLog(args, true);
            if (comptime eq(u8, name, "console_log") or eq(u8, name, "console_info") or eq(u8, name, "console_debug")) return WebGlobals.consoleLog(args, false);
            if (comptime eq(u8, name, "console_assert")) return WebGlobals.consoleAssert(args);
            if (comptime eq(u8, name, "console_dir")) return WebGlobals.consoleDir(args);
            if (comptime eq(u8, name, "console_time")) return WebGlobals.consoleTime(args);
            if (comptime eq(u8, name, "console_timeLog")) return WebGlobals.consoleTimeLog(args);
            if (comptime eq(u8, name, "console_timeEnd")) return WebGlobals.consoleTimeEnd(args);
            if (comptime eq(u8, name, "console_count")) return ConsoleExtra.globalCount(args);
            if (comptime eq(u8, name, "console_countReset")) return ConsoleExtra.globalCountReset(args);
            if (comptime eq(u8, name, "console_group") or eq(u8, name, "console_groupCollapsed")) return ConsoleExtra.globalGroup(args);
            if (comptime eq(u8, name, "console_groupEnd")) return ConsoleExtra.globalGroupEnd(args);
            if (comptime eq(u8, name, "console_table")) return ConsoleExtra.globalTable(args);
            if (comptime eq(u8, name, "console_clear")) return ConsoleExtra.globalClear(args);
            if (comptime eq(u8, name, "console_trace")) return ConsoleExtra.globalTrace(args);
            if (comptime eq(u8, name, "console_dirxml")) return ConsoleExtra.globalDirxml(args);
        }
        return null;
    }

    fn callUtilAssert(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.util_web) return null;
        if (comptime eq(u8, name, "util_format")) return NodeUtil.format(args);
        if (comptime eq(u8, name, "util_inspect")) return NodeUtil.inspect(args);
        if (comptime eq(u8, name, "util_isDeepStrictEqual")) return NodeUtil.isDeepStrictEqual(args);
        if (comptime eq(u8, name, "util_stripVT")) return NodeUtil.stripVT(args);
        if (comptime eq(u8, name, "util_styleText")) return NodeUtilExtra.styleText(args);
        if (comptime eq(u8, name, "util_deprecate")) return NodeUtilExtra.deprecate(args);
        if (comptime eq(u8, name, "util_debuglog")) return NodeUtilMore.debuglog(args);
        if (comptime eq(u8, name, "util_getSystemErrorName")) return NodeUtilExtra.getSystemErrorName(args);
        if (comptime eq(u8, name, "util_getSystemErrorMessage")) return NodeUtilMore.getSystemErrorMessage(args);
        if (comptime eq(u8, name, "util_getSystemErrorMap")) return NodeUtilMore.getSystemErrorMap(args);
        if (comptime eq(u8, name, "util_formatWithOptions")) return NodeUtilMore.formatWithOptions(args);
        if (comptime eq(u8, name, "util_toUSVString")) return NodeUtilMore.toUSVString(args);
        if (comptime eq(u8, name, "util_parseEnv")) return NodeUtilMore.parseEnv(args);
        if (comptime eq(u8, name, "util_mimetype_new")) return MimeTypeObj.create(args);
        if (comptime eq(u8, name, "util_parseArgs")) return NodeParseArgs.parseArgs(args);
        if (comptime eq(u8, name, "util_promisify")) return NodeUtil.promisify(args);
        if (comptime eq(u8, name, "util_callbackify")) return NodeUtil.callbackify(args);
        if (comptime eq(u8, name, "util_aborted")) return UtilAborted.aborted(args);
        if (comptime eq(u8, name, "util_transferableAbortSignal")) return UtilAborted.transferableAbortSignal(args);
        if (comptime eq(u8, name, "util_transferableAbortController")) return UtilAborted.transferableAbortController(args);
        if (comptime std.mem.startsWith(u8, name, "util_types_")) return NodeUtil.typeCheck(name[11..], args);
        if (comptime eq(u8, name, "assert_ok")) return NodeAssert.ok(args);
        if (comptime eq(u8, name, "assert_equal")) return NodeAssert.equal(args, false, false);
        if (comptime eq(u8, name, "assert_notEqual")) return NodeAssert.equal(args, false, true);
        if (comptime eq(u8, name, "assert_strictEqual")) return NodeAssert.equal(args, true, false);
        if (comptime eq(u8, name, "assert_notStrictEqual")) return NodeAssert.equal(args, true, true);
        if (comptime eq(u8, name, "assert_deepEqual")) return NodeAssert.deep(args, false, false);
        if (comptime eq(u8, name, "assert_notDeepEqual")) return NodeAssert.deep(args, false, true);
        if (comptime eq(u8, name, "assert_deepStrictEqual")) return NodeAssert.deep(args, true, false);
        if (comptime eq(u8, name, "assert_notDeepStrictEqual")) return NodeAssert.deep(args, true, true);
        if (comptime eq(u8, name, "assert_partialDeepStrictEqual")) return NodeAssertExtra.partialDeepStrictEqual(args);
        if (comptime eq(u8, name, "assert_throws")) return NodeAssert.throwsCheck(args, true);
        if (comptime eq(u8, name, "assert_doesNotThrow")) return NodeAssert.throwsCheck(args, false);
        if (comptime eq(u8, name, "assert_rejects")) return NodeAssert.rejectsCheck(args, true);
        if (comptime eq(u8, name, "assert_doesNotReject")) return NodeAssert.rejectsCheck(args, false);
        if (comptime eq(u8, name, "assert_match")) return NodeAssert.matchCheck(args, true);
        if (comptime eq(u8, name, "assert_doesNotMatch")) return NodeAssert.matchCheck(args, false);
        if (comptime eq(u8, name, "assert_fail")) return NodeAssert.failCall(args);
        if (comptime eq(u8, name, "assert_ifError")) return NodeAssert.ifError(args);
        if (comptime eq(u8, name, "assert_error_new")) return NodeAssertExtra.createAssertionError(args);
        return null;
    }

    fn readExtended(self: *Collection) ?V {
        return switch (self.kind) {
            .headers => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.headers, 0, self.id);
                copy.data = .{ .headers = self.data.headers.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .http_request => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.http_request, 0, self.id);
                copy.data = .{ .http_request = self.data.http_request.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .http_response => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.http_response, 0, self.id);
                copy.data = .{ .http_response = self.data.http_response.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .web_event => if (comptime feat.events) blk: {
                const copy = Collection.create(.web_event, 0, self.id);
                copy.data = .{ .web_event = self.data.web_event.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .abort_signal => if (comptime feat.events) blk: {
                const copy = Collection.create(.abort_signal, 0, self.id);
                copy.data = .{ .abort_signal = self.data.abort_signal.?.clone() };
                break :blk .{ .collection = copy };
            } else unreachable,
            .http_server, .http_incoming, .http_server_res, .http_client_req => fail("node:http requires ARC"),
            .event_emitter, .event_target, .abort_controller => fail("events and AbortController require ARC"),
            else => NodeDispatchExtra.readExtended(self),
        };
    }

    fn dropExtended(self: *Collection) void {
        switch (self.kind) {
            .headers => if (comptime feat.http_web) if (self.data.headers) |h| h.deinit(),
            .http_request => if (comptime feat.http_web) if (self.data.http_request) |r| r.deinit(),
            .http_response => if (comptime feat.http_web) if (self.data.http_response) |r| r.deinit(),
            .http_server => if (comptime feat.http_node) if (self.data.http_server) |s| s.deinit(),
            .http_incoming => if (comptime feat.http_node) if (self.data.http_incoming) |inc| inc.deinit(),
            .http_server_res => if (comptime feat.http_node) if (self.data.http_server_res) |res| res.deinit(),
            .http_client_req => if (comptime feat.http_node) if (self.data.http_client_req) |req| req.deinit(),
            .event_emitter => if (comptime feat.events) if (self.data.event_emitter) |e| e.deinit(),
            .web_event => if (comptime feat.events) if (self.data.web_event) |ev| ev.deinit(),
            .event_target => if (comptime feat.events) if (self.data.event_target) |t| t.deinit(),
            .abort_signal => if (comptime feat.events) if (self.data.abort_signal) |s| s.deinit(),
            .abort_controller => if (comptime feat.events) if (self.data.abort_controller) |c| c.deinit(),
            else => NodeDispatchExtra.dropExtended(self),
        }
    }

    fn getExtendedProperty(self: *Collection, name: []const u8) ?V {
        return switch (self.kind) {
            .headers => if (comptime feat.http_web) HeadersBuiltin.getProperty(self.data.headers.?, name) else unreachable,
            .http_request => if (comptime feat.http_web) RequestBuiltin.getProperty(self.data.http_request.?, name) else unreachable,
            .http_response => if (comptime feat.http_web) ResponseBuiltin.getProperty(self.data.http_response.?, name) else unreachable,
            .http_server => if (comptime feat.http_node) NodeHttpServer.serverGetProperty(self.data.http_server.?, name) else unreachable,
            .http_incoming => if (comptime feat.http_node) NodeHttpServer.incomingGetProperty(self.data.http_incoming.?, name) else unreachable,
            .http_server_res => if (comptime feat.http_node) NodeHttpServer.resGetProperty(self.data.http_server_res.?, name) else unreachable,
            .http_client_req => if (comptime feat.http_node) NodeHttpClient.reqGetProperty(self.data.http_client_req.?, name) else unreachable,
            .event_emitter => if (comptime feat.events) NodeEvents.emitterGetProperty(self.data.event_emitter.?, name) else unreachable,
            .web_event => if (comptime feat.events) WebEventsBuiltin.eventGetProperty(self.data.web_event.?, name) else unreachable,
            .event_target => if (comptime feat.events) WebEventsBuiltin.targetGetProperty(self.data.event_target.?, name) else unreachable,
            .abort_signal => if (comptime feat.events) AbortBuiltin.signalGetProperty(self.data.abort_signal.?, name) else unreachable,
            .abort_controller => if (comptime feat.events) AbortBuiltin.controllerGetProperty(self.data.abort_controller.?, name) else unreachable,
            else => NodeDispatchExtra.getExtendedProperty(self, name),
        };
    }

    fn reachesExtended(self: *Collection, target: *Collection) bool {
        return switch (self.kind) {
            .http_request => if (comptime feat.http_web) if (self.data.http_request) |r| r.reaches(target) else false else false,
            .http_response => if (comptime feat.http_web) if (self.data.http_response) |r| r.reaches(target) else false else false,
            .http_server => if (comptime feat.http_node) if (self.data.http_server) |s| s.reaches(target) else false else false,
            .http_incoming => if (comptime feat.http_node) if (self.data.http_incoming) |inc| inc.reaches(target) else false else false,
            .http_client_req => if (comptime feat.http_node) if (self.data.http_client_req) |req| req.reaches(target) else false else false,
            .event_emitter => if (comptime feat.events) if (self.data.event_emitter) |e| e.reaches(target) else false else false,
            .web_event => if (comptime feat.events) if (self.data.web_event) |ev| ev.reaches(target) else false else false,
            .event_target => if (comptime feat.events) if (self.data.event_target) |t| t.reaches(target) else false else false,
            .abort_signal => if (comptime feat.events) if (self.data.abort_signal) |s| s.reaches(target) else false else false,
            .abort_controller => if (comptime feat.events) if (self.data.abort_controller) |c| c.reaches(target) else false else false,
            else => NodeDispatchExtra.reachesExtended(self, target),
        };
    }

    const node_methods = .{
        .{ .headers, feat.http_web, HeadersBuiltin, "method", "|append|delete|entries|forEach|get|getSetCookie|has|keys|set|values|" },
        .{ .http_request, feat.http_web, RequestBuiltin, "method", "|arrayBuffer|blob|bytes|clone|formData|json|text|" },
        .{ .http_response, feat.http_web, ResponseBuiltin, "method", "|arrayBuffer|blob|bytes|clone|formData|json|text|" },
        .{ .http_server, feat.http_node, NodeHttpServer, "serverMethod", "|addListener|address|close|listen|off|on|once|removeListener|" },
        .{ .http_incoming, feat.http_node, NodeHttpServer, "incomingMethod", "|addListener|destroy|emit|listenerCount|listeners|off|on|once|pause|pipe|prependListener|prependOnceListener|removeAllListeners|removeListener|resume|setEncoding|unpipe|" },
        .{ .http_server_res, feat.http_node, NodeHttpServer, "resMethod", "|addListener|destroy|emit|end|flushHeaders|getHeader|getHeaderNames|getHeaders|hasHeader|listenerCount|listeners|off|on|once|prependListener|prependOnceListener|removeAllListeners|removeHeader|removeListener|setHeader|write|writeHead|" },
        .{ .http_client_req, feat.http_node, NodeHttpClient, "reqMethod", "|abort|addListener|destroy|emit|end|flushHeaders|getHeader|getHeaders|hasHeader|off|on|once|removeAllListeners|removeHeader|removeListener|setHeader|write|" },
        .{ .event_emitter, feat.events, NodeEvents, "emitterMethod", "|addListener|emit|eventNames|getMaxListeners|listenerCount|listeners|off|on|once|prependListener|prependOnceListener|rawListeners|removeAllListeners|removeListener|setMaxListeners|" },
        .{ .web_event, feat.events, WebEventsBuiltin, "eventMethod", "|preventDefault|stopImmediatePropagation|stopPropagation|" },
        .{ .event_target, feat.events, WebEventsBuiltin, "targetMethod", "|addEventListener|dispatchEvent|removeEventListener|" },
        .{ .abort_signal, feat.events, AbortBuiltin, "signalMethod", "|addEventListener|removeEventListener|throwIfAborted|" },
        .{ .abort_controller, feat.events, AbortBuiltin, "controllerMethod", "|abort|" },
    };

    fn hasExtendedMethod(comptime name: []const u8) bool {
        inline for (node_methods) |sp| if (comptime sp[1] and Builtins.inList(sp[4], name)) return true;
        return comptime if (@hasDecl(NodeDispatchExtra, "hasExtendedMethod")) NodeDispatchExtra.hasExtendedMethod(name) else false;
    }

    fn extendedMethod(comptime name: []const u8, base: V, args: []const V) V {
        const k = base.collection.kind;
        inline for (node_methods) |sp| {
            if (comptime sp[1] and Builtins.inList(sp[4], name)) {
                if (k == sp[0]) return @field(sp[2], sp[3])(name, base, args);
            }
        }
        if (comptime if (@hasDecl(NodeDispatchExtra, "hasExtendedMethod")) NodeDispatchExtra.hasExtendedMethod(name) else false) {
            return NodeDispatchExtra.extendedMethod(name, base, args);
        }
        Builtins.failMethod();
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (callProcessOs(name, args)) |res| return res;
        if (callUrlCrypto(name, args)) |res| return res;
        if (callHttp(name, args)) |res| return res;
        if (callEventsGlobals(name, args)) |res| return res;
        if (callUtilAssert(name, args)) |res| return res;
        if (NodeDispatchExtra.call(name, args)) |res| return res;
        if (NodeDispatch39.call(name, args)) |res| return res;
        if (comptime feat.fs_os) {
            if (comptime std.mem.startsWith(u8, name, "path_"))
                return callPathMode(name[5..], NodePath.native_win, args);
            if (comptime std.mem.startsWith(u8, name, "posix_"))
                return callPathMode(name[6..], false, args);
            if (comptime std.mem.startsWith(u8, name, "win32_"))
                return callPathMode(name[6..], true, args);
        }
        return callFs(name, args);
    }
};
