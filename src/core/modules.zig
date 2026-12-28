//! The installed plugins of a folder whose module is not there: listed, and not running. Said,
//! with the command that brings each back, before the folder goes up and after it comes down.

const std = @import("std");
const config_module = @import("config.zig");
const project = @import("project.zig");

const Config = config_module.Config;

const page_len: u32 = 50;
const pages_max: u32 = 64;

/// A plugin as `plugin list` answers it: the part read here.
const Plugin = struct {
    name: []const u8,
    version: []const u8 = "",
    module_missing: bool = false,
};

const Page = struct {
    plugins: []const Plugin = &.{},
    total: u32 = 0,
};

/// Warns of each installed plugin in `folder` without its module, as `command` runs; how many.
/// A Publr from before `module_missing` names none.
pub fn warn(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    command: []const u8,
) !u32 {
    std.debug.assert(folder.len > 0);

    var said: u32 = 0;
    var seen: u32 = 0;

    for (0..pages_max) |_| {
        const page = try page_of(config.arena, try project.run(config, publr, folder, &.{
            "--as-admin",                                         "plugin",
            "list",                                               "--limit",
            std.fmt.comptimePrint("{d}", .{page_len}),            "--offset",
            try std.fmt.allocPrint(config.arena, "{d}", .{seen}),
        }));

        for (page.plugins) |plugin| {
            if (plugin.module_missing) {
                const own = try is_own(config, folder, plugin.name);

                std.debug.print("publr {s}: warning: {s}\n", .{
                    command,
                    try text(config.arena, plugin, own),
                });
                said += 1;
            }
        }

        seen += @intCast(page.plugins.len);

        if (page.plugins.len == 0 or seen >= page.total) {
            break;
        }
    }

    return said;
}

fn page_of(arena: std.mem.Allocator, answer: []const u8) !Page {
    return std.json.parseFromSliceLeaky(Page, arena, answer, .{
        .ignore_unknown_fields = true,
    });
}

/// Whether the plugin's source is in the folder: built there, never from the marketplace.
fn is_own(config: *const Config, folder: []const u8, name: []const u8) !bool {
    std.debug.assert(name.len > 0);

    const source = try std.fs.path.join(config.arena, &.{ folder, "plugins", name });

    std.Io.Dir.cwd().access(config.io, source, .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => return err,
    };

    return true;
}

fn text(arena: std.mem.Allocator, plugin: Plugin, own: bool) ![]const u8 {
    std.debug.assert(plugin.name.len > 0);

    return std.fmt.allocPrint(arena, "{s} {s}'s module is missing here, so it does not run. " ++
        "Bring it back with `publr plugin {s} --name {s}`", .{
        plugin.name,
        plugin.version,
        if (own) "build" else "install",
        plugin.name,
    });
}

test "the plugins without their module are named with the command for each kind" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const page = try page_of(arena,
        \\{"plugins":[{"name":"leads","version":"0.1.0","enabled":true,"module_missing":true},
        \\{"name":"pages","version":"0.2.1","module_missing":false},{"name":"old"}],"total":3}
    );

    try std.testing.expectEqual(@as(u32, 3), page.total);
    try std.testing.expect(page.plugins[0].module_missing);
    try std.testing.expect(!page.plugins[1].module_missing);
    try std.testing.expect(!page.plugins[2].module_missing);

    const built = try text(arena, page.plugins[0], true);
    const bought = try text(arena, page.plugins[0], false);

    try std.testing.expect(std.mem.startsWith(u8, built, "leads 0.1.0's module is missing"));
    try std.testing.expect(std.mem.endsWith(u8, built, "`publr plugin build --name leads`"));
    try std.testing.expect(std.mem.endsWith(u8, bought, "`publr plugin install --name leads`"));
}
