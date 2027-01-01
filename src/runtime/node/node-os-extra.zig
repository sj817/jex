// Extended native node:os APIs: networkInterfaces, getPriority, and setPriority.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const boolean = _zls.boolean;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var pending: ?V = null;
// @jex-zls:end
pub const NodeOsExtra = struct {
    const builtin = @import("builtin");
    const eq = std.mem.eql;

    const SOCKET_ADDRESS = extern struct {
        lpSockaddr: ?[*]const u8,
        iSockaddrLength: i32,
    };

    const IP_ADAPTER_UNICAST_ADDRESS_LH = extern struct {
        Length: u32,
        Flags: u32,
        Next: ?*IP_ADAPTER_UNICAST_ADDRESS_LH,
        Address: SOCKET_ADDRESS,
        PrefixOrigin: u32,
        SuffixOrigin: u32,
        DadState: u32,
        ValidLifetime: u32,
        PreferredLifetime: u32,
        LeaseLifetime: u32,
        OnLinkPrefixLength: u8,
    };

    const IP_ADAPTER_ADDRESSES_LH = extern struct {
        Length: u32,
        IfIndex: u32,
        Next: ?*IP_ADAPTER_ADDRESSES_LH,
        AdapterName: ?[*:0]const u8,
        FirstUnicastAddress: ?*IP_ADAPTER_UNICAST_ADDRESS_LH,
        FirstAnycastAddress: ?*anyopaque,
        FirstMulticastAddress: ?*anyopaque,
        FirstDnsServerAddress: ?*anyopaque,
        DnsSuffix: ?[*:0]const u16,
        Description: ?[*:0]const u16,
        FriendlyName: ?[*:0]const u16,
        PhysicalAddress: [8]u8,
        PhysicalAddressLength: u32,
        Flags: u32,
        Mtu: u32,
        IfType: u32,
        OperStatus: u32,
        Ipv6IfIndex: u32,
    };

    const WinOsExtra = if (builtin.os.tag == .windows) struct {
        const GetAdaptersFn = *const fn (u32, u32, ?*anyopaque, ?*anyopaque, *u32) callconv(.winapi) u32;
        const PROCESS_QUERY_LIMITED_INFORMATION: u32 = 0x1000;
        const PROCESS_SET_INFORMATION: u32 = 0x0200;
        const IDLE_PRIORITY_CLASS: u32 = 0x00000040;
        const BELOW_NORMAL_PRIORITY_CLASS: u32 = 0x00004000;
        const NORMAL_PRIORITY_CLASS: u32 = 0x00000020;
        const ABOVE_NORMAL_PRIORITY_CLASS: u32 = 0x00008000;
        const HIGH_PRIORITY_CLASS: u32 = 0x00000080;
        const REALTIME_PRIORITY_CLASS: u32 = 0x00000100;

        extern "kernel32" fn LoadLibraryA(lpLibFileName: [*:0]const u8) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn FreeLibrary(hLibModule: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetProcAddress(
            hModule: *anyopaque,
            lpProcName: [*:0]const u8,
        ) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn GetCurrentProcess() callconv(.winapi) *anyopaque;
        extern "kernel32" fn OpenProcess(
            dwDesiredAccess: u32,
            bInheritHandle: i32,
            dwProcessId: u32,
        ) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;
        extern "kernel32" fn GetPriorityClass(hProcess: *anyopaque) callconv(.winapi) u32;
        extern "kernel32" fn SetPriorityClass(
            hProcess: *anyopaque,
            dwPriorityClass: u32,
        ) callconv(.winapi) i32;
        extern "kernel32" fn GetLastError() callconv(.winapi) u32;
    } else struct {};

    const IfaceBucket = struct {
        name: []u8,
        addrs: std.ArrayList(V) = .empty,
    };

    fn formatIpv4(bytes: [4]u8, buf: *[32]u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{ bytes[0], bytes[1], bytes[2], bytes[3] }) catch
            unreachable;
    }

    fn formatIpv4Mask(prefix: u8, buf: *[32]u8) []const u8 {
        const mask: u32 = blk: {
            if (prefix == 0) {
                break :blk 0;
            } else if (prefix >= 32) {
                break :blk 0xFFFFFFFF;
            } else {
                break :blk (~@as(u32, 0)) << @intCast(32 - prefix);
            }
        };

        return formatIpv4(.{
            @truncate(mask >> 24),
            @truncate(mask >> 16),
            @truncate(mask >> 8),
            @truncate(mask),
        }, buf);
    }

    fn formatIpv6(bytes: [16]u8, buf: *[64]u8) []const u8 {
        var groups: [8]u16 = undefined;
        for (0..8) |i| groups[i] = (@as(u16, bytes[i * 2]) << 8) | @as(u16, bytes[i * 2 + 1]);
        var best_start: usize = 8;
        var best_len: usize = 0;
        var cur: usize = 0;
        while (cur < 8) {
            if (groups[cur] != 0) {
                cur += 1;
                continue;
            }

            const start = cur;
            while (cur < 8 and groups[cur] == 0) cur += 1;
            const run = cur - start;
            if (run >= 2 and run > best_len) {
                best_start = start;
                best_len = run;
            }
        }

        var pos: usize = 0;
        var idx: usize = 0;
        while (idx < 8) {
            if (idx == best_start) {
                buf[pos] = ':';
                buf[pos + 1] = ':';
                pos += 2;
                idx += best_len;
                continue;
            }

            if (idx > 0 and idx != best_start + best_len) {
                buf[pos] = ':';
                pos += 1;
            }
            const piece = std.fmt.bufPrint(buf[pos..], "{x}", .{groups[idx]}) catch unreachable;
            pos += piece.len;
            idx += 1;
        }

        return buf[0..pos];
    }

    fn formatIpv6Mask(prefix: u8, buf: *[64]u8) []const u8 {
        var mask_bytes: [16]u8 = @splat(0);
        const clamped: usize = @min(prefix, 128);
        const full = clamped / 8;
        const rem: u3 = @intCast(clamped % 8);
        for (0..full) |i| mask_bytes[i] = 0xFF;
        if (rem > 0 and full < 16) {
            mask_bytes[full] = @as(u8, 0xFF) << @intCast(8 - @as(u4, rem));
        }

        return formatIpv6(mask_bytes, buf);
    }

    fn formatMac(addr: [8]u8, len: u32, buf: *[24]u8) []const u8 {
        if (len != 6) return "00:00:00:00:00:00";

        return std.fmt.bufPrint(buf, "{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}:{x:0>2}", .{
            addr[0], addr[1], addr[2], addr[3], addr[4], addr[5],
        }) catch unreachable;
    }

    fn makeIpv4Entry(ip: [4]u8, prefix: u8, mac: []const u8, internal: bool) V {
        var ip_buf: [32]u8 = undefined;
        var mask_buf: [32]u8 = undefined;
        var cidr_buf: [48]u8 = undefined;
        const ip_s = formatIpv4(ip, &ip_buf);
        const mask_s = formatIpv4Mask(prefix, &mask_buf);
        const cidr_v: V = if (prefix <= 32)
            RtHelpers.makeStr(std.fmt.bufPrint(&cidr_buf, "{s}/{d}", .{ ip_s, prefix }) catch unreachable)
        else
            V.nil;

        return Collection.make(false, &.{
            str("address"),  RtHelpers.makeStr(ip_s),
            str("netmask"),  RtHelpers.makeStr(mask_s),
            str("family"),   str("IPv4"),
            str("mac"),      RtHelpers.makeStr(mac),
            str("internal"), boolean(internal),
            str("cidr"),     cidr_v,
        });
    }

    fn makeIpv6Entry(ip: [16]u8, prefix: u8, mac: []const u8, internal: bool, scope_id: u32) V {
        var ip_buf: [64]u8 = undefined;
        var mask_buf: [64]u8 = undefined;
        var cidr_buf: [80]u8 = undefined;
        const ip_s = formatIpv6(ip, &ip_buf);
        const mask_s = formatIpv6Mask(prefix, &mask_buf);
        const cidr_v: V = if (prefix <= 128)
            RtHelpers.makeStr(std.fmt.bufPrint(&cidr_buf, "{s}/{d}", .{ ip_s, prefix }) catch unreachable)
        else
            V.nil;
        return Collection.make(false, &.{
            str("address"),  RtHelpers.makeStr(ip_s),
            str("netmask"),  RtHelpers.makeStr(mask_s),
            str("family"),   str("IPv6"),
            str("mac"),      RtHelpers.makeStr(mac),
            str("internal"), boolean(internal),
            str("scopeid"),  num(@floatFromInt(scope_id)),
            str("cidr"),     cidr_v,
        });
    }

    fn appendBucketAddr(buckets: *std.ArrayList(IfaceBucket), name: []const u8, val: V) void {
        for (buckets.items) |*b| {
            if (eq(u8, b.name, name)) {
                b.addrs.append(allocator, val) catch @panic("out of memory");
                return;
            }
        }
        var list: std.ArrayList(V) = .empty;
        list.append(allocator, val) catch @panic("out of memory");
        buckets.append(allocator, .{
            .name = allocator.dupe(u8, name) catch @panic("out of memory"),
            .addrs = list,
        }) catch @panic("out of memory");
    }

    fn makeLoopbackFallback() V {
        const lo4 = makeIpv4Entry(.{ 127, 0, 0, 1 }, 8, "00:00:00:00:00:00", true);
        const lo6 =
            makeIpv6Entry(
                .{ 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 },
                128,
                "00:00:00:00:00:00",
                true,
                0,
            );
        return Collection.make(false, &.{
            str("lo"), Collection.make(true, &.{ lo4, lo6 }),
        });
    }

    fn collectWinAdapter(adapter: *const IP_ADAPTER_ADDRESSES_LH, buckets: *std.ArrayList(IfaceBucket)) void {
        if (adapter.OperStatus != 1) return;
        const name_owned: []u8 = if (adapter.FriendlyName) |wn|
            std.unicode.wtf16LeToWtf8Alloc(allocator, std.mem.span(wn)) catch
                allocator.dupe(u8, "interface") catch @panic("out of memory")
        else
            allocator.dupe(u8, "interface") catch @panic("out of memory");
        defer allocator.free(name_owned);
        var mac_buf: [24]u8 = undefined;
        const mac = formatMac(adapter.PhysicalAddress, adapter.PhysicalAddressLength, &mac_buf);
        const internal = adapter.IfType == 24;
        var uptr = adapter.FirstUnicastAddress;
        while (uptr) |uaddr| : (uptr = uaddr.Next) {
            const sa_ptr = uaddr.Address.lpSockaddr orelse continue;
            const sa_len = uaddr.Address.iSockaddrLength;
            if (sa_len < 2) continue;
            const family = std.mem.readInt(u16, sa_ptr[0..2], .little);
            if (family == 2 and sa_len >= 8) {
                const ip = [4]u8{ sa_ptr[4], sa_ptr[5], sa_ptr[6], sa_ptr[7] };
                appendBucketAddr(
                    buckets,
                    name_owned,
                    makeIpv4Entry(ip, uaddr.OnLinkPrefixLength, mac, internal),
                );
            } else if (family == 23 and sa_len >= 28) {
                var ip6: [16]u8 = undefined;
                @memcpy(&ip6, sa_ptr[8..24]);
                const scope_id = std.mem.readInt(u32, sa_ptr[24..28], .little);
                appendBucketAddr(
                    buckets,
                    name_owned,
                    makeIpv6Entry(ip6, uaddr.OnLinkPrefixLength, mac, internal, scope_id),
                );
            }
        }
    }

    fn networkInterfacesWin() V {
        const lib = WinOsExtra.LoadLibraryA("iphlpapi.dll") orelse return makeLoopbackFallback();
        defer _ = WinOsExtra.FreeLibrary(lib);
        const raw_fn = WinOsExtra.GetProcAddress(lib, "GetAdaptersAddresses") orelse
            return makeLoopbackFallback();
        const get_adapters: WinOsExtra.GetAdaptersFn = @ptrCast(@alignCast(raw_fn));
        var buf_len: u32 = 16384;
        var storage: []u64 = &.{};
        defer if (storage.len > 0) allocator.free(storage);
        var ok = false;
        for (0..4) |_| {
            if (storage.len > 0) allocator.free(storage);
            storage = allocator.alloc(u64, (@as(usize, buf_len) + 7) / 8) catch @panic("out of memory");
            const rc = get_adapters(0, 0x000E, null, storage.ptr, &buf_len);
            if (rc == 0) {
                ok = true;
                break;
            }
            if (rc != 111 or buf_len == 0 or buf_len > 16 * 1024 * 1024) break;
        }
        if (!ok or storage.len == 0) return makeLoopbackFallback();
        var buckets: std.ArrayList(IfaceBucket) = .empty;
        defer buckets.deinit(allocator);
        var cur: ?*const IP_ADAPTER_ADDRESSES_LH =
            @as(*const IP_ADAPTER_ADDRESSES_LH, @ptrCast(storage.ptr));
        while (cur) |adapter| : (cur = adapter.Next) collectWinAdapter(adapter, &buckets);
        if (buckets.items.len == 0) return makeLoopbackFallback();
        var pack: Pack = .{};
        defer pack.free();
        for (buckets.items) |*b| {
            pack.add(String.adopt(b.name));
            pack.add(Collection.make(true, b.addrs.items));
            b.addrs.deinit(allocator);
        }
        return Collection.make(false, pack.values.items);
    }

    fn networkInterfaces(args: []const V) V {
        defer Builtins.release(args);
        if (builtin.os.tag == .windows) return networkInterfacesWin();
        return makeLoopbackFallback();
    }

    fn parsePid(v: V) ?i32 {
        if (v.isUndef()) return 0;
        if (!v.isNum()) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"pid\" argument must be of type number",
            );
            return null;
        }
        if (!std.math.isFinite(v.asNum()) or
            @trunc(v.asNum()) != v.asNum() or
            v.asNum() < -2_147_483_648.0 or
            v.asNum() > 2_147_483_647.0)
        {
            _ = RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"pid\" is out of range",
            );
            return null;
        }
        return @intFromFloat(v.asNum());
    }

    fn throwWinPrioErr(code: u32, op: []const u8) V {
        const err_code: []const u8 = if (code == 5) "EACCES" else "ESRCH";
        const msg = std.fmt.allocPrint(allocator, "{s}: {s} failed", .{ err_code, op }) catch
            @panic("out of memory");
        const value = Collection.make(false, &.{
            str("name"),    str("Error"),
            str("message"), String.adopt(msg),
            str("code"),    str(err_code),
        });
        value.asCol().is_error = true;
        pending = value;
        return .undef;
    }

    fn getPriority(args: []const V) V {
        defer Builtins.release(args);
        const pid = parsePid(Builtins.arg(args, 0)) orelse return .undef;
        if (builtin.os.tag == .windows) {
            if (pid < 0) return throwWinPrioErr(87, "uv_os_getpriority");
            const need_close = pid != 0;
            const handle = if (pid == 0)
                WinOsExtra.GetCurrentProcess()
            else
                WinOsExtra.OpenProcess(WinOsExtra.PROCESS_QUERY_LIMITED_INFORMATION, 0, @intCast(pid)) orelse
                    return throwWinPrioErr(WinOsExtra.GetLastError(), "uv_os_getpriority");
            defer if (need_close) {
                _ = WinOsExtra.CloseHandle(handle);
            };
            const cls = WinOsExtra.GetPriorityClass(handle);
            if (cls == 0) {
                return throwWinPrioErr(WinOsExtra.GetLastError(), "uv_os_getpriority");
            }
            const prio: f64 = switch (cls) {
                WinOsExtra.IDLE_PRIORITY_CLASS => 19,
                WinOsExtra.BELOW_NORMAL_PRIORITY_CLASS => 10,
                WinOsExtra.NORMAL_PRIORITY_CLASS => 0,
                WinOsExtra.ABOVE_NORMAL_PRIORITY_CLASS => -7,
                WinOsExtra.HIGH_PRIORITY_CLASS => -14,
                WinOsExtra.REALTIME_PRIORITY_CLASS => -20,
                else => 0,
            };
            return num(prio);
        }
        if (comptime @hasDecl(std.c, "getpriority")) {
            const p = std.c.getpriority(0, @intCast(@max(pid, 0)));
            return num(@floatFromInt(p));
        }
        return num(0);
    }

    fn setPriority(args: []const V) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        const a1 = Builtins.arg(args, 1);
        const pid_v: V = if (a1.isUndef()) num(0) else a0;
        const prio_v: V = if (a1.isUndef()) a0 else a1;
        const pid = parsePid(pid_v) orelse return .undef;
        if (!prio_v.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"priority\" argument must be of type number",
            );
        }
        if (!std.math.isFinite(prio_v.asNum()) or
            @trunc(prio_v.asNum()) != prio_v.asNum() or
            prio_v.asNum() < -20.0 or
            prio_v.asNum() > 19.0)
        {
            return RtHelpers.throwCodeError(
                "RangeError",
                "ERR_OUT_OF_RANGE",
                "The value of \"priority\" is out of range. It must be >= -20 and <= 19",
            );
        }
        const prio: i32 = @intFromFloat(prio_v.asNum());
        if (builtin.os.tag == .windows) {
            if (pid < 0) return throwWinPrioErr(87, "uv_os_setpriority");
            const cls: u32 = if (prio >= 15)
                WinOsExtra.IDLE_PRIORITY_CLASS
            else if (prio >= 5)
                WinOsExtra.BELOW_NORMAL_PRIORITY_CLASS
            else if (prio >= -4)
                WinOsExtra.NORMAL_PRIORITY_CLASS
            else if (prio >= -10)
                WinOsExtra.ABOVE_NORMAL_PRIORITY_CLASS
            else if (prio >= -17)
                WinOsExtra.HIGH_PRIORITY_CLASS
            else
                WinOsExtra.REALTIME_PRIORITY_CLASS;
            const need_close = pid != 0;
            const handle = if (pid == 0)
                WinOsExtra.GetCurrentProcess()
            else
                WinOsExtra.OpenProcess(WinOsExtra.PROCESS_SET_INFORMATION, 0, @intCast(pid)) orelse
                    return throwWinPrioErr(WinOsExtra.GetLastError(), "uv_os_setpriority");
            defer if (need_close) {
                _ = WinOsExtra.CloseHandle(handle);
            };
            if (WinOsExtra.SetPriorityClass(handle, cls) == 0) {
                return throwWinPrioErr(WinOsExtra.GetLastError(), "uv_os_setpriority");
            }
            return .undef;
        }
        if (comptime @hasDecl(std.c, "setpriority")) {
            if (std.c.setpriority(0, @intCast(@max(pid, 0)), @intCast(prio)) != 0) {
                return RtHelpers.throwCodeError("Error", "EACCES", "setpriority failed");
            }
        }
        return .undef;
    }
};
