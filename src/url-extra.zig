// Extended native node:url helpers (domainToASCII, domainToUnicode, format).
const UrlExtra = struct {
    fn isForbiddenDomainByte(b: u8) bool {
        return b <= 0x20 or b == 0x7F or std.mem.indexOfScalar(u8, "#%/:<>?@[\\]^|", b) != null;
    }

    fn punyAdapt(delta_in: u32, num_points: u32, first: bool) u32 {
        var delta = if (first) delta_in / 700 else delta_in >> 1;
        delta += delta / num_points;
        var k: u32 = 0;
        while (delta > 455) : (k += 36) delta /= 35;
        return k + (36 * delta) / (delta + 38);
    }

    fn punyDigit(d: u32) u8 {
        return if (d < 26) @intCast('a' + d) else @intCast('0' + (d - 26));
    }

    fn encodePunyLabel(label: []const u8, out: *std.ArrayList(u8)) bool {
        var cps: std.ArrayList(u32) = .empty;
        defer cps.deinit(allocator);
        var idx: usize = 0;
        while (idx < label.len) {
            const n = std.unicode.utf8ByteSequenceLength(label[idx]) catch return false;
            if (idx + n > label.len) return false;
            const cp = std.unicode.utf8Decode(label[idx..][0..n]) catch return false;
            const low: u32 = if (cp >= 'A' and cp <= 'Z') cp + 32 else cp;
            cps.append(allocator, low) catch @panic("out of memory");
            idx += n;
        }
        UrlObject.push(out, "xn--");
        var basic_len: u32 = 0;
        for (cps.items) |cp| if (cp < 0x80) {
            UrlObject.pushCh(out, @intCast(cp));
            basic_len += 1;
        };
        var handled: u32 = basic_len;
        if (basic_len > 0) UrlObject.pushCh(out, '-');
        var cur_n: u32 = 128;
        var delta: u64 = 0;
        var bias: u32 = 72;
        while (handled < cps.items.len) {
            var min_cp: u32 = 0x7FFFFFFF;
            for (cps.items) |cp| if (cp >= cur_n and cp < min_cp) {
                min_cp = cp;
            };
            const step = @as(u64, min_cp - cur_n) * (@as(u64, handled) + 1);
            if (step > 0x7FFFFFFF or delta + step > 0x7FFFFFFF) return false;
            delta += step;
            cur_n = min_cp;
            for (cps.items) |cp| {
                if (cp < cur_n) {
                    delta += 1;
                    if (delta > 0x7FFFFFFF) return false;
                } else if (cp == cur_n) {
                    var q: u32 = @intCast(delta);
                    var k: u32 = 36;
                    while (true) : (k += 36) {
                        const t: u32 = if (k <= bias) 1 else if (k >= bias + 26) 26 else k - bias;
                        if (q < t) break;
                        UrlObject.pushCh(out, punyDigit(t + ((q - t) % (36 - t))));
                        q = (q - t) / (36 - t);
                    }
                    UrlObject.pushCh(out, punyDigit(q));
                    bias = punyAdapt(@intCast(delta), handled + 1, handled == basic_len);
                    delta = 0;
                    handled += 1;
                }
            }
            delta += 1;
            cur_n += 1;
        }
        return true;
    }

    fn dotSepLen(s: []const u8, pos: usize) usize {
        if (s[pos] == '.') return 1;
        if (pos + 2 < s.len) {
            if (s[pos] == 0xE3 and s[pos + 1] == 0x80 and s[pos + 2] == 0x82) return 3;
            if (s[pos] == 0xEF and s[pos + 1] == 0xBC and s[pos + 2] == 0x8E) return 3;
            if (s[pos] == 0xEF and s[pos + 1] == 0xBD and s[pos + 2] == 0xA1) return 3;
        }
        return 0;
    }

    fn hostToAscii(raw: []const u8) ?[]u8 {
        for (raw) |b| if (isForbiddenDomainByte(b)) return null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var start: usize = 0;
        var pos: usize = 0;
        while (pos <= raw.len) {
            const slen: usize = if (pos < raw.len) dotSepLen(raw, pos) else 0;
            if (pos == raw.len or slen > 0) {
                const label = raw[start..pos];
                var non_ascii = false;
                for (label) |b| if (b >= 0x80) {
                    non_ascii = true;
                    break;
                };
                if (non_ascii) {
                    if (!encodePunyLabel(label, &out)) return null;
                } else {
                    for (label) |b| UrlObject.pushCh(&out, std.ascii.toLower(b));
                }
                if (pos == raw.len) break;
                UrlObject.pushCh(&out, '.');
                pos += slen;
                start = pos;
                continue;
            }
            pos += 1;
        }
        return out.toOwnedSlice(allocator) catch @panic("out of memory");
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

    fn urlToHttpOptions(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v != .collection or v.collection.kind != .url) {
            return RtHelpers.throwCodeError("TypeError", "ERR_INVALID_ARG_TYPE", "The \"url\" argument must be an instance of URL");
        }
        const u = v.collection.url.?;
        const host_raw = if (u.hostname.len >= 2 and u.hostname[0] == '[' and u.hostname[u.hostname.len - 1] == ']')
            u.hostname[1 .. u.hostname.len - 1]
        else
            u.hostname;
        const path_v: V = if (u.pathname.len == 0 and u.search.len == 0) str("") else String.concat(u.pathname, u.search);
        var pack: Pack = .{};
        defer pack.free();
        pack.add(str("protocol"));
        pack.add(RtHelpers.makeStr(u.protocol));
        pack.add(str("hostname"));
        pack.add(RtHelpers.makeStr(host_raw));
        pack.add(str("hash"));
        pack.add(RtHelpers.makeStr(u.hash));
        pack.add(str("search"));
        pack.add(RtHelpers.makeStr(u.search));
        pack.add(str("pathname"));
        pack.add(RtHelpers.makeStr(u.pathname));
        pack.add(str("path"));
        pack.add(path_v);
        pack.add(str("href"));
        pack.add(String.adopt(u.formatHref()));
        if (u.port.len > 0) {
            if (std.fmt.parseInt(u16, u.port, 10)) |p| {
                pack.add(str("port"));
                pack.add(num(@floatFromInt(p)));
            } else |_| {}
        }
        if (u.username.len > 0 or u.password.len > 0) {
            const dec_u = SearchParams.decodePercent(u.username, false);
            defer allocator.free(dec_u);
            const dec_p = SearchParams.decodePercent(u.password, false);
            defer allocator.free(dec_p);
            const auth = std.mem.concat(allocator, u8, &.{ dec_u, ":", dec_p }) catch @panic("out of memory");
            pack.add(str("auth"));
            pack.add(String.adopt(auth));
        }
        return Collection.make(false, pack.values.items);
    }
};
