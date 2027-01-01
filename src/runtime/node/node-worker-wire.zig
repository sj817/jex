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
const MessagePortObj = _zls.MessagePortObj;
const NodeNetWt39 = _zls.NodeNetWt39;
const NodeWorkerWireDec = _zls.NodeWorkerWireDec;
const NodeWorkerWireEnc = _zls.NodeWorkerWireEnc;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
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
        if (comptime !feat.binary) {
            return false;
        } else {
            return ab.detached or ((comptime @hasField(ByteStorage, "detached")) and ab.storage.detached);
        }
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
                    plan.abs.append(allocator, .{ .ab = ab, .old_st = ab.storage }) catch
                        @panic("out of memory");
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

    const writeError = NodeWorkerWireEnc.writeError;
    const writeView = NodeWorkerWireEnc.writeView;
    const writeBinary = NodeWorkerWireEnc.writeBinary;
    const writeCollection = NodeWorkerWireEnc.writeCollection;

    fn writeVal(ctx: *EncCtx, v: V, depth: usize) bool {
        if (depth > max_depth) return failBool("Maximum serialization depth exceeded");
        switch (v.view()) {
            .undef => putU8(&ctx.body, @intFromEnum(Tag.undef)),
            .nil => putU8(&ctx.body, @intFromEnum(Tag.nil)),
            .boolean => |b| {
                const tag = if (b) Tag.bool_true else Tag.bool_false;
                putU8(&ctx.body, @intFromEnum(tag));
            },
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

    fn encodeMessageForPort(
        val: V,
        transfer_list: V,
        source_port: ?*MessagePortObj,
        out_buf: *std.ArrayList(u8),
        out_transferred_ports: *std.ArrayList(*MessagePortObj),
    ) bool {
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

    fn encodeMessage(
        val: V,
        transfer_list: V,
        out_buf: *std.ArrayList(u8),
        out_transferred_ports: *std.ArrayList(*MessagePortObj),
    ) bool {
        return encodeMessageForPort(val, transfer_list, null, out_buf, out_transferred_ports);
    }

    const decodeMessage = NodeWorkerWireDec.decodeMessage;
    const transferLocalPort = NodeWorkerWireDec.transferLocalPort;
    const cloneWithTransferForPort = NodeWorkerWireDec.cloneWithTransferForPort;
    const cloneWithTransfer = NodeWorkerWireDec.cloneWithTransfer;
    const structuredCloneArgs = NodeWorkerWireDec.structuredCloneArgs;
};
// @jex-rt:end
