// Extended built-in call and collection dispatch for binary views, Blob, StringDecoder, zlib, child_process, timers/promises and perf_hooks.
const NodeDispatchExtra = struct {
    const eq = std.mem.eql;

    fn callBinaryZlib(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "arraybuffer_new")) return BinaryViews.arrayBufferNew(args);
        if (comptime eq(u8, name, "arraybuffer_isView")) return BinaryViews.isView(args);
        if (comptime eq(u8, name, "dataview_new")) return BinaryViews.dataViewNew(args);
        inline for (.{
            .{ "int8", TypedArrayObj.ElemKind.int8 },
            .{ "uint8_clamped", TypedArrayObj.ElemKind.uint8_clamped },
            .{ "int16", TypedArrayObj.ElemKind.int16 },
            .{ "uint16", TypedArrayObj.ElemKind.uint16 },
            .{ "int32", TypedArrayObj.ElemKind.int32 },
            .{ "uint32", TypedArrayObj.ElemKind.uint32 },
            .{ "float32", TypedArrayObj.ElemKind.float32 },
            .{ "float64", TypedArrayObj.ElemKind.float64 },
        }) |spec| {
            if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_new")) return BinaryViews.typedNew(spec[1], args);
            if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_from")) return BinaryViews.typedFrom(spec[1], args);
            if (comptime eq(u8, name, "ta_" ++ spec[0] ++ "_of")) return BinaryViews.typedOf(spec[1], args);
        }
        if (comptime eq(u8, name, "blob_new")) return BlobBuiltin.create(args, false);
        if (comptime eq(u8, name, "file_new")) return BlobBuiltin.create(args, true);
        if (comptime eq(u8, name, "string_decoder_new")) return StringDecoderBuiltin.create(args);
        if (comptime eq(u8, name, "buffer_kMaxLength")) {
            Builtins.release(args);
            return num(@floatFromInt(BufferBuiltin.max_bytes));
        }
        if (comptime eq(u8, name, "zlib_gzipSync")) return NodeZlib.compressSync(args, .gzip);
        if (comptime eq(u8, name, "zlib_gunzipSync")) return NodeZlib.decompressSync(args, .gzip);
        if (comptime eq(u8, name, "zlib_deflateSync")) return NodeZlib.compressSync(args, .zlib);
        if (comptime eq(u8, name, "zlib_inflateSync")) return NodeZlib.decompressSync(args, .zlib);
        if (comptime eq(u8, name, "zlib_deflateRawSync")) return NodeZlib.compressSync(args, .raw);
        if (comptime eq(u8, name, "zlib_inflateRawSync")) return NodeZlib.decompressSync(args, .raw);
        if (comptime eq(u8, name, "zlib_unzipSync")) return NodeZlib.decompressSync(args, null);
        if (comptime eq(u8, name, "zlib_crc32")) return NodeZlib.crc32(args);
        return null;
    }

    fn callChildTimersPerf(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "cp_execFileSync")) return NodeChildProcess.execFileSync(args);
        if (comptime eq(u8, name, "cp_spawnSync")) return NodeChildProcess.spawnSync(args);
        if (comptime eq(u8, name, "cp_execSync")) return NodeChildProcess.execSync(args);
        if (comptime eq(u8, name, "cp_spawn")) return NodeChildProcess.spawn(args);
        if (comptime eq(u8, name, "tp_setTimeout")) return TimersPromises.setTimeoutPromise(args);
        if (comptime eq(u8, name, "tp_setImmediate")) return TimersPromises.setImmediatePromise(args);
        if (comptime eq(u8, name, "perf_timeOrigin")) {
            Builtins.release(args);
            return PerfHooks.timeOrigin();
        }
        return null;
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (callBinaryZlib(name, args)) |res| return res;
        return callChildTimersPerf(name, args);
    }

    fn readExtended(self: *Collection) ?V {
        return switch (self.kind) {
            .array_buffer => blk: {
                const copy = Collection.create(.array_buffer, 0, self.id);
                copy.array_buffer = self.array_buffer.?.clone();
                break :blk .{ .collection = copy };
            },
            .typed_array => blk: {
                const copy = Collection.create(.typed_array, 0, self.id);
                copy.typed_array = self.typed_array.?.clone();
                break :blk .{ .collection = copy };
            },
            .data_view => blk: {
                const copy = Collection.create(.data_view, 0, self.id);
                copy.data_view = self.data_view.?.clone();
                break :blk .{ .collection = copy };
            },
            .blob => blk: {
                const copy = Collection.create(.blob, 0, self.id);
                copy.blob = self.blob.?.clone();
                break :blk .{ .collection = copy };
            },
            .string_decoder => fail("StringDecoder requires ARC"),
            .child_process, .child_stream => fail("child_process.spawn requires ARC"),
            else => null,
        };
    }

    fn dropExtended(self: *Collection) void {
        switch (self.kind) {
            .array_buffer => if (self.array_buffer) |ab| ab.deinit(),
            .typed_array => if (self.typed_array) |ta| ta.deinit(),
            .data_view => if (self.data_view) |dv| dv.deinit(),
            .blob => if (self.blob) |b| b.deinit(),
            .string_decoder => if (self.string_decoder) |sd| sd.deinit(),
            .child_process => if (self.child_process) |cp| cp.deinit(),
            .child_stream => if (self.child_stream) |cs| cs.deinit(),
            else => unreachable,
        }
    }

    fn getExtendedProperty(self: *Collection, name: []const u8) ?V {
        return switch (self.kind) {
            .array_buffer => BinaryViews.abGetProperty(self.array_buffer.?, name),
            .typed_array => BinaryViews.taGetProperty(self.typed_array.?, name),
            .data_view => BinaryViews.dvGetProperty(self.data_view.?, name),
            .blob => BlobBuiltin.getProperty(self.blob.?, name),
            .string_decoder => StringDecoderBuiltin.getProperty(self.string_decoder.?, name),
            .child_process => NodeChildProcess.procGetProperty(self.child_process.?, name),
            .child_stream => NodeChildProcess.streamGetProperty(self.child_stream.?, name),
            else => null,
        };
    }

    fn reachesExtended(self: *Collection, target: *Collection) bool {
        return switch (self.kind) {
            .child_process => if (self.child_process) |cp| cp.reaches(target) else false,
            .child_stream => if (self.child_stream) |cs| cs.reaches(target) else false,
            else => false,
        };
    }

    fn extendedMethod(comptime name: []const u8, base: V, args: []const V) V {
        return switch (base.collection.kind) {
            .array_buffer => BinaryViews.abMethod(name, base, args),
            .typed_array => BinaryViews.taMethod(name, base, args),
            .data_view => BinaryViews.dvMethod(name, base, args),
            .blob => BlobBuiltin.method(name, base, args),
            .string_decoder => StringDecoderBuiltin.method(name, base, args),
            .child_process => NodeChildProcess.procMethod(name, base, args),
            .child_stream => NodeChildProcess.streamMethod(name, base, args),
            else => unreachable,
        };
    }
};
