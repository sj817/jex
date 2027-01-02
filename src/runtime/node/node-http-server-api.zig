// Native node:http server JS-facing APIs (NodeHttpServer) and WsServerHub.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const HttpNbIo = _zls.HttpNbIo;
const HttpServer = _zls.HttpServer;
const HttpServerRuntime = _zls.HttpServerRuntime;
const NodeHttpAgent = _zls.NodeHttpAgent;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeHttpServer = struct {
    const eq = std.mem.eql;

    const static_methods = std.StaticStringMap(void).initComptime(.{
        .{"GET"},
        .{"POST"},
        .{"PUT"},
        .{"DELETE"},
        .{"PATCH"},
        .{"HEAD"},
        .{"OPTIONS"},
        .{"CONNECT"},
        .{"TRACE"},
    });

    fn internStaticMethod(s: []const u8) ?[]const u8 {
        if (static_methods.getIndex(s)) |idx| {
            return static_methods.keys()[idx];
        }
        return null;
    }

    fn statusPhrase(code: u16) []const u8 {
        if (code == 300) return "Multiple Choices";

        if (code == 418) return "I'm a Teapot";

        if (code <= 1023) {
            return @as(std.http.Status, @enumFromInt(@as(u10, @intCast(code)))).phrase() orelse "unknown";
        }
        return "unknown";
    }

    fn createServer(args: []const V) V {
        if (!use_arc) fail("node:http requires ARC");
        defer Builtins.release(args);

        const srv = allocator.create(HttpServer) catch @panic("out of memory");
        srv.* = .{};
        HttpServerRuntime.all_servers.append(allocator, srv) catch @panic("out of memory");

        const cb = if_blk_1: {
            if (Builtins.arg(args, 0).isCall()) {
                break :if_blk_1 Builtins.arg(args, 0);
            }
            break :if_blk_1 Builtins.arg(args, 1);
        };

        if (cb.isCall()) {
            srv.request_listeners.append(allocator, cb.read()) catch @panic("out of memory");
        }
        return Collection.makeHttpServer(srv);
    }

    fn serverGetProperty(s: *const HttpServer, name: []const u8) V {
        if (eq(u8, name, "listening")) return boolean(s.listening);

        if (eq(u8, name, "listen") or eq(u8, name, "close") or
            eq(u8, name, "address") or eq(u8, name, "on"))
        {
            fail("http.Server methods require direct calls");
        }
        return .undef;
    }

    fn serverListen(base: V, args: []const V) V {
        const srv = base.asCol().data.http_server.?;

        const spec = RtHelpers.parseListenArgs(args) orelse return .undef;

        const addr = if_blk_2: {
            if (std.ascii.eqlIgnoreCase(spec.host, "localhost")) {
                break :if_blk_2 std.Io.net.IpAddress{ .ip4 = .loopback(spec.port) };
            }
            break :if_blk_2 std.Io.net.IpAddress.parse(spec.host, spec.port) catch
                return RtHelpers.throwCodeError("Error", "EADDRNOTAVAIL", "Invalid listen host");
        };

        const bound = HttpNbIo.nbListen(addr, spec.reuse_port) catch |err| {
            const code: []const u8 = if (err == error.AddressInUse)
                "EADDRINUSE"
            else
                "EADDRNOTAVAIL";

            if (srv.error_listeners.items.len == 0) {
                return RtHelpers.throwCodeError("Error", code, "Failed to listen on address");
            }
            const ev = Collection.make(
                false,
                &.{
                    str("name"),
                    str("Error"),
                    str("message"),
                    str("Failed to listen on address"),
                    str("code"),
                    str(code),
                },
            );
            ev.asCol().is_error = true;
            defer ev.drop();

            for (srv.error_listeners.items) |ecb| RtHelpers.scheduleCallback(ecb, ev);

            return base.read();
        };
        srv.listen_sock, srv.bound_addr, srv.bound_port = .{
            bound.sock,
            bound.bound,
            bound.bound.getPort(),
        };
        RtHelpers.adoptStr(&srv.bound_host, switch (srv.bound_addr) {
            .ip4 => |ip4| std.fmt.allocPrint(
                allocator,
                "{d}.{d}.{d}.{d}",
                .{ ip4.bytes[0], ip4.bytes[1], ip4.bytes[2], ip4.bytes[3] },
            ) catch @panic("out of memory"),
            .ip6 => |ip6| std.fmt.allocPrint(
                allocator,
                "{f}",
                .{std.Io.net.Ip6Address.Unresolved{ .bytes = ip6.bytes, .interface_name = null }},
            ) catch @panic("out of memory"),
        });
        srv.stopping, srv.listening, srv.closed, srv.has_ready_pipeline = .{ false, true, false, false };

        const act = HttpServerRuntime.active_servers.items;

        if (std.mem.indexOfScalar(*Collection, act, base.asCol()) == null) {
            HttpServerRuntime.active_servers.append(
                allocator,
                base.read().asCol(),
            ) catch @panic("out of memory");
        }
        if (spec.cb) |f| RtHelpers.scheduleCallback(f, null);

        for (srv.listening_listeners.items) |f| RtHelpers.scheduleCallback(f, null);
        RtHelpers.dropList(&srv.listening_listeners);

        return base.read();
    }

    fn serverMethod(comptime name: []const u8, base: V, args: []const V) V {
        const srv = base.asCol().data.http_server.?;

        if (comptime eq(u8, name, "listen")) return serverListen(base, args);

        if (comptime eq(u8, name, "close")) {
            srv.listening, srv.closed = .{ false, true };
            srv.stopListen();
            _ = srv.checkIdle();

            if (Builtins.arg(args, 0).isCall()) {
                const act_r = HttpServerRuntime.active_servers.items;

                if (std.mem.indexOfScalar(*Collection, act_r, base.asCol()) != null)
                    srv.close_listeners.append(allocator, args[0].read()) catch @panic("out of memory")
                else
                    RtHelpers.scheduleCallback(args[0], null);
            }
            return base.read();
        }
        if (comptime eq(u8, name, "address")) {
            if (!srv.listening) {
                return .nil;
            }
            const fam: []const u8 = if (srv.bound_addr == .ip4) "IPv4" else "IPv6";
            return Collection.make(
                false,
                &.{
                    str("address"), RtHelpers.makeStr(srv.bound_host),
                    str("family"),  str(fam),
                    str("port"),    num(@floatFromInt(srv.bound_port)),
                },
            );
        }

        if (comptime eq(u8, name, "on") or eq(u8, name, "once") or eq(u8, name, "addListener")) {
            if (!Builtins.arg(args, 0).isStr() or !Builtins.arg(args, 1).isCall()) {
                return Flow.throwError("TypeError", "Server.on requires event name and callback");
            }
            const ev_tbl = .{
                .{ "request", &srv.request_listeners },
                .{ "listening", &srv.listening_listeners },
                .{ "close", &srv.close_listeners },
                .{ "error", &srv.error_listeners },
                .{ "upgrade", &srv.upgrade_listeners },
            };
            inline for (ev_tbl) |p| {
                if (eq(u8, args[0].asStr().bytes, p[0])) {
                    p[1].append(allocator, args[1].read()) catch @panic("out of memory");
                }
            }

            return base.read();
        }
        if (comptime eq(u8, name, "off") or eq(u8, name, "removeListener")) return base.read();
        fail("unsupported http.Server method");
    }
    const incomingGetProperty = NodeHttpAgent.incomingGetProperty;

    const incomingMethod = NodeHttpAgent.incomingMethod;

    const incomingSetProperty = NodeHttpAgent.incomingSetProperty;

    const emitResEvent = NodeHttpAgent.emitResEvent;

    const resGetProperty = NodeHttpAgent.resGetProperty;

    const resSetProperty = NodeHttpAgent.resSetProperty;

    const resMethod = NodeHttpAgent.resMethod;

    fn isResEnded(res_col: *const Collection) bool {
        return res_col.data.http_server_res.?.writable_ended or res_col.data.http_server_res.?.destroyed;
    }
};
