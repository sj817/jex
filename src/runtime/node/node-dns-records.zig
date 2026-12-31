// Native node:dns record resolution runtime (TXT, MX, SRV, CNAME, NS, PTR, SOA, CAA, ANY, reverse, and custom-server A/AAAA).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const DnsWire = _zls.DnsWire;
const Microtasks = _zls.Microtasks;
const NodeDns = _zls.NodeDns;
const NodeDnsExtra = _zls.NodeDnsExtra;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

const DnsRecordJob = struct {
    const work_alloc = std.heap.smp_allocator;

    is_promise: bool,
    is_any: bool,
    is_reverse: bool,
    use_custom_servers: bool,
    rrtype: DnsWire.RrType,
    with_ttl: bool = false,
    hostname: []u8 = &.{},
    servers: std.ArrayList([]u8) = .empty,
    promise_col: ?*Collection = null,
    cb: V = .undef,
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    records: std.ArrayList(DnsWire.Record) = .empty,
    err_code: ?[]const u8 = null,
    err_msg: []u8 = &.{},

    fn freeWorkMemory(self: *DnsRecordJob) void {
        RtHelpers.freeBytes(work_alloc, self.hostname);
        RtHelpers.freeBytes(work_alloc, self.err_msg);
        for (self.servers.items) |s| RtHelpers.freeBytes(work_alloc, s);
        self.servers.deinit(work_alloc);
        for (self.records.items) |*r| r.deinit(work_alloc);
        self.records.deinit(work_alloc);
        work_alloc.destroy(self);
    }

    fn syscallName(self: *const DnsRecordJob) []const u8 {
        if (self.is_reverse) return "getHostByAddr";
        return switch (self.rrtype) {
            .A => "queryA",
            .AAAA => "queryAaaa",
            .TXT => "queryTxt",
            .MX => "queryMx",
            .SRV => "querySrv",
            .CNAME => "queryCname",
            .NS => "queryNs",
            .PTR => "queryPtr",
            .SOA => "querySoa",
            .CAA => "queryCaa",
            .ANY => "queryAny",
        };
    }

    fn setError(self: *DnsRecordJob, code: []const u8) void {
        self.err_code = code;
        RtHelpers.freeBytes(work_alloc, self.err_msg);
        self.err_msg = std.fmt.allocPrint(work_alloc, "{s} {s} {s}", .{
            self.syscallName(), code, self.hostname,
        }) catch @panic("out of memory");
    }
};

pub const DnsRecordRuntime = struct {
    const builtin = @import("builtin");
    const work_alloc = DnsRecordJob.work_alloc;

    var jobs: std.ArrayList(*DnsRecordJob) = .empty;

    pub fn hasActive() bool {
        return jobs.items.len > 0;
    }

    fn mapQueryErr(st: DnsWire.QueryStatus) []const u8 {
        return switch (st) {
            .notfound => "ENOTFOUND",
            .nodata => "ENODATA",
            .timeout => "ETIMEOUT",
            .connrefused => "ECONNREFUSED",
            .badresp => "EBADRESP",
            else => "ESERVFAIL",
        };
    }

    fn maybeLocalhostFallback(job: *DnsRecordJob, eff_type: DnsWire.RrType) bool {
        if (job.use_custom_servers or job.is_reverse) return false;
        if (!std.ascii.eqlIgnoreCase(job.hostname, "localhost")) return false;
        if (eff_type == .A) {
            job.records.append(work_alloc, .{ .a = .{ .ip = RtHelpers.dupeBytes(work_alloc, "127.0.0.1"), .ttl = 0 } }) catch @panic("out of memory");
            return true;
        }
        if (eff_type == .AAAA) {
            job.records.append(work_alloc, .{ .aaaa = .{ .ip = RtHelpers.dupeBytes(work_alloc, "::1"), .ttl = 0 } }) catch @panic("out of memory");
            return true;
        }
        return false;
    }

    fn queryServerAddrs(job: *DnsRecordJob, addrs: []const std.Io.net.IpAddress, qname: []const u8, eff_type: DnsWire.RrType) void {
        var last_err: []const u8 = "ECONNREFUSED";
        for (addrs) |addr| {
            const st = DnsWire.queryUdp(work_alloc, addr, qname, eff_type, &job.records);
            if (st == .ok) return;
            if (st == .notfound or st == .nodata) {
                if (!maybeLocalhostFallback(job, eff_type)) job.setError(mapQueryErr(st));
                return;
            }
            last_err = mapQueryErr(st);
        }
        if (!maybeLocalhostFallback(job, eff_type)) job.setError(last_err);
    }

    fn loadPosixResolvConf(out: *std.ArrayList(std.Io.net.IpAddress)) void {
        const raw = std.Io.Dir.cwd().readFileAlloc(global_io, "/etc/resolv.conf", work_alloc, .limited(65536)) catch {
            out.append(work_alloc, .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 53 }, .port = 53 } }) catch @panic("out of memory");
            return;
        };
        defer work_alloc.free(raw);
        var lines = std.mem.splitScalar(u8, raw, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (!std.mem.startsWith(u8, line, "nameserver") or line.len <= 10) continue;
            if (line[10] != ' ' and line[10] != '\t') continue;
            const rest = std.mem.trim(u8, line[10..], " \t");
            if (rest.len == 0) continue;
            var end: usize = 0;
            while (end < rest.len and rest[end] != ' ' and rest[end] != '\t' and rest[end] != '#' and rest[end] != ';') : (end += 1) {}
            if (DnsWire.parseServerAddr(rest[0..end])) |addr| {
                out.append(work_alloc, addr) catch @panic("out of memory");
            }
        }
        if (out.items.len == 0) {
            out.append(work_alloc, .{ .ip4 = .{ .bytes = .{ 127, 0, 0, 53 }, .port = 53 } }) catch @panic("out of memory");
        }
    }

    fn recordWorker(job: *DnsRecordJob) void {
        defer job.done.store(true, .release);
        var rev_owned: []u8 = &.{};
        defer RtHelpers.freeBytes(work_alloc, rev_owned);
        const eff_type: DnsWire.RrType = if (job.is_reverse) .PTR else job.rrtype;
        const qname: []const u8 = if (job.is_reverse) blk: {
            rev_owned = DnsWire.reverseIpToPtr(work_alloc, job.hostname) orelse return job.setError("EINVAL");
            break :blk rev_owned;
        } else blk: {
            if (job.hostname.len == 0) return job.setError("ENOTFOUND");
            break :blk job.hostname;
        };

        if (job.use_custom_servers) {
            var addrs: std.ArrayList(std.Io.net.IpAddress) = .empty;
            defer addrs.deinit(work_alloc);
            for (job.servers.items) |spec| {
                if (DnsWire.parseServerAddr(spec)) |addr| {
                    addrs.append(work_alloc, addr) catch @panic("out of memory");
                }
            }
            return queryServerAddrs(job, addrs.items, qname, eff_type);
        }

        if (comptime builtin.os.tag == .windows) {
            const st = DnsWire.querySystemWindows(work_alloc, qname, eff_type, &job.records);
            if (st == .ok) return;
            if (maybeLocalhostFallback(job, eff_type)) return;
            const code: []const u8 = switch (st) {
                .notfound => "ENOTFOUND",
                .nodata => "ENODATA",
                else => "ESERVFAIL",
            };
            return job.setError(code);
        }
        var sys_addrs: std.ArrayList(std.Io.net.IpAddress) = .empty;

        defer sys_addrs.deinit(work_alloc);
        loadPosixResolvConf(&sys_addrs);
        queryServerAddrs(job, sys_addrs.items, qname, eff_type);
    }

    fn buildTxtArray(chunks: []const []u8) V {
        const vals = allocator.alloc(V, chunks.len) catch @panic("out of memory");
        defer allocator.free(vals);
        for (chunks, 0..) |c, i| vals[i] = RtHelpers.makeStr(c);
        return Collection.make(true, vals);
    }

    fn buildSoaObj(r: anytype, with_type: bool) V {
        if (with_type) {
            return Collection.make(false, &.{
                str("type"),       str("SOA"),
                str("nsname"),     RtHelpers.makeStr(r.nsname),
                str("hostmaster"), RtHelpers.makeStr(r.hostmaster),
                str("serial"),     num(@floatFromInt(r.serial)),
                str("refresh"),    num(@floatFromInt(r.refresh)),
                str("retry"),      num(@floatFromInt(r.retry)),
                str("expire"),     num(@floatFromInt(r.expire)),
                str("minttl"),     num(@floatFromInt(r.minttl)),
            });
        }
        return Collection.make(false, &.{
            str("nsname"),     RtHelpers.makeStr(r.nsname),
            str("hostmaster"), RtHelpers.makeStr(r.hostmaster),
            str("serial"),     num(@floatFromInt(r.serial)),
            str("refresh"),    num(@floatFromInt(r.refresh)),
            str("retry"),      num(@floatFromInt(r.retry)),
            str("expire"),     num(@floatFromInt(r.expire)),
            str("minttl"),     num(@floatFromInt(r.minttl)),
        });
    }

    fn buildAnyItem(rec: DnsWire.Record) V {
        return switch (rec) {
            .a => |r| Collection.make(false, &.{ str("type"), str("A"), str("address"), RtHelpers.makeStr(r.ip), str("ttl"), num(@floatFromInt(r.ttl)) }),
            .aaaa => |r| Collection.make(false, &.{ str("type"), str("AAAA"), str("address"), RtHelpers.makeStr(r.ip), str("ttl"), num(@floatFromInt(r.ttl)) }),
            .txt => |r| Collection.make(false, &.{ str("type"), str("TXT"), str("entries"), buildTxtArray(r.items) }),
            .mx => |r| Collection.make(false, &.{ str("type"), str("MX"), str("exchange"), RtHelpers.makeStr(r.exchange), str("priority"), num(@floatFromInt(r.priority)) }),
            .ns => |s| Collection.make(false, &.{ str("type"), str("NS"), str("value"), RtHelpers.makeStr(s) }),
            .cname => |s| Collection.make(false, &.{ str("type"), str("CNAME"), str("value"), RtHelpers.makeStr(s) }),
            .ptr => |s| Collection.make(false, &.{ str("type"), str("PTR"), str("value"), RtHelpers.makeStr(s) }),
            .srv => |r| Collection.make(false, &.{
                str("type"),     str("SRV"),
                str("name"),     RtHelpers.makeStr(r.name),
                str("port"),     num(@floatFromInt(r.port)),
                str("priority"), num(@floatFromInt(r.priority)),
                str("weight"),   num(@floatFromInt(r.weight)),
            }),
            .soa => |r| buildSoaObj(r, true),
            .caa => |r| Collection.make(false, &.{
                str("type"),              str("CAA"),
                str("critical"),          num(@floatFromInt(r.critical)),
                RtHelpers.makeStr(r.tag), RtHelpers.makeStr(r.val),
            }),
        };
    }

    fn buildTypedItem(rec: DnsWire.Record, with_ttl: bool) V {
        return switch (rec) {
            .a => |r| if (with_ttl) Collection.make(false, &.{ str("address"), RtHelpers.makeStr(r.ip), str("ttl"), num(@floatFromInt(r.ttl)) }) else RtHelpers.makeStr(r.ip),
            .aaaa => |r| if (with_ttl) Collection.make(false, &.{ str("address"), RtHelpers.makeStr(r.ip), str("ttl"), num(@floatFromInt(r.ttl)) }) else RtHelpers.makeStr(r.ip),
            .txt => |r| buildTxtArray(r.items),
            .mx => |r| Collection.make(false, &.{ str("exchange"), RtHelpers.makeStr(r.exchange), str("priority"), num(@floatFromInt(r.priority)) }),
            .ns, .cname, .ptr => |s| RtHelpers.makeStr(s),
            .srv => |r| Collection.make(false, &.{
                str("name"),     RtHelpers.makeStr(r.name),
                str("port"),     num(@floatFromInt(r.port)),
                str("priority"), num(@floatFromInt(r.priority)),
                str("weight"),   num(@floatFromInt(r.weight)),
            }),
            .soa => |r| buildSoaObj(r, false),
            .caa => |r| Collection.make(false, &.{
                str("critical"),          num(@floatFromInt(r.critical)),
                RtHelpers.makeStr(r.tag), RtHelpers.makeStr(r.val),
            }),
        };
    }

    fn buildResult(job: *const DnsRecordJob) ?V {
        if (job.records.items.len == 0) return null;
        if (!job.is_any and job.rrtype == .SOA) {
            for (job.records.items) |rec| if (rec == .soa) return buildSoaObj(rec.soa, false);
            return null;
        }
        const items = allocator.alloc(V, job.records.items.len) catch @panic("out of memory");
        defer allocator.free(items);
        for (job.records.items, 0..) |rec, i| {
            items[i] = if (job.is_any) buildAnyItem(rec) else buildTypedItem(rec, job.with_ttl);
        }
        return Collection.make(true, items);
    }

    fn deliverJob(job: *DnsRecordJob) void {
        if (pending != null) return;
        const result_v: ?V = if (job.err_code == null) buildResult(job) else null;
        if (job.err_code != null or result_v == null) {
            const code = job.err_code orelse "ENODATA";
            const msg_owned = if (job.err_code != null)
                RtHelpers.makeStr(job.err_msg)
            else blk: {
                const s = std.fmt.allocPrint(allocator, "{s} {s} {s}", .{ job.syscallName(), code, job.hostname }) catch @panic("out of memory");
                break :blk String.adopt(s);
            };
            const ev = Collection.make(false, &.{
                str("name"),     str("Error"),
                str("message"),  msg_owned,
                str("code"),     str(code),
                str("syscall"),  str(job.syscallName()),
                str("hostname"), RtHelpers.makeStr(job.hostname),
            });
            ev.asCol().is_error = true;
            if (job.is_promise) PromiseBuiltin.rejectPromise(job.promise_col.?, ev) else {
                job.cb.asCall().call(&.{ev}).drop();
                if (pending == null) Microtasks.drainTick();
            }
            return;
        }

        if (job.is_promise) PromiseBuiltin.resolvePromise(job.promise_col.?, result_v.?) else {
            job.cb.asCall().call(&.{ .nil, result_v.? }).drop();
            if (pending == null) Microtasks.drainTick();
        }
    }

    pub fn poll() bool {
        var finished: std.ArrayList(*DnsRecordJob) = .empty;
        defer finished.deinit(allocator);
        var i: usize = 0;
        while (i < jobs.items.len) {
            if (jobs.items[i].done.load(.acquire)) {
                finished.append(allocator, jobs.orderedRemove(i)) catch @panic("out of memory");
            } else i += 1;
        }
        for (finished.items) |job| {
            if (job.thread) |t| t.join();
            deliverJob(job);
            if (job.promise_col) |p| p.drop();
            job.cb.drop();
            job.freeWorkMemory();
        }
        return finished.items.len > 0;
    }

    pub fn cleanup() void {
        var active = jobs;
        jobs = .empty;
        for (active.items) |job| {
            if (job.thread) |t| t.join();
            if (job.promise_col) |p| p.drop();
            job.cb.drop();
            job.freeWorkMemory();
        }
        active.deinit(allocator);
    }
};

pub const NodeDnsRecords = struct {
    fn snapshotServers(job: *DnsRecordJob, custom_servers: ?[]const V) void {
        if (custom_servers) |list| {
            job.use_custom_servers = true;
            for (list) |v| {
                if (v.isStr()) {
                    job.servers.append(DnsRecordJob.work_alloc, RtHelpers.dupeBytes(DnsRecordJob.work_alloc, v.asStr().bytes)) catch @panic("out of memory");
                }
            }
            return;
        }
        if (NodeDnsExtra.has_custom) {
            job.use_custom_servers = true;
            for (NodeDnsExtra.servers.items) |s| {
                job.servers.append(DnsRecordJob.work_alloc, RtHelpers.dupeBytes(DnsRecordJob.work_alloc, s)) catch @panic("out of memory");
            }
        }
    }

    fn dispatch(host: []const u8, rrtype: DnsWire.RrType, is_promise: bool, is_any: bool, is_reverse: bool, with_ttl: bool, cb: V, custom_servers: ?[]const V) V {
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
        job.thread = std.Thread.spawn(.{}, DnsRecordRuntime.recordWorker, .{job}) catch @panic("thread spawn failed");
        DnsRecordRuntime.jobs.append(allocator, job) catch @panic("out of memory");
        return out_v;
    }

    fn parseTtlOption(opts_v: V, is_promise: bool, out_ttl: *bool) ?V {
        if (opts_v.isUndef() or opts_v.isNil()) return null;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            return NodeDns.failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        }
        if (opts_v.asCol().lookup("ttl")) |slot| {
            if (!slot.*.isUndef() and !slot.*.isNil()) {
                if (!slot.*.isBool()) {
                    return NodeDns.failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.ttl\" property must be of type boolean");
                }
                out_ttl.* = slot.asBool();
            }
        }
        return null;
    }

    pub fn resolveTyped(args: []const V, rrtype: DnsWire.RrType, is_promise: bool, custom_servers: ?[]const V) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const host_v = Builtins.arg(args, 0);
        if (!host_v.isStr()) {
            return NodeDns.failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"hostname\" argument must be of type string");
        }
        var with_ttl = false;
        var cb_v: V = .undef;
        if (rrtype == .A or rrtype == .AAAA) {
            const a1 = Builtins.arg(args, 1);
            const opts_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
            cb_v = if (is_promise) .undef else if (a1.isCall()) a1 else Builtins.arg(args, 2);
            if (parseTtlOption(opts_v, is_promise, &with_ttl)) |err_v| return err_v;
        } else if (!is_promise) {
            cb_v = Builtins.arg(args, 1);
        }
        if (!is_promise and !cb_v.isCall()) {
            return NodeDns.failArg(false, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        }
        return dispatch(host_v.asStr().bytes, rrtype, is_promise, rrtype == .ANY, false, with_ttl, cb_v, custom_servers);
    }

    pub fn resolveDynamic(args: []const V, is_promise: bool, custom_servers: ?[]const V) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const host_v = Builtins.arg(args, 0);
        if (!host_v.isStr()) {
            return NodeDns.failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"hostname\" argument must be of type string");
        }
        const a1 = Builtins.arg(args, 1);
        const rr_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
        const cb_v: V = if (is_promise) .undef else if (a1.isCall()) a1 else Builtins.arg(args, 2);
        var rrtype: DnsWire.RrType = .A;
        if (rr_v.isStr()) {
            rrtype = DnsWire.parseRrType(rr_v.asStr().bytes) orelse
                return NodeDns.failArg(is_promise, "TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'rrtype' is invalid");
        } else if (!rr_v.isUndef() and !rr_v.isNil()) {
            return NodeDns.failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"rrtype\" argument must be of type string");
        }
        if (!is_promise and !cb_v.isCall()) {
            return NodeDns.failArg(false, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        }
        return dispatch(host_v.asStr().bytes, rrtype, is_promise, rrtype == .ANY, false, false, cb_v, custom_servers);
    }

    pub fn reverse(args: []const V, is_promise: bool, custom_servers: ?[]const V) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const ip_v = Builtins.arg(args, 0);
        if (!ip_v.isStr()) {
            return NodeDns.failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"ip\" argument must be of type string");
        }
        const cb_v: V = if (is_promise) .undef else Builtins.arg(args, 1);
        if (!is_promise and !cb_v.isCall()) {
            return NodeDns.failArg(false, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        }
        return dispatch(ip_v.asStr().bytes, .PTR, is_promise, false, true, false, cb_v, custom_servers);
    }
};
