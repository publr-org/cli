//! This computer's name as its person knows it, for the devices it signs in as ("AI tools on
//! Dawid's MacBook Pro"): on macOS the Computer Name from Sharing settings, else the host
//! name without `.local`. A host name can be an address (a Mac on a network that names it
//! so); then "this computer".
const std = @import("std");
const builtin = @import("builtin");

pub const name_len_max: u32 = 48;

pub fn name(io: std.Io, arena: std.mem.Allocator) []const u8 {
    if (builtin.os.tag == .macos) {
        if (std.process.run(arena, io, .{
            .argv = &.{ "/usr/sbin/scutil", "--get", "ComputerName" },
        })) |result| {
            const given = std.mem.trim(u8, result.stdout, " \r\n\t");

            if (result.term == .exited and result.term.exited == 0 and given.len > 0) {
                return given[0..@min(given.len, name_len_max)];
            }
        } else |_| {}
    }

    var buffer: [std.posix.HOST_NAME_MAX]u8 = undefined;
    const host = std.posix.gethostname(&buffer) catch return "this computer";

    return of_host(arena, host);
}

fn of_host(arena: std.mem.Allocator, host: []const u8) []const u8 {
    const bare = if (std.mem.endsWith(u8, host, ".local")) host[0 .. host.len - ".local".len] else host;

    if (bare.len == 0 or std.mem.indexOfNone(u8, bare, "0123456789.:") == null) {
        return "this computer";
    }

    return arena.dupe(u8, bare[0..@min(bare.len, name_len_max)]) catch "this computer";
}

test "a host name that is an address names no computer" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings("this computer", of_host(arena, "192.168.0.135"));
    try std.testing.expectEqualStrings("studio", of_host(arena, "studio.local"));
}
