// Extended Error subclasses, Object.* meta-operations, ES2024/ES2025 Map/Set helpers and RegExp.escape.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const MapTable = _zls.MapTable;
const NumberBuiltin = _zls.NumberBuiltin;
const ObjectExtra = _zls.ObjectExtra;
const V = _zls.V;
const boolean = _zls.boolean;
var pending: ?V = null;
// @jex-zls:end
pub const SetExtra = struct {
    const eq = std.mem.eql;
    const SetLike = struct {
        table: ?*MapTable = null,
        size: f64,
        has_fn: ?Callable = null,
        keys_fn: ?Callable = null,
        fn typeErr(msg: []const u8) ?SetLike {
            _ = Flow.throwError("TypeError", msg);
            return null;
        }

        fn parse(other: V) ?SetLike {
            if (!other.isCol()) return typeErr("Argument must be a Set or Set-like object");
            const c = other.asCol();
            if (c.kind == .set or c.kind == .map) {
                return .{ .table = c.data.table.?, .size = @floatFromInt(c.data.table.?.count) };
            }
            if (c.kind != .object) return typeErr("Argument must be a Set or Set-like object");
            const size_slot = c.lookup("size") orelse return typeErr("Set-like size is missing");
            if (size_slot.isCall() or (size_slot.isCol() and size_slot.asCol().kind != .date)) {
                return typeErr("Set-like size must be a number");
            }
            const raw = NumberBuiltin.toNumber(size_slot.*);
            if (std.math.isNan(raw)) return typeErr("Set-like size must not be NaN");
            const sz = if (std.math.isInf(raw)) raw else @trunc(raw);
            if (sz < 0) {
                _ = Flow.throwError("RangeError", "Set-like size must be non-negative");
                return null;
            }
            const hs = c.lookup("has") orelse return typeErr("Set-like has is not callable");
            const ks = c.lookup("keys") orelse return typeErr("Set-like keys is not callable");
            if (!hs.isCall() or !ks.isCall()) {
                return typeErr("Set-like method is not callable");
            }
            return .{ .size = sz, .has_fn = hs.asCall(), .keys_fn = ks.asCall() };
        }

        fn has(self: SetLike, val: V) ?bool {
            if (self.table) |t| return t.has(val);
            const res = self.has_fn.?.callback(&.{val});
            if (pending != null) {
                res.drop();
                return null;
            }
            return res.truth();
        }
    };
    const SetLikeIter = struct {
        table: ?*MapTable = null,
        cursor: usize = 0,
        iter_v: V = .undef,
        next_fn: ?Callable = null,
        fn open(rec: SetLike) ?SetLikeIter {
            if (rec.table) |t| {
                t.iterators += 1;
                return .{ .table = t };
            }
            const iv = rec.keys_fn.?.call(&.{});
            if (pending != null) {
                iv.drop();
                return null;
            }
            if (iv.isCol() and iv.asCol().kind == .iterator) return .{ .iter_v = iv };
            if (iv.isCol() and iv.asCol().kind == .object) {
                if (iv.asCol().lookup("next")) |slot| {
                    if (slot.isCall()) return .{ .iter_v = iv, .next_fn = slot.asCall() };
                }
            }
            iv.drop();
            _ = Flow.throwError("TypeError", "Set-like keys() did not return an iterator");
            return null;
        }

        fn deinit(self: *SetLikeIter) void {
            if (self.table) |t| {
                t.iterators -= 1;
                t.compact();
                self.table = null;
            }
            self.iter_v.drop();
            self.iter_v = .undef;
        }

        fn next(self: *SetLikeIter) ?V {
            if (self.table) |t| {
                while (self.cursor < t.entries.items.len) : (self.cursor += 1) {
                    if (t.entries.items[self.cursor].active) {
                        self.cursor += 1;
                        return t.entries.items[self.cursor - 1].key.read();
                    }
                }
                return null;
            }
            if (self.next_fn) |nf| {
                const step = nf.call(&.{});
                defer step.drop();
                if (pending != null) return null;
                if (!step.isCol() or step.asCol().kind != .object) {
                    _ = Flow.throwError("TypeError", "Iterator result is not an object");
                    return null;
                }
                if (step.asCol().lookup("done")) |d| {
                    if (d.truthy()) return null;
                }
                if (step.asCol().lookup("value")) |v| return v.read();
                return .undef;
            }
            return self.iter_v.asCol().data.iter.?.step();
        }
    };

    fn mapGroupBy(args: []const V) V {
        return ObjectExtra.groupByImpl(args, true);
    }

    fn abortSet(res: V) V {
        res.drop();
        return .undef;
    }

    fn cloneSet(src: *MapTable) V {
        const res = Collection.makeTable(.set);
        for (src.entries.items) |row| {
            if (row.active) res.asCol().data.table.?.set(res.asCol(), row.key, .undef, true);
        }
        return res;
    }

    fn scanSrcWithOther(
        src: *MapTable,
        rec: SetLike,
        comptime mode: enum { inter, diff, subset, disjoint },
    ) V {
        const builds_set = comptime mode == .inter or mode == .diff;
        const expect = comptime mode == .inter or mode == .subset;
        const res: V = if (builds_set) Collection.makeTable(.set) else .undef;
        src.iterators += 1;
        defer {
            src.iterators -= 1;
            src.compact();
        }
        for (src.entries.items) |row| {
            if (!row.active) continue;
            const k = row.key.read();
            defer k.drop();
            const found = rec.has(k) orelse {
                if (builds_set) return abortSet(res);
                return .undef;
            };
            if (builds_set) {
                if (found == expect) {
                    res.asCol().data.table.?.set(res.asCol(), k, .undef, true);
                }
            } else if (found != expect) return boolean(false);
        }

        if (builds_set) return res;
        return boolean(true);
    }

    fn allOtherInSrc(src: *MapTable, rec: SetLike, expect: bool) V {
        var it = SetLikeIter.open(rec) orelse return .undef;
        defer it.deinit();
        while (it.next()) |item| {
            defer item.drop();
            if (src.has(item) != expect) return boolean(false);
        }

        if (pending != null) return .undef;
        return boolean(true);
    }

    fn setCombine(src: *MapTable, rec: SetLike, comptime op: enum { uni, inter, diff, sym }) V {
        const this_size: f64 = @floatFromInt(src.count);
        if (comptime op == .inter or op == .diff) {
            if (this_size <= rec.size) {
                const scan_mode = if (comptime op == .inter) .inter else .diff;
                return scanSrcWithOther(src, rec, scan_mode);
            }
        }

        var it = SetLikeIter.open(rec) orelse return .undef;
        defer it.deinit();
        const res = if (comptime op == .inter)
            Collection.makeTable(.set)
        else
            cloneSet(src);
        while (it.next()) |item| {
            defer item.drop();
            const rt = res.asCol().data.table.?;
            if (comptime op == .uni) {
                rt.set(res.asCol(), item, .undef, true);
            } else if (comptime op == .inter) {
                if (src.has(item)) rt.set(res.asCol(), item, .undef, true);
            } else if (comptime op == .diff) {
                _ = rt.delete(item);
            } else if (src.has(item)) {
                _ = rt.delete(item);
            } else {
                rt.set(res.asCol(), item, .undef, true);
            }
        }

        if (pending != null) return abortSet(res);
        return res;
    }

    fn setMethodExtra(comptime name: []const u8, base: V, args: []const V) ?V {
        const is_op = comptime eq(u8, name, "union") or
            eq(u8, name, "intersection") or
            eq(u8, name, "difference") or
            eq(u8, name, "symmetricDifference") or
            eq(u8, name, "isSubsetOf") or
            eq(u8, name, "isSupersetOf") or
            eq(u8, name, "isDisjointFrom");
        if (comptime !is_op) return null;
        const rec = SetLike.parse(Builtins.arg(args, 0)) orelse return .undef;
        const src = base.asCol().data.table.?;
        const this_size: f64 = @floatFromInt(src.count);
        if (comptime eq(u8, name, "union")) return setCombine(src, rec, .uni);
        if (comptime eq(u8, name, "intersection")) return setCombine(src, rec, .inter);
        if (comptime eq(u8, name, "difference")) return setCombine(src, rec, .diff);
        if (comptime eq(u8, name, "symmetricDifference")) return setCombine(src, rec, .sym);
        if (comptime eq(u8, name, "isSubsetOf")) {
            if (this_size > rec.size) return boolean(false);
            return scanSrcWithOther(src, rec, .subset);
        }

        if (comptime eq(u8, name, "isSupersetOf")) {
            if (this_size < rec.size) return boolean(false);
            return allOtherInSrc(src, rec, true);
        }

        if (this_size <= rec.size) return scanSrcWithOther(src, rec, .disjoint);
        return allOtherInSrc(src, rec, false);
    }
};
