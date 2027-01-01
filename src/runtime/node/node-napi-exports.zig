// Node-API (N-API) C ABI exported symbols.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const NodeNapi = _zls.NodeNapi;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NapiExports = struct {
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
                if (comptime feat.bigint) {
                    if (c.kind == .bigint) break :blk .bigint;
                }

                if (comptime feat.symbol) {
                    if (c.kind == .symbol) break :blk .symbol;
                }

                if (comptime feat.proxy) {
                    if (c.kind == .proxy) {
                        break :blk if (c.data.proxy.?.is_callable) .function;
                    } else {
                        .object;
                    }
                }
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

        if (v.isBool()) {
            return N.setOut(bool, env, result, v.asBool());
        }

        return .boolean_expected;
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

    pub export fn napi_create_string_utf8(
        env: Env,
        str_ptr: ?[*]const u8,
        length: usize,
        result: ?*Val,
    ) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;

        if (length == 0) return N.outVal(env, result, str(""));
        const ptr = str_ptr orelse return .invalid_arg;
        const len = if (length == N.NAPI_AUTO_LENGTH) N.cStrLen(ptr) else length;
        return N.outVal(env, result, RtHelpers.makeStr(ptr[0..len]));
    }

    pub export fn napi_get_value_string_utf8(
        env: Env,
        value: Val,
        buf: ?[*]u8,
        bufsize: usize,
        result: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (!v.isStr()) return .string_expected;
        const bytes = v.asStr().bytes;
        const dst = buf orelse return N.writeOpt(usize, result, bytes.len);
        if (bufsize == 0) return N.writeOpt(usize, result, 0);
        var n = @min(bytes.len, bufsize - 1);
        if (n < bytes.len) {
            while (n > 0 and (bytes[n] & 0xC0) == 0x80) : (n -= 1) {}
        }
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

    pub export fn napi_set_named_property(
        env: Env,
        object: Val,
        utf8name: ?[*:0]const u8,
        value: Val,
    ) callconv(.c) St {
        return N.setPropOrElem(env, object, utf8name, 0, true, value);
    }

    pub export fn napi_get_named_property(
        env: Env,
        object: Val,
        utf8name: ?[*:0]const u8,
        result: ?*Val,
    ) callconv(.c) St {
        return N.getPropOrElem(env, object, utf8name, 0, true, result);
    }

    pub export fn napi_has_named_property(
        env: Env,
        object: Val,
        utf8name: ?[*:0]const u8,
        result: ?*bool,
    ) callconv(.c) St {
        const obj = N.reqVal(env, object, utf8name != null and result != null) orelse return .invalid_arg;
        if (N.isObjLike(obj)) {
            return N.setOut(bool, env, result, N.hasNamedProp(obj, std.mem.span(utf8name.?)));
        }
        return .object_expected;
    }

    pub export fn napi_define_properties(
        env: Env,
        object: Val,
        property_count: usize,
        properties: ?[*]const N.NapiPropertyDescriptor,
    ) callconv(.c) St {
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
                if (d.getter) |g| {
                    CollectionOps.define(obj, String.concat("\x00g:", kstr), N.makeNativeFn(g, d.data));
                }
                if (d.setter) |s| {
                    CollectionOps.define(obj, String.concat("\x00s:", kstr), N.makeNativeFn(s, d.data));
                }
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

    pub export fn napi_create_buffer_copy(
        env: Env,
        length: usize,
        data: ?[*]const u8,
        result_data: ?*?[*]u8,
        result: ?*Val,
    ) callconv(.c) St {
        return N.makeBuf(env, length, data, true, result_data, result);
    }

    pub export fn napi_get_buffer_info(
        env: Env,
        value: Val,
        data: ?*?[*]u8,
        length: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (comptime !feat.binary) return .object_expected;
        if (!v.isCol() or v.asCol().kind != .bytes) return .object_expected;
        const s = v.asCol().data.bytes.?.slice();
        if (data) |dp| dp.* = s.ptr;
        return N.writeOpt(usize, length, s.len);
    }

    pub export fn napi_is_buffer(env: Env, value: Val, result: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, result != null) orelse return .invalid_arg;
        return N.setOut(
            bool,
            env,
            result,
            blk: {
                if (comptime feat.binary) {
                    break :blk v.isCol() and v.asCol().kind == .bytes and v.asCol().data.bytes.?.is_buffer;
                }
                break :blk false;
            },
        );
    }

    pub export fn napi_create_function(
        env: Env,
        utf8name: ?[*]const u8,
        length: usize,
        cb: ?N.NapiCallback,
        data: ?*anyopaque,
        result: ?*Val,
    ) callconv(.c) St {
        _ = .{ utf8name, length };
        if (env == null or cb == null or result == null) return .invalid_arg;
        return N.outVal(env, result, N.makeNativeFn(cb.?, data));
    }

    pub export fn napi_get_cb_info(
        env: Env,
        cbinfo: ?N.NapiCallbackInfo,
        argc: ?*usize,
        args_out: ?[*]Val,
        this_arg: ?*Val,
        data: ?*?*anyopaque,
    ) callconv(.c) St {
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

    pub export fn napi_call_function(
        env: Env,
        recv: Val,
        func: Val,
        argc: usize,
        args_in: ?[*]const Val,
        result: ?*Val,
    ) callconv(.c) St {
        const fn_v = N.reqVal(env, func, argc == 0 or args_in != null) orelse return .invalid_arg;
        if (!fn_v.isCall()) return .function_expected;
        const recv_v: V = blk: {
            if (recv) |r| {
                break :blk (N.getVal(r) orelse return .invalid_arg);
            } else {
                break :blk .undef;
            }
        };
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

    fn failDlopenFmt(comptime fmt: []const u8, fmt_args: anytype) ?*anyopaque {
        _ = N.throwDlopenFailed(std.fmt.allocPrint(allocator, fmt, fmt_args) catch @panic("out of memory"));
        return null;
    }

    fn openNativeLib(filename: []const u8, flags: c_int) ?*anyopaque {
        if (std.mem.indexOfScalar(u8, filename, 0) != null) {
            return failDlopenFmt("Invalid addon path containing null byte: {s}", .{filename});
        }
        if (comptime N.builtin.os.tag == .windows) {
            const wpath = std.unicode.wtf8ToWtf16LeAllocZ(allocator, filename) catch
                return failDlopenFmt("Invalid addon path: {s}", .{filename});
            defer allocator.free(wpath);
            for (wpath) |*ch| if (ch.* == '/') {
                ch.* = '\\';
            };
            return N.WinDl.LoadLibraryW(wpath.ptr) orelse
                failDlopenFmt(
                    "Cannot load native addon '{s}' (Win32 error {d})",
                    .{ filename, N.WinDl.GetLastError() },
                );
        } else {
            const cpath = allocator.dupeZ(u8, filename) catch @panic("out of memory");
            defer allocator.free(cpath);
            return N.PosixDl.dlopen(cpath.ptr, flags) orelse
                failDlopenFmt(
                    "Cannot load native addon '{s}': {s}",
                    .{
                        filename,
                        err_blk: {
                            if (N.PosixDl.dlerror()) |e| break :err_blk std.mem.span(e);
                            break :err_blk "dlopen failed";
                        },
                    },
                );
        }
    }

    fn lookupRegisterSymbol(lib: *anyopaque) ?N.NapiRegisterFn {
        const raw: ?*anyopaque =
            if (comptime N.builtin.os.tag == .windows) N.WinDl.GetProcAddress(
                lib,
                "napi_register_module_v1",
            ) else N.PosixDl.dlsym(lib, "napi_register_module_v1");
        if (raw) |ptr| {
            return @ptrCast(@alignCast(ptr));
        } else {
            return null;
        }
    }

    pub export fn napi_throw_range_error(
        env: Env,
        code: ?[*:0]const u8,
        msg: ?[*:0]const u8,
    ) callconv(.c) St {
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
// @jex-rt:end
