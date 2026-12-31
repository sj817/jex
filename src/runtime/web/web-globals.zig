// Native node:querystring and Web/Node global APIs (URI codecs, atob/btoa, structuredClone, crypto.getRandomValues, console.*).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const ConsoleExtra = _zls.ConsoleExtra;
const DateBuiltin = _zls.DateBuiltin;
const EventLoop = _zls.EventLoop;
const Flow = _zls.Flow;
const NodeCrypto = _zls.NodeCrypto;
const NodeUtil = _zls.NodeUtil;
const NodeWorkerWire = _zls.NodeWorkerWire;
const NumberBuiltin = _zls.NumberBuiltin;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const RegexBuiltin = _zls.RegexBuiltin;
const RtHelpers = _zls.RtHelpers;
const SearchParams = _zls.SearchParams;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var output: *std.Io.Writer = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeQuerystring = struct {
    const hex_upper = "0123456789ABCDEF";
    const Bucket = struct { key: []u8, vals: std.ArrayList(V) };

    fn isUnescaped(b: u8) bool {
        return (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or
            b == '-' or b == '_' or b == '.' or b == '!' or b == '~' or b == '*' or
            b == '\'' or b == '(' or b == ')';
    }
    fn appendEscaped(out: *std.ArrayList(u8), bytes: []const u8) void {
        for (bytes) |b| {
            if (isUnescaped(b)) out.append(allocator, b) catch @panic("out of memory") else out.appendSlice(allocator, &.{ '%', hex_upper[b >> 4], hex_upper[b & 0x0F] }) catch @panic("out of memory");
        }
    }
    fn escape(args: []const V) V {
        defer Builtins.release(args);
        const raw = WebGlobals.toStringOwned(Builtins.arg(args, 0));
        defer allocator.free(raw);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        appendEscaped(&out, raw);
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
    fn unescape(args: []const V) V {
        defer Builtins.release(args);
        const raw = WebGlobals.toStringOwned(Builtins.arg(args, 0));
        defer allocator.free(raw);
        return String.adopt(SearchParams.decodePercent(raw, false));
    }
    fn stringifyPrimitive(v: V, buf: *[64]u8) []const u8 {
        return switch (v.view()) {
            .str => |s| s.bytes,
            .boolean => |b| if (b) "true" else "false",
            .num => |n| if (std.math.isFinite(n)) Builtins.asText(v, buf) else "",
            else => "",
        };
    }

    fn parse(args: []const V) V {
        defer Builtins.release(args);
        const input = Builtins.arg(args, 0);
        if (!input.isStr() or input.asStr().bytes.len == 0) return Collection.make(false, &.{});
        const sep_v = Builtins.arg(args, 1);
        const eq_v = Builtins.arg(args, 2);
        const sep: []const u8 = if (sep_v.isStr() and sep_v.asStr().bytes.len > 0) sep_v.asStr().bytes else "&";
        const eq_s: []const u8 = if (eq_v.isStr() and eq_v.asStr().bytes.len > 0) eq_v.asStr().bytes else "=";
        var buckets: std.ArrayList(Bucket) = .empty;
        defer buckets.deinit(allocator);
        const s = input.asStr().bytes;
        var pos: usize = 0;
        while (pos <= s.len) {
            const end = if (std.mem.indexOf(u8, s[pos..], sep)) |rel| pos + rel else s.len;
            const seg = s[pos..end];
            if (seg.len > 0) {
                const eq_pos = std.mem.indexOf(u8, seg, eq_s);
                const k_bytes = SearchParams.decodePercent(if (eq_pos) |idx| seg[0..idx] else seg, true);
                const v_val = String.adopt(SearchParams.decodePercent(if (eq_pos) |idx| seg[idx + eq_s.len ..] else "", true));
                var found: ?usize = null;
                for (buckets.items, 0..) |b, bi| if (std.mem.eql(u8, b.key, k_bytes)) {
                    found = bi;
                    break;
                };
                if (found) |bi| {
                    allocator.free(k_bytes);
                    buckets.items[bi].vals.append(allocator, v_val) catch @panic("out of memory");
                } else {
                    var list: std.ArrayList(V) = .empty;
                    list.append(allocator, v_val) catch @panic("out of memory");
                    buckets.append(allocator, .{ .key = k_bytes, .vals = list }) catch @panic("out of memory");
                }
            }
            if (end == s.len) break;
            pos = end + sep.len;
        }
        var pack: Pack = .{};
        defer pack.free();
        for (buckets.items) |*b| {
            pack.add(String.adopt(b.key));
            pack.add(if (b.vals.items.len == 1) b.vals.items[0] else Collection.make(true, b.vals.items));
            b.vals.deinit(allocator);
        }
        return Collection.make(false, pack.values.items);
    }

    fn emitPair(out: *std.ArrayList(u8), emitted: *usize, sep: []const u8, eq_s: []const u8, key: []const u8, val: []const u8) void {
        if (emitted.* > 0) out.appendSlice(allocator, sep) catch @panic("out of memory");
        appendEscaped(out, key);
        out.appendSlice(allocator, eq_s) catch @panic("out of memory");
        appendEscaped(out, val);
        emitted.* += 1;
    }
    fn stringify(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (!obj.isCol() or obj.asCol().kind != .object or obj.asCol().is_class) return str("");
        const sep_v = Builtins.arg(args, 1);
        const eq_v = Builtins.arg(args, 2);
        const sep: []const u8 = if (sep_v.isStr() and sep_v.asStr().bytes.len > 0) sep_v.asStr().bytes else "&";
        const eq_s: []const u8 = if (eq_v.isStr() and eq_v.asStr().bytes.len > 0) eq_v.asStr().bytes else "=";
        const col = obj.asCol();
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const pairs: []const V = if (col.isDense()) blk: {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(col.shape_id, kbuf[0..col.items.len]);
            for (0..n) |j| {
                pbuf[j * 2] = kbuf[j];
                pbuf[j * 2 + 1] = col.items[j];
            }
            break :blk pbuf[0 .. n * 2];
        } else col.items;
        const order = Objects.ownIndices(pairs);
        defer allocator.free(order);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var buf: [64]u8 = undefined;
        var emitted: usize = 0;
        for (order) |pos| {
            const key = pairs[pos].asStr().bytes;
            const val = pairs[pos + 1];
            if (val.isCol() and val.asCol().kind == .array) {
                for (val.asCol().items) |elem| emitPair(&out, &emitted, sep, eq_s, key, stringifyPrimitive(elem, &buf));
            } else emitPair(&out, &emitted, sep, eq_s, key, stringifyPrimitive(val, &buf));
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};

pub const WebGlobals = struct {
    const hex_upper = "0123456789ABCDEF";

    const ConsoleTimers = struct {
        const Slot = struct { label: []u8, start_ns: i96 };
        var items: std.ArrayList(Slot) = .empty;
        fn find(label: []const u8) ?usize {
            for (items.items, 0..) |slot, i| if (std.mem.eql(u8, slot.label, label)) return i;
            return null;
        }
        fn cleanup() void {
            for (items.items) |slot| allocator.free(slot.label);
            items.deinit(allocator);
            items = .empty;
        }
    };

    fn dupe(s: []const u8) []u8 {
        return allocator.dupe(u8, s) catch @panic("out of memory");
    }
    fn invalidCharErr() V {
        pending = RtHelpers.makeDomError("InvalidCharacterError", "Invalid character", 5);
        return .undef;
    }
    fn toStringOwned(v: V) []u8 {
        if (v.isStr()) return dupe(v.asStr().bytes);
        if (v.isCol()) {
            return switch (v.asCol().kind) {
                .url => if (comptime feat.url) v.asCol().data.url.?.formatHref() else dupe("[object Object]"),
                .search_params => if (comptime feat.url) v.asCol().data.search_params.?.serialize() else dupe("[object Object]"),
                .regexp => if (comptime feat.regex) blk: {
                    const s = RegexBuiltin.formatRegex(v.asCol().data.regex.?);
                    defer s.drop();
                    break :blk dupe(s.asStr().bytes);
                } else dupe("[object Object]"),
                .bytes => blk: {
                    const s = NumberBuiltin.stringCall(&.{v.read()});
                    defer s.drop();
                    break :blk dupe(s.asStr().bytes);
                },
                .date => if (comptime feat.date) blk: {
                    const s = DateBuiltin.formatUtc(v.asCol().data.time_ms);
                    defer s.drop();
                    break :blk dupe(s.asStr().bytes);
                } else dupe("[object Object]"),
                else => dupe("[object Object]"),
            };
        }
        if (v.isCall()) return dupe("function () { [native code] }");
        var buf: [64]u8 = undefined;
        return dupe(Builtins.asText(v, &buf));
    }

    fn isUriReservedOrHash(b: u8) bool {
        return b == ';' or b == ',' or b == '/' or b == '?' or b == ':' or
            b == '@' or b == '&' or b == '=' or b == '+' or b == '$' or b == '#';
    }
    fn encodeUri(args: []const V, component: bool) V {
        defer Builtins.release(args);
        const raw = toStringOwned(Builtins.arg(args, 0));
        defer allocator.free(raw);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (raw) |b| {
            if (NodeQuerystring.isUnescaped(b) or (!component and isUriReservedOrHash(b)))
                out.append(allocator, b) catch @panic("out of memory")
            else
                out.appendSlice(allocator, &.{ '%', hex_upper[b >> 4], hex_upper[b & 0x0F] }) catch @panic("out of memory");
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn parseHexByte(s: []const u8, pos: usize) ?u8 {
        if (pos + 2 >= s.len or s[pos] != '%') return null;
        const hi = BufferBuiltin.hexNibble(s[pos + 1]) orelse return null;
        const lo = BufferBuiltin.hexNibble(s[pos + 2]) orelse return null;
        return (hi << 4) | lo;
    }
    fn decodeUri(args: []const V, component: bool) V {
        defer Builtins.release(args);
        const raw = toStringOwned(Builtins.arg(args, 0));
        defer allocator.free(raw);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] != '%') {
                out.append(allocator, raw[i]) catch @panic("out of memory");
                i += 1;
                continue;
            }
            const b0 = parseHexByte(raw, i) orelse return Flow.throwError("URIError", "URI malformed");
            if (b0 < 0x80) {
                if (!component and isUriReservedOrHash(b0)) out.appendSlice(allocator, raw[i .. i + 3]) catch @panic("out of memory") else out.append(allocator, b0) catch @panic("out of memory");
                i += 3;
                continue;
            }
            const seq_len: usize = if (b0 >= 0xC2 and b0 <= 0xDF) 2 else if (b0 >= 0xE0 and b0 <= 0xEF) 3 else if (b0 >= 0xF0 and b0 <= 0xF4) 4 else return Flow.throwError("URIError", "URI malformed");
            var seq: [4]u8 = .{ b0, 0, 0, 0 };
            var k: usize = 1;
            while (k < seq_len) : (k += 1) seq[k] = parseHexByte(raw, i + k * 3) orelse return Flow.throwError("URIError", "URI malformed");
            if (!std.unicode.utf8ValidateSlice(seq[0..seq_len])) return Flow.throwError("URIError", "URI malformed");
            out.appendSlice(allocator, seq[0..seq_len]) catch @panic("out of memory");
            i += seq_len * 3;
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn btoa(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return RtHelpers.throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"input\" argument must be specified");
        const s = toStringOwned(args[0]);
        defer allocator.free(s);
        var raw: std.ArrayList(u8) = .empty;
        defer raw.deinit(allocator);
        var i: usize = 0;
        while (i < s.len) {
            const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return invalidCharErr();
            if (i + n > s.len) return invalidCharErr();
            const cp = std.unicode.utf8Decode(s[i..][0..n]) catch return invalidCharErr();
            if (cp > 0xFF) return invalidCharErr();
            raw.append(allocator, @intCast(cp)) catch @panic("out of memory");
            i += n;
        }
        const out = allocator.alloc(u8, std.base64.standard.Encoder.calcSize(raw.items.len)) catch @panic("out of memory");
        _ = std.base64.standard.Encoder.encode(out, raw.items);
        return String.adopt(out);
    }

    fn stdB64Val(c: u8) ?u8 {
        if (c >= 'A' and c <= 'Z') return c - 'A';
        if (c >= 'a' and c <= 'z') return c - 'a' + 26;
        if (c >= '0' and c <= '9') return c - '0' + 52;
        if (c == '+') return 62;
        if (c == '/') return 63;
        return null;
    }
    fn atob(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) return RtHelpers.throwCodeError("TypeError", "ERR_MISSING_ARGS", "The \"input\" argument must be specified");
        const s = toStringOwned(args[0]);
        defer allocator.free(s);
        var clean: std.ArrayList(u8) = .empty;
        defer clean.deinit(allocator);
        for (s) |c| if (c != ' ' and c != '\t' and c != '\n' and c != '\r' and c != 0x0C) clean.append(allocator, c) catch @panic("out of memory");
        if (clean.items.len % 4 == 0) {
            if (clean.items.len > 0 and clean.items[clean.items.len - 1] == '=') clean.items.len -= 1;
            if (clean.items.len > 0 and clean.items[clean.items.len - 1] == '=') clean.items.len -= 1;
        }
        if (clean.items.len % 4 == 1) return invalidCharErr();
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var acc: u32 = 0;
        var bits: u5 = 0;
        for (clean.items) |c| {
            const val = stdB64Val(c) orelse return invalidCharErr();
            acc = (acc << 6) | val;
            bits += 6;
            if (bits >= 8) {
                bits -= 8;
                const b: u8 = @truncate(acc >> bits);
                if (b < 0x80) out.append(allocator, b) catch @panic("out of memory") else out.appendSlice(allocator, &.{ 0xC0 | (b >> 6), 0x80 | (b & 0x3F) }) catch @panic("out of memory");
            }
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn structuredClone(args: []const V) V {
        return NodeWorkerWire.structuredCloneArgs(args);
    }

    fn getRandomValues(args: []const V) V {
        if (!use_arc) fail("crypto.getRandomValues requires ARC");
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target.isCol() and (target.asCol().kind == .data_view or (target.asCol().kind == .typed_array and
            (target.asCol().data.typed_array.?.elem_kind == .float16 or target.asCol().data.typed_array.?.elem_kind == .float32 or target.asCol().data.typed_array.?.elem_kind == .float64))))
        {
            pending = RtHelpers.makeDomError("TypeMismatchError", "The ArrayBufferView's buffer type is not supported", 17);
            return .undef;
        }
        const slice: []u8 = if (target.isCol() and target.asCol().kind == .bytes)
            target.asCol().data.bytes.?.slice()
        else if (target.isCol() and target.asCol().kind == .typed_array)
            target.asCol().data.typed_array.?.byteSlice()
        else
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"typedArray\" argument must be an instance of integer TypedArray");
        if (slice.len > 65536) {
            pending = RtHelpers.makeDomError("QuotaExceededError", "The ArrayBufferView's byte length exceeds 65536", 22);
            return .undef;
        }
        NodeCrypto.fillRandom(slice);
        return target.read();
    }

    fn writeLine(bytes: []const u8, is_err: bool) void {
        if (is_err) {
            var sbuf: [1024]u8 = undefined;
            var err_w = std.Io.File.Writer.init(.stderr(), global_io, &sbuf);
            err_w.interface.writeAll(bytes) catch @panic("stderr");
            err_w.interface.writeByte('\n') catch @panic("stderr");
            err_w.interface.flush() catch @panic("stderr");
        } else {
            output.writeAll(bytes) catch @panic("stdout");
            output.writeByte('\n') catch @panic("stdout");
            output.flush() catch @panic("stdout");
        }
    }
    fn writeConsoleLine(bytes: []const u8, is_err: bool) void {
        ConsoleExtra.writeIndented(is_err, ConsoleExtra.group_depth, bytes);
    }
    fn consoleLog(args: []const V, is_err: bool) V {
        const txt = NodeUtil.format(args);
        defer txt.drop();
        writeConsoleLine(txt.asStr().bytes, is_err);
        return .undef;
    }
    fn consoleAssert(args: []const V) V {
        if (args.len > 0 and args[0].truthy()) {
            Builtins.release(args);
            return .undef;
        }
        if (args.len <= 1) {
            Builtins.release(args);
            writeConsoleLine("Assertion failed", true);
            return .undef;
        }
        args[0].drop();
        const rest = NodeUtil.format(args[1..]);
        defer rest.drop();
        const line = String.concat("Assertion failed: ", rest.asStr().bytes);
        defer line.drop();
        writeConsoleLine(line.asStr().bytes, true);
        return .undef;
    }
    fn consoleDir(args: []const V) V {
        defer Builtins.release(args);
        const txt = NodeUtil.inspect(&.{Builtins.arg(args, 0).read()});
        defer txt.drop();
        writeConsoleLine(txt.asStr().bytes, false);
        return .undef;
    }

    fn timerLabel(v: V) []u8 {
        return if (v.isUndef()) dupe("default") else toStringOwned(v);
    }
    fn warnTimer(label: []const u8, suffix: []const u8) void {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        out.appendSlice(allocator, "Timer '") catch @panic("out of memory");
        out.appendSlice(allocator, label) catch @panic("out of memory");
        out.appendSlice(allocator, suffix) catch @panic("out of memory");
        writeConsoleLine(out.items, true);
    }
    fn formatElapsed(label: []const u8, start_ns: i96, out: *std.ArrayList(u8)) void {
        const elapsed_ms = @as(f64, @floatFromInt(EventLoop.monotonicNs() - start_ns)) / 1_000_000.0;
        var buf: [64]u8 = undefined;
        out.appendSlice(allocator, label) catch @panic("out of memory");
        out.appendSlice(allocator, std.fmt.bufPrint(&buf, ": {d:.3}ms", .{elapsed_ms}) catch unreachable) catch @panic("out of memory");
    }
    fn consoleTime(args: []const V) V {
        defer Builtins.release(args);
        const label = timerLabel(Builtins.arg(args, 0));
        if (ConsoleTimers.find(label) != null) {
            warnTimer(label, "' already exists");
            allocator.free(label);
            return .undef;
        }
        ConsoleTimers.items.append(allocator, .{ .label = label, .start_ns = EventLoop.monotonicNs() }) catch @panic("out of memory");
        return .undef;
    }
    fn consoleTimeLog(args: []const V) V {
        const label = timerLabel(Builtins.arg(args, 0));
        defer allocator.free(label);
        const idx = ConsoleTimers.find(label) orelse {
            Builtins.release(args);
            warnTimer(label, "' does not exist");
            return .undef;
        };
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        formatElapsed(label, ConsoleTimers.items.items[idx].start_ns, &out);
        if (args.len > 1) {
            args[0].drop();
            const extra = NodeUtil.format(args[1..]);
            defer extra.drop();
            out.append(allocator, ' ') catch @panic("out of memory");
            out.appendSlice(allocator, extra.asStr().bytes) catch @panic("out of memory");
        } else Builtins.release(args);
        writeConsoleLine(out.items, false);
        return .undef;
    }
    fn consoleTimeEnd(args: []const V) V {
        defer Builtins.release(args);
        const label = timerLabel(Builtins.arg(args, 0));
        defer allocator.free(label);
        const idx = ConsoleTimers.find(label) orelse {
            warnTimer(label, "' does not exist");
            return .undef;
        };
        const slot = ConsoleTimers.items.orderedRemove(idx);
        defer allocator.free(slot.label);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        formatElapsed(label, slot.start_ns, &out);
        writeConsoleLine(out.items, false);
        return .undef;
    }
    fn cleanupConsoleTimers() void {
        ConsoleTimers.cleanup();
        ConsoleExtra.cleanup();
    }
};
