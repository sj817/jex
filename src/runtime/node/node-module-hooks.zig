// Native node:module resolution, extensions, and register/registerHooks state.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Frame = _zls.Frame;
const JsonBuiltin = _zls.JsonBuiltin;
const NodeFs = _zls.NodeFs;
const NodeHttpsMod = _zls.NodeHttpsMod;
const NodeModuleExtra = _zls.NodeModuleExtra;
const NodeModuleHooksLoad = _zls.NodeModuleHooksLoad;
const NodeModuleHooksReq = _zls.NodeModuleHooksReq;
const NodeNapi = _zls.NodeNapi;
const NodePath = _zls.NodePath;
const NodeSourceMap = _zls.NodeSourceMap;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeModuleHooks = struct {
    const eq = std.mem.eql;
    const throwErr = RtHelpers.throwCodeError;
    const Extra = NodeModuleExtra;
    const max_file_bytes: usize = 64 * 1024 * 1024;

    const HookEntry = struct { id: u64, resolve_fn: V, load_fn: V };
    const newSourceMap = NodeSourceMap.newSourceMap;

    var extensions_obj: V = .undef;
    var cache_obj: V = .undef;
    var hooks: std.ArrayList(HookEntry) = .empty;
    var next_hook_id: u64 = 1;

    fn cleanup() void {
        extensions_obj.drop();
        extensions_obj = .undef;
        cache_obj.drop();
        cache_obj = .undef;
        var saved = hooks;
        hooks = .empty;
        for (saved.items) |h| {
            h.resolve_fn.drop();
            h.load_fn.drop();
        }
        saved.deinit(allocator);
        next_hook_id = 1;
        Extra.cleanup();
    }

    fn throwNotFound(spec: []const u8) V {
        const msg = std.fmt.allocPrint(allocator, "Cannot find module '{s}'", .{spec}) catch
            @panic("out of memory");
        const val =
            Collection.make(
                false,
                &.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str("MODULE_NOT_FOUND") },
            );
        val.asCol().is_error = true;
        pending = val;
        return .undef;
    }

    fn parseJsonBytes(raw: []const u8) V {
        return JsonBuiltin.parse(&.{RtHelpers.makeStr(if (std.mem.startsWith(
            u8,
            raw,
            "\xEF\xBB\xBF",
        )) raw[3..] else raw)});
    }

    fn extJsThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return throwErr(
            "Error",
            "ERR_UNSUPPORTED_DYNAMIC_JS",
            "Dynamic JS execution is not supported in Jex AOT mode",
        );
    }

    fn extJsonThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const mod = Builtins.arg(frame.args, 0);
        const file_v = Builtins.arg(frame.args, 1);
        if (!file_v.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"filename\" argument must be of type string",
            );
        }
        const bytes =
            std.Io.Dir.cwd().readFileAlloc(
                global_io,
                file_v.asStr().bytes,
                allocator,
                .limited(max_file_bytes),
            ) catch |err| return NodeFs.throwFsError(err, "open", file_v.asStr().bytes);
        defer allocator.free(bytes);
        const parsed = parseJsonBytes(bytes);
        if (pending != null or !mod.isCol() or
            mod.asCol().kind != .object) parsed.drop() else CollectionOps.define(
            mod,
            str("exports"),
            parsed,
        );
        return .undef;
    }

    fn extNodeThunk(frame: Frame) V {
        if (comptime @hasDecl(feat, "napi")) {
            if (comptime feat.napi) {
                return NodeNapi.dlopen(frame.args);
            }
        }
        Builtins.release(frame.args);
        return throwErr("Error", "ERR_DLOPEN_FAILED", "Native addon (.node) loading requires N-API support");
    }

    fn getExtensions() V {
        if (!use_arc or extensions_obj.isUndef()) {
            const obj =
                Collection.make(
                    false,
                    &.{
                        str(".js"),
                        V.makeCall(.{ .code = extJsThunk, .arity = 2, .named = 0, .env = null }),
                        str(".json"),
                        V.makeCall(.{ .code = extJsonThunk, .arity = 2, .named = 0, .env = null }),
                        str(".node"),
                        V.makeCall(.{ .code = extNodeThunk, .arity = 2, .named = 0, .env = null }),
                    },
                );
            if (!use_arc) return obj;
            extensions_obj = obj;
        }
        return extensions_obj.read();
    }

    fn getCache() V {
        if (!use_arc) return Collection.make(false, &.{});
        if (cache_obj.isUndef()) cache_obj = Collection.make(false, &.{});
        return cache_obj.read();
    }

    fn removeObjKey(c: *Collection, key_bytes: []const u8) void {
        c.ensurePairs();
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) if (c.items[i].isStr() and eq(
            u8,
            c.items[i].asStr().bytes,
            key_bytes,
        )) {
            c.items[i].drop();
            c.items[i + 1].drop();
            if (c.items.len > i + 2) {
                std.mem.copyForwards(V, c.items[i .. c.items.len - 2], c.items[i + 2 ..]);
            }
            c.resizeItems(c.items.len - 2);
            c.invalidateIndex();
            return;
        };
    }

    fn findExtension(exts: *Collection, filename: []const u8, fallback_js: bool) ?V {
        var base: usize = filename.len;
        while (base > 0 and !Extra.isSep(filename[base - 1])) base -= 1;
        var i = base + 1;
        while (i < filename.len) : (i += 1) {
            if (filename[i] == '.') {
                if (exts.lookup(filename[i..])) |sl| {
                    if (sl.isCall()) return sl.read();
                }
            }
        }
        if (fallback_js) {
            if (exts.lookup(".js")) |sl| {
                if (sl.isCall()) return sl.read();
            }
            return null;
        } else {
            return null;
        }
    }

    fn tryExt(base: []const u8, ext: []const u8) ?[]u8 {
        const cand = std.mem.concat(allocator, u8, &.{ base, ext }) catch @panic("out of memory");
        if (Extra.statKind(cand) == .file) return cand;
        allocator.free(cand);
        return null;
    }

    fn tryExtensions(base: []const u8) ?[]u8 {
        if (use_arc and extensions_obj.isCol() and extensions_obj.asCol().kind == .object) {
            extensions_obj.asCol().ensurePairs();
            const items = extensions_obj.asCol().items;
            var i: usize = 0;
            while (i < items.len) : (i += 2) if (items[i].isStr() and
                items[i].asStr().bytes.len > 1 and items[i].asStr().bytes[0] == '.') if (tryExt(
                base,
                items[i].asStr().bytes,
            )) |hit| return hit;
        }
        for ([_][]const u8{ ".js", ".json", ".node", ".cjs", ".mjs" }) |ext| {
            if (tryExt(base, ext)) |hit| return hit;
        }
        return null;
    }

    fn tryResolved(parts: []const []const u8, dir_only: bool, check_pkg: bool) ?[]u8 {
        const tgt = NodePath.resolveSlice(parts, Extra.native_win);
        defer allocator.free(tgt);
        return tryTarget(tgt, dir_only, check_pkg);
    }

    fn tryTarget(p: []const u8, dir_only: bool, check_pkg: bool) ?[]u8 {
        if (!dir_only) {
            if (Extra.statKind(p) == .file) return Extra.normalizeAbsPath(p);
            if (tryExtensions(p)) |hit| return hit;
        }
        if (check_pkg) {
            const pkg = Extra.joinParts(&.{ p, "package.json" });
            defer allocator.free(pkg);
            if (std.Io.Dir.cwd().readFileAlloc(global_io, pkg, allocator, .limited(4 * 1024 * 1024))) |raw| {
                defer allocator.free(raw);
                if (std.json.parseFromSlice(
                    std.json.Value,
                    allocator,
                    if (std.mem.startsWith(
                        u8,
                        raw,
                        "\xEF\xBB\xBF",
                    )) raw[3..] else raw,
                    .{ .duplicate_field_behavior = .use_last, .parse_numbers = false },
                )) |parsed| {
                    defer parsed.deinit();
                    if (parsed.value == .object) {
                        if (parsed.value.object.get("main")) |mv| {
                            if (mv == .string and mv.string.len > 0) {
                                if (tryResolved(&.{ p, mv.string }, false, false)) |hit| {
                                    return hit;
                                }
                            }
                        }
                    }
                } else |_| {}
            } else |_| {}
        }
        const idx = Extra.joinParts(&.{ p, "index" });

        defer allocator.free(idx);
        return tryExtensions(idx);
    }

    fn searchNodeModules(root: []const u8, spec_nat: []const u8) ?[]u8 {
        var dirs = Extra.nodeModulePathsVec(root);
        defer {
            for (dirs.items) |d| allocator.free(d);
            dirs.deinit(allocator);
        }
        for (dirs.items) |nm| if (tryResolved(&.{ nm, spec_nat }, false, true)) |hit| return hit;
        return null;
    }

    fn resolveNativePath(spec: []const u8, base_dir: []const u8, opt_paths: ?*Collection) ?[]u8 {
        if (Extra.isFileUrlStr(spec)) {
            const fp = Extra.parseFileUrl(spec) orelse return null;
            defer allocator.free(fp);
            return tryTarget(fp, Extra.refersToDir(fp), true);
        }
        if (Extra.isRelSpecifier(spec) or Extra.isAbsPath(spec)) {
            const dir_only = Extra.refersToDir(spec);
            if (opt_paths) |paths| {
                if (Extra.isRelSpecifier(spec)) {
                    for (paths.items) |pv| {
                        if (pv.isStr()) {
                            if (tryResolved(
                                &.{ base_dir, pv.asStr().bytes, spec },
                                dir_only,
                                true,
                            )) |hit| return hit;
                        }
                    }
                    return null;
                }
            }
            return tryResolved(&.{ base_dir, spec }, dir_only, true);
        }
        const spec_nat = allocator.dupe(u8, spec) catch @panic("out of memory");
        defer allocator.free(spec_nat);
        if (Extra.native_win) for (spec_nat) |*c| {
            c.* = if (c.* == '/') '\\' else c.*;
        };
        if (opt_paths) |paths| {
            for (paths.items) |pv| {
                if (pv.isStr()) {
                    if (tryResolved(
                        &.{ pv.asStr().bytes, spec_nat },
                        false,
                        true,
                    ) orelse searchNodeModules(pv.asStr().bytes, spec_nat)) |hit| return hit;
                }
            }
            return null;
        }
        return searchNodeModules(base_dir, spec_nat);
    }

    fn extractOptPaths(opt_v: V) ?struct { paths: ?*Collection } {
        if (opt_v.isUndef() or opt_v.isNil()) return .{ .paths = null };
        if (!opt_v.isCol() or opt_v.asCol().kind != .object) {
            _ = throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
            return null;
        }
        const ps = opt_v.asCol().lookup("paths") orelse return .{ .paths = null };
        if (ps.isUndef()) return .{ .paths = null };
        if (ps.isCol() and ps.asCol().kind == .array) return .{ .paths = ps.asCol() };
        _ = throwErr(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"options.paths\" property must be an instance of Array",
        );
        return null;
    }

    fn runResolveHooks(spec_v: V, base_dir_v: V, parent_url_v: V, opt_v: V) V {
        const chain = snapshotHooks(true);
        defer chain.drop();
        const ctx = makeCtx(.undef, parent_url_v, false);
        defer ctx.drop();
        return invokeResolveStep(chain, 0, spec_v, ctx, base_dir_v, parent_url_v, opt_v);
    }

    fn resolveFilename(args: []const V) V {
        defer Builtins.release(args);
        const req_v = Builtins.arg(args, 0);
        if (!req_v.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"request\" argument must be of type string",
            );
        }
        const opt = extractOptPaths(Builtins.arg(args, 3)) orelse return .undef;
        const p = Builtins.arg(args, 1);
        const p_file: ?[]u8 = pf_blk: {
            if (p.isCol() and p.asCol().kind == .object) {
                if (p.asCol().lookup("filename")) |fs| {
                    if (fs.isStr() and fs.asStr().bytes.len > 0) {
                        break :pf_blk Extra.normalizeAbsPath(fs.asStr().bytes);
                    }
                }
            }
            break :pf_blk null;
        };
        const base_dir = b292: {
            if (p_file) |pf| {
                break :b292 Extra.normalizeAbsPath(Extra.dirnameSlice(pf));
            } else if (p.isStr() and p.asStr().bytes.len > 0) {
                break :b292 Extra.normalizeAbsPath(p.asStr().bytes);
            } else if (p.isCol() and p.asCol().kind == .object) {
                if (p.asCol().lookup("path")) |ps| {
                    if (ps.isStr() and ps.asStr().bytes.len > 0) {
                        break :b292 Extra.normalizeAbsPath(ps.asStr().bytes);
                    }
                }
                break :b292 Extra.currentCwd();
            } else {
                break :b292 Extra.currentCwd();
            }
        };

        defer allocator.free(base_dir);
        if (use_arc and hasHook(true)) {
            const p_url =
                String.adopt(url_blk: {
                    if (p_file) |pf| break :url_blk Extra.pathToFileUrlAlloc(pf, false);
                    break :url_blk Extra.pathToFileUrlAlloc(base_dir, true);
                });
            defer p_url.drop();
            const bd_v = RtHelpers.makeStr(base_dir);
            defer bd_v.drop();
            const res = runResolveHooks(req_v, bd_v, p_url, Builtins.arg(args, 3));
            defer res.drop();
            if (pending != null) return .undef;
            const url_s = res.asCol().lookup("url").?.asStr().bytes;
            if (Extra.isFileUrlStr(url_s)) {
                return String.adopt(Extra.parseFileUrl(url_s) orelse return .undef);
            }
            return RtHelpers.makeStr(url_s);
        }

        if (NodeHttpsMod.isBuiltinName(req_v.asStr().bytes)) return req_v.read();
        if (resolveNativePath(req_v.asStr().bytes, base_dir, opt.paths)) |hit| {
            return String.adopt(hit);
        }
        if (pending != null) {
            return .undef;
        }
        return throwNotFound(req_v.asStr().bytes);
    }

    fn hasHook(is_resolve: bool) bool {
        for (hooks.items) |h| {
            const f = if (is_resolve) h.resolve_fn else h.load_fn;
            if (f.isCall()) return true;
        }
        return false;
    }

    fn snapshotHooks(is_resolve: bool) V {
        var pack: Pack = .{};
        defer pack.free();
        var i = hooks.items.len;
        while (i > 0) : (i -= 1) {
            const f = b300: {
                if (is_resolve) break :b300 hooks.items[i - 1].resolve_fn;
                break :b300 hooks.items[i - 1].load_fn;
            };
            if (f.isCall()) pack.add(f.read());
        }
        return Collection.make(true, pack.values.items);
    }

    fn deregisterThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const id: u64 = @intFromFloat(frame.env[0].asNum());
        for (hooks.items, 0..) |h, idx| if (h.id == id) {
            const rem = hooks.orderedRemove(idx);
            rem.resolve_fn.drop();
            rem.load_fn.drop();
            break;
        };
        return .undef;
    }

    fn optHookFn(opt: *Collection, key: []const u8) ?V {
        const s = opt.lookup(key) orelse return .undef;
        if (s.isUndef() or s.isCall()) return s.*;
        _ = throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The hook property must be of type function");
        return null;
    }

    fn registerHooks(args: []const V) V {
        defer Builtins.release(args);
        if (!use_arc) fail("module.registerHooks requires ARC");
        const opt = Builtins.arg(args, 0);
        if (!opt.isCol() or opt.asCol().kind != .object) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        const res_fn = optHookFn(opt.asCol(), "resolve") orelse return .undef;
        const load_fn = optHookFn(opt.asCol(), "load") orelse return .undef;
        const id = next_hook_id;
        next_hook_id += 1;
        hooks.append(allocator, .{ .id = id, .resolve_fn = res_fn.read(), .load_fn = load_fn.read() }) catch
            @panic("out of memory");
        return Collection.make(
            false,
            &.{ str("deregister"), Callable.make(deregisterThunk, 0, 0, &.{num(@floatFromInt(id))}) },
        );
    }

    const register = NodeModuleHooksReq.register;

    const guessFormat = NodeModuleHooksLoad.guessFormat;
    const makeCtx = NodeModuleHooksLoad.makeCtx;
    const checkHookRet = NodeModuleHooksLoad.checkHookRet;
    const invokeResolveStep = NodeModuleHooksLoad.invokeResolveStep;
    const nextResolveThunk = NodeModuleHooksLoad.nextResolveThunk;
    const invokeLoadStep = NodeModuleHooksLoad.invokeLoadStep;
    const nextLoadThunk = NodeModuleHooksLoad.nextLoadThunk;
    const wrapFn = NodeModuleHooksLoad.wrapFn;
    const makePathNs = NodeModuleHooksLoad.makePathNs;
    const loadBuiltin = NodeModuleHooksLoad.loadBuiltin;
    const loadViaExtension = NodeModuleHooksLoad.loadViaExtension;
    const execLoadHookResult = NodeModuleHooksLoad.execLoadHookResult;
    const reqCallThunk = NodeModuleHooksLoad.reqCallThunk;
    const reqResolveThunk = NodeModuleHooksLoad.reqResolveThunk;
    const reqResolvePathsThunk = NodeModuleHooksLoad.reqResolvePathsThunk;
    const parseRequireBase = NodeModuleHooksLoad.parseRequireBase;
    const createRequire = NodeModuleHooksLoad.createRequire;
    const dynamicImport = NodeModuleHooksLoad.dynamicImport;
    const dispatch = NodeModuleHooksLoad.dispatch;
};
