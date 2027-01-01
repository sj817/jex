// Native node:dns lookup and family resolution API (NodeDns).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DnsJob = _zls.DnsJob;
const DnsRuntime = _zls.DnsRuntime;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeDns = struct {
    const eq = std.mem.eql;

    fn failArg(is_promise: bool, name: []const u8, code: []const u8, msg: []const u8) V {
        if (!is_promise) return RtHelpers.throwCodeError(name, code, msg);

        const p = Collection.makePromise();

        const ev = Collection.make(
            false,
            &.{ str("name"), str(name), str("message"), str(msg), str("code"), str(code) },
        );
        ev.asCol().is_error = true;
        PromiseBuiltin.rejectPromise(p.asCol(), ev);

        return p;
    }

    const FamSpec = enum { any, ip4, ip6 };

    fn parseFamilyVal(v: V) ?FamSpec {
        if (v.isUndef() or v.isNil()) return .any;

        if (v.isNum()) {
            if (v.asNum() == 0) {
                return .any;
            }

            if (v.asNum() == 4) {
                return .ip4;
            }
            if (v.asNum() == 6) {
                return .ip6;
            }
            return null;
        }
        if (v.isStr()) {
            if (eq(u8, v.asStr().bytes, "IPv4")) {
                return .ip4;
            }
            if (eq(u8, v.asStr().bytes, "IPv6")) {
                return .ip6;
            }
            return null;
        }
        return null;
    }

    fn toIpFamily(s: FamSpec) ?std.Io.net.IpAddress.Family {
        if (s == .any) {
            return null;
        }
        if (s == .ip4) {
            return .ip4;
        }
        return .ip6;
    }

    fn dispatchJob(
        kind: DnsJob.Kind,
        host: []const u8,
        fam: ?std.Io.net.IpAddress.Family,
        all: bool,
        is_promise: bool,
        cb: V,
    ) V {
        const job = DnsJob.work_alloc.create(DnsJob) catch @panic("out of memory");
        const out_v: V = if (is_promise) Collection.makePromise() else .undef;
        const pcol = if (is_promise) out_v.read().asCol() else null;
        const jcb: V = if (is_promise) .undef else cb.read();
        const h_dup = RtHelpers.dupeBytes(DnsJob.work_alloc, host);
        job.* = .{
            .kind = kind,
            .is_promise = is_promise,
            .all = all,
            .family = fam,
            .promise_col = pcol,
            .cb = jcb,
            .hostname = h_dup,
        };
        job.thread = std.Thread.spawn(
            .{},
            DnsRuntime.dnsWorker,
            .{job},
        ) catch @panic("thread spawn failed");
        DnsRuntime.jobs.append(allocator, job) catch @panic("out of memory");
        return out_v;
    }

    fn lookup(args: []const V, is_promise: bool) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const host_v = Builtins.arg(args, 0);
        if (!host_v.isStr()) {
            return failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"hostname\" argument must be of type string",
            );
        }
        const a1 = Builtins.arg(args, 1);
        const opts_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
        const cb_v: V = if_blk_1: {
            if (is_promise) {
                break :if_blk_1 .undef;
            }
            if (a1.isCall()) {
                break :if_blk_1 a1;
            }
            break :if_blk_1 Builtins.arg(args, 2);
        };

        if (!is_promise and !cb_v.isCall()) {
            return failArg(
                false,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        var fam: ?std.Io.net.IpAddress.Family = null;
        var all = false;
        if (opts_v.isNum()) {
            fam = toIpFamily(parseFamilyVal(opts_v) orelse return failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'family' must be one of: 0, 4, 6",
            ));
        } else if (opts_v.isCol() and opts_v.asCol().kind == .object) {
            if (opts_v.asCol().lookup("family")) |fs| {
                fam = toIpFamily(parseFamilyVal(fs.*) orelse return failArg(
                    is_promise,
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'options.family' must be one of: 0, 4, 6",
                ));
            }
            if (opts_v.asCol().lookup("all")) |as| {
                if (!as.*.isUndef() and !as.*.isNil()) {
                    if (!as.*.isBool()) {
                        return failArg(
                            is_promise,
                            "TypeError",
                            "ERR_INVALID_ARG_TYPE",
                            "The \"options.all\" property must be of type boolean",
                        );
                    }
                    all = as.asBool();
                }
            }
        } else if (!opts_v.isUndef() and !opts_v.isNil()) {
            return failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type number or object",
            );
        }

        return dispatchJob(.lookup, host_v.asStr().bytes, fam, all, is_promise, cb_v);
    }

    fn resolveFamily(args: []const V, comptime fam: ?std.Io.net.IpAddress.Family, is_promise: bool) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const host_v = Builtins.arg(args, 0);
        if (!host_v.isStr()) {
            return failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"hostname\" argument must be of type string",
            );
        }
        const a1 = Builtins.arg(args, 1);
        const cb_v: V = if_blk_2: {
            if (is_promise) {
                break :if_blk_2 .undef;
            }
            if (a1.isCall()) {
                break :if_blk_2 a1;
            }
            break :if_blk_2 Builtins.arg(args, 2);
        };
        const eff_fam: std.Io.net.IpAddress.Family = if (comptime fam) |f|
            f
        else blk: {
            const rr_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
            if (rr_v.isStr()) {
                if (eq(u8, rr_v.asStr().bytes, "A")) break :blk .ip4;
                if (eq(u8, rr_v.asStr().bytes, "AAAA")) break :blk .ip6;
                return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_VALUE", "Unsupported rrtype");
            }
            if (!rr_v.isUndef() and !rr_v.isNil()) {
                return failArg(
                    is_promise,
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"rrtype\" argument must be of type string",
                );
            }
            break :blk .ip4;
        };
        if (!is_promise and !cb_v.isCall()) {
            return failArg(
                false,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        return dispatchJob(.resolve, host_v.asStr().bytes, eff_fam, false, is_promise, cb_v);
    }
};
