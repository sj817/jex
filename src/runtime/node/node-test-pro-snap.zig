// Snapshot persistence and serialization helpers for node:test.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const JsonBuiltin = _zls.JsonBuiltin;
const NodeAssert = _zls.NodeAssert;
const NodeTestPro = _zls.NodeTestPro;
const NodeTestProReporter = _zls.NodeTestProReporter;
const NodeUtil = _zls.NodeUtil;
const RtHelpers = _zls.RtHelpers;
const TestRuntime = _zls.TestRuntime;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var global_io: std.Io = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeTestProSnap = struct {
    const snap_store = &NodeTestPro.snap_store;
    const default_serializers = &NodeTestPro.default_serializers;
    const pushC = NodeTestPro.pushC;
    const resolveTestId = NodeTestPro.resolveTestId;
    const eq = std.mem.eql;
    const pushS = NodeTestPro.pushS;
    const metaOf = NodeTestPro.metaOf;
    fn upsertSnap(key: []const u8, val: []const u8) void {
        for (snap_store.items) |*it| {
            if (eq(u8, it.key, key)) return RtHelpers.replaceStr(&it.val, val);
        }

        snap_store.append(allocator, .{
            .key = RtHelpers.dupeBytes(allocator, key),
            .val = RtHelpers.dupeBytes(allocator, val),
        }) catch @panic("out of memory");
    }

    fn readTpl(src: []const u8, start: usize, out: *std.ArrayList(u8)) ?usize {
        out.clearRetainingCapacity();
        var i = start;

        while (i < src.len) : (i += 1) {
            if (src[i] == '`') return i + 1;

            if (src[i] == '\\' and i + 1 < src.len) i += 1;
            pushC(out, src[i]);
        }

        return null;
    }

    fn syncSnapFile(path: []const u8, is_write: bool) void {
        var buf: std.ArrayList(u8) = .empty;

        defer buf.deinit(allocator);

        if (is_write) {
            for (snap_store.items) |it| {
                inline for (.{ .{ "exports[`", it.key }, .{ "`] = `", it.val } }) |part| {
                    pushS(&buf, part[0]);
                    for (part[1], 0..) |c, i| {
                        if (c == '\\' or
                            c == '`' or
                            (c == '$' and i + 1 < part[1].len and part[1][i + 1] == '{'))
                        {
                            pushC(&buf, '\\');
                        }

                        pushC(&buf, c);
                    }
                }
                pushS(&buf, "`;\n\n");
            }
            std.Io.Dir.cwd().writeFile(global_io, .{ .sub_path = path, .data = buf.items }) catch {};
            return;
        }
        if (eq(u8, NodeTestPro.loaded_snap_path, path)) return;
        for (snap_store.items) |it| {
            inline for (.{ it.key, it.val }) |b| RtHelpers.freeBytes(allocator, b);
        }
        snap_store.clearRetainingCapacity();
        RtHelpers.replaceStr(&NodeTestPro.loaded_snap_path, path);
        const cwd = std.Io.Dir.cwd();
        const bytes = cwd.readFileAlloc(global_io, path, allocator, .limited(16 * 1024 * 1024)) catch
            return;
        defer allocator.free(bytes);
        var vbuf: std.ArrayList(u8) = .empty;
        defer vbuf.deinit(allocator);
        var pos: usize = 0;
        while (std.mem.indexOfPos(u8, bytes, pos, "exports[`")) |hit| {
            const ak = readTpl(bytes, hit + 9, &buf) orelse break;
            pos = readTpl(bytes, (std.mem.indexOfPos(u8, bytes, ak, "`") orelse break) + 1, &vbuf) orelse
                break;
            upsertSnap(buf.items, vbuf.items);
        }
    }

    fn snapArgErr(msg: []const u8) ?[]u8 {
        _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
        return null;
    }

    fn serializeValue(val: V, opts: V) ?[]u8 {
        var sers: []const V = default_serializers.items;
        if (!opts.isUndef() and !opts.isNil()) {
            if (!opts.isCol() or opts.asCol().kind != .object) {
                return snapArgErr("The \"options\" argument must be of type object");
            }
            if (opts.asCol().lookup("serializers")) |sl| {
                if (!sl.isUndef()) {
                    if (!sl.isCol() or sl.asCol().kind != .array) {
                        return snapArgErr(
                            "The \"options.serializers\" property must be an instance of Array",
                        );
                    }
                    for (sl.asCol().items) |it| {
                        if (!it.isCall()) {
                            return snapArgErr(
                                "The \"options.serializers\" elements must be of type function",
                            );
                        }
                    }
                    sers = sl.asCol().items;
                }
            }
            var cur: V =
                if (sers.len > 0)
                    val.read()
                else if (comptime feat.json)
                    JsonBuiltin.stringify(&.{ val.read(), .nil, num(2) })
                else
                    .undef;
            defer cur.drop();
            if (sers.len > 0) {
                for (sers) |sfn| {
                    cur = sfn.asCall().call(&.{cur});
                    if (pending != null) return null;
                }
                if (!cur.isStr()) cur.replace(NodeUtil.inspectToString(cur, false));
            } else {
                if (pending != null) Flow.caught().drop();
                if (!cur.isStr()) cur.replace(NodeUtil.inspectToString(val, true));
            }
            return std.mem.concat(allocator, u8, &.{ "\n", cur.asStr().bytes, "\n" }) catch
                @panic("out of memory");
        }
    }

    fn snapshotThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        const idx: usize = if (resolveTestId(frame.receiver)) |tid| blk: {
            const m = metaOf(tid, true).?;
            m.plan_actual += 1;
            m.snap_counter += 1;
            break :blk m.snap_counter;
        } else blk: {
            NodeTestPro.fallback_snap_count += 1;
            break :blk NodeTestPro.fallback_snap_count;
        };
        const rname =
            if (frame.receiver.isCol() and frame.receiver.asCol().kind == .object)
                getStr(frame.receiver.asCol(), "\x00snap_name")
            else
                "";
        const tname: []const u8 =
            if (rname.len > 0)
                rname
            else if (TestRuntime.currentNode()) |n|
                n.name
            else
                "<anonymous>";
        const key = std.fmt.allocPrint(allocator, "{s} {d}", .{ tname, idx }) catch @panic("out of memory");
        defer allocator.free(key);
        const ser = serializeValue(Builtins.arg(frame.args, 0), Builtins.arg(frame.args, 1)) orelse
            return .undef;
        defer RtHelpers.freeBytes(allocator, ser);
        const snap_path: ?[]u8 = if (NodeTestPro.resolve_snap_path.isCall()) blk: {
            const arg_v = if (argv.len > 0)
                RtHelpers.makeStr(argv[0])
            else
                str("");
            const res = NodeTestPro.resolve_snap_path.asCall().call(&.{arg_v});
            defer res.drop();
            if (pending != null) return .undef;
            if (res.isStr() and res.asStr().bytes.len > 0) {
                break :blk RtHelpers.dupeBytes(allocator, res.asStr().bytes);
            }
            break :blk null;
        } else null;
        defer if (snap_path) |p| RtHelpers.freeBytes(allocator, p);
        if (snap_path) |p| syncSnapFile(p, false);
        var updating = false;
        for (argv) |a| if (eq(u8, a, "--test-update-snapshots")) {
            updating = true;
        };
        var found: ?[]const u8 = null;
        for (snap_store.items) |it| if (eq(u8, it.key, key)) {
            found = it.val;
        };
        if (updating or (snap_path == null and found == null)) {
            upsertSnap(key, ser);
            if (snap_path) |p| syncSnapFile(p, true);
            return .undef;
        }
        if (found != null and eq(u8, found.?, ser)) return .undef;
        const act_v = RtHelpers.makeStr(ser);
        const exp_v: V = if (found) |e| RtHelpers.makeStr(e) else .undef;
        defer act_v.drop();
        defer exp_v.drop();
        return NodeAssert.throwAssertion(
            act_v,
            exp_v,
            "strictEqual",
            .undef,
            if (found == null)
                "Snapshot does not exist"
            else
                "Expected snapshot values to be strictly equal",
        );
    }

    const getStr = NodeTestProReporter.getStr;
    const setDefaultSnapshotSerializers = NodeTestProReporter.setDefaultSnapshotSerializers;
    const setResolveSnapshotPath = NodeTestProReporter.setResolveSnapshotPath;
    const tapReporter = NodeTestProReporter.tapReporter;
    const dotReporter = NodeTestProReporter.dotReporter;
    const specReporter = NodeTestProReporter.specReporter;
};
