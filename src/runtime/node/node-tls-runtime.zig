// Native node:tls runtime polling, root certs, and public API (TlsRuntime, NodeTls).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BinaryViews = _zls.BinaryViews;
const BufferBuiltin = _zls.BufferBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const NetEventList = _zls.NetEventList;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const RtHelpers = _zls.RtHelpers;
const TlsSocketObj = _zls.TlsSocketObj;
const TlsStream = _zls.TlsStream;
const V = _zls.V;
const addrPort = _zls.addrPort;
const boolean = _zls.boolean;
const fail = _zls.fail;
const formatIp = _zls.formatIp;
const isIPv4Str = _zls.isIPv4Str;
const isIPv6Str = _zls.isIPv6Str;
const makeNetErr = _zls.makeNetErr;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const TlsRuntime = struct {
    const work_alloc = std.heap.smp_allocator;
    var active_sockets: std.ArrayList(*Collection) = .empty;
    var all_sockets: std.ArrayList(*TlsSocketObj) = .empty;
    const WinEnv = if (@import("builtin").os.tag == .windows) struct {
        extern "kernel32" fn GetEnvironmentVariableA(n: [*:0]const u8, b: [*]u8, s: u32) callconv(.winapi) u32;
    } else struct {};
    var bundle_mutex: std.Io.Mutex = .init;
    var cached_bundle: std.crypto.Certificate.Bundle = .empty;
    var cached_bundle_lock: std.Io.RwLock = .init;
    var cached_bundle_loaded: bool = false;
    var cached_roots: std.ArrayList([]u8) = .empty;
    var cached_roots_pem: []u8 = &.{};
    var cached_roots_loaded: bool = false;

    fn hasActive() bool {
        return active_sockets.items.len > 0;
    }

    fn addActive(col: *Collection) void {
        if (std.mem.indexOfScalar(*Collection, active_sockets.items, col) == null) {
            active_sockets.append(allocator, col.read().asCol()) catch @panic("out of memory");
        }
    }

    fn readEnvCaPath(key: [*:0]const u8, buf: *[4096]u8) ?[]const u8 {
        if (comptime @import("builtin").os.tag == .windows) {
            const n = WinEnv.GetEnvironmentVariableA(key, buf, buf.len);
            if (n == 0 or n >= buf.len) return null;
            return buf[0..n];
        } else if (comptime @import("builtin").link_libc) {
            const ptr = std.c.getenv(key) orelse return null;
            return std.mem.span(ptr);
        } else return null;
    }

    fn appendEnvCaFile(bundle: *std.crypto.Certificate.Bundle, key: [*:0]const u8, now_sec: i64) void {
        var pbuf: [4096]u8 = undefined;
        const p = readEnvCaPath(key, &pbuf) orelse return;
        if (p.len == 0) return;
        const data = std.Io.Dir.cwd().readFileAlloc(
            global_io,
            p,
            work_alloc,
            .limited(8 * 1024 * 1024),
        ) catch return;
        defer work_alloc.free(data);
        TlsStream.addPemToBundle(bundle, data, now_sec) catch {};
    }

    fn ensureRootBundleLocked() void {
        if (cached_bundle_loaded) return;
        cached_bundle_loaded = true;
        const now = std.Io.Clock.real.now(global_io);
        cached_bundle.rescan(work_alloc, global_io, now) catch {};
        const now_sec = now.toSeconds();
        appendEnvCaFile(&cached_bundle, "SSL_CERT_FILE", now_sec);
        appendEnvCaFile(&cached_bundle, "NODE_EXTRA_CA_CERTS", now_sec);
    }

    fn ensureRootBundle() void {
        bundle_mutex.lockUncancelable(global_io);
        defer bundle_mutex.unlock(global_io);
        ensureRootBundleLocked();
    }

    fn ensureRootCerts() void {
        bundle_mutex.lockUncancelable(global_io);
        defer bundle_mutex.unlock(global_io);
        if (cached_roots_loaded) return;
        cached_roots_loaded = true;
        ensureRootBundleLocked();
        var pem_all: std.ArrayList(u8) = .empty;
        defer pem_all.deinit(work_alloc);
        var it = cached_bundle.map.valueIterator();
        while (it.next()) |idx_ptr| {
            const idx = idx_ptr.*;
            if (idx >= cached_bundle.bytes.items.len) continue;
            const elem = std.crypto.Certificate.der.Element.parse(
                cached_bundle.bytes.items,
                idx,
            ) catch continue;
            if (elem.slice.end > cached_bundle.bytes.items.len or elem.slice.end <= idx) continue;
            const der = cached_bundle.bytes.items[idx..elem.slice.end];
            const pem = NodeCryptoAsym.encodePem("CERTIFICATE", der);
            cached_roots.append(allocator, pem) catch @panic("out of memory");
            pem_all.appendSlice(work_alloc, pem) catch @panic("out of memory");
        }
        if (pem_all.items.len > 0) {
            cached_roots_pem = pem_all.toOwnedSlice(work_alloc) catch @panic("out of memory");
        }
    }

    fn rootCertsPem() []const u8 {
        ensureRootCerts();
        return cached_roots_pem;
    }

    fn finishSocketClose(sock_col: *Collection, sock: *TlsSocketObj) void {
        sock.stop();
        sock.markClosed();
        if (!sock.pending_err.isUndef()) {
            const ev = sock.pending_err;
            sock.pending_err = .undef;
            sock.f.had_err = true;

            if (pending != null) {
                ev.drop();
            } else if (sock.listeners[4].items.items.len == 0) {
                pending = ev;
            } else {
                defer ev.drop();
                sock.listeners[4].emit(&.{ev});
            }
        }

        if (pending == null) sock.listeners[3].emit(&.{boolean(sock.f.had_err)});
        sock.clearListeners();
        if (std.mem.indexOfScalar(*Collection, active_sockets.items, sock_col)) |i| {
            active_sockets.orderedRemove(i).drop();
        }
    }

    fn pollSocket(sock_col: *Collection) bool {
        const sock = sock_col.data.tls_socket.?;
        var did = false;
        if (sock.connect_ok.swap(false, .acq_rel) and !sock.f.destroyed) {
            sock.f.connecting = false;
            sock.f.readable = true;
            sock.f.writable = !sock.f.write_ended;
            sock.f.authorized = sock.handshake_authorized;
            sock.listeners[5].emit(&.{});

            if (pending == null and !sock.f.destroyed) sock.listeners[0].emit(&.{});
            did = true;
        }

        sock.ev_mutex.lockUncancelable(global_io);
        var chunks = sock.in_chunks;
        sock.in_chunks = .empty;
        sock.ev_mutex.unlock(global_io);
        defer chunks.deinit(work_alloc);
        for (chunks.items) |c| {
            defer work_alloc.free(c);
            if (pending == null and !sock.f.destroyed) {
                sock.bytes_read += c.len;
                sock.buffered_in.append(allocator, allocator.dupe(u8, c) catch @panic("out of memory")) catch
                    @panic("out of memory");
                sock.flushBuffered();
                did = true;
            }
        }

        if (!sock.reader_done.load(.acquire)) return did;
        if (sock.err_code) |code| {
            if (sock.err_is_auth and sock.auth_err.len == 0) {
                sock.auth_err = RtHelpers.dupeBytes(allocator, code);
            }

            if (pending == null and sock.pending_err.isUndef()) {
                sock.pending_err = makeNetErr(code, sock.err_syscall, sock.err_msg);
            }
        } else {
            if (sock.eof and !sock.f.end_emitted and !sock.f.destroyed) {
                sock.f.readable = false;
                sock.f.end_emitted = true;
                if (pending == null) sock.flushBuffered();
                if (pending == null) sock.listeners[2].emit(&.{});
                did = true;
            }

            if (sock.tls) |ts| {
                if (!sock.f.write_ended) ts.endWrite();
            }
        }

        finishSocketClose(sock_col, sock);
        return true;
    }

    fn poll() bool {
        if (active_sockets.items.len == 0) return false;
        var snap: std.ArrayList(*Collection) = .empty;
        defer snap.deinit(allocator);
        defer for (snap.items) |c| c.drop();
        for (active_sockets.items) |c| {
            snap.append(allocator, c.read().asCol()) catch @panic("out of memory");
        }
        var did = false;
        for (snap.items) |c| if (pending == null and pollSocket(c)) {
            did = true;
        };
        return did;
    }

    fn cleanup() void {
        var list = active_sockets;
        active_sockets = .empty;
        for (list.items) |col| {
            col.data.tls_socket.?.stop();
            col.data.tls_socket.?.clearListeners();
            col.drop();
        }
        list.deinit(allocator);
        while (all_sockets.pop()) |s| s.clearListeners();
        all_sockets.clearAndFree(allocator);
        bundle_mutex.lockUncancelable(global_io);
        for (cached_roots.items) |pem| allocator.free(pem);
        cached_roots.clearAndFree(allocator);
        RtHelpers.freeBytes(work_alloc, cached_roots_pem);
        cached_roots_pem = &.{};
        cached_roots_loaded = false;
        cached_bundle.deinit(work_alloc);
        cached_bundle = .empty;
        cached_bundle_loaded = false;
        bundle_mutex.unlock(global_io);
    }
};

pub const NodeTls = struct {
    const eq = std.mem.eql;

    const ConnectSpec = struct {
        port: ?u16 = null,
        host: []const u8 = "localhost",
        servername: ?[]const u8 = null,
        reject_unauth: bool = true,
        has_ca: bool = false,
        ca_pem: []u8 = &.{},
        cb: ?V = null,
    };

    fn appendCaItem(out: *std.ArrayList(u8), v: V) bool {
        const bytes: []const u8 =
            if (v.isStr()) v.asStr().bytes else BinaryViews.extractBytes(v) orelse {
                _ = RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options.ca\" property must be a string, Buffer, TypedArray, or Array",
                );
                return false;
            };
        if (out.items.len > 0) {
            out.append(TlsSocketObj.work_alloc, '\n') catch @panic("out of memory");
        }
        out.appendSlice(TlsSocketObj.work_alloc, bytes) catch @panic("out of memory");
        return true;
    }

    fn parseOptionsObj(spec: *ConnectSpec, obj: *Collection) bool {
        if (obj.lookup("port")) |ps| {
            if (!ps.*.isUndef() and !ps.*.isNil()) {
                spec.port = RtHelpers.parsePortOrThrow(ps.*) orelse return false;
            }
        }
        if (obj.lookup("host")) |hs| {
            if (hs.*.isStr() and hs.asStr().bytes.len > 0) {
                spec.host = hs.asStr().bytes;
            }
        }
        if (obj.lookup("servername")) |ss| {
            if (ss.*.isStr()) {
                spec.servername = ss.asStr().bytes;
            }
        }
        if (obj.lookup("rejectUnauthorized")) |rs| {
            if (!rs.*.isUndef()) {
                spec.reject_unauth = rs.truthy();
            }
        }
        const cs = obj.lookup("ca") orelse return true;
        if (cs.*.isUndef() or cs.*.isNil()) return true;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(TlsSocketObj.work_alloc);
        if (cs.*.isCol() and cs.asCol().kind == .array) {
            for (cs.asCol().items) |it| {
                if (!appendCaItem(&out, it)) return false;
            }
        } else if (!appendCaItem(&out, cs.*)) return false;
        RtHelpers.freeBytes(TlsSocketObj.work_alloc, spec.ca_pem);
        spec.has_ca = true;
        spec.ca_pem =
            if (out.items.len == 0)
                &.{}
            else
                out.toOwnedSlice(TlsSocketObj.work_alloc) catch
                    @panic("out of memory");
        return true;
    }

    fn parseConnectArgs(args: []const V) ?ConnectSpec {
        var spec = ConnectSpec{};
        var ok = true;
        const a0 = Builtins.arg(args, 0);
        if (a0.isCol() and a0.asCol().kind == .object) {
            ok = parseOptionsObj(&spec, a0.asCol());
            if (ok and Builtins.arg(args, 1).isCall()) spec.cb = args[1];
        } else if (!a0.isUndef() and !a0.isNil() and !a0.isCall()) {
            spec.port = RtHelpers.parsePortOrThrow(a0) orelse return null;
            for (args[1..]) |av| if (av.isCall() and spec.cb == null) {
                spec.cb = av;
            } else if (av.isStr() and av.asStr().bytes.len > 0) {
                spec.host = av.asStr().bytes;
            } else if (av.isCol() and av.asCol().kind == .object and !parseOptionsObj(&spec, av.asCol())) {
                ok = false;
                break;
            };
        }
        if (ok and spec.port != null) return spec;
        RtHelpers.freeBytes(TlsSocketObj.work_alloc, spec.ca_pem);
        if (ok) {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_SOCKET_BAD_PORT",
                "Port should be >= 0 and < 65536",
            );
        }
        return null;
    }

    fn connect(args: []const V) V {
        if (!use_arc) fail("node:tls requires ARC");
        defer Builtins.release(args);
        const spec = parseConnectArgs(args) orelse return .undef;
        const sni = spec.servername orelse
            if (!isIPv4Str(spec.host) and !isIPv6Str(spec.host)) spec.host else "";
        const sock = allocator.create(TlsSocketObj) catch @panic("out of memory");
        sock.* = .{
            .f = .{ .reject_unauth = spec.reject_unauth, .has_ca = spec.has_ca, .connecting = true },
            .target_host = RtHelpers.dupeBytes(TlsSocketObj.work_alloc, spec.host),
            .target_port = spec.port.?,
            .servername = RtHelpers.dupeBytes(TlsSocketObj.work_alloc, sni),
            .ca_pem = spec.ca_pem,
        };
        TlsRuntime.all_sockets.append(allocator, sock) catch @panic("out of memory");
        if (spec.cb) |f| sock.listeners[0].add(f, true);
        const sock_v = Collection.makeTlsSocket(sock);
        TlsRuntime.addActive(sock_v.asCol());
        sock.worker_thread = std.Thread.spawn(.{}, TlsSocketObj.workerRun, .{sock}) catch
            @panic("thread spawn failed");
        return sock_v;
    }

    fn rootCertificates(args: []const V) V {
        defer Builtins.release(args);
        TlsRuntime.ensureRootCerts();
        const items = allocator.alloc(V, TlsRuntime.cached_roots.items.len) catch @panic("out of memory");
        defer allocator.free(items);
        for (TlsRuntime.cached_roots.items, 0..) |pem, i| items[i] = RtHelpers.makeStr(pem);
        return Collection.make(true, items);
    }

    fn defaultMinVersion(args: []const V) V {
        defer Builtins.release(args);
        return str("TLSv1.2");
    }

    fn defaultMaxVersion(args: []const V) V {
        defer Builtins.release(args);
        return str("TLSv1.3");
    }

    fn socketGetProperty(sock: *const TlsSocketObj, name: []const u8) V {
        var buf: [64]u8 = undefined;
        const ok = !sock.f.connecting;
        if (eq(u8, name, "encrypted")) return boolean(true);
        if (eq(u8, name, "authorized")) return boolean(sock.f.authorized);
        if (eq(u8, name, "authorizationError")) {
            if (sock.auth_err.len > 0) return RtHelpers.makeStr(sock.auth_err);
            return .nil;
        }
        if (eq(u8, name, "readyState")) return str(sock.readyStateStr());
        if (eq(u8, name, "remoteAddress")) {
            if (ok and sock.remote_addr != null) return RtHelpers.makeStr(formatIp(sock.remote_addr.?, &buf));
            return .undef;
        }
        if (eq(u8, name, "remotePort")) {
            if (ok and sock.remote_addr != null) return num(@floatFromInt(addrPort(sock.remote_addr.?)));
            return .undef;
        }
        if (eq(u8, name, "destroyed")) return boolean(sock.f.destroyed);
        if (eq(u8, name, "bytesRead")) return num(@floatFromInt(sock.bytes_read));
        if (eq(u8, name, "bytesWritten")) return num(@floatFromInt(sock.bytes_written));
        const methods = [_][]const u8{
            "write",          "end",                "destroy",
            "setEncoding",    "getProtocol",        "on",
            "once",           "off",                "addListener",
            "removeListener", "removeAllListeners",
        };
        for (methods) |m| {
            if (eq(u8, name, m)) fail("tls.TLSSocket methods require direct calls");
        }
        return .undef;
    }

    fn socketWriteEnd(base: V, args: []const V, comptime is_end: bool) V {
        const sock = base.asCol().data.tls_socket.?;
        if (sock.f.write_ended or sock.f.destroyed) {
            if (is_end) return base.read();
            return RtHelpers.throwCodeError("Error", "ERR_STREAM_WRITE_AFTER_END", "write after end");
        }
        const w = RtHelpers.parseWriteArgs(args, is_end);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (BinaryViews.extractBytes(w.chunk)) |raw| buf.appendSlice(allocator, raw) catch
            @panic("out of memory") else if (!RtHelpers.appendChunk(&buf, w.chunk, w.enc)) return .undef;
        sock.bytes_written += buf.items.len;
        if (is_end) {
            sock.f.write_ended = true;
            sock.f.writable = false;
        }
        sock.io_mutex.lockUncancelable(global_io);
        if (!sock.connected) {
            if (buf.items.len > 0) {
                sock.out_queue.appendSlice(TlsSocketObj.work_alloc, buf.items) catch @panic("out of memory");
            }
            if (is_end) sock.pending_end = true;
        } else if (sock.tls) |ts| {
            if (!sock.stopping.load(.acquire)) {}
            if (buf.items.len > 0) ts.writeAll(buf.items) catch |err| {
                sock.setError("write", err);
                sock.stopping.store(true, .release);
                ts.shutdownSocket();
            };
            if (is_end) ts.endWrite();
        }
        sock.io_mutex.unlock(global_io);
        if (w.cb) |cb| RtHelpers.scheduleCallback(cb, null);
        if (is_end) {
            return base.read();
        } else {
            return boolean(true);
        }
    }

    fn socketMethod(comptime name: []const u8, base: V, args: []const V) V {
        const sock = base.asCol().data.tls_socket.?;
        if (comptime eq(u8, name, "write") or eq(u8, name, "end")) {
            return socketWriteEnd(base, args, comptime eq(u8, name, "end"));
        }
        if (comptime eq(u8, name, "destroy")) {
            if (sock.f.destroyed) return base.read();
            sock.markClosed();
            const ea = Builtins.arg(args, 0);
            if (!ea.isUndef() and !ea.isNil()) sock.pending_err.replace(ea.read());
            sock.requestStop();
            TlsRuntime.addActive(base.asCol());
            return base.read();
        }
        if (comptime eq(u8, name, "setEncoding")) {
            const a0 = Builtins.arg(args, 0);
            sock.encoding =
                if (a0.isUndef() or a0.isNil())
                    null
                else
                    BufferBuiltin.parseEncoding(a0) orelse
                        return Flow.throwError("TypeError", "Unknown encoding");
            return base.read();
        }
        if (comptime eq(u8, name, "getProtocol")) {
            if (!sock.f.destroyed and sock.protocol_name != null) return str(sock.protocol_name.?);
            return .nil;
        }
        if (comptime eq(u8, name, "removeAllListeners")) {
            const a0 = Builtins.arg(args, 0);
            if (a0.isUndef() or
                a0.isNil())
            {
                NetEventList.clearAll(&sock.listeners);
            } else if (a0.isStr()) {
                for (TlsSocketObj.ev_names, 0..) |nm, i| {
                    if (eq(u8, a0.asStr().bytes, nm)) sock.listeners[i].clear();
                }
            }
            return base.read();
        }
        if (comptime eq(u8, name, "on") or
            eq(u8, name, "addListener") or
            eq(u8, name, "once") or
            eq(u8, name, "off") or
            eq(u8, name, "removeListener"))
        {
            const op = comptime if (eq(u8, name, "addListener")) "on" else name;
            const out = NetEventList.applyMethod(op, base, args, &TlsSocketObj.ev_names, &sock.listeners);
            if (pending == null and
                (comptime eq(u8, op, "on") or eq(u8, op, "once")) and
                eq(u8, args[0].asStr().bytes, "data"))
            {
                sock.flushBuffered();
            }
            return out;
        }
        fail("unsupported tls.TLSSocket method");
    }
};
// @jex-rt:end
