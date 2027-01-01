// Weak constructor registry for ES2025 helpers.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const feat = _zls.feat;
const Callable = _zls.Callable;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const GlobalStatics = _zls.GlobalStatics;
const LangOps = _zls.LangOps;
const Objects = _zls.Objects;
const RegexEscape = _zls.RegexEscape;
const SetExtra = _zls.SetExtra;
const V = _zls.V;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const Es2025ExtraCtor = struct {
    const WeakCtor = struct {
        proto_id: u64,
        env: *Collection,
        code: *const fn (Frame) V,
        arity: u16,
        fn_kind: Callable.FnKind,
    };

    var weak_ctors: std.ArrayList(WeakCtor) = .empty;

    fn cleanupWeakCtors() void {
        weak_ctors.deinit(allocator);
        weak_ctors = .empty;
    }

    fn onProtoFreed(id: u64) void {
        var i: usize = weak_ctors.items.len;
        while (i > 0) {
            i -= 1;
            const e = weak_ctors.items[i];
            if (e.proto_id == id or e.env.id == id) _ = weak_ctors.swapRemove(i);
        }
    }

    fn registerWeakCtor(proto: *Collection, c: Callable) void {
        const env = c.env orelse return;
        for (weak_ctors.items) |*e| {
            if (e.proto_id == proto.id) {
                e.* = .{
                    .proto_id = proto.id,
                    .env = env,
                    .code = c.code,
                    .arity = c.arity,
                    .fn_kind = c.fn_kind,
                };
                proto.has_weak = true;
                env.has_weak = true;
                return;
            }
        }

        weak_ctors.append(
            allocator,
            .{ .proto_id = proto.id, .env = env, .code = c.code, .arity = c.arity, .fn_kind = c.fn_kind },
        ) catch @panic("out of memory");
        proto.has_weak = true;
        env.has_weak = true;
    }

    fn lookupWeakCtor(proto_id: u64) ?V {
        for (weak_ctors.items) |e| {
            if (e.proto_id == proto_id) {
                return V.makeCall(.{
                    .code = e.code,
                    .arity = e.arity,
                    .named = 0,
                    .env = e.env.read().asCol(),
                    .fn_kind = e.fn_kind,
                });
            }
        }

        return null;
    }

    fn detachProtoCtor(owner_env: *Collection, value: V) bool {
        if (!use_arc or !value.isCol() or value.asCol().kind != .object) return false;
        const proto = value.asCol();
        const ctor_slot = proto.lookup("constructor") orelse return false;
        if (!ctor_slot.*.isCall()) return false;
        const c = ctor_slot.asCall();
        const c_env = c.env orelse return false;
        if (c_env.id != owner_env.id) return false;
        const saved = ctor_slot.*;
        ctor_slot.* = .undef;
        Collection.epoch += 1;
        if (proto.reaches(owner_env)) {
            ctor_slot.* = saved;
            return false;
        }

        registerWeakCtor(proto, c);
        if (comptime feat.lang_ops) _ = LangOps.removeRawKey(proto, "constructor");
        saved.drop();
        return true;
    }

    fn tryAssignWeakCtor(proto: *Collection, value: V) bool {
        if (!use_arc or !value.isCall()) return false;
        const c = value.asCall();
        const p = CallableProps.getProps(c) orelse return false;
        const ps = p.lookup("prototype") orelse return false;
        if (!ps.*.isCol() or ps.asCol().id != proto.id) return false;
        registerWeakCtor(proto, c);
        value.drop();
        return true;
    }

    fn attachBoundCtor(c: Callable, proto: V, p: *Collection) void {
        if (!proto.isCol()) return;
        const pid = proto.asCol().id;
        inline for (.{ .{ 1, .arr }, .{ 2, .str_t }, .{ 3, .num_t }, .{ 7, .date } }) |m| {
            if (Objects.proto_sentinels[m[0]]) |s| {
                if (pid == s.id) {
                    return GlobalStatics.attachCommon(p, m[1]);
                }
            }
        }

        if (Objects.proto_sentinels[8]) |s| {
            if (pid == s.id) {
                return CallableProps.appendRaw(
                    p,
                    str("groupBy"),
                    GlobalStatics.wrapFn(SetExtra.mapGroupBy, 2, 185),
                );
            }
        }

        if (comptime feat.regex) {
            if (Objects.proto_sentinels[6]) |s| {
                if (pid == s.id) {
                    return CallableProps.appendRaw(
                        p,
                        str("escape"),
                        GlobalStatics.wrapFn(RegexEscape.escape, 1, 186),
                    );
                }
            }
        }

        if (Objects.proto_sentinels[0]) |s| {
            if (pid == s.id and pending == null) {
                const probe = c.call(&.{});
                if (pending != null) {
                    probe.drop();
                    Flow.caught().drop();
                    if (comptime feat.binary) {
                        const b2 = c.call(&.{str("")});
                        if (pending != null) {
                            Flow.caught().drop();
                        } else if (b2.isCol() and b2.asCol().kind == .bytes) GlobalStatics.attachCommon(
                            p,
                            .buf,
                        );
                        b2.drop();
                    }

                    return;
                }

                defer probe.drop();

                if (probe.isCol()) {
                    if (probe.asCol().kind == .object) {
                        GlobalStatics.attachObject(p);
                    } else if ((comptime feat.symbol) and probe.asCol().kind == .symbol)
                        GlobalStatics.attachCommon(p, .sym)
                    else if ((comptime feat.binary) and probe.asCol().kind == .bytes)
                        GlobalStatics.attachCommon(p, .u8a);
                }
            }
        }
    }
};
