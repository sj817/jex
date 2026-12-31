pub fn read(comptime rel: []const u8) []const u8 {
    return @embedFile(rel);
}
