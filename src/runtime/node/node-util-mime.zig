// Native node:util MIMEParams and MIMEType implementations (MimeParamsObj, MimeTypeObj).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const IterMode = _zls.IterMode;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
const boolean = _zls.boolean;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

// @jex-rt:begin
const MimeParamEntry = struct {
    key: []u8,
    value: []u8,
};

pub const MimeParamsObj = struct {
    const eq = std.mem.eql;

    entries: std.ArrayList(MimeParamEntry) = .empty,

    fn create() *MimeParamsObj {
        const obj = allocator.create(MimeParamsObj) catch @panic("out of memory");
        obj.* = .{};
        return obj;
    }

    fn deinit(self: *MimeParamsObj) void {
        for (self.entries.items) |row| {
            RtHelpers.freeBytes(allocator, row.key);
            RtHelpers.freeBytes(allocator, row.value);
        }
        self.entries.deinit(allocator);
        allocator.destroy(self);
    }

    fn clone(self: *const MimeParamsObj) *MimeParamsObj {
        const copy = create();
        for (self.entries.items) |row| {
            copy.entries.append(allocator, .{
                .key = RtHelpers.dupeBytes(allocator, row.key),
                .value = RtHelpers.dupeBytes(allocator, row.value),
            }) catch @panic("out of memory");
        }
        return copy;
    }

    fn isHttpToken(s: []const u8) bool {
        if (s.len == 0) return false;
        for (s) |c| {
            const ok = (c >= '0' and c <= '9') or (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or
                std.mem.indexOfScalar(u8, "!#$%&'*+-.^_`|~", c) != null;
            if (!ok) return false;
        }
        return true;
    }

    fn isHttpQuotedStringToken(s: []const u8) bool {
        for (s) |c| {
            if (c != '\t' and (c < 0x20 or c == 0x7F)) return false;
        }
        return true;
    }

    fn lowerDupe(s: []const u8) []u8 {
        if (s.len == 0) return &.{};
        const out = allocator.alloc(u8, s.len) catch @panic("out of memory");
        for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
        return out;
    }

    fn hasKey(self: *const MimeParamsObj, key: []const u8) bool {
        for (self.entries.items) |row| {
            if (std.ascii.eqlIgnoreCase(row.key, key)) return true;
        }
        return false;
    }

    fn serialize(self: *const MimeParamsObj) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (self.entries.items, 0..) |row, idx| {
            if (idx > 0) out.append(allocator, ';') catch @panic("out of memory");
            out.appendSlice(allocator, row.key) catch @panic("out of memory");
            out.append(allocator, '=') catch @panic("out of memory");
            if (isHttpToken(row.value)) {
                out.appendSlice(allocator, row.value) catch @panic("out of memory");
            } else {
                out.append(allocator, '"') catch @panic("out of memory");
                for (row.value) |c| {
                    if (c == '"' or c == '\\') {
                        out.append(allocator, '\\') catch @panic("out of memory");
                    }
                    out.append(allocator, c) catch @panic("out of memory");
                }
                out.append(allocator, '"') catch @panic("out of memory");
            }
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn getProperty(self: *const MimeParamsObj, name: []const u8) V {
        _ = self;
        for ([_][]const u8{ "get", "set", "has", "delete", "keys", "values", "entries", "toString" }) |m| {
            if (eq(u8, name, m)) fail("MIMEParams methods require direct calls");
        }
        return .undef;
    }

    fn setParam(self: *MimeParamsObj, key_raw: []const u8, val_raw: []const u8) V {
        if (!isHttpToken(key_raw) or !isHttpQuotedStringToken(val_raw)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Invalid MIME parameter name or value",
            );
        }
        const key_low = lowerDupe(key_raw);
        for (self.entries.items) |*row| {
            if (eq(u8, row.key, key_low)) {
                RtHelpers.freeBytes(allocator, key_low);
                RtHelpers.replaceStr(&row.value, val_raw);
                return .undef;
            }
        }
        self.entries.append(
            allocator,
            .{ .key = key_low, .value = RtHelpers.dupeBytes(allocator, val_raw) },
        ) catch
            @panic("out of memory");
        return .undef;
    }

    fn makeIter(self: *const MimeParamsObj, mode: IterMode) V {
        var pack: Pack = .{};
        defer pack.free();
        for (self.entries.items) |row| {
            pack.add(switch (mode) {
                .keys => RtHelpers.makeStr(row.key),
                .values => RtHelpers.makeStr(row.value),
                .entries => Collection.make(
                    true,
                    &.{ RtHelpers.makeStr(row.key), RtHelpers.makeStr(row.value) },
                ),
            });
        }
        const arr = Collection.make(true, pack.values.items);
        defer arr.drop();
        return Collection.makeIterator(arr.asCol(), .values);
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        const self = base.asCol().data.mime_params.?;
        if (comptime eq(u8, name, "toString")) return String.adopt(self.serialize());
        if (comptime eq(u8, name, "keys")) return self.makeIter(.keys);
        if (comptime eq(u8, name, "values")) return self.makeIter(.values);
        if (comptime eq(u8, name, "entries")) return self.makeIter(.entries);
        if (comptime eq(u8, name, "get") or eq(u8, name, "has") or eq(u8, name, "delete")) {
            if (args.len < 1) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_MISSING_ARGS",
                    "The \"name\" argument must be specified",
                );
            }
            const key = WebGlobals.toStringOwned(args[0]);
            defer allocator.free(key);
            if (comptime eq(u8, name, "has")) return boolean(self.hasKey(key));
            if (comptime eq(u8, name, "get")) {
                for (self.entries.items) |row| {
                    if (std.ascii.eqlIgnoreCase(row.key, key)) return RtHelpers.makeStr(row.value);
                }
                return V.nil;
            }
            if (!use_arc) fail("MIMEParams mutation requires ARC");
            for (self.entries.items, 0..) |row, idx| {
                if (std.ascii.eqlIgnoreCase(row.key, key)) {
                    RtHelpers.freeBytes(allocator, row.key);
                    RtHelpers.freeBytes(allocator, row.value);
                    _ = self.entries.orderedRemove(idx);
                    break;
                }
            }
            return .undef;
        }
        if (comptime eq(u8, name, "set")) {
            if (!use_arc) fail("MIMEParams mutation requires ARC");
            if (args.len < 2) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_MISSING_ARGS",
                    "The \"name\" and \"value\" arguments must be specified",
                );
            }
            const k = WebGlobals.toStringOwned(args[0]);
            defer allocator.free(k);
            const v = WebGlobals.toStringOwned(args[1]);
            defer allocator.free(v);
            return self.setParam(k, v);
        }
        fail("unsupported MIMEParams method");
    }
};

pub const MimeTypeObj = struct {
    const eq = std.mem.eql;

    mime_type: []u8,
    subtype: []u8,
    params_col: *Collection,

    fn deinit(self: *MimeTypeObj) void {
        RtHelpers.freeBytes(allocator, self.mime_type);
        RtHelpers.freeBytes(allocator, self.subtype);
        self.params_col.drop();
        allocator.destroy(self);
    }

    fn reaches(self: *const MimeTypeObj, target: *Collection) bool {
        return self.params_col.reaches(target);
    }

    fn clone(self: *const MimeTypeObj) *MimeTypeObj {
        const copy = allocator.create(MimeTypeObj) catch @panic("out of memory");
        copy.* = .{
            .mime_type = RtHelpers.dupeBytes(allocator, self.mime_type),
            .subtype = RtHelpers.dupeBytes(allocator, self.subtype),
            .params_col = Collection.makePtr(
                .mime_params,
                "mime_params",
                self.params_col.data.mime_params.?.clone(),
            ).asCol(),
        };
        return copy;
    }

    fn parseQuotedParamValue(s: []const u8, pos: *usize) []u8 {
        var idx = pos.* + 1;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        while (idx < s.len) {
            const c = s[idx];
            if (c == '\\') {
                if (idx + 1 < s.len) {
                    out.append(allocator, s[idx + 1]) catch @panic("out of memory");
                    idx += 2;
                } else {
                    out.append(allocator, '\\') catch @panic("out of memory");
                    idx += 1;
                }
                continue;
            }
            if (c == '"') {
                idx += 1;
                break;
            }
            out.append(allocator, c) catch @panic("out of memory");
            idx += 1;
        }
        while (idx < s.len and s[idx] != ';') idx += 1;
        pos.* = idx;
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn parseParamsInto(params: *MimeParamsObj, s: []const u8, start_pos: usize) void {
        var pos = start_pos;
        while (pos < s.len) {
            if (s[pos] == ';') pos += 1;
            while (pos < s.len and (s[pos] == ' ' or s[pos] == '\t' or s[pos] == '\r' or s[pos] == '\n')) {
                pos += 1;
            }
            if (pos >= s.len) break;
            const name_start = pos;
            while (pos < s.len and s[pos] != ';' and s[pos] != '=') pos += 1;
            const raw_name = s[name_start..pos];
            if (pos >= s.len) break;
            if (s[pos] == ';') continue;
            pos += 1;
            if (pos >= s.len) break;
            const is_quoted = s[pos] == '"';
            const val_owned: []u8 = if (is_quoted)
                parseQuotedParamValue(s, &pos)
            else blk: {
                const vstart = pos;
                while (pos < s.len and s[pos] != ';') pos += 1;
                break :blk allocator.dupe(u8, std.mem.trimEnd(u8, s[vstart..pos], " \t\r\n")) catch
                    @panic("out of memory");
            };
            if ((is_quoted or val_owned.len > 0) and
                MimeParamsObj.isHttpToken(raw_name) and
                MimeParamsObj.isHttpQuotedStringToken(val_owned) and
                !params.hasKey(raw_name))
            {
                params.entries.append(
                    allocator,
                    .{ .key = MimeParamsObj.lowerDupe(raw_name), .value = val_owned },
                ) catch
                    @panic("out of memory");
            } else allocator.free(val_owned);
        }
    }

    fn parseInput(raw: []const u8) ?*MimeTypeObj {
        const s = std.mem.trim(u8, raw, " \t\r\n");
        const slash = std.mem.indexOfScalar(u8, s, '/') orelse return null;
        const type_raw = s[0..slash];
        if (!MimeParamsObj.isHttpToken(type_raw)) return null;
        const after_slash = slash + 1;
        const semi_rel = std.mem.indexOfScalar(u8, s[after_slash..], ';');
        const sub_end = if (semi_rel) |r| after_slash + r else s.len;
        const sub_raw = std.mem.trimEnd(u8, s[after_slash..sub_end], " \t\r\n");
        if (!MimeParamsObj.isHttpToken(sub_raw)) return null;
        const params = MimeParamsObj.create();
        if (semi_rel != null) parseParamsInto(params, s, sub_end);
        const obj = allocator.create(MimeTypeObj) catch @panic("out of memory");
        obj.* = .{
            .mime_type = MimeParamsObj.lowerDupe(type_raw),
            .subtype = MimeParamsObj.lowerDupe(sub_raw),
            .params_col = Collection.makePtr(.mime_params, "mime_params", params).asCol(),
        };
        return obj;
    }

    fn formatFull(self: *const MimeTypeObj) []u8 {
        const ps = self.params_col.data.mime_params.?.serialize();
        defer allocator.free(ps);
        if (ps.len == 0) {
            return std.mem.concat(allocator, u8, &.{ self.mime_type, "/", self.subtype }) catch
                @panic("out of memory");
        }
        return std.mem.concat(allocator, u8, &.{ self.mime_type, "/", self.subtype, ";", ps }) catch
            @panic("out of memory");
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        if (args.len == 0) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_MISSING_ARGS",
                "The \"input\" argument must be specified",
            );
        }
        const raw: []u8 = if (args[0].isCol() and args[0].asCol().kind == .mime_type)
            args[0].asCol().data.mime_type.?.formatFull()
        else
            WebGlobals.toStringOwned(args[0]);
        defer allocator.free(raw);
        const obj = parseInput(raw) orelse
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_MIME_SYNTAX", "Invalid MIME type");
        return Collection.makePtr(.mime_type, "mime_type", obj);
    }

    fn getProperty(self: *const MimeTypeObj, name: []const u8) V {
        if (eq(u8, name, "type")) return RtHelpers.makeStr(self.mime_type);
        if (eq(u8, name, "subtype")) return RtHelpers.makeStr(self.subtype);
        if (eq(u8, name, "essence")) {
            const parts = &.{ self.mime_type, "/", self.subtype };
            return String.adopt(std.mem.concat(allocator, u8, parts) catch @panic("out of memory"));
        }
        if (eq(u8, name, "params")) return self.params_col.read();
        if (eq(u8, name, "toString") or eq(u8, name, "toJSON")) {
            fail("MIMEType methods require direct calls");
        }
        return .undef;
    }

    fn setProperty(self: *MimeTypeObj, name: []const u8, value: V) void {
        if (!eq(u8, name, "type") and !eq(u8, name, "subtype")) return;
        const raw = WebGlobals.toStringOwned(value);
        defer allocator.free(raw);
        if (!MimeParamsObj.isHttpToken(raw)) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "Invalid MIME type or subtype",
            );
            return;
        }
        const lowered = MimeParamsObj.lowerDupe(raw);
        if (eq(u8, name, "type")) {
            RtHelpers.adoptStr(&self.mime_type, lowered);
        } else {
            RtHelpers.adoptStr(&self.subtype, lowered);
        }
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "toJSON")) {
            return String.adopt(base.asCol().data.mime_type.?.formatFull());
        }
        fail("unsupported MIMEType method");
    }
};
// @jex-rt:end
