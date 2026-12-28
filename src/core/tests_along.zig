//! A project's tests and a Publr that does not take them: one from before `tests/` travelled
//! with a site refuses a whole site for it. The tests then stay in the folder, and the person
//! is told.

const std = @import("std");
const config_module = @import("config.zig");
const site_data = @import("site_data.zig");

const Config = config_module.Config;

pub const item = "tests";

/// Whether a Publr that says it takes `items` (`site_data.State.items`) takes a project's
/// tests; one that says nothing is from before.
pub fn taken(items: []const []const u8) bool {
    std.debug.assert(items.len < 64);

    for (items) |each| {
        if (std.mem.eql(u8, each, item)) {
            return true;
        }
    }

    return false;
}

/// Whether `folder`'s tests go to a site that runs `release` and takes `items`. When it has
/// some and they stay, says so, as `command` runs.
pub fn go_along(
    config: *const Config,
    folder: []const u8,
    command: []const u8,
    release: []const u8,
    items: []const []const u8,
) !bool {
    std.debug.assert(folder.len > 0);
    std.debug.assert(command.len > 0);

    if (taken(items)) {
        return true;
    }

    if (try holds(config, folder)) {
        std.debug.print("publr {s}: the site runs Publr {s}, which does not take tests/: they " ++
            "stay here\n", .{ command, release });
    }

    return false;
}

/// Whether the exporter `publr`, run in `folder`, must be told to leave the tests out: one
/// from before never takes them, nor knows the word.
pub fn must_say(config: *const Config, publr: []const u8, folder: []const u8, along: bool) !bool {
    std.debug.assert(publr.len > 0);

    return !along and taken((try site_data.state(config, publr, folder, null)).items);
}

fn holds(config: *const Config, folder: []const u8) !bool {
    const path = try std.fs.path.join(config.arena, &.{ folder, item });

    std.Io.Dir.cwd().access(config.io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    return true;
}

test "a Publr that does not say it takes the tests is never sent them" {
    try std.testing.expect(!taken(&.{}));
    try std.testing.expect(!taken(&.{ "publr.zon", "apps", "plugins" }));
    try std.testing.expect(taken(&.{ "publr.zon", "apps", "plugins", "tests" }));
}
