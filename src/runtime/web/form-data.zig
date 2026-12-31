// Native WHATWG FormData storage, methods, and multipart/form-data + urlencoded serialization/parsing.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BlobBuiltin = _zls.BlobBuiltin;
const BlobObj = _zls.BlobObj;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const HttpBody = _zls.HttpBody;
const IterMode = _zls.IterMode;
const RtHelpers = _zls.RtHelpers;
const SearchParams = _zls.SearchParams;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const FormDataObj = struct {
    const Entry = struct { name: []u8, value: V };

    entries: std.ArrayList(Entry) = .empty,

    fn create() *FormDataObj {
        const fd = allocator.create(FormDataObj) catch @panic("out of memory");
        fd.* = .{};
        return fd;
    }

    fn deinit(self: *FormDataObj) void {
        for (self.entries.items) |row| {
            allocator.free(row.name);
            row.value.drop();
        }

        self.entries.deinit(allocator);
        allocator.destroy(self);
    }

    fn clone(self: *const FormDataObj) *FormDataObj {
        const copy = create();
        for (self.entries.items) |row| {
            copy.entries.append(allocator, .{ .name = allocator.dupe(u8, row.name) catch @panic("out of memory"), .value = row.value.read() }) catch @panic("out of memory");
        }

        return copy;
    }

    fn reaches(self: *const FormDataObj, target: *Collection) bool {
        for (self.entries.items) |row| if (row.value.storage()) |node| if (node.reaches(target)) return true;
        return false;
    }

    fn makePairsArray(self: *const FormDataObj, mode: IterMode) V {
        var out: std.ArrayList(V) = .empty;
        defer out.deinit(allocator);
        for (self.entries.items) |row| {
            const item: V = switch (mode) {
                .keys => HttpBody.dupStr(row.name),
                .values => row.value.read(),
                .entries => Collection.make(true, &.{ HttpBody.dupStr(row.name), row.value.read() }),
            };
            out.append(allocator, item) catch @panic("out of memory");
        }

        return Collection.make(true, out.items);
    }
};

pub const FormDataBuiltin = struct {
    const eq = std.mem.eql;
    const boundary = "----JexFormBoundary7MA4YWxkTrZu0gW";

    fn create(args: []const V) V {
        defer Builtins.release(args);
        return Collection.makeFormData(FormDataObj.create());
    }

    fn adoptOwnedStr(bytes: []u8) V {
        if (bytes.len == 0) {
            allocator.free(bytes);
            return str("");
        }

        return String.adopt(bytes);
    }

    fn makeFileName(bytes: []u8) []u8 {
        if (bytes.len == 0) {
            allocator.free(bytes);
            return &.{};
        }

        return bytes;
    }

    fn makeEntryValue(val: V, filename_arg: V) ?V {
        if (val.isCol() and val.asCol().kind == .blob) {
            const src = val.asCol().data.blob.?;
            const fname = if (!filename_arg.isUndef()) makeFileName(RtHelpers.toWebString(filename_arg)) else BlobObj.dupeBytes(if (src.is_file) src.name else "blob");
            const lm: f64 = if (src.is_file) src.last_modified else DateBuiltin.dateNow(&.{}).asNum();
            const file_obj = allocator.create(BlobObj) catch @panic("out of memory");
            file_obj.* = .{ .data = BlobObj.dupeBytes(src.data), .mime = BlobObj.dupeBytes(src.mime), .is_file = true, .name = fname, .last_modified = lm };
            return Collection.makeBlob(file_obj);
        }

        if (!filename_arg.isUndef()) {
            _ = Flow.throwError("TypeError", "filename argument only allowed for Blob/File");
            return null;
        }

        return adoptOwnedStr(RtHelpers.toWebString(val));
    }

    fn getProperty(fd: *const FormDataObj, name: []const u8) V {
        _ = fd;
        const members = [_][]const u8{ "append", "delete", "get", "getAll", "has", "set", "keys", "values", "entries", "forEach" };
        for (members) |m| if (eq(u8, name, m)) fail("FormData methods require direct calls");
        return .undef;
    }

    fn forEachEntry(fd: *const FormDataObj, base: V, args: []const V) V {
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", "FormData.forEach callback must be a function");
        }

        if (args.len > 1 and !args[1].isUndef()) {
            fail("FormData.forEach thisArg is not supported");
        }

        const arr = fd.makePairsArray(.entries);
        defer arr.drop();
        for (arr.asCol().items) |pair| {
            cb.asCall().callback(&.{ pair.asCol().items[1], pair.asCol().items[0], base }).drop();
            if (pending != null) return .undef;
        }

        return .undef;
    }

    fn setEntry(fd: *FormDataObj, k: []u8, val: V) void {
        var replaced = false;
        var write: usize = 0;
        for (fd.entries.items) |row| {
            if (eq(u8, row.name, k)) {
                allocator.free(row.name);
                row.value.drop();
                if (!replaced) {
                    fd.entries.items[write] = .{ .name = k, .value = val };
                    write += 1;
                    replaced = true;
                }
            } else {
                fd.entries.items[write] = row;
                write += 1;
            }
        }

        fd.entries.items.len = write;
        if (!replaced) {
            fd.entries.append(allocator, .{ .name = k, .value = val }) catch @panic("out of memory");
        }
    }

    fn deleteEntry(fd: *FormDataObj, key: []const u8) void {
        var write: usize = 0;
        for (fd.entries.items) |row| {
            if (eq(u8, row.name, key)) {
                allocator.free(row.name);
                row.value.drop();
            } else {
                fd.entries.items[write] = row;
                write += 1;
            }
        }

        fd.entries.items.len = write;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const fd = base.asCol().data.form_data.?;
        if (comptime eq(u8, name, "append") or eq(u8, name, "set")) {
            if (!use_arc) fail("FormData mutation requires ARC");
            if (args.len < 2) {
                return Flow.throwError("TypeError", "FormData mutation requires at least 2 arguments");
            }

            const val = makeEntryValue(args[1], Builtins.arg(args, 2)) orelse return .undef;
            const k = RtHelpers.toWebString(args[0]);
            if (comptime eq(u8, name, "append")) {
                fd.entries.append(allocator, .{ .name = k, .value = val }) catch @panic("out of memory");
            } else {
                setEntry(fd, k, val);
            }

            return .undef;
        }

        if (comptime eq(u8, name, "delete")) {
            if (!use_arc) fail("FormData mutation requires ARC");
            if (args.len < 1) {
                return Flow.throwError("TypeError", "FormData.delete requires 1 argument");
            }

            const k = RtHelpers.toWebString(args[0]);
            defer allocator.free(k);
            deleteEntry(fd, k);
            return .undef;
        }

        if (comptime eq(u8, name, "get") or eq(u8, name, "has") or eq(u8, name, "getAll")) {
            if (args.len < 1) {
                return Flow.throwError("TypeError", "FormData lookup requires 1 argument");
            }

            const k = RtHelpers.toWebString(args[0]);
            defer allocator.free(k);
            if (comptime eq(u8, name, "getAll")) {
                var out: std.ArrayList(V) = .empty;
                defer out.deinit(allocator);
                for (fd.entries.items) |row| if (eq(u8, row.name, k)) out.append(allocator, row.value.read()) catch @panic("out of memory");
                return Collection.make(true, out.items);
            }

            for (fd.entries.items) |row| if (eq(u8, row.name, k)) return if (comptime eq(u8, name, "has")) boolean(true) else row.value.read();
            return if (comptime eq(u8, name, "has")) boolean(false) else V.nil;
        }

        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries")) {
            const mode: IterMode = if (comptime eq(u8, name, "keys")) .keys else if (comptime eq(u8, name, "values")) .values else .entries;
            const arr = fd.makePairsArray(mode);
            defer arr.drop();
            return Collection.makeIterator(arr.asCol(), .values);
        }

        if (comptime eq(u8, name, "forEach")) return forEachEntry(fd, base, args);
        fail("unsupported FormData method");
    }

    fn appendEscapedParam(out: *std.ArrayList(u8), s: []const u8) void {
        for (s) |c| {
            if (c == '\r') {
                out.appendSlice(allocator, "%0D") catch @panic("out of memory");
            } else if (c == '\n') {
                out.appendSlice(allocator, "%0A") catch @panic("out of memory");
            } else if (c == '"') {
                out.appendSlice(allocator, "%22") catch @panic("out of memory");
            } else {
                out.append(allocator, c) catch @panic("out of memory");
            }
        }
    }

    fn serializeMultipart(fd: *const FormDataObj) struct { bytes: []u8, content_type: []u8 } {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (fd.entries.items) |row| {
            out.appendSlice(allocator, "--" ++ boundary ++ "\r\nContent-Disposition: form-data; name=\"") catch @panic("out of memory");
            appendEscapedParam(&out, row.name);
            if (row.value.isCol() and row.value.asCol().kind == .blob) {
                const b = row.value.asCol().data.blob.?;
                out.appendSlice(allocator, "\"; filename=\"") catch @panic("out of memory");
                appendEscapedParam(&out, b.name);
                out.appendSlice(allocator, "\"\r\nContent-Type: ") catch @panic("out of memory");
                out.appendSlice(allocator, if (b.mime.len > 0) b.mime else "application/octet-stream") catch @panic("out of memory");
                out.appendSlice(allocator, "\r\n\r\n") catch @panic("out of memory");
                out.appendSlice(allocator, b.data) catch @panic("out of memory");
            } else {
                out.appendSlice(allocator, "\"\r\n\r\n") catch @panic("out of memory");
                out.appendSlice(allocator, row.value.asStr().bytes) catch @panic("out of memory");
            }

            out.appendSlice(allocator, "\r\n") catch @panic("out of memory");
        }

        out.appendSlice(allocator, "--" ++ boundary ++ "--\r\n") catch @panic("out of memory");
        return .{ .bytes = out.toOwnedSlice(allocator) catch @panic("out of memory"), .content_type = allocator.dupe(u8, "multipart/form-data; boundary=" ++ boundary) catch @panic("out of memory") };
    }

    fn unescapeParam(raw: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] == '%' and i + 2 < raw.len) {
                const seq = raw[i .. i + 3];
                const rep: ?u8 = if (std.ascii.eqlIgnoreCase(seq, "%22")) '"' else if (std.ascii.eqlIgnoreCase(seq, "%0D")) '\r' else if (std.ascii.eqlIgnoreCase(seq, "%0A")) '\n' else null;
                if (rep) |ch| {
                    out.append(allocator, ch) catch @panic("out of memory");
                    i += 3;
                    continue;
                }
            }

            if (raw[i] == '\\' and i + 1 < raw.len) {
                out.append(allocator, raw[i + 1]) catch @panic("out of memory");
                i += 2;
            } else {
                out.append(allocator, raw[i]) catch @panic("out of memory");
                i += 1;
            }
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn extractParam(header_val: []const u8, param_name: []const u8) ?[]const u8 {
        var pos: usize = 0;
        while (pos < header_val.len) {
            var semi = pos;
            var in_quote = false;
            while (semi < header_val.len) {
                if (header_val[semi] == '"' and (semi == pos or header_val[semi - 1] != '\\')) {
                    in_quote = !in_quote;
                } else if (header_val[semi] == ';' and !in_quote) {
                    break;
                }

                semi += 1;
            }

            const seg = std.mem.trim(u8, header_val[pos..semi], " \t");
            if (seg.len > param_name.len and std.ascii.startsWithIgnoreCase(seg, param_name)) {
                const rest = std.mem.trimStart(u8, seg[param_name.len..], " \t");
                if (rest.len > 0 and rest[0] == '=') {
                    var val = std.mem.trim(u8, rest[1..], " \t");
                    if (val.len >= 2 and val[0] == '"' and val[val.len - 1] == '"') {
                        val = val[1 .. val.len - 1];
                    }

                    return val;
                }
            }

            if (semi == header_val.len) break;
            pos = semi + 1;
        }

        return null;
    }

    fn parseUrlEncoded(body: []const u8) *FormDataObj {
        const fd = FormDataObj.create();
        if (body.len == 0) return fd;
        var pos: usize = 0;
        while (pos <= body.len) {
            const end = if (std.mem.indexOfScalar(u8, body[pos..], '&')) |rel| pos + rel else body.len;
            const seg = body[pos..end];
            if (seg.len > 0) {
                const eq_pos = std.mem.indexOfScalar(u8, seg, '=');
                const raw_k = if (eq_pos) |idx| seg[0..idx] else seg;
                const raw_v = if (eq_pos) |idx| seg[idx + 1 ..] else "";
                fd.entries.append(allocator, .{ .name = SearchParams.decodePercent(raw_k, true), .value = adoptOwnedStr(SearchParams.decodePercent(raw_v, true)) }) catch @panic("out of memory");
            }

            if (end == body.len) break;
            pos = end + 1;
        }

        return fd;
    }

    fn parseMultipartPart(fd: *FormDataObj, part: []const u8) void {
        const split_crlf = std.mem.indexOf(u8, part, "\r\n\r\n");
        const split_lf = std.mem.indexOf(u8, part, "\n\n");
        const use_crlf = if (split_crlf) |c| (if (split_lf) |l| c <= l else true) else false;
        const hdr_end = if (use_crlf) split_crlf.? else (split_lf orelse return);
        const headers_slice = part[0..hdr_end];
        const payload = part[hdr_end + (if (use_crlf) @as(usize, 4) else 2) ..];
        var disp_val: ?[]const u8 = null;
        var ct_val: ?[]const u8 = null;
        var pos: usize = 0;
        while (pos <= headers_slice.len) {
            const nl = std.mem.indexOfScalarPos(u8, headers_slice, pos, '\n') orelse headers_slice.len;
            const line = std.mem.trimEnd(u8, headers_slice[pos..nl], "\r");
            if (std.mem.indexOfScalar(u8, line, ':')) |colon| {
                const hname = std.mem.trim(u8, line[0..colon], " \t");
                const hval = std.mem.trim(u8, line[colon + 1 ..], " \t");
                if (std.ascii.eqlIgnoreCase(hname, "content-disposition")) disp_val = hval;
                if (std.ascii.eqlIgnoreCase(hname, "content-type")) ct_val = hval;
            }

            if (nl == headers_slice.len) break;
            pos = nl + 1;
        }

        const disp = disp_val orelse return;
        const field_name = unescapeParam(extractParam(disp, "name") orelse return);
        if (extractParam(disp, "filename")) |raw_fname| {
            const file_obj = allocator.create(BlobObj) catch @panic("out of memory");
            file_obj.* = .{
                .data = BlobObj.dupeBytes(payload),
                .mime = BlobBuiltin.normalizeType(ct_val orelse "text/plain"),
                .is_file = true,
                .name = makeFileName(unescapeParam(raw_fname)),
                .last_modified = DateBuiltin.dateNow(&.{}).asNum(),
            };
            fd.entries.append(allocator, .{ .name = field_name, .value = Collection.makeBlob(file_obj) }) catch @panic("out of memory");
        } else {
            fd.entries.append(allocator, .{ .name = field_name, .value = adoptOwnedStr(TextCodecBuiltin.decodeUtf8(payload, false).?) }) catch @panic("out of memory");
        }
    }

    fn parseMultipart(body: []const u8, bnd: []const u8) ?*FormDataObj {
        const delim = std.mem.concat(allocator, u8, &.{ "--", bnd }) catch @panic("out of memory");
        defer allocator.free(delim);
        const first = std.mem.indexOf(u8, body, delim) orelse return null;
        const fd = FormDataObj.create();
        var ok = false;
        defer if (!ok) fd.deinit();
        var cursor = first + delim.len;
        while (cursor < body.len) {
            if (cursor + 2 <= body.len and eq(u8, body[cursor .. cursor + 2], "--")) {
                ok = true;
                return fd;
            }

            while (cursor < body.len and (body[cursor] == ' ' or body[cursor] == '\t')) cursor += 1;
            if (cursor + 2 <= body.len and eq(u8, body[cursor .. cursor + 2], "\r\n")) {
                cursor += 2;
            } else if (cursor < body.len and body[cursor] == '\n') {
                cursor += 1;
            } else {
                return null;
            }

            const part_start = cursor;
            var search = part_start;
            var next_delim: ?usize = null;
            var part_end: usize = part_start;
            while (std.mem.indexOfPos(u8, body, search, delim)) |hit| {
                const after = hit + delim.len;
                const valid_after = after == body.len or (after + 2 <= body.len and eq(u8, body[after .. after + 2], "--")) or body[after] == '\r' or body[after] == '\n' or body[after] == ' ' or body[after] == '\t';
                if (valid_after and hit >= part_start + 1 and body[hit - 1] == '\n') {
                    part_end = if (hit >= part_start + 2 and body[hit - 2] == '\r') hit - 2 else hit - 1;
                    next_delim = hit;
                    break;
                }

                search = hit + 1;
            }

            const found = next_delim orelse return null;
            parseMultipartPart(fd, body[part_start..part_end]);
            cursor = found + delim.len;
        }

        return null;
    }

    fn parseFromBody(body: []const u8, content_type: ?[]const u8) ?*FormDataObj {
        const ct = content_type orelse {
            _ = Flow.throwError("TypeError", "Could not parse content as FormData");
            return null;
        };
        const semi = std.mem.indexOfScalar(u8, ct, ';') orelse ct.len;
        const essence = std.mem.trim(u8, ct[0..semi], " \t");
        if (std.ascii.eqlIgnoreCase(essence, "application/x-www-form-urlencoded")) {
            return parseUrlEncoded(body);
        }

        if (std.ascii.eqlIgnoreCase(essence, "multipart/form-data")) {
            const bnd = extractParam(ct[semi..], "boundary") orelse {
                _ = Flow.throwError("TypeError", "Could not parse content as FormData");
                return null;
            };
            if (bnd.len > 0) {
                if (parseMultipart(body, bnd)) |fd| return fd;
            }
        }

        _ = Flow.throwError("TypeError", "Could not parse content as FormData");
        return null;
    }
};
