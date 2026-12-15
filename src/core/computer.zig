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

/// This computer's account as an email nobody receives mail at, `dawid@studio.local` (its
/// login at the computer's name): a new
/// site's first admin when the person has given no account of their own (no Cloud sign-in,
/// no `config admin`), so it opens signed in; the account they give later replaces it.
pub fn email(io: std.Io, arena: std.mem.Allocator, environ: *const std.process.Environ.Map) []const u8 {
    const login = environ.get("USER") orelse environ.get("LOGNAME") orelse "admin";

    return email_of(arena, login, name(io, arena));
}

fn email_of(arena: std.mem.Allocator, login: []const u8, host: []const u8) []const u8 {
    const bare = if (std.mem.endsWith(u8, host, ".local")) host[0 .. host.len - ".local".len] else host;
    const local = label(arena, login, "admin");
    const domain = if (std.mem.indexOfNone(u8, bare, "0123456789.:") == null) "computer" else label(arena, bare, "computer");

    return std.fmt.allocPrint(arena, "{s}@{s}.local", .{ local, domain }) catch "admin@computer.local";
}

/// `words` as one lowercase label of letters, digits and hyphens, at most 32; `fallback`
/// when nothing is left.
fn label(arena: std.mem.Allocator, words: []const u8, fallback: []const u8) []const u8 {
    const label_len_max: usize = 32;
    var out = arena.alloc(u8, @min(words.len, label_len_max)) catch return fallback;
    var len: usize = 0;

    for (words) |c| {
        if (len == out.len) break;

        const lower = std.ascii.toLower(c);

        if (std.ascii.isAlphanumeric(lower)) {
            out[len] = lower;
            len += 1;
        } else if (len > 0 and out[len - 1] != '-') {
            out[len] = '-';
            len += 1;
        }
    }

    const trimmed = std.mem.trim(u8, out[0..len], "-");

    return if (trimmed.len > 0) trimmed else fallback;
}

test "this computer's account as an email" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings("dawid@studio.local", email_of(arena, "dawid", "studio.local"));
    try std.testing.expectEqualStrings("guest@dawids-macbook-pro.local", email_of(arena, "Guest", "Dawids-MacBook-Pro.local"));
    try std.testing.expectEqualStrings("admin@computer.local", email_of(arena, "", "192.168.0.2"));
}
