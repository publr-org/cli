//! `publr upgrade <name>...`: each site moved to the newest release its host runs, or to
//! `--to <release>` (`core/upgrade.zig`), once that release's check of a copy of it passes.
//! `--check` says what it would do and what would stop it, and changes nothing; `--prompt`
//! prints the work to do first, for an agent; `--anyway` moves with what would stop working;
//! `--yes` agrees to what a repair keeps aside, which is otherwise asked (or, without a
//! terminal to ask on, refused).

const std = @import("std");
const core = @import("../core.zig");

const Config = core.Config;
const Site = core.Site;
const upgrade = core.upgrade;
const compat = core.compat;
const site_check = core.site_check;

pub const Flags = struct {
    check: bool = false,
    /// With `check`: every page on both releases, in the person's browser.
    report: bool = false,
    prompt: bool = false,
    anyway: bool = false,
    yes: bool = false,
    /// The release to move to; empty for the newest one the site's host runs.
    to: []const u8 = "",
};

pub fn run(config: *const Config, out: *std.Io.Writer, sites: []Site, flags: Flags) !u8 {
    var failed: u8 = 0;

    for (sites) |*site| {
        const moved = one(config, out, site, flags) catch |err| blk: {
            try out.print("{s}: not upgraded ({s})\n", .{ site.name, reason_of(err) });
            break :blk false;
        };

        if (!moved) {
            failed = 1;
        }

        try out.flush();
    }

    return failed;
}

/// False when something stops it, said already.
fn one(config: *const Config, out: *std.Io.Writer, site: *Site, flags: Flags) !bool {
    const chosen = try upgrade.plan_to(config, site.*, flags.to);
    const from = chosen.version.runs;

    if (!chosen.needed()) {
        try out.print("{s}: up to date (Publr {s})\n", .{ site.name, chosen.to });
        return true;
    }

    if (!chosen.repair and core.versions.newer(chosen.to, from)) {
        try out.print("{s}: runs Publr {s}, newer than {s}\n", .{ site.name, from, chosen.to });
        return false;
    }

    if (flags.prompt) {
        return prompt(config, out, site.*, chosen);
    }

    try out.print("{s}: {s}{s} to Publr {s}\n", .{
        site.name,
        if (std.mem.eql(u8, from, compat.development)) "" else "Publr ",
        from,
        chosen.to,
    });
    try out.flush();

    if (chosen.repair) {
        try out.print("  Publr {s} cannot open its database as it is; it is repaired:\n", .{chosen.to});

        for (chosen.changes) |line| try out.print("    {s}\n", .{line});
    }

    for (chosen.left_out) |line| try out.print("  kept aside, in the backup: {s}\n", .{line});

    if (flags.check) {
        return check(config, out, site.*, chosen, flags.report);
    }

    const agreed = flags.yes or chosen.left_out.len == 0 or try ask(config, out);
    var found: site_check.Report = .{
        .publr = chosen.to,
        .ok = true,
    };

    upgrade.run(config, site, chosen, .{
        .accept_left_out = agreed,
        .anyway = flags.anyway,
        .report = &found,
    }) catch |err| {
        if (err != upgrade.Error.WouldBreak) {
            return err;
        }

        try stopped(out, site.*, found);
        return false;
    };
    try out.print("{s}: now runs Publr {s}\n", .{ site.name, chosen.to });

    return true;
}

fn check(
    config: *const Config,
    out: *std.Io.Writer,
    site: Site,
    chosen: upgrade.Plan,
    with_pages: bool,
) !bool {
    if (chosen.repair) {
        return true;
    }

    const report = try site_check.run(config, site, chosen.to, .{
        .report = with_pages,
    }) orelse {
        try out.print("  Publr {s} cannot check a copy of the site (0.11 and later do); it " ++
            "opens its database\n", .{chosen.to});
        return true;
    };

    if (!report.ok) {
        try stopped(out, site, report);
        try site_check.write_pages(out, report);
        try site_check.write_report(config, out, report);
        return false;
    }

    for (report.plugins) |moved| {
        if (std.mem.eql(u8, moved.from, moved.to)) {
            try out.print("  plugin {s} {s} is built again for this Publr\n", .{ moved.name, moved.to });
        } else {
            try out.print("  plugin {s} moves from {s} to {s}\n", .{ moved.name, moved.from, moved.to });
        }

        for (moved.asks) |asked| {
            try out.print("    it asks, and waits for you: {s}\n", .{asked});
        }
    }

    try out.print("  ready: on a copy, its plugins ({d}) and its pages and islands ({d}) work\n", .{
        report.plugins_checked,
        report.pages_checked,
    });
    try site_check.write_pages(out, report);
    try site_check.write_leaving(out, report);
    try site_check.write_report(config, out, report);

    return true;
}

fn stopped(out: *std.Io.Writer, site: Site, report: site_check.Report) !void {
    try out.print("{s}: not upgraded. On a copy, Publr {s} would stop these working:\n", .{
        site.name,
        report.publr,
    });
    try site_check.write(out, report);
    try out.print("  `publr upgrade {s} --prompt` prints the work for your agent" ++
        "{s}\n", .{
        site.name,
        if (report.passable()) "; --anyway upgrades all the same" else "",
    });
}

/// Only the prompt on stdout, so it can be handed on; nothing to do says so on stderr.
fn prompt(config: *const Config, out: *std.Io.Writer, site: Site, chosen: upgrade.Plan) !bool {
    const report = try site_check.run(config, site, chosen.to, .{}) orelse {
        std.debug.print("{s}: Publr {s} cannot check a copy of the site (0.11 and later do)\n", .{
            site.name,
            chosen.to,
        });
        return false;
    };

    if (report.ok) {
        std.debug.print("{s}: nothing to do first; `publr upgrade {s}` moves it to Publr {s}\n", .{
            site.name,
            site.name,
            chosen.to,
        });
        return true;
    }

    try out.writeAll(report.prompt);

    return true;
}

/// Whether the person agrees, asked on the terminal; no terminal is no.
fn ask(config: *const Config, out: *std.Io.Writer) !bool {
    const stdin = std.Io.File.stdin();

    if (!(stdin.isTty(config.io) catch false)) {
        return false;
    }

    try out.print("Keep those aside and upgrade? [y/N] ", .{});
    try out.flush();

    var buffer: [16]u8 = undefined;
    var reader = stdin.reader(config.io, &buffer);
    const answer = reader.interface.takeDelimiterExclusive('\n') catch return false;

    return answer.len > 0 and (answer[0] == 'y' or answer[0] == 'Y');
}

fn reason_of(err: anyerror) []const u8 {
    return switch (err) {
        error.ChosenForAll => "every site runs the Publr chosen with `publr config publr`; " ++
            "`publr config publr --unset` first",
        error.RepairUnavailable => "that Publr cannot repair it yet; a later release can",
        error.RepairRefused => "its database cannot be repaired, see above",
        error.CheckFailed => "its check did not run, see above",
        error.NeedsConsent => "something would be kept aside: run it again with --yes to agree",
        else => @errorName(err),
    };
}
