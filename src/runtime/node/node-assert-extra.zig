// Extended native node:assert APIs: partialDeepStrictEqual.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const MapTable = _zls.MapTable;
const NodeAssert = _zls.NodeAssert;
const NodeUtil = _zls.NodeUtil;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeAssertExtra = struct {
    const max_depth: usize = 128;

    fn partialMatchArray(ca: *Collection, cb: *Collection, depth: usize) bool {
        var ai: usize = 0;
        for (cb.items) |exp_item| {
            var found = false;
            while (ai < ca.items.len) {
                const cur = ca.items[ai];
                ai += 1;
                if (partialMatch(cur, exp_item, depth + 1)) {
                    found = true;
                    break;
                }
            }
            if (!found) return false;
        }
        return true;
    }

    fn partialMatchObject(ca: *Collection, cb: *Collection, depth: usize) bool {
        if (ca.is_error != cb.is_error) return false;
        if (cb.isDense()) {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(cb.shape_id, kbuf[0..cb.items.len]);
            for (0..n) |i| {
                const actual_slot = ca.lookup(kbuf[i].asStr().bytes) orelse return false;
                if (!partialMatch(actual_slot.*, cb.items[i], depth + 1)) return false;
            }
            return true;
        }
        var i: usize = 0;

        while (i < cb.items.len) : (i += 2) {
            const key_v = cb.items[i];
            const slot = if (key_v.isStr())
                ca.lookup(key_v.asStr().bytes)
            else if (comptime feat.symbol)
                (if (key_v.isCol() and key_v.asCol().kind == .symbol)
                    ca.lookupSymbol(key_v.asCol().data.symbol.?.id)
                else
                    null)
            else
                null;
            const actual_slot = slot orelse return false;
            if (!partialMatch(actual_slot.*, cb.items[i + 1], depth + 1)) return false;
        }

        return true;
    }

    fn partialMatchTable(ta: *const MapTable, tb: *const MapTable, is_set: bool, depth: usize) bool {
        if (tb.count > ta.count) return false;
        const matched = allocator.alloc(bool, ta.entries.items.len) catch @panic("out of memory");
        defer allocator.free(matched);
        @memset(matched, false);
        outer: for (tb.entries.items) |re| {
            if (!re.active) continue;
            if (ta.index.get(re.key)) |idx| {
                const ra = ta.entries.items[idx];
                if (ra.active and !matched[idx] and V.sameValue(ra.key, re.key)) {
                    if (is_set or partialMatch(ra.value, re.value, depth + 1)) {
                        matched[idx] = true;
                        continue;
                    }
                }
            }
            for (ta.entries.items, 0..) |ra, j| {
                if (!ra.active or matched[j]) continue;
                if (!partialMatch(ra.key, re.key, depth + 1)) continue;
                if (!is_set and !partialMatch(ra.value, re.value, depth + 1)) continue;
                matched[j] = true;
                continue :outer;
            }
            return false;
        }

        return true;
    }

    fn partialMatch(actual: V, expected: V, depth: usize) bool {
        if (V.sameValue(actual, expected)) return true;
        if (depth >= max_depth) return false;
        if (!actual.isCol() or !expected.isCol()) return false;
        const ca = actual.asCol();
        const cb = expected.asCol();
        if (ca.kind != cb.kind) return false;
        return switch (ca.kind) {
            .array => partialMatchArray(ca, cb, depth),
            .object => partialMatchObject(ca, cb, depth),
            .map => partialMatchTable(ca.data.table.?, cb.data.table.?, false, depth),
            .set => partialMatchTable(ca.data.table.?, cb.data.table.?, true, depth),
            else => NodeUtil.deepEqual(actual, expected, true),
        };
    }

    fn partialDeepStrictEqual(args: []const V) V {
        defer Builtins.release(args);
        const a = Builtins.arg(args, 0);
        const b = Builtins.arg(args, 1);
        if (!partialMatch(a, b, 0)) {
            return NodeAssert.throwAssertion(
                a,
                b,
                "partialDeepStrictEqual",
                Builtins.arg(args, 2),
                "Expected values to be partially deep-strict-equal",
            );
        }
        return .undef;
    }

    fn toAssertionStr(v: V) V {
        if (v.isStr()) return v.read();
        if (v.isCall()) return String.adopt(WebGlobals.toStringOwned(v));
        if (v.isCol()) {
            const k = v.asCol().kind;
            const ok_num_str = k == .url or k == .search_params or k == .regexp or k == .bytes or
                (if (comptime feat.bigint) k == .bigint else false) or
                (if (comptime feat.symbol) k == .symbol else false);
            if (!ok_num_str) return String.adopt(WebGlobals.toStringOwned(v));
        }
        return NumberBuiltin.stringCall(&.{v.read()});
    }

    fn createAssertionError(args: []const V) V {
        defer Builtins.release(args);
        const opts = Builtins.arg(args, 0);
        if (!opts.isUndef() and !opts.isNil() and (!opts.isCol() or opts.asCol().kind != .object)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        var msg_v: V = .undef;
        var actual_v: V = .undef;
        var expected_v: V = .undef;
        var op_v: V = .undef;

        if (opts.isCol()) {
            const col = opts.asCol();
            if (col.lookup("message")) |s| msg_v = s.*;
            if (col.lookup("actual")) |s| actual_v = s.*;
            if (col.lookup("expected")) |s| expected_v = s.*;
            if (col.lookup("operator")) |s| op_v = s.*;
        }
        const op_str: V = if (op_v.isUndef()) str("==") else toAssertionStr(op_v);
        const generated = msg_v.isUndef();
        const final_msg: V = if (generated) blk: {
            const act_s = NodeUtil.inspectToString(actual_v, true);
            defer act_s.drop();
            const exp_s = NodeUtil.inspectToString(expected_v, true);
            defer exp_s.drop();
            const parts = &.{ act_s.asStr().bytes, " ", op_str.asStr().bytes, " ", exp_s.asStr().bytes };
            break :blk String.adopt(std.mem.concat(allocator, u8, parts) catch @panic("out of memory"));
        } else toAssertionStr(msg_v);
        const err = Collection.make(false, &.{
            str("name"),             str("AssertionError"),
            str("code"),             str("ERR_ASSERTION"),
            str("message"),          final_msg,
            str("actual"),           actual_v.read(),
            str("expected"),         expected_v.read(),
            str("operator"),         op_str,
            str("generatedMessage"), boolean(generated),
        });
        err.asCol().is_error = true;
        CallStack.attach(err.asCol());

        return err;
    }
};
