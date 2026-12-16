//! `publr done "<what was built>"`: the finish block every session ends with, the same every
//! time, so no agent has to put it together: the visitor's page, the admin, and the review
//! link (a branch) or where it is live and Put it live (the site itself), then the agent's
//! two lines on what was built.

const std = @import("std");
const core = @import("../core.zig");

const Config = core.Config;
const Site = core.Site;
const server = core.server;

pub const usage =
    \\usage: publr [--env <branch>] done [<name>] "<what was built, one or two lines>"
    \\
;

/// The most lines, and the longest line, of what was built.
pub const built_lines_max: u32 = 2;
pub const built_line_len_max: u32 = 200;

/// A branch as `branch list` answers it: the part the block needs.
const Copy = struct {
    name: []const u8,
    address: []const u8 = "",
    review: []const u8 = "",
};

/// Where the work stands, as the block says it.
pub const Finish = struct {
    name: []const u8,
    site: []const u8,
    admin: []const u8,
    /// The branch's preview and review, with `--env`.
    branch: ?struct {
        name: []const u8,
        preview: []const u8,
        review: []const u8,
    } = null,
    /// The Cloud address it is live at, when it was put live.
    live: []const u8 = "",
    built: []const []const u8,
};

/// How `run` ended: refused, with the exit code, or printed, with what the block says.
pub const Outcome = union(enum) {
    refused: u8,
    printed: Finish,
};

/// The block, from what was found.
pub fn render(out: *std.Io.Writer, finish: Finish) !void {
    std.debug.assert(finish.built.len > 0);

    try out.print("\n{s} is ready\n", .{finish.name});

    if (finish.branch) |branch| {
        try out.print("  preview {s}\n", .{branch.preview});
        try out.print("  review  {s}\n", .{branch.review});
        try out.print("          the person looks it over there and merges it in one click\n", .{});
    } else {
        try out.print("  site    {s}\n", .{finish.site});
    }

    try out.print("  admin   {s}  (`publr open {s}` signs in)\n", .{ finish.admin, finish.name });

    if (finish.live.len > 0) {
        try out.print("  live    {s}\n", .{finish.live});
    } else if (finish.branch == null) {
        try out.print("  live    not yet: Put it live in Publr Desktop, or `publr deploy` " ++
            "(a free .publr.app address; the account is asked for then)\n", .{});
    }

    try out.print("\nBuilt:\n", .{});

    for (finish.built) |line| {
        try out.print("  {s}\n", .{line});
    }
}

/// What was built, as lines: one or two, none empty or too long; null when it is not.
pub fn built_lines(arena: std.mem.Allocator, text: []const u8) !?[]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, text, '\n');

    while (parts.next()) |part| {
        const line = std.mem.trim(u8, part, " \t\r");

        if (line.len == 0) {
            continue;
        }

        if (line.len > built_line_len_max or lines.items.len == built_lines_max) {
            return null;
        }

        try lines.append(arena, line);
    }

    return if (lines.items.len == 0) null else lines.items;
}

/// Starts `site` when it is stopped and prints its block.
pub fn run(
    config: *const Config,
    out: *std.Io.Writer,
    site: *Site,
    env: ?[]const u8,
    text: []const u8,
) !Outcome {
    const built = try built_lines(config.arena, text) orelse {
        std.debug.print("{s}publr done: say what was built in one or two lines of up to {d} " ++
            "characters each\n", .{ usage, built_line_len_max });
        return .{
            .refused = 2,
        };
    };
    const publr = try core.versions.binary_for(config, site.*);

    try server.start(config, site, publr);
    // The work is done: the plugins it enabled ask their setup now, on the admin's next page
    // or the branch's review, never while it was going on.
    try ready(config, publr, site.*, env);

    var finish: Finish = .{
        .name = site.name,
        .site = try server.site_url(config.arena, site.*),
        .admin = try server.admin_url(config.arena, site.*),
        .built = built,
    };

    if (env) |wanted| {
        const copy = try branch_of(config, publr, site.*, wanted) orelse {
            std.debug.print("publr done: {s} has no branch {s}; `publr branch list` " ++
                "lists them\n", .{ site.name, wanted });
            return .{
                .refused = 1,
            };
        };
        // Only a path where no server has said its address: on the site's admin.
        const origin = try server.admin_origin(config.arena, site.*);
        const review = if (copy.review.len > 0 and copy.review[0] == '/')
            try std.fmt.allocPrint(config.arena, "{s}{s}", .{ origin, copy.review })
        else
            copy.review;

        finish.branch = .{
            .name = copy.name,
            .preview = copy.address,
            .review = review,
        };
    }

    if (try core.links.read_cloud(config, site.folder)) |link| {
        finish.live = link.address;
    }

    try render(out, finish);
    return .{
        .printed = finish,
    };
}

/// Tells the site, or the branch, that the session's work is done (`plugin setup_ready`): the
/// onboarding steps of the plugins it enabled open the admin's Set up flow next. A Publr
/// without the command (older than the flow) has nothing to ask, so its refusal is passed.
fn ready(config: *const Config, publr: []const u8, site: Site, env: ?[]const u8) !void {
    std.debug.assert(site.folder.len > 0);

    const words: []const []const u8 = if (env) |name|
        &.{ "--as-admin", "--env", name, "plugin", "setup_ready" }
    else
        &.{ "--as-admin", "plugin", "setup_ready" };

    _ = core.project.run(config, publr, site.folder, words) catch |err| switch (err) {
        error.PublrFailed => return,
        else => |kept| return kept,
    };
}

fn branch_of(config: *const Config, publr: []const u8, site: Site, wanted: []const u8) !?Copy {
    const text = try core.project.run(config, publr, site.folder, &.{ "--as-admin", "branch", "list" });
    const List = struct {
        copies: []const Copy,
    };
    const listed = try std.json.parseFromSliceLeaky(List, config.arena, text, .{
        .ignore_unknown_fields = true,
    });

    for (listed.copies) |copy| {
        if (std.mem.eql(u8, copy.name, wanted)) {
            return copy;
        }
    }

    return null;
}

test "what was built is one or two lines, never empty, never long" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectEqual(@as(usize, 2), (try built_lines(arena, "Pages.\n\n  Orders.  ")).?.len);
    try std.testing.expect(try built_lines(arena, "  \n ") == null);
    try std.testing.expect(try built_lines(arena, "a\nb\nc") == null);
    const long: [built_line_len_max + 1]u8 = @splat('x');

    try std.testing.expect(try built_lines(arena, &long) == null);
}

test "a branch's block leads with its review; a site's with Put it live" {
    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();

    try render(&text.writer, .{
        .name = "bakery",
        .site = "http://bakery.localhost",
        .admin = "http://admin.bakery.localhost/admin",
        .built = &.{"A menu and online orders."},
    });
    try std.testing.expect(std.mem.indexOf(u8, text.written(), "Put it live") != null);

    text.clearRetainingCapacity();
    try render(&text.writer, .{
        .name = "bakery",
        .site = "http://bakery.localhost",
        .admin = "http://admin.bakery.localhost/admin",
        .branch = .{
            .name = "orders",
            .preview = "http://bakery.localhost/branches/orders",
            .review = "http://admin.bakery.localhost/admin/merge/orders/approve",
        },
        .built = &.{"Online orders."},
    });
    try std.testing.expect(std.mem.indexOf(u8, text.written(), "review  http://admin.bakery.localhost") != null);
    try std.testing.expect(std.mem.indexOf(u8, text.written(), "Put it live") == null);
}
