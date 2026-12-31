// Structured-clone transferList engine and binary wire codec for MessagePort and Worker IPC.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const ArrayBufferObj = _zls.ArrayBufferObj;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const LangOps = _zls.LangOps;
const MessagePortObj = _zls.MessagePortObj;
const NodeNetWt39 = _zls.NodeNetWt39;
const NodeWorkerWireDec = _zls.NodeWorkerWireDec;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeWorkerWire = struct {
    const max_depth: usize = 256;
    const wire_magic = [2]u8{ 0x4A, 0x57 };
    const StoragePtr = if (feat.binary) *ByteStorage else *anyopaque;

    const Tag = enum(u8) {
        undef,
        nil,
        bool_false,
        bool_true,
        num,
        str,
        bigint,
        date,
        regexp,
        array,
        object,
        map,
        set,
        array_buffer,
        byte_view,
        typed_array,
        err,
        data_view,
        blob,
        port,
        backref,
    };
    const TxAb = if (feat.binary) struct {
        ab: *ArrayBufferObj,
        old_st: *ByteStorage,
    } else struct {};

    const TransferPlan = struct {
        abs: std.ArrayList(TxAb) = .empty,
        ports: std.ArrayList(*MessagePortObj) = .empty,

        fn deinit(self: *TransferPlan) void {
            self.abs.deinit(allocator);
            self.ports.deinit(allocator);
        }

        fn findAb(self: *const TransferPlan, st: StoragePtr) ?usize {
            if (comptime feat.binary) {
                for (self.abs.items, 0..) |it, i| {
                    if (it.old_st == st) return i;
                }
            }

            return null;
        }

        fn findPort(self: *const TransferPlan, mp: *const MessagePortObj) ?usize {
            if (comptime feat.mc) {
                for (self.ports.items, 0..) |it, i| {
                    if (it == mp) return i;
                }
            }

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
        if (comptime feat.mc) {
            if (NodeNetWt39.isMarkedAsUncloneable(V.makeCol(c))) return true;
        }

        if (c.kind != .object) return false;
        if (c.is_class or c.lookup("\x00ee") != null) return true;
        if (c.lookup("\x00tag")) |t| {
            if (t.*.isStr()) return true;
        }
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
            if (comptime feat.mc) {
                if (NodeNetWt39.isMarkedAsUntransferableVal(item)) {
                    return failBool("Cannot transfer object marked as untransferable");
                }
            }
            if (comptime feat.binary) {
                if (item.asCol().kind == .array_buffer) {
                    const ab = item.asCol().data.array_buffer.?;
                    if (isAbDetached(ab)) return failBool("ArrayBuffer is already detached");
                    if (plan.findAb(ab.storage) != null) {
                        return failBool("Duplicate ArrayBuffer in transferList");
                    }
                    plan.abs.append(allocator, .{ .ab = ab, .old_st = ab.storage }) catch @panic("out of memory");
                    continue;
                }
            }
            if (comptime feat.mc) {
                if (item.asCol().kind == .message_port) {
                    const mp = item.asCol().data.message_port.?;
                    if (mp.closed) return failBool("MessagePort is already closed");
                    if (source_port) |sp| {
                        if (mp == sp or (sp.peer != null and mp == sp.peer.?)) {
                            return failBool("Cannot transfer source or target MessagePort");
                        }
                    }
                    if (plan.findPort(mp) != null) {
                        return failBool("Duplicate MessagePort in transferList");
                    }
                    plan.ports.append(allocator, mp) catch @panic("out of memory");
                    continue;
                }
            }
            return failBool("Object in transferList is not transferable");
        }
        if (pending != null) return false;
        if (!use_arc and (plan.abs.items.len > 0 or plan.ports.items.len > 0)) {
            fail("transferList requires ARC");
        }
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
            for (self.storages.items, 0..) |ex, i| {
                if (ex == st) return @intCast(i);
            }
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
        if (bytes.len > std.math.maxInt(u32)) {
            return failBool("Value exceeds maximum serialized length");
        }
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
        if (code_s) |cs| {
            if (!writeVal(ctx, cs.*, depth + 1)) return false;
        }
        if (has_stack) {
            if (!putSlice(&ctx.body, stack_s.?.*.asStr().bytes)) return false;
        }
        if (cause_s) |cs| {
            if (!writeVal(ctx, cs.*, depth + 1)) return false;
        }
        return true;
    }

    fn writeView(ctx: *EncCtx, tag: Tag, st: StoragePtr, extra_b: ?u8, off: usize, log_off: usize, len: usize, blen: usize) bool {
        if (comptime !feat.binary) return false else {
            if (comptime @hasField(ByteStorage, "detached")) {
                if (st.detached) return failBool("Cannot clone detached view");
            }
            if (off > st.data.len or blen > st.data.len - off) {
                return failBool("Cannot clone detached view");
            }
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
        if (comptime feat.mc) {
            if (c.kind == .message_port) {
                const pidx = ctx.plan.findPort(c.data.message_port.?) orelse return failBool("MessagePort could not be cloned");
                putU8(&ctx.body, @intFromEnum(Tag.port));
                putInt(&ctx.body, u32, @intCast(pidx));
                return true;
            }
        }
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
                for (c.items) |it| {
                    if (!writeVal(ctx, it, depth + 1)) break :blk false;
                }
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
                        if (!putSlice(&ctx.body, kbuf[i].asStr().bytes) or !writeVal(ctx, c.items[i], depth + 1)) {
                            break :blk false;
                        }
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
                    if (!putSlice(&ctx.body, c.items[i].asStr().bytes) or !writeVal(ctx, c.items[i + 1], depth + 1)) {
                        break :blk false;
                    }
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
                    if (c.kind == .map and !writeVal(ctx, row.value, depth + 1)) {
                        break :blk false;
                    }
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
        if (comptime feat.binary) {
            for (ctx.storages.items) |st| {
                if (!putSlice(out_buf, st.data)) return false;
            }
        }
        out_buf.appendSlice(allocator, ctx.body.items) catch @panic("out of memory");
        if (comptime feat.binary) for (plan.abs.items) |it| {
            allocator.free(it.old_st.data);
            it.old_st.data = &.{};
            if (comptime @hasField(ByteStorage, "detached")) it.old_st.detached = true;
            it.ab.detached = true;
            it.ab.max_byte_len = 0;
        };
        if (comptime feat.mc) {
            for (plan.ports.items) |mp| {
                out_transferred_ports.append(allocator, mp) catch @panic("out of memory");
            }
        }
        return true;
    }

    fn encodeMessage(val: V, transfer_list: V, out_buf: *std.ArrayList(u8), out_transferred_ports: *std.ArrayList(*MessagePortObj)) bool {
        return encodeMessageForPort(val, transfer_list, null, out_buf, out_transferred_ports);
    }

    const decodeMessage = NodeWorkerWireDec.decodeMessage;
    const transferLocalPort = NodeWorkerWireDec.transferLocalPort;
    const cloneWithTransferForPort = NodeWorkerWireDec.cloneWithTransferForPort;
    const cloneWithTransfer = NodeWorkerWireDec.cloneWithTransfer;
    const structuredCloneArgs = NodeWorkerWireDec.structuredCloneArgs;
};
// @jex-rt:end
