// Native node:child_process async exec/execFile wrappers (NodeCpAsync).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const BufferBuiltin = _zls.BufferBuiltin;
const BufferEncoding = _zls.BufferEncoding;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const ChildProcessObj = _zls.ChildProcessObj;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const NodeChildProcess = _zls.NodeChildProcess;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const fail = _zls.fail;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end

pub const NodeCpAsync = struct {
    const eq = std.mem.eql;

    fn badType(msg: []const u8) V {
        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", msg);
    }

    fn encodeEncTag(enc: ?BufferEncoding) V {
        if (enc) |e| {
            return num(@floatFromInt(@intFromEnum(e)));
        }
        return V.nil;
    }

    fn decodeEncTag(v: V) ?BufferEncoding {
        if (!v.isNum()) return null;
        return @enumFromInt(@as(usize, @intFromFloat(v.asNum())));
    }

    fn parseExecEncoding(opts_v: V, ok: *bool) ?BufferEncoding {
        ok.* = true;
        if (opts_v.isUndef() or opts_v.isNil()) return .utf8;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            _ = badType("The \"options\" argument must be of type object");
            ok.* = false;
            return null;
        }
        const slot = opts_v.asCol().lookup("encoding") orelse return .utf8;
        if (slot.*.isUndef() or slot.*.isNil()) return .utf8;
        if (slot.*.isStr() and std.ascii.eqlIgnoreCase(slot.asStr().bytes, "buffer")) {
            return null;
        }
        if (BufferBuiltin.parseEncoding(slot.*)) |enc| return enc;
        _ = Flow.throwError("TypeError", "Unknown encoding");
        ok.* = false;
        return null;
    }

    fn makeExecOptions(opts_v: V) V {
        var pack: Pack = .{};
        defer pack.free();
        var has_shell_str = false;
        if (opts_v.isCol() and opts_v.asCol().kind == .object) {
            opts_v.asCol().ensurePairs();
            const items = opts_v.asCol().items;
            var i: usize = 0;
            while (i < items.len) : (i += 2) {
                if (items[i].isStr() and eq(u8, items[i].asStr().bytes, "shell")) {
                    if (items[i + 1].isStr() and items[i + 1].asStr().bytes.len > 0) {
                        has_shell_str = true;
                        pack.field(items[i].read(), items[i + 1].read());
                    }
                    continue;
                }
                pack.field(items[i].read(), items[i + 1].read());
            }
        }
        if (!has_shell_str) pack.field(str("shell"), boolean(true));
        return Collection.make(false, pack.values.items);
    }

    fn formatEmpty(enc: ?BufferEncoding) V {
        if (enc != null) return str("");
        const empty = allocator.alloc(u8, 0) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(empty, true);
    }

    fn concatChunks(arr_col: *Collection, enc: ?BufferEncoding) V {
        var total: usize = 0;
        for (arr_col.items) |item| total += item.asCol().data.bytes.?.len;
        const raw = allocator.alloc(u8, total) catch @panic("out of memory");
        var pos: usize = 0;
        for (arr_col.items) |item| {
            const slice = item.asCol().data.bytes.?.slice();
            @memcpy(raw[pos..][0..slice.len], slice);
            pos += slice.len;
        }
        if (enc) |e| {
            defer allocator.free(raw);
            return BufferBuiltin.decodeBytes(raw, e);
        }
        return BufferBuiltin.makeFromRaw(raw, true);
    }

    fn makeExecError(cmd: []const u8, code_v: V, sig_v: V) V {
        const msg = std.fmt.allocPrint(
            allocator,
            "Command failed: {s}",
            .{cmd},
        ) catch @panic("out of memory");
        const killed = !sig_v.isNil() and !sig_v.isUndef();
        const err_v = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    code_v.read(),
            str("killed"),  boolean(killed),
            str("signal"),  sig_v.read(),
            str("cmd"),     RtHelpers.makeStr(cmd),
        });
        err_v.asCol().is_error = true;
        return err_v;
    }

    fn onData(frame: Frame) V {
        defer frame.releaseExtra(1);
        const chunk = Builtins.arg(frame.args, 0);
        if (chunk.isCol() and chunk.asCol().kind == .bytes) {
            frame.env[0].asCol().pushItem(chunk);
        } else chunk.drop();
        return .undef;
    }

    fn onError(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err_v = Builtins.arg(frame.args, 0);
        const done_col = frame.env[0].asCol();
        if (done_col.items[0].asBool()) {
            err_v.drop();
            return .undef;
        }
        done_col.items[0] = boolean(true);
        const enc = decodeEncTag(frame.env[2]);
        frame.env[1].asCall().call(&.{ err_v, formatEmpty(enc), formatEmpty(enc) }).drop();
        return .undef;
    }

    fn onClose(frame: Frame) V {
        defer frame.releaseExtra(2);
        const code_v = Builtins.arg(frame.args, 0);
        defer code_v.drop();
        const sig_v = Builtins.arg(frame.args, 1);
        defer sig_v.drop();
        const done_col = frame.env[0].asCol();
        if (done_col.items[0].asBool()) return .undef;
        done_col.items[0] = boolean(true);
        const enc = decodeEncTag(frame.env[2]);
        const failed = (!code_v.isNum() or code_v.asNum() != 0.0) or (!sig_v.isNil() and !sig_v.isUndef());
        const err_v: V = if (failed)
            makeExecError(frame.env[5].asStr().bytes, code_v, sig_v)
        else
            V.nil;
        const out_v = concatChunks(frame.env[3].asCol(), enc);
        const err_out_v = concatChunks(frame.env[4].asCol(), enc);
        frame.env[1].asCall().call(&.{ err_v, out_v, err_out_v }).drop();
        return .undef;
    }

    fn attachCallback(cp_obj: *ChildProcessObj, cmd_v: V, cb_v: V, enc: ?BufferEncoding) void {
        const out_chunks = Collection.make(true, &.{});
        defer out_chunks.drop();
        const err_chunks = Collection.make(true, &.{});
        defer err_chunks.drop();
        const done_flag = Collection.make(true, &.{boolean(false)});
        defer done_flag.drop();
        const enc_v = encodeEncTag(enc);
        const on_stdout = Callable.make(onData, 1, 0, &.{out_chunks.read()});
        const on_stderr = Callable.make(onData, 1, 0, &.{err_chunks.read()});
        const on_error = Callable.make(onError, 1, 0, &.{ done_flag.read(), cb_v.read(), enc_v });
        const close_env = &.{
            done_flag.read(),
            cb_v.read(),
            enc_v,
            out_chunks.read(),
            err_chunks.read(),
            cmd_v.read(),
        };
        const on_close = Callable.make(onClose, 2, 0, close_env);
        inline for (.{ .{ 1, on_stdout }, .{ 2, on_stderr } }) |p| {
            if (cp_obj.stdioCol(p[0])) |col| {
                col.data.child_stream.?.data_listeners.append(allocator, p[1]) catch @panic("out of memory");
                col.data.child_stream.?.flushBuffered();
            } else p[1].drop();
        }
        cp_obj.listeners[2].add(on_error, false);
        on_error.drop();
        cp_obj.listeners[1].add(on_close, false);
        on_close.drop();
    }

    fn checkCbArg(v: V, cb_out: *V) bool {
        if (v.isCall()) {
            cb_out.* = v;
            return true;
        }
        if (v.isUndef() or v.isNil()) return true;
        _ = badType("The \"callback\" argument must be of type function");
        return false;
    }

    fn exec(args: []const V) V {
        if (!use_arc) fail("child_process.exec requires ARC");
        defer Builtins.release(args);
        const cmd_v = Builtins.arg(args, 0);
        if (!cmd_v.isStr()) return badType("The \"command\" argument must be of type string");
        const a1 = Builtins.arg(args, 1);
        var opts_v: V = .undef;
        var cb_v: V = .undef;
        if (a1.isCall()) cb_v = a1 else {
            opts_v = a1;
            if (!checkCbArg(Builtins.arg(args, 2), &cb_v)) return .undef;
        }
        var enc_ok = true;
        const enc = parseExecEncoding(opts_v, &enc_ok);
        if (!enc_ok) return .undef;
        var spawn_args = [2]V{ cmd_v.read(), makeExecOptions(opts_v) };
        const cp_v = NodeChildProcess.spawn(&spawn_args);
        if (pending == null and cp_v.isCol() and cb_v.isCall()) {
            attachCallback(cp_v.asCol().data.child_process.?, cmd_v, cb_v, enc);
        }
        return cp_v;
    }

    fn execFile(args: []const V) V {
        if (!use_arc) fail("child_process.execFile requires ARC");
        defer Builtins.release(args);
        const file_v = Builtins.arg(args, 0);
        if (!file_v.isStr()) return badType("The \"file\" argument must be of type string");
        var idx: usize = 1;
        var args_v: V = .undef;
        var opts_v: V = .undef;
        var cb_v: V = .undef;
        const p1 = Builtins.arg(args, idx);

        if (p1.isCol() and p1.asCol().kind == .array) {
            args_v = p1;
            idx += 1;
        } else if ((p1.isUndef() or p1.isNil()) and args.len > idx + 1) idx += 1;
        const p2 = Builtins.arg(args, idx);
        if (p2.isCall()) {
            cb_v = p2;
        } else if ((p2.isCol() and p2.asCol().kind == .object) or p2.isUndef() or p2.isNil()) {
            if (p2.isCol()) opts_v = p2;
            if (!checkCbArg(Builtins.arg(args, idx + 1), &cb_v)) return .undef;
        } else return badType("The \"options\" argument must be of type object");
        var enc_ok = true;
        const enc = parseExecEncoding(opts_v, &enc_ok);

        if (!enc_ok) return .undef;
        var spawn_args = [3]V{ file_v.read(), args_v.read(), opts_v.read() };
        const cp_v = NodeChildProcess.spawn(&spawn_args);
        if (pending == null and cp_v.isCol() and cb_v.isCall()) {
            attachCallback(cp_v.asCol().data.child_process.?, file_v, cb_v, enc);
        }
        return cp_v;
    }
};
