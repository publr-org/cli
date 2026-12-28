//! A site's data, asked of the site's own Publr in its folder: exported to a folder, taken in
//! from one, its state (release, newest change and write, media records), placeholders for
//! media it came without. The command never reads a site's database itself.

const std = @import("std");
const config_module = @import("config.zig");
const project = @import("project.zig");
const versions = @import("versions.zig");
const sites = @import("sites.zig");

const Config = config_module.Config;

pub const database = "data/publr.db";
pub const base_dir = ".publr/base";
/// The site as pulled, waiting to merge into a folder's work not yet sent.
pub const pulled_dir = ".publr/pulled";
/// What the folder last pushed, kept as a base: once the site merges it, it is the base of
/// the next push and pull.
pub const sent_dir = ".publr/sent";
pub const placeholders_list = ".publr/placeholders";
const state_bytes_max: u32 = 256 << 20;
const list_bytes_max: u32 = 64 << 20;

pub const ExportOptions = struct {
    /// Without what a clone leaves: logs, secrets, internal records.
    clone: bool = false,
    media: bool = true,
    /// False: without the project's tests (`tests_along.must_say`).
    tests: bool = true,
    /// A file of media storage keys, one a line, whose files stay behind.
    placeholders: []const u8 = "",
};

/// The site in `folder` exported into `to` (missing or empty) by `publr`.
pub fn export_to(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    to: []const u8,
    options: ExportOptions,
) !void {
    std.debug.assert(to.len > 0);

    var words: std.ArrayList([]const u8) = .empty;

    try words.appendSlice(config.arena, &.{ "site", "export", "--to", to });

    if (options.clone) {
        try words.append(config.arena, "--clone");
    }

    if (!options.media) {
        try words.append(config.arena, "--no-media");
    }

    if (!options.tests) {
        try words.append(config.arena, "--no-tests");
    }

    if (options.placeholders.len > 0) {
        try words.appendSlice(config.arena, &.{ "--placeholders", options.placeholders });
    }

    _ = try project.run(config, publr, folder, words.items);
}

pub const ImportOptions = struct {
    media: bool = true,
    /// A database whose rows of this computer's (sign-on, sessions, devices) carry over.
    keep_local: []const u8 = "",
};

/// The exported site in `from` taken into `folder` (made when missing) by `publr`.
pub fn import_from(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    from: []const u8,
    options: ImportOptions,
) !void {
    std.debug.assert(from.len > 0);

    var words: std.ArrayList([]const u8) = .empty;

    try std.Io.Dir.cwd().createDirPath(config.io, folder);
    try words.appendSlice(config.arena, &.{ "site", "import", "--from", from });

    if (!options.media) {
        try words.append(config.arena, "--no-media");
    }

    if (options.keep_local.len > 0) {
        try words.appendSlice(config.arena, &.{ "--keep-local", options.keep_local });
    }

    _ = try project.run(config, publr, folder, words.items);
}

pub const Media = struct {
    key: []const u8,
    hash: []const u8,
};

pub const State = struct {
    release: []const u8 = "",
    latest_change: i64 = 0,
    latest_write: i64 = 0,
    /// What of the folder the Publr takes along; empty for one from before it said.
    items: []const []const u8 = &.{},
    media: []const Media = &.{},
};

/// What `publr site state` says of the site in `folder`.
pub fn state(config: *const Config, publr: []const u8, folder: []const u8, until_ms: ?i64) !State {
    var words: std.ArrayList([]const u8) = .empty;

    try words.appendSlice(config.arena, &.{ "site", "state" });

    if (until_ms) |until| {
        try words.appendSlice(config.arena, &.{
            "--until",
            try std.fmt.allocPrint(config.arena, "{d}", .{until}),
        });
    }

    const text = try project.run(config, publr, folder, words.items);

    std.debug.assert(text.len < state_bytes_max);

    return std.json.parseFromSliceLeaky(State, config.arena, text, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}

/// The plugin that serves a site's media from another address (the plugins repo's
/// `media_origin`): a copy loads its media from the site it copies.
pub const media_origin = "media_origin";
/// How long the marketplace's install may take, in half seconds.
const install_waits_max: u32 = 240;

/// The copy in `folder` loads its media from `address`: `media_origin` installed from Publr's
/// marketplace and set to it. Its server must run (the install is its queued work). False,
/// having said why, when it cannot be (its Publr has no `media.base`, the marketplace is out of
/// reach): the caller writes placeholders instead.
pub fn media_from(config: *const Config, publr: []const u8, folder: []const u8, address: []const u8) bool {
    std.debug.assert(address.len > 0);

    const asked = project.run(config, publr, folder, &.{ "--as-admin", "plugin", "install", "--name", media_origin }) catch return false;
    const Asked = struct {
        asked: []const u8 = "",
    };
    const id = (std.json.parseFromSliceLeaky(Asked, config.arena, asked, .{
        .ignore_unknown_fields = true,
    }) catch return false).asked;

    if (id.len == 0) {
        return false;
    }

    var waits: u32 = 0;

    while (waits < install_waits_max) : (waits += 1) {
        const said = project.run(config, publr, folder, &.{ "--as-admin", "job", "answer", "--id", id }) catch return false;
        const Answer = struct {
            state: []const u8 = "",
            problem: []const u8 = "",
        };
        const answer = std.json.parseFromSliceLeaky(Answer, config.arena, said, .{
            .ignore_unknown_fields = true,
        }) catch return false;

        if (std.mem.eql(u8, answer.state, "done")) {
            break;
        }

        if (std.mem.eql(u8, answer.state, "failed")) {
            std.debug.print("publr: {s} could not be installed: {s}\n", .{ media_origin, answer.problem });
            return false;
        }

        std.Io.sleep(config.io, .fromMilliseconds(500), .awake) catch return false;
    } else return false;

    _ = project.run(config, publr, folder, &.{ "--as-admin", media_origin, "set", "--origin", address }) catch return false;

    // A Publr from before `media.base` takes the plugin and changes nothing: the copy's media
    // addresses must start at `address` now, or the setting is taken back.
    if (!media_based(config, publr, folder, address)) {
        _ = project.run(config, publr, folder, &.{ "--as-admin", media_origin, "set", "--origin", "" }) catch {};
        std.debug.print("publr: this Publr cannot load media from {s} yet\n", .{address});
        return false;
    }

    return true;
}

/// The copy's own `media_origin`, kept aside while a pull replaces its database: the module
/// it runs and the address it loads media from.
pub const KeptOrigin = struct {
    /// The module, copied beside the folder; removed with `forget`.
    module: []const u8,
    origin: []const u8,

    pub fn forget(kept: KeptOrigin, config: *const Config) void {
        std.debug.assert(kept.module.len > 0);

        const dir = std.fs.path.dirname(kept.module) orelse return;

        std.Io.Dir.cwd().deleteTree(config.io, dir) catch |err| {
            std.log.warn("removing {s}: {t}", .{ dir, err });
        };
    }
};

/// The copy in `folder`'s `media_origin`, kept aside; null when it loads no media from
/// elsewhere.
pub fn keep_media_origin(config: *const Config, publr: []const u8, folder: []const u8) !?KeptOrigin {
    std.debug.assert(folder.len > 0);

    // Dropped error: a copy whose Publr cannot say has no origin to keep.
    const got = project.run(config, publr, folder, &.{ "--as-admin", "plugin", "get", "--name", media_origin }) catch return null;
    const hash = hash_in(std.json.parseFromSliceLeaky(std.json.Value, config.arena, got, .{}) catch return null) orelse return null;
    // Dropped error: a plugin that cannot say its address loads nothing from elsewhere.
    const said = project.run(config, publr, folder, &.{ "--as-admin", media_origin, "get" }) catch return null;
    const Said = struct {
        origin: []const u8 = "",
    };
    const origin = (std.json.parseFromSliceLeaky(Said, config.arena, said, .{
        .ignore_unknown_fields = true,
    }) catch return null).origin;

    if (origin.len == 0) {
        return null;
    }

    const name = try std.fmt.allocPrint(config.arena, "{s}.wasm", .{hash});
    const from = try std.fs.path.join(config.arena, &.{ folder, "data", "plugins", name });
    const aside = try scratch_beside(config, folder, "media-origin");
    const module = try std.fs.path.join(config.arena, &.{ aside, name });

    try std.Io.Dir.cwd().createDirPath(config.io, aside);
    try std.Io.Dir.copyFile(std.Io.Dir.cwd(), from, std.Io.Dir.cwd(), module, config.io, .{});

    return .{
        .module = module,
        .origin = origin,
    };
}

/// `kept` made the media origin of the site in `folder` again: its module added and started
/// when the site has none, and its address set.
pub fn give_media_origin(config: *const Config, publr: []const u8, folder: []const u8, kept: KeptOrigin) !void {
    std.debug.assert(kept.origin.len > 0);

    const listed = try project.run(config, publr, folder, &.{ "--as-admin", "plugin", "list" });

    if (std.mem.indexOf(u8, listed, "\"name\":\"" ++ media_origin ++ "\"") == null) {
        _ = try project.run(config, publr, folder, &.{ "--as-admin", "plugin", "add", "--file", kept.module });
        _ = try project.run(config, publr, folder, &.{ "--as-admin", "plugin", "enable", "--names", media_origin });
    }

    _ = try project.run(config, publr, folder, &.{ "--as-admin", media_origin, "set", "--origin", kept.origin });
}

/// The first `hash` a plugin's answer names: the module it runs.
fn hash_in(value: std.json.Value) ?[]const u8 {
    switch (value) {
        .object => |object| {
            if (object.get("hash")) |found| {
                if (found == .string and found.string.len > 0) {
                    return found.string;
                }
            }

            var each = object.iterator();

            while (each.next()) |entry| {
                if (hash_in(entry.value_ptr.*)) |found| {
                    return found;
                }
            }

            return null;
        },
        .array => |array| {
            for (array.items) |item| {
                if (hash_in(item)) |found| {
                    return found;
                }
            }

            return null;
        },
        else => return null,
    }
}

/// Whether the copy's media addresses start at `address`: its first media file's, asked of its
/// Publr; a site with no media files cannot tell, and counts.
fn media_based(config: *const Config, publr: []const u8, folder: []const u8, address: []const u8) bool {
    const listed = project.run(config, publr, folder, &.{ "--as-admin", "media", "list", "--limit", "1" }) catch return false;
    const marker = "\"url\":";
    const at = std.mem.indexOf(u8, listed, marker) orelse return std.mem.indexOf(u8, listed, "\"key\"") == null;
    const rest = std.mem.trimStart(u8, listed[at + marker.len ..], " \"");

    return std.mem.startsWith(u8, rest, address);
}

/// Placeholders for the media `folder`'s site came without, written by its Publr, and their
/// list kept in `.publr/placeholders` so a push leaves them behind; how many.
pub fn write_placeholders(config: *const Config, publr: []const u8, folder: []const u8) !u32 {
    const list = try project.run(config, publr, folder, &.{ "site", "placeholders" });
    const path = try std.fs.path.join(config.arena, &.{ folder, placeholders_list });

    try std.Io.Dir.cwd().createDirPath(config.io, std.fs.path.dirname(path).?);
    try std.Io.Dir.cwd().writeFile(config.io, .{
        .sub_path = path,
        .data = list,
    });

    return @intCast(std.mem.count(u8, list, "\n"));
}

/// The storage keys under `folder` whose files are still the placeholders written for them:
/// one replaced since (a real file fetched, an image edited) is the folder's own again.
pub fn placeholders_kept(config: *const Config, folder: []const u8) ![]const []const u8 {
    const cwd = std.Io.Dir.cwd();
    const path = try std.fs.path.join(config.arena, &.{ folder, placeholders_list });
    const text = cwd.readFileAlloc(config.io, path, config.arena, .limited(list_bytes_max)) catch |err| {
        return switch (err) {
            error.FileNotFound => &.{},
            else => err,
        };
    };
    var kept: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');

    while (lines.next()) |line| {
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const key = line[0..tab];
        const bytes = std.fmt.parseInt(u64, line[tab + 1 ..], 10) catch continue;

        if (!safe_key(key)) {
            continue;
        }

        const file = try std.fs.path.join(config.arena, &.{ folder, "data", "media", key });
        const stat = cwd.statFile(config.io, file, .{}) catch continue;

        if (stat.size == bytes) {
            try kept.append(config.arena, key);
        }
    }

    return kept.items;
}

fn safe_key(key: []const u8) bool {
    return key.len > 0 and key[0] != '/' and std.mem.indexOf(u8, key, "..") == null;
}

/// The folder as it is now made its base, the state it matches the site in: for a folder that
/// holds no work of its own. Answers the folder's newest write, where its own work starts.
/// Without `tests`, the site is not known to have the folder's: they are the folder's own work.
pub fn base_from_folder(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    tests: bool,
) !i64 {
    std.debug.assert(folder.len > 0);

    // Asked first: a write made while it is exported counts as work, never as in the base.
    const written = (try state(config, publr, folder, null)).latest_write;
    const base = try std.fs.path.join(config.arena, &.{ folder, base_dir });
    const exported = try scratch_beside(config, folder, "base");
    defer std.Io.Dir.cwd().deleteTree(config.io, exported) catch |err| {
        std.log.warn("removing {s}: {t}", .{ exported, err });
    };

    try export_to(config, publr, folder, exported, .{
        .clone = true,
        .media = false,
    });
    try std.Io.Dir.cwd().deleteTree(config.io, base);
    try import_from(config, publr, base, exported, .{
        .media = false,
    });
    try keep_only_database(config.io, config.arena, base);

    if (!tests) {
        const known = try std.fs.path.join(config.arena, &.{ base, "tests" });

        try std.Io.Dir.cwd().deleteTree(config.io, known);
    }

    return written;
}

/// Everything in a base's data folder but its database: media stays once, in the site.
pub fn keep_only_database(io: std.Io, arena: std.mem.Allocator, base: []const u8) !void {
    std.debug.assert(base.len > 0);

    const data = try std.fs.path.join(arena, &.{ base, "data" });
    var dir = try std.Io.Dir.cwd().openDir(io, data, .{
        .iterate = true,
    });
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    var iterator = dir.iterate();

    while (try iterator.next(io)) |entry| {
        if (!std.mem.eql(u8, entry.name, std.fs.path.basename(database))) {
            try names.append(arena, try arena.dupe(u8, entry.name));
        }
    }

    for (names.items) |name| {
        try dir.deleteTree(io, name);
    }
}

/// `folder`, its base, the site pulled beside it and what it last pushed pinned to `version`:
/// the pin is this computer's, so all carry it alike and it never reads as the folder's own
/// work. A folder the site gave no `publr.zon` gets one holding only the pin.
pub fn pin(config: *const Config, folder: []const u8, version: []const u8) !void {
    std.debug.assert(version.len > 0);

    const base = try std.fs.path.join(config.arena, &.{ folder, base_dir });
    const pulled = try std.fs.path.join(config.arena, &.{ folder, pulled_dir });
    const sent = try std.fs.path.join(config.arena, &.{ folder, sent_dir });

    for ([_][]const u8{ folder, base, pulled, sent }) |each| {
        const exists = blk: {
            std.Io.Dir.cwd().access(config.io, each, .{}) catch break :blk false;
            break :blk true;
        };

        if (!exists) {
            continue;
        }

        if (!sites.is_site(config.io, config.arena, each)) {
            try std.Io.Dir.cwd().writeFile(config.io, .{
                .sub_path = try std.fs.path.join(config.arena, &.{ each, sites.project_file }),
                .data = try std.fmt.allocPrint(config.arena, ".{{\n    .publr = \"{s}\",\n}}\n", .{version}),
            });
            continue;
        }

        try versions.set_pin(config, each, version);
    }
}

/// A folder beside `folder`, named after it, for an export on its way in or out; removed
/// first when an earlier run left it.
pub fn scratch_beside(config: *const Config, folder: []const u8, label: []const u8) ![]const u8 {
    const parent = std.fs.path.dirname(folder) orelse ".";
    const name = std.fs.path.basename(folder);
    const path = try std.fs.path.join(config.arena, &.{
        parent,
        try std.fmt.allocPrint(config.arena, ".{s}.{s}", .{ name, label }),
    });

    try std.Io.Dir.cwd().deleteTree(config.io, path);

    return path;
}

test "a placeholder key never leads out of the media folder" {
    try std.testing.expect(safe_key("2026/11/cake.webp"));
    try std.testing.expect(!safe_key("../secret.key"));
    try std.testing.expect(!safe_key("/etc/passwd"));
    try std.testing.expect(!safe_key(""));
}
