// Extended built-in dispatch: web/tty/console/punycode, net/dns, and call entry.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AsyncHooksRuntime = _zls.AsyncHooksRuntime;
const AsyncResourceOps = _zls.AsyncResourceOps;
const BroadcastChannelBuiltin = _zls.BroadcastChannelBuiltin;
const Builtins = _zls.Builtins;
const DomExceptionBuiltin = _zls.DomExceptionBuiltin;
const MessageChannelBuiltin = _zls.MessageChannelBuiltin;
const NetBlockListObj = _zls.NetBlockListObj;
const NetSocketAddrObj = _zls.NetSocketAddrObj;
const NodeAsyncHooks = _zls.NodeAsyncHooks;
const NodeConsole = _zls.NodeConsole;
const NodeConstants = _zls.NodeConstants;
const NodeCryptoEc = _zls.NodeCryptoEc;
const NodeDgram = _zls.NodeDgram;
const NodeDiagChannel = _zls.NodeDiagChannel;
const NodeDispatchExtra = _zls.NodeDispatchExtra;
const NodeDns = _zls.NodeDns;
const NodeDnsExtra = _zls.NodeDnsExtra;
const NodeDnsRecords = _zls.NodeDnsRecords;
const NodeNet = _zls.NodeNet;
const NodeNetWt39 = _zls.NodeNetWt39;
const NodePunycode = _zls.NodePunycode;
const NodeStreamConsumers = _zls.NodeStreamConsumers;
const NodeTest = _zls.NodeTest;
const NodeTestMock = _zls.NodeTestMock;
const NodeTls = _zls.NodeTls;
const NodeTty = _zls.NodeTty;
const NodeTtyStreams = _zls.NodeTtyStreams;
const TracingChannelOps = _zls.TracingChannelOps;
const V = _zls.V;
const WebCompression = _zls.WebCompression;
const WebCryptoExtra = _zls.WebCryptoExtra;
const WebCryptoSubtle = _zls.WebCryptoSubtle;
const WebSocketBuiltin = _zls.WebSocketBuiltin;
const WorkerBuiltin = _zls.WorkerBuiltin;
const num = _zls.num;
// @jex-zls:end

pub const NodeDispatchExtraWeb = struct {
    const eq = std.mem.eql;

    fn callWebUtilCrypto(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.zlib and feat.streams) {
            if (comptime eq(u8, name, "web_cstream_new")) {
                return WebCompression.create(args, false);
            }

            if (comptime eq(u8, name, "web_dstream_new")) {
                return WebCompression.create(args, true);
            }
        }

        if (comptime feat.util_web) {
            if (comptime eq(u8, name, "tty_isatty")) return NodeTty.isatty(args);

            if (comptime eq(u8, name, "tty_read_stream_new")) {
                return NodeTtyStreams.readStreamNew(args);
            }
            if (comptime eq(u8, name, "tty_write_stream_new")) {
                return NodeTtyStreams.writeStreamNew(args);
            }
            if (comptime feat.streams) {
                if (comptime eq(u8, name, "console_obj_new")) {
                    return NodeConsole.create(args);
                }
            }
            if (comptime eq(u8, name, "punycode_version")) return NodePunycode.version(args);
            if (comptime eq(u8, name, "punycode_encode")) return NodePunycode.encode(args);
            if (comptime eq(u8, name, "punycode_decode")) return NodePunycode.decode(args);
            if (comptime eq(u8, name, "punycode_toASCII")) return NodePunycode.toASCII(args);
            if (comptime eq(u8, name, "punycode_toUnicode")) {
                return NodePunycode.toUnicode(args);
            }
            if (comptime eq(u8, name, "punycode_ucs2_decode")) {
                return NodePunycode.ucs2Decode(args);
            }
            if (comptime eq(u8, name, "punycode_ucs2_encode")) {
                return NodePunycode.ucs2Encode(args);
            }
        }

        if (comptime feat.crypto_asym) {
            if (comptime eq(u8, name, "subtle_digest")) return WebCryptoSubtle.digest(args);
            if (comptime eq(u8, name, "subtle_generateKey")) {
                return WebCryptoSubtle.generateKey(args);
            }
            if (comptime eq(u8, name, "subtle_importKey")) {
                return WebCryptoSubtle.importKey(args);
            }
            if (comptime eq(u8, name, "subtle_exportKey")) {
                return WebCryptoSubtle.exportKey(args);
            }
            if (comptime eq(u8, name, "subtle_sign")) return WebCryptoSubtle.sign(args);
            if (comptime eq(u8, name, "subtle_verify")) return WebCryptoSubtle.verify(args);
            if (comptime eq(u8, name, "subtle_encrypt")) return WebCryptoSubtle.encrypt(args);
            if (comptime eq(u8, name, "subtle_decrypt")) return WebCryptoSubtle.decrypt(args);
            if (comptime eq(u8, name, "subtle_deriveBits")) {
                return WebCryptoSubtle.deriveBits(args);
            }
            if (comptime eq(u8, name, "subtle_deriveKey")) {
                return WebCryptoSubtle.deriveKey(args);
            }
            if (comptime eq(u8, name, "subtle_wrapKey")) return WebCryptoExtra.wrapKey(args);
            if (comptime eq(u8, name, "subtle_unwrapKey")) {
                return WebCryptoExtra.unwrapKey(args);
            }
            if (comptime eq(u8, name, "crypto_diffieHellman")) {
                return NodeCryptoEc.diffieHellman(args);
            }
        }

        return null;
    }

    fn callAlsDiagWsConst(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.als_diag) {
            if (comptime feat.streams and feat.json) {
                if (comptime eq(u8, name, "sc_text")) {
                    return NodeStreamConsumers.consume(args, .text);
                }
                if (comptime eq(u8, name, "sc_json")) {
                    return NodeStreamConsumers.consume(args, .json);
                }
                if (comptime eq(u8, name, "sc_buffer")) {
                    return NodeStreamConsumers.consume(args, .buffer);
                }
                if (comptime eq(u8, name, "sc_arrayBuffer")) {
                    return NodeStreamConsumers.consume(args, .array_buffer);
                }
                if (comptime eq(u8, name, "sc_blob")) {
                    return NodeStreamConsumers.consume(args, .blob);
                }
                if (comptime eq(u8, name, "sc_bytes")) {
                    return NodeStreamConsumers.consume(args, .bytes);
                }
            }
            if (comptime eq(u8, name, "dc_channel")) return NodeDiagChannel.channel(args);
            if (comptime eq(u8, name, "dc_hasSubscribers")) {
                return NodeDiagChannel.hasSubscribers(args);
            }
            if (comptime eq(u8, name, "dc_subscribe")) return NodeDiagChannel.subscribe(args);
            if (comptime eq(u8, name, "dc_unsubscribe")) {
                return NodeDiagChannel.unsubscribe(args);
            }
            if (comptime eq(u8, name, "dc_tracingChannel")) {
                return TracingChannelOps.create(args);
            }
            if (comptime eq(u8, name, "als_new")) return NodeAsyncHooks.createAls(args);
            if (comptime eq(u8, name, "als_snapshot")) return NodeAsyncHooks.snapshot(args);
            if (comptime eq(u8, name, "als_bind")) return NodeAsyncHooks.bind(args);
            if (comptime eq(u8, name, "als_executionAsyncId")) {
                return AsyncHooksRuntime.executionAsyncId(args);
            }
            if (comptime eq(u8, name, "als_triggerAsyncId")) {
                return AsyncHooksRuntime.triggerAsyncId(args);
            }
            if (comptime eq(u8, name, "als_executionAsyncResource")) {
                return AsyncHooksRuntime.executionAsyncResource(args);
            }
            if (comptime eq(u8, name, "als_createHook")) {
                return AsyncHooksRuntime.createHook(args);
            }
            if (comptime eq(u8, name, "als_asyncWrapProviders")) {
                return AsyncHooksRuntime.asyncWrapProviders(args);
            }
            if (comptime eq(u8, name, "als_resource_new")) {
                return AsyncResourceOps.create(args);
            }
            if (comptime eq(u8, name, "als_resource_bind")) {
                return AsyncResourceOps.staticBind(args);
            }
        }

        if (comptime feat.ws) {
            if (comptime eq(u8, name, "ws_new")) {
                return WebSocketBuiltin.create(args);
            }
        }
        if (comptime feat.constants) {
            if (comptime eq(u8, name, "fs_constants")) return NodeConstants.fsConstants(args);
            if (comptime eq(u8, name, "os_constants")) return NodeConstants.osConstants(args);
            if (comptime eq(u8, name, "zlib_constants")) {
                return NodeConstants.zlibConstants(args);
            }
            if (comptime eq(u8, name, "crypto_constants")) {
                return NodeConstants.cryptoConstants(args);
            }
            if (comptime eq(u8, name, "constants_all")) {
                return NodeConstants.allConstants(args);
            }
            if (comptime eq(u8, name, "dom_exception_new")) {
                return DomExceptionBuiltin.create(args);
            }
        }

        return null;
    }

    fn callMcTlsTest(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.mc) {
            if (comptime eq(u8, name, "mc_new")) {
                return MessageChannelBuiltin.createChannel(args);
            }
            if (comptime eq(u8, name, "bc_new")) return BroadcastChannelBuiltin.create(args);
            if (comptime eq(u8, name, "wt_isMainThread")) {
                return MessageChannelBuiltin.wtIsMainThread(args);
            }
            if (comptime eq(u8, name, "wt_threadId")) {
                return MessageChannelBuiltin.wtThreadId(args);
            }
            if (comptime eq(u8, name, "wt_worker_new")) return WorkerBuiltin.newWorker(args);
            if (comptime eq(u8, name, "wt_workerData")) return NodeNetWt39.workerData(args);
            if (comptime eq(u8, name, "wt_parentPort")) return NodeNetWt39.parentPort(args);
            if (comptime eq(u8, name, "wt_resourceLimits")) {
                return NodeNetWt39.resourceLimits(args);
            }
            if (comptime eq(u8, name, "wt_SHARE_ENV")) return NodeNetWt39.shareEnvSymbol(args);
            if (comptime eq(u8, name, "wt_workerEntryName")) {
                return NodeNetWt39.workerEntryName(args);
            }
        }

        if (comptime feat.tls) {
            if (comptime eq(u8, name, "tls_connect")) return NodeTls.connect(args);
            if (comptime eq(u8, name, "tls_rootCertificates")) {
                return NodeTls.rootCertificates(args);
            }
            if (comptime eq(u8, name, "tls_defaultMinVersion")) {
                return NodeTls.defaultMinVersion(args);
            }
            if (comptime eq(u8, name, "tls_defaultMaxVersion")) {
                return NodeTls.defaultMaxVersion(args);
            }
        }

        if (comptime feat.test_rt) {
            if (comptime eq(u8, name, "test_run")) return NodeTest.testFn(args);
            if (comptime eq(u8, name, "test_run_skip")) {
                return NodeTest.registerTest(args, .test_case, .skip);
            }
            if (comptime eq(u8, name, "test_run_todo")) {
                return NodeTest.registerTest(args, .test_case, .todo);
            }
            if (comptime eq(u8, name, "test_describe")) return NodeTest.describeFn(args);
            if (comptime eq(u8, name, "test_describe_skip")) {
                return NodeTest.registerTest(args, .suite, .skip);
            }
            if (comptime eq(u8, name, "test_describe_todo")) {
                return NodeTest.registerTest(args, .suite, .todo);
            }
            if (comptime eq(u8, name, "test_before")) return NodeTest.beforeFn(args);
            if (comptime eq(u8, name, "test_after")) return NodeTest.afterFn(args);
            if (comptime eq(u8, name, "test_beforeEach")) return NodeTest.beforeEachFn(args);
            if (comptime eq(u8, name, "test_afterEach")) return NodeTest.afterEachFn(args);
            if (comptime eq(u8, name, "test_mock_fn")) return NodeTestMock.fnCall(args);
            if (comptime eq(u8, name, "test_mock_method")) {
                return NodeTestMock.methodCall(args);
            }
            if (comptime eq(u8, name, "test_mock_reset")) return NodeTestMock.reset(args);
            if (comptime eq(u8, name, "test_mock_restoreAll")) {
                return NodeTestMock.restoreAll(args);
            }
        }

        return null;
    }

    pub fn callWebTtyConsolePuny(comptime name: []const u8, args: []const V) ?V {
        if (callWebUtilCrypto(name, args)) |res| return res;
        if (callAlsDiagWsConst(name, args)) |res| return res;
        return callMcTlsTest(name, args);
    }

    pub fn callNetDns(comptime name: []const u8, args: []const V) ?V {
        if (comptime eq(u8, name, "net_isIP")) return NodeNet.isIP(args);
        if (comptime eq(u8, name, "net_isIPv4")) return NodeNet.isIPv4(args);
        if (comptime eq(u8, name, "net_isIPv6")) return NodeNet.isIPv6(args);
        if (comptime eq(u8, name, "net_createServer") or eq(u8, name, "net_server_new")) {
            return NodeNet.createServer(args);
        }
        if (comptime eq(u8, name, "net_connect")) return NodeNet.connect(args);
        if (comptime eq(u8, name, "net_socket_new")) return NodeNet.socketNew(args);

        if (comptime eq(u8, name, "net_blocklist_new")) return NetBlockListObj.create(args);
        if (comptime eq(u8, name, "net_blocklist_isBlockList")) {
            return NetBlockListObj.isBlockList(args);
        }
        if (comptime eq(u8, name, "net_sockaddr_new")) return NetSocketAddrObj.create(args);
        if (comptime eq(u8, name, "net_sockaddr_parse")) {
            return NetSocketAddrObj.parseStatic(args);
        }

        if (comptime eq(u8, name, "dgram_createSocket")) return NodeDgram.createSocket(args);
        if (comptime eq(u8, name, "dns_lookup")) return NodeDns.lookup(args, false);
        if (comptime eq(u8, name, "dns_lookup_promise")) return NodeDns.lookup(args, true);
        if (comptime eq(u8, name, "dns_resolve")) {
            return NodeDnsRecords.resolveDynamic(args, false, null);
        }
        if (comptime eq(u8, name, "dns_resolve_promise")) {
            return NodeDnsRecords.resolveDynamic(args, true, null);
        }

        if (comptime eq(u8, name, "dns_resolve4")) {
            return NodeDnsRecords.resolveTyped(args, .A, false, null);
        }
        if (comptime eq(u8, name, "dns_resolve4_promise")) {
            return NodeDnsRecords.resolveTyped(args, .A, true, null);
        }
        if (comptime eq(u8, name, "dns_resolve6")) {
            return NodeDnsRecords.resolveTyped(args, .AAAA, false, null);
        }

        if (comptime eq(u8, name, "dns_resolve6_promise")) {
            return NodeDnsRecords.resolveTyped(args, .AAAA, true, null);
        }
        if (comptime eq(u8, name, "dns_getServers")) return NodeDnsExtra.getServers(args);
        if (comptime eq(u8, name, "dns_setServers")) return NodeDnsExtra.setServers(args);
        if (comptime eq(u8, name, "dns_getDefaultResultOrder")) {
            return NodeDnsExtra.getDefaultResultOrder(args);
        }

        if (comptime eq(u8, name, "dns_setDefaultResultOrder")) {
            return NodeDnsExtra.setDefaultResultOrder(args);
        }
        if (comptime eq(u8, name, "dns_resolver_new")) {
            return NodeDnsExtra.createResolver(args, false);
        }
        if (comptime eq(u8, name, "dns_promises_resolver_new")) {
            return NodeDnsExtra.createResolver(args, true);
        }

        if (comptime eq(u8, name, "dns_lookupService")) {
            return NodeDnsExtra.lookupService(args, false);
        }
        if (comptime eq(u8, name, "dns_lookupService_promise")) {
            return NodeDnsExtra.lookupService(args, true);
        }
        if (comptime eq(u8, name, "dns_const_ADDRCONFIG")) {
            Builtins.release(args);
            return num(1024);
        }

        if (comptime eq(u8, name, "dns_const_V4MAPPED")) {
            Builtins.release(args);
            return num(2048);
        }
        if (comptime eq(u8, name, "dns_const_ALL")) {
            Builtins.release(args);
            return num(256);
        }

        if (comptime std.mem.startsWith(u8, name, "dns_err_")) {
            return NodeDnsExtra.errorConst(name[8..], args);
        }
        return null;
    }

    pub fn call(comptime name: []const u8, args: []const V) ?V {
        if (NodeDispatchExtra.callBinaryZlib(name, args)) |res| return res;
        if (NodeDispatchExtra.callChildTimersPerf(name, args)) |res| return res;
        if (NodeDispatchExtra.callStreamNetDns(name, args)) |res| return res;
        return callWebTtyConsolePuny(name, args);
    }
};
