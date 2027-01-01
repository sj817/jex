// Native node:test snapshot serializer registration and TAP/Spec/Dot reporters (NodeTestProReporter).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const AsyncIterFrom = _zls.AsyncIterFrom;
const AsyncIterOps = _zls.AsyncIterOps;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GeneratorOps = _zls.GeneratorOps;
const Iterator = _zls.Iterator;
const NodeStreamObj = _zls.NodeStreamObj;
const NodeTestPro = _zls.NodeTestPro;
const NodeUtil = _zls.NodeUtil;
const PromiseBuiltin = _zls.PromiseBuiltin;
const RtHelpers = _zls.RtHelpers;
const StreamRuntime = _zls.StreamRuntime;
const String = _zls.String;
const SymbolRuntime = _zls.SymbolRuntime;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
pub const NodeTestProReporter = struct {
    const eq = NodeTestPro.eq;
    const pushS = NodeTestPro.pushS;
    const pushC = NodeTestPro.pushC;
    const pushFmt = NodeTestPro.pushFmt;
    const SpecStreamBuf = NodeTestPro.SpecStreamBuf;
    const RepKind = NodeTestPro.RepKind;
    const ownBuf = NodeTestPro.ownBuf;

    fn setDefaultSnapshotSerializers(args: []const V) V {
        defer Builtins.release(args);
        const arr_v = Builtins.arg(args, 0);

        if (!arr_v.isCol() or arr_v.asCol().kind != .array) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"serializers\" argument must be an instance of Array",
            );
        }

        for (arr_v.asCol().items) |it| {
            if (!it.isCall()) {
                return RtHelpers.throwCodeError(
                    "TypeError",
                    "ERR_INVALID_ARG_TYPE",
                    "The \"serializers\" elements must be of type function",
                );
            }
        }
        RtHelpers.dropList(&NodeTestPro.default_serializers);

        for (arr_v.asCol().items) |it| {
            NodeTestPro.default_serializers.append(allocator, it.read()) catch @panic("out of memory");
        }

        return .undef;
    }

    fn setResolveSnapshotPath(args: []const V) V {
        defer Builtins.release(args);
        const fn_v = Builtins.arg(args, 0);
        if (!fn_v.isCall()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"fn\" argument must be of type function",
            );
        }
        NodeTestPro.resolve_snap_path.replace(fn_v.read());
        RtHelpers.adoptStr(&NodeTestPro.loaded_snap_path, &.{});
        return .undef;
    }

    // node:test/reporters (tap, spec, dot).
    fn pushSlotStr(slot: *V, s: V) void {
        if (slot.isUndef()) slot.* = Collection.make(true, &.{});
        slot.asCol().pushItem(s);
    }

    fn shiftSlotStr(slot: *V) ?V {
        if (!slot.isCol() or slot.asCol().items.len == 0) return null;
        const arr = slot.asCol();
        const first = arr.items[0];
        std.mem.copyForwards(V, arr.items[0 .. arr.items.len - 1], arr.items[1..]);
        arr.resizeItems(arr.items.len - 1);
        return first;
    }

    fn hasNextFn(v: V) bool {
        if (!v.isCol() or v.asCol().kind != .object) return false;
        if (v.asCol().lookup("next")) |ns| return ns.isCall();
        return false;
    }

    fn getStr(obj: *Collection, key: []const u8) []const u8 {
        if (obj.lookup(key)) |sl| {
            return (if (sl.isStr()) sl.asStr().bytes else "");
        } else {
            return "";
        }
    }

    fn getUsize(obj: *Collection, key: []const u8, fallback: usize) usize {
        if (obj.lookup(key)) |sl| {
            if (sl.isNum() and std.math.isFinite(sl.asNum()) and sl.asNum() >= 0) {
                return @intFromFloat(@trunc(sl.asNum()));
            }
            return fallback;
        } else {
            return fallback;
        }
    }

    fn getDirective(data: *Collection, key: []const u8) ?[]const u8 {
        const sl = data.lookup(key) orelse return null;
        if (sl.isStr()) return sl.asStr().bytes;
        if (sl.truthy()) return "";
        return null;
    }

    fn getDetailsField(data: *Collection, key: []const u8) ?*V {
        const det = data.lookup("details") orelse return null;
        if (det.isCol() and det.asCol().kind == .object) {
            return det.asCol().lookup(key);
        } else {
            return null;
        }
    }

    fn getDurationMs(data: *Collection) ?f64 {
        const dm = getDetailsField(data, "duration_ms") orelse return null;
        if (dm.isNum() and std.math.isFinite(dm.asNum())) {
            return dm.asNum();
        } else {
            return null;
        }
    }

    fn formatErrSummary(data: *Collection) ?[]u8 {
        const ev = getDetailsField(data, "error") orelse return null;
        if (ev.isUndef() or ev.isNil()) return null;
        if (ev.isStr()) return RtHelpers.dupeBytes(allocator, ev.asStr().bytes);
        if (ev.isCol() and ev.asCol().kind == .object) {
            const msg = getStr(ev.asCol(), "message");
            if (msg.len > 0) {
                const nm = getStr(ev.asCol(), "name");
                if (nm.len > 0) return std.fmt.allocPrint(allocator, "{s}: {s}", .{ nm, msg }) catch
                    @panic("out of memory");
            } else {
                RtHelpers.dupeBytes(allocator, msg);
            }
        }
        const ins = NodeUtil.inspectToString(ev.*, false);
        defer ins.drop();
        return RtHelpers.dupeBytes(allocator, ins.asStr().bytes);
    }

    fn pushTapLine(
        out: *std.ArrayList(u8),
        nesting: usize,
        a: []const u8,
        b: []const u8,
        c: []const u8,
    ) void {
        for (0..@min(nesting, 32) * 4) |_| pushC(out, ' ');
        for ([_][]const u8{ a, b, c }) |p| pushS(out, p);
    }

    fn appendSkipTodo(out: *std.ArrayList(u8), data: *Collection, is_spec: bool) void {
        if (getDirective(data, "skip")) |s| {
            pushS(out, if (is_spec) " # " else " # SKIP");
            if (is_spec) {
                pushS(out, if (s.len > 0) s else "SKIP");
            } else if (s.len > 0) for ([_][]const u8{ " ", s }) |p| pushS(out, p);
        } else if (getDirective(data, "todo")) |t| {
            pushS(out, " # TODO");
            if (t.len > 0) {
                for ([_][]const u8{ " ", t }) |p| pushS(out, p);
            }
        }
    }

    fn formatTapEvent(ev_type: []const u8, data: *Collection, out_slot: *V) void {
        const nesting = getUsize(data, "nesting", 0);
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        if (eq(u8, ev_type, "test:plan")) {
            pushTapLine(&buf, nesting, "1..", "", "");
            pushFmt(&buf, "{d}\n", .{getUsize(data, "count", 0)});
            return pushSlotStr(out_slot, ownBuf(&buf));
        }
        if (eq(u8, ev_type, "test:start") or eq(u8, ev_type, "test:diagnostic")) {
            const st = eq(u8, ev_type, "test:start");
            pushTapLine(
                &buf,
                nesting,
                if (st) "# Subtest: " else "# ",
                getStr(data, if (st) "name" else "message"),
                "\n",
            );
            return pushSlotStr(out_slot, ownBuf(&buf));
        }
        const passed = eq(u8, ev_type, "test:pass");
        if (!passed and !eq(u8, ev_type, "test:fail")) return;
        pushTapLine(&buf, nesting, if (passed) "ok " else "not ok ", "", "");
        pushFmt(&buf, "{d} - ", .{getUsize(data, "testNumber", 1)});
        pushS(&buf, getStr(data, "name"));
        if (passed) appendSkipTodo(&buf, data, false);
        pushC(&buf, '\n');
        pushSlotStr(out_slot, ownBuf(&buf));
        if (data.lookup("details")) |det| {
            if (det.isCol() and det.asCol().kind == .object) {
                pushTapLine(&buf, nesting, "  ---\n", "", "");
                if (getDurationMs(data)) |dm| {
                    var nb: [64]u8 = undefined;
                    pushTapLine(&buf, nesting, "  duration_ms: ", num(dm).text(&nb), "\n");
                }
                if (formatErrSummary(data)) |emsg| {
                    defer RtHelpers.freeBytes(allocator, emsg);
                    pushTapLine(&buf, nesting, "  error: '", emsg, "'\n");
                }
                pushTapLine(&buf, nesting, "  ...\n", "", "");
                pushSlotStr(out_slot, ownBuf(&buf));
            }
        }
    }

    fn appendFailItem(buf: *std.ArrayList(u8), data: *Collection) void {
        var nb: [64]u8 = undefined;
        for ([_][]const u8{ "\xe2\x9c\x96 ", getStr(data, "name") }) |p| pushS(buf, p);
        if (getDurationMs(data)) |dm| pushFmt(buf, " ({s}ms)", .{num(dm).text(&nb)});
        pushC(buf, '\n');
        if (formatErrSummary(data)) |emsg| {
            defer RtHelpers.freeBytes(allocator, emsg);
            for ([_][]const u8{ "  ", emsg, "\n" }) |p| pushS(buf, p);
        }
    }

    fn formatSpecLine(ev_type: []const u8, data: *Collection) ?[]u8 {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(allocator);
        var nb: [64]u8 = undefined;
        for (0..@min(getUsize(data, "nesting", 0), 32) * 2) |_| pushC(&buf, ' ');
        if (eq(u8, ev_type, "test:diagnostic")) {
            for ([_][]const u8{ "\xe2\x84\xb9 ", getStr(data, "message"), "\n" }) |p| {
                pushS(&buf, p);
            }
            return buf.toOwnedSlice(allocator) catch @panic("out of memory");
        }
        const passed = eq(u8, ev_type, "test:pass");
        if (!passed and !eq(u8, ev_type, "test:fail")) return null;
        const pfx = blk: {
            if (!passed) break :blk "\xe2\x9c\x96 ";
            if (getDirective(data, "skip") != null) break :blk "\xef\xb9\xa3 ";
            break :blk "\xe2\x9c\x94 ";
        };
        for ([_][]const u8{ pfx, getStr(data, "name") }) |p| {
            pushS(&buf, p);
        }
        if (getDurationMs(data)) |dm| pushFmt(&buf, " ({s}ms)", .{num(dm).text(&nb)});
        if (passed) appendSkipTodo(&buf, data, true);
        pushC(&buf, '\n');
        return buf.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn formatReporterEvent(kind: RepKind, ev: V, out_slot: *V, fail_slot: *V) void {
        if (!ev.isCol() or ev.asCol().kind != .object) return;
        const dsl = ev.asCol().lookup("data") orelse return;
        if (!dsl.isCol() or dsl.asCol().kind != .object) return;
        const ev_type = getStr(ev.asCol(), "type");
        if (kind == .tap) return formatTapEvent(ev_type, dsl.asCol(), out_slot);
        if (kind == .spec) {
            if (formatSpecLine(ev_type, dsl.asCol())) |line| {
                pushSlotStr(out_slot, String.adopt(line));
            }
        } else if (eq(u8, ev_type, "test:pass")) {
            pushSlotStr(out_slot, str("."));
        } else if (eq(u8, ev_type, "test:fail")) pushSlotStr(out_slot, str("X"));
        if (eq(u8, ev_type, "test:fail")) {
            var fbuf: std.ArrayList(u8) = .empty;
            defer fbuf.deinit(allocator);
            appendFailItem(&fbuf, dsl.asCol());
            pushSlotStr(fail_slot, ownBuf(&fbuf));
        }
    }

    fn enqueueReporterEof(kind: RepKind, out_slot: *V, fail_slot: *V) void {
        if (kind == .dot) pushSlotStr(out_slot, str("\n"));
        if (!fail_slot.isCol() or fail_slot.asCol().items.len == 0) return;
        pushSlotStr(
            out_slot,
            str(if (kind == .dot)
                "\nFailed tests:\n\n"
            else
                "\n\xe2\x9c\x96 failing tests:\n\n"),
        );
        while (shiftSlotStr(fail_slot)) |item| pushSlotStr(out_slot, item);
    }

    fn reporterInit(af_col: *Collection, frame: Frame) void {
        const af = af_col.data.async_frame.?;
        af.slots[0] = frame.env[0];
        af.slots[1] = Builtins.arg(frame.args, 0);
        if (frame.args.len > 1) Builtins.release(frame.args[1..]);
    }

    fn reporterStep(af_col: *Collection) void {
        const af = af_col.data.async_frame.?;
        const kind: RepKind = @enumFromInt(@as(u8, @intFromFloat(af.slots[0].asNum())));
        while (true) switch (af.pc) {
            0 => {
                if (kind == .tap) pushSlotStr(&af.slots[2], str("TAP version 13\n"));
                const src = af.slots[1];
                af.slots[1] = .undef;
                if (src.isUndef() or src.isNil()) {
                    af.slots[4] = boolean(true);
                    enqueueReporterEof(kind, &af.slots[2], &af.slots[3]);
                } else {
                    const is_obj = src.isCol() and src.asCol().kind == .object;
                    const has_sym =
                        if (comptime feat.symbol)
                            (is_obj and (src.asCol().lookupSymbol(SymbolRuntime.ASYNC_ITERATOR_ID) != null or
                                src.asCol().lookupSymbol(SymbolRuntime.ITERATOR_ID) != null))
                        else
                            false;
                    const it =
                        if (!has_sym and
                        is_obj and
                        (blk: {
                            if (src.asCol().lookup("next")) |ns| break :blk ns.isCall();
                            break :blk false;
                        }))
                            src
                        else
                            AsyncIterOps.init(src);
                    if (pending != null) {
                        it.drop();
                        return af.finishReject(Flow.caught());
                    }
                    af.slots[1] = it;
                }
                af.pc = 1;
            },
            1 => {
                if (af.takeResumeThrow()) |err_v| return af.finishReject(err_v);
                if (af.takeResumeReturn()) |ret_v| return af.finishResolve(ret_v);
                af.takeResumeVal().drop();
                if (shiftSlotStr(&af.slots[2])) |chunk| {
                    return GeneratorOps.onYield(af_col, chunk, 1);
                }
                if (af.slots[4].isBool()) return af.finishResolve(.undef);
                af.pc = 2;
                return PromiseBuiltin.awaitValue(af_col, AsyncIterOps.callMethod(af.slots[1], 0, .undef));
            },
            2 => {
                if (af.takeResumeThrow()) |err_v| return af.finishReject(err_v);
                const step_res = af.takeResumeVal();
                defer step_res.drop();
                const is_done = blk: {
                    if (step_res.isCol() and step_res.asCol().kind == .object) {
                        if (step_res.asCol().lookup("done")) |d| break :blk d.truthy();
                        break :blk false;
                    }
                    break :blk true;
                };
                if (is_done) {
                    af.slots[1].replace(.undef);
                    af.slots[4] = boolean(true);
                    enqueueReporterEof(kind, &af.slots[2], &af.slots[3]);
                } else formatReporterEvent(
                    kind,
                    if (step_res.asCol().lookup("value")) |v| v.* else .undef,
                    &af.slots[2],
                    &af.slots[3],
                );
                af.pc = 1;
            },
            else => return af.finishResolve(.undef),
        };
    }

    fn startReporter(kind: RepKind, args: []const V) V {
        if (!use_arc) fail("node:test/reporters requires ARC");
        return GeneratorOps.startAsync(
            5,
            reporterInit,
            reporterStep,
            .{ .args = args, .env = &.{num(@floatFromInt(@intFromEnum(kind)))} },
        );
    }

    fn specStreamHook(comptime is_flush: bool) *const fn (Frame) V {
        return struct {
            fn call(frame: Frame) V {
                defer Builtins.release(frame.args);
                var out_v: ?V = null;
                if (comptime !is_flush) {
                    const chunk = Builtins.arg(frame.args, 0);
                    if (chunk.isCol() and
                        chunk.asCol().kind == .object)
                    {
                        if (chunk.asCol().lookup("data")) |dsl| {
                            if (dsl.isCol() and
                                dsl.asCol().kind == .object)
                            {
                                const ev_type = getStr(chunk.asCol(), "type");
                                if (formatSpecLine(ev_type, dsl.asCol())) |line| {
                                    out_v = String.adopt(line);
                                }
                                if (eq(u8, ev_type, "test:fail") and frame.receiver.isCol()) {
                                    const cid = frame.receiver.asCol().id;
                                    const sb: *SpecStreamBuf = for (NodeTestPro.spec_streams.items) |*s| {
                                        if (s.col_id == cid) break s;
                                    } else blk: {
                                        NodeTestPro.spec_streams.append(allocator, .{ .col_id = cid }) catch
                                            @panic("out of memory");
                                        const ss = &NodeTestPro.spec_streams;
                                        const n = &ss.items[ss.items.len - 1];
                                        pushS(&n.fails, "\n\xe2\x9c\x96 failing tests:\n\n");
                                        break :blk n;
                                    };
                                    appendFailItem(&sb.fails, dsl.asCol());
                                }
                            }
                        }
                    }
                } else if (frame.receiver.isCol()) {
                    for (NodeTestPro.spec_streams.items, 0..) |*sb, idx| {
                        if (sb.col_id == frame.receiver.asCol().id) {
                            var rem = NodeTestPro.spec_streams.swapRemove(idx);
                            out_v = ownBuf(&rem.fails);
                            break;
                        }
                    }
                }
                const cb = Builtins.arg(frame.args, if (comptime is_flush) 0 else 2);
                if (cb.isCall()) {
                    const ret = if (out_v) |ov|
                        cb.asCall().call(&.{ V.nil, ov })
                    else
                        cb.asCall().call(&.{});
                    ret.drop();
                } else if (out_v) |ov| ov.drop();
                return .undef;
            }
        }.call;
    }

    fn tapReporter(args: []const V) V {
        return startReporter(.tap, args);
    }

    fn dotReporter(args: []const V) V {
        return startReporter(.dot, args);
    }

    fn specReporter(args: []const V) V {
        if (!use_arc) fail("node:test/reporters requires ARC");
        const a0 = Builtins.arg(args, 0);
        if (!a0.isUndef() and
            !a0.isNil() and
            !a0.isStr() and
            (AsyncIterFrom.isDirectAsyncIterable(a0) or Iterator.canIterate(a0) or hasNextFn(a0)))
        {
            return startReporter(.spec, args);
        }
        if (comptime feat.streams) {
            defer Builtins.release(args);
            const s = allocator.create(NodeStreamObj) catch @panic("out of memory");
            s.* = .{
                .role = .transform,
                .writable_object_mode = true,
                .readable_object_mode = false,
                .transform_hook = V.makeCall(.{
                    .code = specStreamHook(false),
                    .arity = 3,
                    .named = 0,
                    .env = null,
                }),
                .flush_hook = V.makeCall(.{
                    .code = specStreamHook(true),
                    .arity = 1,
                    .named = 0,
                    .env = null,
                }),
            };
            StreamRuntime.all_streams.append(allocator, s) catch @panic("out of memory");
            return Collection.makeNodeStream(s);
        }
        return startReporter(.spec, args);
    }
};
// @jex-rt:end
