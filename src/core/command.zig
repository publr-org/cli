//! One `publr` per machine, and when there are two (an install.sh copy beside Publr Desktop's,
//! a Homebrew one), the newer wins what they share: the sign-in helper and the router are
//! replaced only by a command at least as new as the one that started them, and a config
//! written by a newer command is refused, not rewritten without what the newer one put there.

const std = @import("std");

/// `--version` answers within this many bytes.
const answer_bytes_max: u32 = 256;

/// The version of the `publr` at `path`, from its `--version` (`publr 0.3.5 (Publr Desktop)`);
/// null when it does not run or says something else.
pub fn version_of(io: std.Io, arena: std.mem.Allocator, path: []const u8) ?std.SemanticVersion {
    std.debug.assert(path.len > 0);

    const result = std.process.run(arena, io, .{
        .argv = &.{ path, "--version" },
    }) catch return null;

    return parse_answer(result.stdout[0..@min(result.stdout.len, answer_bytes_max)]);
}

fn parse_answer(answer: []const u8) ?std.SemanticVersion {
    var words = std.mem.tokenizeAny(u8, answer, " \n");

    if (!std.mem.eql(u8, words.next() orelse "", "publr")) {
        return null;
    }

    return std.SemanticVersion.parse(words.next() orelse "") catch null;
}

/// Whether `self_path` takes over a helper or router that `running` started. The same command
/// does when its binary was written since (`stale`: a rebuild, an update). Another command
/// does only when it is newer, or as new and the running one is stale; one whose binary is
/// gone (Desktop in the Trash) is always replaced. An older command leaves a newer one running.
pub fn replaces(
    io: std.Io,
    arena: std.mem.Allocator,
    self_path: []const u8,
    running: []const u8,
    stale: bool,
) bool {
    std.debug.assert(self_path.len > 0);

    if (same_file(io, arena, self_path, running)) {
        return stale;
    }

    const theirs = version_of(io, arena, running) orelse return true;
    const ours = version_of(io, arena, self_path) orelse return false;

    return switch (ours.order(theirs)) {
        .gt => true,
        .eq => stale,
        .lt => false,
    };
}

/// The oldest command the guide of the Publr at `publr` expects, from its `--version --json`
/// (`"command": "0.4.0"`); null when it does not say (an older Publr) or does not run.
pub fn expected_by(io: std.Io, arena: std.mem.Allocator, publr: []const u8) ?std.SemanticVersion {
    std.debug.assert(publr.len > 0);

    const result = std.process.run(arena, io, .{
        .argv = &.{ publr, "--version", "--json" },
    }) catch return null;

    if (result.term != .exited or result.term.exited != 0) {
        return null;
    }

    const Answer = struct {
        command: []const u8 = "",
    };
    const answer = std.json.parseFromSliceLeaky(Answer, arena, result.stdout, .{
        .ignore_unknown_fields = true,
    }) catch return null;

    return std.SemanticVersion.parse(answer.command) catch null;
}

/// The one line saying this command (`ours`) is older than the one a site's Publr expects,
/// with how to update it from where it came from (`origin`, `desktop.origin`); null when it
/// is not older.
pub fn older_note(
    arena: std.mem.Allocator,
    ours: []const u8,
    expected: std.SemanticVersion,
    origin: ?[]const u8,
) !?[]const u8 {
    const own = std.SemanticVersion.parse(ours) catch return null;

    if (own.order(expected) != .lt) {
        return null;
    }

    const update = if (origin) |from|
        if (std.mem.eql(u8, from, "Publr Desktop"))
            "update Publr Desktop"
        else if (std.mem.eql(u8, from, "Homebrew"))
            "brew upgrade publr"
        else
            "curl -fsSL https://publr.dev/install.sh | sh"
    else
        "curl -fsSL https://publr.dev/install.sh | sh";

    return try std.fmt.allocPrint(arena, "This site's Publr expects publr command {f} or later; " ++
        "this one is {s}. Update it: {s}", .{ expected, ours, update });
}

/// Both paths name one file, links followed.
fn same_file(io: std.Io, arena: std.mem.Allocator, left: []const u8, right: []const u8) bool {
    const cwd = std.Io.Dir.cwd();
    const left_real = cwd.realPathFileAlloc(io, left, arena) catch return false;
    const right_real = cwd.realPathFileAlloc(io, right, arena) catch return false;

    return std.mem.eql(u8, left_real, right_real);
}

test "a version read from what --version prints" {
    const plain = parse_answer("publr 0.3.4\n").?;
    try std.testing.expectEqual(@as(usize, 4), plain.patch);

    const told = parse_answer("publr 0.3.5 (Publr Desktop)\n").?;
    try std.testing.expectEqual(@as(usize, 5), told.patch);

    try std.testing.expect(parse_answer("Usage: publr [--db <path>]\n") == null);
    try std.testing.expect(parse_answer("") == null);
}

test "an older command than the site's Publr expects says so, in one line" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const expected = try std.SemanticVersion.parse("0.4.0");

    const older = (try older_note(arena, "0.3.4", expected, "Homebrew")).?;
    try std.testing.expectEqualStrings("This site's Publr expects publr command 0.4.0 or later; " ++
        "this one is 0.3.4. Update it: brew upgrade publr", older);

    const plain = (try older_note(arena, "0.3.9", expected, null)).?;
    try std.testing.expect(std.mem.endsWith(u8, plain, "curl -fsSL https://publr.dev/install.sh | sh"));

    try std.testing.expect(try older_note(arena, "0.4.0", expected, null) == null);
    try std.testing.expect(try older_note(arena, "0.5.1", expected, null) == null);
    try std.testing.expect(try older_note(arena, "not a version", expected, null) == null);
}

test "the newer command takes over the helper and router, never the older" {
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const io = std.testing.io;
    const scripts = [_][2][]const u8{
        .{ "old", "#!/bin/sh\necho 'publr 0.3.4 (install.sh)'\n" },
        .{ "new", "#!/bin/sh\necho 'publr 0.3.5 (Publr Desktop)'\n" },
        .{ "same", "#!/bin/sh\necho 'publr 0.3.4'\n" },
    };

    for (scripts) |script| {
        try scratch.dir.writeFile(io, .{
            .sub_path = script[0],
            .data = script[1],
            .flags = .{
                .permissions = .fromMode(0o755),
            },
        });
    }

    const root = try scratch.dir.realPathFileAlloc(io, ".", arena);
    const old = try std.fs.path.join(arena, &.{ root, "old" });
    const new = try std.fs.path.join(arena, &.{ root, "new" });
    const same = try std.fs.path.join(arena, &.{ root, "same" });
    const gone = try std.fs.path.join(arena, &.{ root, "gone" });

    // Another command: only a newer one takes over, or an as-new one from a stale one.
    try std.testing.expect(replaces(io, arena, new, old, false));
    try std.testing.expect(!replaces(io, arena, old, new, true));
    try std.testing.expect(!replaces(io, arena, same, old, false));
    try std.testing.expect(replaces(io, arena, same, old, true));
    // The same command: when rebuilt.
    try std.testing.expect(!replaces(io, arena, old, old, false));
    try std.testing.expect(replaces(io, arena, old, old, true));
    // The one that started it is gone (Desktop in the Trash).
    try std.testing.expect(replaces(io, arena, old, gone, true));
}
