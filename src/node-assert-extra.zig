// Extended native node:assert APIs: partialDeepStrictEqual.
const NodeAssertExtra = struct {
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
        var i: usize = 0;
        while (i < cb.items.len) : (i += 2) {
            const key_v = cb.items[i];
            const slot = if (key_v == .str)
                ca.lookup(key_v.str.bytes)
            else if (comptime feat.symbol)
                (if (key_v == .collection and key_v.collection.kind == .symbol)
                    ca.lookupSymbol(key_v.collection.symbol.?.id)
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
        if (actual != .collection or expected != .collection) return false;
        const ca = actual.collection;
        const cb = expected.collection;
        if (ca.kind != cb.kind) return false;
        return switch (ca.kind) {
            .array => partialMatchArray(ca, cb, depth),
            .object => partialMatchObject(ca, cb, depth),
            .map => partialMatchTable(ca.table.?, cb.table.?, false, depth),
            .set => partialMatchTable(ca.table.?, cb.table.?, true, depth),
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
};
