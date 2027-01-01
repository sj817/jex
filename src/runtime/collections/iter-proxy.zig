// Built-in Array method helpers extracted from iter-pack.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const ArrayExtra = _zls.ArrayExtra;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const BuiltinArray = struct {
    const eq = std.mem.eql;
    const arg = Builtins.arg;
    const release = Builtins.release;
    const size = Builtins.size;
    const asText = Builtins.asText;
    const position = Builtins.position;
    const at = Builtins.at;

    inline fn pushOut(col: *Collection, ptr: *[*]V, cap: *usize, len: *usize, v: V) void {
        if (len.* >= cap.*) {
            col.items = ptr.*[0..len.*];
            col.reserveItems(len.* + 1);
            ptr.* = col.items.ptr;
            cap.* = col.cap;
        }
        ptr.*[len.*] = v;
        len.* += 1;
    }

    fn callCb(fn_value: Callable, this_arg: V, has_this: bool, borrowed: []const V) V {
        if (!has_this) return fn_value.callback(borrowed);
        const n = @min(fn_value.arity, borrowed.len);
        var buf: [3]V = undefined;
        for (borrowed[0..n], 0..) |v, j| buf[j] = v.read();
        const recv = this_arg.read();
        defer recv.drop();
        return fn_value.callWithReceiver(recv, buf[0..n]);
    }

    // Capture the initial length, never a backing slice. A callback can
    // reallocate the array or remove the item currently being processed.
    fn iterate(comptime name: []const u8, a: *Collection, args: []const V) V {
        if (!arg(args, 0).isCall()) fail("array callback must be a function");
        const fn_value = args[0].asCall();
        const original = V.makeCol(a);
        const len = a.items.len;
        const is_reduce = comptime eq(u8, name, "reduce");
        const is_map = comptime eq(u8, name, "map");
        const is_filter = comptime eq(u8, name, "filter");
        const is_out = comptime is_map or is_filter;
        const is_find = comptime eq(u8, name, "find");
        const is_some = comptime eq(u8, name, "some");
        const is_every = comptime eq(u8, name, "every");
        const is_foreach = comptime eq(u8, name, "forEach");
        const finding = comptime is_find or eq(u8, name, "findIndex");

        var start: usize = 0;
        var acc: V = .undef;
        if (is_reduce) {
            if (args.len > 1) acc = args[1].read() else {
                if (len == 0) fail("empty reduce without initial value");
                acc = a.items[0].read();
                start = 1;
            }
        }

        const env_slice: []const V = if (fn_value.env) |e| e.items else &.{};
        const code = fn_value.code;
        if (is_reduce and fn_value.arity == 2 and fn_value.named == 0) {
            var call_args: [2]V = undefined;
            for (start..len) |i| {
                if (i >= a.items.len) continue;
                const raw = a.items[i];
                call_args[0] = acc;
                call_args[1] = if (raw.isNum()) raw else raw.read();
                acc = code(.{ .args = &call_args, .env = env_slice, .self_env = fn_value.env });
                if (pending != null) {
                    acc.drop();
                    return .undef;
                }
            }
            return acc;
        }

        const out_v: V = if (is_out) Collection.make(true, &.{}) else .undef;
        const out_col: *Collection = if (is_out) out_v.asCol() else undefined;
        var out_len: usize = 0;
        var out_ptr: [*]V = undefined;
        var out_cap: usize = 0;
        if (is_out) {
            const init_cap: usize = if (is_map)
                len
            else if (len >= 16)
                len / 2
            else
                @min(len, 8);
            if (init_cap > 0) out_col.reserveItems(init_cap);
            out_ptr = out_col.items.ptr;
            out_cap = out_col.cap;
        }

        const has_this = !is_reduce and args.len >= 2 and !args[1].isUndef();
        const this_arg: V = if (has_this) args[1] else .undef;
        const fast_cb1 = !is_reduce and !has_this and fn_value.arity == 1 and fn_value.named == 0;
        var call_args: [1]V = undefined;
        for (start..len) |i| {
            if (i >= a.items.len and !finding) {
                if (is_map) fail("sparse map output");
                continue;
            }
            const raw: V = if (i < a.items.len) a.items[i] else .undef;
            const raw_is_num = raw.isNum();
            if (is_reduce) {
                const item: V = if (raw_is_num) raw else raw.read();
                defer if (!raw_is_num) item.drop();
                const next = fn_value.callback(&.{ acc, item, size(i), original });
                acc.replace(next);
                if (pending != null) {
                    acc.drop();
                    return .undef;
                }
                continue;
            }
            const item: V = if (raw_is_num) raw else raw.read();
            defer if (!raw_is_num) item.drop();
            const value = if (fast_cb1) blk: {
                call_args[0] = if (raw_is_num) raw else raw.read();
                break :blk code(.{ .args = &call_args, .env = env_slice, .self_env = fn_value.env });
            } else callCb(fn_value, this_arg, has_this, &.{ item, size(i), original });
            if (pending != null) {
                value.drop();
                if (is_out) {
                    out_col.items = out_ptr[0..out_len];
                    out_v.drop();
                }
                return .undef;
            }
            if (is_map) {
                pushOut(out_col, &out_ptr, &out_cap, &out_len, value);
            } else if (is_foreach) {
                value.drop();
            } else {
                const pass = value.truth();
                if (is_filter) {
                    if (pass) {
                        const pushed_v = if (raw_is_num) raw else item.read();
                        pushOut(out_col, &out_ptr, &out_cap, &out_len, pushed_v);
                    }
                } else if (is_every) {
                    if (!pass) return boolean(false);
                } else if (pass) {
                    if (is_some) return boolean(true);
                    if (is_find) {
                        if (raw_is_num) return raw;
                        return item.read();
                    }
                    return size(i);
                }
            }
        }
        if (is_out) {
            out_col.items = out_ptr[0..out_len];
            return out_v;
        }
        if (is_some) return boolean(false);
        if (is_every) return boolean(true);
        if (comptime eq(u8, name, "findIndex")) return num(-1);
        return acc;
    }

    fn uintDecLen(u: u64) usize {
        if (u < 10) return 1;
        if (u < 100) return 2;
        if (u < 1000) return 3;
        if (u < 10000) return 4;
        if (u < 100000) return 5;
        if (u < 1000000) return 6;
        if (u < 10000000) return 7;
        if (u < 100000000) return 8;
        return 9;
    }

    fn writeUintDec(dst: []u8, u_in: u64) usize {
        if (u_in == 0) {
            dst[0] = '0';
            return 1;
        }

        var buf: [16]u8 = undefined;
        var i: usize = buf.len;
        var u = u_in;
        while (u > 0) {
            i -= 1;
            buf[i] = @intCast('0' + (u % 10));
            u /= 10;
        }

        const n = buf.len - i;
        @memcpy(dst[0..n], buf[i..]);
        return n;
    }

    fn joinPrimLen(v: V, tmp: *[64]u8) ?usize {
        return switch (v.view()) {
            .nil, .undef => 0,
            .str => |st| st.bytes.len,
            .boolean => |b| if (b) 4 else 5,
            .num => |x| blk: {
                if (x == 0) break :blk 1;
                if (x > 0 and x <= 999999999 and @floor(x) == x) {
                    break :blk uintDecLen(@intFromFloat(x));
                }

                break :blk asText(v, tmp).len;
            },
            .collection, .callable => null,
        };
    }

    fn joinWritePrim(dst: []u8, v: V, tmp: *[64]u8) usize {
        return switch (v.view()) {
            .nil, .undef => 0,
            .str => |st| blk: {
                if (st.bytes.len > 0) @memcpy(dst[0..st.bytes.len], st.bytes);
                break :blk st.bytes.len;
            },
            .boolean => |b| blk: {
                const t: []const u8 = if (b) "true" else "false";
                @memcpy(dst[0..t.len], t);
                break :blk t.len;
            },
            .num => |x| blk: {
                if (x == 0) {
                    dst[0] = '0';
                    break :blk 1;
                }

                if (x > 0 and x <= 999999999 and @floor(x) == x) {
                    break :blk writeUintDec(dst, @intFromFloat(x));
                }

                const t = asText(v, tmp);
                @memcpy(dst[0..t.len], t);
                break :blk t.len;
            },
            .collection, .callable => unreachable,
        };
    }

    fn joinFill(dst: []u8, items: []const V, sep: []const u8, tmp: *[64]u8) usize {
        var pos: usize = 0;
        for (items, 0..) |v, i| {
            if (i > 0 and sep.len > 0) {
                @memcpy(dst[pos..][0..sep.len], sep);
                pos += sep.len;
            }

            pos += joinWritePrim(dst[pos..], v, tmp);
        }

        return pos;
    }

    fn joinFast(items: []const V, sep: []const u8) ?V {
        var total = std.math.mul(usize, sep.len, items.len - 1) catch return null;
        var all_ascii = true;
        for (sep) |ch| {
            if (ch >= 0x80) {
                all_ascii = false;
                break;
            }
        }
        var tmp: [64]u8 = undefined;
        for (items) |v| {
            if (all_ascii and v.isStr() and !String.isAsciiValue(v)) all_ascii = false;
            const n = joinPrimLen(v, &tmp) orelse return null;
            total = std.math.add(usize, total, n) catch return null;
        }

        if (total == 0) return str("");
        if (total == 1) {
            var one: [1]u8 = undefined;
            const pos = joinFill(&one, items, sep, &tmp);
            if (pos == 1 and one[0] < 0x80) return V.mk(V.TAG_CHAR1_STR, one[0]);
            return String.copy(one[0..pos]);
        }

        if (use_arc and total <= 4096) {
            const mem = String.allocInline(total);
            _ = joinFill(mem.dst, items, sep, &tmp);
            return String.finishInline(mem, total, if (all_ascii) 1 else 0);
        }

        const out = allocator.alloc(u8, total) catch @panic("out of memory");
        _ = joinFill(out, items, sep, &tmp);
        return String.adopt(out);
    }

    fn joinFallback(items: []const V, sep: []const u8) V {
        var est = std.math.mul(usize, sep.len, items.len - 1) catch @panic("out of memory");
        for (items) |v| {
            if (v.isStr()) {
                est +|= v.asStr().bytes.len;
            } else if (!v.isNil() and !v.isUndef()) {
                est +|= 8;
            }
        }
        var buf: std.ArrayList(u8) = .empty;
        buf.ensureTotalCapacity(allocator, @min(est, 1024 * 1024)) catch @panic("out of memory");
        for (items, 0..) |v, i| {
            if (i > 0) buf.appendSlice(allocator, sep) catch @panic("out of memory");
            if (v.isNil() or v.isUndef()) continue;
            var tmp: [64]u8 = undefined;
            buf.appendSlice(allocator, asText(v, &tmp)) catch @panic("out of memory");
        }

        if (buf.items.len <= 1) {
            const res = String.copy(buf.items);
            buf.deinit(allocator);
            return res;
        }

        return String.adopt(buf.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn array(comptime name: []const u8, base: V, a: *Collection, args: []const V) V {
        const names = .{ "map", "filter", "reduce", "forEach", "some", "every", "find", "findIndex" };
        inline for (names) |method_name| {
            if (comptime eq(u8, name, method_name)) return iterate(name, a, args);
        }

        if (ArrayExtra.method(name, base, a, args)) |res| return res;
        const items = a.items;
        const first = arg(args, 0);
        if (comptime eq(u8, name, "at")) {
            const i = at(first, items.len) orelse return .undef;
            return items[i].read();
        }

        if (comptime eq(u8, name, "slice")) {
            const start = position(first, items.len, 0, true);
            const end = position(arg(args, 1), items.len, items.len, true);
            const result = Collection.make(true, &.{});
            result.asCol().allocItems(end -| start);
            for (result.asCol().items, 0..) |*slot, i| slot.* = items[start + i].read();
            return result;
        }

        if (comptime eq(u8, name, "indexOf") or eq(u8, name, "includes")) {
            const includes = comptime eq(u8, name, "includes");
            const start = position(arg(args, 1), items.len, 0, true);
            for (items[start..], start..) |v, i| {
                const same_nan = includes and v.isNum() and first.isNum() and
                    std.math.isNan(v.asNum()) and std.math.isNan(first.asNum());
                if (v.same(first) or same_nan) {
                    if (includes) return boolean(true);
                    return size(i);
                }
            }

            if (includes) return boolean(false);
            return num(-1);
        }

        if (comptime eq(u8, name, "join")) {
            if (items.len == 0) return str("");
            var sep_buf: [64]u8 = undefined;
            const sep = if (first.isUndef()) "," else asText(first, &sep_buf);
            if (items.len == 1) {
                if (items[0].isNil() or items[0].isUndef()) return str("");
                if (items[0].isStr()) return items[0].read();
                return String.copy(asText(items[0], &sep_buf));
            }
            if (joinFast(items, sep)) |res| return res;
            return joinFallback(items, sep);
        }

        if (comptime eq(u8, name, "push")) {
            if (a.is_frozen or !a.is_extensible) {
                return Flow.throwError("TypeError", "Cannot add property, object is not extensible");
            }

            if (comptime @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
                for (args) |v| CollectionOps.checkCycle(a, v);
            }
            const old_len = a.items.len;
            a.resizeItems(old_len + args.len);
            for (args, old_len..) |v, i| a.items[i] = v.read();
            return size(a.items.len);
        }

        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(a, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(a, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(a, .entries);
        if (comptime eq(u8, name, "pop")) {
            if (a.is_frozen or a.is_sealed) {
                return Flow.throwError("TypeError", "Cannot delete property of frozen or sealed array");
            }

            if (items.len == 0) return .undef;
            const last = items[items.len - 1];
            a.resizeItems(items.len - 1);
            return last;
        }

        fail("unsupported array method");
    }
};
