// Fetch API HttpBody, RequestObject, and RequestBuiltin.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AbortSignalObj = _zls.AbortSignalObj;
const ArrayBufferObj = _zls.ArrayBufferObj;
const BinaryViews = _zls.BinaryViews;
const BlobBuiltin = _zls.BlobBuiltin;
const BlobObj = _zls.BlobObj;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const ByteStorage = _zls.ByteStorage;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const FormDataBuiltin = _zls.FormDataBuiltin;
const HeadersObject = _zls.HeadersObject;
const JsonBuiltin = _zls.JsonBuiltin;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const WebStreams = _zls.WebStreams;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const HttpBody = struct {
    const Extracted =
        struct { bytes: []u8, content_type: ?[]const u8, owned_ct: ?[]u8 = null, has_body: bool };
    const eq = std.mem.eql;

    fn failType(msg: []const u8) bool {
        _ = Flow.throwError("TypeError", msg);
        return false;
    }

    fn dupStr(s: []const u8) V {
        return if (s.len == 0)
            str("")
        else
            String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
    }

    fn parseUrlArg(v: V) ?[]u8 {
        if (v.isCol() and v.asCol().kind == .url) {
            return v.asCol().data.url.?.formatHref();
        }

        if (v.isUndef() or v.isCol() or v.isCall()) {
            _ = Flow.throwError("TypeError", "Invalid URL");
            return null;
        }

        const raw = RtHelpers.toWebString(v);
        defer allocator.free(raw);
        const parsed = UrlBuiltin.parseUrl(raw, null) orelse {
            _ = Flow.throwError("TypeError", "Failed to parse URL");
            return null;
        };
        defer parsed.deinit();
        return parsed.formatHref();
    }

    fn setDefaultContentType(headers_col: *Collection, ct: ?[]const u8) void {
        if (ct) |val| {
            if (!headers_col.data.headers.?.hasName("content-type")) {
                _ = headers_col.data.headers.?.appendChecked("content-type", val);
            }
        }
    }

    fn extract(v: V) ?Extracted {
        if (v.isUndef() or v.isNil()) {
            return .{ .bytes = &.{}, .content_type = null, .has_body = false };
        }

        if (v.isStr()) {
            return .{
                .bytes = UrlObject.dupe(v.asStr().bytes),
                .content_type = "text/plain;charset=UTF-8",
                .has_body = true,
            };
        }

        if (v.isCol()) {
            if (v.asCol().kind == .search_params) {
                return .{
                    .bytes = v.asCol().data.search_params.?.serialize(),
                    .content_type = "application/x-www-form-urlencoded;charset=UTF-8",
                    .has_body = true,
                };
            }

            if (v.asCol().kind == .form_data) {
                const ser = FormDataBuiltin.serializeMultipart(v.asCol().data.form_data.?);
                return .{
                    .bytes = ser.bytes,
                    .content_type = ser.content_type,
                    .owned_ct = ser.content_type,
                    .has_body = true,
                };
            }

            if (v.asCol().kind == .blob) {
                const b = v.asCol().data.blob.?;
                return .{ .bytes = UrlObject.dupe(b.data), .content_type = if (b.mime.len > 0)
                    b.mime
                else
                    null, .has_body = true };
            }

            if (BinaryViews.extractBytes(v)) |bs| {
                return .{ .bytes = UrlObject.dupe(bs), .content_type = null, .has_body = true };
            }

            if (comptime feat.streams) {
                if (v.asCol().kind == .web_stream and v.asCol().data.web_stream.?.kind == .readable) {
                    const ws = v.asCol().data.web_stream.?;
                    var out: std.ArrayList(u8) = .empty;
                    defer out.deinit(allocator);
                    for (ws.r_queue.items) |chunk| {
                        if (BinaryViews.extractBytes(chunk)) |bs| {
                            out.appendSlice(allocator, bs) catch @panic("out of memory");
                        } else if (chunk.isStr()) {
                            out.appendSlice(allocator, chunk.asStr().bytes) catch @panic("out of memory");
                        }

                        chunk.drop();
                    }

                    ws.r_queue.clearRetainingCapacity();
                    ws.r_state = .closed;
                    return .{
                        .bytes = out.toOwnedSlice(allocator) catch @panic("out of memory"),
                        .content_type = null,
                        .has_body = true,
                    };
                }
            }

            if (v.asCol().kind == .url) {
                return .{
                    .bytes = v.asCol().data.url.?.formatHref(),
                    .content_type = "text/plain;charset=UTF-8",
                    .has_body = true,
                };
            }

            _ = Flow.throwError("TypeError", "Unsupported body type");
            return null;
        }

        if (v.isCall()) {
            _ = Flow.throwError("TypeError", "Unsupported body type");
            return null;
        }

        return .{
            .bytes = RtHelpers.toWebString(v),
            .content_type = "text/plain;charset=UTF-8",
            .has_body = true,
        };
    }

    fn consume(comptime name: []const u8, body: []const u8, headers_col: *Collection, body_used: *bool) V {
        if (!use_arc) fail("Promise and async require ARC");
        const p = Collection.makePromise();
        if (body_used.*) {
            PromiseBuiltin.rejectPromise(
                p.asCol(),
                Flow.makeNamedError("TypeError", str("Body is unusable")),
            );
            return p;
        }

        body_used.* = true;
        if (comptime eq(u8, name, "bytes")) {
            const copy = allocator.dupe(u8, body) catch @panic("out of memory");
            PromiseBuiltin.resolvePromise(p.asCol(), BufferBuiltin.makeFromRaw(copy, false));
            return p;
        }

        if (comptime eq(u8, name, "arrayBuffer")) {
            const copy = allocator.dupe(u8, body) catch @panic("out of memory");
            PromiseBuiltin.resolvePromise(
                p.asCol(),
                Collection.makeArrayBuffer(ArrayBufferObj.wrap(ByteStorage.adopt(copy))),
            );
            return p;
        }

        if (comptime eq(u8, name, "blob")) {
            const raw_ct = headers_col.data.headers.?.getJoined("content-type");
            defer if (raw_ct) |ct| allocator.free(ct);
            const mime: []u8 = if (raw_ct) |ct|
                BlobBuiltin.normalizeType(ct)
            else
                &.{};
            const blob = allocator.create(BlobObj) catch @panic("out of memory");
            blob.* = .{ .data = BlobObj.dupeBytes(body), .mime = mime };
            PromiseBuiltin.resolvePromise(p.asCol(), Collection.makeBlob(blob));
            return p;
        }

        if (comptime eq(u8, name, "formData")) {
            const raw_ct = headers_col.data.headers.?.getJoined("content-type");
            defer if (raw_ct) |ct| allocator.free(ct);
            if (FormDataBuiltin.parseFromBody(body, raw_ct)) |fd| {
                PromiseBuiltin.resolvePromise(p.asCol(), Collection.makeFormData(fd));
            } else {
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
            }

            return p;
        }

        const trimmed = if (body.len >= 3 and body[0] == 0xEF and body[1] == 0xBB and body[2] == 0xBF)
            body[3..]
        else
            body;
        const decoded = TextCodecBuiltin.decodeUtf8(trimmed, false).?;
        if (comptime eq(u8, name, "text")) {
            PromiseBuiltin.resolvePromise(p.asCol(), String.adopt(decoded));
            return p;
        }

        if (comptime eq(u8, name, "json")) {
            const parsed = JsonBuiltin.parse(&.{String.adopt(decoded)});
            if (pending != null) {
                parsed.drop();
                PromiseBuiltin.rejectPromise(p.asCol(), Flow.caught());
            } else PromiseBuiltin.resolvePromise(p.asCol(), parsed);
            return p;
        }

        fail("unsupported body method");
    }
};

pub const RequestObject = struct {
    url: []u8,
    method: []u8,
    headers_col: *Collection,
    body: []u8,
    has_body: bool,
    body_used: bool = false,
    redirect: []u8,
    signal_col: ?*Collection = null,

    fn deinit(self: *RequestObject) void {
        if (self.url.len > 0) allocator.free(self.url);
        if (self.method.len > 0) allocator.free(self.method);
        self.headers_col.drop();
        if (self.body.len > 0) allocator.free(self.body);
        if (self.redirect.len > 0) allocator.free(self.redirect);
        if (self.signal_col) |sc| sc.drop();
        allocator.destroy(self);
    }

    fn clone(self: *const RequestObject) *RequestObject {
        const r = allocator.create(RequestObject) catch @panic("out of memory");
        r.* = .{
            .url = UrlObject.dupe(self.url),
            .method = UrlObject.dupe(self.method),
            .headers_col = Collection.makeHeaders(self.headers_col.data.headers.?.clone()).asCol(),
            .body = UrlObject.dupe(self.body),
            .has_body = self.has_body,
            .redirect = UrlObject.dupe(self.redirect),
            .signal_col = if (self.signal_col) |sc| sc.read().asCol() else null,
        };
        return r;
    }

    fn reaches(self: *const RequestObject, target: *Collection) bool {
        if (self.signal_col) |sc| {
            if (sc.reaches(target)) return true;
        }
        return self.headers_col.reaches(target);
    }
};

pub const RequestBuiltin = struct {
    const eq = std.mem.eql;

    fn normalizeMethod(raw: []const u8) ?[]u8 {
        if (!HeadersObject.isValidName(raw)) return null;
        if (std.ascii.eqlIgnoreCase(raw, "connect") or std.ascii.eqlIgnoreCase(
            raw,
            "trace",
        ) or std.ascii.eqlIgnoreCase(raw, "track")) {
            return null;
        }

        for ([_][]const u8{ "GET", "POST", "PUT", "DELETE", "PATCH", "HEAD", "OPTIONS" }) |m| {
            if (std.ascii.eqlIgnoreCase(raw, m)) return UrlObject.dupe(m);
        }

        return UrlObject.dupe(raw);
    }

    fn initBase(input: V) ?*RequestObject {
        if (input.isCol() and input.asCol().kind == .http_request) {
            const src = input.asCol().data.http_request.?;
            if (src.body_used) {
                _ = Flow.throwError("TypeError", "Body is unusable");
                return null;
            }

            return src.clone();
        }

        const href = HttpBody.parseUrlArg(input) orelse return null;
        const r = allocator.create(RequestObject) catch @panic("out of memory");
        r.* = .{
            .url = href,
            .method = UrlObject.dupe("GET"),
            .headers_col = Collection.makeHeaders(HeadersObject.create()).asCol(),
            .body = &.{},
            .has_body = false,
            .redirect = UrlObject.dupe("follow"),
        };
        return r;
    }

    fn applyInit(r: *RequestObject, init_v: V) bool {
        if (init_v.isUndef() or init_v.isNil()) return true;
        if (!init_v.isCol() or init_v.asCol().kind != .object) {
            return HttpBody.failType("RequestInit must be an object");
        }

        const obj = init_v.asCol();
        if (obj.lookup("method")) |slot| {
            if (!slot.*.isUndef()) {
                const raw = RtHelpers.toWebString(slot.*);
                defer allocator.free(raw);
                UrlObject.replace(
                    &r.method,
                    normalizeMethod(raw) orelse return HttpBody.failType("Invalid HTTP method"),
                );
            }
        }

        if (obj.lookup("redirect")) |slot| {
            if (!slot.*.isUndef()) {
                const raw = RtHelpers.toWebString(slot.*);
                if (!eq(u8, raw, "follow") and !eq(u8, raw, "error") and !eq(u8, raw, "manual")) {
                    allocator.free(raw);
                    return HttpBody.failType("Invalid redirect mode");
                }

                UrlObject.replace(&r.redirect, raw);
            }
        }

        if (obj.lookup("headers")) |slot| {
            if (!slot.*.isUndef()) {
                const next_h = HeadersObject.create();
                if (!next_h.initFromValue(slot.*)) {
                    next_h.deinit();
                    return false;
                }

                r.headers_col.drop();
                r.headers_col = Collection.makeHeaders(next_h).asCol();
            }
        }

        if (obj.lookup("signal")) |slot| {
            if (!slot.*.isUndef() and !slot.*.isNil()) {
                if (!slot.*.isCol() or slot.*.asCol().kind != .abort_signal) {
                    return HttpBody.failType("RequestInit: Expected signal to be an AbortSignal instance");
                }
                if (r.signal_col) |old| old.drop();
                r.signal_col = slot.*.read().asCol();
            }
        }

        if (obj.lookup("body")) |slot| {
            if (!slot.*.isUndef()) {
                const ext = HttpBody.extract(slot.*) orelse return false;
                defer if (ext.owned_ct) |ct| allocator.free(ct);
                UrlObject.replace(&r.body, ext.bytes);
                r.has_body = ext.has_body;
                HttpBody.setDefaultContentType(r.headers_col, ext.content_type);
            }
        }

        return true;
    }

    fn build(input: V, init_v: V) ?*RequestObject {
        const r = initBase(input) orelse return null;
        var ok = false;
        defer if (!ok) r.deinit();
        if (!applyInit(r, init_v)) return null;
        if (r.has_body and (eq(u8, r.method, "GET") or eq(u8, r.method, "HEAD"))) {
            _ = Flow.throwError("TypeError", "Request with GET/HEAD method cannot have body");
            return null;
        }

        ok = true;
        return r;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        if (args.len < 1) {
            return Flow.throwError("TypeError", "Request requires at least 1 argument");
        }

        return if (build(Builtins.arg(args, 0), Builtins.arg(args, 1))) |r|
            Collection.makeHttpRequest(r)
        else
            .undef;
    }

    fn getProperty(r: *const RequestObject, name: []const u8) V {
        if (eq(u8, name, "url")) return HttpBody.dupStr(r.url);
        if (eq(u8, name, "method")) return HttpBody.dupStr(r.method);
        if (eq(u8, name, "headers")) return r.headers_col.read();
        if (eq(u8, name, "bodyUsed")) return boolean(r.body_used);
        if (eq(u8, name, "body")) {
            return if (r.has_body)
                (if (comptime feat.streams)
                    WebStreams.fromBytes(r.body)
                else
                    V.nil)
            else
                V.nil;
        }

        if (eq(u8, name, "redirect")) return HttpBody.dupStr(r.redirect);
        if (eq(u8, name, "signal"))
            return if (r.signal_col) |sc|
                sc.read()
            else
                Collection.makeAbortSignal(AbortSignalObj.create());
        if (eq(u8, name, "text") or eq(u8, name, "json") or eq(u8, name, "bytes") or eq(
            u8,
            name,
            "arrayBuffer",
        ) or eq(u8, name, "blob") or eq(u8, name, "formData") or eq(u8, name, "clone")) {
            fail("Request methods require direct calls");
        }

        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        const r = base.asCol().data.http_request.?;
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
                Collection.makeHttpRequest(r.clone());
        }

        fail("unsupported Request method");
    }
};
// @jex-rt:end
