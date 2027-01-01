// Native node:http client JS-facing APIs (NodeHttpClient).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const BinaryViews = _zls.BinaryViews;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const HttpHeaderPair = _zls.HttpHeaderPair;
const NodeHttpAgent = _zls.NodeHttpAgent;
const NodeHttpClientApiReq = _zls.NodeHttpClientApiReq;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeHttpClient = struct {
    const eq = std.mem.eql;
    var last_timeout_ms: u64 = 0;
    var last_signal_col: ?*Collection = null;
    const TargetSpec =
        struct {
            protocol: []u8,
            hostname: []u8,
            port: []u8,
            path: []u8,
            method: []u8,
            reject_unauth: bool = true,
            ca_pem: []u8 = &.{},
            servername: []u8 = &.{},
            timeout_ms: u64 = 0,
            agent_mode: enum { default, disabled, custom } = .default,
            agent_obj: ?*Collection = null,
        };
    const LowerKey = struct { low: []const u8, static: ?[]const u8 };
    const dupeBytes = RtHelpers.dupeBytes;
    const statusCodes = NodeHttpAgent.statusCodes;
    const methodsList = NodeHttpAgent.methodsList;
    const common_headers = std.StaticStringMapWithEql(
        void,
        std.static_string_map.eqlAsciiIgnoreCase,
    ).initComptime(.{
        .{"host"},
        .{"connection"},
        .{"accept"},
        .{"accept-encoding"},
        .{"accept-language"},
        .{"user-agent"},
        .{"content-type"},
        .{"content-length"},
        .{"cookie"},
        .{"authorization"},
        .{"cache-control"},
        .{"origin"},
        .{"referer"},
        .{"x-forwarded-for"},
        .{"x-requested-with"},
        .{"x-powered-by"},
        .{"etag"},
        .{"date"},
        .{"vary"},
        .{"keep-alive"},
        .{"transfer-encoding"},
        .{"sec-fetch-mode"},
        .{"sec-fetch-site"},
        .{"sec-fetch-dest"},
        .{"if-none-match"},
        .{"set-cookie"},
        .{"location"},
        .{"content-encoding"},
    });
    const static_raw_headers = std.StaticStringMap(void).initComptime(.{
        .{"Host"},
        .{"host"},
        .{"Connection"},
        .{"connection"},
        .{"Content-Type"},
        .{"content-type"},
        .{"Content-Length"},
        .{"content-length"},
        .{"User-Agent"},
        .{"user-agent"},
        .{"Accept"},
        .{"accept"},
        .{"Accept-Encoding"},
        .{"accept-encoding"},
        .{"Authorization"},
        .{"authorization"},
        .{"Cookie"},
        .{"cookie"},
        .{"Cache-Control"},
        .{"cache-control"},
        .{"Keep-Alive"},
        .{"keep-alive"},
        .{"Transfer-Encoding"},
        .{"transfer-encoding"},
        .{"Set-Cookie"},
        .{"set-cookie"},
        .{"X-Powered-By"},
        .{"x-powered-by"},
        .{"ETag"},
        .{"etag"},
        .{"Vary"},
        .{"vary"},
        .{"Date"},
        .{"date"},
    });
    const common_hdr_vals = std.StaticStringMap(void).initComptime(.{
        .{"keep-alive"},
        .{"close"},
        .{"*/*"},
        .{"application/json"},
        .{"application/json; charset=utf-8"},
        .{"text/plain"},
        .{"text/plain; charset=utf-8"},
        .{"text/html"},
        .{"text/html; charset=utf-8"},
        .{"gzip, deflate, br"},
        .{"gzip, deflate"},
        .{"gzip"},
        .{"chunked"},
        .{"no-cache"},
        .{"Express"},
        .{"Accept-Encoding"},
        .{"jex-express"},
        .{"jex-koa"},
        .{"jex-hono"},
        .{"jex-polka"},
        .{"jex-fastify"},
        .{"0"},
    });
    fn makePair(alloc: std.mem.Allocator, name: []const u8, val: []const u8) HttpHeaderPair {
        const sn = if (static_raw_headers.getIndex(name)) |i|
            static_raw_headers.keys()[i]
        else
            null;
        const sv = if (common_hdr_vals.getIndex(val)) |i|
            common_hdr_vals.keys()[i]
        else
            null;
        return .{
            .name = sn orelse dupeBytes(alloc, name),
            .value = sv orelse dupeBytes(alloc, val),
            .name_owned = sn == null,
            .value_owned = sv == null,
        };
    }

    fn makeHeaderVal(val: []const u8) V {
        if (common_hdr_vals.getIndex(val)) |i| {
            return str(common_hdr_vals.keys()[i]);
        }
        return String.copy(val);
    }

    fn hasHeaderName(items: []const HttpHeaderPair, name: []const u8) bool {
        for (items) |h| if (std.ascii.eqlIgnoreCase(h.name, name)) return true;
        return false;
    }

    fn freePairs(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair)) void {
        resetPairs(alloc, list, 0);
    }

    fn resetPairs(alloc: std.mem.Allocator, list: *std.ArrayList(HttpHeaderPair), max_cap: usize) void {
        for (list.items) |p| {
            if (p.name_owned) RtHelpers.freeConstBytes(alloc, p.name);
            if (p.value_owned) RtHelpers.freeConstBytes(alloc, p.value);
        }
        if (list.capacity <= max_cap) return list.clearRetainingCapacity();
        list.deinit(alloc);
        list.* = .empty;
    }

    fn lowerHeaderKey(name: []const u8, stack_low: *[128]u8, heap_low: *?[]u8) LowerKey {
        if (common_headers.getIndex(name)) |idx| {
            return .{ .low = common_headers.keys()[idx], .static = common_headers.keys()[idx] };
        }
        const dst = if (name.len <= stack_low.len) stack_low[0..name.len] else blk: {
            heap_low.* = allocator.alloc(u8, name.len) catch @panic("out of memory");
            break :blk heap_low.*.?;
        };
        for (name, 0..) |c, i| dst[i] = std.ascii.toLower(c);
        return .{ .low = dst, .static = null };
    }

    fn takeLowerKeyV(lk: LowerKey, heap_low: *?[]u8) V {
        if (lk.static) |sl| return str(sl);
        const hl = heap_low.* orelse return String.copy(lk.low);
        heap_low.* = null;
        return String.adopt(hl);
    }

    fn validateHeader(name: []const u8, value: []const u8) bool {
        var bad = name.len == 0;
        for (name) |c| bad = bad or c == ':' or c == '\r' or c == '\n' or c <= 0x20 or c >= 0x7F;
        if (bad) {
            return !RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_HTTP_TOKEN",
                "Header name must be a valid HTTP token",
            ).isUndef();
        }
        for (value) |c| if (c == '\r' or c == '\n') return !RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_CHAR",
            "Invalid character in header content",
        ).isUndef();
        return true;
    }

    fn removeHeaderInList(
        alloc: std.mem.Allocator,
        list: *std.ArrayList(HttpHeaderPair),
        name: []const u8,
    ) void {
        var i: usize = 0;
        while (i < list.items.len) {
            if (std.ascii.eqlIgnoreCase(list.items[i].name, name)) {
                const p = list.orderedRemove(i);
                if (p.name_owned) RtHelpers.freeConstBytes(alloc, p.name);
                if (p.value_owned) RtHelpers.freeConstBytes(alloc, p.value);
            } else i += 1;
        }
    }

    fn appendHeaderVal(
        alloc: std.mem.Allocator,
        list: *std.ArrayList(HttpHeaderPair),
        name: []const u8,
        val: V,
    ) bool {
        if (val.isUndef() or val.isCol() or val.isCall()) {
            return !RtHelpers.throwCodeError(
                "TypeError",
                "ERR_HTTP_INVALID_HEADER_VALUE",
                "Invalid header value",
            ).isUndef();
        }
        var buf: [64]u8 = undefined;
        const txt = Builtins.asText(val, &buf);
        if (!validateHeader(name, txt)) return false;
        list.append(alloc, makePair(alloc, name, txt)) catch @panic("out of memory");
        return true;
    }

    fn setHeaderInList(
        alloc: std.mem.Allocator,
        list: *std.ArrayList(HttpHeaderPair),
        name: []const u8,
        value: V,
    ) bool {
        if (!validateHeader(name, "")) return false;
        removeHeaderInList(alloc, list, name);
        if (value.isCol() and value.asCol().kind == .array) {
            for (value.asCol().items) |item| if (!appendHeaderVal(alloc, list, name, item)) return false;
            return true;
        }
        return appendHeaderVal(alloc, list, name, value);
    }

    fn getHeaderFromList(items: []const HttpHeaderPair, k: V) V {
        if (!k.isStr()) return .undef;
        var first: ?[]const u8 = null;
        var matches: std.ArrayList(V) = .empty;
        defer matches.deinit(allocator);
        for (items) |h| if (std.ascii.eqlIgnoreCase(h.name, k.asStr().bytes)) {
            if (first == null) first = h.value else {
                if (matches.items.len == 0) {
                    matches.append(allocator, makeHeaderVal(first.?)) catch @panic("out of memory");
                }
                matches.append(allocator, makeHeaderVal(h.value)) catch @panic("out of memory");
            }
        };
        if (matches.items.len > 0) {
            return Collection.make(true, matches.items);
        }
        if (first) |m| {
            return makeHeaderVal(m);
        }
        return .undef;
    }

    fn ownPairs(c: *Collection, pbuf: *[ShapeTable.max_dense_props * 2]V) []const V {
        if (!c.isDense()) return c.items;
        var kbuf: [ShapeTable.max_dense_props]V = undefined;
        const n = ShapeTable.fillKeys(c.shape_id, kbuf[0..c.items.len]);
        for (0..n) |j| pbuf[j * 2 ..][0..2].* = .{ kbuf[j], c.items[j] };
        return pbuf[0 .. n * 2];
    }

    fn applyHeaderObject(
        alloc: std.mem.Allocator,
        list: *std.ArrayList(HttpHeaderPair),
        hc: *Collection,
    ) bool {
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const pairs = ownPairs(hc, &pbuf);
        const order = Objects.ownIndices(pairs);
        defer allocator.free(order);
        for (order) |pos| if (!pairs[pos + 1].isUndef() and
            !setHeaderInList(alloc, list, pairs[pos].asStr().bytes, pairs[pos + 1]))
            return false;
        return true;
    }

    fn buildHeadersMap(comptime distinct: bool, pairs: []const HttpHeaderPair) V {
        const obj = Collection.make(false, &.{});
        if (pairs.len > 0) obj.asCol().reserveItems(pairs.len * 2);
        for (pairs) |p| {
            var stack_low: [128]u8 = undefined;
            var heap_low: ?[]u8 = null;
            defer if (heap_low) |hl| allocator.free(hl);
            const lk = lowerHeaderKey(p.name, &stack_low, &heap_low);
            const val_v = if_blk_1: {
                if (!p.value_owned) {
                    break :if_blk_1 str(p.value);
                }
                break :if_blk_1 makeHeaderVal(p.value);
            };
            if (comptime distinct) {
                if (obj.asCol().lookup(lk.low)) |slot| {
                    slot.asCol().pushItem(val_v);
                } else {
                    obj.asCol().appendPair(takeLowerKeyV(lk, &heap_low), Collection.make(true, &.{val_v}));
                }
            } else if (eq(u8, lk.low, "set-cookie")) {
                if (obj.asCol().lookup("set-cookie")) |slot| {
                    slot.asCol().pushItem(val_v);
                } else {
                    obj.asCol().appendPair(str("set-cookie"), Collection.make(true, &.{val_v}));
                }
            } else if (obj.asCol().lookup(lk.low)) |slot| {
                val_v.drop();
                slot.replace(String.adopt(std.mem.concat(
                    allocator,
                    u8,
                    &.{ slot.asStr().bytes, if (eq(u8, lk.low, "cookie"))
                        "; "
                    else
                        ", ", p.value },
                ) catch @panic("out of memory")));
            } else obj.asCol().appendPair(takeLowerKeyV(lk, &heap_low), val_v);
        }
        return obj;
    }

    fn buildHeadersObj(pairs: []const HttpHeaderPair) V {
        return buildHeadersMap(false, pairs);
    }

    fn buildIncomingHeaders(comptime raw: bool, pairs: []const HttpHeaderPair, fallback_obj: V) V {
        if (!raw and pairs.len > 0) return buildHeadersMap(true, pairs);
        const out = Collection.make(raw, &.{});
        if (raw and pairs.len > 0) {
            out.asCol().allocItems(pairs.len * 2);
            for (pairs, 0..) |p, i| {
                out.asCol().items[i * 2] = if (!p.name_owned)
                    str(p.name)
                else
                    String.copy(p.name);
                out.asCol().items[i * 2 + 1] = if (!p.value_owned)
                    str(p.value)
                else
                    makeHeaderVal(p.value);
            }
            return out;
        }
        if (!fallback_obj.isCol() or fallback_obj.asCol().kind != .object) return out;
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const fb_pairs = ownPairs(fallback_obj.asCol(), &pbuf);
        const order = Objects.ownIndices(fb_pairs);
        defer allocator.free(order);
        for (order) |pos| {
            const vals: []const V = if (fb_pairs[pos + 1].isCol() and
                fb_pairs[pos + 1].asCol().kind == .array)
                fb_pairs[pos + 1].asCol().items
            else if (!fb_pairs[pos + 1].isUndef()) &.{fb_pairs[pos + 1]} else &.{};
            if (comptime raw) {
                for (vals) |it| {
                    out.asCol().pushItem(fb_pairs[pos].read());
                    out.asCol().pushItem(it.read());
                }
            } else if (vals.len > 0) {
                const copy = Collection.make(true, &.{});
                for (vals) |it| copy.asCol().pushItem(it.read());
                out.asCol().appendPair(fb_pairs[pos].read(), copy);
            }
        }
        return out;
    }

    fn applyTlsFields(spec: *TargetSpec, obj: *Collection, has_ca: *bool, has_rej: *bool) void {
        if (!has_rej.*) {
            if (obj.lookup("rejectUnauthorized")) |rs| {
                if (rs.*.isBool()) {
                    spec.reject_unauth = rs.asBool();
                    has_rej.* = true;
                }
            }
        }
        if (has_ca.*) return;
        if (NodeHttpAgent.optStr(obj, "ca")) |ca| {
            RtHelpers.replaceStr(&spec.ca_pem, ca);
            has_ca.* = true;
        } else if (obj.lookup("ca")) |cs| {
            if (BinaryViews.extractBytes(cs.*)) |b| {
                if (b.len > 0) {
                    RtHelpers.replaceStr(&spec.ca_pem, b);
                    has_ca.* = true;
                }
            }
        }
    }

    fn applyOptions(spec: *TargetSpec, headers: *std.ArrayList(HttpHeaderPair), opts: *Collection) bool {
        last_timeout_ms = 0;
        if (last_signal_col) |sc| sc.drop();
        last_signal_col = null;
        const optStr = NodeHttpAgent.optStr;
        if (optStr(opts, "protocol")) |p| RtHelpers.adoptStr(
            &spec.protocol,
            if (p[p.len - 1] == ':')
                dupeBytes(allocator, p)
            else
                std.mem.concat(allocator, u8, &.{ p, ":" }) catch @panic("out of memory"),
        );
        if (optStr(opts, "hostname")) |h|
            RtHelpers.replaceStr(&spec.hostname, h)
        else if (optStr(opts, "host")) |h|
            if (UrlBuiltin.splitHostPort(h)) |hp| {
                if (hp.host.len > 0) RtHelpers.replaceStr(&spec.hostname, hp.host);
                if (hp.port.len > 0) RtHelpers.replaceStr(&spec.port, hp.port);
            } else RtHelpers.replaceStr(&spec.hostname, h);
        if (opts.lookup("port")) |s|
            if (!s.*.isUndef() and !s.*.isNil()) {
                var pbuf: [64]u8 = undefined;
                if (Builtins.asText(s.*, &pbuf).len > 0) {
                    RtHelpers.replaceStr(&spec.port, Builtins.asText(s.*, &pbuf));
                }
            };

        if (optStr(opts, "path")) |p| RtHelpers.adoptStr(
            &spec.path,
            if (p[0] == '/')
                dupeBytes(allocator, p)
            else
                std.mem.concat(allocator, u8, &.{ "/", p }) catch @panic("out of memory"),
        );

        if (optStr(opts, "method")) |m| {
            const up = allocator.alloc(u8, m.len) catch @panic("out of memory");

            for (m, 0..) |c, i| up[i] = std.ascii.toUpper(c);
            RtHelpers.adoptStr(&spec.method, up);
        }
        if (opts.lookup("headers")) |s| {
            if (s.*.isCol() and s.asCol().kind == .object and
                !applyHeaderObject(allocator, headers, s.asCol()))
            {
                return false;
            }
        }

        var has_ca = false;
        var has_rej = false;
        applyTlsFields(spec, opts, &has_ca, &has_rej);
        if (optStr(opts, "servername")) |sn| RtHelpers.replaceStr(&spec.servername, sn);

        if (opts.lookup("timeout")) |s| {
            if (s.*.isNum() and std.math.isFinite(s.asNum()) and s.asNum() > 0) {
                const ms: u64 = @intFromFloat(@trunc(s.asNum()));
                spec.timeout_ms = ms;
                last_timeout_ms = ms;
            }
        }
        if (opts.lookup("signal")) |s| {
            if (s.*.isCol() and s.asCol().data.abort_signal != null) {
                last_signal_col = s.read().asCol();
            }
        }
        if (opts.lookup("agent")) |s|
            if ((s.*.isBool() and !s.asBool()) or s.*.isNil()) {
                spec.agent_mode = .disabled;
            } else if (s.*.isCol() and s.asCol().kind == .object) {
                spec.agent_mode = .custom;
                spec.agent_obj = s.asCol();
                const ag = s.asCol();
                applyTlsFields(spec, ag, &has_ca, &has_rej);
                if (ag.lookup("options")) |ao| {
                    if (ao.*.isCol() and ao.asCol().kind == .object) {
                        applyTlsFields(spec, ao.asCol(), &has_ca, &has_rej);
                    }
                }
            };

        return true;
    }

    const request = NodeHttpClientApiReq.request;

    const requestWithProto = NodeHttpClientApiReq.requestWithProto;

    const isReqEnded = NodeHttpClientApiReq.isReqEnded;

    const emitReqEvent = NodeHttpClientApiReq.emitReqEvent;

    const reqGetProperty = NodeHttpClientApiReq.reqGetProperty;

    const reqWriteOrEnd = NodeHttpClientApiReq.reqWriteOrEnd;

    const reqMethod = NodeHttpClientApiReq.reqMethod;
};
