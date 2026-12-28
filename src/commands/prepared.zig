//! What `publr push` does from a folder already on a newer Publr than its site: the apps and
//! the site's own plugins, as that release needs them, go up as prepared work (Publr's
//! `/api/updates/prepared`, 0.11 and later). The site stays as it is: its owner starts the
//! update there, the release checks the work on a copy of the live site, and all of it
//! switches together. The folder's content goes up as a branch once the site has moved.

const std = @import("std");
const core = @import("../core.zig");
const pulling = @import("pull.zig");

const Config = core.Config;
const archive = core.archive;
const transfer = core.transfer;
const versions = core.versions;

const route = "/api/updates/prepared";
const work_dir = ".publr/prepared";
const manifest_bytes_max: u32 = 64 << 10;
const plugins_bytes_max: u32 = 16 << 20;
const piece_bytes: u32 = 1 << 20;

/// The release the folder is on when its site runs an older one; null when it is not ahead.
pub fn ahead(config: *const Config, linked: pulling.Linked) !?[]const u8 {
    const pinned = try versions.pin_of(config, linked.folder) orelse return null;
    const live = try transfer.release_of(config.io, config.arena, linked.site) orelse return null;

    return if (versions.newer(live, pinned)) pinned else null;
}

/// The work sent for release `to`; the exit code.
pub fn send(config: *const Config, out: *std.Io.Writer, linked: pulling.Linked, to: []const u8) !u8 {
    std.debug.assert(to.len > 0);

    const arena = config.arena;
    const cwd = std.Io.Dir.cwd();
    const dir = try std.fs.path.join(arena, &.{ linked.folder, work_dir });

    try cwd.deleteTree(config.io, dir);
    defer cwd.deleteTree(config.io, dir) catch |err| {
        std.log.debug("removing {s}: {t}", .{ dir, err });
    };

    const work = try std.fs.path.join(arena, &.{ dir, "work" });
    const file = try std.fmt.allocPrint(arena, "{s}/work.tar.gz", .{dir});

    try cwd.createDirPath(config.io, work);
    try gather(config, linked, work, to);
    _ = try archive.write(config.io, arena, work, file, .{});

    const reply = try transfer.send_in_parts(config.io, arena, .{
        .parts = .offset,
        .url = try std.fmt.allocPrint(arena, "{s}{s}?publr={s}", .{ linked.sync.address, route, to }),
        .path = file,
        .token = linked.sync.token,
        .proxy = linked.sync.proxy,
        .piece_bytes = piece_bytes,
        .out = out,
    });
    const Answer = struct {
        running: []const u8 = "",
        review: []const u8 = "",
        @"error": []const u8 = "",
    };
    const answer = std.json.parseFromSliceLeaky(Answer, arena, reply.body, .{
        .ignore_unknown_fields = true,
    }) catch Answer{};

    if (reply.status != .created) {
        return refused(config, linked, reply.status, answer.@"error", to);
    }

    try out.print("Sent to {s}, ready for Publr {s} (it runs {s}); nothing there changed yet\n" ++
        "  Update   {s}{s}\n" ++
        "  Its owner starts it there: your templates and plugins are tried on a copy of the\n" ++
        "  live site first, then switched together with Publr. Push again for your content\n" ++
        "  and tests.\n", .{
        linked.link.site,
        to,
        answer.running,
        linked.site.address,
        answer.review,
    });

    return 0;
}

fn refused(
    config: *const Config,
    linked: pulling.Linked,
    status: std.http.Status,
    name: []const u8,
    to: []const u8,
) !u8 {
    _ = config;

    if (status == .not_found or status == .method_not_allowed) {
        std.debug.print("publr push: {s} runs a Publr that cannot take work prepared for a newer " ++
            "one (0.11 and later can)\n  Update it there first (Settings, Updates), then push.\n", .{
            linked.link.site,
        });
        return 1;
    }

    if (std.mem.eql(u8, name, "NotNewer")) {
        std.debug.print("publr push: {s} already runs Publr {s} or a later one; push again\n", .{
            linked.link.site,
            to,
        });
        return 1;
    }

    std.debug.print("publr push: {s} refused the work: {d} {s}\n", .{
        linked.link.site,
        @backingInt(status),
        name,
    });

    return 1;
}

/// `work/publr-site.json` (what the archive says of itself, first in it), `work/apps` and
/// `work/plugins/<name>.wasm` for each plugin whose source the folder holds.
fn gather(config: *const Config, linked: pulling.Linked, work: []const u8, to: []const u8) !void {
    std.debug.assert(work.len > 0);

    const arena = config.arena;
    const cwd = std.Io.Dir.cwd();
    const about = try std.json.Stringify.valueAlloc(arena, .{
        .publr = to,
    }, .{});

    std.debug.assert(about.len < manifest_bytes_max);

    try cwd.writeFile(config.io, .{
        .sub_path = try std.fs.path.join(arena, &.{ work, archive.manifest_name }),
        .data = about,
    });
    try copy_tree(
        config,
        try std.fs.path.join(arena, &.{ linked.folder, "apps" }),
        try std.fs.path.join(arena, &.{ work, "apps" }),
    );

    const into = try std.fs.path.join(arena, &.{ work, "plugins" });

    for (try own_plugins(config, linked)) |plugin| {
        const module = try std.fmt.allocPrint(arena, "{s}/data/plugins/{s}.wasm", .{
            linked.folder,
            plugin.hash,
        });
        const target = try std.fmt.allocPrint(arena, "{s}/{s}.wasm", .{ into, plugin.name });

        try cwd.createDirPath(config.io, into);
        try cwd.copyFile(module, cwd, target, config.io, .{});
    }
}

const Own = struct {
    name: []const u8,
    hash: []const u8,
};

/// The enabled installed plugins whose source is in the folder's `plugins/`, each with the
/// module it runs here.
fn own_plugins(config: *const Config, linked: pulling.Linked) ![]const Own {
    const arena = config.arena;
    const path = try std.fs.path.join(arena, &.{ linked.folder, "plugins" });
    var dir = std.Io.Dir.cwd().openDir(config.io, path, .{
        .iterate = true,
    }) catch |err| switch (err) {
        error.FileNotFound => return &.{},
        else => return err,
    };
    defer dir.close(config.io);

    var found: std.ArrayList(Own) = .empty;
    var entries = dir.iterate();

    while (try entries.next(config.io)) |entry| {
        const main = try std.fs.path.join(arena, &.{ entry.name, "main.zig" });

        if (entry.kind != .directory) {
            continue;
        }

        dir.access(config.io, main, .{}) catch continue;

        const answer = try std.process.run(arena, config.io, .{
            .argv = &.{ linked.publr, "--as-admin", "plugin", "get", "--name", entry.name },
            .cwd = .{
                .path = linked.folder,
            },
            .stdout_limit = .limited(plugins_bytes_max),
            .stderr_limit = .limited(plugins_bytes_max),
        });
        const Plugin = struct {
            hash: []const u8 = "",
            enabled: bool = false,
        };

        // Not installed here: its source alone goes up with the content.
        if (!versions.succeeded(answer.term)) {
            continue;
        }

        const plugin = try std.json.parseFromSliceLeaky(Plugin, arena, answer.stdout, .{
            .ignore_unknown_fields = true,
        });

        if (plugin.enabled and plugin.hash.len > 0) {
            try found.append(arena, .{
                .name = try arena.dupe(u8, entry.name),
                .hash = plugin.hash,
            });
        }
    }

    return found.items;
}

/// `from`'s files and folders in `to`; what starts with a dot (a build's) stays behind.
fn copy_tree(config: *const Config, from: []const u8, to: []const u8) !void {
    const cwd = std.Io.Dir.cwd();

    try cwd.createDirPath(config.io, to);

    var source = cwd.openDir(config.io, from, .{
        .iterate = true,
    }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer source.close(config.io);
    var target = try cwd.openDir(config.io, to, .{});
    defer target.close(config.io);
    var walker = try source.walk(config.arena);
    defer walker.deinit();

    while (try walker.next(config.io)) |entry| {
        if (entry.basename[0] == '.') {
            if (entry.kind == .directory) {
                walker.leave(config.io);
            }

            continue;
        }

        switch (entry.kind) {
            .directory => try target.createDirPath(config.io, entry.path),
            .file => try source.copyFile(entry.path, target, entry.path, config.io, .{}),
            else => {},
        }
    }
}
