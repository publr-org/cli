//! A new site started from what the person asked (`publr new <name> --for "<request>"`): the
//! preset that fits it, the marketplace plugins that fit it, and the plan the agent writes
//! before building, kept in the site's `.publr/plan.md`. The command answers; the agent and
//! the person decide: nothing here is installed.

const std = @import("std");
const Config = @import("config.zig").Config;
const presets = @import("presets.zig");
const versions = @import("versions.zig");

/// The plan's file, in the site's folder.
pub const file_path = ".publr/plan.md";
pub const request_len_max: u32 = 2000;
/// How long the marketplace is waited for, a second at a time.
const find_wait_s_max: u32 = 30;
const plugins_shown_max: u32 = 8;

/// The preset a request picks, with the answer it gives one of the preset's inputs.
pub const Pick = struct {
    preset: []const u8,
    label: []const u8,
    answer: ?presets.Answer = null,
};

/// The preset that fits `request`: one asking for an address when the request names a site
/// (a move), else the first, Publr's own pick when nobody chooses, its words input answered
/// with the request. Null with no presets.
pub fn fitting_preset(all: []const presets.Entry, request: []const u8) ?Pick {
    std.debug.assert(request.len > 0);

    if (all.len == 0) {
        return null;
    }

    if (address_in(request)) |address| {
        for (all) |preset| {
            for (preset.inputs) |input| {
                if (std.mem.eql(u8, input.name, "address")) {
                    return .{
                        .preset = preset.name,
                        .label = preset.label,
                        .answer = .{
                            .name = input.name,
                            .value = address,
                        },
                    };
                }
            }
        }
    }

    const first = all[0];

    for (first.inputs) |input| {
        if (input.multiline) {
            return .{
                .preset = first.name,
                .label = first.label,
                .answer = .{
                    .name = input.name,
                    .value = request,
                },
            };
        }
    }

    return .{
        .preset = first.name,
        .label = first.label,
    };
}

/// A web address the request names (`https://bakery.pl`, `www.bakery.pl`, `bakery.pl`), or
/// null. A word counts when it starts with a scheme, or has a dot between letters and ends
/// in a top-level name of two letters or more.
pub fn address_in(request: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, request, " \t\n\"'()<>,;");

    while (words.next()) |raw| {
        const word = std.mem.trimEnd(u8, raw, ".:!?");

        if (std.mem.startsWith(u8, word, "http://") or std.mem.startsWith(u8, word, "https://")) {
            return word;
        }

        const dot = std.mem.lastIndexOfScalar(u8, word, '.') orelse continue;
        const ending = word[dot + 1 ..];

        if (dot == 0 or ending.len < 2) {
            continue;
        }

        var letters = true;

        for (ending) |char| {
            letters = letters and std.ascii.isAlphabetic(char);
        }

        if (letters and std.ascii.isAlphanumeric(word[0]) and std.mem.indexOfScalar(u8, word, '@') == null) {
            return word;
        }
    }

    return null;
}

/// One marketplace plugin that fits.
pub const Plugin = struct {
    name: []const u8,
    label: []const u8 = "",
    summary: []const u8 = "",
    /// What it is not for, in the catalog's words; empty from a Publr before it said so.
    scope: []const u8 = "",
    requires: []const []const u8 = &.{},
    fit: f64 = 0,
};

/// What the marketplace answered.
pub const Found = union(enum) {
    plugins: []const Plugin,
    /// The site's Publr has no `plugin find` (a release before it).
    unavailable,
    /// It was asked and did not answer: why.
    failed: []const u8,
};

/// The marketplace plugins that fit `request`, asked through the site's Publr (`plugin find`,
/// queued work) and waited for.
pub fn find_plugins(config: *const Config, publr: []const u8, folder: []const u8, request: []const u8) Found {
    std.debug.assert(request.len > 0);

    const asked_text = quiet(config, publr, folder, &.{ "--as-admin", "plugin", "find", "--request", request }) catch |err| {
        return switch (err) {
            error.UnknownCommand => .unavailable,
            else => .{
                .failed = @errorName(err),
            },
        };
    };
    const Asked = struct {
        asked: []const u8,
    };
    const asked = std.json.parseFromSliceLeaky(Asked, config.arena, asked_text, .{
        .ignore_unknown_fields = true,
    }) catch return .{
        .failed = "its answer did not read",
    };
    var waited: u32 = 0;

    while (waited < find_wait_s_max) : (waited += 1) {
        const answer_text = quiet(config, publr, folder, &.{ "--as-admin", "job", "answer", "--id", asked.asked }) catch |err| {
            return .{
                .failed = @errorName(err),
            };
        };
        const Answer = struct {
            state: []const u8,
            problem: []const u8 = "",
            answer: ?struct {
                plugins: []const Plugin = &.{},
            } = null,
        };
        const answer = std.json.parseFromSliceLeaky(Answer, config.arena, answer_text, .{
            .ignore_unknown_fields = true,
        }) catch return .{
            .failed = "its answer did not read",
        };

        if (std.mem.eql(u8, answer.state, "done")) {
            const plugins = if (answer.answer) |landed| landed.plugins else &.{};

            return .{
                .plugins = plugins[0..@min(plugins.len, plugins_shown_max)],
            };
        }

        if (std.mem.eql(u8, answer.state, "failed")) {
            return .{
                .failed = if (answer.problem.len > 0) answer.problem else "it failed",
            };
        }

        std.Io.sleep(config.io, .fromSeconds(1), .awake) catch {};
    } else {
        return .{
            .failed = "it took too long to answer",
        };
    }
}

/// The site's Publr run for its answer, saying nothing when it fails: `UnknownCommand` when
/// this Publr has no such command.
fn quiet(config: *const Config, publr: []const u8, folder: []const u8, args: []const []const u8) ![]const u8 {
    var argv: std.ArrayList([]const u8) = .empty;

    try argv.append(config.arena, publr);
    try argv.appendSlice(config.arena, args);

    const result = try std.process.run(config.arena, config.io, .{
        .argv = argv.items,
        .cwd = .{
            .path = folder,
        },
    });

    if (!versions.succeeded(result.term)) {
        if (std.mem.indexOf(u8, result.stderr, "unknown command") != null or
            std.mem.indexOf(u8, result.stdout, "unknown command") != null)
        {
            return error.UnknownCommand;
        }

        return error.PublrFailed;
    }

    return result.stdout;
}

/// What the plan starts with.
pub const Plan = struct {
    site: []const u8,
    request: []const u8,
    pick: ?Pick,
    found: Found,
};

/// The plan as the agent first finds it: what was asked, what the command picked and found,
/// and the two parts the agent writes and agrees with the person before building.
pub fn render(writer: *std.Io.Writer, plan: Plan) !void {
    std.debug.assert(plan.request.len > 0);

    try writer.print("# Plan: {s}\n\nAsked for: \"{s}\"\n\n", .{ plan.site, plan.request });

    if (plan.pick) |pick| {
        try writer.print("Started from the {s} preset (`{s}`).\n\n", .{ pick.label, pick.preset });
    }

    try writer.writeAll("## Plugins that may fit\n\nThe website starter already has `pages`, for the site's pages; " ++
        "content types, settings, media and prices need no plugin. Install any other plugin " ++
        "only when the request names what it does.\n\n");

    switch (plan.found) {
        .plugins => |plugins| {
            if (plugins.len == 0) {
                try writer.writeAll("The marketplace has none for this; build what it needs.\n");
            }

            for (plugins) |plugin| {
                const label = if (plugin.label.len > 0) plugin.label else plugin.name;

                try writer.print("- {s} (`{s}`): {s}\n", .{ label, plugin.name, plugin.summary });

                if (plugin.scope.len > 0) {
                    try writer.print("  Scope: {s}\n", .{plugin.scope});
                }

                try writer.print("  `publr plugin install --name {s}`\n", .{plugin.name});
            }
        },
        .unavailable => try writer.writeAll("This site's Publr cannot ask the marketplace " ++
            "(no `plugin find`); `publr agents` says what it has.\n"),
        .failed => |why| try writer.print("The marketplace could not be asked ({s}); ask " ++
            "again with `publr plugin find --request \"...\"`.\n", .{why}),
    }

    try writer.writeAll(
        \\
        \\## What the visitor will see
        \\
        \\To write before building, then agree with the person: the pages, what each shows,
        \\what a visitor can do.
        \\
        \\## What the admin will see
        \\
        \\To write before building, then agree with the person: what they manage, where, and
        \\what each plugin adds.
        \\
    );
}

/// The plan written into the site's folder; its path.
pub fn write(config: *const Config, folder: []const u8, plan: Plan) ![]const u8 {
    std.debug.assert(folder.len > 0);

    var text: std.Io.Writer.Allocating = .init(config.arena);

    try render(&text.writer, plan);

    const path = try std.fs.path.join(config.arena, &.{ folder, file_path });

    try std.Io.Dir.cwd().createDirPath(config.io, std.fs.path.dirname(path).?);
    try std.Io.Dir.cwd().writeFile(config.io, .{
        .sub_path = path,
        .data = text.written(),
    });

    return path;
}

test "an address in the request picks the preset that asks for one" {
    const all = [_]presets.Entry{
        .{
            .name = "website",
            .label = "Website",
            .inputs = &.{.{
                .name = "describe",
                .label = "Describe it",
                .multiline = true,
            }},
        },
        .{
            .name = "move",
            .label = "Move my site",
            .inputs = &.{.{
                .name = "address",
                .label = "Its address",
            }},
        },
    };
    const moved = fitting_preset(&all, "Move my bakery from https://bakery.pl to Publr").?;

    try std.testing.expectEqualStrings("move", moved.preset);
    try std.testing.expectEqualStrings("https://bakery.pl", moved.answer.?.value);

    const made = fitting_preset(&all, "A bakery site with online orders").?;

    try std.testing.expectEqualStrings("website", made.preset);
    try std.testing.expectEqualStrings("describe", made.answer.?.name);
    try std.testing.expectEqualStrings("A bakery site with online orders", made.answer.?.value);
    try std.testing.expect(fitting_preset(&.{}, "anything") == null);
}

test "addresses are told from ordinary words" {
    try std.testing.expectEqualStrings("bakery.pl", address_in("move bakery.pl here").?);
    try std.testing.expectEqualStrings("www.shop.com", address_in("from www.shop.com.").?);
    try std.testing.expect(address_in("A shop. With orders, e.g. cakes") == null);
    try std.testing.expect(address_in("mail me at a@b.co") == null);
    try std.testing.expect(address_in("version 1.5 please") == null);
}

test "the plan says what was asked, what fits and what the agent writes next" {
    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();

    try render(&text.writer, .{
        .site = "bakery",
        .request = "A bakery with online orders",
        .pick = .{
            .preset = "website",
            .label = "Website",
        },
        .found = .{
            .plugins = &.{.{
                .name = "shop",
                .label = "Shop",
                .summary = "Products and orders.",
            }},
        },
    });

    const written = text.written();

    try std.testing.expect(std.mem.indexOf(u8, written, "Asked for: \"A bakery with online orders\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "plugin install --name shop") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "## What the visitor will see") != null);
}
