// Native node:http HTTP/1.1 connection protocol parser/writer (HttpNbIoProto).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const HttpHeaderPair = _zls.HttpHeaderPair;
const HttpNbIo = _zls.HttpNbIo;
const HttpSwar = _zls.HttpSwar;
const NodeHttpServer = _zls.NodeHttpServer;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const HttpNbIoProto = struct {
    const max_pipeline_batch = HttpNbIo.max_pipeline_batch;

    const nbRecv = HttpNbIo.nbRecv;

    const init_read_cap = HttpNbIo.init_read_cap;

    const max_body_bytes = HttpNbIo.max_body_bytes;

    const max_header_bytes = HttpNbIo.max_header_bytes;
    var date_cache_sec: i64 = -1;
    var date_cache_buf: [37]u8 = "Date: Thu, 01 Jan 1970 00:00:00 GMT\r\n".*;

    fn put2(dst: []u8, v: u32) void {
        dst[0], dst[1] = .{ @intCast('0' + v / 10), @intCast('0' + v % 10) };
    }

    fn cachedDateHeader() []const u8 {
        const sec: i64 = @divFloor(std.Io.Clock.real.now(global_io).toMilliseconds(), 1000);
        if (sec == date_cache_sec) return &date_cache_buf;
        date_cache_sec = sec;
        const days = @divFloor(sec, 86400);
        const sod: u32 = @intCast(@mod(sec, 86400));
        const z = days + 719468;
        const era = @divFloor(z, 146097);
        const doe: u32 = @intCast(z - era * 146097);
        const yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
        const doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        const mp = (5 * doy + 2) / 153;
        const d: u32 = doy - (153 * mp + 2) / 5 + 1;
        const m: u32 = if (mp < 10) mp + 3 else mp - 9;
        var y: i64 = @as(i64, yoe) + era * 400;
        if (m <= 2) y += 1;
        const wds = [_][3]u8{ "Sun".*, "Mon".*, "Tue".*, "Wed".*, "Thu".*, "Fri".*, "Sat".* };
        const mons = [_][3]u8{
            "Jan".*, "Feb".*, "Mar".*, "Apr".*, "May".*, "Jun".*,
            "Jul".*, "Aug".*, "Sep".*, "Oct".*, "Nov".*, "Dec".*,
        };
        @memcpy(date_cache_buf[6..9], &wds[@intCast(@mod(days + 4, 7))]);
        put2(date_cache_buf[11..13], d);
        @memcpy(date_cache_buf[14..17], &mons[m - 1]);
        const yu: u32 = @intCast(@max(0, y));
        put2(date_cache_buf[18..20], (yu / 100) % 100);
        put2(date_cache_buf[20..22], yu % 100);
        put2(date_cache_buf[23..25], sod / 3600);
        put2(date_cache_buf[26..28], (sod / 60) % 60);
        put2(date_cache_buf[29..31], sod % 60);
        return &date_cache_buf;
    }

    pub fn writeHeadAndChunk(
        self: *HttpNbIo.Conn,
        status_code: u16,
        status_msg: []const u8,
        headers: []const HttpHeaderPair,
        first_chunk: []const u8,
        is_end: bool,
    ) bool {
        if (self.closed) return false;

        var has_cl, var has_te, var has_te_chunked, var has_conn, var has_date, var resp_close = .{
            false, false, false, false, false, false,
        };
        for (headers) |h| {
            if (HttpSwar.eqlLower(h.name, "content-length"))
                has_cl = true
            else if (HttpSwar.eqlLower(h.name, "transfer-encoding")) {
                has_te = true;
                has_te_chunked = has_te_chunked or HttpNbIo.hasConnToken(h.value, "chunked");
            } else if (HttpSwar.eqlLower(h.name, "connection")) {
                has_conn = true;
                resp_close = resp_close or HttpNbIo.hasConnToken(h.value, "close");
            } else if (HttpSwar.eqlLower(h.name, "date"))
                has_date = true;
        }
        const no_body =
            (status_code >= 100 and status_code < 200) or status_code == 204 or status_code == 304;

        const keep_alive =
            self.client_keep_alive and
            !self.srv.stopping and !resp_close and (is_end or self.req_is_http11 or has_cl);

        var hstack: [4096]u8 = undefined;

        var hlen: usize, var use_heap = .{ 0, false };

        var hheap: std.ArrayList(u8) = .empty;

        defer if (use_heap) hheap.deinit(allocator);

        const fast_line: ?[]const u8 = if_blk_1: {
            if (status_msg.len > 0) {
                break :if_blk_1 null;
            }
            break :if_blk_1 HttpSwar.statusLine(status_code);
        };

        if (fast_line) |l|
            HttpNbIo.appendBuf(&hheap, &hstack, &hlen, &use_heap, l)
        else {
            var cbuf: [24]u8 = undefined;
            inline for (.{ "HTTP/1.1 ", HttpNbIo.writeDec(&cbuf, status_code), " ", if (status_msg.len > 0)
                status_msg
            else
                NodeHttpServer.statusPhrase(status_code), "\r\n" }) |s| HttpNbIo.appendBuf(
                &hheap,
                &hstack,
                &hlen,
                &use_heap,
                s,
            );
        }
        if (!has_date) HttpNbIo.appendBuf(&hheap, &hstack, &hlen, &use_heap, cachedDateHeader());
        for (headers) |h| inline for (.{ h.name, ": ", h.value, "\r\n" }) |s| HttpNbIo.appendBuf(
            &hheap,
            &hstack,
            &hlen,
            &use_heap,
            s,
        );

        if (is_end) {
            if (!has_cl and !has_te and !no_body) {
                var lbuf: [24]u8 = undefined;
                inline for (.{
                    "Content-Length: ",
                    HttpNbIo.writeDec(
                        &lbuf,
                        first_chunk.len,
                    ),
                    "\r\n",
                }) |s| HttpNbIo.appendBuf(
                    &hheap,
                    &hstack,
                    &hlen,
                    &use_heap,
                    s,
                );
            }
            if (!has_conn) HttpNbIo.appendBuf(
                &hheap,
                &hstack,
                &hlen,
                &use_heap,
                if (keep_alive)
                    "Connection: keep-alive\r\n"
                else
                    "Connection: close\r\n",
            );
            HttpNbIo.appendBuf(&hheap, &hstack, &hlen, &use_heap, "\r\n");

            const hdr = if (use_heap) hheap.items else hstack[0..hlen];

            if (!self.req_is_head and !no_body) {
                if (has_te_chunked) {
                    self.enqueueOut(hdr);
                    self.sendChunked(first_chunk, true);
                } else self.sendPair(hdr, first_chunk);
            } else self.enqueueOut(hdr);
            self.onResponseComplete(keep_alive);

            return false;
        }
        const use_chunked = !no_body and !has_cl and (has_te_chunked or self.req_is_http11);

        if (!has_cl and !has_te and !no_body and self.req_is_http11) {
            HttpNbIo.appendBuf(&hheap, &hstack, &hlen, &use_heap, "Transfer-Encoding: chunked\r\n");
        }
        if (!has_conn) HttpNbIo.appendBuf(
            &hheap,
            &hstack,
            &hlen,
            &use_heap,
            if (keep_alive)
                "Connection: keep-alive\r\n"
            else
                "Connection: close\r\n",
        );
        HttpNbIo.appendBuf(&hheap, &hstack, &hlen, &use_heap, "\r\n");
        self.cur_no_body, self.pending_keep_alive = .{ no_body, keep_alive };

        const hdr = if (use_heap) hheap.items else hstack[0..hlen];

        if (!self.req_is_head and !no_body and first_chunk.len > 0) {
            if (use_chunked) {
                self.enqueueOut(hdr);
                self.sendChunked(first_chunk, false);
            } else self.sendPair(hdr, first_chunk);
        } else self.enqueueOut(hdr);

        return use_chunked;
    }

    pub fn writeMoreChunk(
        self: *HttpNbIo.Conn,
        chunk: []const u8,
        is_end: bool,
        stream_chunked: bool,
    ) void {
        if (self.closed) return;

        if (!self.req_is_head and !self.cur_no_body) {
            if (stream_chunked) {
                self.sendChunked(chunk, is_end);
            } else if (chunk.len > 0) {
                self.enqueueOut(chunk);
            }
        }
        if (is_end) self.onResponseComplete(self.pending_keep_alive);
    }

    pub fn parseAndAdvanceHead(self: *HttpNbIo.Conn) bool {
        const avail = self.read_buf.items[self.read_pos..self.read_len];
        const end_idx = HttpSwar.findHeaderEnd(avail) orelse {
            if (avail.len > max_header_bytes) self.closeSocket();
            return false;
        };
        const raw_head = avail[0..end_idx];
        const head_end_pos = self.read_pos + end_idx + 4;
        const rl_end = std.mem.indexOf(u8, raw_head, "\r\n") orelse raw_head.len;
        const req_line = raw_head[0..rl_end];
        const sp1 = std.mem.indexOfScalar(u8, req_line, ' ') orelse {
            self.closeSocket();
            return false;
        };
        const rest1 = req_line[sp1 + 1 ..];
        const sp2 = std.mem.indexOfScalar(u8, rest1, ' ') orelse {
            self.closeSocket();
            return false;
        };
        const method = req_line[0..sp1];
        const url_off: u32, const url_len: u32 = .{ @intCast(sp1 + 1), @intCast(sp2) };
        const is_http10 = std.mem.eql(u8, std.mem.trim(u8, rest1[sp2 + 1 ..], " \t"), "HTTP/1.0");
        self.is_http10, self.req_is_http11, self.req_is_head = .{
            is_http10,
            !is_http10,
            std.mem.eql(u8, method, "HEAD"),
        };
        self.hdr_spans.clearRetainingCapacity();
        var saw_close, var saw_keep, var is_chunked, var expect_100 = .{ false, false, false, false };
        var content_length: usize = 0;
        var cur: usize = if (rl_end < raw_head.len) rl_end + 2 else raw_head.len;
        while (cur < raw_head.len) {
            const l_rel = std.mem.indexOf(u8, raw_head[cur..], "\r\n") orelse (raw_head.len - cur);
            const line = raw_head[cur .. cur + l_rel];
            if (std.mem.indexOfScalar(u8, line, ':')) |colon| {
                const nm, const vl = .{ std.mem.trim(u8, line[0..colon], " \t"), std.mem.trim(
                    u8,
                    line[colon + 1 ..],
                    " \t",
                ) };
                const n_off: u32 = @intCast(cur + (@intFromPtr(nm.ptr) - @intFromPtr(line.ptr)));
                const v_off: u32 = @intCast(cur + (@intFromPtr(vl.ptr) - @intFromPtr(line.ptr)));
                self.hdr_spans.append(
                    allocator,
                    .{
                        .name_off = n_off,
                        .name_len = @intCast(nm.len),
                        .val_off = v_off,
                        .val_len = @intCast(vl.len),
                    },
                ) catch @panic("out of memory");
                if (HttpSwar.eqlLower(nm, "connection")) {
                    saw_close = saw_close or HttpNbIo.hasConnToken(vl, "close");
                    saw_keep = saw_keep or HttpNbIo.hasConnToken(vl, "keep-alive");
                } else if (HttpSwar.eqlLower(nm, "content-length")) {
                    content_length = std.fmt.parseInt(usize, vl, 10) catch {
                        self.closeSocket();
                        return false;
                    };
                    if (content_length > max_body_bytes) {
                        self.closeSocket();
                        return false;
                    }
                } else if (HttpSwar.eqlLower(nm, "transfer-encoding"))
                    is_chunked = is_chunked or HttpNbIo.hasConnToken(vl, "chunked")
                else if (HttpSwar.eqlLower(nm, "expect"))
                    expect_100 = expect_100 or HttpSwar.eqlLower(vl, "100-continue");
            }
            cur += if (cur + l_rel < raw_head.len) l_rel + 2 else l_rel;
        }
        self.client_keep_alive = if (saw_close)
            false
        else if (is_http10) saw_keep else true;
        if (!is_chunked and content_length == 0) {
            self.read_pos = head_end_pos;
            self.srv.dispatchParsed(self, raw_head, method, url_off, url_len, is_http10, &.{});
            return true;
        }
        self.pending_head.clearRetainingCapacity();
        self.pending_head.appendSlice(allocator, raw_head) catch @panic("out of memory");
        self.method_len, self.url_off, self.url_len = .{ @intCast(method.len), url_off, url_len };
        self.read_pos = head_end_pos;
        self.body_buf.clearRetainingCapacity();
        if (expect_100) self.enqueueOut("HTTP/1.1 100 Continue\r\n\r\n");
        self.chunk_state, self.chunk_rem, self.body_need = .{ 0, 0, content_length };
        self.state = if (is_chunked) .read_chunked_body else .read_fixed_body;
        return true;
    }

    pub fn stepFixedBody(self: *HttpNbIo.Conn) bool {
        const avail = self.read_buf.items[self.read_pos..self.read_len];
        if (avail.len == 0) return false;
        const take = @min(avail.len, self.body_need - self.body_buf.items.len);
        self.body_buf.appendSlice(allocator, avail[0..take]) catch @panic("out of memory");
        self.read_pos += take;
        if (self.body_buf.items.len < self.body_need) return false;
        const owned = self.body_buf.toOwnedSlice(allocator) catch @panic("out of memory");
        self.body_buf = .empty;
        const rh = self.pending_head.items;
        self.srv.dispatchParsed(
            self,
            rh,
            rh[0..self.method_len],
            self.url_off,
            self.url_len,
            self.is_http10,
            owned,
        );
        return true;
    }

    pub fn stepChunkedBody(self: *HttpNbIo.Conn) bool {
        while (!self.closed) {
            const avail = self.read_buf.items[self.read_pos..self.read_len];
            if (avail.len == 0) return false;
            if (self.chunk_state == 0) {
                const nl = std.mem.indexOf(u8, avail, "\r\n") orelse {
                    if (avail.len > 4096) self.closeSocket();
                    return false;
                };
                const semi = std.mem.indexOfScalar(u8, avail[0..nl], ';') orelse nl;
                const sz = std.fmt.parseInt(usize, std.mem.trim(u8, avail[0..semi], " \t"), 16) catch {
                    self.closeSocket();
                    return false;
                };
                if (self.body_buf.items.len + sz > max_body_bytes) {
                    self.closeSocket();
                    return false;
                }
                self.read_pos += nl + 2;
                if (sz == 0) self.chunk_state = 3 else {
                    self.chunk_rem = sz;
                    self.chunk_state = 1;
                }
            } else if (self.chunk_state == 1) {
                const take = @min(avail.len, self.chunk_rem);
                self.body_buf.appendSlice(allocator, avail[0..take]) catch @panic("out of memory");
                self.read_pos += take;
                self.chunk_rem -= take;
                if (self.chunk_rem == 0) self.chunk_state = 2 else return false;
            } else if (self.chunk_state == 2) {
                if (avail.len < 2) return false;
                if (avail[0] != '\r' or avail[1] != '\n') {
                    self.closeSocket();
                    return false;
                }
                self.read_pos += 2;
                self.chunk_state = 0;
            } else {
                if (avail.len >= 2 and avail[0] == '\r' and avail[1] == '\n')
                    self.read_pos += 2
                else if (std.mem.indexOf(u8, avail, "\r\n\r\n")) |t_end|
                    self.read_pos += t_end + 4
                else {
                    if (avail.len > max_header_bytes) self.closeSocket();
                    return false;
                }
                const owned: []u8 = if (self.body_buf.items.len > 0)
                    self.body_buf.toOwnedSlice(allocator) catch @panic("out of memory")
                else
                    &.{};
                if (owned.len > 0) self.body_buf = .empty;
                const rh = self.pending_head.items;
                self.srv.dispatchParsed(
                    self,
                    rh,
                    rh[0..self.method_len],
                    self.url_off,
                    self.url_len,
                    self.is_http10,
                    owned,
                );
                return true;
            }
        }
        return false;
    }

    pub fn pumpRead(self: *HttpNbIo.Conn) bool {
        var did_work = false;
        if (self.read_buf.items.len == 0) {
            self.read_buf.resize(allocator, init_read_cap) catch @panic("out of memory");
        }
        if (self.state != .awaiting_res and self.state != .closing) {
            if (self.read_pos == self.read_len) {
                self.read_pos, self.read_len = .{ 0, 0 };
            } else if (self.read_pos > 0 and (self.read_len == self.read_buf.items.len or
                self.read_pos >= self.read_buf.items.len / 2))
            {
                const rem = self.read_len - self.read_pos;
                std.mem.copyForwards(
                    u8,
                    self.read_buf.items[0..rem],
                    self.read_buf.items[self.read_pos..self.read_len],
                );
                self.read_pos, self.read_len = .{ 0, rem };
            }
            if (self.read_len == self.read_buf.items.len and
                self.read_buf.items.len < max_header_bytes + init_read_cap)
                self.read_buf.resize(
                    allocator,
                    @min(self.read_buf.items.len * 2, max_header_bytes + init_read_cap),
                ) catch @panic("out of memory");
            if (self.read_len < self.read_buf.items.len) {
                const r = nbRecv(self.sock, self.read_buf.items[self.read_len..]);
                if (r.status == .ok and r.n > 0) {
                    self.read_len += r.n;
                    did_work = true;
                } else if (r.status == .err and self.read_pos == self.read_len) {
                    self.closeSocket();
                    return did_work;
                }
            }
        }
        var steps: usize = 0;
        while (!self.closed and pending == null and steps < max_pipeline_batch) : (steps += 1) {
            const ok = switch (self.state) {
                .read_head => self.parseAndAdvanceHead(),
                .read_fixed_body => self.stepFixedBody(),
                .read_chunked_body => self.stepChunkedBody(),
                .awaiting_res, .closing => false,
            };
            if (ok) did_work = true else break;
        }
        if (!self.closed and self.state == .read_head and self.read_pos < self.read_len) {
            self.srv.has_ready_pipeline = true;
        }
        if (!self.closed and self.read_pos == self.read_len) {
            self.read_pos, self.read_len = .{ 0, 0 };
        }
        return did_work;
    }
};
