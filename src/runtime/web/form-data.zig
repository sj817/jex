// Native WHATWG FormData storage, methods, and multipart/form-data + urlencoded serialization/parsing.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BlobObj = _zls.BlobObj;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DateBuiltin = _zls.DateBuiltin;
const Flow = _zls.Flow;
const FormDataCodec = _zls.FormDataCodec;
const HttpBody = _zls.HttpBody;
const IterMode = _zls.IterMode;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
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
            copy.entries.append(
                allocator,
                .{
                    .name = allocator.dupe(u8, row.name) catch @panic("out of memory"),
                    .value = row.value.read(),
                },
            ) catch @panic("out of memory");
        }

        return copy;
    }

    fn reaches(self: *const FormDataObj, target: *Collection) bool {
        for (self.entries.items) |row|
            if (row.value.storage()) |node|
                if (node.reaches(target))
                    return true;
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
            const fname = if (!filename_arg.isUndef())
                makeFileName(RtHelpers.toWebString(filename_arg))
            else
                BlobObj.dupeBytes(if (src.is_file)
                    src.name
                else
                    "blob");
            const lm: f64 = if (src.is_file)
                src.last_modified
            else
                DateBuiltin.dateNow(&.{}).asNum();
            const file_obj = allocator.create(BlobObj) catch @panic("out of memory");
            file_obj.* =
                .{
                    .data = BlobObj.dupeBytes(src.data),
                    .mime = BlobObj.dupeBytes(src.mime),
                    .is_file = true,
                    .name = fname,
                    .last_modified = lm,
                };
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
        const members =
            [_][]const u8{
                "append",
                "delete",
                "get",
                "getAll",
                "has",
                "set",
                "keys",
                "values",
                "entries",
                "forEach",
            };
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
                for (fd.entries.items) |row| if (eq(u8, row.name, k)) out.append(
                    allocator,
                    row.value.read(),
                ) catch @panic("out of memory");
                return Collection.make(true, out.items);
            }

            for (fd.entries.items) |row|
                if (eq(u8, row.name, k))
                    return if (comptime eq(u8, name, "has"))
                        boolean(true)
                    else
                        row.value.read();
            return if (comptime eq(u8, name, "has"))
                boolean(false)
            else
                V.nil;
        }

        if (comptime eq(u8, name, "keys") or eq(u8, name, "values") or eq(u8, name, "entries")) {
            const mode: IterMode = if (comptime eq(u8, name, "keys"))
                .keys
            else if (comptime eq(u8, name, "values"))
                .values
            else
                .entries;
            const arr = fd.makePairsArray(mode);
            defer arr.drop();
            return Collection.makeIterator(arr.asCol(), .values);
        }

        if (comptime eq(u8, name, "forEach")) return forEachEntry(fd, base, args);
        fail("unsupported FormData method");
    }

    pub const serializeMultipart = FormDataCodec.serializeMultipart;
    pub const parseFromBody = FormDataCodec.parseFromBody;
};
