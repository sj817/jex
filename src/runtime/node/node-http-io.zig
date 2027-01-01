// Native node:http non-blocking socket IO and Conn core (HttpNbIo).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const EventLoop = _zls.EventLoop;
const HttpNbIoProto = _zls.HttpNbIoProto;
const HttpServer = _zls.HttpServer;
const HttpSwar = _zls.HttpSwar;
const HttpSys = _zls.HttpSys;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const HttpHdrSpan = struct { name_off: u32, name_len: u32, val_off: u32, val_len: u32 };
pub const HttpNbConn = HttpNbIo.Conn;

pub const HttpNbIo = struct {
    const Sock = HttpSys.Sock;
    const invalid_sock: Sock = HttpSys.invalid_sock;
    const max_header_bytes: usize = 64 * 1024;
    const max_body_bytes: usize = 64 * 1024 * 1024;
    const init_read_cap: usize = 16 * 1024;
    const max_idle_out_cap: usize = 64 * 1024;
    const max_accept_batch: usize = 64;
    const max_pipeline_batch: usize = 32;
    const PollFd = HttpSys.PollFd;
    const ev_in: i16 = HttpSys.ev_in;
    const ev_out: i16 = HttpSys.ev_out;
    const ev_err_hup: i16 = HttpSys.ev_err_hup;
    const IoRet = HttpSys.IoRet;

    const ensureWakePair = HttpSys.ensureWakePair;
    const getWakeRx = HttpSys.getWakeRx;
    const beginPollWait = HttpSys.beginPollWait;
    const endPollWait = HttpSys.endPollWait;
    const drainWake = HttpSys.drainWake;
    const wakePoll = HttpSys.wakePoll;
    const cleanup = HttpSys.cleanup;
    const setNonBlockAndNoDelay = HttpSys.setNonBlockAndNoDelay;
    const nbListen = HttpSys.nbListen;
    const nbAccept = HttpSys.nbAccept;
    const nbRecv = HttpSys.nbRecv;
    const nbSend = HttpSys.nbSend;
    const nbSend2 = HttpSys.nbSend2;
    const nbShutdownBoth = HttpSys.nbShutdownBoth;
    const nbClose = HttpSys.nbClose;
    const nbPoll = HttpSys.nbPoll;

    fn hasConnToken(value: []const u8, comptime token: []const u8) bool {
        if (HttpSwar.eqlLower(value, token)) return true;
        var it = std.mem.splitScalar(u8, value, ',');
        while (it.next()) |part| if (HttpSwar.eqlLower(std.mem.trim(u8, part, " \t"), token)) return true;
        return false;
    }

    fn writeDec(buf: *[24]u8, val: usize) []const u8 {
        var v, var i: usize = .{ val, buf.len };
        if (v == 0) {
            buf[i - 1] = '0';
            return buf[i - 1 ..];
        }
        while (v > 0) : (v /= 10) {
            i -= 1;
            buf[i] = '0' + @as(u8, @intCast(v % 10));
        }
        return buf[i..];
    }

    fn writeHex(buf: *[20]u8, val: usize) []const u8 {
        var v, var i: usize = .{ val, buf.len };
        if (v == 0) {
            buf[i - 1] = '0';
            return buf[i - 1 ..];
        }
        while (v > 0) : (v >>= 4) {
            i -= 1;
            buf[i] = "0123456789abcdef"[v & 0xf];
        }
        return buf[i..];
    }

    fn appendBuf(
        list: *std.ArrayList(u8),
        stack: []u8,
        stack_len: *usize,
        heap: *bool,
        data: []const u8,
    ) void {
        if (!heap.*) {
            if (stack_len.* + data.len <= stack.len) {
                @memcpy(stack[stack_len.*..][0..data.len], data);
                stack_len.* += data.len;
                return;
            }
            list.appendSlice(allocator, stack[0..stack_len.*]) catch @panic("out of memory");
            heap.* = true;
        }
        list.appendSlice(allocator, data) catch @panic("out of memory");
    }
    const Conn = struct {
        const State = enum { read_head, read_fixed_body, read_chunked_body, awaiting_res, closing };
        srv: *HttpServer,
        sock: Sock = invalid_sock,
        refs: u32 = 1,
        state: State = .read_head,
        closed: bool = false,
        close_after_drain: bool = false,
        sent_fin: bool = false,
        fin_ns: i96 = 0,
        in_dispatch: bool = false,
        client_keep_alive: bool = true,
        pending_keep_alive: bool = true,
        req_is_http11: bool = true,
        req_is_head: bool = false,
        cur_no_body: bool = false,
        is_http10: bool = false,
        read_buf: std.ArrayList(u8) = .empty,
        read_pos: usize = 0,
        read_len: usize = 0,
        pending_head: std.ArrayList(u8) = .empty,
        hdr_spans: std.ArrayList(HttpHdrSpan) = .empty,
        method_len: u32 = 0,
        url_off: u32 = 0,
        url_len: u32 = 0,
        body_need: usize = 0,
        body_buf: std.ArrayList(u8) = .empty,
        chunk_state: u8 = 0,
        chunk_rem: usize = 0,
        out_buf: std.ArrayList(u8) = .empty,
        out_pos: usize = 0,

        fn retain(self: *Conn) void {
            self.refs += 1;
        }

        fn release(self: *Conn) void {
            self.refs -= 1;
            if (self.refs != 0) return;
            inline for (.{
                &self.read_buf,
                &self.pending_head,
                &self.body_buf,
                &self.out_buf,
            }) |l| l.deinit(allocator);
            self.hdr_spans.deinit(allocator);
            allocator.destroy(self);
        }

        fn outLen(self: *const Conn) usize {
            return self.out_buf.items.len - self.out_pos;
        }

        fn isIdle(self: *const Conn) bool {
            return self.outLen() == 0 and
                (self.sent_fin or (self.state == .read_head and self.read_pos == self.read_len));
        }

        fn drainAndClose(self: *Conn) void {
            var dbuf: [512]u8 = undefined;
            if (self.sock != invalid_sock) while (nbRecv(self.sock, &dbuf).n > 0) {};
            self.closeSocket();
        }

        fn closeSocket(self: *Conn) void {
            if (self.closed) return;
            self.closed, self.state = .{ true, .closing };
            if (self.sock != invalid_sock) {
                nbShutdownBoth(self.sock);
                nbClose(self.sock);
                self.sock = invalid_sock;
            }
            if (std.mem.indexOfScalar(*Conn, self.srv.conns.items, self)) |i|
                _ = self.srv.conns.swapRemove(i);
            self.release();
        }

        fn finishGracefulClose(self: *Conn) void {
            if (self.closed) return;
            if (!self.sent_fin and self.sock != invalid_sock) {
                self.sent_fin, self.state, self.fin_ns = .{ true, .closing, EventLoop.monotonicNs() };
                nbShutdownBoth(self.sock);
                if (!self.srv.stopping) return;
            }
            self.drainAndClose();
        }

        fn abortResponse(self: *Conn) void {
            self.closeSocket();
        }

        fn enqueueOut(self: *Conn, data: []const u8) void {
            if (data.len == 0 or self.closed) return;
            if (self.outLen() == 0) {
                const r = nbSend(self.sock, data);
                if (r.status == .err) return self.closeSocket();
                if (r.n >= data.len) return;
                self.out_buf.appendSlice(allocator, data[r.n..]) catch @panic("out of memory");
            } else self.out_buf.appendSlice(allocator, data) catch @panic("out of memory");
        }

        fn sendPair(self: *Conn, a: []const u8, b: []const u8) void {
            if (self.closed) return;
            if (self.outLen() > 0) {
                self.out_buf.appendSlice(allocator, a) catch @panic("out of memory");
                self.out_buf.appendSlice(allocator, b) catch @panic("out of memory");
                return;
            }
            if (a.len + b.len <= 16384) {
                var stack: [16384]u8 = undefined;
                @memcpy(stack[0..a.len], a);
                @memcpy(stack[a.len..][0..b.len], b);
                return self.enqueueOut(stack[0 .. a.len + b.len]);
            }
            const r = nbSend2(self.sock, a, b);
            if (r.status == .err) return self.closeSocket();
            if (r.n >= a.len + b.len) return;
            if (r.n < a.len) {
                self.out_buf.appendSlice(allocator, a[r.n..]) catch @panic("out of memory");
                self.out_buf.appendSlice(allocator, b) catch @panic("out of memory");
            } else self.out_buf.appendSlice(allocator, b[r.n - a.len ..]) catch @panic("out of memory");
        }

        fn sendChunked(self: *Conn, data: []const u8, final: bool) void {
            if (data.len > 0) {
                var hbuf: [20]u8 = undefined;
                self.enqueueOut(writeHex(&hbuf, data.len));
                self.enqueueOut("\r\n");
                self.enqueueOut(data);
                self.enqueueOut("\r\n");
            }
            if (final) self.enqueueOut("0\r\n\r\n");
        }

        fn flushOut(self: *Conn) void {
            while (!self.closed and self.outLen() > 0) {
                const r = nbSend(self.sock, self.out_buf.items[self.out_pos..]);
                if (r.status == .would_block) return;
                if (r.status == .err or r.n == 0) return self.closeSocket();
                self.out_pos += r.n;
            }
            if (self.closed) return;
            self.out_pos = 0;
            if (self.out_buf.capacity > max_idle_out_cap) {
                self.out_buf.deinit(allocator);
                self.out_buf = .empty;
            } else self.out_buf.clearRetainingCapacity();
            if (self.close_after_drain) self.finishGracefulClose();
        }

        fn onResponseComplete(self: *Conn, keep_alive: bool) void {
            if (self.closed) return;
            if (!keep_alive or self.srv.stopping) {
                if (self.outLen() > 0) {
                    self.close_after_drain, self.state = .{ true, .closing };
                } else self.finishGracefulClose();
                return;
            }
            self.state = .read_head;
            if (!self.in_dispatch and self.read_pos < self.read_len) self.srv.has_ready_pipeline = true;
        }

        const writeHeadAndChunk = HttpNbIoProto.writeHeadAndChunk;
        const writeMoreChunk = HttpNbIoProto.writeMoreChunk;
        const parseAndAdvanceHead = HttpNbIoProto.parseAndAdvanceHead;
        const stepFixedBody = HttpNbIoProto.stepFixedBody;
        const stepChunkedBody = HttpNbIoProto.stepChunkedBody;
        const pumpRead = HttpNbIoProto.pumpRead;
    };
};
