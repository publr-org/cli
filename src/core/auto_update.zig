//! Sites on this computer moved to the release Publr Cloud runs by themselves (`publr config
//! auto-update`): what `publr upgrade` does, with nobody asked, so a site something would be kept
//! aside from is left for its person. Publr Desktop does it while it runs and the command's
//! helper does it without Desktop; one lock keeps them off the same site.

const std = @import("std");
const config_module = @import("config.zig");
const compat = @import("compat.zig");
const links = @import("links.zig");
const sites_module = @import("sites.zig");
const upgrade = @import("upgrade.zig");

const Config = config_module.Config;
const Site = sites_module.Site;

const lock_name = "updates.lock";
/// After the helper starts, and then between one look and the next.
const first_wait_s: i64 = 60;
const every_s: i64 = 60 * 60;

/// Whether `site` is one to update by itself: behind the release Cloud runs. A development
/// build is its person's to convert, and a copy of a site elsewhere follows that site.
pub fn due(config: *const Config, site: Site) !bool {
    if (links.linked(config, site.folder)) {
        return false;
    }

    const found = try compat.of(config, site, .{});

    return found.state == .update_available and !std.mem.eql(u8, found.runs, compat.development);
}

/// `site` updated, if it still needs it once nobody else is updating: true when it was.
/// Refused when something would be kept aside (`error.NeedsConsent`) or stop working
/// (`error.WouldBreak`), and when the release cannot check that (`error.NotChecked`).
pub fn update(config: *const Config, site: *Site) !bool {
    std.debug.assert(site.folder.len > 0);

    const lock = try std.Io.Dir.cwd().createFile(config.io, try config.path(&.{lock_name}), .{
        .truncate = false,
        .lock = .exclusive,
    });
    defer lock.close(config.io);

    // The other may have updated it while this one waited.
    if (!try due(config, site.*)) {
        return false;
    }

    try upgrade.run(config, site, try upgrade.plan(config, site.*), .{
        .checked_only = true,
    });

    return true;
}

/// The helper's part, for as long as it runs: every hour, every site that is due, while the
/// setting is on. Read again each time, so `publr config auto-update` needs no restart.
pub fn watch(init: std.process.Init) void {
    var failed_arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer failed_arena.deinit();

    // A site that failed is not stopped and started again every hour for the same release.
    var failed: std.StringHashMapUnmanaged(void) = .empty;
    var wait_s = first_wait_s;

    while (true) {
        std.Io.sleep(init.io, .fromSeconds(wait_s), .awake) catch return;
        wait_s = every_s;

        look(init, failed_arena.allocator(), &failed) catch |err| {
            std.debug.print("publr helper: updates: {t}\n", .{err});
        };
    }
}

fn look(
    init: std.process.Init,
    failed_arena: std.mem.Allocator,
    failed: *std.StringHashMapUnmanaged(void),
) !void {
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const config = try Config.load(init.io, arena, init.environ_map);

    if (!(config.auto_update orelse false)) {
        return;
    }

    const sites = try sites_module.Sites.find(&config);

    for (sites.all) |*site| {
        if (!(due(&config, site.*) catch false)) {
            continue;
        }

        const release = try compat.cloud_release(&config);
        const key = try std.fmt.allocPrint(arena, "{s} {s}", .{ site.folder, release });

        if (failed.contains(key)) {
            continue;
        }

        if (update(&config, site)) |updated| {
            if (updated) {
                std.debug.print("publr helper: {s} now runs Publr {s}\n", .{ site.name, release });
            }
        } else |err| {
            std.debug.print("publr helper: {s} not updated to {s}: {t}; " ++
                "`publr upgrade {s}` says more\n", .{ site.name, release, err, site.name });
            try failed.put(failed_arena, try failed_arena.dupe(u8, key), {});
        }
    }
}
