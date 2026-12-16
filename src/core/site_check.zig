//! Whether a site can move to a release, as that release says it (`publr site check`, Publr
//! 0.11 and later): it opens a copy of the site, starts every plugin and builds every page.
//! The site's own plugins that release does not run are built again for it from their source
//! here, then tried with it. The same check Publr's own updater and Cloud make.

const std = @import("std");
const builtin = @import("builtin");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");
const site_data = @import("site_data.zig");
const versions = @import("versions.zig");

const Config = config_module.Config;
const Site = sites_module.Site;

const said_bytes_max: u32 = 8 << 20;
/// What the site's own plugins are built in: a copy of it on the release it moves to.
/// The newest release line with no `site check`.
const last_without = "0.10.99";
const work_dir = ".publr/upgrade";

pub const Kind = enum { database, plugin, app, page, opening, @"test" };

pub const Problem = struct {
    kind: Kind,
    where: []const u8,
    file: []const u8 = "",
    why: []const u8,
};

pub const Moved = struct {
    name: []const u8,
    from: []const u8,
    to: []const u8,
    asks: []const []const u8 = &.{},
};

pub const Leaving = struct {
    where: []const u8,
    line: u32 = 0,
    uses: []const u8 = "",
    removed_on: []const u8 = "",
    instead: []const u8 = "",
};

pub const Pages = struct {
    same: u32 = 0,
    changed: u32 = 0,
    broken: u32 = 0,
    left: u32 = 0,
    /// The page with both pictures of each.
    report: []const u8 = "",
};

/// The site's own tests run on a copy on each release.
pub const Tests = struct {
    passed: u32 = 0,
    /// Pass on the release the site runs, fail on the new one: each stops the move.
    failing: u32 = 0,
    /// Fail on both: broken already.
    broken: u32 = 0,
    fixed: u32 = 0,
    /// Why they did not run: no browser where the check ran.
    not_run: []const u8 = "",
};

pub const Report = struct {
    publr: []const u8,
    ok: bool,
    problems: []const Problem = &.{},
    more: u32 = 0,
    already: []const Problem = &.{},
    plugins: []const Moved = &.{},
    plugins_checked: u32 = 0,
    pages_checked: u32 = 0,
    /// What the site uses that a later release will not have.
    leaving: []const Leaving = &.{},
    /// Its pages on both releases, when they were looked at.
    pages: ?Pages = null,
    /// The site's own tests on both releases, when it has some.
    tests: ?Tests = null,
    prompt: []const u8 = "",
    /// With `report`: the page with what each check found, and the pages when they were
    /// looked at.
    report: []const u8 = "",

    /// Whether the site still opens with every problem found: its owner may move all the same.
    pub fn passable(report: Report) bool {
        for (report.problems) |problem| {
            if (problem.kind == .database or problem.kind == .opening) {
                return false;
            }
        }

        return true;
    }
};

pub const Options = struct {
    /// Keep the plugin versions the release needs beside the site, for its first start there.
    prepare: bool = false,
    /// Every page on both releases side by side, opened in the person's browser.
    report: bool = false,
};

/// `site` checked with release `to`, its own plugins built again when they need it; null when
/// `to` is from before releases had a check.
pub fn run(config: *const Config, site: Site, to: []const u8, options: Options) !?Report {
    std.debug.assert(to.len > 0);

    const current = try versions.binary_for(config, site);
    const first = try ask(config, site, to, current, "", options) orelse return null;

    if (first.ok) {
        return first;
    }

    const work = try std.fs.path.join(config.arena, &.{ site.folder, work_dir });
    const cwd = std.Io.Dir.cwd();

    defer cwd.deleteTree(config.io, work) catch |err| {
        std.log.warn("removing {s}: {t}", .{ work, err });
    };

    if (!try build_own(config, site, first, .{
        .work = work,
        .to = to,
        .current = current,
    })) {
        return first;
    }

    return ask(config, site, to, current, work, options);
}

/// The release's answer, with the plugins built in `with` when there are some.
fn ask(
    config: *const Config,
    site: Site,
    to: []const u8,
    current: []const u8,
    with: []const u8,
    options: Options,
) !?Report {
    const release = try versions.kept(config, to);
    var argv: std.ArrayList([]const u8) = .empty;

    try argv.appendSlice(config.arena, &.{
        release, "--db", site_data.database, "site", "check", "--json", "--against", current,
    });

    if (with.len > 0) {
        try argv.appendSlice(config.arena, &.{ "--with", with });
    }

    if (options.prepare) {
        try argv.append(config.arena, "--prepare");
    }

    if (options.report) {
        try argv.append(config.arena, "--report");
    }

    const ended = try std.process.run(config.arena, config.io, .{
        .argv = argv.items,
        .cwd = .{
            .path = site.folder,
        },
        .stdout_limit = .limited(said_bytes_max),
        .stderr_limit = .limited(said_bytes_max),
    });

    const answer = std.json.parseFromSliceLeaky(Report, config.arena, ended.stdout, .{
        .ignore_unknown_fields = true,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            // Only a release from before the check may answer with no report.
            if (!versions.newer(last_without, to) and versions.succeeded_or_refused(ended.term)) {
                return null;
            }

            std.debug.print("publr: Publr {s} did not check the site:\n{s}\n", .{ to, ended.stderr });
            return error.CheckFailed;
        },
    };

    return answer;
}

const Building = struct {
    work: []const u8,
    to: []const u8,
    current: []const u8,
};

/// Each plugin the release does not run whose source is here built for it, in a copy of the
/// site pinned to it, into `<work>/plugins/<name>.wasm`; false when none was.
fn build_own(config: *const Config, site: Site, found: Report, building: Building) !bool {
    std.debug.assert(building.work.len > 0);

    var copied = false;
    var built = false;
    const copy = try std.fs.path.join(config.arena, &.{ building.work, "site" });

    for (found.problems) |problem| {
        if (problem.kind != .plugin or !try has_source(config, site.folder, problem.where)) {
            continue;
        }

        if (!copied) {
            try copy_site(config, site, building, copy);
            copied = true;
        }

        std.debug.print("publr: building {s} for Publr {s}…\n", .{ problem.where, building.to });

        const name = try std.fmt.allocPrint(config.arena, "{s}.wasm", .{problem.where});
        const out = try std.fs.path.join(config.arena, &.{ building.work, "plugins", name });
        const command = try std.process.executablePathAlloc(config.io, config.arena);
        const ended = try std.process.run(config.arena, config.io, .{
            .argv = &.{ command, "plugin", "build", "--name", problem.where, "--out", out },
            .cwd = .{
                .path = copy,
            },
            .stdout_limit = .limited(said_bytes_max),
            .stderr_limit = .limited(said_bytes_max),
        });

        if (versions.succeeded(ended.term)) {
            built = true;
        } else {
            std.debug.print("publr: {s} does not build for Publr {s}:\n{s}{s}\n", .{
                problem.where,
                building.to,
                ended.stdout,
                ended.stderr,
            });
        }
    }

    return built;
}

fn has_source(config: *const Config, folder: []const u8, plugin: []const u8) !bool {
    std.debug.assert(plugin.len > 0);

    const path = try std.fs.path.join(config.arena, &.{ folder, "plugins", plugin, "main.zig" });

    std.Io.Dir.cwd().access(config.io, path, .{}) catch return false;

    return true;
}

/// The site exported by the release it runs (its media left) into a folder of its own, pinned
/// to the release it moves to.
fn copy_site(config: *const Config, site: Site, building: Building, copy: []const u8) !void {
    std.debug.assert(copy.len > 0);

    const cwd = std.Io.Dir.cwd();
    const exported = try std.fs.path.join(config.arena, &.{ building.work, "exported" });

    try cwd.deleteTree(config.io, building.work);
    try cwd.createDirPath(config.io, building.work);
    try site_data.export_to(config, building.current, site.folder, exported, .{
        .media = false,
    });
    try cwd.rename(
        try std.fs.path.join(config.arena, &.{ exported, "site" }),
        cwd,
        copy,
        config.io,
    );
    try cwd.rename(
        try std.fs.path.join(config.arena, &.{ exported, "data" }),
        cwd,
        try std.fs.path.join(config.arena, &.{ copy, "data" }),
        config.io,
    );
    try versions.set_pin(config, copy, building.to);
}

/// The problems as a person reads them: a template that fails on many pages once.
pub fn write(out: *std.Io.Writer, report: Report) !void {
    for (report.problems, 0..) |problem, index| {
        if (alike(report.problems[0..index], problem) > 0) {
            continue;
        }

        const others = alike(report.problems[index + 1 ..], problem);

        try out.print("  {t} {s}", .{ problem.kind, problem.where });

        if (others > 0) {
            try out.print(" and {d} more", .{others});
        }

        if (problem.file.len > 0) {
            try out.print(" ({s})", .{problem.file});
        }

        const end = std.mem.indexOfScalar(u8, problem.why, '\n') orelse problem.why.len;

        try out.print(": {s}\n", .{problem.why[0..end]});
    }

    if (report.more > 0) {
        try out.print("  and {d} more\n", .{report.more});
    }
}

/// How the site's pages look on the release it would move to, when they were looked at.
pub fn write_pages(out: *std.Io.Writer, report: Report) !void {
    if (report.tests) |tests| written: {
        if (tests.not_run.len > 0) {
            try out.print("  its tests: not run, {s}\n", .{tests.not_run});
            break :written;
        }

        try out.print("  its tests: {d} pass on both", .{tests.passed});

        if (tests.failing > 0) {
            try out.print(", {d} fail only on the new release", .{tests.failing});
        }

        if (tests.broken > 0) {
            try out.print(", {d} fail on both", .{tests.broken});
        }

        try out.writeByte('\n');
    }

    const pages = report.pages orelse return;

    try out.print("  its pages: {d} the same, {d} changed, {d} broken", .{
        pages.same,
        pages.changed,
        pages.broken,
    });

    if (pages.left > 0) {
        try out.print(", {d} not looked at", .{pages.left});
    }

    try out.writeByte('\n');
}

/// The page of `report`, printed and opened in the person's browser: what each check found,
/// and both pictures of every page when they were looked at.
pub fn write_report(config: *const Config, out: *std.Io.Writer, report: Report) !void {
    // An earlier release wrote only the pages' page, under `pages`.
    const page = if (report.report.len > 0)
        report.report
    else if (report.pages) |pages| pages.report else "";

    if (page.len == 0) {
        return;
    }

    try out.print("  what each check found, in your browser: {s}\n", .{page});
    try out.flush();
    show(config, page);
}

/// `page` in the person's browser; nothing where there is no screen, or with
/// `PUBLR_NO_BROWSER`.
fn show(config: *const Config, page: []const u8) void {
    std.debug.assert(page.len > 0);

    if (config.environ.get("PUBLR_NO_BROWSER") != null) {
        return;
    }

    const screen = config.environ.get("DISPLAY") != null or
        config.environ.get("WAYLAND_DISPLAY") != null;
    const opener = switch (builtin.os.tag) {
        .macos => "open",
        .linux => if (screen) "xdg-open" else return,
        else => return,
    };
    var child = std.process.spawn(config.io, .{
        .argv = &.{ opener, page },
        .stdout = .ignore,
        .stderr = .ignore,
        // Dropped error: the page's path was printed; opening it is a convenience.
    }) catch return;

    // Dropped error: the same.
    _ = child.wait(config.io) catch return;
}

/// What works on it and a later release will not have, with what to write instead.
pub fn write_leaving(out: *std.Io.Writer, report: Report) !void {
    for (report.leaving) |one| {
        try out.print("  on its way out: {s}", .{one.where});

        if (one.line > 0) {
            try out.print(":{d}", .{one.line});
        }

        try out.print(" uses {s}, removed on {s}", .{ one.uses, one.removed_on });

        if (one.instead.len > 0) {
            try out.print("; write {s} instead", .{one.instead});
        }

        try out.writeByte('\n');
    }
}

test "pages looked at and what is on its way out are said" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();

    const report: Report = .{
        .publr = "0.11.0",
        .ok = true,
        .pages = .{
            .same = 9,
            .changed = 2,
        },
        .leaving = &.{.{
            .where = "apps/shop/content/index.publr",
            .line = 4,
            .uses = "Publr.build.get",
            .removed_on = "2028-01-01",
            .instead = "Publr.build.getEntry",
        }},
    };

    try write_pages(&out.writer, report);
    try write_leaving(&out.writer, report);
    try std.testing.expectEqualStrings(
        "  its pages: 9 the same, 2 changed, 0 broken\n" ++
            "  on its way out: apps/shop/content/index.publr:4 uses Publr.build.get, " ++
            "removed on 2028-01-01; write Publr.build.getEntry instead\n",
        out.written(),
    );
}

fn alike(problems: []const Problem, problem: Problem) u32 {
    var count: u32 = 0;

    for (problems) |one| {
        const same = one.kind == .page and problem.kind == .page and
            std.mem.eql(u8, one.file, problem.file) and std.mem.eql(u8, one.why, problem.why);

        count += @intFromBool(same);
    }

    return count;
}

test "a template that fails on every page it draws is said once" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();

    const page: Problem = .{
        .kind = .page,
        .where = "www:/a",
        .file = "content/[slug].publr",
        .why = "QueryRefused\n  at line 3",
    };
    var other = page;

    other.where = "www:/b";

    try write(&out.writer, .{
        .publr = "0.11.0",
        .ok = false,
        .problems = &.{ page, other },
    });
    try std.testing.expectEqualStrings(
        "  page www:/a and 1 more (content/[slug].publr): QueryRefused\n",
        out.written(),
    );
}
