// Native node:util parseArgs execution, option matching, and result assembly (NodeParseArgsRun).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodeParseArgs = _zls.NodeParseArgs;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

// @jex-rt:begin
pub const NodeParseArgsRun = struct {
    const eq = NodeParseArgs.eq;
    const OptType = NodeParseArgs.OptType;
    const OptSpec = NodeParseArgs.OptSpec;
    const ValSlot = NodeParseArgs.ValSlot;
    const Config = NodeParseArgs.Config;
    const ParseState = NodeParseArgs.ParseState;
    const throwCode = NodeParseArgs.throwCode;
    const throwFmt = NodeParseArgs.throwFmt;
    const isPlainObj = NodeParseArgs.isPlainObj;
    const isOptionLike = NodeParseArgs.isOptionLike;
    const isValidShort = NodeParseArgs.isValidShort;
    const parseConfig = NodeParseArgs.parseConfig;

    fn setVal(state: *ParseState, name: []const u8, multiple: bool, val: V) void {
        if (state.findSlot(name)) |slot| {
            if (slot.is_array) {
                slot.list.append(allocator, val) catch @panic("out of memory");
            } else {
                slot.single.replace(val);
            }
            return;
        }

        if (multiple) {
            var list: std.ArrayList(V) = .empty;
            list.append(allocator, val) catch @panic("out of memory");
            state.vals.append(allocator, .{ .name = name, .is_array = true, .list = list }) catch
                @panic("out of memory");
        } else {
            state.vals.append(allocator, .{ .name = name, .is_array = false, .single = val }) catch
                @panic("out of memory");
        }
    }

    fn pushOptToken(
        state: *ParseState,
        name: []const u8,
        raw_name: []const u8,
        idx: usize,
        val: ?[]const u8,
        inline_val: ?bool,
    ) void {
        if (!state.cfg.tokens) return;
        const val_v: V = if (val) |s| RtHelpers.makeStr(s) else .undef;
        const inl_v: V = if (inline_val) |b| boolean(b) else .undef;

        const tok = Collection.make(false, &.{
            str("kind"),        str("option"),
            str("name"),        RtHelpers.makeStr(name),
            str("rawName"),     RtHelpers.makeStr(raw_name),
            str("index"),       num(@floatFromInt(idx)),
            str("value"),       val_v,
            str("inlineValue"), inl_v,
        });
        state.tokens.append(allocator, tok) catch @panic("out of memory");
    }

    fn addPositional(state: *ParseState, value: []const u8, idx: usize) bool {
        if (!state.cfg.allow_positionals) {
            _ = throwFmt(
                "ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL",
                "Unexpected argument '{s}'. This command does not take positional arguments",
                .{value},
            );
            return false;
        }
        state.positionals.append(allocator, RtHelpers.makeStr(value)) catch @panic("out of memory");

        if (state.cfg.tokens) {
            const tok = Collection.make(false, &.{
                str("kind"),  str("positional"),
                str("index"), num(@floatFromInt(idx)),
                str("value"), RtHelpers.makeStr(value),
            });
            state.tokens.append(allocator, tok) catch @panic("out of memory");
        }

        return true;
    }

    fn consumeStringNext(
        state: *ParseState,
        spec: *const OptSpec,
        raw_name: []const u8,
        idx: usize,
        consumed_next: *bool,
    ) bool {
        const inp = state.cfg.input_args.items;
        if (idx + 1 >= inp.len) {
            if (state.cfg.strict) {
                _ = throwFmt(
                    "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
                    "Option '{s} <value>' argument missing",
                    .{raw_name},
                );
                return false;
            }
            setVal(state, spec.name, spec.multiple, boolean(true));
            pushOptToken(state, spec.name, raw_name, idx, null, null);

            return true;
        }
        const next_arg = inp[idx + 1];
        if (state.cfg.strict and isOptionLike(next_arg)) {
            _ = throwFmt("ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "Option '{s}' argument is ambiguous", .{raw_name});

            return false;
        }
        setVal(state, spec.name, spec.multiple, RtHelpers.makeStr(next_arg));
        pushOptToken(state, spec.name, raw_name, idx, next_arg, false);
        consumed_next.* = true;

        return true;
    }

    fn handleLongOpt(state: *ParseState, arg: []const u8, idx: usize, consumed_next: *bool) bool {
        const cfg = state.cfg;
        const body = arg[2..];
        const eq_pos = std.mem.indexOfScalar(u8, body, '=');

        const has_inline = eq_pos != null and eq_pos.? > 0;
        const opt_name = if (has_inline) body[0..eq_pos.?] else body;
        const inline_str: ?[]const u8 =
            if (has_inline)
                body[eq_pos.? + 1 ..]
            else
                null;
        const raw_name = arg[0 .. 2 + opt_name.len];

        const exact = cfg.findLong(opt_name);
        if (exact == null and cfg.allow_negative and std.mem.startsWith(u8, opt_name, "no-")) {
            const pos_name = opt_name[3..];
            if (cfg.findLong(pos_name)) |pos_spec| {
                if (pos_spec.kind == .boolean) {
                    if (inline_str != null) {
                        if (cfg.strict) {
                            _ = throwFmt(
                                "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
                                "Option '--{s}' does not take an argument",
                                .{pos_spec.name},
                            );
                            return false;
                        }
                    } else {
                        setVal(state, pos_spec.name, pos_spec.multiple, boolean(false));
                        pushOptToken(state, pos_spec.name, raw_name, idx, null, null);
                        return true;
                    }
                } else if (!cfg.strict and inline_str == null) {
                    setVal(state, pos_spec.name, pos_spec.multiple, boolean(false));
                    pushOptToken(state, pos_spec.name, raw_name, idx, null, null);
                    return true;
                }
            } else if (!cfg.strict and inline_str == null) {
                setVal(state, pos_name, false, boolean(false));
                pushOptToken(state, pos_name, raw_name, idx, null, null);
                return true;
            }
        }

        if (exact) |spec| {
            if (spec.kind == .boolean) {
                if (inline_str) |iv| {
                    if (cfg.strict) {
                        _ = throwFmt(
                            "ERR_PARSE_ARGS_INVALID_OPTION_VALUE",
                            "Option '{s}' does not take an argument",
                            .{raw_name},
                        );
                        return false;
                    }
                    setVal(state, spec.name, spec.multiple, RtHelpers.makeStr(iv));
                    pushOptToken(state, spec.name, raw_name, idx, iv, true);
                    return true;
                }
                setVal(state, spec.name, spec.multiple, boolean(true));
                pushOptToken(state, spec.name, raw_name, idx, null, null);
                return true;
            }

            if (inline_str) |iv| {
                setVal(state, spec.name, spec.multiple, RtHelpers.makeStr(iv));
                pushOptToken(state, spec.name, raw_name, idx, iv, true);
                return true;
            }

            return consumeStringNext(state, spec, raw_name, idx, consumed_next);
        }
        if (cfg.strict) {
            _ = throwFmt("ERR_PARSE_ARGS_UNKNOWN_OPTION", "Unknown option '{s}'", .{raw_name});
            return false;
        }
        if (inline_str) |iv| {
            setVal(state, opt_name, false, RtHelpers.makeStr(iv));
            pushOptToken(state, opt_name, raw_name, idx, iv, true);
        } else {
            setVal(state, opt_name, false, boolean(true));
            pushOptToken(state, opt_name, raw_name, idx, null, null);
        }
        return true;
    }

    fn handleShortGroup(state: *ParseState, arg: []const u8, idx: usize, consumed_next: *bool) bool {
        const cfg = state.cfg;
        var pos: usize = 1;
        while (pos < arg.len) {
            const clen = std.unicode.utf8ByteSequenceLength(arg[pos]) catch 1;
            const end = @min(pos + clen, arg.len);
            const ch = arg[pos..end];
            const rest = arg[end..];
            var raw_buf: [5]u8 = undefined;
            raw_buf[0] = '-';
            @memcpy(raw_buf[1..][0..ch.len], ch);
            const raw_name = raw_buf[0 .. 1 + ch.len];
            const spec_opt = cfg.findShort(ch);
            if (spec_opt == null) {
                if (cfg.strict) {
                    _ = throwFmt("ERR_PARSE_ARGS_UNKNOWN_OPTION", "Unknown option '{s}'", .{raw_name});
                    return false;
                }
                setVal(state, ch, false, boolean(true));
                pushOptToken(state, ch, raw_name, idx, null, null);
                pos = end;
                continue;
            }
            const spec = spec_opt.?;
            if (spec.kind == .boolean) {
                setVal(state, spec.name, spec.multiple, boolean(true));
                pushOptToken(state, spec.name, raw_name, idx, null, null);
                pos = end;
                continue;
            }
            if (rest.len > 0) {
                setVal(state, spec.name, spec.multiple, RtHelpers.makeStr(rest));
                pushOptToken(state, spec.name, raw_name, idx, rest, true);
                return true;
            }
            return consumeStringNext(state, spec, raw_name, idx, consumed_next);
        }
        return true;
    }

    fn applyDefaults(state: *ParseState) void {
        for (state.cfg.opts.items) |spec| {
            if (spec.default_val.isUndef()) continue;
            if (state.findSlot(spec.name) != null) continue;
            if (spec.multiple) {
                var list: std.ArrayList(V) = .empty;
                for (spec.default_val.asCol().items) |el| {
                    list.append(allocator, el.read()) catch @panic("out of memory");
                }
                state.vals.append(allocator, .{ .name = spec.name, .is_array = true, .list = list }) catch
                    @panic("out of memory");
            } else {
                state.vals.append(
                    allocator,
                    .{ .name = spec.name, .is_array = false, .single = spec.default_val.read() },
                ) catch
                    @panic("out of memory");
            }
        }
    }

    fn buildResult(state: *ParseState) V {
        var vpack: Pack = .{};
        defer vpack.free();
        for (state.vals.items) |*slot| {
            vpack.add(RtHelpers.makeStr(slot.name));
            if (slot.is_array) {
                vpack.add(Collection.make(true, slot.list.items));
                slot.list.items.len = 0;
            } else {
                vpack.add(slot.single);
                slot.single = .undef;
            }
        }
        const values_v = Collection.make(false, vpack.values.items);
        const pos_v = Collection.make(true, state.positionals.items);
        state.positionals.items.len = 0;
        if (state.cfg.tokens) {
            const tok_v = Collection.make(true, state.tokens.items);
            state.tokens.items.len = 0;
            return Collection.make(false, &.{
                str("values"),      values_v,
                str("positionals"), pos_v,
                str("tokens"),      tok_v,
            });
        }
        return Collection.make(false, &.{
            str("values"),      values_v,
            str("positionals"), pos_v,
        });
    }

    fn parseArgs(args: []const V) V {
        defer Builtins.release(args);
        var cfg: Config = .{};
        defer cfg.deinit();
        if (!parseConfig(args, &cfg)) return .undef;
        var state: ParseState = .{ .cfg = &cfg };
        defer state.deinit();
        const inp = cfg.input_args.items;
        var idx: usize = 0;
        while (idx < inp.len) {
            const arg = inp[idx];
            if (eq(u8, arg, "--")) {
                if (cfg.tokens) {
                    const tok = Collection.make(false, &.{
                        str("kind"),  str("option-terminator"),
                        str("index"), num(@floatFromInt(idx)),
                    });
                    state.tokens.append(allocator, tok) catch @panic("out of memory");
                }
                idx += 1;
                while (idx < inp.len) : (idx += 1) {
                    if (!addPositional(&state, inp[idx], idx)) return .undef;
                }
                break;
            }
            if (arg.len <= 1 or arg[0] != '-') {
                if (!addPositional(&state, arg, idx)) return .undef;
                idx += 1;
                continue;
            }
            var consumed_next = false;
            const ok = if (arg[1] == '-')
                handleLongOpt(&state, arg, idx, &consumed_next)
            else
                handleShortGroup(&state, arg, idx, &consumed_next);
            if (!ok) return .undef;
            idx += if (consumed_next) @as(usize, 2) else 1;
        }
        applyDefaults(&state);
        return buildResult(&state);
    }
};
// @jex-rt:end
