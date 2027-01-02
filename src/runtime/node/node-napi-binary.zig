// Node-API (N-API v8) Buffer, ArrayBuffer, TypedArray, and DataView zero-copy bridge.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BufferBuiltin = _zls.BufferBuiltin;
const ByteStorage = _zls.ByteStorage;
const ByteView = _zls.ByteView;
const Collection = _zls.Collection;
const DataViewObj = _zls.DataViewObj;
const NodeNapi = _zls.NodeNapi;
const TypedArrayObj = _zls.TypedArrayObj;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NapiBinary = struct {
    const N = NodeNapi;
    const Env = ?N.NapiEnv;
    const Val = ?N.NapiValue;
    const St = N.NapiStatus;
    const Tag = N.NapiTypeTag;

    var type_tags: std.AutoHashMapUnmanaged(u64, Tag) = .empty;

    pub fn deinitTypeTags() void {
        type_tags.deinit(allocator);
        type_tags = .empty;
    }

    const ExtBuf = struct {
        st: *ByteStorage,
        data: ?*anyopaque,
        fin: ?N.NapiFinalize,
        hint: ?*anyopaque,
    };

    var ext_bufs: std.ArrayList(ExtBuf) = .empty;

    fn cleanup() void {
        const env: Env = @ptrCast(&N.env_sentinel);
        for (ext_bufs.items) |eb| {
            if (eb.fin) |f| f(env, eb.data, eb.hint);
            allocator.destroy(eb.st);
        }
        ext_bufs.deinit(allocator);
        ext_bufs = .empty;
    }

    fn adoptExternalStorage(
        ptr: ?[*]u8,
        length: usize,
        fin: ?N.NapiFinalize,
        hint: ?*anyopaque,
    ) ?*ByteStorage {
        const slice: []u8 = if (length == 0)
            &.{}
        else
            (ptr orelse return null)[0..length];
        const st = ByteStorage.adopt(slice);
        if (comptime use_arc) {
            st.refs += 1;
        }
        ext_bufs.append(allocator, .{
            .st = st,
            .data = if (ptr) |p| @ptrCast(p) else null,
            .fin = fin,
            .hint = hint,
        }) catch @panic("out of memory");
        return st;
    }

    fn makeBuf(
        env: Env,
        length: usize,
        src: ?[*]const u8,
        is_copy: bool,
        out_data: ?*?[*]u8,
        out: ?*Val,
    ) St {
        if (env == null or out == null) return .invalid_arg;
        if (comptime !feat.binary) return .generic_failure;
        if (length > BufferBuiltin.max_bytes or (is_copy and length > 0 and src == null)) {
            return .invalid_arg;
        }
        const raw = allocator.alloc(u8, length) catch @panic("out of memory");
        if (is_copy) {
            if (length > 0) @memcpy(raw, src.?[0..length]);
        } else {
            @memset(raw, 0);
        }
        if (out_data) |dp| dp.* = raw.ptr;
        return N.outVal(env, out, BufferBuiltin.makeFromRaw(raw, true));
    }

    fn kindFromNapi(t: N.NapiTypedarrayType) ?TypedArrayObj.ElemKind {
        return switch (t) {
            .int8_array => .int8,
            .uint8_array => null,
            .uint8_clamped_array => .uint8_clamped,
            .int16_array => .int16,
            .uint16_array => .uint16,
            .int32_array => .int32,
            .uint32_array => .uint32,
            .float32_array => .float32,
            .float64_array => .float64,
            .bigint64_array => .bigint64,
            .biguint64_array => .biguint64,
        };
    }

    fn napiFromKind(k: TypedArrayObj.ElemKind) N.NapiTypedarrayType {
        return switch (k) {
            .int8 => .int8_array,
            .uint8_clamped => .uint8_clamped_array,
            .int16 => .int16_array,
            .uint16 => .uint16_array,
            .int32 => .int32_array,
            .uint32 => .uint32_array,
            .float16 => .uint16_array,
            .float32 => .float32_array,
            .float64 => .float64_array,
            .bigint64 => .bigint64_array,
            .biguint64 => .biguint64_array,
        };
    }

    pub export fn napi_create_buffer(env: Env, length: usize, data: ?*?[*]u8, out: ?*Val) callconv(.c) St {
        return makeBuf(env, length, null, false, data, out);
    }

    pub export fn napi_create_buffer_copy(
        env: Env,
        length: usize,
        data: ?[*]const u8,
        out_data: ?*?[*]u8,
        out: ?*Val,
    ) callconv(.c) St {
        return makeBuf(env, length, data, true, out_data, out);
    }

    pub export fn napi_create_external_buffer(
        env: Env,
        length: usize,
        data: ?[*]u8,
        fin: ?N.NapiFinalize,
        hint: ?*anyopaque,
        out: ?*Val,
    ) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        if (comptime !feat.binary) return .generic_failure;
        const st = adoptExternalStorage(data, length, fin, hint) orelse return .invalid_arg;
        const bv = allocator.create(ByteView) catch @panic("out of memory");
        bv.* = .{ .storage = st, .offset = 0, .len = length, .is_buffer = true };
        return N.outVal(env, out, Collection.makePtr(.bytes, "bytes", bv));
    }

    pub export fn napi_get_buffer_info(env: Env, value: Val, data: ?*?[*]u8, len: ?*usize) callconv(.c) St {
        const v = N.reqVal(env, value, true) orelse return .invalid_arg;
        if (comptime !feat.binary) return .object_expected;
        if (!v.isCol() or v.asCol().kind != .bytes) return .object_expected;
        const s = v.asCol().data.bytes.?.slice();
        if (data) |dp| dp.* = s.ptr;
        return N.writeOpt(usize, len, s.len);
    }

    pub export fn napi_is_buffer(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        if (comptime feat.binary) {
            const ok = v.isCol() and v.asCol().kind == .bytes and v.asCol().data.bytes.?.is_buffer;
            return N.setOut(bool, env, out, ok);
        }
        return N.setOut(bool, env, out, false);
    }

    pub export fn napi_create_arraybuffer(
        env: Env,
        byte_len: usize,
        data: ?*?[*]u8,
        out: ?*Val,
    ) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        if (comptime !feat.binary) return .generic_failure;
        if (byte_len > BufferBuiltin.max_bytes) return .invalid_arg;
        const ab = ArrayBufferObj.create(byte_len);
        if (data) |dp| dp.* = ab.storage.data.ptr;
        return N.outVal(env, out, Collection.makeArrayBuffer(ab));
    }

    pub export fn napi_create_external_arraybuffer(
        env: Env,
        ext_data: ?[*]u8,
        byte_len: usize,
        fin: ?N.NapiFinalize,
        hint: ?*anyopaque,
        out: ?*Val,
    ) callconv(.c) St {
        if (env == null or out == null) return .invalid_arg;
        if (comptime !feat.binary) return .generic_failure;
        const st = adoptExternalStorage(ext_data, byte_len, fin, hint) orelse return .invalid_arg;
        return N.outVal(env, out, Collection.makeArrayBuffer(ArrayBufferObj.wrap(st)));
    }

    pub export fn napi_get_arraybuffer_info(
        env: Env,
        ab_h: Val,
        data: ?*?[*]u8,
        len: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, ab_h, true) orelse return .invalid_arg;
        if (comptime !feat.binary) return .arraybuffer_expected;
        if (!v.isCol() or v.asCol().kind != .array_buffer) return .arraybuffer_expected;
        const s = v.asCol().data.array_buffer.?.sliceBytes();
        if (data) |dp| dp.* = s.ptr;
        return N.writeOpt(usize, len, s.len);
    }

    pub export fn napi_is_arraybuffer(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.setOut(bool, env, out, v.isCol() and v.asCol().kind == .array_buffer);
    }

    pub export fn napi_detach_arraybuffer(env: Env, ab_h: Val) callconv(.c) St {
        const v = N.reqVal(env, ab_h, true) orelse return .invalid_arg;
        if (comptime !feat.binary) return .arraybuffer_expected;
        if (!v.isCol() or v.asCol().kind != .array_buffer) return .arraybuffer_expected;
        const ab = v.asCol().data.array_buffer.?;
        ab.detached = true;
        ab.storage.detached = true;
        return .ok;
    }

    pub export fn napi_is_detached_arraybuffer(env: Env, ab_h: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, ab_h, out != null) orelse return .invalid_arg;
        if (comptime feat.binary) {
            if (v.isCol() and v.asCol().kind == .array_buffer) {
                return N.setOut(bool, env, out, v.asCol().data.array_buffer.?.detached);
            }
        }
        return N.setOut(bool, env, out, false);
    }

    pub export fn napi_create_typedarray(
        env: Env,
        ta_type: N.NapiTypedarrayType,
        length: usize,
        ab_h: Val,
        byte_offset: usize,
        out: ?*Val,
    ) callconv(.c) St {
        const v = N.reqVal(env, ab_h, out != null) orelse return .invalid_arg;
        if (comptime !feat.binary) return .generic_failure;
        if (!v.isCol() or v.asCol().kind != .array_buffer) return .arraybuffer_expected;
        const ab = v.asCol().data.array_buffer.?;
        const kind = kindFromNapi(ta_type) orelse {
            if (byte_offset + length > ab.storage.data.len) return .invalid_arg;
            const bv = allocator.create(ByteView) catch @panic("out of memory");
            bv.* = .{
                .storage = ab.storage.retain(),
                .offset = byte_offset,
                .logical_offset = byte_offset,
                .len = length,
                .is_buffer = false,
            };
            return N.outVal(env, out, Collection.makePtr(.bytes, "bytes", bv));
        };
        const es = TypedArrayObj.elemSize(kind);
        if (byte_offset > ab.storage.data.len or length * es > ab.storage.data.len - byte_offset) {
            return .invalid_arg;
        }
        const ta = TypedArrayObj.initObj(ab.storage.retain(), byte_offset, byte_offset, length, kind);
        return N.outVal(env, out, Collection.makeTypedArray(ta));
    }

    pub export fn napi_get_typedarray_info(
        env: Env,
        ta_h: Val,
        out_type: ?*N.NapiTypedarrayType,
        out_len: ?*usize,
        out_data: ?*?[*]u8,
        out_ab: ?*Val,
        out_offset: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, ta_h, true) orelse return .invalid_arg;
        if (comptime !feat.binary) return .object_expected;
        if (!v.isCol()) return .object_expected;
        if (v.asCol().kind == .bytes) {
            const bv = v.asCol().data.bytes.?;
            const s = bv.slice();
            if (out_type) |t| t.* = .uint8_array;
            if (out_len) |l| l.* = s.len;
            if (out_data) |d| d.* = s.ptr;
            if (out_ab) |a| {
                const ab = Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(bv.storage));
                a.* = N.makeHandle(ab);
            }
            if (out_offset) |o| o.* = bv.offset;
            return .ok;
        }
        if (v.asCol().kind != .typed_array) return .object_expected;
        const ta = v.asCol().data.typed_array.?;
        const s = ta.byteSlice();
        if (out_type) |t| t.* = napiFromKind(ta.elem_kind);
        if (out_len) |l| l.* = ta.len;
        if (out_data) |d| d.* = s.ptr;
        if (out_ab) |a| {
            const ab = Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(ta.storage));
            a.* = N.makeHandle(ab);
        }
        if (out_offset) |o| o.* = ta.byte_offset;
        return .ok;
    }

    pub export fn napi_is_typedarray(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        const is_ta = v.isCol() and (v.asCol().kind == .typed_array or v.asCol().kind == .bytes);
        return N.setOut(bool, env, out, is_ta);
    }

    pub export fn napi_create_dataview(
        env: Env,
        byte_len: usize,
        ab_h: Val,
        byte_offset: usize,
        out: ?*Val,
    ) callconv(.c) St {
        const v = N.reqVal(env, ab_h, out != null) orelse return .invalid_arg;
        if (comptime !feat.binary) return .generic_failure;
        if (!v.isCol() or v.asCol().kind != .array_buffer) return .arraybuffer_expected;
        const ab = v.asCol().data.array_buffer.?;
        if (byte_offset > ab.storage.data.len or byte_len > ab.storage.data.len - byte_offset) {
            return .invalid_arg;
        }
        const dv = DataViewObj.initObj(ab.storage.retain(), byte_offset, byte_offset, byte_len);
        return N.outVal(env, out, Collection.makeDataView(dv));
    }

    pub export fn napi_get_dataview_info(
        env: Env,
        dv_h: Val,
        out_len: ?*usize,
        out_data: ?*?[*]u8,
        out_ab: ?*Val,
        out_offset: ?*usize,
    ) callconv(.c) St {
        const v = N.reqVal(env, dv_h, true) orelse return .invalid_arg;
        if (comptime !feat.binary) return .object_expected;
        if (!v.isCol() or v.asCol().kind != .data_view) return .object_expected;
        const dv = v.asCol().data.data_view.?;
        const s = dv.slice();
        if (out_len) |l| l.* = s.len;
        if (out_data) |d| d.* = s.ptr;
        if (out_ab) |a| {
            const ab = Collection.makeArrayBuffer(ArrayBufferObj.fromStorage(dv.storage));
            a.* = N.makeHandle(ab);
        }
        if (out_offset) |o| o.* = dv.byte_offset;
        return .ok;
    }

    pub export fn napi_is_dataview(env: Env, value: Val, out: ?*bool) callconv(.c) St {
        const v = N.reqVal(env, value, out != null) orelse return .invalid_arg;
        return N.setOut(bool, env, out, v.isCol() and v.asCol().kind == .data_view);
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

    pub export fn napi_type_tag_object(env: Env, obj_h: Val, tag: ?*const Tag) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, tag != null) orelse return .invalid_arg;
        if (!obj.isCol()) return .object_expected;
        if (type_tags.contains(obj.asCol().id)) return .invalid_arg;
        type_tags.put(allocator, obj.asCol().id, tag.?.*) catch @panic("out of memory");
        return .ok;
    }

    pub export fn napi_check_object_type_tag(
        env: Env,
        obj_h: Val,
        tag: ?*const Tag,
        out: ?*bool,
    ) callconv(.c) St {
        const obj = N.reqVal(env, obj_h, tag != null and out != null) orelse return .invalid_arg;
        if (!obj.isCol()) return N.setOut(bool, env, out, false);
        const stored = type_tags.get(obj.asCol().id) orelse {
            return N.setOut(bool, env, out, false);
        };
        const ok = stored.lower == tag.?.lower and stored.upper == tag.?.upper;
        return N.setOut(bool, env, out, ok);
    }
};
// @jex-rt:end
