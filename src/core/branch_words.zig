//! Which branch a command is about, from its words: `--env <name>` given after the command as
//! well as before it, and `merge status`, whose answer is in the branch it names.

const std = @import("std");

const env_flag = "--env";
const branch_flag = "--branch";

/// The site's Publr's own leading flags that take a value (`--as <who>`).
pub fn publr_valued(flag: []const u8) bool {
    const valued = [_][]const u8{ "--as", "--api", "--device", "--session" };

    for (valued) |name| {
        if (std.mem.eql(u8, name, flag)) {
            return true;
        }
    }

    return false;
}

/// `words` from the command on, past the site's Publr's own leading flags (`--as-admin`).
pub fn command_of(words: []const []const u8) []const []const u8 {
    var index: u32 = 0;

    while (index < words.len and std.mem.startsWith(u8, words[index], "--")) {
        index += if (publr_valued(words[index])) 2 else 1;
    }

    return words[@min(index, words.len)..];
}

pub const Given = struct {
    /// The words without it.
    words: []const []const u8,
    env: []const u8,
};

/// The `--env <name>` given among the words after the command; null for none, for one with no
/// name after it, and for one past `--`, which is not this command's to read.
pub fn env_after(arena: std.mem.Allocator, words: []const []const u8) !?Given {
    const command = command_of(words);

    if (command.len < 3) {
        return null;
    }

    const start = words.len - command.len;

    for (words[start + 1 .. words.len - 1], start + 1..) |word, at| {
        if (std.mem.eql(u8, word, "--")) {
            return null;
        }

        if (!std.mem.eql(u8, word, env_flag)) {
            continue;
        }

        const name = words[at + 1];

        if (name.len == 0 or name[0] == '-') {
            return null;
        }

        return .{
            .words = try std.mem.concat(arena, []const u8, &.{ words[0..at], words[at + 2 ..] }),
            .env = name,
        };
    }

    return null;
}

/// Whether a command's `--help` lists an `--env` of its own among its fields: given after
/// the command, it is that one.
pub fn own_env(help: []const u8) bool {
    return std.mem.indexOf(u8, help, "\n  " ++ env_flag ++ " ") != null;
}

pub const Status = struct {
    words: []const []const u8,
    env: []const u8,
};

/// `merge status` sent where its answer is: the branch `--branch` names, else the one it is
/// sent to (`env`), else `linked`, the branch a clone pushes to. Null for any other command,
/// and when nothing names a branch.
pub fn status_of(
    arena: std.mem.Allocator,
    words: []const []const u8,
    env: ?[]const u8,
    linked: ?[]const u8,
) !?Status {
    const command = command_of(words);

    if (command.len < 2 or !std.mem.eql(u8, command[0], "merge") or
        !std.mem.eql(u8, command[1], "status"))
    {
        return null;
    }

    for (command[2..], 3..) |word, next| {
        if (std.mem.eql(u8, word, "--help")) {
            return null;
        }

        if (std.mem.eql(u8, word, branch_flag)) {
            return if (next < command.len) .{
                .words = words,
                .env = env orelse command[next],
            } else null;
        }
    }

    const branch = env orelse linked orelse return null;

    return .{
        .words = try std.mem.concat(arena, []const u8, &.{ words, &.{ branch_flag, branch } }),
        .env = branch,
    };
}

test "--env after the command is taken, its own words left in order" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const after = (try env_after(arena, &.{
        "--as-admin", "record", "list", "--env", "menu", "--type", "post",
    })).?;

    try std.testing.expectEqualStrings("menu", after.env);
    try std.testing.expectEqualDeep(
        @as([]const []const u8, &.{ "--as-admin", "record", "list", "--type", "post" }),
        after.words,
    );
    try std.testing.expectEqualStrings("menu", (try env_after(arena, &.{ "logs", "--env", "menu" })).?.env);

    // Not its to take: no name, another command's words, before the command.
    try std.testing.expect(try env_after(arena, &.{ "logs", "shop", "--env" }) == null);
    try std.testing.expect(try env_after(arena, &.{ "logs", "--env", "--json" }) == null);
    try std.testing.expect(try env_after(arena, &.{ "test", "--", "--env", "menu" }) == null);
    try std.testing.expect(try env_after(arena, &.{ "record", "list", "--type", "post" }) == null);
}

test "a command with an --env of its own keeps it" {
    try std.testing.expect(own_env("Fields:\n\n  --env  text\n      Where it runs\n"));
    try std.testing.expect(!own_env("Runs in the copy merged into (`publr --env <it>`).\n\n" ++
        "Fields:\n\n  --environment  text\n"));
}

test "merge status is asked of the branch it names" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const named = &[_][]const u8{ "merge", "status", "--branch", "menu", "--wait", "60" };
    const bare = &[_][]const u8{ "--as-admin", "merge", "status" };

    const by_name = (try status_of(arena, named, null, null)).?;

    try std.testing.expectEqualStrings("menu", by_name.env);
    try std.testing.expectEqual(named.len, by_name.words.len);

    const by_env = (try status_of(arena, bare, "menu", "work-abc234")).?;

    try std.testing.expectEqualStrings("menu", by_env.env);
    try std.testing.expectEqualStrings("menu", by_env.words[4]);
    try std.testing.expectEqualStrings("work-abc234", (try status_of(arena, bare, null, "work-abc234")).?.env);
    try std.testing.expect(try status_of(arena, bare, null, null) == null);
    try std.testing.expect(try status_of(arena, &.{ "merge", "review" }, "menu", null) == null);
    try std.testing.expect(try status_of(arena, &.{ "merge", "status", "--help" }, null, "menu") == null);
}
