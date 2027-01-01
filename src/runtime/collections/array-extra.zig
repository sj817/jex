// Extended Array.prototype operations including ECMA-262 stable sort and ES2023 non-mutating copies.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Pack = _zls.Pack;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ArrayExtra = struct {
    const eq = std.mem.eql;

    fn callCb(fn_value: Callable, this_arg: V, has_this: bool, borrowed: []const V) V {
        if (!has_this) return fn_value.callback(borrowed);
        const n = @min(fn_value.arity, borrowed.len);
        var buf: [3]V = undefined;
        for (borrowed[0..n], 0..) |v, j| buf[j] = v.read();
        const recv = this_arg.read();
        defer recv.drop();
        return fn_value.callWithReceiver(recv, buf[0..n]);
    }

    fn concat(a: *Collection, args: []const V) V {
        var pack: Pack = .{};
        defer pack.free();

        for (a.items) |v| pack.add(v.read());
        for (args) |item| {
            if (item.isCol() and item.asCol().kind == .array) {
                for (item.asCol().items) |elem| pack.add(elem.read());
            } else {
                pack.add(item.read());
            }
        }

        return Collection.make(true, pack.values.items);
    }

    fn flattenInto(out: *Pack, items: []const V, depth: usize) void {
        for (items) |item| {
            if (depth > 0 and item.isCol() and item.asCol().kind == .array) {
                flattenInto(out, item.asCol().items, depth - 1);
            } else {
                out.add(item.read());
            }
        }
    }

    fn flat(a: *Collection, args: []const V) V {
        const raw = if (args.len == 0 or args[0].isUndef())
            1.0
        else
            Builtins.integer(args[0]);
        const depth: usize = if (raw <= 0)
            0
        else if (!std.math.isFinite(raw))
            512
        else
            @intFromFloat(@min(raw, 512.0));
        var pack: Pack = .{};
        defer pack.free();

        flattenInto(&pack, a.items, depth);
        return Collection.make(true, pack.values.items);
    }

    fn flatMap(a: *Collection, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) fail("array callback must be a function");
        const fn_value = cb.asCall();
        const original = V.makeCol(a);
        const has_this = args.len >= 2 and !args[1].isUndef();
        const this_arg: V = if (has_this) args[1] else .undef;
        const len = a.items.len;
        var pack: Pack = .{};
        defer pack.free();

        for (0..len) |i| {
            if (i >= a.items.len) continue;
            const item = a.items[i].read();
            defer item.drop();

            const mapped = callCb(fn_value, this_arg, has_this, &.{ item, Builtins.size(i), original });
            if (pending != null) {
                mapped.drop();
                Builtins.release(pack.values.items);
                return .undef;
            }

            if (mapped.isCol() and mapped.asCol().kind == .array) {
                for (mapped.asCol().items) |sub| pack.add(sub.read());
                mapped.drop();
            } else {
                pack.add(mapped);
            }
        }

        return Collection.make(true, pack.values.items);
    }

    fn iterateRight(comptime name: []const u8, a: *Collection, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) fail("array callback must be a function");
        const fn_value = cb.asCall();
        const original = V.makeCol(a);
        const has_this = comptime !eq(u8, name, "reduceRight") and true;
        const use_this = has_this and args.len >= 2 and !args[1].isUndef();
        const this_arg: V = if (use_this) args[1] else .undef;
        const len = a.items.len;
        var k: usize = len;
        var acc: V = .undef;
        if (comptime eq(u8, name, "reduceRight")) {
            if (args.len > 1) acc = args[1].read() else {
                if (len == 0) fail("empty reduce without initial value");
                k -= 1;
                acc = a.items[k].read();
            }
        }

        while (k > 0) {
            k -= 1;
            const finding = comptime eq(u8, name, "findLast") or eq(u8, name, "findLastIndex");
            if (k >= a.items.len and !finding) continue;
            const item: V = if (k < a.items.len) a.items[k].read() else .undef;
            defer item.drop();

            if (comptime eq(u8, name, "reduceRight")) {
                const next = fn_value.callback(&.{ acc, item, Builtins.size(k), original });
                acc.replace(next);
                if (pending != null) {
                    acc.drop();
                    return .undef;
                }

                continue;
            }

            const res = callCb(fn_value, this_arg, use_this, &.{ item, Builtins.size(k), original });
            if (pending != null) {
                res.drop();
                return .undef;
            }

            const pass = res.truth();
            if (pass) {
                if (comptime eq(u8, name, "findLast")) return item.read();
                return Builtins.size(k);
            }
        }

        if (comptime eq(u8, name, "findLastIndex")) return num(-1);
        return acc;
    }

    fn lastIndexOf(a: *Collection, args: []const V) V {
        if (a.items.len == 0) return num(-1);
        const search = Builtins.arg(args, 0);
        const limit: f64 = @floatFromInt(a.items.len);
        var from: f64 = if (args.len < 2) limit - 1.0 else Builtins.integer(args[1]);
        if (from < 0) from += limit;
        if (from < 0) return num(-1);
        var i: usize = if (from >= limit) a.items.len - 1 else @intFromFloat(from);
        while (true) {
            if (a.items[i].same(search)) return Builtins.size(i);
            if (i == 0) break;
            i -= 1;
        }

        return num(-1);
    }

    fn compareElements(x: V, y: V, cmp: ?Callable) ?i8 {
        if (cmp) |cb| {
            const res = cb.callback(&.{ x, y });
            defer res.drop();

            if (pending != null) return null;
            const n = res.number();
            if (n < 0) return -1;
            if (n > 0) return 1;
            return 0;
        }

        var bx: [64]u8 = undefined;
        var by: [64]u8 = undefined;
        const x_ascii = x.isStr() and String.isAscii(x.asStr());
        const y_ascii = y.isStr() and String.isAscii(y.asStr());
        const sx = if (x_ascii) x.asStr().bytes else Builtins.asText(x, &bx);
        const sy = if (y_ascii) y.asStr().bytes else Builtins.asText(y, &by);
        if ((x_ascii or Builtins.isAscii(sx)) and (y_ascii or Builtins.isAscii(sy))) {
            return switch (std.mem.order(u8, sx, sy)) {
                .lt => -1,
                .eq => 0,
                .gt => 1,
            };
        }

        const ux = Builtins.units(sx);
        defer allocator.free(ux);

        const uy = Builtins.units(sy);
        defer allocator.free(uy);

        return switch (std.mem.order(u16, ux, uy)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    }

    fn mergeSort(items: []V, tmp: []V, cmp: ?Callable) bool {
        if (items.len <= 1) return true;
        const mid = items.len / 2;
        if (!mergeSort(items[0..mid], tmp[0..mid], cmp)) return false;
        if (!mergeSort(items[mid..], tmp[mid..], cmp)) return false;
        var l: usize = 0;
        var r: usize = mid;
        var out: usize = 0;
        while (l < mid and r < items.len) : (out += 1) {
            const ord = compareElements(items[l], items[r], cmp) orelse return false;
            if (ord <= 0) {
                tmp[out] = items[l];
                l += 1;
            } else {
                tmp[out] = items[r];
                r += 1;
            }
        }

        while (l < mid) : ({
            l += 1;
            out += 1;
        }) tmp[out] = items[l];
        while (r < items.len) : ({
            r += 1;
            out += 1;
        }) tmp[out] = items[r];
        @memcpy(items, tmp[0..items.len]);
        return true;
    }

    fn sortArray(base: V, a: *Collection, args: []const V, in_place: bool) V {
        if (in_place and !use_arc) fail("array mutation requires ARC");
        const cmp_arg = Builtins.arg(args, 0);
        const cmp: ?Callable = if (cmp_arg.isUndef())
            null
        else if (cmp_arg.isCall())
            cmp_arg.asCall()
        else
            return Flow.throwError(
                "TypeError",
                "The comparison function must be either a function or undefined",
            );
        var defined: std.ArrayList(V) = .empty;
        defer defined.deinit(allocator);

        var undef_count: usize = 0;
        for (a.items) |v| {
            if (v.isUndef()) {
                undef_count += 1;
            } else {
                defined.append(allocator, v.read()) catch @panic("out of memory");
            }
        }

        var sorted = defined.items.len <= 1;
        if (!sorted and cmp == null) {
            sorted = true;
            for (1..defined.items.len) |i| {
                const ord = compareElements(defined.items[i - 1], defined.items[i], null) orelse {
                    Builtins.release(defined.items);
                    return .undef;
                };
                if (ord > 0) {
                    sorted = false;
                    break;
                }
            }
        }

        if (!sorted) {
            const tmp = allocator.alloc(V, defined.items.len) catch @panic("out of memory");
            defer allocator.free(tmp);

            if (!mergeSort(defined.items, tmp, cmp)) {
                Builtins.release(defined.items);
                return .undef;
            }
        }

        const total = defined.items.len + undef_count;
        const final = allocator.alloc(V, total) catch @panic("out of memory");
        @memcpy(final[0..defined.items.len], defined.items);
        for (defined.items.len..total) |i| final[i] = .undef;
        if (!in_place) {
            defer allocator.free(final);

            return Collection.make(true, final);
        }

        for (a.items) |v| v.drop();
        a.adoptItems(final);
        return base.read();
    }

    fn spliceParams(len: usize, args: []const V) struct { start: usize, del: usize, ins: []const V } {
        const start = Builtins.position(Builtins.arg(args, 0), len, 0, true);
        const del: usize = if (args.len == 0)
            0
        else if (args.len == 1)
            len - start
        else blk: {
            const raw = Builtins.integer(args[1]);
            const rem = len - start;
            if (raw <= 0) break :blk 0;
            if (!std.math.isFinite(raw) or raw >= @as(f64, @floatFromInt(rem))) break :blk rem;
            break :blk @intFromFloat(raw);
        };
        const ins: []const V = if (args.len > 2) args[2..] else &.{};
        return .{ .start = start, .del = del, .ins = ins };
    }

    fn splice(a: *Collection, args: []const V, in_place: bool) V {
        if (in_place and !use_arc) fail("array mutation requires ARC");
        const p = spliceParams(a.items.len, args);
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            if (in_place) {
                for (p.ins) |v| {
                    if (v.storage()) |node| {
                        Collection.epoch += 1;
                        if (node.reaches(a)) fail("cyclic reference");
                    }
                }
            }
        }

        const new_len = a.items.len - p.del + p.ins.len;
        const next = allocator.alloc(V, new_len) catch @panic("out of memory");
        if (!in_place) {
            defer allocator.free(next);

            for (a.items[0..p.start], 0..) |v, i| next[i] = v.read();
            for (p.ins, 0..) |v, i| next[p.start + i] = v.read();
            for (a.items[p.start + p.del ..], 0..) |v, i| next[p.start + p.ins.len + i] = v.read();
            return Collection.make(true, next);
        }

        const removed = Collection.make(true, a.items[p.start..][0..p.del]);
        @memcpy(next[0..p.start], a.items[0..p.start]);
        for (p.ins, 0..) |v, i| next[p.start + i] = v.read();
        @memcpy(next[p.start + p.ins.len ..], a.items[p.start + p.del ..]);
        a.adoptItems(next);
        return removed;
    }

    fn reverse(base: V, a: *Collection, in_place: bool) V {
        if (in_place) {
            if (!use_arc) fail("array mutation requires ARC");
            std.mem.reverse(V, a.items);
            return base.read();
        }

        var pack: Pack = .{};
        defer pack.free();

        var i = a.items.len;
        while (i > 0) {
            i -= 1;
            pack.add(a.items[i].read());
        }

        return Collection.make(true, pack.values.items);
    }

    fn shift(a: *Collection) V {
        if (!use_arc) fail("array mutation requires ARC");
        if (a.items.len == 0) return .undef;
        const first = a.items[0];
        std.mem.copyForwards(V, a.items[0 .. a.items.len - 1], a.items[1..]);
        a.resizeItems(a.items.len - 1);
        return first;
    }

    fn unshift(a: *Collection, args: []const V) V {
        if (!use_arc) fail("array mutation requires ARC");
        if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            for (args) |v| CollectionOps.checkCycle(a, v);
        }
        const next = allocator.alloc(V, a.items.len + args.len) catch @panic("out of memory");
        for (args, 0..) |v, i| next[i] = v.read();
        @memcpy(next[args.len..], a.items);
        a.adoptItems(next);
        return Builtins.size(a.items.len);
    }

    fn fill(base: V, a: *Collection, args: []const V) V {
        if (!use_arc) fail("array mutation requires ARC");
        const val = Builtins.arg(args, 0);
        const start = Builtins.position(Builtins.arg(args, 1), a.items.len, 0, true);
        const end = Builtins.position(Builtins.arg(args, 2), a.items.len, a.items.len, true);
        if (start < end) {
            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                if (val.storage()) |node| {
                    Collection.epoch += 1;
                    if (node.reaches(a)) fail("cyclic reference");
                }
            }

            for (start..end) |i| a.items[i].replace(val.read());
        }

        return base.read();
    }

    fn copyWithin(base: V, a: *Collection, args: []const V) V {
        if (!use_arc) fail("array mutation requires ARC");
        if (a.is_frozen) {
            return Flow.throwError("TypeError", "Cannot assign to read only property");
        }

        const len = a.items.len;
        const to = Builtins.position(Builtins.arg(args, 0), len, 0, true);
        const from = Builtins.position(Builtins.arg(args, 1), len, 0, true);
        const final = Builtins.position(Builtins.arg(args, 2), len, len, true);
        const count = @min(final -| from, len -| to);
        if (count > 0 and to != from) {
            const tmp = allocator.alloc(V, count) catch @panic("out of memory");
            defer allocator.free(tmp);

            for (0..count) |i| tmp[i] = a.items[from + i].read();
            for (0..count) |i| a.items[to + i].replace(tmp[i]);
        }

        return base.read();
    }

    fn withMethod(a: *Collection, args: []const V) V {
        const raw = Builtins.integer(Builtins.arg(args, 0));
        const limit: f64 = @floatFromInt(a.items.len);
        const actual = if (raw < 0) raw + limit else raw;
        if (actual < 0 or actual >= limit or !std.math.isFinite(actual))
            return Flow.throwError("RangeError", "Invalid index");
        const target: usize = @intFromFloat(actual);
        const val = Builtins.arg(args, 1);
        var pack: Pack = .{};
        defer pack.free();

        for (a.items, 0..) |v, i| {
            const next = if (i == target) val.read() else v.read();
            pack.add(next);
        }
        return Collection.make(true, pack.values.items);
    }

    fn method(comptime name: []const u8, base: V, a: *Collection, args: []const V) ?V {
        if (comptime eq(u8, name, "concat")) return concat(a, args);
        if (comptime eq(u8, name, "flat")) return flat(a, args);
        if (comptime eq(u8, name, "flatMap")) return flatMap(a, args);
        if (comptime eq(u8, name, "reduceRight") or eq(u8, name, "findLast") or eq(u8, name, "findLastIndex"))
            return iterateRight(name, a, args);
        if (comptime eq(u8, name, "lastIndexOf")) return lastIndexOf(a, args);
        if (comptime eq(u8, name, "reverse")) return reverse(base, a, true);
        if (comptime eq(u8, name, "toReversed")) return reverse(base, a, false);
        if (comptime eq(u8, name, "sort")) return sortArray(base, a, args, true);
        if (comptime eq(u8, name, "toSorted")) return sortArray(base, a, args, false);
        if (comptime eq(u8, name, "shift")) return shift(a);
        if (comptime eq(u8, name, "unshift")) return unshift(a, args);
        if (comptime eq(u8, name, "splice")) return splice(a, args, true);
        if (comptime eq(u8, name, "toSpliced")) return splice(a, args, false);
        if (comptime eq(u8, name, "fill")) return fill(base, a, args);
        if (comptime eq(u8, name, "copyWithin")) return copyWithin(base, a, args);
        if (comptime eq(u8, name, "with")) return withMethod(a, args);
        return null;
    }
};
