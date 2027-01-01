// Extended native node:dns APIs: getServers, setServers, and lookupService.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const DnsWire = _zls.DnsWire;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const NodeDns = _zls.NodeDns;
const NodeDnsRecords = _zls.NodeDnsRecords;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const formatIp = _zls.formatIp;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeDnsExtra = struct {
    const eq = std.mem.eql;

    var servers: std.ArrayList([]u8) = .empty;
    var has_custom: bool = false;
    var default_order: []const u8 = "verbatim";

    fn cleanup() void {
        for (servers.items) |s| RtHelpers.freeBytes(allocator, s);
        servers.deinit(allocator);
        servers = .empty;
        has_custom = false;
        default_order = "verbatim";
    }

    fn parsePortDigits(s: []const u8) ?u16 {
        if (s.len == 0) return null;
        for (s) |c| if (c < '0' or c > '9') return null;
        return std.fmt.parseInt(u16, s, 10) catch null;
    }

    fn hasNoBadIpChars(s: []const u8) bool {
        if (s.len == 0) return false;
        for (s) |c| if (c == '[' or c == ']' or c == '%') return false;
        return true;
    }

    fn normalizeServerAlloc(s: []const u8) ?[]u8 {
        if (s.len == 0) return null;
        var buf: [64]u8 = undefined;
        if (s[0] == '[') {
            const close_idx = std.mem.indexOfScalar(u8, s, ']') orelse return null;
            const host = s[1..close_idx];
            const rest = s[close_idx + 1 ..];
            var port: u16 = 53;
            if (rest.len > 0) {
                if (rest[0] != ':') return null;
                port = parsePortDigits(rest[1..]) orelse return null;
            }
            if (!hasNoBadIpChars(host)) return null;
            const parsed = std.Io.net.IpAddress.parse(host, 0) catch return null;
            if (parsed != .ip6) return null;
            const norm = formatIp(parsed, &buf);
            if (port == 53) return RtHelpers.dupeBytes(allocator, norm);
            return std.fmt.allocPrint(
                allocator,
                "[{s}]:{d}",
                .{ norm, port },
            ) catch @panic("out of memory");
        }

        if (hasNoBadIpChars(s)) {
            if (std.Io.net.IpAddress.parse(s, 0)) |parsed| {
                return RtHelpers.dupeBytes(allocator, formatIp(parsed, &buf));
            } else |_| {}
            if (std.mem.indexOfScalar(u8, s, ':')) |colon| {
                if (std.mem.indexOfScalar(u8, s[colon + 1 ..], ':') != null) return null;
                const host = s[0..colon];
                const port = parsePortDigits(s[colon + 1 ..]) orelse return null;
                const parsed = std.Io.net.Ip4Address.parse(host, 0) catch return null;
                const norm = formatIp(.{ .ip4 = parsed }, &buf);
                if (port == 53) return RtHelpers.dupeBytes(allocator, norm);
                return std.fmt.allocPrint(
                    allocator,
                    "{s}:{d}",
                    .{ norm, port },
                ) catch @panic("out of memory");
            }
        }

        return null;
    }

    fn getServers(args: []const V) V {
        defer Builtins.release(args);
        if (!has_custom) return Collection.make(true, &.{str("127.0.0.53")});
        const items = allocator.alloc(V, servers.items.len) catch @panic("out of memory");
        defer allocator.free(items);
        for (servers.items, 0..) |s, i| items[i] = RtHelpers.makeStr(s);
        return Collection.make(true, items);
    }

    fn setServers(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (!a0.isCol() or a0.asCol().kind != .array) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"servers\" argument must be an instance of Array",
            );
        }
        const items = a0.asCol().items;
        var next_list: std.ArrayList([]u8) = .empty;
        for (items) |item| {
            if (!item.isStr()) {
                for (next_list.items) |s| RtHelpers.freeBytes(allocator, s);
                next_list.deinit(allocator);
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"servers\" entries must be of type string",
                );
            }
            const norm = normalizeServerAlloc(item.asStr().bytes) orelse {
                for (next_list.items) |s| RtHelpers.freeBytes(allocator, s);
                next_list.deinit(allocator);
                return RtHelpers.throwCodeError("Error", "ERR_INVALID_IP_ADDRESS", "Invalid IP address");
            };
            next_list.append(allocator, norm) catch @panic("out of memory");
        }

        for (servers.items) |s| RtHelpers.freeBytes(allocator, s);
        servers.deinit(allocator);
        servers = next_list;
        has_custom = true;
        return .undef;
    }

    fn wellKnownService(port: u16) ?[]const u8 {
        return switch (port) {
            20 => "ftp-data",
            21 => "ftp",
            22 => "ssh",
            23 => "telnet",
            25 => "smtp",
            53 => "domain",
            80 => "http",
            110 => "pop3",
            143 => "imap",
            443 => "https",
            465 => "smtps",
            587 => "submission",
            993 => "imaps",
            995 => "pop3s",
            3306 => "mysql",
            5432 => "postgresql",
            6379 => "redis",
            8080 => "http-alt",
            else => null,
        };
    }

    fn deliverPromiseFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const obj = Collection.make(false, &.{
            str("hostname"), frame.env[1].read(),
            str("service"),  frame.env[2].read(),
        });
        PromiseBuiltin.resolvePromise(frame.env[0].asCol(), obj);
        return .undef;
    }

    fn deliverCallbackFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        frame.env[0].asCall().call(&.{ .nil, frame.env[1].read(), frame.env[2].read() }).drop();
        return .undef;
    }

    fn lookupService(args: []const V, is_promise: bool) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const addr_v = Builtins.arg(args, 0);
        if (!addr_v.isStr()) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"address\" argument must be of type string",
            );
        }
        if (!hasNoBadIpChars(addr_v.asStr().bytes)) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'address' is invalid",
            );
        }
        const parsed = std.Io.net.IpAddress.parse(addr_v.asStr().bytes, 0) catch {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_VALUE",
                "The argument 'address' is invalid",
            );
        };
        const port_v = Builtins.arg(args, 1);

        if (!port_v.isNum()) {
            return NodeDns.failArg(
                is_promise,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"port\" argument must be of type number",
            );
        }
        if (!std.math.isFinite(port_v.asNum()) or @trunc(port_v.asNum()) != port_v.asNum() or
            port_v.asNum() < 0.0 or port_v.asNum() > 65535.0)
        {
            return NodeDns.failArg(
                is_promise,
                "RangeError",
                "ERR_SOCKET_BAD_PORT",
                "Port should be >= 0 and < 65536",
            );
        }
        const port: u16 = @intFromFloat(port_v.asNum());
        const cb_v = Builtins.arg(args, 2);

        if (!is_promise and !cb_v.isCall()) {
            return NodeDns.failArg(
                false,
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"callback\" argument must be of type function",
            );
        }
        var ip_buf: [64]u8 = undefined;
        const norm_ip = formatIp(parsed, &ip_buf);
        const host_v: V = if_blk_1: {
            if (eq(u8, norm_ip, "127.0.0.1") or eq(u8, norm_ip, "::1")) {
                break :if_blk_1 str("localhost");
            }
            break :if_blk_1 RtHelpers.makeStr(norm_ip);
        };
        var pbuf: [16]u8 = undefined;
        const svc_v: V = if_blk_2: {
            if (wellKnownService(port)) |name| {
                break :if_blk_2 str(name);
            }
            break :if_blk_2 RtHelpers.makeStr(std.fmt.bufPrint(&pbuf, "{d}", .{port}) catch unreachable);
        };

        if (is_promise) {
            const p = Collection.makePromise();
            const thunk = Callable.make(deliverPromiseFn, 0, 0, &.{ p.read(), host_v, svc_v });
            Microtasks.enqueue(.{ .callback = thunk });
            return p;
        }
        const thunk = Callable.make(deliverCallbackFn, 0, 0, &.{ cb_v.read(), host_v, svc_v });
        Microtasks.enqueue(.{ .callback = thunk });

        return .undef;
    }

    fn getDefaultResultOrder(args: []const V) V {
        defer Builtins.release(args);
        return str(default_order);
    }

    fn setDefaultResultOrder(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v.isStr()) {
            if (eq(u8, v.asStr().bytes, "ipv4first")) {
                default_order = "ipv4first";
                return .undef;
            }
            if (eq(u8, v.asStr().bytes, "ipv6first")) {
                default_order = "ipv6first";
                return .undef;
            }
            if (eq(u8, v.asStr().bytes, "verbatim")) {
                default_order = "verbatim";
                return .undef;
            }
        }
        return RtHelpers.throwCodeError(
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "The argument 'order' must be one of 'ipv4first', 'ipv6first', 'verbatim'",
        );
    }

    fn receiverState(frame: Frame) ?*Collection {
        if (!frame.receiver.isCol() or frame.receiver.asCol().kind != .object) return null;
        const sl = frame.receiver.asCol().lookup("\x00st") orelse return null;
        if (sl.*.isCol()) {
            return sl.asCol();
        }
        return null;
    }

    fn resolverGetServersFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const st = receiverState(frame) orelse return Collection.make(true, &.{str("127.0.0.53")});
        if (!st.items[0].asBool()) return Collection.make(true, &.{str("127.0.0.53")});
        const src = st.items[1].asCol().items;
        const items = allocator.alloc(V, src.len) catch @panic("out of memory");
        defer allocator.free(items);
        for (src, 0..) |item, i| items[i] = item.read();
        return Collection.make(true, items);
    }

    fn resolverSetServersFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const a0 = Builtins.arg(frame.args, 0);
        if (!a0.isCol() or a0.asCol().kind != .array) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"servers\" argument must be an instance of Array",
            );
        }
        var next_vals: std.ArrayList(V) = .empty;
        defer next_vals.deinit(allocator);
        for (a0.asCol().items) |item| {
            if (!item.isStr()) {
                Builtins.release(next_vals.items);
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"servers\" entries must be of type string",
                );
            }
            const norm = normalizeServerAlloc(item.asStr().bytes) orelse {
                Builtins.release(next_vals.items);
                return RtHelpers.throwCodeError("Error", "ERR_INVALID_IP_ADDRESS", "Invalid IP address");
            };
            next_vals.append(allocator, String.adopt(norm)) catch @panic("out of memory");
        }
        const st = receiverState(frame) orelse return .undef;
        st.items[1].replace(Collection.make(true, next_vals.items));
        st.items[0] = boolean(true);
        return .undef;
    }

    fn resolverServers(st: *Collection) ?[]const V {
        if (st.items[0].asBool()) {
            return st.items[1].asCol().items;
        }
        return null;
    }

    fn ResolverTypedMethod(comptime rr: DnsWire.RrType) type {
        return struct {
            fn call(frame: Frame) V {
                const st = receiverState(frame) orelse {
                    Builtins.release(frame.args);
                    return Flow.throwError("TypeError", "Illegal invocation");
                };
                return NodeDnsRecords.resolveTyped(
                    frame.args,
                    rr,
                    st.items[2].asBool(),
                    resolverServers(st),
                );
            }
        };
    }

    fn resolverDynamicFn(frame: Frame) V {
        const st = receiverState(frame) orelse {
            Builtins.release(frame.args);
            return Flow.throwError("TypeError", "Illegal invocation");
        };
        return NodeDnsRecords.resolveDynamic(frame.args, st.items[2].asBool(), resolverServers(st));
    }

    fn resolverReverseFn(frame: Frame) V {
        const st = receiverState(frame) orelse {
            Builtins.release(frame.args);
            return Flow.throwError("TypeError", "Illegal invocation");
        };
        return NodeDnsRecords.reverse(frame.args, st.items[2].asBool(), resolverServers(st));
    }

    fn resolverCancelFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return .undef;
    }

    fn createResolver(args: []const V, is_promise: bool) V {
        if (!use_arc) fail("node:dns requires ARC");
        defer Builtins.release(args);
        const opts = Builtins.arg(args, 0);
        if (!opts.isUndef() and !opts.isNil() and (!opts.isCol() or opts.asCol().kind != .object)) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
        }
        const srv_state = Collection.make(
            true,
            &.{ boolean(false), Collection.make(true, &.{}), boolean(is_promise) },
        );
        return Collection.make(false, &.{
            str("\x00tag"),      str("DnsResolver"),
            str("\x00st"),       srv_state,
            str("getServers"),   Callable.make(resolverGetServersFn, 0, 1, &.{}),
            str("setServers"),   Callable.make(resolverSetServersFn, 1, 1, &.{}),
            str("resolve"),      Callable.make(resolverDynamicFn, 3, 1, &.{}),
            str("resolve4"),     Callable.make(ResolverTypedMethod(.A).call, 3, 1, &.{}),
            str("resolve6"),     Callable.make(ResolverTypedMethod(.AAAA).call, 3, 1, &.{}),
            str("resolveTxt"),   Callable.make(ResolverTypedMethod(.TXT).call, 2, 1, &.{}),
            str("resolveMx"),    Callable.make(ResolverTypedMethod(.MX).call, 2, 1, &.{}),
            str("resolveSrv"),   Callable.make(ResolverTypedMethod(.SRV).call, 2, 1, &.{}),
            str("resolveCname"), Callable.make(ResolverTypedMethod(.CNAME).call, 2, 1, &.{}),
            str("resolveNs"),    Callable.make(ResolverTypedMethod(.NS).call, 2, 1, &.{}),
            str("resolvePtr"),   Callable.make(ResolverTypedMethod(.PTR).call, 2, 1, &.{}),
            str("resolveSoa"),   Callable.make(ResolverTypedMethod(.SOA).call, 2, 1, &.{}),
            str("resolveCaa"),   Callable.make(ResolverTypedMethod(.CAA).call, 2, 1, &.{}),
            str("resolveAny"),   Callable.make(ResolverTypedMethod(.ANY).call, 2, 1, &.{}),
            str("reverse"),      Callable.make(resolverReverseFn, 2, 1, &.{}),
            str("cancel"),       Callable.make(resolverCancelFn, 0, 1, &.{}),
        });
    }

    const dns_error_codes = .{
        .{ "NODATA", "ENODATA" },
        .{ "FORMERR", "EFORMERR" },
        .{ "SERVFAIL", "ESERVFAIL" },
        .{ "NOTFOUND", "ENOTFOUND" },
        .{ "NOTIMP", "ENOTIMP" },
        .{ "REFUSED", "EREFUSED" },
        .{ "BADQUERY", "EBADQUERY" },
        .{ "BADNAME", "EBADNAME" },
        .{ "BADFAMILY", "EBADFAMILY" },
        .{ "BADRESP", "EBADRESP" },
        .{ "CONNREFUSED", "ECONNREFUSED" },
        .{ "TIMEOUT", "ETIMEOUT" },
        .{ "EOF", "EOF" },
        .{ "FILE", "EFILE" },
        .{ "NOMEM", "ENOMEM" },
        .{ "DESTRUCTION", "EDESTRUCTION" },
        .{ "BADSTR", "EBADSTR" },
        .{ "BADFLAGS", "EBADFLAGS" },
        .{ "NONAME", "ENONAME" },
        .{ "BADHINTS", "EBADHINTS" },
        .{ "NOTINITIALIZED", "ENOTINITIALIZED" },
        .{ "LOADIPHLPAPI", "ELOADIPHLPAPI" },
        .{ "ADDRGETNETWORKPARAMS", "EADDRGETNETWORKPARAMS" },
        .{ "CANCELLED", "ECANCELLED" },
    };

    fn errorConst(comptime name: []const u8, args: []const V) V {
        defer Builtins.release(args);
        inline for (dns_error_codes) |pair| {
            if (comptime eq(u8, name, pair[0])) return str(pair[1]);
        }
        @compileError("unsupported dns error constant");
    }
};
