// Native WHATWG URL implementation and node:url fileURLToPath / pathToFileURL helpers.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodePath = _zls.NodePath;
const RtHelpers = _zls.RtHelpers;
const SearchParams = _zls.SearchParams;
const String = _zls.String;
const UrlObject = _zls.UrlObject;
const UrlParse = _zls.UrlParse;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const UrlBuiltin = struct {
    const eq = std.mem.eql;
    const dupe = UrlObject.dupe;
    const replace = UrlObject.replace;
    const throwErr = RtHelpers.throwCodeError;
    pub const hasTupleOrigin = UrlParse.hasTupleOrigin;
    pub const isSpecial = UrlParse.isSpecial;
    pub const defaultPort = UrlParse.defaultPort;
    pub const isSchemeChar = UrlParse.isSchemeChar;
    pub const isWinDriveSeg = UrlParse.isWinDriveSeg;
    pub const isSlashPair = UrlParse.isSlashPair;
    pub const cleanInput = UrlParse.cleanInput;
    pub const parseSchemePrefix = UrlParse.parseSchemePrefix;
    pub const normalizePath = UrlParse.normalizePath;
    pub const parsePort = UrlParse.parsePort;
    pub const parseHost = UrlParse.parseHost;
    pub const splitHostPort = UrlParse.splitHostPort;
    pub const parseAuthority = UrlParse.parseAuthority;
    pub const applyOptPart = UrlParse.applyOptPart;
    pub const splitBodyQueryHash = UrlParse.splitBodyQueryHash;
    pub const parseAbsolute = UrlParse.parseAbsolute;
    pub const parseRelative = UrlParse.parseRelative;
    pub const parseUrl = UrlParse.parseUrl;

    fn parseFromArgs(args: []const V) ?*UrlObject {
        if (args.len == 0) return null;
        const raw = RtHelpers.toWebString(args[0]);
        defer allocator.free(raw);
        if (args.len < 2 or args[1].isUndef()) return parseUrl(raw, null);
        if (args[1].isCol() and args[1].asCol().kind == .url) {
            return parseUrl(raw, args[1].asCol().data.url.?);
        }

        const base_raw = RtHelpers.toWebString(args[1]);
        defer allocator.free(base_raw);
        const base_u = parseUrl(base_raw, null) orelse return null;
        defer base_u.deinit();
        return parseUrl(raw, base_u);
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const u = parseFromArgs(args) orelse return throwErr("TypeError", "ERR_INVALID_URL", "Invalid URL");
        return Collection.makeUrl(u);
    }

    fn canParse(args: []const V) V {
        defer Builtins.release(args);
        const u = parseFromArgs(args) orelse return boolean(false);
        u.deinit();
        return boolean(true);
    }

    fn parseStatic(args: []const V) V {
        defer Builtins.release(args);
        return if (parseFromArgs(args)) |u|
            Collection.makeUrl(u)
        else
            .nil;
    }

    fn getProperty(u: *UrlObject, name: []const u8) V {
        if (eq(u8, name, "href")) return String.adopt(u.formatHref());
        if (eq(u8, name, "origin")) return String.adopt(u.formatOrigin());
        if (eq(u8, name, "host")) return String.adopt(u.formatHost());
        inline for (UrlObject.str_fields) |f| if (eq(u8, name, f)) {
            const s = @field(u, f);
            return if (s.len == 0)
                str("")
            else
                String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
        };
        if (eq(u8, name, "searchParams")) {
            if (use_arc and u.params_col != null) return u.params_col.?.read();
            const sp = SearchParams.create();
            sp.parseQueryInto(u.search);
            const res = Collection.makeSearchParams(sp);
            if (!use_arc) return res;
            sp.owner_url = u;
            u.params_col = res.asCol();
            return res.asCol().read();
        }

        if (eq(u8, name, "toString") or eq(u8, name, "toJSON")) {
            fail("URL methods require direct calls");
        }

        return .undef;
    }

    fn setProtocolOrPort(u: *UrlObject, is_proto: bool, cleaned: []const u8) void {
        if (is_proto) {
            const end = std.mem.indexOfScalar(u8, cleaned, ':') orelse cleaned.len;
            if (end == 0 or !std.ascii.isAlphabetic(cleaned[0])) return;
            for (cleaned[1..end]) |c| if (!isSchemeChar(c)) return;
            const next = allocator.alloc(u8, end + 1) catch @panic("out of memory");
            for (cleaned[0..end], 0..) |c, i| next[i] = std.ascii.toLower(c);
            next[end] = ':';
            if (isSpecial(next) != isSpecial(u.protocol) or eq(u8, next, "file:") != eq(
                u8,
                u.protocol,
                "file:",
            )) {
                allocator.free(next);
                return;
            }

            replace(&u.protocol, next);
            if (defaultPort(u.protocol)) |def| {
                if (eq(u8, u.port, def)) replace(&u.port, dupe(""));
            }

            return;
        }

        if (!u.has_authority or eq(u8, u.protocol, "file:") or u.hostname.len == 0) {
            return;
        }

        if (cleaned.len == 0) return replace(&u.port, dupe(""));
        var n: usize = 0;
        while (n < cleaned.len and cleaned[n] >= '0' and cleaned[n] <= '9') n += 1;
        if (n > 0) {
            if (parsePort(cleaned[0..n], u.protocol)) |pt| replace(&u.port, pt);
        }
    }

    fn setProperty(u: *UrlObject, name: []const u8, value: V) void {
        const raw = RtHelpers.toWebString(value);
        defer allocator.free(raw);
        if (eq(u8, name, "href")) {
            const parsed = parseUrl(raw, null) orelse {
                _ = throwErr("TypeError", "ERR_INVALID_URL", "Invalid URL");
                return;
            };
            inline for (UrlObject.str_fields) |f| replace(&@field(u, f), @field(parsed, f));
            u.has_authority = parsed.has_authority;
            u.has_empty_query = parsed.has_empty_query;
            u.has_empty_hash = parsed.has_empty_hash;
            allocator.destroy(parsed);
            return u.syncToParams();
        }

        const cleaned = cleanInput(raw);
        defer allocator.free(cleaned);
        const special = isSpecial(u.protocol);
        const is_file = eq(u8, u.protocol, "file:");
        if (eq(u8, name, "protocol")) return setProtocolOrPort(u, true, cleaned);
        if (eq(u8, name, "port")) return setProtocolOrPort(u, false, cleaned);
        if (eq(u8, name, "username") or eq(u8, name, "password")) {
            if (!u.has_authority or is_file or u.hostname.len == 0) return;
            const enc = SearchParams.percentEncode(raw, .userinfo);
            if (eq(u8, name, "username")) {
                replace(&u.username, enc);
            } else {
                replace(&u.password, enc);
            }
        } else if (eq(u8, name, "hostname")) {
            if (u.has_authority) {
                if (parseHost(cleaned, special, is_file)) |hn| replace(&u.hostname, hn);
            }
        } else if (eq(u8, name, "host")) {
            if (!u.has_authority) return;
            const hp = splitHostPort(cleaned) orelse return;
            const hn = parseHost(hp.host, special, is_file) orelse return;
            replace(&u.hostname, hn);
            if (hp.port.len > 0 and !is_file) setProtocolOrPort(u, false, hp.port);
        } else if (eq(u8, name, "pathname")) {
            if (u.has_authority) replace(&u.pathname, normalizePath(cleaned, special, is_file));
        } else if (eq(u8, name, "search")) {
            const q: ?[]const u8 = if (cleaned.len == 0)
                null
            else if (cleaned[0] == '?')
                cleaned[1..]
            else
                cleaned;
            applyOptPart(&u.search, &u.has_empty_query, q, "?", if (special)
                .special_query
            else
                .query);
            u.syncToParams();
        } else if (eq(u8, name, "hash")) {
            const h: ?[]const u8 = if (cleaned.len == 0)
                null
            else if (cleaned[0] == '#')
                cleaned[1..]
            else
                cleaned;
            applyOptPart(&u.hash, &u.has_empty_hash, h, "#", .fragment);
        }
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "toJSON")) {
            return String.adopt(base.asCol().data.url.?.formatHref());
        }

        fail("unsupported URL method");
    }

    fn toJson(u: *const UrlObject) V {
        return String.adopt(u.formatHref());
    }

    fn hasEncodedSep(path: []const u8, win: bool) bool {
        var i: usize = 0;
        while (i + 2 < path.len) : (i += 1) {
            if (path[i] != '%') continue;
            const hi = BufferBuiltin.hexNibble(path[i + 1]) orelse continue;
            const lo = BufferBuiltin.hexNibble(path[i + 2]) orelse continue;
            if (((hi << 4) | lo) == '/' or (win and ((hi << 4) | lo) == '\\')) {
                return true;
            }
        }

        return false;
    }

    fn fileURLToPath(args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        var temp_u: ?*UrlObject = null;
        defer if (temp_u) |tu| tu.deinit();
        const u: *const UrlObject = if (first.isCol() and first.asCol().kind == .url)
            first.asCol().data.url.?
        else if (first.isStr()) blk: {
            temp_u = parseUrl(first.asStr().bytes, null) orelse return throwErr(
                "TypeError",
                "ERR_INVALID_URL",
                "Invalid URL",
            );
            break :blk temp_u.?;
        } else return throwErr(
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "The \"path\" argument must be of type string or an instance of URL",
        );
        if (!eq(u8, u.protocol, "file:")) {
            return throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
        }

        if (hasEncodedSep(u.pathname, NodePath.native_win)) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_FILE_URL_PATH",
                "File URL path must not include encoded separators",
            );
        }

        const decoded = SearchParams.decodePercent(u.pathname, false);
        if (!NodePath.native_win) {
            if (u.hostname.len > 0) {
                allocator.free(decoded);
                return throwErr(
                    "TypeError",
                    "ERR_INVALID_FILE_URL_HOST",
                    "File URL host must be \"localhost\" or empty on POSIX",
                );
            }

            return String.adopt(decoded);
        }

        defer allocator.free(decoded);
        for (decoded) |*c| if (c.* == '/') {
            c.* = '\\';
        };
        if (u.hostname.len > 0) {
            return String.adopt(std.mem.concat(
                allocator,
                u8,
                &.{ "\\\\", u.hostname, decoded },
            ) catch @panic("out of memory"));
        }

        if (decoded.len < 3 or decoded[0] != '\\' or !std.ascii.isAlphabetic(decoded[1]) or
            decoded[2] != ':' or (decoded.len > 3 and decoded[3] != '\\'))
        {
            return throwErr("TypeError", "ERR_INVALID_FILE_URL_PATH", "File URL path must be absolute");
        }

        return String.adopt(if (decoded.len == 3)
            std.mem.concat(allocator, u8, &.{ decoded[1..], "\\" }) catch @panic("out of memory")
        else
            allocator.dupe(u8, decoded[1..]) catch @panic("out of memory"));
    }

    fn pathToFileURL(args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        if (!first.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"path\" argument must be of type string",
            );
        }

        const raw = first.asStr().bytes;
        const trailing = raw.len > 0 and NodePath.isSep(raw[raw.len - 1], NodePath.native_win);
        const resolved = NodePath.resolveSlice(&.{raw}, NodePath.native_win);
        defer allocator.free(resolved);
        const u = UrlObject.createEmpty();
        u.protocol = dupe("file:");
        u.has_authority = true;
        var path_src: []const u8 = resolved;
        if (NodePath.native_win and resolved.len >= 2 and resolved[0] == '\\' and resolved[1] == '\\') {
            const rest = resolved[2..];
            const slash = std.mem.indexOfScalar(u8, rest, '\\') orelse rest.len;
            if (slash == 0) {
                u.deinit();
                return throwErr("TypeError", "ERR_INVALID_ARG_VALUE", "Empty UNC servername");
            }

            u.hostname = allocator.alloc(u8, slash) catch @panic("out of memory");
            for (rest[0..slash], 0..) |c, i| u.hostname[i] = std.ascii.toLower(c);
            path_src = if (slash < rest.len) rest[slash..] else "/";
        }

        if (NodePath.native_win)
            for (resolved) |*c|
                if (c.* == '\\') {
                    c.* = '/';
                };
        const enc = SearchParams.percentEncode(path_src, .file_path);
        defer if (enc.len > 0) allocator.free(enc);
        const pre: []const u8 = if (NodePath.native_win and u.hostname.len == 0)
            "/"
        else
            "";
        const suf: []const u8 = if (trailing and (enc.len == 0 or enc[enc.len - 1] != '/'))
            "/"
        else
            "";
        u.pathname = std.mem.concat(allocator, u8, &.{ pre, enc, suf }) catch @panic("out of memory");
        return Collection.makeUrl(u);
    }
};
// @jex-rt:end
