// Native node:querystring and Web/Node global APIs (URI codecs, atob/btoa, structuredClone, crypto.getRandomValues, console.*).
const NodeQuerystring = struct {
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
        return switch (v) {
            .str => |s| s.bytes,
            .boolean => |b| if (b) "true" else "false",
            .num => |n| if (std.math.isFinite(n)) Builtins.asText(v, buf) else "",
            else => "",
        };
    }

    fn parse(args: []const V) V {
        defer Builtins.release(args);
        const input = Builtins.arg(args, 0);
        if (input != .str or input.str.bytes.len == 0) return Collection.make(false, &.{});
        const sep_v = Builtins.arg(args, 1);
        const eq_v = Builtins.arg(args, 2);
        const sep: []const u8 = if (sep_v == .str and sep_v.str.bytes.len > 0) sep_v.str.bytes else "&";
        const eq_s: []const u8 = if (eq_v == .str and eq_v.str.bytes.len > 0) eq_v.str.bytes else "=";
        var buckets: std.ArrayList(Bucket) = .empty;
        defer buckets.deinit(allocator);
        const s = input.str.bytes;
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
        if (obj != .collection or obj.collection.kind != .object or obj.collection.is_class) return str("");
        const sep_v = Builtins.arg(args, 1);
        const eq_v = Builtins.arg(args, 2);
        const sep: []const u8 = if (sep_v == .str and sep_v.str.bytes.len > 0) sep_v.str.bytes else "&";
        const eq_s: []const u8 = if (eq_v == .str and eq_v.str.bytes.len > 0) eq_v.str.bytes else "=";
        const order = Objects.ownIndices(obj.collection.items);
        defer allocator.free(order);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var buf: [64]u8 = undefined;
        var emitted: usize = 0;
        for (order) |pos| {
            const key = obj.collection.items[pos].str.bytes;
            const val = obj.collection.items[pos + 1];
            if (val == .collection and val.collection.kind == .array) {
                for (val.collection.items) |elem| emitPair(&out, &emitted, sep, eq_s, key, stringifyPrimitive(elem, &buf));
            } else emitPair(&out, &emitted, sep, eq_s, key, stringifyPrimitive(val, &buf));
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};

const WebGlobals = struct {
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
        if (v == .str) return dupe(v.str.bytes);
        if (v == .collection) {
            return switch (v.collection.kind) {
                .url => if (comptime feat.url) v.collection.url.?.formatHref() else dupe("[object Object]"),
                .search_params => if (comptime feat.url) v.collection.search_params.?.serialize() else dupe("[object Object]"),
                .regexp => if (comptime feat.regex) blk: {
                    const s = RegexBuiltin.formatRegex(v.collection.regex.?);
                    defer s.drop();
                    break :blk dupe(s.str.bytes);
                } else dupe("[object Object]"),
                .bytes => blk: {
                    const s = NumberBuiltin.stringCall(&.{v.read()});
                    defer s.drop();
                    break :blk dupe(s.str.bytes);
                },
                .date => if (comptime feat.date) blk: {
                    const s = DateBuiltin.formatUtc(v.collection.time_ms);
                    defer s.drop();
                    break :blk dupe(s.str.bytes);
                } else dupe("[object Object]"),
                else => dupe("[object Object]"),
            };
        }
        if (v == .callable) return dupe("function () { [native code] }");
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

    fn cloneCollection(c: *Collection, memo: *std.AutoHashMapUnmanaged(u64, V)) ?V {
        if (comptime feat.mc) {
            if (NodeNetWt39.isMarkedAsUncloneable(.{ .collection = c })) {
                pending = RtHelpers.makeDomError("DataCloneError", "Value could not be cloned", 25);
                return null;
            }
        }
        if (memo.get(c.id)) |cached| return cached.read();
        const copy: V = switch (c.kind) {
            .bigint => if (comptime feat.bigint) BigIntBuiltin.make(c.bigint.?.clone()) else unreachable,
            .date => Collection.makeDate(c.time_ms),
            .regexp => if (comptime feat.regex) blk: {
                const re_copy = c.regex.?.clone();
                re_copy.last_index = 0.0;
                break :blk Collection.makeRegex(re_copy);
            } else unreachable,
            .bytes => blk: {
                const view = c.bytes.?.cloneCopy();
                view.is_buffer = false;
                break :blk Collection.makeBytes(view);
            },
            .array_buffer => Collection.makeArrayBuffer(c.array_buffer.?.clone()),
            .typed_array => Collection.makeTypedArray(c.typed_array.?.clone()),
            .data_view => Collection.makeDataView(c.data_view.?.clone()),
            .blob => Collection.makeBlob(c.blob.?.clone()),
            .array => blk: {
                var pack: Pack = .{};
                defer pack.free();
                for (c.items) |item| {
                    pack.add(cloneVal(item, memo) orelse {
                        Builtins.release(pack.values.items);
                        return null;
                    });
                }
                break :blk Collection.make(true, pack.values.items);
            },
            .object => blk: {
                if (c.is_class) {
                    pending = RtHelpers.makeDomError("DataCloneError", "Class could not be cloned", 25);
                    return null;
                }
                var pack: Pack = .{};
                defer pack.free();
                var i: usize = 0;
                while (i < c.items.len) : (i += 2) {
                    if (c.items[i] != .str) continue;
                    const cloned = cloneVal(c.items[i + 1], memo) orelse {
                        Builtins.release(pack.values.items);
                        return null;
                    };
                    pack.add(c.items[i].read());
                    pack.add(cloned);
                }
                const obj = Collection.make(false, pack.values.items);
                obj.collection.is_error = c.is_error;
                obj.collection.is_dom_exception = c.is_dom_exception;
                break :blk obj;
            },
            .map, .set => blk: {
                const is_set = c.kind == .set;
                const tbl = Collection.makeTable(c.kind);
                for (c.table.?.entries.items) |row| {
                    if (!row.active) continue;
                    const ck = cloneVal(row.key, memo) orelse {
                        tbl.drop();
                        return null;
                    };
                    defer ck.drop();
                    const cv: V = if (is_set) .undef else (cloneVal(row.value, memo) orelse {
                        tbl.drop();
                        return null;
                    });
                    defer cv.drop();
                    tbl.collection.table.?.set(tbl.collection, ck, cv, is_set);
                }
                break :blk tbl;
            },
            else => {
                pending = RtHelpers.makeDomError("DataCloneError", "Value could not be cloned", 25);
                return null;
            },
        };
        memo.put(allocator, c.id, copy.read()) catch @panic("out of memory");
        return copy;
    }
    fn cloneVal(v: V, memo: *std.AutoHashMapUnmanaged(u64, V)) ?V {
        return switch (v) {
            .undef, .nil, .num, .boolean => v,
            .str => v.read(),
            .callable => blk: {
                pending = RtHelpers.makeDomError("DataCloneError", "Function could not be cloned", 25);
                break :blk null;
            },
            .collection => |c| cloneCollection(c, memo),
        };
    }
    fn structuredClone(args: []const V) V {
        defer Builtins.release(args);
        var memo: std.AutoHashMapUnmanaged(u64, V) = .empty;
        defer {
            var it = memo.valueIterator();
            while (it.next()) |val| val.drop();
            memo.deinit(allocator);
        }
        return cloneVal(Builtins.arg(args, 0), &memo) orelse .undef;
    }

    fn getRandomValues(args: []const V) V {
        if (!use_arc) fail("crypto.getRandomValues requires ARC");
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target == .collection and (target.collection.kind == .data_view or (target.collection.kind == .typed_array and
            (target.collection.typed_array.?.elem_kind == .float16 or target.collection.typed_array.?.elem_kind == .float32 or target.collection.typed_array.?.elem_kind == .float64))))
        {
            pending = RtHelpers.makeDomError("TypeMismatchError", "The ArrayBufferView's buffer type is not supported", 17);
            return .undef;
        }
        const slice: []u8 = if (target == .collection and target.collection.kind == .bytes)
            target.collection.bytes.?.slice()
        else if (target == .collection and target.collection.kind == .typed_array)
            target.collection.typed_array.?.byteSlice()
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
        writeConsoleLine(txt.str.bytes, is_err);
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
        const line = String.concat("Assertion failed: ", rest.str.bytes);
        defer line.drop();
        writeConsoleLine(line.str.bytes, true);
        return .undef;
    }
    fn consoleDir(args: []const V) V {
        defer Builtins.release(args);
        const txt = NodeUtil.inspect(&.{Builtins.arg(args, 0).read()});
        defer txt.drop();
        writeConsoleLine(txt.str.bytes, false);
        return .undef;
    }

    fn timerLabel(v: V) []u8 {
        return if (v == .undef) dupe("default") else toStringOwned(v);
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
            out.appendSlice(allocator, extra.str.bytes) catch @panic("out of memory");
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
