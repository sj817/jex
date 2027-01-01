// HTTP fetch job state and work-allocator helpers.
// Native Fetch API Response object and threaded std.http.Client fetch() runtime.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Collection = _zls.Collection;
const RequestObject = _zls.RequestObject;
// @jex-zls:end

pub const FetchHeader = struct { name: []u8, value: []u8 };

pub const FetchJob = struct {
    const work_alloc = std.heap.smp_allocator;

    // Main-thread ONLY handle; worker thread must never read or mutate this.
    promise_col: ?*Collection,
    signal_col: ?*Collection = null,

    url: []u8,
    method: []u8,
    redirect: []u8,
    req_headers: []FetchHeader,
    req_body: []u8,
    has_body: bool,

    done: bool = false,
    ok: bool = false,
    status: u16 = 0,
    status_text: []u8 = &.{},
    final_url: []u8 = &.{},
    redirected: bool = false,
    resp_headers: std.ArrayList(FetchHeader) = .empty,
    resp_body: []u8 = &.{},
    err_msg: []u8 = &.{},

    fn dupWork(s: []const u8) error{OutOfMemory}![]u8 {
        return if (s.len == 0)
            &.{}
        else
            try work_alloc.dupe(u8, s);
    }

    fn freeWork(s: []u8) void {
        if (s.len > 0) work_alloc.free(s);
    }

    fn createFromRequest(req: *const RequestObject, promise_col: *Collection) *FetchJob {
        const src_hdrs = req.headers_col.data.headers.?.entries.items;
        const req_headers: []FetchHeader = if (src_hdrs.len > 0)
            work_alloc.alloc(FetchHeader, src_hdrs.len) catch @panic("out of memory")
        else
            &.{};
        for (src_hdrs, 0..) |e, i| {
            req_headers[i] = .{
                .name = dupWork(e.name) catch @panic("out of memory"),
                .value = dupWork(e.value) catch @panic("out of memory"),
            };
        }

        const job = work_alloc.create(FetchJob) catch @panic("out of memory");
        job.* = .{
            .promise_col = promise_col,
            .url = dupWork(req.url) catch @panic("out of memory"),
            .method = dupWork(req.method) catch @panic("out of memory"),
            .redirect = dupWork(req.redirect) catch @panic("out of memory"),
            .req_headers = req_headers,
            .req_body = dupWork(req.body) catch @panic("out of memory"),
            .has_body = req.has_body,
        };
        return job;
    }

    fn deinitWork(self: *FetchJob) void {
        freeWork(self.url);
        freeWork(self.method);
        freeWork(self.redirect);
        for (self.req_headers) |h| {
            freeWork(h.name);
            freeWork(h.value);
        }

        if (self.req_headers.len > 0) work_alloc.free(self.req_headers);
        freeWork(self.req_body);
        freeWork(self.status_text);
        freeWork(self.final_url);
        for (self.resp_headers.items) |h| {
            freeWork(h.name);
            freeWork(h.value);
        }

        self.resp_headers.deinit(work_alloc);
        freeWork(self.resp_body);
        freeWork(self.err_msg);
        work_alloc.destroy(self);
    }
};
