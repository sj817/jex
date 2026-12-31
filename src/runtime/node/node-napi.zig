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
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const NapiExports = _zls.NapiExports;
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

    const NapiStatus = enum(c_int) {
        ok = 0,
        invalid_arg = 1,
        object_expected = 2,
        string_expected = 3,
        name_expected = 4,
        function_expected = 5,
        number_expected = 6,
        boolean_expected = 7,
        array_expected = 8,
        generic_failure = 9,
        pending_exception = 10,
        cancelled = 11,
        escape_called_twice = 12,
        handle_scope_mismatch = 13,
        callback_scope_mismatch = 14,
        queue_full = 15,
        closing = 16,
        bigint_expected = 17,
        date_expected = 18,
        arraybuffer_expected = 19,
        detachable_arraybuffer_expected = 20,
        would_deadlock = 21,
        no_external_buffers_allowed = 22,
        cannot_run_js = 23,
    };

    const NapiValueType = enum(c_int) {
        undefined = 0,
        null = 1,
        boolean = 2,
        number = 3,
        string = 4,
        symbol = 5,
        object = 6,
        function = 7,
        external = 8,
        bigint = 9,
    };
    const NapiCallback = *const fn (?NapiEnv, ?NapiCallbackInfo) callconv(.c) ?NapiValue;
    const NapiRegisterFn = *const fn (?NapiEnv, ?NapiValue) callconv(.c) ?NapiValue;

    const NapiPropertyDescriptor = extern struct {
        utf8name: ?[*:0]const u8,
        name: ?NapiValue,
        method: ?NapiCallback,
        getter: ?NapiCallback,
        setter: ?NapiCallback,
        value: ?NapiValue,
        attributes: u32,
        data: ?*anyopaque,
    };

    const NapiModule = extern struct {
        nm_version: c_int,
        nm_flags: u32,
        nm_filename: ?[*:0]const u8,
        nm_register_func: ?NapiRegisterFn,
        nm_modname: ?[*:0]const u8,
        nm_priv: ?*anyopaque,
        reserved: [4]?*anyopaque,
    };

    const NapiNodeVersion = extern struct {
        major: u32,
        minor: u32,
        patch: u32,
        release: [*:0]const u8,
    };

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
            if (CallableProps.getProps(obj.asCall())) |p| {
                return p.lookup(key) != null or CallableProps.lookupProtoSlot(p, key) != null;
            }
            return eq(u8, key, "length") or eq(u8, key, "name") or eq(u8, key, "prototype");
        }
        const c = obj.asCol();
        if (c.kind == .array) {
            return eq(u8, key, "length") or c.lookup(key) != null or (if (c.props) |p| p.lookup(key) != null else false);
        }
        if (c.kind == .object) {
            if (c.lookup(key) != null or CallableProps.lookupProtoSlot(c, key) != null) {
                return true;
            }
            return LangOps.lookupAccessor(c, "\x00g:", key) != null or LangOps.lookupAccessor(c, "\x00s:", key) != null;
        }
        if (comptime feat.binary) {
            if (c.kind == .bytes) {
                if (eq(u8, key, "length") or eq(u8, key, "byteLength") or eq(u8, key, "byteOffset")) {
                    return true;
                }
                return if (Objects.arrayIndex(key)) |idx| idx < c.data.bytes.?.len else false;
            }
        }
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
        if (length > BufferBuiltin.max_bytes or (is_copy and length > 0 and src == null)) {
            return .invalid_arg;
        }
        const raw = allocator.alloc(u8, length) catch @panic("out of memory");
        if (is_copy) {
            if (length > 0) @memcpy(raw, src.?[0..length]);
        } else @memset(raw, 0);
        if (out_data) |dp| dp.* = raw.ptr;
        return outVal(env, result, BufferBuiltin.makeFromRaw(raw, true));
    }

    fn makeNamedErrObj(err_name: []const u8, code: ?[]const u8, msg: []const u8) V {
        const err = if (code != null and code.?.len > 0)
            Collection.make(false, &.{
                str("name"),
                str(err_name),
                str("message"),
                RtHelpers.makeStr(msg),
                str("code"),
                RtHelpers.makeStr(code.?),
            })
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
        const err = Collection.make(false, &.{
            str("name"),
            str("Error"),
            str("message"),
            String.adopt(msg),
            str("code"),
            str("ERR_DLOPEN_FAILED"),
        });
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
        if (std.mem.indexOfScalar(u8, filename, 0) != null) {
            return failDlopenFmt("Invalid addon path containing null byte: {s}", .{filename});
        }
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
        if (!mod_v.isCol() or mod_v.asCol().kind != .object) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"module\" argument must be of type object");
        }
        if (!file_v.isStr()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"filename\" argument must be of type string");
        }
        var flags: c_int = if (comptime builtin.os.tag == .windows) 0 else PosixDl.RTLD_LAZY;
        const flags_v = Builtins.arg(args, 2);
        if (flags_v.isNum() and std.math.isFinite(flags_v.asNum())) {
            flags = @intCast(toInt32(flags_v.asNum()));
        }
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
            if (getVal(ret_h)) |new_exp| {
                CollectionOps.define(mod_v, str("exports"), new_exp.read());
            }
        }
        closeScopeTo(depth, mark);
        return .undef;
    }
};
