//! The build-on-publr skill this command carries (`skills/build-on-publr/`), written into a
//! folder where agents that load skills find it. Every site's folder gets it when the site
//! starts, so an agent opened there has it, kept up to date with this command.
const std = @import("std");
const Config = @import("config.zig").Config;

pub const name = "build-on-publr";

/// The shared Agent Skills folder (Codex, Cursor, Pi and others read it) and Claude Code's,
/// which reads only its own.
pub const dirs_default = [_][]const u8{
    ".agents/skills/" ++ name,
    ".claude/skills/" ++ name,
};

pub const files = [_]struct {
    path: []const u8,
    text: []const u8,
}{
    .{
        .path = "SKILL.md",
        .text = @embedFile("skill"),
    },
    .{
        .path = "references/core-changes.md",
        .text = @embedFile("skill_core_changes"),
    },
};

/// The skill's files in `dir`, a path from the working folder or absolute.
pub fn write(io: std.Io, dir: []const u8) !void {
    std.debug.assert(dir.len > 0);
    std.debug.assert(files.len > 0);

    const cwd = std.Io.Dir.cwd();

    try cwd.createDirPath(io, dir);

    var root = try cwd.openDir(io, dir, .{});
    defer root.close(io);

    for (files) |file| {
        if (std.fs.path.dirname(file.path)) |sub| {
            try root.createDirPath(io, sub);
        }

        try root.writeFile(io, .{
            .sub_path = file.path,
            .data = file.text,
        });
    }
}

/// The pointer every AI tool on this computer gets (`plugin/skills/build-on-publr/`): the
/// same name and description, and the way to the full skill and guide through the command,
/// so it never goes out of date. A site folder's own full copy wins where there is one.
pub const pointer = @embedFile("skill_pointer");

/// Where each AI tool reads its person's own skills, under the home folder: Claude Code's,
/// the shared Agent Skills folder (Codex), Cursor's, VS Code's (GitHub Copilot's), Gemini
/// CLI's (geminicli.com/docs/cli/skills) and Antigravity's, which its app, IDE and CLI all
/// read (antigravity.google/docs/skills).
pub const tools = [_]struct {
    name: []const u8,
    dir: []const u8,
}{
    .{
        .name = "claude",
        .dir = ".claude/skills/" ++ name,
    },
    .{
        .name = "codex",
        .dir = ".agents/skills/" ++ name,
    },
    .{
        .name = "cursor",
        .dir = ".cursor/skills/" ++ name,
    },
    .{
        .name = "vscode",
        .dir = ".copilot/skills/" ++ name,
    },
    .{
        .name = "gemini",
        .dir = ".gemini/skills/" ++ name,
    },
    .{
        .name = "antigravity",
        .dir = ".gemini/config/skills/" ++ name,
    },
};

/// The skill's folder for `tool` under `home`; null for a tool not listed.
pub fn tool_dir(arena: std.mem.Allocator, home: []const u8, tool: []const u8) !?[]const u8 {
    std.debug.assert(home.len > 0);
    std.debug.assert(tool.len > 0);

    for (tools) |entry| {
        if (std.mem.eql(u8, entry.name, tool)) {
            return try std.fs.path.join(arena, &.{ home, entry.dir });
        }
    }

    return null;
}

/// The pointer written where `tool` reads its person's skills; false for a tool not listed.
pub fn add_to_tool(io: std.Io, arena: std.mem.Allocator, home: []const u8, tool: []const u8) !bool {
    const dir = try tool_dir(arena, home, tool) orelse return false;
    const cwd = std.Io.Dir.cwd();

    try cwd.createDirPath(io, dir);
    try cwd.writeFile(io, .{
        .sub_path = try std.fs.path.join(arena, &.{ dir, "SKILL.md" }),
        .data = pointer,
    });

    return true;
}

/// Whether `tool` has the skill under `home`.
pub fn in_tool(io: std.Io, arena: std.mem.Allocator, home: []const u8, tool: []const u8) bool {
    const dir = (tool_dir(arena, home, tool) catch return false) orelse return false;
    const file = std.fs.path.join(arena, &.{ dir, "SKILL.md" }) catch return false;

    std.Io.Dir.cwd().access(io, file, .{}) catch return false;

    return true;
}

/// The skill taken out of `tool` again (`publr setup <tool> --remove`).
pub fn remove_from_tool(io: std.Io, arena: std.mem.Allocator, home: []const u8, tool: []const u8) !void {
    const dir = try tool_dir(arena, home, tool) orelse return;

    try std.Io.Dir.cwd().deleteTree(io, dir);
}

/// Left in the command's folder (`Config.root`) once the AI tools on this computer were
/// offered Publr, by the command or by Publr Desktop's welcome: the person is asked once on
/// this computer, whatever they answered.
pub const offered_mark = "tools-offered";

/// Whether the AI tools here were offered Publr already.
pub fn offered(config: *const Config) bool {
    const mark = config.path(&.{offered_mark}) catch return false;

    std.Io.Dir.cwd().access(config.io, mark, .{}) catch return false;

    return true;
}

/// The AI tools here marked as offered Publr.
pub fn mark_offered(config: *const Config) !void {
    try std.Io.Dir.cwd().writeFile(config.io, .{
        .sub_path = try config.path(&.{offered_mark}),
        .data = "",
    });
}

/// The skill in each of `folder`'s default places.
pub fn write_into(io: std.Io, arena: std.mem.Allocator, folder: []const u8) !void {
    std.debug.assert(folder.len > 0);

    for (dirs_default) |dir| {
        try write(io, try std.fs.path.join(arena, &.{ folder, dir }));
    }
}

test "a folder gets the skill where Claude Code and the other agents read it" {
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const io = std.testing.io;
    const root = try scratch.dir.realPathFileAlloc(io, ".", arena);

    try write_into(io, arena, root);
    try write_into(io, arena, root);

    for (dirs_default) |dir| {
        const path = try std.fs.path.join(arena, &.{ dir, "SKILL.md" });
        const text = try scratch.dir.readFileAlloc(io, path, arena, .limited(1 << 20));

        try std.testing.expectEqualStrings(files[0].text, text);
    }
}

test "each AI tool gets the pointer where it reads its person's skills, and loses it again" {
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const io = std.testing.io;
    const home = try scratch.dir.realPathFileAlloc(io, ".", arena);

    for (tools) |tool| {
        try std.testing.expect(!in_tool(io, arena, home, tool.name));
        try std.testing.expect(try add_to_tool(io, arena, home, tool.name));
        try std.testing.expect(in_tool(io, arena, home, tool.name));

        const path = try std.fs.path.join(arena, &.{ tool.dir, "SKILL.md" });
        const text = try scratch.dir.readFileAlloc(io, path, arena, .limited(1 << 20));

        try std.testing.expectEqualStrings(pointer, text);
    }

    try remove_from_tool(io, arena, home, "cursor");
    try std.testing.expect(!in_tool(io, arena, home, "cursor"));
    try std.testing.expect(in_tool(io, arena, home, "claude"));
    try std.testing.expect(!try add_to_tool(io, arena, home, "copilot"));
    try std.testing.expect(std.mem.indexOf(u8, pointer, "name: " ++ name) != null);
}
