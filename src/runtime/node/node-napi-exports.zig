// Node-API (N-API v8) core value, scope, string, object, array, and function exports.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const LangOps = _zls.LangOps;
const NodeNapi = _zls.NodeNapi;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const ObjectsEnum = _zls.ObjectsEnum;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const SymbolObj = _zls.SymbolObj;
const SymbolRuntime = _zls.SymbolRuntime;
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
        const m = mod orelse return;
        if (m.nm_version < 1) return;
        N.mod_stack.append(allocator, m) catch @panic("out of memory");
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

    pub export fn napi_open_escapable_handle_scope(
        env: Env,
        result: ?*?N.NapiEscapableHandleScope,
    ) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;
        const mark = N.openScope();
        const depth = N.scope_marks.items.len;
        N.esc_scopes.append(allocator, .{ .depth = depth, .mark = mark, .escaped = false }) catch
            @panic("out of memory");
        result.?.* = @ptrFromInt(N.esc_scopes.items.len);
        return .ok;
    }

    pub export fn napi_close_escapable_handle_scope(
        env: Env,
        scope: ?N.NapiEscapableHandleScope,
    ) callconv(.c) St {
        if (env == null or scope == null) return .invalid_arg;
        const id = @intFromPtr(scope.?);
        if (id == 0 or id != N.esc_scopes.items.len) return .handle_scope_mismatch;
        const es = N.esc_scopes.pop().?;
        if (es.depth != N.scope_marks.items.len) return .handle_scope_mismatch;
        N.closeScopeTo(es.depth - 1, N.scope_marks.pop().?);
        return .ok;
    }

    pub export fn napi_escape_handle(
        env: Env,
        scope: ?N.NapiEscapableHandleScope,
        escapee: Val,
        result: ?*Val,
    ) callconv(.c) St {
        if (env == null or scope == null or result == null) return .invalid_arg;
        const id = @intFromPtr(scope.?);
        if (id == 0 or id > N.esc_scopes.items.len) return .handle_scope_mismatch;
        const es = &N.esc_scopes.items[id - 1];
        if (es.escaped) return .escape_called_twice;
        const v = N.getVal(escapee) orelse return .invalid_arg;
        es.escaped = true;
        const kept = v.read();
        if (es.mark < N.handles.items.len) {
            N.handles.items[es.mark].drop();
            N.handles.items[es.mark] = kept;
            result.?.* = @ptrFromInt(es.mark + 1);
            es.mark += 1;
            return .ok;
        }
        result.?.* = N.makeHandle(kept);
        es.mark = N.handles.items.len;
        return .ok;
    }

    pub export fn napi_open_callback_scope(
        env: Env,
        _: Val,
        _: ?N.NapiAsyncContext,
        result: ?*?N.NapiCallbackScope,
    ) callconv(.c) St {
        if (env == null or result == null) return .invalid_arg;
        N.callback_scope_depth += 1;
        result.?.* = @ptrFromInt(N.callback_scope_depth);
        return .ok;
    }

    pub export fn napi_close_callback_scope(env: Env, scope: ?N.NapiCallbackScope) callconv(.c) St {
        if (env == null or scope == null) return .invalid_arg;
        const id = @intFromPtr(scope.?);
        if (id == 0 or id != N.callback_scope_depth) return .callback_scope_mismatch;
        N.callback_scope_depth -= 1;
        return .ok;
    }

    pub export fn napi_set_instance_data(
        env: Env,
        data: ?*anyopaque,
        fin: ?N.NapiFinalize,
        hint: ?*anyopaque,
    ) callconv(.c) St {
        if (env == null) return .invalid_arg;
        N.instance_data = data;
        N.instance_finalize = fin;
        N.instance_hint = hint;
        return .ok;
    }

    pub export fn napi_get_instance_data(env: Env, data: ?*?*anyopaque) callconv(.c) St {
        return N.setOut(?*anyopaque, env, data, N.instance_data);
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
                        if (c.data.proxy.?.is_callable) break :blk .function;
                        break :blk .object;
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
        if (v.isBool()) return N.setOut(bool, env, result, v.asBool());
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
        p: ?[*]const u8,
        len: usize,
        out: ?*Val,
    ) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        if (len == 0) return N.outVal(env, out, str(""));
        const ptr = p orelse return .invalid_arg;
        const n = if (len == N.NAPI_AUTO_LENGTH) N.cStrLen(ptr) else len;
        return N.outVal(env, out, RtHelpers.makeStr(ptr[0..n]));
    }

    pub export fn napi_create_string_latin1(
        env: Env,
        p: ?[*]const u8,
        len: usize,
        out: ?*Val,
    ) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        if (len == 0) return N.outVal(env, out, str(""));
        const ptr = p orelse return .invalid_arg;
        const n = if (len == N.NAPI_AUTO_LENGTH) N.cStrLen(ptr) else len;
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        for (ptr[0..n]) |b| {
            var ubuf: [2]u8 = undefined;
            const k = std.unicode.utf8Encode(b, &ubuf) catch 1;
            buf.appendSlice(allocator, ubuf[0..k]) catch @panic("out of memory");
        }
        return N.outVal(env, out, RtHelpers.makeStr(buf.items));
    }

    pub export fn napi_create_string_utf16(
        env: Env,
        p: ?[*]const u16,
        len: usize,
        out: ?*Val,
    ) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        if (len == 0) return N.outVal(env, out, str(""));
        const ptr = p orelse return .invalid_arg;
        const n = if (len == N.NAPI_AUTO_LENGTH) N.cStrLen16(ptr) else len;
        const utf8 = std.unicode.wtf16LeToWtf8Alloc(allocator, ptr[0..n]) catch return .generic_failure;
        return N.outVal(env, out, String.adopt(utf8));
    }

    pub export fn napi_get_value_string_utf8(
        env: Env,
        value: Val,
        buf: ?[*]u8,
        sz: usize,
        out: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (!v.isStr()) return .string_expected;
        const bytes = v.asStr().bytes;
        const dst = buf orelse return N.writeOpt(usize, out, bytes.len);
        if (sz == 0) return N.writeOpt(usize, out, 0);
        var n = @min(bytes.len, sz - 1);
        if (n < bytes.len) {
            while (n > 0 and (bytes[n] & 0xC0) == 0x80) : (n -= 1) {}
        }
        if (n > 0) @memcpy(dst[0..n], bytes[0..n]);
        dst[n] = 0;
        return N.writeOpt(usize, out, n);
    }

    pub export fn napi_get_value_string_latin1(
        env: Env,
        value: Val,
        buf: ?[*]u8,
        sz: usize,
        out: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (!v.isStr()) return .string_expected;
        var it = std.unicode.Utf8View.initUnchecked(v.asStr().bytes).iterator();
        if (buf == null) {
            var c: usize = 0;
            while (it.nextCodepoint()) |_| c += 1;
            return N.writeOpt(usize, out, c);
        }
        if (sz == 0) return N.writeOpt(usize, out, 0);
        var w: usize = 0;
        while (it.nextCodepoint()) |cp| {
            if (w + 1 >= sz) break;
            buf.?[w] = if (cp <= 0xFF) @intCast(cp) else '?';
            w += 1;
        }
        buf.?[w] = 0;
        return N.writeOpt(usize, out, w);
    }

    pub export fn napi_get_value_string_utf16(
        env: Env,
        value: Val,
        buf: ?[*]u16,
        sz: usize,
        out: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (!v.isStr()) return .string_expected;
        const u16s = std.unicode.wtf8ToWtf16LeAlloc(allocator, v.asStr().bytes) catch return .generic_failure;
        defer allocator.free(u16s);
        const dst = buf orelse return N.writeOpt(usize, out, u16s.len);
        if (sz == 0) return N.writeOpt(usize, out, 0);
        const n = @min(u16s.len, sz - 1);
        if (n > 0) @memcpy(dst[0..n], u16s[0..n]);
        dst[n] = 0;
        return N.writeOpt(usize, out, n);
    }

    pub export fn napi_create_symbol(env: Env, desc_h: Val, out: ?*Val) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        if (comptime !feat.symbol) return .generic_failure;
        var desc: ?[]const u8 = null;
        if (desc_h) |dh| {
            const dv = N.getVal(dh) orelse return .invalid_arg;
            if (!dv.isUndef()) {
                if (!dv.isStr()) return .string_expected;
                desc = dv.asStr().bytes;
            }
        }
        SymbolRuntime.next_id += 1;
        return N.outVal(env, out, SymbolRuntime.make(SymbolObj.create(SymbolRuntime.next_id, desc)));
    }

    pub export fn napi_coerce_to_string(env: Env, value: Val, out: ?*Val) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.outChecked(env, out, NumberBuiltin.stringCall(&.{v.read()}));
    }

    pub export fn napi_coerce_to_bool(env: Env, value: Val, out: ?*Val) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.outVal(env, out, boolean(v.truthy()));
    }

    pub export fn napi_coerce_to_number(env: Env, value: Val, out: ?*Val) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.outChecked(env, out, num(NumberBuiltin.toNumber(v)));
    }

    pub export fn napi_coerce_to_object(env: Env, value: Val, out: ?*Val) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        if (v.isUndef() or v.isNil()) return .object_expected;
        if (N.isObjLike(v)) return N.outVal(env, out, v.read());
        return N.outVal(env, out, Collection.make(false, &.{}));
    }

    pub export fn napi_strict_equals(env: Env, lhs: Val, rhs: Val, out: ?*bool) callconv(.c) St {
        const a = N.reqVal(env, lhs, out != null) orelse return .invalid_arg;
        const b = N.getVal(rhs) orelse return .invalid_arg;
        return N.setOut(bool, env, out, V.same(a, b));
    }

    pub export fn napi_get_global(env: Env, out: ?*Val) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        return N.outVal(env, out, Objects.protoSentinel(5, &.{}));
    }

    pub export fn napi_create_object(env: Env, out: ?*Val) callconv(.c) St {
        return N.outVal(env, out, Collection.make(false, &.{}));
    }

    pub export fn napi_set_named_property(
        env: Env,
        obj: Val,
        name: ?[*:0]const u8,
        val: Val,
    ) callconv(.c) St {
        return N.setPropOrElem(env, obj, name, 0, true, val);
    }

    pub export fn napi_get_named_property(
        env: Env,
        obj: Val,
        name: ?[*:0]const u8,
        out: ?*Val,
    ) callconv(.c) St {
        return N.getPropOrElem(env, obj, name, 0, true, out);
    }

    pub export fn napi_has_named_property(
        env: Env,
        obj: Val,
        name: ?[*:0]const u8,
        out: ?*bool,
    ) callconv(.c) St {
        const o = N.reqVal(env, obj, name != null and out != null) orelse return .invalid_arg;
        if (!N.isObjLike(o)) return .object_expected;
        return N.setOut(bool, env, out, N.hasNamedProp(o, std.mem.span(name.?)));
    }

    pub export fn napi_set_property(env: Env, obj_h: Val, key: Val, val: Val) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, true) orelse return .invalid_arg;
        const kv = N.getVal(key) orelse return .invalid_arg;
        const vv = N.getVal(val) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        CollectionOps.define(obj, kv.read(), vv.read());
        return if (pending != null) .pending_exception else .ok;
    }

    pub export fn napi_get_property(env: Env, obj_h: Val, key: Val, out: ?*Val) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, out != null) orelse return .invalid_arg;
        const kv = N.getVal(key) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        return N.outChecked(env, out, CollectionOps.getBorrowed(obj, kv.read()));
    }

    pub export fn napi_has_property(env: Env, obj_h: Val, key: Val, out: ?*bool) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, out != null) orelse return .invalid_arg;
        const kv = N.getVal(key) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        var kbuf: [64]u8 = undefined;
        return N.setOut(bool, env, out, N.hasNamedProp(obj, Collection.property(kv, &kbuf)));
    }

    pub export fn napi_has_own_property(env: Env, obj_h: Val, key: Val, out: ?*bool) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, out != null) orelse return .invalid_arg;
        const kv = N.getVal(key) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        var kbuf: [64]u8 = undefined;
        const has = obj.isCol() and obj.asCol().lookup(Collection.property(kv, &kbuf)) != null;
        return N.setOut(bool, env, out, has);
    }

    pub export fn napi_delete_property(env: Env, obj_h: Val, key: Val, out: ?*bool) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, true) orelse return .invalid_arg;
        const kv = N.getVal(key) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        const ok_v = LangOps.deleteProp(obj.read(), kv.read());
        if (pending != null) return .pending_exception;
        return N.writeOpt(bool, out, ok_v.truthy());
    }

    pub export fn napi_get_property_names(env: Env, obj_h: Val, out: ?*Val) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, out != null) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        var args = [_]V{obj.read()};
        return N.outChecked(env, out, ObjectsEnum.objectEnum(.keys, &args));
    }

    pub export fn napi_get_all_property_names(
        env: Env,
        obj: Val,
        _: u32,
        _: u32,
        _: u32,
        out: ?*Val,
    ) callconv(.c) St {
        return napi_get_property_names(env, obj, out);
    }

    pub export fn napi_create_date(env: Env, time: f64, out: ?*Val) callconv(.c) St {
        return N.outVal(env, out, Collection.makeDate(time));
    }

    pub export fn napi_get_date_value(env: Env, value: Val, out: ?*f64) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        if (!v.isCol() or v.asCol().kind != .date) return .date_expected;
        return N.setOut(f64, env, out, v.asCol().data.time_ms);
    }

    pub export fn napi_is_date(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.setOut(bool, env, out, v.isCol() and v.asCol().kind == .date);
    }

    pub export fn napi_run_script(env: Env, script: Val, out: ?*Val) callconv(.c) St {
        const v = N.reqVal(env, script, out != null) orelse return .invalid_arg;
        if (!v.isStr()) return .string_expected;
        return .generic_failure;
    }
};
// @jex-rt:end
