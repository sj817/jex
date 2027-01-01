// Native node:dns record resolution API (NodeDnsRecords).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DnsRecordJob = _zls.DnsRecordJob;
const DnsRecordRuntime = _zls.DnsRecordRuntime;
const DnsWire = _zls.DnsWire;
const NodeDns = _zls.NodeDns;
const NodeDnsExtra = _zls.NodeDnsExtra;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeDnsRecords = struct {
    fn snapshotServers(job: *DnsRecordJob, custom_servers: ?[]const V) void {
        if (custom_servers) |list| {
            job.use_custom_servers = true;

            for (list) |v| {
                if (v.isStr()) {
                    job.servers.append(
                        DnsRecordJob.work_alloc,
                        RtHelpers.dupeBytes(DnsRecordJob.work_alloc, v.asStr().bytes),
                    ) catch @panic("out of memory");
                }
            }
            return;
        }

        if (NodeDnsExtra.has_custom) {
            job.use_custom_servers = true;

            for (NodeDnsExtra.servers.items) |s| {
                job.servers.append(
                    DnsRecordJob.work_alloc,
                    RtHelpers.dupeBytes(DnsRecordJob.work_alloc, s),
                ) catch @panic("out of memory");
            }
        }
    }

    fn dispatch(
        host: []const u8,
        rrtype: DnsWire.RrType,
        is_promise: bool,
        is_any: bool,
        is_reverse: bool,
        with_ttl: bool,
        cb: V,
        custom_servers: ?[]const V,
    ) V {
        const job = DnsRecordJob.work_alloc.create(DnsRecordJob) catch @panic("out of memory");
        const out_v: V = if (is_promise) Collection.makePromise() else .undef;
        job.* = .{
            .is_promise = is_promise,
            .is_any = is_any,
            .is_reverse = is_reverse,
            .use_custom_servers = false,
            .rrtype = rrtype,
            .with_ttl = with_ttl,
            .hostname = RtHelpers.dupeBytes(DnsRecordJob.work_alloc, host),
            .promise_col = if (is_promise) out_v.read().asCol() else null,
            .cb = if (is_promise) .undef else cb.read(),
        };
        snapshotServers(job, custom_servers);
        job.thread = std.Thread.spawn(
            .{},
            DnsRecordRuntime.recordWorker,
            .{job},
        ) catch @panic("thread spawn failed");
        DnsRecordRuntime.jobs.append(allocator, job) catch @panic("out of memory");

        return out_v;
    }

    fn parseTtlOption(opts_v: V, is_promise: bool, out_ttl: *bool) ?V {
        if (opts_v.isUndef() or opts_v.isNil()) return null;

        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }

        if (opts_v.asCol().lookup("ttl")) |slot| {
            if (!slot.*.isUndef() and !slot.*.isNil()) {
                if (!slot.*.isBool()) {
                    return NodeDns.failArg(
                        is_promise,
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.ttl\" property must be of type boolean",
                    );
                }
                out_ttl.* = slot.asBool();
            }
        }

        return null;
    }

    pub fn resolveTyped(
        args: []const V,
        rrtype: DnsWire.RrType,
        is_promise: bool,
        custom_servers: ?[]const V,
    ) V {
        if (!use_arc) fail("node:dns requires ARC");

        defer Builtins.release(args);

        const host_v = Builtins.arg(args, 0);

        if (!host_v.isStr()) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"hostname\" argument must be of type string",
            );
        }
        var with_ttl = false;
        var cb_v: V = .undef;
        if (rrtype == .A or rrtype == .AAAA) {
            const a1 = Builtins.arg(args, 1);
            const opts_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
            if (is_promise) {
                cb_v = .undef;
            } else if (a1.isCall()) {
                cb_v = a1;
            } else {
                cb_v = Builtins.arg(args, 2);
            }
            if (parseTtlOption(opts_v, is_promise, &with_ttl)) |err_v| return err_v;
        } else if (!is_promise) {
            cb_v = Builtins.arg(args, 1);
        }
        if (!is_promise and !cb_v.isCall()) {
            return NodeDns.failArg(
                false,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        return dispatch(
            host_v.asStr().bytes,
            rrtype,
            is_promise,
            rrtype == .ANY,
            false,
            with_ttl,
            cb_v,
            custom_servers,
        );
    }

    pub fn resolveDynamic(args: []const V, is_promise: bool, custom_servers: ?[]const V) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const host_v = Builtins.arg(args, 0);
        if (!host_v.isStr()) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"hostname\" argument must be of type string",
            );
        }
        const a1 = Builtins.arg(args, 1);
        const rr_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
        const cb_v: V = if_blk_1: {
            if (is_promise) {
                break :if_blk_1 .undef;
            }
            if (a1.isCall()) {
                break :if_blk_1 a1;
            }
            break :if_blk_1 Builtins.arg(args, 2);
        };
        var rrtype: DnsWire.RrType = .A;
        if (rr_v.isStr()) {
            rrtype = DnsWire.parseRrType(rr_v.asStr().bytes) orelse
                return NodeDns.failArg(
                    is_promise,
                    "TypeError",
                    "ERR_INVALID_ARG_VALUE",
                    "The argument 'rrtype' is invalid",
                );
        } else if (!rr_v.isUndef() and !rr_v.isNil()) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"rrtype\" argument must be of type string",
            );
        }
        if (!is_promise and !cb_v.isCall()) {
            return NodeDns.failArg(
                false,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        return dispatch(
            host_v.asStr().bytes,
            rrtype,
            is_promise,
            rrtype == .ANY,
            false,
            false,
            cb_v,
            custom_servers,
        );
    }

    pub fn reverse(args: []const V, is_promise: bool, custom_servers: ?[]const V) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const ip_v = Builtins.arg(args, 0);
        if (!ip_v.isStr()) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"ip\" argument must be of type string",
            );
        }
        const cb_v: V = if (is_promise) .undef else Builtins.arg(args, 1);
        if (!is_promise and !cb_v.isCall()) {
            return NodeDns.failArg(
                false,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        return dispatch(ip_v.asStr().bytes, .PTR, is_promise, false, true, false, cb_v, custom_servers);
    }
};
