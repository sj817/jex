// Lightweight zero-GC call-frame stack for Error stack traces and util.getCallSites.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const fn_meta = _zls.fn_meta;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const LangOps = _zls.LangOps;
const NumberBuiltin = _zls.NumberBuiltin;
const Pack = _zls.Pack;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const CallStack = struct {
    const Meta = struct { name: []const u8, file: []const u8, line: u32, col: u32 = 1 };

    var frames: [256]usize = undefined;
    var depth: usize = 0;
    var limit: f64 = 10.0;
    var prepare_stack_trace: V = .undef;
    var in_prepare_stack_trace: bool = false;

    pub inline fn push(id: usize) void {
        const d = depth;
        if (d < frames.len) frames[d] = id;
        depth = d + 1;
    }

    pub inline fn pop() void {
        const d = depth;
        if (d > 0) depth = d - 1;
    }

    fn cleanup() void {
        prepare_stack_trace.drop();
        prepare_stack_trace = .undef;
        in_prepare_stack_trace = false;
        limit = 10.0;
    }

    fn effectiveLimit() usize {
        if (std.math.isNan(limit) or limit <= 0.0) return 0;
        if (std.math.isInf(limit) or limit > 256.0) return frames.len;
        return @intFromFloat(@floor(limit));
    }

    const _jex_sa_meta = struct {
        extern var jex_fn_meta_ptr: ?*const anyopaque;
        extern var jex_fn_meta_len: usize;
    };

    fn metaAt(id: usize) Meta {
        if (comptime @hasDecl(@import("root"), "jex_rt_standalone")) {
            if (id < _jex_sa_meta.jex_fn_meta_len) {
                const ptr: [*]const Meta = @ptrCast(@alignCast(_jex_sa_meta.jex_fn_meta_ptr.?));
                return ptr[id];
            }
            return .{ .name = "", .file = "<native>", .line = 1 };
        }
        if (id < fn_meta.len) {
            return fn_meta[id];
        }
        return .{ .name = "", .file = "<native>", .line = 1 };
    }

    fn resolveAvail(skip_fn_id: ?usize) usize {
        const avail = @min(depth, frames.len);
        const target = skip_fn_id orelse return avail;
        var i = avail;
        while (i > 0) {
            i -= 1;
            if (frames[i] == target) return i;
        }
        return 0;
    }

    fn appendSite(out: *std.ArrayList(u8), m: Meta) void {
        var lbuf: [32]u8 = undefined;
        var cbuf: [32]u8 = undefined;
        const line_s = std.fmt.bufPrint(&lbuf, "{d}", .{m.line}) catch "1";
        const col_n: u32 = if (m.col > 0) m.col else 1;
        const col_s = std.fmt.bufPrint(&cbuf, "{d}", .{col_n}) catch "1";
        if (m.name.len > 0) {
            out.appendSlice(allocator, m.name) catch @panic("out of memory");
            out.appendSlice(allocator, " (") catch @panic("out of memory");
        }
        out.appendSlice(allocator, m.file) catch @panic("out of memory");
        out.append(allocator, ':') catch @panic("out of memory");
        out.appendSlice(allocator, line_s) catch @panic("out of memory");
        out.append(allocator, ':') catch @panic("out of memory");
        out.appendSlice(allocator, col_s) catch @panic("out of memory");
        if (m.name.len > 0) out.append(allocator, ')') catch @panic("out of memory");
    }

    fn formatAt(skip_fn_id: ?usize, err_name: []const u8, err_msg: []const u8) V {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        if (err_name.len > 0) {
            out.appendSlice(allocator, err_name) catch @panic("out of memory");
            if (err_msg.len > 0) {
                out.appendSlice(allocator, ": ") catch @panic("out of memory");
                out.appendSlice(allocator, err_msg) catch @panic("out of memory");
            }
        } else if (err_msg.len > 0) out.appendSlice(allocator, err_msg) catch @panic("out of memory");
        const avail = resolveAvail(skip_fn_id);
        const count = @min(avail, effectiveLimit());
        var i: usize = 0;
        while (i < count) : (i += 1) {
            out.appendSlice(allocator, "\n    at ") catch @panic("out of memory");
            appendSite(&out, metaAt(frames[avail - 1 - i]));
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn format(err_name: []const u8, err_msg: []const u8) V {
        return formatAt(null, err_name, err_msg);
    }

    fn metaOf(recv: V) Meta {
        if (recv.isCol() and recv.asCol().kind == .object) {
            if (recv.asCol().lookup("\x00cs")) |sl| {
                if (sl.isNum()) return metaAt(@intFromFloat(sl.asNum()));
            }
        }
        return .{ .name = "", .file = "<native>", .line = 1 };
    }

    fn formatSite(m: Meta) V {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        appendSite(&out, m);
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn csFn(comptime k: u8) V {
        const S = struct {
            fn run(frame: Frame) V {
                defer Builtins.release(frame.args);
                const m = metaOf(frame.receiver);
                return switch (k) {
                    0 => if (m.name.len > 0) str(m.name) else .nil,
                    1 => if (m.file.len > 0) str(m.file) else .nil,
                    2 => num(@floatFromInt(m.line)),
                    3 => num(@floatFromInt(if (m.col > 0) m.col else 1)),
                    4 => .nil,
                    5 => .undef,
                    6 => boolean(m.name.len == 0),
                    7 => boolean(false),
                    8 => formatSite(m),
                    else => unreachable,
                };
            }
        };
        return V.makeCall(.{ .code = S.run, .arity = 0, .named = 0, .env = null });
    }

    fn makeCallSite(id: usize) V {
        return Collection.make(false, &.{
            str("\x00cs"),                   num(@floatFromInt(id)),
            str("getFunctionName"),          csFn(0),
            str("getFileName"),              csFn(1),
            str("getScriptNameOrSourceURL"), csFn(1),
            str("getLineNumber"),            csFn(2),
            str("getColumnNumber"),          csFn(3),
            str("getTypeName"),              csFn(4),
            str("getMethodName"),            csFn(4),
            str("getEvalOrigin"),            csFn(5),
            str("getThis"),                  csFn(5),
            str("getFunction"),              csFn(5),
            str("isToplevel"),               csFn(6),
            str("isEval"),                   csFn(7),
            str("isNative"),                 csFn(7),
            str("isConstructor"),            csFn(7),
            str("isAsync"),                  csFn(7),
            str("toString"),                 csFn(8),
        });
    }

    fn buildStackValue(err_obj: V, skip_fn_id: ?usize, err_name: []const u8, err_msg: []const u8) V {
        if (prepare_stack_trace.isCall() and !in_prepare_stack_trace) {
            in_prepare_stack_trace = true;
            defer in_prepare_stack_trace = false;
            const avail = resolveAvail(skip_fn_id);
            const count = @min(avail, effectiveLimit());
            var pack: Pack = .{};
            defer pack.free();
            var i: usize = 0;
            while (i < count) : (i += 1) pack.add(makeCallSite(frames[avail - 1 - i]));
            const sites = Collection.make(true, pack.values.items);
            const hook = prepare_stack_trace.read();
            defer hook.drop();
            return hook.asCall().call(&.{ err_obj.read(), sites });
        }
        return formatAt(skip_fn_id, err_name, err_msg);
    }

    fn setOwnField(col: *Collection, key: []const u8, val: V) void {
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (val.storage()) |node| {
                Collection.epoch += 1;
                if (node.reaches(col)) {
                    val.drop();
                    fail("cyclic reference");
                }
            }
        }
        if (col.lookup(key)) |slot| return slot.replace(val);
        col.appendPair(str(key), val);
    }

    fn readErrHeader(col: *Collection) struct { name: []const u8, msg: []const u8 } {
        const n_v = if (col.lookup("name")) |s| s.* else V.undef;
        const m_v = if (col.lookup("message")) |s| s.* else V.undef;
        return .{
            .name = if (n_v.isStr())
                n_v.asStr().bytes
            else
                LangOps.builtinErrorName(col) orelse "Error",
            .msg = if (m_v.isStr()) m_v.asStr().bytes else "",
        };
    }

    fn attach(col: *Collection) void {
        if (col.lookup("stack") != null) return;
        const hdr = readErrHeader(col);
        const stack_v = buildStackValue(V.makeCol(col), null, hdr.name, hdr.msg);
        if (pending != null) return stack_v.drop();
        setOwnField(col, "stack", stack_v);
    }

    fn captureStackTrace(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (!target.isCol() or target.asCol().kind != .object)
            return Flow.throwError("TypeError", "Error.captureStackTrace target must be an object");
        const col = target.asCol();
        if (col.is_frozen) {
            return Flow.throwError("TypeError", "Cannot assign to read only property 'stack'");
        }
        const ctor_v = Builtins.arg(args, 1);
        const skip_id: ?usize = if (ctor_v.isCall() and ctor_v.asCall().named != 0)
            ctor_v.asCall().named
        else
            null;
        const hdr = readErrHeader(col);
        const stack_v = buildStackValue(target, skip_id, hdr.name, hdr.msg);
        if (pending != null) {
            stack_v.drop();
            return .undef;
        }
        setOwnField(col, "stack", stack_v);
        return .undef;
    }

    fn getLimit(args: []const V) V {
        defer Builtins.release(args);
        return num(limit);
    }

    fn setLimit(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        limit = if (v.isNum()) v.asNum() else NumberBuiltin.toNumber(v);
        return num(limit);
    }

    fn getPrepareStackTrace(args: []const V) V {
        defer Builtins.release(args);
        return prepare_stack_trace.read();
    }

    fn setPrepareStackTrace(args: []const V) V {
        defer Builtins.release(args);
        prepare_stack_trace.replace(Builtins.arg(args, 0).read());
        return prepare_stack_trace.read();
    }

    fn metaCol(m: Meta) u32 {
        return if (m.col > 0) m.col else 1;
    }

    fn getCallSites(args: []const V) V {
        defer Builtins.release(args);
        var max_count: usize = 10;
        const a0 = Builtins.arg(args, 0);
        if (a0.isNum() and std.math.isFinite(a0.asNum()) and a0.asNum() >= 0.0) {
            max_count = @intFromFloat(@min(a0.asNum(), 200.0));
        }
        const avail = @min(depth, frames.len);
        const count = @min(avail, max_count);
        var pack: Pack = .{};
        defer pack.free();
        var i: usize = 0;
        while (i < count) : (i += 1) {
            const meta = metaAt(frames[avail - 1 - i]);
            pack.add(Collection.make(false, &.{
                str("functionName"), str(meta.name),
                str("scriptName"),   str(meta.file),
                str("lineNumber"),   num(@floatFromInt(meta.line)),
                str("columnNumber"), num(@floatFromInt(metaCol(meta))),
            }));
        }
        return Collection.make(true, pack.values.items);
    }
};
