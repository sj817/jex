// Fetch API ResponseObject and ResponseBuiltin.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const HeadersObject = _zls.HeadersObject;
const HttpBody = _zls.HttpBody;
const JsonBuiltin = _zls.JsonBuiltin;
const NumberBuiltin = _zls.NumberBuiltin;
const RtHelpers = _zls.RtHelpers;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ResponseObject = struct {
    status: u16,
    status_text: []u8,
    url: []u8,
    redirected: bool,
    is_error: bool,
    headers_col: *Collection,
    body: []u8,
    body_used: bool = false,

    fn createDefault() *ResponseObject {
        const r = allocator.create(ResponseObject) catch @panic("out of memory");
        r.* = .{
            .status = 200,
            .status_text = &.{},
            .url = &.{},
            .redirected = false,
            .is_error = false,
            .headers_col = Collection.makeHeaders(HeadersObject.create()).asCol(),
            .body = &.{},
        };
        return r;
    }

    fn deinit(self: *ResponseObject) void {
        if (self.status_text.len > 0) allocator.free(self.status_text);
        if (self.url.len > 0) allocator.free(self.url);
        self.headers_col.drop();
        if (self.body.len > 0) allocator.free(self.body);
        allocator.destroy(self);
    }

    fn clone(self: *const ResponseObject) *ResponseObject {
        const r = allocator.create(ResponseObject) catch @panic("out of memory");
        r.* = .{
            .status = self.status,
            .status_text = UrlObject.dupe(self.status_text),
            .url = UrlObject.dupe(self.url),
            .redirected = self.redirected,
            .is_error = self.is_error,
            .headers_col = Collection.makeHeaders(self.headers_col.data.headers.?.clone()).asCol(),
            .body = UrlObject.dupe(self.body),
        };
        return r;
    }

    fn reaches(self: *const ResponseObject, target: *Collection) bool {
        return self.headers_col.reaches(target);
    }
};

pub const ResponseBuiltin = struct {
    const eq = std.mem.eql;

    fn isNullBodyStatus(status: u16) bool {
        return status == 204 or status == 205 or status == 304;
    }

    fn parseInit(r: *ResponseObject, init_v: V) bool {
        if (init_v.isUndef() or init_v.isNil()) return true;
        if (init_v.isCol() and init_v.asCol().kind == .http_response) {
            const src = init_v.asCol().data.http_response.?;
            r.status = src.status;
            UrlObject.replace(&r.status_text, UrlObject.dupe(src.status_text));
            return r.headers_col.data.headers.?.initFromValue(V.makeCol(src.headers_col));
        }

        if (!init_v.isCol() or init_v.asCol().kind != .object) {
            return HttpBody.failType("ResponseInit must be an object");
        }

        const obj = init_v.asCol();
        if (obj.lookup("status")) |slot| {
            if (!slot.*.isUndef()) {
                const raw = NumberBuiltin.toNumber(slot.*);
                if (!std.math.isFinite(raw) or @trunc(raw) < 200.0 or @trunc(raw) > 599.0) {
                    _ = Flow.throwError("RangeError", "Response status must be in 200..599");
                    return false;
                }

                r.status = @intFromFloat(@trunc(raw));
            }
        }

        if (obj.lookup("statusText")) |slot| {
            if (!slot.*.isUndef()) {
                const raw = RtHelpers.toWebString(slot.*);
                for (raw) |c| if (c == 0 or c == '\r' or c == '\n') {
                    allocator.free(raw);
                    return HttpBody.failType("Invalid statusText");
                };
                UrlObject.replace(&r.status_text, raw);
            }
        }

        if (obj.lookup("headers")) |slot| {
            if (!slot.*.isUndef()) {
                if (!r.headers_col.data.headers.?.initFromValue(slot.*)) return false;
            }
        }

        return true;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const r = ResponseObject.createDefault();
        var ok = false;
        defer if (!ok) r.deinit();
        if (!parseInit(r, Builtins.arg(args, 1))) return .undef;
        const ext = HttpBody.extract(Builtins.arg(args, 0)) orelse return .undef;
        defer if (ext.owned_ct) |ct| allocator.free(ct);
        if (ext.has_body and isNullBodyStatus(r.status)) {
            if (ext.bytes.len > 0) allocator.free(ext.bytes);
            return Flow.throwError("TypeError", "Response with null body status cannot have body");
        }

        r.body = ext.bytes;
        HttpBody.setDefaultContentType(r.headers_col, ext.content_type);
        ok = true;
        return Collection.makeHttpResponse(r);
    }

    fn jsonStatic(args: []const V) V {
        defer Builtins.release(args);
        const json_v = JsonBuiltin.stringify(&.{Builtins.arg(args, 0).read()});
        if (pending != null) {
            json_v.drop();
            return .undef;
        }

        defer json_v.drop();
        if (!json_v.isStr()) return Flow.throwError("TypeError", "Value is not JSON serializable");
        const r = ResponseObject.createDefault();
        var ok = false;
        defer if (!ok) r.deinit();
        if (!parseInit(r, Builtins.arg(args, 1))) return .undef;
        if (isNullBodyStatus(r.status)) {
            return Flow.throwError("TypeError", "Response with null body status cannot have body");
        }

        r.body = UrlObject.dupe(json_v.asStr().bytes);
        HttpBody.setDefaultContentType(r.headers_col, "application/json");
        ok = true;
        return Collection.makeHttpResponse(r);
    }

    fn redirectStatic(args: []const V) V {
        defer Builtins.release(args);
        const href = HttpBody.parseUrlArg(Builtins.arg(args, 0)) orelse return .undef;
        defer allocator.free(href);
        var status: u16 = 302;
        if (args.len > 1 and !args[1].isUndef()) {
            const raw_s = NumberBuiltin.toNumber(args[1]);
            const trunc = @trunc(raw_s);
            if (!std.math.isFinite(raw_s) or (trunc != 301.0 and trunc != 302.0 and trunc != 303.0 and
                trunc != 307.0 and trunc != 308.0))
            {
                return Flow.throwError("RangeError", "Invalid redirect status");
            }

            status = @intFromFloat(trunc);
        }

        const r = ResponseObject.createDefault();
        r.status = status;
        _ = r.headers_col.data.headers.?.appendChecked("location", href);
        return Collection.makeHttpResponse(r);
    }

    fn errorStatic(args: []const V) V {
        defer Builtins.release(args);
        const r = ResponseObject.createDefault();
        r.status = 0;
        r.is_error = true;
        return Collection.makeHttpResponse(r);
    }

    fn getProperty(r: *const ResponseObject, name: []const u8) V {
        if (eq(u8, name, "status")) return num(@floatFromInt(r.status));
        if (eq(u8, name, "statusText")) return HttpBody.dupStr(r.status_text);
        if (eq(u8, name, "ok")) return boolean(r.status >= 200 and r.status <= 299);
        if (eq(u8, name, "url")) return HttpBody.dupStr(r.url);
        if (eq(u8, name, "redirected")) return boolean(r.redirected);
        if (eq(u8, name, "type"))
            return str(if (r.is_error)
                "error"
            else
                "default");
        if (eq(u8, name, "headers")) return r.headers_col.read();
        if (eq(u8, name, "bodyUsed")) return boolean(r.body_used);
        if (eq(u8, name, "body")) {
            return if (r.body.len > 0)
                (if (comptime feat.streams)
                    WebStreams.fromBytes(r.body)
                else
                    V.nil)
            else
                V.nil;
        }

        if (eq(u8, name, "text") or eq(u8, name, "json") or eq(u8, name, "bytes") or eq(
            u8,
            name,
            "arrayBuffer",
        ) or eq(u8, name, "blob") or eq(u8, name, "formData") or eq(u8, name, "clone")) {
            fail("Response methods require direct calls");
        }

        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        const r = base.asCol().data.http_response.?;
        if (comptime eq(u8, name, "text") or eq(u8, name, "json") or eq(u8, name, "bytes") or eq(
            u8,
            name,
            "arrayBuffer",
        ) or eq(u8, name, "blob") or eq(u8, name, "formData")) {
            return HttpBody.consume(name, r.body, r.headers_col, &r.body_used);
        }

        if (comptime eq(u8, name, "clone")) {
            return if (r.body_used)
                Flow.throwError("TypeError", "Body is unusable")
            else
                Collection.makeHttpResponse(r.clone());
        }

        fail("unsupported Response method");
    }
};

// @jex-rt:end
