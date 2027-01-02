// Zero-IC fast method emission for string/regex/array hot paths.
const std = @import("std");
const native = @import("codegen-native.zig");
const ops_access = @import("codegen-ops-access.zig");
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

fn isBorrowKind(n: Json, allow_str: bool) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const t = n.array.items[0].string;
    if (std.mem.eql(u8, t, "local") or std.mem.eql(u8, t, "env") or
        std.mem.eql(u8, t, "global") or std.mem.eql(u8, t, "num"))
    {
        return true;
    }
    return allow_str and std.mem.eql(u8, t, "str");
}

fn isBorrowableStaticGet(e: anytype, n: Json) bool {
    if (e.has_proxy or e.has_accessors or n != .array or n.array.items.len != 3) return false;
    if (!is(tag(n), "get")) return false;
    const kn = at(n, 2);
    if (kn != .array or kn.array.items.len != 2 or !is(tag(kn), "str")) return false;
    if (is(at(kn, 1).string, "length")) return false;
    return ops_access.isBorrowableGetBase(e, at(n, 1), kn);
}

fn tryEmitStaticCallDirect(e: anytype, args: []const Json) WriteError!bool {
    if (args.len < 3 or !is(args[0].string, "call")) return false;
    const callee = args[1];
    if (callee != .array or callee.array.items.len != 3) return false;
    const ct = tag(callee);
    if (!is(ct, "closure") and !is(ct, "named")) return false;
    if (at(callee, 1) != .integer) return false;
    const fn_id: usize = @intCast(at(callee, 1).integer);
    if (!is(e.fnKindTag(fn_id), "normal")) return false;
    for (args[2..]) |a| {
        if (a == .array and a.array.items.len > 0 and is(tag(a), "spread")) return false;
    }

    e.serial += 1;
    const id = e.serial;
    try e.out.print("sc{d}: {{ const _sr{d}: V = ", .{ id, id });
    try e.emit(args[2]);
    try e.out.print(
        "; defer _sr{d}.drop(); break :sc{d} jex_fn_{d}(.{{ .receiver = _sr{d}, .args = &.{{",
        .{ id, id, fn_id, id },
    );
    for (args[3..], 0..) |a, i| {
        if (i > 0) try e.put(", ");
        try e.emit(a);
    }
    try e.put("} }); }");
    return true;
}

fn tryEmitCharCodeAtBorrowedGet(e: anytype, args: []const Json) WriteError!bool {
    if (e.has_proxy or e.has_accessors or e.async_mode) return false;
    const base_get = isBorrowableStaticGet(e, args[1]);
    const idx_get = isBorrowableStaticGet(e, args[2]);
    if (!base_get and !idx_get) return false;
    const base_ok = base_get or isBorrowKind(args[1], true);
    const idx_ok = idx_get or native.isProvablyNum(e, args[2]);
    if (!base_ok or !idx_ok) return false;

    e.serial += 1;
    const id = e.serial;
    const ic0 = if (base_get) e.nextIC("prop_ic_count") else 0;
    const ic1 = if (idx_get) e.nextIC("prop_ic_count") else 0;

    try e.out.print("cc{d}: {{ ", .{id});
    if (base_get) {
        try e.out.print("const _cs{d}: ?V = CollectionIcFast.getStrSlotRawIC(", .{id});
        try e.emitBorrowed(at(args[1], 1));
        try e.put(", \"");
        try e.escaped(at(at(args[1], 2), 1).string);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic0});
    } else {
        try e.out.print("const _cs{d}: ?V = ", .{id});
        try e.emitBorrowed(args[1]);
        try e.put(";\n");
    }

    if (idx_get) {
        try e.out.print("const _ci{d}: ?f64 = Collection.getStrNumIC(", .{id});
        try e.emitBorrowed(at(args[2], 1));
        try e.out.print(", &prop_ics[{d}]);\n", .{ic1});
    } else {
        try e.out.print("const _ci{d}: ?f64 = ", .{id});
        try native.emitNumExpr(e, args[2], false);
        try e.put(";\n");
    }

    try e.out.print(
        "if (_cs{d} != null and _ci{d} != null) {{\n" ++
            "break :cc{d} Builtins.charCodeAtFast(_cs{d}.?, V.makeNum(_ci{d}.?), false);\n}}\n",
        .{ id, id, id, id, id },
    );

    if (base_get) {
        try e.out.print("const _fb{d}: V = Collection.getStrBorrowedIC(", .{id});
        try e.emitBorrowed(at(args[1], 1));
        try e.put(", \"");
        try e.escaped(at(at(args[1], 2), 1).string);
        try e.out.print("\", &prop_ics[{d}]); defer _fb{d}.drop();\n", .{ ic0, id });
    } else {
        try e.out.print("const _fb{d}: V = ", .{id});
        try e.emitBorrowed(args[1]);
        try e.put(";\n");
    }
    if (idx_get) {
        try e.out.print("const _fi{d}: V = Collection.getStrBorrowedIC(", .{id});
        try e.emitBorrowed(at(args[2], 1));
        try e.put(", \"");
        try e.escaped(at(at(args[2], 2), 1).string);
        try e.out.print("\", &prop_ics[{d}]);\n", .{ic1});
    } else {
        try e.out.print("const _fi{d}: V = V.makeNum(", .{id});
        try native.emitNumExpr(e, args[2], false);
        try e.put(");\n");
    }
    try e.out.print("break :cc{d} Builtins.charCodeAtFast(_fb{d}, _fi{d}, true); }}\n", .{ id, id, id });
    return true;
}

fn tryEmitCharCodeAt(e: anytype, args: []const Json) WriteError!bool {
    if (args.len != 3 or !is(args[0].string, "charCodeAt")) return false;
    if (isBorrowKind(args[1], true)) {
        const bi = isBorrowKind(args[2], false);
        try e.put("Builtins.charCodeAtFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bi) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(if (bi) ", false)" else ", true)");
        return true;
    }
    if (try tryEmitCharCodeAtBorrowedGet(e, args)) return true;
    return fm_helpers.tryEmitCharCodeAtAny(e, args);
}

fn tryEmitRegexTest(e: anytype, args: []const Json) WriteError!bool {
    const mn = args[0].string;
    if (args.len == 3 and std.mem.eql(u8, mn, "test")) {
        const b_ok = isBorrowKind(args[1], false);
        const a_ok = isBorrowKind(args[2], true);
        if (b_ok and a_ok) {
            try e.put("if (comptime feat.regex) RegexBuiltin.testFast(");
            try e.emitBorrowed(args[1]);
            try e.put(", ");
            try e.emitBorrowed(args[2]);
            try e.put(") else Builtins.method(\"test\", ");
            try e.emit(args[1]);
            try e.put(", &.{");
            try e.emit(args[2]);
            try e.put("})");
            return true;
        }
        if (b_ok) {
            e.serial += 1;
            const rid = e.serial;
            try e.out.print("rt{d}: {{ const _rt{d}: V = ", .{ rid, rid });
            try e.emit(args[2]);
            try e.out.print(
                "; defer _rt{d}.drop(); break :rt{d} (if (comptime feat.regex) RegexBuiltin.testFast(",
                .{ rid, rid },
            );
            try e.emitBorrowed(args[1]);
            try e.out.print(", _rt{d}) else Builtins.method(\"test\", ", .{rid});
            try e.emit(args[1]);
            try e.out.print(", &.{{_rt{d}.read()}})); }}", .{rid});
            return true;
        }
    }
    return false;
}

fn tryEmitSliceOrIndex(e: anytype, args: []const Json) WriteError!bool {
    const mn = args[0].string;
    if ((args.len == 3 or args.len == 4) and std.mem.eql(u8, mn, "slice")) {
        const has_end = args.len == 4;
        const bs = isBorrowKind(args[2], false);
        const be = if (has_end) isBorrowKind(args[3], false) else false;
        try e.put("StringExtra.sliceFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bs) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(", ");
        if (has_end) {
            if (be) try e.emitBorrowed(args[3]) else try e.emit(args[3]);
        } else try e.put("V.undef");
        const e_owned = if (has_end) !be else false;
        try e.out.print(", {}, {}, {})", .{ has_end, !bs, e_owned });
        return true;
    }

    if ((args.len == 3 or args.len == 4) and std.mem.eql(u8, mn, "indexOf")) {
        const has_pos = args.len == 4;
        const bn = isBorrowKind(args[2], true);
        const bp = if (has_pos) isBorrowKind(args[3], false) else false;
        try e.put("StringExtra.indexOfFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bn) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(", ");
        if (has_pos) {
            if (bp) try e.emitBorrowed(args[3]) else try e.emit(args[3]);
        } else try e.put("V.undef");
        const p_owned = if (has_pos) !bp else false;
        try e.out.print(", {}, {}, {})", .{ has_pos, !bn, p_owned });
        return true;
    }

    return false;
}

fn tryEmitSubstring(e: anytype, args: []const Json) WriteError!bool {
    const mn = args[0].string;
    if ((args.len == 3 or args.len == 4) and std.mem.eql(u8, mn, "substring")) {
        const has_end = args.len == 4;
        const bs = isBorrowKind(args[2], false);
        const be = if (has_end) isBorrowKind(args[3], false) else false;
        e.serial += 1;
        const id = e.serial;
        try e.out.print("ss{d}: {{ const _sb{d}: V = ", .{ id, id });
        try e.emitBorrowed(args[1]);
        try e.out.print("; const _sa{d}: V = ", .{id});
        if (bs) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.out.print("; const _se{d}: V = ", .{id});
        if (has_end) {
            if (be) try e.emitBorrowed(args[3]) else try e.emit(args[3]);
        } else try e.put("V.undef");
        try e.out.print(
            "; if (_sb{d}.isStr() and String.isAscii(_sb{d}.asStr()) and " ++
                "(_sa{d}.isNum() or _sa{d}.isUndef()) and (_se{d}.isNum() or _se{d}.isUndef())) {{ ",
            .{ id, id, id, id, id, id },
        );
        try e.out.print("const _d = _sb{d}.asStr().bytes; ", .{id});
        try e.out.print(
            "const _n0 = if (_sa{d}.isUndef() or std.math.isNan(_sa{d}.asNum())) 0.0 " ++
                "else @trunc(_sa{d}.asNum()); " ++
                "const _p0: usize = if (_n0 <= 0.0) 0 " ++
                "else @intFromFloat(@min(_n0, @as(f64, @floatFromInt(_d.len)),)); ",
            .{ id, id, id },
        );
        try e.out.print(
            "const _p1: usize = if (_se{d}.isUndef()) _d.len else blk: {{ " ++
                "const _n1 = if (std.math.isNan(_se{d}.asNum())) 0.0 else @trunc(_se{d}.asNum()); " ++
                "break :blk if (_n1 <= 0.0) 0 " ++
                "else @intFromFloat(@min(_n1, @as(f64, @floatFromInt(_d.len)),)); }}; ",
            .{ id, id, id },
        );
        try e.out.print("const _a = @min(_p0, _p1); const _b = @max(_p0, _p1); ", .{});
        try e.out.print(
            "break :ss{d} if (_a == _b) V.empty_str " ++
                "else if (_a == 0 and _b == _d.len) _sb{d}.read() " ++
                "else String.sliceAscii(_sb{d}.asStr(), _d[_a.._b],); }} ",
            .{ id, id, id },
        );
        try e.out.print(
            "break :ss{d} Builtins.method(\"substring\", _sb{d}.read(), &.{{ _sa{d}{s}",
            .{ id, id, id, if (bs) ".read()" else "" },
        );
        if (has_end) {
            const esuf: S = if (be) ".read()" else "";
            try e.out.print(", _se{d}{s}", .{ id, esuf });
        }
        try e.put(" }); }");
        return true;
    }

    return false;
}

fn tryEmitSimpleStrMethod(e: anytype, args: []const Json) WriteError!bool {
    const mn = args[0].string;
    if (args.len == 2 and std.mem.eql(u8, mn, "trim")) {
        try e.put("StringExtra.trimFast(");
        try e.emitBorrowed(args[1]);
        try e.put(")");
        return true;
    }

    if (args.len == 2 and (std.mem.eql(u8, mn, "toLowerCase") or std.mem.eql(u8, mn, "toUpperCase"))) {
        try e.put("StringExtra.caseFast(");
        try e.emitBorrowed(args[1]);
        try e.put(if (std.mem.eql(u8, mn, "toLowerCase")) ", true)" else ", false)");
        return true;
    }

    if (args.len == 3 and (std.mem.eql(u8, mn, "startsWith") or
        std.mem.eql(u8, mn, "endsWith") or std.mem.eql(u8, mn, "includes")))
    {
        const bn = isBorrowKind(args[2], true);
        try e.out.print("StringExtra.strBoolFast(\"{s}\", ", .{mn});
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bn) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(if (bn) ", false)" else ", true)");
        return true;
    }

    if (args.len == 2 and std.mem.eql(u8, mn, "pop")) {
        try e.put("StringExtra.popFast(");
        try e.emitBorrowed(args[1]);
        try e.put(")");
        return true;
    }

    return false;
}

pub fn tryEmitFastMethod(e: anytype, args: []const Json) !bool {
    if (try tryEmitStaticCallDirect(e, args)) return true;
    if (try tryEmitCharCodeAt(e, args)) return true;
    if (try fm_helpers.tryEmitPushPropFast(e, args)) return true;
    if (!isBorrowKind(args[1], true)) return false;
    if (try tryEmitRegexTest(e, args)) return true;
    if (args.len == 3 and is(args[0].string, "push")) {
        try e.put("Builtins.pushFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        try e.emit(args[2]);
        try e.put(")");
        return true;
    }
    if (try tryEmitSliceOrIndex(e, args)) return true;
    if (try tryEmitSubstring(e, args)) return true;
    return tryEmitSimpleStrMethod(e, args);
}

pub fn tryEmitPushFastSafe(e: anytype, args: []const Json) !bool {
    if (args.len != 3 or !std.mem.eql(u8, args[0].string, "push")) return false;
    if (try fm_helpers.tryEmitPushPropFast(e, args)) return true;
    if (!isBorrowKind(args[1], true)) return false;
    if (args[2] == .array and args[2].array.items.len > 0 and
        std.mem.eql(u8, args[2].array.items[0].string, "spread")) return false;
    try e.put("Builtins.pushFast(");
    try e.emitBorrowed(args[1]);
    try e.put(", ");
    try e.emit(args[2]);
    try e.put(")");
    return true;
}

pub fn tryEmitSliceFastSafe(e: anytype, args: []const Json, id: usize) !bool {
    if (args.len != 3 and args.len != 4) return false;
    if (!std.mem.eql(u8, args[0].string, "slice")) return false;
    if (!isBorrowKind(args[1], true)) return false;
    for (args[2..]) |a| {
        if (a == .array and a.array.items.len > 0 and
            std.mem.eql(u8, a.array.items[0].string, "spread")) return false;
    }
    const has_end = args.len == 4;
    const bs = isBorrowKind(args[2], false);
    const be = if (has_end) isBorrowKind(args[3], false) else false;

    if (!has_end or (bs and be)) {
        return tryEmitFastMethod(e, args);
    }
    try e.out.print("sl{d}: {{ ", .{id});
    if (!bs) try e.out.print("var sent{d}=false; ", .{id});

    if (!bs) {
        try e.out.print("const _s{d}: V = ", .{id});
        try e.emit(args[2]);
        try e.out.print("; defer if(!sent{d}) _s{d}.drop(); ", .{ id, id });
    }
    if (!be) {
        try e.out.print("const _e{d}: V = ", .{id});
        try e.emit(args[3]);
        try e.put("; ");
    }
    if (!bs) try e.out.print("sent{d}=true; ", .{id});
    try e.out.print("break :sl{d} StringExtra.sliceFast(", .{id});
    try e.emitBorrowed(args[1]);
    try e.put(", ");
    if (bs) try e.emitBorrowed(args[2]) else try e.out.print("_s{d}", .{id});
    try e.put(", ");
    if (be) try e.emitBorrowed(args[3]) else try e.out.print("_e{d}", .{id});
    try e.out.print(", true, {}, {}); }}", .{ !bs, !be });
    return true;
}

const fm_helpers = @import("codegen-fast-methods-helpers.zig");
pub const tryEmitNumPropWrite = fm_helpers.tryEmitNumPropWrite;
pub const NumPropMode = fm_helpers.NumPropMode;
pub const tryEmitNumPropLocal = fm_helpers.tryEmitNumPropLocal;

fn boolLitOf(n: Json) ?bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "bool") or at(n, 1) != .bool) return null;
    return at(n, 1).bool;
}

pub fn tryEmitDefineValueFast(e: anytype, args: []const Json) WriteError!bool {
    if (e.has_proxy or args.len != 4 or args[0] != .string or
        !is(args[0].string, "object_defineProperty")) return false;
    const desc = args[3];
    if (desc != .array or desc.array.items.len < 3 or !is(tag(desc), "object")) return false;
    const props = desc.array.items[1..];
    if ((props.len & 1) != 0) return false;

    var val_expr: ?Json = null;
    var enum_b = false;
    var writ_b = false;
    var conf_b = false;
    var seen_enum = false;
    var seen_writ = false;
    var seen_conf = false;
    var i: usize = 0;
    while (i < props.len) : (i += 2) {
        const kn = props[i];
        const vn = props[i + 1];
        if (kn != .array or kn.array.items.len != 2 or
            !is(tag(kn), "str") or at(kn, 1) != .string) return false;
        if (vn == .array and vn.array.items.len > 0 and is(tag(vn), "spread")) return false;
        const k = at(kn, 1).string;
        if (is(k, "value")) {
            if (val_expr != null) return false;
            val_expr = vn;
        } else if (is(k, "enumerable")) {
            if (seen_enum) return false;
            enum_b = boolLitOf(vn) orelse return false;
            seen_enum = true;
        } else if (is(k, "writable")) {
            if (seen_writ) return false;
            writ_b = boolLitOf(vn) orelse return false;
            seen_writ = true;
        } else if (is(k, "configurable")) {
            if (seen_conf) return false;
            conf_b = boolLitOf(vn) orelse return false;
            seen_conf = true;
        } else return false;
    }
    const ve = val_expr orelse return false;

    e.serial += 1;
    const id = e.serial;
    try e.out.print("dp{d}: {{ const _dt{d}: V = ", .{ id, id });
    try e.emit(args[1]);
    try e.out.print("; defer _dt{d}.drop(); const _dk{d}: V = ", .{ id, id });
    try e.emit(args[2]);
    try e.out.print("; defer _dk{d}.drop(); const _dv{d}: V = ", .{ id, id });
    try e.emit(ve);
    try e.out.print("; defer _dv{d}.drop(); ", .{id});
    try e.out.print(
        "if (comptime @hasDecl(ObjectExtra, \"defineValueFast\")) " ++
            "{{ break :dp{d} ObjectExtra.defineValueFast(_dt{d}, _dk{d}, _dv{d}, {}, {}, {},); }} ",
        .{ id, id, id, id, enum_b, writ_b, conf_b },
    );
    try e.out.print(
        "else {{ break :dp{d} Builtins.call(\"object_defineProperty\", " ++
            "&.{{ _dt{d}.read(), _dk{d}.read(), Collection.make(false, &.{{ strLit(\"value\"), _dv{d}.read()",
        .{ id, id, id, id },
    );
    if (seen_enum) try e.out.print(", strLit(\"enumerable\"), boolean({})", .{enum_b});
    if (seen_writ) try e.out.print(", strLit(\"writable\"), boolean({})", .{writ_b});
    if (seen_conf) try e.out.print(", strLit(\"configurable\"), boolean({})", .{conf_b});
    try e.put(" }) }); } }");
    return true;
}

pub fn canBorrowMethodBase(e: anytype, base: Json, call_args: []const Json) bool {
    if (e.has_proxy or base != .array or base.array.items.len == 0) return false;
    const bt = tag(base);
    if (is(bt, "receiver")) return true;
    if (!is(bt, "local") or base.array.items.len != 2) return false;
    const s: usize = @intCast(at(base, 1).integer);
    if (e.isNumSlot(s) or e.isBoolSlot(s) or e.isNumArrSlot(s)) return false;
    for (call_args) |a| {
        if (!e.isSimpleNonMutating(a)) return false;
    }
    return true;
}
