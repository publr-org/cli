//! `publr report`: what went wrong (or right) in a session, packed into one file here for
//! the person to see, and sent to Publr (reports.publr.app) only when they agree:
//! `publr report --send <file>`. In it: their words and the agent's own account, the agent's
//! transcript (found for Claude Code and Codex, or `--transcript`), what the site's Publr
//! logged of the session, the site's structure, its content anonymised (`report/anonymise.zig`),
//! its apps and plugins as files, and the versions. Secrets, emails and this computer's home
//! folder are taken out everywhere; no media goes.

const std = @import("std");
const core = @import("../core.zig");
const anonymise = @import("report/anonymise.zig");

const Config = core.Config;

pub const default_inbox = "https://reports.publr.app/reports";
/// The most a report may be, compressed: what reports.publr.app takes.
const sent_bytes_max: u64 = 32 << 20;
/// The most of a transcript kept: its end, where a session usually went wrong.
const transcript_bytes_max: usize = 48 << 20;
/// A site's file kept up to this; the whole site's files up to `files_bytes_max`.
const file_bytes_max: usize = 1 << 20;
const files_bytes_max: usize = 8 << 20;
const answer_bytes_max: usize = 8 << 20;
/// Content types read, and the newest records of each.
const types_max: usize = 100;
const records_per_type = "50";

pub const usage =
    \\usage: publr report ["<what happened, in the person's words>"] [--notes <file>|-]
    \\                    [--transcript <file>]
    \\       publr report --send <file>
    \\
    \\Packs this session into one file in .publr/reports/ and says what is in it. Nothing is
    \\sent until the person agrees: then `publr report --send <file>` sends it to Publr
    \\(reports.publr.app) and answers its id. Run by a person in a terminal, it asks there.
    \\
    \\In it: the words given; the agent's notes (--notes, `-` for stdin); the agent's
    \\transcript (Claude Code and Codex found on their own, any other with --transcript);
    \\what the site's Publr logged (`activity list`); the site's content types, taxonomies,
    \\roles and plugins; each type's newest 50 records; its apps and plugins as files; the
    \\versions. Content keeps its shape only: what people wrote becomes x's, emails and
    \\addresses example ones, passwords and places go. Taken out everywhere: secrets and
    \\tokens, emails, this computer's home folder. Never media.
    \\
    \\The session's branch counts: `publr --env <branch> report`, or on this computer the
    \\branch the site's address shows. Its structure, records and log are read from it, and
    \\its apps and plugins come beside the site's.
    \\
    \\An agent, when the person wants to report a problem or give feedback: write your notes
    \\first, honestly and briefly: what the person asked; what you did, in order; what did
    \\not work and how you got around it (commands, errors, `publr find` searches that found
    \\nothing useful); what you looked for and did not find; anything that was surprisingly
    \\good. Then `publr report "<their words>" --notes <your notes file>`, show the person
    \\what it says, and send only when they say yes.
    \\
;

const Asked = struct {
    words: []const u8 = "",
    notes: ?[]const u8 = null,
    transcript: ?[]const u8 = null,
    send: ?[]const u8 = null,
};

/// A file in the report: its name inside, and what it holds.
const Part = struct {
    name: []const u8,
    bytes: []const u8,
    /// Shown in the summary.
    about: []const u8,
};

pub fn run(
    init: std.process.Init,
    config: *const Config,
    address: ?[]const u8,
    env: ?[]const u8,
    cli_version: []const u8,
    words: []const []const u8,
) !u8 {
    const arena = config.arena;

    if (words.len == 1 and (std.mem.eql(u8, words[0], "--help") or std.mem.eql(u8, words[0], "-h"))) {
        var help_buffer: [4096]u8 = undefined;
        var help = std.Io.File.stdout().writerStreaming(init.io, &help_buffer);
        try help.interface.writeAll(usage);
        try help.interface.flush();
        return 0;
    }

    const asked = parse(words) orelse {
        std.debug.print("{s}", .{usage});
        return 2;
    };

    if (asked.send) |file| {
        return send(init, arena, file);
    }

    var parts: std.ArrayList(Part) = .empty;
    const home = init.environ_map.get("HOME") orelse "";
    const here = try std.process.currentPathAlloc(init.io, arena);
    const site_folder = if (address == null) try core.sites.around(init.io, arena, here) else null;
    const agent = agent_of(init.environ_map);

    // The person's words and the agent's notes.
    const notes = if (asked.notes) |path| try read_notes(init, arena, path) else "";

    // The agent's transcript.
    const transcript = try find_transcript(init, arena, asked.transcript, home);
    if (transcript) |found| {
        const text = try redact(arena, found.text, home);
        try parts.append(arena, .{
            .name = try std.fmt.allocPrint(arena, "transcript-{s}.jsonl", .{found.agent}),
            .bytes = text,
            .about = try std.fmt.allocPrint(arena, "the {s} transcript, {s}", .{ found.agent, found.path_shown }),
        });
    }

    // What the site's Publr says: its structure, its content anonymised, its log.
    var site_version: []const u8 = "";
    var site_binary: Binary = .{};
    var content_records: u32 = 0;
    // The branch the session works on: `--env`, else on this computer the one the site's
    // address shows (`branch create` makes it so). Reads go to it; its files come too.
    var branch: ?[]const u8 = env;
    if (address != null or site_folder != null) {
        const publr = if (site_folder) |folder| blk: {
            const site = try core.sites.load(config, folder, folder);
            break :blk try core.versions.binary_for(config, site);
        } else null;

        if (publr) |binary| {
            site_version = version_of(init, arena, binary);
            site_binary = try binary_of(init, arena, binary, home);
        }

        var site: Site = .{
            .init = init,
            .arena = arena,
            .publr = publr,
            .folder = site_folder,
            .address = address,
            .env = env,
        };

        if (branch == null and address == null) {
            branch = session_branch(site);
            site.env = branch;
        }
        const reads = [_]struct { name: []const u8, about: []const u8, words: []const []const u8 }{
            .{ .name = "structure/content_types.json", .about = "content types", .words = &.{ "content_type", "list" } },
            .{ .name = "structure/taxonomies.json", .about = "taxonomies", .words = &.{ "taxonomy", "list" } },
            .{ .name = "structure/roles.json", .about = "roles", .words = &.{ "role", "list" } },
            .{ .name = "structure/plugins.json", .about = "plugins", .words = &.{ "plugin", "list" } },
        };
        var type_list: []const u8 = "";

        for (reads) |read| {
            const answer = site.ask(read.words);
            if (answer.len == 0) continue;
            if (std.mem.eql(u8, read.name, "structure/content_types.json")) type_list = answer;
            try parts.append(arena, .{
                .name = read.name,
                .bytes = try redact(arena, answer, home),
                .about = read.about,
            });
        }

        // Each type's records, anonymised by its fields; the fields also anonymise the log.
        var types: std.StringHashMapUnmanaged([]const anonymise.Field) = .empty;
        content_records = try add_content(site, type_list, home, &types, &parts);

        const log = site.ask(&.{ "activity", "list", "--limit", "200" });
        if (log.len > 0) {
            try parts.append(arena, .{
                .name = "activity.json",
                .bytes = try redact(arena, try anonymise.activity(arena, log, &types), home),
                .about = "what the site's Publr logged, newest 200, anonymised",
            });
        }
    }

    // The site's own files: what an agent builds.
    var files_kept: u32 = 0;
    var branch_files: u32 = 0;
    if (site_folder) |folder| {
        files_kept = try add_site_files(init, arena, folder, "site", home, &parts);

        if (branch) |name| {
            branch_files = try add_branch_files(init, arena, folder, name, home, &parts);
        }
    }

    const now_ms = std.Io.Clock.real.now(init.io).toMilliseconds();
    const about_text = try std.json.Stringify.valueAlloc(arena, .{
        .format = "publr-report/1",
        .made_ms = now_ms,
        .words = asked.words,
        .notes = try redact(arena, notes, home),
        .agent = agent,
        .versions = .{
            .publr_command = cli_version,
            .publr = site_version,
            .desktop = desktop_version(init, arena),
            .os = @tagName(@import("builtin").os.tag),
        },
        // A build of a work in progress prints the version it started from: which file ran,
        // and when it was built, tell them apart.
        .binaries = .{
            .publr_command = try binary_of(
                init,
                arena,
                try std.process.executablePathAlloc(init.io, arena),
                home,
            ),
            .publr = site_binary,
        },
        .site = if (address) |a| a else if (site_folder) |f| std.fs.path.basename(f) else "",
        .branch = branch orelse "",
        .elsewhere = address != null,
    }, .{
        .whitespace = .indent_2,
    });

    try parts.insert(arena, 0, .{
        .name = "report.json",
        .bytes = about_text,
        .about = "the words, the notes, the agent and the versions",
    });

    // Written where the agent can show it, in the folder it works in.
    const dir_path = try std.fs.path.join(arena, &.{ site_folder orelse here, ".publr", "reports" });
    try std.Io.Dir.cwd().createDirPath(init.io, dir_path);
    const file_path = try std.fmt.allocPrint(arena, "{s}/report-{d}.tar.gz", .{ dir_path, @divFloor(now_ms, 1000) });
    const size = try write_pack(init.io, file_path, parts.items);

    var out_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    const out = &stdout.interface;

    try out.print("Packed, not sent: {s} ({d} KiB)\n\nIn it:\n", .{ file_path, @max(1, size / 1024) });
    for (parts.items) |part| {
        if (std.mem.startsWith(u8, part.name, "site/") or std.mem.startsWith(u8, part.name, "content/")) continue;
        if (std.mem.startsWith(u8, part.name, "branch/")) continue;
        try out.print("  {s:<32} {s}, {d} KiB\n", .{ part.name, part.about, (part.bytes.len + 1023) / 1024 });
    }
    if (content_records > 0) try out.print("  {s:<32} each type's newest records, anonymised: {d} records\n", .{ "content/", content_records });
    if (files_kept > 0) try out.print("  {s:<32} the site's apps and plugins, {d} files\n", .{ "site/", files_kept });
    if (branch_files > 0) try out.print("  {s:<32} the branch {s}: its apps and plugins, {d} files\n", .{
        "branch/",
        branch.?,
        branch_files,
    });
    if (branch) |name| try out.print("  (structure, content and log read from the branch {s})\n", .{name});
    if (transcript == null) {
        try out.writeAll("  (no transcript found: pass one with --transcript <file>)\n");
    }
    try out.writeAll("\nTaken out: secrets and tokens, emails, this computer's home folder. Content keeps " ++
        "its shape only: what people wrote becomes x's, emails and addresses example ones. No media.\n");

    if (agent.len > 0 or !interactive(init.io)) {
        try out.print("\nAsk the person whether to send it. If they agree: publr report --send {s}\n", .{file_path});
        try out.flush();
        return 0;
    }

    try out.writeAll("\nSend it to Publr? [y/N] ");
    try out.flush();

    var in_buffer: [64]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(init.io, &in_buffer);
    const line = stdin.interface.takeDelimiterExclusive('\n') catch "";
    const yes = std.mem.eql(u8, std.mem.trim(u8, line, " \r\t"), "y") or
        std.ascii.eqlIgnoreCase(std.mem.trim(u8, line, " \r\t"), "yes");

    if (!yes) {
        try out.print("Not sent. It stays in {s}.\n", .{file_path});
        try out.flush();
        return 0;
    }

    try out.flush();
    return send(init, arena, file_path);
}

fn parse(words: []const []const u8) ?Asked {
    var asked: Asked = .{};
    var index: usize = 0;

    while (index < words.len) : (index += 1) {
        const word = words[index];
        const valued = index + 1 < words.len;

        if (std.mem.eql(u8, word, "--notes") and valued) {
            index += 1;
            asked.notes = words[index];
        } else if (std.mem.eql(u8, word, "--transcript") and valued) {
            index += 1;
            asked.transcript = words[index];
        } else if (std.mem.eql(u8, word, "--send") and valued) {
            index += 1;
            asked.send = words[index];
        } else if (std.mem.startsWith(u8, word, "-")) {
            return null;
        } else if (asked.words.len == 0) {
            asked.words = word;
        } else {
            return null;
        }
    }

    return asked;
}

fn interactive(io: std.Io) bool {
    return (std.Io.File.stdin().isTty(io) catch false) and (std.Io.File.stdout().isTty(io) catch false);
}

/// The agent running this, from what each sets in its commands' environment.
fn agent_of(env: *const std.process.Environ.Map) []const u8 {
    if (env.get("CLAUDECODE") != null or env.get("CLAUDE_CODE_SESSION_ID") != null) return "claude-code";
    if (env.get("CODEX_THREAD_ID") != null or env.get("CODEX_SANDBOX") != null) return "codex";
    if (env.get("CURSOR_AGENT") != null or env.get("CURSOR_TRACE_ID") != null) return "cursor";
    if (env.get("GEMINI_CLI") != null) return "gemini";
    if (env.get("AI_AGENT")) |name| return if (name.len > 0) name else "agent";
    return "";
}

fn read_notes(init: std.process.Init, arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    if (std.mem.eql(u8, path, "-")) {
        var buffer: [4096]u8 = undefined;
        var stdin = std.Io.File.stdin().readerStreaming(init.io, &buffer);
        return stdin.interface.allocRemaining(arena, .limited(file_bytes_max)) catch "";
    }

    return std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(file_bytes_max)) catch |err| {
        std.debug.print("publr report: {s}: {t}\n", .{ path, err });
        return err;
    };
}

const Transcript = struct {
    agent: []const u8,
    text: []const u8,
    path_shown: []const u8,
};

/// The session's transcript: the one given, else Claude Code's by its session id, else
/// Codex's by its thread id.
fn find_transcript(
    init: std.process.Init,
    arena: std.mem.Allocator,
    given: ?[]const u8,
    home: []const u8,
) !?Transcript {
    if (given) |path| {
        return .{
            .agent = "agent",
            .text = try read_tail(init.io, arena, path),
            .path_shown = try shown(arena, path, home),
        };
    }

    if (home.len == 0) return null;

    if (init.environ_map.get("CLAUDE_CODE_SESSION_ID")) |id| {
        const name = try std.fmt.allocPrint(arena, "{s}.jsonl", .{id});
        const root = try std.fs.path.join(arena, &.{ home, ".claude", "projects" });
        if (try find_file(init.io, arena, root, name, 2)) |path| {
            return .{
                .agent = "claude-code",
                .text = try read_tail(init.io, arena, path),
                .path_shown = try shown(arena, path, home),
            };
        }
    }

    if (init.environ_map.get("CODEX_THREAD_ID")) |id| {
        const root = try std.fs.path.join(arena, &.{ home, ".codex", "sessions" });
        if (try find_file(init.io, arena, root, id, 5)) |path| {
            return .{
                .agent = "codex",
                .text = try read_tail(init.io, arena, path),
                .path_shown = try shown(arena, path, home),
            };
        }
    }

    return null;
}

fn shown(arena: std.mem.Allocator, path: []const u8, home: []const u8) ![]const u8 {
    if (home.len > 0 and std.mem.startsWith(u8, path, home)) {
        return std.fmt.allocPrint(arena, "~{s}", .{path[home.len..]});
    }
    return path;
}

/// The first file under `root`, at most `depth` folders down, whose name holds `part` and
/// ends in `.jsonl`.
fn find_file(io: std.Io, arena: std.mem.Allocator, root: []const u8, part: []const u8, depth: usize) !?[]const u8 {
    var dir = std.Io.Dir.cwd().openDir(io, root, .{
        .iterate = true,
    }) catch return null;
    defer dir.close(io);

    var walker = try dir.walk(arena);
    defer walker.deinit();

    while (walker.next(io) catch null) |entry| {
        if (entry.depth() > depth) continue;
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.basename, ".jsonl")) continue;
        if (std.mem.indexOf(u8, entry.basename, part) == null) continue;
        return try std.fs.path.join(arena, &.{ root, entry.path });
    }

    return null;
}

/// A file, or its last `transcript_bytes_max` from a line's start when it is longer.
fn read_tail(io: std.Io, arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    var file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);

    var buffer: [64 << 10]u8 = undefined;
    var reader = file.reader(io, &buffer);
    const size = try reader.getSize();

    if (size > transcript_bytes_max) {
        try reader.seekTo(size - transcript_bytes_max);
    }

    const text = try reader.interface.allocRemaining(arena, .limited(transcript_bytes_max + 1));

    if (size > transcript_bytes_max) {
        const start = (std.mem.indexOfScalar(u8, text, '\n') orelse 0) + 1;
        return text[@min(start, text.len)..];
    }

    return text;
}

/// What the site's Publr answers to `words`: the site on this computer run in its folder as
/// its administrator, or the site elsewhere as this device.
/// The site a report reads: on this computer, its Publr run in its folder as its
/// administrator; elsewhere, asked as this device.
const Site = struct {
    init: std.process.Init,
    arena: std.mem.Allocator,
    publr: ?[]const u8,
    folder: ?[]const u8,
    address: ?[]const u8,
    env: ?[]const u8,

    /// What the site answers to `words`; empty when it refuses or cannot be asked.
    fn ask(site: Site, words: []const []const u8) []const u8 {
        return site.ask_or_fail(words) catch "";
    }

    fn ask_or_fail(site: Site, words: []const []const u8) ![]const u8 {
        if (site.address) |address| {
            var answer: std.Io.Writer.Allocating = .init(site.arena);
            const code = try core.remote.forward(site.init, address, words, site.env, &answer.writer);
            return if (code == 0) answer.written() else "";
        }

        const env: []const []const u8 = if (site.env) |name| &.{ "--env", name } else &.{};
        const argv = try std.mem.concat(site.arena, []const u8, &.{ &.{site.publr.?}, env, &.{"--as-admin"}, words });
        const result = try std.process.run(site.arena, site.init.io, .{
            .argv = argv,
            .cwd = .{
                .path = site.folder.?,
            },
            .stdout_limit = .limited(answer_bytes_max),
            .stderr_limit = .limited(64 << 10),
        });

        return if (core.versions.succeeded(result.term)) result.stdout else "";
    }
};

/// The branch the site's address shows on this computer (its `address` alias): the one a
/// session made with `branch create`, where its work is. Null when the address shows the
/// site itself, or the site cannot say.
fn session_branch(site: Site) ?[]const u8 {
    std.debug.assert(site.address == null);

    const Listed = struct {
        copies: []const struct {
            name: []const u8,
            kind: []const u8 = "",
            aliases: []const []const u8 = &.{},
        } = &.{},
    };
    const answer = site.ask(&.{ "branch", "list" });
    // An answer that does not read names no branch: the report goes on without one.
    const listed = std.json.parseFromSliceLeaky(Listed, site.arena, answer, .{
        .ignore_unknown_fields = true,
    }) catch return null;

    for (listed.copies) |copy| {
        if (!std.mem.eql(u8, copy.kind, "branch")) continue;

        for (copy.aliases) |alias| {
            if (std.mem.eql(u8, alias, "address")) return copy.name;
        }
    }

    return null;
}

/// The branch `name`'s `publr.zon`, apps and plugins as files under `branch/<name>/`, from
/// its folder under the site's (`data/branches/<name>`).
fn add_branch_files(
    init: std.process.Init,
    arena: std.mem.Allocator,
    folder: []const u8,
    name: []const u8,
    home: []const u8,
    parts: *std.ArrayList(Part),
) !u32 {
    std.debug.assert(name.len > 0);

    // A name with a separator would reach outside `data/branches`.
    if (std.mem.indexOfAny(u8, name, "/\\") != null or std.mem.eql(u8, name, "..")) return 0;

    const inside = try std.fs.path.join(arena, &.{ folder, "data", "branches", name });
    const prefix = try std.fmt.allocPrint(arena, "branch/{s}", .{name});

    return add_site_files(init, arena, inside, prefix, home, parts);
}

/// Each content type's newest records with their documents, anonymised by its fields, as
/// `content/<type>.json`; `types` keeps the fields by handle. Answers how many records.
fn add_content(
    site: Site,
    type_list: []const u8,
    home: []const u8,
    types: *std.StringHashMapUnmanaged([]const anonymise.Field),
    parts: *std.ArrayList(Part),
) !u32 {
    const arena = site.arena;
    const Listed = struct {
        types: []const struct {
            handle: []const u8,
        } = &.{},
    };
    const listed = std.json.parseFromSliceLeaky(Listed, arena, type_list, .{
        .ignore_unknown_fields = true,
    }) catch return 0;
    var total: u32 = 0;

    for (listed.types[0..@min(listed.types.len, types_max)]) |listed_type| {
        const handle = listed_type.handle;
        const fields = try anonymise.fields_of(arena, site.ask(&.{ "content_type", "get", "--type", handle }));
        try types.put(arena, handle, fields);

        const answer = site.ask(&.{ "record", "list", "--type", handle, "--documents", "true", "--limit", records_per_type });
        if (answer.len == 0) continue;

        const clean = try anonymise.records(arena, answer, fields);
        const count = std.mem.count(u8, clean, "\"type_id\"");
        if (count == 0) continue;

        total += @intCast(count);
        try parts.append(arena, .{
            .name = try std.fmt.allocPrint(arena, "content/{s}.json", .{handle}),
            .bytes = try redact(arena, clean, home),
            .about = "",
        });
    }

    return total;
}

fn version_of(init: std.process.Init, arena: std.mem.Allocator, binary: []const u8) []const u8 {
    const result = std.process.run(arena, init.io, .{
        .argv = &.{ binary, "--version" },
    }) catch return "";
    return std.mem.trim(u8, result.stdout, " \r\n");
}

/// A program that ran: its file, the home folder written as `~`, and when it was built.
const Binary = struct {
    path: []const u8 = "",
    built_ms: i64 = 0,
};

fn binary_of(
    init: std.process.Init,
    arena: std.mem.Allocator,
    path: []const u8,
    home: []const u8,
) !Binary {
    std.debug.assert(path.len > 0);

    // Dropped error: a file that cannot be read is still named, with no time.
    const stat = std.Io.Dir.cwd().statFile(init.io, path, .{}) catch return .{
        .path = try redact(arena, path, home),
    };

    return .{
        .path = try redact(arena, path, home),
        .built_ms = @intCast(@divFloor(stat.mtime.nanoseconds, std.time.ns_per_ms)),
    };
}

/// Publr Desktop's version, when it is in Applications.
fn desktop_version(init: std.process.Init, arena: std.mem.Allocator) []const u8 {
    if (@import("builtin").os.tag != .macos) return "";
    const plist = std.Io.Dir.cwd().readFileAlloc(
        init.io,
        "/Applications/Publr Desktop.app/Contents/Info.plist",
        arena,
        .limited(64 << 10),
    ) catch return "";
    const key = "<key>CFBundleShortVersionString</key>";
    const at = std.mem.indexOf(u8, plist, key) orelse return "";
    const rest = plist[at + key.len ..];
    const open = std.mem.indexOf(u8, rest, "<string>") orelse return "";
    const close = std.mem.indexOf(u8, rest, "</string>") orelse return "";
    if (close < open + 8) return "";
    return rest[open + 8 .. close];
}

/// The `publr.zon`, apps and plugins in `folder` as files under `prefix` (`site`): sources
/// only, no data, builds or media.
fn add_site_files(
    init: std.process.Init,
    arena: std.mem.Allocator,
    folder: []const u8,
    prefix: []const u8,
    home: []const u8,
    parts: *std.ArrayList(Part),
) !u32 {
    var root = std.Io.Dir.cwd().openDir(init.io, folder, .{
        .iterate = true,
    }) catch return 0;
    defer root.close(init.io);

    var kept: u32 = 0;
    var total: usize = 0;

    if (root.readFileAlloc(init.io, "publr.zon", arena, .limited(file_bytes_max))) |zon| {
        try parts.append(arena, .{
            .name = try std.fmt.allocPrint(arena, "{s}/publr.zon", .{prefix}),
            .bytes = try redact(arena, zon, home),
            .about = "",
        });
        kept += 1;
    } else |_| {}

    for ([_][]const u8{ "apps", "plugins" }) |top| {
        var dir = root.openDir(init.io, top, .{
            .iterate = true,
        }) catch continue;
        defer dir.close(init.io);

        var walker = try dir.walk(arena);
        defer walker.deinit();

        while (walker.next(init.io) catch null) |entry| {
            if (entry.kind != .file) continue;
            if (skipped(entry.path, entry.basename)) continue;

            const bytes = dir.readFileAlloc(init.io, entry.path, arena, .limited(file_bytes_max)) catch continue;
            if (std.mem.indexOfScalar(u8, bytes, 0) != null) continue;
            if (total + bytes.len > files_bytes_max) return kept;

            total += bytes.len;
            const inside = try arena.dupe(u8, entry.path);
            std.mem.replaceScalar(u8, inside, std.fs.path.sep, '/');
            try parts.append(arena, .{
                .name = try std.fmt.allocPrint(arena, "{s}/{s}/{s}", .{ prefix, top, inside }),
                .bytes = try redact(arena, bytes, home),
                .about = "",
            });
            kept += 1;
        }
    }

    return kept;
}

/// Build output, media and anything else that is not the site's source.
fn skipped(path: []const u8, basename: []const u8) bool {
    const folders = [_][]const u8{ "zig-out", ".zig-cache", "node_modules", ".git", "media", "dist" };
    var parts = std.mem.tokenizeAny(u8, path, "/\\");
    while (parts.next()) |part| {
        for (folders) |folder| if (std.mem.eql(u8, part, folder)) return true;
    }

    const kinds = [_][]const u8{
        ".wasm", ".png",   ".jpg", ".jpeg", ".gif", ".webp", ".avif", ".mp4", ".mov",    ".mp3",
        ".woff", ".woff2", ".ttf", ".otf",  ".pdf", ".zip",  ".gz",   ".db",  ".sqlite", ".env",
    };
    for (kinds) |kind| if (std.ascii.endsWithIgnoreCase(basename, kind)) return true;

    return std.mem.startsWith(u8, basename, ".env");
}

/// The parts as one gzipped tar at `path`; its size.
fn write_pack(io: std.Io, path: []const u8, parts: []const Part) !u64 {
    var file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);

    var file_buffer: [64 << 10]u8 = undefined;
    var file_writer = file.writer(io, &file_buffer);
    const Compressor = struct {
        window: [std.compress.flate.max_window_len]u8,
        compress: std.compress.flate.Compress,
    };
    const compressor = try std.heap.page_allocator.create(Compressor);
    defer std.heap.page_allocator.destroy(compressor);

    compressor.compress = try .init(&file_writer.interface, &compressor.window, .gzip, .default);

    var tar: std.tar.Writer = .{
        .underlying_writer = &compressor.compress.writer,
    };

    for (parts) |part| {
        try tar.writeFileBytes(part.name, part.bytes, .{});
    }

    try tar.finishPedantically();
    try compressor.compress.finish();
    try file_writer.interface.flush();

    return file_writer.logicalPos();
}

/// The report at `path` sent; its id said.
fn send(init: std.process.Init, arena: std.mem.Allocator, path: []const u8) !u8 {
    const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, path, arena, .limited(sent_bytes_max + 1)) catch |err| {
        std.debug.print("publr report: {s}: {t}\n", .{ path, err });
        return 1;
    };

    if (bytes.len > sent_bytes_max) {
        std.debug.print("publr report: {s} is over 32 MiB; pass a shorter --transcript\n", .{path});
        return 1;
    }

    const inbox = init.environ_map.get("PUBLR_REPORTS") orelse default_inbox;
    var body: std.Io.Writer.Allocating = .init(arena);
    var client: std.http.Client = .{
        .allocator = arena,
        .io = init.io,
    };
    defer client.deinit();

    const result = client.fetch(.{
        .location = .{
            .url = inbox,
        },
        .method = .POST,
        .payload = bytes,
        .keep_alive = false,
        .headers = .{
            .content_type = .{
                .override = "application/gzip",
            },
        },
        .response_writer = &body.writer,
    }) catch |err| {
        std.debug.print("publr report: could not reach {s}: {t}. It stays in {s}.\n", .{ inbox, err, path });
        return 1;
    };

    if (result.status != .created) {
        std.debug.print("publr report: {s} answered {d}: {s}\nIt stays in {s}.\n", .{
            inbox,
            @backingInt(result.status),
            std.mem.trim(u8, body.written(), " \r\n"),
            path,
        });
        return 1;
    }

    const Answer = struct {
        id: []const u8,
    };
    const answer = std.json.parseFromSliceLeaky(Answer, arena, body.written(), .{
        .ignore_unknown_fields = true,
    }) catch {
        std.debug.print("publr report: {s} answered what is not a report id\n", .{inbox});
        return 1;
    };

    var out_buffer: [512]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    try stdout.interface.print("Sent, thank you. Report {s}\n", .{answer.id});
    try stdout.interface.flush();

    return 0;
}

/// `text` with secrets, tokens, private keys, emails and the home folder taken out.
pub fn redact(arena: std.mem.Allocator, text: []const u8, home: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(arena, text.len);
    var index: usize = 0;

    while (index < text.len) {
        // A private key block, whole.
        if (std.mem.startsWith(u8, text[index..], "-----BEGIN ")) {
            if (std.mem.indexOf(u8, text[index..], "-----END ")) |end_at| {
                const after = std.mem.indexOfPos(u8, text, index + end_at + 9, "-----") orelse text.len - 5;
                try out.appendSlice(arena, "[private key]");
                index = @min(text.len, after + 5);
                continue;
            }
        }

        // The home folder: /Users/<name> or /home/<name>.
        if (home.len > 1 and std.mem.startsWith(u8, text[index..], home)) {
            try out.append(arena, '~');
            index += home.len;
            continue;
        }

        // A token with a known prefix.
        if (index == 0 or !is_token_char(text[index - 1])) {
            if (token_prefix(text[index..])) |prefix_len| {
                const end = token_end(text, index + prefix_len);
                if (end - index >= 16) {
                    try out.appendSlice(arena, "[secret]");
                    index = end;
                    continue;
                }
            }
        }

        // `Bearer <token>`.
        if (std.mem.startsWith(u8, text[index..], "Bearer ")) {
            const start = index + 7;
            const end = token_end(text, start);
            if (end - start >= 12) {
                try out.appendSlice(arena, "Bearer [secret]");
                index = end;
                continue;
            }
        }

        // NAME_SECRET=value, NAME_TOKEN: value and the like.
        if (secret_name_end(text, index)) |value_at| {
            try out.appendSlice(arena, text[index..value_at]);
            const end = value_end(text, value_at);
            if (end > value_at) try out.appendSlice(arena, "[secret]");
            index = end;
            continue;
        }

        // An email.
        if (text[index] == '@' and index > 0) {
            if (email_bounds(text, index)) |bounds| {
                const start_in_out = out.items.len - (index - bounds[0]);
                out.shrinkRetainingCapacity(start_in_out);
                try out.appendSlice(arena, "[email]");
                index = bounds[1];
                continue;
            }
        }

        try out.append(arena, text[index]);
        index += 1;
    }

    return out.items;
}

fn is_token_char(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-';
}

fn token_end(text: []const u8, from: usize) usize {
    var end = from;
    while (end < text.len and (is_token_char(text[end]) or text[end] == '.')) end += 1;
    return end;
}

fn token_prefix(text: []const u8) ?usize {
    const prefixes = [_][]const u8{
        "sk-",  "sk_live_",    "sk_test_", "rk_live_", "rk_test_", "whsec_", "ghp_", "gho_",  "ghu_",
        "ghs_", "github_pat_", "glpat-",   "xoxb-",    "xoxp-",    "AKIA",   "AIza", "ya29.", "eyJ",
    };
    for (prefixes) |prefix| if (std.mem.startsWith(u8, text, prefix)) return prefix.len;
    return null;
}

/// Where the value starts after a name that says it is secret (`..._SECRET=`, `"token": `,
/// `password: `), when one starts at `index`.
fn secret_name_end(text: []const u8, index: usize) ?usize {
    if (index > 0 and (std.ascii.isAlphanumeric(text[index - 1]) or text[index - 1] == '_')) return null;
    var end = index;
    while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '_')) end += 1;
    if (end == index) return null;

    const name = text[index..end];
    // The name ends in the word: `AUTH_TOKEN`, `client_secret`, not `max_tokens`.
    const words = [_][]const u8{ "secret", "token", "password", "passwd", "api_key", "apikey", "private_key" };
    var says = false;
    for (words) |word| if (std.ascii.endsWithIgnoreCase(name, word)) {
        says = true;
    };
    if (!says) return null;

    // `NAME=value`, `NAME: value`, `"name": "value"`, `name = "value"`.
    var at = end;
    if (at < text.len and text[at] == '"') at += 1;
    while (at < text.len and text[at] == ' ') at += 1;
    if (at >= text.len or (text[at] != '=' and text[at] != ':')) return null;
    at += 1;
    while (at < text.len and text[at] == ' ') at += 1;
    if (at < text.len and (text[at] == '"' or text[at] == '\'')) at += 1;
    // `\"` inside JSON-escaped text.
    if (at + 1 < text.len and text[at] == '\\' and text[at + 1] == '"') at += 2;

    return at;
}

fn value_end(text: []const u8, from: usize) usize {
    var end = from;
    while (end < text.len) : (end += 1) {
        switch (text[end]) {
            '"', '\'', ' ', '\n', '\r', '\t', ',', '}', '\\', '&', ';' => break,
            else => {},
        }
    }
    // A placeholder, a number or nothing at all is left as it is: `token: null`,
    // `password=<...>`, `"secret": true`.
    const value = text[from..end];
    var digits = true;
    for (value) |c| if (!std.ascii.isDigit(c)) {
        digits = false;
    };
    if (value.len < 6 or digits or std.mem.eql(u8, value, "null") or std.mem.startsWith(u8, value, "<") or
        std.mem.startsWith(u8, value, "[") or std.mem.startsWith(u8, value, "$"))
    {
        return from;
    }
    return end;
}

/// The start and end of the email whose `@` is at `at`.
fn email_bounds(text: []const u8, at: usize) ?[2]usize {
    var start = at;
    while (start > 0 and (std.ascii.isAlphanumeric(text[start - 1]) or std.mem.indexOfScalar(u8, "._%+-", text[start - 1]) != null)) start -= 1;
    if (start == at) return null;

    var end = at + 1;
    var dot = false;
    while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '.' or text[end] == '-')) : (end += 1) {
        if (text[end] == '.') dot = true;
    }
    while (end > at + 1 and text[end - 1] == '.') end -= 1;
    if (!dot or end - at < 4) return null;

    return .{ start, end };
}

test "secrets, emails and the home folder are taken out" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const text =
        \\AUTH_GITHUB_CLIENT_SECRET=abcdef0123456789 and STRIPE sk_live_51Habcdefghijklmnop
        \\{"token":"pd_abcdefghijklmnopqrstu","name":"shop"} Bearer abcdefghijklmnopq
        \\mail ada.lovelace@example.com in /Users/ada/work/shop, password: <yours>
        \\{"max_tokens":32000,"cache_read_input_tokens":123456,"secret_count":"abcdefgh"}
        \\-----BEGIN PRIVATE KEY-----
        \\MIIabc
        \\-----END PRIVATE KEY----- done
    ;
    const clean = try redact(arena, text, "/Users/ada");

    try std.testing.expect(std.mem.indexOf(u8, clean, "abcdef0123456789") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "sk_live_") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "pd_abcdefghijklmnopqrstu") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "abcdefghijklmnopq") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "ada.lovelace") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "/Users/ada") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "MIIabc") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "~/work/shop") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "[email]") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "password: <yours>") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "\"name\":\"shop\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "done") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "\"max_tokens\":32000") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "\"cache_read_input_tokens\":123456") != null);
}

test "words and flags" {
    const asked = parse(&.{ "the checkout broke", "--notes", "-", "--transcript", "t.jsonl" }).?;

    try std.testing.expectEqualStrings("the checkout broke", asked.words);
    try std.testing.expectEqualStrings("-", asked.notes.?);
    try std.testing.expectEqualStrings("t.jsonl", asked.transcript.?);
    try std.testing.expectEqualStrings("r.tar.gz", parse(&.{ "--send", "r.tar.gz" }).?.send.?);
    try std.testing.expect(parse(&.{"--colour"}) == null);
    try std.testing.expect(parse(&.{ "one", "two" }) == null);
    try std.testing.expect(skipped("shop/zig-out/x.zig", "x.zig"));
    try std.testing.expect(skipped("img/a.png", "a.png"));
    try std.testing.expect(skipped("x/.env.local", ".env.local"));
    try std.testing.expect(!skipped("www/index.publr", "index.publr"));
}

test {
    _ = anonymise;
}
