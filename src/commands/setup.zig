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
    \\usage: publr setup cursor|claude|codex|vscode|gemini|antigravity [--remove]
    \\       publr setup cloud
    \\
    \\Adds Publr to that tool for every project: its build-on-publr skill, so it knows how
    \\to build with Publr, and `publr mcp`. Open a project's folder there and ask. It
    \\works on every site on this computer with no approval asked, sites made later
    \\included; a self-hosted site or Cloud project asks once, in your browser.
    \\--remove takes Publr and its skill out of the tool; with no tool left, the sites
    \\here revoke it.
    \\cloud: AI tools approved once for every project of your Publr Cloud account.
    \\
;

pub const Tool = enum {
    cursor,
    claude,
    codex,
    vscode,
    gemini,
    antigravity,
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

    return connect(init, out, chosen, binary);
}

/// Publr added to `chosen`, saying each step: `publr setup <tool>`.
fn connect(init: std.process.Init, out: *std.Io.Writer, chosen: Tool, binary: []const u8) !u8 {
    std.debug.assert(binary.len > 0);

    const added = try add(init, out, chosen, binary, .inherit) orelse return 1;

    try out.writeAll("It works on every site on this computer ");
    try sites_line(out, added);
    try out.writeAll(", sites made later included.\n");

    return 0;
}

/// How many sites a tool works on, in brackets: those now, those once they start with an
/// admin, and those skipped because their Publr cannot make its device.
fn sites_line(out: *std.Io.Writer, summary: core.tool_device.Summary) !void {
    try out.print("({d} now", .{summary.sites});

    if (summary.later > 0) {
        try out.print("; {d} more once {s} with an admin", .{
            summary.later,
            if (summary.later == 1) "it starts" else "they start",
        });
    }

    if (summary.skipped > 0) {
        try out.print("; {d} {s} skipped: {s} Publr is older or refuses its database", .{
            summary.skipped,
            if (summary.skipped == 1) "site" else "sites",
            if (summary.skipped == 1) "its" else "their",
        });
    }

    try out.writeAll(")");
}

/// Publr added to `chosen`: `publr mcp` in its settings, the build-on-publr skill where it
/// reads its person's skills, and its device on every site here. Each step said on `out`;
/// the tool's own command's output goes to `output`. Null when the tool could not take it
/// (said on stderr).
fn add(
    init: std.process.Init,
    out: *std.Io.Writer,
    chosen: Tool,
    binary: []const u8,
    output: std.process.SpawnOptions.StdIo,
) !?core.tool_device.Summary {
    std.debug.assert(binary.len > 0);

    const arena = init.arena.allocator();
    const added = switch (chosen) {
        .cursor => try cursor(init, out, binary),
        .vscode => try vscode(init, out, binary),
        .claude, .codex => try command(init, out, try steps_for(arena, chosen, binary), output),
        .gemini, .antigravity => try settings_entry(init, out, chosen, binary),
    };

    if (added != 0) {
        return null;
    }

    const home = init.environ_map.get("HOME") orelse return error.NoHome;

    if (core.skill.add_to_tool(init.io, arena, home, @tagName(chosen))) |_| {
        try out.print("{s} knows how to build with Publr: its {s} skill is in {s}.\n", .{
            core.tool_device.title(@tagName(chosen)),
            core.skill.name,
            (try core.skill.tool_dir(arena, home, @tagName(chosen))).?,
        });
    } else |err| {
        std.debug.print("publr setup: the {s} skill could not be written for {t}: {t}\n", .{
            core.skill.name,
            chosen,
            err,
        });
    }

    var config = try core.Config.load(init.io, arena, init.environ_map);

    config.command = binary;

    return core.tool_device.connect(&config, @tagName(chosen)) catch |err| {
        std.debug.print("publr setup: the sites on this computer could not be told: {t}\n", .{err});
        return null;
    };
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
        .gemini, .antigravity => try remove_entry(init, try std.fs.path.join(arena, &.{ home, settings_file(tool) }), "mcpServers"),
    };

    if (!removed) {
        std.debug.print("publr setup: Publr could not be taken out of {t}; remove its " ++
            "\"publr\" entry in the tool's MCP settings\n", .{tool});
    }

    core.skill.remove_from_tool(init.io, arena, home, @tagName(tool)) catch |err| {
        std.debug.print("publr setup: the {s} skill could not be taken out of {t}: {t}\n", .{
            core.skill.name,
            tool,
            err,
        });
    };

    var config = try core.Config.load(init.io, arena, init.environ_map);
    const revoked = try core.tool_device.disconnect(&config, @tagName(tool));
    const title = core.tool_device.title(@tagName(tool));

    try out.print("Removed from {s}. {s} no longer works on the sites here (its device " ++
        "revoked on {d}).\n", .{ title, title, revoked });

    return if (removed) 0 else 1;
}

/// The settings file, under the home folder, where the tool reads its MCP servers for every
/// project: Gemini CLI's user settings (geminicli.com/docs/tools/mcp-server) and the file
/// Antigravity's app, IDE and CLI share (antigravity.google/docs/mcp).
fn settings_file(tool: Tool) []const u8 {
    return switch (tool) {
        .gemini => ".gemini/settings.json",
        .antigravity => ".gemini/config/mcp_config.json",
        else => unreachable,
    };
}

/// The `publr` entry written under `mcpServers` in the tool's settings file, the rest of the
/// file kept; the folder of each session is the one the tool starts it in.
fn settings_entry(init: std.process.Init, out: *std.Io.Writer, tool: Tool, binary: []const u8) !u8 {
    std.debug.assert(binary.len > 0);

    const arena = init.arena.allocator();
    const home = init.environ_map.get("HOME") orelse return error.NoHome;
    const path = try std.fs.path.join(arena, &.{ home, settings_file(tool) });
    const entry = try std.json.Stringify.valueAlloc(arena, .{
        .command = binary,
        .args = .{ "mcp", "--tool", @tagName(tool) },
    }, .{});

    if (!try add_entry(init.io, arena, path, entry)) {
        std.debug.print("publr setup: {s} could not be read as JSON; add this to it under " ++
            "\"mcpServers\":\n\"publr\": {s}\n", .{ path, entry });
        return 1;
    }

    try out.print("Added to {s} for every project, as publr. Open a project's folder there " ++
        "and ask.\n", .{core.tool_device.title(@tagName(tool))});

    return 0;
}

/// `entry` (JSON) as the `publr` server under `mcpServers` in the JSON file at `path`, made
/// when missing; false when the file is not JSON.
fn add_entry(io: std.Io, arena: std.mem.Allocator, path: []const u8, entry: []const u8) !bool {
    const cwd = std.Io.Dir.cwd();
    const text = cwd.readFileAlloc(io, path, arena, .limited(64 << 20)) catch |err| switch (err) {
        error.FileNotFound => "{}",
        else => return err,
    };
    var parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{}) catch return false;

    if (parsed != .object) {
        return false;
    }

    const servers = try parsed.object.getOrPut(arena, "mcpServers");

    if (servers.found_existing and servers.value_ptr.* != .object) {
        return false;
    }

    if (!servers.found_existing) {
        servers.value_ptr.* = .{
            .object = .empty,
        };
    }

    try servers.value_ptr.object.put(arena, "publr", try std.json.parseFromSliceLeaky(std.json.Value, arena, entry, .{}));

    if (std.fs.path.dirname(path)) |dir| {
        try cwd.createDirPath(io, dir);
    }

    try cwd.writeFile(io, .{
        .sub_path = path,
        .data = try std.json.Stringify.valueAlloc(arena, parsed, .{
            .whitespace = .indent_2,
        }),
    });

    return true;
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
    std.debug.assert(tool == .claude or tool == .codex);

    return switch (tool) {
        .cursor, .vscode, .gemini, .antigravity => unreachable,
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
fn command(
    init: std.process.Init,
    out: *std.Io.Writer,
    steps: Steps,
    output: std.process.SpawnOptions.StdIo,
) !u8 {
    std.debug.assert(steps.add.len > 0);
    std.debug.assert(steps.remove.len > 0);

    _ = spawn_ok(init, steps.remove, .ignore);

    if (!spawn_ok(init, steps.add, output)) {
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

/// The commands a person starts with, on which the tools are offered: `new`, `init`, `ls`,
/// `start`, `open`.
pub fn offers_on(word: []const u8) bool {
    for ([_][]const u8{ "new", "init", "ls", "start", "open" }) |one| {
        if (std.mem.eql(u8, word, one)) {
            return true;
        }
    }

    return false;
}

/// Asked once on this computer, of a person at a terminal (never of an agent, a script or
/// Publr Desktop running the command): the AI tools found here without the build-on-publr
/// skill, in one list to tick, all ticked to start; each ticked one added as `publr setup
/// <tool>` adds it, and one summary said at the end. Publr Desktop's welcome offers the same
/// with Connect. Nothing found: nothing asked, and asked again once a tool is here. Never
/// fails the command it runs before.
pub fn offer(init: std.process.Init, config: *const core.Config, out: *std.Io.Writer) void {
    offer_tools(init, config, out) catch |err| {
        std.debug.print("publr: the AI tools here could not be offered Publr: {t}\n", .{err});
    };
}

fn offer_tools(init: std.process.Init, config: *const core.Config, out: *std.Io.Writer) !void {
    if (builtin.os.tag == .windows or core.agent.tool_of(init.environ_map) != null) {
        return;
    }

    const stdin = std.Io.File.stdin();
    const stderr = std.Io.File.stderr();

    if (!(stdin.isTty(init.io) catch false) or !(stderr.isTty(init.io) catch false)) {
        return;
    }

    if (core.skill.offered(config)) {
        return;
    }

    const arena = init.arena.allocator();
    const home = init.environ_map.get("HOME") orelse return;
    var offered: [tools.len]Tool = undefined;
    var titles: [tools.len][]const u8 = undefined;
    var ticked: [tools.len]bool = @splat(true);
    var count: u32 = 0;

    for (tools) |tool| {
        const has_skill = core.skill.in_tool(init.io, arena, home, @tagName(tool));

        if (found(init, arena, home, tool) and !has_skill) {
            offered[count] = tool;
            titles[count] = core.tool_device.title(@tagName(tool));
            count += 1;
        }
    }

    if (count == 0) {
        return;
    }

    // Marked before asking: a person who leaves halfway is not asked again.
    try core.skill.mark_offered(config);

    std.debug.print("Publr can be added to the AI tools on this computer: each then knows how " ++
        "to build with Publr\n(its build-on-publr skill) and works on every site here.\n\n", .{});

    core.tick_list.ask("Add Publr to:", titles[0..count], ticked[0..count]) catch {
        @memset(&ticked, false);
    };

    const binary = try std.process.executablePathAlloc(init.io, arena);
    var quiet: std.Io.Writer.Discarding = .init(&.{});
    var added: [tools.len][]const u8 = undefined;
    var added_count: u32 = 0;
    var failed: [tools.len]Tool = undefined;
    var failed_count: u32 = 0;
    var sites: core.tool_device.Summary = .{};
    var in_cursor = false;

    for (offered[0..count], ticked[0..count]) |tool, tick| {
        if (!tick) {
            continue;
        }

        std.debug.print("Adding Publr to {s}...\r", .{core.tool_device.title(@tagName(tool))});

        const summary = add(init, &quiet.writer, tool, binary, .ignore) catch |err| blk: {
            std.debug.print("\x1b[2Kpublr setup {t}: {t}\n", .{ tool, err });
            break :blk null;
        };

        std.debug.print("\x1b[2K", .{});

        if (summary) |one| {
            added[added_count] = core.tool_device.title(@tagName(tool));
            added_count += 1;
            sites = one;
            in_cursor = in_cursor or tool == .cursor;
        } else {
            failed[failed_count] = tool;
            failed_count += 1;
        }
    }

    try said(out, added[0..added_count], sites, in_cursor);

    for (failed[0..failed_count]) |tool| {
        try out.print("Publr could not be added to {s}; `publr setup {t}` says why.\n", .{
            core.tool_device.title(@tagName(tool)),
            tool,
        });
    }

    if (failed_count > 0) {
        try out.writeAll("\n");
    }
    try out.flush();
}

/// The offer's one closing summary: the tools Publr was added to and the sites they work on.
fn said(
    out: *std.Io.Writer,
    added: []const []const u8,
    sites: core.tool_device.Summary,
    in_cursor: bool,
) !void {
    if (added.len == 0) {
        try out.writeAll("Publr was added to no AI tool. Later: `publr setup <tool>`.\n\n");
        return;
    }

    try out.writeAll("Added Publr to ");

    for (added, 0..) |title, index| {
        if (index > 0) {
            try out.writeAll(if (index + 1 == added.len) " and " else ", ");
        }

        try out.writeAll(title);
    }

    try out.writeAll(": each knows how to build with Publr and works on every site on this " ++
        "computer ");
    try sites_line(out, sites);
    try out.writeAll(", sites made later included.\n");

    if (in_cursor) {
        try out.writeAll("Cursor asks to install publr in its own window: choose Install.\n");
    }

    try out.writeAll("`publr setup <tool> --remove` takes it out again.\n\n");
}

const tools = [_]Tool{ .claude, .codex, .cursor, .vscode, .gemini, .antigravity };

/// Whether `tool` is on this computer: its command on the PATH, or its app.
fn found(init: std.process.Init, arena: std.mem.Allocator, home: []const u8, tool: Tool) bool {
    const command_name: []const u8 = switch (tool) {
        .claude => "claude",
        .codex => "codex",
        .cursor => "cursor",
        .vscode => "code",
        .gemini => "gemini",
        .antigravity => "agy",
    };
    const app: []const u8 = switch (tool) {
        .claude, .codex, .gemini => "",
        .cursor => "Cursor.app",
        .vscode => "Visual Studio Code.app",
        .antigravity => "Antigravity.app",
    };
    const cwd = std.Io.Dir.cwd();

    if (builtin.os.tag == .macos and app.len > 0) {
        for ([_][]const u8{ "/Applications", "Applications" }) |folder| {
            const base = if (std.fs.path.isAbsolute(folder)) "" else home;
            const path = std.fs.path.join(arena, &.{ base, folder, app }) catch return false;

            if (cwd.access(init.io, path, .{})) |_| {
                return true;
            } else |_| {}
        }
    }

    var dirs = std.mem.tokenizeScalar(u8, init.environ_map.get("PATH") orelse "", ':');

    while (dirs.next()) |dir| {
        const path = std.fs.path.join(arena, &.{ dir, command_name }) catch return false;

        if (cwd.access(init.io, path, .{})) |_| {
            return true;
        } else |_| {}
    }

    return false;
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

test "Gemini CLI's and Antigravity's settings get the publr server, the rest kept" {
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const io = std.testing.io;
    const root = try scratch.dir.realPathFileAlloc(io, ".", arena);
    const fresh = try std.fs.path.join(arena, &.{ root, ".gemini/config/mcp_config.json" });
    const kept = try std.fs.path.join(arena, &.{ root, "settings.json" });
    const entry =
        \\{"command":"/opt/publr","args":["mcp","--tool","gemini"]}
    ;

    try std.testing.expect(try add_entry(io, arena, fresh, entry));

    const made = try scratch.dir.readFileAlloc(io, ".gemini/config/mcp_config.json", arena, .limited(1 << 16));

    try std.testing.expect(std.mem.indexOf(u8, made, "\"/opt/publr\"") != null);

    try scratch.dir.writeFile(io, .{
        .sub_path = "settings.json",
        .data = "{\"theme\": \"dark\", \"mcpServers\": {\"other\": {\"command\": \"x\"}}}",
    });
    try std.testing.expect(try add_entry(io, arena, kept, entry));
    try std.testing.expect(try add_entry(io, arena, kept, entry));

    const both = try scratch.dir.readFileAlloc(io, "settings.json", arena, .limited(1 << 16));

    try std.testing.expect(std.mem.indexOf(u8, both, "\"theme\": \"dark\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, both, "\"other\"") != null);
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, both, "\"publr\""));

    try scratch.dir.writeFile(io, .{
        .sub_path = "settings.json",
        .data = "// not JSON\n{}",
    });
    try std.testing.expect(!try add_entry(io, arena, kept, entry));
}
