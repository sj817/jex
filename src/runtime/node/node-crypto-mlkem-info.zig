// Native node:crypto UUIDv7, getCipherInfo, FIPS, and heap helpers, split from node-crypto-mlkem.zig.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
var allocator: std.mem.Allocator = undefined;
var global_io: std.Io = undefined;
// @jex-zls:end

pub const NodeCryptoMlKemInfo = struct {
    const eq = std.mem.eql;
    const eqlCI = std.ascii.eqlIgnoreCase;

    const CipherInfo = struct {
        name: []const u8,
        alias: ?[]const u8,
        nid: u32,
        mode: []const u8,
        block_size: ?u32,
        iv_len: ?u32,
        key_len: u32,
    };

    const cipher_table = [_]CipherInfo{
        .{
            .name = "aes-128-cbc",
            .alias = null,
            .nid = 419,
            .mode = "cbc",
            .block_size = 16,
            .iv_len = 16,
            .key_len = 16,
        },
        .{
            .name = "aes-192-cbc",
            .alias = null,
            .nid = 423,
            .mode = "cbc",
            .block_size = 16,
            .iv_len = 16,
            .key_len = 24,
        },
        .{
            .name = "aes-256-cbc",
            .alias = null,
            .nid = 427,
            .mode = "cbc",
            .block_size = 16,
            .iv_len = 16,
            .key_len = 32,
        },
        .{
            .name = "aes-128-ecb",
            .alias = null,
            .nid = 418,
            .mode = "ecb",
            .block_size = 16,
            .iv_len = null,
            .key_len = 16,
        },
        .{
            .name = "aes-192-ecb",
            .alias = null,
            .nid = 422,
            .mode = "ecb",
            .block_size = 16,
            .iv_len = null,
            .key_len = 24,
        },
        .{
            .name = "aes-256-ecb",
            .alias = null,
            .nid = 426,
            .mode = "ecb",
            .block_size = 16,
            .iv_len = null,
            .key_len = 32,
        },
        .{
            .name = "aes-128-ctr",
            .alias = null,
            .nid = 904,
            .mode = "ctr",
            .block_size = 1,
            .iv_len = 16,
            .key_len = 16,
        },
        .{
            .name = "aes-192-ctr",
            .alias = null,
            .nid = 905,
            .mode = "ctr",
            .block_size = 1,
            .iv_len = 16,
            .key_len = 24,
        },
        .{
            .name = "aes-256-ctr",
            .alias = null,
            .nid = 906,
            .mode = "ctr",
            .block_size = 1,
            .iv_len = 16,
            .key_len = 32,
        },
        .{
            .name = "id-aes128-gcm",
            .alias = "aes-128-gcm",
            .nid = 895,
            .mode = "gcm",
            .block_size = 1,
            .iv_len = 12,
            .key_len = 16,
        },
        .{
            .name = "id-aes192-gcm",
            .alias = "aes-192-gcm",
            .nid = 898,
            .mode = "gcm",
            .block_size = 1,
            .iv_len = 12,
            .key_len = 24,
        },
        .{
            .name = "id-aes256-gcm",
            .alias = "aes-256-gcm",
            .nid = 901,
            .mode = "gcm",
            .block_size = 1,
            .iv_len = 12,
            .key_len = 32,
        },
        .{
            .name = "chacha20-poly1305",
            .alias = null,
            .nid = 1018,
            .mode = "stream",
            .block_size = null,
            .iv_len = 12,
            .key_len = 32,
        },
    };

    pub fn randomUUIDv7(args: []const V) V {
        defer Builtins.release(args);
        const now_ms_raw = std.Io.Clock.real.now(global_io).toMilliseconds();
        const ts: u64 = if (now_ms_raw > 0) @intCast(now_ms_raw) else 0;
        var rand_bytes: [10]u8 = undefined;
        global_io.randomSecure(&rand_bytes) catch global_io.random(&rand_bytes);
        var bytes: [16]u8 = undefined;
        bytes[0] = @truncate(ts >> 40);
        bytes[1] = @truncate(ts >> 32);
        bytes[2] = @truncate(ts >> 24);
        bytes[3] = @truncate(ts >> 16);
        bytes[4] = @truncate(ts >> 8);
        bytes[5] = @truncate(ts);
        bytes[6] = (rand_bytes[0] & 0x0f) | 0x70;
        bytes[7] = rand_bytes[1];
        bytes[8] = (rand_bytes[2] & 0x3f) | 0x80;
        @memcpy(bytes[9..16], rand_bytes[3..10]);
        const hex = "0123456789abcdef";
        const out = allocator.alloc(u8, 36) catch @panic("out of memory");
        var pos: usize = 0;

        for (bytes, 0..) |b, i| {
            if (i == 4 or i == 6 or i == 8 or i == 10) {
                out[pos] = '-';
                pos += 1;
            }
            out[pos] = hex[b >> 4];
            out[pos + 1] = hex[b & 0x0f];
            pos += 2;
        }

        return String.adopt(out);
    }

    pub fn findCipherInfo(arg0: V) ?CipherInfo {
        if (arg0.isStr()) {
            const s = arg0.asStr().bytes;
            for (cipher_table) |info| {
                if (eqlCI(s, info.name)) return info;
                if (info.alias) |a| {
                    if (eqlCI(s, a)) {
                        return info;
                    }
                }
            }
            return null;
        }
        if (arg0.isNum()) {
            const x = arg0.asNum();
            if (!std.math.isFinite(x) or @trunc(x) != x or x < 0.0 or x > 2147483647.0) {
                return null;
            }
            const nid: u32 = @intFromFloat(x);
            for (cipher_table) |info| {
                if (info.nid == nid) return info;
            }
        }
        return null;
    }

    pub fn matchesCipherOpts(info: CipherInfo, opts_v: V, ok_out: *bool) bool {
        ok_out.* = true;
        if (opts_v.isUndef()) return true;
        if (!opts_v.isCol() or opts_v.asCol().kind != .object) {
            _ = RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"options\" argument must be of type object",
            );
            ok_out.* = false;
            return false;
        }
        const obj = opts_v.asCol();

        if (obj.lookup("keyLength")) |kl_s| {
            if (!kl_s.*.isUndef()) {
                if (!kl_s.*.isNum()) {
                    _ = RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.keyLength\" property must be of type number",
                    );
                    ok_out.* = false;
                    return false;
                }
                const kl = kl_s.asNum();
                const want_kl: f64 = @floatFromInt(info.key_len);
                if (!std.math.isFinite(kl) or @trunc(kl) != kl or kl != want_kl) {
                    return false;
                }
            }
        }

        if (obj.lookup("ivLength")) |iv_s| {
            if (!iv_s.*.isUndef()) {
                if (!iv_s.*.isNum()) {
                    _ = RtHelpers.throwCodeError(
                        "TypeError",
                        "ERR_INVALID_ARG_TYPE",
                        "The \"options.ivLength\" property must be of type number",
                    );
                    ok_out.* = false;
                    return false;
                }
                const iv = iv_s.asNum();
                if (!std.math.isFinite(iv) or @trunc(iv) != iv) return false;
                if (eq(u8, info.mode, "ecb")) {
                    if (iv != 0.0) return false;
                } else if (eq(u8, info.mode, "gcm")) {
                    if (iv < 0.0 or iv > 2147483647.0) return false;
                } else {
                    const expected: f64 = @floatFromInt(info.iv_len.?);
                    if (iv != expected) return false;
                }
            }
        }

        return true;
    }

    pub fn getCipherInfo(args: []const V) V {
        defer Builtins.release(args);
        const arg0 = Builtins.arg(args, 0);
        if (!arg0.isStr() and !arg0.isNum()) {
            return RtHelpers.throwCodeError(
                "TypeError",
                "ERR_INVALID_ARG_TYPE",
                "The \"nameOrNid\" argument must be of type string or number",
            );
        }

        const info = findCipherInfo(arg0) orelse return .undef;
        var ok = true;
        const matched = matchesCipherOpts(info, Builtins.arg(args, 1), &ok);

        if (!ok or !matched) return .undef;
        var pack: Pack = .{};
        defer pack.free();
        pack.add(str("mode"));
        pack.add(str(info.mode));
        pack.add(str("name"));
        pack.add(str(info.name));
        pack.add(str("nid"));
        pack.add(num(@floatFromInt(info.nid)));

        if (info.block_size) |bs| {
            pack.add(str("blockSize"));
            pack.add(num(@floatFromInt(bs)));
        }

        if (info.iv_len) |iv| {
            pack.add(str("ivLength"));
            pack.add(num(@floatFromInt(iv)));
        }
        pack.add(str("keyLength"));
        pack.add(num(@floatFromInt(info.key_len)));

        return Collection.make(false, pack.values.items);
    }

    pub fn getFips(args: []const V) V {
        defer Builtins.release(args);
        return num(0);
    }

    pub fn setFips(args: []const V) V {
        defer Builtins.release(args);
        if (Builtins.arg(args, 0).truthy()) {
            return RtHelpers.throwCodeError(
                "Error",
                "ERR_CRYPTO_FIPS_UNAVAILABLE",
                "Cannot set FIPS mode; FIPS provider is not available",
            );
        }

        return .undef;
    }

    pub fn secureHeapUsed(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(false, &.{
            str("total"),       num(0),
            str("used"),        num(0),
            str("utilization"), .nil,
            str("min"),         num(2),
        });
    }
};
