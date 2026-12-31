// Zero-IC fast method emission for string/regex/array hot paths.
const std = @import("std");
const Json = std.json.Value;
const S = []const u8;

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
