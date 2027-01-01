// Property access emission, borrowability checks, and binary operator helper lookup.
const std = @import("std");
const native = @import("codegen-native.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn tag(n: Json) S {
    return at(n, 0).string;
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

pub fn binaryOpHelper(op: S, write: bool) S {
    if (write) return "Collection.set(";
    const table = .{
        .{ "get", "Collection.get(" },
        .{ "in", "LangOps.hasProp(" },
        .{ "delete", "LangOps.deleteProp(" },
        .{ "instance", "Class.instance(" },
        .{ "+", "plus(" },
        .{ "===", "boolean(V.equal(" },
        .{ "!==", "boolean(!V.equal(" },
        .{ "==", "boolean(LangOps.looseEqual(" },
        .{ "!=", "boolean(!LangOps.looseEqual(" },
        .{ "-", "Ops.sub(" },
        .{ "*", "Ops.mul(" },
        .{ "/", "Ops.div(" },
        .{ "%", "Ops.rem(" },
        .{ "**", "Ops.pow(" },
        .{ "&", "Ops.band(" },
        .{ "|", "Ops.bor(" },
        .{ "^", "Ops.bxor(" },
        .{ "<<", "Ops.shl(" },
        .{ ">>", "Ops.shr(" },
        .{ ">>>", "Ops.ushr(" },
        .{ "<", "Ops.lt(" },
        .{ "<=", "Ops.le(" },
        .{ ">", "Ops.gt(" },
    };
    inline for (table) |entry| {
        if (is(op, entry[0])) return entry[1];
    }
    return "Ops.ge(";
}

pub fn canCacheObjLit(args: []const Json) bool {
    if (args.len == 0 or args.len >= 24 or (args.len & 1) != 0) return false;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        if (args[i] != .array or !is(tag(args[i]), "str")) return false;
        const k = at(args[i], 1).string;
        if (k.len == 0 or k[0] == 0) return false;
    }
    return true;
}

pub fn isBorrowableGetBase(e: anytype, base: Json, key: Json) bool {
    if (!e.isSimpleNonMutating(key)) return false;
    const bt = tag(base);
    if (is(bt, "global")) return is(tag(key), "str") or is(tag(key), "num");
    if (!is(bt, "local")) return is(bt, "env") or is(bt, "receiver");
    const s: usize = @intCast(at(base, 1).integer);
    return !e.isNumSlot(s) and !e.isBoolSlot(s);
}

fn constUintOf(n: Json) ?u32 {
    if (n != .array or n.array.items.len != 2) return null;
    if (!is(tag(n), "num") or at(n, 1) != .integer) return null;
    const v = at(n, 1).integer;
    if (v >= 0 and v <= std.math.maxInt(u32)) return @intCast(v);
    return null;
}

fn sameGetExpr(a: Json, b: Json) bool {
    if (a != .array or b != .array or a.array.items.len != b.array.items.len) return false;
    for (a.array.items, b.array.items) |x, y| {
        if (x == .string and y == .string and is(x.string, y.string)) continue;
        if (x == .integer and y == .integer and x.integer == y.integer) continue;
        if (x == .array and y == .array and sameGetExpr(x, y)) continue;
        return false;
    }
    return true;
}

fn getOrWriteFnName(write: bool, is_str: bool, is_num: bool, borrow: bool) S {
    if (write) {
        if (is_str) {
            if (borrow) return "Collection.setStrBorrowedIC(";
            return "Collection.setStrIC(";
        }
        if (is_num) {
            if (borrow) return "Collection.setNumBorrowed(";
            return "Collection.setNum(";
        }
        return if (borrow) "Collection.setBorrowed(" else "Collection.set(";
    }
    if (is_str) {
        if (borrow) return "Collection.getStrBorrowedIC(";
        return "Collection.getStrIC(";
    }
    if (is_num) {
        if (borrow) return "Collection.getNumBorrowed(";
        return "Collection.getNum(";
    }
    return if (borrow) "Collection.getBorrowed(" else "Collection.get(";
}

pub fn emitGetOrWrite(e: anytype, write: bool, args: []const Json) WriteError!void {
    if (try native.tryEmitGetOrWrite(e, write, args)) return;
    if (write and args.len == 3 and args[1] == .array and is(tag(args[1]), "str")) {
        const key = at(args[1], 1).string;
        if (!e.has_accessors and !e.has_proxy and
            is(tag(args[2]), "?:") and args[2].array.items.len == 4)
        {
            const c, const t, const f = .{ at(args[2], 1), at(args[2], 2), at(args[2], 3) };
            const same_get = is(tag(c), "get") and c.array.items.len == 3 and
                sameGetExpr(at(c, 1), args[0]) and sameGetExpr(at(c, 2), args[1]);
            const same_add = is(tag(t), "+") and t.array.items.len == 3 and
                sameGetExpr(at(t, 1), c) and sameGetExpr(at(t, 2), f);
            if (same_get and same_add and e.isBorrowableWriteBase(args[0])) {
                try e.put("if (comptime @hasDecl(Collection, \"appendTruthPropInPlace\")) {\n");
                try e.put("Collection.appendTruthPropInPlace(");
                try e.emitBorrowed(args[0]);
                try e.put(", \"");
                try e.escaped(key);
                try e.put("\", ");
                try e.emit(f);
                try e.out.print(", &prop_ics[{d}]);\n", .{e.nextIC("prop_ic_count")});
                try e.put("} else {\nCollection.setStrBorrowedIC(");
                try e.emitBorrowed(args[0]);
                try e.put(", \"");
                try e.escaped(key);
                try e.put("\", ");
                try e.emit(args[2]);
                try e.out.print(", &prop_ics[{d}]);\n}}\n", .{e.nextIC("prop_ic_count")});
                if (e.exceptions) try e.propagate();
                return;
            }
        }

        e.serial += 1;
        const fm = @import("codegen-fast-methods.zig");
        if (try fm.tryEmitNumPropWrite(e, args[0], key, args[2], e.serial)) return;
    }

    const borrow = if (write)
        e.isBorrowableWriteBase(args[0]) and
            e.isSimpleNonMutating(args[1]) and e.isSimpleNonMutating(args[2])
    else
        isBorrowableGetBase(e, args[0], args[1]);

    const is_str = args[1] == .array and is(tag(args[1]), "str");
    if (!write and is_str and is(at(args[1], 1).string, "length")) {
        if (!e.has_accessors and !e.has_proxy and
            args[0] == .array and args[0].array.items.len == 3 and
            is(tag(args[0]), "get") and isBorrowableGetBase(e, at(args[0], 1), at(args[0], 2)))
        {
            if (constUintOf(at(args[0], 2))) |idx| {
                e.serial += 1;
                const bid = e.serial;
                try e.out.print("blen{d}: {{ const _lb{d} = ", .{ bid, bid });
                try e.emitBorrowed(at(args[0], 1));
                try e.out.print(
                    \\; if (_lb{d}.isCol() and _lb{d}.asCol().kind == .array and
                    \\{d} < _lb{d}.asCol().items.len)
                    \\break :blen{d} Collection.getLengthBorrowed(_lb{d}.asCol().items[{d}]);
                    \\break :blen{d} Collection.getLength(Collection.getNumBorrowed(_lb{d}, {d}.0)); }}
                ,
                    .{ bid, bid, idx, bid, bid, bid, idx, bid, bid, idx },
                );
                return;
            }
        }
        const len_fn: S = if (borrow)
            "Collection.getLengthBorrowed("
        else
            "Collection.getLength(";
        try e.put(len_fn);
        if (borrow) try e.emitBorrowed(args[0]) else try e.emit(args[0]);
        try e.put(")");
        return;
    }

    const is_num = !is_str and !e.async_mode and native.isProvablyNum(e, args[1]);
    if (!write and !borrow and is_num and !e.has_accessors and !e.has_proxy) {
        if (constUintOf(args[1])) |idx| {
            e.serial += 1;
            const gid = e.serial;
            try e.out.print("gi{d}: {{ const _gb{d}: V = ", .{ gid, gid });
            try e.emit(args[0]);
            try e.out.print(
                \\; if (_gb{d}.isCol() and _gb{d}.asCol().kind == .array and
                \\{d} < _gb{d}.asCol().items.len) {{
                \\const _gv{d} = _gb{d}.asCol().items[{d}].read();
                \\_gb{d}.drop();
                \\break :gi{d} _gv{d}; }}
                \\break :gi{d} Collection.getNum(_gb{d}, {d}.0); }}
            ,
                .{ gid, gid, idx, gid, gid, gid, idx, gid, gid, gid, gid, gid, idx },
            );
            return;
        }
    }

    const fn_name = getOrWriteFnName(write, is_str, is_num, borrow);
    try e.put(fn_name);
    if (borrow) try e.emitBorrowed(args[0]) else try e.emit(args[0]);
    try e.put(", ");
    if (is_str) {
        try e.put("\"");
        try e.escaped(at(args[1], 1).string);
        try e.put("\"");
    } else if (is_num) {
        try native.emitNumExpr(e, args[1], false);
    } else try e.emit(args[1]);
    if (write) {
        try e.put(", ");
        try e.emit(args[2]);
    }
    if (is_str) try e.out.print(", &prop_ics[{d}]", .{e.nextIC("prop_ic_count")});
    try e.put(if (write) ");\n" else ")");
    if (write and e.exceptions) try e.propagate();
}
