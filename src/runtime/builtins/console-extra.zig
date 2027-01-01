// Extended console.* helpers: count, countReset, group, groupCollapsed, groupEnd, and table.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const ConsoleExtraTable = _zls.ConsoleExtraTable;
const ConsoleObj = _zls.ConsoleObj;
const NodeConsole = _zls.NodeConsole;
const NodeUtil = _zls.NodeUtil;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const ConsoleExtra = struct {
    const eq = std.mem.eql;
    const CountEntry = struct { label: []u8, count: usize };

    const TableData = struct {
        headers: std.ArrayList([]u8) = .empty,
        rows: std.ArrayList(std.ArrayList([]u8)) = .empty,

        fn deinit(self: *TableData) void {
            for (self.headers.items) |h| RtHelpers.freeBytes(allocator, h);
            self.headers.deinit(allocator);
            for (self.rows.items) |*row| {
                for (row.items) |cell| RtHelpers.freeBytes(allocator, cell);
                row.deinit(allocator);
            }

            self.rows.deinit(allocator);
        }
    };

    var counts: std.ArrayList(CountEntry) = .empty;
    var group_depth: usize = 0;

    fn cleanup() void {
        for (counts.items) |e| allocator.free(e.label);
        counts.deinit(allocator);
        counts = .empty;
        group_depth = 0;
    }

    fn findCount(list: *const std.ArrayList(CountEntry), label: []const u8) ?usize {
        for (list.items, 0..) |e, i| if (eq(u8, e.label, label)) return i;
        return null;
    }

    fn bumpCount(list: *std.ArrayList(CountEntry), label: []u8) usize {
        if (findCount(list, label)) |idx| {
            allocator.free(label);
            list.items[idx].count += 1;
            return list.items[idx].count;
        }

        list.append(allocator, .{ .label = label, .count = 1 }) catch @panic("out of memory");
        return 1;
    }

    fn indentTextAlloc(depth: usize, text: []const u8) []u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        const pad = depth * 2;
        var start: usize = 0;
        while (true) {
            for (0..pad) |_| out.append(allocator, ' ') catch @panic("out of memory");
            const nl = if (std.mem.indexOfScalar(u8, text[start..], '\n')) |rel|
                start + rel
            else
                null;
            const end = nl orelse text.len;
            out.appendSlice(allocator, text[start..end]) catch @panic("out of memory");
            if (nl == null) break;
            out.append(allocator, '\n') catch @panic("out of memory");
            start = end + 1;
        }

        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn writeIndented(is_err: bool, depth: usize, text: []const u8) void {
        if (depth == 0) return WebGlobals.writeLine(text, is_err);
        const indented = indentTextAlloc(depth, text);
        defer allocator.free(indented);

        WebGlobals.writeLine(indented, is_err);
    }

    fn globalCount(args: []const V) V {
        defer Builtins.release(args);

        const label = WebGlobals.timerLabel(Builtins.arg(args, 0));
        const copy = allocator.dupe(u8, label) catch @panic("out of memory");
        defer allocator.free(copy);

        const n = bumpCount(&counts, label);
        const line = std.fmt.allocPrint(allocator, "{s}: {d}", .{ copy, n }) catch @panic("out of memory");
        defer allocator.free(line);

        writeIndented(false, group_depth, line);
        return .undef;
    }

    fn globalCountReset(args: []const V) V {
        defer Builtins.release(args);

        const label = WebGlobals.timerLabel(Builtins.arg(args, 0));
        defer allocator.free(label);

        if (findCount(&counts, label)) |idx| {
            const removed = counts.orderedRemove(idx);
            allocator.free(removed.label);
            return .undef;
        }

        const msg = std.fmt.allocPrint(
            allocator,
            "Count for '{s}' does not exist",
            .{label},
        ) catch @panic("out of memory");
        defer allocator.free(msg);

        writeIndented(true, group_depth, msg);
        return .undef;
    }

    fn globalGroup(args: []const V) V {
        if (args.len > 0) {
            const txt = NodeUtil.format(args);
            defer txt.drop();

            writeIndented(false, group_depth, txt.asStr().bytes);
        }

        group_depth += 1;
        return .undef;
    }

    fn globalGroupEnd(args: []const V) V {
        defer Builtins.release(args);

        if (group_depth > 0) group_depth -= 1;
        return .undef;
    }

    fn globalTable(args: []const V) V {
        defer Builtins.release(args);

        const txt = formatTableAlloc(Builtins.arg(args, 0), Builtins.arg(args, 1)) orelse return .undef;
        defer allocator.free(txt);

        writeIndented(false, group_depth, txt);
        return .undef;
    }

    fn globalClear(args: []const V) V {
        defer Builtins.release(args);

        return .undef;
    }

    fn globalTrace(args: []const V) V {
        const txt = NodeUtil.format(args);
        defer txt.drop();

        if (txt.asStr().bytes.len == 0) {
            writeIndented(true, group_depth, "Trace");
            return .undef;
        }

        const line = String.concat("Trace: ", txt.asStr().bytes);
        defer line.drop();

        writeIndented(true, group_depth, line.asStr().bytes);
        return .undef;
    }

    fn globalDirxml(args: []const V) V {
        return WebGlobals.consoleLog(args, false);
    }

    fn objCount(c: *ConsoleObj, args: []const V) V {
        const label = WebGlobals.timerLabel(Builtins.arg(args, 0));
        const copy = allocator.dupe(u8, label) catch @panic("out of memory");
        defer allocator.free(copy);

        const n = bumpCount(&c.counts, label);
        const line = std.fmt.allocPrint(allocator, "{s}: {d}", .{ copy, n }) catch @panic("out of memory");
        defer allocator.free(line);

        NodeConsole.writeLineTo(c, c.stdout_col, line);
        return .undef;
    }

    fn objCountReset(c: *ConsoleObj, args: []const V) V {
        const label = WebGlobals.timerLabel(Builtins.arg(args, 0));
        defer allocator.free(label);

        if (findCount(&c.counts, label)) |idx| {
            const removed = c.counts.orderedRemove(idx);
            allocator.free(removed.label);
            return .undef;
        }

        const msg = std.fmt.allocPrint(
            allocator,
            "Count for '{s}' does not exist",
            .{label},
        ) catch @panic("out of memory");
        defer allocator.free(msg);

        NodeConsole.writeLineTo(c, c.stderr_col, msg);
        return .undef;
    }

    fn objGroup(c: *ConsoleObj, args: []const V) V {
        if (args.len > 0) {
            const txt = NodeConsole.formatBorrowed(args);
            defer txt.drop();

            NodeConsole.writeLineTo(c, c.stdout_col, txt.asStr().bytes);
        }

        c.group_depth += 1;
        return .undef;
    }

    fn objGroupEnd(c: *ConsoleObj) V {
        if (c.group_depth > 0) c.group_depth -= 1;
        return .undef;
    }

    fn objTable(c: *ConsoleObj, args: []const V) V {
        const txt = formatTableAlloc(Builtins.arg(args, 0), Builtins.arg(args, 1)) orelse return .undef;
        defer allocator.free(txt);

        NodeConsole.writeLineTo(c, c.stdout_col, txt);
        return .undef;
    }

    const displayWidth = ConsoleExtraTable.displayWidth;
    const appendBorder = ConsoleExtraTable.appendBorder;
    const appendTableRow = ConsoleExtraTable.appendTableRow;
    const renderTableAlloc = ConsoleExtraTable.renderTableAlloc;
    const inspectCellAlloc = ConsoleExtraTable.inspectCellAlloc;
    const ensureCol = ConsoleExtraTable.ensureCol;
    const setCell = ConsoleExtraTable.setCell;
    const extractColsFilter = ConsoleExtraTable.extractColsFilter;
    const fillRowObject = ConsoleExtraTable.fillRowObject;
    const populateRows = ConsoleExtraTable.populateRows;
    const formatTableAlloc = ConsoleExtraTable.formatTableAlloc;
};
