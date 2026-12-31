// Native JSON.parse and JSON.stringify with JS semantics.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const JsonParse = _zls.JsonParse;
const JsonStringify = _zls.JsonStringify;
const NumberBuiltin = _zls.NumberBuiltin;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const JsonBuiltin = struct {
    const max_depth: usize = 512;

    const ParseErr = JsonParse.ParseErr;

    const parseSlice = JsonParse.parseSlice;

    const parseStatic = JsonParse.parseStatic;

    const parse = JsonParse.parse;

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

    const Serializer = JsonStringify.Serializer;
};
