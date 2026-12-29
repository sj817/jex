// Shared lightweight runtime utilities and NetEventList (zero heavy stdlib dependencies).
const RtHelpers = struct {
    const eq = std.mem.eql;
    const PendingCall = struct { cb: V, arg: ?V = null };

    var pending_callbacks: std.ArrayList(PendingCall) = .empty;

    fn scheduleCallback(cb: V, arg_v: ?V) void {
        pending_callbacks.append(allocator, .{ .cb = cb.read(), .arg = if (arg_v) |a| a.read() else null }) catch @panic("out of memory");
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
            if (item.arg) |a| item.cb.callable.call(&.{a}).drop() else item.cb.callable.call(&.{}).drop();
            if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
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
        return if (s.len == 0) &.{} else alloc.dupe(u8, s) catch @panic("out of memory");
    }
    fn freeBytes(alloc: std.mem.Allocator, s: []u8) void {
        if (s.len > 0) alloc.free(s);
    }
    fn makeStr(s: []const u8) V {
        return if (s.len == 0) str("") else String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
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
        inline for (lists) |items| for (items) |v| if (v.storage()) |n| if (n.reaches(target)) return true;
        return false;
    }
    fn callListeners(cbs: []const V, borrowed: []const V) void {
        for (cbs) |cb| {
            if (pending != null) return;
            var owned: [2]V = undefined;
            for (borrowed, 0..) |v, i| owned[i] = v.read();
            cb.callable.call(owned[0..borrowed.len]).drop();
            if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
        }
    }
    fn cloneClosure(code: *const fn (Frame) V, arity: usize, env_slice: []const V, kind: Callable.FnKind) V {
        const vals = allocator.alloc(V, env_slice.len) catch @panic("out of memory");
        defer allocator.free(vals);
        for (env_slice, 0..) |v, i| vals[i] = v.read();
        return Callable.makeKind(code, arity, 0, vals, kind);
    }
    fn selfClosure(code: *const fn (Frame) V, arity: usize, self_env: ?*Collection, env_slice: []const V, kind: Callable.FnKind) V {
        if (self_env) |e| return .{ .callable = .{ .code = code, .arity = arity, .named = 0, .env = e.read().collection, .fn_kind = kind } };
        return cloneClosure(code, arity, env_slice, kind);
    }
    fn bindClosure(code: *const fn (Frame) V, arity: usize, env_v: V, kind: Callable.FnKind) V {
        return .{ .callable = .{ .code = code, .arity = arity, .named = 0, .env = env_v.collection, .fn_kind = kind } };
    }

    fn throwCodeError(name: []const u8, code: []const u8, msg: []const u8) V {
        const value = Collection.make(false, &.{
            str("name"),    str(name),
            str("message"), str(msg),
            str("code"),    str(code),
        });
        value.collection.is_error = true;
        pending = value;
        return .undef;
    }
    fn makeDomError(name: []const u8, msg: []const u8, code: f64) V {
        const value = Collection.make(false, &.{
            str("name"),    str(name),
            str("message"), str(msg),
            str("code"),    num(code),
        });
        value.collection.is_error = true;
        value.collection.is_dom_exception = true;
        return value;
    }
    fn toWebString(v: V) []u8 {
        if (v == .str) return allocator.dupe(u8, v.str.bytes) catch @panic("out of memory");
        if (v == .collection) {
            if (comptime feat.url) {
                if (v.collection.kind == .url) return v.collection.url.?.formatHref();
                if (v.collection.kind == .search_params) return v.collection.search_params.?.serialize();
            }
            fail("expected string-convertible value");
        }
        var buf: [64]u8 = undefined;
        return allocator.dupe(u8, Builtins.asText(v, &buf)) catch @panic("out of memory");
    }

    fn parsePortOrThrow(v: V) ?u16 {
        if (v == .undef or v == .nil) return 0;
        const n = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(n) or n < 0 or n > 65535) {
            _ = throwCodeError("RangeError", "ERR_SOCKET_BAD_PORT", "Invalid port");
            return null;
        }
        return @intFromFloat(@trunc(n));
    }
    fn parseListenArgs(args: []const V) ?struct { port: u16, host: []const u8, cb: ?V } {
        var port: u16 = 0;
        var host: []const u8 = "127.0.0.1";
        var cb: ?V = null;
        const a0 = Builtins.arg(args, 0);
        if (a0 == .callable) {
            cb = a0;
        } else if (a0 == .collection and a0.collection.kind == .object) {
            if (a0.collection.lookup("port")) |ps| port = parsePortOrThrow(ps.*) orelse return null;
            if (a0.collection.lookup("host")) |hs| if (hs.* == .str and hs.str.bytes.len > 0) {
                host = hs.str.bytes;
            };
            if (Builtins.arg(args, 1) == .callable) cb = args[1];
        } else if (args.len > 0) {
            port = parsePortOrThrow(a0) orelse return null;
            for (args[1..]) |av| if (av == .callable and cb == null) {
                cb = av;
            } else if (av == .str and av.str.bytes.len > 0 and eq(u8, host, "127.0.0.1")) {
                host = av.str.bytes;
            };
        }
        return .{ .port = port, .host = host, .cb = cb };
    }
    fn parseWriteArgs(args: []const V, is_end: bool) struct { chunk: V, enc: V, cb: ?V } {
        const a0 = Builtins.arg(args, 0);
        if (is_end and a0 == .callable) return .{ .chunk = .undef, .enc = .undef, .cb = a0 };
        const a1 = Builtins.arg(args, 1);
        if (a1 == .callable) return .{ .chunk = a0, .enc = .undef, .cb = a1 };
        const a2 = Builtins.arg(args, 2);
        return .{ .chunk = a0, .enc = a1, .cb = if (a2 == .callable) a2 else null };
    }
    fn appendChunk(body: *std.ArrayList(u8), chunk: V, enc_arg: V) bool {
        if (chunk == .undef or chunk == .nil) return true;
        if (comptime feat.binary) {
            if (chunk == .collection and chunk.collection.kind == .bytes) {
                body.appendSlice(allocator, chunk.collection.bytes.?.slice()) catch @panic("out of memory");
                return true;
            }
            if (chunk == .str) {
                const enc = BufferBuiltin.parseEncoding(enc_arg) orelse {
                    _ = Flow.throwError("TypeError", "Unknown encoding");
                    return false;
                };
                const bytes = BufferBuiltin.encodeString(chunk.str.bytes, enc);
                defer allocator.free(bytes);
                body.appendSlice(allocator, bytes) catch @panic("out of memory");
                return true;
            }
        }
        _ = Flow.throwError("TypeError", "The \"chunk\" argument must be of type string or an instance of Buffer or Uint8Array");
        return false;
    }
};

const NetEventList = struct {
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
        for (self.items.items) |it| if (it.cb.storage()) |n| if (n.reaches(target)) return true;
        return false;
    }
    fn emit(self: *NetEventList, borrowed: []const V) void {
        if (self.items.items.len == 0) return;
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        var i: usize = 0;
        while (i < self.items.items.len) {
            const it = self.items.items[i];
            snap.append(allocator, it.cb.read()) catch @panic("out of memory");
            if (it.once) self.items.orderedRemove(i).cb.drop() else {
                i += 1;
            }
        }
        RtHelpers.callListeners(snap.items, borrowed);
    }
    fn clearAll(lists: []NetEventList) void {
        for (lists) |*l| l.clear();
    }
    fn reachesAll(lists: []const NetEventList, target: *Collection) bool {
        for (lists) |*l| if (l.reaches(target)) return true;
        return false;
    }
    fn applyMethod(comptime op: []const u8, base: V, args: []const V, names: []const []const u8, lists: []NetEventList) V {
        const ev = Builtins.arg(args, 0);
        const cb = Builtins.arg(args, 1);
        if (ev != .str or cb != .callable) return Flow.throwError("TypeError", "Event listener requires event name and callback");
        for (names, 0..) |nm, i| if (std.mem.eql(u8, ev.str.bytes, nm)) {
            if (comptime std.mem.eql(u8, op, "on")) lists[i].add(cb, false) else if (comptime std.mem.eql(u8, op, "once")) lists[i].add(cb, true) else lists[i].remove(cb);
        };
        return base.read();
    }
};
