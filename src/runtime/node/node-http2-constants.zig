// Native node:http2 constants, default settings, and header/authority codecs.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Microtasks = _zls.Microtasks;
const NetEventList = _zls.NetEventList;
const NodeHttp2Io = _zls.NodeHttp2Io;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const formatIp = _zls.formatIp;
const makeAddrObj = _zls.makeAddrObj;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeHttp2Constants = struct {
    fn constants(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(false, &.{
            str("NGHTTP2_SESSION_SERVER"),               num(0),                 str("NGHTTP2_SESSION_CLIENT"),          num(1),               str("NGHTTP2_NO_ERROR"),                        num(0),
            str("NGHTTP2_PROTOCOL_ERROR"),               num(1),                 str("NGHTTP2_INTERNAL_ERROR"),          num(2),               str("NGHTTP2_FLOW_CONTROL_ERROR"),              num(3),
            str("NGHTTP2_SETTINGS_TIMEOUT"),             num(4),                 str("NGHTTP2_STREAM_CLOSED"),           num(5),               str("NGHTTP2_FRAME_SIZE_ERROR"),                num(6),
            str("NGHTTP2_REFUSED_STREAM"),               num(7),                 str("NGHTTP2_CANCEL"),                  num(8),               str("NGHTTP2_COMPRESSION_ERROR"),               num(9),
            str("NGHTTP2_CONNECT_ERROR"),                num(10),                str("NGHTTP2_ENHANCE_YOUR_CALM"),       num(11),              str("NGHTTP2_INADEQUATE_SECURITY"),             num(12),
            str("NGHTTP2_HTTP_1_1_REQUIRED"),            num(13),                str("NGHTTP2_FLAG_NONE"),               num(0),               str("NGHTTP2_FLAG_END_STREAM"),                 num(1),
            str("NGHTTP2_FLAG_ACK"),                     num(1),                 str("NGHTTP2_FLAG_END_HEADERS"),        num(4),               str("HTTP2_HEADER_STATUS"),                     str(":status"),
            str("HTTP2_HEADER_METHOD"),                  str(":method"),         str("HTTP2_HEADER_AUTHORITY"),          str(":authority"),    str("HTTP2_HEADER_SCHEME"),                     str(":scheme"),
            str("HTTP2_HEADER_PATH"),                    str(":path"),           str("HTTP2_HEADER_PROTOCOL"),           str(":protocol"),     str("HTTP2_HEADER_ACCEPT"),                     str("accept"),
            str("HTTP2_HEADER_ACCEPT_ENCODING"),         str("accept-encoding"), str("HTTP2_HEADER_AUTHORIZATION"),      str("authorization"), str("HTTP2_HEADER_CACHE_CONTROL"),              str("cache-control"),
            str("HTTP2_HEADER_CONTENT_LENGTH"),          str("content-length"),  str("HTTP2_HEADER_CONTENT_TYPE"),       str("content-type"),  str("HTTP2_HEADER_COOKIE"),                     str("cookie"),
            str("HTTP2_HEADER_DATE"),                    str("date"),            str("HTTP2_HEADER_HOST"),               str("host"),          str("HTTP2_HEADER_LOCATION"),                   str("location"),
            str("HTTP2_HEADER_SET_COOKIE"),              str("set-cookie"),      str("HTTP2_HEADER_USER_AGENT"),         str("user-agent"),    str("HTTP2_HEADER_VARY"),                       str("vary"),
            str("HTTP2_METHOD_GET"),                     str("GET"),             str("HTTP2_METHOD_POST"),               str("POST"),          str("HTTP2_METHOD_PUT"),                        str("PUT"),
            str("HTTP2_METHOD_DELETE"),                  str("DELETE"),          str("HTTP2_METHOD_PATCH"),              str("PATCH"),         str("HTTP2_METHOD_HEAD"),                       str("HEAD"),
            str("HTTP2_METHOD_OPTIONS"),                 str("OPTIONS"),         str("HTTP_STATUS_OK"),                  num(200),             str("HTTP_STATUS_CREATED"),                     num(201),
            str("HTTP_STATUS_NO_CONTENT"),               num(204),               str("HTTP_STATUS_MOVED_PERMANENTLY"),   num(301),             str("HTTP_STATUS_FOUND"),                       num(302),
            str("HTTP_STATUS_NOT_MODIFIED"),             num(304),               str("HTTP_STATUS_BAD_REQUEST"),         num(400),             str("HTTP_STATUS_UNAUTHORIZED"),                num(401),
            str("HTTP_STATUS_FORBIDDEN"),                num(403),               str("HTTP_STATUS_NOT_FOUND"),           num(404),             str("HTTP_STATUS_METHOD_NOT_ALLOWED"),          num(405),
            str("HTTP_STATUS_INTERNAL_SERVER_ERROR"),    num(500),               str("HTTP_STATUS_BAD_GATEWAY"),         num(502),             str("HTTP_STATUS_SERVICE_UNAVAILABLE"),         num(503),
            str("DEFAULT_SETTINGS_HEADER_TABLE_SIZE"),   num(4096),              str("DEFAULT_SETTINGS_ENABLE_PUSH"),    num(1),               str("DEFAULT_SETTINGS_MAX_CONCURRENT_STREAMS"), num(4294967295),
            str("DEFAULT_SETTINGS_INITIAL_WINDOW_SIZE"), num(65535),             str("DEFAULT_SETTINGS_MAX_FRAME_SIZE"), num(16384),           str("DEFAULT_SETTINGS_MAX_HEADER_LIST_SIZE"),   num(65535),
        });
    }

    fn getDefaultSettings(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(false, &.{
            str("headerTableSize"),      num(4096),       str("enablePush"),            boolean(true),
            str("initialWindowSize"),    num(65535),      str("maxFrameSize"),          num(16384),
            str("maxConcurrentStreams"), num(4294967295), str("maxHeaderListSize"),     num(65535),
            str("maxHeaderSize"),        num(65535),      str("enableConnectProtocol"), boolean(false),
        });
    }
};

pub const NodeHttp2Codec = struct {
    const eq = std.mem.eql;
    const work_alloc = std.heap.smp_allocator;
    const HdrPair = struct { name: []u8, value: []u8 };
    const AuthoritySpec = struct {
        is_tls: bool,
        host: []u8,
        port: u16,
        authority: []u8,
        fn deinit(self: *AuthoritySpec) void {
            RtHelpers.freeBytes(allocator, self.host);
            RtHelpers.freeBytes(allocator, self.authority);
        }
    };
    const ConnectOpts = struct {
        reject_unauth: bool = true,
        enable_push: bool = true,
        servername: ?[]const u8 = null,
        ca_pem: []u8 = &.{},
        fn deinit(self: *ConnectOpts) void {
            RtHelpers.freeBytes(allocator, self.ca_pem);
        }
    };

    fn freePairs(alloc: std.mem.Allocator, pairs: []HdrPair) void {
        for (pairs) |p| {
            RtHelpers.freeBytes(alloc, p.name);
            RtHelpers.freeBytes(alloc, p.value);
        }
        if (pairs.len > 0) alloc.free(pairs);
    }
    fn dupeLower(alloc: std.mem.Allocator, s: []const u8) []u8 {
        const out = alloc.alloc(u8, s.len) catch @panic("out of memory");
        for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
        return out;
    }
    fn isIpLiteral(host: []const u8) bool {
        return if (std.Io.net.IpAddress.parse(host, 0)) |_| true else |_| false;
    }
    fn defaultEndStream(method: []const u8) bool {
        return std.ascii.eqlIgnoreCase(method, "GET") or std.ascii.eqlIgnoreCase(method, "HEAD") or
            std.ascii.eqlIgnoreCase(method, "DELETE") or std.ascii.eqlIgnoreCase(method, "OPTIONS");
    }
    fn extractBytesVal(v: V) ?[]const u8 {
        if (v.isStr()) return v.asStr().bytes;
        return if (comptime feat.binary) BinaryViews.extractBytes(v) else null;
    }
    fn throwUrlErr(code: []const u8, msg: []const u8) ?AuthoritySpec {
        _ = RtHelpers.throwCodeError("TypeError", code, msg);
        return null;
    }
    fn parseAuthority(arg: V) ?AuthoritySpec {
        var owned_href: ?[]u8 = null;
        defer if (owned_href) |oh| allocator.free(oh);
        const raw: []const u8 = if (arg.isStr()) arg.asStr().bytes else blk: {
            if (comptime feat.url) if (arg.isCol() and arg.asCol().kind == .url) {
                owned_href = arg.asCol().data.url.?.formatHref();
                break :blk owned_href.?;
            };
            return throwUrlErr("ERR_INVALID_ARG_TYPE", "The \"authority\" argument must be a string or URL");
        };
        const is_tls = std.mem.startsWith(u8, raw, "https://");
        if (!is_tls and !std.mem.startsWith(u8, raw, "http://")) return throwUrlErr("ERR_INVALID_URL", "Invalid HTTP/2 authority URL");
        const prefix: usize = if (is_tls) 8 else 7;
        var rest = raw[prefix..];
        if (std.mem.indexOfAny(u8, rest, "/?#")) |sep| rest = rest[0..sep];
        if (std.mem.lastIndexOfScalar(u8, rest, '@')) |at_idx| rest = rest[at_idx + 1 ..];
        if (rest.len == 0) return throwUrlErr("ERR_INVALID_URL", "Missing host in authority URL");
        var host_slice: []const u8 = rest;
        var port: u16 = if (is_tls) 443 else 80;
        if (rest[0] == '[') {
            const ci = std.mem.indexOfScalar(u8, rest, ']') orelse return throwUrlErr("ERR_INVALID_URL", "Invalid IPv6 host");
            host_slice = rest[1..ci];
            if (ci + 1 < rest.len) {
                if (rest[ci + 1] != ':') return throwUrlErr("ERR_INVALID_URL", "Invalid port in authority URL");
                port = std.fmt.parseInt(u16, rest[ci + 2 ..], 10) catch return throwUrlErr("ERR_INVALID_URL", "Invalid port in authority URL");
            }
        } else if (std.mem.lastIndexOfScalar(u8, rest, ':')) |colon| {
            host_slice = rest[0..colon];
            port = std.fmt.parseInt(u16, rest[colon + 1 ..], 10) catch return throwUrlErr("ERR_INVALID_URL", "Invalid port in authority URL");
        }
        return .{ .is_tls = is_tls, .host = RtHelpers.dupeBytes(allocator, host_slice), .port = port, .authority = RtHelpers.dupeBytes(allocator, rest) };
    }
    fn appendCa(out: *std.ArrayList(u8), v: V) bool {
        const raw = extractBytesVal(v) orelse {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "Invalid CA certificate option");
            return false;
        };
        if (out.items.len > 0) out.append(allocator, '\n') catch @panic("out of memory");
        out.appendSlice(allocator, raw) catch @panic("out of memory");
        return true;
    }
    fn parseConnectOpts(arg: V) ?ConnectOpts {
        var opts: ConnectOpts = .{};
        if (!arg.isCol() or arg.asCol().kind != .object) return opts;
        const o = arg.asCol();
        if (o.lookup("rejectUnauthorized")) |sl| if (!sl.*.isUndef()) {
            opts.reject_unauth = sl.truthy();
        };
        if (o.lookup("servername")) |sl| if (sl.*.isStr()) {
            opts.servername = sl.asStr().bytes;
        };
        if (o.lookup("settings")) |sl| if (sl.*.isCol() and sl.asCol().kind == .object) {
            if (sl.asCol().lookup("enablePush")) |ep| if (!ep.*.isUndef()) {
                opts.enable_push = ep.truthy();
            };
        };
        if (o.lookup("ca")) |slot| if (!slot.*.isUndef() and !slot.*.isNil()) {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            if (slot.*.isCol() and slot.asCol().kind == .array) {
                for (slot.asCol().items) |it| if (!appendCa(&out, it)) return null;
            } else if (!appendCa(&out, slot.*)) return null;
            opts.ca_pem = if (out.items.len == 0) &.{} else out.toOwnedSlice(allocator) catch @panic("out of memory");
        };
        return opts;
    }
    fn pushLitPair(list: *std.ArrayList(HdrPair), name: []const u8, val: []const u8) void {
        list.append(work_alloc, .{ .name = RtHelpers.dupeBytes(work_alloc, name), .value = RtHelpers.dupeBytes(work_alloc, val) }) catch @panic("out of memory");
    }
    fn appendHdrPair(list: *std.ArrayList(HdrPair), name: []const u8, val_v: V) void {
        if (val_v.isUndef() or val_v.isCall()) return;
        if (val_v.isCol()) {
            if (val_v.asCol().kind == .array) for (val_v.asCol().items) |elem| appendHdrPair(list, name, elem);
            return;
        }
        var tbuf: [64]u8 = undefined;
        list.append(work_alloc, .{ .name = dupeLower(work_alloc, name), .value = RtHelpers.dupeBytes(work_alloc, Builtins.asText(val_v, &tbuf)) }) catch @panic("out of memory");
    }
    fn pushH2Pair(pseudos: *std.ArrayList(HdrPair), regs: *std.ArrayList(HdrPair), flags: *[5]bool, k: []const u8, val_v: V, method_out: ?*[16]u8, method_len: ?*usize) void {
        if (k[0] == ':') {
            appendHdrPair(pseudos, k, val_v);
            inline for (.{ ":method", ":path", ":scheme", ":authority", ":status" }, 0..) |pn, idx| if (std.ascii.eqlIgnoreCase(k, pn)) {
                flags[idx] = true;
            };
            if (std.ascii.eqlIgnoreCase(k, ":method") and method_out != null and method_len != null and pseudos.items.len > 0) {
                const mv = pseudos.items[pseudos.items.len - 1].value;
                const take = @min(mv.len, 16);
                @memcpy(method_out.?[0..take], mv[0..take]);
                method_len.?.* = take;
            }
        } else appendHdrPair(regs, k, val_v);
    }
    fn buildH2Headers(hdr_v: V, is_req: bool, def_scheme: []const u8, def_auth: []const u8, method_out: ?*[16]u8, method_len: ?*usize) []HdrPair {
        var pseudos: std.ArrayList(HdrPair) = .empty;
        var regs: std.ArrayList(HdrPair) = .empty;
        var flags: [5]bool = .{ false, false, false, false, false };
        if (hdr_v.isCol() and hdr_v.asCol().kind == .object) {
            const hc = hdr_v.asCol();
            if (hc.isDense()) {
                var kbuf: [ShapeTable.max_dense_props]V = undefined;
                const n = ShapeTable.fillKeys(hc.shape_id, kbuf[0..hc.items.len]);
                for (0..n) |i| {
                    const k_v = kbuf[i];
                    const val_v = hc.items[i];
                    if (!k_v.isStr() or val_v.isUndef() or k_v.asStr().bytes.len == 0 or k_v.asStr().bytes[0] == 0) continue;
                    pushH2Pair(&pseudos, &regs, &flags, k_v.asStr().bytes, val_v, method_out, method_len);
                }
            } else {
                var i: usize = 0;
                while (i + 1 < hc.items.len) : (i += 2) {
                    const k_v = hc.items[i];
                    const val_v = hc.items[i + 1];
                    if (!k_v.isStr() or val_v.isUndef() or k_v.asStr().bytes.len == 0 or k_v.asStr().bytes[0] == 0) continue;
                    pushH2Pair(&pseudos, &regs, &flags, k_v.asStr().bytes, val_v, method_out, method_len);
                }
            }
        }
        var out: std.ArrayList(HdrPair) = .empty;
        if (is_req) {
            if (!flags[0]) pushLitPair(&out, ":method", "GET");
            if (!flags[2]) pushLitPair(&out, ":scheme", def_scheme);
            if (!flags[3] and def_auth.len > 0) pushLitPair(&out, ":authority", def_auth);
            if (!flags[1]) pushLitPair(&out, ":path", "/");
        } else if (!flags[4]) pushLitPair(&out, ":status", "200");
        out.appendSlice(work_alloc, pseudos.items) catch @panic("out of memory");
        out.appendSlice(work_alloc, regs.items) catch @panic("out of memory");
        pseudos.deinit(work_alloc);
        regs.deinit(work_alloc);
        return out.toOwnedSlice(work_alloc) catch @panic("out of memory");
    }
    fn overrideStatus(pairs: []HdrPair, status_v: V) void {
        if (!status_v.isNum() or !std.math.isFinite(status_v.asNum()) or status_v.asNum() < 100 or status_v.asNum() > 999) return;
        var sbuf: [16]u8 = undefined;
        const status_s = std.fmt.bufPrint(&sbuf, "{d}", .{@as(u16, @intFromFloat(@trunc(status_v.asNum())))}) catch "200";
        for (pairs) |*p| if (eq(u8, p.name, ":status")) {
            RtHelpers.freeBytes(work_alloc, p.value);
            p.value = RtHelpers.dupeBytes(work_alloc, status_s);
        };
    }
    fn buildJsHeaders(pairs: []const HdrPair) V {
        const obj = Collection.make(false, &.{});
        for (pairs) |p| {
            if (eq(u8, p.name, ":status")) {
                const val = if (std.fmt.parseInt(u16, p.value, 10)) |code| num(@floatFromInt(code)) else |_| RtHelpers.makeStr(p.value);
                obj.asCol().assignProp(str(":status"), val);
            } else if (eq(u8, p.name, "set-cookie")) {
                if (obj.asCol().lookup("set-cookie")) |slot| {
                    slot.asCol().pushItem(RtHelpers.makeStr(p.value));
                } else obj.asCol().assignProp(str("set-cookie"), Collection.make(true, &.{RtHelpers.makeStr(p.value)}));
            } else if (obj.asCol().lookup(p.name)) |slot| {
                const sep: []const u8 = if (eq(u8, p.name, "cookie")) "; " else ", ";
                slot.replace(String.adopt(std.mem.concat(allocator, u8, &.{ slot.asStr().bytes, sep, p.value }) catch @panic("out of memory")));
            } else obj.asCol().assignProp(RtHelpers.makeStr(p.name), RtHelpers.makeStr(p.value));
        }
        return obj;
    }
};

// Main-thread JS/TLS bridge helpers for NodeHttp2 (never called from worker threads).
pub const NodeHttp2Helpers = struct {
    const eq = std.mem.eql;
    const PushArgs = struct { hdrs: V, opts: V, cb: V };
    const PendingPush = struct { req_id: i32, cb: V, headers_v: V, end_stream: bool };

    fn clearPendingPushes(list: *std.ArrayList(PendingPush)) void {
        for (list.items) |p| {
            p.cb.drop();
            p.headers_v.drop();
        }
        list.clearAndFree(allocator);
    }
    fn saveReqMeta(pairs: []const NodeHttp2Codec.HdrPair, authority: *[]u8, scheme: *[]u8) void {
        for (pairs) |p| {
            if (eq(u8, p.name, ":authority")) RtHelpers.replaceStr(authority, p.value) else if (eq(u8, p.name, "host") and authority.len == 0) RtHelpers.replaceStr(authority, p.value) else if (eq(u8, p.name, ":scheme")) RtHelpers.replaceStr(scheme, p.value);
        }
    }
    fn flushBuffered(buffered: *std.ArrayList([]u8), encoding: ?BufferEncoding, data_l: *NetEventList, end_l: *NetEventList, remote_ended: bool, end_emitted: *bool) void {
        while (buffered.items.len > 0 and pending == null and data_l.items.items.len > 0) {
            const raw = buffered.orderedRemove(0);
            const chunk_v = if (encoding) |enc| blk: {
                defer allocator.free(raw);
                break :blk BufferBuiltin.decodeBytes(raw, enc);
            } else BufferBuiltin.makeFromRaw(raw, true);
            defer chunk_v.drop();
            emitEv(data_l, &.{chunk_v});
        }
        if (pending == null and remote_ended and !end_emitted.* and buffered.items.len == 0) {
            end_emitted.* = true;
            emitEv(end_l, &.{});
        }
    }
    fn invokePushCb(cb: V, ps_obj: ?V, headers_v: V, err_code: u32) void {
        if (ps_obj) |obj| {
            var args = [3]V{ .nil, obj.read(), headers_v.read() };
            cb.asCall().call(&args).drop();
        } else {
            var args = [1]V{makeErrObj(pushErrCode(err_code), "Failed to initiate HTTP/2 push stream")};
            cb.asCall().call(&args).drop();
        }
        if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
    }
    fn emitGoaway(list: *NetEventList, code: u32, last_sid: i32) void {
        const opq = BufferBuiltin.makeFromRaw(allocator.alloc(u8, 0) catch @panic("out of memory"), true);
        defer opq.drop();
        emitEv(list, &.{ num(@floatFromInt(code)), num(@floatFromInt(last_sid)), opq });
    }
    fn emitStreamCloseEvents(listeners: []NetEventList, remote_ended: bool, local_rst: bool, code: u32) void {
        if (pending == null and !remote_ended and code != 0) emitEv(&listeners[5], &.{});
        if (pending == null and code != 0 and !local_rst and listeners[4].items.items.len > 0) {
            const ev = makeErrObj("ERR_HTTP2_STREAM_ERROR", "Stream closed with error code");
            defer ev.drop();
            emitEv(&listeners[4], &.{ev});
        }
        if (pending == null) emitEv(&listeners[3], &.{});
    }
    fn emitCompatReq(req_l: *NetEventList, st_id: u64, st_obj: V, headers_v: V, on_v: V, once_v: V, off_v: V, enc_v: V, wh_v: V, w_v: V, end_v: V) void {
        if (req_l.items.items.len == 0 or pending != null) return;
        const req_v = Collection.make(false, &.{
            str("\x00tag"),        str("Http2Stream"),                                                      str("\x00id"),      num(@floatFromInt(st_id)),                                           str("httpVersion"), str("2.0"),
            str("method"),         if (headers_v.asCol().lookup(":method")) |sl| sl.read() else str("GET"), str("url"),         if (headers_v.asCol().lookup(":path")) |sl| sl.read() else str("/"), str("headers"),     headers_v.read(),
            str("stream"),         st_obj.read(),                                                           str("setEncoding"), enc_v,                                                               str("on"),          on_v,
            str("once"),           once_v,                                                                  str("addListener"), on_v,                                                                str("off"),         off_v,
            str("removeListener"), off_v,
        });
        defer req_v.drop();
        const res_v = Collection.make(false, &.{
            str("\x00tag"),   str("Http2Stream"), str("\x00id"), num(@floatFromInt(st_id)), str("stream"), st_obj.read(),
            str("writeHead"), wh_v,               str("write"),  w_v,                       str("end"),    end_v,
        });
        defer res_v.drop();
        emitEv(req_l, &.{ req_v, res_v });
    }

    fn parseU32Arg(v: V) u32 {
        return if (v.isNum() and std.math.isFinite(v.asNum()) and v.asNum() >= 0) @intFromFloat(@trunc(v.asNum())) else 0;
    }
    fn optEndStream(opts: V, def: bool) bool {
        if (opts.isCol() and opts.asCol().kind == .object) if (opts.asCol().lookup("endStream")) |sl| if (!sl.*.isUndef()) return sl.truthy();
        return def;
    }
    fn addCloseCb(list: *NetEventList, cb: V, done: bool) void {
        if (!cb.isCall()) return;
        if (done) RtHelpers.scheduleCallback(cb, null) else list.add(cb, true);
    }
    fn makeErrObj(code: []const u8, msg: []const u8) V {
        const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg), str("code"), str(code) });
        ev.asCol().is_error = true;
        return ev;
    }
    fn emitEv(list: *NetEventList, borrowed: []const V) void {
        if (list.items.items.len == 0) return;
        var snap: std.ArrayList(V) = .empty;
        defer RtHelpers.dropList(&snap);
        var i: usize = 0;
        while (i < list.items.items.len) {
            snap.append(allocator, list.items.items[i].cb.read()) catch @panic("out of memory");
            if (list.items.items[i].once) list.items.orderedRemove(i).cb.drop() else i += 1;
        }
        for (snap.items) |cb| {
            if (pending != null) return;
            var owned: [4]V = undefined;
            for (borrowed, 0..) |v, k| owned[k] = v.read();
            cb.asCall().call(owned[0..borrowed.len]).drop();
            if (comptime feat.async_rt) if (pending == null) Microtasks.drainTick();
        }
    }
    fn appendWriteChunk(buf: *std.ArrayList(u8), chunk: V, enc: V) bool {
        if (!chunk.isStr()) if (NodeHttp2Codec.extractBytesVal(chunk)) |raw| {
            buf.appendSlice(allocator, raw) catch @panic("out of memory");
            return true;
        };
        return RtHelpers.appendChunk(buf, chunk, enc);
    }
    fn failNull(comptime T: type, kind: []const u8, code: []const u8, msg: []const u8) ?T {
        _ = RtHelpers.throwCodeError(kind, code, msg);
        return null;
    }
    fn parsePushArgs(args: []const V) ?PushArgs {
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        const has_opts = !a1.isCall();
        const opts = if (has_opts) a1 else .undef;
        const cb = if (has_opts) Builtins.arg(args, 2) else a1;
        if (!cb.isCall()) return failNull(PushArgs, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        if (!opts.isUndef() and !opts.isNil() and (!opts.isCol() or opts.asCol().kind != .object))
            return failNull(PushArgs, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        if (!a0.isCol() or a0.asCol().kind != .object)
            return failNull(PushArgs, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"headers\" argument must be of type object");
        return .{ .hdrs = a0, .opts = opts, .cb = cb };
    }
    fn pushErrCode(code: u32) []const u8 {
        return switch (code) {
            509 => "ERR_HTTP2_OUT_OF_STREAMS",
            510 => "ERR_HTTP2_INVALID_STREAM",
            528 => "ERR_HTTP2_PUSH_DISABLED",
            else => "ERR_HTTP2_ERROR",
        };
    }
    fn openServerTlsCfg(opts_v: V) ?*NodeHttp2Io.SharedTlsCfg {
        const T = *NodeHttp2Io.SharedTlsCfg;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        const key_sl = opts_v.asCol().lookup("key") orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Missing TLS key option");
        const cert_sl = opts_v.asCol().lookup("cert") orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Missing TLS cert option");
        const key_b = NodeHttp2Codec.extractBytesVal(key_sl.*) orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid TLS key option");
        const cert_b = NodeHttp2Codec.extractBytesVal(cert_sl.*) orelse return failNull(T, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid TLS cert option");
        if (key_b.len == 0 or cert_b.len == 0) return failNull(T, "Error", "ERR_TLS_CERT_ALTNAME_INVALID", "Empty TLS key or cert");
        const raw = NodeHttp2Io.jex_tls_srv_cfg_new(cert_b.ptr, cert_b.len, key_b.ptr, key_b.len, "h2") orelse return failNull(T, "Error", "ERR_HTTP2_ERROR", "Failed to initialize HTTP/2 TLS server config");
        return NodeHttp2Io.SharedTlsCfg.create(raw);
    }
    fn openClientTlsCfg(copts: *const NodeHttp2Codec.ConnectOpts) ?*NodeHttp2Io.SharedTlsCfg {
        const raw = NodeHttp2Io.jex_tls_cli_cfg_new(if (copts.ca_pem.len > 0) copts.ca_pem.ptr else null, copts.ca_pem.len, if (copts.reject_unauth) 1 else 0, "h2") orelse return failNull(*NodeHttp2Io.SharedTlsCfg, "Error", "ERR_HTTP2_ERROR", "Failed to initialize HTTP/2 TLS client config");
        return NodeHttp2Io.SharedTlsCfg.create(raw);
    }
    fn makeAddrObj(addr: std.Io.net.IpAddress) V {
        var buf: [64]u8 = undefined;
        return Collection.make(false, &.{ str("address"), RtHelpers.makeStr(NodeHttp2Io.formatIp(addr, &buf)), str("family"), str(if (addr == .ip4) "IPv4" else "IPv6"), str("port"), num(@floatFromInt(addr.getPort())) });
    }
    fn startAccept(args: []const V, err_list: *NetEventList, listen_list: *NetEventList) ?*NodeHttp2Io.AcceptCore {
        const T = *NodeHttp2Io.AcceptCore;
        const spec = RtHelpers.parseListenArgs(args) orelse return null;
        const addr = NodeHttp2Io.resolveHost(spec.host, spec.port) catch return failNull(T, "Error", "EADDRNOTAVAIL", "Invalid listen host");
        const net_srv = addr.listen(global_io, .{ .reuse_address = true }) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse) "EADDRINUSE" else "EADDRNOTAVAIL";
            if (err_list.items.items.len == 0) return failNull(T, "Error", code, "Failed to listen on address");
            const ev = makeErrObj(code, "Failed to listen on address");
            defer ev.drop();
            for (err_list.items.items) |it| RtHelpers.scheduleCallback(it.cb, ev);
            return null;
        };
        const ac = NodeHttp2Io.work_alloc.create(NodeHttp2Io.AcceptCore) catch @panic("out of memory");
        ac.* = .{ .bound_addr = net_srv.socket.address, .net_server = net_srv };
        ac.accept_thread = std.Thread.spawn(.{}, NodeHttp2Io.AcceptCore.worker, .{ac}) catch @panic("thread spawn failed");
        if (spec.cb) |cb| listen_list.add(cb, true);
        return ac;
    }
};
