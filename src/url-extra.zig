// Extended native node:url helpers (domainToASCII, domainToUnicode, format).
const UrlExtra = struct {
    fn isForbiddenDomainByte(b: u8) bool {
        return b <= 0x20 or b == 0x7F or std.mem.indexOfScalar(u8, "#%/:<>?@[\\]^|", b) != null;
    }

    fn convertDomain(args: []const V, comptime to_ascii: bool) V {
        defer Builtins.release(args);
        const a0 = Builtins.arg(args, 0);
        if (a0 == .undef) return str("");
        const raw = RtHelpers.toWebString(a0);
        defer allocator.free(raw);
        if (raw.len == 0) return str("");
        for (raw) |b| if (isForbiddenDomainByte(b)) return str("");
        if (comptime feat.util_web) {
            const mapped = switch (NodePunycode.mapDomain(raw, to_ascii)) {
                .ok => |bytes| bytes,
                .err => return str(""),
            };
            for (mapped) |*b| {
                if (b.* >= 'A' and b.* <= 'Z') b.* = std.ascii.toLower(b.*);
            }
            return String.adopt(mapped);
        }
        return str("");
    }

    fn domainToASCII(args: []const V) V {
        return convertDomain(args, true);
    }

    fn domainToUnicode(args: []const V) V {
        return convertDomain(args, false);
    }

    fn optBoolDefault(opt: V, key: []const u8, default: bool) bool {
        if (opt != .collection or opt.collection.kind != .object) return default;
        const slot = opt.collection.lookup(key) orelse return default;
        return if (slot.* == .undef) default else slot.truthy();
    }

    fn formatUrlObj(u: *const UrlObject, opt: V) V {
        const show_auth = optBoolDefault(opt, "auth", true);
        const show_frag = optBoolDefault(opt, "fragment", true);
        const show_search = optBoolDefault(opt, "search", true);
        const unicode = optBoolDefault(opt, "unicode", false);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        UrlObject.push(&out, u.protocol);
        if (u.has_authority) {
            UrlObject.push(&out, "//");
            if (show_auth and (u.username.len > 0 or u.password.len > 0)) {
                UrlObject.push(&out, u.username);
                if (u.password.len > 0) UrlObject.pushCh(&out, ':');
                UrlObject.push(&out, u.password);
                UrlObject.pushCh(&out, '@');
            }
            if (unicode and u.hostname.len > 0) {
                if (comptime feat.util_web) {
                    switch (NodePunycode.mapDomain(u.hostname, false)) {
                        .ok => |dec| {
                            defer allocator.free(dec);
                            UrlObject.push(&out, dec);
                        },
                        .err => UrlObject.push(&out, u.hostname),
                    }
                } else {
                    UrlObject.push(&out, u.hostname);
                }
            } else {
                UrlObject.push(&out, u.hostname);
            }
            if (u.port.len > 0) {
                UrlObject.pushCh(&out, ':');
                UrlObject.push(&out, u.port);
            }
        }
        UrlObject.push(&out, u.pathname);
        if (show_search) {
            if (u.search.len > 0) UrlObject.push(&out, u.search) else if (u.has_empty_query) UrlObject.pushCh(&out, '?');
        }
        if (show_frag) {
            if (u.hash.len > 0) UrlObject.push(&out, u.hash) else if (u.has_empty_hash) UrlObject.pushCh(&out, '#');
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn fieldStr(col: *Collection, key: []const u8) []const u8 {
        const slot = col.lookup(key) orelse return "";
        return if (slot.* == .str) slot.str.bytes else "";
    }

    fn appendQueryPair(out: *std.ArrayList(u8), key: []const u8, val: V, wrote_any: *bool) void {
        UrlObject.pushCh(out, if (wrote_any.*) '&' else '?');
        wrote_any.* = true;
        const ek = SearchParams.percentEncode(key, .query);
        defer allocator.free(ek);
        UrlObject.push(out, ek);
        UrlObject.pushCh(out, '=');
        if (val == .undef or val == .nil) return;
        if (val == .collection and val.collection.kind != .url and val.collection.kind != .search_params) return;
        const vs = RtHelpers.toWebString(val);
        defer allocator.free(vs);
        const ev = SearchParams.percentEncode(vs, .query);
        defer allocator.free(ev);
        UrlObject.push(out, ev);
    }

    fn appendQueryObj(out: *std.ArrayList(u8), q: *Collection) void {
        if (q.is_error) return;
        const order = Objects.ownIndices(q.items);
        defer allocator.free(order);
        var wrote_any = false;
        for (order) |pos| {
            const k = q.items[pos].str.bytes;
            const val = q.items[pos + 1];
            if (val == .collection and val.collection.kind == .array) {
                for (val.collection.items) |item| appendQueryPair(out, k, item, &wrote_any);
            } else {
                appendQueryPair(out, k, val, &wrote_any);
            }
        }
    }

    fn formatPlainObj(col: *Collection) V {
        const proto_raw = fieldStr(col, "protocol");
        var proto_list: std.ArrayList(u8) = .empty;
        defer proto_list.deinit(allocator);
        for (proto_raw) |c| UrlObject.pushCh(&proto_list, std.ascii.toLower(c));
        if (proto_list.items.len > 0 and proto_list.items[proto_list.items.len - 1] != ':') {
            UrlObject.pushCh(&proto_list, ':');
        }
        const proto = proto_list.items;
        const auth = fieldStr(col, "auth");
        const host = fieldStr(col, "host");
        const hostname = fieldStr(col, "hostname");
        var port_buf: [64]u8 = undefined;
        const port: []const u8 = if (col.lookup("port")) |ps| blk: {
            if (ps.* == .str) break :blk ps.str.bytes;
            if (ps.* == .num and std.math.isFinite(ps.num)) break :blk Builtins.asText(ps.*, &port_buf);
            break :blk "";
        } else "";
        const pathname = fieldStr(col, "pathname");
        const search = fieldStr(col, "search");
        const hash = fieldStr(col, "hash");
        const slashes = if (col.lookup("slashes")) |sl| sl.truthy() else false;
        const has_slashes = slashes or UrlBuiltin.isSpecial(proto) or host.len > 0 or hostname.len > 0;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        UrlObject.push(&out, proto);
        if (has_slashes) {
            UrlObject.push(&out, "//");
            if (auth.len > 0) {
                UrlObject.push(&out, auth);
                UrlObject.pushCh(&out, '@');
            }
            if (host.len > 0) {
                UrlObject.push(&out, host);
            } else {
                UrlObject.push(&out, hostname);
                if (port.len > 0) {
                    UrlObject.pushCh(&out, ':');
                    UrlObject.push(&out, port);
                }
            }
        }
        if (has_slashes and pathname.len > 0 and pathname[0] != '/') UrlObject.pushCh(&out, '/');
        UrlObject.push(&out, pathname);
        if (search.len > 0) {
            if (search[0] != '?') UrlObject.pushCh(&out, '?');
            UrlObject.push(&out, search);
        } else if (col.lookup("query")) |qs| {
            if (qs.* == .collection and qs.collection.kind == .object) appendQueryObj(&out, qs.collection);
        }
        if (hash.len > 0) {
            if (hash[0] != '#') UrlObject.pushCh(&out, '#');
            UrlObject.push(&out, hash);
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }

    fn format(args: []const V) V {
        defer Builtins.release(args);
        const first = Builtins.arg(args, 0);
        if (first == .collection and first.collection.kind == .url) {
            return formatUrlObj(first.collection.url.?, Builtins.arg(args, 1));
        }
        if (first == .str) {
            if (UrlBuiltin.parseUrl(first.str.bytes, null)) |u| {
                defer u.deinit();
                return String.adopt(u.formatHref());
            }
            return first.read();
        }
        if (first == .collection and first.collection.kind == .object) {
            return formatPlainObj(first.collection);
        }
        return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"urlObject\" argument must be one of type object or string");
    }
};
