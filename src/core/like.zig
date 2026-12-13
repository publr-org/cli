//! A new site made like another (`publr new <name> --like <site>`): the other's apps (their
//! templates, and the design system each keeps in its `app.zon` and `design/`), its
//! plugins' sources and its installed plugins, at the versions it runs. No content: records,
//! media, people and settings stay with the other site.

const std = @import("std");
const Config = @import("config.zig").Config;
const Site = @import("sites.zig").Site;
const versions = @import("versions.zig");
const project = @import("project.zig");
const agent = @import("agent.zig");

/// The folders copied as they are.
const folders = [_][]const u8{ "apps", "plugins" };
/// Build output inside a plugin's folder, never copied.
const left_out = [_][]const u8{ ".zig-cache", "zig-out" };
/// How many rounds enabling takes at most: a plugin waits for the ones it requires.
const enable_rounds_max: u32 = 8;

/// What was brought over.
pub const Copied = struct {
    apps: []const []const u8,
    plugins: []const []const u8,
    /// Installed plugins that could not be read from the other site, so not brought over.
    not_copied: []const []const u8,
    /// Installed plugins brought over that could not be enabled, with why.
    not_enabled: []const []const u8,
};

/// `from`'s apps, plugin sources and installed plugins into `to`, a new site with no app yet.
/// An agent switches the plugins on as the new site's agent device: what only a person may
/// allow is asked of them, as for any plugin it installs.
pub fn copy(
    init: std.process.Init,
    config: *const Config,
    self_path: []const u8,
    from: Site,
    to: Site,
) !Copied {
    std.debug.assert(!std.mem.eql(u8, from.folder, to.folder));

    for (folders) |name| {
        try copy_folder(config, from.folder, to.folder, name);
    }

    const from_publr = try versions.binary_for(config, from);
    const to_publr = try versions.binary_for(config, to);
    const installed = try sandboxed(config, from_publr, from.folder);
    const scratch = try std.fs.path.join(config.arena, &.{ to.folder, "data", ".like" });

    try std.Io.Dir.cwd().createDirPath(config.io, scratch);
    defer std.Io.Dir.cwd().deleteTree(config.io, scratch) catch {};

    var brought: std.ArrayList([]const u8) = .empty;
    var not_copied: std.ArrayList([]const u8) = .empty;

    // Each module as `from` runs it, added to `to` first; enabled after, in rounds, since a
    // plugin is enabled only once what it requires is.
    for (installed) |name| {
        const file = try std.fmt.allocPrint(config.arena, "{s}/{s}.wasm", .{ scratch, name });

        // The command itself writes the module, with the Publr chosen for this call.
        const export_words: []const []const u8 = &.{ "--as-admin", "plugin", "module", "--name", name, "--out", file };
        const chosen: []const []const u8 = if (config.call_publr.len > 0) &.{ "--publr", config.call_publr } else &.{};

        const exported = try std.process.run(config.arena, config.io, .{
            .argv = try std.mem.concat(config.arena, []const u8, &.{ &.{self_path}, chosen, export_words }),
            .cwd = .{
                .path = from.folder,
            },
        });

        // One the other site cannot give does not stop the rest: it is named at the end.
        if (!versions.succeeded(exported.term)) {
            try not_copied.append(config.arena, name);
            continue;
        }

        _ = try project.run(config, to_publr, to.folder, &.{ "--as-admin", "plugin", "add", "--file", file });
        try brought.append(config.arena, name);
    }

    const device: ?[]const u8 = if (brought.items.len == 0)
        null
    else if (agent.tool_of(init.environ_map)) |tool|
        try agent.device_of(init, config, to.folder, to_publr, tool)
    else
        null;
    const acting: []const []const u8 = if (device) |id| &.{ "--device", id } else &.{"--as-admin"};
    var waiting: std.ArrayList([]const u8) = .empty;
    var problems: std.ArrayList([]const u8) = .empty;

    try waiting.appendSlice(config.arena, brought.items);

    var round: u32 = 0;

    while (waiting.items.len > 0 and round < enable_rounds_max) : (round += 1) {
        var still: std.ArrayList([]const u8) = .empty;

        problems.clearRetainingCapacity();

        for (waiting.items) |name| {
            const result = try std.process.run(config.arena, config.io, .{
                .argv = try std.mem.concat(config.arena, []const u8, &.{
                    &.{to_publr}, acting, &.{ "plugin", "enable", "--names", name },
                }),
                .cwd = .{
                    .path = to.folder,
                },
            });

            if (!versions.succeeded(result.term)) {
                try still.append(config.arena, name);
                try problems.append(config.arena, try std.fmt.allocPrint(config.arena, "{s}: {s}", .{
                    name,
                    first_line(if (result.stderr.len > 0) result.stderr else result.stdout),
                }));
            } else if (device) |id| {
                try agent.after(init, config, to, null, id, result.stdout);
            }
        }

        if (still.items.len == waiting.items.len) {
            break;
        }

        waiting = still;
    }

    return .{
        .apps = try names_in(config, to.folder, "apps"),
        .plugins = brought.items,
        .not_copied = not_copied.items,
        .not_enabled = if (waiting.items.len > 0) problems.items else &.{},
    };
}

/// `name` (a folder of `from`) into `to`, build output left out; nothing when `from` has none.
fn copy_folder(config: *const Config, from: []const u8, to: []const u8, name: []const u8) !void {
    const source = try std.fs.path.join(config.arena, &.{ from, name });

    std.Io.Dir.cwd().access(config.io, source, .{}) catch return;

    const target = try std.fs.path.join(config.arena, &.{ to, name });

    try std.Io.Dir.cwd().createDirPath(config.io, target);

    // `<source>/.` copies what the folder holds, hidden files included, into the target.
    const result = try std.process.run(config.arena, config.io, .{
        .argv = &.{ "cp", "-R", try std.fmt.allocPrint(config.arena, "{s}/.", .{source}), target },
    });

    if (!versions.succeeded(result.term)) {
        std.debug.print("publr: {s} could not be copied: {s}\n", .{ source, result.stderr });
        return error.CopyFailed;
    }

    if (std.mem.eql(u8, name, "plugins")) {
        for (try names_in(config, to, "plugins")) |plugin| {
            for (left_out) |build| {
                const path = try std.fs.path.join(config.arena, &.{ target, plugin, build });

                std.Io.Dir.cwd().deleteTree(config.io, path) catch {};
            }
        }
    }
}

/// The installed (sandboxed) plugins a site runs, by name; built-in ones come with Publr.
fn sandboxed(config: *const Config, publr: []const u8, folder: []const u8) ![]const []const u8 {
    const text = try project.run(config, publr, folder, &.{ "--as-admin", "plugin", "list" });

    return sandboxed_in(config.arena, text);
}

pub fn sandboxed_in(arena: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    const Plugin = struct {
        name: []const u8,
        mode: []const u8 = "",
    };
    const List = struct {
        plugins: []const Plugin,
    };
    const listed = try std.json.parseFromSliceLeaky(List, arena, text, .{
        .ignore_unknown_fields = true,
    });
    var names: std.ArrayList([]const u8) = .empty;

    for (listed.plugins) |plugin| {
        if (std.mem.eql(u8, plugin.mode, "sandboxed")) {
            try names.append(arena, plugin.name);
        }
    }

    return names.items;
}

/// The folders in `folder/name`, by name; none when it is missing.
fn names_in(config: *const Config, folder: []const u8, name: []const u8) ![]const []const u8 {
    const path = try std.fs.path.join(config.arena, &.{ folder, name });
    var dir = std.Io.Dir.cwd().openDir(config.io, path, .{
        .iterate = true,
    }) catch return &.{};
    defer dir.close(config.io);

    var found: std.ArrayList([]const u8) = .empty;
    var iterator = dir.iterate();

    while (try iterator.next(config.io)) |item| {
        if (item.kind == .directory and item.name[0] != '.') {
            try found.append(config.arena, try config.arena.dupe(u8, item.name));
        }
    }

    return found.items;
}

fn first_line(text: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, text, " \n\r=");
    const end = std.mem.indexOfScalar(u8, trimmed, '\n') orelse trimmed.len;

    return trimmed[0..end];
}

test "only installed plugins are brought over; built-in ones come with Publr" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    const names = try sandboxed_in(arena.allocator(),
        \\{ "plugins": [ { "name": "pages", "mode": "sandboxed" }, { "name": "roles", "mode": "native" } ], "total": 2 }
    );

    try std.testing.expectEqual(@as(usize, 1), names.len);
    try std.testing.expectEqualStrings("pages", names[0]);
}
