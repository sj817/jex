// FormData multipart/urlencoded serialization and parsing helpers.
// Native WHATWG FormData storage, methods, and multipart/form-data + urlencoded serialization/parsing.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BlobBuiltin = _zls.BlobBuiltin;
const BlobObj = _zls.BlobObj;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const FormDataBuiltin = _zls.FormDataBuiltin;
const FormDataObj = _zls.FormDataObj;
const SearchParams = _zls.SearchParams;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const FormDataCodec = struct {
    const eq = FormDataBuiltin.eq;
    const boundary = FormDataBuiltin.boundary;
    const adoptOwnedStr = FormDataBuiltin.adoptOwnedStr;
    const makeFileName = FormDataBuiltin.makeFileName;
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
            out.appendSlice(
                allocator,
                "--" ++ boundary ++ "\r\nContent-Disposition: form-data; name=\"",
            ) catch @panic("out of memory");
            appendEscapedParam(&out, row.name);
            if (row.value.isCol() and row.value.asCol().kind == .blob) {
                const b = row.value.asCol().data.blob.?;
                out.appendSlice(allocator, "\"; filename=\"") catch @panic("out of memory");
                appendEscapedParam(&out, b.name);
                out.appendSlice(allocator, "\"\r\nContent-Type: ") catch @panic("out of memory");
                out.appendSlice(allocator, if (b.mime.len > 0)
                    b.mime
                else
                    "application/octet-stream") catch @panic("out of memory");
                out.appendSlice(allocator, "\r\n\r\n") catch @panic("out of memory");
                out.appendSlice(allocator, b.data) catch @panic("out of memory");
            } else {
                out.appendSlice(allocator, "\"\r\n\r\n") catch @panic("out of memory");
                out.appendSlice(allocator, row.value.asStr().bytes) catch @panic("out of memory");
            }

            out.appendSlice(allocator, "\r\n") catch @panic("out of memory");
        }

        out.appendSlice(allocator, "--" ++ boundary ++ "--\r\n") catch @panic("out of memory");
        return .{ .bytes = out.toOwnedSlice(allocator) catch
            @panic("out of memory"), .content_type = allocator.dupe(
            u8,
            "multipart/form-data; boundary=" ++ boundary,
        ) catch @panic("out of memory") };
    }

    fn unescapeParam(raw: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var i: usize = 0;
        while (i < raw.len) {
            if (raw[i] == '%' and i + 2 < raw.len) {
                const seq = raw[i .. i + 3];
                const rep: ?u8 = if (std.ascii.eqlIgnoreCase(seq, "%22"))
                    '"'
                else if (std.ascii.eqlIgnoreCase(seq, "%0D"))
                    '\r'
                else if (std.ascii.eqlIgnoreCase(seq, "%0A"))
                    '\n'
                else
                    null;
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
            const end = if (std.mem.indexOfScalar(u8, body[pos..], '&')) |rel|
                pos + rel
            else
                body.len;
            const seg = body[pos..end];
            if (seg.len > 0) {
                const eq_pos = std.mem.indexOfScalar(u8, seg, '=');
                const raw_k = if (eq_pos) |idx| seg[0..idx] else seg;
                const raw_v = if (eq_pos) |idx| seg[idx + 1 ..] else "";
                fd.entries.append(
                    allocator,
                    .{
                        .name = SearchParams.decodePercent(raw_k, true),
                        .value = adoptOwnedStr(SearchParams.decodePercent(raw_v, true)),
                    },
                ) catch @panic("out of memory");
            }

            if (end == body.len) break;
            pos = end + 1;
        }

        return fd;
    }

    fn parseMultipartPart(fd: *FormDataObj, part: []const u8) void {
        const split_crlf = std.mem.indexOf(u8, part, "\r\n\r\n");
        const split_lf = std.mem.indexOf(u8, part, "\n\n");
        const use_crlf = if (split_crlf) |c|
            (if (split_lf) |l|
                c <= l
            else
                true)
        else
            false;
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
            fd.entries.append(
                allocator,
                .{ .name = field_name, .value = Collection.makeBlob(file_obj) },
            ) catch @panic("out of memory");
        } else {
            fd.entries.append(
                allocator,
                .{ .name = field_name, .value = adoptOwnedStr(TextCodecBuiltin.decodeUtf8(
                    payload,
                    false,
                ).?) },
            ) catch @panic("out of memory");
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
                const valid_after = after == body.len or
                    (after + 2 <= body.len and eq(u8, body[after .. after + 2], "--")) or
                    body[after] == '\r' or body[after] == '\n' or body[after] == ' ' or body[after] == '\t';
                if (valid_after and hit >= part_start + 1 and body[hit - 1] == '\n') {
                    part_end = if (hit >= part_start + 2 and body[hit - 2] == '\r')
                        hit - 2
                    else
                        hit - 1;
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
