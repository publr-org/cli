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
    /// How the agent's first message says the answer: `{answer}` is where it goes.
    said: []const u8 = answer_mark,
};

/// Where an answer goes in an input's `said`.
pub const answer_mark = "{answer}";

/// One question as Publr's `preset list` asks it; read into an `Input`.
const Question = struct {
    name: []const u8,
    label: []const u8,
    /// `words` (several lines), `line` or `address`.
    kind: []const u8 = "line",
    required: bool = false,
    placeholder: []const u8 = "",
    said: []const u8 = answer_mark,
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
        // A release before presets has none to offer: nothing failed.
        if (std.mem.indexOf(u8, result.stderr, "unknown command") != null) {
            return error.NoPresets;
        }

        std.debug.print("publr: `publr presets` failed:\n{s}\n", .{result.stderr});
        return error.NoPresets;
    }

    return read_list(config.arena, result.stdout);
}

/// The presets in `preset list`'s answer, each question read as an input.
pub fn read_list(arena: std.mem.Allocator, text: []const u8) ![]const Entry {
    const Listed = struct {
        name: []const u8,
        label: []const u8,
        description: []const u8 = "",
        app: []const u8 = "",
        plugins: []const []const u8 = &.{},
        steps: []const []const u8 = &.{},
        questions: []const Question = &.{},
    };
    const List = struct {
        presets: []const Listed,
    };
    const parsed = try std.json.parseFromSliceLeaky(List, arena, text, .{
        .ignore_unknown_fields = true,
    });

    if (parsed.presets.len == 0) {
        return error.NoPresets;
    }

    const entries = try arena.alloc(Entry, parsed.presets.len);

    for (parsed.presets, entries) |listed, *entry| {
        const inputs = try arena.alloc(Input, listed.questions.len);

        for (listed.questions, inputs) |question, *input| {
            input.* = .{
                .name = question.name,
                .label = question.label,
                .placeholder = question.placeholder,
                .required = question.required,
                .multiline = std.mem.eql(u8, question.kind, "words"),
                .said = question.said,
            };
        }

        entry.* = .{
            .name = listed.name,
            .label = listed.label,
            .description = listed.description,
            .inputs = inputs,
            .app = listed.app,
            .plugins = listed.plugins,
            .steps = listed.steps,
        };
    }

    return entries;
}

/// The person's words for the agent's first message (`ask`): each answer as its input's
/// `said` puts it, in the preset's order, joined by commas; unknown names left out.
pub fn ask_of(arena: std.mem.Allocator, inputs: []const Input, answers: []const Answer) ![]const u8 {
    var words: std.ArrayList(u8) = .empty;

    for (inputs) |input| {
        for (answers) |answer| {
            if (!std.mem.eql(u8, answer.name, input.name) or answer.value.len == 0) {
                continue;
            }

            if (words.items.len > 0) {
                try words.appendSlice(arena, ", ");
            }

            try words.appendSlice(arena, try std.mem.replaceOwned(u8, arena, input.said, answer_mark, answer.value));
        }
    }

    return words.items;
}

/// `preset` added to `site` with the person's answers (any may be left out), through the
/// Publr it runs.
pub fn apply(config: *const Config, site: Site, preset: []const u8, answers: []const Answer) !Applied {
    std.debug.assert(preset.len > 0);
    std.debug.assert(site.folder.len > 0);

    const publr = try versions.binary_for(config, site);
    // What the preset asks, from the Publr the site runs, says how each answer is put.
    var inputs: []const Input = &.{};

    if (answers.len > 0) {
        const listed = try project.run(config, publr, site.folder, &.{ "--as-admin", "preset", "list" });

        for (try read_list(config.arena, listed)) |entry| {
            if (std.mem.eql(u8, entry.name, preset)) {
                inputs = entry.inputs;
            }
        }
    }

    const ask = try ask_of(config.arena, inputs, answers);
    const words = [_][]const u8{ "--as-admin", "preset", "apply", "--preset", preset, "--ask", ask };
    const args: []const []const u8 = if (ask.len > 0) &words else words[0..5];
    const text = try project.run(config, publr, site.folder, args);

    return std.json.parseFromSliceLeaky(Applied, config.arena, text, .{
        .ignore_unknown_fields = true,
    });
}

test "Publr's questions read as inputs, answers put as each says" {
    const text =
        \\{ "presets": [ { "name": "move", "label": "Move my site", "questions": [
        \\  { "name": "address", "label": "Its address", "kind": "address", "said": "the old site is at {answer}" },
        \\  { "name": "built_with", "label": "Built with", "kind": "words", "said": "it is built with {answer}" } ] } ] }
    ;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    const entries = try read_list(arena.allocator(), text);

    try std.testing.expectEqual(@as(usize, 2), entries[0].inputs.len);
    try std.testing.expect(entries[0].inputs[1].multiline);

    const ask = try ask_of(arena.allocator(), entries[0].inputs, &.{
        .{
            .name = "built_with",
            .value = "WordPress",
        },
        .{
            .name = "address",
            .value = "https://bakery.pl",
        },
        .{
            .name = "nothing",
            .value = "x",
        },
    });

    try std.testing.expectEqualStrings("the old site is at https://bakery.pl, it is built with WordPress", ask);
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
