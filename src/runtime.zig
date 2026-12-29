const std = @import("std");
fn globalSlot(i: usize) *V {
    if (globals.len == 0) unreachable;
    if (globals[i]) |*value| return value;
    fail("module variable used before initialization");
}
fn dropGlobals() void {
    for (globals) |slot| if (slot) |value| value.drop();
}
// Literal and argv bytes outlive all calls. Only concatenation and explicit
// copies own storage. In no-ARC builds no counter is allocated or updated.
const String = struct {
    bytes: []const u8,
    owner: if (use_arc) ?*usize else bool = if (use_arc) null else false,

    fn concat(left: []const u8, right: []const u8) V {
        const bytes = std.mem.concat(allocator, u8, &.{ left, right }) catch @panic("out of memory");
        return adopt(bytes);
    }
    fn adopt(bytes: []u8) V {
        var s = String{ .bytes = bytes };
        if (use_arc) {
            const count = allocator.create(usize) catch @panic("out of memory");
            count.* = 1;
            s.owner = count;
        } else s.owner = true;
        if (report_memory) {
            allocated += 1;
            live_bytes += bytes.len;
            peak_bytes = @max(peak_bytes, live_bytes);
        }
        return .{ .str = s };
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
    arity: usize,
    named: usize,
    env: ?*Collection,
    fn_kind: FnKind = .normal,

    fn make(code: *const fn (Frame) V, arity: usize, named: usize, values: []const V) V {
        // Even a capture-free arrow has a new identity on each evaluation.
        const env = if (named == 0) Collection.make(true, values).collection else null;
        return .{ .callable = .{ .code = code, .arity = arity, .named = named, .env = env } };
    }
    fn makeKind(code: *const fn (Frame) V, arity: usize, named: usize, values: []const V, kind: FnKind) V {
        const env = if (named == 0) Collection.make(true, values).collection else null;
        return .{ .callable = .{ .code = code, .arity = arity, .named = named, .env = env, .fn_kind = kind } };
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

    fn read(v: V) V {
        if (v == .callable) {
            var c = v.callable;
            if (c.env) |env| c.env = env.read().collection;
            return .{ .callable = c };
        }
        if (v == .collection) return v.collection.read();
        if (v != .str) return v;
        if (use_arc) {
            if (v.str.owner) |count| count.* += 1;
        } else if (v.str.owner) return String.concat(v.str.bytes, "");
        return v;
    }
    fn drop(v: V) void {
        if (v.storage()) |node| return node.drop();
        if (v != .str) return;
        if (use_arc) {
            const count = v.str.owner orelse return;
            count.* -= 1;
            if (count.* != 0) return;
            allocator.destroy(count);
        } else if (!v.str.owner) return;
        if (report_memory) {
            freed += 1;
            live_bytes -= v.str.bytes.len;
        }
        allocator.free(v.str.bytes);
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
            .collection => |c| if (comptime feat.bigint) (if (c.kind == .bigint) !c.bigint.?.isZero() else true) else true,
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
            .collection => |c| if (c.kind == .date) c.time_ms else NumberBuiltin.objectToNumber(v),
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
                if (comptime feat.bigint) if (c.kind == .bigint) break :blk b.collection.kind == .bigint and c.bigint.?.eql(b.collection.bigint.?);
                if (comptime feat.symbol) if (c.kind == .symbol) break :blk b.collection.kind == .symbol and c.symbol.?.id == b.collection.symbol.?.id;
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
    fn typeName(value: V) V {
        defer value.drop();
        return str(switch (value) {
            .nil => "object",
            .undef => "undefined",
            .str => "string",
            .boolean => "boolean",
            .num => "number",
            .collection => |obj| blk: {
                if (comptime feat.bigint) if (obj.kind == .bigint) break :blk "bigint";
                if (comptime feat.symbol) if (obj.kind == .symbol) break :blk "symbol";
                if (comptime feat.proxy) if (obj.kind == .proxy) break :blk if (obj.proxy.?.is_callable) "function" else "object";
                break :blk if (obj.is_class) "function" else "object";
            },
            .callable => "function",
        });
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
    fn isBufferInstance(value: V) V {
        defer value.drop();
        if (comptime !feat.binary) return boolean(false);
        return boolean(value == .collection and value.collection.kind == .bytes and value.collection.bytes.?.is_buffer);
    }
    fn isTextCodec(comptime is_encoder: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.binary) return boolean(false);
        return boolean(value == .collection and value.collection.kind == .text_codec and value.collection.text_codec.?.mode == (if (is_encoder) TextCodec.Mode.encoder else TextCodec.Mode.decoder));
    }
    fn isEvent(comptime custom_only: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.events) return boolean(false);
        if (value == .collection and value.collection.kind == .web_event)
            return boolean(!custom_only or value.collection.web_event.?.is_custom);
        if (!custom_only and value == .collection and value.collection.kind == .object) {
            if (value.collection.lookup("\x00tag")) |t| {
                if (t.* == .str and (std.mem.eql(u8, t.str.bytes, "MessageEvent") or std.mem.eql(u8, t.str.bytes, "CloseEvent")))
                    return boolean(true);
            }
        }
        return boolean(false);
    }
    fn isTagged(comptime tag_name: []const u8, value: V) V {
        defer value.drop();
        if (comptime feat.http_node) if (NodeHttpAgent.isHttpClassInstance(tag_name, value)) return boolean(true);
        if (value == .collection and value.collection.kind == .object) {
            if (value.collection.lookup("\x00tag")) |t| {
                if (t.* == .str and std.mem.eql(u8, t.str.bytes, tag_name)) return boolean(true);
            }
        }
        return boolean(false);
    }
    fn isBlob(comptime file_only: bool, value: V) V {
        defer value.drop();
        if (comptime !feat.binary) return boolean(false);
        return boolean(value == .collection and value.collection.kind == .blob and (!file_only or value.collection.blob.?.is_file));
    }
    fn isTypedArray(comptime kind: TypedArrayObj.ElemKind, value: V) V {
        defer value.drop();
        if (comptime !feat.binary) return boolean(false);
        return boolean(value == .collection and value.collection.kind == .typed_array and value.collection.typed_array.?.elem_kind == kind);
    }
    fn isStream(comptime role: NodeStreamObj.Role, value: V) V {
        defer value.drop();
        if (comptime !feat.streams) return boolean(false);
        return boolean(value == .collection and value.collection.kind == .node_stream and value.collection.node_stream.?.matchesRole(role));
    }
    fn isWebStream(comptime kind: WebStreamObj.Kind, value: V) V {
        defer value.drop();
        if (comptime !feat.streams) return boolean(false);
        return boolean(value == .collection and value.collection.kind == .web_stream and value.collection.web_stream.?.kind == kind);
    }
    fn isCryptoKey(value: V) V {
        defer value.drop();
        if (comptime !feat.crypto_asym) return boolean(false);
        return boolean(value == .collection and value.collection.kind == .crypto_key and value.collection.crypto_key.?.is_web_key);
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
fn toInt32(x: f64) i32 {
    return @bitCast(NumberBuiltin.toUint32(x));
}
fn bitNot(x: f64) V {
    return num(@floatFromInt(~toInt32(x)));
}
fn bitAnd(a: f64, b: f64) V {
    return num(@floatFromInt(toInt32(a) & toInt32(b)));
}
fn bitOr(a: f64, b: f64) V {
    return num(@floatFromInt(toInt32(a) | toInt32(b)));
}
fn bitXor(a: f64, b: f64) V {
    return num(@floatFromInt(toInt32(a) ^ toInt32(b)));
}
fn bitShl(a: f64, b: f64) V {
    const shift: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(toInt32(a) << shift));
}
fn bitShr(a: f64, b: f64) V {
    const shift: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(toInt32(a) >> shift));
}
fn bitUshr(a: f64, b: f64) V {
    const shift: u5 = @truncate(NumberBuiltin.toUint32(b));
    return num(@floatFromInt(NumberBuiltin.toUint32(a) >> shift));
}
fn powOp(x: f64, y: f64) V {
    if (std.math.isNan(y) or (@abs(x) == 1 and std.math.isInf(y))) return num(std.math.nan(f64));
    return num(std.math.pow(f64, x, y));
}
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var output: *std.Io.Writer = undefined;
fn plus(a: V, b: V) V {
    if (a != .str and b != .str) {
        if (comptime feat.bigint) {
            if ((a == .collection and a.collection.kind == .bigint) or (b == .collection and b.collection.kind == .bigint))
                return BigIntBuiltin.add(a, b);
        }
        return num(a.number() + b.number());
    }
    defer a.drop();
    defer b.drop();
    if (comptime feat.symbol) {
        if ((a == .collection and a.collection.kind == .symbol) or (b == .collection and b.collection.kind == .symbol))
            return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
    }
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    var owned_a: ?[]u8 = null;
    var owned_b: ?[]u8 = null;
    defer if (owned_a) |oa| allocator.free(oa);
    defer if (owned_b) |ob| allocator.free(ob);
    const sa: []const u8 = if (comptime feat.bigint) (if (a == .collection and a.collection.kind == .bigint) blk: {
        owned_a = a.collection.bigint.?.toDecimalAlloc();
        break :blk owned_a.?;
    } else if (a == .num and a.num == 0) "0" else a.text(&x)) else (if (a == .num and a.num == 0) "0" else a.text(&x));
    const sb: []const u8 = if (comptime feat.bigint) (if (b == .collection and b.collection.kind == .bigint) blk: {
        owned_b = b.collection.bigint.?.toDecimalAlloc();
        break :blk owned_b.?;
    } else if (b == .num and b.num == 0) "0" else b.text(&y)) else (if (b == .num and b.num == 0) "0" else b.text(&y));
    return String.concat(sa, sb);
}
fn log(values: []const V) V {
    var buf: [64]u8 = undefined;
    if (comptime feat.util_web) {
        var d: usize = 0;
        while (d < ConsoleExtra.group_depth) : (d += 1) output.writeAll("  ") catch @panic("stdout");
    }
    for (values, 0..) |v, i| {
        defer v.drop();
        if (i > 0) output.writeByte(' ') catch @panic("stdout");
        if (comptime feat.bigint) if (v == .collection and v.collection.kind == .bigint) {
            const s = v.collection.bigint.?.toDecimalAlloc();
            defer allocator.free(s);
            output.writeAll(s) catch @panic("stdout");
            output.writeByte('n') catch @panic("stdout");
            continue;
        };
        if (comptime feat.symbol) if (v == .collection and v.collection.kind == .symbol) {
            const s = v.collection.symbol.?.toStringAlloc();
            defer allocator.free(s);
            output.writeAll(s) catch @panic("stdout");
            continue;
        };
        output.writeAll(v.text(&buf)) catch @panic("stdout");
    }
    output.writeByte('\n') catch @panic("stdout");
    output.flush() catch @panic("stdout");
    return .undef;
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
