// Native node:http server SWAR helpers, ExchangePool, HttpServer, and HttpServerRuntime.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const NodeHttpClient = _zls.NodeHttpClient;
const RtHelpers = _zls.RtHelpers;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const HttpSwar = struct {
    const static_hdrs = std.StaticStringMap(void).initComptime(.{
        .{"host"},
        .{"etag"},
        .{"date"},
        .{"vary"},
        .{"accept"},
        .{"origin"},
        .{"cookie"},
        .{"expect"},
        .{"referer"},
        .{"location"},
        .{"connection"},
        .{"user-agent"},
        .{"keep-alive"},
        .{"set-cookie"},
        .{"content-type"},
        .{"x-powered-by"},
        .{"authorization"},
        .{"if-none-match"},
        .{"cache-control"},
        .{"content-length"},
        .{"sec-fetch-mode"},
        .{"sec-fetch-site"},
        .{"sec-fetch-dest"},
        .{"accept-encoding"},
        .{"accept-language"},
        .{"x-forwarded-for"},
        .{"content-encoding"},
        .{"x-requested-with"},
        .{"transfer-encoding"},
    });

    inline fn eqlLower(name: []const u8, comptime lower: []const u8) bool {
        return name.len == lower.len and std.ascii.eqlIgnoreCase(name, lower);
    }

    fn matchStaticLower(name: []const u8) ?[]const u8 {
        if (name.len < 4 or name.len > 17) return null;
        var buf: [17]u8 = undefined;
        for (name, 0..) |c, i| buf[i] = std.ascii.toLower(c);
        if (static_hdrs.getIndex(buf[0..name.len])) |idx| {
            return static_hdrs.keys()[idx];
        }
        return null;
    }

    inline fn findHeaderEnd(buf: []const u8) ?usize {
        if (buf.len < 4) return null;
        const target: u32 = comptime std.mem.readInt(u32, "\r\n\r\n", .little);
        var i: usize = 0;
        while (i + 4 <= buf.len) {
            if (std.mem.readInt(u32, buf[i..][0..4], .little) == target) return i;
            i += if (buf[i + 3] == '\r' or buf[i + 3] == '\n') 1 else 4;
        }
        return null;
    }

    fn statusLine(code: u16) ?[]const u8 {
        inline for (.{
            .{ 200, "200 OK" },
            .{ 201, "201 Created" },
            .{ 204, "204 No Content" },
            .{ 301, "301 Moved Permanently" },
            .{ 302, "302 Found" },
            .{ 304, "304 Not Modified" },
            .{ 400, "400 Bad Request" },
            .{ 401, "401 Unauthorized" },
            .{ 403, "403 Forbidden" },
            .{ 404, "404 Not Found" },
            .{ 422, "422 Unprocessable Content" },
            .{ 500, "500 Internal Server Error" },
        }) |p| if (code == p[0]) return "HTTP/1.1 " ++ p[1] ++ "\r\n";
        return null;
    }
};

pub const HttpHeaderPair =
    struct { name: []const u8, value: []const u8, name_owned: bool = true, value_owned: bool = true };

pub const PendingExchange = struct {
    const work_alloc = std.heap.smp_allocator;
    method: []const u8 = &.{},
    url: []u8 = &.{},
    http_version: []const u8 = &.{},
    method_owned: bool = true,
    http_ver_owned: bool = true,
    req_headers: std.ArrayList(HttpHeaderPair) = .empty,
    req_body: []u8 = &.{},
    mutex: std.Io.Mutex = .init,
    cond: std.Io.Condition = .init,
    res_ready: bool = false,
    aborted: bool = false,
    fast_wait: bool = false,
    wait_state: std.atomic.Value(u8) = .init(0),
    worker_done: std.atomic.Value(bool) = .init(false),
    refs: std.atomic.Value(u8) = .init(1),
    status_code: u16 = 200,
    status_message: []u8 = &.{},
    res_headers: std.ArrayList(HttpHeaderPair) = .empty,
    res_body: []u8 = &.{},
    fn release(self: *PendingExchange) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        if (self.method_owned) RtHelpers.freeConstBytes(work_alloc, self.method);
        if (self.http_ver_owned) RtHelpers.freeConstBytes(work_alloc, self.http_version);
        inline for (.{
            self.url,
            self.req_body,
            self.status_message,
            self.res_body,
        }) |b| RtHelpers.freeBytes(work_alloc, b);
        inline for (.{
            &self.req_headers,
            &self.res_headers,
        }) |h| NodeHttpClient.resetPairs(work_alloc, h, 32);
        self.* = .{ .req_headers = self.req_headers, .res_headers = self.res_headers };
        ExchangePool.recycle(self);
    }

    fn signalFast(self: *PendingExchange, target: u8) void {
        var cur = self.wait_state.load(.acquire);
        while (cur < 2) cur = self.wait_state.cmpxchgWeak(cur, target, .acq_rel, .acquire) orelse {
            if (cur == 1) {
                self.mutex.lockUncancelable(global_io);
                if (target == 2) self.res_ready = true else self.aborted = true;
                self.cond.signal(global_io);
                self.mutex.unlock(global_io);
            }
            return;
        };
    }

    fn abort(self: *PendingExchange) void {
        if (self.fast_wait) return self.signalFast(3);
        self.mutex.lockUncancelable(global_io);
        defer self.mutex.unlock(global_io);
        self.aborted = true;
        self.cond.signal(global_io);
    }

    fn abortAndRelease(self: *PendingExchange) void {
        self.abort();
        self.release();
    }
};

pub const ExchangePool = struct {
    const work_alloc = std.heap.smp_allocator;
    const cap = 64;
    var mu: std.Io.Mutex = .init;
    var closed: bool = false;
    var ex_n: usize = 0;
    var ex_q: [cap]*PendingExchange = undefined;
    var hb_n: usize = 0;
    var hb_q: [cap]std.ArrayList(HttpHeaderPair) = undefined;

    fn pushPool(comptime T: type, q: *[cap]T, n: *usize, v: T) bool {
        mu.lockUncancelable(global_io);
        defer mu.unlock(global_io);
        if (closed or n.* >= cap) return false;
        q[n.*], n.* = .{ v, n.* + 1 };
        return true;
    }

    fn recycle(ex: *PendingExchange) void {
        if (!pushPool(*PendingExchange, &ex_q, &ex_n, ex)) destroyEx(ex);
    }

    fn recycleHdrBuf(list: *std.ArrayList(HttpHeaderPair)) void {
        NodeHttpClient.resetPairs(work_alloc, list, 32);
        if (list.capacity > 0 and !pushPool(std.ArrayList(HttpHeaderPair), &hb_q, &hb_n, list.*)) {
            list.deinit(work_alloc);
        }
        list.* = .empty;
    }

    fn destroyEx(ex: *PendingExchange) void {
        inline for (.{ &ex.req_headers, &ex.res_headers }) |h| h.deinit(work_alloc);
        work_alloc.destroy(ex);
    }

    fn cleanup() void {
        mu.lockUncancelable(global_io);
        defer mu.unlock(global_io);
        closed = true;
        for (ex_q[0..ex_n]) |ex| destroyEx(ex);
        for (hb_q[0..hb_n]) |*h| h.deinit(work_alloc);
        ex_n, hb_n = .{ 0, 0 };
    }
};
