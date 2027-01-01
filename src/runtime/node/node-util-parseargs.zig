// Native node:util parseArgs runtime implementation (ARC and --no-arc compatible).
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const NodeParseArgsRun = _zls.NodeParseArgsRun;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const ShapeTable = _zls.ShapeTable;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var argv: []const [:0]const u8 = &.{};
var pending: ?V = null;
// @jex-zls:end

// @jex-rt:begin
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
                _ = throwFmt(
                    "ERR_INVALID_ARG_TYPE",
                    "The \"options.{s}.default\" property must be an instance of Array",
                    .{name},
                );
                return false;
            }
            for (def_v.asCol().items, 0..) |el, i| {
                if (!matchesOptKind(kind, el)) {
                    _ = throwFmt(
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.{s}.default[{d}]\" property must be of type {s}",
                        .{ name, i, expected },
                    );
                    return false;
                }
            }
            return true;
        }
        if (!matchesOptKind(kind, def_v)) {
            _ = throwFmt(
                "ERR_INVALID_ARG_TYPE",
                "The \"options.{s}.default\" property must be of type {s}",
                .{ name, expected },
            );
            return false;
        }
        return true;
    }

    fn parseOptSpec(cfg: *Config, name: []const u8, raw_v: V) bool {
        if (!isPlainObj(raw_v)) {
            _ = throwFmt(
                "ERR_INVALID_ARG_TYPE",
                "The \"options.{s}\" property must be of type object",
                .{name},
            );
            return false;
        }
        const o = raw_v.asCol();
        const type_sl = o.lookup("type") orelse {
            _ = throwFmt(
                "ERR_INVALID_ARG_TYPE",
                "The \"options.{s}.type\" property must be ('string|boolean')",
                .{name},
            );
            return false;
        };
        if (!type_sl.*.isStr()) {
            _ = throwFmt(
                "ERR_INVALID_ARG_TYPE",
                "The \"options.{s}.type\" property must be ('string|boolean')",
                .{name},
            );
            return false;
        }
        const kind: OptType = if (eq(u8, type_sl.asStr().bytes, "boolean"))
            .boolean
        else if (eq(u8, type_sl.asStr().bytes, "string"))
            .string
        else {
            _ = throwFmt(
                "ERR_INVALID_ARG_TYPE",
                "The \"options.{s}.type\" property must be ('string|boolean')",
                .{name},
            );
            return false;
        };
        var short_opt: ?[]const u8 = null;
        if (o.lookup("short")) |sh_sl| {
            if (!sh_sl.*.isUndef()) {
                if (!sh_sl.*.isStr()) {
                    _ = throwFmt(
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.{s}.short\" property must be of type string",
                        .{name},
                    );
                    return false;
                }
                const sh = sh_sl.asStr().bytes;
                if (!isValidShort(sh)) {
                    _ = throwFmt(
                        "ERR_INVALID_ARG_VALUE",
                        "The property 'options.{s}.short' must be a single character and not '-'",
                        .{name},
                    );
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
            for (argv[1..]) |a| {
                cfg.input_args.append(allocator, a) catch @panic("out of memory");
            }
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
        if (!parseBoolField(obj, "allowPositionals", !cfg.strict, &cfg.allow_positionals)) {
            return false;
        }
        if (!parseBoolField(obj, "allowNegative", false, &cfg.allow_negative)) return false;
        if (!parseBoolField(obj, "tokens", false, &cfg.tokens)) return false;
        if (obj.lookup("args")) |asl| {
            if (asl.*.isUndef()) {
                appendDefaultArgv(cfg);
            } else {
                if (!asl.*.isCol() or asl.asCol().kind != .array) {
                    _ = throwCode(
                        "ERR_INVALID_ARG_TYPE",
                        "The \"args\" argument must be an instance of Array",
                    );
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
                    if (!parseOptSpec(cfg, pairs[pos].asStr().bytes, pairs[pos + 1])) {
                        return false;
                    }
                }
            }
        }
        return true;
    }

    const setVal = NodeParseArgsRun.setVal;
    const pushOptToken = NodeParseArgsRun.pushOptToken;
    const addPositional = NodeParseArgsRun.addPositional;
    const consumeStringNext = NodeParseArgsRun.consumeStringNext;
    const handleLongOpt = NodeParseArgsRun.handleLongOpt;
    const handleShortGroup = NodeParseArgsRun.handleShortGroup;
    const applyDefaults = NodeParseArgsRun.applyDefaults;
    const buildResult = NodeParseArgsRun.buildResult;
    const parseArgs = NodeParseArgsRun.parseArgs;
};
// @jex-rt:end
