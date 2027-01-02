// Embedded runtime optional module tables and pruned subsystem stubs.
const rt_embed = @import("rt_embed");
const std = @import("std");
const rt = @import("codegen-rt.zig");
const rt_node = @import("codegen-rt-node.zig");
const rt_stubs = @import("codegen-rt-stubs.zig");
const Features = rt.Features;
const WriteError = std.Io.Writer.Error;

const emitFragment = rt.emitFragment;

pub const rt_helpers_stub = rt_stubs.rt_helpers_stub;
pub const builtins_min_stub = rt_stubs.builtins_min_stub;
pub const collections_min_stub = rt_stubs.collections_min_stub;
pub const objects_min_stub = rt_stubs.objects_min_stub;
pub const node_path_dispatch_stub = rt_stubs.node_path_dispatch_stub;
pub const class_stub = rt_stubs.class_stub;

fn emitObjExtraModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.obj_core) {
        try emitFragment(out, rt_embed.read("objects/object-extra.zig"));
        try emitFragment(out, rt_embed.read("objects/object-extra-meta.zig"));
        try emitFragment(out, rt_embed.read("objects/global-statics.zig"));
        try emitFragment(out, rt_embed.read("objects/set-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/es2025-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/es2025-extra-ctor.zig"));
        try emitFragment(out, rt_embed.read("builtins/es2025-disposable.zig"));
        try emitFragment(out, rt_embed.read("objects/reflect-func.zig"));
        try emitFragment(out, rt_embed.read("objects/reflect-ops.zig"));
        try emitFragment(out, rt_embed.read("objects/legacy-globals.zig"));
    } else if (f.obj_extra) {
        try out.writeAll(rt_stubs.obj_extra_stub);
    } else {
        try out.writeAll(rt_stubs.obj_min_stub);
    }

    if (f.iter_helpers) {
        try emitFragment(out, rt_embed.read("collections/iterator-helpers.zig"));
        try emitFragment(out, rt_embed.read("collections/iterator-comb.zig"));
    } else {
        try emitFragment(out, "const IteratorHelpers = struct { ");
        try emitFragment(out, "fn isHelperObj(_: *Collection) bool { return false; } ");
        try emitFragment(out, "fn method(comptime _: []const u8, ");
        try emitFragment(out, "_: V, _: []const V) ?V { return null; } }; ");
    }

    if (f.disposable) {
        try emitFragment(out, rt_embed.read("collections/disposable-stack.zig"));
    } else {
        try emitFragment(out, "const DisposableStackOps = struct {}; ");
    }
    if (f.number_fmt) {
        try emitFragment(out, rt_embed.read("builtins/number-fmt.zig"));
    } else {
        try emitFragment(out, "const NumberFmt = struct {}; ");
    }
}

fn emitAsyncModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (!f.async_rt) {
        try out.writeAll(rt_stubs.async_min_stub);
        return;
    }

    try emitFragment(out, rt_embed.read("async/promise-frame.zig"));
    try emitFragment(out, rt_embed.read("async/promise-microtasks.zig"));
    try emitFragment(out, rt_embed.read("async/promise.zig"));
    if (f.gen_rt) {
        try emitFragment(out, rt_embed.read("async/generator.zig"));
        try emitFragment(out, rt_embed.read("async/generator-delegate.zig"));
        try emitFragment(out, rt_embed.read("async/async-iter.zig"));
        try emitFragment(out, rt_embed.read("async/async-iter-from.zig"));
    } else {
        try out.writeAll(rt_stubs.gen_stub);
    }
    if (f.promise_comb) {
        try emitFragment(out, rt_embed.read("async/promise-comb.zig"));
    } else {
        try out.writeAll(rt_stubs.promise_comb_stub);
    }
    if (f.fs_core or f.fs_async or f.zlib) {
        try emitFragment(out, rt_embed.read("async/io-pool.zig"));
        try emitFragment(out, rt_embed.read("async/io-pool-compress.zig"));
    } else {
        try emitFragment(out, "const IoPool = struct { fn hasActive() bool { return false; } ");
        try emitFragment(out, "fn poll() bool { return false; } fn cleanup() void {} }; ");
    }
    try emitFragment(out, rt_embed.read("async/timers.zig"));
    try emitFragment(out, rt_embed.read("async/timers-poll.zig"));
    if (f.timers_obj) {
        try emitFragment(out, rt_embed.read("node/node-timers-perf.zig"));
        try emitFragment(out, rt_embed.read("node/node-timers-promises.zig"));
    } else {
        try out.writeAll(rt_stubs.timers_stub);
    }
    if (f.perf_extra) {
        try emitFragment(out, rt_embed.read("builtins/perf-entries.zig"));
        try emitFragment(out, rt_embed.read("builtins/perf-hist.zig"));
        try emitFragment(out, rt_embed.read("builtins/perf-hist-calc.zig"));
    } else {
        try out.writeAll(rt_stubs.perf_stub);
    }
}

fn emitFsOsModules(out: *std.Io.Writer, f: Features) WriteError!void {
    if (f.node_os) {
        try emitFragment(out, rt_embed.read("node/node-os.zig"));
        try emitFragment(out, rt_embed.read("node/node-os-extra.zig"));
    } else try out.writeAll("const NodeOs = struct {}; const NodeOsExtra = struct {}; ");
    if (f.node_path) {
        try emitFragment(out, rt_embed.read("node/node-path.zig"));
        try emitFragment(out, rt_embed.read("node/node-path-glob.zig"));
    } else try emitFragment(out, "const NodePath = struct {}; ");
    if (f.fs_core) {
        try emitFragment(out, rt_embed.read("node/embed-vfs.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-ops-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-fd.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-fd-rw.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-dir-handle.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-handle-extra.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-handle-extra-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-high.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-high-glob.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra37.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra37-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-extra39.zig"));
    } else if (f.fs_os) {
        try out.writeAll(rt_stubs.fs_os_stub);
    } else {
        try out.writeAll(rt_stubs.fs_min_stub);
    }
    if (f.fs_async) {
        try emitFragment(out, rt_embed.read("node/node-fs-cb.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-cb-stats.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-watch.zig"));
        try emitFragment(out, rt_embed.read("node/node-fs-watch-ops.zig"));
    } else {
        try out.writeAll(rt_stubs.fs_cb_stub);
    }
}

fn emitCoreOptionalModules(out: *std.Io.Writer, f: Features) WriteError!void {
    try emitObjExtraModules(out, f);
    if (f.weak) {
        try emitFragment(out, rt_embed.read("collections/weak-collections.zig"));
        try emitFragment(out, rt_embed.read("collections/weak-ref-reg.zig"));
    } else {
        try emitFragment(out, "const WeakTable = opaque {}; const WeakRuntime = struct {}; ");
        try emitFragment(out, "const WeakCollections = struct {}; ");
    }
    if (f.proxy) {
        try emitFragment(out, rt_embed.read("core/proxy.zig"));
        try emitFragment(out, rt_embed.read("core/proxy-invariants.zig"));
        try emitFragment(out, rt_embed.read("core/proxy-hooks.zig"));
    } else {
        try out.writeAll(rt_stubs.proxy_stub);
    }
    if (f.bigint) {
        try emitFragment(out, rt_embed.read("builtins/bigint.zig"));
        try emitFragment(out, rt_embed.read("builtins/bigint-fmt.zig"));
    } else try emitFragment(out, "const BigIntObj = opaque {}; const BigIntBuiltin = struct {}; ");

    if (f.symbol) {
        try emitFragment(out, rt_embed.read("objects/symbol.zig"));
    } else {
        try emitFragment(out, "const SymbolObj = opaque {}; const SymbolRuntime = struct {}; ");
    }

    if (f.json) {
        try emitFragment(out, rt_embed.read("builtins/json-parse-tmpl.zig"));
        try emitFragment(out, rt_embed.read("builtins/json-parse.zig"));
        try emitFragment(out, rt_embed.read("builtins/json-parse-str.zig"));
        try emitFragment(out, rt_embed.read("builtins/json.zig"));
        try emitFragment(out, rt_embed.read("builtins/json-fast.zig"));
        try emitFragment(out, rt_embed.read("builtins/json-stringify.zig"));
        try emitFragment(out, rt_embed.read("builtins/json-stringify-fmt.zig"));
    } else try out.writeAll("const JsonBuiltin = struct {}; ");

    if (f.date) {
        try emitFragment(out, rt_embed.read("builtins/date-parse.zig"));
        try emitFragment(out, rt_embed.read("builtins/date.zig"));
    } else try out.writeAll("const DateBuiltin = struct {}; ");
    if (f.regex) {
        try emitFragment(out, rt_embed.read("regex/regex-parse.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-parse-class.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ext.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ext-groups.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-vm.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-vm-exec.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-unicode.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ascii.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ascii-exec.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ascii-fast.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-ascii-fast-replace.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-prefilter.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-prefilter-parse.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-cache.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-cache-meta.zig"));
        try emitFragment(out, rt_embed.read("regex/regex.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-str-methods.zig"));
        try emitFragment(out, rt_embed.read("regex/regex-props.zig"));
    } else {
        try out.writeAll(rt_stubs.regex_stub);
    }
    try emitAsyncModules(out, f);
    if (f.binary) {
        try emitFragment(out, rt_embed.read("builtins/buffer.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-alloc.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-ops.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-ops-rw.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-codec.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-extra.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-extra-ops.zig"));
        try emitFragment(out, rt_embed.read("builtins/buffer-varint.zig"));
        try emitFragment(out, rt_embed.read("builtins/typed-arrays.zig"));
        try emitFragment(out, rt_embed.read("builtins/typed-arrays-views.zig"));
        try emitFragment(out, rt_embed.read("builtins/typed-arrays-ops.zig"));
        try emitFragment(out, rt_embed.read("builtins/typed-arrays-view.zig"));
        try emitFragment(out, rt_embed.read("builtins/binary-es2025.zig"));
        try emitFragment(out, rt_embed.read("builtins/shared-array-buffer.zig"));
        try emitFragment(out, rt_embed.read("builtins/atomics.zig"));
        try emitFragment(out, rt_embed.read("builtins/text-codec.zig"));
        try emitFragment(out, rt_embed.read("builtins/blob-decoder.zig"));
        try emitFragment(out, rt_embed.read("builtins/blob-string-decoder.zig"));
    } else {
        try out.writeAll(rt_stubs.binary_stub);
    }
    if (f.intl) {
        try emitFragment(out, rt_embed.read("builtins/icu-loader.zig"));
        try emitFragment(out, rt_embed.read("builtins/icu-loader-api.zig"));
        try emitFragment(out, rt_embed.read("builtins/icu-wrappers.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl-format.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl-locale.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl-number-date.zig"));
        try emitFragment(out, rt_embed.read("builtins/intl-number-date-thunks.zig"));
    } else try out.writeAll("const IcuLoader = struct {}; const IntlBuiltin = struct {}; ");
    if (f.v8) {
        try emitFragment(out, rt_embed.read("node/node-v8.zig"));
    } else {
        try emitFragment(out, "const NodeV8 = struct {}; ");
    }
}

fn emitNetAndCryptoModules(out: *std.Io.Writer, f: Features) WriteError!void {
    try emitFsOsModules(out, f);
    if (f.url) {
        try emitFragment(out, rt_embed.read("web/url-params.zig"));
        try emitFragment(out, rt_embed.read("web/url-params-model.zig"));
        try emitFragment(out, rt_embed.read("web/url.zig"));
        try emitFragment(out, rt_embed.read("web/url-object.zig"));
        try emitFragment(out, rt_embed.read("web/url-codec.zig"));
        try emitFragment(out, rt_embed.read("web/url-extra.zig"));
        try emitFragment(out, rt_embed.read("web/url-extra-legacy.zig"));
        try emitFragment(out, rt_embed.read("web/url-pattern.zig"));
        try emitFragment(out, rt_embed.read("web/url-pattern-parse.zig"));
        try emitFragment(out, rt_embed.read("web/url-pattern-match.zig"));
    } else {
        try out.writeAll(rt_stubs.url_stub);
    }
    if (f.crypto) {
        try emitFragment(out, rt_embed.read("node/node-crypto.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-hasher.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-cipher.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-cipher-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-cipher-kdf.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-async.zig"));
    } else {
        try out.writeAll(rt_stubs.crypto_stub);
    }
    if (f.crypto_asym) {
        try emitFragment(out, rt_embed.read("node/node-crypto-key.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-asym.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-asym-gen.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-asym-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-ec.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-ec-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-ec-subtle.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-ec-subtle-ops.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-subtle.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-subtle-derive.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-subtle-keys.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-jwk.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-sign.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-dh.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-dh-classic.zig"));

        try emitFragment(out, rt_embed.read("node/node-crypto-prime.zig"));

        try emitFragment(out, rt_embed.read("node/node-crypto-x509.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-x509-der.zig"));

        try emitFragment(out, rt_embed.read("web/web-crypto-extra.zig"));
        try emitFragment(out, rt_embed.read("web/web-crypto-rsa.zig"));
    } else {
        try out.writeAll(rt_stubs.crypto_asym_stub);
    }

    if (f.crypto or f.crypto_asym) {
        try emitFragment(out, rt_embed.read("node/node-crypto-mlkem.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-mlkem-info.zig"));
    } else {
        try emitFragment(out, "const NodeCryptoMlKem = struct {}; ");
    }

    if (f.mbedtls) {
        try emitFragment(out, rt_embed.read("node/node-crypto-rsa.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-rsa-export.zig"));

        try emitFragment(out, rt_embed.read("node/node-crypto-rsa-ops.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-rsa-raw.zig"));
    } else try emitFragment(out, "const NodeCryptoRsa = struct {}; ");

    if (f.crypto_asym and f.mbedtls) {
        try emitFragment(out, rt_embed.read("node/node-crypto-pkcs12.zig"));
        try emitFragment(out, rt_embed.read("node/node-crypto-pkcs12-ber.zig"));
    } else {
        try emitFragment(out, "const NodeCryptoPkcs12 = struct {}; ");
    }

    try rt_node.emitNetStreamModules(out, f);
}

pub fn emitOptionalModules(out: *std.Io.Writer, f: Features) WriteError!void {
    try emitCoreOptionalModules(out, f);
    try emitNetAndCryptoModules(out, f);
}
