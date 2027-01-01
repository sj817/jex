// Native ES2015 Symbol primitive object, global registry and well-known symbols.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const CallableProps = _zls.CallableProps;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const ProxyOps = _zls.ProxyOps;
const String = _zls.String;
const V = _zls.V;
const fail = _zls.fail;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const SymbolObj = struct {
    id: u64,
    desc: ?[]u8,

    fn create(id: u64, desc: ?[]const u8) *SymbolObj {
        const obj = allocator.create(SymbolObj) catch @panic("out of memory");
        const owned: ?[]u8 = if (desc) |s|
            allocator.dupe(u8, s) catch @panic("out of memory")
        else
            null;
        obj.* = .{ .id = id, .desc = owned };
        return obj;
    }

    fn clone(self: *const SymbolObj) *SymbolObj {
        return create(self.id, self.desc);
    }

    fn deinit(self: *SymbolObj) void {
        if (self.desc) |s| allocator.free(s);
        allocator.destroy(self);
    }

    fn toStringAlloc(self: *const SymbolObj) []u8 {
        const d = self.desc orelse "";
        return std.mem.concat(allocator, u8, &.{ "Symbol(", d, ")" }) catch @panic("out of memory");
    }
};

pub const SymbolRuntime = struct {
    const ITERATOR_ID: u64 = 1;
    const ASYNC_ITERATOR_ID: u64 = 2;
    const TO_STRING_TAG_ID: u64 = 3;
    const DISPOSE_ID: u64 = 4;
    const ASYNC_DISPOSE_ID: u64 = 5;
    const HAS_INSTANCE_ID: u64 = 6;
    const SPECIES_ID: u64 = 7;
    const TO_PRIMITIVE_ID: u64 = 8;

    const TextSlice = struct { slice: []const u8, owned: bool };

    var next_id: u64 = 100;
    var global_reg: std.StringHashMapUnmanaged(u64) = .empty;
    var rev_reg: std.AutoHashMapUnmanaged(u64, []const u8) = .empty;

    fn make(obj: *SymbolObj) V {
        return Collection.makePtr(.symbol, "symbol", obj);
    }

    fn cleanup() void {
        var it = global_reg.keyIterator();
        while (it.next()) |key_ptr| {
            allocator.free(key_ptr.*);
        }
        global_reg.deinit(allocator);
        rev_reg.deinit(allocator);
        global_reg = .empty;
        rev_reg = .empty;
    }

    fn makeWellKnown(comptime id: u64, comptime name: []const u8) V {
        return make(SymbolObj.create(id, name));
    }

    fn allocArgText(v: V, stack_buf: *[64]u8) ?TextSlice {
        if (v.isCol() and v.asCol().kind == .symbol) {
            _ = Flow.throwError("TypeError", "Cannot convert a Symbol value to a string");
            return null;
        }
        if (v.isStr()) return .{ .slice = v.asStr().bytes, .owned = false };
        if (comptime feat.bigint) {
            if (v.isCol() and v.asCol().kind == .bigint) {
                return .{ .slice = v.asCol().data.bigint.?.toDecimalAlloc(), .owned = true };
            }
        }
        return .{ .slice = Builtins.asText(v, stack_buf), .owned = false };
    }

    fn call(args: []const V) V {
        defer Builtins.release(args);
        const d = Builtins.arg(args, 0);
        if (d.isUndef()) {
            next_id += 1;
            return make(SymbolObj.create(next_id, null));
        }
        var buf: [64]u8 = undefined;
        const text = allocArgText(d, &buf) orelse return .undef;
        defer if (text.owned) allocator.free(text.slice);
        next_id += 1;
        return make(SymbolObj.create(next_id, text.slice));
    }

    fn forKey(args: []const V) V {
        defer Builtins.release(args);
        const k = Builtins.arg(args, 0);
        var buf: [64]u8 = undefined;
        const text = allocArgText(k, &buf) orelse return .undef;
        defer if (text.owned) allocator.free(text.slice);
        if (global_reg.get(text.slice)) |existing_id| {
            return make(SymbolObj.create(existing_id, text.slice));
        }
        next_id += 1;
        const id = next_id;
        const owned_key = allocator.dupe(u8, text.slice) catch @panic("out of memory");
        global_reg.put(allocator, owned_key, id) catch @panic("out of memory");
        rev_reg.put(allocator, id, owned_key) catch @panic("out of memory");
        return make(SymbolObj.create(id, owned_key));
    }

    fn keyFor(args: []const V) V {
        defer Builtins.release(args);
        const s = Builtins.arg(args, 0);
        if (!s.isCol() or s.asCol().kind != .symbol) {
            return Flow.throwError("TypeError", "Symbol.keyFor requires a symbol argument");
        }
        const k = rev_reg.get(s.asCol().data.symbol.?.id) orelse return .undef;
        return String.adopt(allocator.dupe(u8, k) catch @panic("out of memory"));
    }

    fn getProperty(sym: *const SymbolObj, name: []const u8) V {
        if (std.mem.eql(u8, name, "description")) {
            if (sym.desc) |d| {
                return String.adopt(allocator.dupe(u8, d) catch @panic("out of memory"));
            }
            return .undef;
        }
        if (std.mem.eql(u8, name, "toString") or std.mem.eql(u8, name, "valueOf")) {
            fail("Symbol methods require direct calls");
        }
        return .undef;
    }

    fn method(comptime name: []const u8, base: V, args: []const V) V {
        _ = args;
        if (comptime std.mem.eql(u8, name, "toString")) {
            return String.adopt(base.asCol().data.symbol.?.toStringAlloc());
        }
        if (comptime std.mem.eql(u8, name, "valueOf")) return base.read();
        fail("unsupported Symbol method");
    }

    fn getOwnPropertySymbols(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj.isNil() or obj.isUndef()) {
            return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        }
        if (comptime feat.proxy) {
            if (ProxyOps.isProxy(obj)) {
                const keys = ProxyOps.trapOwnKeys(obj) orelse return .undef;
                defer allocator.free(keys);
                var out_p: std.ArrayList(V) = .empty;
                defer out_p.deinit(allocator);
                for (keys) |k| {
                    if (k.isCol() and k.asCol().kind == .symbol) {
                        out_p.append(allocator, k) catch @panic("out of memory");
                    } else k.drop();
                }
                return Collection.make(true, out_p.items);
            }
        }
        const target_c: ?*Collection = if (obj.isCall())
            CallableProps.getProps(obj.asCall())
        else if (obj.isCol() and obj.asCol().kind == .object)
            obj.asCol()
        else
            null;
        const c = target_c orelse return Collection.make(true, &.{});
        const sym_c: *Collection = sym_blk: {
            if (c.isDense()) {
                break :sym_blk c.props orelse return Collection.make(true, &.{});
            }
            if (c.items.len == 0 and c.props != null) {
                break :sym_blk c.props.?;
            }
            break :sym_blk c;
        };
        var out_items: std.ArrayList(V) = .empty;
        defer out_items.deinit(allocator);
        const items = sym_c.items;
        var i: usize = 0;
        while (i < items.len) : (i += 2) {
            const key = items[i];
            if (key.isCol() and key.asCol().kind == .symbol) {
                out_items.append(allocator, key.read()) catch @panic("out of memory");
            }
        }
        return Collection.make(true, out_items.items);
    }
};
