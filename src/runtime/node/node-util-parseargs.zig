// Native node:util parseArgs runtime implementation (ARC and --no-arc compatible).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Objects = _zls.Objects;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var pending: ?V = null;
// @jex-zls:end
pub const NodeParseArgs = struct {
    const eq = std.mem.eql;
    const OptType = enum { boolean, string };

    const OptSpec = struct {
        name: []const u8,
        kind: OptType,
        short: ?[]const u8 = null,
        multiple: bool = false,
        default_val: V = .undef,
    };

    const ValSlot = struct {
        name: []const u8,
        is_array: bool,
        single: V = .undef,
        list: std.ArrayList(V) = .empty,

        fn deinit(self: *ValSlot) void {
            if (self.is_array) {
                for (self.list.items) |v| v.drop();
                self.list.deinit(allocator);
            } else {
                self.single.drop();
            }
        }
    };

    const Config = struct {
        strict: bool = true,
        allow_positionals: bool = false,
        allow_negative: bool = false,
        tokens: bool = false,
        opts: std.ArrayList(OptSpec) = .empty,
        input_args: std.ArrayList([]const u8) = .empty,

        fn deinit(self: *Config) void {
            self.opts.deinit(allocator);
            self.input_args.deinit(allocator);
        }
        fn findLong(self: *const Config, name: []const u8) ?*const OptSpec {
            for (self.opts.items) |*spec| {
                if (eq(u8, spec.name, name)) return spec;
            }
            return null;
        }
        fn findShort(self: *const Config, ch: []const u8) ?*const OptSpec {
            for (self.opts.items) |*spec| {
                if (spec.short) |sh| {
                    if (eq(u8, sh, ch)) return spec;
                }
            }
            return null;
        }
    };

    const ParseState = struct {
        cfg: *const Config,
        vals: std.ArrayList(ValSlot) = .empty,
        positionals: std.ArrayList(V) = .empty,
        tokens: std.ArrayList(V) = .empty,

        fn deinit(self: *ParseState) void {
            for (self.vals.items) |*slot| slot.deinit();
            self.vals.deinit(allocator);
            for (self.positionals.items) |v| v.drop();
            self.positionals.deinit(allocator);
            for (self.tokens.items) |v| v.drop();
            self.tokens.deinit(allocator);
        }
        fn findSlot(self: *ParseState, name: []const u8) ?*ValSlot {
            for (self.vals.items) |*slot| {
                if (eq(u8, slot.name, name)) return slot;
            }
            return null;
        }
    };

    fn throwCode(code: []const u8, msg: []const u8) V {
        return RtHelpers.throwCodeError("TypeError", code, msg);
    }
    fn throwFmt(code: []const u8, comptime fmt_s: []const u8, vals: anytype) V {
        const msg = std.fmt.allocPrint(allocator, fmt_s, vals) catch @panic("out of memory");
        const err = Collection.make(false, &.{
            str("name"),    str("TypeError"),
            str("message"), String.adopt(msg),
            str("code"),    str(code),
        });
        err.asCol().is_error = true;
        pending = err;
        return .undef;
    }
    fn isPlainObj(v: V) bool {
        return v.isCol() and v.asCol().kind == .object and !v.asCol().is_class;
    }
    fn isOptionLike(s: []const u8) bool {
        return s.len > 1 and s[0] == '-';
    }
    fn isValidShort(s: []const u8) bool {
        if (s.len == 0 or eq(u8, s, "-")) return false;
        const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return false;
        return n == s.len and n <= 3;
    }
    fn parseBoolField(obj: *Collection, key: []const u8, default_val: bool, out: *bool) bool {
        const sl = obj.lookup(key) orelse {
            out.* = default_val;
            return true;
        };
        if (sl.*.isUndef()) {
            out.* = default_val;
            return true;
        }
        if (!sl.*.isBool()) {
            _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"{s}\" argument must be of type boolean", .{key});
            return false;
        }
        out.* = sl.asBool();
        return true;
    }
    fn matchesOptKind(kind: OptType, v: V) bool {
        return switch (kind) {
            .boolean => v.isBool(),
            .string => v.isStr(),
        };
    }
    fn validateDefault(name: []const u8, kind: OptType, multiple: bool, def_v: V) bool {
        if (def_v.isUndef()) return true;
        const expected = if (kind == .boolean) "boolean" else "string";
        if (multiple) {
            if (!def_v.isCol() or def_v.asCol().kind != .array) {
                _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}.default\" property must be an instance of Array", .{name});
                return false;
            }
            for (def_v.asCol().items, 0..) |el, i| {
                if (!matchesOptKind(kind, el)) {
                    _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}.default[{d}]\" property must be of type {s}", .{ name, i, expected });
                    return false;
                }
            }
            return true;
        }
        if (!matchesOptKind(kind, def_v)) {
            _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}.default\" property must be of type {s}", .{ name, expected });
            return false;
        }
        return true;
    }
    fn parseOptSpec(cfg: *Config, name: []const u8, raw_v: V) bool {
        if (!isPlainObj(raw_v)) {
            _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}\" property must be of type object", .{name});
            return false;
        }
        const o = raw_v.asCol();
        const type_sl = o.lookup("type") orelse {
            _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}.type\" property must be ('string|boolean')", .{name});
            return false;
        };
        if (!type_sl.*.isStr()) {
            _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}.type\" property must be ('string|boolean')", .{name});
            return false;
        }
        const kind: OptType = if (eq(u8, type_sl.asStr().bytes, "boolean"))
            .boolean
        else if (eq(u8, type_sl.asStr().bytes, "string"))
            .string
        else {
            _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}.type\" property must be ('string|boolean')", .{name});
            return false;
        };
        var short_opt: ?[]const u8 = null;
        if (o.lookup("short")) |sh_sl| {
            if (!sh_sl.*.isUndef()) {
                if (!sh_sl.*.isStr()) {
                    _ = throwFmt("ERR_INVALID_ARG_TYPE", "The \"options.{s}.short\" property must be of type string", .{name});
                    return false;
                }
                const sh = sh_sl.asStr().bytes;
                if (!isValidShort(sh)) {
                    _ = throwFmt("ERR_INVALID_ARG_VALUE", "The property 'options.{s}.short' must be a single character and not '-'", .{name});
                    return false;
                }
                if (cfg.findShort(sh) != null) {
                    _ = throwFmt("ERR_INVALID_ARG_VALUE", "Short option '-{s}' is already defined", .{sh});
                    return false;
                }
                short_opt = sh;
            }
        }
        var mult = false;
        if (!parseBoolField(o, "multiple", false, &mult)) return false;
        const def_v: V = if (o.lookup("default")) |dsl| dsl.* else .undef;
        if (!validateDefault(name, kind, mult, def_v)) return false;
        cfg.opts.append(allocator, .{
            .name = name,
            .kind = kind,
            .short = short_opt,
            .multiple = mult,
            .default_val = def_v,
        }) catch @panic("out of memory");
        return true;
    }
    fn appendDefaultArgv(cfg: *Config) void {
        if (argv.len > 1) {
            for (argv[1..]) |a| cfg.input_args.append(allocator, a) catch @panic("out of memory");
        }
    }
    fn parseConfig(args: []const V, cfg: *Config) bool {
        const cfg_v = Builtins.arg(args, 0);
        if (cfg_v.isUndef()) {
            appendDefaultArgv(cfg);
            return true;
        }
        if (!isPlainObj(cfg_v)) {
            _ = throwCode("ERR_INVALID_ARG_TYPE", "The \"config\" argument must be of type object");
            return false;
        }
        const obj = cfg_v.asCol();
        if (!parseBoolField(obj, "strict", true, &cfg.strict)) return false;
        if (!parseBoolField(obj, "allowPositionals", !cfg.strict, &cfg.allow_positionals)) return false;
        if (!parseBoolField(obj, "allowNegative", false, &cfg.allow_negative)) return false;
        if (!parseBoolField(obj, "tokens", false, &cfg.tokens)) return false;
        if (obj.lookup("args")) |asl| {
            if (asl.*.isUndef()) {
                appendDefaultArgv(cfg);
            } else {
                if (!asl.*.isCol() or asl.asCol().kind != .array) {
                    _ = throwCode("ERR_INVALID_ARG_TYPE", "The \"args\" argument must be an instance of Array");
                    return false;
                }
                for (asl.asCol().items) |el| {
                    if (!el.isStr()) {
                        _ = throwCode("ERR_INVALID_ARG_TYPE", "The \"args\" elements must be of type string");
                        return false;
                    }
                    cfg.input_args.append(allocator, el.asStr().bytes) catch @panic("out of memory");
                }
            }
        } else appendDefaultArgv(cfg);
        if (obj.lookup("options")) |osl| {
            if (!osl.*.isUndef()) {
                if (!isPlainObj(osl.*)) {
                    _ = throwCode("ERR_INVALID_ARG_TYPE", "The \"options\" argument must be of type object");
                    return false;
                }
                const opt_obj = osl.asCol();
                var pbuf: [ShapeTable.max_dense_props * 2]V = undefined;
                const pairs: []const V = if (opt_obj.isDense()) blk: {
                    var kbuf: [ShapeTable.max_dense_props]V = undefined;
                    const n = ShapeTable.fillKeys(opt_obj.shape_id, kbuf[0..opt_obj.items.len]);
                    for (0..n) |j| {
                        pbuf[j * 2] = kbuf[j];
                        pbuf[j * 2 + 1] = opt_obj.items[j];
                    }
                    break :blk pbuf[0 .. n * 2];
                } else opt_obj.items;
                const order = Objects.ownIndices(pairs);
                defer allocator.free(order);
                for (order) |pos| {
                    if (!parseOptSpec(cfg, pairs[pos].asStr().bytes, pairs[pos + 1])) return false;
                }
            }
        }
        return true;
    }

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
            state.vals.append(allocator, .{ .name = name, .is_array = true, .list = list }) catch @panic("out of memory");
        } else {
            state.vals.append(allocator, .{ .name = name, .is_array = false, .single = val }) catch @panic("out of memory");
        }
    }
    fn pushOptToken(state: *ParseState, name: []const u8, raw_name: []const u8, idx: usize, val: ?[]const u8, inline_val: ?bool) void {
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
            _ = throwFmt("ERR_PARSE_ARGS_UNEXPECTED_POSITIONAL", "Unexpected argument '{s}'. This command does not take positional arguments", .{value});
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
    fn consumeStringNext(state: *ParseState, spec: *const OptSpec, raw_name: []const u8, idx: usize, consumed_next: *bool) bool {
        const inp = state.cfg.input_args.items;
        if (idx + 1 >= inp.len) {
            if (state.cfg.strict) {
                _ = throwFmt("ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "Option '{s} <value>' argument missing", .{raw_name});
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
        const inline_str: ?[]const u8 = if (has_inline) body[eq_pos.? + 1 ..] else null;
        const raw_name = arg[0 .. 2 + opt_name.len];
        const exact = cfg.findLong(opt_name);
        if (exact == null and cfg.allow_negative and std.mem.startsWith(u8, opt_name, "no-")) {
            const pos_name = opt_name[3..];
            if (cfg.findLong(pos_name)) |pos_spec| {
                if (pos_spec.kind == .boolean) {
                    if (inline_str != null) {
                        if (cfg.strict) {
                            _ = throwFmt("ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "Option '--{s}' does not take an argument", .{pos_spec.name});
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
                        _ = throwFmt("ERR_PARSE_ARGS_INVALID_OPTION_VALUE", "Option '{s}' does not take an argument", .{raw_name});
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
                state.vals.append(allocator, .{ .name = spec.name, .is_array = true, .list = list }) catch @panic("out of memory");
            } else {
                state.vals.append(allocator, .{ .name = spec.name, .is_array = false, .single = spec.default_val.read() }) catch @panic("out of memory");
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
