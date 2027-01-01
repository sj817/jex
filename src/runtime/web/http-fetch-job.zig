// HTTP fetch job state and work-allocator helpers.
// Native Fetch API Response object and threaded std.http.Client fetch() runtime.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Collection = _zls.Collection;
const NodeZlibBrotli = _zls.NodeZlibBrotli;
const ProcessBuiltin = _zls.ProcessBuiltin;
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

    cancelled: std.atomic.Value(bool) = .init(false),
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

    fn cancel(self: *FetchJob) void {
        self.cancelled.store(true, .release);
    }

    fn isCancelled(self: *const FetchJob) bool {
        return self.cancelled.load(.acquire);
    }

    fn isRetryErr(err: anyerror) bool {
        return switch (err) {
            error.ConnectionResetByPeer,
            error.EndOfStream,
            error.HttpConnectionClosing,
            error.ReadFailed,
            => true,
            else => false,
        };
    }

    fn resetResp(self: *FetchJob) void {
        freeWork(self.status_text);
        self.status_text = &.{};
        freeWork(self.final_url);
        self.final_url = &.{};
        for (self.resp_headers.items) |h| {
            freeWork(h.name);
            freeWork(h.value);
        }
        self.resp_headers.clearRetainingCapacity();
        freeWork(self.resp_body);
        self.resp_body = &.{};
        self.status = 0;
        self.redirected = false;
    }

    fn appendCaPath(client: *std.http.Client, io: std.Io, now: std.Io.Timestamp, path: []const u8) void {
        if (path.len == 0) return;
        client.ca_bundle_lock.lockUncancelable(io);
        defer client.ca_bundle_lock.unlock(io);
        if (std.Io.Dir.path.isAbsolute(path)) {
            client.ca_bundle.addCertsFromFilePathAbsolute(work_alloc, io, now, path) catch {};
        } else {
            client.ca_bundle.addCertsFromFilePath(work_alloc, io, now, std.Io.Dir.cwd(), path) catch {};
        }
    }

    fn loadExtraCa(client: *std.http.Client, io: std.Io) void {
        if (comptime !@hasDecl(ProcessBuiltin, "raw_environ")) return;
        const env = ProcessBuiltin.raw_environ;
        const ssl_file = env.getAlloc(work_alloc, "SSL_CERT_FILE") catch null;
        defer if (ssl_file) |fp| work_alloc.free(fp);
        const extra_file = env.getAlloc(work_alloc, "NODE_EXTRA_CA_CERTS") catch null;
        defer if (extra_file) |fp| work_alloc.free(fp);
        if (ssl_file == null and extra_file == null) return;
        const now = std.Io.Clock.real.now(io);
        if (client.now == null) {
            var bundle: std.crypto.Certificate.Bundle = .empty;
            bundle.rescan(work_alloc, io, now) catch {
                bundle.deinit(work_alloc);
                bundle = .empty;
            };
            client.ca_bundle_lock.lockUncancelable(io);
            client.now = now;
            std.mem.swap(std.crypto.Certificate.Bundle, &client.ca_bundle, &bundle);
            client.ca_bundle_lock.unlock(io);
            bundle.deinit(work_alloc);
        }
        if (ssl_file) |fp| appendCaPath(client, io, now, fp);
        if (extra_file) |fp| appendCaPath(client, io, now, fp);
    }

    fn hasBrotliEncoding(headers: []const FetchHeader) bool {
        for (headers) |h| {
            if (!std.ascii.eqlIgnoreCase(h.name, "content-encoding")) continue;
            if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, h.value, " \t"), "br")) return true;
        }
        return false;
    }

    fn decompressBrotli(input: []const u8, max_bytes: usize) ![]u8 {
        if (comptime !feat.brotli) return error.UnsupportedCompressionMethod;
        const dec = NodeZlibBrotli.BrotliDecoderCreateInstance(null, null, null) orelse
            return error.OutOfMemory;
        defer NodeZlibBrotli.BrotliDecoderDestroyInstance(dec);
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(work_alloc);
        const empty_byte: [1]u8 = .{0};
        var avail_in: usize = input.len;
        var next_in: [*]const u8 = if (input.len > 0) input.ptr else &empty_byte;
        var scratch: [16384]u8 = undefined;
        while (true) {
            var avail_out: usize = scratch.len;
            var next_out: [*]u8 = &scratch;
            const res = NodeZlibBrotli.BrotliDecoderDecompressStream(
                dec,
                &avail_in,
                &next_in,
                &avail_out,
                &next_out,
                null,
            );
            const written = scratch.len - avail_out;
            if (written > 0) {
                if (written > max_bytes -| out.items.len) return error.ResponseBodyTooLarge;
                try out.appendSlice(work_alloc, scratch[0..written]);
            }
            if (res == NodeZlibBrotli.BROTLI_DECODER_RESULT_SUCCESS) break;
            if (res == NodeZlibBrotli.BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT) continue;
            return error.BrotliDecompressFailed;
        }
        if (NodeZlibBrotli.BrotliDecoderIsFinished(dec) == 0) return error.BrotliDecompressFailed;
        return try out.toOwnedSlice(work_alloc);
    }
};
