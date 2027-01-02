// Compact heap containers (<= 96B header), dense items, lazy PropIndex, 8B Payload.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const use_arc = _zls.use_arc;
const report_memory = _zls.report_memory;
const feat = _zls.feat;
const ArrayExtras = _zls.ArrayExtras;
const CollectionBuilders = _zls.CollectionBuilders;
const CollectionIcFast = _zls.CollectionIcFast;
const CollectionKind = _zls.CollectionKind;
const CollectionOps = _zls.CollectionOps;
const CollectionPayload = _zls.CollectionPayload;
const CollectionPool = _zls.CollectionPool;
const CycleGc = _zls.CycleGc;
const Es2025Extra = _zls.Es2025Extra;
const FnOwnerDetach = _zls.FnOwnerDetach;
const PropIC = _zls.PropIC;
const ShapeTable = _zls.ShapeTable;
const ShapeTableIcMethod = _zls.ShapeTableIcMethod;
const V = _zls.V;
const WeakRuntime = _zls.WeakRuntime;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const Collection = struct {
    const Kind = CollectionKind;
    const Payload = CollectionPayload;

    items: []V,
    class_id: ?usize = null,
    id: u64,
    visited: u64 = 0,
    props: ?*Collection = null,
    owner_slots: u64 = 0,
    data: Payload = .{ .none = {} },
    refs: if (use_arc) u32 else void =
        if (use_arc) 1 else {},
    cap: u32 = 0,
    shape_id: u32 = 0,
    kind: Kind,
    is_class: bool = false,
    is_error: bool = false,
    is_dom_exception: bool = false,
    is_frozen: bool = false,
    is_sealed: bool = false,
    is_extensible: bool = true,
    has_weak: bool = false,
    has_accessor: bool = false,
    has_proto: bool = false,
    inline_bucket: u8 = 0,
    inline_attached: bool = false,
    pub const use_dense_vals: bool = true;
    pub const IMMORTAL_REFS: u32 = std.math.maxInt(u32);
    pub const HAS_REF_BIT: u64 = @as(u64, 1) << 63;
    pub const VISITED_MASK: u64 = HAS_REF_BIT - 1;

    pub inline fn hasRef(self: *const Collection) bool {
        return (self.visited & HAS_REF_BIT) != 0;
    }

    pub inline fn markHasRef(self: *Collection, v: V) void {
        if (v.isCol() or v.isCall()) self.visited |= HAS_REF_BIT;
    }

    pub inline fn markHasRefSlice(self: *Collection, vals: []const V) void {
        for (vals) |v| {
            if (v.isCol() or v.isCall()) {
                self.visited |= HAS_REF_BIT;
                return;
            }
        }
    }
    pub const ARENA_REFS: u32 = std.math.maxInt(u32) - 1;

    pub inline fn isImmortal(self: *const Collection) bool {
        return if (use_arc) self.refs == IMMORTAL_REFS else false;
    }

    pub inline fn isArena(self: *const Collection) bool {
        return if (use_arc) self.refs == ARENA_REFS else false;
    }

    pub inline fn isStaticOrArena(self: *const Collection) bool {
        return if (use_arc) self.refs >= ARENA_REFS else false;
    }

    inline fn isDense(self: *const Collection) bool {
        return (self.inline_bucket & 0x80) != 0;
    }

    inline fn setDense(self: *Collection, v: bool) void {
        if (v) {
            self.inline_bucket |= 0x80;
        } else {
            self.inline_bucket &= 0x7f;
        }
    }

    comptime {
        const mode = @import("builtin").mode;
        if ((mode == .ReleaseSmall or mode == .ReleaseFast) and @sizeOf(Collection) > 96)
            @compileError("Collection struct exceeded compact 96-byte budget");
    }

    var next_id: u64 = 0;
    var epoch: u64 = 0;
    var created: usize = 0;
    var destroyed: usize = 0;
    var peak: usize = 0;
    const max_shell_mag: usize = 4096;
    var shell_head: ?*Collection = null;
    var shell_count: usize = 0;

    fn cleanup() void {
        while (shell_head) |p| {
            shell_head = p.props;
            allocator.destroy(p);
        }
        shell_count = 0;
        ShapeTable.cleanupArrayExtras();
    }

    fn createWithCap(kind: Kind, len: usize, min_cap: usize, id: u64) *Collection {
        const want_cap: usize = if (kind == .array or kind == .object)
            @max(len, min_cap)
        else
            0;
        const self = if (want_cap > 64) blk: {
            const p = if (shell_head) |h| p_blk: {
                shell_head = h.props;
                shell_count -= 1;
                break :p_blk h;
            } else allocator.create(Collection) catch @panic("out of memory");
            const items = allocator.alloc(V, want_cap) catch @panic("out of memory");
            p.* = .{
                .kind = kind,
                .id = id,
                .items = items[0..len],
                .cap = @intCast(want_cap),
                .inline_bucket = 0,
                .inline_attached = false,
                .data = CollectionPool.initPayload(kind),
            };
            break :blk p;
        } else CollectionPool.allocCap(kind, len, min_cap, id);
        if (report_memory) {
            created += 1;
            peak = @max(peak, created - destroyed);
        }
        return self;
    }

    fn create(kind: Kind, len: usize, id: u64) *Collection {
        return createWithCap(kind, len, 0, id);
    }

    fn noteSpecialKey(self: *Collection, key: []const u8) void {
        if (key.len == 0 or key[0] != 0) return;
        if (key.len >= 3 and (key[1] == 'g' or key[1] == 's') and key[2] == ':') {
            self.has_accessor = true;
            self.shape_id = 0;
        } else if (std.mem.eql(u8, key, "\x00proto")) {
            self.has_proto = true;
            self.shape_id = 0;
        } else if (ShapeTable.isUnsafeSpecialKey(key)) self.shape_id = 0;
    }

    fn freeItems(self: *Collection) void {
        if (self.inline_attached) {
            self.inline_attached = false;
            self.items = &.{};
            self.cap = 0;
            return;
        }
        if (self.cap > 0) {
            allocator.free(self.items.ptr[0..self.cap]);
        } else if (self.items.len > 0) {
            allocator.free(self.items);
        }
        self.items = &.{};
        self.cap = 0;
    }

    fn takeItems(self: *Collection) []V {
        if (self.items.len == 0) return &.{};
        const out = allocator.dupe(V, self.items) catch @panic("out of memory");
        self.freeItems();
        return out;
    }

    fn invalidateIndex(self: *Collection) void {
        if (self.kind == .object and self.data.prop_index != null) {
            self.data.prop_index.?.deinit();
            self.data.prop_index = null;
        }
    }

    const ensurePairs = CollectionBuilders.ensurePairs;
    const allocItems = CollectionBuilders.allocItems;
    const adoptItems = CollectionBuilders.adoptItems;
    const reserveItems = CollectionBuilders.reserveItems;
    const resizeItems = CollectionBuilders.resizeItems;
    const pushItem = CollectionBuilders.pushItem;
    const appendPair = CollectionBuilders.appendPair;
    const removePairAt = CollectionBuilders.removePairAt;

    fn arrayExtras(self: *const Collection) ?*ArrayExtras {
        return if (self.kind == .array) self.data.array_extra else null;
    }

    fn ensureArrayExtras(self: *Collection) *ArrayExtras {
        if (self.data.array_extra) |ex| return ex;
        const ex = ShapeTable.acquireArrayExtras();
        self.data.array_extra = ex;
        return ex;
    }

    const make = CollectionBuilders.make;
    const makeTable = CollectionBuilders.makeTable;
    const makeIterator = CollectionBuilders.makeIterator;
    const makeDate = CollectionBuilders.makeDate;
    const makeRegex = CollectionBuilders.makeRegex;
    const makeRegexIterator = CollectionBuilders.makeRegexIterator;
    const makePromise = CollectionBuilders.makePromise;
    const makeAsyncFrame = CollectionBuilders.makeAsyncFrame;
    const makePtr = CollectionBuilders.makePtr;
    const makeBytes = CollectionBuilders.makeBytes;
    const makeUrl = CollectionBuilders.makeUrl;
    const makeSearchParams = CollectionBuilders.makeSearchParams;
    const makeTextCodec = CollectionBuilders.makeTextCodec;
    const makeCryptoHash = CollectionBuilders.makeCryptoHash;
    const makeHeaders = CollectionBuilders.makeHeaders;
    const makeHttpRequest = CollectionBuilders.makeHttpRequest;
    const makeHttpResponse = CollectionBuilders.makeHttpResponse;
    const makeHttpServer = CollectionBuilders.makeHttpServer;
    const makeHttpIncoming = CollectionBuilders.makeHttpIncoming;
    const makeHttpServerRes = CollectionBuilders.makeHttpServerRes;
    const makeHttpClientReq = CollectionBuilders.makeHttpClientReq;
    const makeEventEmitter = CollectionBuilders.makeEventEmitter;
    const makeWebEvent = CollectionBuilders.makeWebEvent;
    const makeEventTarget = CollectionBuilders.makeEventTarget;
    const makeAbortSignal = CollectionBuilders.makeAbortSignal;
    const makeAbortController = CollectionBuilders.makeAbortController;
    const makeArrayBuffer = CollectionBuilders.makeArrayBuffer;
    const makeTypedArray = CollectionBuilders.makeTypedArray;
    const makeDataView = CollectionBuilders.makeDataView;
    const makeBlob = CollectionBuilders.makeBlob;
    const makeStringDecoder = CollectionBuilders.makeStringDecoder;
    const makeChildProcess = CollectionBuilders.makeChildProcess;
    const makeChildStream = CollectionBuilders.makeChildStream;
    const makeNodeStream = CollectionBuilders.makeNodeStream;
    const makeNetServer = CollectionBuilders.makeNetServer;
    const makeNetSocket = CollectionBuilders.makeNetSocket;
    const makeDgramSocket = CollectionBuilders.makeDgramSocket;
    const makeReadline = CollectionBuilders.makeReadline;
    const makeWebStream = CollectionBuilders.makeWebStream;
    const makeFormData = CollectionBuilders.makeFormData;
    const makeCryptoCipher = CollectionBuilders.makeCryptoCipher;
    const makeConsoleObj = CollectionBuilders.makeConsoleObj;
    const makeCryptoKey = CollectionBuilders.makeCryptoKey;
    const makeCryptoSign = CollectionBuilders.makeCryptoSign;
    const makeDiagChannel = CollectionBuilders.makeDiagChannel;
    const makeAsyncLocal = CollectionBuilders.makeAsyncLocal;
    const makeWebSocket = CollectionBuilders.makeWebSocket;
    const makeMessageChannel = CollectionBuilders.makeMessageChannel;
    const makeMessagePort = CollectionBuilders.makeMessagePort;
    const makeTlsSocket = CollectionBuilders.makeTlsSocket;
    const makeTestCtx = CollectionBuilders.makeTestCtx;
    const makeProxy = CollectionBuilders.makeProxy;
    const makeForOf = CollectionBuilders.makeForOf;

    fn read(self: *Collection) V {
        if (use_arc) {
            if (self.refs < ARENA_REFS) self.refs += 1;
            return V.makeCol(self);
        }
        return CollectionPool.cloneNoArc(self);
    }

    fn drop(self: *Collection) void {
        if (use_arc) {
            if (self.refs >= ARENA_REFS) return;
            self.refs -= 1;
            if (self.refs == 0) {
                if (CollectionPool.fastDropInline(self)) {
                    if (report_memory) destroyed += 1;
                    return;
                }
                @call(.never_inline, dropZero, .{self});
                return;
            }
            if ((self.inline_bucket & CycleGc.PURPLE_BIT) == 0 and !CycleGc.isAcyclic(self)) {
                @branchHint(.cold);
                CycleGc.possibleRoot(self);
            }
            return;
        }
        @call(.never_inline, dropZero, .{self});
    }

    fn dropZero(self: *Collection) void {
        CycleGc.clearMeta(self);
        const k = self.kind;
        if ((k == .object or k == .array) and self.props == null and !self.has_weak) {
            const has_extra = if (k == .object)
                self.data.prop_index != null
            else
                self.data.array_extra != null;
            if (!has_extra) {
                const items = self.items;
                for (items) |v| if (v.tag16() >= V.TAG_SLICE_STR and v.tag16() <= V.TAG_CALL) v.drop();
                if (self.inline_attached) {
                    self.inline_attached = false;
                    self.items = &.{};
                    self.cap = 0;
                    CollectionPool.release(self);
                } else {
                    if (self.cap > 0) {
                        allocator.free(items.ptr[0..self.cap]);
                    } else if (items.len > 0) {
                        allocator.free(items);
                    }
                    self.items = &.{};
                    self.cap = 0;
                    const is_heap = (self.inline_bucket & CollectionPool.bucket_mask) == 0;
                    if (is_heap and shell_count < max_shell_mag) {
                        self.props = shell_head;
                        shell_head = self;
                        shell_count += 1;
                    } else CollectionPool.release(self);
                }
                if (report_memory) destroyed += 1;
                return;
            }
        }
        if (comptime feat.async_rt) {
            if (k == .async_frame and self.props == null and !self.has_weak) {
                if (self.data.async_frame) |af| af.deinit();
                if (report_memory) destroyed += 1;
                return;
            }
        }
        if (self.has_weak) {
            if (comptime feat.weak) WeakRuntime.onObjectFreed(self.id);
            if (comptime feat.obj_extra) Es2025Extra.onProtoFreed(self.id);
            FnOwnerDetach.onWeakFnFreed(self.id);
        }
        if (self.props) |p| p.drop();
        if (comptime feat.async_rt) {
            if (k == .async_frame) {
                if (self.data.async_frame) |af| af.deinit();
                if (report_memory) destroyed += 1;
                return;
            }
        }
        if (k == .array and self.data.array_extra != null) {
            ShapeTable.releaseArrayExtras(self.data.array_extra.?);
            self.data.array_extra = null;
        }
        CollectionPool.dropPayload(self);
        const is_heap = (self.inline_bucket & CollectionPool.bucket_mask) == 0;
        if (is_heap and shell_count < max_shell_mag) {
            self.props = shell_head;
            shell_head = self;
            shell_count += 1;
        } else CollectionPool.release(self);
        if (report_memory) destroyed += 1;
    }

    fn lookup(self: *Collection, key: []const u8) ?*V {
        if (self.kind == .object) {
            if (self.isDense()) {
                const idx = ShapeTable.findKeySlot(self.shape_id, key, self.items.len) orelse return null;
                return &self.items[idx];
            }
            if (self.data.prop_index) |pi| return pi.lookup(self.items, key);
            var i: usize = 0;
            while (i < self.items.len) : (i += 2) {
                if (self.items[i].isStr()) {
                    const kb = self.items[i].asStr().bytes;
                    if (kb.len == key.len and (kb.ptr == key.ptr or std.mem.eql(u8, kb, key))) {
                        return &self.items[i + 1];
                    }
                }
            }
            return null;
        }
        if (self.kind == .array) {
            if (key.len == 0 or (key.len > 1 and key[0] == '0')) return null;
            for (key) |c| if (c < '0' or c > '9') return null;
            const i = std.fmt.parseInt(usize, key, 10) catch return null;
            return if (i < self.items.len) &self.items[i] else null;
        }
        return null;
    }

    inline fn slotIndex(self: *const Collection, slot: *const V) usize {
        return (@intFromPtr(slot) - @intFromPtr(self.items.ptr)) / @sizeOf(V);
    }

    fn lookupIdx(self: *Collection, key: []const u8) ?usize {
        const slot = self.lookup(key) orelse return null;
        return self.slotIndex(slot);
    }

    fn lookupSymbol(self: *Collection, sym_id: u64) ?*V {
        if (comptime !feat.symbol) return null;
        if (self.kind != .object) return null;
        if (!self.isDense()) {
            var i: usize = 0;
            while (i < self.items.len) : (i += 2) {
                const k = self.items[i];
                if (k.isCol() and k.asCol().kind == .symbol and k.asCol().data.symbol.?.id == sym_id) {
                    return &self.items[i + 1];
                }
            }
        }
        if (self.props) |pr| return pr.lookupSymbol(sym_id);
        return null;
    }

    fn property(key: V, buf: *[64]u8) []const u8 {
        if (key.isStr()) return key.asStr().bytes;
        if (key.isNum() and key.asNum() == 0) return "0";
        return key.text(buf);
    }

    fn get(base: V, key: V) V {
        defer base.drop();
        return CollectionOps.getBorrowed(base, key);
    }

    const getBorrowed = CollectionOps.getBorrowed;
    pub const getLengthBorrowed = CollectionIcFast.getLengthBorrowed;
    pub const getLength = CollectionIcFast.getLength;
    pub const getStrBorrowedIC = CollectionIcFast.getStrBorrowedIC;
    pub const getStrIC = CollectionIcFast.getStrIC;
    pub const getLengthNumBorrowed = CollectionIcFast.getLengthNumBorrowed;
    pub const tryAddPropNumF64 = CollectionIcFast.tryAddPropNumF64;
    pub const tryAddPropNumIC = CollectionIcFast.tryAddPropNumIC;
    pub const addPropNumICSlow = CollectionIcFast.addPropNumICSlow;
    pub const addPropNumIC = CollectionIcFast.addPropNumIC;
    pub const propEqStrLitFast = CollectionIcFast.propEqStrLitFast;

    fn getNum(base: V, idx_f: f64) V {
        defer base.drop();
        return ShapeTable.getNumBorrowed(base, idx_f);
    }

    const getNumBorrowed = ShapeTable.getNumBorrowed;

    fn reaches(self: *Collection, target: *Collection) bool {
        return CollectionOps.reaches(self, target);
    }

    fn set(base: V, key: V, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        CollectionOps.define(base, key, value);
    }

    fn setBorrowed(base: V, key: V, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        CollectionOps.define(base, key, value);
    }

    pub const setStrBorrowedIC = ShapeTable.setStrBorrowedIC;

    pub fn setStrIC(base: V, key: []const u8, value: V, ic: *PropIC) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        ShapeTable.setStrBorrowedIC(base, key, value, ic);
    }

    pub const appendPropInPlace = ShapeTable.appendPropInPlace;
    pub const appendTruthPropInPlace = ShapeTable.appendTruthPropInPlace;
    pub const setStrNumIC = PropIC.setStrNumIC;
    fn setNum(base: V, idx_f: f64, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        defer base.drop();
        ShapeTable.setNumBorrowed(base, idx_f, value);
    }

    inline fn setNumBorrowed(base: V, idx_f: f64, value: V) void {
        if (!use_arc) @compileError("property writes require ARC");
        ShapeTable.setNumBorrowed(base, idx_f, value);
    }
    const stepField = CollectionOps.stepField;
    const define = CollectionOps.define;
    fn assignProp(self: *Collection, key: V, value: V) void {
        CollectionOps.assignProp(self, key, value);
    }

    pub const initEmbeddedAsyncFrame = CollectionBuilders.initEmbeddedAsyncFrame;
    pub const getStrNumIC = PropIC.getStrNumIC;
    pub const getStrNumICEpoch = PropIC.getStrNumICEpoch;
    pub const propTruthIC = ShapeTableIcMethod.propTruthIC;
    pub const tryAddIfPropEqLitElse = PropIC.tryAddIfPropEqLitElse;
};
