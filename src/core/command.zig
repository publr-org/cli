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
