// ES2025 runtime helpers: Error.isError, SuppressedError, Object.defineProperties, Object.getOwnPropertyDescriptors, and using/await-using disposal.
const Es2025Extra = struct {
    fn isError(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        return boolean(v == .collection and v.collection.is_error);
    }

    fn makeSuppressedError(args: []const V) V {
        defer Builtins.release(args);
        const err_v = Builtins.arg(args, 0);
        const sup_v = Builtins.arg(args, 1);
        const msg_v = Builtins.arg(args, 2);
        const text = if (msg_v == .undef) str("") else if (msg_v == .str) msg_v.read() else plus(str(""), msg_v.read());
        if (pending != null) {
            text.drop();
            return .undef;
        }
        const value = Collection.make(false, &.{
            str("name"),       str("SuppressedError"),
            str("message"),    text,
            str("error"),      err_v.read(),
            str("suppressed"), sup_v.read(),
        });
        value.collection.is_error = true;
        CallStack.attach(value.collection);
        return value;
    }

    fn applySymbolDescriptor(dst: *Collection, sk: V, desc_v: V) bool {
        if (desc_v != .collection or desc_v.collection.kind != .object) {
            _ = Flow.throwError("TypeError", "Property description must be an object");
            return false;
        }
        const val_slot = desc_v.collection.lookup("value");
        if (dst.lookupSymbol(sk.collection.symbol.?.id) != null and val_slot == null) {
            if (dst.is_frozen) {
                _ = Flow.throwError("TypeError", "Cannot redefine property");
                return false;
            }
            return true;
        }
        dst.assignProp(sk.read(), if (val_slot) |slot| slot.read() else .undef);
        return pending == null;
    }

    fn defineProperties(args: []const V) V {
        defer Builtins.release(args);
        const target = Builtins.arg(args, 0);
        if (target != .collection and target != .callable) return Flow.throwError("TypeError", "Object.defineProperties called on non-object");
        const props = Builtins.arg(args, 1);
        if (props == .nil or props == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        if (!use_arc) fail("Object.defineProperties requires ARC");
        const resolved = CallableProps.resolveMetaTarget(target, true) orelse return Flow.throwError("TypeError", "Object.defineProperties target must be a plain object");
        if (comptime !feat.obj_extra) unreachable;
        if (props == .str) {
            if (props.str.bytes.len > 0) return Flow.throwError("TypeError", "Property description must be an object");
            return target.read();
        }
        if (props != .collection) return target.read();
        const pc = props.collection;
        switch (pc.kind) {
            .object => {
                const keys = Objects.ownVisibleKeys(pc, pc.is_error);
                defer {
                    Builtins.release(keys);
                    allocator.free(keys);
                }
                for (keys) |kv| {
                    const desc_v = LangOps.readOwnProp(props, kv.str.bytes) orelse .undef;
                    defer desc_v.drop();
                    if (pending != null) return .undef;
                    if (!ObjectExtra.applyDescriptor(resolved.props, resolved.owner, kv, desc_v) or pending != null) return .undef;
                }
                if (comptime feat.symbol) {
                    var si: usize = 0;
                    while (si < pc.items.len) : (si += 2) {
                        const sk = pc.items[si];
                        if (sk == .collection and sk.collection.kind == .symbol) {
                            if (!applySymbolDescriptor(resolved.props, sk, pc.items[si + 1])) return .undef;
                        }
                    }
                }
            },
            .array => {
                for (pc.items, 0..) |desc_v, i| {
                    const kv = Objects.indexKey(i);
                    defer kv.drop();
                    if (!ObjectExtra.applyDescriptor(resolved.props, resolved.owner, kv, desc_v) or pending != null) return .undef;
                }
            },
            .bytes => if (comptime feat.binary) {
                if (pc.bytes.?.len > 0) return Flow.throwError("TypeError", "Property description must be an object");
            },
            .typed_array => if (comptime feat.binary) {
                if (pc.typed_array.?.len > 0) return Flow.throwError("TypeError", "Property description must be an object");
            },
            else => {},
        }
        return target.read();
    }

    fn makeDesc(val: V, writable: bool, enumerable: bool, configurable: bool) V {
        return Collection.make(false, &.{
            str("value"),        val,
            str("writable"),     boolean(writable),
            str("enumerable"),   boolean(enumerable),
            str("configurable"), boolean(configurable),
        });
    }

    fn collectObjectDescs(c: *Collection, pack: *Pack, wr: bool, cfg: bool) void {
        const keys = Objects.ownVisibleKeys(c, false);
        defer {
            Builtins.release(keys);
            allocator.free(keys);
        }
        for (keys) |kv| {
            const k = kv.str.bytes;
            if (c.lookup(k)) |slot| {
                pack.add(kv.read());
                pack.add(makeDesc(slot.read(), wr, !LangOps.isErrorHiddenKey(c, k), cfg));
                continue;
            }
            const g = LangOps.lookupAccessor(c, "\x00g:", k);
            const s = LangOps.lookupAccessor(c, "\x00s:", k);
            if (g != null or s != null) {
                pack.add(kv.read());
                pack.add(Collection.make(false, &.{
                    str("get"),          if (g) |gv| gv.read() else .undef,
                    str("set"),          if (s) |sv| sv.read() else .undef,
                    str("enumerable"),   boolean(true),
                    str("configurable"), boolean(cfg),
                }));
            }
        }
        if (comptime feat.symbol) {
            var si: usize = 0;
            while (si < c.items.len) : (si += 2) {
                if (c.items[si] == .collection and c.items[si].collection.kind == .symbol) {
                    pack.add(c.items[si].read());
                    pack.add(makeDesc(c.items[si + 1].read(), wr, true, cfg));
                }
            }
        }
    }

    fn getOwnPropertyDescriptors(args: []const V) V {
        defer Builtins.release(args);
        const obj = Builtins.arg(args, 0);
        if (obj == .nil or obj == .undef) return Flow.throwError("TypeError", "Cannot convert undefined or null to object");
        var pack: Pack = .{};
        defer pack.free();
        if (obj == .str) {
            const s = Builtins.units(obj.str.bytes);
            defer allocator.free(s);
            for (0..s.len) |i| {
                pack.add(Objects.indexKey(i));
                pack.add(makeDesc(Builtins.fromUnits(s[i..][0..1]), false, true, false));
            }
            pack.add(str("length"));
            pack.add(makeDesc(Builtins.size(s.len), false, false, false));
            return Collection.make(false, pack.values.items);
        }
        if (obj != .collection) return Collection.make(false, &.{});
        const c = obj.collection;
        const wr = !c.is_frozen;
        const cfg = !c.is_sealed and !c.is_frozen;
        switch (c.kind) {
            .object => collectObjectDescs(c, &pack, wr, cfg),
            .array => {
                for (c.items, 0..) |item, i| {
                    pack.add(Objects.indexKey(i));
                    pack.add(makeDesc(item.read(), wr, true, cfg));
                }
                pack.add(str("length"));
                pack.add(makeDesc(Builtins.size(c.items.len), wr, false, false));
                if (c.match_index) |idx| {
                    pack.add(str("index"));
                    pack.add(makeDesc(Builtins.size(idx), wr, true, cfg));
                    pack.add(str("input"));
                    pack.add(makeDesc(if (c.match_input) |iv| iv.read() else .undef, wr, true, cfg));
                    pack.add(str("groups"));
                    pack.add(makeDesc(if (c.match_groups) |gv| gv.read() else .undef, wr, true, cfg));
                }
            },
            .regexp => if (comptime feat.regex) {
                pack.add(str("lastIndex"));
                pack.add(makeDesc(num(c.regex.?.last_index), true, false, false));
            },
            .bytes => if (comptime feat.binary) {
                for (c.bytes.?.slice(), 0..) |b, i| {
                    pack.add(Objects.indexKey(i));
                    pack.add(makeDesc(num(@floatFromInt(b)), true, true, true));
                }
            },
            .typed_array => if (comptime feat.binary) {
                const ta = c.typed_array.?;
                for (0..ta.len) |i| {
                    const val = if (BigIntTypedArray.isBigIntKind(ta.elem_kind)) BigIntTypedArray.readElemV(ta, i) else num(ta.getElem(i));
                    pack.add(Objects.indexKey(i));
                    pack.add(makeDesc(val, true, true, true));
                }
            },
            else => {},
        }
        return Collection.make(false, pack.values.items);
    }

    fn findDisposeMethod(c: *Collection, is_async: bool) ?Callable {
        if (comptime !feat.symbol) return null;
        if (is_async) {
            if (c.lookupSymbol(SymbolRuntime.ASYNC_DISPOSE_ID)) |slot| {
                if (slot.* != .undef and slot.* != .nil) {
                    return if (slot.* == .callable) slot.callable else null;
                }
            }
        }
        if (c.lookupSymbol(SymbolRuntime.DISPOSE_ID)) |slot| {
            return if (slot.* == .callable) slot.callable else null;
        }
        return null;
    }

    fn checkDisposable(val: V, is_async: bool) V {
        if (val == .nil or val == .undef) return val;
        if (val == .collection and val.collection.kind == .object) {
            if (findDisposeMethod(val.collection, is_async) != null) return val;
        }
        val.drop();
        return Flow.throwError("TypeError", "Object is not disposable");
    }

    fn disposeSync(val: V) void {
        if (val == .nil or val == .undef) return;
        if (val == .collection and val.collection.kind == .object) {
            if (findDisposeMethod(val.collection, false)) |cb| {
                cb.callWithReceiver(val, &.{}).drop();
            }
        }
    }

    fn disposeAsync(val: V) V {
        if (comptime !feat.async_rt) unreachable;
        if (val == .nil or val == .undef) return PromiseBuiltin.resolveValue(.undef);
        if (val == .collection and val.collection.kind == .object) {
            if (findDisposeMethod(val.collection, true)) |cb| {
                const r = cb.callWithReceiver(val, &.{});
                if (pending != null) {
                    r.drop();
                    const p = Collection.makePromise();
                    PromiseBuiltin.rejectPromise(p.collection, Flow.caught());
                    return p;
                }
                return PromiseBuiltin.resolveValue(r);
            }
        }
        return PromiseBuiltin.resolveValue(.undef);
    }

    fn combineSuppressed(disp_err: V, prior_err: V) V {
        const value = Collection.make(false, &.{
            str("name"),       str("SuppressedError"),
            str("message"),    str("An error was suppressed during disposal."),
            str("error"),      disp_err,
            str("suppressed"), prior_err,
        });
        value.collection.is_error = true;
        CallStack.attach(value.collection);
        return value;
    }

    fn objectCall(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v == .undef or v == .nil) return Collection.make(false, &.{});
        if (v == .collection or v == .callable) return v.read();
        return Collection.make(false, &.{});
    }
};

const RegexEscape = struct {
    const hex = "0123456789abcdef";

    fn appendHex(out: *std.ArrayList(u8), c: u21) void {
        if (c < 0x100) {
            out.appendSlice(allocator, &.{ '\\', 'x', hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory");
        } else {
            out.appendSlice(allocator, &.{ '\\', 'u', hex[(c >> 12) & 0xF], hex[(c >> 8) & 0xF], hex[(c >> 4) & 0xF], hex[c & 0xF] }) catch @panic("out of memory");
        }
    }
    fn escapeChar(out: *std.ArrayList(u8), cp: u21, slice: []const u8, is_first: bool) void {
        if (is_first and ((cp >= '0' and cp <= '9') or (cp >= 'A' and cp <= 'Z') or (cp >= 'a' and cp <= 'z'))) return appendHex(out, cp);
        switch (cp) {
            '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/' => out.appendSlice(allocator, &.{ '\\', @as(u8, @intCast(cp)) }) catch @panic("out of memory"),
            0x09...0x0D => out.appendSlice(allocator, &.{ '\\', "tnvfr"[@as(usize, cp - 0x09)] }) catch @panic("out of memory"),
            ',', '-', '=', '<', '>', '#', '&', '!', '%', ':', ';', '@', '~', '\'', '`', '"', 0x0020, 0x00A0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF => appendHex(out, cp),
            else => out.appendSlice(allocator, slice) catch @panic("out of memory"),
        }
    }
    fn escape(args: []const V) V {
        defer Builtins.release(args);
        const v = Builtins.arg(args, 0);
        if (v != .str) return Flow.throwError("TypeError", "RegExp.escape requires a string argument");
        const bytes = v.str.bytes;
        if (bytes.len == 0) return str("");
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        var pos: usize = 0;
        while (pos < bytes.len) {
            const seq_len = std.unicode.utf8ByteSequenceLength(bytes[pos]) catch fail("invalid UTF-8");
            if (pos + seq_len > bytes.len) fail("invalid UTF-8");
            const slice = bytes[pos .. pos + seq_len];
            const cp = std.unicode.utf8Decode(slice) catch fail("invalid UTF-8");
            escapeChar(&out, cp, slice, pos == 0);
            pos += seq_len;
        }
        return String.adopt(out.toOwnedSlice(allocator) catch @panic("out of memory"));
    }
};
