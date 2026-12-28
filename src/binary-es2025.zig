// ES2024 ArrayBuffer.prototype.transfer and transferToFixedLength helpers.
const ArrayBufferTransfer = struct {
    fn transfer(base: V, args: []const V, fixed: bool) V {
        _ = fixed;
        if (!use_arc) fail("ArrayBuffer.transfer requires ARC");
        const ab = base.collection.array_buffer.?;
        if (ab.detached) return Flow.throwError("TypeError", "Cannot transfer a detached ArrayBuffer");
        const old_bytes = ab.storage.data;
        const new_len: usize = if (args.len == 0 or args[0] == .undef)
            old_bytes.len
        else blk: {
            const raw = NumberBuiltin.toNumber(args[0]);
            const n = if (std.math.isNan(raw)) 0.0 else @trunc(raw);
            if (!std.math.isFinite(n) or n < 0 or n > @as(f64, @floatFromInt(BufferBuiltin.max_bytes))) {
                return Flow.throwError("RangeError", "Invalid ArrayBuffer length");
            }
            break :blk if (n == 0.0) 0 else @intFromFloat(n);
        };
        const new_st = ByteStorage.alloc(new_len);
        const copy_len = @min(old_bytes.len, new_len);
        if (copy_len > 0) @memcpy(new_st.data[0..copy_len], old_bytes[0..copy_len]);
        ab.storage.release();
        ab.storage = ByteStorage.alloc(0);
        ab.detached = true;
        return Collection.makeArrayBuffer(ArrayBufferObj.wrap(new_st));
    }
};
