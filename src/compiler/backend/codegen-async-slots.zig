// Slot liveness and cross-state dominating-write promotion for async/generator state machines.
const std = @import("std");
const Json = std.json.Value;
const S = []const u8;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

pub const SlotPlan = struct {
    map: []i32,
    promoted: []bool,
    new_slots: usize,

    pub fn deinit(self: *SlotPlan, a: std.mem.Allocator) void {
        a.free(self.map);
        a.free(self.promoted);
    }
};

const SlotAnalysis = struct {
    pinned: []bool,
    used_any: []bool,

    fn mark(self: *SlotAnalysis, s: i64, is_init: bool, pin: bool) void {
        if (s < 0 or @as(usize, @intCast(s)) >= self.pinned.len) return;
        const u: usize = @intCast(s);
        self.used_any[u] = true;
        if (is_init or pin) self.pinned[u] = true;
    }

    fn scan(self: *SlotAnalysis, n: Json, is_init: bool) void {
        if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return;
        const op = at(n, 0).string;
        const args = n.array.items[1..];

        if (is(op, "local") or is(op, "init") or is(op, "set") or is(op, "stepLocal") or is(op, "guard")) {
            if (args.len > 0 and args[0] == .integer) {
                self.mark(args[0].integer, is_init, is(op, "stepLocal") or is(op, "guard"));
            }
            for (args[1..]) |ch| self.scan(ch, is_init);
            return;
        }

        if (is(op, "asyncClear")) {
            for (args) |a| {
                if (a == .integer) self.mark(a.integer, is_init, false);
            }
            return;
        }

        if (is(op, "asyncBranch")) {
            if (args.len > 0) self.scan(args[0], is_init);
            for (args[3..]) |a| {
                if (a == .integer) self.mark(a.integer, is_init, false);
            }
            return;
        }

        if (is(op, "genResume") or
            is(op, "genResumeRaw") or
            is(op, "genDelInit") or
            is(op, "genDelStep") or
            is(op, "asyncResume") or
            is(op, "asyncIterInit") or
            is(op, "asyncIterNext") or
            is(op, "asyncFinDispatch") or
            is(op, "asyncForAwaitInit") or
            is(op, "asyncForAwaitNext") or
            is(op, "asyncForAwaitStep"))
        {
            const pn: usize = if (is(op, "genDelStep"))
                4
            else if (is(op, "genResumeRaw") or is(op, "asyncIterNext"))
                2
            else
                1;
            for (args[0..@min(pn, args.len)]) |a| {
                if (a == .integer) self.mark(a.integer, is_init, true);
            }
            for (args[@min(pn, args.len)..]) |ch| self.scan(ch, is_init);
            return;
        }

        for (args) |ch| self.scan(ch, is_init);
    }
};

pub fn nodeUsesSlot(n: Json, target: i64) bool {
    if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return false;
    const op = at(n, 0).string;
    const args = n.array.items[1..];

    if ((is(op, "local") or
        is(op, "init") or
        is(op, "set") or
        is(op, "stepLocal") or
        is(op, "guard")) and args.len > 0 and args[0] == .integer)
    {
        if (args[0].integer == target) return true;
        for (args[1..]) |ch| {
            if (nodeUsesSlot(ch, target)) return true;
        }
        return false;
    }

    if (is(op, "asyncClear")) {
        for (args) |a| {
            if (a == .integer and a.integer == target) return true;
        }
        return false;
    }

    if (is(op, "asyncBranch")) {
        if (args.len > 0 and nodeUsesSlot(args[0], target)) return true;
        for (args[3..]) |a| {
            if (a == .integer and a.integer == target) return true;
        }
        return false;
    }

    for (args) |ch| {
        if (nodeUsesSlot(ch, target)) return true;
    }

    return false;
}

pub fn stmtsUseSlot(stmts: []const Json, target: i64) bool {
    for (stmts) |st| {
        if (nodeUsesSlot(st, target)) return true;
    }
    return false;
}

fn canPromoteInStmts(stmts: []const Json, s: i64) bool {
    var seen_write = false;
    for (stmts) |st| {
        if (!nodeUsesSlot(st, s)) continue;
        if (!seen_write) {
            if (st != .array or st.array.items.len < 3 or st.array.items[0] != .string) {
                return false;
            }
            const op = at(st, 0).string;
            if ((!is(op, "init") and !is(op, "set")) or at(st, 1).integer != s) return false;
            if (nodeUsesSlot(at(st, 2), s)) return false;
            seen_write = true;
        }
    }
    return seen_write;
}

fn canPromoteAcrossStates(states: []const Json, s: i64, chunk_size: usize) bool {
    var used = false;
    for (states) |st| {
        const stmts = at(st, 2).array.items;
        if (stmts.len <= chunk_size) {
            if (!stmtsUseSlot(stmts, s)) continue;
            if (!canPromoteInStmts(stmts, s)) return false;
            used = true;
            continue;
        }

        var off: usize = 0;
        while (off < stmts.len) : (off += chunk_size) {
            const end = @min(off + chunk_size, stmts.len);
            const chunk = stmts[off..end];
            if (!stmtsUseSlot(chunk, s)) continue;
            if (!canPromoteInStmts(chunk, s)) return false;
            used = true;
        }
    }
    return used;
}

pub fn buildSlotPlan(
    a: std.mem.Allocator,
    slots: usize,
    init_body: []const Json,
    states: []const Json,
    chunk_size: usize,
) SlotPlan {
    const pinned = a.alloc(bool, slots) catch @panic("oom");
    defer a.free(pinned);
    @memset(pinned, false);

    const used_any = a.alloc(bool, slots) catch @panic("oom");
    defer a.free(used_any);
    @memset(used_any, false);

    const map = a.alloc(i32, slots) catch @panic("oom");
    @memset(map, -1);

    const promoted = a.alloc(bool, slots) catch @panic("oom");
    @memset(promoted, false);

    var sa = SlotAnalysis{ .pinned = pinned, .used_any = used_any };
    for (init_body) |stmt| sa.scan(stmt, true);

    for (states) |st| {
        const eslot = at(st, 1).integer;
        if (eslot >= 0) sa.mark(eslot, true, true);
        for (at(st, 2).array.items) |stmt| sa.scan(stmt, false);
    }

    var new_slots: usize = 0;
    for (0..slots) |s| {
        if (!used_any[s]) continue;
        if (!pinned[s] and canPromoteAcrossStates(states, @intCast(s), chunk_size)) {
            promoted[s] = true;
            continue;
        }
        map[s] = @intCast(new_slots);
        new_slots += 1;
    }

    return .{ .map = map, .promoted = promoted, .new_slots = new_slots };
}
