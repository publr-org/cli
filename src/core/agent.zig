//! A site's command run by an agent (Claude Code, Codex, Cursor...), known by the variables
//! agent tools set in the shells they run. An agent never acts as the site's owner: it works
//! as the site's agent device, made here on first use, so Publr holds it to what a device
//! may do. What plugins it installs ask that only a person may allow waits on an approval:
//! its page opens in the person's browser here, once, and the agent's next command tells
//! it what they decided.
const std = @import("std");
const Config = @import("config.zig").Config;
const Site = @import("sites.zig").Site;
const project = @import("project.zig");
const server = @import("server.zig");
const login = @import("login.zig");

/// Variables an agent tool sets in the shells it runs, each with the tool it names. As
/// Publr's own help reads them (`adapters/cli/agent_help.zig`).
const markers = [_]struct { name: []const u8, tool: []const u8 }{
    .{ .name = "CLAUDECODE", .tool = "Claude Code" },
    .{ .name = "CLAUDE_CODE_SESSION_ID", .tool = "Claude Code" },
    .{ .name = "CURSOR_AGENT", .tool = "Cursor" },
    .{ .name = "CODEX_THREAD_ID", .tool = "Codex" },
    .{ .name = "GEMINI_CLI", .tool = "Gemini CLI" },
    .{ .name = "COPILOT_AGENT", .tool = "Copilot" },
    .{ .name = "COPILOT_CLI", .tool = "Copilot" },
    .{ .name = "OPENCODE", .tool = "opencode" },
    .{ .name = "CLINE_ACTIVE", .tool = "Cline" },
    .{ .name = "AUGMENT_AGENT", .tool = "Augment" },
    .{ .name = "AMP_CURRENT_THREAD_ID", .tool = "Amp" },
    .{ .name = "QWEN_CODE_SESSION_ID", .tool = "Qwen Code" },
    .{ .name = "PI_CODING_AGENT", .tool = "Pi" },
    .{ .name = "KIRO_SESSION_ID", .tool = "Kiro" },
    .{ .name = "GOOSE_TERMINAL", .tool = "Goose" },
    .{ .name = "ANTIGRAVITY_AGENT", .tool = "Antigravity" },
    .{ .name = "CRUSH", .tool = "Crush" },
    .{ .name = "AI_AGENT", .tool = "AI agent" },
};

/// The agent tool running this command; null when a person runs it.
pub fn tool_of(environ: *const std.process.Environ.Map) ?[]const u8 {
    for (markers) |marker| {
        const value = environ.get(marker.name) orelse continue;

        if (!false_like(value)) {
            return marker.tool;
        }
    }

    return null;
}

fn false_like(value: []const u8) bool {
    const trimmed = std.mem.trim(u8, value, " ");

    for ([_][]const u8{ "", "0", "false", "no", "off" }) |word| {
        if (std.ascii.eqlIgnoreCase(trimmed, word)) {
            return true;
        }
    }

    return false;
}

/// Words that act as someone: refused for an agent.
pub fn acts_as_person(words: []const []const u8) ?[]const u8 {
    for (words) |word| {
        if (std.mem.eql(u8, word, "--as-admin") or std.mem.eql(u8, word, "--as")) {
            return word;
        }

        // The command starts at the first word that is no flag: its own words may say anything.
        if (!std.mem.startsWith(u8, word, "-")) {
            return null;
        }
    }

    return null;
}

pub const refused =
    \\publr: an agent works on this site as its agent device, never as its owner: run the
    \\same command without {s}. What only a person may allow is asked of them in their
    \\browser as you go; you are told what they decided.
    \\
;

/// The agent device of the site or branch in `folder`, made there on first use by its first
/// administrator: its id, for `--device`. Kept in the folder (`.publr/agent-device`): a
/// branch has its own database, so its own device.
pub fn device_of(
    init: std.process.Init,
    config: *const Config,
    folder: []const u8,
    publr: []const u8,
    tool: []const u8,
) ![]const u8 {
    var dir = try std.Io.Dir.cwd().openDir(init.io, folder, .{});
    defer dir.close(init.io);

    const kept = dir.readFileAlloc(init.io, device_file, config.arena, .limited(256)) catch |err|
        switch (err) {
            error.FileNotFound => "",
            else => return err,
        };
    const id = std.mem.trim(u8, kept, " \r\n\t");

    if (id.len > 0) {
        return id;
    }

    const admin = try first_admin(config, folder, publr) orelse return error.NoAdmin;
    const Offered = struct {
        code: []const u8,
    };
    const Claimed = struct {
        token: []const u8,
    };
    const offered_text = try project.run(config, publr, folder, &.{
        "--as", admin, "device", "offer", "--scope", "publish",
    });
    const offered = try std.json.parseFromSliceLeaky(Offered, config.arena, offered_text, .{
        .ignore_unknown_fields = true,
    });
    const name = try name_of(config.arena, tool);
    const claimed_text = try project.run(config, publr, folder, &.{
        "device", "claim", "--device_code", offered.code, "--name", name,
    });
    const claimed = try std.json.parseFromSliceLeaky(Claimed, config.arena, claimed_text, .{
        .ignore_unknown_fields = true,
    });
    const made = id_of(claimed.token) orelse return error.NoDevice;

    try dir.createDirPath(init.io, ".publr");
    try dir.writeFile(init.io, .{
        .sub_path = device_file,
        .data = made,
    });

    return made;
}

const device_file = ".publr/agent-device";

/// Forgets the site's agent device, gone with the account that approved it, so the next
/// command makes a new one with the admin the site has now.
pub fn forget_device(io: std.Io, folder: []const u8) void {
    var dir = std.Io.Dir.cwd().openDir(io, folder, .{}) catch return;
    defer dir.close(io);

    dir.deleteFile(io, device_file) catch {};
}

/// "<tool> on <computer>".
fn name_of(arena: std.mem.Allocator, tool: []const u8) ![]const u8 {
    var buffer: [std.posix.HOST_NAME_MAX]u8 = undefined;
    const host = std.posix.gethostname(&buffer) catch "this computer";

    return std.fmt.allocPrint(arena, "{s} on {s}", .{ tool, host[0..@min(host.len, 48)] });
}

/// A device's id: its token before the dot.
fn id_of(token: []const u8) ?[]const u8 {
    const dot = std.mem.indexOfScalar(u8, token, '.') orelse return null;

    return if (dot > 0) token[0..dot] else null;
}

/// The email of the site's first active administrator; null when it has none yet.
fn first_admin(config: *const Config, folder: []const u8, publr: []const u8) !?[]const u8 {
    const listed = try project.run(config, publr, folder, &.{ "--as-admin", "user", "list" });
    const User = struct {
        email: []const u8 = "",
        roles: []const []const u8 = &.{},
        active: bool = true,
    };
    const Listed = struct {
        users: []const User = &.{},
    };
    const parsed = try std.json.parseFromSliceLeaky(Listed, config.arena, listed, .{
        .ignore_unknown_fields = true,
    });

    for (parsed.users) |user| {
        for (user.roles) |role| {
            if (user.active and std.mem.eql(u8, role, "admin")) {
                return user.email;
            }
        }
    }

    return null;
}

const approval_marker = "\"approval\": \"/admin/approvals/";
/// The approvals opened for the person, one a line (`<id> <device> <branch>`), in the site's
/// folder.
const asks_file = ".publr/agent-asks";
const asks_bytes_max: u32 = 64 << 10;

/// After a command: an approval it names that is not open yet opened in the person's
/// browser, and kept so the next command tells the agent what they decided.
pub fn after(
    init: std.process.Init,
    config: *const Config,
    site: Site,
    env: ?[]const u8,
    device: []const u8,
    output: []const u8,
) !void {
    const start = std.mem.indexOf(u8, output, approval_marker) orelse return;
    const rest = output[start + approval_marker.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return;
    const id = rest[0..end];

    if (id.len == 0 or id.len > 64) {
        return;
    }

    const kept = try read_asks(init, config, site);

    if (std.mem.indexOf(u8, kept, id) != null) {
        return;
    }

    const origin = try server.admin_origin(config.arena, site);
    const page = if (env) |name|
        try std.fmt.allocPrint(config.arena, "{s}/admin/approvals/{s}?env={s}", .{ origin, id, name })
    else
        try std.fmt.allocPrint(config.arena, "{s}/admin/approvals/{s}", .{ origin, id });
    const line = try std.fmt.allocPrint(config.arena, "{s}{s} {s} {s}\n", .{
        kept,
        id,
        device,
        env orelse "",
    });

    try write_asks(init, config, site, line);
    login.open_browser(init, page);
    std.debug.print("publr: some of this waits for your person: it opened in their browser, " ++
        "where they allow it or not. Carry on; your next publr command tells you what they " ++
        "decided.\n", .{});
}

/// Before a command: each approval opened that its person has decided since, told to the
/// agent and let go.
pub fn before(
    init: std.process.Init,
    config: *const Config,
    site: Site,
    publr: []const u8,
    out: *std.Io.Writer,
) !void {
    const kept = try read_asks(init, config, site);

    if (kept.len == 0) {
        return;
    }

    var still: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, kept, '\n');

    while (lines.next()) |line| {
        if (line.len == 0) {
            continue;
        }

        var parts = std.mem.splitScalar(u8, line, ' ');
        const id = parts.next() orelse continue;
        const device = parts.next() orelse continue;
        const env = parts.next() orelse "";

        if (!try told(config, site, publr, device, id, env, out)) {
            try still.print(config.arena, "{s}\n", .{line});
        }
    }

    try write_asks(init, config, site, still.items);
}

/// The approval's decision said, when its person has decided; false while it waits.
fn told(
    config: *const Config,
    site: Site,
    publr: []const u8,
    device: []const u8,
    id: []const u8,
    env: []const u8,
    out: *std.Io.Writer,
) !bool {
    const words: []const []const u8 = if (env.len > 0)
        &.{ "--env", env, "--device", device, "approval", "get", "--id", id }
    else
        &.{ "--device", device, "approval", "get", "--id", id };
    const answer = project.run(config, publr, site.folder, words) catch return false;
    const Item = struct {
        plugin: []const u8 = "",
        sentence: []const u8 = "",
        state: []const u8 = "",
    };
    const Got = struct {
        approval: struct {
            state: []const u8 = "",
        } = .{},
        items: []const Item = &.{},
    };
    const got = std.json.parseFromSliceLeaky(Got, config.arena, answer, .{
        .ignore_unknown_fields = true,
    }) catch return false;

    if (std.mem.eql(u8, got.approval.state, "waiting")) {
        return false;
    }

    try out.writeAll("Publr: your person decided what plugins you installed may do:\n");

    var denied = false;

    for (got.items) |item| {
        const allowed = std.mem.eql(u8, item.state, "granted");

        denied = denied or !allowed;
        try out.print("- {s}: {s} ({s})\n", .{ item.plugin, item.sentence, if (allowed) "allowed" else "denied" });
    }

    try out.writeAll(if (denied)
        "For what was denied, do not do that part: tell them why you need it and what else " ++
            "you could do.\n\n"
    else
        "\n");

    return true;
}

fn read_asks(init: std.process.Init, config: *const Config, site: Site) ![]const u8 {
    var dir = try std.Io.Dir.cwd().openDir(init.io, site.folder, .{});
    defer dir.close(init.io);

    return dir.readFileAlloc(init.io, asks_file, config.arena, .limited(asks_bytes_max)) catch |err|
        switch (err) {
            error.FileNotFound => "",
            else => err,
        };
}

fn write_asks(init: std.process.Init, config: *const Config, site: Site, text: []const u8) !void {
    _ = config;

    var dir = try std.Io.Dir.cwd().openDir(init.io, site.folder, .{});
    defer dir.close(init.io);

    try dir.createDirPath(init.io, ".publr");
    try dir.writeFile(init.io, .{
        .sub_path = asks_file,
        .data = text,
    });
}

/// The folder of the branch `name` of the site in `folder`, as the site keeps it.
pub fn branch_folder(config: *const Config, folder: []const u8, publr: []const u8, name: []const u8) ![]const u8 {
    const located = try project.run(config, publr, folder, &.{ "--as-admin", "branch", "locate", "--name", name });
    const Located = struct {
        folder: []const u8 = "",
    };
    const parsed = try std.json.parseFromSliceLeaky(Located, config.arena, located, .{
        .ignore_unknown_fields = true,
    });

    return if (parsed.folder.len > 0) parsed.folder else error.NoBranch;
}

/// Approvals asked of a person on a site elsewhere (`--site`), one a line
/// (`<address> <id> <branch>`), in this command's own folder.
const remote_asks_file = "agent-asks";

/// After a command sent to the site at `address`: an approval it names that is not open yet
/// opened in the person's browser (in the branch it waits in), and kept for the next command.
pub fn after_remote(
    init: std.process.Init,
    config: *const Config,
    address: []const u8,
    env: ?[]const u8,
    output: []const u8,
) !void {
    const start = std.mem.indexOf(u8, output, approval_marker) orelse return;
    const rest = output[start + approval_marker.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return;
    const id = rest[0..end];

    if (id.len == 0 or id.len > 64) {
        return;
    }

    const kept = try read_remote(init, config);

    if (std.mem.indexOf(u8, kept, id) != null) {
        return;
    }

    const base = std.mem.trimEnd(u8, address, "/");
    const page = if (env) |name|
        try std.fmt.allocPrint(config.arena, "{s}/admin/approvals/{s}?env={s}", .{ base, id, name })
    else
        try std.fmt.allocPrint(config.arena, "{s}/admin/approvals/{s}", .{ base, id });
    const line = try std.fmt.allocPrint(config.arena, "{s}{s} {s} {s}\n", .{
        kept,
        base,
        id,
        env orelse "",
    });

    try write_remote(init, config, line);
    login.open_browser(init, page);
    std.debug.print("publr: some of this waits for your person: it opened in their browser, " ++
        "where they allow it or not. Carry on; your next publr command tells you what they " ++
        "decided.\n", .{});
}

/// Before a command sent to the site at `address`: each approval asked there that its person
/// decided since, told and let go. `ask` sends one command's words there and answers them.
pub fn before_remote(
    init: std.process.Init,
    config: *const Config,
    address: []const u8,
    out: *std.Io.Writer,
    context: anytype,
    comptime ask: fn (@TypeOf(context), []const []const u8, ?[]const u8) anyerror![]const u8,
) !void {
    const kept = try read_remote(init, config);

    if (kept.len == 0) {
        return;
    }

    const base = std.mem.trimEnd(u8, address, "/");
    var still: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, kept, '\n');

    while (lines.next()) |line| {
        if (line.len == 0) {
            continue;
        }

        var parts = std.mem.splitScalar(u8, line, ' ');
        const where = parts.next() orelse continue;
        const id = parts.next() orelse continue;
        const env = parts.next() orelse "";
        const here = std.mem.eql(u8, where, base);
        const answer = if (here)
            ask(context, &.{ "approval", "get", "--id", id }, if (env.len > 0) env else null) catch ""
        else
            "";

        if (!here or !try said(config, answer, out)) {
            try still.print(config.arena, "{s}\n", .{line});
        }
    }

    try write_remote(init, config, still.items);
}

/// The decision in an `approval get` answer said to the agent; false while it waits.
fn said(config: *const Config, answer: []const u8, out: *std.Io.Writer) !bool {
    const Item = struct {
        plugin: []const u8 = "",
        sentence: []const u8 = "",
        state: []const u8 = "",
    };
    const Got = struct {
        approval: struct {
            state: []const u8 = "",
        } = .{},
        items: []const Item = &.{},
    };
    const got = std.json.parseFromSliceLeaky(Got, config.arena, answer, .{
        .ignore_unknown_fields = true,
    }) catch return false;

    if (got.approval.state.len == 0 or std.mem.eql(u8, got.approval.state, "waiting")) {
        return false;
    }

    try out.writeAll("Publr: your person decided what plugins you installed may do:\n");

    var denied = false;

    for (got.items) |item| {
        const allowed = std.mem.eql(u8, item.state, "granted");

        denied = denied or !allowed;
        try out.print("- {s}: {s} ({s})\n", .{ item.plugin, item.sentence, if (allowed) "allowed" else "denied" });
    }

    try out.writeAll(if (denied)
        "For what was denied, do not do that part: tell them why you need it and what else " ++
            "you could do.\n\n"
    else
        "\n");

    return true;
}

fn read_remote(init: std.process.Init, config: *const Config) ![]const u8 {
    var dir = try std.Io.Dir.cwd().openDir(init.io, config.root, .{});
    defer dir.close(init.io);

    return dir.readFileAlloc(init.io, remote_asks_file, config.arena, .limited(asks_bytes_max)) catch |err|
        switch (err) {
            error.FileNotFound => "",
            else => err,
        };
}

fn write_remote(init: std.process.Init, config: *const Config, text: []const u8) !void {
    var dir = try std.Io.Dir.cwd().openDir(init.io, config.root, .{});
    defer dir.close(init.io);

    try dir.writeFile(init.io, .{
        .sub_path = remote_asks_file,
        .data = text,
    });
}
