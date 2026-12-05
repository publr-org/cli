//! Presets, the kinds of app a project starts with (Publr's `preset` namespace): the list a
//! new project is offered, read from the Publr it would run, and one applied to a site, with
//! the first message for the person's AI tool.

const std = @import("std");
const Config = @import("config.zig").Config;
const Site = @import("sites.zig").Site;
const versions = @import("versions.zig");
const project = @import("project.zig");

/// One thing a preset asks the person.
pub const Input = struct {
    name: []const u8,
    label: []const u8,
    placeholder: []const u8 = "",
    required: bool = false,
    multiline: bool = false,
};

/// The person's answer to one input.
pub const Answer = struct {
    name: []const u8,
    value: []const u8,
};

/// One preset, as Publr lists it.
pub const Entry = struct {
    name: []const u8,
    label: []const u8,
    description: []const u8 = "",
    inputs: []const Input = &.{},
    app: []const u8 = "",
    plugins: []const []const u8 = &.{},
    steps: []const []const u8 = &.{},
};

/// What applying one answers.
pub const Applied = struct {
    app: []const u8,
    path: []const u8,
    /// The plugins' install, for `job answer`; empty with none.
    asked: []const u8 = "",
    steps: []const []const u8 = &.{},
    /// The first message for an AI tool, with the person's words in it.
    message: []const u8,
};

/// The presets a new project is offered, first the one picked when nobody chooses: from the
/// Publr it would run (the one chosen for every site, else the release Cloud runs).
pub fn list(config: *const Config) ![]const Entry {
    std.debug.assert(config.folder.len > 0);

    const publr = if (versions.chosen_for_all(config)) |chosen|
        try versions.resolve(config, chosen)
    else
        try versions.kept(config, try @import("compat.zig").cloud_release(config));
    // Publr reads presets as a site would, making `data/` where it runs: a folder in the
    // command's cache, never the caller's (Desktop runs from `/`, which is read-only).
    const cache = try @import("config.zig").cache_of(config.arena, config.environ);
    const scratch = try std.fs.path.join(config.arena, &.{ cache, "presets" });
    try std.Io.Dir.cwd().createDirPath(config.io, scratch);
    const result = try std.process.run(config.arena, config.io, .{
        .argv = &.{ publr, "--as-admin", "preset", "list" },
        .cwd = .{
            .path = scratch,
        },
    });

    if (!versions.succeeded(result.term)) {
        std.debug.print("publr: `publr presets` failed:\n{s}\n", .{result.stderr});
        return error.NoPresets;
    }

    const List = struct {
        presets: []const Entry,
    };
    const parsed = try std.json.parseFromSliceLeaky(List, config.arena, result.stdout, .{
        .ignore_unknown_fields = true,
    });

    if (parsed.presets.len == 0) {
        return error.NoPresets;
    }

    return parsed.presets;
}

/// `preset` added to `site` with the person's answers (any may be left out), through the
/// Publr it runs.
pub fn apply(config: *const Config, site: Site, preset: []const u8, answers: []const Answer) !Applied {
    std.debug.assert(preset.len > 0);
    std.debug.assert(site.folder.len > 0);

    const publr = try versions.binary_for(config, site);
    const sent = try std.json.Stringify.valueAlloc(config.arena, answers, .{});
    const words = [_][]const u8{ "--as-admin", "preset", "apply", "--preset", preset, "--answers", sent };
    const args: []const []const u8 = if (answers.len > 0) &words else words[0..5];
    const text = try project.run(config, publr, site.folder, args);

    return std.json.parseFromSliceLeaky(Applied, config.arena, text, .{
        .ignore_unknown_fields = true,
    });
}

test "an answer read as Publr writes it, unknown fields left aside" {
    const text =
        \\{ "app": "www", "path": "/", "plugins": [], "asked": "", "steps": ["Look"],
        \\  "message": "Set up.", "later": 1 }
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    const applied = try std.json.parseFromSliceLeaky(Applied, arena.allocator(), text, .{
        .ignore_unknown_fields = true,
    });

    try std.testing.expectEqualStrings("www", applied.app);
    try std.testing.expectEqualStrings("Set up.", applied.message);
    try std.testing.expectEqual(@as(usize, 1), applied.steps.len);
}
