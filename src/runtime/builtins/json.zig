// Native JSON.parse and JSON.stringify with JS semantics.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const CollectionOps = _zls.CollectionOps;
const Flow = _zls.Flow;
const JsonParse = _zls.JsonParse;
const JsonStringify = _zls.JsonStringify;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const JsonBuiltin = struct {
    const max_depth: usize = 512;

    const ParseErr = JsonParse.ParseErr;

    const parseSlice = JsonParse.parseSlice;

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

    fn stringify(args: []const V) V {
        defer Builtins.release(args);

        var gap_owned: ?[]u8 = null;
        defer if (gap_owned) |g| allocator.free(g);

        var gap: []const u8 = "";
        const space = Builtins.arg(args, 2);
        if (space.isNum() and !std.math.isNan(space.asNum()) and space.asNum() >= 1) {
            gap = "          "[0..if (space.asNum() >= 10) @as(usize, 10) else @intFromFloat(@trunc(space.asNum()))];
        } else if (space.isStr() and space.asStr().bytes.len > 0) {
            if (Builtins.isAscii(space.asStr().bytes)) {
                gap = space.asStr().bytes[0..@min(space.asStr().bytes.len, 10)];
            } else {
                const units = Builtins.units(space.asStr().bytes);
                defer allocator.free(units);

                gap_owned = std.unicode.utf16LeToUtf8Alloc(allocator, units[0..@min(units.len, 10)]) catch fail("isolated UTF-16 surrogate");
                gap = gap_owned.?;
            }
        }

        var replacer_fn: ?Callable = null;
        var allow_list: std.ArrayList([]const u8) = .empty;
        defer {
            for (allow_list.items) |s| allocator.free(s);
            allow_list.deinit(allocator);
        }

        const rep = Builtins.arg(args, 1);
        const has_allow = rep.isCol() and rep.asCol().kind == .array;
        if (rep.isCall()) replacer_fn = rep.asCall() else if (has_allow) {
            items_loop: for (rep.asCol().items) |item| {
                var num_buf: [64]u8 = undefined;
                const key_slice = if (item.isStr()) item.asStr().bytes else if (item.isNum()) Builtins.asText(item, &num_buf) else continue;
                for (allow_list.items) |ex| if (std.mem.eql(u8, ex, key_slice)) continue :items_loop;
                allow_list.append(allocator, allocator.dupe(u8, key_slice) catch @panic("out of memory")) catch @panic("out of memory");
            }
        }

        var ser: Serializer = .{ .gap = gap, .replacer_fn = replacer_fn, .property_list = if (has_allow) allow_list.items else null };
        defer ser.deinit();

        const arg0 = Builtins.arg(args, 0);
        const prep = ser.needsPrepare(arg0);
        const root = if (prep) (ser.prepareValue("", arg0) orelse return .undef) else arg0;
        defer if (prep) root.drop();

        if (Serializer.isOmitted(root)) return .undef;
        if (root.isCol()) {
            ser.out.ensureTotalCapacity(allocator, 128) catch @panic("out of memory");
        }

        if (!ser.writeValue(root)) return .undef;
        return if (ser.out.items.len <= 1) String.copy(ser.out.items) else String.adopt(ser.out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn isRawJsonObj(v: V) bool {
        if (!v.isCol() or v.asCol().kind != .object or !v.asCol().is_frozen or !v.asCol().has_proto) {
            return false;
        }

        const tag = v.asCol().lookup("\x00tag") orelse return false;
        return tag.*.isStr() and std.mem.eql(u8, tag.asStr().bytes, "RawJSON");
    }

    fn isRawJSON(args: []const V) V {
        defer Builtins.release(args);

        return boolean(isRawJsonObj(Builtins.arg(args, 0)));
    }

    fn isValidRawPrimitive(bytes: []const u8) bool {
        var sc = std.json.Scanner.initCompleteInput(allocator, bytes);
        defer sc.deinit();

        const kind = sc.peekNextTokenType() catch return false;
        if (kind == .object_begin or kind == .array_begin or kind == .end_of_document) {
            return false;
        }

        sc.skipValue() catch |e| return if (e == error.OutOfMemory) @panic("out of memory") else false;
        const tail = sc.next() catch |e| return if (e == error.OutOfMemory) @panic("out of memory") else false;
        return tail == .end_of_document;
    }

    fn rawJSON(args: []const V) V {
        defer Builtins.release(args);

        const a0 = Builtins.arg(args, 0);
        if (comptime feat.symbol) {
            if (a0.isCol() and a0.asCol().kind == .symbol) {
                return Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
            }
        }

        const ok_col = !a0.isCol() or ((comptime feat.bigint) and a0.asCol().kind == .bigint) or ((comptime feat.binary) and a0.asCol().kind == .bytes);
        if (a0.isCall() or !ok_col) return Flow.throwError("SyntaxError", "Invalid raw JSON");
        const s_v = if (a0.isStr()) a0.read() else NumberBuiltin.stringCall(&.{a0.read()});
        const bytes = s_v.asStr().bytes;
        if (bytes.len == 0 or std.mem.indexOfScalar(u8, " \t\r\n", bytes[0]) != null or std.mem.indexOfScalar(u8, " \t\r\n", bytes[bytes.len - 1]) != null or !isValidRawPrimitive(bytes)) {
            s_v.drop();
            return Flow.throwError("SyntaxError", "Invalid raw JSON");
        }

        const obj = Collection.make(false, &.{ str("\x00tag"), str("RawJSON"), str("\x00proto"), .nil, str("rawJSON"), s_v });
        obj.asCol().is_frozen = true;
        obj.asCol().is_sealed = true;
        obj.asCol().is_extensible = false;
        return obj;
    }

    const max_ser_prefix_bytes: usize = 320;
    const ShapeSerEntry = struct {
        shape_id: u32 = 0,
        key_count: u8 = 0,
        is_simple: bool = false,
        has_prefixes: bool = false,
        valid: bool = false,
        offs: [ShapeTable.max_dense_props]u16 = .{0} ** ShapeTable.max_dense_props,
        lens: [ShapeTable.max_dense_props]u16 = .{0} ** ShapeTable.max_dense_props,
        buf: [max_ser_prefix_bytes]u8 = undefined,

        inline fn prefix(self: *const ShapeSerEntry, k: usize) []const u8 {
            return self.buf[self.offs[k]..][0..self.lens[k]];
        }
    };

    var shape_ser_cache: [256]ShapeSerEntry = [_]ShapeSerEntry{.{}} ** 256;

    fn lookupShapeSer(shape_id: u32, count: usize) *ShapeSerEntry {
        const ser_entry = &shape_ser_cache[shape_id & 255];
        if (ser_entry.valid and ser_entry.shape_id == shape_id and ser_entry.key_count == count) return ser_entry;
        ser_entry.valid = true;
        ser_entry.shape_id = shape_id;
        ser_entry.key_count = @intCast(count);
        ser_entry.is_simple = false;
        ser_entry.has_prefixes = false;

        var kbuf: [ShapeTable.max_dense_props]V = undefined;
        if (ShapeTable.fillKeys(shape_id, kbuf[0..count]) != count) return ser_entry;
        var pos: usize = 0;
        var fit = true;

        for (kbuf[0..count], 0..) |kv, k| {
            const kb = kv.asStr().bytes;
            if (kb.len > 0 and (kb[0] == 0 or (kb[0] >= '0' and kb[0] <= '9' and Objects.arrayIndex(kb) != null))) return ser_entry;
            if (!fit or pos + kb.len + 4 > max_ser_prefix_bytes) {
                fit = false;
                continue;
            }

            const start = pos;
            ser_entry.buf[pos] = ',';
            ser_entry.buf[pos + 1] = '"';
            pos += 2;
            for (kb) |b| {
                if (b < 0x20 or b == '"' or b == '\\') {
                    fit = false;
                    break;
                }

                ser_entry.buf[pos] = b;
                pos += 1;
            }

            if (!fit) continue;
            ser_entry.buf[pos] = '"';
            ser_entry.buf[pos + 1] = ':';
            pos += 2;
            ser_entry.offs[k] = @intCast(start);
            ser_entry.lens[k] = @intCast(pos - start);
        }

        ser_entry.is_simple = true;
        ser_entry.has_prefixes = fit;
        return ser_entry;
    }

    const Serializer = JsonStringify.Serializer;
};
