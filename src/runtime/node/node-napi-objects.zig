// Node-API (N-API v8) objects, arrays, functions, classes, refs, wrap, externals, and type tags.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const LangOps = _zls.LangOps;
const NodeNapi = _zls.NodeNapi;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NapiObjects = struct {
    const N = NodeNapi;
    const Env = ?N.NapiEnv;
    const Val = ?N.NapiValue;
    const St = N.NapiStatus;

    const RefEntry = struct { val: V, count: u32, alive: bool };
    const WrapEntry = struct { data: ?*anyopaque, fin: ?N.NapiFinalize, hint: ?*anyopaque };
    const ExtEntry = struct { data: ?*anyopaque, fin: ?N.NapiFinalize, hint: ?*anyopaque };

    var wraps: std.AutoHashMapUnmanaged(u64, WrapEntry) = .empty;
    var externals: std.AutoHashMapUnmanaged(u64, ExtEntry) = .empty;
    var type_tags: std.AutoHashMapUnmanaged(u64, N.NapiTypeTag) = .empty;
    var external_mem_delta: i64 = 0;

    fn cleanup() void {
        const env: Env = @ptrCast(&N.env_sentinel);
        var wit = wraps.valueIterator();
        while (wit.next()) |e| {
            if (e.fin) |f| f(env, e.data, e.hint);
        }
        wraps.deinit(allocator);
        wraps = .empty;
        var eit = externals.valueIterator();
        while (eit.next()) |e| {
            if (e.fin) |f| f(env, e.data, e.hint);
        }
        externals.deinit(allocator);
        externals = .empty;
        type_tags.deinit(allocator);
        type_tags = .empty;
        external_mem_delta = 0;
    }

    pub export fn napi_define_properties(
        env: Env,
        obj_h: Val,
        count: usize,
        props: ?[*]const N.NapiPropertyDescriptor,
    ) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, true) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        if (count == 0) return .ok;
        for ((props orelse return .invalid_arg)[0..count]) |d| {
            if (d.utf8name == null and d.name == null) return .name_expected;
            const key = if (d.utf8name) |s|
                RtHelpers.makeStr(std.mem.span(s))
            else
                (N.getVal(d.name) orelse return .invalid_arg).read();
            if (d.method) |m| {
                const nm: ?[]const u8 = nm_b: {
                    if (d.utf8name) |s| break :nm_b std.mem.span(s);
                    break :nm_b null;
                };
                CollectionOps.define(obj, key, N.makeNamedNativeFn(m, d.data, nm));
            } else if (d.getter != null or d.setter != null) {
                defer key.drop();
                var kbuf: [64]u8 = undefined;
                const kstr = Collection.property(key, &kbuf);
                obj.asCol().has_accessor = true;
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

    pub export fn napi_create_array(env: Env, out: ?*Val) callconv(.c) St {
        return N.outVal(env, out, Collection.make(true, &.{}));
    }

    pub export fn napi_create_array_with_length(env: Env, length: usize, out: ?*Val) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        const arr = Collection.make(true, &.{});
        if (length > 0) {
            arr.asCol().allocItems(length);
            @memset(arr.asCol().items, .undef);
        }
        return N.outVal(env, out, arr);
    }

    pub export fn napi_get_array_length(env: Env, value: Val, out: ?*u32) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        if (!v.isCol() or v.asCol().kind != .array) return .array_expected;
        return N.setOut(u32, env, out, @intCast(v.asCol().items.len));
    }

    pub export fn napi_set_element(env: Env, obj: Val, idx: u32, val: Val) callconv(.c) St {
        return N.setPropOrElem(env, obj, null, idx, false, val);
    }

    pub export fn napi_get_element(env: Env, obj: Val, idx: u32, out: ?*Val) callconv(.c) St {
        return N.getPropOrElem(env, obj, null, idx, false, out);
    }

    pub export fn napi_has_element(env: Env, obj_h: Val, idx: u32, out: ?*bool) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, out != null) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        if (obj.isCol() and obj.asCol().kind == .array) {
            return N.setOut(bool, env, out, idx < obj.asCol().items.len);
        }
        var buf: [16]u8 = undefined;
        const ks = std.fmt.bufPrint(&buf, "{d}", .{idx}) catch return .generic_failure;
        return N.setOut(bool, env, out, N.hasNamedProp(obj, ks));
    }

    pub export fn napi_delete_element(env: Env, obj_h: Val, idx: u32, out: ?*bool) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, true) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        const ok_v = LangOps.deleteProp(obj.read(), num(@floatFromInt(idx)));
        if (pending != null) return .pending_exception;
        return N.writeOpt(bool, out, ok_v.truthy());
    }

    pub export fn napi_is_array(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.setOut(bool, env, out, v.isCol() and v.asCol().kind == .array);
    }

    pub export fn napi_create_function(
        env: Env,
        utf8name: ?[*]const u8,
        length: usize,
        cb: ?N.NapiCallback,
        data: ?*anyopaque,
        result: ?*Val,
    ) callconv(.c) St {
        if (env == null or cb == null or result == null) return .invalid_arg;
        const nm: ?[]const u8 = if (utf8name) |p| blk: {
            const len = if (length == N.NAPI_AUTO_LENGTH) N.cStrLen(p) else length;
            break :blk p[0..len];
        } else null;
        return N.outVal(env, result, N.makeNamedNativeFn(cb.?, data, nm));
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
        const recv_v: V = rv_b: {
            if (recv) |r| break :rv_b N.getVal(r) orelse return .invalid_arg;
            break :rv_b .undef;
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

    pub export fn napi_create_reference(
        env: Env,
        val: Val,
        init_ref: u32,
        out: ?*?N.NapiRef,
    ) callconv(.c) St {
        const v = N.reqVal(env, val, out != null) orelse return .invalid_arg;
        const ref_e = allocator.create(RefEntry) catch @panic("out of memory");
        ref_e.* = .{ .val = v.read(), .count = init_ref, .alive = true };
        out.?.* = @ptrCast(ref_e);
        return .ok;
    }

    pub export fn napi_delete_reference(env: Env, ref_h: ?N.NapiRef) callconv(.c) St {
        if (env == null or ref_h == null) return .invalid_arg;
        const ref_e: *RefEntry = @ptrCast(@alignCast(ref_h.?));
        if (ref_e.alive) {
            ref_e.val.drop();
            ref_e.alive = false;
        }
        allocator.destroy(ref_e);
        return .ok;
    }

    pub export fn napi_reference_ref(env: Env, ref_h: ?N.NapiRef, out: ?*u32) callconv(.c) St {
        if (env == null or ref_h == null) return .invalid_arg;
        const ref_e: *RefEntry = @ptrCast(@alignCast(ref_h.?));
        ref_e.count += 1;
        return N.writeOpt(u32, out, ref_e.count);
    }

    pub export fn napi_reference_unref(env: Env, ref_h: ?N.NapiRef, out: ?*u32) callconv(.c) St {
        if (env == null or ref_h == null) return .invalid_arg;
        const ref_e: *RefEntry = @ptrCast(@alignCast(ref_h.?));
        if (ref_e.count == 0) return .generic_failure;
        ref_e.count -= 1;
        return N.writeOpt(u32, out, ref_e.count);
    }

    pub export fn napi_get_reference_value(env: Env, ref_h: ?N.NapiRef, out: ?*Val) callconv(.c) St {
        if (env == null or ref_h == null or out == null) return .invalid_arg;
        const ref_e: *RefEntry = @ptrCast(@alignCast(ref_h.?));
        if (!ref_e.alive or ref_e.count == 0) return N.outVal(env, out, .undef);
        return N.outVal(env, out, ref_e.val.read());
    }

    pub export fn napi_define_class(
        env: Env,
        utf8name: ?[*]const u8,
        length: usize,
        constructor: ?N.NapiCallback,
        data: ?*anyopaque,
        prop_count: usize,
        props: ?[*]const N.NapiPropertyDescriptor,
        result: ?*Val,
    ) callconv(.c) St {
        if (env == null or constructor == null or result == null) return .invalid_arg;
        const nm: ?[]const u8 = if (utf8name) |p| blk: {
            const len = if (length == N.NAPI_AUTO_LENGTH) N.cStrLen(p) else length;
            break :blk p[0..len];
        } else null;
        const ctor = N.makeNamedNativeFn(constructor.?, data, nm);
        const proto = Collection.make(false, &.{});
        const cprops = CallableProps.ensurePropsFor(ctor);
        CallableProps.appendRaw(cprops, str("prototype"), proto.read());
        CollectionOps.define(proto, str("constructor"), ctor.read());
        if (prop_count > 0) {
            const list = (props orelse {
                proto.drop();
                ctor.drop();
                return .invalid_arg;
            })[0..prop_count];
            const proto_h = N.makeHandle(proto.read());
            const st = napi_define_properties(env, proto_h, prop_count, list.ptr);
            if (st != .ok) {
                proto.drop();
                ctor.drop();
                return st;
            }
        }
        proto.drop();
        return N.outVal(env, result, ctor);
    }

    pub export fn napi_new_instance(
        env: Env,
        ctor_h: Val,
        argc: usize,
        args_in: ?[*]const Val,
        result: ?*Val,
    ) callconv(.c) St {
        const ctor = N.reqVal(env, ctor_h, result != null and (argc == 0 or args_in != null)) orelse
            return .invalid_arg;
        if (!ctor.isCall()) return .function_expected;
        const inst = Collection.make(false, &.{});
        if (CallableProps.getProps(ctor.asCall())) |p| {
            if (p.lookup("prototype")) |proto| {
                CollectionOps.define(inst, str("__proto__"), proto.read());
                inst.asCol().has_proto = true;
            }
        }
        const call_args = allocator.alloc(V, argc) catch @panic("out of memory");
        defer allocator.free(call_args);
        for (0..argc) |i| {
            const av = N.getVal(args_in.?[i]) orelse {
                Builtins.release(call_args[0..i]);
                inst.drop();
                return .invalid_arg;
            };
            call_args[i] = av.read();
        }
        const ret = ctor.asCall().callWithReceiver(inst, call_args);
        if (pending != null) {
            ret.drop();
            inst.drop();
            return .pending_exception;
        }
        if (N.isObjLike(ret)) {
            inst.drop();
            return N.outVal(env, result, ret);
        }
        ret.drop();
        return N.outVal(env, result, inst);
    }

    pub export fn napi_instanceof(env: Env, obj_h: Val, ctor_h: Val, out: ?*bool) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, out != null) orelse return .invalid_arg;
        const ctor = N.getVal(ctor_h) orelse return .invalid_arg;
        if (!ctor.isCall()) return .function_expected;
        if (!N.isObjLike(obj)) return N.setOut(bool, env, out, false);
        const target_proto = blk: {
            if (CallableProps.getProps(ctor.asCall())) |p| {
                if (p.lookup("prototype")) |pr| break :blk pr.*;
            }
            break :blk V.undef;
        };
        if (!target_proto.isCol()) return N.setOut(bool, env, out, false);
        var cur = obj;
        var depth: usize = 0;
        while (depth < 64 and cur.isCol()) : (depth += 1) {
            const next = cur.asCol().lookup("__proto__") orelse break;
            if (next.isCol() and next.asCol().id == target_proto.asCol().id) {
                return N.setOut(bool, env, out, true);
            }
            cur = next.*;
        }
        return N.setOut(bool, env, out, false);
    }

    pub export fn napi_get_new_target(env: Env, cbinfo: ?N.NapiCallbackInfo, out: ?*Val) callconv(.c) St {
        if (env == null or cbinfo == null or out == null) return .invalid_arg;
        const info: *const N.CbInfo = @ptrCast(@alignCast(cbinfo.?));
        return N.outVal(env, out, info.new_target.read());
    }

    pub export fn napi_get_prototype(env: Env, obj_h: Val, out: ?*Val) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, out != null) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        if (obj.isCol()) {
            if (obj.asCol().lookup("__proto__")) |pr| return N.outVal(env, out, pr.read());
        }
        return N.outVal(env, out, .nil);
    }

    pub export fn napi_wrap(
        env: Env,
        js_obj: Val,
        native_obj: ?*anyopaque,
        fin: ?N.NapiFinalize,
        hint: ?*anyopaque,
        out_ref: ?*?N.NapiRef,
    ) callconv(.c) St {
        const obj = N.reqVal(env, js_obj, true) orelse return .invalid_arg;
        if (!obj.isCol()) return .object_expected;
        wraps.put(allocator, obj.asCol().id, .{ .data = native_obj, .fin = fin, .hint = hint }) catch
            @panic("out of memory");
        if (out_ref) |rp| return napi_create_reference(env, js_obj, 0, rp);
        return .ok;
    }

    pub export fn napi_unwrap(env: Env, js_obj: Val, out: ?*?*anyopaque) callconv(.c) St {
        const obj = N.reqVal(env, js_obj, out != null) orelse return .invalid_arg;
        if (!obj.isCol()) return .object_expected;
        const wrap_e = wraps.get(obj.asCol().id) orelse return .invalid_arg;
        out.?.* = wrap_e.data;
        return .ok;
    }

    pub export fn napi_remove_wrap(env: Env, js_obj: Val, out: ?*?*anyopaque) callconv(.c) St {
        const obj = N.reqVal(env, js_obj, true) orelse return .invalid_arg;
        if (!obj.isCol()) return .object_expected;
        const kv = wraps.fetchRemove(obj.asCol().id) orelse return .invalid_arg;
        if (out) |rp| rp.* = kv.value.data;
        return .ok;
    }

    pub export fn napi_create_external(
        env: Env,
        data: ?*anyopaque,
        fin: ?N.NapiFinalize,
        hint: ?*anyopaque,
        out: ?*Val,
    ) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        const obj = Collection.make(false, &.{});
        externals.put(allocator, obj.asCol().id, .{ .data = data, .fin = fin, .hint = hint }) catch
            @panic("out of memory");
        return N.outVal(env, out, obj);
    }

    pub export fn napi_get_value_external(env: Env, val: Val, out: ?*?*anyopaque) callconv(.c) St {
        const v = N.reqVal(env, val, out != null) orelse return .invalid_arg;
        if (!v.isCol()) return .invalid_arg;
        const ext_e = externals.get(v.asCol().id) orelse return .invalid_arg;
        out.?.* = ext_e.data;
        return .ok;
    }

    pub export fn napi_adjust_external_memory(env: Env, change: i64, out: ?*i64) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        external_mem_delta +%= change;
        out.?.* = external_mem_delta;
        return .ok;
    }

    pub export fn napi_object_freeze(env: Env, obj_h: Val) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, true) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        if (obj.isCol()) obj.asCol().is_frozen = true;
        return .ok;
    }

    pub export fn napi_object_seal(env: Env, obj_h: Val) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, true) orelse return .invalid_arg;
        if (!N.isObjLike(obj)) return .object_expected;
        if (obj.isCol()) obj.asCol().is_sealed = true;
        return .ok;
    }

    pub export fn napi_type_tag_object(env: Env, obj_h: Val, tag: ?*const N.NapiTypeTag) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, tag != null) orelse return .invalid_arg;
        if (!obj.isCol()) return .object_expected;
        if (type_tags.contains(obj.asCol().id)) return .invalid_arg;
        type_tags.put(allocator, obj.asCol().id, tag.?.*) catch @panic("out of memory");
        return .ok;
    }

    pub export fn napi_check_object_type_tag(
        env: Env,
        obj_h: Val,
        tag: ?*const N.NapiTypeTag,
        out: ?*bool,
    ) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, tag != null and out != null) orelse return .invalid_arg;
        if (!obj.isCol()) return N.setOut(bool, env, out, false);
        const stored = type_tags.get(obj.asCol().id) orelse return N.setOut(bool, env, out, false);
        const ok = stored.lower == tag.?.lower and stored.upper == tag.?.upper;
        return N.setOut(bool, env, out, ok);
    }
};
// @jex-rt:end
