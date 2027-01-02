const std = @import("std");
const ops = @import("codegen-ops.zig");
const Json = std.json.Value;
const S = []const u8;
const WriteError = std.Io.Writer.Error;

const max_cases = 256;

const Mode = enum { str_swar, int_i32 };

const CaseInfo = struct {
    arm: usize,
    str_val: S = "",
    swar_key: u64 = 0,
    int_val: i32 = 0,
};

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn tag(n: Json) S {
    return at(n, 0).string;
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

fn isEmptyBlock(n: Json) bool {
    return n == .array and n.array.items.len == 1 and is(tag(n), "block");
}

fn definitelyTerminates(n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "stop") or is(op, "next") or is(op, "return") or is(op, "throw")) return true;
    if (is(op, "block")) {
        for (args) |stmt| {
            if (definitelyTerminates(stmt)) return true;
        }
        return false;
    }
    if (is(op, "if") and args.len == 3) {
        return definitelyTerminates(args[1]) and definitelyTerminates(args[2]);
    }
    return false;
}

fn isAsciiStr(s: S) bool {
    for (s) |b| {
        if (b >= 0x80) return false;
    }
    return true;
}

pub fn swarKey(s: S) u64 {
    const len_u64: u64 = @intCast(@min(s.len, 0xFF));
    if (s.len <= 7) {
        var lo: u64 = 0;
        for (0..s.len) |k| {
            lo |= @as(u64, s[k]) << @intCast(k * 8);
        }
        return (len_u64 << 56) | lo;
    }
    var f4: u64 = 0;
    var l4: u64 = 0;
    for (0..4) |k| {
        f4 |= @as(u64, s[k]) << @intCast(k * 8);
        l4 |= @as(u64, s[s.len - 4 + k]) << @intCast(k * 8);
    }
    return (len_u64 << 56) | (f4 ^ (l4 << 24));
}

fn intLitI32(n: Json) ?i32 {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "num")) return null;
    const payload = at(n, 1);
    if (payload == .integer) {
        const v = payload.integer;
        if (v < std.math.minInt(i32) or v > std.math.maxInt(i32)) return null;
        return @intCast(v);
    }
    if (payload == .float) {
        const f = payload.float;
        if (!std.math.isFinite(f) or @trunc(f) != f) return null;
        if (f < -2147483648.0 or f > 2147483647.0) return null;
        return @intFromFloat(f);
    }
    return null;
}

fn strLitAscii(n: Json) ?S {
    if (n != .array or n.array.items.len != 2 or !is(tag(n), "str")) return null;
    if (at(n, 1) != .string) return null;
    const s = at(n, 1).string;
    if (s.len > 254 or !isAsciiStr(s)) return null;
    return s;
}

pub fn tryEmitFastSwitch(e: anytype, args: []const Json, id: usize) WriteError!bool {
    if (args.len < 4 or args.len - 1 > max_cases) return false;
    const items = args[1..];
    var groups: [max_cases]Json = undefined;
    var group_count: usize = 0;
    var case_arm: [max_cases]usize = undefined;
    var arm_start: usize = 0;

    for (items, 0..) |item, i| {
        const body = at(item, 2);
        case_arm[i] = group_count;
        if (!isEmptyBlock(body)) {
            groups[group_count] = body;
            group_count += 1;
            arm_start = i + 1;
        }
    }
    if (arm_start < items.len) {
        groups[group_count] = at(items[items.len - 1], 2);
        group_count += 1;
    }

    var all_terminate = true;
    for (0..group_count) |g| {
        if (g + 1 < group_count and !definitelyTerminates(groups[g])) {
            all_terminate = false;
            break;
        }
    }

    var mode: ?Mode = null;
    var cases: [max_cases]CaseInfo = undefined;
    var case_count: usize = 0;
    var default_arm: usize = group_count;

    for (items, 0..) |item, i| {
        const cond = at(item, 1);
        if (is(tag(cond), "none")) {
            default_arm = case_arm[i];
            continue;
        }
        if (strLitAscii(cond)) |s| {
            if (mode == .int_i32) return false;
            mode = .str_swar;
            const key = swarKey(s);
            for (cases[0..case_count]) |prev| {
                if (prev.swar_key == key) return false;
            }
            cases[case_count] = .{ .arm = case_arm[i], .str_val = s, .swar_key = key };
            case_count += 1;
            continue;
        }
        if (intLitI32(cond)) |iv| {
            if (mode == .str_swar) return false;
            mode = .int_i32;
            for (cases[0..case_count]) |prev| {
                if (prev.int_val == iv) return false;
            }
            cases[case_count] = .{ .arm = case_arm[i], .int_val = iv };
            case_count += 1;
            continue;
        }
        return false;
    }

    if (mode == null or case_count < 3) return false;

    try e.put("{\n");
    const sel_n = args[0];
    const raw_sel = !e.has_proxy and !e.has_accessors and !e.async_mode and
        sel_n == .array and sel_n.array.items.len == 3 and is(tag(sel_n), "get") and
        at(sel_n, 2) == .array and at(sel_n, 2).array.items.len == 2 and is(tag(at(sel_n, 2)), "str") and
        !is(at(at(sel_n, 2), 1).string, "length") and ops.isBorrowableGetBase(e, at(sel_n, 1), at(sel_n, 2));
    if (raw_sel) {
        const ic = e.nextIC("prop_ic_count");
        const key = at(at(sel_n, 2), 1).string;
        try e.out.print("const case{d}: usize = sblk{d}: {{\nconst _spb{d} = ", .{ id, id, id });
        try e.emitBorrowed(at(sel_n, 1));
        try e.out.print(";\nif (comptime @hasDecl(Collection, \"getStrSlotRawIC\")) {{\n", .{});
        try e.out.print("if (Collection.getStrSlotRawIC(_spb{d}, \"", .{id});
        try e.escaped(key);
        try e.out.print("\", &prop_ics[{d}])) |selector{d}| {{\n", .{ ic, id });
        if (mode.? == .str_swar) {
            try emitStrSwarDispatch(e, cases[0..case_count], default_arm, id);
        } else {
            try emitIntI32Dispatch(e, cases[0..case_count], default_arm, id);
        }
        try e.out.print("break :sblk{d} case{d};\n}}\n}}\n", .{ id, id });
        try e.out.print(
            "const selector{d}: V = " ++
                "Collection.getStrBorrowedIC(_spb{d}, \"",
            .{ id, id },
        );
        try e.escaped(key);
        try e.out.print("\", &prop_ics[{d}]);\ndefer selector{d}.drop();\n", .{ ic, id });
        if (mode.? == .str_swar) {
            try emitStrSwarDispatch(e, cases[0..case_count], default_arm, id);
        } else {
            try emitIntI32Dispatch(e, cases[0..case_count], default_arm, id);
        }
        try e.out.print("break :sblk{d} case{d};\n}};\n", .{ id, id });
    } else {
        try e.out.print("const selector{d}: V = ", .{id});
        try e.emit(sel_n);
        try e.out.print(";\ndefer selector{d}.drop();\n", .{id});
        if (mode.? == .str_swar) {
            try emitStrSwarDispatch(e, cases[0..case_count], default_arm, id);
        } else {
            try emitIntI32Dispatch(e, cases[0..case_count], default_arm, id);
        }
    }
    const previous = try e.beginZone();
    if (all_terminate) {
        try e.out.print("switch (case{d}) {{\n", .{id});
        for (0..group_count) |g| {
            try e.out.print("{d} => {{\n", .{g});
            try e.emit(groups[g]);
            try e.put("},\n");
        }
        try e.put("else => {},\n}\n");
    } else {
        for (0..group_count) |g| {
            if (g == 0) {
                try e.out.print("if (case{d} <= {d}) {{\n", .{ id, g });
            } else {
                try e.out.print(
                    "if (case{d} <= {d} and flow.kind == .normal) {{\n",
                    .{ id, g },
                );
            }
            try e.emit(groups[g]);
            try e.put("}\n");
        }
    }
    try e.endZone(previous);
    try e.put("if(flow.kind==.stop and flow.label==0)flow.kind=.normal;\n");
    try e.propagate();
    try e.put("}\n");
    return true;
}

fn emitStrSwarDispatch(e: anytype, cases: []const CaseInfo, default_arm: usize, id: usize) WriteError!void {
    try e.out.print("const case{d}:usize = if (selector{d}.isStr()) sw{d}: {{\n", .{ id, id, id });
    try e.out.print("const _sb{d} = selector{d}.asStr().bytes;\n", .{ id, id });
    try e.out.print("if (_sb{d}.len > 254) break :sw{d} {d};\n", .{ id, id, default_arm });
    try e.out.print("const _sl{d}: usize = _sb{d}.len;\n", .{ id, id });
    try e.out.print("const _sk{d}: u64 = if (_sl{d} <= 7) pk{d}: {{\n", .{ id, id, id });
    try e.out.print("var _lo{d}: u64 = 0;\n", .{id});
    try e.out.print(
        "for (0.._sl{d}) |_k{d}| _lo{d} |= @as(u64, _sb{d}[_k{d}]) << @intCast(_k{d} * 8);\n",
        .{ id, id, id, id, id, id },
    );
    try e.out.print("break :pk{d} (@as(u64, _sl{d}) << 56) | _lo{d};\n", .{ id, id, id });
    try e.out.print("}} else pk{d}: {{\n", .{id});
    try e.out.print("const _f4{d}: u64 = std.mem.readInt(u32, _sb{d}[0..4], .little);\n", .{ id, id });
    try e.out.print(
        "const _l4{d}: u64 = std.mem.readInt(u32, _sb{d}[_sl{d} - 4 ..][0..4], .little);\n",
        .{ id, id, id },
    );
    try e.out.print(
        "break :pk{d} (@as(u64, _sl{d}) << 56) | (_f4{d} ^ (_l4{d} << 24));\n",
        .{ id, id, id, id },
    );
    try e.out.print("}};\nbreak :sw{d} switch (_sk{d}) {{\n", .{ id, id });
    for (cases) |c| {
        if (c.str_val.len <= 7) {
            try e.out.print("0x{x} => {d},\n", .{ c.swar_key, c.arm });
        } else {
            try e.out.print("0x{x} => if (std.mem.eql(u8, _sb{d}, \"", .{ c.swar_key, id });
            try e.escaped(c.str_val);
            try e.out.print("\")) {d} else {d},\n", .{ c.arm, default_arm });
        }
    }
    try e.out.print("else => {d},\n}};\n}} else {d};\n", .{ default_arm, default_arm });
}

fn emitIntI32Dispatch(e: anytype, cases: []const CaseInfo, default_arm: usize, id: usize) WriteError!void {
    try e.out.print("const case{d}:usize = if (selector{d}.isNum()) sw{d}: {{\n", .{ id, id, id });
    try e.out.print("const _sf{d} = selector{d}.asNum();\n", .{ id, id });
    try e.out.print(
        "if (!std.math.isFinite(_sf{d}) or @trunc(_sf{d}) != _sf{d}) {{\n",
        .{ id, id, id },
    );
    try e.out.print("    break :sw{d} {d};\n}}\n", .{ id, default_arm });
    try e.out.print(
        "if (_sf{d} < -2147483648.0 or _sf{d} > 2147483647.0) {{\n",
        .{ id, id },
    );
    try e.out.print("    break :sw{d} {d};\n}}\n", .{ id, default_arm });
    try e.out.print("const _si{d}: i32 = @intFromFloat(_sf{d});\n", .{ id, id });
    try e.out.print("break :sw{d} switch (_si{d}) {{\n", .{ id, id });
    for (cases) |c| {
        try e.out.print("{d} => {d},\n", .{ c.int_val, c.arm });
    }
    try e.out.print("else => {d},\n}};\n}} else {d};\n", .{ default_arm, default_arm });
}

pub fn emitEach(e: anytype, args: []const Json, id: usize) WriteError!void {
    const has_lbl = args.len >= 4 and args[args.len - 1] == .array and
        is(tag(args[args.len - 1]), "loopLabels");
    const labels: []const Json = if (has_lbl)
        args[args.len - 1].array.items[1..]
    else
        &.{};
    const slot = args[0].integer;
    try e.out.print("{{ const fsrc{d}:V=", .{id});
    try e.emit(args[1]);
    try e.out.print("; defer fsrc{d}.drop();\n", .{id});
    try e.out.print(
        "if (fsrc{d}.isCol() and fsrc{d}.asCol().kind == .array and fsrc{d}.asCol().props == null) {{\n",
        .{ id, id, id },
    );
    try e.out.print("const fcol{d} = fsrc{d}.asCol();\n", .{ id, id });
    try e.out.print("var fi{d}: usize = 0;\n", .{id});
    try e.out.print("while (fi{d} < fcol{d}.items.len) : (fi{d} += 1) {{\n", .{ id, id, id });
    try e.out.print("vars[{d}] = fcol{d}.items[fi{d}].read();\n", .{ slot, id, id });
    try e.out.print("defer V.replace(&vars[{d}], .undef);\n", .{slot});
    try e.loopBody(args[2], labels);
    try e.put("}\n} else {\n");
    try e.out.print("var iter{d} = Iterator.initBorrowed(fsrc{d});\n", .{ id, id });
    try e.out.print("defer iter{d}.deinit();\n", .{id});
    try e.out.print("while (iter{d}.next()) |element{d}| {{\n", .{ id, id });
    try e.out.print("vars[{d}] = element{d};\n", .{ slot, id });
    try e.out.print("defer V.replace(&vars[{d}], .undef);\n", .{slot});
    try e.loopBody(args[2], labels);
    try e.put("}\n}\n}\n");
    if (e.control) try e.propagate();
}
