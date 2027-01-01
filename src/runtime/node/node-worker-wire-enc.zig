// Structured-clone value encoders (Error, TypedArray, Binary, Collection) for worker_threads.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const feat = _zls.feat;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const LangOps = _zls.LangOps;
const NodeWorkerWire = _zls.NodeWorkerWire;
const ShapeTable = _zls.ShapeTable;
const V = _zls.V;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeWorkerWireEnc = struct {
    const EncCtx = NodeWorkerWire.EncCtx;
    const Tag = NodeWorkerWire.Tag;
    const putU8 = NodeWorkerWire.putU8;
    const isAbDetached = NodeWorkerWire.isAbDetached;
    const isUncloneableObj = NodeWorkerWire.isUncloneableObj;
    const putSlice = NodeWorkerWire.putSlice;
    const StoragePtr = NodeWorkerWire.StoragePtr;
    const failBool = NodeWorkerWire.failBool;
    const writeVal = NodeWorkerWire.writeVal;
    const putInt = NodeWorkerWire.putInt;
    const isPublicKey = NodeWorkerWire.isPublicKey;
    fn writeError(ctx: *EncCtx, c: *Collection, depth: usize) bool {
        const name_b: []const u8 =
            if (c.lookup("name")) |ns|
                (if (ns.*.isStr()) ns.asStr().bytes else "Error")
            else
                LangOps.builtinErrorName(c) orelse "Error";
        const msg_b: []const u8 =
            if (c.lookup("message")) |ms|
                (if (ms.*.isStr()) ms.asStr().bytes else "")
            else
                "";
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

    fn writeView(
        ctx: *EncCtx,
        tag: Tag,
        st: StoragePtr,
        extra_b: ?u8,
        off: usize,
        log_off: usize,
        len: usize,
        blen: usize,
    ) bool {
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
        if (comptime !feat.binary) return false;

        return switch (c.kind) {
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
            .bytes => writeView(
                ctx,
                .byte_view,
                c.data.bytes.?.storage,
                null,
                c.data.bytes.?.offset,
                c.data.bytes.?.logical_offset,
                c.data.bytes.?.len,
                c.data.bytes.?.len,
            ),
            .typed_array => writeView(
                ctx,
                .typed_array,
                c.data.typed_array.?.storage,
                @intFromEnum(c.data.typed_array.?.elem_kind),
                c.data.typed_array.?.byte_offset,
                c.data.typed_array.?.logical_offset,
                c.data.typed_array.?.len,
                c.data.typed_array.?.byteLen(),
            ),
            .data_view => writeView(
                ctx,
                .data_view,
                c.data.data_view.?.storage,
                null,
                c.data.data_view.?.byte_offset,
                c.data.data_view.?.logical_offset,
                c.data.data_view.?.byte_len,
                c.data.data_view.?.byte_len,
            ),
            .blob => blk: {
                const b = c.data.blob.?;
                putU8(&ctx.body, @intFromEnum(Tag.blob));
                putU8(&ctx.body, if (b.is_file) 1 else 0);
                putInt(&ctx.body, u64, @bitCast(b.last_modified));
                break :blk putSlice(&ctx.body, b.mime) and putSlice(&ctx.body, b.name) and
                    putSlice(&ctx.body, b.data);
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
                const pidx = ctx.plan.findPort(c.data.message_port.?) orelse
                    return failBool("MessagePort could not be cloned");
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
                break :blk putSlice(&ctx.body, c.data.regex.?.source) and
                    putSlice(&ctx.body, c.data.regex.?.flags_str);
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
                        if (!putSlice(&ctx.body, kbuf[i].asStr().bytes) or
                            !writeVal(ctx, c.items[i], depth + 1))
                        {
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
                    if (!putSlice(&ctx.body, c.items[i].asStr().bytes) or
                        !writeVal(ctx, c.items[i + 1], depth + 1))
                    {
                        break :blk false;
                    }
                }
                break :blk true;
            },
            .map, .set => blk: {
                const tbl = c.data.table.?;
                const tag = if (c.kind == .map) Tag.map else Tag.set;
                putU8(&ctx.body, @intFromEnum(tag));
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
};
