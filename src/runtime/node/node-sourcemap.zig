// Native node:module SourceMap VLQ decoder and lookup implementation.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Frame = _zls.Frame;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end
pub const NodeSourceMap = struct {
    const throwErr = RtHelpers.throwCodeError;

    const SmMatch = struct {
        gen_col: i64,
        src_idx: i64,
        orig_line: i64,
        orig_col: i64,
        name_idx: i64,
        has_src: bool,
        has_name: bool,
    };

    fn decodeVlq(s: []const u8, pos: *usize) ?i64 {
        var res: u64 = 0;
        var shift: u6 = 0;
        while (pos.* < s.len) {
            const c = s[pos.*];
            const d: u32 = if (c >= 'A' and c <= 'Z')
                c - 'A'
            else if (c >= 'a' and c <= 'z')
                c - 'a' + 26
            else if (c >= '0' and c <= '9')
                c - '0' + 52
            else if (c == '+')
                62
            else if (c == '/')
                63
            else
                return null;
            pos.* += 1;
            res |= @as(u64, d & 0x1F) << shift;

            if ((d & 0x20) == 0) {
                if ((res & 1) != 0) return -@as(i64, @intCast(res >> 1));
                return @intCast(res >> 1);
            }

            if (shift >= 55) return null;
            shift += 5;
        }

        return null;
    }

    fn smLookupRaw(payload: *Collection, target_line: i64, target_col: i64) ?SmMatch {
        const ms = b56: {
            if (target_line >= 0 and target_col >= 0) {
                break :b56 (payload.lookup("mappings") orelse return null);
            } else {
                return null;
            }
        };
        if (!ms.isStr()) return null;
        const m = ms.asStr().bytes;
        var v = [6]i64{ 0, 0, 0, 0, 0, 0 };
        var pos: usize = 0;
        var best: ?SmMatch = null;
        outer: while (pos < m.len) {
            if (m[pos] == ';' or m[pos] == ',') {
                if (m[pos] == ';') {
                    if (v[0] == target_line) break;
                    v[0] += 1;
                    v[1] = 0;
                }

                pos += 1;
                continue;
            }

            v[1] += decodeVlq(m, &pos) orelse break;
            const hs = pos < m.len and m[pos] != ',' and m[pos] != ';';
            if (hs) inline for (2..5) |k| {
                v[k] += decodeVlq(m, &pos) orelse break :outer;
            };
            const hn = hs and pos < m.len and m[pos] != ',' and m[pos] != ';';
            if (hn) v[5] += decodeVlq(m, &pos) orelse break;
            if (v[0] == target_line and v[1] <= target_col and (best == null or v[1] >= best.?.gen_col)) {
                best = .{
                    .gen_col = v[1],
                    .src_idx = v[2],
                    .orig_line = v[3],
                    .orig_col = v[4],
                    .name_idx = v[5],
                    .has_src = hs,
                    .has_name = hn,
                };
            }
        }

        return best;
    }

    fn smArrayElem(payload: *Collection, key: []const u8, idx: i64) V {
        if (idx < 0) return .undef;
        const sl = payload.lookup(key) orelse return .undef;
        if (sl.isCol() and sl.asCol().kind == .array and @as(usize, @intCast(idx)) < sl.asCol().items.len) {
            return sl.asCol().items[@intCast(idx)].read();
        }
        return .undef;
    }

    fn smFindImpl(frame: Frame, comptime one_based: bool) V {
        defer Builtins.release(frame.args);
        const ps = b100: {
            if (frame.receiver.isCol() and
                frame.receiver.asCol().kind == .object)
            {
                break :b100 frame.receiver.asCol().lookup("payload") orelse
                    return Collection.make(false, &.{});
            } else {
                return Collection.make(false, &.{});
            }
        };
        if (!ps.isCol() or ps.asCol().kind != .object) return Collection.make(false, &.{});
        const lf = Builtins.arg(frame.args, 0).numeric();
        const cf = Builtins.arg(frame.args, 1).numeric();
        if (!std.math.isFinite(lf) or !std.math.isFinite(cf) or @abs(lf) > 1e15 or @abs(cf) > 1e15) {
            return Collection.make(false, &.{});
        }
        const off: i64 = if (one_based) 1 else 0;
        const ql: i64 = @as(i64, @intFromFloat(@trunc(lf))) - off;
        const hit = smLookupRaw(ps.asCol(), ql, @as(i64, @intFromFloat(@trunc(cf))) - off) orelse
            return Collection.make(false, &.{});
        if (one_based) {
            if (!hit.has_src) return Collection.make(false, &.{});
            return Collection.make(false, &.{
                str("name"),
                if (hit.has_name) smArrayElem(
                    ps.asCol(),
                    "names",
                    hit.name_idx,
                ) else .undef,
                str("fileName"),
                smArrayElem(ps.asCol(), "sources", hit.src_idx),
                str("lineNumber"),
                num(@floatFromInt(hit.orig_line + 1)),
                str("columnNumber"),
                num(@floatFromInt(hit.orig_col + 1)),
            });
        }
        if (!hit.has_src) {
            return Collection.make(false, &.{
                str("generatedLine"),
                num(@floatFromInt(ql)),
                str("generatedColumn"),
                num(@floatFromInt(hit.gen_col)),
            });
        }
        return Collection.make(false, &.{
            str("generatedLine"),
            num(@floatFromInt(ql)),
            str("generatedColumn"),
            num(@floatFromInt(hit.gen_col)),
            str("originalSource"),
            smArrayElem(ps.asCol(), "sources", hit.src_idx),
            str("originalLine"),
            num(@floatFromInt(hit.orig_line)),
            str("originalColumn"),
            num(@floatFromInt(hit.orig_col)),
            str("name"),
            if (hit.has_name) smArrayElem(
                ps.asCol(),
                "names",
                hit.name_idx,
            ) else .undef,
        });
    }

    fn smF0(fr: Frame) V {
        return smFindImpl(fr, false);
    }

    fn smF1(fr: Frame) V {
        return smFindImpl(fr, true);
    }

    fn newSourceMap(args: []const V) V {
        defer Builtins.release(args);
        const payload = Builtins.arg(args, 0);
        if (!payload.isCol() or payload.asCol().kind != .object) {
            return throwErr(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"payload\" argument must be of type object",
            );
        }
        const opt = Builtins.arg(args, 1);
        const ll_v: V = b180: {
            if (opt.isCol() and
                opt.asCol().kind == .object)
            {
                if (opt.asCol().lookup("lineLengths")) |ls| break :b180 ls.read();
            }
            break :b180 .undef;
        };
        return Collection.make(false, &.{
            str("\x00tag"),
            str("SourceMap"),
            str("payload"),
            payload.read(),
            str("lineLengths"),
            ll_v,
            str("findEntry"),
            V.makeCall(.{ .code = smF0, .arity = 2, .named = 0, .env = null }),
            str("findOrigin"),
            V.makeCall(.{ .code = smF1, .arity = 2, .named = 0, .env = null }),
        });
    }
};
