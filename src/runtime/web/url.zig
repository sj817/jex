// Native WHATWG URL implementation and node:url fileURLToPath / pathToFileURL helpers.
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
const UrlExtra = _zls.UrlExtra;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const UrlObject = struct {
    const str_fields = .{ "protocol", "username", "password", "hostname", "port", "pathname", "search", "hash" };

    protocol: []u8 = &.{},
    username: []u8 = &.{},
    password: []u8 = &.{},
    hostname: []u8 = &.{},
    port: []u8 = &.{},
    pathname: []u8 = &.{},
    search: []u8 = &.{},
    hash: []u8 = &.{},
    has_authority: bool = false,
    has_empty_query: bool = false,
    has_empty_hash: bool = false,
    params_col: ?*Collection = null,

    fn dupe(s: []const u8) []u8 {
        if (s.len == 0) return &.{};
        return allocator.dupe(u8, s) catch @panic("out of memory");
    }
    fn push(out: *std.ArrayList(u8), s: []const u8) void {
        out.appendSlice(allocator, s) catch @panic("out of memory");
    }
    fn pushCh(out: *std.ArrayList(u8), c: u8) void {
        out.append(allocator, c) catch @panic("out of memory");
    }
    fn createEmpty() *UrlObject {
        const u = allocator.create(UrlObject) catch @panic("out of memory");
        u.* = .{};
        return u;
    }
    fn replace(slot: *[]u8, next: []u8) void {
        if (slot.*.len > 0) allocator.free(slot.*);
        slot.* = next;
    }
    fn deinit(self: *UrlObject) void {
        if (self.params_col) |pc| {
            pc.data.search_params.?.owner_url = null;
            pc.drop();
        }
        inline for (str_fields) |f| if (@field(self, f).len > 0) allocator.free(@field(self, f));
        allocator.destroy(self);
    }
    fn clone(self: *const UrlObject) *UrlObject {
        const u = createEmpty();
        inline for (str_fields) |f| @field(u, f) = dupe(@field(self, f));
        u.has_authority = self.has_authority;
        u.has_empty_query = self.has_empty_query;
        u.has_empty_hash = self.has_empty_hash;
        return u;
    }
    fn formatHref(self: *const UrlObject) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        push(&out, self.protocol);
        if (self.has_authority) {
            push(&out, "//");
            if (self.username.len > 0 or self.password.len > 0) {
                push(&out, self.username);
                if (self.password.len > 0) pushCh(&out, ':');
                push(&out, self.password);
                pushCh(&out, '@');
            }
            push(&out, self.hostname);
            if (self.port.len > 0) pushCh(&out, ':');
            push(&out, self.port);
        }
        push(&out, self.pathname);
        if (self.search.len > 0) push(&out, self.search) else if (self.has_empty_query) pushCh(&out, '?');
        if (self.hash.len > 0) push(&out, self.hash) else if (self.has_empty_hash) pushCh(&out, '#');
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn formatHost(self: *const UrlObject) []u8 {
        if (self.port.len == 0) return allocator.dupe(u8, self.hostname) catch @panic("out of memory");
        return std.mem.concat(allocator, u8, &.{ self.hostname, ":", self.port }) catch @panic("out of memory");
    }
    fn formatOrigin(self: *const UrlObject) []u8 {
        if (!UrlBuiltin.hasTupleOrigin(self.protocol)) return allocator.dupe(u8, "null") catch @panic("out of memory");
        const host = self.formatHost();
        defer allocator.free(host);
        return std.mem.concat(allocator, u8, &.{ self.protocol, "//", host }) catch @panic("out of memory");
    }
    fn syncFromParams(self: *UrlObject, sp: *const SearchParams) void {
        const s = sp.serialize();
        defer allocator.free(s);
        self.has_empty_query = false;
        replace(&self.search, if (s.len == 0) dupe("") else std.mem.concat(allocator, u8, &.{ "?", s }) catch @panic("out of memory"));
    }
    fn syncToParams(self: *UrlObject) void {
        if (self.params_col) |pc| {
            pc.data.search_params.?.clearPairs();
            pc.data.search_params.?.parseQueryInto(self.search);
        }
    }
};

pub const UrlBuiltin = struct {
    const eq = std.mem.eql;
    const dupe = UrlObject.dupe;
    const replace = UrlObject.replace;
    const throwErr = RtHelpers.throwCodeError;

    fn hasTupleOrigin(p: []const u8) bool {
        return eq(u8, p, "http:") or eq(u8, p, "https:") or eq(u8, p, "ws:") or eq(u8, p, "wss:") or eq(u8, p, "ftp:");
    }
    fn isSpecial(p: []const u8) bool {
        return hasTupleOrigin(p) or eq(u8, p, "file:");
    }
    fn defaultPort(p: []const u8) ?[]const u8 {
        if (eq(u8, p, "http:") or eq(u8, p, "ws:")) return "80";
        if (eq(u8, p, "https:") or eq(u8, p, "wss:")) return "443";
        return if (eq(u8, p, "ftp:")) "21" else null;
    }
    fn isSchemeChar(c: u8) bool {
        return std.ascii.isAlphabetic(c) or (c >= '0' and c <= '9') or c == '+' or c == '-' or c == '.';
    }
    fn isWinDriveSeg(s: []const u8) bool {
        return s.len == 2 and std.ascii.isAlphabetic(s[0]) and (s[1] == ':' or s[1] == '|');
    }
    fn isSlashPair(s: []const u8, special: bool) bool {
        return s.len >= 2 and (s[0] == '/' or (special and s[0] == '\\')) and (s[1] == '/' or (special and s[1] == '\\'));
    }
    fn cleanInput(raw: []const u8) []u8 {
        var lo: usize = 0;
        var hi: usize = raw.len;
        while (lo < hi and raw[lo] <= 0x20) lo += 1;
        while (hi > lo and raw[hi - 1] <= 0x20) hi -= 1;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (raw[lo..hi]) |b| if (b != '\t' and b != '\n' and b != '\r') UrlObject.pushCh(&out, b);
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn parseSchemePrefix(s: []const u8) ?struct { proto: []u8, rest: []const u8 } {
        if (s.len < 2 or !std.ascii.isAlphabetic(s[0])) return null;
        var i: usize = 1;
        while (i < s.len and isSchemeChar(s[i])) i += 1;
        if (i >= s.len or s[i] != ':') return null;
        const proto = allocator.alloc(u8, i + 1) catch @panic("out of memory");
        for (s[0..i], 0..) |c, idx| proto[idx] = std.ascii.toLower(c);
        proto[i] = ':';
        return .{ .proto = proto, .rest = s[i + 1 ..] };
    }
    fn normalizePath(raw: []const u8, special: bool, is_file: bool) []u8 {
        const leading = special or (raw.len > 0 and raw[0] == '/');
        const body = if (raw.len > 0 and (raw[0] == '/' or (special and raw[0] == '\\'))) raw[1..] else raw;
        if (!leading and body.len == 0) return dupe("");
        var segs: std.ArrayList([]u8) = .empty;
        defer {
            for (segs.items) |seg| if (seg.len > 0) allocator.free(seg);
            segs.deinit(allocator);
        }
        var pos: usize = 0;
        while (pos <= body.len) {
            var end = pos;
            while (end < body.len and body[end] != '/' and (!special or body[end] != '\\')) end += 1;
            const seg = body[pos..end];
            const last = end == body.len;
            const single = eq(u8, seg, ".") or std.ascii.eqlIgnoreCase(seg, "%2e");
            const double = eq(u8, seg, "..") or std.ascii.eqlIgnoreCase(seg, ".%2e") or std.ascii.eqlIgnoreCase(seg, "%2e.") or std.ascii.eqlIgnoreCase(seg, "%2e%2e");
            if (single) {
                if (last) segs.append(allocator, dupe("")) catch @panic("out of memory");
            } else if (double) {
                if (segs.items.len > 0 and !(is_file and segs.items.len == 1 and isWinDriveSeg(segs.items[0]))) {
                    const popped = segs.pop().?;
                    if (popped.len > 0) allocator.free(popped);
                }
                if (last) segs.append(allocator, dupe("")) catch @panic("out of memory");
            } else {
                const enc = SearchParams.percentEncode(seg, .path);
                if (is_file and segs.items.len == 0 and isWinDriveSeg(enc)) enc[1] = ':';
                segs.append(allocator, enc) catch @panic("out of memory");
            }
            if (last) break;
            pos = end + 1;
        }
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        if (leading) UrlObject.pushCh(&out, '/');
        for (segs.items, 0..) |seg, i| {
            if (i > 0) UrlObject.pushCh(&out, '/');
            UrlObject.push(&out, seg);
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn parsePort(raw: []const u8, proto: []const u8) ?[]u8 {
        if (raw.len == 0) return dupe("");
        var val: u32 = 0;
        for (raw) |c| {
            if (c < '0' or c > '9') return null;
            val = val * 10 + (c - '0');
            if (val > 65535) return null;
        }
        var buf: [8]u8 = undefined;
        const fmt = std.fmt.bufPrint(&buf, "{d}", .{val}) catch unreachable;
        if (defaultPort(proto)) |def| if (eq(u8, fmt, def)) return dupe("");
        return dupe(fmt);
    }
    fn parseHost(raw: []const u8, special: bool, is_file: bool) ?[]u8 {
        if (raw.len == 0) return if (special and !is_file) null else dupe("");
        if (raw[0] == '[') {
            if (raw.len < 4 or raw[raw.len - 1] != ']') return null;
            for (raw[1 .. raw.len - 1]) |c| if (BufferBuiltin.hexNibble(c) == null and c != ':' and c != '.') return null;
            const out = allocator.alloc(u8, raw.len) catch @panic("out of memory");
            for (raw, 0..) |c, i| out[i] = std.ascii.toLower(c);
            return out;
        }
        if (special) {
            var has_non_ascii = false;
            for (raw) |c| if (c >= 0x80) {
                has_non_ascii = true;
                break;
            };
            if (has_non_ascii) return UrlExtra.hostToAscii(raw);
        }
        for (raw) |c| {
            const bad_sp = c <= 0x20 or c >= 0x7F or std.mem.indexOfScalar(u8, "#/:<>?@[\\]^|", c) != null;
            const bad_ns = std.mem.indexOfScalar(u8, "/?#@:[]\\", c) != null;
            if ((special and bad_sp) or (!special and bad_ns)) return null;
        }
        if (is_file and std.ascii.eqlIgnoreCase(raw, "localhost")) return dupe("");
        const out = allocator.alloc(u8, raw.len) catch @panic("out of memory");
        for (raw, 0..) |c, i| out[i] = if (special) std.ascii.toLower(c) else c;
        return out;
    }
    fn splitHostPort(hp: []const u8) ?struct { host: []const u8, port: []const u8 } {
        if (hp.len > 0 and hp[0] == '[') {
            const close = std.mem.indexOfScalar(u8, hp, ']') orelse return null;
            if (close + 1 < hp.len) return if (hp[close + 1] == ':') .{ .host = hp[0 .. close + 1], .port = hp[close + 2 ..] } else null;
            return .{ .host = hp, .port = "" };
        }
        if (std.mem.indexOfScalar(u8, hp, ':')) |colon| return .{ .host = hp[0..colon], .port = hp[colon + 1 ..] };
        return .{ .host = hp, .port = "" };
    }
    fn parseAuthority(u: *UrlObject, auth: []const u8, special: bool, is_file: bool) bool {
        var hostport = auth;
        var i = auth.len;
        while (i > 0 and auth[i - 1] != '@') i -= 1;
        if (i > 0) {
            if (is_file) return false;
            const info = auth[0 .. i - 1];
            hostport = auth[i..];
            if (std.mem.indexOfScalar(u8, info, ':')) |colon| {
                replace(&u.username, SearchParams.percentEncode(info[0..colon], .userinfo));
                replace(&u.password, SearchParams.percentEncode(info[colon + 1 ..], .userinfo));
            } else replace(&u.username, SearchParams.percentEncode(info, .userinfo));
        }
        const hp = splitHostPort(hostport) orelse return false;
        if (is_file and hp.port.len > 0) return false;
        const hn = parseHost(hp.host, special, is_file) orelse return false;
        const pt = parsePort(hp.port, u.protocol) orelse {
            if (hn.len > 0) allocator.free(hn);
            return false;
        };
        replace(&u.hostname, hn);
        replace(&u.port, pt);
        return true;
    }
    fn applyOptPart(slot: *[]u8, empty_flag: *bool, val: ?[]const u8, prefix: []const u8, mode: SearchParams.EncodeSet) void {
        const v = val orelse {
            replace(slot, dupe(""));
            empty_flag.* = false;
            return;
        };
        empty_flag.* = v.len == 0;
        if (v.len == 0) return replace(slot, dupe(""));
        const enc = SearchParams.percentEncode(v, mode);
        defer if (enc.len > 0) allocator.free(enc);
        replace(slot, std.mem.concat(allocator, u8, &.{ prefix, enc }) catch @panic("out of memory"));
    }
    fn splitBodyQueryHash(s: []const u8) struct { body: []const u8, query: ?[]const u8, hash: ?[]const u8 } {
        const h = std.mem.indexOfScalar(u8, s, '#');
        const head = if (h) |idx| s[0..idx] else s;
        const q = std.mem.indexOfScalar(u8, head, '?');
        return .{
            .body = if (q) |idx| head[0..idx] else head,
            .query = if (q) |idx| head[idx + 1 ..] else null,
            .hash = if (h) |idx| s[idx + 1 ..] else null,
        };
    }
    fn parseAbsolute(proto: []u8, rest: []const u8) ?*UrlObject {
        const u = UrlObject.createEmpty();
        u.protocol = proto;
        const parts = splitBodyQueryHash(rest);
        const special = isSpecial(u.protocol);
        const is_file = eq(u8, u.protocol, "file:");
        applyOptPart(&u.search, &u.has_empty_query, parts.query, "?", if (special) .special_query else .query);
        applyOptPart(&u.hash, &u.has_empty_hash, parts.hash, "#", .fragment);
        if (!is_file and !special and !std.mem.startsWith(u8, parts.body, "//")) {
            replace(&u.pathname, SearchParams.percentEncode(parts.body, .c0));
            return u;
        }
        u.has_authority = true;
        var b = parts.body;
        var slashes: usize = 0;
        if (is_file) {
            while (slashes < 2 and b.len > 0 and (b[0] == '/' or b[0] == '\\')) : (slashes += 1) b = b[1..];
        } else if (special) {
            while (b.len > 0 and (b[0] == '/' or b[0] == '\\')) b = b[1..];
        } else b = b[2..];
        if (!is_file or (slashes == 2 and b.len > 0 and b[0] != '/' and b[0] != '\\')) {
            var end: usize = 0;
            while (end < b.len and b[end] != '/' and (!special or b[end] != '\\')) end += 1;
            if (!(is_file and isWinDriveSeg(b[0..end]))) {
                if (!parseAuthority(u, b[0..end], special, is_file)) {
                    u.deinit();
                    return null;
                }
                b = b[end..];
            }
        }
        replace(&u.pathname, if (special or b.len > 0) normalizePath(b, special, is_file) else dupe(""));
        return u;
    }
    fn parseRelative(cleaned: []const u8, base: *const UrlObject) ?*UrlObject {
        const special = isSpecial(base.protocol);
        const is_file = eq(u8, base.protocol, "file:");
        if (cleaned.len == 0 or cleaned[0] == '#') {
            const u = base.clone();
            applyOptPart(&u.hash, &u.has_empty_hash, if (cleaned.len == 0) null else cleaned[1..], "#", .fragment);
            return u;
        }
        if (!base.has_authority) return null;
        if (isSlashPair(cleaned, special)) return parseAbsolute(dupe(base.protocol), cleaned);
        const u = base.clone();
        const parts = splitBodyQueryHash(cleaned);
        applyOptPart(&u.search, &u.has_empty_query, parts.query, "?", if (special) .special_query else .query);
        applyOptPart(&u.hash, &u.has_empty_hash, parts.hash, "#", .fragment);
        if (cleaned[0] == '?') return u;
        const root_rel = parts.body.len > 0 and (parts.body[0] == '/' or (special and parts.body[0] == '\\'));
        const prefix: []const u8 = if (root_rel)
            (if (is_file and base.pathname.len >= 3 and isWinDriveSeg(base.pathname[1..3]) and
                !(parts.body.len >= 3 and isWinDriveSeg(parts.body[1..3]))) base.pathname[0..3] else "")
        else blk: {
            var k = base.pathname.len;
            while (k > 0 and base.pathname[k - 1] != '/') k -= 1;
            break :blk if (k > 0) base.pathname[0..k] else "/";
        };
        const comb = std.mem.concat(allocator, u8, &.{ prefix, parts.body }) catch @panic("out of memory");
        defer allocator.free(comb);
        replace(&u.pathname, normalizePath(comb, special, is_file));
        return u;
    }
    fn parseUrl(raw: []const u8, base: ?*const UrlObject) ?*UrlObject {
        const cleaned = cleanInput(raw);
        defer allocator.free(cleaned);
        if (parseSchemePrefix(cleaned)) |sp| {
            if (base) |b| {
                if (isSpecial(sp.proto) and !eq(u8, sp.proto, "file:") and eq(u8, sp.proto, b.protocol) and !isSlashPair(sp.rest, true)) {
                    allocator.free(sp.proto);
                    return parseRelative(sp.rest, b);
                }
            }
            return parseAbsolute(sp.proto, sp.rest);
        }
        return if (base) |b| parseRelative(cleaned, b) else null;
    }
    fn parseFromArgs(args: []const V) ?*UrlObject {
        if (args.len == 0) return null;
        const raw = RtHelpers.toWebString(args[0]);
        defer allocator.free(raw);
        if (args.len < 2 or args[1].isUndef()) return parseUrl(raw, null);
        if (args[1].isCol() and args[1].asCol().kind == .url) return parseUrl(raw, args[1].asCol().data.url.?);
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
        return if (parseFromArgs(args)) |u| Collection.makeUrl(u) else .nil;
    }
    fn getProperty(u: *UrlObject, name: []const u8) V {
        if (eq(u8, name, "href")) return String.adopt(u.formatHref());
        if (eq(u8, name, "origin")) return String.adopt(u.formatOrigin());
        if (eq(u8, name, "host")) return String.adopt(u.formatHost());
        inline for (UrlObject.str_fields) |f| if (eq(u8, name, f)) {
            const s = @field(u, f);
            return if (s.len == 0) str("") else String.adopt(allocator.dupe(u8, s) catch @panic("out of memory"));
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
        if (eq(u8, name, "toString") or eq(u8, name, "toJSON")) fail("URL methods require direct calls");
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
            if (isSpecial(next) != isSpecial(u.protocol) or eq(u8, next, "file:") != eq(u8, u.protocol, "file:")) {
                allocator.free(next);
                return;
            }
            replace(&u.protocol, next);
            if (defaultPort(u.protocol)) |def| if (eq(u8, u.port, def)) replace(&u.port, dupe(""));
            return;
        }
        if (!u.has_authority or eq(u8, u.protocol, "file:") or u.hostname.len == 0) return;
        if (cleaned.len == 0) return replace(&u.port, dupe(""));
        var n: usize = 0;
        while (n < cleaned.len and cleaned[n] >= '0' and cleaned[n] <= '9') n += 1;
        if (n > 0) if (parsePort(cleaned[0..n], u.protocol)) |pt| replace(&u.port, pt);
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
            if (eq(u8, name, "username")) replace(&u.username, enc) else replace(&u.password, enc);
        } else if (eq(u8, name, "hostname")) {
            if (u.has_authority) if (parseHost(cleaned, special, is_file)) |hn| replace(&u.hostname, hn);
        } else if (eq(u8, name, "host")) {
            if (!u.has_authority) return;
            const hp = splitHostPort(cleaned) orelse return;
            const hn = parseHost(hp.host, special, is_file) orelse return;
            replace(&u.hostname, hn);
            if (hp.port.len > 0 and !is_file) setProtocolOrPort(u, false, hp.port);
        } else if (eq(u8, name, "pathname")) {
            if (u.has_authority) replace(&u.pathname, normalizePath(cleaned, special, is_file));
        } else if (eq(u8, name, "search")) {
            const q: ?[]const u8 = if (cleaned.len == 0) null else if (cleaned[0] == '?') cleaned[1..] else cleaned;
            applyOptPart(&u.search, &u.has_empty_query, q, "?", if (special) .special_query else .query);
            u.syncToParams();
        } else if (eq(u8, name, "hash")) {
            const h: ?[]const u8 = if (cleaned.len == 0) null else if (cleaned[0] == '#') cleaned[1..] else cleaned;
            applyOptPart(&u.hash, &u.has_empty_hash, h, "#", .fragment);
        }
    }
    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        if (comptime eq(u8, name, "toString") or eq(u8, name, "toJSON")) return String.adopt(base.asCol().data.url.?.formatHref());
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
            if (((hi << 4) | lo) == '/' or (win and ((hi << 4) | lo) == '\\')) return true;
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
            temp_u = parseUrl(first.asStr().bytes, null) orelse return throwErr("TypeError", "ERR_INVALID_URL", "Invalid URL");
            break :blk temp_u.?;
        } else return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be of type string or an instance of URL");
        if (!eq(u8, u.protocol, "file:")) return throwErr("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
        if (hasEncodedSep(u.pathname, NodePath.native_win)) return throwErr("TypeError", "ERR_INVALID_FILE_URL_PATH", "File URL path must not include encoded separators");
        const decoded = SearchParams.decodePercent(u.pathname, false);
        if (!NodePath.native_win) {
            if (u.hostname.len > 0) {
                allocator.free(decoded);
                return throwErr("TypeError", "ERR_INVALID_FILE_URL_HOST", "File URL host must be \"localhost\" or empty on POSIX");
            }
            return String.adopt(decoded);
        }
        defer allocator.free(decoded);
        for (decoded) |*c| if (c.* == '/') {
            c.* = '\\';
        };
        if (u.hostname.len > 0) return String.adopt(std.mem.concat(allocator, u8, &.{ "\\\\", u.hostname, decoded }) catch @panic("out of memory"));
        if (decoded.len < 3 or decoded[0] != '\\' or !std.ascii.isAlphabetic(decoded[1]) or decoded[2] != ':' or (decoded.len > 3 and decoded[3] != '\\')) {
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
        if (!first.isStr()) return throwErr("TypeError", "ERR_INVALID_ARG_TYPE", "The \"path\" argument must be of type string");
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
        if (NodePath.native_win) for (resolved) |*c| if (c.* == '\\') {
            c.* = '/';
        };
        const enc = SearchParams.percentEncode(path_src, .file_path);
        defer if (enc.len > 0) allocator.free(enc);
        const pre: []const u8 = if (NodePath.native_win and u.hostname.len == 0) "/" else "";
        const suf: []const u8 = if (trailing and (enc.len == 0 or enc[enc.len - 1] != '/')) "/" else "";
        u.pathname = std.mem.concat(allocator, u8, &.{ pre, enc, suf }) catch @panic("out of memory");
        return Collection.makeUrl(u);
    }
};
