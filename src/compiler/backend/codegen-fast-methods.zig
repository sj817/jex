// Zero-IC fast method emission for string/regex/array hot paths.
const std = @import("std");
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
    if (std.mem.eql(u8, t, "local") or std.mem.eql(u8, t, "env") or std.mem.eql(u8, t, "global") or std.mem.eql(u8, t, "num")) {
        return true;
    }
    return allow_str and std.mem.eql(u8, t, "str");
}

pub fn tryEmitFastMethod(e: anytype, args: []const Json) !bool {
    const base_ok = isBorrowKind(args[1], true);
    if (!base_ok) return false;
    const mn = args[0].string;
    if (args.len == 3 and std.mem.eql(u8, mn, "charCodeAt")) {
        const bi = isBorrowKind(args[2], false);
        try e.put("Builtins.charCodeAtFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        if (bi) try e.emitBorrowed(args[2]) else try e.emit(args[2]);
        try e.put(if (bi) ", false)" else ", true)");
        return true;
    }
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
            try e.out.print("; defer _rt{d}.drop(); break :rt{d} (if (comptime feat.regex) RegexBuiltin.testFast(", .{ rid, rid });
            try e.emitBorrowed(args[1]);
            try e.out.print(", _rt{d}) else Builtins.method(\"test\", ", .{rid});
            try e.emit(args[1]);
            try e.out.print(", &.{{_rt{d}.read()}})); }}", .{rid});
            return true;
        }
    }
    if (args.len == 3 and std.mem.eql(u8, mn, "push")) {
        try e.put("Builtins.pushFast(");
        try e.emitBorrowed(args[1]);
        try e.put(", ");
        try e.emit(args[2]);
        try e.put(")");
        return true;
    }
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
        try e.out.print(", {}, {}, {})", .{ has_end, !bs, if (has_end) !be else false });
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
        try e.out.print(", {}, {}, {})", .{ has_pos, !bn, if (has_pos) !bp else false });
        return true;
    }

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

    if (args.len == 3 and (std.mem.eql(u8, mn, "startsWith") or std.mem.eql(u8, mn, "endsWith"))) {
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

pub fn tryEmitPushFastSafe(e: anytype, args: []const Json) !bool {
    if (args.len != 3 or !std.mem.eql(u8, args[0].string, "push") or !isBorrowKind(args[1], true)) return false;
    if (args[2] == .array and args[2].array.items.len > 0 and std.mem.eql(u8, args[2].array.items[0].string, "spread")) return false;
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
        if (a == .array and a.array.items.len > 0 and std.mem.eql(u8, a.array.items[0].string, "spread")) return false;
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

const PropRef = struct { base: Json, key: S, ic: usize };

fn isNumPropOp(op: S) bool {
    return is(op, "+") or is(op, "-") or is(op, "*") or is(op, "|") or is(op, "&") or is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>");
}

fn collectNumPropGets(e: anytype, n: Json, out: []PropRef, count: *usize) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) return true;
    if (is(op, "local") and args.len == 1) return e.isNumSlot(@intCast(args[0].integer));
    if (is(op, "get") and args.len == 2 and args[1] == .array and is(tag(args[1]), "str") and !is(at(args[1], 1).string, "length") and @import("codegen-ops.zig").isBorrowableGetBase(e, args[0], args[1])) {
        if (count.* >= out.len) return false;
        out[count.*] = .{ .base = args[0], .key = at(args[1], 1).string, .ic = 0 };
        count.* += 1;
        return true;
    }
    if (args.len == 2 and isNumPropOp(op)) {
        return collectNumPropGets(e, args[0], out, count) and collectNumPropGets(e, args[1], out, count);
    }
    return false;
}

fn emitNumPropVal(e: anytype, n: Json, id: usize, idx: *usize) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "num")) return @import("codegen-native.zig").emitNumExpr(e, n, false);
    if (is(op, "local")) return @import("codegen-native.zig").emitNumExpr(e, n, false);
    if (is(op, "get")) {
        const k = idx.*;
        idx.* += 1;
        return e.out.print("pg{d}_{d}", .{ id, k });
    }
    if (is(op, "+") or is(op, "-") or is(op, "*")) {
        try e.put("(");
        try emitNumPropVal(e, args[0], id, idx);
        try e.out.print(" {s} ", .{op});
        try emitNumPropVal(e, args[1], id, idx);
        return e.put(")");
    }
    try e.put("@as(f64, @floatFromInt(");
    if (is(op, ">>>")) {
        try e.put("NativeMath.u32Of(");
        try emitNumPropVal(e, args[0], id, idx);
        try e.put(") >> @intCast(NativeMath.u32Of(");
        try emitNumPropVal(e, args[1], id, idx);
        return e.put(") & 31)))");
    }
    try e.put("NativeMath.i32Of(");
    try emitNumPropVal(e, args[0], id, idx);
    if (is(op, "<<") or is(op, ">>")) {
        try e.out.print(") {s} @intCast(NativeMath.u32Of(", .{op});
        try emitNumPropVal(e, args[1], id, idx);
        return e.put(") & 31)))");
    }
    try e.out.print(") {s} NativeMath.i32Of(", .{op});
    try emitNumPropVal(e, args[1], id, idx);
    return e.put(")))");
}

fn sameWriteBase(a: Json, b: Json) bool {
    if (a != .array or b != .array or a.array.items.len != b.array.items.len or a.array.items.len == 0) return false;
    if (!is(tag(a), tag(b))) return false;
    if (is(tag(a), "receiver")) return true;
    return is(tag(a), "local") and a.array.items.len == 2 and at(a, 1) == .integer and at(b, 1) == .integer and at(a, 1).integer == at(b, 1).integer;
}

fn tryEmitAppendPropInPlace(e: anytype, base: Json, key: S, val: Json, id: usize) WriteError!bool {
    if (e.has_bigint or e.has_symbol or is(key, "length")) return false;
    if (val != .array or val.array.items.len != 3 or !is(tag(val), "+")) return false;
    const lhs = at(val, 1);
    const rhs = at(val, 2);
    if (lhs != .array or lhs.array.items.len != 3 or !is(tag(lhs), "get")) return false;
    if (!sameWriteBase(base, at(lhs, 1))) return false;
    if (at(lhs, 2) != .array or at(lhs, 2).array.items.len != 2 or !is(tag(at(lhs, 2)), "str")) return false;
    if (!is(at(at(lhs, 2), 1).string, key)) return false;
    if (!e.isSimpleNonMutating(rhs) and e.containsThrowing(&.{rhs})) return false;
    const ic = e.nextIC("prop_ic_count");
    try e.out.print("{{ const _ap{d}: V = ", .{id});
    try e.emit(rhs);
    try e.put("; if (comptime @hasDecl(Collection, \"appendPropInPlace\")) { Collection.appendPropInPlace(");
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", _ap{d}, &prop_ics[{d}]); }} else {{ Collection.setStrBorrowedIC(", .{ id, ic });
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.put("\", plus(Collection.getStrBorrowedIC(");
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", &prop_ics[{d}]), _ap{d}), &prop_ics[{d}]); }} }}\n", .{ ic, id, ic });
    if (e.exceptions) try e.propagate();
    return true;
}

pub fn tryEmitNumPropWrite(e: anytype, base: Json, key: S, val: Json, id: usize) WriteError!bool {
    if (e.has_proxy or !e.isBorrowableWriteBase(base)) return false;
    if (try tryEmitAppendPropInPlace(e, base, key, val, id)) return true;
    var refs: [8]PropRef = undefined;
    var count: usize = 0;
    const is_tree = collectNumPropGets(e, val, &refs, &count);
    const is_plain_num = !is_tree and @import("codegen-native.zig").isProvablyNum(e, val);
    if (!is_tree and !is_plain_num) return false;
    if (is_tree and count == 0) return false;
    const write_ic = e.nextIC("prop_ic_count");
    try e.out.print("{{ if (comptime @hasDecl(Collection, \"setStrNumIC\")", .{});
    if (count > 0) try e.put(" and @hasDecl(Collection, \"getStrNumIC\")");
    try e.out.print(") {{ const ok{d} = pnum{d}: {{ ", .{ id, id });
    for (refs[0..count], 0..) |*r, k| {
        r.ic = e.nextIC("prop_ic_count");
        try e.out.print("const pg{d}_{d}: f64 = Collection.getStrNumIC(", .{ id, k });
        try e.emitBorrowed(r.base);
        try e.out.print(", &prop_ics[{d}]) orelse gw{d}_{d}: {{ const _gv = Collection.getStrBorrowedIC(", .{ r.ic, id, k });
        try e.emitBorrowed(r.base);
        try e.put(", \"");
        try e.escaped(r.key);
        try e.out.print("\", &prop_ics[{d}]); defer _gv.drop(); if (_gv.isNum()) break :gw{d}_{d} _gv.asNum(); break :pnum{d} false; }}; ", .{ r.ic, id, k, id });
    }
    try e.out.print("const nv{d}: f64 = ", .{id});
    if (count > 0) {
        var idx: usize = 0;
        try emitNumPropVal(e, val, id, &idx);
    } else {
        try @import("codegen-native.zig").emitNumExpr(e, val, false);
    }
    try e.out.print("; if (!Collection.setStrNumIC(", .{});
    try e.emitBorrowed(base);
    try e.out.print(", &prop_ics[{d}], nv{d})) Collection.setStrBorrowedIC(", .{ write_ic, id });
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.out.print("\", num(nv{d}), &prop_ics[{d}]); ", .{ id, write_ic });
    try e.out.print("break :pnum{d} true; }}; if (!ok{d}) Collection.setStrBorrowedIC(", .{ id, id });
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.put("\", ");
    try e.emit(val);
    try e.out.print(", &prop_ics[{d}]); }} else {{ Collection.setStrBorrowedIC(", .{write_ic});
    try e.emitBorrowed(base);
    try e.put(", \"");
    try e.escaped(key);
    try e.put("\", ");
    try e.emit(val);
    try e.out.print(", &prop_ics[{d}]); }} }}\n", .{write_ic});
    if (e.exceptions) try e.propagate();
    return true;
}

pub const NumPropMode = enum { f64_val, i32_val, u32_val, boxed_val };

fn emitNumPropFallback(e: anytype, val: Json, mode: NumPropMode) WriteError!void {
    if (mode == .boxed_val) return e.emit(val);
    if (mode == .i32_val) try e.put("NativeMath.i32Of(") else if (mode == .u32_val) try e.put("NativeMath.u32Of(");
    try e.put("V.number(");
    try e.emit(val);
    try e.put(if (mode == .f64_val) ")" else "))");
}

pub fn tryEmitNumPropLocal(e: anytype, val: Json, id: usize, mode: NumPropMode) WriteError!bool {
    if (e.has_proxy) return false;
    if (mode == .boxed_val and (val != .array or val.array.items.len == 0 or is(tag(val), "get"))) return false;
    var refs: [8]PropRef = undefined;
    var count: usize = 0;
    if (!collectNumPropGets(e, val, &refs, &count) or count == 0) return false;
    try e.put("(if (comptime @hasDecl(Collection, \"getStrNumIC\")) ((pnum");
    try e.out.print("{d}: {{ ", .{id});
    for (refs[0..count], 0..) |*r, k| {
        r.ic = e.nextIC("prop_ic_count");
        try e.out.print("const pg{d}_{d}: f64 = Collection.getStrNumIC(", .{ id, k });
        try e.emitBorrowed(r.base);
        try e.out.print(", &prop_ics[{d}]) orelse gw{d}_{d}: {{ const _gv = Collection.getStrBorrowedIC(", .{ r.ic, id, k });
        try e.emitBorrowed(r.base);
        try e.put(", \"");
        try e.escaped(r.key);
        try e.out.print("\", &prop_ics[{d}]); defer _gv.drop(); if (_gv.isNum()) break :gw{d}_{d} _gv.asNum(); break :pnum{d} null; }}; ", .{ r.ic, id, k, id });
    }
    var idx: usize = 0;
    try e.out.print("break :pnum{d} ", .{id});
    if (mode == .i32_val) try e.put("NativeMath.i32Of(") else if (mode == .u32_val) try e.put("NativeMath.u32Of(") else if (mode == .boxed_val) try e.put("num(");
    try emitNumPropVal(e, val, id, &idx);
    if (mode != .f64_val) try e.put(")");
    try e.put("; }) orelse ");
    try emitNumPropFallback(e, val, mode);
    try e.put(") else ");
    try emitNumPropFallback(e, val, mode);
    try e.put(")");
    return true;
}

fn boolLitOf(n: Json) ?bool {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "bool") or at(n, 1) != .bool) return null;
    return at(n, 1).bool;
}

pub fn tryEmitDefineValueFast(e: anytype, args: []const Json) WriteError!bool {
    if (e.has_proxy or args.len != 4 or args[0] != .string or !is(args[0].string, "object_defineProperty")) return false;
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
        if (kn != .array or kn.array.items.len != 2 or !is(tag(kn), "str") or at(kn, 1) != .string) return false;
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
    try e.out.print("if (comptime @hasDecl(ObjectExtra, \"defineValueFast\")) {{ break :dp{d} ObjectExtra.defineValueFast(_dt{d}, _dk{d}, _dv{d}, {}, {}, {}); }} ", .{ id, id, id, id, enum_b, writ_b, conf_b });
    try e.out.print("else {{ break :dp{d} Builtins.call(\"object_defineProperty\", &.{{ _dt{d}.read(), _dk{d}.read(), Collection.make(false, &.{{ strLit(\"value\"), _dv{d}.read()", .{ id, id, id, id });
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
