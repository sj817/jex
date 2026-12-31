// Structured-clone transferList engine and binary wire codec for MessagePort and Worker IPC.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BigIntBuiltin = _zls.BigIntBuiltin;
const BigIntObj = _zls.BigIntObj;
const BlobObj = _zls.BlobObj;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const ByteView = _zls.ByteView;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const DataViewObj = _zls.DataViewObj;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const MessagePortObj = _zls.MessagePortObj;
const NodeNetWt39 = _zls.NodeNetWt39;
const Pack = _zls.Pack;
const RegexBuiltin = _zls.RegexBuiltin;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WorkerPortBridge = _zls.WorkerPortBridge;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeWorkerWire = struct {
    const max_depth: usize = 256;
    const wire_magic = [2]u8{ 0x4A, 0x57 };
    const StoragePtr = if (feat.binary) *ByteStorage else *anyopaque;
    const Tag = enum(u8) { undef, nil, bool_false, bool_true, num, str, bigint, date, regexp, array, object, map, set, array_buffer, byte_view, typed_array, err, data_view, blob, port, backref };
    const TxAb = if (feat.binary) struct { ab: *ArrayBufferObj, old_st: *ByteStorage } else struct {};

    const TransferPlan = struct {
        abs: std.ArrayList(TxAb) = .empty,
        ports: std.ArrayList(*MessagePortObj) = .empty,
        fn deinit(self: *TransferPlan) void {
            self.abs.deinit(allocator);
            self.ports.deinit(allocator);
        }
        fn findAb(self: *const TransferPlan, st: StoragePtr) ?usize {
            if (comptime feat.binary) for (self.abs.items, 0..) |it, i| if (it.old_st == st) return i;
            return null;
        }
        fn findPort(self: *const TransferPlan, mp: *const MessagePortObj) ?usize {
            if (comptime feat.mc) for (self.ports.items, 0..) |it, i| if (it == mp) return i;
            return null;
        }
    };

    fn dataCloneErr(msg: []const u8) void {
        if (pending == null) pending = RtHelpers.makeDomError("DataCloneError", msg, 25);
    }
    fn failBool(msg: []const u8) bool {
        dataCloneErr(msg);
        return false;
    }
    fn failVal(msg: []const u8) ?V {
        dataCloneErr(msg);
        return null;
    }
    fn failUndef(msg: []const u8) V {
        dataCloneErr(msg);
        return .undef;
    }
    fn failPack(pack: *Pack) ?V {
        Builtins.release(pack.values.items);
        dataCloneErr("Unable to deserialize message");
        return null;
    }
    fn isUncloneableObj(c: *Collection) bool {
        if (comptime feat.mc) if (NodeNetWt39.isMarkedAsUncloneable(V.makeCol(c))) return true;
        if (c.kind != .object) return false;
        if (c.is_class or c.lookup("\x00ee") != null) return true;
        if (c.lookup("\x00tag")) |t| if (t.*.isStr()) return true;
        return false;
    }
    fn isPublicKey(k: V) bool {
        return k.isStr() and (k.asStr().bytes.len == 0 or k.asStr().bytes[0] != 0);
    }
    fn isAbDetached(ab: *const ArrayBufferObj) bool {
        return if (comptime !feat.binary) false else ab.detached or ((comptime @hasField(ByteStorage, "detached")) and ab.storage.detached);
    }
    fn parseTransferList(plan: *TransferPlan, transfer_list: V, source_port: ?*MessagePortObj) bool {
        if (transfer_list.isUndef() or transfer_list.isNil()) return true;
        if (!Iterator.canIterate(transfer_list)) {
            _ = Flow.throwError("TypeError", "transferList must be an iterable");
            return false;
        }
        var iter = Iterator.initBorrowed(transfer_list);
        defer iter.deinit();
        while (iter.next()) |item| {
            defer item.drop();
            if (pending != null) return false;
            if (!item.isCol()) return failBool("Value in transferList is not transferable");
            if (comptime feat.mc) if (NodeNetWt39.isMarkedAsUntransferableVal(item)) return failBool("Cannot transfer object marked as untransferable");
            if (comptime feat.binary) if (item.asCol().kind == .array_buffer) {
                const ab = item.asCol().data.array_buffer.?;
                if (isAbDetached(ab)) return failBool("ArrayBuffer is already detached");
                if (plan.findAb(ab.storage) != null) return failBool("Duplicate ArrayBuffer in transferList");
                plan.abs.append(allocator, .{ .ab = ab, .old_st = ab.storage }) catch @panic("out of memory");
                continue;
            };
            if (comptime feat.mc) if (item.asCol().kind == .message_port) {
                const mp = item.asCol().data.message_port.?;
                if (mp.closed) return failBool("MessagePort is already closed");
                if (source_port) |sp| if (mp == sp or (sp.peer != null and mp == sp.peer.?)) return failBool("Cannot transfer source or target MessagePort");
                if (plan.findPort(mp) != null) return failBool("Duplicate MessagePort in transferList");
                plan.ports.append(allocator, mp) catch @panic("out of memory");
                continue;
            };
            return failBool("Object in transferList is not transferable");
        }
        if (pending != null) return false;
        if (!use_arc and (plan.abs.items.len > 0 or plan.ports.items.len > 0)) fail("transferList requires ARC");
        return true;
    }

    const EncCtx = struct {
        plan: *TransferPlan,
        body: std.ArrayList(u8) = .empty,
        storages: std.ArrayList(StoragePtr) = .empty,
        seen: std.AutoHashMapUnmanaged(u64, u32) = .empty,
        next_obj: u32 = 0,
        fn deinit(self: *EncCtx) void {
            self.body.deinit(allocator);
            self.storages.deinit(allocator);
            self.seen.deinit(allocator);
        }
        fn internStorage(self: *EncCtx, st: StoragePtr) ?u32 {
            if (comptime !feat.binary) return null;
            for (self.storages.items, 0..) |ex, i| if (ex == st) return @intCast(i);
            if (self.storages.items.len >= std.math.maxInt(u32)) {
                dataCloneErr("Too many ArrayBuffers");
                return null;
            }
            self.storages.append(allocator, st) catch @panic("out of memory");
            return @intCast(self.storages.items.len - 1);
        }
    };

    fn putU8(out: *std.ArrayList(u8), b: u8) void {
        out.append(allocator, b) catch @panic("out of memory");
    }
    fn putInt(out: *std.ArrayList(u8), comptime T: type, val: T) void {
        var b: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &b, val, .little);
        out.appendSlice(allocator, &b) catch @panic("out of memory");
    }
    fn putSlice(out: *std.ArrayList(u8), bytes: []const u8) bool {
        if (bytes.len > std.math.maxInt(u32)) return failBool("Value exceeds maximum serialized length");
        putInt(out, u32, @intCast(bytes.len));
        out.appendSlice(allocator, bytes) catch @panic("out of memory");
        return true;
    }
    fn writeError(ctx: *EncCtx, c: *Collection, depth: usize) bool {
        const name_b: []const u8 = if (c.lookup("name")) |ns| (if (ns.*.isStr()) ns.asStr().bytes else "Error") else LangOps.builtinErrorName(c) orelse "Error";
        const msg_b: []const u8 = if (c.lookup("message")) |ms| (if (ms.*.isStr()) ms.asStr().bytes else "") else "";
        const code_s = c.lookup("code");
        const stack_s = c.lookup("stack");
        const cause_s = c.lookup("cause");
        const has_stack = stack_s != null and stack_s.?.*.isStr();
        var flags: u8 = if (c.is_dom_exception) 1 else 0;
        if (code_s != null) flags |= 2;
        if (has_stack) flags |= 4;
        if (cause_s != null) flags |= 8;
        putU8(&ctx.body, @intFromEnum(Tag.err));
        putU8(&ctx.body, flags);
        if (!putSlice(&ctx.body, name_b) or !putSlice(&ctx.body, msg_b)) return false;
        if (code_s) |cs| if (!writeVal(ctx, cs.*, depth + 1)) return false;
        if (has_stack) if (!putSlice(&ctx.body, stack_s.?.*.asStr().bytes)) return false;
        if (cause_s) |cs| if (!writeVal(ctx, cs.*, depth + 1)) return false;
        return true;
    }
    fn writeView(ctx: *EncCtx, tag: Tag, st: StoragePtr, extra_b: ?u8, off: usize, log_off: usize, len: usize, blen: usize) bool {
        if (comptime !feat.binary) return false else {
            if (comptime @hasField(ByteStorage, "detached")) if (st.detached) return failBool("Cannot clone detached view");
            if (off > st.data.len or blen > st.data.len - off) return failBool("Cannot clone detached view");
            const sidx = ctx.internStorage(st) orelse return false;
            putU8(&ctx.body, @intFromEnum(tag));
            putInt(&ctx.body, u32, sidx);
            if (extra_b) |eb| putU8(&ctx.body, eb);
            putInt(&ctx.body, u32, @intCast(off));
            putInt(&ctx.body, u32, @intCast(log_off));
            putInt(&ctx.body, u32, @intCast(len));
            return true;
        }
    }
    fn writeBinary(ctx: *EncCtx, c: *Collection) bool {
        return if (comptime !feat.binary) false else switch (c.kind) {
            .array_buffer => blk: {
                const ab = c.data.array_buffer.?;
                if (isAbDetached(ab)) break :blk failBool("ArrayBuffer is detached");
                const sidx = ctx.internStorage(ab.storage) orelse break :blk false;
                putU8(&ctx.body, @intFromEnum(Tag.array_buffer));
                putInt(&ctx.body, u32, sidx);
                putU8(&ctx.body, if (ab.resizable) 1 else 0);
                putInt(&ctx.body, u32, @intCast(ab.max_byte_len));
                break :blk true;
            },
            .bytes => writeView(ctx, .byte_view, c.data.bytes.?.storage, null, c.data.bytes.?.offset, c.data.bytes.?.logical_offset, c.data.bytes.?.len, c.data.bytes.?.len),
            .typed_array => writeView(ctx, .typed_array, c.data.typed_array.?.storage, @intFromEnum(c.data.typed_array.?.elem_kind), c.data.typed_array.?.byte_offset, c.data.typed_array.?.logical_offset, c.data.typed_array.?.len, c.data.typed_array.?.byteLen()),
            .data_view => writeView(ctx, .data_view, c.data.data_view.?.storage, null, c.data.data_view.?.byte_offset, c.data.data_view.?.logical_offset, c.data.data_view.?.byte_len, c.data.data_view.?.byte_len),
            .blob => blk: {
                const b = c.data.blob.?;
                putU8(&ctx.body, @intFromEnum(Tag.blob));
                putU8(&ctx.body, if (b.is_file) 1 else 0);
                putInt(&ctx.body, u64, @bitCast(b.last_modified));
                break :blk putSlice(&ctx.body, b.mime) and putSlice(&ctx.body, b.name) and putSlice(&ctx.body, b.data);
            },
            else => false,
        };
    }
    fn writeCollection(ctx: *EncCtx, c: *Collection, depth: usize) bool {
        if (isUncloneableObj(c)) return failBool("Value could not be cloned");
        if (ctx.seen.get(c.id)) |idx| {
            putU8(&ctx.body, @intFromEnum(Tag.backref));
            putInt(&ctx.body, u32, idx);
            return true;
        }
        if (comptime feat.mc) if (c.kind == .message_port) {
            const pidx = ctx.plan.findPort(c.data.message_port.?) orelse return failBool("MessagePort could not be cloned");
            putU8(&ctx.body, @intFromEnum(Tag.port));
            putInt(&ctx.body, u32, @intCast(pidx));
            return true;
        };
        const ok: bool = switch (c.kind) {
            .array_buffer, .bytes, .typed_array, .data_view, .blob => writeBinary(ctx, c),
            .bigint => if (comptime feat.bigint) blk: {
                const dec = c.data.bigint.?.toDecimalAlloc();
                defer allocator.free(dec);
                putU8(&ctx.body, @intFromEnum(Tag.bigint));
                break :blk putSlice(&ctx.body, dec);
            } else false,
            .date => blk: {
                putU8(&ctx.body, @intFromEnum(Tag.date));
                putInt(&ctx.body, u64, @bitCast(c.data.time_ms));
                break :blk true;
            },
            .regexp => if (comptime feat.regex) blk: {
                putU8(&ctx.body, @intFromEnum(Tag.regexp));
                break :blk putSlice(&ctx.body, c.data.regex.?.source) and putSlice(&ctx.body, c.data.regex.?.flags_str);
            } else false,
            .array => blk: {
                putU8(&ctx.body, @intFromEnum(Tag.array));
                putInt(&ctx.body, u32, @intCast(c.items.len));
                for (c.items) |it| if (!writeVal(ctx, it, depth + 1)) break :blk false;
                break :blk true;
            },
            .object => if (c.is_error) writeError(ctx, c, depth) else blk: {
                if (c.isDense()) {
                    var kbuf: [ShapeTable.max_dense_props]V = undefined;
                    const n = ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]);
                    var cnt: u32 = 0;
                    for (0..n) |i| if (isPublicKey(kbuf[i])) {
                        cnt += 1;
                    };
                    putU8(&ctx.body, @intFromEnum(Tag.object));
                    putInt(&ctx.body, u32, cnt);
                    for (0..n) |i| {
                        if (!isPublicKey(kbuf[i])) continue;
                        if (!putSlice(&ctx.body, kbuf[i].asStr().bytes) or !writeVal(ctx, c.items[i], depth + 1)) break :blk false;
                    }
                    break :blk true;
                }
                var cnt: u32 = 0;
                var i: usize = 0;
                while (i < c.items.len) : (i += 2) if (isPublicKey(c.items[i])) {
                    cnt += 1;
                };
                putU8(&ctx.body, @intFromEnum(Tag.object));
                putInt(&ctx.body, u32, cnt);
                i = 0;
                while (i < c.items.len) : (i += 2) {
                    if (!isPublicKey(c.items[i])) continue;
                    if (!putSlice(&ctx.body, c.items[i].asStr().bytes) or !writeVal(ctx, c.items[i + 1], depth + 1)) break :blk false;
                }
                break :blk true;
            },
            .map, .set => blk: {
                const tbl = c.data.table.?;
                putU8(&ctx.body, @intFromEnum(if (c.kind == .map) Tag.map else Tag.set));
                putInt(&ctx.body, u32, @intCast(tbl.count));
                for (tbl.entries.items) |row| {
                    if (!row.active) continue;
                    if (!writeVal(ctx, row.key, depth + 1)) break :blk false;
                    if (c.kind == .map and !writeVal(ctx, row.value, depth + 1)) break :blk false;
                }
                break :blk true;
            },
            else => false,
        };
        if (!ok) return failBool("Value could not be cloned");
        ctx.seen.put(allocator, c.id, ctx.next_obj) catch @panic("out of memory");
        ctx.next_obj += 1;
        return true;
    }
    fn writeVal(ctx: *EncCtx, v: V, depth: usize) bool {
        if (depth > max_depth) return failBool("Maximum serialization depth exceeded");
        switch (v.view()) {
            .undef => putU8(&ctx.body, @intFromEnum(Tag.undef)),
            .nil => putU8(&ctx.body, @intFromEnum(Tag.nil)),
            .boolean => |b| putU8(&ctx.body, @intFromEnum(if (b) Tag.bool_true else Tag.bool_false)),
            .num => |n| {
                putU8(&ctx.body, @intFromEnum(Tag.num));
                putInt(&ctx.body, u64, @bitCast(n));
            },
            .str => |s| {
                putU8(&ctx.body, @intFromEnum(Tag.str));
                return putSlice(&ctx.body, s.bytes);
            },
            .collection => |c| return writeCollection(ctx, c, depth),
            .callable => return failBool("Function could not be cloned"),
        }
        return true;
    }
    fn encodeMessageForPort(val: V, transfer_list: V, source_port: ?*MessagePortObj, out_buf: *std.ArrayList(u8), out_transferred_ports: *std.ArrayList(*MessagePortObj)) bool {
        var plan: TransferPlan = .{};
        defer plan.deinit();
        if (!parseTransferList(&plan, transfer_list, source_port)) return false;
        var ctx = EncCtx{ .plan = &plan };
        defer ctx.deinit();
        if (!writeVal(&ctx, val, 0)) return false;
        out_buf.appendSlice(allocator, &wire_magic) catch @panic("out of memory");
        putInt(out_buf, u32, @intCast(ctx.storages.items.len));
        if (comptime feat.binary) for (ctx.storages.items) |st| if (!putSlice(out_buf, st.data)) return false;
        out_buf.appendSlice(allocator, ctx.body.items) catch @panic("out of memory");
        if (comptime feat.binary) for (plan.abs.items) |it| {
            allocator.free(it.old_st.data);
            it.old_st.data = &.{};
            if (comptime @hasField(ByteStorage, "detached")) it.old_st.detached = true;
            it.ab.detached = true;
            it.ab.max_byte_len = 0;
        };
        if (comptime feat.mc) for (plan.ports.items) |mp| out_transferred_ports.append(allocator, mp) catch @panic("out of memory");
        return true;
    }
    fn encodeMessage(val: V, transfer_list: V, out_buf: *std.ArrayList(u8), out_transferred_ports: *std.ArrayList(*MessagePortObj)) bool {
        return encodeMessageForPort(val, transfer_list, null, out_buf, out_transferred_ports);
    }

    const DecCtx = struct {
        raw: []const u8,
        pos: usize = 0,
        storages: std.ArrayList(StoragePtr) = .empty,
        bridge_ports: []*Collection,
        objs: std.ArrayList(V) = .empty,
        fn deinit(self: *DecCtx) void {
            for (self.objs.items) |v| v.drop();
            self.objs.deinit(allocator);
            if (comptime feat.binary) for (self.storages.items) |st| st.release();
            self.storages.deinit(allocator);
        }
        fn bad(_: *DecCtx) ?V {
            return failVal("Unable to deserialize message");
        }
        fn getInt(self: *DecCtx, comptime T: type) ?T {
            const n = @sizeOf(T);
            if (self.raw.len - self.pos < n) return null;
            const v = std.mem.readInt(T, self.raw[self.pos..][0..n], .little);
            self.pos += n;
            return v;
        }
        fn getSlice(self: *DecCtx) ?[]const u8 {
            const n = self.getInt(u32) orelse return null;
            if (n > self.raw.len - self.pos) return null;
            const s = self.raw[self.pos..][0..n];
            self.pos += n;
            return s;
        }
        fn record(self: *DecCtx, v: V) V {
            self.objs.append(allocator, v.read()) catch @panic("out of memory");
            return v;
        }
    };

    const ViewMeta = struct { off: usize, log_off: usize, len: usize };
    fn readViewMeta(ctx: *DecCtx, st_len: usize, elem_size: usize) ?ViewMeta {
        const off = ctx.getInt(u32) orelse return null;
        const log_off = ctx.getInt(u32) orelse return null;
        const len = ctx.getInt(u32) orelse return null;
        if (len > st_len / elem_size) return null;
        const blen = len * elem_size;
        if (off > st_len or blen > st_len - off) return null;
        return .{ .off = off, .log_off = log_off, .len = len };
    }
    fn decodeBinary(ctx: *DecCtx, tag: Tag) ?V {
        if (comptime !feat.binary) return ctx.bad() else {
            if (tag == .blob) {
                const is_f = (ctx.getInt(u8) orelse return ctx.bad()) != 0;
                const lm: f64 = @bitCast(ctx.getInt(u64) orelse return ctx.bad());
                const mime = ctx.getSlice() orelse return ctx.bad();
                const nm = ctx.getSlice() orelse return ctx.bad();
                const data = ctx.getSlice() orelse return ctx.bad();
                const b = allocator.create(BlobObj) catch @panic("out of memory");
                b.* = .{ .data = BlobObj.dupeBytes(data), .mime = BlobObj.dupeBytes(mime), .is_file = is_f, .name = BlobObj.dupeBytes(nm), .last_modified = lm };
                return ctx.record(Collection.makeBlob(b));
            }
            const sidx = ctx.getInt(u32) orelse return ctx.bad();
            if (sidx >= ctx.storages.items.len) return ctx.bad();
            const st = ctx.storages.items[sidx];
            switch (tag) {
                .array_buffer => {
                    const res = (ctx.getInt(u8) orelse return ctx.bad()) != 0;
                    const max_len = ctx.getInt(u32) orelse return ctx.bad();
                    if (res and (max_len < st.data.len or max_len > BufferBuiltin.max_bytes)) return ctx.bad();
                    const ab = ArrayBufferObj.wrap(st.retain());
                    ab.resizable = res;
                    ab.max_byte_len = max_len;
                    return ctx.record(Collection.makeArrayBuffer(ab));
                },
                .byte_view => {
                    const m = readViewMeta(ctx, st.data.len, 1) orelse return ctx.bad();
                    const view = allocator.create(ByteView) catch @panic("out of memory");
                    view.* = .{ .storage = st.retain(), .offset = m.off, .logical_offset = m.log_off, .len = m.len, .is_buffer = false };
                    return ctx.record(Collection.makeBytes(view));
                },
                .typed_array => {
                    const kb = ctx.getInt(u8) orelse return ctx.bad();
                    if (kb >= @typeInfo(TypedArrayObj.ElemKind).@"enum".fields.len) return ctx.bad();
                    const kind: TypedArrayObj.ElemKind = @enumFromInt(kb);
                    const m = readViewMeta(ctx, st.data.len, TypedArrayObj.elemSize(kind)) orelse return ctx.bad();
                    return ctx.record(Collection.makeTypedArray(TypedArrayObj.initObj(st.retain(), m.off, m.log_off, m.len, kind)));
                },
                .data_view => {
                    const m = readViewMeta(ctx, st.data.len, 1) orelse return ctx.bad();
                    return ctx.record(Collection.makeDataView(DataViewObj.initObj(st.retain(), m.off, m.log_off, m.len)));
                },
                else => return ctx.bad(),
            }
        }
    }
    fn decodeError(ctx: *DecCtx, depth: usize) ?V {
        const flags = ctx.getInt(u8) orelse return ctx.bad();
        const name_b = ctx.getSlice() orelse return ctx.bad();
        const msg_b = ctx.getSlice() orelse return ctx.bad();
        var pack: Pack = .{};
        defer pack.free();
        pack.field(str("name"), RtHelpers.makeStr(name_b));
        pack.field(str("message"), RtHelpers.makeStr(msg_b));
        if ((flags & 2) != 0) pack.field(str("code"), decodeVal(ctx, depth + 1) orelse return failPack(&pack));
        if ((flags & 4) != 0) {
            const sb = ctx.getSlice() orelse return failPack(&pack);
            pack.field(str("stack"), RtHelpers.makeStr(sb));
        }
        if ((flags & 8) != 0) pack.field(str("cause"), decodeVal(ctx, depth + 1) orelse return failPack(&pack));
        const obj = Collection.make(false, pack.values.items);
        obj.asCol().is_error = true;
        obj.asCol().is_dom_exception = (flags & 1) != 0;
        return ctx.record(obj);
    }
    fn decodeContainer(ctx: *DecCtx, tag: Tag, depth: usize) ?V {
        const count = ctx.getInt(u32) orelse return ctx.bad();
        if (count > ctx.raw.len - ctx.pos) return ctx.bad();
        if (tag == .array or tag == .object) {
            var pack: Pack = .{};
            defer pack.free();
            for (0..count) |_| {
                if (tag == .object) {
                    const kb = ctx.getSlice() orelse return failPack(&pack);
                    const val = decodeVal(ctx, depth + 1) orelse return failPack(&pack);
                    pack.field(RtHelpers.makeStr(kb), val);
                } else pack.add(decodeVal(ctx, depth + 1) orelse return failPack(&pack));
            }
            return ctx.record(Collection.make(tag == .array, pack.values.items));
        }
        const is_set = tag == .set;
        const tbl = Collection.makeTable(if (is_set) .set else .map);
        for (0..count) |_| {
            const k = decodeVal(ctx, depth + 1) orelse {
                tbl.drop();
                return null;
            };
            defer k.drop();
            const v: V = if (is_set) .undef else (decodeVal(ctx, depth + 1) orelse {
                tbl.drop();
                return null;
            });
            defer v.drop();
            tbl.asCol().data.table.?.set(tbl.asCol(), k, v, is_set);
        }
        return ctx.record(tbl);
    }
    fn decodeVal(ctx: *DecCtx, depth: usize) ?V {
        if (depth > max_depth) return ctx.bad();
        const tb = ctx.getInt(u8) orelse return ctx.bad();
        if (tb >= @typeInfo(Tag).@"enum".fields.len) return ctx.bad();
        const tag: Tag = @enumFromInt(tb);
        return switch (tag) {
            .undef => .undef,
            .nil => .nil,
            .bool_false => boolean(false),
            .bool_true => boolean(true),
            .num => num(@bitCast(ctx.getInt(u64) orelse return ctx.bad())),
            .str => RtHelpers.makeStr(ctx.getSlice() orelse return ctx.bad()),
            .bigint => if (comptime feat.bigint) blk: {
                const bi = BigIntObj.fromStringBase(ctx.getSlice() orelse break :blk ctx.bad()) orelse break :blk ctx.bad();
                break :blk ctx.record(BigIntBuiltin.make(bi));
            } else ctx.bad(),
            .date => ctx.record(Collection.makeDate(@bitCast(ctx.getInt(u64) orelse return ctx.bad()))),
            .regexp => if (comptime feat.regex) blk: {
                const pat = ctx.getSlice() orelse break :blk ctx.bad();
                const fl = ctx.getSlice() orelse break :blk ctx.bad();
                const re_v = RegexBuiltin.create(&.{ RtHelpers.makeStr(pat), RtHelpers.makeStr(fl) }, true);
                if (pending != null) {
                    Flow.caught().drop();
                    re_v.drop();
                    break :blk ctx.bad();
                }
                break :blk ctx.record(re_v);
            } else ctx.bad(),
            .array, .object, .map, .set => decodeContainer(ctx, tag, depth),
            .err => decodeError(ctx, depth),
            .array_buffer, .byte_view, .typed_array, .data_view, .blob => decodeBinary(ctx, tag),
            .port => blk: {
                const pidx = ctx.getInt(u32) orelse break :blk ctx.bad();
                break :blk if (pidx < ctx.bridge_ports.len) ctx.bridge_ports[pidx].read() else ctx.bad();
            },
            .backref => blk: {
                const oidx = ctx.getInt(u32) orelse break :blk ctx.bad();
                break :blk if (oidx < ctx.objs.items.len) ctx.objs.items[oidx].read() else ctx.bad();
            },
        };
    }
    fn decodeMessage(bytes: []const u8, bridge_ports: []*Collection) V {
        if (bytes.len < 6 or bytes[0] != wire_magic[0] or bytes[1] != wire_magic[1]) return failUndef("Invalid message header");
        var ctx = DecCtx{ .raw = bytes, .pos = 2, .bridge_ports = bridge_ports };
        defer ctx.deinit();
        const st_count = ctx.getInt(u32) orelse return failUndef("Unable to deserialize message");
        if (st_count > bytes.len / 4) return failUndef("Unable to deserialize message");
        if (comptime feat.binary) {
            for (0..st_count) |_| {
                const raw_b = ctx.getSlice() orelse return failUndef("Unable to deserialize message");
                ctx.storages.append(allocator, ByteStorage.adopt(allocator.dupe(u8, raw_b) catch @panic("out of memory"))) catch @panic("out of memory");
            }
        } else if (st_count > 0) return failUndef("Unable to deserialize message");
        return decodeVal(&ctx, 0) orelse .undef;
    }

    fn transferLocalPort(src_mp: *MessagePortObj) *Collection {
        if (comptime !feat.mc) unreachable else {
            const new_mp = MessagePortObj.create();
            const col_v = Collection.makeMessagePort(new_mp);
            new_mp.self_col = col_v.asCol();
            if (src_mp.peer) |p| {
                p.peer = new_mp;
                new_mp.peer = p;
                src_mp.peer = null;
            }
            if (src_mp.ipc_bridge) |br| {
                new_mp.ipc_bridge = br;
                src_mp.ipc_bridge = null;
                WorkerPortBridge.rebindBridgePort(br, col_v.asCol());
            }
            new_mp.queue = src_mp.queue;
            src_mp.queue = .empty;
            new_mp.started = false;
            src_mp.closed = true;
            src_mp.started = false;
            if (src_mp.self_col) |sc| MessageChannelRuntime.unmarkPending(sc);
            src_mp.clearListeners();
            return col_v.asCol();
        }
    }
    fn cloneWithTransferForPort(val: V, transfer_list: V, source_port: ?*MessagePortObj, out_ports: *std.ArrayList(*Collection)) V {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        var tx_ports: std.ArrayList(*MessagePortObj) = .empty;
        defer tx_ports.deinit(allocator);
        if (!encodeMessageForPort(val, transfer_list, source_port, &wire, &tx_ports)) return .undef;
        if (comptime feat.mc) for (tx_ports.items) |src_mp| {
            out_ports.append(allocator, transferLocalPort(src_mp)) catch @panic("out of memory");
        };
        return decodeMessage(wire.items, out_ports.items);
    }
    fn cloneWithTransfer(val: V, transfer_list: V, out_ports: *std.ArrayList(*Collection)) V {
        return cloneWithTransferForPort(val, transfer_list, null, out_ports);
    }
    fn structuredCloneArgs(args: []const V) V {
        defer Builtins.release(args);
        const opt = Builtins.arg(args, 1);
        var transfer_v: V = .undef;
        defer transfer_v.drop();
        if (!opt.isUndef() and !opt.isNil()) {
            if (!opt.isCol() or opt.asCol().kind != .object) return Flow.throwError("TypeError", "structuredClone options must be an object");
            transfer_v = CollectionOps.getBorrowed(opt, str("transfer"));
            if (pending != null) return .undef;
        }
        var ports: std.ArrayList(*Collection) = .empty;
        defer {
            for (ports.items) |p| p.drop();
            ports.deinit(allocator);
        }
        return cloneWithTransfer(Builtins.arg(args, 0), transfer_v, &ports);
    }
};
