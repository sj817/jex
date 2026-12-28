// Lightweight zero-GC call-frame stack for Error.prototype.stack, Error.captureStackTrace, and util.getCallSites.
const CallStack = struct {
    const Meta = struct { name: []const u8, file: []const u8, line: u32 };

    var frames: [256]usize = undefined;
    var depth: usize = 0;
    var limit: f64 = 10.0;

    fn push(id: usize) void {
        if (depth < frames.len) frames[depth] = id;
        depth += 1;
    }

    fn pop() void {
        if (depth > 0) depth -= 1;
    }

    fn effectiveLimit() usize {
        if (std.math.isNan(limit) or limit <= 0.0) return 0;
        if (std.math.isInf(limit) or limit > 256.0) return frames.len;
        return @intFromFloat(@floor(limit));
    }

    fn format(err_name: []const u8, err_msg: []const u8) V {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        if (err_name.len > 0) {
            out.appendSlice(allocator, err_name) catch @panic("out of memory");
            if (err_msg.len > 0) {
                out.appendSlice(allocator, ": ") catch @panic("out of memory");
                out.appendSlice(allocator, err_msg) catch @panic("out of memory");
            }
        } else if (err_msg.len > 0) {
            out.appendSlice(allocator, err_msg) catch @panic("out of memory");
        }
        const cap = effectiveLimit();
        const avail = @min(depth, frames.len);
        const count = @min(avail, cap);
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const id = frames[avail - 1 - i];
            const meta: Meta = if (id < fn_meta.len) fn_meta[id] else .{ .name = "", .file = "<native>", .line = 1 };
            var lbuf: [32]u8 = undefined;
            const line_s = std.fmt.bufPrint(&lbuf, "{d}", .{meta.line}) catch "1";
            if (meta.name.len > 0) {
                out.appendSlice(allocator, "\n    at ") catch @panic("out of memory");
                out.appendSlice(allocator, meta.name) catch @panic("out of memory");
                out.appendSlice(allocator, " (") catch @panic("out of memory");
                out.appendSlice(allocator, meta.file) catch @panic("out of memory");
                out.append(allocator, ':') catch @panic("out of memory");
                out.appendSlice(allocator, line_s) catch @panic("out of memory");
                out.appendSlice(allocator, ":1)") catch @panic("out of memory");
            } else {
                out.appendSlice(allocator, "\n    at ") catch @panic("out of memory");
                out.appendSlice(allocator, meta.file) catch @panic("out of memory");
                out.append(allocator, ':') catch @panic("out of memory");
                out.appendSlice(allocator, line_s) catch @panic("out of memory");
                out.appendSlice(allocator, ":1") catch @panic("out of memory");
            }
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn setOwnField(col: *Collection, key: []const u8, val: V) void {
        if (col.lookup(key)) |slot| {
            slot.replace(val);
            return;
        }
        const len = col.items.len;
        col.items = allocator.realloc(col.items, len + 2) catch @panic("out of memory");
        col.items[len] = str(key);
        col.items[len + 1] = val;
    }

    fn attach(col: *Collection) void {
        if (col.lookup("stack") != null) return;
        const n_v = if (col.lookup("name")) |s| s.* else .undef;
        const m_v = if (col.lookup("message")) |s| s.* else .undef;
        const err_name = if (n_v == .str) n_v.str.bytes else "Error";
        const err_msg = if (m_v == .str) m_v.str.bytes else "";
        setOwnField(col, "stack", format(err_name, err_msg));
    }

    fn captureStackTrace(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target != .collection or target.collection.kind != .object) {
            return Flow.throwError("TypeError", "Error.captureStackTrace target must be an object");
        }
        const col = target.collection;
        if (col.is_frozen) return Flow.throwError("TypeError", "Cannot assign to read only property 'stack'");
        const n_v = if (col.lookup("name")) |s| s.* else .undef;
        const m_v = if (col.lookup("message")) |s| s.* else .undef;
        const err_name = if (n_v == .str) n_v.str.bytes else "Error";
        const err_msg = if (m_v == .str) m_v.str.bytes else "";
        setOwnField(col, "stack", format(err_name, err_msg));
        return .undef;
    }

    fn getLimit(args: []const V) V {
        defer Builtins.release(args);
        return num(limit);
    }

    fn setLimit(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        limit = if (v == .num) v.num else NumberBuiltin.toNumber(v);
        return num(limit);
    }

    fn getCallSites(args: []const V) V {
        defer Builtins.release(args);
        var max_count: usize = 10;
        const a0 = Builtins.arg(args, 0);
        if (a0 == .num and std.math.isFinite(a0.num) and a0.num >= 0.0) {
            max_count = @intFromFloat(@min(a0.num, 200.0));
        }
        const avail = @min(depth, frames.len);
        const count = @min(avail, max_count);
        var pack: Pack = .{};
        defer pack.free();
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const id = frames[avail - 1 - i];
            const meta: Meta = if (id < fn_meta.len) fn_meta[id] else .{ .name = "", .file = "<native>", .line = 1 };
            pack.add(Collection.make(false, &.{
                str("functionName"), str(meta.name),
                str("scriptName"),   str(meta.file),
                str("lineNumber"),   num(@floatFromInt(meta.line)),
                str("columnNumber"), num(1),
            }));
        }
        return Collection.make(true, pack.values.items);
    }
};
