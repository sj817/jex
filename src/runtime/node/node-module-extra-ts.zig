// Native node:module TypeScript stripping helpers (NodeModuleExtraTs).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const NodeModuleExtra = _zls.NodeModuleExtra;
const String = _zls.String;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeModuleExtraTs = struct {
    const eq = std.mem.eql;
    const throwErr = NodeModuleExtra.throwErr;
    pub fn isId(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_' or c == '$';
    }

    pub fn kwAt(s: []const u8, pos: usize, kw: []const u8) bool {
        return std.mem.startsWith(u8, s[pos..], kw) and pos + kw.len < s.len and !isId(s[pos + kw.len]);
    }

    pub fn blankRange(out: []u8, start: usize, end: usize) void {
        for (out[start..@min(end, out.len)]) |*c| {
            if (c.* != '\n' and c.* != '\r') c.* = ' ';
        }
    }

    pub fn skipTrivia(s: []const u8, start: usize) ?usize {
        if (start >= s.len) return null;

        const c = s[start];

        if (c == '\'' or c == '"' or c == '`') {
            var i = start + 1;
            while (i < s.len) : (i += 1) if (s[i] == '\\') {
                i += 1;
            } else if (c == '`' and s[i] == '$' and i + 1 < s.len and s[i + 1] == '{') {
                i = skipBal(s, i + 1, '{', '}') - 1;
            } else if (s[i] == c) return i + 1;
            return s.len;
        }

        if (c == '/' and start + 1 < s.len and s[start + 1] == '/') {
            return std.mem.indexOfScalarPos(u8, s, start + 2, '\n') orelse s.len;
        }

        if (c == '/' and start + 1 < s.len and s[start + 1] == '*') {
            if (std.mem.indexOfPos(u8, s, start + 2, "*/")) |k| return k + 2;
            return s.len;
        }

        return null;
    }

    pub fn skipWs(s: []const u8, start: usize) usize {
        var i = start;

        while (i < s.len) {
            if (s[i] == ' ' or s[i] == '\t' or s[i] == '\r' or s[i] == '\n') {
                i += 1;
            } else if (s[i] == '/' and
                i + 1 < s.len and
                (s[i + 1] == '/' or s[i + 1] == '*')) i = skipTrivia(s, i).? else break;
        }

        return i;
    }

    pub fn skipBal(s: []const u8, start: usize, open: u8, close: u8) usize {
        if (start >= s.len or s[start] != open) return start;
        var d: usize = 0;
        var i = start;
        while (i < s.len) {
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }

            if (s[i] == open) {
                d += 1;
            } else if (s[i] == close) {
                d -= 1;
                if (d == 0) return i + 1;
            }

            i += 1;
        }
        return s.len;
    }

    pub fn scanType(s: []const u8, start: usize, stops: []const u8, stop_arrow: bool) usize {
        var i = start;
        var d = [4]usize{ 0, 0, 0, 0 };
        while (i < s.len) {
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }
            const c = s[i];
            if (c == '=' and i + 1 < s.len and s[i + 1] == '>') {
                if (stop_arrow and d[0] + d[1] + d[2] + d[3] == 0) return i;
                i += 2;
                continue;
            }
            if (d[0] + d[1] + d[2] + d[3] == 0 and
                (std.mem.indexOfScalar(u8, stops, c) != null or
                    ((c == '&' or c == '|') and i + 1 < s.len and s[i + 1] == c)))
            {
                return i;
            }
            if (c == '(') {
                d[0] += 1;
            } else if (c == ')' and d[0] > 0) {
                d[0] -= 1;
            } else if (c == '[') {
                d[1] += 1;
            } else if (c == ']' and d[1] > 0) {
                d[1] -= 1;
            } else if (c == '{') {
                d[2] += 1;
            } else if (c == '}' and d[2] > 0) {
                d[2] -= 1;
            } else if (c == '<') {
                d[3] += 1;
            } else if (c == '>' and d[3] > 0) {
                d[3] -= 1;
            }
            i += 1;
        }
        return i;
    }

    pub fn stripParams(s: []const u8, out: []u8, open_p: usize, close_p: usize) void {
        var i = open_p + 1;
        var in_def = false;
        while (i < close_p) {
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }
            const c = s[i];
            if (c == '(' or c == '[' or c == '{') {
                i = skipBal(
                    s,
                    i,
                    c,
                    blk: {
                        if (c == '(') break :blk ')';
                        if (c == '[') break :blk ']';
                        break :blk '}';
                    },
                );
                continue;
            }
            if (c == ',') {
                in_def = false;
            } else if (c == '=' and !(i + 1 < close_p and s[i + 1] == '>')) in_def =
                true else if (!in_def and (c == ':' or c == '?'))
            {
                const nx = if (c == '?') skipWs(s, i + 1) else i;
                if (nx < close_p and s[nx] == ':') {
                    const te = @min(scanType(s, nx + 1, ",=)", false), close_p);
                    blankRange(out, i, te);
                    i = te;
                    continue;
                }
                if (c == '?' and (nx >= close_p or std.mem.indexOfScalar(u8, ",=)", s[nx]) != null)) {
                    blankRange(out, i, i + 1);
                }
            }
            i += 1;
        }
    }

    pub fn stripTsDecl(s: []const u8, out: []u8, start: usize, kw_end: usize, is_iface: bool) ?usize {
        var j = skipWs(s, kw_end);
        if (j >= s.len or !isId(s[j]) or (s[j] >= '0' and s[j] <= '9')) return null;
        while (j < s.len and isId(s[j])) j += 1;
        j = skipWs(s, j);
        if (j < s.len and s[j] == '<') j = skipWs(s, skipBal(s, j, '<', '>'));
        const e = if (is_iface) blk: {
            while (j < s.len and s[j] != '{') {
                j = if (skipTrivia(s, j)) |t| t else j + 1;
            }
            break :blk if (j < s.len) skipBal(s, j, '{', '}') else return null;
        } else blk: {
            if (j >= s.len or s[j] != '=') return null;
            const te = scanType(s, j + 1, ";\n", false);
            break :blk if (te < s.len and s[te] == ';') te + 1 else te;
        };
        blankRange(out, start, e);
        return e;
    }

    pub fn scanStmtEnd(s: []const u8, from: usize, stop_brace: bool) usize {
        var e = from;
        while (e < s.len and s[e] != ';' and s[e] != '\n') {
            if (skipTrivia(s, e)) |t| {
                e = t;
            } else if (s[e] == '{') {
                e = skipBal(s, e, '{', '}');
                if (stop_brace) return e;
            } else e += 1;
        }
        if (e < s.len and s[e] == ';') {
            return e + 1;
        }
        return e;
    }

    pub fn stripImportExport(
        s: []const u8,
        out: []u8,
        i: usize,
        w_end: usize,
        is_exp: bool,
        prev_ch: *u8,
    ) ?usize {
        const nx = skipWs(s, w_end);
        if (nx < s.len and s[nx] == '*') return scanStmtEnd(s, nx + 1, false);
        if (kwAt(s, nx, "type")) {
            const a = skipWs(s, nx + 4);
            if (is_exp and a < s.len and isId(s[a])) {
                if (stripTsDecl(s, out, i, nx + 4, false)) |e| {
                    return e;
                }
            }
            if (std.mem.startsWith(u8, s[a..], "from")) return null;
            const e = scanStmtEnd(s, a, false);
            blankRange(out, i, e);
            return e;
        }

        if (is_exp and kwAt(s, nx, "interface")) return stripTsDecl(s, out, i, nx + 9, true);
        if (is_exp and kwAt(s, nx, "declare")) {
            const e = scanStmtEnd(s, skipWs(s, nx + 7), true);
            blankRange(out, i, e);
            return e;
        }
        if (nx >= s.len or s[nx] != '{') return null;
        const cb = skipBal(s, nx, '{', '}');
        var p = nx + 1;
        var prev_c: ?usize = null;

        while (p < cb) {
            p = skipWs(s, p);
            const st = p;
            if (p + 4 < cb and kwAt(s, p, "type")) {
                const af = skipWs(s, p + 4);
                if (af < cb and isId(s[af]) and !kwAt(s, af, "as")) {
                    var en = af;
                    while (en < cb and s[en] != ',' and s[en] != '}') en += 1;
                    const hc = en < cb and s[en] == ',';
                    blankRange(
                        out,
                        if (hc) st else (prev_c orelse st),
                        if (hc) en + 1 else en,
                    );
                    p = if (hc) en + 1 else en;
                    continue;
                }
            }
            while (p < cb and s[p] != ',' and s[p] != '}') p += 1;
            if (p < cb and s[p] == ',') {
                prev_c = p;
                p += 1;
            } else break;
        }
        prev_ch.* = '}';

        return cb;
    }

    pub fn stripTsKw(s: []const u8, out: []u8, i: usize, w_end: usize, at_stmt: bool, prev_ch: *u8) ?usize {
        const w = s[i..w_end];
        if (at_stmt and (eq(u8, w, "import") or eq(u8, w, "export"))) {
            return stripImportExport(s, out, i, w_end, eq(u8, w, "export"), prev_ch);
        }
        if (at_stmt and (eq(u8, w, "type") or eq(u8, w, "interface"))) {
            return stripTsDecl(s, out, i, w_end, eq(u8, w, "interface"));
        }
        if (at_stmt and eq(u8, w, "declare")) {
            const e = scanStmtEnd(s, skipWs(s, w_end), true);
            blankRange(out, i, e);
            return e;
        }

        if (eq(u8, w, "const") or eq(u8, w, "let") or eq(u8, w, "var")) {
            var j = skipWs(s, w_end);
            if (j < s.len and (s[j] == '{' or s[j] == '[')) j =
                skipBal(
                    s,
                    j,
                    s[j],
                    if (s[j] == '{') '}' else ']',
                ) else while (j < s.len and isId(s[j])) j += 1;
            j = skipWs(s, j);
            if (j < s.len and (s[j] == ':' or (s[j] == '!' and j + 1 < s.len and s[j + 1] == ':'))) {
                const te = scanType(
                    s,
                    (if (s[j] == '!') j + 1 else j) + 1,
                    "=;,\n",
                    false,
                );
                blankRange(out, j, te);
                return te;
            }
        } else if (eq(u8, w, "function") or eq(u8, w, "class")) {
            var j = skipWs(s, w_end);
            if (j < s.len and s[j] == '*') j = skipWs(s, j + 1);
            while (j < s.len and isId(s[j])) j += 1;
            j = skipWs(s, j);
            if (j < s.len and s[j] == '<') {
                const ge = skipBal(s, j, '<', '>');
                blankRange(out, j, ge);
                j = skipWs(s, ge);
                if (eq(u8, w, "function")) {
                    prev_ch.* = 'f';
                    return j;
                }
            }
            if (eq(u8, w, "class")) {
                while (j < s.len and s[j] != '{') : (j += 1) {
                    if (s[j] == '<') {
                        const ge = skipBal(s, j, '<', '>');
                        blankRange(out, j, ge);
                        j = ge - 1;
                    } else if (kwAt(s, j, "implements") and !isId(s[j - 1])) {
                        blankRange(out, j, std.mem.indexOfScalarPos(u8, s, j, '{') orelse s.len);
                        break;
                    }
                }
            }
        } else if (!at_stmt and (eq(u8, w, "as") or eq(u8, w, "satisfies"))) {
            const a = skipWs(s, w_end);
            if (a < s.len and std.mem.indexOfScalar(u8, ":,});=", s[a]) == null) {
                const te = scanType(s, a, ",;)]}\n?:+*/%", false);
                blankRange(out, i, te);
                return te;
            }
        }

        return null;
    }

    pub fn stripTypeScriptTypes(args: []const V) V {
        defer Builtins.release(args);
        const code_v = Builtins.arg(args, 0);
        if (!code_v.isStr()) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"code\" argument must be of type string",
            );
        }
        var source_url: ?[]const u8 = null;
        const opt = Builtins.arg(args, 1);
        if (!opt.isUndef()) {
            if (!opt.isCol() or opt.asCol().kind != .object) {
                return throwErr(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options\" argument must be of type object",
                );
            }
            if (opt.asCol().lookup("mode")) |ms| {
                if (!ms.isUndef() and (!ms.isStr() or (!eq(u8, ms.asStr().bytes, "strip") and !eq(
                    u8,
                    ms.asStr().bytes,
                    "transform",
                )))) {
                    return throwErr(
                        "TypeError",
                        "ERR_INVALID_ARG_VALUE",
                        "The \"options.mode\" property must be 'strip' or 'transform'",
                    );
                }
            }
            if (opt.asCol().lookup("sourceUrl")) |us| {
                if (!us.isUndef()) {
                    if (!us.isStr()) {
                        return throwErr(
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.sourceUrl\" property must be of type string",
                        );
                    }
                    source_url = us.asStr().bytes;
                }
            }
        }
        const s = code_v.asStr().bytes;
        const out = allocator.dupe(u8, s) catch @panic("out of memory");
        var i: usize = 0;
        var at_stmt = true;
        var prev_ch: u8 = 0;
        var last_w: []const u8 = "";
        var tern: usize = 0;

        while (i < s.len) {
            if ((out[i] == ' ' and s[i] != ' ') or
                s[i] == ' ' or
                s[i] == '\t' or
                s[i] == '\r' or
                s[i] == '\n')
            {
                if (s[i] == '\n') at_stmt = true;
                i += 1;
                continue;
            }
            if (skipTrivia(s, i)) |nx| {
                i = nx;
                continue;
            }
            const c = s[i];
            if (isId(c) and (c < '0' or c > '9') and prev_ch != '.') {
                var we = i + 1;
                while (we < s.len and isId(s[we])) we += 1;
                last_w = s[i..we];
                if (stripTsKw(s, out, i, we, at_stmt, &prev_ch)) |nx| {
                    at_stmt = (nx > i and (s[nx - 1] == ';' or s[nx - 1] == '}'));
                    i = nx;
                    continue;
                }
                at_stmt = false;
                prev_ch = s[we - 1];
                i = we;
                continue;
            }
            if (c == '<' and !isId(prev_ch) and prev_ch != ')' and prev_ch != ']') {
                const ge = skipBal(s, i, '<', '>');
                const ag = skipWs(s, ge);
                if (ag < s.len and s[ag] == '(') {
                    const af = skipWs(s, skipBal(s, ag, '(', ')'));
                    const te = b370: {
                        if (af < s.len and s[af] == ':') {
                            break :b370 scanType(s, af + 1, "{;)\n", true);
                        } else {
                            break :b370 af;
                        }
                    };
                    if (te + 1 < s.len and s[te] == '=' and s[te + 1] == '>') {
                        blankRange(out, i, ge);
                        i = ag;
                        continue;
                    }
                }
            }

            if (c == '(') {
                const cp = skipBal(s, i, '(', ')');
                const af = skipWs(s, cp);
                const ctrl = eq(u8, last_w, "if") or eq(u8, last_w, "while") or eq(u8, last_w, "for") or
                    eq(u8, last_w, "switch") or eq(u8, last_w, "catch") or eq(u8, last_w, "with");
                if (af + 1 < s.len and s[af] == '=' and s[af + 1] == '>') {
                    stripParams(s, out, i, cp);
                } else if (af < s.len and s[af] == ':') {
                    const te = scanType(s, af + 1, "{;)\n", true);
                    if (te < s.len and
                        (s[te] == '{' or (te + 1 < s.len and s[te] == '=' and s[te + 1] == '>')) and
                        (tern == 0 or (te + 1 < s.len and s[te] == '=')))
                    {
                        stripParams(s, out, i, cp);
                        blankRange(out, af, te);
                    }
                } else if (af < s.len and s[af] == '{' and !ctrl and isId(prev_ch)) {
                    stripParams(s, out, i, cp);
                }
                prev_ch = '(';
                at_stmt = false;
                i += 1;
                continue;
            }

            if (c == '?' and !(i + 1 < s.len and (s[i + 1] == '.' or s[i + 1] == '?'))) {
                tern += 1;
            } else if (c == ':' and tern > 0) tern -= 1;
            at_stmt = (c == ';' or c == '{' or c == '}');
            prev_ch = c;
            i += 1;
        }

        if (source_url) |su| {
            defer allocator.free(out);
            return String.adopt(std.mem.concat(
                allocator,
                u8,
                &.{ out, "\n//# sourceURL=", su },
            ) catch @panic("out of memory"));
        }

        return String.adopt(out);
    }
};
