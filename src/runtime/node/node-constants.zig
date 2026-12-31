// Native node:constants, fs/os/zlib/crypto constants, and WHATWG DOMException.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const Builtins = _zls.Builtins;
const CallStack = _zls.CallStack;
const Collection = _zls.Collection;
const Pack = _zls.Pack;
const RtHelpers = _zls.RtHelpers;
const String = _zls.String;
const V = _zls.V;
const num = _zls.num;
const str = _zls.str;
// @jex-zls:end
pub const NodeConstants = struct {
    const builtin = @import("builtin");
    const Pair = struct { name: []const u8, val: f64 };

    const fs_win = [_]Pair{
        .{ .name = "F_OK", .val = 0 },
        .{ .name = "R_OK", .val = 4 },
        .{ .name = "W_OK", .val = 2 },
        .{ .name = "X_OK", .val = 1 },
        .{ .name = "O_RDONLY", .val = 0 },
        .{ .name = "O_WRONLY", .val = 1 },
        .{ .name = "O_RDWR", .val = 2 },
        .{ .name = "O_CREAT", .val = 256 },
        .{ .name = "O_EXCL", .val = 1024 },
        .{ .name = "O_TRUNC", .val = 512 },
        .{ .name = "O_APPEND", .val = 8 },
        .{ .name = "COPYFILE_EXCL", .val = 1 },
        .{ .name = "COPYFILE_FICLONE", .val = 2 },
        .{ .name = "COPYFILE_FICLONE_FORCE", .val = 4 },
        .{ .name = "S_IFMT", .val = 61440 },
        .{ .name = "S_IFREG", .val = 32768 },
        .{ .name = "S_IFDIR", .val = 16384 },
        .{ .name = "S_IFLNK", .val = 40960 },
        .{ .name = "S_IFCHR", .val = 8192 },
        .{ .name = "S_IFIFO", .val = 4096 },
        .{ .name = "S_IRUSR", .val = 256 },
        .{ .name = "S_IWUSR", .val = 128 },
        .{ .name = "UV_FS_COPYFILE_EXCL", .val = 1 },
        .{ .name = "UV_FS_COPYFILE_FICLONE", .val = 2 },
        .{ .name = "UV_FS_COPYFILE_FICLONE_FORCE", .val = 4 },
        .{ .name = "UV_FS_O_FILEMAP", .val = 536870912 },
        .{ .name = "UV_FS_O_RANDOM", .val = 16 },
        .{ .name = "UV_FS_O_SEQUENTIAL", .val = 32 },
        .{ .name = "UV_FS_O_SHORT_LIVED", .val = 4096 },
        .{ .name = "UV_FS_O_TEMPORARY", .val = 64 },
        .{ .name = "UV_FS_SYMLINK_DIR", .val = 1 },
        .{ .name = "UV_FS_SYMLINK_JUNCTION", .val = 2 },
    };

    const fs_posix = [_]Pair{
        .{ .name = "F_OK", .val = 0 },
        .{ .name = "R_OK", .val = 4 },
        .{ .name = "W_OK", .val = 2 },
        .{ .name = "X_OK", .val = 1 },
        .{ .name = "O_RDONLY", .val = 0 },
        .{ .name = "O_WRONLY", .val = 1 },
        .{ .name = "O_RDWR", .val = 2 },
        .{ .name = "O_CREAT", .val = 64 },
        .{ .name = "O_EXCL", .val = 128 },
        .{ .name = "O_TRUNC", .val = 512 },
        .{ .name = "O_APPEND", .val = 1024 },
        .{ .name = "COPYFILE_EXCL", .val = 1 },
        .{ .name = "COPYFILE_FICLONE", .val = 2 },
        .{ .name = "COPYFILE_FICLONE_FORCE", .val = 4 },
        .{ .name = "S_IFMT", .val = 61440 },
        .{ .name = "S_IFREG", .val = 32768 },
        .{ .name = "S_IFDIR", .val = 16384 },
        .{ .name = "S_IFLNK", .val = 40960 },
        .{ .name = "S_IFCHR", .val = 8192 },
        .{ .name = "S_IFIFO", .val = 4096 },
        .{ .name = "S_IRUSR", .val = 256 },
        .{ .name = "S_IWUSR", .val = 128 },
        .{ .name = "UV_FS_COPYFILE_EXCL", .val = 1 },
        .{ .name = "UV_FS_COPYFILE_FICLONE", .val = 2 },
        .{ .name = "UV_FS_COPYFILE_FICLONE_FORCE", .val = 4 },
        .{ .name = "UV_FS_SYMLINK_DIR", .val = 1 },
        .{ .name = "UV_FS_SYMLINK_JUNCTION", .val = 2 },
    };

    const priority_table = [_]Pair{
        .{ .name = "PRIORITY_LOW", .val = 19 },
        .{ .name = "PRIORITY_BELOW_NORMAL", .val = 10 },
        .{ .name = "PRIORITY_NORMAL", .val = 0 },
        .{ .name = "PRIORITY_ABOVE_NORMAL", .val = -7 },
        .{ .name = "PRIORITY_HIGH", .val = -14 },
        .{ .name = "PRIORITY_HIGHEST", .val = -20 },
    };

    const signals_win = [_]Pair{
        .{ .name = "SIGHUP", .val = 1 },
        .{ .name = "SIGINT", .val = 2 },
        .{ .name = "SIGQUIT", .val = 3 },
        .{ .name = "SIGILL", .val = 4 },
        .{ .name = "SIGABRT", .val = 22 },
        .{ .name = "SIGFPE", .val = 8 },
        .{ .name = "SIGKILL", .val = 9 },
        .{ .name = "SIGSEGV", .val = 11 },
        .{ .name = "SIGTERM", .val = 15 },
        .{ .name = "SIGBREAK", .val = 21 },
        .{ .name = "SIGWINCH", .val = 28 },
    };

    const signals_posix = [_]Pair{
        .{ .name = "SIGHUP", .val = 1 },
        .{ .name = "SIGINT", .val = 2 },
        .{ .name = "SIGQUIT", .val = 3 },
        .{ .name = "SIGILL", .val = 4 },
        .{ .name = "SIGTRAP", .val = 5 },
        .{ .name = "SIGABRT", .val = 6 },
        .{ .name = "SIGBUS", .val = 7 },
        .{ .name = "SIGFPE", .val = 8 },
        .{ .name = "SIGKILL", .val = 9 },
        .{ .name = "SIGUSR1", .val = 10 },
        .{ .name = "SIGSEGV", .val = 11 },
        .{ .name = "SIGUSR2", .val = 12 },
        .{ .name = "SIGPIPE", .val = 13 },
        .{ .name = "SIGALRM", .val = 14 },
        .{ .name = "SIGTERM", .val = 15 },
        .{ .name = "SIGCHLD", .val = 17 },
        .{ .name = "SIGCONT", .val = 18 },
        .{ .name = "SIGSTOP", .val = 19 },
        .{ .name = "SIGTSTP", .val = 20 },
        .{ .name = "SIGWINCH", .val = 28 },
    };

    const errno_win = [_]Pair{
        .{ .name = "E2BIG", .val = 7 },
        .{ .name = "EACCES", .val = 13 },
        .{ .name = "EADDRINUSE", .val = 100 },
        .{ .name = "EADDRNOTAVAIL", .val = 101 },
        .{ .name = "EAGAIN", .val = 11 },
        .{ .name = "EBADF", .val = 9 },
        .{ .name = "EBUSY", .val = 16 },
        .{ .name = "ECONNABORTED", .val = 106 },
        .{ .name = "ECONNREFUSED", .val = 107 },
        .{ .name = "ECONNRESET", .val = 108 },
        .{ .name = "EEXIST", .val = 17 },
        .{ .name = "EFAULT", .val = 14 },
        .{ .name = "EFBIG", .val = 27 },
        .{ .name = "EHOSTUNREACH", .val = 110 },
        .{ .name = "EINTR", .val = 4 },
        .{ .name = "EINVAL", .val = 22 },
        .{ .name = "EIO", .val = 5 },
        .{ .name = "EISCONN", .val = 113 },
        .{ .name = "EISDIR", .val = 21 },
        .{ .name = "ELOOP", .val = 114 },
        .{ .name = "EMFILE", .val = 24 },
        .{ .name = "ENAMETOOLONG", .val = 38 },
        .{ .name = "ENETUNREACH", .val = 118 },
        .{ .name = "ENFILE", .val = 23 },
        .{ .name = "ENOBUFS", .val = 119 },
        .{ .name = "ENODEV", .val = 19 },
        .{ .name = "ENOENT", .val = 2 },
        .{ .name = "ENOMEM", .val = 12 },
        .{ .name = "ENOSPC", .val = 28 },
        .{ .name = "ENOTCONN", .val = 126 },
        .{ .name = "ENOTDIR", .val = 20 },
        .{ .name = "ENOTEMPTY", .val = 41 },
        .{ .name = "ENOTSOCK", .val = 128 },
        .{ .name = "ENOTSUP", .val = 129 },
        .{ .name = "EPERM", .val = 1 },
        .{ .name = "EPIPE", .val = 32 },
        .{ .name = "EPROTONOSUPPORT", .val = 135 },
        .{ .name = "ERANGE", .val = 34 },
        .{ .name = "EROFS", .val = 30 },
        .{ .name = "ESPIPE", .val = 29 },
        .{ .name = "ESRCH", .val = 3 },
        .{ .name = "ETIMEDOUT", .val = 138 },
        .{ .name = "EWOULDBLOCK", .val = 140 },
        .{ .name = "EXDEV", .val = 18 },
        .{ .name = "EAFNOSUPPORT", .val = 102 },
        .{ .name = "EALREADY", .val = 103 },
        .{ .name = "EBADMSG", .val = 104 },
        .{ .name = "ECANCELED", .val = 105 },
        .{ .name = "ECHILD", .val = 10 },
        .{ .name = "EDEADLK", .val = 36 },
        .{ .name = "EDESTADDRREQ", .val = 109 },
        .{ .name = "EDOM", .val = 33 },
        .{ .name = "EIDRM", .val = 111 },
        .{ .name = "EILSEQ", .val = 42 },
        .{ .name = "EINPROGRESS", .val = 112 },
        .{ .name = "EMLINK", .val = 31 },
        .{ .name = "EMSGSIZE", .val = 115 },
        .{ .name = "ENETDOWN", .val = 116 },
        .{ .name = "ENETRESET", .val = 117 },
        .{ .name = "ENODATA", .val = 120 },
        .{ .name = "ENOEXEC", .val = 8 },
        .{ .name = "ENOLCK", .val = 39 },
        .{ .name = "ENOLINK", .val = 121 },
        .{ .name = "ENOMSG", .val = 122 },
        .{ .name = "ENOPROTOOPT", .val = 123 },
        .{ .name = "ENOSR", .val = 124 },
        .{ .name = "ENOSTR", .val = 125 },
        .{ .name = "ENOSYS", .val = 40 },
        .{ .name = "ENOTTY", .val = 25 },
        .{ .name = "ENXIO", .val = 6 },
        .{ .name = "EOPNOTSUPP", .val = 130 },
        .{ .name = "EOVERFLOW", .val = 132 },
        .{ .name = "EPROTO", .val = 134 },
        .{ .name = "EPROTOTYPE", .val = 136 },
        .{ .name = "ETIME", .val = 137 },
        .{ .name = "ETXTBSY", .val = 139 },
        .{ .name = "WSAEACCES", .val = 10013 },
        .{ .name = "WSAEADDRINUSE", .val = 10048 },
        .{ .name = "WSAECONNREFUSED", .val = 10061 },
        .{ .name = "WSAECONNRESET", .val = 10054 },
        .{ .name = "WSAETIMEDOUT", .val = 10060 },
        .{ .name = "WSAEWOULDBLOCK", .val = 10035 },
        .{ .name = "WSAEINPROGRESS", .val = 10036 },
        .{ .name = "WSAEINTR", .val = 10004 },
        .{ .name = "WSAEINVAL", .val = 10022 },
        .{ .name = "WSAEISCONN", .val = 10056 },
        .{ .name = "WSAENOTCONN", .val = 10057 },
        .{ .name = "WSAENOTSOCK", .val = 10038 },
        .{ .name = "WSAEMSGSIZE", .val = 10040 },
        .{ .name = "WSAEHOSTUNREACH", .val = 10065 },
        .{ .name = "WSAENETUNREACH", .val = 10051 },
        .{ .name = "WSAENETDOWN", .val = 10050 },
        .{ .name = "WSAECONNABORTED", .val = 10053 },
        .{ .name = "WSAEADDRNOTAVAIL", .val = 10049 },
        .{ .name = "WSAEAFNOSUPPORT", .val = 10047 },
        .{ .name = "WSAEALREADY", .val = 10037 },
        .{ .name = "WSAECANCELLED", .val = 10103 },
    };

    const errno_posix = [_]Pair{
        .{ .name = "E2BIG", .val = 7 },
        .{ .name = "EACCES", .val = 13 },
        .{ .name = "EADDRINUSE", .val = 98 },
        .{ .name = "EADDRNOTAVAIL", .val = 99 },
        .{ .name = "EAGAIN", .val = 11 },
        .{ .name = "EBADF", .val = 9 },
        .{ .name = "EBUSY", .val = 16 },
        .{ .name = "ECONNABORTED", .val = 103 },
        .{ .name = "ECONNREFUSED", .val = 111 },
        .{ .name = "ECONNRESET", .val = 104 },
        .{ .name = "EEXIST", .val = 17 },
        .{ .name = "EFAULT", .val = 14 },
        .{ .name = "EFBIG", .val = 27 },
        .{ .name = "EHOSTUNREACH", .val = 113 },
        .{ .name = "EINTR", .val = 4 },
        .{ .name = "EINVAL", .val = 22 },
        .{ .name = "EIO", .val = 5 },
        .{ .name = "EISCONN", .val = 106 },
        .{ .name = "EISDIR", .val = 21 },
        .{ .name = "ELOOP", .val = 40 },
        .{ .name = "EMFILE", .val = 24 },
        .{ .name = "ENAMETOOLONG", .val = 36 },
        .{ .name = "ENETUNREACH", .val = 101 },
        .{ .name = "ENFILE", .val = 23 },
        .{ .name = "ENOBUFS", .val = 105 },
        .{ .name = "ENODEV", .val = 19 },
        .{ .name = "ENOENT", .val = 2 },
        .{ .name = "ENOMEM", .val = 12 },
        .{ .name = "ENOSPC", .val = 28 },
        .{ .name = "ENOTCONN", .val = 107 },
        .{ .name = "ENOTDIR", .val = 20 },
        .{ .name = "ENOTEMPTY", .val = 39 },
        .{ .name = "ENOTSOCK", .val = 88 },
        .{ .name = "ENOTSUP", .val = 95 },
        .{ .name = "EPERM", .val = 1 },
        .{ .name = "EPIPE", .val = 32 },
        .{ .name = "EPROTONOSUPPORT", .val = 93 },
        .{ .name = "ERANGE", .val = 34 },
        .{ .name = "EROFS", .val = 30 },
        .{ .name = "ESPIPE", .val = 29 },
        .{ .name = "ESRCH", .val = 3 },
        .{ .name = "ETIMEDOUT", .val = 110 },
        .{ .name = "EWOULDBLOCK", .val = 11 },
        .{ .name = "EXDEV", .val = 18 },
    };

    const zlib_table = [_]Pair{
        .{ .name = "Z_NO_FLUSH", .val = 0 },
        .{ .name = "Z_PARTIAL_FLUSH", .val = 1 },
        .{ .name = "Z_SYNC_FLUSH", .val = 2 },
        .{ .name = "Z_FULL_FLUSH", .val = 3 },
        .{ .name = "Z_FINISH", .val = 4 },
        .{ .name = "Z_BLOCK", .val = 5 },
        .{ .name = "Z_OK", .val = 0 },
        .{ .name = "Z_STREAM_END", .val = 1 },
        .{ .name = "Z_NEED_DICT", .val = 2 },
        .{ .name = "Z_ERRNO", .val = -1 },
        .{ .name = "Z_STREAM_ERROR", .val = -2 },
        .{ .name = "Z_DATA_ERROR", .val = -3 },
        .{ .name = "Z_MEM_ERROR", .val = -4 },
        .{ .name = "Z_BUF_ERROR", .val = -5 },
        .{ .name = "Z_VERSION_ERROR", .val = -6 },
        .{ .name = "Z_NO_COMPRESSION", .val = 0 },
        .{ .name = "Z_BEST_SPEED", .val = 1 },
        .{ .name = "Z_BEST_COMPRESSION", .val = 9 },
        .{ .name = "Z_DEFAULT_COMPRESSION", .val = -1 },
        .{ .name = "Z_FILTERED", .val = 1 },
        .{ .name = "Z_HUFFMAN_ONLY", .val = 2 },
        .{ .name = "Z_RLE", .val = 3 },
        .{ .name = "Z_FIXED", .val = 4 },
        .{ .name = "Z_DEFAULT_STRATEGY", .val = 0 },
        .{ .name = "Z_MIN_WINDOWBITS", .val = 8 },
        .{ .name = "Z_MAX_WINDOWBITS", .val = 15 },
        .{ .name = "Z_DEFAULT_WINDOWBITS", .val = 15 },
        .{ .name = "Z_MIN_CHUNK", .val = 64 },
        .{ .name = "Z_DEFAULT_CHUNK", .val = 16384 },
        .{ .name = "Z_MIN_MEMLEVEL", .val = 1 },
        .{ .name = "Z_MAX_MEMLEVEL", .val = 9 },
        .{ .name = "Z_DEFAULT_MEMLEVEL", .val = 8 },
        .{ .name = "Z_MIN_LEVEL", .val = -1 },
        .{ .name = "Z_MAX_LEVEL", .val = 9 },
        .{ .name = "Z_DEFAULT_LEVEL", .val = -1 },
        .{ .name = "DEFLATE", .val = 1 },
        .{ .name = "INFLATE", .val = 2 },
        .{ .name = "GZIP", .val = 3 },
        .{ .name = "GUNZIP", .val = 4 },
        .{ .name = "DEFLATERAW", .val = 5 },
        .{ .name = "INFLATERAW", .val = 6 },
        .{ .name = "UNZIP", .val = 7 },
        .{ .name = "BROTLI_OPERATION_PROCESS", .val = 0 },
        .{ .name = "BROTLI_OPERATION_FLUSH", .val = 1 },
        .{ .name = "BROTLI_OPERATION_FINISH", .val = 2 },
        .{ .name = "BROTLI_OPERATION_EMIT_METADATA", .val = 3 },
        .{ .name = "BROTLI_PARAM_MODE", .val = 0 },
        .{ .name = "BROTLI_MODE_GENERIC", .val = 0 },
        .{ .name = "BROTLI_MODE_TEXT", .val = 1 },
        .{ .name = "BROTLI_MODE_FONT", .val = 2 },
        .{ .name = "BROTLI_DEFAULT_MODE", .val = 0 },
        .{ .name = "BROTLI_PARAM_QUALITY", .val = 1 },
        .{ .name = "BROTLI_MIN_QUALITY", .val = 0 },
        .{ .name = "BROTLI_MAX_QUALITY", .val = 11 },
        .{ .name = "BROTLI_DEFAULT_QUALITY", .val = 11 },
        .{ .name = "BROTLI_PARAM_LGWIN", .val = 2 },
        .{ .name = "BROTLI_MIN_WINDOW_BITS", .val = 10 },
        .{ .name = "BROTLI_MAX_WINDOW_BITS", .val = 24 },
        .{ .name = "BROTLI_LARGE_MAX_WINDOW_BITS", .val = 30 },
        .{ .name = "BROTLI_DEFAULT_WINDOW", .val = 22 },
        .{ .name = "BROTLI_PARAM_LGBLOCK", .val = 3 },
        .{ .name = "BROTLI_MIN_INPUT_BLOCK_BITS", .val = 16 },
        .{ .name = "BROTLI_MAX_INPUT_BLOCK_BITS", .val = 24 },
        .{ .name = "BROTLI_PARAM_DISABLE_LITERAL_CONTEXT_MODELING", .val = 4 },
        .{ .name = "BROTLI_PARAM_SIZE_HINT", .val = 5 },
        .{ .name = "BROTLI_PARAM_LARGE_WINDOW", .val = 6 },
        .{ .name = "BROTLI_PARAM_NPOSTFIX", .val = 7 },
        .{ .name = "BROTLI_PARAM_NDIRECT", .val = 8 },
        .{ .name = "BROTLI_DECODER_RESULT_ERROR", .val = 0 },
        .{ .name = "BROTLI_DECODER_RESULT_SUCCESS", .val = 1 },
        .{ .name = "BROTLI_DECODER_RESULT_NEEDS_MORE_INPUT", .val = 2 },
        .{ .name = "BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT", .val = 3 },
    };

    const crypto_table = [_]Pair{
        .{ .name = "SSL_OP_NO_SSLv2", .val = 0 },
        .{ .name = "SSL_OP_NO_SSLv3", .val = 33554432 },
        .{ .name = "SSL_OP_NO_TLSv1", .val = 67108864 },
        .{ .name = "SSL_OP_NO_TLSv1_1", .val = 268435456 },
        .{ .name = "SSL_OP_NO_TLSv1_2", .val = 134217728 },
        .{ .name = "SSL_OP_NO_TLSv1_3", .val = 536870912 },
        .{ .name = "TLS1_VERSION", .val = 769 },
        .{ .name = "TLS1_1_VERSION", .val = 770 },
        .{ .name = "TLS1_2_VERSION", .val = 771 },
        .{ .name = "TLS1_3_VERSION", .val = 772 },
        .{ .name = "RSA_PKCS1_PADDING", .val = 1 },
        .{ .name = "RSA_NO_PADDING", .val = 3 },
        .{ .name = "RSA_PKCS1_OAEP_PADDING", .val = 4 },
        .{ .name = "RSA_PKCS1_PSS_PADDING", .val = 6 },
        .{ .name = "DH_CHECK_P_NOT_PRIME", .val = 1 },
        .{ .name = "DH_CHECK_P_NOT_SAFE_PRIME", .val = 2 },
        .{ .name = "DH_NOT_SUITABLE_GENERATOR", .val = 8 },
        .{ .name = "DH_UNABLE_TO_CHECK_GENERATOR", .val = 4 },
        .{ .name = "POINT_CONVERSION_COMPRESSED", .val = 2 },
        .{ .name = "POINT_CONVERSION_UNCOMPRESSED", .val = 4 },
        .{ .name = "POINT_CONVERSION_HYBRID", .val = 6 },
        .{ .name = "RSA_PSS_SALTLEN_AUTO", .val = -2 },
        .{ .name = "RSA_PSS_SALTLEN_DIGEST", .val = -1 },
        .{ .name = "RSA_PSS_SALTLEN_MAX_SIGN", .val = -2 },
        .{ .name = "RSA_SSLV23_PADDING", .val = 2 },
        .{ .name = "RSA_X931_PADDING", .val = 5 },
        .{ .name = "SSL_OP_ALL", .val = 2147485776 },
        .{ .name = "SSL_OP_NO_COMPRESSION", .val = 131072 },
        .{ .name = "SSL_OP_NO_RENEGOTIATION", .val = 1073741824 },
        .{ .name = "SSL_OP_NO_TICKET", .val = 16384 },
        .{ .name = "SSL_OP_CIPHER_SERVER_PREFERENCE", .val = 4194304 },
        .{ .name = "SSL_OP_LEGACY_SERVER_CONNECT", .val = 4 },
        .{ .name = "OPENSSL_VERSION_NUMBER", .val = 810549392 },
    };

    fn appendPairs(pack: *Pack, pairs: []const Pair) void {
        for (pairs) |p| {
            pack.add(str(p.name));
            pack.add(num(p.val));
        }
    }

    fn makeTableObj(pairs: []const Pair) V {
        var pack: Pack = .{};
        defer pack.free();
        appendPairs(&pack, pairs);
        return Collection.make(false, pack.values.items);
    }

    fn fsTable() []const Pair {
        return if (builtin.os.tag == .windows) &fs_win else &fs_posix;
    }

    fn signalsTable() []const Pair {
        return if (builtin.os.tag == .windows) &signals_win else &signals_posix;
    }

    fn errnoTable() []const Pair {
        return if (builtin.os.tag == .windows) &errno_win else &errno_posix;
    }

    fn fsConstants(args: []const V) V {
        defer Builtins.release(args);
        return makeTableObj(fsTable());
    }

    fn osConstants(args: []const V) V {
        defer Builtins.release(args);
        return Collection.make(false, &.{
            str("errno"),    makeTableObj(errnoTable()),
            str("signals"),  makeTableObj(signalsTable()),
            str("priority"), makeTableObj(&priority_table),
        });
    }

    fn zlibConstants(args: []const V) V {
        defer Builtins.release(args);
        return makeTableObj(&zlib_table);
    }

    fn cryptoConstants(args: []const V) V {
        defer Builtins.release(args);
        return makeTableObj(&crypto_table);
    }

    fn allConstants(args: []const V) V {
        defer Builtins.release(args);
        var pack: Pack = .{};
        defer pack.free();
        for (fsTable()) |p| pack.field(str(p.name), num(p.val));
        for (errnoTable()) |p| pack.field(str(p.name), num(p.val));
        for (signalsTable()) |p| pack.field(str(p.name), num(p.val));
        for (&priority_table) |p| pack.field(str(p.name), num(p.val));
        for (&crypto_table) |p| pack.field(str(p.name), num(p.val));
        return Collection.make(false, pack.values.items);
    }
};

pub const DomExceptionBuiltin = struct {
    const eq = std.mem.eql;

    fn codeForName(name: []const u8) f64 {
        const table = .{
            .{ "IndexSizeError", 1.0 },
            .{ "HierarchyRequestError", 3.0 },
            .{ "WrongDocumentError", 4.0 },
            .{ "InvalidCharacterError", 5.0 },
            .{ "NoModificationAllowedError", 7.0 },
            .{ "NotFoundError", 8.0 },
            .{ "NotSupportedError", 9.0 },
            .{ "InUseAttributeError", 10.0 },
            .{ "InvalidStateError", 11.0 },
            .{ "SyntaxError", 12.0 },
            .{ "InvalidModificationError", 13.0 },
            .{ "NamespaceError", 14.0 },
            .{ "InvalidAccessError", 15.0 },
            .{ "TypeMismatchError", 17.0 },
            .{ "SecurityError", 18.0 },
            .{ "NetworkError", 19.0 },
            .{ "AbortError", 20.0 },
            .{ "URLMismatchError", 21.0 },
            .{ "QuotaExceededError", 22.0 },
            .{ "TimeoutError", 23.0 },
            .{ "InvalidNodeTypeError", 24.0 },
            .{ "DataCloneError", 25.0 },
        };
        inline for (table) |row| {
            if (eq(u8, name, row[0])) return row[1];
        }
        return 0.0;
    }

    fn create(args: []const V) V {
        defer Builtins.release(args);
        const msg_arg = Builtins.arg(args, 0);
        const name_arg = Builtins.arg(args, 1);
        const message = if (msg_arg == .undef) str("") else String.adopt(RtHelpers.toWebString(msg_arg));
        const name = if (name_arg == .undef) str("Error") else String.adopt(RtHelpers.toWebString(name_arg));
        const code = codeForName(name.str.bytes);
        const val = Collection.make(false, &.{
            str("name"),    name,
            str("message"), message,
            str("code"),    num(code),
        });
        val.collection.is_error = true;
        val.collection.is_dom_exception = true;
        CallStack.attach(val.collection);
        return val;
    }
};
