// Native WHATWG URLPattern implementation (works in both ARC and --no-arc).
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const RtHelpers = _zls.RtHelpers;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlObject = _zls.UrlObject;
const UrlPatternMatch = _zls.UrlPatternMatch;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const UrlPatternOps = struct {
    const eq = std.mem.eql;
    const comp_names = [_][]const u8{ "protocol", "username", "password", "hostname", "port", "pathname", "search", "hash" };
    const comp_seps = [_]u8{ 0, 0, 0, '.', 0, '/', 0, 0 };

    const Comps = struct {
        vals: [8]?[]u8 = @splat(null),

        fn deinit(self: *Comps) void {
            for (self.vals) |o| if (o) |s| RtHelpers.freeBytes(allocator, s);
        }

        fn set(self: *Comps, idx: usize, s: []const u8) void {
            self.setOwned(idx, RtHelpers.dupeBytes(allocator, s));
        }

        fn setOwned(self: *Comps, idx: usize, s: []u8) void {
            if (self.vals[idx]) |old| RtHelpers.freeBytes(allocator, old);
            self.vals[idx] = s;
        }

        fn get(self: *const Comps, idx: usize) []const u8 {
            return self.vals[idx] orelse "";
        }
    };

    pub const Capture = struct { name: []const u8, num_idx: usize, val: ?[]const u8 };

    pub const GroupSpec = struct { name: []const u8, re: []const u8, has_re: bool, mod: u8, next: usize, inc_num: bool };

    pub fn isIdent(c: u8) bool {
        return std.ascii.isAlphabetic(c) or (c >= '0' and c <= '9') or c == '_' or c == '$';
    }

    fn stripEdge(s: []const u8, ch: u8, lead: bool) []const u8 {
        return if (s.len == 0) s else if (lead) (if (s[0] == ch) s[1..] else s) else (if (s[s.len - 1] == ch) s[0 .. s.len - 1] else s);
    }

    fn defaultPortFor(p: []const u8) ?[]const u8 {
        if (std.ascii.eqlIgnoreCase(p, "http") or std.ascii.eqlIgnoreCase(p, "ws")) {
            return "80";
        }

        if (std.ascii.eqlIgnoreCase(p, "https") or std.ascii.eqlIgnoreCase(p, "wss")) {
            return "443";
        }

        return if (std.ascii.eqlIgnoreCase(p, "ftp")) "21" else null;
    }

    fn resolveRelPath(base_path: []const u8, rel: []const u8) []u8 {
        if (rel.len > 0 and rel[0] == '/') {
            return RtHelpers.dupeBytes(allocator, rel);
        }

        var k = base_path.len;
        while (k > 0 and base_path[k - 1] != '/') k -= 1;
        return std.mem.concat(allocator, u8, &.{ if (k > 0) base_path[0..k] else "/", rel }) catch @panic("out of memory");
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
                } else if (c == '*') grp = true else if (c == '?') {
                    if (grp) {
                        grp = false;
                    } else {
                        q = i;
                    }
                } else grp = false;
            }
        }

        const head = if (h) |hi| tail[0..hi] else tail;
        return .{ .path = if (q) |qi| head[0..qi] else head, .search = if (q) |qi| head[qi + 1 ..] else null, .hash = if (h) |hi| tail[hi + 1 ..] else null };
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
                out.set(4, if (cl + 1 < hp.len and hp[cl + 1] == ':') hp[cl + 2 ..] else "");
                return;
            }
        }

        var rd: usize = 0;
        var i = hp.len;
        while (i > 0) {
            i -= 1;
            const c = hp[i];
            if (c == ')' or c == '}') rd += 1 else if ((c == '(' or c == '{') and rd > 0) rd -= 1 else if (rd == 0 and c == ':' and i > 0 and hp[i - 1] != '.' and hp[i - 1] != ':') {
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
            } else if ((c == ')' or c == '}') and d > 0) d -= 1 else if (d == 0) {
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
            applyTail(if (std.mem.startsWith(u8, after, "//")) after[2..] else after, std.mem.startsWith(u8, after, "//"), out);
        } else {
            const b = base_opt orelse {
                _ = Flow.throwError("TypeError", "Invalid URLPattern: relative pattern requires baseURL");
                return false;
            };
            out.set(0, stripEdge(b.protocol, ':', false));
            out.set(3, b.hostname);
            out.set(4, b.port);
            if (std.mem.startsWith(u8, raw, "//")) applyTail(raw[2..], true, out) else {
                const tp = splitTail(raw);
                if (tp.path.len > 0) {
                    out.setOwned(5, resolveRelPath(b.pathname, tp.path));
                } else {
                    out.set(5, b.pathname);
                }

                out.set(6, if (tp.path.len == 0 and tp.search == null) stripEdge(b.search, '?', true) else (tp.search orelse ""));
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

    fn parseInitObj(obj: *Collection, is_pat: bool, out: *Comps) bool {
        var base_u: ?*UrlObject = null;
        defer if (base_u) |bu| bu.deinit();
        if (obj.lookup("baseURL")) |bs| {
            if (!bs.*.isUndef()) {
                base_u = parseBaseVal(bs.*) orelse {
                    if (is_pat) {
                        _ = Flow.throwError("TypeError", "Invalid baseURL in URLPatternInit");
                    }

                    return false;
                };
            }
        }

        var had: [8]bool = @splat(false);
        for (comp_names, 0..) |nm, idx| {
            const sl = obj.lookup(nm) orelse continue;
            if (sl.*.isUndef()) continue;
            const raw = RtHelpers.toWebString(sl.*);
            defer allocator.free(raw);
            out.set(idx, if (idx == 0) stripEdge(raw, ':', false) else if (idx == 6) stripEdge(raw, '?', true) else if (idx == 7) stripEdge(raw, '#', true) else raw);
            had[idx] = true;
        }

        if (base_u) |b| {
            if (!had[0]) out.set(0, stripEdge(b.protocol, ':', false));
            const no_h = !had[0] and !had[3];
            const no_p = no_h and !had[4];
            if (!is_pat and no_p and !had[1]) out.set(1, b.username);
            if (!is_pat and no_p and !had[1] and !had[2]) out.set(2, b.password);
            if (no_h) out.set(3, b.hostname);
            if (no_p) out.set(4, b.port);
            if (no_p and !had[5]) {
                out.set(5, b.pathname);
            } else if (no_p and out.get(5).len > 0 and out.get(5)[0] != '/') {
                out.setOwned(5, resolveRelPath(b.pathname, out.get(5)));
            }

            if (no_p and !had[5] and !had[6]) {
                out.set(6, stripEdge(b.search, '?', true));
            }

            if (no_p and !had[5] and !had[6] and !had[7]) {
                out.set(7, stripEdge(b.hash, '#', true));
            }
        }

        if (defaultPortFor(out.get(0))) |def| {
            if (eq(u8, out.get(4), def)) out.set(4, "");
        }

        for (0..8) |idx| if (out.vals[idx] == null) out.set(idx, if (is_pat) "*" else "");
        return true;
    }

    pub const matchComponent = UrlPatternMatch.matchComponent;

    fn parseMatchInput(args: []const V, out: *Comps) enum { ok, no_match, threw } {
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (a0.isUndef()) {
            for (0..8) |idx| out.set(idx, "");
            return .ok;
        }

        if (a0.isCol() and a0.asCol().kind == .object) {
            if (!a1.isUndef()) {
                _ = Flow.throwError("TypeError", "Cannot specify baseURL when input is an object");
                return .threw;
            }

            return if (parseInitObj(a0.asCol(), false, out)) .ok else .no_match;
        }

        if (a0.isCol() and a0.asCol().kind == .url) {
            fillFromUrl(a0.asCol().data.url.?, out);
            return .ok;
        }

        var base_u: ?*UrlObject = null;
        defer if (base_u) |bu| bu.deinit();
        if (!a1.isUndef()) base_u = parseBaseVal(a1) orelse return .no_match;
        const raw = RtHelpers.toWebString(a0);
        defer allocator.free(raw);
        const u = UrlBuiltin.parseUrl(raw, base_u) orelse return .no_match;
        defer u.deinit();
        fillFromUrl(u, out);
        return .ok;
    }

    fn execOrTest(frame: Frame, comptime test_only: bool) V {
        defer Builtins.release(frame.args);
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) {
            return Flow.throwError("TypeError", "Illegal invocation");
        }

        var in_c = Comps{};
        defer in_c.deinit();
        switch (parseMatchInput(frame.args, &in_c)) {
            .threw => return .undef,
            .no_match => return if (test_only) boolean(false) else V.nil,
            .ok => {},
        }

        var groups: [8]V = @splat(.undef);
        for (comp_names, 0..) |nm, idx| {
            const p_str = if (frame.receiver.asCol().lookup(nm)) |sl| (if (sl.*.isStr()) sl.asStr().bytes else "*") else "*";
            if (!matchComponent(p_str, in_c.get(idx), comp_seps[idx], &groups[idx])) {
                for (groups[0..idx]) |g| g.drop();
                return if (test_only) boolean(false) else V.nil;
            }
        }

        if (test_only) {
            for (groups) |g| g.drop();
            return boolean(true);
        }

        const a0 = Builtins.arg(frame.args, 0);
        const inputs = if (frame.args.len == 0 or a0.isUndef())
            Collection.make(true, &.{Collection.make(false, &.{})})
        else if (frame.args.len > 1 and !frame.args[1].isUndef())
            Collection.make(true, &.{ a0.read(), frame.args[1].read() })
        else
            Collection.make(true, &.{a0.read()});
        var res: [18]V = undefined;
        res[0] = str("inputs");
        res[1] = inputs;
        for (comp_names, 0..) |nm, idx| {
            res[2 + idx * 2] = str(nm);
            res[3 + idx * 2] = Collection.make(false, &.{ str("input"), RtHelpers.makeStr(in_c.get(idx)), str("groups"), groups[idx] });
        }

        return Collection.make(false, &res);
    }

    fn execThunk(frame: Frame) V {
        return execOrTest(frame, false);
    }

    fn testThunk(frame: Frame) V {
        return execOrTest(frame, true);
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        var comps = Comps{};
        defer comps.deinit();
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        if (a0.isUndef()) {
            for (0..8) |idx| comps.set(idx, "*");
        } else if (a0.isCol() and a0.asCol().kind == .object) {
            if (!a1.isUndef()) {
                return Flow.throwError("TypeError", "Cannot specify baseURL as second argument when input is an object");
            }

            if (!parseInitObj(a0.asCol(), true, &comps)) return .undef;
        } else {
            var base_u: ?*UrlObject = null;
            defer if (base_u) |bu| bu.deinit();
            if (!a1.isUndef()) {
                base_u = parseBaseVal(a1) orelse return Flow.throwError("TypeError", "Invalid baseURL");
            }

            const raw = RtHelpers.toWebString(a0);
            defer allocator.free(raw);
            if (!parsePatternString(raw, base_u, &comps)) return .undef;
        }

        var out: [22]V = undefined;
        out[0] = str("\x00tag");
        out[1] = str("URLPattern");
        for (comp_names, 0..) |nm, idx| {
            out[2 + idx * 2] = str(nm);
            out[3 + idx * 2] = RtHelpers.makeStr(comps.get(idx));
        }

        out[18] = str("test");
        out[19] = Callable.make(testThunk, 2, 0, &.{});
        out[20] = str("exec");
        out[21] = Callable.make(execThunk, 2, 0, &.{});
        return Collection.make(false, &out);
    }
};
// @jex-rt:end
