// Native node:http / node:https Agent, globalAgent, and HTTP class instanceof helpers.
const NodeHttpAgent = struct {
    const eq = std.mem.eql;

    var global_http_agent: V = .undef;
    var global_https_agent: V = .undef;

    fn destroyFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        return .undef;
    }

    fn getNameFn(frame: Frame) V {
        defer Builtins.release(frame.args);
        const opts_v = Builtins.arg(frame.args, 0);
        const obj: ?*Collection = if (opts_v == .collection and opts_v.collection.kind == .object)
            opts_v.collection
        else
            null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var host: []const u8 = "localhost";
        if (obj) |o| {
            if (o.lookup("host")) |sl| {
                if (sl.* == .str and sl.str.bytes.len > 0) host = sl.str.bytes;
            }
        }
        out.appendSlice(allocator, host) catch @panic("out of memory");
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| {
            if (o.lookup("port")) |sl| {
                if (sl.truthy()) {
                    var pbuf: [64]u8 = undefined;
                    if (sl.* == .str) {
                        out.appendSlice(allocator, sl.str.bytes) catch @panic("out of memory");
                    } else if (sl.* == .num) {
                        out.appendSlice(allocator, Builtins.asText(sl.*, &pbuf)) catch @panic("out of memory");
                    }
                }
            }
        }
        out.append(allocator, ':') catch @panic("out of memory");
        if (obj) |o| {
            if (o.lookup("localAddress")) |sl| {
                if (sl.* == .str and sl.str.bytes.len > 0) {
                    out.appendSlice(allocator, sl.str.bytes) catch @panic("out of memory");
                }
            }
            if (o.lookup("family")) |sl| {
                if (sl.* == .num) {
                    if (sl.num == 4.0) {
                        out.appendSlice(allocator, ":4") catch @panic("out of memory");
                    } else if (sl.num == 6.0) {
                        out.appendSlice(allocator, ":6") catch @panic("out of memory");
                    }
                }
            }
            if (o.lookup("socketPath")) |sl| {
                if (sl.* == .str and sl.str.bytes.len > 0) {
                    out.append(allocator, ':') catch @panic("out of memory");
                    out.appendSlice(allocator, sl.str.bytes) catch @panic("out of memory");
                }
            }
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn buildAgent(
        is_https: bool,
        keep_alive: bool,
        keep_alive_msecs: f64,
        max_sockets: f64,
        max_total_sockets: f64,
        max_free_sockets: f64,
        scheduling: []const u8,
        default_port: f64,
        custom_proto: ?[]const u8,
    ) V {
        const proto_v = if (custom_proto) |p|
            RtHelpers.makeStr(p)
        else
            str(if (is_https) "https:" else "http:");
        return Collection.make(false, &.{
            str("\x00tag"),         str(if (is_https) "HttpsAgent" else "HttpAgent"),
            str("keepAlive"),       boolean(keep_alive),
            str("keepAliveMsecs"),  num(keep_alive_msecs),
            str("maxSockets"),      num(max_sockets),
            str("maxTotalSockets"), num(max_total_sockets),
            str("maxFreeSockets"),  num(max_free_sockets),
            str("scheduling"),      str(scheduling),
            str("protocol"),        proto_v,
            str("defaultPort"),     num(default_port),
            str("sockets"),         Collection.make(false, &.{}),
            str("freeSockets"),     Collection.make(false, &.{}),
            str("requests"),        Collection.make(false, &.{}),
            str("destroy"),         Callable.make(destroyFn, 0, 0, &.{}),
            str("getName"),         Callable.make(getNameFn, 1, 0, &.{}),
        });
    }

    fn readNumOpt(obj: *Collection, key: []const u8, fallback: f64, ignore_zero: bool) f64 {
        const sl = obj.lookup(key) orelse return fallback;
        if (sl.* == .undef or sl.* == .nil) return fallback;
        const n = NumberBuiltin.toNumber(sl.*);
        if (std.math.isNan(n) or (ignore_zero and n == 0.0)) return fallback;
        return n;
    }

    fn newAgent(is_https: bool, args: []const V) V {
        defer Builtins.release(args);
        var keep_alive = false;
        var keep_alive_msecs: f64 = 1000.0;
        var max_sockets: f64 = std.math.inf(f64);
        var max_total_sockets: f64 = std.math.inf(f64);
        var max_free_sockets: f64 = 256.0;
        var scheduling: []const u8 = "lifo";
        var default_port: f64 = if (is_https) 443.0 else 80.0;
        var custom_proto: ?[]const u8 = null;
        const opts_v = Builtins.arg(args, 0);
        if (opts_v == .collection and opts_v.collection.kind == .object) {
            const obj = opts_v.collection;
            if (obj.lookup("keepAlive")) |sl| {
                if (sl.* != .undef) keep_alive = sl.truthy();
            }
            keep_alive_msecs = readNumOpt(obj, "keepAliveMsecs", keep_alive_msecs, true);
            max_sockets = readNumOpt(obj, "maxSockets", max_sockets, true);
            max_total_sockets = readNumOpt(obj, "maxTotalSockets", max_total_sockets, false);
            max_free_sockets = readNumOpt(obj, "maxFreeSockets", max_free_sockets, true);
            if (obj.lookup("scheduling")) |sl| {
                if (sl.* != .undef) {
                    if (sl.* == .str and eq(u8, sl.str.bytes, "fifo")) {
                        scheduling = "fifo";
                    } else if (sl.* == .str and eq(u8, sl.str.bytes, "lifo")) {
                        scheduling = "lifo";
                    } else {
                        return RtHelpers.throwCodeError(
                            "TypeError",
                            "ERR_INVALID_ARG_VALUE",
                            "The property 'options.scheduling' must be one of 'fifo' or 'lifo'",
                        );
                    }
                }
            }
            if (obj.lookup("defaultPort")) |sl| {
                if (sl.* == .num and std.math.isFinite(sl.num)) default_port = sl.num;
            }
            if (obj.lookup("protocol")) |sl| {
                if (sl.* == .str and sl.str.bytes.len > 0) custom_proto = sl.str.bytes;
            }
        }
        return buildAgent(
            is_https,
            keep_alive,
            keep_alive_msecs,
            max_sockets,
            max_total_sockets,
            max_free_sockets,
            scheduling,
            default_port,
            custom_proto,
        );
    }

    fn makeDefaultGlobalAgent(is_https: bool) V {
        return buildAgent(
            is_https,
            true,
            1000.0,
            std.math.inf(f64),
            std.math.inf(f64),
            256.0,
            "lifo",
            if (is_https) 443.0 else 80.0,
            null,
        );
    }

    fn globalAgent(is_https: bool) V {
        if (!use_arc) return makeDefaultGlobalAgent(is_https);
        const slot = if (is_https) &global_https_agent else &global_http_agent;
        if (slot.* == .undef) slot.* = makeDefaultGlobalAgent(is_https);
        return slot.read();
    }

    fn isHttpClassInstance(tag: []const u8, val: V) bool {
        if (val != .collection) return false;
        const c = val.collection;
        if (eq(u8, tag, "HttpAgent")) {
            if (c.kind != .object) return false;
            const t = c.lookup("\x00tag") orelse return false;
            return t.* == .str and (eq(u8, t.str.bytes, "HttpAgent") or eq(u8, t.str.bytes, "HttpsAgent"));
        }
        if (eq(u8, tag, "HttpsAgent")) {
            if (c.kind != .object) return false;
            const t = c.lookup("\x00tag") orelse return false;
            return t.* == .str and eq(u8, t.str.bytes, "HttpsAgent");
        }
        if (eq(u8, tag, "HttpServer")) return c.kind == .http_server;
        if (eq(u8, tag, "HttpsServer")) {
            if (c.kind != .object) return false;
            const t = c.lookup("\x00tag") orelse return false;
            return t.* == .str and eq(u8, t.str.bytes, "HttpsServer");
        }
        if (eq(u8, tag, "HttpIncoming")) return c.kind == .http_incoming;
        if (eq(u8, tag, "HttpServerRes")) return c.kind == .http_server_res;
        if (eq(u8, tag, "HttpClientReq")) return c.kind == .http_client_req;
        return false;
    }

    fn cleanup() void {
        if (global_http_agent != .undef) {
            global_http_agent.drop();
            global_http_agent = .undef;
        }
        if (global_https_agent != .undef) {
            global_https_agent.drop();
            global_https_agent = .undef;
        }
    }
};
