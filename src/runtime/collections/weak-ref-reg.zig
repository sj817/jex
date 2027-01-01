// WeakRef and FinalizationRegistry helpers separated from WeakMap/WeakSet.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const Microtasks = _zls.Microtasks;
const V = _zls.V;
const WeakTable = _zls.WeakTable;
const boolean = _zls.boolean;
const fail = _zls.fail;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const FinalizerEntry = struct {
    target_id: u64,
    held: V,
    token_id: u64 = 0,
};

pub const WeakRefReg = struct {
    fn deref(self: *WeakTable) V {
        if (self.target_id == 0) return .undef;
        if (self.target_col) |c| return c.read();
        if (self.target_cb) |cb| {
            if (cb.env) |env| _ = env.read();
            return V.makeCall(cb);
        }

        return .undef;
    }

    fn cleanupThunk(frame: Frame) V {
        defer Builtins.release(frame.args);

        if (frame.env.len >= 2 and frame.env[0].isCall()) {
            frame.env[0].asCall().call(&.{frame.env[1].read()}).drop();
        }

        return .undef;
    }

    fn registerFinalizer(self: *WeakTable, target: V, held: V, token: V) V {
        const tid = WeakTable.keyId(target, true) orelse
            return Flow.throwError("TypeError", "Invalid value used as weak reference target");
        if (target.storage() != null and held.storage() != null and target.storage().? == held.storage().?) {
            return Flow.throwError("TypeError", "Target and holdings must not be same");
        }

        const tok_id: u64 = if (token.isUndef())
            0
        else
            WeakTable.keyId(token, false) orelse
                return Flow.throwError("TypeError", "Invalid unregister token");
        self.finalizers.append(
            allocator,
            .{ .target_id = tid, .held = held.read(), .token_id = tok_id },
        ) catch @panic("out of memory");
        return .undef;
    }

    fn unregisterFinalizer(self: *WeakTable, token: V) V {
        const tok_id = WeakTable.keyId(token, false) orelse
            return Flow.throwError("TypeError", "Invalid unregister token");
        var removed = false;
        var i = self.finalizers.items.len;
        while (i > 0) {
            i -= 1;
            if (self.finalizers.items[i].token_id == tok_id) {
                const fin = self.finalizers.swapRemove(i);
                fin.held.drop();
                removed = true;
            }
        }

        return boolean(removed);
    }

    fn onKeyFreed(self: *WeakTable, id: u64) void {
        if (self.kind == .weak_ref) {
            if (self.target_id == id) {
                self.target_id = 0;
                self.target_col = null;
                self.target_cb = null;
            }

            return;
        }

        var i = self.finalizers.items.len;
        while (i > 0) {
            i -= 1;
            if (self.finalizers.items[i].target_id == id) {
                const fin = self.finalizers.swapRemove(i);
                if (comptime feat.async_rt) {
                    if (!Microtasks.pool_closed) {
                        const cb_env = [_]V{ self.cleanup_cb.read(), fin.held };
                        const thunk = Callable.make(cleanupThunk, 0, 0, &cb_env);
                        Microtasks.enqueue(.{ .callback = thunk });
                    } else fin.held.drop();
                } else fin.held.drop();
            }
        }
    }

    fn weakRefNew(args: []const V) V {
        if (!use_arc) fail("WeakRef requires ARC");
        defer Builtins.release(args);

        const target = Builtins.arg(args, 0);
        const id = WeakTable.keyId(target, true) orelse
            return Flow.throwError("TypeError", "Invalid value used as weak reference target");
        const wt = WeakTable.create(.weak_ref);
        wt.target_id = id;
        if (target.isCol()) wt.target_col = target.asCol();
        if (target.isCall()) wt.target_cb = target.asCall();
        return Collection.makePtr(.weak_set, "weak_table", wt);
    }

    fn finalizationRegistryNew(args: []const V) V {
        if (!use_arc) fail("FinalizationRegistry requires ARC");
        defer Builtins.release(args);

        const cb = Builtins.arg(args, 0);
        if (!cb.isCall()) {
            return Flow.throwError("TypeError", "FinalizationRegistry: cleanup callback must be a function");
        }

        const wt = WeakTable.create(.finalization_registry);
        wt.cleanup_cb = cb.read();
        return Collection.makePtr(.weak_set, "weak_table", wt);
    }
};
