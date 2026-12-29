// Native node:module runtime hooks: _extensions, _cache, _resolveFilename, registerHooks, register, createRequire, and SourceMap.
const NodeModuleHooks = struct {
    const eq = std.mem.eql;
    const throwErr = RtHelpers.throwCodeError;
    const Extra = NodeModuleExtra;
    const max_file_bytes: usize = 64 * 1024 * 1024;
    const HookEntry = struct { id: u64, resolve_fn: V, load_fn: V };
    const SmMatch = struct { gen_col: i64, src_idx: i64, orig_line: i64, orig_col: i64, name_idx: i64, has_src: bool, has_name: bool };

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
        const msg = std.fmt.allocPrint(allocator, "Cannot find module '{s}'", .{spec}) catch @panic("out of memory");
        const val = Collection.make(false, &.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str("MODULE_NOT_FOUND") });
        val.collection.is_error = true;
        pending = val;
        return .undef;
    }
    fn parseJsonBytes(raw: []const u8) V {
        return JsonBuiltin.parse(&.{RtHelpers.makeStr(if (std.mem.startsWith(u8, raw, "\xEF\xBB\xBF")) raw[3..] else raw)});
    }
    fn extJsThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return throwErr("Error", "ERR_UNSUPPORTED_DYNAMIC_JS", "Dynamic JS execution is not supported in Jex AOT mode");
    }
    fn extJsonThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const mod = Builtins.arg(frame.args, 0);
        const file_v = Builtins.arg(frame.args, 1);
        if (file_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"filename\" argument must be of type string");
        const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, file_v.str.bytes, allocator, .limited(max_file_bytes)) catch |err| return NodeFs.throwFsError(err, "open", file_v.str.bytes);
        defer allocator.free(bytes);
        const parsed = parseJsonBytes(bytes);
        if (pending != null or mod != .collection or mod.collection.kind != .object) parsed.drop() else CollectionOps.define(mod, str("exports"), parsed);
        return .undef;
    }
    fn extNodeThunk(frame: Frame) V {
        if (comptime @hasDecl(feat, "napi")) if (comptime feat.napi) return NodeNapi.dlopen(frame.args);
        Builtins.release(frame.args);
        return throwErr("Error", "ERR_DLOPEN_FAILED", "Native addon (.node) loading requires N-API support");
    }
    fn getExtensions() V {
        if (!use_arc or extensions_obj == .undef) {
            const obj = Collection.make(false, &.{ str(".js"), .{ .callable = .{ .code = extJsThunk, .arity = 2, .named = 0, .env = null } }, str(".json"), .{ .callable = .{ .code = extJsonThunk, .arity = 2, .named = 0, .env = null } }, str(".node"), .{ .callable = .{ .code = extNodeThunk, .arity = 2, .named = 0, .env = null } } });
            if (!use_arc) return obj;
            extensions_obj = obj;
        }
        return extensions_obj.read();
    }
    fn getCache() V {
        if (!use_arc) return Collection.make(false, &.{});
        if (cache_obj == .undef) cache_obj = Collection.make(false, &.{});
        return cache_obj.read();
    }
    fn removeObjKey(c: *Collection, key_bytes: []const u8) void {
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) if (c.items[i] == .str and eq(u8, c.items[i].str.bytes, key_bytes)) {
            c.items[i].drop();
            c.items[i + 1].drop();
            if (c.items.len > i + 2) std.mem.copyForwards(V, c.items[i .. c.items.len - 2], c.items[i + 2 ..]);
            c.items = allocator.realloc(c.items, c.items.len - 2) catch @panic("out of memory");
            return;
        };
    }
    fn findExtension(exts: *Collection, filename: []const u8, fallback_js: bool) ?V {
        var base: usize = filename.len;
        while (base > 0 and !Extra.isSep(filename[base - 1])) base -= 1;
        var i = base + 1;
        while (i < filename.len) : (i += 1) if (filename[i] == '.') if (exts.lookup(filename[i..])) |sl| if (sl.* == .callable) return sl.read();
        return if (fallback_js) (if (exts.lookup(".js")) |sl| (if (sl.* == .callable) sl.read() else null) else null) else null;
    }

    fn tryExt(base: []const u8, ext: []const u8) ?[]u8 {
        const cand = std.mem.concat(allocator, u8, &.{ base, ext }) catch @panic("out of memory");
        if (Extra.statKind(cand) == .file) return cand;
        allocator.free(cand);
        return null;
    }
    fn tryExtensions(base: []const u8) ?[]u8 {
        if (use_arc and extensions_obj == .collection and extensions_obj.collection.kind == .object) {
            const items = extensions_obj.collection.items;
            var i: usize = 0;
            while (i < items.len) : (i += 2) if (items[i] == .str and items[i].str.bytes.len > 1 and items[i].str.bytes[0] == '.') if (tryExt(base, items[i].str.bytes)) |hit| return hit;
        }
        for ([_][]const u8{ ".js", ".json", ".node", ".cjs", ".mjs" }) |ext| if (tryExt(base, ext)) |hit| return hit;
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
                if (std.json.parseFromSlice(std.json.Value, allocator, if (std.mem.startsWith(u8, raw, "\xEF\xBB\xBF")) raw[3..] else raw, .{ .duplicate_field_behavior = .use_last, .parse_numbers = false })) |parsed| {
                    defer parsed.deinit();
                    if (parsed.value == .object) if (parsed.value.object.get("main")) |mv| if (mv == .string and mv.string.len > 0) if (tryResolved(&.{ p, mv.string }, false, false)) |hit| return hit;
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
            if (opt_paths) |paths| if (Extra.isRelSpecifier(spec)) {
                for (paths.items) |pv| if (pv == .str) if (tryResolved(&.{ base_dir, pv.str.bytes, spec }, dir_only, true)) |hit| return hit;
                return null;
            };
            return tryResolved(&.{ base_dir, spec }, dir_only, true);
        }
        const spec_nat = allocator.dupe(u8, spec) catch @panic("out of memory");
        defer allocator.free(spec_nat);
        if (Extra.native_win) for (spec_nat) |*c| {
            c.* = if (c.* == '/') '\\' else c.*;
        };
        if (opt_paths) |paths| {
            for (paths.items) |pv| if (pv == .str) if (tryResolved(&.{ pv.str.bytes, spec_nat }, false, true) orelse searchNodeModules(pv.str.bytes, spec_nat)) |hit| return hit;
            return null;
        }
        return searchNodeModules(base_dir, spec_nat);
    }
    fn extractOptPaths(opt_v: V) ?struct { paths: ?*Collection } {
        if (opt_v == .undef or opt_v == .nil) return .{ .paths = null };
        if (opt_v != .collection or opt_v.collection.kind != .object) {
            _ = throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            return null;
        }
        const ps = opt_v.collection.lookup("paths") orelse return .{ .paths = null };
        if (ps.* == .undef) return .{ .paths = null };
        if (ps.* == .collection and ps.collection.kind == .array) return .{ .paths = ps.collection };
        _ = throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.paths\" property must be an instance of Array");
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
        if (req_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"request\" argument must be of type string");
        const opt = extractOptPaths(Builtins.arg(args, 3)) orelse return .undef;
        const p = Builtins.arg(args, 1);
        const p_file: ?[]const u8 = if (p == .collection and p.collection.kind == .object) (if (p.collection.lookup("filename")) |fs| (if (fs.* == .str and fs.str.bytes.len > 0) fs.str.bytes else null) else null) else null;
        const base_dir = if (p_file) |pf| Extra.normalizeAbsPath(Extra.dirnameSlice(pf)) else if (p == .str and p.str.bytes.len > 0) Extra.normalizeAbsPath(p.str.bytes) else if (p == .collection and p.collection.kind == .object) (if (p.collection.lookup("path")) |ps| (if (ps.* == .str and ps.str.bytes.len > 0) Extra.normalizeAbsPath(ps.str.bytes) else Extra.currentCwd()) else Extra.currentCwd()) else Extra.currentCwd();
        defer allocator.free(base_dir);
        if (use_arc and hasHook(true)) {
            const p_url = String.adopt(if (p_file) |pf| Extra.pathToFileUrlAlloc(pf, false) else Extra.pathToFileUrlAlloc(base_dir, true));
            defer p_url.drop();
            const bd_v = RtHelpers.makeStr(base_dir);
            defer bd_v.drop();
            const res = runResolveHooks(req_v, bd_v, p_url, Builtins.arg(args, 3));
            defer res.drop();
            if (pending != null) return .undef;
            const url_s = res.collection.lookup("url").?.str.bytes;
            return if (Extra.isFileUrlStr(url_s)) String.adopt(Extra.parseFileUrl(url_s) orelse return .undef) else RtHelpers.makeStr(url_s);
        }
        if (NodeHttpsMod.isBuiltinName(req_v.str.bytes)) return req_v.read();
        if (resolveNativePath(req_v.str.bytes, base_dir, opt.paths)) |hit| return String.adopt(hit);
        return if (pending != null) .undef else throwNotFound(req_v.str.bytes);
    }

    fn hasHook(is_resolve: bool) bool {
        for (hooks.items) |h| if (if (is_resolve) h.resolve_fn == .callable else h.load_fn == .callable) return true;
        return false;
    }
    fn snapshotHooks(is_resolve: bool) V {
        var pack: Pack = .{};
        defer pack.free();
        var i = hooks.items.len;
        while (i > 0) : (i -= 1) {
            const f = if (is_resolve) hooks.items[i - 1].resolve_fn else hooks.items[i - 1].load_fn;
            if (f == .callable) pack.add(f.read());
        }
        return Collection.make(true, pack.values.items);
    }
    fn deregisterThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const id: u64 = @intFromFloat(frame.env[0].num);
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
        if (s.* == .undef or s.* == .callable) return s.*;
        _ = throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The hook property must be of type function");
        return null;
    }
    fn registerHooks(args: []const V) V {
        defer Builtins.release(args);
        if (!use_arc) fail("module.registerHooks requires ARC");
        const opt = Builtins.arg(args, 0);
        if (opt != .collection or opt.collection.kind != .object) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        const res_fn = optHookFn(opt.collection, "resolve") orelse return .undef;
        const load_fn = optHookFn(opt.collection, "load") orelse return .undef;
        const id = next_hook_id;
        next_hook_id += 1;
        hooks.append(allocator, .{ .id = id, .resolve_fn = res_fn.read(), .load_fn = load_fn.read() }) catch @panic("out of memory");
        return Collection.make(false, &.{ str("deregister"), Callable.make(deregisterThunk, 0, 0, &.{num(@floatFromInt(id))}) });
    }
    fn register(args: []const V) V {
        defer Builtins.release(args);
        const spec = Builtins.arg(args, 0);
        if (spec != .str and !(spec == .collection and spec.collection.kind == .url)) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"specifier\" argument must be of type string or an instance of URL");
        const pa = Builtins.arg(args, 1);
        if (pa != .undef) {
            if (pa != .str and !(pa == .collection and (pa.collection.kind == .url or pa.collection.kind == .object))) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"parentURL\" argument must be of type string or an instance of URL");
            if (pa == .str and !Extra.hasUrlScheme(pa.str.bytes)) return throwErr("TypeError", "ERR_INVALID_URL", "Invalid URL");
        }
        const opt = Builtins.arg(args, 2);
        return if (opt != .undef and (opt != .collection or opt.collection.kind != .object)) throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object") else .undef;
    }

    fn guessFormat(p: []const u8) []const u8 {
        return if (std.mem.endsWith(u8, p, ".json")) "json" else if (std.mem.endsWith(u8, p, ".node")) "addon" else if (std.mem.endsWith(u8, p, ".mjs")) "module" else if (std.mem.endsWith(u8, p, ".js") or std.mem.endsWith(u8, p, ".cjs")) "commonjs" else "raw";
    }
    fn makeCtx(ca: V, fallback_v: V, comptime is_load: bool) V {
        if (ca == .collection and ca.collection.kind == .object) return ca.read();
        return Collection.make(false, &.{ str(if (is_load) "format" else "parentURL"), fallback_v.read(), str("conditions"), Collection.make(true, &.{ str("node"), str("require") }), str("importAttributes"), Collection.make(false, &.{}) });
    }
    fn checkHookRet(res: V, prop: []const u8) V {
        if (pending == null and res == .collection and res.collection.kind == .object) {
            if (res.collection.lookup(prop)) |s| if (s.* == .str) return res;
            res.drop();
            return throwErr("TypeError", "ERR_INVALID_RETURN_PROPERTY_VALUE", "Expected string property from module hook");
        }
        res.drop();
        return if (pending == null) throwErr("TypeError", "ERR_INVALID_RETURN_VALUE", "Expected object to be returned from module hook") else .undef;
    }
    fn invokeResolveStep(chain: V, idx: usize, spec_v: V, ctx_v: V, base_dir_v: V, parent_url_v: V, opt_v: V) V {
        if (idx >= chain.collection.items.len) {
            if (spec_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"specifier\" argument must be of type string");
            if (NodeHttpsMod.isBuiltinName(spec_v.str.bytes)) return Collection.make(false, &.{ str("url"), if (std.mem.startsWith(u8, spec_v.str.bytes, "node:")) spec_v.read() else String.concat("node:", spec_v.str.bytes), str("format"), str("builtin"), str("shortCircuit"), boolean(true) });
            const eff: ?[]u8 = if (ctx_v == .collection and ctx_v.collection.kind == .object) (if (ctx_v.collection.lookup("parentURL")) |ps| (if (ps.* == .str and Extra.isFileUrlStr(ps.str.bytes)) Extra.dirOfFileUrl(ps.str.bytes) else null) else null) else null;
            defer if (eff) |eo| allocator.free(eo);
            const opt = extractOptPaths(opt_v) orelse return .undef;
            const hit = resolveNativePath(spec_v.str.bytes, eff orelse base_dir_v.str.bytes, opt.paths) orelse return if (pending != null) .undef else throwNotFound(spec_v.str.bytes);
            defer allocator.free(hit);
            return Collection.make(false, &.{ str("url"), String.adopt(Extra.pathToFileUrlAlloc(hit, false)), str("format"), str(guessFormat(hit)), str("shortCircuit"), boolean(true) });
        }
        const next_fn = Callable.make(nextResolveThunk, 2, 0, &.{ chain.read(), num(@floatFromInt(idx + 1)), base_dir_v.read(), parent_url_v.read(), opt_v.read() });
        defer next_fn.drop();
        return checkHookRet(chain.collection.items[idx].callable.call(&.{ spec_v.read(), ctx_v.read(), next_fn.read() }), "url");
    }
    fn nextResolveThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx_v = makeCtx(Builtins.arg(frame.args, 1), frame.env[3], false);
        defer ctx_v.drop();
        return invokeResolveStep(frame.env[0], @intFromFloat(frame.env[1].num), Builtins.arg(frame.args, 0), ctx_v, frame.env[2], frame.env[3], frame.env[4]);
    }
    fn invokeLoadStep(chain: V, idx: usize, url_v: V, ctx_v: V, fmt_v: V) V {
        if (idx >= chain.collection.items.len) {
            if (url_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"url\" argument must be of type string");
            if (NodeHttpsMod.isBuiltinName(url_v.str.bytes)) return Collection.make(false, &.{ str("format"), str("builtin"), str("shortCircuit"), boolean(true) });
            if (!Extra.isFileUrlStr(url_v.str.bytes)) return throwErr("Error", "ERR_UNSUPPORTED_ESM_URL_SCHEME", "Unsupported URL scheme");
            const fp = Extra.parseFileUrl(url_v.str.bytes) orelse return .undef;
            defer allocator.free(fp);
            const fmt = guessFormat(fp);
            if (eq(u8, fmt, "addon")) return Collection.make(false, &.{ str("format"), str("addon"), str("shortCircuit"), boolean(true) });
            const bytes = std.Io.Dir.cwd().readFileAlloc(global_io, fp, allocator, .limited(max_file_bytes)) catch |err| return NodeFs.throwFsError(err, "open", fp);
            return Collection.make(false, &.{ str("format"), str(fmt), str("source"), String.adopt(bytes), str("shortCircuit"), boolean(true) });
        }
        const next_fn = Callable.make(nextLoadThunk, 2, 0, &.{ chain.read(), num(@floatFromInt(idx + 1)), fmt_v.read() });
        defer next_fn.drop();
        return checkHookRet(chain.collection.items[idx].callable.call(&.{ url_v.read(), ctx_v.read(), next_fn.read() }), "format");
    }
    fn nextLoadThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const ctx_v = makeCtx(Builtins.arg(frame.args, 1), frame.env[2], true);
        defer ctx_v.drop();
        return invokeLoadStep(frame.env[0], @intFromFloat(frame.env[1].num), Builtins.arg(frame.args, 0), ctx_v, frame.env[2]);
    }

    fn wrapFn(comptime target: anytype, arity: usize) V {
        return .{ .callable = .{ .code = struct {
            fn run(frame: Frame) V {
                return target(frame.args);
            }
        }.run, .arity = arity, .named = 0, .env = null } };
    }
    fn makePathNs(comptime win: bool, comptime with_sub: bool) V {
        const obj = Collection.make(false, &.{ str("sep"), NodePath.sepStr(win), str("delimiter"), NodePath.delimStr(win) });
        inline for (.{ .{ "join", 64 }, .{ "resolve", 64 }, .{ "dirname", 1 }, .{ "basename", 2 }, .{ "extname", 1 }, .{ "normalize", 1 }, .{ "isAbsolute", 1 }, .{ "relative", 2 }, .{ "parse", 1 }, .{ "format", 1 } }) |m| CollectionOps.define(obj, str(m[0]), .{ .callable = .{ .code = struct {
            fn run(frame: Frame) V {
                return @field(NodePath, m[0])(frame.args, win);
            }
        }.run, .arity = m[1], .named = 0, .env = null } });
        if (comptime with_sub) {
            CollectionOps.define(obj, str("posix"), makePathNs(false, false));
            CollectionOps.define(obj, str("win32"), makePathNs(true, false));
        }
        return obj;
    }
    fn loadBuiltin(raw_name: []const u8) V {
        if (!NodeHttpsMod.isBuiltinName(raw_name)) return throwNotFound(raw_name);
        const name = if (std.mem.startsWith(u8, raw_name, "node:")) raw_name[5..] else raw_name;
        if (eq(u8, name, "module")) {
            const obj = Collection.make(false, &.{ str("builtinModules"), NodeHttpsMod.builtinModules(&.{}), str("wrapper"), Extra.wrapper(&.{}), str("_extensions"), getExtensions(), str("_cache"), getCache(), str("constants"), Extra.constants(&.{}) });
            inline for (.{ .{ "isBuiltin", NodeHttpsMod.isBuiltin, 1 }, .{ "findPackageJSON", Extra.findPackageJSON, 2 }, .{ "createRequire", createRequire, 1 }, .{ "wrap", Extra.wrap, 1 }, .{ "_nodeModulePaths", Extra.nodeModulePaths, 1 }, .{ "_resolveFilename", resolveFilename, 4 }, .{ "syncBuiltinESMExports", Extra.noopUndef, 0 }, .{ "enableCompileCache", Extra.enableCompileCache, 1 }, .{ "getCompileCacheDir", Extra.getCompileCacheDir, 0 }, .{ "flushCompileCache", Extra.noopUndef, 0 }, .{ "findSourceMap", Extra.noopUndef, 1 }, .{ "SourceMap", newSourceMap, 2 }, .{ "stripTypeScriptTypes", Extra.stripTypeScriptTypes, 2 }, .{ "registerHooks", registerHooks, 1 }, .{ "register", register, 3 } }) |m| CollectionOps.define(obj, str(m[0]), wrapFn(m[1], m[2]));
            return obj;
        }
        if (eq(u8, name, "process")) return if (comptime feat.proc_more) ProcessExtra39.makeProcessObject(&.{}) else Collection.make(false, &.{ str("platform"), str(ProcessBuiltin.platformName()), str("arch"), str(ProcessBuiltin.archName()), str("pid"), ProcessBuiltin.getPid(), str("version"), ProcessBuiltin.getVersion(), str("versions"), ProcessBuiltin.getVersions(), str("argv"), ProcessBuiltin.getArgv(), str("env"), ProcessBuiltin.getEnvObject(), str("cwd"), wrapFn(ProcessBuiltin.cwd, 0) });
        if (eq(u8, name, "path")) return makePathNs(NodePath.native_win, true);
        if (eq(u8, name, "path/posix")) return makePathNs(false, false);
        if (eq(u8, name, "path/win32")) return makePathNs(true, false);
        if (eq(u8, name, "os")) return Collection.make(false, &.{ str("EOL"), NodeOs.eol(), str("devNull"), NodeOs.devNull(), str("platform"), wrapFn(NodeOs.platform, 0), str("arch"), wrapFn(NodeOs.arch, 0), str("type"), wrapFn(NodeOs.osType, 0), str("endianness"), wrapFn(NodeOs.endianness, 0), str("tmpdir"), wrapFn(NodeOs.tmpdir, 0), str("homedir"), wrapFn(NodeOs.homedir, 0), str("hostname"), wrapFn(NodeOs.hostname, 0), str("cpus"), wrapFn(NodeOs.cpus, 0) });
        if (eq(u8, name, "fs")) return Collection.make(false, &.{ str("readFileSync"), wrapFn(NodeFs.readFileSync, 2), str("writeFileSync"), wrapFn(NodeFs.writeFileSync, 3), str("existsSync"), wrapFn(NodeFs.existsSync, 1), str("statSync"), wrapFn(NodeFs.statSync, 1), str("readdirSync"), wrapFn(NodeFs.readdirSync, 2), str("mkdirSync"), wrapFn(NodeFs.mkdirSync, 2), str("unlinkSync"), wrapFn(NodeFs.unlinkSync, 1), str("rmSync"), wrapFn(NodeFs.rmSync, 2), str("realpathSync"), wrapFn(NodeFs.realpathSync, 1) });
        if (eq(u8, name, "url")) return Collection.make(false, &.{ str("fileURLToPath"), wrapFn(UrlBuiltin.fileURLToPath, 1), str("pathToFileURL"), wrapFn(UrlBuiltin.pathToFileURL, 1) });
        if (comptime feat.constants) if (eq(u8, name, "constants")) return NodeConstants.allConstants(&.{});
        if (comptime feat.util_web) if (eq(u8, name, "util")) return Collection.make(false, &.{ str("format"), wrapFn(NodeUtil.format, 64), str("inspect"), wrapFn(NodeUtil.inspect, 2), str("isDeepStrictEqual"), wrapFn(NodeUtil.isDeepStrictEqual, 2) });
        if (comptime feat.crypto) if (eq(u8, name, "crypto")) return Collection.make(false, &.{ str("randomUUID"), wrapFn(NodeCrypto.randomUUID, 0), str("randomBytes"), wrapFn(NodeCrypto.randomBytes, 2), str("hash"), wrapFn(NodeCrypto.oneShotHash, 3) });
        return throwErr("Error", "ERR_BUILTIN_NOT_LINKED", "Builtin module is not statically linked in this Jex build");
    }

    fn loadViaExtension(filename: []const u8) V {
        const cache_v = getCache();
        defer cache_v.drop();
        if (cache_v.collection.lookup(filename)) |ex| if (ex.* == .collection and ex.collection.kind == .object) if (ex.collection.lookup("exports")) |es| return es.read();
        const f_v = RtHelpers.makeStr(filename);
        const dir = Extra.dirnameSlice(filename);
        const mod = Extra.makeModuleObj(f_v.read(), RtHelpers.makeStr(dir), f_v, .nil, Extra.nodeModulePathsFrom(dir));
        defer mod.drop();
        CollectionOps.define(cache_v, RtHelpers.makeStr(filename), mod.read());
        const exts_v = getExtensions();
        defer exts_v.drop();
        const handler = findExtension(exts_v.collection, filename, true) orelse {
            removeObjKey(cache_v.collection, filename);
            return throwErr("Error", "ERR_UNSUPPORTED_DYNAMIC_JS", "No extension handler available");
        };
        defer handler.drop();
        handler.callable.call(&.{ mod.read(), RtHelpers.makeStr(filename) }).drop();
        if (pending != null) {
            removeObjKey(cache_v.collection, filename);
            return .undef;
        }
        CollectionOps.define(mod, str("loaded"), boolean(true));
        return if (mod.collection.lookup("exports")) |es| es.read() else .undef;
    }
    fn execLoadHookResult(url_s: []const u8, file_path: ?[]const u8, load_res: V) V {
        const fmt = load_res.collection.lookup("format").?.str.bytes;
        if (eq(u8, fmt, "builtin")) return loadBuiltin(url_s);
        if (eq(u8, fmt, "addon")) return if (file_path) |fp| loadViaExtension(fp) else throwErr("Error", "ERR_DLOPEN_FAILED", "Addon requires a file path");
        if (eq(u8, fmt, "json")) {
            const src = if (load_res.collection.lookup("source")) |ss| ss.* else V.undef;
            if (src == .str) return parseJsonBytes(src.str.bytes);
            if (src == .collection and src.collection.kind == .bytes) return parseJsonBytes(src.collection.bytes.?.slice());
            return if (file_path) |fp| loadViaExtension(fp) else throwErr("TypeError", "ERR_INVALID_RETURN_PROPERTY_VALUE", "Expected JSON source string or Buffer");
        }
        if (eq(u8, fmt, "raw")) if (file_path) |fp| {
            const exts_v = getExtensions();
            defer exts_v.drop();
            if (findExtension(exts_v.collection, fp, false)) |h| {
                h.drop();
                return loadViaExtension(fp);
            }
        };
        if (eq(u8, fmt, "raw") or eq(u8, fmt, "commonjs") or eq(u8, fmt, "module") or eq(u8, fmt, "commonjs-typescript") or eq(u8, fmt, "module-typescript")) return throwErr("Error", "ERR_UNSUPPORTED_DYNAMIC_JS", "Dynamic JS execution is not supported in Jex AOT mode");
        if (load_res.collection.lookup("source")) |ss| if (ss.* != .undef) return ss.read();
        return if (file_path) |fp| loadViaExtension(fp) else .undef;
    }
    fn reqCallThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const spec_v = Builtins.arg(frame.args, 0);
        if (spec_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"id\" argument must be of type string");
        if (!hasHook(true) and !hasHook(false)) {
            if (NodeHttpsMod.isBuiltinName(spec_v.str.bytes)) return loadBuiltin(spec_v.str.bytes);
            const hit = resolveNativePath(spec_v.str.bytes, frame.env[0].str.bytes, null) orelse return if (pending != null) .undef else throwNotFound(spec_v.str.bytes);
            defer allocator.free(hit);
            return loadViaExtension(hit);
        }
        const res = runResolveHooks(spec_v, frame.env[0], frame.env[1], .undef);
        defer res.drop();
        if (pending != null) return .undef;
        const url_s = res.collection.lookup("url").?.str.bytes;
        const fmt_v: V = if (res.collection.lookup("format")) |fs| fs.* else .undef;
        const fp_owned: ?[]u8 = if (Extra.isFileUrlStr(url_s)) (Extra.parseFileUrl(url_s) orelse return .undef) else null;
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
            return if (pending != null) .undef else execLoadHookResult(url_s, fp_owned, lres);
        }
        return if (NodeHttpsMod.isBuiltinName(url_s)) loadBuiltin(url_s) else if (fp_owned) |fp| loadViaExtension(fp) else throwNotFound(spec_v.str.bytes);
    }
    fn reqResolveThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        return resolveFilename(&.{ Builtins.arg(frame.args, 0).read(), frame.env[0].read(), boolean(false), Builtins.arg(frame.args, 1).read() });
    }
    fn reqResolvePathsThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const spec_v = Builtins.arg(frame.args, 0);
        if (spec_v != .str) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"request\" argument must be of type string");
        return if (NodeHttpsMod.isBuiltinName(spec_v.str.bytes)) .nil else if (Extra.isRelSpecifier(spec_v.str.bytes)) Collection.make(true, &.{frame.env[0].read()}) else Extra.nodeModulePathsFrom(frame.env[0].str.bytes);
    }
    fn parseRequireBase(arg0: V) ?struct { base_dir: []u8, parent_url: []u8 } {
        const uh = Extra.urlHrefAlloc(arg0);
        defer if (uh) |h| allocator.free(h);
        var owned_fp: ?[]u8 = null;
        defer if (owned_fp) |fp| allocator.free(fp);
        const fu: ?[]const u8 = if (uh) |h| h else if (arg0 == .str and Extra.isFileUrlStr(arg0.str.bytes)) arg0.str.bytes else null;
        const raw_p: []const u8 = if (fu) |raw_u| blk: {
            owned_fp = Extra.parseFileUrl(raw_u) orelse return null;
            break :blk owned_fp.?;
        } else if (arg0 == .str and !Extra.hasUrlScheme(arg0.str.bytes) and Extra.isAbsPath(arg0.str.bytes)) arg0.str.bytes else {
            _ = throwErr("TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'filename' must be a file URL object, file URL string, or absolute path string");
            return null;
        };
        const norm = Extra.normalizeAbsPath(raw_p);
        const is_d = Extra.refersToDir(raw_p) or Extra.statKind(norm) == .directory;
        const purl = Extra.pathToFileUrlAlloc(norm, is_d);
        return .{ .base_dir = Extra.dirOfNormalized(norm, is_d), .parent_url = purl };
    }
    fn createRequire(args: []const V) V {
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

    fn decodeVlq(s: []const u8, pos: *usize) ?i64 {
        var res: u64 = 0;
        var shift: u6 = 0;
        while (pos.* < s.len) {
            const c = s[pos.*];
            const d: u32 = if (c >= 'A' and c <= 'Z') c - 'A' else if (c >= 'a' and c <= 'z') c - 'a' + 26 else if (c >= '0' and c <= '9') c - '0' + 52 else if (c == '+') 62 else if (c == '/') 63 else return null;
            pos.* += 1;
            res |= @as(u64, d & 0x1F) << shift;
            if ((d & 0x20) == 0) return if ((res & 1) != 0) -@as(i64, @intCast(res >> 1)) else @intCast(res >> 1);
            if (shift >= 55) return null;
            shift += 5;
        }
        return null;
    }
    fn smLookupRaw(payload: *Collection, target_line: i64, target_col: i64) ?SmMatch {
        const ms = if (target_line >= 0 and target_col >= 0) (payload.lookup("mappings") orelse return null) else return null;
        if (ms.* != .str) return null;
        const m = ms.str.bytes;
        var v = [6]i64{ 0, 0, 0, 0, 0, 0 };
        var pos: usize = 0;
        var best: ?SmMatch = null;
        outer: while (pos < m.len) {
            if (m[pos] == ';' or m[pos] == ',') {
                if (m[pos] == ';') {
                    if (v[0] == target_line) break;
                    v[0] += 1;
                    v[1] = 0;
                }
                pos += 1;
                continue;
            }
            v[1] += decodeVlq(m, &pos) orelse break;
            const hs = pos < m.len and m[pos] != ',' and m[pos] != ';';
            if (hs) inline for (2..5) |k| {
                v[k] += decodeVlq(m, &pos) orelse break :outer;
            };
            const hn = hs and pos < m.len and m[pos] != ',' and m[pos] != ';';
            if (hn) v[5] += decodeVlq(m, &pos) orelse break;
            if (v[0] == target_line and v[1] <= target_col and (best == null or v[1] >= best.?.gen_col)) best = .{ .gen_col = v[1], .src_idx = v[2], .orig_line = v[3], .orig_col = v[4], .name_idx = v[5], .has_src = hs, .has_name = hn };
        }
        return best;
    }
    fn smArrayElem(payload: *Collection, key: []const u8, idx: i64) V {
        if (idx < 0) return .undef;
        const sl = payload.lookup(key) orelse return .undef;
        return if (sl.* == .collection and sl.collection.kind == .array and @as(usize, @intCast(idx)) < sl.collection.items.len) sl.collection.items[@intCast(idx)].read() else .undef;
    }
    fn smFindImpl(frame: Frame, comptime one_based: bool) V {
        defer Builtins.release(frame.args);
        const ps = if (frame.receiver == .collection and frame.receiver.collection.kind == .object) (frame.receiver.collection.lookup("payload") orelse return Collection.make(false, &.{})) else return Collection.make(false, &.{});
        if (ps.* != .collection or ps.collection.kind != .object) return Collection.make(false, &.{});
        const lf = Builtins.arg(frame.args, 0).numeric();
        const cf = Builtins.arg(frame.args, 1).numeric();
        if (!std.math.isFinite(lf) or !std.math.isFinite(cf) or @abs(lf) > 1e15 or @abs(cf) > 1e15) return Collection.make(false, &.{});
        const off: i64 = if (one_based) 1 else 0;
        const ql: i64 = @as(i64, @intFromFloat(@trunc(lf))) - off;
        const hit = smLookupRaw(ps.collection, ql, @as(i64, @intFromFloat(@trunc(cf))) - off) orelse return Collection.make(false, &.{});
        if (one_based) return if (!hit.has_src) Collection.make(false, &.{}) else Collection.make(false, &.{ str("name"), if (hit.has_name) smArrayElem(ps.collection, "names", hit.name_idx) else .undef, str("fileName"), smArrayElem(ps.collection, "sources", hit.src_idx), str("lineNumber"), num(@floatFromInt(hit.orig_line + 1)), str("columnNumber"), num(@floatFromInt(hit.orig_col + 1)) });
        if (!hit.has_src) return Collection.make(false, &.{ str("generatedLine"), num(@floatFromInt(ql)), str("generatedColumn"), num(@floatFromInt(hit.gen_col)) });
        return Collection.make(false, &.{ str("generatedLine"), num(@floatFromInt(ql)), str("generatedColumn"), num(@floatFromInt(hit.gen_col)), str("originalSource"), smArrayElem(ps.collection, "sources", hit.src_idx), str("originalLine"), num(@floatFromInt(hit.orig_line)), str("originalColumn"), num(@floatFromInt(hit.orig_col)), str("name"), if (hit.has_name) smArrayElem(ps.collection, "names", hit.name_idx) else .undef });
    }
    fn smF0(fr: Frame) V {
        return smFindImpl(fr, false);
    }
    fn smF1(fr: Frame) V {
        return smFindImpl(fr, true);
    }
    fn newSourceMap(args: []const V) V {
        defer Builtins.release(args);
        const payload = Builtins.arg(args, 0);
        if (payload != .collection or payload.collection.kind != .object) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"payload\" argument must be of type object");
        const opt = Builtins.arg(args, 1);
        const ll_v: V = if (opt == .collection and opt.collection.kind == .object) (if (opt.collection.lookup("lineLengths")) |ls| ls.read() else .undef) else .undef;
        return Collection.make(false, &.{ str("\x00tag"), str("SourceMap"), str("payload"), payload.read(), str("lineLengths"), ll_v, str("findEntry"), .{ .callable = .{ .code = smF0, .arity = 2, .named = 0, .env = null } }, str("findOrigin"), .{ .callable = .{ .code = smF1, .arity = 2, .named = 0, .env = null } } });
    }

    fn dispatch(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "mod_extensions") or eq(u8, name, "mod_cache")) {
            Builtins.release(args);
            return if (comptime eq(u8, name, "mod_extensions")) getExtensions() else getCache();
        }
        inline for (.{ .{ "mod_findPackageJSON", Extra.findPackageJSON }, .{ "mod_module_new", Extra.newModule }, .{ "mod_wrapper", Extra.wrapper }, .{ "mod_wrap", Extra.wrap }, .{ "mod_nodeModulePaths", Extra.nodeModulePaths }, .{ "mod_syncBuiltinESMExports", Extra.noopUndef }, .{ "mod_constants", Extra.constants }, .{ "mod_enableCompileCache", Extra.enableCompileCache }, .{ "mod_getCompileCacheDir", Extra.getCompileCacheDir }, .{ "mod_flushCompileCache", Extra.noopUndef }, .{ "mod_stripTypeScriptTypes", Extra.stripTypeScriptTypes }, .{ "mod_resolveFilename", resolveFilename }, .{ "mod_createRequire", createRequire }, .{ "mod_registerHooks", registerHooks }, .{ "mod_register", register }, .{ "mod_sourcemap_new", newSourceMap }, .{ "mod_findSourceMap", Extra.noopUndef } }) |row| {
            if (comptime eq(u8, name, row[0])) return row[1](args);
        }
        return null;
    }
};
