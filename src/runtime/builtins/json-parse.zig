// JSON.parse helpers and reviver implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const Objects = _zls.Objects;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const JsonParse = struct {
    const max_depth: usize = 512;
    const ParseErr = error{ SyntaxError, DepthExceeded };
    fn nextTok(sc: *std.json.Scanner) ParseErr!std.json.Token {
        return sc.nextAllocMax(allocator, .alloc_if_needed, std.math.maxInt(usize)) catch |err| switch (err) {
            error.OutOfMemory => @panic("out of memory"),
            else => error.SyntaxError,
        };
    }
    fn freeTok(tok: std.json.Token) void {
        if (tok == .allocated_string) allocator.free(tok.allocated_string) else if (tok == .allocated_number) allocator.free(tok.allocated_number);
    }
    fn tokStr(tok: std.json.Token, comptime static_in: bool) V {
        return switch (tok) {
            .string => |s| if (static_in) str(s) else String.copy(s),
            .allocated_string => |s| String.adopt(s),
            else => unreachable,
        };
    }
    fn parseNum(s: []const u8) V {
        if (s.len <= 15 and s[0] >= '0' and s[0] <= '9') {
            var acc: u64 = 0;
            for (s) |b| {
                if (b < '0' or b > '9') return num(std.fmt.parseFloat(f64, s) catch unreachable);
                acc = acc * 10 + (b - '0');
            }
            return num(@floatFromInt(acc));
        }
        return num(std.fmt.parseFloat(f64, s) catch unreachable);
    }
    fn parseObject(sc: *std.json.Scanner, depth: usize, comptime static_in: bool, hint: u32) ParseErr!V {
        if (depth >= max_depth) return error.DepthExceeded;
        var stack: [16]V = undefined;
        var slen: usize = 0;
        var shape: u32 = ShapeTable.empty_obj_shape;
        var pred: [8]u32 = undefined;
        const pred_len: usize = if (!static_in and use_arc and hint != 0) ShapeTable.fillPredChain(hint, &pred) else 0;
        var pred_ok = pred_len > 0;
        var col: ?*Collection = null;
        errdefer if (col) |c| V.drop(.{ .collection = c }) else for (stack[0..slen]) |v| v.drop();
        while (true) {
            const kt = try nextTok(sc);
            if (kt == .object_end) {
                if (col) |c| return .{ .collection = c };
                Collection.next_id += 1;
                if (Collection.use_dense_vals and shape != ShapeTable.dict_shape and slen <= 16) {
                    const n = slen >> 1;
                    const c = Collection.create(.object, n, Collection.next_id);
                    for (0..n) |k| {
                        stack[k << 1].drop();
                        c.items[k] = stack[(k << 1) + 1];
                    }
                    c.shape_id = shape;
                    c.setDense(true);
                    return .{ .collection = c };
                }
                const c = Collection.create(.object, slen, Collection.next_id);
                if (slen > 0) @memcpy(c.items, stack[0..slen]);
                c.shape_id = shape;
                return .{ .collection = c };
            }
            const kb: []const u8 = switch (kt) {
                .string, .allocated_string => |s| s,
                else => return error.SyntaxError,
            };
            errdefer freeTok(kt);
            const val = try parseVal(sc, try nextTok(sc), depth + 1, static_in);
            if (col) |c| {
                if (c.lookup(kb)) |slot| {
                    freeTok(kt);
                    slot.replace(val);
                } else c.appendPair(tokStr(kt, static_in), val);
                if (c.items.len >= 64) c.shape_id = ShapeTable.dict_shape;
                continue;
            }
            if (pred_ok and kt == .string) {
                const idx = slen >> 1;
                if (idx < pred_len) if (ShapeTable.matchPred(pred[idx], shape, kb)) |kv| {
                    stack[slen] = kv;
                    stack[slen + 1] = val;
                    slen += 2;
                    shape = pred[idx];
                    continue;
                };
                pred_ok = false;
            } else pred_ok = false;
            var i: usize = 0;
            while (i < slen) : (i += 2) {
                const prev = stack[i].str.bytes;
                if (prev.len == kb.len and (prev.ptr == kb.ptr or std.mem.eql(u8, prev, kb))) {
                    freeTok(kt);
                    stack[i + 1].replace(val);
                    break;
                }
            } else if (slen < 16 and (kb.len == 0 or kb[0] != 0)) {
                const tr = if (!static_in and use_arc and kt == .string and shape != ShapeTable.dict_shape) ShapeTable.transitionRaw(shape, kb, false) else ShapeTable.RawTrans{ .child = if (shape != ShapeTable.dict_shape) ShapeTable.transition(shape, kb) else shape, .key = tokStr(kt, static_in) };
                stack[slen] = tr.key;
                stack[slen + 1] = val;
                slen += 2;
                shape = tr.child;
            } else {
                Collection.next_id += 1;
                const c = Collection.createWithCap(.object, slen, if (slen == 16) 24 else slen + 2, Collection.next_id);
                if (slen > 0) @memcpy(c.items, stack[0..slen]);
                c.shape_id = shape;
                col = c;
                c.appendPair(tokStr(kt, static_in), val);
            }
        }
    }
    fn parseVal(sc: *std.json.Scanner, tok: std.json.Token, depth: usize, comptime static_in: bool) ParseErr!V {
        switch (tok) {
            .null => return V.nil,
            .true, .false => return boolean(tok == .true),
            .number => |s| return parseNum(s),
            .allocated_number => |s| {
                defer allocator.free(s);
                return parseNum(s);
            },
            .string, .allocated_string => return tokStr(tok, static_in),
            .array_begin => {
                if (depth >= max_depth) return error.DepthExceeded;
                const arr = Collection.make(true, &.{});
                errdefer arr.drop();
                var hint: u32 = 0;
                while (true) {
                    const next = try nextTok(sc);
                    if (next == .array_end) return arr;
                    const item = if (next == .object_begin) try parseObject(sc, depth + 1, static_in, hint) else try parseVal(sc, next, depth + 1, static_in);
                    if (next == .object_begin) hint = item.collection.shape_id;
                    arr.collection.pushItem(item);
                }
            },
            .object_begin => return parseObject(sc, depth, static_in, 0),
            else => return error.SyntaxError,
        }
    }
    fn parseSlice(text: []const u8, comptime static_in: bool) ParseErr!V {
        var sc = std.json.Scanner.initCompleteInput(allocator, text);
        defer sc.deinit();
        const first = try nextTok(&sc);
        if (first == .end_of_document) return error.SyntaxError;
        const val = try parseVal(&sc, first, 0, static_in);
        errdefer val.drop();
        const tail = try nextTok(&sc);
        if (tail == .end_of_document) return val;
        freeTok(tail);
        return error.SyntaxError;
    }
    fn parseStatic(raw: []const u8) V {
        return if (pending != null) fail("corrupt static JSON") else parseSlice(raw, true) catch fail("corrupt static JSON");
    }
    fn removeObjectKey(c: *Collection, key_bytes: []const u8) void {
        if (c.is_frozen or c.is_sealed) return;
        if (c.isDense()) c.ensurePairs();
        var i: usize = 0;
        while (i < c.items.len) : (i += 2) {
            if (c.items[i] == .str and std.mem.eql(u8, c.items[i].str.bytes, key_bytes)) return c.removePairAt(i);
        }
    }
    fn setObjectKey(c: *Collection, key_v: V, val_v: V) void {
        if (c.is_frozen) return val_v.drop();
        if (use_arc) CollectionOps.checkCycle(c, val_v);
        if (c.lookup(key_v.str.bytes)) |slot| return slot.replace(val_v);
        if (c.is_extensible) c.appendPair(key_v.read(), val_v) else val_v.drop();
    }
    fn setArrayElem(c: *Collection, idx: usize, val_v: V) void {
        if (c.is_frozen or (idx >= c.items.len and (val_v == .undef or !c.is_extensible))) return val_v.drop();
        if (use_arc) CollectionOps.checkCycle(c, val_v);
        if (idx < c.items.len) return c.items[idx].replace(val_v);
        const old_len = c.items.len;
        c.resizeItems(idx + 1);
        @memset(c.items[old_len..idx], .undef);
        c.items[idx] = val_v;
    }
    fn reviveWalk(reviver: Callable, holder: V, key: V, depth: usize) V {
        if (depth > max_depth + 2) return Flow.throwError("RangeError", "Maximum JSON depth exceeded");
        const val = Flow.checked(Collection.getBorrowed(holder, key.read())) orelse return .undef;
        if (val == .collection and val.collection.kind == .array) {
            const c = val.collection;
            const len = c.items.len;
            for (0..len) |i| {
                const idx_key = Objects.indexKey(i);
                defer idx_key.drop();
                const new_el = Flow.checked(reviveWalk(reviver, val, idx_key, depth + 1)) orelse {
                    val.drop();
                    return .undef;
                };
                if (new_el == .undef) {
                    if (i < c.items.len and !c.is_frozen and !c.is_sealed) c.items[i].replace(.undef);
                } else setArrayElem(c, i, new_el);
            }
        } else if (val == .collection and val.collection.kind == .object and !val.collection.is_class) {
            const c = val.collection;
            const keys = Objects.ownVisibleKeys(c, c.is_error);
            defer {
                Builtins.release(keys);
                allocator.free(keys);
            }
            for (keys) |k| {
                const new_v = Flow.checked(reviveWalk(reviver, val, k, depth + 1)) orelse {
                    val.drop();
                    return .undef;
                };
                if (new_v == .undef) removeObjectKey(c, k.str.bytes) else setObjectKey(c, k, new_v);
            }
        }
        return reviver.callWithReceiver(holder, &.{ key.read(), val });
    }
    fn parse(args: []const V) V {
        defer Builtins.release(args);
        const input = Builtins.arg(args, 0);
        if (input == .undef) return Flow.throwError("SyntaxError", "Unexpected end of JSON input");
        if (input == .collection or input == .callable) fail("JSON.parse expects a string");
        var buf: [64]u8 = undefined;
        const parsed_val = parseSlice(Builtins.asText(input, &buf), false) catch |err| return Flow.throwError(if (err == error.DepthExceeded) "RangeError" else "SyntaxError", if (err == error.DepthExceeded) "Maximum JSON depth exceeded" else "Invalid JSON");
        if (args.len < 2 or args[1] != .callable) return parsed_val;
        const root = Collection.make(false, &.{ str(""), parsed_val });
        defer root.drop();
        return Flow.checked(reviveWalk(args[1].callable, root, str(""), 0)) orelse .undef;
    }
};
