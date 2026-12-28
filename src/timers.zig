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
            AsyncLocalRuntime.dropSnap(self.als_ctx);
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
            AsyncLocalRuntime.dropSnap(self.als_ctx);
        }
    };

    var start_ns: i96 = 0;
    var next_timer_id: u64 = 1;
    var next_imm_id: u64 = 1;
    var timers: std.ArrayList(TimerEntry) = .empty;
    var immediates: std.ArrayList(ImmediateEntry) = .empty;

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
            .als_ctx = AsyncLocalRuntime.capture(),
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
            .als_ctx = AsyncLocalRuntime.capture(),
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

    fn runTimersPhase() void {
        const now = monotonicNs();
        while (pending == null) {
            const idx = pickDueTimer(now) orelse break;
            const timer = timers.items[idx];
            const cb = timer.callback.read();
            const call_args = copyArgs(timer.args);
            const snap = if (timer.als_ctx) |c| c.retain() else null;
            defer allocator.free(call_args);
            defer AsyncLocalRuntime.dropSnap(snap);
            if (!timer.repeat) {
                timers.orderedRemove(idx).deinit();
            } else {
                timers.items[idx].due_ns = monotonicNs() + timer.interval_ns;
            }
            {
                const prev_ctx = AsyncLocalRuntime.enter(snap);
                defer AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.callable.call(call_args).drop();
            }
            if (pending != null) break;
            Microtasks.drainTick();
        }
    }

    fn runImmediatesPhase() void {
        const count = immediates.items.len;
        var ran: usize = 0;
        while (ran < count and pending == null) : (ran += 1) {
            const item = immediates.orderedRemove(0);
            if (item.cancelled) {
                item.deinit();
                continue;
            }
            const cb = item.callback;
            const call_args = item.args;
            const snap = item.als_ctx;
            defer allocator.free(call_args);
            defer AsyncLocalRuntime.dropSnap(snap);
            {
                const prev_ctx = AsyncLocalRuntime.enter(snap);
                defer AsyncLocalRuntime.restore(prev_ctx);
                defer cb.drop();
                cb.callable.call(call_args).drop();
            }
            if (pending != null) break;
            Microtasks.drainTick();
        }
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

    fn hasNetworkWork() bool {
        return FetchRuntime.hasActive() or HttpServerRuntime.hasActive() or HttpClientRuntime.hasActive() or ChildProcessRuntime.hasActive() or StreamRuntime.hasActive() or NetRuntime.hasActive() or DgramRuntime.hasActive() or DnsRuntime.hasActive() or WebStreamRuntime.hasActive() or WebSocketRuntime.hasActive() or MessageChannelRuntime.hasActive() or TlsRuntime.hasActive() or TestRuntime.hasActive();
    }

    fn pollNetwork() bool {
        var did = false;
        if (FetchRuntime.poll()) did = true;
        if (pending == null and HttpServerRuntime.poll()) did = true;
        if (pending == null and HttpClientRuntime.poll()) did = true;
        if (pending == null and ChildProcessRuntime.poll()) did = true;
        if (pending == null and StreamRuntime.poll()) did = true;
        if (pending == null and NetRuntime.poll()) did = true;
        if (pending == null and DgramRuntime.poll()) did = true;
        if (pending == null and DnsRuntime.poll()) did = true;
        if (pending == null and WebStreamRuntime.poll()) did = true;
        if (pending == null and WebSocketRuntime.poll()) did = true;
        if (pending == null and MessageChannelRuntime.poll()) did = true;
        if (pending == null and TlsRuntime.poll()) did = true;
        if (pending == null and TestRuntime.poll()) did = true;
        return did;
    }

    fn run() void {
        Microtasks.drainTick();
        while (pending == null) {
            purgeCancelled();
            const net_active = hasNetworkWork();
            if (timers.items.len == 0 and immediates.items.len == 0 and !Microtasks.hasPending() and !net_active) break;
            if (Microtasks.hasPending()) {
                Microtasks.drainTick();
                continue;
            }
            if (pollNetwork()) {
                if (pending != null) break;
                Microtasks.drainTick();
                continue;
            }
            runTimersPhase();
            if (pending != null) break;
            runImmediatesPhase();
            if (pending != null) break;
            purgeCancelled();
            if (Microtasks.hasPending() or immediates.items.len > 0) continue;
            if (nextWaitNs()) |wait_ns| {
                if (wait_ns > 0) {
                    const cap: i96 = if (hasNetworkWork()) 250 * std.time.ns_per_us else 100 * std.time.ns_per_ms;
                    const dur: i64 = @intCast(@min(wait_ns, cap));
                    global_io.sleep(.{ .nanoseconds = dur }, .awake) catch {};
                }
            } else if (hasNetworkWork()) {
                global_io.sleep(.{ .nanoseconds = 250 * std.time.ns_per_us }, .awake) catch {};
            }
        }
        cleanup();
        Microtasks.finishAndCleanup();
    }

    fn cleanup() void {
        FetchRuntime.cleanup();
        HttpServerRuntime.cleanup();
        HttpClientRuntime.cleanup();
        ChildProcessRuntime.cleanup();
        StreamRuntime.cleanup();
        NetRuntime.cleanup();
        DgramRuntime.cleanup();
        DnsRuntime.cleanup();
        ReadlineRuntime.cleanup();
        WebStreamRuntime.cleanup();
        WebSocketRuntime.cleanup();
        MessageChannelRuntime.cleanup();
        TlsRuntime.cleanup();
        TestRuntime.cleanup();
        DiagChannelRuntime.cleanup();
        AsyncLocalRuntime.cleanup();
        WebGlobals.cleanupConsoleTimers();
        for (timers.items) |t| t.deinit();
        timers.deinit(allocator);
        timers = .empty;
        for (immediates.items) |im| im.deinit();
        immediates.deinit(allocator);
        immediates = .empty;
    }
};
