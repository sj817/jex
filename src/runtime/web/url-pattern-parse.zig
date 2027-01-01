// URLPattern string, authority, and tail parsing helpers.
// Native WHATWG URLPattern implementation (works in both ARC and --no-arc).
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Flow = _zls.Flow;
const RtHelpers = _zls.RtHelpers;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlObject = _zls.UrlObject;
const UrlPatternOps = _zls.UrlPatternOps;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const UrlPatternParse = struct {
    const Comps = UrlPatternOps.Comps;
    const eq = UrlPatternOps.eq;
    const isIdent = UrlPatternOps.isIdent;
    fn stripEdge(s: []const u8, ch: u8, lead: bool) []const u8 {
        return if (s.len == 0)
            s
        else if (lead)
            (if (s[0] == ch)
                s[1..]
            else
                s)
        else
            (if (s[s.len - 1] == ch)
                s[0 .. s.len - 1]
            else
                s);
    }

    fn defaultPortFor(p: []const u8) ?[]const u8 {
        if (std.ascii.eqlIgnoreCase(p, "http") or std.ascii.eqlIgnoreCase(p, "ws")) {
            return "80";
        }

        if (std.ascii.eqlIgnoreCase(p, "https") or std.ascii.eqlIgnoreCase(p, "wss")) {
            return "443";
        }

        return if (std.ascii.eqlIgnoreCase(p, "ftp"))
            "21"
        else
            null;
    }

    fn resolveRelPath(base_path: []const u8, rel: []const u8) []u8 {
        if (rel.len > 0 and rel[0] == '/') {
            return RtHelpers.dupeBytes(allocator, rel);
        }

        var k = base_path.len;
        while (k > 0 and base_path[k - 1] != '/') k -= 1;
        return std.mem.concat(allocator, u8, &.{ if (k > 0)
            base_path[0..k]
        else
            "/", rel }) catch @panic("out of memory");
    }

    fn parseBaseVal(v: V) ?*UrlObject {
        if (v.isCol() and v.asCol().kind == .url) {
            return v.asCol().data.url.?.clone();
        }

        const raw = RtHelpers.toWebString(v);
        defer allocator.free(raw);
        return UrlBuiltin.parseUrl(raw, null);
    }

    fn fillFromUrl(u: *const UrlObject, out: *Comps) void {
        const srcs = [8][]const u8{
            stripEdge(u.protocol, ':', false), u.username,
            u.password,                        u.hostname,
            u.port,                            u.pathname,
            stripEdge(u.search, '?', true),    stripEdge(u.hash, '#', true),
        };
        for (srcs, 0..) |s, i| out.set(i, s);
    }

    fn splitTail(tail: []const u8) struct { path: []const u8, search: ?[]const u8, hash: ?[]const u8 } {
        var d: usize = 0;
        var q: ?usize = null;
        var h: ?usize = null;
        var grp = false;
        var i: usize = 0;
        while (i < tail.len) : (i += 1) {
            const c = tail[i];
            if (c == '\\' and i + 1 < tail.len) {
                i += 1;
                grp = false;
            } else if (c == '(' or c == '{') {
                d += 1;
                grp = false;
            } else if ((c == ')' or c == '}') and d > 0) {
                d -= 1;
                grp = d == 0;
            } else if (d == 0 and c == '#') {
                h = i;
                break;
            } else if (d == 0 and q == null) {
                if (c == ':' and i + 1 < tail.len and isIdent(tail[i + 1])) {
                    while (i + 1 < tail.len and isIdent(tail[i + 1])) i += 1;
                    grp = true;
                } else if (c == '*')
                    grp = true
                else if (c == '?') {
                    if (grp) {
                        grp = false;
                    } else {
                        q = i;
                    }
                } else grp = false;
            }
        }

        const head = if (h) |hi| tail[0..hi] else tail;
        return .{ .path = if (q) |qi|
            head[0..qi]
        else
            head, .search = if (q) |qi|
            head[qi + 1 ..]
        else
            null, .hash = if (h) |hi|
            tail[hi + 1 ..]
        else
            null };
    }

    fn parseAuthority(auth: []const u8, out: *Comps) void {
        var hp = auth;
        var d: usize = 0;
        var at_pos: ?usize = null;
        for (auth, 0..) |c, idx| {
            if (c == '(' or c == '{') {
                d += 1;
            } else if ((c == ')' or c == '}') and d > 0) {
                d -= 1;
            } else if (d == 0 and c == '@') {
                at_pos = idx;
            }
        }

        if (at_pos) |ai| {
            hp = auth[ai + 1 ..];
            if (std.mem.indexOfScalar(u8, auth[0..ai], ':')) |ci| {
                out.set(1, auth[0..ci]);
                out.set(2, auth[ci + 1 .. ai]);
            } else out.set(1, auth[0..ai]);
        }

        if (hp.len > 0 and hp[0] == '[') {
            if (std.mem.indexOfScalar(u8, hp, ']')) |cl| {
                out.set(3, hp[0 .. cl + 1]);
                out.set(4, if (cl + 1 < hp.len and hp[cl + 1] == ':')
                    hp[cl + 2 ..]
                else
                    "");
                return;
            }
        }

        var rd: usize = 0;
        var i = hp.len;
        while (i > 0) {
            i -= 1;
            const c = hp[i];
            if (c == ')' or c == '}')
                rd += 1
            else if ((c == '(' or c == '{') and rd > 0)
                rd -= 1
            else if (rd == 0 and c == ':' and i > 0 and hp[i - 1] != '.' and hp[i - 1] != ':') {
                out.set(3, hp[0..i]);
                out.set(4, hp[i + 1 ..]);
                return;
            }
        }

        out.set(3, hp);
        out.set(4, "");
    }

    fn findProtocolColon(raw: []const u8) ?usize {
        var d: usize = 0;
        var pure = raw.len > 0 and std.ascii.isAlphabetic(raw[0]);
        for (raw, 0..) |c, i| {
            if (c == '(' or c == '{') {
                d += 1;
                pure = false;
            } else if ((c == ')' or c == '}') and d > 0)
                d -= 1
            else if (d == 0) {
                if (c == '/' or c == '?' or c == '#') return null;
                if (c == ':') {
                    if (i > 0 and (pure or (i + 2 < raw.len and raw[i + 1] == '/' and raw[i + 2] == '/'))) {
                        return i;
                    } else {
                        return null;
                    }
                }

                if (!UrlBuiltin.isSchemeChar(c)) pure = false;
            }
        }

        return null;
    }

    fn applyTail(tail: []const u8, has_auth: bool, out: *Comps) void {
        var rest = tail;
        if (has_auth) {
            var d: usize = 0;
            var sp: usize = tail.len;
            for (tail, 0..) |c, i| {
                if (c == '(' or c == '{') {
                    d += 1;
                } else if ((c == ')' or c == '}') and d > 0) {
                    d -= 1;
                } else if (d == 0 and (c == '/' or c == '?' or c == '#')) {
                    sp = i;
                    break;
                }
            }

            parseAuthority(tail[0..sp], out);
            rest = tail[sp..];
        } else {
            out.set(3, "");
            out.set(4, "");
        }

        const tp = splitTail(rest);
        const sp_proto = defaultPortFor(out.get(0)) != null or std.ascii.eqlIgnoreCase(out.get(0), "file");
        out.set(5, if (tp.path.len == 0 and sp_proto) "/" else tp.path);
        out.set(6, tp.search orelse "");
        out.set(7, tp.hash orelse "");
    }

    fn parsePatternString(raw: []const u8, base_opt: ?*const UrlObject, out: *Comps) bool {
        if (findProtocolColon(raw)) |ci| {
            const p = allocator.alloc(u8, ci) catch @panic("out of memory");
            for (raw[0..ci], 0..) |c, idx| p[idx] = std.ascii.toLower(c);
            out.setOwned(0, p);
            const after = raw[ci + 1 ..];
            applyTail(if (std.mem.startsWith(u8, after, "//"))
                after[2..]
            else
                after, std.mem.startsWith(u8, after, "//"), out);
        } else {
            const b = base_opt orelse {
                _ = Flow.throwError("TypeError", "Invalid URLPattern: relative pattern requires baseURL");
                return false;
            };
            out.set(0, stripEdge(b.protocol, ':', false));
            out.set(3, b.hostname);
            out.set(4, b.port);
            if (std.mem.startsWith(u8, raw, "//"))
                applyTail(raw[2..], true, out)
            else {
                const tp = splitTail(raw);
                if (tp.path.len > 0) {
                    out.setOwned(5, resolveRelPath(b.pathname, tp.path));
                } else {
                    out.set(5, b.pathname);
                }

                out.set(6, if (tp.path.len == 0 and tp.search == null)
                    stripEdge(b.search, '?', true)
                else
                    (tp.search orelse ""));
                out.set(7, tp.hash orelse "");
            }
        }

        if (defaultPortFor(out.get(0))) |def| {
            if (eq(u8, out.get(4), def)) out.set(4, "");
        }

        if (out.vals[1] == null) out.set(1, "*");
        if (out.vals[2] == null) out.set(2, "*");
        return true;
    }
};
