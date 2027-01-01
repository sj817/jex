// Unicode character property and ES2024 string property tables for \p{...} / \P{...}.
// @jex-zls:begin
const _zls = @import("../rt-zls-hub.zig");
const std = _zls.std;
const CharRange = _zls.CharRange;
const RegexSet = _zls.RegexSet;
var allocator: std.mem.Allocator = undefined;
// @jex-zls:end
pub const RegexProps = struct {
    const eq = std.mem.eql;

    fn appendScriptProp(prop: []const u8, out: *std.ArrayList(CharRange)) bool {
        const sc: []const CharRange = blk: {
            if (eq(u8, prop, "Latin") or eq(u8, prop, "Latn")) break :blk &.{
                .{ .lo = 'A', .hi = 'Z' },
                .{ .lo = 'a', .hi = 'z' },
                .{ .lo = 0x00C0, .hi = 0x00D6 },
                .{ .lo = 0x00D8, .hi = 0x00F6 },
                .{ .lo = 0x00F8, .hi = 0x024F },
            };

            if (eq(u8, prop, "Greek") or eq(u8, prop, "Grek"))
                break :blk &.{.{ .lo = 0x0370, .hi = 0x03FF }};

            if (eq(u8, prop, "Cyrillic") or eq(u8, prop, "Cyrl"))
                break :blk &.{.{ .lo = 0x0400, .hi = 0x052F }};

            if (eq(u8, prop, "Han") or eq(u8, prop, "Hani"))
                break :blk &.{.{ .lo = 0x4E00, .hi = 0x9FFF }};

            if (eq(u8, prop, "Hiragana") or eq(u8, prop, "Hira"))
                break :blk &.{.{ .lo = 0x3041, .hi = 0x3096 }};

            if (eq(u8, prop, "Katakana") or eq(u8, prop, "Kana"))
                break :blk &.{.{ .lo = 0x30A1, .hi = 0x30FA }};

            if (eq(u8, prop, "Hangul") or eq(u8, prop, "Hang"))
                break :blk &.{.{ .lo = 0xAC00, .hi = 0xD7A3 }};

            return false;
        };
        out.appendSlice(allocator, sc) catch @panic("out of memory");
        return true;
    }

    fn appendCoreProp(prop: []const u8) ?[]const CharRange {
        return if (eq(u8, prop, "Any"))
            &.{.{ .lo = 0x00, .hi = RegexSet.max_cp }}
        else if (eq(u8, prop, "ASCII"))
            &.{.{ .lo = 0x00, .hi = 0x7F }}
        else if (eq(u8, prop, "ASCII_Hex_Digit") or eq(u8, prop, "AHex") or eq(u8, prop, "Hex_Digit") or
            eq(u8, prop, "Hex"))
            &.{ .{ .lo = '0', .hi = '9' }, .{ .lo = 'A', .hi = 'F' }, .{ .lo = 'a', .hi = 'f' } }
        else if (eq(u8, prop, "White_Space") or eq(u8, prop, "space") or eq(u8, prop, "Z") or
            eq(u8, prop, "Separator"))
            &.{
                .{ .lo = 0x09, .hi = 0x0D },
                .{ .lo = 0x20, .hi = 0x20 },
                .{ .lo = 0xA0, .hi = 0xA0 },
                .{ .lo = 0x1680, .hi = 0x1680 },
                .{ .lo = 0x2000, .hi = 0x200A },
                .{ .lo = 0x2028, .hi = 0x2029 },
                .{ .lo = 0x202F, .hi = 0x202F },
                .{ .lo = 0x205F, .hi = 0x205F },
                .{ .lo = 0x3000, .hi = 0x3000 },
                .{ .lo = 0xFEFF, .hi = 0xFEFF },
            }
        else if (eq(u8, prop, "Lu") or eq(u8, prop, "Uppercase_Letter") or eq(u8, prop, "Uppercase") or
            eq(u8, prop, "Upper"))
            &.{ .{ .lo = 'A', .hi = 'Z' }, .{ .lo = 0x00C0, .hi = 0x00D6 }, .{ .lo = 0x00D8, .hi = 0x00DE } }
        else if (eq(u8, prop, "Ll") or eq(u8, prop, "Lowercase_Letter") or eq(u8, prop, "Lowercase") or
            eq(u8, prop, "Lower"))
            &.{ .{ .lo = 'a', .hi = 'z' }, .{ .lo = 0x00DF, .hi = 0x00F6 }, .{ .lo = 0x00F8, .hi = 0x00FF } }
        else if (eq(u8, prop, "N") or eq(u8, prop, "Number") or eq(u8, prop, "Nd") or
            eq(u8, prop, "Decimal_Number"))
            &.{.{ .lo = '0', .hi = '9' }}
        else
            null;
    }

    fn appendPunctProp(prop: []const u8) ?[]const CharRange {
        return if (eq(u8, prop, "P") or eq(u8, prop, "Punctuation"))
            &.{
                .{ .lo = 0x21, .hi = 0x23 },
                .{ .lo = 0x25, .hi = 0x2A },
                .{ .lo = 0x2C, .hi = 0x2F },
                .{ .lo = 0x3A, .hi = 0x3B },
                .{ .lo = 0x3F, .hi = 0x40 },
                .{ .lo = 0x5B, .hi = 0x5D },
                .{ .lo = 0x5F, .hi = 0x5F },
                .{ .lo = 0x7B, .hi = 0x7B },
                .{ .lo = 0x7D, .hi = 0x7D },
                .{ .lo = 0x2010, .hi = 0x2027 },
                .{ .lo = 0x3001, .hi = 0x3003 },
                .{ .lo = 0x3008, .hi = 0x3011 },
            }
        else if (eq(u8, prop, "M") or eq(u8, prop, "Mark") or eq(u8, prop, "Mn") or eq(u8, prop, "Mc") or
            eq(u8, prop, "Me"))
            &.{
                .{ .lo = 0x0300, .hi = 0x036F },
                .{ .lo = 0x1AB0, .hi = 0x1AFF },
                .{ .lo = 0x1DC0, .hi = 0x1DFF },
                .{ .lo = 0x20D0, .hi = 0x20FF },
                .{ .lo = 0xFE20, .hi = 0xFE2F },
            }
        else if (eq(u8, prop, "Cf") or eq(u8, prop, "Format"))
            &.{
                .{ .lo = 0x00AD, .hi = 0x00AD },
                .{ .lo = 0x0600, .hi = 0x0605 },
                .{ .lo = 0x061C, .hi = 0x061C },
                .{ .lo = 0x200B, .hi = 0x200F },
                .{ .lo = 0x202A, .hi = 0x202E },
                .{ .lo = 0x2060, .hi = 0x206F },
                .{ .lo = 0xFEFF, .hi = 0xFEFF },
            }
        else if (eq(u8, prop, "Pi") or eq(u8, prop, "Initial_Punctuation"))
            &.{
                .{ .lo = 0x00AB, .hi = 0x00AB },
                .{ .lo = 0x2018, .hi = 0x2018 },
                .{ .lo = 0x201B, .hi = 0x201C },
                .{ .lo = 0x201F, .hi = 0x201F },
                .{ .lo = 0x2039, .hi = 0x2039 },
            }
        else if (eq(u8, prop, "Ps") or eq(u8, prop, "Open_Punctuation"))
            &.{
                .{ .lo = '(', .hi = '(' },
                .{ .lo = '[', .hi = '[' },
                .{ .lo = '{', .hi = '{' },
                .{ .lo = 0x201A, .hi = 0x201A },
                .{ .lo = 0x201E, .hi = 0x201E },
                .{ .lo = 0x3008, .hi = 0x3008 },
                .{ .lo = 0x300A, .hi = 0x300A },
                .{ .lo = 0x300C, .hi = 0x300C },
                .{ .lo = 0x300E, .hi = 0x300E },
                .{ .lo = 0x3010, .hi = 0x3010 },
                .{ .lo = 0xFF08, .hi = 0xFF08 },
                .{ .lo = 0xFF3B, .hi = 0xFF3B },
                .{ .lo = 0xFF5B, .hi = 0xFF5B },
            }
        else if (eq(u8, prop, "Pe") or eq(u8, prop, "Close_Punctuation") or eq(u8, prop, "Pf") or
            eq(u8, prop, "Final_Punctuation"))
            &.{
                .{ .lo = ')', .hi = ')' },
                .{ .lo = ']', .hi = ']' },
                .{ .lo = '}', .hi = '}' },
                .{ .lo = 0x00BB, .hi = 0x00BB },
                .{ .lo = 0x2019, .hi = 0x2019 },
                .{ .lo = 0x201D, .hi = 0x201D },
                .{ .lo = 0x203A, .hi = 0x203A },
                .{ .lo = 0x3009, .hi = 0x3009 },
                .{ .lo = 0x300B, .hi = 0x300B },
                .{ .lo = 0x300D, .hi = 0x300D },
                .{ .lo = 0x300F, .hi = 0x300F },
                .{ .lo = 0x3011, .hi = 0x3011 },
                .{ .lo = 0xFF09, .hi = 0xFF09 },
                .{ .lo = 0xFF3D, .hi = 0xFF3D },
                .{ .lo = 0xFF5D, .hi = 0xFF5D },
            }
        else if (eq(u8, prop, "S") or eq(u8, prop, "Symbol"))
            &.{
                .{ .lo = '$', .hi = '$' },
                .{ .lo = '+', .hi = '+' },
                .{ .lo = '<', .hi = '>' },
                .{ .lo = '^', .hi = '^' },
                .{ .lo = '`', .hi = '`' },
                .{ .lo = '|', .hi = '|' },
                .{ .lo = '~', .hi = '~' },
                .{ .lo = 0x00A2, .hi = 0x00A6 },
                .{ .lo = 0x20A0, .hi = 0x20CF },
            }
        else if (eq(u8, prop, "Emoji"))
            &.{
                .{ .lo = 0x231A, .hi = 0x231B },
                .{ .lo = 0x2600, .hi = 0x27BF },
                .{ .lo = 0x1F300, .hi = 0x1FAFF },
            }
        else
            null;
    }

    fn appendIdProp(prop: []const u8, out: *std.ArrayList(CharRange)) bool {
        const id_start: []const CharRange = &.{
            .{ .lo = 'A', .hi = 'Z' },
            .{ .lo = 'a', .hi = 'z' },
            .{ .lo = 0x00AA, .hi = 0x00AA },
            .{ .lo = 0x00B5, .hi = 0x00B5 },
            .{ .lo = 0x00BA, .hi = 0x00BA },
            .{ .lo = 0x00C0, .hi = 0x00D6 },
            .{ .lo = 0x00D8, .hi = 0x00F6 },
            .{ .lo = 0x00F8, .hi = 0x02C1 },
            .{ .lo = 0x0370, .hi = 0x0377 },
            .{ .lo = 0x0386, .hi = 0x03FF },
            .{ .lo = 0x0400, .hi = 0x052F },
            .{ .lo = 0x3041, .hi = 0x3096 },
            .{ .lo = 0x30A1, .hi = 0x30FA },
            .{ .lo = 0x4E00, .hi = 0x9FFF },
            .{ .lo = 0xAC00, .hi = 0xD7A3 },
        };
        const id_extra: []const CharRange = &.{
            .{ .lo = '0', .hi = '9' },
            .{ .lo = '_', .hi = '_' },
            .{ .lo = 0x0300, .hi = 0x036F },
            .{ .lo = 0x200C, .hi = 0x200D },
        };
        if (eq(u8, prop, "L") or eq(u8, prop, "Letter") or eq(u8, prop, "Alphabetic") or
            eq(u8, prop, "Alpha") or eq(u8, prop, "ID_Start") or eq(u8, prop, "IDS") or
            eq(u8, prop, "XID_Start"))
        {
            out.appendSlice(allocator, id_start) catch @panic("out of memory");
            return true;
        }
        if (eq(u8, prop, "ID_Continue") or eq(u8, prop, "IDC") or eq(u8, prop, "XID_Continue")) {
            out.appendSlice(allocator, id_start) catch @panic("out of memory");
            out.appendSlice(allocator, id_extra) catch @panic("out of memory");
            return true;
        }
        return false;
    }

    fn appendPropRanges(name: []const u8, out: *std.ArrayList(CharRange)) bool {
        for ([_][]const u8{ "sc=", "Script=", "scx=", "Script_Extensions=" }) |pfx| {
            if (std.mem.startsWith(u8, name, pfx)) {
                return appendScriptProp(name[pfx.len..], out);
            }
        }

        const prop = if (std.mem.startsWith(u8, name, "gc="))
            name[3..]
        else if (std.mem.startsWith(u8, name, "General_Category="))
            name[17..]
        else
            name;
        if (appendCoreProp(prop) orelse appendPunctProp(prop)) |slices| {
            out.appendSlice(allocator, slices) catch @panic("out of memory");
            return true;
        }
        return appendIdProp(prop, out);
    }

    fn appendStringProp(name: []const u8, out: *RegexSet.ClassSet, ignore_case: bool) bool {
        const is_keycap = eq(u8, name, "Emoji_Keycap_Sequence");
        const is_basic = eq(u8, name, "Basic_Emoji") or eq(u8, name, "RGI_Emoji");
        const is_other = eq(u8, name, "RGI_Emoji_Modifier_Sequence") or
            eq(u8, name, "RGI_Emoji_Flag_Sequence") or
            eq(u8, name, "RGI_Emoji_Tag_Sequence") or
            eq(u8, name, "RGI_Emoji_ZWJ_Sequence");

        if (!is_keycap and !is_basic and !is_other) return false;
        out.may_contain_strings = true;

        if (is_keycap or eq(u8, name, "RGI_Emoji")) {
            for ([_]u16{ '#', '*', '0', '1', '2', '3', '4', '5', '6', '7', '8', '9' }) |ch| {
                RegexSet.addStrUnique(&out.strings, &.{ ch, 0xFE0F, 0x20E3 }, ignore_case);
            }
        }

        if (is_basic) {
            const basic_emoji: []const CharRange = &.{
                .{ .lo = 0x231A, .hi = 0x231B },
                .{ .lo = 0x2600, .hi = 0x27BF },
                .{ .lo = 0x1F300, .hi = 0x1FAFF },
            };
            out.chars.appendSlice(allocator, basic_emoji) catch @panic("out of memory");
            RegexSet.addStrUnique(&out.strings, &.{ 0x2764, 0xFE0F }, ignore_case);
            RegexSet.normalizeRanges(&out.chars);
        }

        return true;
    }
};
