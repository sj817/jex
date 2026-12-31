const std = @import("std");
const native_fn = @import("codegen-native-fn.zig");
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

pub fn emitRegexAot(out: *std.Io.Writer, ir: Json) WriteError!void {
    if (ir.object.get("regexAotZig")) |v| {
        if (v == .string and v.string.len > 0) {
            try out.writeByte('\n');
            try out.writeAll(v.string);
            return;
        }
    }
    try out.writeAll("\npub const RegexAotResult = enum { matched, missed, fallback_utf8 };\n");
    try out.writeAll("pub fn jex_re_aot_dispatch(_: usize, _: []const u8, _: usize, _: bool, _: []isize) RegexAotResult { return .fallback_utf8; }\n");
    try out.writeAll("pub const JexReAotFastFn = *const fn ([]const u8, *[32]isize) i32;\n");
    try out.writeAll("pub fn jex_re_aot_lookup(_: []const u8, _: []const u8) ?JexReAotFastFn { return null; }\n");
}

pub fn emitLazyGlobals(emitter: anytype, ir: Json) WriteError!void {
    const items: []const Json = if (ir.object.get("lazyJson")) |v| v.array.items else &.{};
    if (items.len == 0) {
        return emitter.put("fn initLazyGlobal(_: usize) ?*V { return null; }\n");
    }
    try emitter.put("fn initLazyGlobal(i: usize) ?*V {\n    @branchHint(.cold);\n    const raw: []const u8 = switch (i) {\n");
    for (items) |entry| {
        try emitter.out.print("        {d} => \"", .{at(entry, 0).integer});
        try emitter.escaped(at(entry, 1).string);
        try emitter.put("\",\n");
    }
    try emitter.put("        else => return null,\n    };\n    globals[i] = JsonBuiltin.parseStatic(raw);\n    return &globals[i].?;\n}\n");
}

pub fn needsFlowObj(items: []const Json) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len == 0) continue;
        if (item.array.items[0] == .string) {
            const op = item.array.items[0].string;
            if (is(op, "stop") or is(op, "next") or is(op, "labeled") or is(op, "switch") or is(op, "try") or is(op, "tryDispose") or is(op, "throw")) {
                return true;
            }
            if (is(op, "do") and item.array.items.len >= 3 and native_fn.definitelyReturns(at(item, 2))) {
                return true;
            }
        }
        if (needsFlowObj(item.array.items[1..])) return true;
    }
    return false;
}

pub fn hasAnyOp(items: []const Json, ops_list: []const S) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len == 0) continue;
        if (item.array.items[0] == .string) {
            const op = item.array.items[0].string;
            for (ops_list) |want| {
                if (is(op, want)) return true;
            }
        }
        if (hasAnyOp(item.array.items, ops_list)) return true;
    }
    return false;
}

pub fn tryEmitFlowOp(e: anytype, op: S, args: []const Json) WriteError!bool {
    inline for (.{
        .{ "typeof", "Flow.typeName(" },                   .{ "void", "Flow.ignore(" },
        .{ "errorObject", "Flow.makeError(" },             .{ "isError", "Flow.isError(" },
        .{ "isDomException", "Flow.isDomException(" },     .{ "isEventTarget", "Flow.isEventTarget(" },
        .{ "isObjectInstance", "Flow.isObjectInstance(" }, .{ "isBuffer", "Flow.isBufferInstance(" },
        .{ "isTextEncoder", "Flow.isTextCodec(true," },    .{ "isTextDecoder", "Flow.isTextCodec(false," },
        .{ "isEvent", "Flow.isEvent(false," },             .{ "isCustomEvent", "Flow.isEvent(true," },
        .{ "isBlob", "Flow.isBlob(false," },               .{ "isFile", "Flow.isBlob(true," },
        .{ "isCryptoKey", "Flow.isCryptoKey(" },
    }) |p| if (is(op, p[0])) {
        try e.put(p[1]);
        try e.emit(args[0]);
        try e.put(")");
        return true;
    };
    inline for (.{
        .{ "isKind", "Flow.isKind" },     .{ "isTypedArray", "Flow.isTypedArray" },
        .{ "isStream", "Flow.isStream" }, .{ "isWebStream", "Flow.isWebStream" },
    }) |p| if (is(op, p[0])) {
        try e.out.print("{s}(.{s},", .{ p[1], args[0].string });
        try e.emit(args[1]);
        try e.put(")");
        return true;
    };
    if (is(op, "isErrorNamed") or is(op, "isTagged")) {
        try e.out.print("{s}(\"{s}\",", .{ if (is(op, "isTagged")) "Flow.isTagged" else "ErrorExtra.isErrorNamed", args[0].string });
        try e.emit(args[1]);
        try e.put(")");
        return true;
    }
    return false;
}

pub fn emitFnMeta(emitter: anytype, ir: Json) WriteError!void {
    if (!emitter.exceptions) return;
    try emitter.put("\nconst fn_meta = [_]CallStack.Meta{\n");
    if (ir.object.get("fnMeta")) |meta_v| for (meta_v.array.items) |m| {
        try emitter.put("    .{ .name = \"");
        try emitter.escaped(at(m, 0).string);
        try emitter.put("\", .file = \"");
        try emitter.escaped(at(m, 1).string);
        try emitter.out.print("\", .line = {d} }},\n", .{at(m, 2).integer});
    };
    try emitter.put("};\n");
}

fn isLiteralNode(n: Json) bool {
    if (n != .array or n.array.items.len == 0 or n.array.items[0] != .string) return false;
    const op = tag(n);
    return is(op, "str") or is(op, "num") or is(op, "special") or is(op, "bool") or is(op, "null") or is(op, "undefined");
}

pub fn tryEmitBorrowedExpr(e: anytype, op: S, args: []const Json, id: usize) WriteError!bool {
    if (is(op, "typeof") and args.len == 1 and e.isBorrowable(args[0])) {
        try e.put("Flow.typeNameBorrowed(");
        try e.emitBorrowed(args[0]);
        try e.put(")");
        return true;
    }
    if (is(op, "!") and args.len == 1 and e.isBorrowable(args[0])) {
        try e.put("boolean(!V.truthy(");
        try e.emitBorrowed(args[0]);
        try e.put("))");
        return true;
    }
    if ((is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=")) and args.len == 2) {
        if (e.isBorrowable(args[0]) and e.isBorrowable(args[1])) {
            try e.put("boolean(");
            try e.emitEqPrefix(op);
            try e.emitBorrowed(args[0]);
            try e.put(", ");
            try e.emitBorrowed(args[1]);
            try e.put("))");
            return true;
        }
        if (e.isHeapBorrowable(args[1]) or isLiteralNode(args[1])) {
            try e.out.print("eq{d}: {{ const _e{d}: V = ", .{ id, id });
            try e.emit(args[0]);
            try e.out.print("; defer _e{d}.drop(); break :eq{d} boolean(", .{ id, id });
            try e.emitEqPrefix(op);
            try e.out.print("_e{d}, ", .{id});
            try e.emitBorrowed(args[1]);
            try e.put(")); }");
            return true;
        }
    }
    return false;
}

pub fn lookupClassCapHint(hints: []const Json, slot: i64) ?i64 {
    for (hints) |entry| {
        if (entry == .array and entry.array.items.len >= 2 and entry.array.items[0].integer == slot) {
            const cap = entry.array.items[1].integer;
            if (cap > 0 and cap <= 16) return cap;
        }
    }
    return null;
}
