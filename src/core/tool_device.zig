//! AI tools on this computer working on every site the command lists, with no approve page:
//! connecting a tool (Desktop's Settings › AI tools, or `publr setup <tool>`) is its
//! person's one approval for the sites here, as the command owns them all. On each site the
//! command makes that tool's own device as the site's first admin (`device offer`, then
//! `claim` under "Claude Code on <computer>"), keeps its token where `publr mcp` finds it
//! for the site's admin address and the tool (`tool-credentials`, `.tools`), and its id in
//! the site's folder (`.publr/agent-devices/<tool>`), to revoke it by. Sites made or added
//! later get theirs as they start (`server.start`). Disconnecting a tool revokes its device
//! on every site. Each is a device like any other: Settings › Devices shows it by the tool's
//! name, changeable and revocable there, and the log names the tool by it.
//!
//! A site with no admin yet (its setup page makes one) has no one to offer it: it gets its
//! device at a later start, once it has one. A site whose Publr cannot make one (a release
//! from before devices could be offered, or one that refuses the site's database) is skipped
//! with nothing printed: its Publr's own errors are not this command's to show, the count
//! says it.

const std = @import("std");
const Config = @import("config.zig").Config;
const sites = @import("sites.zig");
const Site = sites.Site;
const credentials = @import("credentials.zig");
const project = @import("project.zig");
const server = @import("server.zig");
const versions = @import("versions.zig");
const computer = @import("computer.zig");

/// What the tools may do: everything, on their person's own sites on this computer.
const scope = "publish";
/// A device's name, at most, as Publr takes it.
const name_len_max: u32 = 80;
/// The connected tools, a name a line, beside `config.zon`.
pub const connected_name = "ai-tools";
/// Each tool's device id in the site's folder, a file a tool.
pub const devices_folder = ".publr/agent-devices";
const file_bytes_max: u32 = 4096;
pub const tools_max: u32 = 16;
const tool_len_max: u32 = 32;

/// The tools connected on this computer (`claude`, `codex`), as `publr setup` names them.
pub fn connected(config: *const Config) ![]const []const u8 {
    const path = try config.path(&.{connected_name});
    const text = std.Io.Dir.cwd().readFileAlloc(config.io, path, config.arena, .limited(file_bytes_max)) catch |err| {
        return switch (err) {
            error.FileNotFound => &.{},
            else => err,
        };
    };
    var tools: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");

    while (lines.next()) |line| {
        const tool = std.mem.trim(u8, line, " \t");

        if (tool.len > 0 and tool.len <= tool_len_max and tools.items.len < tools_max) {
            try tools.append(config.arena, tool);
        }
    }

    return tools.items;
}

fn save_connected(config: *const Config, tools: []const []const u8) !void {
    std.debug.assert(tools.len <= tools_max);

    const path = try config.path(&.{connected_name});

    if (tools.len == 0) {
        std.Io.Dir.cwd().deleteFile(config.io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
        return;
    }

    var text: std.Io.Writer.Allocating = .init(config.arena);

    for (tools) |tool| {
        try text.writer.print("{s}\n", .{tool});
    }

    try std.Io.Dir.cwd().createDirPath(config.io, config.root);
    try std.Io.Dir.cwd().writeFile(config.io, .{
        .sub_path = path,
        .data = text.written(),
    });
}

pub const Summary = struct {
    /// Sites the device was made or kept on.
    sites: u32 = 0,
    /// Sites it could not be made on yet (no admin, never started).
    later: u32 = 0,
    /// Sites whose Publr could not make it: older than devices offered this way, or
    /// refusing the site's database.
    skipped: u32 = 0,
};

/// How one site came out of `connect`.
const Outcome = enum {
    made,
    later,
    skipped,
};

/// `tool` connected: its device on every site the command lists that has started.
pub fn connect(config: *const Config, tool: []const u8) !Summary {
    std.debug.assert(tool.len > 0);

    if (!valid_tool(tool)) {
        return error.BadTool;
    }

    const before = try connected(config);
    var tools: std.ArrayList([]const u8) = .empty;

    try tools.appendSlice(config.arena, before);

    if (!contains(before, tool)) {
        if (tools.items.len == tools_max) {
            return error.TooManyTools;
        }

        try tools.append(config.arena, tool);
        try save_connected(config, tools.items);
    }

    var summary: Summary = .{};
    const found = try sites.Sites.find(config);

    for (found.all, 0..) |site, index| {
        if (listed_before(found.all[0..index], site)) {
            continue;
        }

        switch (try ensure_on(config, site, tool)) {
            .made => summary.sites += 1,
            .later => summary.later += 1,
            .skipped => summary.skipped += 1,
        }
    }

    return summary;
}

/// `tool` disconnected: its device revoked on every site and its tokens forgotten. The
/// sites revoked on.
pub fn disconnect(config: *const Config, tool: []const u8) !u32 {
    std.debug.assert(tool.len > 0);

    if (!valid_tool(tool)) {
        return error.BadTool;
    }

    var tools: std.ArrayList([]const u8) = .empty;

    for (try connected(config)) |one| {
        if (!std.mem.eql(u8, one, tool)) {
            try tools.append(config.arena, one);
        }
    }

    try save_connected(config, tools.items);

    var revoked: u32 = 0;
    const found = try sites.Sites.find(config);

    for (found.all, 0..) |site, index| {
        if (listed_before(found.all[0..index], site)) {
            continue;
        }

        const publr = versions.binary_for(config, site) catch continue;

        if (revoke(config, site, publr, tool) catch |err| blk: {
            std.log.warn("{s}: revoking {s}'s device: {t}", .{ site.name, tool, err });
            break :blk false;
        }) {
            revoked += 1;
        }
    }

    return revoked;
}

/// `tool`'s device on `site`: made (or kept), not yet (no admin, never started), or skipped
/// because the site's Publr could not make it. Only running out of memory fails it.
fn ensure_on(config: *const Config, site: Site, tool: []const u8) !Outcome {
    if (site.local.port == 0) {
        return .later;
    }

    const publr = versions.binary_for(config, site) catch return .later;
    const made = ensure_tool(config, site, publr, tool) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return .skipped,
    };

    return if (made) .made else .later;
}

/// Every connected tool's device on `site`, which runs `publr`. True when the site has them
/// all.
pub fn ensure(config: *const Config, site: Site, publr: []const u8) !bool {
    std.debug.assert(publr.len > 0);

    const tools = try connected(config);

    if (tools.len == 0 or site.local.port == 0) {
        return false;
    }

    var all = true;

    for (tools) |tool| {
        // A Publr that cannot make a device (older, or refusing the database) says so in its
        // own run; it is not repeated here.
        const made = ensure_tool(config, site, publr, tool) catch |err| switch (err) {
            error.PublrFailed => false,
            else => return err,
        };

        if (!made) {
            all = false;
        }
    }

    return all;
}

/// `tool`'s device on `site`, made unless its token is kept for the site's admin address.
/// One kept for an address the site no longer has (its port or host changed) is revoked
/// first. True when the site has it.
fn ensure_tool(config: *const Config, site: Site, publr: []const u8, tool: []const u8) !bool {
    std.debug.assert(publr.len > 0);
    std.debug.assert(tool.len > 0);

    if (!valid_tool(tool)) {
        return error.BadTool;
    }

    const place = place_of(config);
    const origin = try server.admin_origin(config.arena, site);
    const address = try credentials.normalize(config.arena, origin) orelse return error.BadAddress;

    for (try credentials.load_at(place, .tools)) |kept| {
        if (std.mem.eql(u8, kept.address, address) and std.mem.eql(u8, kept.tool, tool)) {
            return true;
        }
    }

    const admin = try first_admin(config, site.folder, publr) orelse return false;

    // The one kept for an address the site no longer has; one that cannot be revoked now
    // stays on Settings › Devices, revocable there.
    _ = revoke(config, site, publr, tool) catch |err| {
        std.log.warn("{s}: revoking {s}'s earlier device: {t}", .{ site.name, tool, err });
    };

    const name = try name_of(config.io, config.arena, tool);
    const token = try make(config, site.folder, publr, admin, tool, name);

    try credentials.put_at(place, .tools, .{
        .address = address,
        .token = token,
        .email = admin,
        .scope = scope,
        .tool = tool,
    });

    return true;
}

/// `tool`'s device made on the site in `folder`, its id kept there: its token.
fn make(
    config: *const Config,
    folder: []const u8,
    publr: []const u8,
    admin: []const u8,
    tool: []const u8,
    name: []const u8,
) ![]const u8 {
    std.debug.assert(admin.len > 0);
    std.debug.assert(name.len > 0);

    const Offered = struct {
        code: []const u8,
    };
    const Claimed = struct {
        token: []const u8,
    };
    const offered_text = try project.run_quiet(config, publr, folder, &.{
        "--as", admin, "device", "offer", "--scope", scope,
    });
    const offered = try std.json.parseFromSliceLeaky(Offered, config.arena, offered_text, .{
        .ignore_unknown_fields = true,
    });
    const claimed_text = try project.run_quiet(config, publr, folder, &.{
        "device", "claim", "--device_code", offered.code, "--name", name,
    });
    const claimed = try std.json.parseFromSliceLeaky(Claimed, config.arena, claimed_text, .{
        .ignore_unknown_fields = true,
    });
    const id = id_of(claimed.token) orelse return error.NoDevice;
    var dir = try std.Io.Dir.cwd().openDir(config.io, folder, .{});
    defer dir.close(config.io);

    try dir.createDirPath(config.io, devices_folder);
    try dir.writeFile(config.io, .{
        .sub_path = try device_file(config.arena, tool),
        .data = id,
    });

    return claimed.token;
}

/// `tool`'s device kept in the site's folder revoked, and its token kept for the site's
/// address forgotten. False when it had none.
fn revoke(config: *const Config, site: Site, publr: []const u8, tool: []const u8) !bool {
    std.debug.assert(publr.len > 0);
    std.debug.assert(tool.len > 0);

    var dir = std.Io.Dir.cwd().openDir(config.io, site.folder, .{}) catch return false;
    defer dir.close(config.io);

    const file = try device_file(config.arena, tool);
    const kept = dir.readFileAlloc(config.io, file, config.arena, .limited(256)) catch |err| {
        return switch (err) {
            error.FileNotFound => false,
            else => err,
        };
    };
    const id = std.mem.trim(u8, kept, " \r\n\t");

    if (id.len > 0) {
        // Revoked by its admin, who owns it. One revoked already (Settings › Devices) or gone
        // with a replaced database is not found: the file goes all the same.
        const admin = try first_admin(config, site.folder, publr) orelse return error.NoAdmin;
        const listed = try project.run_quiet(config, publr, site.folder, &.{
            "--as", admin, "device", "list",
        });

        if (std.mem.indexOf(u8, listed, id) != null) {
            _ = try project.run_quiet(config, publr, site.folder, &.{
                "--as", admin, "device", "revoke", "--id", id,
            });
        }
    }

    try dir.deleteFile(config.io, file);

    if (site.local.port > 0) {
        const origin = try server.admin_origin(config.arena, site);

        if (try credentials.normalize(config.arena, origin)) |address| {
            _ = try credentials.remove_tool_at(place_of(config), address, tool);
        }
    }

    return id.len > 0;
}

/// A folder listed on its own and inside a listed folder is one site.
fn listed_before(before: []const Site, site: Site) bool {
    for (before) |one| {
        if (std.mem.eql(u8, one.folder, site.folder)) {
            return true;
        }
    }

    return false;
}

fn place_of(config: *const Config) credentials.Place {
    return .{
        .io = config.io,
        .arena = config.arena,
        .environ = config.environ,
    };
}

fn contains(tools: []const []const u8, tool: []const u8) bool {
    for (tools) |one| {
        if (std.mem.eql(u8, one, tool)) {
            return true;
        }
    }

    return false;
}

/// "Claude Code on <computer>": what Settings › Devices and the log call the tool's device.
pub fn name_of(io: std.Io, arena: std.mem.Allocator, tool: []const u8) ![]const u8 {
    const name = try std.fmt.allocPrint(arena, "{s} on {s}", .{
        title(tool),
        computer.name(io, arena),
    });

    return name[0..@min(name.len, name_len_max)];
}

/// The AI tools Publr knows by name: as `publr setup` and the tools' settings name them, and
/// as people read them.
const known = [_]struct {
    id: []const u8,
    title: []const u8,
    /// What the tool calls itself when it connects to `publr mcp` (`clientInfo.name`).
    client: []const u8,
}{
    .{ .id = "claude", .title = "Claude Code", .client = "claude-code" },
    .{ .id = "codex", .title = "Codex", .client = "codex" },
    .{ .id = "cursor", .title = "Cursor", .client = "cursor" },
    .{ .id = "vscode", .title = "VS Code", .client = "visual studio code" },
    .{ .id = "windsurf", .title = "Windsurf", .client = "windsurf" },
    .{ .id = "antigravity", .title = "Antigravity", .client = "antigravity" },
    .{ .id = "gemini", .title = "Gemini CLI", .client = "gemini" },
};

/// The tool's name as people read it; an unknown one as it is.
pub fn title(tool: []const u8) []const u8 {
    for (known) |one| {
        if (std.mem.eql(u8, one.id, tool)) {
            return one.title;
        }
    }

    return tool;
}

/// The tool a client is, from what it calls itself when it connects; null for one not known.
pub fn of_client(client: []const u8) ?[]const u8 {
    for (known) |one| {
        if (std.ascii.findIgnoreCase(client, one.client) != null) {
            return one.id;
        }
    }

    return null;
}

/// A tool's id: letters, digits and dashes, as a file in the site's folder is named.
pub fn valid_tool(tool: []const u8) bool {
    if (tool.len == 0 or tool.len > tool_len_max) {
        return false;
    }

    for (tool) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '-') {
            return false;
        }
    }

    return true;
}

fn device_file(arena: std.mem.Allocator, tool: []const u8) ![]const u8 {
    std.debug.assert(valid_tool(tool));

    return std.fmt.allocPrint(arena, "{s}/{s}", .{ devices_folder, tool });
}

/// A device's id: its token before the dot.
fn id_of(token: []const u8) ?[]const u8 {
    const dot = std.mem.indexOfScalar(u8, token, '.') orelse return null;

    return if (dot > 0) token[0..dot] else null;
}

/// The email of the site's first active administrator; null when it has none yet.
fn first_admin(config: *const Config, folder: []const u8, publr: []const u8) !?[]const u8 {
    const listed = try project.run_quiet(config, publr, folder, &.{ "--as-admin", "user", "list" });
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

test "a device's id is its token before the dot" {
    try std.testing.expectEqualStrings("dev_1", id_of("dev_1.secret").?);
    try std.testing.expect(id_of(".secret") == null);
    try std.testing.expect(id_of("nodot") == null);
}

test "each tool has its own name, and its id is a plain word" {
    try std.testing.expectEqualStrings("Claude Code", title("claude"));
    try std.testing.expectEqualStrings("zed", title("zed"));
    try std.testing.expectEqualStrings("claude", of_client("claude-code").?);
    try std.testing.expectEqualStrings("codex", of_client("codex-mcp-client").?);
    try std.testing.expectEqualStrings("cursor", of_client("cursor-vscode").?);
    try std.testing.expectEqualStrings("vscode", of_client("Visual Studio Code").?);
    try std.testing.expect(of_client("zed") == null);
    try std.testing.expect(valid_tool("claude"));
    try std.testing.expect(!valid_tool("../x"));
    try std.testing.expect(!valid_tool(""));
}
