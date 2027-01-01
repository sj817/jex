// Native Map, Set and single-pass stateful iterators.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BigIntTypedArray = _zls.BigIntTypedArray;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Iterator = _zls.Iterator;
const RegexBuiltin = _zls.RegexBuiltin;
const RegexObject = _zls.RegexObject;
const RegexVm = _zls.RegexVm;
const SetExtra = _zls.SetExtra;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const IterMode = enum { keys, values, entries };

pub const IterState = struct {
    target: ?*Collection = null,
    mode: IterMode = .values,
    regex: ?*RegexObject = null,
    input_v: V = .undef,
    input_u16: []u16 = &.{},
    str_v: V = .undef,
    cursor: usize = 0,
    done: bool = false,

    fn finish(self: *IterState) void {
        if (self.done) return;
        self.done = true;
        if (!self.str_v.isUndef()) {
            self.str_v.drop();
            self.str_v = .undef;
        }

        if (comptime feat.regex) {
            if (self.regex) |re| {
                re.deinit();
                self.regex = null;
                allocator.free(self.input_u16);
                self.input_u16 = &.{};
                self.input_v.drop();
                self.input_v = .undef;
            }
        }

        if (self.target) |t| {
            if (t.kind == .map or t.kind == .set) {
                t.data.table.?.iterators -= 1;
                t.data.table.?.compact();
            }

            t.drop();
            self.target = null;
        }
    }

    fn deinit(self: *IterState) void {
        self.finish();
        allocator.destroy(self);
    }

    fn step(self: *IterState) ?V {
        if (self.done) return null;
        if (self.str_v.isStr()) {
            const bytes = self.str_v.asStr().bytes;
            if (self.cursor >= bytes.len) {
                self.finish();
                return null;
            }

            const start = self.cursor;
            self.cursor += std.unicode.utf8ByteSequenceLength(bytes[start]) catch fail("invalid UTF-8");
            if (self.cursor > bytes.len) fail("invalid UTF-8");
            return String.sliceOf(self.str_v.asStr(), bytes[start..self.cursor]);
        }

        if (comptime feat.regex) {
            if (self.regex) |re| {
                if (self.cursor > self.input_u16.len) {
                    self.finish();
                    return null;
                }

                const m = RegexVm.execAt(re, self.input_u16, self.cursor, re.flags.sticky) orelse {
                    self.finish();
                    return null;
                };
                defer m.deinit();

                self.cursor = if (m.end == m.start)
                    RegexBuiltin.advanceIndex(self.input_u16, m.end, re.flags.isUnicode())
                else
                    m.end;
                return RegexBuiltin.buildMatchArray(self.input_v, self.input_u16, m);
            }
        }

        const t = self.target.?;
        switch (t.kind) {
            .array => {
                if (self.cursor >= t.items.len) {
                    self.finish();
                    return null;
                }

                const i = self.cursor;
                self.cursor += 1;
                return switch (self.mode) {
                    .keys => Builtins.size(i),
                    .values => t.items[i].read(),
                    .entries => Collection.make(true, &.{ Builtins.size(i), t.items[i].read() }),
                };
            },
            .bytes => if (comptime feat.binary) {
                const slice = t.data.bytes.?.slice();
                if (self.cursor >= slice.len) {
                    self.finish();
                    return null;
                }

                const i = self.cursor;
                self.cursor += 1;
                const val = num(@floatFromInt(slice[i]));
                return switch (self.mode) {
                    .keys => Builtins.size(i),
                    .values => val,
                    .entries => Collection.make(true, &.{ Builtins.size(i), val }),
                };
            } else unreachable,
            .typed_array => if (comptime feat.binary) {
                const ta = t.data.typed_array.?;
                if (self.cursor >= ta.len) {
                    self.finish();
                    return null;
                }

                const i = self.cursor;
                self.cursor += 1;
                const val = if (BigIntTypedArray.isBigIntKind(ta.elem_kind))
                    BigIntTypedArray.readElemV(ta, i)
                else
                    num(ta.getElem(i));
                return switch (self.mode) {
                    .keys => blk: {
                        val.drop();
                        break :blk Builtins.size(i);
                    },
                    .values => val,
                    .entries => Collection.make(true, &.{ Builtins.size(i), val }),
                };
            } else unreachable,
            .map, .set => {
                const table = t.data.table.?;
                while (self.cursor < table.entries.items.len) {
                    const row = table.entries.items[self.cursor];
                    self.cursor += 1;
                    if (!row.active) continue;
                    if (t.kind == .set) {
                        return switch (self.mode) {
                            .keys, .values => row.key.read(),
                            .entries => Collection.make(true, &.{ row.key.read(), row.key.read() }),
                        };
                    }

                    return switch (self.mode) {
                        .keys => row.key.read(),
                        .values => row.value.read(),
                        .entries => Collection.make(true, &.{ row.key.read(), row.value.read() }),
                    };
                }

                self.finish();
                return null;
            },
            .search_params => if (comptime feat.url) {
                const pairs = t.data.search_params.?.entries.items;
                if (self.cursor >= pairs.len) {
                    self.finish();
                    return null;
                }

                const row = pairs[self.cursor];
                self.cursor += 1;
                return switch (self.mode) {
                    .keys => String.adopt(allocator.dupe(u8, row.key) catch @panic("out of memory")),
                    .values => String.adopt(allocator.dupe(u8, row.value) catch @panic("out of memory")),
                    .entries => Collection.make(true, &.{
                        String.adopt(allocator.dupe(u8, row.key) catch @panic("out of memory")),
                        String.adopt(allocator.dupe(u8, row.value) catch @panic("out of memory")),
                    }),
                };
            } else unreachable,
            else => unreachable,
        }
    }

    fn nextObject(self: *IterState) V {
        if (self.step()) |value| {
            return Collection.make(false, &.{ str("value"), value, str("done"), boolean(false) });
        }

        return Collection.make(false, &.{ str("value"), .undef, str("done"), boolean(true) });
    }
};

pub const Collections = struct {
    const eq = std.mem.eql;

    fn mapNew(args: []const V) V {
        defer Builtins.release(args);

        const result = Collection.makeTable(.map);
        const src = Builtins.arg(args, 0);
        if (src.isUndef() or src.isNil()) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "Map input is not iterable");
        }

        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();

        while (iter.next()) |pair| {
            defer pair.drop();

            if (!pair.isCol() or (pair.asCol().kind != .array and pair.asCol().kind != .object)) {
                result.drop();
                return Flow.throwError("TypeError", "Iterator value is not an entry object");
            }

            const k = Collection.getBorrowed(pair, num(0));
            defer k.drop();

            const v = Collection.getBorrowed(pair, num(1));
            defer v.drop();

            result.asCol().data.table.?.set(result.asCol(), k, v, false);
        }

        return result;
    }

    fn setNew(args: []const V) V {
        defer Builtins.release(args);

        const result = Collection.makeTable(.set);
        const src = Builtins.arg(args, 0);
        if (src.isUndef() or src.isNil()) return result;
        if (!Iterator.canIterate(src)) {
            result.drop();
            return Flow.throwError("TypeError", "Set input is not iterable");
        }

        var iter = Iterator.initBorrowed(src);
        defer iter.deinit();

        while (iter.next()) |item| {
            defer item.drop();

            result.asCol().data.table.?.set(result.asCol(), item, .undef, true);
        }

        return result;
    }

    fn tableForEach(owner: *Collection, is_set: bool, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) fail("collection callback must be a function");
        if (args.len > 1 and !args[1].isUndef()) fail("forEach thisArg is not supported");
        const fn_value = cb.asCall();
        const original = V.makeCol(owner);
        const table = owner.data.table.?;
        table.iterators += 1;
        defer {
            table.iterators -= 1;
            table.compact();
        }

        var cursor: usize = 0;
        while (cursor < table.entries.items.len) {
            const row = table.entries.items[cursor];
            cursor += 1;
            if (!row.active) continue;
            const k = row.key.read();
            defer k.drop();

            const v = if (is_set) k.read() else row.value.read();
            defer v.drop();

            const res = fn_value.callback(&.{ v, k, original });
            res.drop();
            if (pending != null) return .undef;
        }

        return .undef;
    }

    fn mapMethod(comptime name: []const u8, base: V, args: []const V) V {
        const c = base.asCol();
        const table = c.data.table.?;
        if (comptime eq(u8, name, "set")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.set(c, Builtins.arg(args, 0), Builtins.arg(args, 1), false);
            return base.read();
        }

        if (comptime eq(u8, name, "get")) return table.get(Builtins.arg(args, 0));
        if (comptime eq(u8, name, "has")) return boolean(table.has(Builtins.arg(args, 0)));
        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("collection mutation requires ARC");
            return boolean(table.delete(Builtins.arg(args, 0)));
        }

        if (comptime eq(u8, name, "clear")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.clear();
            return .undef;
        }

        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(c, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(c, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(c, .entries);
        if (comptime eq(u8, name, "forEach")) return tableForEach(c, false, args);
        fail("unsupported Map method");
    }

    fn setMethod(comptime name: []const u8, base: V, args: []const V) V {
        if (comptime feat.obj_extra) {
            if (SetExtra.setMethodExtra(name, base, args)) |res| {
                return res;
            }
        }

        const c = base.asCol();
        const table = c.data.table.?;
        if (comptime eq(u8, name, "add")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.set(c, Builtins.arg(args, 0), .undef, true);
            return base.read();
        }

        if (comptime eq(u8, name, "has")) return boolean(table.has(Builtins.arg(args, 0)));
        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("collection mutation requires ARC");
            return boolean(table.delete(Builtins.arg(args, 0)));
        }

        if (comptime eq(u8, name, "clear")) {
            if (!use_arc) fail("collection mutation requires ARC");
            table.clear();
            return .undef;
        }

        if (comptime eq(u8, name, "keys")) return Collection.makeIterator(c, .keys);
        if (comptime eq(u8, name, "values")) return Collection.makeIterator(c, .values);
        if (comptime eq(u8, name, "entries")) return Collection.makeIterator(c, .entries);
        if (comptime eq(u8, name, "forEach")) return tableForEach(c, true, args);
        fail("unsupported Set method");
    }

    fn iteratorMethod(comptime name: []const u8, base: V) V {
        if (comptime eq(u8, name, "next")) {
            if (!use_arc) fail("iterator mutation requires ARC");
            return base.asCol().data.iter.?.nextObject();
        }

        fail("unsupported iterator method");
    }
};
