const std = @import("std");
fn globalSlot(i: usize) *V {
    if (globals.len == 0) unreachable;
    if (globals[i]) |*value| return value;
    fail("module variable used before initialization");
}
fn dropGlobals() void {
    for (globals) |slot| if (slot) |value| value.drop();
}
const ascii_chars: [128]u8 = blk: {
    var t: [128]u8 = undefined;
    for (&t, 0..) |*b, i| b.* = @intCast(i);
    break :blk t;
};
// Literal and argv bytes outlive all calls. Only concatenation and explicit
// copies own storage. In ARC mode, owner=0 is static/borrowed, odd ptr is an
// inline [usize][bytes] single allocation, and even ptr is an external *usize.
const String = struct {
    bytes: []const u8,
    owner: if (use_arc) usize else bool = if (use_arc) 0 else false,

    fn copy(src: []const u8) V {
        if (src.len == 0) return str("");
        if (src.len == 1 and src[0] < 128) return str(ascii_chars[src[0]..][0..1]);
        if (use_arc) {
            const raw = allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(usize)), @sizeOf(usize) + src.len) catch @panic("out of memory");
            @as(*usize, @ptrCast(raw.ptr)).* = 1;
            const dst = raw[@sizeOf(usize)..];
            @memcpy(dst, src);
            if (report_memory) {
                allocated += 1;
                live_bytes += src.len;
                peak_bytes = @max(peak_bytes, live_bytes);
            }
            return .{ .str = .{ .bytes = dst, .owner = @intFromPtr(raw.ptr) | 1 } };
        }
        return adopt(allocator.dupe(u8, src) catch @panic("out of memory"));
    }
    fn concat(left: []const u8, right: []const u8) V {
        const total = left.len + right.len;
        if (total == 0) return str("");
        if (total == 1) {
            const b = if (left.len == 1) left[0] else right[0];
            if (b < 128) return str(ascii_chars[b..][0..1]);
        }
        if (use_arc) {
            const raw = allocator.alignedAlloc(u8, .fromByteUnits(@alignOf(usize)), @sizeOf(usize) + total) catch @panic("out of memory");
            @as(*usize, @ptrCast(raw.ptr)).* = 1;
            const dst = raw[@sizeOf(usize)..];
            if (left.len > 0) @memcpy(dst[0..left.len], left);
            if (right.len > 0) @memcpy(dst[left.len..], right);
            if (report_memory) {
                allocated += 1;
                live_bytes += total;
                peak_bytes = @max(peak_bytes, live_bytes);
            }
            return .{ .str = .{ .bytes = dst, .owner = @intFromPtr(raw.ptr) | 1 } };
        }
        return adopt(std.mem.concat(allocator, u8, &.{ left, right }) catch @panic("out of memory"));
    }
    fn adopt(bytes: []u8) V {
        if (bytes.len == 0) {
            allocator.free(bytes);
            return str("");
        }
        var s = String{ .bytes = bytes };
        if (use_arc) {
            const count = allocator.create(usize) catch @panic("out of memory");
            count.* = 1;
            s.owner = @intFromPtr(count);
        } else s.owner = true;
        if (report_memory) {
            allocated += 1;
            live_bytes += bytes.len;
            peak_bytes = @max(peak_bytes, live_bytes);
        }
        return .{ .str = s };
    }
    fn dropZero(s: String) void {
        if (report_memory) {
            freed += 1;
            live_bytes -= s.bytes.len;
        }
        if (use_arc) {
            if ((s.owner & 1) != 0) {
                const base: [*]align(@alignOf(usize)) u8 = @ptrFromInt(s.owner & ~@as(usize, 1));
                allocator.free(base[0 .. @sizeOf(usize) + s.bytes.len]);
            } else {
                const count: *usize = @ptrFromInt(s.owner);
                allocator.destroy(count);
                allocator.free(s.bytes);
            }
        } else allocator.free(s.bytes);
    }
};
var allocated: usize = 0;
var freed: usize = 0;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;

// Arguments are transferred into parameter slots. Captures stay borrowed
// until the caller drops the function value, including during recursion.
const Frame = struct {
    receiver: V = .undef,
    args: []const V,
    env: []const V = &.{},
    self_env: ?*Collection = null,
    fn releaseExtra(self: Frame, arity: usize) void {
        if (self.args.len > arity) Builtins.release(self.args[arity..]);
    }
    fn take(self: Frame, cursor: *usize, i: usize) V {
        cursor.* = i + 1;
        return Builtins.arg(self.args, i);
    }
};
const Callable = struct {
    const FnKind = enum(u8) { normal, async_fn, gen_fn, async_gen_fn };
    code: *const fn (Frame) V,
    env: ?*Collection,
    named: u32,
    arity: u16,
    fn_kind: FnKind = .normal,

    fn make(code: *const fn (Frame) V, arity: usize, named: usize, values: []const V) V {
        // Even a capture-free arrow has a new identity on each evaluation.
        const env = if (named == 0) Collection.make(true, values).collection else null;
        return .{ .callable = .{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = @intCast(named), .env = env } };
    }
    fn makeKind(code: *const fn (Frame) V, arity: usize, named: usize, values: []const V, kind: FnKind) V {
        const env = if (named == 0) Collection.make(true, values).collection else null;
        return .{ .callable = .{ .code = code, .arity = @intCast(@min(arity, 65535)), .named = @intCast(named), .env = env, .fn_kind = kind } };
    }
    fn call(self: Callable, args: []const V) V {
        return self.code(.{ .args = args, .env = if (self.env) |e| e.items else &.{}, .self_env = self.env });
    }
    fn callWithReceiver(self: Callable, receiver: V, args: []const V) V {
        return self.code(.{ .receiver = receiver, .args = args, .env = if (self.env) |e| e.items else &.{}, .self_env = self.env });
    }
    fn invoke(value: V, args: []const V) V {
        defer value.drop();
        if (comptime feat.proxy) if (ProxyOps.isProxy(value)) return ProxyOps.trapApply(value, .undef, args);
        if (value != .callable) fail("expected callable value");
        return value.callable.call(args);
    }
    fn callback(self: Callable, borrowed: []const V) V {
        const len = @min(self.arity, borrowed.len);
        if (len <= 16) {
            var args: [16]V = undefined;
            for (borrowed[0..len], 0..) |v, i| args[i] = v.read();
            return self.call(args[0..len]);
        }
        const args = allocator.alloc(V, len) catch @panic("out of memory");
        defer allocator.free(args);
        for (borrowed[0..len], 0..) |v, i| args[i] = v.read();
        return self.call(args);
    }
};

// Each expression yields one owned value. Calls consume their arguments
// and return ownership to the caller. Reading a slot preserves the slot.
const V = union(enum) {
    undef,
    nil,
    num: f64,
    boolean: bool,
    str: String,
    collection: *Collection,
    callable: Callable,

    fn storage(v: V) ?*Collection {
        return switch (v) {
            .collection => v.collection,
            .callable => v.callable.env,
            else => null,
        };
    }

    fn readNoArc(v: V) V {
        if (v == .callable) {
            var c = v.callable;
            if (c.env) |env| c.env = env.read().collection;
            return .{ .callable = c };
        }
        if (v == .collection) return v.collection.read();
        if (v == .str and v.str.owner) return String.concat(v.str.bytes, "");
        return v;
    }
    fn dropNoArc(v: V) void {
        if (v.storage()) |node| return node.dropZero();
        if (v == .str and v.str.owner) String.dropZero(v.str);
    }
    fn read(v: V) V {
        if (use_arc) {
            switch (v) {
                .collection => |c| c.refs += 1,
                .str => |s| if (s.owner != 0) {
                    @as(*usize, @ptrFromInt(s.owner & ~@as(usize, 1))).* += 1;
                },
                .callable => |c| if (c.env) |env| {
                    env.refs += 1;
                },
                else => {},
            }
            return v;
        }
        return @call(.never_inline, readNoArc, .{v});
    }
    fn drop(v: V) void {
        if (use_arc) {
            switch (v) {
                .collection => |c| {
                    c.refs -= 1;
                    if (c.refs == 0) @call(.never_inline, Collection.dropZero, .{c});
                },
                .str => |s| if (s.owner != 0) {
                    const cnt: *usize = @ptrFromInt(s.owner & ~@as(usize, 1));
                    cnt.* -= 1;
                    if (cnt.* == 0) @call(.never_inline, String.dropZero, .{s});
                },
                .callable => |c| if (c.env) |env| {
                    env.refs -= 1;
                    if (env.refs == 0) @call(.never_inline, Collection.dropZero, .{env});
                },
                else => {},
            }
            return;
        }
        @call(.never_inline, dropNoArc, .{v});
    }
    fn stepCell(cell: V, inc: bool, prefix: bool) V {
        defer cell.drop();
        return step(&cell.collection.items[0], inc, prefix);
    }
    fn step(slot: *V, inc: bool, prefix: bool) V {
        if (comptime feat.bigint) if (slot.* == .collection and slot.collection.kind == .bigint) {
            const old = slot.read();
            const next = BigIntBuiltin.stepOne(slot.collection, inc);
            slot.replace(next.read());
            if (prefix) {
                old.drop();
                return next;
            }
            next.drop();
            return old;
        };
        const old = slot.numeric();
        const next = num(if (inc) old + 1 else old - 1);
        slot.replace(next);
        return if (prefix) next else num(old);
    }
    fn replace(slot: *V, next: V) void {
        slot.drop();
        slot.* = next;
    }

    fn truth(v: V) bool {
        defer v.drop();
        return v.truthy();
    }
    fn truthy(v: V) bool {
        return switch (v) {
            .nil, .undef => false,
            .num => |x| x != 0 and !std.math.isNan(x),
            .boolean => |x| x,
            .str => |s| s.bytes.len > 0,
            .collection => |c| if (comptime feat.bigint) (if (c.kind == .bigint) !c.data.bigint.?.isZero() else true) else true,
            .callable => true,
        };
    }
    fn number(v: V) f64 {
        defer v.drop();
        return v.numeric();
    }
    fn numeric(v: V) f64 {
        return switch (v) {
            .num => |x| x,
            .boolean => |b| if (b) 1 else 0,
            .nil => 0,
            .undef => std.math.nan(f64),
            .str => NumberBuiltin.toNumber(v),
            .collection => |c| if (c.kind == .date) c.data.time_ms else NumberBuiltin.objectToNumber(v),
            .callable => fail("function coercion"),
        };
    }
    fn equal(a: V, b: V) bool {
        defer a.drop();
        defer b.drop();
        return same(a, b);
    }
    fn same(a: V, b: V) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .nil, .undef => true,
            .num => |n| n == b.num,
            .boolean => |x| x == b.boolean,
            .str => |s| std.mem.eql(u8, s.bytes, b.str.bytes),
            .collection => |c| blk: {
                if (comptime feat.bigint) if (c.kind == .bigint) break :blk b.collection.kind == .bigint and c.data.bigint.?.eql(b.collection.data.bigint.?);
                if (comptime feat.symbol) if (c.kind == .symbol) break :blk b.collection.kind == .symbol and c.data.symbol.?.id == b.collection.data.symbol.?.id;
                break :blk c.id == b.collection.id;
            },
            .callable => |c| if (c.env) |env| b.callable.env != null and c.code == b.callable.code and env.id == b.callable.env.?.id else c.named == b.callable.named,
        };
    }
    fn sameValueZero(a: V, b: V) bool {
        if (a == .num and b == .num and std.math.isNan(a.num) and std.math.isNan(b.num)) return true;
        return same(a, b);
    }
    fn sameValue(a: V, b: V) bool {
        if (a == .num and b == .num) {
            if (std.math.isNan(a.num) and std.math.isNan(b.num)) return true;
            if (a.num == 0 and b.num == 0) return std.math.signbit(a.num) == std.math.signbit(b.num);
            return a.num == b.num;
        }
        return same(a, b);
    }
    fn text(v: V, buf: *[64]u8) []const u8 {
        return switch (v) {
            .undef => "undefined",
            .nil => "null",
            .boolean => |b| if (b) "true" else "false",
            .str => |s| s.bytes,
            .collection => "[object Object]",
            .callable => "function () { [native code] }",
            .num => |n| blk: {
                if (std.math.isNan(n)) return "NaN";
                if (std.math.isInf(n)) return if (n < 0) "-Infinity" else "Infinity";
                if (n == 0) return if (std.math.signbit(n)) "-0" else "0";
                if (@abs(n) >= 1e21 or @abs(n) < 1e-6) {
                    const s = std.fmt.bufPrint(buf, "{e}", .{n}) catch unreachable;
                    const i = std.mem.indexOfScalar(u8, s, 'e') orelse return s;
                    if (s[i + 1] == '-' or s[i + 1] == '+') return s;
                    std.mem.copyBackwards(u8, buf[i + 2 .. s.len + 1], s[i + 1 ..]);
                    buf[i + 1] = '+';
                    break :blk buf[0 .. s.len + 1];
                }
                break :blk std.fmt.bufPrint(buf, "{d}", .{n}) catch unreachable;
            },
        };
    }
};

// Explicit throws cross native call boundaries here. All other completions
// belong to the current function. A finalizer temporarily owns both states.
var pending: ?V = null;
const Flow = struct {
    kind: enum { normal, returned, stop, next } = .normal,
    label: usize = 0,
    value: V = .undef,
    saved: ?V = null,
    fn abrupt(self: *const Flow) bool {
        return pending != null or self.kind != .normal;
    }
    fn pause(self: *Flow) Flow {
        var prior = self.*;
        prior.saved = pending;
        pending = null;
        self.* = .{};
        return prior;
    }
    fn restore(self: *Flow, prior: Flow) void {
        if (self.abrupt()) {
            prior.value.drop();
            if (prior.saved) |v| v.drop();
        } else {
            self.* = prior;
            pending = prior.saved;
            self.saved = null;
        }
    }
    fn caught() V {
        const value = pending.?;
        pending = null;
        return value;
    }
    fn checked(value: V) ?V {
        if (pending == null) return value;
        value.drop();
        return null;
    }
    fn ignore(value: V) V {
        value.drop();
        return .undef;
    }
    fn typeNameBorrowed(value: V) V {
        return str(switch (value) {
            .nil => "object",
            .undef => "undefined",
            .str => "string",
            .boolean => "boolean",
            .num => "number",
            .collection => |obj| blk: {
                if (comptime feat.bigint) if (obj.kind == .bigint) break :blk "bigint";
                if (comptime feat.symbol) if (obj.kind == .symbol) break :blk "symbol";
                if (comptime feat.proxy) if (obj.kind == .proxy) break :blk if (obj.data.proxy.?.is_callable) "function" else "object";
                break :blk if (obj.is_class) "function" else "object";
            },
            .callable => "function",
        });
    }
    fn typeName(value: V) V {
        defer value.drop();
        return typeNameBorrowed(value);
    }
    fn isError(value: V) V {
        defer value.drop();
        return boolean(value == .collection and value.collection.is_error);
    }
    fn isDomException(value: V) V {
        defer value.drop();
        return boolean(value == .collection and value.collection.is_dom_exception);
    }
    fn isEventTarget(value: V) V {
        defer value.drop();
        return boolean(value == .collection and (value.collection.kind == .event_target or value.collection.kind == .message_port or value.collection.kind == .broadcast_channel or value.collection.kind == .abort_signal or value.collection.kind == .web_socket));
    }
    fn isKind(comptime kind: Collection.Kind, value: V) V {
        defer value.drop();
        if (value != .collection) return boolean(false);
        if (value.collection.kind == kind) return boolean(true);
        if (comptime kind == .event_emitter and feat.events) {
            if (value.collection.kind == .object and value.collection.lookup("\x00ee") != null) return boolean(true);
        }
        return boolean(false);
    }
    fn isEvent(comptime custom_only: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.events) return boolean(false);
        if (value == .collection and value.collection.kind == .web_event)
            return boolean(!custom_only or value.collection.data.web_event.?.is_custom);
        if (!custom_only and value == .collection and value.collection.kind == .object) {
            if (value.collection.lookup("\x00tag")) |t| if (t.* == .str and (std.mem.eql(u8, t.str.bytes, "MessageEvent") or std.mem.eql(u8, t.str.bytes, "CloseEvent"))) return boolean(true);
        }
        return boolean(false);
    }
    fn isTagged(comptime tag_name: []const u8, value: V) V {
        defer value.drop();
        if (comptime feat.http_node) if (NodeHttpAgent.isHttpClassInstance(tag_name, value)) return boolean(true);
        if (value == .collection) {
            const p = if (value.collection.kind == .object) value.collection else value.collection.props;
            if (p) |props| if (props.lookup("\x00tag")) |t| if (t.* == .str and std.mem.eql(u8, t.str.bytes, tag_name)) return boolean(true);
        }
        return boolean(false);
    }
    fn isBufferInstance(value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .bytes and value.collection.data.bytes.?.is_buffer);
    }
    fn isTextCodec(comptime is_encoder: bool, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .text_codec and value.collection.data.text_codec.?.mode == (if (is_encoder) TextCodec.Mode.encoder else TextCodec.Mode.decoder));
    }
    fn isBlob(comptime file_only: bool, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .blob and (!file_only or value.collection.data.blob.?.is_file));
    }
    fn isTypedArray(comptime kind: TypedArrayObj.ElemKind, value: V) V {
        defer value.drop();
        return boolean((comptime feat.binary) and value == .collection and value.collection.kind == .typed_array and value.collection.data.typed_array.?.elem_kind == kind);
    }
    fn isStream(comptime role: NodeStreamObj.Role, value: V) V {
        defer value.drop();
        return boolean((comptime feat.streams) and value == .collection and value.collection.kind == .node_stream and value.collection.data.node_stream.?.matchesRole(role));
    }
    fn isWebStream(comptime kind: WebStreamObj.Kind, value: V) V {
        defer value.drop();
        return boolean((comptime feat.streams) and value == .collection and value.collection.kind == .web_stream and value.collection.data.web_stream.?.kind == kind);
    }
    fn isCryptoKey(value: V) V {
        defer value.drop();
        return boolean((comptime feat.crypto_asym) and value == .collection and value.collection.kind == .crypto_key and value.collection.data.crypto_key.?.is_web_key);
    }
    fn isObjectInstance(value: V) V {
        defer value.drop();
        if (value == .callable) return boolean(true);
        if (value != .collection) return boolean(false);
        const k = value.collection.kind;
        return boolean(k != .bigint and k != .symbol);
    }
    fn makeNamedError(name: []const u8, message: V) V {
        const text = if (message == .undef) str("") else if (message == .str) message else plus(str(""), message);
        const value = Collection.make(false, &.{ str("name"), str(name), str("message"), text });
        value.collection.is_error = true;
        CallStack.attach(value.collection);
        return value;
    }
    fn makeError(message: V) V {
        return makeNamedError("Error", message);
    }
    fn throwError(name: []const u8, msg: []const u8) V {
        const e = makeNamedError(name, str(msg));
        if (pending == null) pending = e else e.drop();
        return .undef;
    }
    fn report(value: V) void {
        defer value.drop();
        var buf: [64]u8 = undefined;
        if (value == .collection and value.collection.is_error) {
            const name_s: ?[]const u8 = if (value.collection.lookup("name")) |sl|
                (if (sl.* == .str) sl.str.bytes else null)
            else
                LangOps.builtinErrorName(value.collection);
            const message = if (value.collection.lookup("message")) |sl| sl.* else V.undef;
            if (name_s != null and message == .str)
                return std.debug.print("Uncaught {s}: {s}\n", .{ name_s.?, message.str.bytes });
        }
        const text = switch (value) {
            .collection => "[object]",
            .callable => "[function]",
            else => value.text(&buf),
        };
        std.debug.print("Uncaught {s}\n", .{text});
    }
};
fn fail(msg: []const u8) noreturn {
    std.debug.print("Jex 0.1 unsupported: {s}\n", .{msg});
    std.process.exit(2);
}
fn num(n: f64) V {
    return .{ .num = n };
}
fn boolean(b: bool) V {
    return .{ .boolean = b };
}
fn str(s: []const u8) V {
    return .{ .str = .{ .bytes = s } };
}
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var output: *std.Io.Writer = undefined;
comptime {
    if (@sizeOf(Callable) != 24) @compileError("Callable must stay compact (24 bytes)");
    if (@sizeOf(V) != 32) @compileError("V must stay compact (32 bytes)");
}
var argv: []const [:0]const u8 = &.{};
fn argument(i: usize) V {
    return if (i < argv.len) str(argv[i]) else .undef;
}
pub fn main(init: std.process.Init) !void {
    allocator = init.gpa;
    global_io = init.io;
    ProcessBuiltin.init(init.environ_map);
    if (comptime feat.mc) WorkerBuiltin.initWorkerSide();
    if (comptime feat.async_rt) {
        EventLoop.initClock();
        PerfHooks.init();
    }
    argv = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [4096]u8 = undefined;
    var file = std.Io.File.Writer.init(.stdout(), init.io, &buf);
    output = &file.interface;
    {
        defer dropGlobals();
        entry().drop();
        if (comptime feat.async_rt) {
            if (pending == null) EventLoop.run() else {
                EventLoop.cleanup();
                Microtasks.cleanup();
            }
        }
        if (comptime feat.proc_more) if (pending != null) {
            const err = Flow.caught();
            if (ProcessExtra39.tryHandleUncaught(err)) {
                err.drop();
                if (comptime feat.async_rt) if (pending == null) EventLoop.run();
            } else if (pending == null) pending = err else err.drop();
        };
        if (comptime feat.events) if (pending == null) ProcessEvents.emitExit(ProcessExtra.exit_code orelse 0);
    }
    inline for (.{
        .{ feat.proc_more, ProcessExtra39 }, .{ feat.process_binding, NodeProcessBinding }, .{ feat.napi, NodeNapi },               .{ feat.async_rt, PerfHist },
        .{ feat.http_node, NodeHttpAgent },  .{ feat.net or feat.mc, NodeNetWt39 },         .{ feat.sqlite, NodeSqlite },           .{ feat.brotli, NodeZlibBrotli },
        .{ feat.events, ProcessEvents },     .{ feat.binary, ObjectUrlRegistry },           .{ feat.fs_os, NodeFs37 },              .{ feat.fs_os, FsFdTable },
        .{ feat.proxy, ProxyOps },           .{ feat.weak, WeakRuntime },                   .{ feat.symbol, SymbolRuntime },        .{ feat.util_web, ConsoleExtra },
        .{ feat.util_web, NodeTtyStreams },  .{ feat.als_diag, AsyncHooksRuntime },         .{ feat.mod_builtin, NodeModuleHooks }, .{ true, CallStack },
        .{ true, Objects },                  .{ true, CallableProps },
    }) |entry_c| if (comptime entry_c[0]) entry_c[1].cleanup();
    const failed = pending != null;
    if (failed) if (comptime feat.mc) (if (WorkerBuiltin.isMainThread()) Flow.report(Flow.caught()) else Flow.caught().drop()) else Flow.report(Flow.caught());
    const exit_fail = failed or (if (comptime feat.test_rt) TestRuntime.hasFailure() else false);
    if (report_memory) {
        std.debug.print("JEX_MEMORY mode={s} allocated={d} freed={d} live_bytes={d} peak_bytes={d}\n", .{ if (use_arc) "arc" else "no-arc", allocated, freed, live_bytes, peak_bytes });
        if (Collection.created > 0) std.debug.print("JEX_COLLECTIONS created={d} destroyed={d} peak_live={d}\n", .{ Collection.created, Collection.destroyed, Collection.peak });
        if (allocated != freed or live_bytes != 0 or Collection.created != Collection.destroyed) std.process.exit(3);
    }
    if (exit_fail) std.process.exit(1);
    if (ProcessExtra.exit_code) |code| if (code != 0) std.process.exit(code);
}
