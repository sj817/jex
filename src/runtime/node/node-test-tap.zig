// TAP output formatting and subtree flushing helpers for node:test.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const NodeUtil = _zls.NodeUtil;
const RtHelpers = _zls.RtHelpers;
const TestNode = _zls.TestNode;
const V = _zls.V;
const std = _zls.std;
var allocator: std.mem.Allocator = undefined;
var output: *std.Io.Writer = undefined;
// @jex-zls:end

pub const TestTap = struct {
    fn writeStatus(depth: usize, ok: bool, name: []const u8, tag: []const u8, detail: []const u8) void {
        for (0..depth) |_| output.writeAll("  ") catch @panic("stdout");
        const sep: []const u8 =
            if (detail.len == 0)
                ""
            else if (tag.len > 0)
                " "
            else
                ": ";
        const status = if (ok) "ok - " else "not ok - ";
        output.print("{s}{s}{s}{s}{s}\n", .{ status, name, tag, sep, detail }) catch
            @panic("stdout");
        output.flush() catch @panic("stdout");
    }

    fn flushSubtree(node: *TestNode) void {
        for (node.children.items) |ch| flushSubtree(ch);
        if (node.f.reported or node.f.filtered) return;
        node.f.reported = true;
        if (node.skip_mode == .todo) {
            return writeStatus(node.depth, true, node.name, " # TODO", node.skip_msg);
        }
        if (node.f.body_failed or node.f.child_failed) {
            return writeStatus(node.depth, false, node.name, "", node.body_err);
        }
        const is_skip = node.skip_mode == .skip;
        writeStatus(
            node.depth,
            true,
            node.name,
            if (is_skip)
                " # SKIP"
            else if (node.f.is_ef)
                " # EXPECTED FAILURE"
            else
                "",
            if (is_skip) node.skip_msg else "",
        );
    }

    fn flushParentReady(parent: *TestNode) void {
        var cur: ?*const TestNode = parent;
        while (cur) |n| {
            const par = n.parent orelse break;
            if (par.reported_idx >= par.children.items.len or par.children.items[par.reported_idx] != n) {
                return;
            }
            cur = par;
        }
        while (parent.reported_idx < parent.children.items.len and
            parent.children.items[parent.reported_idx].phase == .done) : (parent.reported_idx += 1)
        {
            flushSubtree(parent.children.items[parent.reported_idx]);
        }
    }

    fn formatError(err_v: V) []u8 {
        defer err_v.drop();
        const s = NodeUtil.inspectToString(err_v, false);
        defer s.drop();
        return RtHelpers.dupeBytes(allocator, s.asStr().bytes);
    }
};
