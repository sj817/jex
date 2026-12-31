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
        if (tok == .allocated_string) {
            allocator.free(tok.allocated_string);
        } else if (tok == .allocated_number) allocator.free(tok.allocated_number);
    }

    fn tokStr(tok: std.json.Token, comptime static_in: bool) V {
        return switch (tok) {
            .string => |s| if (static_in) str(s) else String.copy(s),
            .allocated_string => |s| String.adopt(s),
            else => unreachable,
        };
    }
    const pow10_f64 = [_]f64{ 1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15 };

    fn parseNum(s: []const u8) V {
        if (s.len == 0 or s.len > 20) return num(std.fmt.parseFloat(f64, s) catch unreachable);
        var idx: usize = 0;
        const neg = s[0] == '-';
        if (neg) idx = 1;
        if (idx >= s.len or s[idx] < '0' or s[idx] > '9') {
            return num(std.fmt.parseFloat(f64, s) catch unreachable);
        }

        var acc: u64 = 0;
        var digits: usize = 0;
        var dot: ?usize = null;
        while (idx < s.len) : (idx += 1) {
            const b = s[idx];
            if (b >= '0' and b <= '9') {
                digits += 1;
                if (digits > 15) return num(std.fmt.parseFloat(f64, s) catch unreachable);
                acc = acc * 10 + (b - '0');
            } else if (b == '.' and dot == null) {
                dot = digits;
            } else return num(std.fmt.parseFloat(f64, s) catch unreachable);
        }

        var f: f64 = @floatFromInt(acc);
        if (dot) |d| f /= pow10_f64[digits - d];
        return num(if (neg) -f else f);
    }

    fn parseObject(sc: *std.json.Scanner, depth: usize, comptime static_in: bool, hint: u32) ParseErr!V {
        if (depth >= max_depth) return error.DepthExceeded;
        var keys_raw: [ShapeTable.max_dense_props][]const u8 = undefined;
        var vals: [ShapeTable.max_dense_props]V = undefined;
        var owned_keys: [ShapeTable.max_dense_props]?V = .{null} ** ShapeTable.max_dense_props;
        var count: usize = 0;
        var shape: u32 = ShapeTable.empty_obj_shape;
        var pred: [ShapeTable.max_dense_props]u32 = undefined;
        const pred_len: usize = if (!static_in and use_arc and hint != 0) ShapeTable.fillPredChain(hint, &pred) else 0;
        var pred_ok = pred_len > 0;
        var col: ?*Collection = null;
        errdefer if (col) |c| V.drop(V.makeCol(c)) else for (0..count) |k| {
            if (owned_keys[k]) |ok| ok.drop();
            vals[k].drop();
        };
        while (true) {
            const kt = try nextTok(sc);
            if (kt == .object_end) {
                if (col) |c| return V.makeCol(c);
                Collection.next_id += 1;
                if (Collection.use_dense_vals and shape != ShapeTable.dict_shape and count <= ShapeTable.max_dense_props) {
                    const c = Collection.create(.object, count, Collection.next_id);
                    if (count > 0) @memcpy(c.items, vals[0..count]);
                    for (0..count) |k| if (owned_keys[k]) |ok| ok.drop();
                    c.shape_id = shape;
                    c.setDense(true);
                    return V.makeCol(c);
                }

                const c = Collection.create(.object, count * 2, Collection.next_id);
                for (0..count) |k| {
                    c.items[k * 2] = owned_keys[k] orelse if (static_in) str(keys_raw[k]) else String.copy(keys_raw[k]);
                    c.items[k * 2 + 1] = vals[k];
                }

                c.shape_id = shape;
                return V.makeCol(c);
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
                if (count < pred_len and ShapeTable.matchPredBytes(pred[count], shape, kb)) {
                    keys_raw[count] = kb;
                    vals[count] = val;
                    shape = pred[count];
                    count += 1;
                    continue;
                }

                pred_ok = false;
            } else pred_ok = false;
            var dup = false;
            for (0..count) |i| {
                const prev = keys_raw[i];
                if (prev.len == kb.len and (prev.ptr == kb.ptr or std.mem.eql(u8, prev, kb))) {
                    freeTok(kt);
                    vals[i].replace(val);
                    dup = true;
                    break;
                }
            }

            if (dup) continue;
            if (count < ShapeTable.max_dense_props and (kb.len == 0 or kb[0] != 0)) {
                const next_shape = if (shape != ShapeTable.dict_shape) ShapeTable.transition(shape, kb) else shape;
                if (kt == .allocated_string) {
                    const ok = tokStr(kt, static_in);
                    owned_keys[count] = ok;
                    keys_raw[count] = ok.asStr().bytes;
                } else keys_raw[count] = kb;
                vals[count] = val;
                shape = next_shape;
                count += 1;
            } else {
                Collection.next_id += 1;
                const slen = count * 2;
                const c = Collection.createWithCap(.object, slen, if (count == ShapeTable.max_dense_props) 48 else slen + 2, Collection.next_id);
                for (0..count) |k| {
                    c.items[k * 2] = owned_keys[k] orelse if (static_in) str(keys_raw[k]) else String.copy(keys_raw[k]);
                    owned_keys[k] = null;
                    c.items[k * 2 + 1] = vals[k];
                }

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
                var arr_buf: [16]V = undefined;
                var arr_len: usize = 0;
                var arr_col: ?*Collection = null;
                errdefer if (arr_col) |c| V.drop(V.makeCol(c)) else for (arr_buf[0..arr_len]) |v| v.drop();

                var hint: u32 = 0;
                while (true) {
                    const next = try nextTok(sc);
                    if (next == .array_end) {
                        if (arr_col) |c| return V.makeCol(c);
                        Collection.next_id += 1;
                        const c = Collection.create(.array, arr_len, Collection.next_id);
                        if (arr_len > 0) @memcpy(c.items, arr_buf[0..arr_len]);
                        return V.makeCol(c);
                    }

                    const item = if (next == .object_begin) try parseObject(sc, depth + 1, static_in, hint) else try parseVal(sc, next, depth + 1, static_in);
                    if (next == .object_begin) hint = item.asCol().shape_id;
                    if (arr_col) |c| {
                        c.pushItem(item);
                    } else if (arr_len < arr_buf.len) {
                        arr_buf[arr_len] = item;
                        arr_len += 1;
                    } else {
                        Collection.next_id += 1;
                        const c = Collection.createWithCap(.array, arr_len, 32, Collection.next_id);
                        @memcpy(c.items, arr_buf[0..arr_len]);
                        arr_col = c;
                        c.pushItem(item);
                    }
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
            if (c.items[i].isStr() and std.mem.eql(u8, c.items[i].asStr().bytes, key_bytes)) {
                return c.removePairAt(i);
            }
        }
    }

    fn setObjectKey(c: *Collection, key_v: V, val_v: V) void {
        if (c.is_frozen) return val_v.drop();
        if (use_arc) CollectionOps.checkCycle(c, val_v);
        if (c.lookup(key_v.asStr().bytes)) |slot| return slot.replace(val_v);
        if (c.is_extensible) c.appendPair(key_v.read(), val_v) else val_v.drop();
    }

    fn setArrayElem(c: *Collection, idx: usize, val_v: V) void {
        if (c.is_frozen or (idx >= c.items.len and (val_v.isUndef() or !c.is_extensible))) {
            return val_v.drop();
        }

        if (use_arc) CollectionOps.checkCycle(c, val_v);
        if (idx < c.items.len) return c.items[idx].replace(val_v);
        const old_len = c.items.len;
        c.resizeItems(idx + 1);
        @memset(c.items[old_len..idx], .undef);
        c.items[idx] = val_v;
    }

    fn reviveWalk(reviver: Callable, holder: V, key: V, depth: usize) V {
        if (depth > max_depth + 2) {
            return Flow.throwError("RangeError", "Maximum JSON depth exceeded");
        }

        const val = Flow.checked(Collection.getBorrowed(holder, key.read())) orelse return .undef;
        if (val.isCol() and val.asCol().kind == .array) {
            const c = val.asCol();
            const len = c.items.len;
            for (0..len) |i| {
                const idx_key = Objects.indexKey(i);
                defer idx_key.drop();

                const new_el = Flow.checked(reviveWalk(reviver, val, idx_key, depth + 1)) orelse {
                    val.drop();
                    return .undef;
                };
                if (new_el.isUndef()) {
                    if (i < c.items.len and !c.is_frozen and !c.is_sealed) {
                        c.items[i].replace(.undef);
                    }
                } else setArrayElem(c, i, new_el);
            }
        } else if (val.isCol() and val.asCol().kind == .object and !val.asCol().is_class) {
            const c = val.asCol();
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
                if (new_v.isUndef()) {
                    removeObjectKey(c, k.asStr().bytes);
                } else {
                    setObjectKey(c, k, new_v);
                }
            }
        }

        return reviver.callWithReceiver(holder, &.{ key.read(), val });
    }

    fn parse(args: []const V) V {
        defer Builtins.release(args);

        const input = Builtins.arg(args, 0);
        if (input.isUndef()) {
            return Flow.throwError("SyntaxError", "Unexpected end of JSON input");
        }

        if (input.isCol() or input.isCall()) fail("JSON.parse expects a string");
        var buf: [64]u8 = undefined;
        const parsed_val = parseSlice(Builtins.asText(input, &buf), false) catch |err| return Flow.throwError(if (err == error.DepthExceeded) "RangeError" else "SyntaxError", if (err == error.DepthExceeded) "Maximum JSON depth exceeded" else "Invalid JSON");
        if (args.len < 2 or !args[1].isCall()) return parsed_val;
        const root = Collection.make(false, &.{ str(""), parsed_val });
        defer root.drop();

        return Flow.checked(reviveWalk(args[1].asCall(), root, str(""), 0)) orelse .undef;
    }
};
