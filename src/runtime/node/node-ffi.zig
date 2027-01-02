// Zero-overhead C ABI FFI runtime supporting jex:ffi and --include-c exports.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const Builtins = _zls.Builtins;
const Callable = _zls.Callable;
const Collection = _zls.Collection;
const Flow = _zls.Flow;
const Frame = _zls.Frame;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end

pub const NodeFfi = struct {
    const builtin = @import("builtin");

    pub const FfiType = enum(u8) {
        void_t,
        bool_t,
        i32_t,
        u32_t,
        i64_t,
        f64_t,
        ptr_t,
        cstring_t,
    };

    pub const max_args: usize = 6;

    const WinApi = if (builtin.os.tag == .windows) struct {
        extern "kernel32" fn LoadLibraryA(name: [*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetModuleHandleA(name: ?[*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetProcAddress(
            mod: *anyopaque,
            sym: [*:0]const u8,
        ) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn FreeLibrary(mod: *anyopaque) callconv(.winapi) i32;
    } else struct {};

    const LibHandle = struct {
        raw: ?*anyopaque,
        dyn: if (builtin.os.tag == .windows) void else ?std.DynLib,
        is_self: bool,
        is_self_static: bool = false,
        closed: bool = false,

        fn lookup(self: *LibHandle, sym_z: [:0]const u8) ?*anyopaque {
            if (self.closed) return null;
            if (comptime builtin.os.tag == .windows) {
                const mod = self.raw orelse return null;
                return WinApi.GetProcAddress(mod, sym_z.ptr);
            }
            if (self.is_self_static) {
                if (comptime @hasDecl(@import("root"), "jex_static_c_syms")) {
                    for (@import("root").jex_static_c_syms) |sym_entry| {
                        if (std.mem.eql(u8, sym_entry.name, sym_z)) return @constCast(sym_entry.addr);
                    }
                }
                return null;
            }
            if (self.dyn) |*dl| return dl.lookup(*anyopaque, sym_z);
            return null;
        }

        fn close(self: *LibHandle) void {
            if (self.closed) return;
            self.closed = true;
            if (comptime builtin.os.tag == .windows) {
                if (!self.is_self) {
                    if (self.raw) |mod| _ = WinApi.FreeLibrary(mod);
                }
                self.raw = null;
            } else {
                if (self.dyn) |*dl| dl.close();
                self.dyn = null;
            }
        }
    };

    pub fn parseType(name: []const u8) ?FfiType {
        if (std.mem.eql(u8, name, "void")) return .void_t;
        if (std.mem.eql(u8, name, "bool")) return .bool_t;
        if (std.mem.eql(u8, name, "i32") or std.mem.eql(u8, name, "int")) return .i32_t;
        if (std.mem.eql(u8, name, "u32")) return .u32_t;
        if (std.mem.eql(u8, name, "i64") or std.mem.eql(u8, name, "isize")) return .i64_t;
        if (std.mem.eql(u8, name, "f64") or std.mem.eql(u8, name, "double")) return .f64_t;
        if (std.mem.eql(u8, name, "ptr") or std.mem.eql(u8, name, "buffer")) return .ptr_t;
        if (std.mem.eql(u8, name, "cstring")) return .cstring_t;
        return null;
    }

    fn valToWord(v: V, ty: FfiType) usize {
        return switch (ty) {
            .bool_t => @intFromBool(v.truthy()),
            .i32_t => @bitCast(@as(isize, @intFromFloat(v.numeric()))),
            .u32_t => @intCast(@as(u32, @intFromFloat(v.numeric()))),
            .i64_t => @bitCast(@as(isize, @intFromFloat(v.numeric()))),
            .f64_t => @as(u64, @bitCast(v.numeric())),
            .ptr_t => blk: {
                if (comptime feat.binary) {
                    if (v.isCol()) {
                        const col = v.asCol();
                        if (col.kind == .bytes) {
                            break :blk @intFromPtr(col.data.bytes.?.slice().ptr);
                        }
                        if (col.kind == .typed_array) {
                            break :blk @intFromPtr(col.data.typed_array.?.byteSlice().ptr);
                        }
                    }
                }
                if (v.isStr()) break :blk @intFromPtr(v.asStr().bytes.ptr);
                break :blk 0;
            },
            .cstring_t => if (v.isStr()) @intFromPtr(v.asStr().bytes.ptr) else 0,
            .void_t => 0,
        };
    }

    fn wordToVal(word: usize, ty: FfiType) V {
        return switch (ty) {
            .void_t => .undef,
            .bool_t => boolean(word != 0),
            .i32_t => num(@floatFromInt(@as(i32, @truncate(@as(isize, @bitCast(word)))))),
            .u32_t => num(@floatFromInt(@as(u32, @truncate(word)))),
            .i64_t => num(@floatFromInt(@as(i64, @bitCast(@as(u64, word))))),
            .f64_t => num(@bitCast(@as(u64, word))),
            .ptr_t => num(@floatFromInt(word)),
            .cstring_t => blk: {
                if (word == 0) break :blk .nil;
                const p: [*:0]const u8 = @ptrFromInt(word);
                const sl = std.mem.span(p);
                break :blk String.adopt(allocator.dupe(u8, sl) catch @panic("out of memory"));
            },
        };
    }

    fn callWords(
        sym: *anyopaque,
        call_argv: [max_args]usize,
        arity: usize,
        ret_ty: FfiType,
    ) V {
        const Fn0 = *const fn () callconv(.c) usize;
        const Fn1 = *const fn (usize) callconv(.c) usize;
        const Fn2 = *const fn (usize, usize) callconv(.c) usize;
        const Fn3 = *const fn (usize, usize, usize) callconv(.c) usize;
        const Fn4 = *const fn (usize, usize, usize, usize) callconv(.c) usize;
        const Fn5 = *const fn (usize, usize, usize, usize, usize) callconv(.c) usize;
        const Fn6 = *const fn (usize, usize, usize, usize, usize, usize) callconv(.c) usize;

        const out: usize = switch (arity) {
            0 => @as(Fn0, @ptrCast(@alignCast(sym)))(),
            1 => @as(Fn1, @ptrCast(@alignCast(sym)))(call_argv[0]),
            2 => @as(Fn2, @ptrCast(@alignCast(sym)))(call_argv[0], call_argv[1]),
            3 => @as(Fn3, @ptrCast(@alignCast(sym)))(call_argv[0], call_argv[1], call_argv[2]),
            4 => @as(Fn4, @ptrCast(@alignCast(sym)))(call_argv[0], call_argv[1], call_argv[2], call_argv[3]),
            5 => @as(Fn5, @ptrCast(@alignCast(sym)))(
                call_argv[0],
                call_argv[1],
                call_argv[2],
                call_argv[3],
                call_argv[4],
            ),
            else => @as(Fn6, @ptrCast(@alignCast(sym)))(
                call_argv[0],
                call_argv[1],
                call_argv[2],
                call_argv[3],
                call_argv[4],
                call_argv[5],
            ),
        };
        return wordToVal(out, ret_ty);
    }

    fn closeThunk(frame: Frame) V {
        defer Builtins.release(frame.args);
        if (frame.env.len == 0) return .undef;
        const raw_addr: usize = @intFromFloat(frame.env[0].read().numeric());
        if (raw_addr != 0) {
            const ptr: *LibHandle = @ptrFromInt(raw_addr);
            ptr.close();
            allocator.destroy(ptr);
        }
        return .undef;
    }

    pub fn dlopen(args: []const V) V {
        defer Builtins.release(args);
        const path_v = Builtins.arg(args, 0);
        const want_self = path_v.isUndef() or path_v.isNil() or
            (path_v.isStr() and (path_v.asStr().bytes.len == 0 or
                std.mem.eql(u8, path_v.asStr().bytes, "self")));
        const handle = allocator.create(LibHandle) catch @panic("out of memory");
        if (comptime builtin.os.tag == .windows) {
            if (want_self) {
                handle.* = .{ .raw = WinApi.GetModuleHandleA(null), .dyn = {}, .is_self = true };
            } else {
                const raw = if (path_v.isStr()) path_v.asStr().bytes else "";
                const z = allocator.dupeZ(u8, raw) catch @panic("out of memory");
                defer allocator.free(z);
                const mod = WinApi.LoadLibraryA(z.ptr) orelse {
                    allocator.destroy(handle);
                    return Flow.throwError("Error", "ffi.dlopen failed to load library");
                };
                handle.* = .{ .raw = mod, .dyn = {}, .is_self = false };
            }
        } else {
            const raw: []const u8 = if (want_self)
                ""
            else if (path_v.isStr())
                path_v.asStr().bytes
            else
                "";
            const target = if (std.mem.eql(u8, raw, "libc")) "libc.so.6" else raw;
            if (std.DynLib.open(target)) |dl| {
                handle.* = .{ .raw = null, .dyn = dl, .is_self = want_self, .is_self_static = false };
            } else |_| {
                if (want_self and @hasDecl(@import("root"), "jex_static_c_syms")) {
                    handle.* = .{ .raw = null, .dyn = null, .is_self = true, .is_self_static = true };
                } else {
                    allocator.destroy(handle);
                    return Flow.throwError("Error", "ffi.dlopen failed to open library");
                }
            }
        }
        const env_v = num(@floatFromInt(@intFromPtr(handle)));
        return Collection.make(false, &.{
            str("_ptr"),  env_v.read(),
            str("close"), Callable.make(closeThunk, 0, 0, &.{env_v}),
        });
    }

    pub fn callSymbol(
        handle_v: V,
        sym_name: []const u8,
        arg_types: []const FfiType,
        ret_ty: FfiType,
        args: []const V,
    ) V {
        if (arg_types.len > max_args) {
            return Flow.throwError("TypeError", "ffi supports at most 6 arguments");
        }
        const ptr: *LibHandle = @ptrFromInt(@as(usize, @intFromFloat(handle_v.numeric())));
        const z = allocator.dupeZ(u8, sym_name) catch @panic("out of memory");
        defer allocator.free(z);
        const sym = ptr.lookup(z) orelse return Flow.throwError("Error", "ffi symbol not found");
        var words: [max_args]usize = .{0} ** max_args;
        for (arg_types, 0..) |ty, i| words[i] = valToWord(Builtins.arg(args, i), ty);
        return callWords(sym, words, arg_types.len, ret_ty);
    }

    fn extractHandlePtr(handle_v: V) ?*LibHandle {
        const num_v: V = if (handle_v.isCol())
            (if (handle_v.asCol().lookup("_ptr")) |sl| sl.* else return null)
        else
            handle_v;
        if (!num_v.isNum()) return null;
        const raw = num_v.asNum();
        if (!std.math.isFinite(raw) or raw <= 0) return null;
        return @ptrFromInt(@as(usize, @intFromFloat(raw)));
    }

    pub fn closeV(args: []const V) V {
        defer Builtins.release(args);
        const ptr = extractHandlePtr(Builtins.arg(args, 0)) orelse return .undef;
        ptr.close();
        allocator.destroy(ptr);
        if (Builtins.arg(args, 0).isCol()) {
            if (Builtins.arg(args, 0).asCol().lookup("_ptr")) |sl| sl.* = num(0);
        }
        return .undef;
    }

    fn fillArgTypes(arr_v: V, out: *[max_args]FfiType) ?usize {
        if (!arr_v.isCol() or arr_v.asCol().kind != .array) return null;
        const items = arr_v.asCol().items;
        if (items.len > max_args) {
            _ = Flow.throwError("TypeError", "ffi supports at most 6 args");
            return null;
        }
        var count: usize = 0;
        for (items) |it| {
            const ty = if (it.isStr()) parseType(it.asStr().bytes) else null;
            out[count] = ty orelse .i32_t;
            count += 1;
        }
        return count;
    }

    pub fn callSymbolV(args: []const V) V {
        defer Builtins.release(args);
        const ptr = extractHandlePtr(Builtins.arg(args, 0)) orelse {
            return Flow.throwError("TypeError", "ffi.callSymbol requires valid handle");
        };
        const sym_v = Builtins.arg(args, 1);
        if (!sym_v.isStr()) return Flow.throwError("TypeError", "ffi symbol must be string");
        const sig_v = Builtins.arg(args, 2);
        var arg_types: [max_args]FfiType = undefined;
        var arg_count: usize = 0;
        var ret_ty: FfiType = .i32_t;
        var call_arg_base: usize = 3;

        if (sig_v.isCol() and sig_v.asCol().kind == .array) {
            arg_count = fillArgTypes(sig_v, &arg_types) orelse return .undef;
            const ret_v = Builtins.arg(args, 3);
            if (ret_v.isStr()) {
                ret_ty = parseType(ret_v.asStr().bytes) orelse .i32_t;
            }
            call_arg_base = 4;
        } else if (sig_v.isCol()) {
            if (sig_v.asCol().lookup("returns")) |rv| {
                if (rv.isStr()) ret_ty = parseType(rv.asStr().bytes) orelse .i32_t;
            }
            if (sig_v.asCol().lookup("args")) |av| {
                arg_count = fillArgTypes(av.*, &arg_types) orelse return .undef;
            }
        }

        const z = allocator.dupeZ(u8, sym_v.asStr().bytes) catch @panic("out of memory");
        defer allocator.free(z);
        const sym = ptr.lookup(z) orelse return Flow.throwError("Error", "ffi symbol not found");
        const first_arg_v = Builtins.arg(args, call_arg_base);
        var words: [max_args]usize = .{0} ** max_args;
        if (first_arg_v.isCol() and first_arg_v.asCol().kind == .array and
            args.len == call_arg_base + 1)
        {
            const items = first_arg_v.asCol().items;
            var i: usize = 0;
            while (i < arg_count and i < items.len) : (i += 1) {
                words[i] = valToWord(items[i], arg_types[i]);
            }
        } else {
            var i: usize = 0;
            while (i < arg_count) : (i += 1) {
                words[i] = valToWord(Builtins.arg(args, call_arg_base + i), arg_types[i]);
            }
        }
        return callWords(sym, words, arg_count, ret_ty);
    }
};
