// Native worker_threads structured clone decoder and transfer helpers (NodeWorkerWireDec).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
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
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const MessagePortObj = _zls.MessagePortObj;
const NodeWorkerWire = _zls.NodeWorkerWire;
const Pack = _zls.Pack;
const RegexBuiltin = _zls.RegexBuiltin;
const RtHelpers = _zls.RtHelpers;
const TypedArrayObj = _zls.TypedArrayObj;
const V = _zls.V;
const WorkerPortBridge = _zls.WorkerPortBridge;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeWorkerWireDec = struct {
    const max_depth = NodeWorkerWire.max_depth;
    const wire_magic = NodeWorkerWire.wire_magic;
    const StoragePtr = NodeWorkerWire.StoragePtr;
    const Tag = NodeWorkerWire.Tag;
    const failVal = NodeWorkerWire.failVal;
    const failUndef = NodeWorkerWire.failUndef;
    const failPack = NodeWorkerWire.failPack;
    const encodeMessageForPort = NodeWorkerWire.encodeMessageForPort;
    const encodeMessage = NodeWorkerWire.encodeMessage;
    const DecCtx = struct {
        raw: []const u8,
        pos: usize = 0,
        storages: std.ArrayList(StoragePtr) = .empty,
        bridge_ports: []*Collection,
        objs: std.ArrayList(V) = .empty,

        fn deinit(self: *DecCtx) void {
            for (self.objs.items) |v| v.drop();
            self.objs.deinit(allocator);
            if (comptime feat.binary) {
                for (self.storages.items) |st| st.release();
            }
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
                b.* = .{
                    .data = BlobObj.dupeBytes(data),
                    .mime = BlobObj.dupeBytes(mime),
                    .is_file = is_f,
                    .name = BlobObj.dupeBytes(nm),
                    .last_modified = lm,
                };
                return ctx.record(Collection.makeBlob(b));
            }
            const sidx = ctx.getInt(u32) orelse return ctx.bad();

            if (sidx >= ctx.storages.items.len) return ctx.bad();
            const st = ctx.storages.items[sidx];
            switch (tag) {
                .array_buffer => {
                    const res = (ctx.getInt(u8) orelse return ctx.bad()) != 0;
                    const max_len = ctx.getInt(u32) orelse return ctx.bad();
                    if (res and (max_len < st.data.len or max_len > BufferBuiltin.max_bytes)) {
                        return ctx.bad();
                    }
                    const ab = ArrayBufferObj.wrap(st.retain());
                    ab.resizable = res;
                    ab.max_byte_len = max_len;
                    return ctx.record(Collection.makeArrayBuffer(ab));
                },
                .byte_view => {
                    const m = readViewMeta(ctx, st.data.len, 1) orelse return ctx.bad();
                    const view = allocator.create(ByteView) catch @panic("out of memory");
                    view.* = .{
                        .storage = st.retain(),
                        .offset = m.off,
                        .logical_offset = m.log_off,
                        .len = m.len,
                        .is_buffer = false,
                    };
                    return ctx.record(Collection.makeBytes(view));
                },
                .typed_array => {
                    const kb = ctx.getInt(u8) orelse return ctx.bad();
                    if (kb >= @typeInfo(TypedArrayObj.ElemKind).@"enum".fields.len) {
                        return ctx.bad();
                    }
                    const kind: TypedArrayObj.ElemKind = @enumFromInt(kb);
                    const m = readViewMeta(ctx, st.data.len, TypedArrayObj.elemSize(kind)) orelse
                        return ctx.bad();
                    const obj = TypedArrayObj.initObj(st.retain(), m.off, m.log_off, m.len, kind);
                    return ctx.record(Collection.makeTypedArray(obj));
                },
                .data_view => {
                    const m = readViewMeta(ctx, st.data.len, 1) orelse return ctx.bad();
                    const obj = DataViewObj.initObj(st.retain(), m.off, m.log_off, m.len);
                    return ctx.record(Collection.makeDataView(obj));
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

        if ((flags & 2) != 0) {
            pack.field(str("code"), decodeVal(ctx, depth + 1) orelse return failPack(&pack));
        }
        if ((flags & 4) != 0) {
            const sb = ctx.getSlice() orelse return failPack(&pack);
            pack.field(str("stack"), RtHelpers.makeStr(sb));
        }

        if ((flags & 8) != 0) {
            pack.field(str("cause"), decodeVal(ctx, depth + 1) orelse return failPack(&pack));
        }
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
                const bi = BigIntObj.fromStringBase(ctx.getSlice() orelse break :blk ctx.bad()) orelse
                    break :blk ctx.bad();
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
                if (pidx < ctx.bridge_ports.len) break :blk ctx.bridge_ports[pidx].read();
                break :blk ctx.bad();
            },
            .backref => blk: {
                const oidx = ctx.getInt(u32) orelse break :blk ctx.bad();
                if (oidx < ctx.objs.items.len) break :blk ctx.objs.items[oidx].read();
                break :blk ctx.bad();
            },
        };
    }

    fn decodeMessage(bytes: []const u8, bridge_ports: []*Collection) V {
        if (bytes.len < 6 or bytes[0] != wire_magic[0] or bytes[1] != wire_magic[1]) {
            return failUndef("Invalid message header");
        }
        var ctx = DecCtx{ .raw = bytes, .pos = 2, .bridge_ports = bridge_ports };
        defer ctx.deinit();
        const st_count = ctx.getInt(u32) orelse return failUndef("Unable to deserialize message");
        if (st_count > bytes.len / 4) return failUndef("Unable to deserialize message");
        if (comptime feat.binary) {
            for (0..st_count) |_| {
                const raw_b = ctx.getSlice() orelse return failUndef("Unable to deserialize message");
                ctx.storages.append(
                    allocator,
                    ByteStorage.adopt(allocator.dupe(u8, raw_b) catch @panic("out of memory")),
                ) catch
                    @panic("out of memory");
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

    fn cloneWithTransferForPort(
        val: V,
        transfer_list: V,
        source_port: ?*MessagePortObj,
        out_ports: *std.ArrayList(*Collection),
    ) V {
        var wire: std.ArrayList(u8) = .empty;
        defer wire.deinit(allocator);
        var tx_ports: std.ArrayList(*MessagePortObj) = .empty;
        defer tx_ports.deinit(allocator);
        if (!encodeMessageForPort(val, transfer_list, source_port, &wire, &tx_ports)) {
            return .undef;
        }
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
            if (!opt.isCol() or opt.asCol().kind != .object) {
                return Flow.throwError("TypeError", "structuredClone options must be an object");
            }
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
// @jex-rt:end
