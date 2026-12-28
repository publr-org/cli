//! `publr push`: the clone in this folder and its base exported by its Publr, archived and
//! sent up to its Publr (a Cloud project or a site of your own), which makes a branch of
//! them, reviewed and merged there. Nothing local writes to live; a Publr from before
//! branches is told to update before anything is packed.

const std = @import("std");
const core = @import("../core.zig");
const pulling = @import("pull.zig");
const prepared = @import("prepared.zig");

const Config = core.Config;
const archive = core.archive;
const links = core.links;
const site_data = core.site_data;
const transfer = core.transfer;

const push_route = "/api/branches/push";
const list_route = "/api/branch.list";
const push_dir = ".publr/push";
const upload_piece_bytes: u32 = 256 << 10;
/// What `publr test` keeps of its last run in the folder.
const last_run = "test-results/last.json";

/// A running server on another Publr than the folder's started again on the folder's.
fn serving_current(config: *const Config, linked: pulling.Linked) !void {
    var site = try core.sites.load(config, linked.folder, linked.folder);

    if (!core.server.running(config.io, site)) {
        return;
    }

    const pin = (try core.versions.pin_of(config, linked.folder)) orelse return;
    const health = try std.fmt.allocPrint(config.arena, "{s}/api/health", .{try core.server.site_url(config.arena, site)});
    var body: std.Io.Writer.Allocating = .init(config.arena);

    core.versions.get(config.io, health, &body.writer) catch return;

    const Health = struct {
        version: []const u8 = "",
    };
    const said = std.json.parseFromSliceLeaky(Health, config.arena, body.written(), .{
        .ignore_unknown_fields = true,
    }) catch return;

    if (said.version.len == 0 or std.mem.eql(u8, said.version, pin)) {
        return;
    }

    try core.server.stop(config, &site);
    try core.server.start(config, &site, linked.publr);
}

pub fn run(
    init: std.process.Init,
    config: *const Config,
    out: *std.Io.Writer,
    rest: []const []const u8,
) !u8 {
    if (rest.len > 0) {
        std.debug.print("usage: publr push\n", .{});
        return 2;
    }

    var code: u8 = 0;
    var linked = try pulling.linked_here(init, config, &code) orelse return code;

    // Its base moves once what was pulled is all in: until then a push would carry the site's
    // own changes as the folder's.
    if (try pulling.settling_page(config, linked.folder)) |page| {
        std.debug.print("publr push: the site's last changes wait to be settled on this " ++
            "folder's admin first: {s}\n", .{page});
        return pulling.own_work;
    }

    if (!try takes_branches(config, linked)) {
        std.debug.print("publr push: this Publr is too old for branches: update it\n" ++
            "  Update the Publr the site runs, then push again.\n", .{});
        return 1;
    }

    try pulling.ensure_base(config, &linked);
    try pulling.take_merged_as_base(config, &linked);

    if (try prepared.ahead(config, linked)) |to| {
        return send_prepared(config, out, linked, to);
    }

    // Its work goes up on the Publr its site runs: the folder follows the site's release, and
    // a server still on the one before starts again on it (its gate backs it up and migrates).
    try pulling.follow_release(config, &linked);
    try serving_current(config, linked);

    // What is sent, named before exporting: work made while it goes up is not in it.
    const sent = try core.changes.mark(config, linked.publr, linked.folder, linked.link.since);

    if (sent.len == 0) {
        try out.print("Nothing to push: this folder is as {s} is\n", .{linked.link.site});
        return 0;
    }

    // Said before anything is sent: the branch goes live as it is once a person merges it.
    _ = try core.modules.warn(config, linked.publr, linked.folder, "push");

    const size = try transfer.size_of(config.io, config.arena, linked.sync) orelse return 1;
    const release = try transfer.release_of(config.io, config.arena, linked.site) orelse return 1;
    const along = try core.tests_along.go_along(config, linked.folder, "push", release, size.items);
    const tests = !try core.tests_along.must_say(config, linked.publr, linked.folder, along);

    const arena = config.arena;
    const cwd = std.Io.Dir.cwd();
    const dir = try std.fs.path.join(arena, &.{ linked.folder, push_dir });

    try cwd.deleteTree(config.io, dir);
    try cwd.createDirPath(config.io, dir);
    defer cwd.deleteTree(config.io, dir) catch |err| {
        std.log.debug("removing {s}: {t}", .{ dir, err });
    };

    const base = try std.fs.path.join(arena, &.{ linked.folder, site_data.base_dir });
    const packed_site = try pack_part(config, linked.publr, linked.folder, dir, "site", .{
        .leave_placeholders = true,
        .tests = tests,
    });
    const packed_base = try pack_part(config, linked.publr, base, dir, "base", .{
        .tests = tests,
    });

    if (try send_part(config, out, linked, linked.link.branch, "base", packed_base) == null) {
        return 1;
    }

    const answer = try send_part(
        config,
        out,
        linked,
        linked.link.branch,
        "site",
        packed_site,
    ) orelse return 1;
    const Pushed = struct {
        name: []const u8,
        address: []const u8 = "",
        review: []const u8 = "",
    };
    const pushed = try std.json.parseFromSliceLeaky(Pushed, arena, answer, .{
        .ignore_unknown_fields = true,
    });

    // A site that does not know its admin's address names only the path.
    const review = if (std.mem.startsWith(u8, pushed.review, "/"))
        try std.fmt.allocPrint(arena, "{s}{s}", .{ linked.site.address, pushed.review })
    else
        pushed.review;

    try keep_sent(config, linked, try std.fs.path.join(arena, &.{ dir, "site" }));

    linked.link.branch = pushed.name;
    linked.link.pushed = sent;
    try links.write_clone(config, linked.folder, linked.link);
    try out.print("Pushed as the branch {s}\n  Preview  {s}\n" ++
        "  Review   {s}  (a person reviews it and merges it)\n", .{
        pushed.name,
        pushed.address,
        review,
    });
    try send_tests(config, out, linked, pushed.name);

    return 0;
}

/// The folder's last `publr test` run, sent beside the branch: its review shows it as run on
/// this computer. A Publr from before refuses it; the branch is pushed all the same.
fn send_tests(
    config: *const Config,
    out: *std.Io.Writer,
    linked: pulling.Linked,
    name: []const u8,
) !void {
    std.debug.assert(name.len > 0);

    const last = try std.fs.path.join(config.arena, &.{ linked.folder, last_run });

    std.Io.Dir.cwd().access(config.io, last, .{}) catch {
        try out.writeAll("  Tests    none ran in this folder: `publr test` before pushing " ++
            "shows its run on the review\n");
        return;
    };

    if (try send_part(config, out, linked, name, "tests", last) == null) {
        try out.writeAll("  Tests    not shown on the review: the site's Publr did not take " ++
            "the run\n");
        return;
    }

    try out.print("  Tests    the last run ({s}) is on the review, as run on this computer\n", .{
        last_run,
    });
}

/// From a folder ahead of its site, only once it holds the site's newest changes: the work was
/// made on the apps the site has now.
fn send_prepared(
    config: *const Config,
    out: *std.Io.Writer,
    linked: pulling.Linked,
    to: []const u8,
) !u8 {
    const size = try transfer.size_of(config.io, config.arena, linked.sync) orelse return 1;

    if (size.latest_change != linked.link.pulled) {
        std.debug.print("publr push: {s} changed since this folder last came down: " ++
            "`publr pull`, then push again\n", .{linked.link.site});
        return pulling.own_work;
    }

    _ = try core.tests_along.go_along(
        config,
        linked.folder,
        "push",
        try transfer.release_of(config.io, config.arena, linked.site) orelse return 1,
        size.items,
    );

    return prepared.send(config, out, linked, to);
}

const Part = struct {
    leave_placeholders: bool = false,
    /// False: the project's tests stay here, for a site that does not take them.
    tests: bool = true,
};

/// The site in `folder` exported as a clone and archived as `<dir>/<part>.site.tar.gz`. For
/// the folder itself, a placeholder still there goes up as it came down: left out, so the
/// branch keeps the live file.
fn pack_part(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    dir: []const u8,
    part: []const u8,
    going: Part,
) ![]const u8 {
    const arena = config.arena;
    const exported = try std.fs.path.join(arena, &.{ dir, part });
    const file = try std.fmt.allocPrint(arena, "{s}{s}", .{ exported, archive.extension });
    var options: site_data.ExportOptions = .{
        .clone = true,
        .tests = going.tests,
    };

    if (going.leave_placeholders) {
        const kept = try site_data.placeholders_kept(config, folder);

        if (kept.len > 0) {
            const list = try std.fmt.allocPrint(arena, "{s}.placeholders", .{exported});
            var text: std.Io.Writer.Allocating = .init(arena);

            for (kept) |key| {
                try text.writer.print("{s}\n", .{key});
            }

            try std.Io.Dir.cwd().writeFile(config.io, .{
                .sub_path = list,
                .data = text.written(),
            });
            options.placeholders = list;
        }
    }

    try site_data.export_to(config, publr, folder, exported, options);
    _ = try archive.write(config.io, arena, exported, file, .{
        .fast = true,
    });

    return file;
}

/// One file uploaded for the branch `name`; its answer, or null having said why it was
/// refused.
fn send_part(
    config: *const Config,
    out: *std.Io.Writer,
    linked: pulling.Linked,
    name: []const u8,
    part: []const u8,
    path: []const u8,
) !?[]const u8 {
    const arena = config.arena;
    const reply = try transfer.send_in_parts(config.io, arena, .{
        .parts = .offset,
        .url = try std.fmt.allocPrint(arena, "{s}{s}?name={s}&part={s}", .{
            linked.sync.address,
            push_route,
            name,
            part,
        }),
        .token = linked.site.token,
        .proxy = linked.site.proxy,
        .path = path,
        .piece_bytes = upload_piece_bytes,
        .out = out,
    });

    if (reply.status != .ok and reply.status != .created) {
        std.debug.print("publr push: {s} answered {d}: {s}\n", .{
            linked.site.address,
            @backingInt(reply.status),
            reply.body,
        });
        return null;
    }

    return reply.body;
}

/// Whether the folder's site takes branches: it lists them (`branch.list`); a Publr from
/// before branches has no such operation.
fn takes_branches(config: *const Config, linked: pulling.Linked) !bool {
    const arena = config.arena;
    const reply = try core.remote.post(config.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}{s}", .{ linked.sync.address, list_route }),
        .payload = "{}",
        .token = linked.site.token,
    });

    std.debug.assert(@backingInt(reply.status) > 0);

    return reply.status != .not_found;
}

/// What went up kept beside the base, as a base is (`pulling.take_merged_as_base` makes it
/// the base once the site merges it): `exported`, the folder as `pack_part` exported it.
fn keep_sent(config: *const Config, linked: pulling.Linked, exported: []const u8) !void {
    std.debug.assert(exported.len > 0);

    const sent = try std.fs.path.join(config.arena, &.{ linked.folder, site_data.sent_dir });

    try std.Io.Dir.cwd().deleteTree(config.io, sent);
    try site_data.import_from(config, linked.publr, sent, exported, .{
        .media = false,
    });
    try site_data.keep_only_database(config.io, config.arena, sent);
}
