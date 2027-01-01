// console.table formatting and ASCII table rendering.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const ConsoleExtra = _zls.ConsoleExtra;
const LangOps = _zls.LangOps;
const NodeUtil = _zls.NodeUtil;
const Objects = _zls.Objects;
const RtHelpers = _zls.RtHelpers;
const V = _zls.V;
const WebGlobals = _zls.WebGlobals;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const ConsoleExtraTable = struct {
    const eq = std.mem.eql;
    const TableData = ConsoleExtra.TableData;
    fn displayWidth(s: []const u8) usize {
        var count: usize = 0;
        var i: usize = 0;
        while (i < s.len) {
            const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 1;
            i += @min(n, s.len - i);
            count += 1;
        }

        return count;
    }

    fn appendBorder(
        out: *std.ArrayList(u8),
        widths: []const usize,
        left: []const u8,
        mid: []const u8,
        right: []const u8,
    ) void {
        out.appendSlice(allocator, left) catch @panic("out of memory");
        for (widths, 0..) |w, ci| {
            if (ci > 0) out.appendSlice(allocator, mid) catch @panic("out of memory");
            for (0..w + 2) |_| out.appendSlice(allocator, "─") catch @panic("out of memory");
        }

        out.appendSlice(allocator, right) catch @panic("out of memory");
    }

    fn appendTableRow(out: *std.ArrayList(u8), widths: []const usize, cells: []const []u8) void {
        out.appendSlice(allocator, "│ ") catch @panic("out of memory");
        for (widths, 0..) |w, ci| {
            if (ci > 0) out.appendSlice(allocator, " │ ") catch @panic("out of memory");
            const cell: []const u8 = if (ci < cells.len) cells[ci] else "";
            out.appendSlice(allocator, cell) catch @panic("out of memory");
            const cw = displayWidth(cell);
            if (w > cw) {
                for (0..w - cw) |_| out.append(allocator, ' ') catch @panic("out of memory");
            }
        }

        out.appendSlice(allocator, " │") catch @panic("out of memory");
    }

    fn renderTableAlloc(tbl: *const TableData) []u8 {
        const ncols = tbl.headers.items.len;
        const widths = allocator.alloc(usize, ncols) catch @panic("out of memory");
        defer allocator.free(widths);

        for (tbl.headers.items, 0..) |h, ci| widths[ci] = displayWidth(h);
        for (tbl.rows.items) |row| {
            for (row.items, 0..) |cell, ci| widths[ci] = @max(widths[ci], displayWidth(cell));
        }

        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);

        appendBorder(&out, widths, "┌", "┬", "┐");
        out.append(allocator, '\n') catch @panic("out of memory");
        appendTableRow(&out, widths, tbl.headers.items);
        out.append(allocator, '\n') catch @panic("out of memory");
        appendBorder(&out, widths, "├", "┼", "┤");
        out.append(allocator, '\n') catch @panic("out of memory");
        for (tbl.rows.items) |row| {
            appendTableRow(&out, widths, row.items);
            out.append(allocator, '\n') catch @panic("out of memory");
        }

        appendBorder(&out, widths, "└", "┴", "┘");
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
    }

    fn inspectCellAlloc(v: V) []u8 {
        const s = NodeUtil.inspectToString(v, true);
        defer s.drop();

        return RtHelpers.dupeBytes(allocator, s.asStr().bytes);
    }

    fn ensureCol(tbl: *TableData, name: []const u8) usize {
        for (tbl.headers.items[1..], 1..) |h, i| if (eq(u8, h, name)) return i;
        tbl.headers.append(allocator, RtHelpers.dupeBytes(allocator, name)) catch @panic("out of memory");
        return tbl.headers.items.len - 1;
    }

    fn setCell(tbl: *TableData, row_idx: usize, col_idx: usize, text: []u8) void {
        const row = &tbl.rows.items[row_idx];
        while (row.items.len <= col_idx) row.append(allocator, &.{}) catch @panic("out of memory");
        RtHelpers.freeBytes(allocator, row.items[col_idx]);
        row.items[col_idx] = text;
    }

    fn extractColsFilter(cols_arg: V, out: *std.ArrayList([]u8)) bool {
        if (cols_arg.isUndef()) return true;
        if (!cols_arg.isCol() or cols_arg.asCol().kind != .array) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"properties\" argument must be an instance of Array",
            );
            return false;
        }

        for (cols_arg.asCol().items) |item| {
            const s = WebGlobals.toStringOwned(item);
            var dup = false;
            for (out.items) |prev| if (eq(u8, prev, s)) {
                dup = true;
                break;
            };
            if (dup) {
                allocator.free(s);
            } else {
                out.append(allocator, s) catch @panic("out of memory");
            }
        }

        return true;
    }

    fn fillRowObject(tbl: *TableData, row_idx: usize, item: V, filter: ?[]const []u8) bool {
        const c = item.asCol();
        if (filter) |cols| {
            for (cols) |col_name| {
                const ci = ensureCol(tbl, col_name);
                if (c.kind == .array) {
                    if (Objects.arrayIndex(col_name)) |ai| {
                        if (ai < c.items.len) {
                            setCell(tbl, row_idx, ci, inspectCellAlloc(c.items[ai]));
                        }
                    }
                } else if (LangOps.hasOwnPublic(c, col_name)) {
                    const pv = LangOps.readOwnProp(item, col_name) orelse V.undef;
                    defer pv.drop();

                    if (pending != null) return false;
                    setCell(tbl, row_idx, ci, inspectCellAlloc(pv));
                }
            }

            return true;
        }

        if (c.kind == .array) {
            for (c.items, 0..) |el, ai| {
                const kv = Objects.indexKey(ai);
                defer kv.drop();

                setCell(tbl, row_idx, ensureCol(tbl, kv.asStr().bytes), inspectCellAlloc(el));
            }

            return true;
        }

        const keys = Objects.ownVisibleKeys(c, c.is_error);
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }

        for (keys) |kv| {
            const pv = LangOps.readOwnProp(item, kv.asStr().bytes) orelse V.undef;
            defer pv.drop();

            if (pending != null) return false;
            setCell(tbl, row_idx, ensureCol(tbl, kv.asStr().bytes), inspectCellAlloc(pv));
        }

        return true;
    }

    fn populateRows(
        tbl: *TableData,
        row_keys: []const []u8,
        row_vals: []const V,
        filter: ?[]const []u8,
    ) bool {
        tbl.headers.append(
            allocator,
            RtHelpers.dupeBytes(allocator, "(index)"),
        ) catch @panic("out of memory");
        var prim_cells: std.ArrayList([]u8) = .empty;
        defer {
            for (prim_cells.items) |s| RtHelpers.freeBytes(allocator, s);
            prim_cells.deinit(allocator);
        }

        for (0..row_vals.len) |_| prim_cells.append(allocator, &.{}) catch @panic("out of memory");
        var has_primitives = false;
        for (row_keys, row_vals, 0..) |rk, item, ri| {
            var row: std.ArrayList([]u8) = .empty;
            row.append(allocator, RtHelpers.dupeBytes(allocator, rk)) catch @panic("out of memory");
            tbl.rows.append(allocator, row) catch @panic("out of memory");
            const is_obj_kind = item.isCol() and
                (item.asCol().kind == .object or item.asCol().kind == .array);
            const is_obj = is_obj_kind and !item.asCol().is_class;
            if (filter == null and !is_obj) {
                has_primitives = true;
                prim_cells.items[ri] = inspectCellAlloc(item);
            } else if (is_obj) {
                if (!fillRowObject(tbl, ri, item, filter)) return false;
            } else if (filter) |cols| {
                for (cols) |col_name| _ = ensureCol(tbl, col_name);
            }
        }

        if (has_primitives) {
            const vcol = tbl.headers.items.len;
            tbl.headers.append(
                allocator,
                RtHelpers.dupeBytes(allocator, "Values"),
            ) catch @panic("out of memory");
            for (prim_cells.items, 0..) |*cell, ri| {
                if (cell.*.len > 0) {
                    setCell(tbl, ri, vcol, cell.*);
                    cell.* = &.{};
                }
            }
        }

        return true;
    }

    fn formatTableAlloc(data: V, cols_arg: V) ?[]u8 {
        var filter_cols: std.ArrayList([]u8) = .empty;
        defer {
            for (filter_cols.items) |s| allocator.free(s);
            filter_cols.deinit(allocator);
        }

        if (!extractColsFilter(cols_arg, &filter_cols)) return null;
        const is_table_kind = data.isCol() and
            (data.asCol().kind == .array or data.asCol().kind == .object);
        if (!is_table_kind or data.asCol().is_class) {
            const s = NodeUtil.format(&.{data.read()});
            defer s.drop();

            return allocator.dupe(u8, s.asStr().bytes) catch @panic("out of memory");
        }

        var row_keys: std.ArrayList([]u8) = .empty;
        defer {
            for (row_keys.items) |k| RtHelpers.freeBytes(allocator, k);
            row_keys.deinit(allocator);
        }

        var row_vals: std.ArrayList(V) = .empty;
        defer {
            Builtins.release(row_vals.items);
            row_vals.deinit(allocator);
        }

        const c = data.asCol();
        if (c.kind == .array) {
            for (c.items, 0..) |item, i| {
                const kv = Objects.indexKey(i);
                defer kv.drop();

                row_keys.append(
                    allocator,
                    RtHelpers.dupeBytes(allocator, kv.asStr().bytes),
                ) catch @panic("out of memory");
                row_vals.append(allocator, item.read()) catch @panic("out of memory");
            }
        } else {
            const keys = Objects.ownVisibleKeys(c, c.is_error);
            defer {
                Builtins.release(keys);
                allocator.free(keys);
            }

            for (keys) |kv| {
                const val = LangOps.readOwnProp(data, kv.asStr().bytes) orelse V.undef;
                if (pending != null) {
                    val.drop();
                    return null;
                }

                row_keys.append(
                    allocator,
                    RtHelpers.dupeBytes(allocator, kv.asStr().bytes),
                ) catch @panic("out of memory");
                row_vals.append(allocator, val) catch @panic("out of memory");
            }
        }

        var tbl: TableData = .{};
        defer tbl.deinit();

        const filter_slice: ?[]const []u8 = if (cols_arg.isUndef())
            null
        else
            filter_cols.items;
        if (!populateRows(&tbl, row_keys.items, row_vals.items, filter_slice)) return null;
        return renderTableAlloc(&tbl);
    }
};
