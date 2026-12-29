// Single-threaded macrotask event loop, timers, immediates and performance.now().
const EventLoop = struct {
    const TimerEntry = struct {
        id: u64,
        callback: V,
        args: []V,
        due_ns: i96,
        interval_ns: i96,
        repeat: bool,
        cancelled: bool = false,
        als_ctx: ?*AsyncCtxSnapshot = null,

        fn deinit(self: TimerEntry) void {
            self.callback.drop();
            Builtins.release(self.args);
            allocator.free(self.args);
            if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(self.als_ctx);
        }
    };

    const ImmediateEntry = struct {
        id: u64,
        callback: V,
        args: []V,
        cancelled: bool = false,
        als_ctx: ?*AsyncCtxSnapshot = null,

        fn deinit(self: ImmediateEntry) void {
            self.callback.drop();
            Builtins.release(self.args);
            allocator.free(self.args);
            if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(self.als_ctx);
        }
    };

    var start_ns: i96 = 0;
    var next_timer_id: u64 = 1;
    var next_imm_id: u64 = 1;
    var timers: std.ArrayList(TimerEntry) = .empty;
    var immediates: std.ArrayList(ImmediateEntry) = .empty;
    // 0 = idle, 1 = waiting in futexWaitTimeout, 2 = wake pending
    var wake_state: std.atomic.Value(u32) = .init(0);

    fn wake() void {
        if (wake_state.swap(2, .seq_cst) == 1) {
            global_io.futexWake(u32, &wake_state.raw, 1);
        }
    }

    fn waitForWork(max_ns: i64) void {
        if (max_ns <= 0) return;
        if (wake_state.cmpxchgStrong(0, 1, .seq_cst, .acquire) != null) {
            _ = wake_state.swap(0, .seq_cst);
            return;
        }
        const timeout: std.Io.Timeout = .{
            .duration = .{ .raw = .fromNanoseconds(max_ns), .clock = .awake },
        };
        global_io.futexWaitTimeout(u32, &wake_state.raw, 1, timeout) catch {};
        _ = wake_state.swap(0, .seq_cst);
    }

    fn initClock() void {
        start_ns = monotonicNs();
    }
    fn monotonicNs() i96 {
        return std.Io.Clock.awake.now(global_io).nanoseconds;
    }
    fn performanceNow(args: []const V) V {
        defer Builtins.release(args);
        const diff = monotonicNs() - start_ns;
        return num(@as(f64, @floatFromInt(diff)) / 1_000_000.0);
    }

    fn normalizeDelayNs(v: V) i96 {
        if (v == .undef) return 1 * std.time.ns_per_ms;
        const raw = NumberBuiltin.toNumber(v);
        if (!std.math.isFinite(raw) or raw < 1.0 or raw > 2147483647.0) return 1 * std.time.ns_per_ms;
        const ms: i64 = @intFromFloat(@trunc(raw));
        return @as(i96, ms) * std.time.ns_per_ms;
    }

    fn copyArgs(slice: []const V) []V {
        const out = allocator.alloc(V, slice.len) catch @panic("out of memory");
        for (slice, 0..) |v, i| out[i] = v.read();
        return out;
    }

    fn scheduleTimer(args: []const V, repeat: bool) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) return Flow.throwError("TypeError", "Callback must be a function");
        const delay_ns = normalizeDelayNs(Builtins.arg(args, 1));
        const id = next_timer_id;
        next_timer_id += 1;
        const extra = if (args.len > 2) copyArgs(args[2..]) else copyArgs(&.{});
        timers.append(allocator, .{
            .id = id,
            .callback = cb.read(),
            .args = extra,
            .due_ns = monotonicNs() + delay_ns,
            .interval_ns = delay_ns,
            .repeat = repeat,
            .als_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.capture() else null,
        }) catch @panic("out of memory");
        return num(@floatFromInt(id));
    }

    fn clearTimer(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const raw = Builtins.arg(args, 0);
        if (raw != .num or !std.math.isFinite(raw.num) or raw.num < 1.0) return .undef;
        const id: u64 = @intFromFloat(@trunc(raw.num));
        for (timers.items) |*t| {
            if (t.id == id and !t.cancelled) {
                t.cancelled = true;
                return .undef;
            }
        }
        return .undef;
    }

    fn scheduleImmediate(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const cb = Builtins.arg(args, 0);
        if (cb != .callable) return Flow.throwError("TypeError", "Callback must be a function");
        const id = next_imm_id;
        next_imm_id += 1;
        const extra = if (args.len > 1) copyArgs(args[1..]) else copyArgs(&.{});
        immediates.append(allocator, .{
            .id = id,
            .callback = cb.read(),
            .args = extra,
            .als_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.capture() else null,
        }) catch @panic("out of memory");
        return num(@floatFromInt(id));
    }

    fn clearImmediate(args: []const V) V {
        if (!use_arc) fail("timers require ARC");
        defer Builtins.release(args);
        const raw = Builtins.arg(args, 0);
        if (raw != .num or !std.math.isFinite(raw.num) or raw.num < 1.0) return .undef;
        const id: u64 = @intFromFloat(@trunc(raw.num));
        for (immediates.items) |*im| {
            if (im.id == id and !im.cancelled) {
                im.cancelled = true;
                return .undef;
            }
        }
        return .undef;
    }

    fn purgeCancelled() void {
        var i: usize = 0;
        while (i < timers.items.len) {
            if (timers.items[i].cancelled) {
                timers.orderedRemove(i).deinit();
            } else i += 1;
        }
        i = 0;
        while (i < immediates.items.len) {
            if (immediates.items[i].cancelled) {
                immediates.orderedRemove(i).deinit();
            } else i += 1;
        }
    }

    fn pickDueTimer(now: i96) ?usize {
        var best: ?usize = null;
        for (timers.items, 0..) |t, i| {
            if (t.cancelled or t.due_ns > now) continue;
            if (best == null) {
                best = i;
            } else {
                const b = timers.items[best.?];
                if (t.due_ns < b.due_ns or (t.due_ns == b.due_ns and t.id < b.id)) best = i;
            }
        }
        return best;
    }

    fn runTimersPhase() bool {
        var did_run = false;
        const now = monotonicNs();
        while (pending == null) {
            const idx = pickDueTimer(now) orelse break;
            did_run = true;
            const timer = timers.items[idx];
            const cb = timer.callback.read();
            const call_args = copyArgs(timer.args);
            const snap = if (comptime feat.als_diag) if (timer.als_ctx) |c| c.retain() else null else null;
            defer allocator.free(call_args);
            defer if (comptime feat.als_diag) AsyncLocalRuntime.dropSnap(snap);
            if (!timer.repeat) {
                timers.orderedRemove(idx).deinit();
            } else {
                timers.items[idx].due_ns = monotonicNs() + timer.interval_ns;
            }
            {
                const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(snap) else null;
                defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.callable.call(call_args).drop();
            }
            if (pending != null) break;
            Microtasks.drainTick();
        }
        return did_run;
    }

    fn runImmediatesPhase() bool {
        var did_run = false;
        const count = immediates.items.len;
        var ran: usize = 0;
        while (ran < count and pending == null) : (ran += 1) {
            const item = immediates.orderedRemove(0);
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
                const prev_ctx = if (comptime feat.als_diag) AsyncLocalRuntime.enter(snap) else null;
                defer if (comptime feat.als_diag) AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.callable.call(call_args).drop();
            }
            if (pending != null) break;
            Microtasks.drainTick();
        }
        return did_run;
    }

    fn nextWaitNs() ?i96 {
        var min_due: ?i96 = null;
        for (timers.items) |t| {
            if (t.cancelled) continue;
            if (min_due == null or t.due_ns < min_due.?) min_due = t.due_ns;
        }
        const due = min_due orelse return null;
        const diff = due - monotonicNs();
        return if (diff > 0) diff else 0;
    }

    fn hasPollingNetworkWork() bool {
        if (comptime feat.http_node and feat.tls and feat.mbedtls) if (NodeHttpsServer.hasPending()) return true;
        if (comptime feat.child_proc) if (ChildProcessRuntime.hasActive()) return true;
        if (comptime feat.cp_ipc) if (NodeCpIpc.hasPending()) return true;
        if (comptime feat.streams) if (StreamRuntime.hasActive() or WebStreamRuntime.hasActive()) return true;
        if (comptime feat.net) if (NetRuntime.hasActive() or DgramRuntime.hasActive() or DnsRuntime.hasActive() or DnsRecordRuntime.hasActive()) return true;
        if (comptime feat.ws) if (WebSocketRuntime.hasActive()) return true;
        if (comptime feat.mc) if (MessageChannelRuntime.hasActive() or BroadcastRuntime.hasActive()) return true;
        if (comptime feat.tls) {
            if (TlsRuntime.hasActive()) return true;
            if (comptime feat.mbedtls) if (NodeTlsServer.hasPending()) return true;
        }
        if (comptime feat.http2) if (NodeHttp2.hasPending()) return true;
        if (comptime feat.test_rt) if (TestRuntime.hasActive()) return true;
        return false;
    }

    fn hasNetworkWork() bool {
        if (RtHelpers.hasPendingCalls()) return true;
        if (comptime feat.fetch) if (FetchRuntime.hasActive()) return true;
        if (comptime feat.http_node) {
            if (HttpServerRuntime.hasActive() or HttpClientRuntime.hasActive()) return true;
        }
        return hasPollingNetworkWork();
    }

    fn pollNetwork() bool {
        var did = RtHelpers.drainPendingCalls();
        if (comptime feat.fetch) if (pending == null and FetchRuntime.poll()) {
            did = true;
        };
        if (comptime feat.http_node) {
            if (pending == null and HttpServerRuntime.poll()) did = true;
            if (pending == null and HttpClientRuntime.poll()) did = true;
            if (comptime feat.tls and feat.mbedtls) if (pending == null and NodeHttpsServer.pump()) {
                did = true;
            };
        }
        if (comptime feat.child_proc) if (pending == null and ChildProcessRuntime.poll()) {
            did = true;
        };
        if (comptime feat.cp_ipc) if (pending == null and NodeCpIpc.pump()) {
            did = true;
        };
        if (comptime feat.streams) {
            if (pending == null and StreamRuntime.poll()) did = true;
            if (pending == null and WebStreamRuntime.poll()) did = true;
        }
        if (comptime feat.net) {
            if (pending == null and NetRuntime.poll()) did = true;
            if (pending == null and DgramRuntime.poll()) did = true;
            if (pending == null and DnsRuntime.poll()) did = true;
            if (pending == null and DnsRecordRuntime.poll()) did = true;
        }
        if (comptime feat.ws) if (pending == null and WebSocketRuntime.poll()) {
            did = true;
        };
        if (comptime feat.mc) if (pending == null and MessageChannelRuntime.poll()) {
            did = true;
        };
        if (comptime feat.tls) {
            if (pending == null and TlsRuntime.poll()) did = true;
            if (comptime feat.mbedtls) if (pending == null and NodeTlsServer.pump()) {
                did = true;
            };
        }
        if (comptime feat.http2) if (pending == null and NodeHttp2.pump()) {
            did = true;
        };
        if (comptime feat.test_rt) if (pending == null and TestRuntime.poll()) {
            did = true;
        };
        return did;
    }

    fn run() void {
        Microtasks.drainTick();
        while (pending == null) {
            purgeCancelled();
            const net_active = hasNetworkWork();
            if (timers.items.len == 0 and immediates.items.len == 0 and !Microtasks.hasPending() and !net_active) {
                if (comptime feat.events) {
                    if (ProcessEvents.emitBeforeExit(ProcessExtra.exit_code orelse 0)) {
                        if (pending != null) break;
                        Microtasks.drainTick();
                        purgeCancelled();
                        if (timers.items.len > 0 or immediates.items.len > 0 or Microtasks.hasPending() or hasNetworkWork()) continue;
                    }
                }
                break;
            }
            if (Microtasks.hasPending()) {
                Microtasks.drainTick();
                continue;
            }
            if (wake_state.load(.monotonic) != 0) _ = wake_state.swap(0, .seq_cst);
            if (pollNetwork()) {
                if (pending != null) break;
                Microtasks.drainTick();
                continue;
            }
            const ran_timers = runTimersPhase();
            if (pending != null) break;
            const ran_imms = runImmediatesPhase();
            if (pending != null) break;
            purgeCancelled();
            if (ran_timers or ran_imms or Microtasks.hasPending() or immediates.items.len > 0 or RtHelpers.hasPendingCalls()) continue;
            const wait_cap: i96 = if (hasPollingNetworkWork()) 250 * std.time.ns_per_us else 50 * std.time.ns_per_ms;
            if (nextWaitNs()) |wait_ns| {
                if (wait_ns > 0) waitForWork(@intCast(@min(wait_ns, wait_cap)));
            } else if (hasNetworkWork()) {
                waitForWork(@intCast(wait_cap));
            }
        }
        cleanup();
        Microtasks.finishAndCleanup();
    }

    fn cleanup() void {
        PerfEntries.cleanup();
        RtHelpers.cleanupPendingCalls();
        if (comptime feat.fetch) FetchRuntime.cleanup();
        if (comptime feat.http_node) {
            HttpServerRuntime.cleanup();
            HttpClientRuntime.cleanup();
            if (comptime feat.tls and feat.mbedtls) NodeHttpsServer.cleanup();
        }
        if (comptime feat.child_proc) ChildProcessRuntime.cleanup();
        if (comptime feat.cp_ipc) NodeCpIpc.cleanup();
        if (comptime feat.streams) {
            StreamRuntime.cleanup();
            ReadlineRuntime.cleanup();
            WebStreamRuntime.cleanup();
        }
        if (comptime feat.net) {
            NetRuntime.cleanup();
            DgramRuntime.cleanup();
            DnsRuntime.cleanup();
            DnsRecordRuntime.cleanup();
            NodeDnsExtra.cleanup();
        }
        if (comptime feat.ws) WebSocketRuntime.cleanup();
        if (comptime feat.mc) {
            MessageChannelRuntime.cleanup();
            BroadcastRuntime.cleanup();
        }
        if (comptime feat.tls) {
            TlsRuntime.cleanup();
            if (comptime feat.mbedtls) NodeTlsServer.cleanup();
        }
        if (comptime feat.http2) NodeHttp2.cleanup();
        if (comptime feat.test_rt) {
            TestRuntime.cleanup();
            NodeTestMock.cleanup();
            NodeTestPro.cleanup();
        }
        if (comptime feat.als_diag) {
            DiagChannelRuntime.cleanup();
            AsyncLocalRuntime.cleanup();
        }
        if (comptime feat.util_web) WebGlobals.cleanupConsoleTimers();
        for (timers.items) |t| t.deinit();
        timers.deinit(allocator);
        timers = .empty;
        for (immediates.items) |im| im.deinit();
        immediates.deinit(allocator);
        immediates = .empty;
        wake_state.store(0, .seq_cst);
    }
};
