// Native node:module hook execution, createRequire, and dynamicImport (NodeModuleHooksLoad).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeFs = _zls.NodeFs;
const NodeHttpsMod = _zls.NodeHttpsMod;
const NodeModuleExtra = _zls.NodeModuleExtra;
const NodeModuleHooksLoad = _zls.NodeModuleHooksLoad;
const ProcessBuiltin = _zls.ProcessBuiltin;
const PromiseComb = _zls.PromiseComb;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeModuleHooksReq = struct {
    const Extra = NodeModuleExtra;
    const getCache = NodeModuleHooksLoad.getCache;
    const getExtensions = NodeModuleHooksLoad.getExtensions;
    const parseJsonBytes = NodeModuleHooksLoad.parseJsonBytes;
    const hasHook = NodeModuleHooksLoad.hasHook;
    const findExtension = NodeModuleHooksLoad.findExtension;
    const resolveNativePath = NodeModuleHooksLoad.resolveNativePath;
    const registerHooks = NodeModuleHooksLoad.registerHooks;
    const removeObjKey = NodeModuleHooksLoad.removeObjKey;
    const throwNotFound = NodeModuleHooksLoad.throwNotFound;
    const runResolveHooks = NodeModuleHooksLoad.runResolveHooks;
    const newSourceMap = NodeModuleHooksLoad.newSourceMap;
    const makeCtx = NodeModuleHooksLoad.makeCtx;
    const snapshotHooks = NodeModuleHooksLoad.snapshotHooks;
    const findSourceMap = NodeModuleHooksLoad.findSourceMap;
    const syncBuiltinESMExports = NodeModuleHooksLoad.syncBuiltinESMExports;
    const stripTypeScriptTypes = NodeModuleHooksLoad.stripTypeScriptTypes;
    const flushCompileCache = NodeModuleHooksLoad.flushCompileCache;
    const findPackageJSON = NodeModuleHooksLoad.findPackageJSON;
    const max_file_bytes = NodeModuleHooksLoad.max_file_bytes;

    const eq = std.mem.eql;

    const throwErr = NodeModuleHooksLoad.throwErr;
    const resolveFilename = NodeModuleHooksLoad.resolveFilename;
    const guessFormat = NodeModuleHooksLoad.guessFormat;
    const invokeResolveStep = NodeModuleHooksLoad.invokeResolveStep;
    const invokeLoadStep = NodeModuleHooksLoad.invokeLoadStep;
    const loadBuiltin = NodeModuleHooksLoad.loadBuiltin;

    const wrapFn = NodeModuleHooksLoad.wrapFn;

    const makePathNs = NodeModuleHooksLoad.makePathNs;

    pub fn loadViaExtension(filename: []const u8) V {
        const cache_v = getCache();

        defer cache_v.drop();

        if (cache_v.asCol().lookup(filename)) |ex| {
            if (ex.isCol() and ex.asCol().kind == .object) {
                if (ex.asCol().lookup("exports")) |es| {
                    return es.read();
                }
            }
        }
        const f_v = RtHelpers.makeStr(filename);
        const dir = Extra.dirnameSlice(filename);
        const mod =
            Extra.makeModuleObj(
                f_v.read(),
                RtHelpers.makeStr(dir),
                f_v,
                .nil,
                Extra.nodeModulePathsFrom(dir),
            );

        defer mod.drop();
        CollectionOps.define(cache_v, RtHelpers.makeStr(filename), mod.read());
        const exts_v = getExtensions();
        defer exts_v.drop();
        const handler = findExtension(exts_v.asCol(), filename, true) orelse {
            removeObjKey(cache_v.asCol(), filename);
            return throwErr("Error", "ERR_UNSUPPORTED_DYNAMIC_JS", "No extension handler available");
        };

        defer handler.drop();
        handler.asCall().call(&.{ mod.read(), RtHelpers.makeStr(filename) }).drop();
        if (pending != null) {
            removeObjKey(cache_v.asCol(), filename);
            return .undef;
        }
        CollectionOps.define(mod, str("loaded"), boolean(true));
        if (mod.asCol().lookup("exports")) |es| return es.read();
        return .undef;
    }

    pub fn execLoadHookResult(url_s: []const u8, file_path: ?[]const u8, load_res: V) V {
        const fmt = load_res.asCol().lookup("format").?.asStr().bytes;
        if (eq(u8, fmt, "builtin")) return loadBuiltin(url_s);
        if (eq(u8, fmt, "addon")) {
            if (file_path) |fp| return loadViaExtension(fp);
            return throwErr(
                "Error",
                "ERR_DLOPEN_FAILED",
                "Addon requires a file path",
            );
        }

        if (eq(u8, fmt, "json")) {
            const src: V = blk: {
                if (load_res.asCol().lookup("source")) |ss| break :blk ss.*;
                break :blk V.undef;
            };
            if (src.isStr()) return parseJsonBytes(src.asStr().bytes);
            if (src.isCol() and src.asCol().kind == .bytes) {
                return parseJsonBytes(src.asCol().data.bytes.?.slice());
            }
            if (file_path) |fp| return loadViaExtension(fp);
            return throwErr(
                "TypeError",
                "ERR_INVALID_RETURN_PROPERTY_VALUE",
                "Expected JSON source string or Buffer",
            );
        }

        if (eq(u8, fmt, "raw")) {
            if (file_path) |fp| {
                const exts_v = getExtensions();
                defer exts_v.drop();
                if (findExtension(exts_v.asCol(), fp, false)) |h| {
                    h.drop();
                    return loadViaExtension(fp);
                }
            }
        }

        if (eq(u8, fmt, "raw") or eq(u8, fmt, "commonjs") or eq(u8, fmt, "module") or eq(
            u8,
            fmt,
            "commonjs-typescript",
        ) or eq(u8, fmt, "module-typescript")) {
            return throwErr(
                "Error",
                "ERR_UNSUPPORTED_DYNAMIC_JS",
                "Dynamic JS execution is not supported in Jex AOT mode",
            );
        }
        if (load_res.asCol().lookup("source")) |ss| {
            if (!ss.isUndef()) {
                return ss.read();
            }
        }

        if (file_path) |fp| return loadViaExtension(fp);
        return .undef;
    }

    pub fn reqCallThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const spec_v = Builtins.arg(frame.args, 0);
        if (!spec_v.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"id\" argument must be of type string",
            );
        }
        if (!hasHook(true) and !hasHook(false)) {
            if (NodeHttpsMod.isBuiltinName(spec_v.asStr().bytes)) {
                return loadBuiltin(spec_v.asStr().bytes);
            }
            const hit = resolveNativePath(spec_v.asStr().bytes, frame.env[0].asStr().bytes, null) orelse {
                if (pending != null) return .undef;
                return throwNotFound(spec_v.asStr().bytes);
            };
            defer allocator.free(hit);
            return loadViaExtension(hit);
        }
        const res = runResolveHooks(spec_v, frame.env[0], frame.env[1], .undef);

        defer res.drop();
        if (pending != null) return .undef;
        const url_s = res.asCol().lookup("url").?.asStr().bytes;
        const fmt_v: V = if (res.asCol().lookup("format")) |fs| fs.* else .undef;
        const fp_owned: ?[]u8 =
            blk: {
                if (Extra.isFileUrlStr(url_s)) {
                    break :blk Extra.parseFileUrl(url_s) orelse return .undef;
                }
                break :blk null;
            };
        defer if (fp_owned) |fp| allocator.free(fp);
        if (hasHook(false)) {
            const lchain = snapshotHooks(false);
            defer lchain.drop();
            const lctx = makeCtx(.undef, fmt_v, true);
            defer lctx.drop();
            const uv = RtHelpers.makeStr(url_s);
            defer uv.drop();
            const lres = invokeLoadStep(lchain, 0, uv, lctx, fmt_v);
            defer lres.drop();
            if (pending != null) return .undef;
            return execLoadHookResult(
                url_s,
                fp_owned,
                lres,
            );
        }

        if (NodeHttpsMod.isBuiltinName(url_s)) return loadBuiltin(url_s);
        if (fp_owned) |fp| return loadViaExtension(fp);
        return throwNotFound(spec_v.asStr().bytes);
    }

    pub fn reqResolveThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return resolveFilename(&.{
            Builtins.arg(frame.args, 0).read(),
            frame.env[0].read(),
            boolean(false),
            Builtins.arg(frame.args, 1).read(),
        });
    }

    pub fn reqResolvePathsThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const spec_v = Builtins.arg(frame.args, 0);
        if (!spec_v.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"request\" argument must be of type string",
            );
        }
        if (NodeHttpsMod.isBuiltinName(spec_v.asStr().bytes)) return .nil;
        if (Extra.isRelSpecifier(spec_v.asStr().bytes)) return Collection.make(
            true,
            &.{frame.env[0].read()},
        );
        return Extra.nodeModulePathsFrom(frame.env[0].asStr().bytes);
    }

    pub fn parseRequireBase(arg0: V) ?struct { base_dir: []u8, parent_url: []u8 } {
        const uh = Extra.urlHrefAlloc(arg0);
        defer if (uh) |h| allocator.free(h);
        var owned_fp: ?[]u8 = null;
        defer if (owned_fp) |fp| allocator.free(fp);
        const fu: ?[]const u8 = fu_blk: {
            if (uh) |h| break :fu_blk h;
            if (arg0.isStr() and Extra.isFileUrlStr(arg0.asStr().bytes)) {
                break :fu_blk arg0.asStr().bytes;
            }
            break :fu_blk null;
        };
        const raw_p: []const u8 = if (fu) |raw_u| blk: {
            owned_fp = Extra.parseFileUrl(raw_u) orelse return null;
            break :blk owned_fp.?;
        } else if (arg0.isStr() and !Extra.hasUrlScheme(arg0.asStr().bytes) and
            Extra.isAbsPath(arg0.asStr().bytes)) arg0.asStr().bytes else {
            _ = throwErr(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'filename' must be a file URL object, file URL string, or absolute path string",
            );
            return null;
        };
        const norm = Extra.normalizeAbsPath(raw_p);
        const is_d = Extra.refersToDir(raw_p) or Extra.statKind(norm) == .directory;
        const purl = Extra.pathToFileUrlAlloc(norm, is_d);
        return .{ .base_dir = Extra.dirOfNormalized(norm, is_d), .parent_url = purl };
    }

    pub fn createRequire(args: []const V) V {
        defer Builtins.release(args);
        if (!use_arc) fail("runtime createRequire requires ARC");
        const base = parseRequireBase(Builtins.arg(args, 0)) orelse return .undef;
        const bd_v = String.adopt(base.base_dir);
        const req = Callable.make(reqCallThunk, 1, 0, &.{ bd_v.read(), String.adopt(base.parent_url) });
        const res_fn = Callable.make(reqResolveThunk, 2, 0, &.{bd_v.read()});
        CallableProps.setProp(res_fn, str("paths"), Callable.make(reqResolvePathsThunk, 1, 0, &.{bd_v}));
        CallableProps.setProp(req, str("resolve"), res_fn);
        CallableProps.setProp(req, str("cache"), getCache());
        CallableProps.setProp(req, str("extensions"), getExtensions());
        CallableProps.setProp(req, str("main"), .undef);
        return req;
    }

    pub fn dynamicImport(args: []const V) V {
        defer Builtins.release(args);
        if (comptime !use_arc or !feat.async_rt) fail("Promise and async require ARC");
        const arg0 = Builtins.arg(args, 0);
        const url_href = Extra.urlHrefAlloc(arg0);
        defer if (url_href) |h| allocator.free(h);
        var buf: [64]u8 = undefined;
        const spec: []const u8 = sp_blk: {
            if (url_href) |h| break :sp_blk h;
            if (arg0.isStr()) break :sp_blk arg0.asStr().bytes;
            if (arg0.isUndef() or arg0.isNil()) {
                _ = throwErr(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"specifier\" argument must be of type string or URL",
                );
                return PromiseComb.reject(&.{Flow.caught()});
            }
            break :sp_blk Builtins.asText(arg0, &buf);
        };

        if (NodeHttpsMod.isBuiltinName(spec)) {
            const b = loadBuiltin(spec);
            if (pending != null) {
                b.drop();
                return PromiseComb.reject(&.{Flow.caught()});
            }
            return PromiseComb.resolve(&.{b});
        }

        if (std.mem.endsWith(u8, spec, ".json")) {
            const fp_owned: ?[]u8 =
                if (Extra.isFileUrlStr(spec)) (Extra.parseFileUrl(spec) orelse
                    return PromiseComb.reject(&.{Flow.caught()})) else null;
            defer if (fp_owned) |fp| allocator.free(fp);
            const fp = fp_owned orelse spec;
            const bytes =
                std.Io.Dir.cwd().readFileAlloc(global_io, fp, allocator, .limited(max_file_bytes)) catch |err|
                    {
                        _ = NodeFs.throwFsError(err, "open", fp);
                        return PromiseComb.reject(&.{Flow.caught()});
                    };
            defer allocator.free(bytes);
            const parsed = parseJsonBytes(bytes);
            if (pending != null) {
                parsed.drop();
                return PromiseComb.reject(&.{Flow.caught()});
            }
            const ns = Collection.make(false, &.{ str("default"), parsed });
            defer ns.drop();
            return PromiseComb.resolve(&.{ns.read()});
        }
        _ = throwErr(
            "Error",
            "ERR_UNSUPPORTED_DYNAMIC_JS",
            "Dynamic JS execution is not supported in Jex AOT mode",
        );

        return PromiseComb.reject(&.{Flow.caught()});
    }

    fn enableCompileCache(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        var req_dir: ?[]const u8 = null;
        if (a0.isStr()) {
            if (a0.asStr().bytes.len > 0) req_dir = a0.asStr().bytes;
        } else if (a0.isCol() and a0.asCol().kind == .object) {
            if (a0.asCol().lookup("directory")) |ds| {
                if (!ds.isUndef()) {
                    if (!ds.isStr()) {
                        return Extra.throwErr(
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.directory\" property must be of type string",
                        );
                    }
                    if (ds.asStr().bytes.len > 0) req_dir = ds.asStr().bytes;
                }
            }
            if (a0.asCol().lookup("portable")) |ps| {
                if (!ps.isUndef() and !ps.isBool()) {
                    return Extra.throwErr(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.portable\" property must be of type boolean",
                    );
                }
            }
        } else if (!a0.isUndef()) {
            return Extra.throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"cacheDir\" argument must be of type string or an instance of Object",
            );
        }

        if (Extra.compile_cache_enabled) {
            return Collection.make(false, &.{
                str("status"),    num(2),
                str("directory"), RtHelpers.makeStr(Extra.compile_cache_dir orelse ""),
            });
        }
        const env = ProcessBuiltin.envMap();
        const tmp_root = if (Extra.native_win)
            (env.get("TEMP") orelse env.get("TMP") orelse "C:\\Windows\\Temp")
        else
            (env.get("TMPDIR") orelse env.get("TMP") orelse env.get("TEMP") orelse "/tmp");
        const target = if (req_dir) |rd|
            Extra.normalizeAbsPath(rd)
        else
            Extra.joinParts(&.{ tmp_root, "jex-compile-cache" });
        std.Io.Dir.cwd().createDirPath(global_io, target) catch {
            allocator.free(target);
            return Collection.make(false, &.{
                str("status"),  num(0),
                str("message"), str("Failed to create compile cache directory"),
            });
        };
        Extra.compile_cache_dir = target;
        Extra.compile_cache_enabled = true;
        return Collection.make(false, &.{
            str("status"),    num(1),
            str("directory"), RtHelpers.makeStr(target),
        });
    }

    fn getCompileCacheDir(args: []const V) V {
        defer Builtins.release(args);
        if (Extra.compile_cache_enabled) {
            if (Extra.compile_cache_dir) |d| {
                return RtHelpers.makeStr(d);
            }
            return .undef;
        }
        return .undef;
    }

    fn register(args: []const V) V {
        defer Builtins.release(args);
        const spec = Builtins.arg(args, 0);
        if (!spec.isStr() and !(spec.isCol() and spec.asCol().kind == .url)) {
            return Extra.throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"specifier\" argument must be of type string or an instance of URL",
            );
        }
        const pa = Builtins.arg(args, 1);
        if (!pa.isUndef()) {
            if (!pa.isStr() and !(pa.isCol() and (pa.asCol().kind == .url or pa.asCol().kind == .object))) {
                return Extra.throwErr(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"parentURL\" argument must be of type string or an instance of URL",
                );
            }
            if (pa.isStr() and !Extra.hasUrlScheme(pa.asStr().bytes)) {
                return Extra.throwErr("TypeError", "ERR_INVALID_URL", "Invalid URL");
            }
        }
        const opt = Builtins.arg(args, 2);
        if (!opt.isUndef() and (!opt.isCol() or opt.asCol().kind != .object)) {
            return Extra.throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        return .undef;
    }

    pub fn dispatch(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "mod_extensions") or eq(u8, name, "mod_cache")) {
            Builtins.release(args);
            return if (comptime eq(
                u8,
                name,
                "mod_extensions",
            )) getExtensions() else getCache();
        }
        inline for (.{
            .{ "mod_findPackageJSON", Extra.findPackageJSON },
            .{ "mod_module_new", Extra.newModule },
            .{ "mod_wrapper", Extra.wrapper },
            .{ "mod_wrap", Extra.wrap },
            .{ "mod_nodeModulePaths", Extra.nodeModulePaths },
            .{ "mod_syncBuiltinESMExports", Extra.noopUndef },
            .{ "mod_constants", Extra.constants },
            .{ "mod_enableCompileCache", Extra.enableCompileCache },
            .{ "mod_getCompileCacheDir", Extra.getCompileCacheDir },
            .{ "mod_flushCompileCache", Extra.noopUndef },
            .{ "mod_stripTypeScriptTypes", Extra.stripTypeScriptTypes },
            .{ "mod_resolveFilename", resolveFilename },
            .{ "mod_createRequire", createRequire },
            .{ "mod_registerHooks", registerHooks },
            .{ "mod_register", register },
            .{ "mod_sourcemap_new", newSourceMap },
            .{ "mod_findSourceMap", Extra.noopUndef },
            .{ "mod_dynamic_import", dynamicImport },
        }) |row| {
            if (comptime eq(u8, name, row[0])) return row[1](args);
        }
        return null;
    }
};
