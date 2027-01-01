// Event loop wake signaling, network polling, and main loop runner.
// @jex-rt:begin
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncLocalRuntime = _zls.AsyncLocalRuntime;
const BroadcastRuntime = _zls.BroadcastRuntime;
const Builtins = _zls.Builtins;
const ChildProcessRuntime = _zls.ChildProcessRuntime;
const DgramRuntime = _zls.DgramRuntime;
const DnsRecordRuntime = _zls.DnsRecordRuntime;
const DnsRuntime = _zls.DnsRuntime;
const EventLoop = _zls.EventLoop;
const FetchRuntime = _zls.FetchRuntime;
const Flow = _zls.Flow;
const HttpClientRuntime = _zls.HttpClientRuntime;
const HttpNbIo = _zls.HttpNbIo;
const HttpServerRuntime = _zls.HttpServerRuntime;
const IoPool = _zls.IoPool;
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const Microtasks = _zls.Microtasks;
const NetRuntime = _zls.NetRuntime;
const NodeCpIpc = _zls.NodeCpIpc;
const NodeHttp2 = _zls.NodeHttp2;
const NodeHttpsServer = _zls.NodeHttpsServer;
const NodeTlsServer = _zls.NodeTlsServer;
const ProcessEvents = _zls.ProcessEvents;
const ProcessExtra = _zls.ProcessExtra;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const TestRuntime = _zls.TestRuntime;
const TimerHandles = _zls.TimerHandles;
const TlsRuntime = _zls.TlsRuntime;
const V = _zls.V;
const WebSocketRuntime = _zls.WebSocketRuntime;
const WebStreamRuntime = _zls.WebStreamRuntime;
const WorkerBuiltin = _zls.WorkerBuiltin;
const fail = _zls.fail;
const num = _zls.num;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
var pending: ?V = null;
var process_exiting: bool = false;
// @jex-zls:end
pub const EventLoopPoll = struct {
    var wake_state: std.atomic.Value(u32) = .init(0);

    fn wake() void {
        if (wake_state.swap(2, .seq_cst) == 1) global_io.futexWake(u32, &wake_state.raw, 1);
        if (comptime feat.http_node) HttpNbIo.wakePoll();
    }

    fn hasFastWakeIo() bool {
        if (comptime feat.http_node) {
            if (HttpClientRuntime.hasActive()) return true;
        }

        if (comptime feat.fetch) {
            if (FetchRuntime.hasActive()) return true;
        }

        if (comptime feat.net) {
            if (NetRuntime.hasActive() or DgramRuntime.hasActive()) return true;
        }

        return false;
    }

    fn waitForWork(max_ns: i64, allow_spin: bool) void {
        var wait_ns = max_ns;
        if (wait_ns <= 0) return;
        if (allow_spin) {
            const spin_ns: i96 = @min(@as(i96, wait_ns), 120 * std.time.ns_per_us);
            const deadline = EventLoop.monotonicNs() + spin_ns;
            while (true) {
                for (0..64) |_| {
                    if (wake_state.load(.acquire) == 2) {
                        _ = wake_state.swap(0, .seq_cst);
                        return;
                    }

                    std.atomic.spinLoopHint();
                }

                const now = EventLoop.monotonicNs();
                if (now >= deadline) {
                    const rem = @as(i96, wait_ns) - (spin_ns + (now - deadline));
                    if (rem <= 0) return;
                    wait_ns = @intCast(rem);
                    break;
                }
            }
        }

        if (wake_state.cmpxchgStrong(0, 1, .seq_cst, .acquire) != null) {
            _ = wake_state.swap(0, .seq_cst);
            return;
        }

        const timeout: std.Io.Timeout = .{
            .duration = .{ .raw = .fromNanoseconds(wait_ns), .clock = .awake },
        };
        global_io.futexWaitTimeout(u32, &wake_state.raw, 1, timeout) catch {};
        _ = wake_state.swap(0, .seq_cst);
    }

    fn hasUnwakedPollWork() bool {
        if (comptime feat.http_node and feat.tls and feat.mbedtls) {
            if (NodeHttpsServer.hasPending()) return true;
        }

        if (comptime feat.streams) {
            if (StreamRuntime.hasActive() or WebStreamRuntime.hasActive()) {
                return true;
            }
        }

        if (comptime feat.ws) {
            if (WebSocketRuntime.hasActive()) return true;
        }

        if (comptime feat.mc) {
            if (MessageChannelRuntime.hasActive() or BroadcastRuntime.hasActive()) {
                return true;
            }
        }

        if (comptime feat.tls) {
            const tls_srv = if (comptime feat.mbedtls)
                NodeTlsServer.hasPending()
            else
                false;
            if (TlsRuntime.hasActive() or tls_srv) {
                return true;
            }
        }

        if (comptime feat.test_rt) {
            if (TestRuntime.hasActive()) return true;
        }

        return false;
    }

    fn hasPollingNetworkWork() bool {
        if (hasUnwakedPollWork()) return true;
        if (comptime feat.child_proc) {
            if (ChildProcessRuntime.hasActive()) return true;
        }

        if (comptime feat.cp_ipc) {
            if (NodeCpIpc.hasPending()) return true;
        }

        if (comptime feat.net) {
            if (NetRuntime.hasActive() or DgramRuntime.hasActive() or
                DnsRuntime.hasActive() or DnsRecordRuntime.hasActive())
            {
                return true;
            }
        }

        if (comptime feat.mc) {
            if (WorkerBuiltin.hasActive()) return true;
        }

        if (comptime feat.http2) {
            if (NodeHttp2.hasPending()) return true;
        }

        if (comptime feat.fs_core or feat.fs_async or feat.zlib) {
            if (IoPool.hasActive()) return true;
        }

        return false;
    }

    fn hasNetworkWork() bool {
        if (RtHelpers.hasPendingCalls()) return true;
        if (comptime feat.fetch) {
            if (FetchRuntime.hasActive()) return true;
        }

        if (comptime feat.http_node) {
            if (HttpServerRuntime.hasActive() or HttpClientRuntime.hasActive()) {
                return true;
            }
        }

        return hasPollingNetworkWork();
    }

    fn pollNetwork() bool {
        if (process_exiting) return false;
        var did = RtHelpers.drainPendingCalls();
        if (comptime feat.fetch) {
            did = (!process_exiting and pending == null and FetchRuntime.poll()) or did;
        }

        if (comptime feat.http_node) {
            if (!process_exiting and pending == null and HttpServerRuntime.poll()) {
                did = true;
            }

            if (!process_exiting and pending == null and HttpClientRuntime.poll()) {
                did = true;
            }

            if (comptime feat.tls and feat.mbedtls) {
                did = (!process_exiting and pending == null and NodeHttpsServer.pump()) or did;
            }
        }

        if (comptime feat.child_proc) {
            did = (!process_exiting and pending == null and ChildProcessRuntime.poll()) or did;
        }

        if (comptime feat.cp_ipc) {
            did = (!process_exiting and pending == null and NodeCpIpc.pump()) or did;
        }

        if (comptime feat.streams) {
            if (!process_exiting and pending == null and StreamRuntime.poll()) {
                did = true;
            }

            if (!process_exiting and pending == null and WebStreamRuntime.poll()) {
                did = true;
            }
        }

        if (comptime feat.net) {
            if (!process_exiting and pending == null and NetRuntime.poll()) {
                did = true;
            }

            if (!process_exiting and pending == null and DgramRuntime.poll()) {
                did = true;
            }

            if (!process_exiting and pending == null and DnsRuntime.poll()) {
                did = true;
            }

            if (!process_exiting and pending == null and DnsRecordRuntime.poll()) {
                did = true;
            }
        }

        if (comptime feat.ws) {
            did = (!process_exiting and pending == null and WebSocketRuntime.poll()) or did;
        }

        if (comptime feat.mc) {
            if (!process_exiting and pending == null and WorkerBuiltin.poll()) {
                did = true;
            }

            if (!process_exiting and pending == null and MessageChannelRuntime.poll()) {
                did = true;
            }
        }

        if (comptime feat.tls) {
            if (!process_exiting and pending == null and TlsRuntime.poll()) {
                did = true;
            }

            if (comptime feat.mbedtls) {
                did = (!process_exiting and pending == null and NodeTlsServer.pump()) or did;
            }
        }

        if (comptime feat.http2) {
            did = (!process_exiting and pending == null and NodeHttp2.pump()) or did;
        }

        if (comptime feat.test_rt) {
            did = (!process_exiting and pending == null and TestRuntime.poll()) or did;
        }

        if (comptime feat.fs_core or feat.fs_async or feat.zlib) {
            did = (!process_exiting and pending == null and IoPool.poll()) or did;
        }

        return did;
    }

    fn run() void {
        Microtasks.drainTick();
        var just_did_work = false;
        while (!process_exiting and pending == null) {
            purgeCancelled();
            if (!EventLoop.hasRefedWork()) {
                if (comptime feat.events) {
                    if (ProcessEvents.emitBeforeExit(ProcessExtra.exit_code orelse 0)) {
                        if (process_exiting or pending != null) break;
                        Microtasks.drainTick();
                        purgeCancelled();
                        if (EventLoop.hasRefedWork()) continue;
                    }
                }

                break;
            }

            if (Microtasks.hasPending()) {
                Microtasks.drainTick();
                just_did_work = true;
                continue;
            }

            if (wake_state.load(.monotonic) != 0) _ = wake_state.swap(0, .seq_cst);
            if (pollNetwork()) {
                if (process_exiting or pending != null) break;
                Microtasks.drainTick();
                just_did_work = true;
                continue;
            }

            const ran_timers = EventLoop.runTimersPhase();
            if (process_exiting or pending != null) break;
            const ran_imms = EventLoop.runImmediatesPhase();
            if (process_exiting or pending != null) break;
            purgeCancelled();
            if (ran_timers or ran_imms or Microtasks.hasPending() or
                EventLoop.immediates.items.len > 0 or RtHelpers.hasPendingCalls())
            {
                just_did_work = true;
                continue;
            }

            if ((comptime feat.http_node) and HttpServerRuntime.hasActive()) {
                just_did_work = false;
                const http_act = if (comptime feat.http_node)
                    HttpClientRuntime.hasActive()
                else
                    false;
                const fetch_act = if (comptime feat.fetch)
                    FetchRuntime.hasActive()
                else
                    false;
                const other_io = http_act or fetch_act or hasPollingNetworkWork();
                var cap_ms: i32 = 50;
                if (HttpServerRuntime.hasPendingPipeline()) {
                    cap_ms = 0;
                } else if (hasUnwakedPollWork()) {
                    cap_ms = 5;
                } else if (other_io) {
                    cap_ms = 20;
                }
                if (EventLoop.nextWaitNs()) |wait_ns| {
                    if (wait_ns <= 0) cap_ms = 0 else {
                        const raw_ms = @divTrunc(wait_ns + std.time.ns_per_ms - 1, std.time.ns_per_ms);
                        const t_ms: i32 = @intCast(@min(raw_ms, @as(i96, cap_ms)));
                        cap_ms = t_ms;
                    }
                }

                if (HttpServerRuntime.pollWait(cap_ms)) {
                    if (process_exiting or pending != null) break;
                    Microtasks.drainTick();
                    just_did_work = true;
                    continue;
                }

                continue;
            }

            const allow_spin = just_did_work and hasFastWakeIo();
            just_did_work = false;
            const wait_cap: i96 = if (hasUnwakedPollWork())
                5 * std.time.ns_per_ms
            else if (hasPollingNetworkWork())
                20 * std.time.ns_per_ms
            else
                50 * std.time.ns_per_ms;
            if (EventLoop.nextWaitNs()) |wait_ns| {
                if (wait_ns > 0) waitForWork(@intCast(@min(wait_ns, wait_cap)), allow_spin);
            } else if (hasNetworkWork()) waitForWork(@intCast(wait_cap), allow_spin);
        }

        EventLoop.cleanup();
        Microtasks.finishAndCleanup();
    }

    fn scheduleImmediateRaw(args: []const V, refed: bool) ?u64 {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            _ = Flow.throwError("TypeError", "Callback must be a function");
            return null;
        }

        const id = EventLoop.next_imm_id;
        EventLoop.next_imm_id += 1;
        const extra = if (args.len > 1)
            EventLoop.copyArgs(args[1..])
        else
            EventLoop.copyArgs(&.{});
        const als_ctx = if (comptime feat.als_diag)
            AsyncLocalRuntime.capture()
        else
            null;
        EventLoop.immediates.append(allocator, .{
            .id = id,
            .callback = cb.read(),
            .args = extra,
            .refed = refed,
            .als_ctx = als_ctx,
        }) catch @panic("out of memory");
        return id;
    }

    fn scheduleImmediate(args: []const V) V {
        const id = scheduleImmediateRaw(args, true) orelse return .undef;
        return num(@floatFromInt(id));
    }

    fn scheduleImmediateObj(args: []const V) V {
        const id = scheduleImmediateRaw(args, true) orelse return .undef;
        return TimerHandles.makeImmediateObj(id);
    }

    fn clearImmediateById(id: u64) void {
        for (EventLoop.immediates.items) |*im| if (im.id == id and !im.cancelled) {
            im.cancelled = true;
            return;
        };
    }

    fn clearImmediate(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        if (TimerHandles.extractHandleId(Builtins.arg(args, 0), "\x00imm_id")) |id| {
            clearImmediateById(id);
        }

        return .undef;
    }

    fn setImmediateRef(id: u64, refed: bool) void {
        for (EventLoop.immediates.items) |*im| if (im.id == id) {
            im.refed = refed;
            if (refed) wake();
            return;
        };
    }

    fn purgeCancelled() void {
        var i: usize = 0;
        while (i < EventLoop.immediates.items.len) {
            if (EventLoop.immediates.items[i].cancelled) {
                EventLoop.immediates.orderedRemove(i).deinit();
            } else {
                i += 1;
            }
        }
    }

    fn runImmediatesPhase() bool {
        var did_run = false;
        const count = EventLoop.immediates.items.len;
        var ran: usize = 0;
        while (ran < count and !process_exiting and pending == null) : (ran += 1) {
            const item = EventLoop.immediates.orderedRemove(0);
            if (item.cancelled) {
                item.deinit();
                continue;
            }

            did_run = true;
            const cb = item.callback;
            const call_args = item.args;
            const snap = item.als_ctx;
            defer allocator.free(call_args);
            defer if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(snap);
            {
                const prev_ctx = if (comptime feat.als_diag)
                    AsyncLocalRuntime.enter(snap)
                else
                    null;
                defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.asCall().call(call_args).drop();
            }

            if (process_exiting or pending != null) break;
            Microtasks.drainTick();
        }

        return did_run;
    }
};
// @jex-rt:end
