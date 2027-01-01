// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const ArrayExtras = _zls.ArrayExtras;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const ShapeTableExtras = struct {
    const max_ae_free: usize = 128;
    var ae_free: ?*ArrayExtras = null;
    var ae_free_count: usize = 0;

    fn cleanupArrayExtras() void {
        while (ae_free) |ex| {
            ae_free = @as(*?*ArrayExtras, @ptrCast(@alignCast(ex))).*;
            allocator.destroy(ex);
        }
        ae_free_count = 0;
    }

    fn acquireArrayExtras() *ArrayExtras {
        if (ae_free) |ex| {
            ae_free = @as(*?*ArrayExtras, @ptrCast(@alignCast(ex))).*;
            ae_free_count -= 1;
            ex.* = .{};
            return ex;
        }
        const ex = allocator.create(ArrayExtras) catch @panic("out of memory");
        ex.* = .{};
        return ex;
    }

    fn releaseArrayExtras(ex: *ArrayExtras) void {
        if (ex.match_input) |v| v.drop();
        if (ex.match_groups) |v| v.drop();
        if (ex.template_raw) |v| v.drop();
        if (ae_free_count < max_ae_free) {
            @as(*?*ArrayExtras, @ptrCast(@alignCast(ex))).* = ae_free;
            ae_free = ex;
            ae_free_count += 1;
            return;
        }
        allocator.destroy(ex);
    }
};
