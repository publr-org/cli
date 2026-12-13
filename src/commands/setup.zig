//! `publr setup <tool>`: adds Publr (`publr mcp`) to an agent's tool once, for every project,
//! in the tool's own way. Each window or session then works on the site its folder is, or
//! names a site. The entry names this command by its full path: apps started from the Dock
//! do not see the shell's PATH. Adding a tool is its person's one approval for every site on
//! this computer: the tools' device is made on each (`core.tool_device`), and on sites made
//! later as they start. `--remove` takes Publr out of the tool again; with no tool left, the
//! device is revoked on every site.
const std = @import("std");
const builtin = @import("builtin");
const core = @import("../core.zig");

const cursor_install = "cursor://anysphere.cursor-deeplink/mcp/install";
const config_bytes_max: u32 = 4096;
/// What opens a link in its app: Cursor's, here.
const opener: []const u8 = switch (builtin.os.tag) {
    .macos => "open",
    .linux => "xdg-open",
    else => "",
};

const usage =
    \\usage: publr setup cursor|claude|codex|vscode [--remove]
    \\       publr setup cloud
    \\
    \\Adds Publr to that tool for every project: open a project's folder there and ask. It
    \\works on every site on this computer with no approval asked, sites made later
    \\included; a self-hosted site or Cloud project asks once, in your browser.
    \\--remove takes Publr out of the tool; with no tool left, the sites here revoke it.
    \\cloud: AI tools approved once for every project of your Publr Cloud account.
    \\
;

pub const Tool = enum {
    cursor,
    claude,
    codex,
    vscode,
};

pub fn run(init: std.process.Init, out: *std.Io.Writer, args: []const []const u8) !u8 {
    std.debug.assert(args.len <= 128);

    // Asked of the person on the dashboard's own page, so `publr mcp` may start it for them.
    if (args.len == 1 and std.mem.eql(u8, args[0], "cloud")) {
        return cloud(init, out);
    }

    const removing = args.len == 2 and std.mem.eql(u8, args[1], "--remove");
    const tool = if (args.len == 1 or removing) std.meta.stringToEnum(Tool, args[0]) else null;
    const chosen = tool orelse {
        std.debug.print("{s}", .{usage});
        return 2;
    };

    // Connecting approves every site here: that is its person's to do, never an agent's.
    if (agent_running(init.environ_map)) |name| {
        std.debug.print("publr setup: {s} is running this; adding or removing an AI tool is " ++
            "your person's to do, in Publr Desktop's Settings › AI tools or their own " ++
            "terminal\n", .{name});
        return 1;
    }

    if (builtin.os.tag == .windows) {
        std.debug.print("publr setup: not on Windows yet; add the site from its Devices " ++
            "page\n", .{});
        return 1;
    }

    const arena = init.arena.allocator();
    const binary = try std.process.executablePathAlloc(init.io, arena);

    std.debug.assert(binary.len > 0);

    if (removing) {
        return remove(init, out, chosen);
    }

    const added = switch (chosen) {
        .cursor => try cursor(init, out, binary),
        .vscode => try vscode(init, out, binary),
        .claude, .codex => try command(init, out, try steps_for(arena, chosen, binary)),
    };

    if (added != 0) {
        return added;
    }

    var config = try core.Config.load(init.io, arena, init.environ_map);

    config.command = binary;

    const summary = core.tool_device.connect(&config, @tagName(chosen)) catch |err| {
        std.debug.print("publr setup: the sites on this computer could not be told: {t}\n", .{err});
        return 1;
    };

    try out.print("It works on every site on this computer ({d} now", .{summary.sites});

    if (summary.later > 0) {
        try out.print("; {d} more once they start with an admin", .{summary.later});
    }

    try out.writeAll("), sites made later included.\n");

    return 0;
}

/// `publr setup cloud`: the AI tools on this computer approved once for every Cloud
/// project, on the dashboard's approve page. `publr mcp` runs it the first time a tool
/// needs a Cloud project.
fn cloud(init: std.process.Init, out: *std.Io.Writer) !u8 {
    const given = init.environ_map.get(core.cloud_login.dashboard_variable) orelse "";
    const dashboard = if (given.len > 0)
        std.mem.trimEnd(u8, given, "/")
    else
        core.cloud_login.dashboard_default;

    core.cloud_tools.approve(init, out, dashboard) catch |err| {
        std.debug.print("publr setup cloud: {s}\n", .{switch (err) {
            error.Denied => "the approval was cancelled in the browser",
            error.Refused => "Publr Cloud did not take the approval; try again",
            else => @errorName(err),
        }});
        return 1;
    };

    try out.writeAll("AI tools on this computer now work on every project of your Publr " ++
        "Cloud account, projects made later included. Revoke it in the dashboard's account " ++
        "settings.\n");

    return 0;
}

/// Publr taken out of `tool`; with no tool left connected, the tools' device revoked on
/// every site here.
fn remove(init: std.process.Init, out: *std.Io.Writer, tool: Tool) !u8 {
    const arena = init.arena.allocator();
    const home = init.environ_map.get("HOME") orelse return error.NoHome;
    const removed = switch (tool) {
        .claude, .codex => spawn_ok(init, (try steps_for(arena, tool, "publr")).remove, .ignore),
        .cursor => try remove_entry(init, try std.fs.path.join(arena, &.{ home, ".cursor/mcp.json" }), "mcpServers"),
        .vscode => try remove_entry(init, try std.fs.path.join(arena, &.{
            home,
            "Library/Application Support/Code/User/mcp.json",
        }), "servers"),
    };

    if (!removed) {
        std.debug.print("publr setup: Publr could not be taken out of {t}; remove its " ++
            "\"publr\" entry in the tool's MCP settings\n", .{tool});
    }

    var config = try core.Config.load(init.io, arena, init.environ_map);
    const revoked = try core.tool_device.disconnect(&config, @tagName(tool));
    const title = core.tool_device.title(@tagName(tool));

    try out.print("Removed from {s}. {s} no longer works on the sites here (its device " ++
        "revoked on {d}).\n", .{ title, title, revoked });

    return if (removed) 0 else 1;
}

/// The `publr` entry taken out of a tool's JSON settings, under `key`. True when it is gone
/// (or was never there); false when the file cannot be read as JSON (VS Code allows comments).
fn remove_entry(init: std.process.Init, path: []const u8, key: []const u8) !bool {
    const arena = init.arena.allocator();
    const text = std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(64 << 20)) catch |err| {
        return switch (err) {
            error.FileNotFound => true,
            else => err,
        };
    };
    var parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{}) catch return false;

    if (parsed != .object) {
        return false;
    }

    const servers = parsed.object.getPtr(key) orelse return true;

    if (servers.* != .object or servers.object.fetchOrderedRemove("publr") == null) {
        return true;
    }

    const written = try std.json.Stringify.valueAlloc(arena, parsed, .{
        .whitespace = .indent_2,
    });

    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = path,
        .data = written,
    });

    return true;
}

/// The agent tool running this, by the variables agent tools set in the shells they run;
/// null when a person runs it. As `core/agent.zig` (item 7, not landed) reads them: once both
/// land, that one list.
fn agent_running(environ: *const std.process.Environ.Map) ?[]const u8 {
    const markers = [_]struct { []const u8, []const u8 }{
        .{ "CLAUDECODE", "Claude Code" },
        .{ "CURSOR_AGENT", "Cursor" },
        .{ "CODEX_THREAD_ID", "Codex" },
        .{ "GEMINI_CLI", "Gemini CLI" },
        .{ "AI_AGENT", "An AI agent" },
    };

    for (markers) |marker| {
        const value = std.mem.trim(u8, environ.get(marker[0]) orelse continue, " ");

        if (value.len > 0 and !std.mem.eql(u8, value, "0") and !std.ascii.eqlIgnoreCase(value, "false")) {
            return marker[1];
        }
    }

    return null;
}

/// The tool's own commands that add `<binary> mcp` to it, after taking any older entry away.
pub fn steps_for(arena: std.mem.Allocator, tool: Tool, binary: []const u8) !Steps {
    std.debug.assert(binary.len > 0);
    std.debug.assert(tool != .cursor and tool != .vscode);

    return switch (tool) {
        .cursor, .vscode => unreachable,
        .claude => .{
            .remove = &.{ "claude", "mcp", "remove", "--scope", "user", "publr" },
            .add = try arena.dupe([]const u8, &.{ "claude", "mcp", "add", "--scope", "user", "publr", "--", binary, "mcp", "--tool", "claude" }),
            .done = "Added to Claude Code for every folder, as publr. Start claude in a " ++
                "project's folder and ask.",
        },
        .codex => .{
            .remove = &.{ "codex", "mcp", "remove", "publr" },
            .add = try arena.dupe([]const u8, &.{ "codex", "mcp", "add", "publr", "--", binary, "mcp", "--tool", "codex" }),
            .done = "Added to Codex for every project, as publr. Start codex in a " ++
                "project's folder and ask.",
        },
    };
}

/// Cursor's own install link, so Cursor asks the person: the folder of each window is
/// passed as `--folder`.
fn cursor(init: std.process.Init, out: *std.Io.Writer, binary: []const u8) !u8 {
    std.debug.assert(binary.len > 0);

    const link = try cursor_link(init.arena.allocator(), binary);

    if (!spawn_ok(init, &.{ opener, link }, .ignore)) {
        try out.print("Could not open Cursor. Add this to ~/.cursor/mcp.json under " ++
            "\"mcpServers\":\n\"publr\": {s}\n", .{try config_of(init.arena.allocator(), binary)});
        return 1;
    }

    try out.writeAll("Cursor asks to install publr: choose Install. Then open a project's " ++
        "folder in Cursor and ask.\n");

    return 0;
}

/// VS Code's own `--add-mcp`, for every folder: each window's folder passed as `--folder`.
/// `code` on the PATH, else the one inside the app.
fn vscode(init: std.process.Init, out: *std.Io.Writer, binary: []const u8) !u8 {
    std.debug.assert(binary.len > 0);

    const arena = init.arena.allocator();
    const definition = try std.json.Stringify.valueAlloc(arena, .{
        .name = "publr",
        .type = "stdio",
        .command = binary,
        .args = .{ "mcp", "--folder", "${workspaceFolder}", "--tool", "vscode" },
    }, .{});
    const in_app = "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code";

    for ([_][]const u8{ "code", in_app }) |code| {
        if (spawn_ok(init, &.{ code, "--add-mcp", definition }, .ignore)) {
            try out.writeAll("Added to VS Code for every folder, as publr. Open a project's " ++
                "folder in VS Code and ask in its chat, in Agent mode.\n");
            return 0;
        }
    }

    std.debug.print("publr setup: VS Code's `code --add-mcp` failed; is VS Code installed?\n", .{});

    return 1;
}

pub fn cursor_link(arena: std.mem.Allocator, binary: []const u8) ![]const u8 {
    std.debug.assert(binary.len > 0);

    const config = try config_of(arena, binary);
    const encoder = std.base64.standard.Encoder;
    const encoded = try arena.alloc(u8, encoder.calcSize(config.len));
    var link: std.Io.Writer.Allocating = .init(arena);

    _ = encoder.encode(encoded, config);
    try link.writer.print("{s}?name=publr&config=", .{cursor_install});

    for (encoded) |character| {
        switch (character) {
            '+' => try link.writer.writeAll("%2B"),
            '/' => try link.writer.writeAll("%2F"),
            '=' => try link.writer.writeAll("%3D"),
            else => try link.writer.writeByte(character),
        }
    }

    return link.written();
}

fn config_of(arena: std.mem.Allocator, binary: []const u8) ![]const u8 {
    std.debug.assert(binary.len > 0);

    const config = try std.json.Stringify.valueAlloc(arena, .{
        .command = binary,
        .args = .{ "mcp", "--folder", "${workspaceFolder}", "--tool", "cursor" },
    }, .{});

    std.debug.assert(config.len <= config_bytes_max);

    return config;
}

pub const Steps = struct {
    remove: []const []const u8,
    add: []const []const u8,
    done: []const u8,
};

/// The tool's own `mcp add`, after its `mcp remove`, so running it again points the entry at
/// this binary and changes nothing else.
fn command(init: std.process.Init, out: *std.Io.Writer, steps: Steps) !u8 {
    std.debug.assert(steps.add.len > 0);
    std.debug.assert(steps.remove.len > 0);

    _ = spawn_ok(init, steps.remove, .ignore);

    if (!spawn_ok(init, steps.add, .inherit)) {
        std.debug.print("publr setup: `{s} mcp add` failed; is {s} installed?\n", .{
            steps.add[0],
            steps.add[0],
        });
        return 1;
    }

    try out.print("{s}\n", .{steps.done});

    return 0;
}

fn spawn_ok(
    init: std.process.Init,
    argv: []const []const u8,
    output: std.process.SpawnOptions.StdIo,
) bool {
    std.debug.assert(argv.len > 0);

    if (argv[0].len == 0) {
        return false;
    }

    var child = std.process.spawn(init.io, .{
        .argv = argv,
        .stdout = output,
        .stderr = output,
    }) catch return false;
    const term = child.wait(init.io) catch return false;

    return term == .exited and term.exited == 0;
}

test "Cursor's link carries the binary and passes each window's folder" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const link = try cursor_link(arena, "/Users/ada/.local/bin/publr");
    const at = std.mem.indexOf(u8, link, "config=").? + "config=".len;
    const decoder = std.base64.standard.Decoder;
    var encoded: std.ArrayList(u8) = .empty;
    var index: u32 = @intCast(at);

    while (index < link.len) : (index += 1) {
        if (link[index] == '%') {
            const byte = try std.fmt.parseInt(u8, link[index + 1 .. index + 3], 16);

            try encoded.append(arena, byte);
            index += 2;
        } else {
            try encoded.append(arena, link[index]);
        }
    }

    const decoded = try arena.alloc(u8, try decoder.calcSizeForSlice(encoded.items));

    try decoder.decode(decoded, encoded.items);
    try std.testing.expect(std.mem.startsWith(u8, link, cursor_install ++ "?name=publr&"));
    try std.testing.expect(std.mem.indexOf(u8, decoded, "/Users/ada/.local/bin/publr") != null);
    try std.testing.expect(std.mem.indexOf(u8, decoded, "${workspaceFolder}") != null);
}

test "Claude Code and Codex are given this command's `mcp`" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const claude = try steps_for(arena_state.allocator(), .claude, "/opt/publr");
    const codex = try steps_for(arena_state.allocator(), .codex, "/opt/publr");

    try std.testing.expectEqualStrings("/opt/publr", claude.add[claude.add.len - 4]);
    try std.testing.expectEqualStrings("mcp", claude.add[claude.add.len - 3]);
    try std.testing.expectEqualStrings("claude", claude.add[claude.add.len - 1]);
    try std.testing.expectEqualStrings("remove", claude.remove[2]);
    try std.testing.expectEqualStrings("/opt/publr", codex.add[codex.add.len - 4]);
}
