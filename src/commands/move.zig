//! A site moving (`clone` brings one down, `deploy` sends one up), told as it goes: to the
//! site being filled, whose arrival page shows it (`.publr/arriving.json` in a folder here,
//! `POST /api/arriving` to a site elsewhere); and to whoever runs the command, as a line per
//! step with the bytes redrawn in a terminal, or with `--progress json` as one JSON line per
//! change and nothing else on stdout (Desktop, agents).

const std = @import("std");
const core = @import("../core.zig");

const Config = core.Config;

/// What a move is doing, as the arrival page and Desktop read it.
pub const Progress = struct {
    /// `down` (a clone) or `up` (a deploy).
    direction: []const u8 = "down",
    /// The site, by its short name.
    name: []const u8 = "",
    /// `packing`, `downloading`, `unpacking`, `starting` (down); `updating`, `packing`,
    /// `uploading`, `taking_in`, `starting` (up); then `ready`, or `failed`.
    phase: []const u8 = "packing",
    /// Up: moved to the Publr Cloud runs first, a step of its own.
    update_first: bool = false,
    done_bytes: u64 = 0,
    total_bytes: u64 = 0,
    elapsed_ms: u64 = 0,
    problem: []const u8 = "",
    /// The site's address, once it is known.
    address: []const u8 = "",
    /// Its admin's address, once it is known.
    admin: []const u8 = "",
    /// Up: the Cloud project, once made: its slug, its record's id and the host's id.
    slug: []const u8 = "",
    project: []const u8 = "",
    project_id: []const u8 = "",
    /// Where Done leads: into the admin, signed in (a one-time link).
    enter: []const u8 = "",
};

pub const Output = enum { terminal, json };

/// Where the site being filled reads the move.
pub const Target = union(enum) {
    /// No page: a Publr too old for one, or none asked.
    none,
    /// A folder here: its `.publr/arriving.json`.
    file: []const u8,
    /// A site elsewhere: its address and the arrival token.
    remote: struct {
        address: []const u8,
        token: []const u8,
    },
};

/// How often bytes are told: more often only redraws what nobody can read.
const bytes_every_ms: i64 = 250;
/// The terminal line, redrawn in place.
const line_width_max: usize = 72;

pub const Move = struct {
    config: *const Config,
    out: *std.Io.Writer,
    output: Output,
    target: Target = .none,
    progress: Progress = .{},
    began_ms: i64,
    told_ms: i64 = 0,
    /// The terminal holds a redrawn line that the next step's line starts after.
    redrawn: bool = false,

    pub fn begin(config: *const Config, out: *std.Io.Writer, output: Output, progress: Progress) Move {
        return .{
            .config = config,
            .out = out,
            .output = output,
            .progress = progress,
            .began_ms = core.server.now_ms(config.io),
        };
    }

    /// The next step: told at once, everywhere.
    pub fn step(move: *Move, phase: []const u8) void {
        std.debug.assert(phase.len > 0);

        move.progress.phase = phase;
        move.progress.done_bytes = 0;
        move.progress.total_bytes = 0;
        move.tell(true);
    }

    /// Bytes moved in the step: told a few times a second.
    pub fn bytes(move: *Move, done: u64, total: u64) void {
        std.debug.assert(done <= total or total == 0);

        move.progress.done_bytes = done;
        move.progress.total_bytes = total;
        move.tell(done == total);
    }

    /// The move stopped: `why` said on the page and to whoever runs it.
    pub fn fail(move: *Move, why: []const u8) void {
        std.debug.assert(why.len > 0);

        move.progress.phase = "failed";
        move.progress.problem = why;
        move.tell(true);
    }

    /// The site is in: the page leads into it through `enter`.
    pub fn ready(move: *Move, enter: []const u8) void {
        move.progress.enter = enter;
        move.progress.phase = "ready";
        move.tell(true);
    }

    pub fn tell(move: *Move, now: bool) void {
        const at = core.server.now_ms(move.config.io);

        if (!now and at - move.told_ms < bytes_every_ms) {
            return;
        }

        move.told_ms = at;
        move.progress.elapsed_ms = @intCast(@max(0, at - move.began_ms));

        const json = std.json.Stringify.valueAlloc(move.config.arena, move.progress, .{}) catch return;

        move.to_target(json);

        switch (move.output) {
            .json => {
                move.out.print("{s}\n", .{json}) catch return;
                move.out.flush() catch return;
            },
            .terminal => move.to_terminal(now),
        }
    }

    fn to_target(move: *Move, json: []const u8) void {
        std.debug.assert(json.len > 0);

        switch (move.target) {
            .none => {},
            .file => |folder| {
                const path = std.fs.path.join(move.config.arena, &.{ folder, record_path }) catch return;
                const own = std.fs.path.dirname(path) orelse return;

                std.Io.Dir.cwd().createDirPath(move.config.io, own) catch return;
                // Written whole and moved in place: the server never reads half a record.
                const writing = std.fmt.allocPrint(move.config.arena, "{s}.new", .{path}) catch return;

                std.Io.Dir.cwd().writeFile(move.config.io, .{
                    .sub_path = writing,
                    .data = json,
                }) catch return;
                std.Io.Dir.rename(std.Io.Dir.cwd(), writing, std.Io.Dir.cwd(), path, move.config.io) catch return;
            },
            .remote => |remote| {
                const base = std.mem.trimEnd(u8, remote.address, "/");
                const url = std.fmt.allocPrint(move.config.arena, "{s}/api/arriving", .{base}) catch return;

                _ = core.remote.post(move.config.io, move.config.arena, .{
                    .url = url,
                    .payload = json,
                    .token = remote.token,
                }) catch |err| {
                    std.log.debug("telling {s}: {t}", .{ base, err });
                };
            },
        }
    }

    /// A line per step; the bytes redrawn in place on the step's line.
    fn to_terminal(move: *Move, step_changed: bool) void {
        const p = move.progress;
        const out = move.out;

        if (step_changed and p.total_bytes == 0) {
            if (move.redrawn) out.writeAll("\n") catch return;
            move.redrawn = false;
            out.print("{s}\n", .{words_of(p)}) catch return;
            out.flush() catch return;
            return;
        }

        if (p.total_bytes == 0) {
            return;
        }

        var buffer: [line_width_max * 2]u8 = undefined;

        // Packing is told in ten-thousandths of the way, not bytes.
        if (std.mem.eql(u8, p.phase, "packing")) {
            const line = std.fmt.bufPrint(&buffer, "\r{s} {d}%", .{
                words_of(p),
                p.done_bytes * 100 / p.total_bytes,
            }) catch return;

            out.writeAll(line) catch return;
            out.flush() catch return;
            move.redrawn = true;
            return;
        }

        const small = p.total_bytes < 1024 * 1024;
        const unit = if (small) "KB" else "MB";
        const done = if (small) kilobytes(p.done_bytes) else megabytes(p.done_bytes);
        const total = if (small) kilobytes(p.total_bytes) else megabytes(p.total_bytes);
        const line = std.fmt.bufPrint(&buffer, "\r{s} {d:.1} {s} of {d:.1} {s} · {d}:{d:0>2}", .{
            words_of(p),
            done,
            unit,
            total,
            unit,
            p.elapsed_ms / 60_000,
            (p.elapsed_ms / 1000) % 60,
        }) catch return;

        out.writeAll(line) catch return;
        out.flush() catch return;
        move.redrawn = true;
    }
};

pub const record_path = ".publr/arriving.json";

fn kilobytes(count: u64) f64 {
    return @as(f64, @floatFromInt(count)) / 1024.0;
}

fn megabytes(count: u64) f64 {
    return @as(f64, @floatFromInt(count)) / (1024.0 * 1024.0);
}

/// A step as people read it.
fn words_of(p: Progress) []const u8 {
    const up = std.mem.eql(u8, p.direction, "up");
    const phase = p.phase;

    if (std.mem.eql(u8, phase, "failed")) return "It stopped.";
    if (std.mem.eql(u8, phase, "ready")) return "It is here.";
    if (std.mem.eql(u8, phase, "updating")) return "Updating to the Publr Cloud runs...";
    if (std.mem.eql(u8, phase, "packing")) return if (up) "Packing it here..." else "Packing it on its server...";
    if (std.mem.eql(u8, phase, "downloading")) return "Downloading";
    if (std.mem.eql(u8, phase, "uploading")) return "Uploading";
    if (std.mem.eql(u8, phase, "unpacking")) return "Taking it in...";
    if (std.mem.eql(u8, phase, "taking_in")) return "Publr Cloud is taking it in...";
    if (std.mem.eql(u8, phase, "starting")) return "Starting it...";

    return phase;
}

/// `--progress json` or `--progress terminal` among `args`, or the terminal by default; null
/// for anything else after `--progress`.
pub fn output_of(args: []const []const u8) ?Output {
    for (args, 0..) |arg, index| {
        if (!std.mem.eql(u8, arg, "--progress")) continue;
        if (index + 1 == args.len) return null;

        return std.meta.stringToEnum(Output, args[index + 1]);
    }

    return .terminal;
}

test "a move's progress words" {
    try std.testing.expectEqualStrings("Downloading", words_of(.{
        .phase = "downloading",
    }));
    try std.testing.expectEqualStrings("Packing it here...", words_of(.{
        .direction = "up",
        .phase = "packing",
    }));
    try std.testing.expectEqual(Output.json, output_of(&.{ "shop", "--progress", "json" }).?);
    try std.testing.expectEqual(Output.terminal, output_of(&.{"shop"}).?);
    try std.testing.expect(output_of(&.{ "shop", "--progress" }) == null);
}
