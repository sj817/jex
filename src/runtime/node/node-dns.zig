// Native node:dns and node:dns/promises runtime: shared address/error helpers and threaded DNS queries.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Microtasks = _zls.Microtasks;
const NetSocketObj = _zls.NetSocketObj;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const addrFamily = _zls.addrFamily;
const addrPort = _zls.addrPort;
const fail = _zls.fail;
const formatIp = _zls.formatIp;
const isIPv4Str = _zls.isIPv4Str;
const netWakeLoop = _zls.netWakeLoop;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub fn countIp6Groups(part: []const u8, allow_v4: bool) ?u8 {
    var it = std.mem.splitScalar(u8, part, ':');
    var count: u8 = 0;
    var saw_v4 = false;
    while (it.next()) |seg| {
        if (saw_v4 or seg.len == 0) return null;
        if (std.mem.indexOfScalar(u8, seg, '.') != null) {
            if (!allow_v4 or !isIPv4Str(seg)) return null;
            saw_v4 = true;
            count += 2;
        } else {
            if (seg.len > 4) return null;
            for (seg) |c| if (!std.ascii.isHex(c)) return null;
            count += 1;
        }
        if (count > 8) return null;
    }
    return count;
}

pub fn writeTcpStream(s: std.Io.net.Stream, bytes: []const u8) !void {
    var wbuf: [4096]u8 = undefined;
    var sw = s.writer(global_io, &wbuf);
    sw.interface.writeAll(bytes) catch return sw.err orelse error.ConnectionResetByPeer;
    sw.interface.flush() catch return sw.err orelse error.ConnectionResetByPeer;
}

// Work around Windows afunix.sys race where concurrent AFD.RECEIVE misses peer AFD.PARTIAL_DISCONNECT:
// wait on IOCTL.AFD.POLL (RECEIVE|DISCONNECT|ABORT|LOCAL_CLOSE) before posting AFD.RECEIVE.
pub fn readUnixStreamWindows(sock: *NetSocketObj, s: std.Io.net.Stream, buf: []u8) void {
    if (comptime @import("builtin").os.tag != .windows) unreachable;
    const w = std.os.windows;

    const PollHandle = extern struct { handle: w.HANDLE, events: u32, status: i32 };

    const PollInfo = extern struct { timeout: i64, count: u32, unique: u32, handles: [1]PollHandle };
    var ev: w.HANDLE = undefined;
    if (w.ntdll.NtCreateEvent(&ev, @bitCast(@as(u32, 0x1F0003)), null, .Synchronization, .FALSE) != .SUCCESS) {
        return;
    }
    defer _ = w.ntdll.NtClose(ev);
    const h = s.socket.handle;
    while (!sock.stopping.load(.acquire)) {
        var pi = PollInfo{ .timeout = std.math.maxInt(i64), .count = 1, .unique = 0, .handles = .{.{ .handle = h, .events = 0x119, .status = 0 }} };
        var iosb: w.IO_STATUS_BLOCK = undefined;
        var pst = w.ntdll.NtDeviceIoControlFile(h, ev, null, null, &iosb, w.IOCTL.AFD.POLL, &pi, @sizeOf(PollInfo), &pi, @sizeOf(PollInfo));
        if (pst == .PENDING) {
            _ = w.ntdll.NtWaitForSingleObject(ev, .FALSE, null);
            pst = iosb.u.Status;
        }
        if (pst != .SUCCESS) {
            if (!sock.stopping.load(.acquire)) {
                _ = sock.setError("read", error.ConnectionResetByPeer);
            }
            return;
        }
        const evs = if (pi.count > 0) pi.handles[0].events else 0;
        if ((evs & 0x01) != 0) {
            var wsabuf = [_]w.AFD.WSABUF(.@"var"){.{ .len = @intCast(buf.len), .buf = buf.ptr }};
            var info = w.AFD.RECV_INFO{
                .BufferArray = &wsabuf,
                .BufferCount = 1,
                .AfdFlags = .{ .NO_FAST_IO = true, .OVERLAPPED = true },
                .TdiFlags = .{ .NORMAL = true },
            };
            var st = w.ntdll.NtDeviceIoControlFile(h, ev, null, null, &iosb, w.IOCTL.AFD.RECEIVE, &info, @sizeOf(@TypeOf(info)), null, 0);
            if (st == .PENDING) {
                _ = w.ntdll.NtWaitForSingleObject(ev, .FALSE, null);
                st = iosb.u.Status;
            }
            if (st != .SUCCESS) {
                if (!sock.stopping.load(.acquire)) {
                    _ = sock.setError("read", error.ConnectionResetByPeer);
                }
                return;
            }
            if (iosb.Information == 0) {
                sock.eof = true;
                return;
            }
            const copy = NetSocketObj.work_alloc.dupe(u8, buf[0..iosb.Information]) catch @panic("out of memory");
            sock.ev_mutex.lockUncancelable(global_io);
            sock.in_chunks.append(NetSocketObj.work_alloc, copy) catch @panic("out of memory");
            sock.ev_mutex.unlock(global_io);
            netWakeLoop();
            continue;
        }
        if ((evs & 0x108) != 0) {
            sock.eof = true;
            return;
        }
        if ((evs & 0x10) != 0 and !sock.stopping.load(.acquire)) {
            _ = sock.setError("read", error.ConnectionResetByPeer);
        }
        return;
    }
}

pub fn makeAddrObj(addr: std.Io.net.IpAddress) V {
    var buf: [64]u8 = undefined;
    return Collection.make(false, &.{ str("address"), RtHelpers.makeStr(formatIp(addr, &buf)), str("family"), str(addrFamily(addr)), str("port"), num(@floatFromInt(addrPort(addr))) });
}

pub fn makeNetErr(code: []const u8, syscall: []const u8, msg: []const u8) V {
    const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(msg), str("code"), str(code), str("syscall"), str(syscall) });
    ev.asCol().is_error = true;
    return ev;
}

pub fn wakeLoopbackAddr(addr: std.Io.net.IpAddress) std.Io.net.IpAddress {
    return switch (addr) {
        .ip4 => |a| if (std.mem.eql(u8, &a.bytes, &.{ 0, 0, 0, 0 })) .{ .ip4 = .loopback(a.port) } else addr,
        .ip6 => |a| if (std.mem.eql(u8, &a.bytes, &([1]u8{0} ** 16))) .{ .ip6 = .loopback(a.port) } else addr,
    };
}

pub fn effectiveLocalAddr(local: std.Io.net.IpAddress, remote: std.Io.net.IpAddress) std.Io.net.IpAddress {
    return switch (local) {
        .ip4 => |a| if (std.mem.eql(u8, &a.bytes, &.{ 0, 0, 0, 0 }) and remote == .ip4 and remote.ip4.bytes[0] == 127) .{ .ip4 = .loopback(a.port) } else local,
        .ip6 => |a| if (std.mem.eql(u8, &a.bytes, &([1]u8{0} ** 16)) and remote == .ip6 and remote.ip6.isLoopBack()) .{ .ip6 = .loopback(a.port) } else local,
    };
}

pub fn mapNetErr(err: anyerror) []const u8 {
    return switch (err) {
        error.ConnectionRefused => "ECONNREFUSED",
        error.Timeout => "ETIMEDOUT",
        error.UnknownHostName, error.NoAddressReturned, error.NameServerFailure, error.InvalidHostName, error.NameTooLong => "ENOTFOUND",
        error.HostUnreachable => "EHOSTUNREACH",
        error.NetworkUnreachable, error.NetworkDown => "ENETUNREACH",
        error.AddressUnavailable => "EADDRNOTAVAIL",
        error.AddressInUse => "EADDRINUSE",
        else => "ECONNRESET",
    };
}

pub fn resolveHostIp(host: []const u8, port: u16, pref_fam: ?std.Io.net.IpAddress.Family) !std.Io.net.IpAddress {
    if (std.Io.net.IpAddress.parse(host, port)) |parsed| {
        if (pref_fam == null or std.meta.activeTag(parsed) == pref_fam.?) return parsed;
        return error.AddressFamilyUnsupported;
    } else |_| {}
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return if (pref_fam == .ip6) .{ .ip6 = .loopback(port) } else .{ .ip4 = .loopback(port) };
    const hn = try std.Io.net.HostName.init(host);
    var res_buf: [32]std.Io.net.HostName.LookupResult = undefined;
    var q = std.Io.Queue(std.Io.net.HostName.LookupResult).init(&res_buf);
    var canon_buf: [std.Io.net.HostName.max_len]u8 = undefined;
    const lookup_res = hn.lookup(global_io, &q, .{ .port = port, .family = pref_fam, .canonical_name_buffer = &canon_buf });
    var found: ?std.Io.net.IpAddress = null;
    while (q.getOneUncancelable(global_io)) |item| {
        if (item == .address and found == null and (pref_fam == null or std.meta.activeTag(item.address) == pref_fam.?)) {
            found = item.address;
        }
    } else |_| {}
    if (found) |a| return a;
    try lookup_res;
    return error.UnknownHostName;
}

const DnsJob = struct {
    const work_alloc = std.heap.smp_allocator;

    const Kind = enum { lookup, resolve };

    kind: Kind,
    is_promise: bool,
    all: bool = false,
    family: ?std.Io.net.IpAddress.Family = null,
    promise_col: ?*Collection = null,
    cb: V = .undef,
    hostname: []u8 = &.{},
    thread: ?std.Thread = null,
    done: std.atomic.Value(bool) = .init(false),
    addrs: std.ArrayList(std.Io.net.IpAddress) = .empty,
    err_code: ?[]const u8 = null,
    err_msg: []u8 = &.{},

    fn freeWorkMemory(self: *DnsJob) void {
        RtHelpers.freeBytes(work_alloc, self.hostname);
        RtHelpers.freeBytes(work_alloc, self.err_msg);
        self.addrs.deinit(work_alloc);
        work_alloc.destroy(self);
    }

    fn syscallName(self: *const DnsJob) []const u8 {
        if (self.kind == .lookup) return "getaddrinfo";
        return if (self.family == .ip6) "queryAaaa" else "queryA";
    }

    fn setNotFound(self: *DnsJob) void {
        self.err_code = "ENOTFOUND";
        RtHelpers.freeBytes(work_alloc, self.err_msg);
        self.err_msg = std.fmt.allocPrint(work_alloc, "{s} ENOTFOUND {s}", .{ self.syscallName(), self.hostname }) catch @panic("out of memory");
    }

    fn appendUnique(self: *DnsJob, addr: std.Io.net.IpAddress) void {
        if (self.family) |f| {
            if (std.meta.activeTag(addr) != f) {
                return;
            }
        }
        for (self.addrs.items) |prev| if (prev.eql(&addr)) return;
        self.addrs.append(work_alloc, addr) catch @panic("out of memory");
    }
};

pub const DnsRuntime = struct {
    var jobs: std.ArrayList(*DnsJob) = .empty;

    fn hasActive() bool {
        return jobs.items.len > 0;
    }

    fn dnsWorker(job: *DnsJob) void {
        defer job.done.store(true, .release);
        if (job.hostname.len == 0) return job.setNotFound();
        if (std.Io.net.IpAddress.parse(job.hostname, 0)) |lit| {
            job.appendUnique(lit);
            if (job.addrs.items.len == 0) job.setNotFound();
            return;
        } else |_| {}
        const hn = std.Io.net.HostName.init(job.hostname) catch return job.setNotFound();
        var res_buf: [64]std.Io.net.HostName.LookupResult = undefined;
        var q = std.Io.Queue(std.Io.net.HostName.LookupResult).init(&res_buf);
        var canon_buf: [std.Io.net.HostName.max_len]u8 = undefined;
        const lookup_res = hn.lookup(global_io, &q, .{ .port = 0, .family = job.family, .canonical_name_buffer = &canon_buf });
        while (q.getOneUncancelable(global_io)) |item| {
            if (item == .address) job.appendUnique(item.address);
        } else |_| {}
        if (job.addrs.items.len == 0) {
            if (std.ascii.eqlIgnoreCase(job.hostname, "localhost")) {
                if (job.family != .ip6) job.appendUnique(.{ .ip4 = .loopback(0) });
                if (job.family != .ip4) job.appendUnique(.{ .ip6 = .loopback(0) });
                return;
            }
            lookup_res catch {};
            job.setNotFound();
        }
    }

    fn buildList(addrs: []const std.Io.net.IpAddress, as_objects: bool) V {
        const items = allocator.alloc(V, addrs.len) catch @panic("out of memory");
        defer allocator.free(items);
        var buf: [64]u8 = undefined;
        for (addrs, 0..) |a, i| {
            const ip_v = RtHelpers.makeStr(formatIp(a, &buf));
            items[i] = if (as_objects) Collection.make(false, &.{ str("address"), ip_v, str("family"), if (a == .ip4) num(4) else num(6) }) else ip_v;
        }
        return Collection.make(true, items);
    }

    fn deliverJob(job: *DnsJob) void {
        if (pending != null) return;
        if (job.err_code != null) {
            const ev = Collection.make(false, &.{ str("name"), str("Error"), str("message"), RtHelpers.makeStr(job.err_msg), str("code"), str(job.err_code.?), str("syscall"), str(job.syscallName()), str("hostname"), RtHelpers.makeStr(job.hostname) });
            ev.asCol().is_error = true;
            if (job.is_promise) PromiseBuiltin.rejectPromise(job.promise_col.?, ev) else {
                job.cb.asCall().call(&.{ev}).drop();
                if (pending == null) Microtasks.drainTick();
            }
            return;
        }

        if (job.kind == .lookup and !job.all) {
            const first = job.addrs.items[0];
            var buf: [64]u8 = undefined;
            const ip_v = RtHelpers.makeStr(formatIp(first, &buf));
            const fam_v = if (first == .ip4) num(4) else num(6);
            if (job.is_promise) PromiseBuiltin.resolvePromise(job.promise_col.?, Collection.make(false, &.{ str("address"), ip_v, str("family"), fam_v })) else {
                job.cb.asCall().call(&.{ .nil, ip_v, fam_v }).drop();
                if (pending == null) Microtasks.drainTick();
            }
            return;
        }
        const list = buildList(job.addrs.items, job.kind == .lookup);

        if (job.is_promise) PromiseBuiltin.resolvePromise(job.promise_col.?, list) else {
            job.cb.asCall().call(&.{ .nil, list }).drop();
            if (pending == null) Microtasks.drainTick();
        }
    }

    fn poll() bool {
        var finished: std.ArrayList(*DnsJob) = .empty;
        defer finished.deinit(allocator);
        var i: usize = 0;
        while (i < jobs.items.len) {
            if (jobs.items[i].done.load(.acquire)) finished.append(allocator, jobs.orderedRemove(i)) catch @panic("out of memory") else {
                i += 1;
            }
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

    fn cleanup() void {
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

pub const NodeDns = struct {
    const eq = std.mem.eql;

    fn failArg(is_promise: bool, name: []const u8, code: []const u8, msg: []const u8) V {
        if (!is_promise) return RtHelpers.throwCodeError(name, code, msg);
        const p = Collection.makePromise();
        const ev = Collection.make(false, &.{ str("name"), str(name), str("message"), str(msg), str("code"), str(code) });
        ev.asCol().is_error = true;
        PromiseBuiltin.rejectPromise(p.asCol(), ev);
        return p;
    }

    const FamSpec = enum { any, ip4, ip6 };

    fn parseFamilyVal(v: V) ?FamSpec {
        if (v.isUndef() or v.isNil()) return .any;
        if (v.isNum()) return if (v.asNum() == 0) .any else if (v.asNum() == 4) .ip4 else if (v.asNum() == 6) .ip6 else null;
        if (v.isStr()) return if (eq(u8, v.asStr().bytes, "IPv4")) .ip4 else if (eq(u8, v.asStr().bytes, "IPv6")) .ip6 else null;
        return null;
    }

    fn toIpFamily(s: FamSpec) ?std.Io.net.IpAddress.Family {
        return if (s == .any) null else if (s == .ip4) .ip4 else .ip6;
    }

    fn dispatchJob(kind: DnsJob.Kind, host: []const u8, fam: ?std.Io.net.IpAddress.Family, all: bool, is_promise: bool, cb: V) V {
        const job = DnsJob.work_alloc.create(DnsJob) catch @panic("out of memory");
        const out_v: V = if (is_promise) Collection.makePromise() else .undef;
        job.* = .{ .kind = kind, .is_promise = is_promise, .all = all, .family = fam, .promise_col = if (is_promise) out_v.read().asCol() else null, .cb = if (is_promise) .undef else cb.read(), .hostname = RtHelpers.dupeBytes(DnsJob.work_alloc, host) };
        job.thread = std.Thread.spawn(.{}, DnsRuntime.dnsWorker, .{job}) catch @panic("thread spawn failed");
        DnsRuntime.jobs.append(allocator, job) catch @panic("out of memory");
        return out_v;
    }

    fn lookup(args: []const V, is_promise: bool) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const host_v = Builtins.arg(args, 0);
        if (!host_v.isStr()) {
            return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"hostname\" argument must be of type string");
        }
        const a1 = Builtins.arg(args, 1);
        const opts_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
        const cb_v: V = if (is_promise) .undef else if (a1.isCall()) a1 else Builtins.arg(args, 2);

        if (!is_promise and !cb_v.isCall()) {
            return failArg(false, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        }
        var fam: ?std.Io.net.IpAddress.Family = null;
        var all = false;
        if (opts_v.isNum()) {
            fam = toIpFamily(parseFamilyVal(opts_v) orelse return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'family' must be one of: 0, 4, 6"));
        } else if (opts_v.isCol() and opts_v.asCol().kind == .object) {
            if (opts_v.asCol().lookup("family")) |fs| {
                fam = toIpFamily(parseFamilyVal(fs.*) orelse return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_VALUE", "The argument 'options.family' must be one of: 0, 4, 6"));
            }
            if (opts_v.asCol().lookup("all")) |as| if (!as.*.isUndef() and !as.*.isNil()) {
                if (!as.*.isBool()) {
                    return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options.all\" property must be of type boolean");
                }
                all = as.asBool();
            };
        } else if (!opts_v.isUndef() and !opts_v.isNil()) {
            return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type number or object");
        }

        return dispatchJob(.lookup, host_v.asStr().bytes, fam, all, is_promise, cb_v);
    }

    fn resolveFamily(args: []const V, comptime fam: ?std.Io.net.IpAddress.Family, is_promise: bool) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const host_v = Builtins.arg(args, 0);
        if (!host_v.isStr()) {
            return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"hostname\" argument must be of type string");
        }
        const a1 = Builtins.arg(args, 1);
        const cb_v: V = if (is_promise) .undef else if (a1.isCall()) a1 else Builtins.arg(args, 2);
        const eff_fam: std.Io.net.IpAddress.Family = if (comptime fam) |f| f else blk: {
            const rr_v: V = if (is_promise or !a1.isCall()) a1 else .undef;
            if (rr_v.isStr()) {
                if (eq(u8, rr_v.asStr().bytes, "A")) break :blk .ip4;
                if (eq(u8, rr_v.asStr().bytes, "AAAA")) break :blk .ip6;
                return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_VALUE", "Unsupported rrtype");
            }
            if (!rr_v.isUndef() and !rr_v.isNil()) {
                return failArg(is_promise, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"rrtype\" argument must be of type string");
            }
            break :blk .ip4;
        };
        if (!is_promise and !cb_v.isCall()) {
            return failArg(false, "TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
        }
        return dispatchJob(.resolve, host_v.asStr().bytes, eff_fam, false, is_promise, cb_v);
    }
};
