// Extended native node:url helpers (domainToASCII, domainToUnicode, format).
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodePunycode = _zls.NodePunycode;
const NodeQuerystring = _zls.NodeQuerystring;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const SearchParams = _zls.SearchParams;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlCodec = _zls.UrlCodec;
const UrlObject = _zls.UrlObject;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const UrlExtra = struct {
    pub const isForbiddenDomainByte = UrlCodec.isForbiddenDomainByte;
    pub const punyAdapt = UrlCodec.punyAdapt;
    pub const punyDigit = UrlCodec.punyDigit;
    pub const encodePunyLabel = UrlCodec.encodePunyLabel;
    pub const dotSepLen = UrlCodec.dotSepLen;
    pub const hostToAscii = UrlCodec.hostToAscii;
    pub const convertDomain = UrlCodec.convertDomain;
    pub const domainToASCII = UrlCodec.domainToASCII;
    pub const domainToUnicode = UrlCodec.domainToUnicode;

    fn optBoolDefault(opt: V, key: []const u8, default: bool) bool {
        if (!opt.isCol() or opt.asCol().kind != .object) return default;
        const slot = opt.asCol().lookup(key) orelse return default;
        return if (slot.*.isUndef()) default else slot.truthy();
    }

    fn formatUrlObj(u: *const UrlObject, opt: V) V {
        const show_auth = optBoolDefault(opt, "auth", true);
        const show_frag = optBoolDefault(opt, "fragment", true);
        const show_search = optBoolDefault(opt, "search", true);
        const unicode = optBoolDefault(opt, "unicode", false);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        UrlObject.push(&out, u.protocol);
        if (u.has_authority) {
            UrlObject.push(&out, "//");
            if (show_auth and (u.username.len > 0 or u.password.len > 0)) {
                UrlObject.push(&out, u.username);
                if (u.password.len > 0) UrlObject.pushCh(&out, ':');
                UrlObject.push(&out, u.password);
                UrlObject.pushCh(&out, '@');
            }

            if (unicode and u.hostname.len > 0) {
                if (comptime feat.util_web) {
                    switch (NodePunycode.mapDomain(u.hostname, false)) {
                        .ok => |dec| {
                            defer allocator.free(dec);
                            UrlObject.push(&out, dec);
                        },
                        .err => UrlObject.push(&out, u.hostname),
                    }
                } else {
                    UrlObject.push(&out, u.hostname);
                }
            } else {
                UrlObject.push(&out, u.hostname);
            }

            if (u.port.len > 0) {
                UrlObject.pushCh(&out, ':');
                UrlObject.push(&out, u.port);
            }
        }

        UrlObject.push(&out, u.pathname);
        if (show_search) {
            if (u.search.len > 0) {
                UrlObject.push(&out, u.search);
            } else if (u.has_empty_query) UrlObject.pushCh(&out, '?');
        }

        if (show_frag) {
            if (u.hash.len > 0) {
                UrlObject.push(&out, u.hash);
            } else if (u.has_empty_hash) UrlObject.pushCh(&out, '#');
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn fieldStr(col: *Collection, key: []const u8) []const u8 {
        const slot = col.lookup(key) orelse return "";
        return if (slot.*.isStr()) slot.asStr().bytes else "";
    }

    fn appendQueryPair(out: *std.ArrayList(u8), key: []const u8, val: V, wrote_any: *bool) void {
        UrlObject.pushCh(out, if (wrote_any.*) '&' else '?');
        wrote_any.* = true;
        const ek = SearchParams.percentEncode(key, .query);
        defer allocator.free(ek);
        UrlObject.push(out, ek);
        UrlObject.pushCh(out, '=');
        if (val.isUndef() or val.isNil()) return;
        if (val.isCol() and val.asCol().kind != .url and val.asCol().kind != .search_params) {
            return;
        }

        const vs = RtHelpers.toWebString(val);
        defer allocator.free(vs);
        const ev = SearchParams.percentEncode(vs, .query);
        defer allocator.free(ev);
        UrlObject.push(out, ev);
    }

    fn appendQueryObj(out: *std.ArrayList(u8), q: *Collection) void {
        if (q.is_error) return;
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const pairs: []const V = if (q.isDense()) blk: {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(q.shape_id, kbuf[0..q.items.len]);
            for (0..n) |j| {
                pbuf[j * 2] = kbuf[j];
                pbuf[j * 2 + 1] = q.items[j];
            }

            break :blk pbuf[0 .. n * 2];
        } else q.items;
        const order = Objects.ownIndices(pairs);
        defer allocator.free(order);
        var wrote_any = false;
        for (order) |pos| {
            const k = pairs[pos].asStr().bytes;
            const val = pairs[pos + 1];
            if (val.isCol() and val.asCol().kind == .array) {
                for (val.asCol().items) |item| appendQueryPair(out, k, item, &wrote_any);
            } else {
                appendQueryPair(out, k, val, &wrote_any);
            }
        }
    }

    fn formatPlainObj(col: *Collection) V {
        const proto_raw = fieldStr(col, "protocol");
        var proto_list: std.ArrayList(u8) = .empty;
        defer proto_list.deinit(allocator);
        for (proto_raw) |c| UrlObject.pushCh(&proto_list, std.ascii.toLower(c));
        if (proto_list.items.len > 0 and proto_list.items[proto_list.items.len - 1] != ':') {
            UrlObject.pushCh(&proto_list, ':');
        }

        const proto = proto_list.items;
        const auth = fieldStr(col, "auth");
        const host = fieldStr(col, "host");
        const hostname = fieldStr(col, "hostname");
        var port_buf: [64]u8 = undefined;
        const port: []const u8 = if (col.lookup("port")) |ps| blk: {
            if (ps.*.isStr()) break :blk ps.asStr().bytes;
            if (ps.*.isNum() and std.math.isFinite(ps.asNum())) {
                break :blk Builtins.asText(ps.*, &port_buf);
            }

            break :blk "";
        } else "";
        const pathname = fieldStr(col, "pathname");
        const search = fieldStr(col, "search");
        const hash = fieldStr(col, "hash");
        const slashes = if (col.lookup("slashes")) |sl| sl.truthy() else false;
        const has_slashes = slashes or UrlBuiltin.isSpecial(proto) or host.len > 0 or hostname.len > 0;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        UrlObject.push(&out, proto);
        if (has_slashes) {
            UrlObject.push(&out, "//");
            if (auth.len > 0) {
                UrlObject.push(&out, auth);
                UrlObject.pushCh(&out, '@');
            }

            if (host.len > 0) {
                UrlObject.push(&out, host);
            } else {
                UrlObject.push(&out, hostname);
                if (port.len > 0) {
                    UrlObject.pushCh(&out, ':');
                    UrlObject.push(&out, port);
                }
            }
        }

        if (has_slashes and pathname.len > 0 and pathname[0] != '/') {
            UrlObject.pushCh(&out, '/');
        }

        UrlObject.push(&out, pathname);
        if (search.len > 0) {
            if (search[0] != '?') UrlObject.pushCh(&out, '?');
            UrlObject.push(&out, search);
        } else if (col.lookup("query")) |qs| {
            if (qs.*.isCol() and qs.asCol().kind == .object) {
                appendQueryObj(&out, qs.asCol());
            }
        }

        if (hash.len > 0) {
            if (hash[0] != '#') UrlObject.pushCh(&out, '#');
            UrlObject.push(&out, hash);
        }

        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn format(args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        if (first.isCol() and first.asCol().kind == .url) {
            return formatUrlObj(first.asCol().data.url.?, Builtins.arg(args, 1));
        }

        if (first.isStr()) {
            if (UrlBuiltin.parseUrl(first.asStr().bytes, null)) |u| {
                defer u.deinit();
                return String.adopt(u.formatHref());
            }

            return first.read();
        }

        if (first.isCol() and first.asCol().kind == .object) {
            return formatPlainObj(first.asCol());
        }

        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"urlObject\" argument must be one of type object or string");
    }

    fn urlToHttpOptions(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (!v.isCol() or v.asCol().kind != .url) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"url\" argument must be an instance of URL");
        }

        const u = v.asCol().data.url.?;
        const host_raw = if (u.hostname.len >= 2 and u.hostname[0] == '[' and u.hostname[u.hostname.len - 1] == ']')
            u.hostname[1 .. u.hostname.len - 1]
        else
            u.hostname;
        const path_v: V = if (u.pathname.len == 0 and u.search.len == 0) str("") else String.concat(u.pathname, u.search);
        var pack: Pack = .{};
        defer pack.free();
        pack.add(str("protocol"));
        pack.add(RtHelpers.makeStr(u.protocol));
        pack.add(str("hostname"));
        pack.add(RtHelpers.makeStr(host_raw));
        pack.add(str("hash"));
        pack.add(RtHelpers.makeStr(u.hash));
        pack.add(str("search"));
        pack.add(RtHelpers.makeStr(u.search));
        pack.add(str("pathname"));
        pack.add(RtHelpers.makeStr(u.pathname));
        pack.add(str("path"));
        pack.add(path_v);
        pack.add(str("href"));
        pack.add(String.adopt(u.formatHref()));
        if (u.port.len > 0) {
            if (std.fmt.parseInt(u16, u.port, 10)) |p| {
                pack.add(str("port"));
                pack.add(num(@floatFromInt(p)));
            } else |_| {}
        }

        if (u.username.len > 0 or u.password.len > 0) {
            const dec_u = SearchParams.decodePercent(u.username, false);
            defer allocator.free(dec_u);
            const dec_p = SearchParams.decodePercent(u.password, false);
            defer allocator.free(dec_p);
            const auth = std.mem.concat(allocator, u8, &.{ dec_u, ":", dec_p }) catch @panic("out of memory");
            pack.add(str("auth"));
            pack.add(String.adopt(auth));
        }

        return Collection.make(false, pack.values.items);
    }

    fn parseQueryObj(q_raw: []const u8) V {
        if (comptime feat.util_web) return NodeQuerystring.parse(&.{RtHelpers.makeStr(q_raw)});
        if (q_raw.len == 0) return Collection.make(false, &.{});
        var sp: SearchParams = .{};
        defer {
            sp.clearPairs();
            sp.entries.deinit(allocator);
        }

        sp.parseQueryInto(q_raw);
        const obj = Collection.make(false, &.{});
        for (sp.entries.items) |pair| {
            const val = RtHelpers.makeStr(pair.value);
            if (obj.asCol().lookup(pair.key)) |slot| {
                if (slot.*.isCol() and slot.asCol().kind == .array) {
                    slot.asCol().pushItem(val);
                } else {
                    const prev = slot.read();
                    slot.replace(Collection.make(true, &.{ prev, val }));
                }
            } else {
                obj.asCol().appendPair(RtHelpers.makeStr(pair.key), val);
            }
        }

        return obj;
    }

    fn buildLegacyResult(
        protocol: V,
        slashes: V,
        auth: V,
        host: V,
        port: V,
        hostname: V,
        hash: V,
        search: V,
        query: V,
        pathname: V,
        path: V,
        href: V,
    ) V {
        return Collection.make(false, &.{
            str("protocol"), protocol,
            str("slashes"),  slashes,
            str("auth"),     auth,
            str("host"),     host,
            str("port"),     port,
            str("hostname"), hostname,
            str("hash"),     hash,
            str("search"),   search,
            str("query"),    query,
            str("pathname"), pathname,
            str("path"),     path,
            str("href"),     href,
        });
    }

    fn parseLegacy(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (!a0.isStr()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"url\" argument must be of type string");
        }

        const parse_qs = Builtins.arg(args, 1).truthy();
        const raw = a0.asStr().bytes;
        if (UrlBuiltin.parseUrl(raw, null)) |u| {
            defer u.deinit();
            const has_slashes = u.has_authority and std.mem.indexOf(u8, raw, "://") != null;
            const auth_v: V = if (u.username.len > 0 or u.password.len > 0) blk: {
                const dec_u = SearchParams.decodePercent(u.username, false);
                defer allocator.free(dec_u);
                if (u.password.len == 0) break :blk RtHelpers.makeStr(dec_u);
                const dec_p = SearchParams.decodePercent(u.password, false);
                defer allocator.free(dec_p);
                break :blk String.adopt(std.mem.concat(allocator, u8, &.{ dec_u, ":", dec_p }) catch @panic("out of memory"));
            } else .nil;
            const hn_raw = if (u.hostname.len >= 2 and u.hostname[0] == '[' and u.hostname[u.hostname.len - 1] == ']')
                u.hostname[1 .. u.hostname.len - 1]
            else
                u.hostname;
            const host_v: V = if (u.hostname.len == 0 and u.port.len == 0) str("") else String.adopt(u.formatHost());
            const port_v: V = if (u.port.len > 0) RtHelpers.makeStr(u.port) else .nil;
            const hash_v: V = if (u.hash.len > 0) RtHelpers.makeStr(u.hash) else if (u.has_empty_hash) str("#") else .nil;
            const search_bytes: []const u8 = if (u.search.len > 0) u.search else if (u.has_empty_query) "?" else "";
            const search_v: V = if (search_bytes.len > 0) RtHelpers.makeStr(search_bytes) else .nil;
            const q_raw: []const u8 = if (u.search.len > 0) u.search[1..] else "";
            const query_v: V = if (parse_qs) parseQueryObj(q_raw) else if (search_bytes.len > 0) RtHelpers.makeStr(q_raw) else .nil;
            const path_v: V = if (u.pathname.len == 0 and search_bytes.len == 0) str("") else String.concat(u.pathname, search_bytes);
            return buildLegacyResult(
                RtHelpers.makeStr(u.protocol),
                if (has_slashes) boolean(true) else .nil,
                auth_v,
                host_v,
                port_v,
                RtHelpers.makeStr(hn_raw),
                hash_v,
                search_v,
                query_v,
                RtHelpers.makeStr(u.pathname),
                path_v,
                String.adopt(u.formatHref()),
            );
        }

        const parts = UrlBuiltin.splitBodyQueryHash(raw);
        const hash_v: V = if (parts.hash) |h| String.concat("#", h) else .nil;
        const search_v: V = if (parts.query) |q| String.concat("?", q) else .nil;
        const query_v: V = if (parse_qs) parseQueryObj(parts.query orelse "") else if (parts.query) |q| RtHelpers.makeStr(q) else .nil;
        const pathname_v: V = if (parts.body.len > 0) RtHelpers.makeStr(parts.body) else .nil;
        const path_v: V = if (parts.query) |q|
            String.adopt(std.mem.concat(allocator, u8, &.{ parts.body, "?", q }) catch @panic("out of memory"))
        else if (parts.body.len > 0)
            RtHelpers.makeStr(parts.body)
        else
            .nil;
        return buildLegacyResult(.nil, .nil, .nil, .nil, .nil, .nil, hash_v, search_v, query_v, pathname_v, path_v, RtHelpers.makeStr(raw));
    }

    fn newLegacyUrl(args: []const V) V {
        defer Builtins.release(args);
        const obj = buildLegacyResult(.nil, .nil, .nil, .nil, .nil, .nil, .nil, .nil, .nil, .nil, .nil, .nil);
        obj.asCol().appendPair(str("\x00tag"), str("LegacyUrl"));
        return obj;
    }

    fn resolveLegacy(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (!a0.isStr()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"from\" argument must be of type string");
        }

        const a1 = Builtins.arg(args, 1);
        if (!a1.isStr()) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"to\" argument must be of type string");
        }

        const from = a0.asStr().bytes;
        const to = a1.asStr().bytes;
        if (std.mem.indexOf(u8, from, "://") != null) {
            const base_u = UrlBuiltin.parseUrl(from, null) orelse return RtHelpers.makeStr(if (to.len > 0) to else from);
            defer base_u.deinit();
            const res_u = UrlBuiltin.parseUrl(to, base_u) orelse return RtHelpers.makeStr(to);
            defer res_u.deinit();
            return String.adopt(res_u.formatHref());
        }

        const sentinel = "http://jex.invalid";
        const sep: []const u8 = if (from.len > 0 and from[0] == '/') "" else "/";
        const base_str = std.mem.concat(allocator, u8, &.{ sentinel, sep, from }) catch @panic("out of memory");
        defer allocator.free(base_str);
        const base_u = UrlBuiltin.parseUrl(base_str, null) orelse return RtHelpers.makeStr(to);
        defer base_u.deinit();
        const res_u = UrlBuiltin.parseUrl(to, base_u) orelse return RtHelpers.makeStr(to);
        defer res_u.deinit();
        const href = res_u.formatHref();
        if (std.mem.startsWith(u8, href, sentinel)) {
            defer allocator.free(href);
            var rest = href[sentinel.len..];
            const keep_slash = (from.len > 0 and from[0] == '/') or (to.len > 0 and to[0] == '/');
            if (!keep_slash and rest.len > 0 and rest[0] == '/') rest = rest[1..];
            return RtHelpers.makeStr(rest);
        }

        return String.adopt(href);
    }

    fn fileURLToPathBuffer(args: []const V) V {
        if (comptime !feat.binary) {
            Builtins.release(args);
            unreachable;
        }

        const path_v = UrlBuiltin.fileURLToPath(args);
        if (pending != null) {
            path_v.drop();
            return .undef;
        }

        defer path_v.drop();
        return BufferBuiltin.makeFromRaw(allocator.dupe(u8, path_v.asStr().bytes) catch @panic("out of memory"), true);
    }
};
// @jex-rt:end
