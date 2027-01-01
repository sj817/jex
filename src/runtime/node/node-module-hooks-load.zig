// Native node:module hook execution, createRequire, and dynamicImport (NodeModuleHooksLoad).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Frame = _zls.Frame;
const NodeChildProcess = _zls.NodeChildProcess;
const NodeConstants = _zls.NodeConstants;
const NodeCpAsync = _zls.NodeCpAsync;
const NodeCpIpc = _zls.NodeCpIpc;
const NodeCrypto = _zls.NodeCrypto;
const NodeFs = _zls.NodeFs;
const NodeHttpsMod = _zls.NodeHttpsMod;
const NodeModuleHooks = _zls.NodeModuleHooks;
const NodeModuleHooksReq = _zls.NodeModuleHooksReq;
const NodeOs = _zls.NodeOs;
const NodePath = _zls.NodePath;
const NodeUtil = _zls.NodeUtil;
const ProcessBuiltin = _zls.ProcessBuiltin;
const ProcessExtra39 = _zls.ProcessExtra39;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeModuleHooksLoad = struct {
    const snapshotHooks = NodeModuleHooks.snapshotHooks;
    const register = NodeModuleHooks.register;
    const removeObjKey = NodeModuleHooks.removeObjKey;
    const runResolveHooks = NodeModuleHooks.runResolveHooks;
    const findExtension = NodeModuleHooks.findExtension;
    const newSourceMap = NodeModuleHooks.newSourceMap;
    const registerHooks = NodeModuleHooks.registerHooks;
    const resolveNativePath = NodeModuleHooks.resolveNativePath;
    const extractOptPaths = NodeModuleHooks.extractOptPaths;
    const getExtensions = NodeModuleHooks.getExtensions;
    const hasHook = NodeModuleHooks.hasHook;
    const max_file_bytes = NodeModuleHooks.max_file_bytes;
    const parseJsonBytes = NodeModuleHooks.parseJsonBytes;
    const Extra = NodeModuleHooks.Extra;
    const eq = std.mem.eql;
    const getCache = NodeModuleHooks.getCache;
    const resolveFilename = NodeModuleHooks.resolveFilename;
    const throwErr = NodeModuleHooks.throwErr;
    const throwNotFound = NodeModuleHooks.throwNotFound;
    pub fn guessFormat(p: []const u8) []const u8 {
        if (std.mem.endsWith(u8, p, ".json")) return "json";

        if (std.mem.endsWith(u8, p, ".node")) return "addon";

        if (std.mem.endsWith(u8, p, ".mjs")) return "module";

        if (std.mem.endsWith(u8, p, ".js") or std.mem.endsWith(u8, p, ".cjs")) return "commonjs";

        return "raw";
    }

    pub fn makeCtx(ca: V, fallback_v: V, comptime is_load: bool) V {
        if (ca.isCol() and ca.asCol().kind == .object) return ca.read();

        return Collection.make(
            false,
            &.{
                str(if (is_load) "format" else "parentURL"),
                fallback_v.read(),
                str("conditions"),
                Collection.make(true, &.{ str("node"), str("require") }),
                str("importAttributes"),
                Collection.make(false, &.{}),
            },
        );
    }

    pub fn checkHookRet(res: V, prop: []const u8) V {
        if (pending == null and res.isCol() and res.asCol().kind == .object) {
            if (res.asCol().lookup(prop)) |s| {
                if (s.isStr()) {
                    return res;
                }
            }

            res.drop();
            return throwErr(
                "TypeError",
                "ERR_INVALID_RETURN_PROPERTY_VALUE",
                "Expected string property from module hook",
            );
        }

        res.drop();

        return if (pending == null) throwErr(
            "TypeError",
            "ERR_INVALID_RETURN_VALUE",
            "Expected object to be returned from module hook",
        ) else .undef;
    }

    pub fn invokeResolveStep(
        chain: V,
        idx: usize,
        spec_v: V,
        ctx_v: V,
        base_dir_v: V,
        parent_url_v: V,
        opt_v: V,
    ) V {
        if (idx >= chain.asCol().items.len) {
            if (!spec_v.isStr()) {
                return throwErr(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"specifier\" argument must be of type string",
                );
            }

            if (NodeHttpsMod.isBuiltinName(spec_v.asStr().bytes)) return Collection.make(
                false,
                &.{
                    str("url"),
                    blk: {
                        if (std.mem.startsWith(u8, spec_v.asStr().bytes, "node:")) break :blk spec_v.read();
                        break :blk String.concat("node:", spec_v.asStr().bytes);
                    },
                    str("format"),
                    str("builtin"),
                    str("shortCircuit"),
                    boolean(true),
                },
            );
            const eff: ?[]u8 = pdir: {
                if (ctx_v.isCol() and ctx_v.asCol().kind == .object) {
                    if (ctx_v.asCol().lookup("parentURL")) |ps| {
                        if (ps.isStr() and Extra.isFileUrlStr(ps.asStr().bytes)) {
                            break :pdir Extra.dirOfFileUrl(ps.asStr().bytes);
                        }
                    }
                }

                break :pdir null;
            };
            defer if (eff) |eo| allocator.free(eo);
            const opt = extractOptPaths(opt_v) orelse return .undef;
            const base_eff = eff orelse base_dir_v.asStr().bytes;
            const hit = resolveNativePath(spec_v.asStr().bytes, base_eff, opt.paths) orelse {
                if (pending != null) return .undef;
                return throwNotFound(spec_v.asStr().bytes);
            };
            defer allocator.free(hit);
            return Collection.make(
                false,
                &.{
                    str("url"),
                    String.adopt(Extra.pathToFileUrlAlloc(hit, false)),
                    str("format"),
                    str(guessFormat(hit)),
                    str("shortCircuit"),
                    boolean(true),
                },
            );
        }

        const next_fn =
            Callable.make(
                nextResolveThunk,
                2,
                0,
                &.{
                    chain.read(),
                    num(@floatFromInt(idx + 1)),
                    base_dir_v.read(),
                    parent_url_v.read(),
                    opt_v.read(),
                },
            );

        defer next_fn.drop();

        return checkHookRet(
            chain.asCol().items[idx].asCall().call(&.{ spec_v.read(), ctx_v.read(), next_fn.read() }),
            "url",
        );
    }

    pub fn nextResolveThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        const ctx_v = makeCtx(Builtins.arg(frame.args, 1), frame.env[3], false);

        defer ctx_v.drop();

        return invokeResolveStep(
            frame.env[0],
            @intFromFloat(frame.env[1].asNum()),
            Builtins.arg(frame.args, 0),
            ctx_v,
            frame.env[2],
            frame.env[3],
            frame.env[4],
        );
    }

    pub fn invokeLoadStep(chain: V, idx: usize, url_v: V, ctx_v: V, fmt_v: V) V {
        if (idx >= chain.asCol().items.len) {
            if (!url_v.isStr()) {
                return throwErr(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"url\" argument must be of type string",
                );
            }

            if (NodeHttpsMod.isBuiltinName(url_v.asStr().bytes)) {
                return Collection.make(
                    false,
                    &.{ str("format"), str("builtin"), str("shortCircuit"), boolean(true) },
                );
            }
            if (!Extra.isFileUrlStr(url_v.asStr().bytes)) {
                return throwErr("Error", "ERR_UNSUPPORTED_ESM_URL_SCHEME", "Unsupported URL scheme");
            }
            const fp = Extra.parseFileUrl(url_v.asStr().bytes) orelse return .undef;
            defer allocator.free(fp);
            const fmt = guessFormat(fp);
            if (eq(u8, fmt, "addon")) {
                return Collection.make(
                    false,
                    &.{ str("format"), str("addon"), str("shortCircuit"), boolean(true) },
                );
            }
            const bytes =
                std.Io.Dir.cwd().readFileAlloc(global_io, fp, allocator, .limited(max_file_bytes)) catch |err|
                    return NodeFs.throwFsError(err, "open", fp);
            return Collection.make(
                false,
                &.{ str("format"), str(fmt), str("source"), String.adopt(bytes), str("shortCircuit"), boolean(true) },
            );
        }

        const next_fn =
            Callable.make(nextLoadThunk, 2, 0, &.{ chain.read(), num(@floatFromInt(idx + 1)), fmt_v.read() });

        defer next_fn.drop();

        return checkHookRet(
            chain.asCol().items[idx].asCall().call(&.{ url_v.read(), ctx_v.read(), next_fn.read() }),
            "format",
        );
    }

    pub fn nextLoadThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx_v = makeCtx(Builtins.arg(frame.args, 1), frame.env[2], true);
        defer ctx_v.drop();
        return invokeLoadStep(
            frame.env[0],
            @intFromFloat(frame.env[1].asNum()),
            Builtins.arg(frame.args, 0),
            ctx_v,
            frame.env[2],
        );
    }

    pub fn wrapFn(comptime target: anytype, arity: u16) V {
        return V.makeCall(.{ .code = struct {
            fn run(frame: Frame) V {
                return target(frame.args);
            }
        }.run, .arity = arity, .named = 0, .env = null });
    }

    pub fn makePathNs(comptime win: bool, comptime with_sub: bool) V {
        const obj =
            Collection.make(false, &.{ str("sep"), NodePath.sepStr(win), str("delimiter"), NodePath.delimStr(win) });
        inline for (.{
            .{ "join", 64 },
            .{ "resolve", 64 },
            .{ "dirname", 1 },
            .{ "basename", 2 },
            .{ "extname", 1 },
            .{ "normalize", 1 },
            .{ "isAbsolute", 1 },
            .{ "relative", 2 },
            .{ "parse", 1 },
            .{ "format", 1 },
        }) |m| CollectionOps.define(obj, str(m[0]), V.makeCall(.{ .code = struct {
            fn run(frame: Frame) V {
                return @field(NodePath, m[0])(frame.args, win);
            }
        }.run, .arity = m[1], .named = 0, .env = null }));
        if (comptime with_sub) {
            CollectionOps.define(obj, str("posix"), makePathNs(false, false));
            CollectionOps.define(obj, str("win32"), makePathNs(true, false));
        }
        return obj;
    }

    pub fn loadBuiltin(raw_name: []const u8) V {
        if (!NodeHttpsMod.isBuiltinName(raw_name)) return throwNotFound(raw_name);
        const name = if (std.mem.startsWith(
            u8,
            raw_name,
            "node:",
        )) raw_name[5..] else raw_name;
        if (eq(u8, name, "module")) {
            const obj =
                Collection.make(
                    false,
                    &.{
                        str("builtinModules"),
                        NodeHttpsMod.builtinModules(&.{}),
                        str("wrapper"),
                        Extra.wrapper(&.{}),
                        str("_extensions"),
                        getExtensions(),
                        str("_cache"),
                        getCache(),
                        str("constants"),
                        Extra.constants(&.{}),
                    },
                );
            inline for (.{
                .{ "isBuiltin", NodeHttpsMod.isBuiltin, 1 },
                .{ "findPackageJSON", Extra.findPackageJSON, 2 },
                .{ "createRequire", createRequire, 1 },
                .{ "wrap", Extra.wrap, 1 },
                .{ "_nodeModulePaths", Extra.nodeModulePaths, 1 },
                .{ "_resolveFilename", resolveFilename, 4 },
                .{ "syncBuiltinESMExports", Extra.noopUndef, 0 },
                .{ "enableCompileCache", Extra.enableCompileCache, 1 },
                .{ "getCompileCacheDir", Extra.getCompileCacheDir, 0 },
                .{ "flushCompileCache", Extra.noopUndef, 0 },
                .{ "findSourceMap", Extra.noopUndef, 1 },
                .{ "SourceMap", newSourceMap, 2 },
                .{ "stripTypeScriptTypes", Extra.stripTypeScriptTypes, 2 },
                .{ "registerHooks", registerHooks, 1 },
                .{ "register", register, 3 },
            }) |m| CollectionOps.define(obj, str(m[0]), wrapFn(m[1], m[2]));
            return obj;
        }
        if (eq(
            u8,
            name,
            "process",
        )) {
            if (comptime feat.proc_more) return ProcessExtra39.makeProcessObject(&.{});
            return Collection.make(
                false,
                &.{
                    str("platform"),
                    str(ProcessBuiltin.platformName()),
                    str("arch"),
                    str(ProcessBuiltin.archName()),
                    str("pid"),
                    ProcessBuiltin.getPid(),
                    str("version"),
                    ProcessBuiltin.getVersion(),
                    str("versions"),
                    ProcessBuiltin.getVersions(),
                    str("argv"),
                    ProcessBuiltin.getArgv(),
                    str("env"),
                    ProcessBuiltin.getEnvObject(),
                    str("cwd"),
                    wrapFn(ProcessBuiltin.cwd, 0),
                },
            );
        }

        if (eq(u8, name, "path")) return makePathNs(NodePath.native_win, true);
        if (eq(u8, name, "path/posix")) return makePathNs(false, false);
        if (eq(u8, name, "path/win32")) return makePathNs(true, false);
        if (eq(u8, name, "os")) {
            return Collection.make(
                false,
                &.{
                    str("EOL"),
                    NodeOs.eol(),
                    str("devNull"),
                    NodeOs.devNull(),
                    str("platform"),
                    wrapFn(NodeOs.platform, 0),
                    str("arch"),
                    wrapFn(NodeOs.arch, 0),
                    str("type"),
                    wrapFn(NodeOs.osType, 0),
                    str("endianness"),
                    wrapFn(NodeOs.endianness, 0),
                    str("tmpdir"),
                    wrapFn(NodeOs.tmpdir, 0),
                    str("homedir"),
                    wrapFn(NodeOs.homedir, 0),
                    str("hostname"),
                    wrapFn(NodeOs.hostname, 0),
                    str("cpus"),
                    wrapFn(NodeOs.cpus, 0),
                },
            );
        }
        if (eq(u8, name, "fs")) {
            return Collection.make(
                false,
                &.{
                    str("readFileSync"),
                    wrapFn(NodeFs.readFileSync, 2),
                    str("writeFileSync"),
                    wrapFn(NodeFs.writeFileSync, 3),
                    str("existsSync"),
                    wrapFn(NodeFs.existsSync, 1),
                    str("statSync"),
                    wrapFn(NodeFs.statSync, 1),
                    str("readdirSync"),
                    wrapFn(NodeFs.readdirSync, 2),
                    str("mkdirSync"),
                    wrapFn(NodeFs.mkdirSync, 2),
                    str("unlinkSync"),
                    wrapFn(NodeFs.unlinkSync, 1),
                    str("rmSync"),
                    wrapFn(NodeFs.rmSync, 2),
                    str("realpathSync"),
                    wrapFn(NodeFs.realpathSync, 1),
                },
            );
        }

        if (comptime feat.child_proc)
            if (eq(u8, name, "child_process")) {
                const cp =
                    Collection.make(
                        false,
                        &.{
                            str("spawn"),
                            wrapFn(NodeChildProcess.spawn, 3),
                            str("spawnSync"),
                            wrapFn(NodeChildProcess.spawnSync, 3),
                            str("exec"),
                            wrapFn(NodeCpAsync.exec, 3),
                            str("execFile"),
                            wrapFn(NodeCpAsync.execFile, 4),
                            str("execSync"),
                            wrapFn(NodeChildProcess.execSync, 2),
                            str("execFileSync"),
                            wrapFn(NodeChildProcess.execFileSync, 3),
                        },
                    );
                if (comptime feat.cp_ipc) {
                    CollectionOps.define(cp, str("fork"), wrapFn(NodeCpIpc.fork, 3));
                }
                return cp;
            };
        if (eq(u8, name, "url")) {
            return Collection.make(
                false,
                &.{
                    str("fileURLToPath"),
                    wrapFn(UrlBuiltin.fileURLToPath, 1),
                    str("pathToFileURL"),
                    wrapFn(UrlBuiltin.pathToFileURL, 1),
                },
            );
        }

        if (comptime feat.constants) {
            if (eq(u8, name, "constants")) {
                return NodeConstants.allConstants(&.{});
            }
        }
        if (comptime feat.util_web) {
            if (eq(u8, name, "util")) {
                return Collection.make(
                    false,
                    &.{
                        str("format"),
                        wrapFn(NodeUtil.format, 64),
                        str("inspect"),
                        wrapFn(NodeUtil.inspect, 2),
                        str("isDeepStrictEqual"),
                        wrapFn(NodeUtil.isDeepStrictEqual, 2),
                    },
                );
            }
        }

        if (comptime feat.crypto) {
            if (eq(u8, name, "crypto")) {
                return Collection.make(
                    false,
                    &.{
                        str("randomUUID"),
                        wrapFn(NodeCrypto.randomUUID, 0),
                        str("randomBytes"),
                        wrapFn(NodeCrypto.randomBytes, 2),
                        str("hash"),
                        wrapFn(NodeCrypto.oneShotHash, 3),
                    },
                );
            }
        }
        return throwErr(
            "Error",
            "ERR_BUILTIN_NOT_LINKED",
            "Builtin module is not statically linked in this Jex build",
        );
    }
    pub const loadViaExtension = NodeModuleHooksReq.loadViaExtension;
    pub const execLoadHookResult = NodeModuleHooksReq.execLoadHookResult;
    pub const reqCallThunk = NodeModuleHooksReq.reqCallThunk;
    pub const reqResolveThunk = NodeModuleHooksReq.reqResolveThunk;
    pub const reqResolvePathsThunk = NodeModuleHooksReq.reqResolvePathsThunk;
    pub const parseRequireBase = NodeModuleHooksReq.parseRequireBase;
    pub const createRequire = NodeModuleHooksReq.createRequire;
    pub const dynamicImport = NodeModuleHooksReq.dynamicImport;
    pub const dispatch = NodeModuleHooksReq.dispatch;
};
