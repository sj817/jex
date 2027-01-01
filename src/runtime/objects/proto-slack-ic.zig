// ES5 constructor dense prototype root shapes, capacity sampling, and 1-hop prototype lookup cache.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const PropIndex = _zls.PropIndex;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ProtoSlackIC = struct {
    const max_shapes: usize = 8192;
    const max_key_len: usize = 32;

    const CtorSlack = struct {
        code: usize = 0,
        env_id: u64 = 0,
        samples: u8 = 0,
        max_len: u8 = 8,
        valid: bool = false,
    };

    const ProtoHit = struct {
        first_proto_id: u64 = 0,
        key_hash: u32 = 0,
        key_len: u32 = 0,
        key_bytes: [max_key_len]u8 = @splat(0),
        holder: ?*Collection = null,
        holder_id: u64 = 0,
        holder_shape: u32 = 0,
        slot: u32 = 0,
        epoch: u32 = 0,
    };

    pub const PROTO_OBJ_BIT: u8 = 0x40;
    var proto_lookup_epoch: u32 = 1;
    var shape_root: [max_shapes]u32 = @splat(0);
    var proto_roots: [max_shapes]?*Collection = @splat(null);
    var proto_id_map: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    var ctor_slack: [256]CtorSlack = @splat(.{});
    var proto_hits: [512]ProtoHit = @splat(.{});

    pub inline fn epoch() u32 {
        return proto_lookup_epoch;
    }

    pub inline fn bumpProtoEpoch() void {
        proto_lookup_epoch +%= 1;
        if (proto_lookup_epoch == 0) proto_lookup_epoch = 1;
    }

    pub inline fn bumpIfProtoObj(c: *const Collection) void {
        if ((c.inline_bucket & PROTO_OBJ_BIT) != 0) bumpProtoEpoch();
    }

    pub fn ensureProtoRoot(proto: *Collection) u32 {
        if (comptime !use_arc) return 0;
        if (proto.kind != .object) return 0;
        if (proto_id_map.get(proto.id)) |root| return root;
        const root = ShapeTable.allocRoot();
        if (root == 0 or root >= max_shapes) return 0;
        proto.inline_bucket |= PROTO_OBJ_BIT;
        proto_roots[root] = V.makeCol(proto).read().asCol();
        shape_root[root] = root;
        proto_id_map.put(allocator, proto.id, root) catch @panic("out of memory");
        return root;
    }

    pub inline fn inheritShape(parent: u32, child: u32) void {
        if (parent < max_shapes and child < max_shapes) {
            shape_root[child] = shape_root[parent];
        }
    }

    pub inline fn hasProtoRoot(shape_id: u32) bool {
        return shape_id < max_shapes and shape_root[shape_id] != 0;
    }

    pub inline fn getProtoForShape(shape_id: u32) ?*Collection {
        if (shape_id >= max_shapes) return null;
        const root = shape_root[shape_id];
        if (root == 0 or root >= max_shapes) return null;
        return proto_roots[root];
    }

    pub inline fn getProto(col: *const Collection) ?*Collection {
        return getProtoForShape(col.shape_id);
    }

    pub fn materializeOnDeopt(c: *Collection, old_shape: u32) void {
        if (comptime !use_arc) return;
        if (old_shape == 0 or c.kind != .object or c.isDense()) return;
        const proto = getProtoForShape(old_shape) orelse return;
        if (c.lookup("\x00proto") == null) {
            CallableProps.appendRaw(c, str("\x00proto"), V.makeCol(proto).read());
        }
        c.has_proto = true;
    }

    inline fn ctorIdx(c: Callable) usize {
        const eid: u64 = if (c.env) |env| env.id else 0;
        return ((@intFromPtr(c.code) *% 2654435761) ^ @as(usize, @truncate(eid *% 40503))) & 255;
    }

    inline fn hitIdx(first_proto_id: u64, kh: u32) usize {
        return (@as(usize, @truncate(first_proto_id *% 2654435761)) ^ @as(usize, kh)) & 511;
    }

    pub fn constructObj(c: Callable, proto: V) V {
        if (proto.isCol() and proto.asCol().kind == .object) {
            const root = ensureProtoRoot(proto.asCol());
            if (root != 0) {
                const eid: u64 = if (c.env) |env| env.id else 0;
                const e = ctor_slack[ctorIdx(c)];
                const cap: usize = if (e.valid and e.code == @intFromPtr(c.code) and e.env_id == eid)
                    @min(@as(usize, e.max_len), 64)
                else
                    8;
                Collection.next_id += 1;
                const col = Collection.createWithCap(.object, 0, cap, Collection.next_id);
                col.shape_id = root;
                col.setDense(true);
                col.has_proto = true;
                return V.makeCol(col);
            }
        }
        const receiver = Collection.make(false, &.{});
        if ((proto.isCol() and proto.asCol().kind == .object) or proto.isCall()) {
            CallableProps.appendRaw(receiver.asCol(), str("\x00proto"), proto.read());
        }
        return receiver;
    }

    pub fn recordCtorObj(c: Callable, receiver: V) void {
        if (!receiver.isCol() or receiver.asCol().kind != .object) return;
        const col = receiver.asCol();
        const count: usize = if (col.isDense()) col.items.len else col.items.len / 2;
        const clamped: u8 = @intCast(@min(@max(count, 8), 64));
        const eid: u64 = if (c.env) |env| env.id else 0;
        const code_ptr = @intFromPtr(c.code);
        const e = &ctor_slack[ctorIdx(c)];
        if (!e.valid or e.code != code_ptr or e.env_id != eid) {
            e.* = .{ .code = code_ptr, .env_id = eid, .samples = 1, .max_len = clamped, .valid = true };
            return;
        }
        if (e.samples < 8) {
            e.samples += 1;
            if (clamped > e.max_len) e.max_len = clamped;
        }
    }

    pub fn lookupProtoHit(first_proto_id: u64, key: []const u8) ?V {
        if (key.len == 0 or key.len > max_key_len) return null;
        const kh = PropIndex.hashKey(key);
        const e = &proto_hits[hitIdx(first_proto_id, kh)];
        if (e.epoch != proto_lookup_epoch) return null;
        if (e.first_proto_id != first_proto_id or e.key_hash != kh or e.key_len != key.len) return null;
        if (!std.mem.eql(u8, e.key_bytes[0..key.len], key)) return null;
        const holder = e.holder orelse return null;
        if (holder.id != e.holder_id or holder.shape_id != e.holder_shape or !holder.isDense()) return null;
        if (e.slot >= holder.items.len) return null;
        return holder.items[e.slot].read();
    }

    pub fn recordProtoHit(first_proto_id: u64, key: []const u8, holder: *Collection, slot: usize) void {
        if (key.len == 0 or key.len > max_key_len) return;
        if (holder.shape_id == 0 or !holder.isDense() or slot >= std.math.maxInt(u32)) return;
        const kh = PropIndex.hashKey(key);
        const e = &proto_hits[hitIdx(first_proto_id, kh)];
        e.first_proto_id = first_proto_id;
        e.key_hash = kh;
        e.key_len = @intCast(key.len);
        @memcpy(e.key_bytes[0..key.len], key);
        e.holder = holder;
        e.holder_id = holder.id;
        e.holder_shape = holder.shape_id;
        e.slot = @intCast(slot);
        e.epoch = proto_lookup_epoch;
    }

    pub fn cleanup() void {
        for (&proto_roots) |*slot| {
            if (slot.*) |p| {
                V.makeCol(p).drop();
                slot.* = null;
            }
        }
        @memset(&shape_root, 0);
        proto_id_map.deinit(allocator);
        proto_id_map = .empty;
        @memset(&ctor_slack, CtorSlack{});
        @memset(&proto_hits, ProtoHit{});
        proto_lookup_epoch = 1;
    }
};
