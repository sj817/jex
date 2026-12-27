const std = @import("std");
// Literal and argv bytes outlive all calls. Only concatenation and explicit
// copies own storage. In no-ARC builds no counter is allocated or updated.
const String = struct {
    bytes: []const u8,
    owner: if (use_arc) ?*usize else bool = if (use_arc) null else false,

    fn concat(left: []const u8, right: []const u8) V {
        const bytes = std.mem.concat(allocator, u8, &.{ left, right }) catch @panic("out of memory");
        var s = String{ .bytes = bytes };
        if (use_arc) {
            const count = allocator.create(usize) catch @panic("out of memory");
            count.* = 1;
            s.owner = count;
        } else s.owner = true;
        if (report_memory) {
            allocated += 1;
            live_bytes += bytes.len;
            peak_bytes = @max(peak_bytes, live_bytes);
        }
        return .{ .str = s };
    }
};
var allocated: usize = 0;
var freed: usize = 0;
var live_bytes: usize = 0;
var peak_bytes: usize = 0;

// Each expression yields one owned value. Calls consume their arguments
// and return ownership to the caller. Reading a slot preserves the slot.
const V = union(enum) {
    undef,
    nil,
    num: f64,
    boolean: bool,
    str: String,

    fn read(v: V) V {
        if (v != .str) return v;
        if (use_arc) {
            if (v.str.owner) |count| count.* += 1;
        } else if (v.str.owner) return String.concat(v.str.bytes, "");
        return v;
    }
    fn drop(v: V) void {
        if (v != .str) return;
        if (use_arc) {
            const count = v.str.owner orelse return;
            count.* -= 1;
            if (count.* != 0) return;
            allocator.destroy(count);
        } else if (!v.str.owner) return;
        if (report_memory) {
            freed += 1;
            live_bytes -= v.str.bytes.len;
        }
        allocator.free(v.str.bytes);
    }
    fn replace(slot: *V, next: V) void {
        slot.drop();
        slot.* = next;
    }

    fn truth(v: V) bool {
        defer v.drop();
        return switch (v) {
            .nil, .undef => false,
            .num => |x| x != 0 and !std.math.isNan(x),
            .boolean => |x| x,
            .str => |s| s.bytes.len > 0,
        };
    }
    fn number(v: V) f64 {
        defer v.drop();
        return switch (v) {
            .num => |x| x,
            .boolean => |b| if (b) 1 else 0,
            .nil => 0,
            .undef => std.math.nan(f64),
            .str => fail("string coercion"),
        };
    }
    fn equal(a: V, b: V) bool {
        defer a.drop();
        defer b.drop();
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .nil, .undef => true,
            .num => |n| n == b.num,
            .boolean => |x| x == b.boolean,
            .str => |s| std.mem.eql(u8, s.bytes, b.str.bytes),
        };
    }
    fn text(v: V, buf: *[64]u8) []const u8 {
        return switch (v) {
            .undef => "undefined",
            .nil => "null",
            .boolean => |b| if (b) "true" else "false",
            .str => |s| s.bytes,
            .num => |n| blk: {
                if (std.math.isNan(n)) return "NaN";
                if (std.math.isInf(n)) return if (n < 0) "-Infinity" else "Infinity";
                if (n == 0) return if (std.math.signbit(n)) "-0" else "0";
                if (@abs(n) >= 1e21 or @abs(n) < 1e-6) {
                    const s = std.fmt.bufPrint(buf, "{e}", .{n}) catch unreachable;
                    const i = std.mem.indexOfScalar(u8, s, 'e') orelse return s;
                    if (s[i + 1] == '-' or s[i + 1] == '+') return s;
                    std.mem.copyBackwards(u8, buf[i + 2 .. s.len + 1], s[i + 1 ..]);
                    buf[i + 1] = '+';
                    break :blk buf[0 .. s.len + 1];
                }
                break :blk std.fmt.bufPrint(buf, "{d}", .{n}) catch unreachable;
            },
        };
    }
};
fn fail(msg: []const u8) noreturn {
    std.debug.print("Jex 0.1 unsupported: {s}\n", .{msg});
    std.process.exit(2);
}
fn num(n: f64) V {
    return .{ .num = n };
}
fn boolean(b: bool) V {
    return .{ .boolean = b };
}
fn str(s: []const u8) V {
    return .{ .str = .{ .bytes = s } };
}
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
fn plus(a: V, b: V) V {
    if (a != .str and b != .str) return num(a.number() + b.number());
    defer a.drop();
    defer b.drop();
    var x: [64]u8 = undefined;
    var y: [64]u8 = undefined;
    const sa = if (a == .num and a.num == 0) "0" else a.text(&x);
    const sb = if (b == .num and b.num == 0) "0" else b.text(&y);
    return String.concat(sa, sb);
}
fn log(values: []const V) V {
    var buf: [64]u8 = undefined;
    for (values, 0..) |v, i| {
        defer v.drop();
        if (i > 0) output.writeByte(' ') catch @panic("stdout");
        output.writeAll(v.text(&buf)) catch @panic("stdout");
    }
    output.writeByte('\n') catch @panic("stdout");
    output.flush() catch @panic("stdout");
    return .undef;
}
var argv: []const [:0]const u8 = &.{};
fn argument(i: usize) V {
    return if (i < argv.len) str(argv[i]) else .undef;
}
pub fn main(init: std.process.Init) !void {
    allocator = init.gpa;
    argv = try init.minimal.args.toSlice(init.arena.allocator());
    var buf: [4096]u8 = undefined;
    var file = std.Io.File.Writer.init(.stdout(), init.io, &buf);
    output = &file.interface;
    entry().drop();
    if (report_memory) {
        std.debug.print("JEX_MEMORY mode={s} allocated={d} freed={d} live_bytes={d} peak_bytes={d}\n", .{ if (use_arc) "arc" else "no-arc", allocated, freed, live_bytes, peak_bytes });
        if (allocated != freed or live_bytes != 0) std.process.exit(3);
    }
}
