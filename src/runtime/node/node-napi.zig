// Native process.dlopen(module, filename[, flags]) and Node-API (N-API v8) C ABI host.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
const toInt32 = _zls.toInt32;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeNapi = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;

    const NapiEnv = *opaque {};
    const NapiValue = *opaque {};
    const NapiCallbackInfo = *opaque {};
    const NapiHandleScope = *opaque {};
    const NAPI_AUTO_LENGTH: usize = std.math.maxInt(usize);

    const NapiStatus = enum(c_int) { ok = 0, invalid_arg = 1, object_expected = 2, string_expected = 3, name_expected = 4, function_expected = 5, number_expected = 6, boolean_expected = 7, array_expected = 8, generic_failure = 9, pending_exception = 10, cancelled = 11, escape_called_twice = 12, handle_scope_mismatch = 13, callback_scope_mismatch = 14, queue_full = 15, closing = 16, bigint_expected = 17, date_expected = 18, arraybuffer_expected = 19, detachable_arraybuffer_expected = 20, would_deadlock = 21, no_external_buffers_allowed = 22, cannot_run_js = 23 };
    const NapiValueType = enum(c_int) { undefined = 0, null = 1, boolean = 2, number = 3, string = 4, symbol = 5, object = 6, function = 7, external = 8, bigint = 9 };
    const NapiCallback = *const fn (?NapiEnv, ?NapiCallbackInfo) callconv(.c) ?NapiValue;
    const NapiRegisterFn = *const fn (?NapiEnv, ?NapiValue) callconv(.c) ?NapiValue;
    const NapiPropertyDescriptor = extern struct { utf8name: ?[*:0]const u8, name: ?NapiValue, method: ?NapiCallback, getter: ?NapiCallback, setter: ?NapiCallback, value: ?NapiValue, attributes: u32, data: ?*anyopaque };
    const NapiModule = extern struct { nm_version: c_int, nm_flags: u32, nm_filename: ?[*:0]const u8, nm_register_func: ?NapiRegisterFn, nm_modname: ?[*:0]const u8, nm_priv: ?*anyopaque, reserved: [4]?*anyopaque };
    const NapiNodeVersion = extern struct { major: u32, minor: u32, patch: u32, release: [*:0]const u8 };
    const CbInfo = struct { this_v: V, args: []const V, data: ?*anyopaque };

    const WinDl = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn LoadLibraryW(lpLibFileName: [*:0]const u16) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetProcAddress(hModule: *anyopaque, lpProcName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn FreeLibrary(hLibModule: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    } else struct {};
    const PosixDl = if (builtin.os.tag != .windows) struct {
        const RTLD_LAZY: c_int = 1;
        extern "c" fn dlopen(filename: ?[*:0]const u8, flags: c_int) ?*anyopaque;
        extern "c" fn dlsym(handle: ?*anyopaque, symbol: [*:0]const u8) ?*anyopaque;
        extern "c" fn dlclose(handle: *anyopaque) c_int;
        extern "c" fn dlerror() ?[*:0]const u8;
    } else struct {};

    const node_version = NapiNodeVersion{ .major = 24, .minor = 0, .patch = 0, .release = "node" };

    var env_sentinel: u8 = 0;
    var handles: std.ArrayList(V) = .empty;
    var scope_marks: std.ArrayList(usize) = .empty;
    var loaded_libs: std.ArrayList(*anyopaque) = .empty;
    var pending_registered_mod: ?*NapiModule = null;
    var global_obj: V = .undef;

    comptime {
        for (@typeInfo(NapiExports).@"struct".decls) |d| {
            if (std.mem.startsWith(u8, d.name, "napi_")) _ = &@field(NapiExports, d.name);
        }
    }

    fn closeLib(lib: *anyopaque) void {
        if (comptime builtin.os.tag == .windows) _ = WinDl.FreeLibrary(lib) else _ = PosixDl.dlclose(lib);
    }
    fn cleanup() void {
        global_obj.drop();
        global_obj = .undef;
        for (handles.items) |v| v.drop();
        handles.deinit(allocator);
        handles = .empty;
        scope_marks.deinit(allocator);
        scope_marks = .empty;
        var i = loaded_libs.items.len;
        while (i > 0) : (i -= 1) closeLib(loaded_libs.items[i - 1]);
        loaded_libs.deinit(allocator);
        loaded_libs = .empty;
        pending_registered_mod = null;
    }
    fn openScope() usize {
        scope_marks.append(allocator, handles.items.len) catch @panic("out of memory");
        return handles.items.len;
    }
    fn closeScopeTo(depth: usize, mark: usize) void {
        if (scope_marks.items.len > depth) scope_marks.items.len = depth;
        const cut = @min(mark, handles.items.len);
        for (handles.items[cut..]) |v| v.drop();
        handles.items.len = cut;
    }
    fn makeHandle(v: V) NapiValue {
        handles.append(allocator, v) catch @panic("out of memory");
        return @ptrFromInt(handles.items.len);
    }
    fn getVal(hv: ?NapiValue) ?V {
        const h = hv orelse return null;
        const idx = @intFromPtr(h);
        return if (idx == 0 or idx > handles.items.len) null else handles.items[idx - 1];
    }
    fn reqVal(env: ?NapiEnv, hv: ?NapiValue, has_out: bool) ?V {
        return if (env != null and has_out) getVal(hv) else null;
    }
    fn setOut(comptime T: type, env: ?NapiEnv, out: ?*T, val: T) NapiStatus {
        if (env == null or out == null) return .invalid_arg;
        out.?.* = val;
        return .ok;
    }
    fn writeOpt(comptime T: type, out: ?*T, val: T) NapiStatus {
        if (out) |r| r.* = val;
        return .ok;
    }
    fn outVal(env: ?NapiEnv, result: ?*?NapiValue, v: V) NapiStatus {
        if (env == null or result == null) {
            v.drop();
            return .invalid_arg;
        }
        result.?.* = makeHandle(v);
        return .ok;
    }
    fn outChecked(env: ?NapiEnv, result: ?*?NapiValue, v: V) NapiStatus {
        if (pending != null) {
            v.drop();
            return .pending_exception;
        }
        return outVal(env, result, v);
    }
    fn readNumVal(comptime T: type, env: ?NapiEnv, value: ?NapiValue, result: ?*T) NapiStatus {
        const v = reqVal(env, value, result != null) orelse return .invalid_arg;
        if (!v.isNum()) return .number_expected;
        const n = v.asNum();
        result.?.* = switch (T) {
            i32 => toInt32(n),
            u32 => NumberBuiltin.toUint32(n),
            f64 => n,
            i64 => if (!std.math.isFinite(n)) 0 else if (n >= 9223372036854775808.0) std.math.maxInt(i64) else if (n <= -9223372036854775808.0) std.math.minInt(i64) else @intFromFloat(@trunc(n)),
            else => unreachable,
        };
        return .ok;
    }
    fn cStrLen(ptr: [*]const u8) usize {
        var n: usize = 0;
        while (ptr[n] != 0) : (n += 1) {}
        return n;
    }
    fn isObjLike(v: V) bool {
        if (v.isCall()) return true;
        return v.isCol() and v.asCol().kind != .bigint and v.asCol().kind != .symbol;
    }
    fn packPtr(p: usize) [2]V {
        const lo: u32 = @truncate(p);
        const hi: u32 = if (comptime @bitSizeOf(usize) > 32) @truncate(p >> 32) else 0;
        return .{ num(@floatFromInt(lo)), num(@floatFromInt(hi)) };
    }
    fn unpackPtr(lo_v: V, hi_v: V) usize {
        const lo: usize = @as(u32, @intFromFloat(lo_v.asNum()));
        const hi: usize = @as(u32, @intFromFloat(hi_v.asNum()));
        return if (comptime @bitSizeOf(usize) > 32) (hi << 32) | lo else lo;
    }
    fn nativeTrampoline(frame: Frame) V {
        defer Builtins.release(frame.args);
        const cb: NapiCallback = @ptrFromInt(unpackPtr(frame.env[0], frame.env[1]));
        const da = unpackPtr(frame.env[2], frame.env[3]);
        var info = CbInfo{ .this_v = frame.receiver, .args = frame.args, .data = if (da == 0) null else @ptrFromInt(da) };
        const depth = scope_marks.items.len;
        const mark = openScope();
        const ret_h = cb(@ptrCast(&env_sentinel), @ptrCast(&info));
        const out: V = if (pending == null) (if (getVal(ret_h)) |rv| rv.read() else .undef) else .undef;
        closeScopeTo(depth, mark);
        return out;
    }
    fn makeNativeFn(cb: NapiCallback, data: ?*anyopaque) V {
        const cbp = packPtr(@intFromPtr(cb));
        const datap = packPtr(if (data) |d| @intFromPtr(d) else 0);
        return Callable.make(nativeTrampoline, 64, 0, &.{ cbp[0], cbp[1], datap[0], datap[1] });
    }
    fn hasNamedProp(obj: V, key: []const u8) bool {
        if (obj.isCall()) {
            if (CallableProps.getProps(obj.asCall())) |p| return p.lookup(key) != null or CallableProps.lookupProtoSlot(p, key) != null;
            return eq(u8, key, "length") or eq(u8, key, "name") or eq(u8, key, "prototype");
        }
        const c = obj.asCol();
        if (c.kind == .array) return eq(u8, key, "length") or c.lookup(key) != null or (if (c.props) |p| p.lookup(key) != null else false);
        if (c.kind == .object) {
            if (c.lookup(key) != null or CallableProps.lookupProtoSlot(c, key) != null) return true;
            return LangOps.lookupAccessor(c, "\x00g:", key) != null or LangOps.lookupAccessor(c, "\x00s:", key) != null;
        }
        if (comptime feat.binary) if (c.kind == .bytes) {
            if (eq(u8, key, "length") or eq(u8, key, "byteLength") or eq(u8, key, "byteOffset")) return true;
            return if (Objects.arrayIndex(key)) |idx| idx < c.data.bytes.?.len else false;
        };
        return false;
    }
    fn setPropOrElem(env: ?NapiEnv, object: ?NapiValue, name_z: ?[*:0]const u8, index: u32, is_named: bool, value: ?NapiValue) NapiStatus {
        const obj = reqVal(env, object, !is_named or name_z != null) orelse return .invalid_arg;
        const val = getVal(value) orelse return .invalid_arg;
        if (!isObjLike(obj)) return .object_expected;
        const key: V = if (is_named) RtHelpers.makeStr(std.mem.span(name_z.?)) else num(@floatFromInt(index));
        CollectionOps.define(obj, key, val.read());
        return if (pending != null) .pending_exception else .ok;
    }
    fn getPropOrElem(env: ?NapiEnv, object: ?NapiValue, name_z: ?[*:0]const u8, index: u32, is_named: bool, result: ?*?NapiValue) NapiStatus {
        const obj = reqVal(env, object, result != null and (!is_named or name_z != null)) orelse return .invalid_arg;
        if (!isObjLike(obj)) return .object_expected;
        const key: V = if (is_named) RtHelpers.makeStr(std.mem.span(name_z.?)) else num(@floatFromInt(index));
        return outChecked(env, result, CollectionOps.getBorrowed(obj, key));
    }
    fn definePropKey(d: NapiPropertyDescriptor) ?V {
        if (d.utf8name) |s| return RtHelpers.makeStr(std.mem.span(s));
        return if (d.name) |nv| (if (getVal(nv)) |v| v.read() else null) else null;
    }
    fn makeBuf(env: ?NapiEnv, length: usize, src: ?[*]const u8, is_copy: bool, out_data: ?*?[*]u8, result: ?*?NapiValue) NapiStatus {
        if (env == null or result == null) return .invalid_arg;
        if (comptime !feat.binary) return .generic_failure;
        if (length > BufferBuiltin.max_bytes or (is_copy and length > 0 and src == null)) return .invalid_arg;
        const raw = allocator.alloc(u8, length) catch @panic("out of memory");
        if (is_copy) {
            if (length > 0) @memcpy(raw, src.?[0..length]);
        } else @memset(raw, 0);
        if (out_data) |dp| dp.* = raw.ptr;
        return outVal(env, result, BufferBuiltin.makeFromRaw(raw, true));
    }
    fn makeNamedErrObj(err_name: []const u8, code: ?[]const u8, msg: []const u8) V {
        const err = if (code != null and code.?.len > 0)
            Collection.make(false, &.{ str("name"), str(err_name), str("message"), RtHelpers.makeStr(msg), str("code"), RtHelpers.makeStr(code.?) })
        else
            Collection.make(false, &.{ str("name"), str(err_name), str("message"), RtHelpers.makeStr(msg) });
        err.asCol().is_error = true;
        CallStack.attach(err.asCol());
        return err;
    }
    fn throwNamedC(err_name: []const u8, env: ?NapiEnv, code: ?[*:0]const u8, msg: ?[*:0]const u8) NapiStatus {
        if (env == null or msg == null) return .invalid_arg;
        if (pending != null) return .pending_exception;
        pending = makeNamedErrObj(err_name, if (code) |c| std.mem.span(c) else null, std.mem.span(msg.?));
        return .ok;
    }
    fn throwDlopenFailed(msg: []u8) V {
        const err = Collection.make(false, &.{ str("name"), str("Error"), str("message"), String.adopt(msg), str("code"), str("ERR_DLOPEN_FAILED") });
        err.asCol().is_error = true;
        CallStack.attach(err.asCol());
        pending = err;
        return .undef;
    }
    fn failDlopenFmt(comptime fmt: []const u8, fmt_args: anytype) ?*anyopaque {
        _ = throwDlopenFailed(std.fmt.allocPrint(allocator, fmt, fmt_args) catch @panic("out of memory"));
        return null;
    }
    fn openNativeLib(filename: []const u8, flags: c_int) ?*anyopaque {
        if (std.mem.indexOfScalar(u8, filename, 0) != null) return failDlopenFmt("Invalid addon path containing null byte: {s}", .{filename});
        if (comptime builtin.os.tag == .windows) {
            const wpath = std.unicode.wtf8ToWtf16LeAllocZ(allocator, filename) catch return failDlopenFmt("Invalid addon path: {s}", .{filename});
            defer allocator.free(wpath);
            for (wpath) |*ch| if (ch.* == '/') {
                ch.* = '\\';
            };
            return WinDl.LoadLibraryW(wpath.ptr) orelse failDlopenFmt("Cannot load native addon '{s}' (Win32 error {d})", .{ filename, WinDl.GetLastError() });
        } else {
            const cpath = allocator.dupeZ(u8, filename) catch @panic("out of memory");
            defer allocator.free(cpath);
            return PosixDl.dlopen(cpath.ptr, flags) orelse failDlopenFmt("Cannot load native addon '{s}': {s}", .{ filename, if (PosixDl.dlerror()) |e| std.mem.span(e) else "dlopen failed" });
        }
    }
    fn lookupRegisterSymbol(lib: *anyopaque) ?NapiRegisterFn {
        const raw: ?*anyopaque = if (comptime builtin.os.tag == .windows) WinDl.GetProcAddress(lib, "napi_register_module_v1") else PosixDl.dlsym(lib, "napi_register_module_v1");
        return if (raw) |ptr| @ptrCast(@alignCast(ptr)) else null;
    }

    fn dlopen(args: []const V) V {
        defer Builtins.release(args);
        if (!use_arc) fail("process.dlopen requires ARC");
        const mod_v = Builtins.arg(args, 0);
        const file_v = Builtins.arg(args, 1);
        if (!mod_v.isCol() or mod_v.asCol().kind != .object) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"module\" argument must be of type object");
        if (!file_v.isStr()) return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"filename\" argument must be of type string");
        var flags: c_int = if (comptime builtin.os.tag == .windows) 0 else PosixDl.RTLD_LAZY;
        const flags_v = Builtins.arg(args, 2);
        if (flags_v.isNum() and std.math.isFinite(flags_v.asNum())) flags = @intCast(toInt32(flags_v.asNum()));
        pending_registered_mod = null;
        const lib = openNativeLib(file_v.asStr().bytes, flags) orelse return .undef;
        var init_fn: ?NapiRegisterFn = null;
        if (pending_registered_mod) |pmod| {
            pending_registered_mod = null;
            init_fn = pmod.nm_register_func;
        }
        const register = init_fn orelse lookupRegisterSymbol(lib) orelse {
            closeLib(lib);
            return throwDlopenFailed(std.fmt.allocPrint(allocator, "Module did not self-register: '{s}'", .{file_v.asStr().bytes}) catch @panic("out of memory"));
        };
        loaded_libs.append(allocator, lib) catch @panic("out of memory");
        const exports_v: V = if (mod_v.asCol().lookup("exports")) |slot| slot.read() else blk: {
            const fresh = Collection.make(false, &.{});
            CollectionOps.define(mod_v, str("exports"), fresh.read());
            break :blk fresh;
        };
        const depth = scope_marks.items.len;
        const mark = openScope();
        const exports_h = makeHandle(exports_v);
        const ret_h = register(@ptrCast(&env_sentinel), exports_h);
        if (pending == null and ret_h != null and ret_h.? != exports_h) {
            if (getVal(ret_h)) |new_exp| CollectionOps.define(mod_v, str("exports"), new_exp.read());
        }
        closeScopeTo(depth, mark);
        return .undef;
    }
};

const NapiExports = struct {
    const N = NodeNapi;
    const Env = ?N.NapiEnv;
    const Val = ?N.NapiValue;
    const St = N.NapiStatus;

    pub export fn napi_module_register(mod: ?*N.NapiModule) callconv(.c) void {
        N.pending_registered_mod = mod;
    }
    pub export fn napi_get_version(env: Env, result: ?*u32) callconv(.c) St {
        return N.setOut(u32, env, result, 8);
    }
    pub export fn napi_get_node_version(env: Env, version: ?*?*const N.NapiNodeVersion) callconv(.c) St {
        return N.setOut(?*const N.NapiNodeVersion, env, version, &N.node_version);
    }
    pub export fn napi_open_handle_scope(env: Env, result: ?*?N.NapiHandleScope) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;
        _ = N.openScope();
        result.?.* = @ptrFromInt(N.scope_marks.items.len);
        return .ok;
    }
    pub export fn napi_close_handle_scope(env: Env, scope: ?N.NapiHandleScope) callconv(.c) St {
        if (env == null or scope == null) return .invalid_arg;
        const id = @intFromPtr(scope.?);
        if (id == 0 or id != N.scope_marks.items.len) return .handle_scope_mismatch;
        N.closeScopeTo(id - 1, N.scope_marks.pop().?);
        return .ok;
    }
    pub export fn napi_typeof(env: Env, value: Val, result: ?*N.NapiValueType) callconv(.c) St {
        const v = N.reqVal(env, value, result != null) orelse return .invalid_arg;
        result.?.* = switch (v.view()) {
            .undef => .undefined,
            .nil => .null,
            .boolean => .boolean,
            .num => .number,
            .str => .string,
            .callable => .function,
            .collection => |c| blk: {
                if (comptime feat.bigint) if (c.kind == .bigint) break :blk .bigint;
                if (comptime feat.symbol) if (c.kind == .symbol) break :blk .symbol;
                if (comptime feat.proxy) if (c.kind == .proxy) break :blk if (c.data.proxy.?.is_callable) .function else .object;
                break :blk if (c.is_class) .function else .object;
            },
        };
        return .ok;
    }
    pub export fn napi_get_undefined(env: Env, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, .undef);
    }
    pub export fn napi_get_null(env: Env, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, .nil);
    }
    pub export fn napi_get_boolean(env: Env, value: bool, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, boolean(value));
    }
    pub export fn napi_get_value_bool(env: Env, value: Val, result: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, result != null) orelse return .invalid_arg;
        return if (v.isBool()) N.setOut(bool, env, result, v.asBool()) else .boolean_expected;
    }
    pub export fn napi_create_int32(env: Env, value: i32, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, num(@floatFromInt(value)));
    }
    pub export fn napi_create_uint32(env: Env, value: u32, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, num(@floatFromInt(value)));
    }
    pub export fn napi_create_int64(env: Env, value: i64, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, num(@floatFromInt(value)));
    }
    pub export fn napi_create_double(env: Env, value: f64, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, num(value));
    }
    pub export fn napi_get_value_int32(env: Env, value: Val, result: ?*i32) callconv(.c) St {
        return N.readNumVal(i32, env, value, result);
    }
    pub export fn napi_get_value_uint32(env: Env, value: Val, result: ?*u32) callconv(.c) St {
        return N.readNumVal(u32, env, value, result);
    }
    pub export fn napi_get_value_int64(env: Env, value: Val, result: ?*i64) callconv(.c) St {
        return N.readNumVal(i64, env, value, result);
    }
    pub export fn napi_get_value_double(env: Env, value: Val, result: ?*f64) callconv(.c) St {
        return N.readNumVal(f64, env, value, result);
    }
    pub export fn napi_create_string_utf8(env: Env, str_ptr: ?[*]const u8, length: usize, result: ?*Val) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;
        if (length == 0) return N.outVal(env, result, str(""));
        const ptr = str_ptr orelse return .invalid_arg;
        const len = if (length == N.NAPI_AUTO_LENGTH) N.cStrLen(ptr) else length;
        return N.outVal(env, result, RtHelpers.makeStr(ptr[0..len]));
    }
    pub export fn napi_get_value_string_utf8(env: Env, value: Val, buf: ?[*]u8, bufsize: usize, result: ?*usize) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (!v.isStr()) return .string_expected;
        const bytes = v.asStr().bytes;
        const dst = buf orelse return N.writeOpt(usize, result, bytes.len);
        if (bufsize == 0) return N.writeOpt(usize, result, 0);
        var n = @min(bytes.len, bufsize - 1);
        if (n < bytes.len) while (n > 0 and (bytes[n] & 0xC0) == 0x80) : (n -= 1) {};
        if (n > 0) @memcpy(dst[0..n], bytes[0..n]);
        dst[n] = 0;
        return N.writeOpt(usize, result, n);
    }
    pub export fn napi_coerce_to_string(env: Env, value: Val, result: ?*Val) callconv(.c) St {
        const v = N.reqVal(env, value, result != null) orelse return .invalid_arg;
        return N.outChecked(env, result, NumberBuiltin.stringCall(&.{v.read()}));
    }
    pub export fn napi_strict_equals(env: Env, lhs: Val, rhs: Val, result: ?*bool) callconv(.c) St {
        const a = N.reqVal(env, lhs, result != null) orelse return .invalid_arg;
        const b = N.getVal(rhs) orelse return .invalid_arg;
        return N.setOut(bool, env, result, V.same(a, b));
    }
    pub export fn napi_get_global(env: Env, result: ?*Val) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;
        if (N.global_obj.isUndef()) N.global_obj = Collection.make(false, &.{});
        return N.outVal(env, result, N.global_obj.read());
    }
    pub export fn napi_create_object(env: Env, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, Collection.make(false, &.{}));
    }
    pub export fn napi_set_named_property(env: Env, object: Val, utf8name: ?[*:0]const u8, value: Val) callconv(.c) St {
        return N.setPropOrElem(env, object, utf8name, 0, true, value);
    }
    pub export fn napi_get_named_property(env: Env, object: Val, utf8name: ?[*:0]const u8, result: ?*Val) callconv(.c) St {
        return N.getPropOrElem(env, object, utf8name, 0, true, result);
    }
    pub export fn napi_has_named_property(env: Env, object: Val, utf8name: ?[*:0]const u8, result: ?*bool) callconv(.c) St {
        const obj = N.reqVal(env, object, utf8name != null and result != null) orelse return .invalid_arg;
        return if (N.isObjLike(obj)) N.setOut(bool, env, result, N.hasNamedProp(obj, std.mem.span(utf8name.?))) else .object_expected;
    }
    pub export fn napi_define_properties(env: Env, object: Val, property_count: usize, properties: ?[*]const N.NapiPropertyDescriptor) callconv(.c) St {
        const obj = N.reqVal(env, object, true) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        if (property_count == 0) return .ok;
        for ((properties orelse return .invalid_arg)[0..property_count]) |d| {
            if (d.utf8name == null and d.name == null) return .name_expected;
            const key = N.definePropKey(d) orelse return .invalid_arg;
            if (d.method) |m| {
                CollectionOps.define(obj, key, N.makeNativeFn(m, d.data));
            } else if (d.getter != null or d.setter != null) {
                defer key.drop();
                var kbuf: [64]u8 = undefined;
                const kstr = Collection.property(key, &kbuf);
                if (d.getter) |g| CollectionOps.define(obj, String.concat("\x00g:", kstr), N.makeNativeFn(g, d.data));
                if (d.setter) |s| CollectionOps.define(obj, String.concat("\x00s:", kstr), N.makeNativeFn(s, d.data));
            } else {
                const val: V = if (d.value) |vv| (N.getVal(vv) orelse {
                    key.drop();
                    return .invalid_arg;
                }).read() else .undef;
                CollectionOps.define(obj, key, val);
            }
            if (pending != null) return .pending_exception;
        }
        return .ok;
    }
    pub export fn napi_create_array(env: Env, result: ?*Val) callconv(.c) St {
        return N.outVal(env, result, Collection.make(true, &.{}));
    }
    pub export fn napi_create_array_with_length(env: Env, length: usize, result: ?*Val) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;
        const arr = Collection.make(true, &.{});
        if (length > 0) {
            arr.asCol().allocItems(length);
            @memset(arr.asCol().items, .undef);
        }
        return N.outVal(env, result, arr);
    }
    pub export fn napi_get_array_length(env: Env, value: Val, result: ?*u32) callconv(.c) St {
        const v = N.reqVal(env, value, result != null) orelse return .invalid_arg;
        if (!v.isCol() or v.asCol().kind != .array) return .array_expected;
        return N.setOut(u32, env, result, @intCast(v.asCol().items.len));
    }
    pub export fn napi_set_element(env: Env, object: Val, index: u32, value: Val) callconv(.c) St {
        return N.setPropOrElem(env, object, null, index, false, value);
    }
    pub export fn napi_get_element(env: Env, object: Val, index: u32, result: ?*Val) callconv(.c) St {
        return N.getPropOrElem(env, object, null, index, false, result);
    }
    pub export fn napi_is_array(env: Env, value: Val, result: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, result != null) orelse return .invalid_arg;
        return N.setOut(bool, env, result, v.isCol() and v.asCol().kind == .array);
    }
    pub export fn napi_create_buffer(env: Env, length: usize, data: ?*?[*]u8, result: ?*Val) callconv(.c) St {
        return N.makeBuf(env, length, null, false, data, result);
    }
    pub export fn napi_create_buffer_copy(env: Env, length: usize, data: ?[*]const u8, result_data: ?*?[*]u8, result: ?*Val) callconv(.c) St {
        return N.makeBuf(env, length, data, true, result_data, result);
    }
    pub export fn napi_get_buffer_info(env: Env, value: Val, data: ?*?[*]u8, length: ?*usize) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (comptime !feat.binary) return .object_expected;
        if (!v.isCol() or v.asCol().kind != .bytes) return .object_expected;
        const s = v.asCol().data.bytes.?.slice();
        if (data) |dp| dp.* = s.ptr;
        return N.writeOpt(usize, length, s.len);
    }
    pub export fn napi_is_buffer(env: Env, value: Val, result: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, result != null) orelse return .invalid_arg;
        return N.setOut(bool, env, result, if (comptime feat.binary) v.isCol() and v.asCol().kind == .bytes and v.asCol().data.bytes.?.is_buffer else false);
    }
    pub export fn napi_create_function(env: Env, utf8name: ?[*]const u8, length: usize, cb: ?N.NapiCallback, data: ?*anyopaque, result: ?*Val) callconv(.c) St {
        _ = .{ utf8name, length };
        if (env == null or cb == null or result == null) return .invalid_arg;
        return N.outVal(env, result, N.makeNativeFn(cb.?, data));
    }
    pub export fn napi_get_cb_info(env: Env, cbinfo: ?N.NapiCallbackInfo, argc: ?*usize, args_out: ?[*]Val, this_arg: ?*Val, data: ?*?*anyopaque) callconv(.c) St {
        if (env == null or cbinfo == null) return .invalid_arg;
        const info: *const N.CbInfo = @ptrCast(@alignCast(cbinfo.?));
        if (argc) |ac| {
            const wanted = ac.*;
            if (args_out) |av| {
                const copy_n = @min(wanted, info.args.len);
                for (0..copy_n) |i| av[i] = N.makeHandle(info.args[i].read());
                for (copy_n..wanted) |i| av[i] = N.makeHandle(.undef);
            }
            ac.* = info.args.len;
        }
        if (this_arg) |ta| ta.* = N.makeHandle(info.this_v.read());
        if (data) |dp| dp.* = info.data;
        return .ok;
    }
    pub export fn napi_call_function(env: Env, recv: Val, func: Val, argc: usize, args_in: ?[*]const Val, result: ?*Val) callconv(.c) St {
        const fn_v = N.reqVal(env, func, argc == 0 or args_in != null) orelse return .invalid_arg;
        if (!fn_v.isCall()) return .function_expected;
        const recv_v: V = if (recv) |r| (N.getVal(r) orelse return .invalid_arg) else .undef;
        const call_args = allocator.alloc(V, argc) catch @panic("out of memory");
        defer allocator.free(call_args);
        for (0..argc) |i| {
            const av = N.getVal(args_in.?[i]) orelse {
                Builtins.release(call_args[0..i]);
                return .invalid_arg;
            };
            call_args[i] = av.read();
        }
        const res = fn_v.asCall().callWithReceiver(recv_v, call_args);
        if (pending != null) {
            res.drop();
            return .pending_exception;
        }
        if (result) |r| r.* = N.makeHandle(res) else res.drop();
        return .ok;
    }
    pub export fn napi_create_error(env: Env, code: Val, msg: Val, result: ?*Val) callconv(.c) St {
        const msg_v = N.reqVal(env, msg, result != null) orelse return .invalid_arg;
        if (!msg_v.isStr()) return .string_expected;
        const code_s: ?[]const u8 = if (code) |cv| blk: {
            const cval = N.getVal(cv) orelse return .invalid_arg;
            if (!cval.isStr()) return .string_expected;
            break :blk cval.asStr().bytes;
        } else null;
        return N.outVal(env, result, N.makeNamedErrObj("Error", code_s, msg_v.asStr().bytes));
    }
    pub export fn napi_throw(env: Env, err_val: Val) callconv(.c) St {
        const v = N.reqVal(env, err_val, true) orelse return .invalid_arg;
        if (pending != null) return .pending_exception;
        pending = v.read();
        return .ok;
    }
    pub export fn napi_throw_error(env: Env, code: ?[*:0]const u8, msg: ?[*:0]const u8) callconv(.c) St {
        return N.throwNamedC("Error", env, code, msg);
    }
    pub export fn napi_throw_type_error(env: Env, code: ?[*:0]const u8, msg: ?[*:0]const u8) callconv(.c) St {
        return N.throwNamedC("TypeError", env, code, msg);
    }
    pub export fn napi_throw_range_error(env: Env, code: ?[*:0]const u8, msg: ?[*:0]const u8) callconv(.c) St {
        return N.throwNamedC("RangeError", env, code, msg);
    }
    pub export fn napi_is_exception_pending(env: Env, result: ?*bool) callconv(.c) St {
        return N.setOut(bool, env, result, pending != null);
    }
    pub export fn napi_get_and_clear_last_exception(env: Env, result: ?*Val) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;
        return N.outVal(env, result, if (pending != null) Flow.caught() else .undef);
    }
};
