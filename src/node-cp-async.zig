// Native node:child_process asynchronous exec and execFile built-ins (gated by feat.child_proc).
const NodeCpAsync = struct {
    const eq = std.mem.eql;

    fn encodeEncTag(enc: ?BufferEncoding) V {
        return if (enc) |e| num(@floatFromInt(@intFromEnum(e))) else V.nil;
    }

    fn decodeEncTag(v: V) ?BufferEncoding {
        if (v != .num) return null;
        return @enumFromInt(@as(usize, @intFromFloat(v.num)));
    }

    fn parseExecEncoding(opts_v: V, ok: *bool) ?BufferEncoding {
        ok.* = true;
        if (opts_v == .undef or opts_v == .nil) return .utf8;
        if (opts_v != .collection or opts_v.collection.kind != .object) {
            _ = RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
            ok.* = false;
            return null;
        }
        const slot = opts_v.collection.lookup("encoding") orelse return .utf8;
        if (slot.* == .undef or slot.* == .nil) return .utf8;
        if (slot.* == .str and std.ascii.eqlIgnoreCase(slot.str.bytes, "buffer")) return null;
        if (BufferBuiltin.parseEncoding(slot.*)) |enc| return enc;
        _ = Flow.throwError("TypeError", "Unknown encoding");
        ok.* = false;
        return null;
    }

    fn makeExecOptions(opts_v: V) V {
        var pack: Pack = .{};
        defer pack.free();
        var has_shell_str = false;
        if (opts_v == .collection and opts_v.collection.kind == .object) {
            const items = opts_v.collection.items;
            var i: usize = 0;
            while (i < items.len) : (i += 2) {
                if (items[i] == .str and eq(u8, items[i].str.bytes, "shell")) {
                    if (items[i + 1] == .str and items[i + 1].str.bytes.len > 0) {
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

    fn pushChunk(arr_col: *Collection, chunk: V) void {
        const len = arr_col.items.len;
        arr_col.items = allocator.realloc(arr_col.items, len + 1) catch @panic("out of memory");
        arr_col.items[len] = chunk;
    }

    fn formatEmpty(enc: ?BufferEncoding) V {
        if (enc != null) return str("");
        const raw = allocator.alloc(u8, 0) catch @panic("out of memory");
        return BufferBuiltin.makeFromRaw(raw, true);
    }

    fn concatChunks(arr_col: *Collection, enc: ?BufferEncoding) V {
        var total: usize = 0;
        for (arr_col.items) |item| total += item.collection.bytes.?.len;
        const raw = allocator.alloc(u8, total) catch @panic("out of memory");
        var pos: usize = 0;
        for (arr_col.items) |item| {
            const slice = item.collection.bytes.?.slice();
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
        const msg = std.fmt.allocPrint(allocator, "Command failed: {s}", .{cmd}) catch @panic("out of memory");
        const killed = sig_v != .nil and sig_v != .undef;
        const err_v = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    code_v.read(),
            str("killed"),  boolean(killed),
            str("signal"),  sig_v.read(),
            str("cmd"),     RtHelpers.makeStr(cmd),
        });
        err_v.collection.is_error = true;
        return err_v;
    }

    fn onData(frame: Frame) V {
        defer frame.releaseExtra(1);
        const chunk = Builtins.arg(frame.args, 0);
        if (chunk == .collection and chunk.collection.kind == .bytes) {
            pushChunk(frame.env[0].collection, chunk);
        } else {
            chunk.drop();
        }
        return .undef;
    }

    fn onError(frame: Frame) V {
        defer frame.releaseExtra(1);
        const err_v = Builtins.arg(frame.args, 0);
        const done_col = frame.env[0].collection;
        if (done_col.items[0].boolean) {
            err_v.drop();
            return .undef;
        }
        done_col.items[0] = boolean(true);
        const enc = decodeEncTag(frame.env[2]);
        const empty_out = formatEmpty(enc);
        const empty_err = formatEmpty(enc);
        frame.env[1].callable.call(&.{ err_v, empty_out, empty_err }).drop();
        return .undef;
    }

    fn onClose(frame: Frame) V {
        defer frame.releaseExtra(2);
        const code_v = Builtins.arg(frame.args, 0);
        defer code_v.drop();
        const sig_v = Builtins.arg(frame.args, 1);
        defer sig_v.drop();
        const done_col = frame.env[0].collection;
        if (done_col.items[0].boolean) return .undef;
        done_col.items[0] = boolean(true);
        const enc = decodeEncTag(frame.env[2]);
        const stdout_v = concatChunks(frame.env[3].collection, enc);
        const stderr_v = concatChunks(frame.env[4].collection, enc);
        const failed = (code_v != .num or code_v.num != 0.0) or (sig_v != .nil and sig_v != .undef);
        const err_v: V = if (failed) makeExecError(frame.env[5].str.bytes, code_v, sig_v) else V.nil;
        frame.env[1].callable.call(&.{ err_v, stdout_v, stderr_v }).drop();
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
        const on_close = Callable.make(onClose, 2, 0, &.{
            done_flag.read(),
            cb_v.read(),
            enc_v,
            out_chunks.read(),
            err_chunks.read(),
            cmd_v.read(),
        });
        const out_st = cp_obj.stdout_col.child_stream.?;
        out_st.data_listeners.append(allocator, on_stdout) catch @panic("out of memory");
        out_st.flushBuffered();
        const err_st = cp_obj.stderr_col.child_stream.?;
        err_st.data_listeners.append(allocator, on_stderr) catch @panic("out of memory");
        err_st.flushBuffered();
        cp_obj.error_listeners.append(allocator, on_error) catch @panic("out of memory");
        cp_obj.close_listeners.append(allocator, on_close) catch @panic("out of memory");
    }

    fn exec(args: []const V) V {
        if (!use_arc) fail("child_process.exec requires ARC");
        defer Builtins.release(args);
        const cmd_v = Builtins.arg(args, 0);
        if (cmd_v != .str) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"command\" argument must be of type string");
        }
        const a1 = Builtins.arg(args, 1);
        const a2 = Builtins.arg(args, 2);
        var opts_v: V = .undef;
        var cb_v: V = .undef;
        if (a1 == .callable) {
            cb_v = a1;
        } else {
            opts_v = a1;
            if (a2 == .callable) {
                cb_v = a2;
            } else if (a2 != .undef and a2 != .nil) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            }
        }
        var enc_ok = true;
        const enc = parseExecEncoding(opts_v, &enc_ok);
        if (!enc_ok) return .undef;
        const spawn_opts = makeExecOptions(opts_v);
        var spawn_args = [2]V{ cmd_v.read(), spawn_opts };
        const cp_v = NodeChildProcess.spawn(&spawn_args);
        if (pending != null or cp_v != .collection) return cp_v;
        if (cb_v == .callable) attachCallback(cp_v.collection.child_process.?, cmd_v, cb_v, enc);
        return cp_v;
    }

    fn execFile(args: []const V) V {
        if (!use_arc) fail("child_process.execFile requires ARC");
        defer Builtins.release(args);
        const file_v = Builtins.arg(args, 0);
        if (file_v != .str) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"file\" argument must be of type string");
        }
        var idx: usize = 1;
        var args_v: V = .undef;
        var opts_v: V = .undef;
        var cb_v: V = .undef;
        const p1 = Builtins.arg(args, idx);
        if (p1 == .collection and p1.collection.kind == .array) {
            args_v = p1;
            idx += 1;
        } else if ((p1 == .undef or p1 == .nil) and args.len > idx + 1) {
            idx += 1;
        }
        const p2 = Builtins.arg(args, idx);
        if (p2 == .callable) {
            cb_v = p2;
        } else if (p2 == .collection and p2.collection.kind == .object) {
            opts_v = p2;
            const p3 = Builtins.arg(args, idx + 1);
            if (p3 == .callable) {
                cb_v = p3;
            } else if (p3 != .undef and p3 != .nil) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            }
        } else if (p2 == .undef or p2 == .nil) {
            const p3 = Builtins.arg(args, idx + 1);
            if (p3 == .callable) {
                cb_v = p3;
            } else if (p3 != .undef and p3 != .nil) {
                return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"callback\" argument must be of type function");
            }
        } else {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
        }
        var enc_ok = true;
        const enc = parseExecEncoding(opts_v, &enc_ok);
        if (!enc_ok) return .undef;
        var spawn_args = [3]V{ file_v.read(), args_v.read(), opts_v.read() };
        const cp_v = NodeChildProcess.spawn(&spawn_args);
        if (pending != null or cp_v != .collection) return cp_v;
        if (cb_v == .callable) attachCallback(cp_v.collection.child_process.?, file_v, cb_v, enc);
        return cp_v;
    }
};
