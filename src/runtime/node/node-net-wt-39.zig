// Native Stage 11 node:net autoSelectFamily defaults and node:worker_threads extras.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const entry = _zls.entry;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const MessageChannelRuntime = _zls.MessageChannelRuntime;
const MessagePortObj = _zls.MessagePortObj;
const NodeModuleExtra = _zls.NodeModuleExtra;
const NodeWorkerWire = _zls.NodeWorkerWire;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const SearchParams = _zls.SearchParams;
const ShapeTable = _zls.ShapeTable;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const WorkerBuiltin = _zls.WorkerBuiltin;
const WorkerPortBridge = _zls.WorkerPortBridge;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var pending: ?V = null;
// @jex-zls:end
pub const NodeNetWt39 = struct {
    const EnvEntry = struct { key: V, val: V };

    var default_auto_select_family: bool = true;
    var default_auto_select_family_timeout: f64 = 250.0;
    var env_entries: std.ArrayList(EnvEntry) = .empty;
    var uncloneable_ids: std.ArrayList(u64) = .empty;
    var untransferable_ids: std.ArrayList(u64) = .empty;

    fn getDefaultAutoSelectFamily(args: []const V) V {
        defer Builtins.release(args);
        return boolean(default_auto_select_family);
    }

    fn setDefaultAutoSelectFamily(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (!val.isBool()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"value\" argument must be of type boolean",
            );
        }
        default_auto_select_family = val.asBool();
        return .undef;
    }

    fn getDefaultAutoSelectFamilyAttemptTimeout(args: []const V) V {
        defer Builtins.release(args);
        return num(default_auto_select_family_timeout);
    }

    fn setDefaultAutoSelectFamilyAttemptTimeout(args: []const V) V {
        defer Builtins.release(args);
        const val = Builtins.arg(args, 0);
        if (!val.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"value\" argument must be of type number",
            );
        }
        const x = val.asNum();
        if (!std.math.isFinite(x) or @trunc(x) != x or x < 1.0 or x > 2147483647.0) {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"value\" is out of range. It must be an integer >= 1 and <= 2147483647",
            );
        }
        default_auto_select_family_timeout = if (x < 10.0) 10.0 else x;
        return .undef;
    }

    fn findEnvEntry(key: V) ?usize {
        for (env_entries.items, 0..) |ent, i| {
            if (ent.key.sameValueZero(key)) return i;
        }
        return null;
    }

    fn setEnvironmentData(args: []const V) V {
        if (!use_arc) fail("worker_threads.setEnvironmentData requires ARC");
        defer Builtins.release(args);
        const key = Builtins.arg(args, 0);
        const val = Builtins.arg(args, 1);
        if (val.isUndef()) {
            if (findEnvEntry(key)) |idx| {
                const rem = env_entries.orderedRemove(idx);
                rem.key.drop();
                rem.val.drop();
            }
            return .undef;
        }
        if (findEnvEntry(key)) |idx| {
            env_entries.items[idx].val.replace(val.read());
            return .undef;
        }
        const norm_key = if (key.isNum() and key.asNum() == 0.0) num(0.0) else key;
        env_entries.append(allocator, .{
            .key = norm_key.read(),
            .val = val.read(),
        }) catch @panic("out of memory");
        return .undef;
    }

    fn getEnvironmentData(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) WorkerBuiltin.initWorkerSide();
        const key = Builtins.arg(args, 0);
        if (findEnvEntry(key)) |idx| return env_entries.items[idx].val.read();
        return .undef;
    }

    fn isMarkableObj(v: V) bool {
        if (!v.isCol()) return false;
        const k = v.asCol().kind;
        return k != .bigint and k != .symbol;
    }

    fn hasId(list: *const std.ArrayList(u64), id: u64) bool {
        return std.mem.indexOfScalar(u64, list.items, id) != null;
    }

    fn addId(list: *std.ArrayList(u64), id: u64) void {
        if (!hasId(list, id)) list.append(allocator, id) catch @panic("out of memory");
    }

    fn markAsUncloneable(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (isMarkableObj(obj)) addId(&uncloneable_ids, obj.asCol().id);
        return .undef;
    }

    fn markAsUntransferable(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (isMarkableObj(obj)) addId(&untransferable_ids, obj.asCol().id);
        return .undef;
    }

    fn isMarkedAsUntransferableVal(val: V) bool {
        return isMarkableObj(val) and hasId(&untransferable_ids, val.asCol().id);
    }

    fn isMarkedAsUntransferable(args: []const V) V {
        defer Builtins.release(args);
        return boolean(isMarkedAsUntransferableVal(Builtins.arg(args, 0)));
    }

    fn isMarkedAsUncloneable(val: V) bool {
        return isMarkableObj(val) and hasId(&uncloneable_ids, val.asCol().id);
    }

    fn receiveMessageOnPort(args: []const V) V {
        if (comptime !feat.mc) {
            Builtins.release(args);
            fail("worker_threads.receiveMessageOnPort requires MessageChannel runtime");
        } else {
            defer Builtins.release(args);
            const port_v = Builtins.arg(args, 0);
            if (!port_v.isCol() or port_v.asCol().kind != .message_port) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"port\" argument must be an instance of MessagePort",
                );
            }
            const mp = port_v.asCol().data.message_port.?;
            if (mp.queue.items.len == 0 and mp.ipc_bridge != null) {
                if (comptime @hasDecl(WorkerBuiltin, "poll")) _ = WorkerBuiltin.poll();
            }
            if (mp.queue.items.len == 0) return .undef;
            const qmsg = mp.queue.orderedRemove(0);
            qmsg.ports.drop();
            if (mp.queue.items.len == 0) MessageChannelRuntime.unmarkPending(port_v.asCol());
            return Collection.make(false, &.{ str("message"), qmsg.data });
        }
    }

    fn isMainThread(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "isMainThread")) return boolean(WorkerBuiltin.isMainThread());
        return boolean(true);
    }

    fn threadId(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "threadId")) return num(@floatFromInt(WorkerBuiltin.threadId()));
        return num(0);
    }

    fn workerData(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            return if (WorkerBuiltin.wl.is_main) .nil else WorkerBuiltin.wl.worker_data.read();
        }
        return .nil;
    }

    fn parentPort(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            return if (WorkerBuiltin.wl.parent_port) |c| c.read() else .nil;
        }
        return .nil;
    }

    fn resourceLimits(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            return if (!WorkerBuiltin.wl.limits.isUndef()) WorkerBuiltin.wl.limits.read() else Collection.make(false, &.{});
        }
        return Collection.make(false, &.{});
    }

    fn shareEnvSymbol(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.symbol) return SymbolRuntime.makeWellKnown(93, "nodejs.worker_threads.SHARE_ENV");
        return str("nodejs.worker_threads.SHARE_ENV");
    }

    fn workerEntryName(args: []const V) V {
        defer Builtins.release(args);
        if (comptime feat.mc and @hasDecl(WorkerBuiltin, "initWorkerSide")) {
            WorkerBuiltin.initWorkerSide();
            return if (WorkerBuiltin.wl.is_main) .undef else RtHelpers.makeStr(WorkerBuiltin.wl.entry);
        }
        return .undef;
    }

    fn cleanup() void {
        var saved = env_entries;
        env_entries = .empty;
        for (saved.items) |ent| {
            ent.key.drop();
            ent.val.drop();
        }
        saved.deinit(allocator);
        uncloneable_ids.deinit(allocator);
        uncloneable_ids = .empty;
        untransferable_ids.deinit(allocator);
        untransferable_ids = .empty;
        default_auto_select_family = true;
        default_auto_select_family_timeout = 250.0;
    }
};

pub const WorkerArgs = if (feat.mc) struct {
    const eq = std.mem.eql;
    const is_windows = @import("builtin").os.tag == .windows;

    const Spec = struct {
        entry_path: []u8 = &.{},
        worker_name: []u8 = &.{},
        argv: std.ArrayList([]const u8) = .empty,
        owned_strs: std.ArrayList([]u8) = .empty,
        custom_env: ?std.process.Environ.Map = null,
        worker_data: V = .undef,
        transfer_list: V = .undef,
        limits_v: V = .undef,
        cap_stdout: bool = false,
        cap_stderr: bool = false,
        fn deinit(self: *Spec) void {
            RtHelpers.freeBytes(allocator, self.entry_path);
            RtHelpers.freeBytes(allocator, self.worker_name);
            self.argv.deinit(allocator);
            for (self.owned_strs.items) |s| allocator.free(s);
            self.owned_strs.deinit(allocator);
            if (self.custom_env) |*m| m.deinit();
            self.limits_v.drop();
        }
    };

    fn badType(msg: []const u8) bool {
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
        return false;
    }
    fn parseFileUrlPath(raw: []const u8) ?[]u8 {
        if (comptime feat.mod_builtin) return NodeModuleExtra.parseFileUrl(raw);
        if (raw.len < 5 or !std.ascii.eqlIgnoreCase(raw[0..5], "file:")) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_URL_SCHEME", "The URL must be of scheme file");
            return null;
        }
        const after = raw[5..];
        const body = after[0..(std.mem.indexOfAny(u8, after, "?#") orelse after.len)];
        var p: []const u8 = body;
        if (std.mem.startsWith(u8, body, "//")) {
            const rest = body[2..];
            const slash = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
            p = if (slash < rest.len) rest[slash..] else "/";
        }
        if (comptime is_windows) if (p.len >= 3 and p[0] == '/' and std.ascii.isAlphabetic(p[1]) and p[2] == ':') {
            p = p[1..];
        };
        const decoded = if (comptime feat.url) SearchParams.decodePercent(p, false) else allocator.dupe(u8, p) catch @panic("out of memory");
        if (comptime is_windows) for (decoded) |*ch| if (ch.* == '/') {
            ch.* = '\\';
        };
        return decoded;
    }
    fn isShareEnv(v: V) bool {
        if (comptime feat.symbol) if (v.isCol() and v.asCol().kind == .symbol) return v.asCol().data.symbol.?.id == 93;
        return v.isStr() and eq(u8, v.asStr().bytes, "nodejs.worker_threads.SHARE_ENV");
    }
    fn optVal(opts: *Collection, k: []const u8) ?V {
        const s = opts.lookup(k) orelse return null;
        return if (s.*.isUndef() or s.*.isNil()) null else s.*;
    }
    fn parseEnvOpt(spec: *Spec, v: V) bool {
        if (isShareEnv(v)) return true;
        if (!v.isCol() or v.asCol().kind != .object) return badType("The \"options.env\" property must be an object");
        spec.custom_env = std.process.Environ.Map.init(allocator);
        const ec = v.asCol();
        var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
        const pairs: []const V = if (ec.isDense()) blk: {
            var kbuf: [ShapeTable.max_dense_props]V = undefined;
            const n = ShapeTable.fillKeys(ec.shape_id, kbuf[0..ec.items.len]);
            for (0..n) |j| {
                pbuf[j * 2] = kbuf[j];
                pbuf[j * 2 + 1] = ec.items[j];
            }
            break :blk pbuf[0 .. n * 2];
        } else ec.items;
        const order = Objects.ownIndices(pairs);
        defer allocator.free(order);
        var nbuf: [64]u8 = undefined;
        for (order) |pos| {
            const ev = pairs[pos + 1];
            if (!ev.isUndef() and !ev.isCol() and !ev.isCall() and std.process.Environ.Map.validateKeyForPut(pairs[pos].asStr().bytes))
                spec.custom_env.?.put(pairs[pos].asStr().bytes, Builtins.asText(ev, &nbuf)) catch @panic("out of memory");
        }
        return true;
    }
    fn parse(spec: *Spec, args: []const V) bool {
        const a0 = Builtins.arg(args, 0);
        if ((comptime feat.url) and a0.isCol() and a0.asCol().kind == .url) {
            const href = a0.asCol().data.url.?.formatHref();
            defer allocator.free(href);
            spec.entry_path = parseFileUrlPath(href) orelse return false;
        } else if (a0.isStr()) {
            spec.entry_path = if (a0.asStr().bytes.len >= 5 and std.ascii.eqlIgnoreCase(a0.asStr().bytes[0..5], "file:"))
                (parseFileUrlPath(a0.asStr().bytes) orelse return false)
            else
                allocator.dupe(u8, a0.asStr().bytes) catch @panic("out of memory");
        } else return badType("The \"filename\" argument must be of type string or an instance of URL");
        spec.argv.append(allocator, if (argv.len > 0) argv[0] else spec.entry_path) catch @panic("out of memory");
        const a1 = Builtins.arg(args, 1);
        if (a1.isUndef() or a1.isNil()) {
            spec.limits_v = Collection.make(false, &.{});
            return true;
        }
        if (!a1.isCol() or a1.asCol().kind != .object) return badType("The \"options\" argument must be of type object");
        const opts = a1.asCol();
        if (optVal(opts, "eval")) |v| if (v.truthy()) {
            _ = RtHelpers.throwCodeError("Error", "ERR_WORKER_UNSUPPORTED_OPERATION", "Worker { eval: true } is not supported in Jex AOT mode");
            return false;
        };
        if (opts.lookup("workerData")) |sl| spec.worker_data = sl.*;
        if (optVal(opts, "transferList")) |v| spec.transfer_list = v;
        if (optVal(opts, "name")) |v| spec.worker_name = if (v.isStr()) RtHelpers.dupeBytes(allocator, v.asStr().bytes) else RtHelpers.toWebString(v);
        if (optVal(opts, "stdout")) |v| spec.cap_stdout = v.truthy();
        if (optVal(opts, "stderr")) |v| spec.cap_stderr = v.truthy();
        if (optVal(opts, "argv")) |v| {
            if (!v.isCol() or v.asCol().kind != .array) return badType("The \"options.argv\" property must be an array");
            var nbuf: [64]u8 = undefined;
            for (v.asCol().items) |it| {
                const dup = allocator.dupe(u8, if (it.isStr()) it.asStr().bytes else Builtins.asText(it, &nbuf)) catch @panic("out of memory");
                spec.owned_strs.append(allocator, dup) catch @panic("out of memory");
                spec.argv.append(allocator, dup) catch @panic("out of memory");
            }
        }
        if (optVal(opts, "env")) |v| if (!parseEnvOpt(spec, v)) return false;
        if (optVal(opts, "resourceLimits")) |v| {
            if (!v.isCol() or v.asCol().kind != .object) return badType("The \"options.resourceLimits\" property must be an object");
            var tmp_ports: std.ArrayList(*Collection) = .empty;
            defer tmp_ports.deinit(allocator);
            spec.limits_v = NodeWorkerWire.cloneWithTransfer(v, .undef, &tmp_ports);
            if (pending != null) return false;
        } else spec.limits_v = Collection.make(false, &.{});
        return true;
    }
    fn encodeEnvAndLimits(limits_v: V, out: *std.ArrayList(u8)) bool {
        var dummy: std.ArrayList(*MessagePortObj) = .empty;
        defer dummy.deinit(allocator);
        NodeWorkerWire.putInt(out, u32, @intCast(NodeNetWt39.env_entries.items.len));
        for (NodeNetWt39.env_entries.items) |ent| {
            var kb: std.ArrayList(u8) = .empty;
            defer kb.deinit(allocator);
            var vb: std.ArrayList(u8) = .empty;
            defer vb.deinit(allocator);
            if (!NodeWorkerWire.encodeMessage(ent.key, .undef, &kb, &dummy) or !NodeWorkerWire.encodeMessage(ent.val, .undef, &vb, &dummy)) return false;
            if (!NodeWorkerWire.putSlice(out, kb.items) or !NodeWorkerWire.putSlice(out, vb.items)) return false;
        }
        var lb: std.ArrayList(u8) = .empty;
        defer lb.deinit(allocator);
        return NodeWorkerWire.encodeMessage(limits_v, .undef, &lb, &dummy) and NodeWorkerWire.putSlice(out, lb.items);
    }
    fn packBootstrap(pids: []const u32, wd_bytes: []const u8, env_lim_bytes: []const u8, name_b: []const u8, entry_b: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        NodeWorkerWire.putInt(&out, u32, @intCast(pids.len));
        for (pids) |pid| NodeWorkerWire.putInt(&out, u32, pid);
        _ = NodeWorkerWire.putSlice(&out, wd_bytes);
        out.appendSlice(allocator, env_lim_bytes) catch @panic("out of memory");
        _ = NodeWorkerWire.putSlice(&out, name_b);
        _ = NodeWorkerWire.putSlice(&out, entry_b);
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }
    fn readSliceAt(buf: []const u8, pos: *usize) ?[]const u8 {
        if (buf.len - pos.* < 4) return null;
        const n = std.mem.readInt(u32, buf[pos.*..][0..4], .little);
        pos.* += 4;
        if (n > buf.len - pos.*) return null;
        const s = buf[pos.*..][0..n];
        pos.* += n;
        return s;
    }
    fn decodeEnvAndMeta(buf: []const u8, pos: *usize, out_limits: *V, out_name: *[]u8, out_entry: *[]u8) void {
        if (buf.len - pos.* < 4) return;
        const env_cnt = std.mem.readInt(u32, buf[pos.*..][0..4], .little);
        pos.* += 4;
        for (0..env_cnt) |_| {
            const kb = readSliceAt(buf, pos) orelse break;
            const vb = readSliceAt(buf, pos) orelse break;
            const kv = NodeWorkerWire.decodeMessage(kb, &.{});
            if (pending != null) {
                Flow.caught().drop();
                kv.drop();
                continue;
            }
            const vv = NodeWorkerWire.decodeMessage(vb, &.{});
            if (pending != null) {
                Flow.caught().drop();
                kv.drop();
                vv.drop();
                continue;
            }
            NodeNetWt39.env_entries.append(allocator, .{ .key = kv, .val = vv }) catch @panic("out of memory");
        }
        if (readSliceAt(buf, pos)) |lb| {
            out_limits.* = NodeWorkerWire.decodeMessage(lb, &.{});
            if (pending != null) Flow.caught().drop();
        }
        if (readSliceAt(buf, pos)) |nb| out_name.* = RtHelpers.dupeBytes(allocator, nb);
        if (readSliceAt(buf, pos)) |eb| out_entry.* = RtHelpers.dupeBytes(allocator, eb);
    }
    fn encodeError(err: V, out: *std.ArrayList(u8)) void {
        var dummy: std.ArrayList(*MessagePortObj) = .empty;
        defer dummy.deinit(allocator);
        if (!NodeWorkerWire.encodeMessage(err, .undef, out, &dummy)) {
            if (pending != null) Flow.caught().drop();
            out.clearRetainingCapacity();
            var tbuf: [64]u8 = undefined;
            const fb = Flow.makeNamedError("Error", RtHelpers.makeStr(Builtins.asText(err, &tbuf)));
            defer fb.drop();
            _ = NodeWorkerWire.encodeMessage(fb, .undef, out, &dummy);
            if (pending != null) Flow.caught().drop();
        }
    }
    fn putWorkerEnv(env_map: *std.process.Environ.Map, in_val: usize, out_val: usize, tid: u64, spec: *const Spec) void {
        var bufs: [3][32]u8 = undefined;
        env_map.put("JEX_WORKER_IN", std.fmt.bufPrint(&bufs[0], "{d}", .{in_val}) catch unreachable) catch @panic("out of memory");
        env_map.put("JEX_WORKER_OUT", std.fmt.bufPrint(&bufs[1], "{d}", .{out_val}) catch unreachable) catch @panic("out of memory");
        env_map.put("JEX_WORKER_TID", std.fmt.bufPrint(&bufs[2], "{d}", .{tid}) catch unreachable) catch @panic("out of memory");
        env_map.put("JEX_WORKER_NAME", spec.worker_name) catch @panic("out of memory");
        env_map.put("JEX_WORKER_ENTRY", spec.entry_path) catch @panic("out of memory");
    }
    fn decodeBootstrapBuf(buf: []const u8, bridges: *std.ArrayList(*WorkerPortBridge.PortBridge), pipe: *WorkerBuiltin.WorkerPipe, out_wd: *V, out_limits: *V, out_name: *[]u8, out_entry: *[]u8) void {
        if (buf.len < 4) return;
        const nports = std.mem.readInt(u32, buf[0..4], .little);
        var pos: usize = 4;
        var boot_ports: std.ArrayList(*Collection) = .empty;
        defer {
            for (boot_ports.items) |c| c.drop();
            boot_ports.deinit(allocator);
        }
        for (0..nports) |_| {
            if (buf.len - pos < 4) return;
            boot_ports.append(allocator, WorkerPortBridge.createBridgePort(bridges, pipe, std.mem.readInt(u32, buf[pos..][0..4], .little))) catch @panic("out of memory");
            pos += 4;
        }
        const wd_raw = readSliceAt(buf, &pos) orelse return;
        out_wd.* = NodeWorkerWire.decodeMessage(wd_raw, boot_ports.items);
        if (pending != null) Flow.caught().drop();
        decodeEnvAndMeta(buf, &pos, out_limits, out_name, out_entry);
    }
} else struct {};
