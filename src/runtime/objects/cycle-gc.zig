// Intrusive Bacon-Rajan local cycle collector with CallableObj trial refcounts.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const CallableObj = _zls.CallableObj;
const Collection = _zls.Collection;
const CycleGcSweep = _zls.CycleGcSweep;
const V = _zls.V;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const CycleGc = struct {
    pub const BLACK: u8 = 0;
    pub const GRAY: u8 = 1;
    pub const WHITE: u8 = 2;
    pub const PURPLE: u8 = 3;

    // Stored in Collection.inline_bucket bits 3..5 so @sizeOf(Collection) stays 96B.
    pub const COLOR_SHIFT: u3 = 3;
    pub const COLOR_MASK: u8 = 0x18;
    pub const PURPLE_BIT: u8 = 0x20;
    pub const META_MASK: u8 = COLOR_MASK | PURPLE_BIT;

    const CALL_TRIAL_FLAG: u32 = 0x8000_0000;
    const CALL_TRIAL_MASK: u32 = 0x7FFF_FFFF;
    const STATIC_IMMORTAL: u32 = std.math.maxInt(u32);

    const static_cap: usize = 4096;
    pub const min_threshold: usize = 2048;
    pub const max_threshold: usize = 65536;
    pub var threshold: usize = min_threshold;

    var purple_buf: [static_cap]*Collection = undefined;
    var purple_len: usize = 0;
    var purple_dyn: std.ArrayListUnmanaged(*Collection) = .empty;
    var trial_rc: std.AutoHashMapUnmanaged(*Collection, u32) = .empty;
    var call_touched: std.ArrayListUnmanaged(*CallableObj) = .empty;
    var white_buf: std.ArrayListUnmanaged(*Collection) = .empty;
    pub var collecting: bool = false;

    pub inline fn color(c: *const Collection) u8 {
        return (c.inline_bucket & COLOR_MASK) >> COLOR_SHIFT;
    }

    pub inline fn setColor(c: *Collection, col: u8) void {
        c.inline_bucket = (c.inline_bucket & ~COLOR_MASK) | ((col & 0x03) << COLOR_SHIFT);
    }

    pub inline fn inPurple(c: *const Collection) bool {
        return (c.inline_bucket & PURPLE_BIT) != 0;
    }

    pub inline fn setInPurple(c: *Collection, v: bool) void {
        if (v) {
            c.inline_bucket |= PURPLE_BIT;
        } else {
            c.inline_bucket &= ~PURPLE_BIT;
        }
    }

    pub inline fn clearMeta(c: *Collection) void {
        c.inline_bucket &= ~META_MASK;
    }

    pub fn isAcyclic(c: *const Collection) bool {
        if (c.props != null) return false;
        return switch (c.kind) {
            .date,
            .bigint,
            .symbol,
            .regexp,
            .bytes,
            .url,
            .search_params,
            .text_codec,
            .crypto_hash,
            .crypto_cipher,
            .crypto_key,
            .crypto_sign,
            .crypto_ecdh,
            .crypto_dh,
            .x509_cert,
            .net_blocklist,
            .net_sockaddr,
            .async_local,
            .test_ctx,
            .headers,
            .http_server_res,
            .array_buffer,
            .typed_array,
            .data_view,
            .blob,
            .string_decoder,
            .fs_dir,
            .fs_handle,
            .mime_params,
            => true,
            .array => blk: {
                if (c.data.array_extra != null or c.items.len > 16) break :blk false;
                for (c.items) |v| {
                    const ok = v.isNum() or v.isBool() or v.isNil() or v.isUndef() or v.isStr();
                    if (!ok) break :blk false;
                }
                break :blk true;
            },
            .object => blk: {
                if (c.has_accessor or c.has_proto or c.class_id != null) break :blk false;
                if (c.items.len == 0) break :blk true;
                if (!c.isDense() or c.items.len > 16) break :blk false;
                for (c.items) |v| {
                    const ok = v.isNum() or v.isBool() or v.isNil() or v.isUndef() or v.isStr();
                    if (!ok) break :blk false;
                }
                break :blk true;
            },
            else => false,
        };
    }

    pub fn possibleRoot(c: *Collection) void {
        if (collecting) {
            if (color(c) == WHITE or inPurple(c)) return;
            setColor(c, PURPLE);
            setInPurple(c, true);
            if (purple_len < static_cap) {
                purple_buf[purple_len] = c;
                purple_len += 1;
            } else {
                purple_dyn.append(allocator, c) catch @panic("out of memory");
            }
            return;
        }
        if (color(c) == PURPLE and inPurple(c)) return;

        setColor(c, PURPLE);
        setInPurple(c, true);

        if (purple_len < static_cap) {
            purple_buf[purple_len] = c;
            purple_len += 1;
        } else {
            purple_dyn.append(allocator, c) catch @panic("out of memory");
        }

        if (purple_len + purple_dyn.items.len >= threshold) collectCycles();
    }

    inline fn getTrialRc(c: *Collection) u32 {
        return trial_rc.get(c) orelse c.refs;
    }

    inline fn decTrialRc(c: *Collection) void {
        const gop = trial_rc.getOrPut(allocator, c) catch @panic("out of memory");
        if (!gop.found_existing) gop.value_ptr.* = c.refs;
        if (gop.value_ptr.* > 0) gop.value_ptr.* -= 1;
    }

    fn markGrayVal(v: V) void {
        if (v.isCol()) {
            markGrayChild(v.asCol());
            return;
        }

        if (!v.isCall()) return;

        const o: *CallableObj = @ptrFromInt(v.ptrInt());
        if (o.refs == STATIC_IMMORTAL) return;
        const env = o.c.env orelse return;

        if (o.pad == 0) {
            o.pad = CALL_TRIAL_FLAG | (o.refs & CALL_TRIAL_MASK);
            call_touched.append(allocator, o) catch @panic("out of memory");
        }

        const rem = o.pad & CALL_TRIAL_MASK;
        if (rem == 0) return;

        o.pad = CALL_TRIAL_FLAG | (rem - 1);
        if (rem - 1 == 0) {
            markGrayChild(env);
        }
    }

    fn markGrayChild(c: *Collection) void {
        if (c.refs == 0) return;

        if (color(c) != GRAY) {
            setColor(c, GRAY);
            const gop = trial_rc.getOrPut(allocator, c) catch @panic("out of memory");
            if (!gop.found_existing) gop.value_ptr.* = c.refs;
            if (gop.value_ptr.* > 0) gop.value_ptr.* -= 1;
            visitChildren(c, markGrayChild, markGrayVal);
        } else {
            decTrialRc(c);
        }
    }

    fn markGrayRoot(c: *Collection) void {
        if (c.refs == 0 or color(c) == GRAY) return;

        setColor(c, GRAY);
        trial_rc.put(allocator, c, c.refs) catch @panic("out of memory");
        visitChildren(c, markGrayChild, markGrayVal);
    }

    fn scanVal(v: V) void {
        if (v.isCol()) return scan(v.asCol());
        if (v.isCall()) {
            const o: *CallableObj = @ptrFromInt(v.ptrInt());
            if (o.pad == CALL_TRIAL_FLAG) {
                if (o.c.env) |env| scan(env);
            }
        }
    }

    fn scanBlackVal(v: V) void {
        if (v.isCol()) return scanBlack(v.asCol());
        if (v.isCall()) {
            const o: *CallableObj = @ptrFromInt(v.ptrInt());
            if (o.pad != 0) {
                const was_zero = (o.pad & (CALL_TRIAL_FLAG | CALL_TRIAL_MASK)) == CALL_TRIAL_FLAG;
                o.pad = 0;
                if (was_zero) {
                    if (o.c.env) |env| scanBlack(env);
                }
            }
        }
    }

    fn collectWhiteVal(v: V) void {
        if (v.isCol()) return collectWhite(v.asCol());
        if (v.isCall()) {
            const o: *CallableObj = @ptrFromInt(v.ptrInt());
            if (o.pad == CALL_TRIAL_FLAG) {
                if (o.c.env) |env| collectWhite(env);
            }
        }
    }

    fn visitChildren(
        self: *Collection,
        comptime cb_col: fn (*Collection) void,
        comptime cb_val: fn (V) void,
    ) void {
        if (self.props) |p| cb_col(p);

        switch (self.kind) {
            .array => {
                if (self.data.array_extra) |ex| {
                    if (ex.match_groups) |g| cb_val(g);
                    if (ex.template_raw) |r| cb_val(r);
                }
                for (self.items) |it| cb_val(it);
            },
            .object => {
                if (self.isDense()) {
                    for (self.items) |it| cb_val(it);
                } else {
                    var i: usize = 1;
                    while (i < self.items.len) : (i += 2) cb_val(self.items[i]);
                }
            },
            .map, .set => if (self.data.table) |tbl| {
                for (tbl.entries.items) |row| if (row.active) {
                    cb_val(row.key);
                    cb_val(row.value);
                };
            },

            // Strictly skip WeakMap/WeakSet keys & values (weak edges).
            .weak_map, .weak_set => {},
            .proxy => if (comptime feat.proxy) {
                if (self.data.proxy) |p| {
                    if (!p.revoked) {
                        cb_val(p.target);
                        cb_val(p.handler);
                    }
                }
            },
            .iterator => if (self.data.iter) |st| {
                if (!st.done) {
                    if (st.target) |t| cb_col(t);
                }
            },
            .promise => if (comptime feat.async_rt) {
                if (self.data.promise) |ps| {
                    cb_val(ps.value);
                    for (ps.reactions.items) |r| {
                        if (r.on_fulfilled) |f| cb_val(f);
                        if (r.on_rejected) |f| cb_val(f);
                        if (r.child) |ch| cb_col(ch);
                        if (r.async_frame) |af_c| cb_col(af_c);
                    }
                }
            },
            .async_frame => if (comptime feat.async_rt) {
                if (self.data.async_frame) |af| {
                    for (af.slots) |v| cb_val(v);
                    for (af.env) |v| cb_val(v);
                    cb_val(af.receiver);
                    cb_val(af.resume_val);
                    cb_val(af.yield_val);
                    if (af.out) |o| cb_col(o);
                    for (af.gen_queue.items) |req| {
                        cb_val(req.arg);
                        cb_col(req.out);
                    }
                }
            },
            .http_request => if (comptime feat.http_web) {
                if (self.data.http_request) |r| {
                    if (r.signal_col) |sc| cb_col(sc);
                }
            },
            .abort_signal => if (comptime feat.events) {
                if (self.data.abort_signal) |sig| {
                    cb_val(sig.reason);
                    for (sig.listeners.items) |item| cb_val(item.listener);
                    for (sig.dependents.items) |dep| cb_col(dep);
                }
            },
            .abort_controller => if (comptime feat.events) {
                if (self.data.abort_controller) |ac| cb_col(ac.signal_col);
            },
            .event_emitter => if (comptime feat.events) {
                if (self.data.event_emitter) |ee| {
                    for (ee.listeners.items) |item| cb_val(item.fn_val);
                }
            },
            .event_target => if (comptime feat.events) {
                if (self.data.event_target) |et| {
                    for (et.entries.items) |item| cb_val(item.listener);
                }
            },
            .web_event => if (comptime feat.events) {
                if (self.data.web_event) |ev| {
                    cb_val(ev.detail);
                    if (!ev.target_borrowed) cb_val(ev.target);
                    if (!ev.current_borrowed) cb_val(ev.current_target);
                }
            },

            else => {},
        }
    }

    fn scan(c: *Collection) void {
        if (color(c) != GRAY) return;
        if (getTrialRc(c) > 0) {
            scanBlack(c);
            return;
        }
        setColor(c, WHITE);
        visitChildren(c, scan, scanVal);
    }

    fn scanBlack(c: *Collection) void {
        if (color(c) == BLACK) return;
        setColor(c, BLACK);
        visitChildren(c, scanBlack, scanBlackVal);
    }

    fn collectWhite(c: *Collection) void {
        if (color(c) != WHITE or inPurple(c)) return;
        setColor(c, BLACK);
        white_buf.append(allocator, c) catch @panic("out of memory");
        visitChildren(c, collectWhite, collectWhiteVal);
    }

    pub fn collectCycles() void {
        CycleGcSweep.collectCycles();
    }

    pub fn drainAll() void {
        CycleGcSweep.drainAll();
    }

    pub fn cleanup() void {
        CycleGcSweep.cleanup();
    }
};
