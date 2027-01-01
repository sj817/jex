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
const JsonFast = _zls.JsonFast;
const JsonParse = _zls.JsonParse;
const JsonStringify = _zls.JsonStringify;
const Objects = _zls.Objects;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const JsonBuiltin = struct {
    const Serializer = JsonStringify.Serializer;
    const max_depth: usize = 512;

    var ser_scratch: std.ArrayList(u8) = .empty;
    var ser_scratch_in_use: bool = false;

    pub fn cleanup() void {
        ser_scratch.deinit(allocator);
        ser_scratch = .empty;
        ser_scratch_in_use = false;
        JsonParse.cleanupIntern();
    }

    const ParseErr = JsonParse.ParseErr;

    const parseSlice = JsonParse.parseSlice;

    fn parseStatic(raw: []const u8) V {
        if (pending != null) {
            return fail("corrupt static JSON");
        } else {
            return parseSlice(raw, true) catch fail("corrupt static JSON");
        }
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
        if (comptime use_arc and @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            CollectionOps.checkCycle(c, val_v);
        }
        if (c.lookup(key_v.asStr().bytes)) |slot| return slot.replace(val_v);
        if (c.is_extensible) c.appendPair(key_v.read(), val_v) else val_v.drop();
    }

    fn setArrayElem(c: *Collection, idx: usize, val_v: V) void {
        if (c.is_frozen or (idx >= c.items.len and (val_v.isUndef() or !c.is_extensible))) {
            return val_v.drop();
        }

        if (comptime use_arc and @hasDecl(feat, "strict_acyclic") and feat.strict_acyclic) {
            CollectionOps.checkCycle(c, val_v);
        }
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

    pub fn parse1(input: V) V {
        if (input.isUndef()) {
            return Flow.throwError("SyntaxError", "Unexpected end of JSON input");
        }

        if (input.isCol() or input.isCall()) fail("JSON.parse expects a string");
        var buf: [64]u8 = undefined;
        return parseSlice(Builtins.asText(input, &buf), false) catch |err|
            return Flow.throwError(
                if (err == error.DepthExceeded) "RangeError" else "SyntaxError",
                if (err == error.DepthExceeded)
                    "Maximum JSON depth exceeded"
                else
                    "Invalid JSON",
            );
    }

    pub fn stringify1(arg0: V) V {
        const use_scratch = !ser_scratch_in_use;
        if (use_scratch) {
            ser_scratch_in_use = true;
            ser_scratch.clearRetainingCapacity();
        }

        var ser: Serializer = .{
            .out = if (use_scratch) ser_scratch else .empty,
            .gap = "",
            .replacer_fn = null,
            .property_list = null,
        };
        defer {
            if (use_scratch) {
                ser_scratch = ser.out;
                ser_scratch_in_use = false;
            } else {
                ser.deinit();
            }
        }

        if (arg0.isCol()) {
            const rc = arg0.asCol();
            if (rc.kind == .object and
                !rc.is_class and
                !rc.is_error and
                !rc.has_accessor and
                !rc.has_proto and
                rc.class_id == null and
                rc.isDense() and
                rc.shape_id != ShapeTable.dict_shape and
                rc.items.len <= ShapeTable.max_dense_props)
            {
                const root_entry = lookupShapeSer(rc.shape_id, rc.items.len);
                if (root_entry.no_to_json) {
                    if (root_entry.is_simple and root_entry.has_prefixes) {
                        ser.stack_buf[0] = rc.id;
                        ser.stack_len = 1;
                        if (!ser.writeObjectCached(rc, root_entry)) return .undef;
                        if (ser.out_ascii) {
                            return String.copyAscii(ser.out.items);
                        } else {
                            return String.copy(ser.out.items);
                        }
                    }
                    if (!ser.writeObject(rc)) return .undef;
                    if (ser.out_ascii) {
                        return String.copyAscii(ser.out.items);
                    } else {
                        return String.copy(ser.out.items);
                    }
                }
            }
        }

        const prep = ser.needsPrepare(arg0);
        const root =
            if (prep)
                (ser.prepareValue("", arg0) orelse return .undef)
            else
                arg0;
        defer if (prep) root.drop();

        if (Serializer.isOmitted(root)) return .undef;
        if (root.isCol() and ser.out.capacity < 128) {
            ser.out.ensureTotalCapacity(allocator, 128) catch @panic("out of memory");
        }

        if (!ser.writeValue(root)) return .undef;
        if (ser.out_ascii) {
            return String.copyAscii(ser.out.items);
        } else {
            return String.copy(ser.out.items);
        }
    }

    fn parse(args: []const V) V {
        defer Builtins.release(args);

        const input = Builtins.arg(args, 0);
        if (input.isUndef()) {
            return Flow.throwError("SyntaxError", "Unexpected end of JSON input");
        }

        if (input.isCol() or input.isCall()) fail("JSON.parse expects a string");
        var buf: [64]u8 = undefined;
        const parsed_val = parseSlice(Builtins.asText(input, &buf), false) catch |err|
            return Flow.throwError(
                if (err == error.DepthExceeded) "RangeError" else "SyntaxError",
                if (err == error.DepthExceeded)
                    "Maximum JSON depth exceeded"
                else
                    "Invalid JSON",
            );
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
            const gap_n: usize = if (space.asNum() >= 10)
                10
            else
                @intFromFloat(@trunc(space.asNum()));
            gap = "          "[0..gap_n];
        } else if (space.isStr() and space.asStr().bytes.len > 0) {
            if (Builtins.isAscii(space.asStr().bytes)) {
                gap = space.asStr().bytes[0..@min(space.asStr().bytes.len, 10)];
            } else {
                const units = Builtins.units(space.asStr().bytes);
                defer allocator.free(units);

                gap_owned = std.unicode.utf16LeToUtf8Alloc(allocator, units[0..@min(units.len, 10)]) catch
                    fail("isolated UTF-16 surrogate");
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
        if (rep.isCall()) {
            replacer_fn = rep.asCall();
        } else if (has_allow) {
            items_loop: for (rep.asCol().items) |item| {
                var num_buf: [64]u8 = undefined;
                const key_slice =
                    if (item.isStr())
                        item.asStr().bytes
                    else if (item.isNum())
                        Builtins.asText(item, &num_buf)
                    else
                        continue;
                for (allow_list.items) |ex| if (std.mem.eql(u8, ex, key_slice)) continue :items_loop;
                allow_list.append(
                    allocator,
                    allocator.dupe(u8, key_slice) catch @panic("out of memory"),
                ) catch
                    @panic("out of memory");
            }
        }

        if (gap.len == 0 and replacer_fn == null and !has_allow) {
            return stringify1(Builtins.arg(args, 0));
        }

        const use_scratch = !ser_scratch_in_use;
        if (use_scratch) {
            ser_scratch_in_use = true;
            ser_scratch.clearRetainingCapacity();
        }
        var ser: Serializer = .{
            .out = if (use_scratch) ser_scratch else .empty,
            .gap = gap,
            .replacer_fn = replacer_fn,
            .property_list = if (has_allow) allow_list.items else null,
            .out_ascii = gap_owned == null,
        };
        defer {
            if (use_scratch) {
                ser_scratch = ser.out;
                ser_scratch_in_use = false;
            } else {
                ser.deinit();
            }
        }

        const arg0 = Builtins.arg(args, 0);
        const prep = ser.needsPrepare(arg0);
        const root =
            if (prep)
                (ser.prepareValue("", arg0) orelse return .undef)
            else
                arg0;
        defer if (prep) root.drop();

        if (Serializer.isOmitted(root)) return .undef;
        if (root.isCol() and ser.out.capacity < 128) {
            ser.out.ensureTotalCapacity(allocator, 128) catch @panic("out of memory");
        }

        if (!ser.writeValue(root)) return .undef;
        if (ser.out_ascii) {
            return String.copyAscii(ser.out.items);
        } else {
            return String.copy(ser.out.items);
        }
    }

    const isRawJsonObj = JsonFast.isRawJsonObj;
    const isRawJSON = JsonFast.isRawJSON;
    const isValidRawPrimitive = JsonFast.isValidRawPrimitive;
    const rawJSON = JsonFast.rawJSON;
    const ShapeSerEntry = JsonFast.ShapeSerEntry;
    const lookupShapeSer = JsonFast.lookupShapeSer;
    const writeSmallU32Assume = JsonFast.writeSmallU32Assume;
    const isSimplePlainObject = JsonFast.isSimplePlainObject;
    const pushAncestor = JsonFast.pushAncestor;
};
