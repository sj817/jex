// Core built-in dispatch: util/assert, lifecycle, properties, and method forwarding.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const feat = _zls.feat;
const AbortBuiltin = _zls.AbortBuiltin;
const Builtins = _zls.Builtins;
const Collection = _zls.Collection;
const HeadersBuiltin = _zls.HeadersBuiltin;
const MimeTypeObj = _zls.MimeTypeObj;
const NodeAssert = _zls.NodeAssert;
const NodeAssertExtra = _zls.NodeAssertExtra;
const NodeDispatch39 = _zls.NodeDispatch39;
const NodeDispatchCore = _zls.NodeDispatchCore;
const NodeDispatchExtra = _zls.NodeDispatchExtra;
const NodeDispatchWeb = _zls.NodeDispatchWeb;
const NodeEvents = _zls.NodeEvents;
const NodeHttpClient = _zls.NodeHttpClient;
const NodeHttpServer = _zls.NodeHttpServer;
const NodeParseArgs = _zls.NodeParseArgs;
const NodePath = _zls.NodePath;
const NodeUtil = _zls.NodeUtil;
const NodeUtilExtra = _zls.NodeUtilExtra;
const NodeUtilMore = _zls.NodeUtilMore;
const RequestBuiltin = _zls.RequestBuiltin;
const ResponseBuiltin = _zls.ResponseBuiltin;
const UtilAborted = _zls.UtilAborted;
const V = _zls.V;
const WebEventsBuiltin = _zls.WebEventsBuiltin;
const fail = _zls.fail;
// @jex-zls:end

pub const NodeDispatch = struct {
    const eq = std.mem.eql;

    const callProcessOs = NodeDispatchCore.callProcessOs;

    const callPathMode = NodeDispatchCore.callPathMode;

    const callFsExtended = NodeDispatchCore.callFsExtended;

    const callFs = NodeDispatchCore.callFs;

    const callUrlCrypto = NodeDispatchWeb.callUrlCrypto;

    const callHttp = NodeDispatchWeb.callHttp;

    const callEventsGlobals = NodeDispatchWeb.callEventsGlobals;

    fn callUtilAssert(comptime name: []const u8, args: []const V) ?V {
        if (comptime !feat.util_web) return null;

        if (comptime eq(u8, name, "util_format")) return NodeUtil.format(args);

        if (comptime eq(u8, name, "util_inspect")) return NodeUtil.inspect(args);

        if (comptime eq(u8, name, "util_isDeepStrictEqual")) {
            return NodeUtil.isDeepStrictEqual(args);
        }

        if (comptime eq(u8, name, "util_stripVT")) return NodeUtil.stripVT(args);

        if (comptime eq(u8, name, "util_styleText")) return NodeUtilExtra.styleText(args);

        if (comptime eq(u8, name, "util_deprecate")) return NodeUtilExtra.deprecate(args);

        if (comptime eq(u8, name, "util_debuglog")) return NodeUtilMore.debuglog(args);
        if (comptime eq(u8, name, "util_getSystemErrorName")) {
            return NodeUtilExtra.getSystemErrorName(args);
        }
        if (comptime eq(u8, name, "util_getSystemErrorMessage")) {
            return NodeUtilMore.getSystemErrorMessage(args);
        }

        if (comptime eq(u8, name, "util_getSystemErrorMap")) {
            return NodeUtilMore.getSystemErrorMap(args);
        }
        if (comptime eq(u8, name, "util_formatWithOptions")) {
            return NodeUtilMore.formatWithOptions(args);
        }
        if (comptime eq(u8, name, "util_toUSVString")) return NodeUtilMore.toUSVString(args);
        if (comptime eq(u8, name, "util_parseEnv")) return NodeUtilMore.parseEnv(args);

        if (comptime eq(u8, name, "util_mimetype_new")) return MimeTypeObj.create(args);
        if (comptime eq(u8, name, "util_parseArgs")) return NodeParseArgs.parseArgs(args);
        if (comptime eq(u8, name, "util_promisify")) return NodeUtil.promisify(args);
        if (comptime eq(u8, name, "util_callbackify")) return NodeUtil.callbackify(args);
        if (comptime eq(u8, name, "util_aborted")) return UtilAborted.aborted(args);
        if (comptime eq(u8, name, "util_transferableAbortSignal")) {
            return UtilAborted.transferableAbortSignal(args);
        }

        if (comptime eq(u8, name, "util_transferableAbortController")) {
            return UtilAborted.transferableAbortController(args);
        }
        if (comptime std.mem.startsWith(u8, name, "util_types_")) {
            return NodeUtil.typeCheck(name[11..], args);
        }
        if (comptime eq(u8, name, "assert_ok")) return NodeAssert.ok(args);
        if (comptime eq(u8, name, "assert_equal")) return NodeAssert.equal(args, false, false);

        if (comptime eq(u8, name, "assert_notEqual")) {
            return NodeAssert.equal(args, false, true);
        }
        if (comptime eq(u8, name, "assert_strictEqual")) {
            return NodeAssert.equal(args, true, false);
        }
        if (comptime eq(u8, name, "assert_notStrictEqual")) {
            return NodeAssert.equal(args, true, true);
        }

        if (comptime eq(u8, name, "assert_deepEqual")) {
            return NodeAssert.deep(args, false, false);
        }
        if (comptime eq(u8, name, "assert_notDeepEqual")) {
            return NodeAssert.deep(args, false, true);
        }
        if (comptime eq(u8, name, "assert_deepStrictEqual")) {
            return NodeAssert.deep(args, true, false);
        }

        if (comptime eq(u8, name, "assert_notDeepStrictEqual")) {
            return NodeAssert.deep(args, true, true);
        }
        if (comptime eq(u8, name, "assert_partialDeepStrictEqual")) {
            return NodeAssertExtra.partialDeepStrictEqual(args);
        }
        if (comptime eq(u8, name, "assert_throws")) return NodeAssert.throwsCheck(args, true);
        if (comptime eq(u8, name, "assert_doesNotThrow")) {
            return NodeAssert.throwsCheck(args, false);
        }

        if (comptime eq(u8, name, "assert_rejects")) {
            return NodeAssert.rejectsCheck(args, true);
        }
        if (comptime eq(u8, name, "assert_doesNotReject")) {
            return NodeAssert.rejectsCheck(args, false);
        }
        if (comptime eq(u8, name, "assert_match")) return NodeAssert.matchCheck(args, true);
        if (comptime eq(u8, name, "assert_doesNotMatch")) {
            return NodeAssert.matchCheck(args, false);
        }

        if (comptime eq(u8, name, "assert_fail")) return NodeAssert.failCall(args);
        if (comptime eq(u8, name, "assert_ifError")) return NodeAssert.ifError(args);
        if (comptime eq(u8, name, "assert_error_new")) {
            return NodeAssertExtra.createAssertionError(args);
        }
        return null;
    }

    fn readExtended(self: *Collection) ?V {
        return switch (self.kind) {
            .headers => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.headers, 0, self.id);
                copy.data = .{ .headers = self.data.headers.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .http_request => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.http_request, 0, self.id);
                copy.data = .{ .http_request = self.data.http_request.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .http_response => if (comptime feat.http_web) blk: {
                const copy = Collection.create(.http_response, 0, self.id);
                copy.data = .{ .http_response = self.data.http_response.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .web_event => if (comptime feat.events) blk: {
                const copy = Collection.create(.web_event, 0, self.id);
                copy.data = .{ .web_event = self.data.web_event.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .abort_signal => if (comptime feat.events) blk: {
                const copy = Collection.create(.abort_signal, 0, self.id);
                copy.data = .{ .abort_signal = self.data.abort_signal.?.clone() };
                break :blk V.makeCol(copy);
            } else unreachable,
            .http_server,
            .http_incoming,
            .http_server_res,
            .http_client_req,
            => fail("node:http requires ARC"),
            .event_emitter, .event_target, .abort_controller => fail("events and AbortController" ++
                " require ARC"),
            else => NodeDispatchExtra.readExtended(self),
        };
    }

    fn dropExtended(self: *Collection) void {
        switch (self.kind) {
            .headers => if (comptime feat.http_web) {
                if (self.data.headers) |h| {
                    h.deinit();
                }
            },
            .http_request => if (comptime feat.http_web) {
                if (self.data.http_request) |r| {
                    r.deinit();
                }
            },
            .http_response => if (comptime feat.http_web) {
                if (self.data.http_response) |r| {
                    r.deinit();
                }
            },
            .http_server => if (comptime feat.http_node) {
                if (self.data.http_server) |s| {
                    s.deinit();
                }
            },
            .http_incoming => if (comptime feat.http_node) {
                if (self.data.http_incoming) |inc| {
                    inc.deinit();
                }
            },
            .http_server_res => if (comptime feat.http_node) {
                if (self.data.http_server_res) |res| {
                    res.deinit();
                }
            },
            .http_client_req => if (comptime feat.http_node) {
                if (self.data.http_client_req) |req| {
                    req.deinit();
                }
            },
            .event_emitter => if (comptime feat.events) {
                if (self.data.event_emitter) |e| {
                    e.deinit();
                }
            },
            .web_event => if (comptime feat.events) {
                if (self.data.web_event) |ev| {
                    ev.deinit();
                }
            },
            .event_target => if (comptime feat.events) {
                if (self.data.event_target) |t| {
                    t.deinit();
                }
            },
            .abort_signal => if (comptime feat.events) {
                if (self.data.abort_signal) |s| {
                    s.deinit();
                }
            },
            .abort_controller => if (comptime feat.events) {
                if (self.data.abort_controller) |c| {
                    c.deinit();
                }
            },
            else => NodeDispatchExtra.dropExtended(self),
        }
    }

    fn getExtendedProperty(self: *Collection, name: []const u8) ?V {
        return switch (self.kind) {
            .headers => if (comptime feat.http_web) HeadersBuiltin.getProperty(
                self.data.headers.?,
                name,
            ) else unreachable,
            .http_request => if (comptime feat.http_web) RequestBuiltin.getProperty(
                self.data.http_request.?,
                name,
            ) else unreachable,
            .http_response => if (comptime feat.http_web) ResponseBuiltin.getProperty(
                self.data.http_response.?,
                name,
            ) else unreachable,
            .http_server => if (comptime feat.http_node) NodeHttpServer.serverGetProperty(
                self.data.http_server.?,
                name,
            ) else unreachable,
            .http_incoming => if (comptime feat.http_node) NodeHttpServer.incomingGetProperty(
                self.data.http_incoming.?,
                name,
            ) else unreachable,
            .http_server_res => if (comptime feat.http_node) NodeHttpServer.resGetProperty(
                self.data.http_server_res.?,
                name,
            ) else unreachable,
            .http_client_req => if (comptime feat.http_node) NodeHttpClient.reqGetProperty(
                self.data.http_client_req.?,
                name,
            ) else unreachable,
            .event_emitter => if (comptime feat.events) NodeEvents.emitterGetProperty(
                self.data.event_emitter.?,
                name,
            ) else unreachable,
            .web_event => if (comptime feat.events) WebEventsBuiltin.eventGetProperty(
                self.data.web_event.?,
                name,
            ) else unreachable,
            .event_target => if (comptime feat.events) WebEventsBuiltin.targetGetProperty(
                self.data.event_target.?,
                name,
            ) else unreachable,
            .abort_signal => if (comptime feat.events) AbortBuiltin.signalGetProperty(
                self.data.abort_signal.?,
                name,
            ) else unreachable,
            .abort_controller => if (comptime feat.events) AbortBuiltin.controllerGetProperty(
                self.data.abort_controller.?,
                name,
            ) else unreachable,
            else => NodeDispatchExtra.getExtendedProperty(self, name),
        };
    }

    fn reachesExtended(self: *Collection, target: *Collection) bool {
        return switch (self.kind) {
            .http_request => if (comptime feat.http_web)
                (if (self.data.http_request) |r| r.reaches(target) else false)
            else
                false,
            .http_response => if (comptime feat.http_web)
                (if (self.data.http_response) |r| r.reaches(target) else false)
            else
                false,
            .http_server => if (comptime feat.http_node)
                (if (self.data.http_server) |s| s.reaches(target) else false)
            else
                false,
            .http_incoming => if (comptime feat.http_node)
                (if (self.data.http_incoming) |inc| inc.reaches(target) else false)
            else
                false,
            .http_client_req => if (comptime feat.http_node)
                (if (self.data.http_client_req) |req| req.reaches(target) else false)
            else
                false,
            .event_emitter => if (comptime feat.events)
                (if (self.data.event_emitter) |e| e.reaches(target) else false)
            else
                false,
            .web_event => if (comptime feat.events)
                (if (self.data.web_event) |ev| ev.reaches(target) else false)
            else
                false,
            .event_target => if (comptime feat.events)
                (if (self.data.event_target) |t| t.reaches(target) else false)
            else
                false,
            .abort_signal => if (comptime feat.events)
                (if (self.data.abort_signal) |s| s.reaches(target) else false)
            else
                false,
            .abort_controller => if (comptime feat.events)
                (if (self.data.abort_controller) |c| c.reaches(target) else false)
            else
                false,
            else => NodeDispatchExtra.reachesExtended(self, target),
        };
    }

    const node_methods = .{
        .{
            .headers,
            feat.http_web,
            HeadersBuiltin,
            "method",
            "|append|delete|entries|forEach|get|getSetCookie|has|keys|set|values|",
        },
        .{
            .http_request,
            feat.http_web,
            RequestBuiltin,
            "method",
            "|arrayBuffer|blob|bytes|clone|formData|json|text|",
        },
        .{
            .http_response,
            feat.http_web,
            ResponseBuiltin,
            "method",
            "|arrayBuffer|blob|bytes|clone|formData|json|text|",
        },
        .{
            .http_server,
            feat.http_node,
            NodeHttpServer,
            "serverMethod",
            "|addListener|address|close|listen|off|on|once|removeListener|",
        },
        .{
            .http_incoming,
            feat.http_node,
            NodeHttpServer,
            "incomingMethod",
            "|addListener|destroy|emit|listenerCount|listeners|off|on|once|pause|pipe|prependList" ++
                "ener|prependOnceListener|removeAllListeners|removeListener|resume|setEncoding|unpipe|",
        },
        .{
            .http_server_res,
            feat.http_node,
            NodeHttpServer,
            "resMethod",
            "|addListener|destroy|emit|end|flushHeaders|getHeader|getHeaderNames|getHeaders|hasHe" ++
                "ader|listenerCount|listeners|off|on|once|prependListener|prependOnceListener|removeAllListeners|removeHeader|removeListener|setHeader|write|writeHead|",
        },
        .{
            .http_client_req,
            feat.http_node,
            NodeHttpClient,
            "reqMethod",
            "|abort|addListener|destroy|emit|end|flushHeaders|getHeader|getHeaders|hasHeader|off|" ++
                "on|once|removeAllListeners|removeHeader|removeListener|setHeader|write|",
        },
        .{
            .event_emitter,
            feat.events,
            NodeEvents,
            "emitterMethod",
            "|addListener|emit|eventNames|getMaxListeners|listenerCount|listeners|off|on|once|pre" ++
                "pendListener|prependOnceListener|rawListeners|removeAllListeners|removeListener|setMaxListeners|",
        },
        .{
            .web_event,
            feat.events,
            WebEventsBuiltin,
            "eventMethod",
            "|preventDefault|stopImmediatePropagation|stopPropagation|",
        },
        .{
            .event_target,
            feat.events,
            WebEventsBuiltin,
            "targetMethod",
            "|addEventListener|dispatchEvent|removeEventListener|",
        },
        .{
            .abort_signal,
            feat.events,
            AbortBuiltin,
            "signalMethod",
            "|addEventListener|removeEventListener|throwIfAborted|",
        },
        .{ .abort_controller, feat.events, AbortBuiltin, "controllerMethod", "|abort|" },
    };

    fn hasExtendedMethod(comptime name: []const u8) bool {
        inline for (node_methods) |sp| if (comptime sp[1] and Builtins.inList(sp[4], name)) return true;
        if (comptime @hasDecl(NodeDispatchExtra, "hasExtendedMethod")) {
            return comptime NodeDispatchExtra.hasExtendedMethod(name);
        }
        return false;
    }

    fn extendedMethod(comptime name: []const u8, base: V, args: []const V) V {
        const k = base.asCol().kind;
        inline for (node_methods) |sp| {
            if (comptime sp[1] and Builtins.inList(sp[4], name)) {
                if (k == sp[0]) return @field(sp[2], sp[3])(name, base, args);
            }
        }
        const has_ext = comptime if (@hasDecl(NodeDispatchExtra, "hasExtendedMethod"))
            NodeDispatchExtra.hasExtendedMethod(name)
        else
            false;
        if (has_ext) {
            return NodeDispatchExtra.extendedMethod(name, base, args);
        }
        Builtins.failMethod();
    }

    fn call(comptime name: []const u8, args: []const V) ?V {
        if (callProcessOs(name, args)) |res| return res;
        if (callUrlCrypto(name, args)) |res| return res;
        if (callHttp(name, args)) |res| return res;
        if (callEventsGlobals(name, args)) |res| return res;
        if (callUtilAssert(name, args)) |res| return res;
        if (NodeDispatchExtra.call(name, args)) |res| return res;
        if (NodeDispatch39.call(name, args)) |res| return res;
        if (comptime feat.fs_os) {
            if (comptime std.mem.startsWith(u8, name, "path_"))
                return callPathMode(name[5..], NodePath.native_win, args);
            if (comptime std.mem.startsWith(u8, name, "posix_"))
                return callPathMode(name[6..], false, args);
            if (comptime std.mem.startsWith(u8, name, "win32_"))
                return callPathMode(name[6..], true, args);
        }
        return callFs(name, args);
    }
};
