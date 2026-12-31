// Shared Emitter predicates for throwing, loop control, and borrowability analysis.
const std = @import("std");
const native = @import("codegen-native.zig");
const native_fn = @import("codegen-native-fn.zig");
const ops = @import("codegen-ops.zig");
const async_gen = @import("codegen-async.zig");
const WriteError = std.Io.Writer.Error;
const Json = std.json.Value;
const S = []const u8;

fn at(n: Json, i: usize) Json {
    return n.array.items[i];
}

fn tag(n: Json) S {
    return at(n, 0).string;
}

fn is(a: S, b: S) bool {
    return std.mem.eql(u8, a, b);
}

pub fn canThrow(op: S) bool {
    return is(op, "invoke") or is(op, "method") or is(op, "call") or is(op, "builtin") or is(op, "in") or is(op, "delete") or is(op, "hasPriv") or is(op, "getPriv") or is(op, "stepPriv") or is(op, "callPriv") or is(op, "classExpr") or is(op, "classExprError");
}

pub fn isPackable(op: S) bool {
    return is(op, "invoke") or is(op, "method") or is(op, "call") or is(op, "builtin") or is(op, "callPriv") or is(op, "log") or is(op, "math") or is(op, "isArray") or is(op, "array") or is(op, "object");
}

pub fn isArithOrRel(op: S) bool {
    return is(op, "+") or is(op, "-") or is(op, "*") or is(op, "/") or is(op, "%") or is(op, "**") or is(op, "&") or is(op, "|") or is(op, "^") or is(op, "<<") or is(op, ">>") or is(op, ">>>") or is(op, "<") or is(op, "<=") or is(op, ">") or is(op, ">=");
}

pub fn isEqOp(op: S) bool {
    return is(op, "===") or is(op, "!==") or is(op, "==") or is(op, "!=");
}

pub fn isOwnedBinary(op: S) bool {
    return isEqOp(op) or is(op, "in") or is(op, "delete") or is(op, "get") or is(op, "write") or is(op, "instance") or isArithOrRel(op);
}

pub fn hasDynamicObjKey(op: S, args: []const Json) bool {
    if (!is(op, "object")) return false;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (args[i] == .array and is(tag(args[i]), "spread")) continue;
        if (args[i] != .array or !is(tag(args[i]), "str")) return true;
        i += 1;
    }
    return false;
}

pub fn canThrowOp(self: anytype, op: S) bool {
    if (canThrow(op)) return true;
    if (self.has_accessors and (is(op, "get") or is(op, "stepField"))) return true;
    if (self.has_proxy and (is(op, "get") or is(op, "stepField") or is(op, "isArray") or is(op, "object") or is(op, "array") or is(op, "omit") or is(op, "asArray"))) return true;
    if (self.has_bigint and (isArithOrRel(op) or is(op, "neg") or is(op, "pos") or is(op, "~"))) return true;
    return self.has_symbol and (is(op, "+") or is(op, "object"));
}

pub fn isNoThrowCall(self: anytype, n: Json) bool {
    if (self.async_mode or !is(tag(n), "call") or n.array.items.len < 2 or at(n, 1) != .integer) return false;
    if (!self.isNoThrowFn(@intCast(at(n, 1).integer))) return false;
    for (n.array.items[2..]) |a| {
        if (a == .array and a.array.items.len > 0 and is(tag(a), "spread")) return false;
    }
    return true;
}

pub fn canThrowNode(self: anytype, n: Json) bool {
    if (!self.async_mode and (native.isProvablyNum(self, n) or native.isProvablyBool(self, n))) return false;
    return !isNoThrowCall(self, n) and canThrowOp(self, tag(n));
}

pub fn containsThrowing(self: anytype, items: []const Json) bool {
    for (items) |item| {
        if (item != .array) continue;
        if (!self.async_mode and (native.isProvablyNum(self, item) or native.isProvablyBool(self, item))) {
            continue;
        }
        const op = tag(item);
        const self_throws = !isNoThrowCall(self, item) and (canThrowOp(self, op) or is(op, "write") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn"));
        if (self_throws or containsThrowing(self, item.array.items[1..])) return true;
    }
    return false;
}

pub fn hasLoopControl(self: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    if (is(op, "stop") or is(op, "next") or is(op, "return") or is(op, "throw") or is(op, "try") or is(op, "tryDispose")) return true;
    if (self.exceptions) {
        if (!self.async_mode and native_fn.isNumArrOp(self, op, n.array.items[1..])) {
            const start: usize = if (is(op, "method")) 3 else 2;
            for (n.array.items[start..]) |ch| {
                if (hasLoopControl(self, ch)) return true;
            }
            return false;
        }
        if (canThrowNode(self, n)) return true;
        if (is(op, "write") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn")) {
            return true;
        }
    }
    for (n.array.items[1..]) |ch| {
        if (hasLoopControl(self, ch)) return true;
    }
    return false;
}

pub fn isBorrowable(self: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    if (is(op, "local")) {
        const s: usize = @intCast(at(n, 1).integer);
        return !self.isBit32Slot(s) and !self.isNumArrSlot(s);
    }
    if (is(op, "env") or is(op, "global") or is(op, "receiver") or is(op, "str") or is(op, "num") or is(op, "special") or is(op, "bool") or is(op, "null") or is(op, "undefined")) {
        return true;
    }
    return is(op, "typeof") and n.array.items.len == 2 and isBorrowable(self, at(n, 1));
}

pub fn isHeapBorrowable(self: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    if (is(op, "local")) {
        const s: usize = @intCast(at(n, 1).integer);
        return !self.isNumSlot(s) and !self.isBoolSlot(s) and !self.isPrimSlot(s) and !self.isNumArrSlot(s);
    }
    return is(op, "env") or is(op, "global") or is(op, "receiver") or (is(op, "typeof") and n.array.items.len == 2 and isBorrowable(self, at(n, 1)));
}

pub fn isBorrowableWriteBase(self: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    if (is(op, "local")) {
        const s: usize = @intCast(at(n, 1).integer);
        return !self.isNumSlot(s) and !self.isBoolSlot(s) and !self.isNumArrSlot(s);
    }
    return is(op, "env") or is(op, "receiver") or (is(op, "global") and !self.has_accessors and !self.has_proxy);
}

pub fn isSimpleNonMutating(self: anytype, n: Json) bool {
    if (isBorrowable(self, n)) return true;
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "typeof") or is(op, "!") or is(op, "void")) {
        return args.len == 1 and isSimpleNonMutating(self, args[0]);
    }
    if (is(op, "neg") or is(op, "pos") or is(op, "~"))
        return args.len == 1 and (!self.has_bigint or native.isProvablyNum(self, n)) and isSimpleNonMutating(self, args[0]);
    if (isEqOp(op)) {
        return args.len == 2 and isSimpleNonMutating(self, args[0]) and isSimpleNonMutating(self, args[1]);
    }
    if (isArithOrRel(op)) {
        const safe = (!self.has_bigint and (!self.has_symbol or !is(op, "+"))) or native.isProvablyNum(self, n) or native.isProvablyBool(self, n);
        return args.len == 2 and safe and isSimpleNonMutating(self, args[0]) and isSimpleNonMutating(self, args[1]);
    }
    if (is(op, "?:")) {
        return args.len == 3 and isSimpleNonMutating(self, args[0]) and isSimpleNonMutating(self, args[1]) and isSimpleNonMutating(self, args[2]);
    }
    if (is(op, "lazy")) {
        return args.len == 3 and isSimpleNonMutating(self, args[1]) and isSimpleNonMutating(self, args[2]);
    }
    if ((is(op, "closure") or is(op, "named") or is(op, "selfClosure")) and args.len >= 2) {
        for (args[2..]) |a| {
            if (!isSimpleNonMutating(self, a)) return false;
        }
        return true;
    }
    if (is(op, "array") and !self.has_proxy) {
        for (args) |a| {
            if ((a == .array and is(tag(a), "spread")) or !isSimpleNonMutating(self, a)) {
                return false;
            }
        }
        return true;
    }
    if (is(op, "object") and !self.has_proxy and !self.has_symbol) {
        var i: usize = 0;
        while (i + 1 < args.len) : (i += 2) {
            if (args[i] != .array or !is(tag(args[i]), "str")) return false;
            const k = at(args[i], 1).string;
            if ((k.len > 0 and k[0] == 0) or !isSimpleNonMutating(self, args[i + 1])) {
                return false;
            }
        }
        return i == args.len;
    }
    return false;
}

fn isPureBreakBody(self: anytype, n: Json) bool {
    if (n != .array or n.array.items.len == 0) return false;
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "stop")) return args.len == 0 or (args[0] == .integer and args[0].integer == 0);
    if (is(op, "next") or is(op, "return") or is(op, "throw") or is(op, "try") or is(op, "tryDispose") or is(op, "while") or is(op, "do") or is(op, "each") or is(op, "switch") or is(op, "labeled")) return false;
    if (self.exceptions and (canThrowNode(self, n) or is(op, "write") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn"))) return false;
    for (args) |ch| {
        if (ch == .array and !isPureBreakBody(self, ch)) return false;
    }
    return true;
}

const str_chain = @import("codegen-str-chain.zig");
const xmm_acc = @import("codegen-xmm-acc.zig");
const aot_re = @import("codegen-aot-re.zig");

pub const isKnownNumLocal = str_chain.isKnownNumLocal;

pub fn emitPureBreakBody(self: anytype, n: Json) WriteError!void {
    const op = tag(n);
    const args = n.array.items[1..];
    if (is(op, "stop")) return self.put("break;\n");
    if (is(op, "block")) {
        const brw = @import("codegen-borrow.zig");
        try self.put("{\n");
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            if (comptime @hasDecl(aot_re, "tryEmitSraRegexPair")) {
                if (try aot_re.tryEmitSraRegexPair(self, args, i)) {
                    i += 1;
                    continue;
                }
            }
            if (try str_chain.tryEmitFusedConcatPair(self, args, i) or try str_chain.tryEmitSliceLenFold(self, args, i)) {
                i += 1;
            } else if (brw.canBorrowArrElemInit(self, args, i)) {
                if (try brw.tryEmitHoistBorrowTail(self, args[i..], true)) break;
                self.serial += 1;
                try brw.emitBorrowArrElemInit(self, args[i], self.serial);
            } else if (!try brw.tryEmitFastSetArrElem(self, args[i])) try emitPureBreakBody(self, args[i]);
        }
        return self.put("}\n");
    }
    if (is(op, "if")) {
        const prev = str_chain.saveKnownNumMask();
        try self.put("if (");
        try str_chain.emitCondFast(self, args[0]);
        try self.put(") ");
        str_chain.markCondNumLocal(self, args[0], args[1]);
        try emitPureBreakBody(self, args[1]);
        str_chain.restoreKnownNumMask(prev);
        if (args.len == 3) {
            try self.put("else ");
            try emitPureBreakBody(self, args[2]);
        }
        return;
    }
    return self.emit(n);
}

pub fn emitControl(self: anytype, op: S, args: []const Json, id: usize) WriteError!bool {
    if (self.async_mode and try async_gen.emitAsyncStmt(self, op, args)) return true;
    if (is(op, "try")) {
        self.typeof_slots = @splat(null);
        try self.region(args[0]);
        if (!is(tag(args[1]), "none")) {
            try self.put("if(!process_exiting and pending!=null){\n");
            try self.region(args[1]);
            try self.put("}\n");
        }
        if (!is(tag(args[2]), "none")) {
            try self.out.print("if(!process_exiting){{\nconst prior{d}=flow.pause();\n", .{id});
            try self.region(args[2]);
            try self.out.print("flow.restore(prior{d});\n}}\n", .{id});
        }
        try self.propagate();
    } else if (is(op, "tryDispose")) {
        try self.region(args[1]);
        try self.out.print("if(!process_exiting){{\nconst prior{d}=flow.pause();\n{{ const dv{d}:V=", .{ id, id });
        try self.emit(args[0]);
        try self.out.print("; defer dv{d}.drop(); Es2025Disposable.disposeSync(dv{d}); }}\nif(!process_exiting and pending!=null and prior{d}.saved!=null){{ const de{d}=Flow.caught(); pending=Es2025Disposable.combineSuppressed(de{d},prior{d}.saved.?); var p{d}=prior{d}; p{d}.saved=null; flow.restore(p{d}); }} else {{ flow.restore(prior{d}); }}\n}}\n", .{ id, id, id, id, id, id, id, id, id, id, id });
        try self.propagate();
    } else if (is(op, "labeled")) {
        try self.region(args[1]);
        try self.out.print("if(flow.kind==.stop and flow.label=={d}){{flow.kind=.normal;flow.label=0;}}\n", .{args[0].integer});
        try self.propagate();
    } else if (is(op, "switch")) {
        try ops.selection(self, args, id);
    } else if (is(op, "caught")) {
        try self.put("Flow.caught()");
    } else if (is(op, "stop") or is(op, "next")) {
        try self.out.print("flow.kind=.{s}; flow.label={d};\n", .{ op, if (args.len > 0) args[0].integer else 0 });
        try self.propagate();
    } else if (is(op, "throw")) {
        try self.put("pending=");
        try self.emit(args[0]);
        try self.put(";\n");
        try self.propagate();
    } else if (is(op, "each")) {
        const has_lbl = args.len >= 4 and args[args.len - 1] == .array and is(tag(args[args.len - 1]), "loopLabels");
        const labels: []const Json = if (has_lbl) args[args.len - 1].array.items[1..] else &.{};
        const slot = args[0].integer;
        try self.out.print("{{ var iter{d}=Iterator.init(", .{id});
        try self.emit(args[1]);
        try self.out.print("); defer iter{d}.deinit(); while(iter{d}.next())|element{d}|{{ vars[{d}]=element{d}; defer vars[{d}].drop();\n", .{ id, id, id, slot, id, slot });
        try self.loopBody(args[2], labels);
        try self.put("} }\n");
        if (self.control) try self.propagate();
    } else if (is(op, "block")) {
        try self.put("{\n");
        _ = try @import("codegen-borrow.zig").emitStmtList(self, args, true);
        try self.put("}\n");
    } else if (is(op, "discard")) {
        if (!self.async_mode and try native_fn.tryEmitDiscard(self, args[0])) return true;
        try self.put("V.drop(");
        try self.emit(args[0]);
        try self.put(");\n");
    } else if (is(op, "return") and self.control) {
        try self.put("flow.value=");
        try self.emit(args[0]);
        try self.put(";flow.kind=.returned;\n");
        try self.propagate();
    } else if (is(op, "return")) {
        try self.put("return ");
        try self.emit(args[0]);
        try self.put(";\n");
    } else if (is(op, "while") or is(op, "do")) {
        self.typeof_slots = @splat(null);
        const has_lbl = args.len >= 3 and args[args.len - 1] == .array and is(tag(args[args.len - 1]), "loopLabels");
        const labels: []const Json = if (has_lbl) args[args.len - 1].array.items[1..] else &.{};
        const core_len = if (has_lbl) args.len - 1 else args.len;
        if (is(op, "while") and core_len == 3 and !self.hasLoopControl(args[2]) and (try @import("codegen-simd-mandel.zig").tryEmitMandelLoop(self, args[0], args[1], args[2]) or (!self.hasLoopControl(args[1]) and (try @import("codegen-simd-mandel.zig").tryEmitEmitterWhile(self, args[0], args[1], args[2]) or try native_fn.tryEmitDenseNumArrLoop(self, args[0], args[1], args[2]))))) {
            return true;
        }
        const can_xmm = is(op, "while") and (core_len == 2 or core_len == 3) and !self.async_mode;
        const is_pure = can_xmm and isPureBreakBody(self, args[1]);
        const xmm_slot = if (can_xmm) xmm_acc.findLoopBoxedAccum(self, args[0], args[1], if (core_len == 3) args[2] else null) else null;
        if (xmm_slot) |xs| try xmm_acc.emitPrologueMode(self, xs, !is_pure);
        const mod_h = if (is_pure) xmm_acc.findModHoist(self, args[0], args[1], if (core_len == 3) args[2] else null) else null;
        if (mod_h) |mh| try xmm_acc.emitModHoistPrologue(self, mh);
        const prev_mh = xmm_acc.saveHoist();
        xmm_acc.setHoist(mod_h);
        defer xmm_acc.restoreHoist(prev_mh);
        const prev_xa = xmm_acc.saveActive();
        xmm_acc.setActive(xmm_slot);
        defer xmm_acc.restoreActive(prev_xa);
        try self.put("while(true){\n");
        if (is(op, "while")) {
            try self.put("if(!");
            try str_chain.emitCondFast(self, args[0]);
            try self.put(") break;\n");
        }
        if (is_pure) try emitPureBreakBody(self, args[1]) else try self.loopBody(args[1], labels);
        const dead_tail = !self.control and native_fn.definitelyReturns(args[1]);
        if (mod_h) |mh| {
            if (!dead_tail) try xmm_acc.emitModHoistAdvance(self, mh);
        }
        if (core_len == 3 and !dead_tail) try self.emit(args[2]);
        if (is(op, "do") and !dead_tail) {
            try self.put("if(!");
            try str_chain.emitCondFast(self, args[0]);
            try self.put(") break;\n");
        }
        try self.put("}\n");
        if (xmm_slot) |xs| try xmm_acc.emitEpilogueMode(self, xs, !is_pure);
        if (self.control) try self.propagate();
    } else if (is(op, "if")) {
        const saved_to, const prev_kn = .{ self.typeof_slots, str_chain.saveKnownNumMask() };
        try self.put("if (");
        try str_chain.emitCondFast(self, args[0]);
        try self.put(") ");
        str_chain.markCondNumLocal(self, args[0], args[1]);
        try self.emit(args[1]);
        str_chain.restoreKnownNumMask(prev_kn);
        if (args.len == 3) {
            self.typeof_slots = saved_to;
            try self.put("else ");
            try self.emit(args[2]);
        }
        self.typeof_slots = @splat(null);
    } else return false;
    return true;
}

pub fn needsCallStack(self: anytype, items: []const Json) bool {
    for (items) |item| {
        if (item != .array or item.array.items.len == 0) continue;
        if (!self.async_mode and (native.isProvablyNum(self, item) or native.isProvablyBool(self, item))) {
            continue;
        }
        const op = tag(item);
        const args = item.array.items[1..];
        const self_stack = !isNoThrowCall(self, item) and (is(op, "throw") or is(op, "errorObject") or is(op, "try") or is(op, "tryDispose") or is(op, "caught") or is(op, "class") or is(op, "classError") or is(op, "setPriv") or is(op, "define") or is(op, "defineOwn") or canThrowOp(self, op));
        if (self_stack or needsCallStack(self, args)) return true;
    }
    return false;
}

fn emitTypeofPred(e: anytype, target: Json, type_tag: S) WriteError!void {
    if (is(type_tag, "string") or is(type_tag, "number") or is(type_tag, "boolean") or is(type_tag, "undefined")) {
        try e.emitBorrowed(target);
        return e.put(if (is(type_tag, "string")) ".isStr()" else if (is(type_tag, "number")) ".isNum()" else if (is(type_tag, "boolean")) ".isBool()" else ".isUndef()");
    }
    if (is(type_tag, "bigint") or is(type_tag, "symbol")) {
        try e.out.print("((comptime feat.{s}) and ", .{type_tag});
        try e.emitBorrowed(target);
        try e.put(".isCol() and ");
        try e.emitBorrowed(target);
        return e.out.print(".asCol().kind == .{s})", .{type_tag});
    }
    if (is(type_tag, "function")) {
        try e.put("(");
        try e.emitBorrowed(target);
        try e.put(".isCall() or (");
        try e.emitBorrowed(target);
        try e.put(".isCol() and (");
        try e.emitBorrowed(target);
        try e.put(".asCol().is_class or ((comptime feat.proxy) and ");
        try e.emitBorrowed(target);
        try e.put(".asCol().kind == .proxy and ");
        try e.emitBorrowed(target);
        return e.put(".asCol().data.proxy.?.is_callable))))");
    }
    if (is(type_tag, "object")) {
        try e.put("(");
        try e.emitBorrowed(target);
        try e.put(".isNil() or (");
        try e.emitBorrowed(target);
        try e.put(".isCol() and !");
        try e.emitBorrowed(target);
        try e.put(".asCol().is_class and (!(comptime feat.bigint) or ");
        try e.emitBorrowed(target);
        try e.put(".asCol().kind != .bigint) and (!(comptime feat.symbol) or ");
        try e.emitBorrowed(target);
        try e.put(".asCol().kind != .symbol) and (!(comptime feat.proxy) or ");
        try e.emitBorrowed(target);
        try e.put(".asCol().kind != .proxy or !");
        try e.emitBorrowed(target);
        return e.put(".asCol().data.proxy.?.is_callable)))");
    }
    return e.put("false");
}

fn emitTypeofPredSlot(e: anytype, slot: usize, type_tag: S) WriteError!void {
    if (is(type_tag, "string")) return e.out.print("vars[{d}].isStr()", .{slot});
    if (is(type_tag, "number")) return e.out.print("vars[{d}].isNum()", .{slot});
    if (is(type_tag, "boolean")) return e.out.print("vars[{d}].isBool()", .{slot});
    if (is(type_tag, "undefined")) return e.out.print("vars[{d}].isUndef()", .{slot});
    if (is(type_tag, "bigint")) return e.out.print("((comptime feat.bigint) and vars[{d}].isCol() and vars[{d}].asCol().kind == .bigint)", .{ slot, slot });
    if (is(type_tag, "symbol")) return e.out.print("((comptime feat.symbol) and vars[{d}].isCol() and vars[{d}].asCol().kind == .symbol)", .{ slot, slot });
    if (is(type_tag, "function")) return e.out.print("(vars[{d}].isCall() or (vars[{d}].isCol() and (vars[{d}].asCol().is_class or ((comptime feat.proxy) and vars[{d}].asCol().kind == .proxy and vars[{d}].asCol().data.proxy.?.is_callable))))", .{ slot, slot, slot, slot, slot });
    if (is(type_tag, "object")) return e.out.print("(vars[{d}].isNil() or (vars[{d}].isCol() and !vars[{d}].asCol().is_class and (!(comptime feat.bigint) or vars[{d}].asCol().kind != .bigint) and (!(comptime feat.symbol) or vars[{d}].asCol().kind != .symbol) and (!(comptime feat.proxy) or vars[{d}].asCol().kind != .proxy or !vars[{d}].asCol().data.proxy.?.is_callable)))", .{ slot, slot, slot, slot, slot, slot, slot });
    return e.put("false");
}

fn typeofSlotOf(e: anytype, n: Json) ?usize {
    if (e.async_mode or n != .array or n.array.items.len != 2 or !is(tag(n), "local")) return null;
    const src = e.typeofSrcSlot(@intCast(at(n, 1).integer)) orelse return null;
    if (e.isNumSlot(src) or e.isBoolSlot(src)) return null;
    return src;
}

pub fn tryEmitTypeofCmp(e: anytype, op: S, args: []const Json, wrap_bool: bool) WriteError!bool {
    if (!isEqOp(op) or args.len != 2) return false;
    const is_neg = is(op, "!==") or is(op, "!=");
    const a_str = args[0] == .array and args[0].array.items.len == 2 and is(tag(args[0]), "str") and at(args[0], 1) == .string;
    const b_str = args[1] == .array and args[1].array.items.len == 2 and is(tag(args[1]), "str") and at(args[1], 1) == .string;
    if (!a_str and !b_str) return false;
    const lhs = if (b_str) args[0] else args[1];
    const type_tag: S = if (b_str) at(args[1], 1).string else at(args[0], 1).string;
    const is_to = lhs == .array and lhs.array.items.len == 2 and is(tag(lhs), "typeof");
    const slot_src = if (is_to) null else typeofSlotOf(e, lhs);
    if (!is_to and slot_src == null) return false;
    if (is_to and !e.isBorrowable(at(lhs, 1))) return false;
    if (wrap_bool) try e.put("boolean(");
    if (is_neg) try e.put("(!");
    try e.put("(");
    if (slot_src) |s| try emitTypeofPredSlot(e, s, type_tag) else try emitTypeofPred(e, at(lhs, 1), type_tag);
    try e.put(")");
    if (is_neg) try e.put(")");
    if (wrap_bool) try e.put(")");
    return true;
}

pub fn emitCheckedPrefix(e: anytype) WriteError!void {
    if (e.exceptions) try e.put("(Flow.checked(");
}

pub fn emitCheckedSuffix(e: anytype) WriteError!void {
    if (e.exceptions) try e.out.print(") orelse break :exit{d})", .{e.zone});
}

pub fn emitSlotRef(e: anytype, slot: usize) WriteError!void {
    if (e.async_mode) {
        return e.emitAsyncSlotPtr(@intCast(slot));
    }
    return e.out.print("vars[{d}]", .{slot});
}
