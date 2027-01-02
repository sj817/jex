// Process-global in-process worker message queues with zero-copy SharedBlock transfer.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const EventLoop = _zls.EventLoop;
const MessagePortObj = _zls.MessagePortObj;
const NodeWorkerWire = _zls.NodeWorkerWire;
const ObjectsEnum = _zls.ObjectsEnum;
const SharedArrayBufferBuiltin = _zls.SharedArrayBufferBuiltin;
const V = _zls.V;
const str = _zls.str;
// @jex-zls:end

// @jex-rt:begin
pub const WorkerInProc = struct {
    const work_alloc = std.heap.smp_allocator;
    pub const worker_stack_size: usize = 16 * 1024 * 1024;
    const SharedBlock = SharedArrayBufferBuiltin.SharedBlock;

    pub const MsgKind = enum(u8) {
        wire = 1,
        sab = 2,
        kv_sab = 3,
        err = 4,
    };

    pub const SabField = struct {
        key: []u8,
        blk: *SharedBlock,
    };

    pub const InProcMsg = struct {
        kind: MsgKind = .wire,
        wire: []u8 = &.{},
        sab: ?*SharedBlock = null,
        sab_fields: []SabField = &.{},
        err_msg: []u8 = &.{},

        pub fn deinit(self: *InProcMsg) void {
            if (self.wire.len > 0) {
                work_alloc.free(self.wire);
            }

            if (self.err_msg.len > 0) {
                work_alloc.free(self.err_msg);
            }

            if (self.sab) |blk| {
                blk.release();
            }

            for (self.sab_fields) |f| {
                work_alloc.free(f.key);
                f.blk.release();
            }

            if (self.sab_fields.len > 0) {
                work_alloc.free(self.sab_fields);
            }

            self.* = .{};
        }
    };

    pub const MsgQueue = struct {
        lock: std.atomic.Value(bool) = .init(false),
        ready: std.atomic.Value(bool) = .init(false),
        items: std.ArrayList(InProcMsg) = .empty,

        fn acquire(self: *MsgQueue) void {
            while (self.lock.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
                std.atomic.spinLoopHint();
            }
        }

        fn release(self: *MsgQueue) void {
            self.lock.store(false, .release);
        }

        pub fn push(self: *MsgQueue, msg: InProcMsg) void {
            self.acquire();
            self.items.append(work_alloc, msg) catch @panic("out of memory");
            self.ready.store(true, .release);
            self.release();
            wakeLoop();
        }

        pub fn drain(self: *MsgQueue, out: *std.ArrayList(InProcMsg)) bool {
            if (!self.ready.load(.acquire)) {
                return false;
            }

            self.acquire();
            const moved = self.items;
            self.items = .empty;
            self.ready.store(false, .release);
            self.release();

            if (moved.items.len == 0) {
                return false;
            }

            var tmp = moved;
            defer tmp.deinit(work_alloc);
            out.appendSlice(work_alloc, tmp.items) catch @panic("out of memory");
            return true;
        }

        pub fn deinit(self: *MsgQueue) void {
            self.acquire();
            var tmp = self.items;
            self.items = .empty;
            self.ready.store(false, .release);
            self.release();

            for (tmp.items) |*m| {
                m.deinit();
            }
            tmp.deinit(work_alloc);
        }
    };

    pub const InProcPort = struct {
        tid: u64,
        refs: std.atomic.Value(u32) = .init(2),
        online: std.atomic.Value(bool) = .init(false),
        done: std.atomic.Value(bool) = .init(false),
        terminated: std.atomic.Value(bool) = .init(false),
        exit_code: std.atomic.Value(i64) = .init(0),
        to_worker: MsgQueue = .{},
        to_parent: MsgQueue = .{},
        worker_data: InProcMsg = .{},
        name: []u8 = &.{},
        entry_path: []u8 = &.{},

        pub fn retain(self: *InProcPort) *InProcPort {
            _ = self.refs.fetchAdd(1, .acq_rel);
            return self;
        }

        pub fn release(self: *InProcPort) void {
            if (self.refs.fetchSub(1, .acq_rel) == 1) {
                self.to_worker.deinit();
                self.to_parent.deinit();
                self.worker_data.deinit();
                if (self.name.len > 0) {
                    work_alloc.free(self.name);
                }

                if (self.entry_path.len > 0) {
                    work_alloc.free(self.entry_path);
                }

                work_alloc.destroy(self);
            }
        }
    };

    fn wakeLoop() void {
        if (comptime @hasDecl(EventLoop, "wake")) {
            EventLoop.wake();
        }
    }

    pub fn createPort(tid: u64, name: []const u8, entry_path: []const u8) *InProcPort {
        const port = work_alloc.create(InProcPort) catch @panic("out of memory");
        port.* = .{
            .tid = tid,
            .name = if (name.len > 0)
                work_alloc.dupe(u8, name) catch @panic("out of memory")
            else
                &.{},
            .entry_path = if (entry_path.len > 0)
                work_alloc.dupe(u8, entry_path) catch @panic("out of memory")
            else
                &.{},
        };
        return port;
    }

    pub fn encodeValue(val: V, out_msg: *InProcMsg) bool {
        out_msg.* = .{};

        if (comptime feat.binary) {
            if (SharedArrayBufferBuiltin.getBlockFromV(val)) |blk| {
                out_msg.kind = .sab;
                out_msg.sab = blk.retain();
                return true;
            }

            if (val.isCol() and val.asCol().kind == .object) {
                var fields: std.ArrayList(SabField) = .empty;
                errdefer {
                    for (fields.items) |f| {
                        work_alloc.free(f.key);
                        f.blk.release();
                    }
                    fields.deinit(work_alloc);
                }

                const col = val.asCol();
                const obj = Collection.make(false, &.{});
                defer obj.drop();

                const keys = ObjectsEnum.ownVisibleKeys(col, false);
                defer ObjectsEnum.freeKeys(keys);
                var has_sab = false;
                for (keys) |k| {
                    if (!k.isStr()) {
                        continue;
                    }

                    const ks = k.asStr().bytes;
                    if (ks.len > 0 and ks[0] == 0) {
                        continue;
                    }

                    const fv_ptr = col.lookup(ks) orelse continue;
                    const fv = fv_ptr.*;
                    if (SharedArrayBufferBuiltin.getBlockFromV(fv)) |blk| {
                        has_sab = true;
                        fields.append(work_alloc, .{
                            .key = work_alloc.dupe(u8, ks) catch @panic("out of memory"),
                            .blk = blk.retain(),
                        }) catch @panic("out of memory");
                    } else {
                        CollectionOps.define(obj, str(ks), fv.read());
                    }
                }

                if (has_sab) {
                    var buf: std.ArrayList(u8) = .empty;
                    defer buf.deinit(work_alloc);
                    var ports: std.ArrayList(*MessagePortObj) = .empty;
                    defer ports.deinit(work_alloc);
                    if (!NodeWorkerWire.encodeMessage(obj, .undef, &buf, &ports)) {
                        return false;
                    }

                    out_msg.kind = .kv_sab;
                    out_msg.wire = work_alloc.dupe(u8, buf.items) catch @panic("out of memory");
                    out_msg.sab_fields = fields.toOwnedSlice(work_alloc) catch @panic("out of memory");
                    return true;
                }

                fields.deinit(work_alloc);
            }
        }

        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(work_alloc);
        var ports: std.ArrayList(*MessagePortObj) = .empty;
        defer ports.deinit(work_alloc);
        if (!NodeWorkerWire.encodeMessage(val, .undef, &buf, &ports)) {
            return false;
        }

        out_msg.kind = .wire;
        out_msg.wire = work_alloc.dupe(u8, buf.items) catch @panic("out of memory");
        return true;
    }

    pub fn decodeValue(msg: *InProcMsg) V {
        switch (msg.kind) {
            .sab => {
                if (msg.sab) |blk| {
                    msg.sab = null;
                    if (comptime feat.binary) {
                        return SharedArrayBufferBuiltin.adoptBlockAsArrayBuffer(blk);
                    }

                    blk.release();
                }

                return .undef;
            },
            .kv_sab => {
                const obj = NodeWorkerWire.decodeMessage(msg.wire, &.{});
                if (comptime feat.binary) {
                    if (obj.isCol() and obj.asCol().kind == .object) {
                        for (msg.sab_fields) |*f| {
                            const sab_v = SharedArrayBufferBuiltin.adoptBlockAsArrayBuffer(f.blk);
                            CollectionOps.define(obj, str(f.key), sab_v);
                            work_alloc.free(f.key);
                            f.key = &.{};
                        }

                        if (msg.sab_fields.len > 0) {
                            work_alloc.free(msg.sab_fields);
                            msg.sab_fields = &.{};
                        }
                    }
                }

                return obj;
            },
            .wire => return NodeWorkerWire.decodeMessage(msg.wire, &.{}),
            .err => return str(msg.err_msg),
        }
    }

    pub fn makeErrMsg(text: []const u8) InProcMsg {
        return .{
            .kind = .err,
            .err_msg = work_alloc.dupe(u8, text) catch @panic("out of memory"),
        };
    }
};
// @jex-rt:end
