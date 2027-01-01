// Core built-in dispatch: url/crypto, http, and events/globals.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AbortBuiltin = _zls.AbortBuiltin;
const Builtins = _zls.Builtins;
const ConsoleExtra = _zls.ConsoleExtra;
const CryptoDhObj = _zls.CryptoDhObj;
const CryptoEcdhObj = _zls.CryptoEcdhObj;
const CryptoPrime = _zls.CryptoPrime;
const FetchBuiltin = _zls.FetchBuiltin;
const HeadersBuiltin = _zls.HeadersBuiltin;
const HttpValidation = _zls.HttpValidation;
const NodeCrypto = _zls.NodeCrypto;
const NodeCryptoAsym = _zls.NodeCryptoAsym;
const NodeCryptoAsync = _zls.NodeCryptoAsync;
const NodeCryptoCipher = _zls.NodeCryptoCipher;
const NodeCryptoSign = _zls.NodeCryptoSign;
const NodeEvents = _zls.NodeEvents;
const NodeEventsExtra = _zls.NodeEventsExtra;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeQuerystring = _zls.NodeQuerystring;
const ObjectUrlRegistry = _zls.ObjectUrlRegistry;
const RequestBuiltin = _zls.RequestBuiltin;
const ResponseBuiltin = _zls.ResponseBuiltin;
const TextCodecBuiltin = _zls.TextCodecBuiltin;
const UrlBuiltin = _zls.UrlBuiltin;
const UrlExtra = _zls.UrlExtra;
const UrlParamsBuiltin = _zls.UrlParamsBuiltin;
const UrlPatternOps = _zls.UrlPatternOps;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const WebExtras = _zls.WebExtras;
const WebGlobals = _zls.WebGlobals;
const X509CertObj = _zls.X509CertObj;
// @jex-zls:end

pub const NodeDispatchWeb = struct {
    const eq = std.mem.eql;

    fn callUrlText(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.url) {
            if (comptime eq(u8, name, "url_new")) return UrlBuiltin.create(args);

            if (comptime eq(u8, name, "url_canParse")) return UrlBuiltin.canParse(args);

            if (comptime eq(u8, name, "url_parse")) return UrlBuiltin.parseStatic(args);

            if (comptime eq(u8, name, "url_createObjectURL")) {
                return ObjectUrlRegistry.createObjectURL(args);
            }
            if (comptime eq(u8, name, "url_revokeObjectURL")) {
                return ObjectUrlRegistry.revokeObjectURL(args);
            }
            if (comptime eq(u8, name, "url_pattern_new")) return UrlPatternOps.create(args);
            if (comptime eq(u8, name, "url_domainToASCII")) {
                return UrlExtra.domainToASCII(args);
            }
            if (comptime eq(u8, name, "url_domainToUnicode")) {
                return UrlExtra.domainToUnicode(args);
            }
            if (comptime eq(u8, name, "url_format")) return UrlExtra.format(args);
            if (comptime eq(u8, name, "url_urlToHttpOptions")) {
                return UrlExtra.urlToHttpOptions(args);
            }
            if (comptime eq(u8, name, "url_parse_legacy")) return UrlExtra.parseLegacy(args);
            if (comptime eq(u8, name, "url_resolve_legacy")) {
                return UrlExtra.resolveLegacy(args);
            }
            if (comptime eq(u8, name, "url_legacy_new")) return UrlExtra.newLegacyUrl(args);
            if (comptime feat.fs_os) {
                if (comptime eq(u8, name, "url_fileURLToPath")) {
                    return UrlBuiltin.fileURLToPath(args);
                }
                if (comptime eq(u8, name, "url_fileURLToPathBuffer")) {
                    return UrlExtra.fileURLToPathBuffer(args);
                }
                if (comptime eq(u8, name, "url_pathToFileURL")) {
                    return UrlBuiltin.pathToFileURL(args);
                }
            }
            if (comptime eq(u8, name, "urlparams_new")) return UrlParamsBuiltin.create(args);
        }

        if (comptime feat.binary) {
            if (comptime eq(u8, name, "text_encoder_new")) {
                return TextCodecBuiltin.encoderNew(args);
            }
            if (comptime eq(u8, name, "text_decoder_new")) {
                return TextCodecBuiltin.decoderNew(args);
            }
        }

        return null;
    }

    fn callCrypto(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.crypto) {
            if (comptime eq(u8, name, "crypto_createHash")) return NodeCrypto.createHash(args);
            if (comptime eq(u8, name, "crypto_createHmac")) return NodeCrypto.createHmac(args);
            if (comptime eq(u8, name, "crypto_createCipheriv")) {
                return NodeCryptoCipher.createCipheriv(args, false);
            }
            if (comptime eq(u8, name, "crypto_createDecipheriv")) {
                return NodeCryptoCipher.createCipheriv(args, true);
            }
            if (comptime eq(u8, name, "crypto_hash")) return NodeCrypto.oneShotHash(args);
            if (comptime eq(u8, name, "crypto_randomBytes")) {
                if (comptime feat.async_rt) {
                    return NodeCryptoAsync.randomBytesMaybeAsync(args);
                }
                return NodeCrypto.randomBytes(args);
            }
            if (comptime eq(u8, name, "crypto_randomInt")) return NodeCrypto.randomInt(args);
            if (comptime eq(u8, name, "crypto_randomUUID")) return NodeCrypto.randomUUID(args);
            if (comptime eq(u8, name, "crypto_timingSafeEqual")) {
                return NodeCrypto.timingSafeEqual(args);
            }
            if (comptime eq(u8, name, "crypto_pbkdf2Sync")) return NodeCrypto.pbkdf2Sync(args);
            if (comptime eq(u8, name, "crypto_scryptSync")) {
                return NodeCryptoCipher.scryptSync(args);
            }
            if (comptime eq(u8, name, "crypto_hkdfSync")) {
                return NodeCryptoCipher.hkdfSync(args);
            }
            if (comptime eq(u8, name, "crypto_argon2Sync")) {
                return NodeCryptoAsync.argon2Sync(args);
            }
            if (comptime eq(u8, name, "crypto_getHashes")) return NodeCrypto.getHashes(args);
            if (comptime eq(u8, name, "crypto_getCiphers")) {
                return NodeCryptoCipher.getCiphers(args);
            }
            if (comptime feat.async_rt) {
                if (comptime eq(u8, name, "crypto_pbkdf2")) {
                    return NodeCryptoAsync.pbkdf2(args);
                }
                if (comptime eq(u8, name, "crypto_scrypt")) {
                    return NodeCryptoAsync.scrypt(args);
                }
                if (comptime eq(u8, name, "crypto_hkdf")) return NodeCryptoAsync.hkdf(args);
                if (comptime eq(u8, name, "crypto_argon2")) {
                    return NodeCryptoAsync.argon2(args);
                }
                if (comptime eq(u8, name, "crypto_randomFill")) {
                    return NodeCryptoAsync.randomFill(args);
                }
            }
        }

        if (comptime feat.crypto_asym) {
            if (comptime eq(u8, name, "crypto_generateKeyPairSync")) {
                return NodeCryptoAsym.generateKeyPairSync(args);
            }
            if (comptime eq(u8, name, "crypto_generateKeySync")) {
                return NodeCryptoSign.generateKeySync(args);
            }
            if (comptime eq(u8, name, "crypto_createSecretKey")) {
                return NodeCryptoSign.createSecretKey(args);
            }
            if (comptime eq(u8, name, "crypto_createPublicKey")) {
                return NodeCryptoAsym.createPublicKey(args);
            }
            if (comptime eq(u8, name, "crypto_createPrivateKey")) {
                return NodeCryptoAsym.createPrivateKey(args);
            }
            if (comptime eq(u8, name, "crypto_createSign")) {
                return NodeCryptoSign.createSign(args);
            }
            if (comptime eq(u8, name, "crypto_createVerify")) {
                return NodeCryptoSign.createVerify(args);
            }
            if (comptime eq(u8, name, "crypto_randomFillSync")) {
                return NodeCryptoSign.randomFillSync(args);
            }
            if (comptime eq(u8, name, "crypto_getCurves")) {
                return NodeCryptoSign.getCurves(args);
            }
            if (comptime eq(u8, name, "crypto_sign")) return NodeCryptoAsym.signOneShot(args);
            if (comptime eq(u8, name, "crypto_verify")) {
                return NodeCryptoAsym.verifyOneShot(args);
            }
            if (comptime eq(u8, name, "crypto_createECDH")) return CryptoEcdhObj.create(args);
            if (comptime eq(u8, name, "crypto_ecdh_convertKey")) {
                return CryptoEcdhObj.convertKey(args);
            }
            if (comptime eq(u8, name, "crypto_createDiffieHellman")) {
                return CryptoDhObj.createDiffieHellman(args);
            }
            if (comptime eq(u8, name, "crypto_getDiffieHellman")) {
                return CryptoDhObj.getDiffieHellman(args);
            }
            if (comptime eq(u8, name, "crypto_generatePrimeSync")) {
                return CryptoPrime.generatePrimeSync(args);
            }
            if (comptime eq(u8, name, "crypto_checkPrimeSync")) {
                return CryptoPrime.checkPrimeSync(args);
            }
            if (comptime eq(u8, name, "crypto_keyObject_from")) {
                return CryptoPrime.keyObjectFrom(args);
            }
            if (comptime eq(u8, name, "crypto_x509_new")) return X509CertObj.create(args);
            if (comptime feat.async_rt) {
                if (comptime eq(u8, name, "crypto_generateKey")) {
                    return NodeCryptoAsync.generateKey(args);
                }
                if (comptime eq(u8, name, "crypto_generateKeyPair")) {
                    return NodeCryptoAsync.generateKeyPair(args);
                }
                if (comptime eq(u8, name, "crypto_generatePrime")) {
                    return NodeCryptoAsync.generatePrime(args);
                }
                if (comptime eq(u8, name, "crypto_checkPrime")) {
                    return NodeCryptoAsync.checkPrime(args);
                }
            }
        }

        return null;
    }

    pub fn callUrlCrypto(comptime name: []const u8, args: []const V) ?V {
        if (callUrlText(name, args)) |res| return res;
        return callCrypto(name, args);
    }

    pub fn callHttp(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.http_web) {
            if (comptime eq(u8, name, "headers_new")) return HeadersBuiltin.create(args);
            if (comptime eq(u8, name, "request_new")) return RequestBuiltin.create(args);
            if (comptime eq(u8, name, "response_new")) return ResponseBuiltin.create(args);
            if (comptime eq(u8, name, "response_json")) {
                return ResponseBuiltin.jsonStatic(args);
            }
            if (comptime eq(u8, name, "response_redirect")) {
                return ResponseBuiltin.redirectStatic(args);
            }
            if (comptime eq(u8, name, "response_error")) {
                return ResponseBuiltin.errorStatic(args);
            }
        }

        if (comptime feat.fetch) {
            if (comptime eq(u8, name, "global_fetch")) return FetchBuiltin.fetch(args);
        }
        if (comptime feat.http_node) {
            if (comptime eq(u8, name, "http_STATUS_CODES")) {
                Builtins.release(args);
                return NodeHttpClient.statusCodes();
            }
            if (comptime eq(u8, name, "http_METHODS")) {
                Builtins.release(args);
                return NodeHttpClient.methodsList();
            }
            if (comptime eq(u8, name, "http_maxHeaderSize")) {
                return HttpValidation.maxHeaderSize(args);
            }
            if (comptime eq(u8, name, "http_validateHeaderName")) {
                return HttpValidation.validateHeaderName(args);
            }
            if (comptime eq(u8, name, "http_validateHeaderValue")) {
                return HttpValidation.validateHeaderValue(args);
            }
            if (comptime eq(u8, name, "http_createServer")) {
                return NodeHttpServer.createServer(args);
            }
            if (comptime eq(u8, name, "http_request")) {
                return NodeHttpClient.request(args, false);
            }
            if (comptime eq(u8, name, "http_get")) return NodeHttpClient.request(args, true);
        }

        return null;
    }

    pub fn callEventsGlobals(comptime name: []const u8, args: []const V) ?V {
        if (comptime feat.events) {
            if (comptime eq(u8, name, "events_emitter_new")) {
                return NodeEvents.emitterNew(args);
            }
            if (comptime eq(u8, name, "events_emitter_proto")) {
                return NodeEventsExtra.emitterProto(args);
            }
            if (comptime eq(u8, name, "events_once")) return NodeEvents.onceStatic(args);
            if (comptime eq(u8, name, "events_on")) return NodeEventsExtra.onAsync(args);
            if (comptime eq(u8, name, "events_getEventListeners")) {
                return NodeEventsExtra.getEventListeners(args);
            }
            if (comptime eq(u8, name, "events_setMaxListeners")) {
                return NodeEventsExtra.setMaxListeners(args);
            }
            if (comptime eq(u8, name, "events_getMaxListeners")) {
                return NodeEventsExtra.getMaxListeners(args);
            }
            if (comptime eq(u8, name, "events_listenerCount_static")) {
                return NodeEventsExtra.listenerCountStatic(args);
            }
            if (comptime eq(u8, name, "events_defaultMaxListeners")) {
                return NodeEventsExtra.getDefaultMaxListeners(args);
            }
            if (comptime eq(u8, name, "events_errorMonitor")) {
                return NodeEventsExtra.errorMonitor(args);
            }
            if (comptime eq(u8, name, "events_captureRejectionSymbol")) {
                return NodeEventsExtra.captureRejectionSymbol(args);
            }
            if (comptime eq(u8, name, "events_captureRejections")) {
                return NodeEventsExtra.captureRejectionsVal(args);
            }
            if (comptime eq(u8, name, "events_addAbortListener")) {
                return NodeEventsExtra.addAbortListener(args);
            }
            if (comptime eq(u8, name, "event_new")) {
                return WebEventsBuiltin.eventNew(args, false);
            }
            if (comptime eq(u8, name, "custom_event_new")) {
                return WebEventsBuiltin.eventNew(args, true);
            }
            if (comptime eq(u8, name, "message_event_new")) {
                return WebExtras.messageEventNew(args);
            }
            if (comptime eq(u8, name, "close_event_new")) return WebExtras.closeEventNew(args);
            if (comptime eq(u8, name, "event_target_new")) {
                return WebEventsBuiltin.targetNew(args);
            }
            if (comptime eq(u8, name, "abort_controller_new")) {
                return AbortBuiltin.controllerNew(args);
            }
            if (comptime eq(u8, name, "abortsignal_abort")) {
                return AbortBuiltin.signalAbortStatic(args);
            }
            if (comptime eq(u8, name, "abortsignal_timeout")) {
                return AbortBuiltin.signalTimeoutStatic(args);
            }
            if (comptime eq(u8, name, "abortsignal_any")) {
                return AbortBuiltin.signalAnyStatic(args);
            }
        }

        if (comptime feat.util_web) {
            if (comptime feat.crypto) {
                if (comptime eq(u8, name, "crypto_getRandomValues")) {
                    return WebGlobals.getRandomValues(args);
                }
            }
            if (comptime eq(u8, name, "global_encodeURI")) {
                return WebGlobals.encodeUri(args, false);
            }
            if (comptime eq(u8, name, "global_decodeURI")) {
                return WebGlobals.decodeUri(args, false);
            }
            if (comptime eq(u8, name, "global_encodeURIComponent")) {
                return WebGlobals.encodeUri(args, true);
            }

            if (comptime eq(u8, name, "global_decodeURIComponent")) {
                return WebGlobals.decodeUri(args, true);
            }

            if (comptime eq(u8, name, "global_atob")) return WebGlobals.atob(args);
            if (comptime eq(u8, name, "global_btoa")) return WebGlobals.btoa(args);
            if (comptime eq(u8, name, "global_structuredClone")) {
                return WebGlobals.structuredClone(args);
            }

            if (comptime feat.url) {
                if (comptime eq(u8, name, "qs_parse")) return NodeQuerystring.parse(args);
                if (comptime eq(u8, name, "qs_stringify")) {
                    return NodeQuerystring.stringify(args);
                }

                if (comptime eq(u8, name, "qs_escape")) return NodeQuerystring.escape(args);
                if (comptime eq(u8, name, "qs_unescape")) {
                    return NodeQuerystring.unescape(args);
                }
            }

            if (comptime eq(u8, name, "console_error") or eq(u8, name, "console_warn")) {
                return WebGlobals.consoleLog(args, true);
            }

            if (comptime eq(u8, name, "console_log") or eq(u8, name, "console_info") or
                eq(u8, name, "console_debug"))
            {
                return WebGlobals.consoleLog(args, false);
            }

            if (comptime eq(u8, name, "console_assert")) return WebGlobals.consoleAssert(args);
            if (comptime eq(u8, name, "console_dir")) return WebGlobals.consoleDir(args);
            if (comptime eq(u8, name, "console_time")) return WebGlobals.consoleTime(args);
            if (comptime eq(u8, name, "console_timeLog")) {
                return WebGlobals.consoleTimeLog(args);
            }

            if (comptime eq(u8, name, "console_timeEnd")) {
                return WebGlobals.consoleTimeEnd(args);
            }

            if (comptime eq(u8, name, "console_count")) return ConsoleExtra.globalCount(args);
            if (comptime eq(u8, name, "console_countReset")) {
                return ConsoleExtra.globalCountReset(args);
            }

            if (comptime eq(u8, name, "console_group") or eq(u8, name, "console_groupCollapsed")) {
                return ConsoleExtra.globalGroup(args);
            }

            if (comptime eq(u8, name, "console_groupEnd")) {
                return ConsoleExtra.globalGroupEnd(args);
            }

            if (comptime eq(u8, name, "console_table")) return ConsoleExtra.globalTable(args);
            if (comptime eq(u8, name, "console_clear")) return ConsoleExtra.globalClear(args);
            if (comptime eq(u8, name, "console_trace")) return ConsoleExtra.globalTrace(args);
            if (comptime eq(u8, name, "console_dirxml")) {
                return ConsoleExtra.globalDirxml(args);
            }
        }

        return null;
    }
};
