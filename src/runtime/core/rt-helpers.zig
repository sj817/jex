// Shared lightweight runtime utilities and NetEventList (zero heavy stdlib dependencies).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const RtHelpers = struct {
    const eq = std.mem.eql;
    const PendingCall = struct { cb: V, arg: ?V = null };

    var pending_callbacks: std.ArrayList(PendingCall) = .empty;

    fn scheduleCallback(cb: V, arg_v: ?V) void {
        const arg_copy = if (arg_v) |a| a.read() else null;
        pending_callbacks.append(
            allocator,
            .{ .cb = cb.read(), .arg = arg_copy },
        ) catch @panic("out of memory");
    }

    fn hasPendingCalls() bool {
        return pending_callbacks.items.len > 0;
    }

    fn drainPendingCalls() bool {
        const count = pending_callbacks.items.len;
        for (0..count) |_| {
            if (pending_callbacks.items.len == 0 or pending != null) break;
            const item = pending_callbacks.orderedRemove(0);
            defer item.cb.drop();
            if (item.arg) |a| {
                item.cb.asCall().call(&.{a}).drop();
            } else {
                item.cb.asCall().call(&.{}).drop();
            }
            if (comptime feat.async_rt) {
                if (pending == null) Microtasks.drainTick();
            }
        }
        return count > 0;
    }

    fn cleanupPendingCalls() void {
        var list = pending_callbacks;
        pending_callbacks = .empty;
        for (list.items) |item| {
            item.cb.drop();
            if (item.arg) |a| a.drop();
        }
        list.deinit(allocator);
    }

    fn dupeBytes(alloc: std.mem.Allocator, s: []const u8) []u8 {
        if (s.len == 0) {
            return &.{};
        }
        return alloc.dupe(u8, s) catch @panic("out of memory");
    }

    fn freeBytes(alloc: std.mem.Allocator, s: []u8) void {
        if (s.len > 0) alloc.free(s);
    }

    fn freeConstBytes(alloc: std.mem.Allocator, s: []const u8) void {
        if (s.len > 0) alloc.free(s);
    }

    fn makeStr(s: []const u8) V {
        return String.copy(s);
    }

    fn adoptStr(slot: *[]u8, owned: []u8) void {
        freeBytes(allocator, slot.*);
        slot.* = owned;
    }

    fn replaceStr(slot: *[]u8, next: []const u8) void {
        adoptStr(slot, dupeBytes(allocator, next));
    }

    fn dropList(list: *std.ArrayList(V)) void {
        for (list.items) |v| v.drop();
        list.deinit(allocator);
        list.* = .empty;
    }

    fn clearVLists(lists: anytype) void {
        var saved: [lists.len]std.ArrayList(V) = undefined;
        inline for (lists, 0..) |ptr, i| {
            saved[i] = ptr.*;
            ptr.* = .empty;
        }
        for (&saved) |*l| dropList(l);
    }

    fn reachesLists(lists: anytype, target: *Collection) bool {
        inline for (lists) |items| {
            for (items) |v| {
                if (v.storage()) |n| {
                    if (n.reaches(target)) return true;
                }
            }
        }
        return false;
    }

    fn callListeners(cbs: []const V, borrowed: []const V) void {
        for (cbs) |cb| {
            if (pending != null) return;
            var owned: [2]V = undefined;
            for (borrowed, 0..) |v, i| owned[i] = v.read();
            cb.asCall().call(owned[0..borrowed.len]).drop();
            if (comptime feat.async_rt) {
                if (pending == null) Microtasks.drainTick();
            }
        }
    }

    fn callVList(list: []const V, borrowed: []const V) void {
        const n = list.len;
        if (n == 0) return;
        if (n <= 4) {
            var stack_snap: [4]V = undefined;
            for (list, 0..) |cb, i| stack_snap[i] = cb.read();
            defer for (stack_snap[0..n]) |cb| cb.drop();
            callListeners(stack_snap[0..n], borrowed);
            return;
        }
        var snap: std.ArrayList(V) = .empty;
        defer dropList(&snap);
        snap.ensureTotalCapacity(allocator, n) catch @panic("out of memory");
        for (list) |cb| snap.appendAssumeCapacity(cb.read());
        callListeners(snap.items, borrowed);
    }

    fn cloneClosure(code: *const fn (Frame) V, arity: usize, env_slice: []const V, kind: Callable.FnKind) V {
        if (env_slice.len == 0) return Callable.makeKind(code, arity, 0, &.{}, kind);
        if (env_slice.len <= 16) {
            var buf: [16]V = undefined;
            for (env_slice, 0..) |v, i| buf[i] = v.read();
            return Callable.makeKind(code, arity, 0, buf[0..env_slice.len], kind);
        }
        const vals = allocator.alloc(V, env_slice.len) catch @panic("out of memory");
        defer allocator.free(vals);
        for (env_slice, 0..) |v, i| vals[i] = v.read();
        return Callable.makeKind(code, arity, 0, vals, kind);
    }

    fn selfClosure(
        code: *const fn (Frame) V,
        arity: usize,
        self_env: ?*Collection,
        env_slice: []const V,
        kind: Callable.FnKind,
    ) V {
        if (self_env) |e| {
            return V.makeCall(.{
                .code = code,
                .arity = @intCast(@min(arity, 65535)),
                .named = 0,
                .env = e.read().asCol(),
                .fn_kind = kind,
            });
        }
        return cloneClosure(code, arity, env_slice, kind);
    }

    fn bindClosure(code: *const fn (Frame) V, arity: usize, env_v: V, kind: Callable.FnKind) V {
        return V.makeCall(.{
            .code = code,
            .arity = @intCast(@min(arity, 65535)),
            .named = 0,
            .env = env_v.asCol(),
            .fn_kind = kind,
        });
    }

    fn throwCodeError(name: []const u8, code: []const u8, msg: []const u8) V {
        const value = Collection.make(false, &.{
            str("name"),    str(name),
            str("message"), str(msg),
            str("code"),    str(code),
        });
        value.asCol().is_error = true;
        pending = value;
        return .undef;
    }

    fn makeDomError(name: []const u8, msg: []const u8, code: f64) V {
        const value = Collection.make(false, &.{
            str("name"),    str(name),
            str("message"), str(msg),
            str("code"),    num(code),
        });
        value.asCol().is_error = true;
        value.asCol().is_dom_exception = true;
        return value;
    }

    fn toWebStringAlloc(alloc: std.mem.Allocator, v: V) []u8 {
        if (v.isStr()) return dupeBytes(alloc, v.asStr().bytes);
        if (v.isCol()) {
            if (comptime feat.url) {
                if (v.asCol().kind == .url) {
                    const s = v.asCol().data.url.?.formatHref();
                    defer allocator.free(s);
                    return dupeBytes(alloc, s);
                }
                if (v.asCol().kind == .search_params) {
                    const s = v.asCol().data.search_params.?.serialize();
                    defer allocator.free(s);
                    return dupeBytes(alloc, s);
                }
            }
            fail("expected string-convertible value");
        }
        var buf: [64]u8 = undefined;
        return dupeBytes(alloc, Builtins.asText(v, &buf));
    }

    fn toWebString(v: V) []u8 {
        if (v.isStr()) return dupeBytes(allocator, v.asStr().bytes);
        if (v.isCol()) {
            if (comptime feat.url) {
                if (v.asCol().kind == .url) return v.asCol().data.url.?.formatHref();
                if (v.asCol().kind == .search_params) {
                    return v.asCol().data.search_params.?.serialize();
                }
            }
            fail("expected string-convertible value");
        }
        var buf: [64]u8 = undefined;
        return dupeBytes(allocator, Builtins.asText(v, &buf));
    }

    fn parsePortOrThrow(v: V) ?u16 {
        if (v.isUndef() or v.isNil()) return 0;
        const n = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(n) or n < 0 or n > 65535) {
            _ = throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Invalid port");
            return null;
        }
        return @intFromFloat(@trunc(n));
    }

    const ListenArgs = struct { port: u16, host: []const u8, reuse_port: bool = false, cb: ?V };
    fn parseListenArgs(args: []const V) ?ListenArgs {
        var port: u16 = 0;
        var host: []const u8 = "127.0.0.1";
        var reuse_port = false;
        var cb: ?V = null;
        const a0 = Builtins.arg(args, 0);
        if (a0.isCall()) {
            cb = a0;
        } else if (a0.isCol() and a0.asCol().kind == .object) {
            if (a0.asCol().lookup("port")) |ps| {
                port = parsePortOrThrow(ps.*) orelse return null;
            }
            if (a0.asCol().lookup("host")) |hs| {
                if (hs.isStr() and hs.asStr().bytes.len > 0) {
                    host = hs.asStr().bytes;
                }
            }
            if (a0.asCol().lookup("reusePort")) |rp| reuse_port = rp.isBool() and rp.asBool();
            if (Builtins.arg(args, 1).isCall()) cb = args[1];
        } else if (args.len > 0) {
            port = parsePortOrThrow(a0) orelse return null;
            for (args[1..]) |av| if (av.isCall() and cb == null) {
                cb = av;
            } else if (av.isStr() and av.asStr().bytes.len > 0 and eq(u8, host, "127.0.0.1")) {
                host = av.asStr().bytes;
            };
        }
        return .{ .port = port, .host = host, .reuse_port = reuse_port, .cb = cb };
    }

    fn parseWriteArgs(args: []const V, is_end: bool) struct { chunk: V, enc: V, cb: ?V } {
        const a0 = Builtins.arg(args, 0);
        if (is_end and a0.isCall()) return .{ .chunk = .undef, .enc = .undef, .cb = a0 };
        const a1 = Builtins.arg(args, 1);
        if (a1.isCall()) return .{ .chunk = a0, .enc = .undef, .cb = a1 };
        const a2 = Builtins.arg(args, 2);
        return .{ .chunk = a0, .enc = a1, .cb = if (a2.isCall()) a2 else null };
    }

    fn appendChunkAlloc(alloc: std.mem.Allocator, body: *std.ArrayList(u8), chunk: V, enc_arg: V) bool {
        if (chunk.isUndef() or chunk.isNil()) return true;
        if (comptime feat.binary) {
            if (chunk.isCol() and chunk.asCol().kind == .bytes) {
                body.appendSlice(alloc, chunk.asCol().data.bytes.?.slice()) catch @panic("out of memory");
                return true;
            }
            if (chunk.isStr()) {
                if (enc_arg.isUndef()) {
                    body.appendSlice(alloc, chunk.asStr().bytes) catch @panic("out of memory");
                    return true;
                }
                const enc = BufferBuiltin.parseEncoding(enc_arg) orelse {
                    _ = Flow.throwError("TypeError", "Unknown encoding");
                    return false;
                };
                if (enc == .utf8) {
                    body.appendSlice(alloc, chunk.asStr().bytes) catch @panic("out of memory");
                    return true;
                }
                const bytes = BufferBuiltin.encodeString(chunk.asStr().bytes, enc);
                defer allocator.free(bytes);
                body.appendSlice(alloc, bytes) catch @panic("out of memory");
                return true;
            }
        }
        _ = Flow.throwError(
            "TypeError",
            "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array",
        );
        return false;
    }

    fn appendChunk(body: *std.ArrayList(u8), chunk: V, enc_arg: V) bool {
        return appendChunkAlloc(allocator, body, chunk, enc_arg);
    }
};

pub const NetEventList = struct {
    const Item = struct { cb: V, once: bool };
    items: std.ArrayList(Item) = .empty,

    fn add(self: *NetEventList, cb: V, once_flag: bool) void {
        self.items.append(allocator, .{ .cb = cb.read(), .once = once_flag }) catch @panic("out of memory");
    }

    fn remove(self: *NetEventList, cb: V) void {
        var i = self.items.items.len;
        while (i > 0) {
            i -= 1;
            if (V.same(self.items.items[i].cb, cb)) {
                self.items.orderedRemove(i).cb.drop();
                return;
            }
        }
    }

    fn clear(self: *NetEventList) void {
        var saved = self.items;
        self.items = .empty;
        for (saved.items) |it| it.cb.drop();
        saved.deinit(allocator);
    }

    fn reaches(self: *const NetEventList, target: *Collection) bool {
        for (self.items.items) |it| {
            if (it.cb.storage()) |n| {
                if (n.reaches(target)) return true;
            }
        }
        return false;
    }

    fn emit(self: *NetEventList, borrowed: []const V) void {
        const len = self.items.items.len;
        if (len == 0) return;
        if (len == 1) {
            const it = self.items.items[0];
            const cb = if (it.once) self.items.orderedRemove(0).cb else it.cb.read();
            defer cb.drop();
            RtHelpers.callListeners(&.{cb}, borrowed);
            return;
        }
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        snap.ensureTotalCapacity(allocator, len) catch @panic("out of memory");
        var i: usize = 0;
        while (i < self.items.items.len) {
            const it = self.items.items[i];
            snap.appendAssumeCapacity(it.cb.read());
            if (it.once) self.items.orderedRemove(i).cb.drop() else {
                i += 1;
            }
        }
        RtHelpers.callListeners(snap.items, borrowed);
    }

    fn invokeWithReceiver(cb: V, receiver: V, borrowed: []const V) void {
        if (borrowed.len <= 8) {
            var owned: [8]V = undefined;
            for (borrowed, 0..) |v, j| owned[j] = v.read();
            cb.asCall().callWithReceiver(receiver, owned[0..borrowed.len]).drop();
        } else {
            const owned = allocator.alloc(V, borrowed.len) catch @panic("out of memory");
            defer allocator.free(owned);
            for (borrowed, 0..) |v, j| owned[j] = v.read();
            cb.asCall().callWithReceiver(receiver, owned).drop();
        }
        if (comptime feat.async_rt) {
            if (pending == null) Microtasks.drainTick();
        }
    }

    fn emitWithReceiver(self: *NetEventList, receiver: V, borrowed: []const V) bool {
        const len = self.items.items.len;
        if (len == 0) return false;
        const guard = receiver.read();
        defer guard.drop();
        if (len == 1) {
            const it = self.items.items[0];
            const cb = if (it.once) self.items.orderedRemove(0).cb else it.cb.read();
            defer cb.drop();
            if (pending == null) invokeWithReceiver(cb, receiver, borrowed);
            return true;
        }
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        snap.ensureTotalCapacity(allocator, len) catch @panic("out of memory");
        var i: usize = 0;
        while (i < self.items.items.len) {
            const it = self.items.items[i];
            snap.appendAssumeCapacity(it.cb.read());
            if (it.once) self.items.orderedRemove(i).cb.drop() else i += 1;
        }
        for (snap.items) |cb| {
            if (pending != null) break;
            invokeWithReceiver(cb, receiver, borrowed);
        }
        return true;
    }

    fn toArray(self: *const NetEventList) V {
        const len = self.items.items.len;
        const arr = Collection.make(true, &.{});
        if (len > 0) {
            arr.asCol().allocItems(len);
            for (self.items.items, 0..) |it, i| arr.asCol().items[i] = it.cb.read();
        }
        return arr;
    }

    fn count(self: *const NetEventList, filter: ?V) usize {
        var n: usize = 0;
        for (self.items.items) |it| if (filter == null or V.same(it.cb, filter.?)) {
            n += 1;
        };
        return n;
    }

    fn addEntry(self: *NetEventList, cb: V, once_flag: bool, prepend: bool) void {
        if (prepend) {
            self.items.insert(
                allocator,
                0,
                .{ .cb = cb.read(), .once = once_flag },
            ) catch @panic("out of memory");
        } else {
            self.add(cb, once_flag);
        }
    }

    fn clearAll(lists: []NetEventList) void {
        for (lists) |*l| l.clear();
    }

    fn reachesAll(lists: []const NetEventList, target: *Collection) bool {
        for (lists) |*l| if (l.reaches(target)) return true;
        return false;
    }

    fn applyMethod(
        comptime op: []const u8,
        base: V,
        args: []const V,
        names: []const []const u8,
        lists: []NetEventList,
    ) V {
        const ev = Builtins.arg(args, 0);
        const cb = Builtins.arg(args, 1);
        if (!ev.isStr() or !cb.isCall()) {
            return Flow.throwError("TypeError", "Event listener requires event name and callback");
        }
        for (names, 0..) |nm, i| if (std.mem.eql(u8, ev.asStr().bytes, nm)) {
            if (comptime std.mem.eql(u8, op, "on")) {
                lists[i].add(cb, false);
            } else if (comptime std.mem.eql(u8, op, "once")) {
                lists[i].add(cb, true);
            } else {
                lists[i].remove(cb);
            }
        };
        return base.read();
    }
};
