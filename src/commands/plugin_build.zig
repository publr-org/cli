//! `publr plugin build --name <n> [--dir <folder>] [--with <x.wasm>]... [--out <file>]`: a
//! sandboxed plugin's source built by the compiler the command carries, against the SDK and
//! recipe of the Publr it goes to, then checked and installed by that Publr. The steps:
//! Publr's `plugin prepare` (the SDK, docs, views, published interfaces, the compiler's
//! arguments), the compiler, Publr's `plugin check --file` (the manifest written in, the
//! examples run), then `plugin add` and `plugin enable` for a new plugin or `plugin update`
//! for its next version. For a local site that Publr is the site's own; for a site elsewhere
//! (`--site`, `PUBLR_SITE`, `.publr/site`) it is a copy of the release that site runs, and
//! the module goes up in pieces. `plugin sdk` is run by that same Publr, so it works for a
//! site elsewhere too. Every other `plugin` command is Publr's, handed on.

const std = @import("std");
const core = @import("../core.zig");
const toolchain = @import("toolchain.zig");

const Config = core.Config;
const versions = core.versions;

/// Raw bytes per piece: base64 of it stays well under `/api/cli`'s 1 MiB body.
const piece_bytes_max: u32 = 384 << 10;
pub const module_bytes_max: u32 = 16 << 20;
const answer_bytes_max: u32 = 16 << 20;
const interfaces_page: u32 = 200;
const interfaces_pages_max: u32 = 3;

pub const Request = struct {
    name: []const u8,
    /// The plugin's folder, as given (`plugins/<name>` by default).
    dir: ?[]const u8 = null,
    /// Only build, into this file: nothing is installed.
    out: ?[]const u8 = null,
    with: []const []const u8 = &.{},
};

/// `plugin build` without `--files` (the operation that takes the sources in the command,
/// Publr's) and `plugin sdk`, their `--help` included.
pub fn handles(words: []const []const u8) bool {
    if (words.len < 2 or !std.mem.eql(u8, words[0], "plugin")) {
        return false;
    }

    if (std.mem.eql(u8, words[1], "sdk")) {
        return true;
    }

    if (!std.mem.eql(u8, words[1], "build")) {
        return false;
    }

    for (words[2..]) |word| {
        if (std.mem.eql(u8, word, "--files")) {
            return false;
        }
    }

    return true;
}

/// `plugin build` or `plugin sdk` (the words `handles` took), or its help.
pub fn run_command(
    init: std.process.Init,
    config: *const Config,
    address: ?[]const u8,
    env: ?[]const u8,
    words: []const []const u8,
) !u8 {
    std.debug.assert(handles(words));

    const sdk = std.mem.eql(u8, words[1], "sdk");

    if (asks_help(words[2..])) {
        var buffer: [4096]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);

        try stdout.interface.writeAll(if (sdk) sdk_help else build_help);
        try stdout.interface.flush();
        return 0;
    }

    if (sdk) {
        return write_sdk(init, config, address, env, words[2..]);
    }

    return run(init, config, address, env, words[2..]);
}

fn asks_help(args: []const []const u8) bool {
    for (args) |word| {
        if (std.mem.eql(u8, word, "--help") or std.mem.eql(u8, word, "-h")) {
            return true;
        }
    }

    return false;
}

const build_help =
    \\usage: publr plugin build --name <name> [--dir <folder>] [--with <x.wasm>]... [--out <file>]
    \\
    \\A sandboxed plugin's source built by the compiler this command carries, against the SDK
    \\of the Publr the site runs, then checked and installed there: added and enabled when it
    \\is new, applied as its next version when it was there. In a site's folder that is the
    \\site, and with `--env <branch>` first that branch (its source in the branch's folder);
    \\`publr --site <address> [--env <branch>] plugin build ...` builds for a site
    \\elsewhere, against a copy of the release it runs, and sends the module up.
    \\
    \\  --name <name>    the plugin; its source is plugins/<name> in the site's folder
    \\                   (or the branch's)
    \\  --dir <folder>   the source somewhere else
    \\  --with <x.wasm>  a plugin it builds against that the site does not have (repeat it)
    \\  --out <file>     only build, into that file: nothing is installed
    \\
    \\With --files, `plugin build` is the site's own operation: `publr plugin build --files
    \\<json> --help`.
    \\
;

const sdk_help =
    \\usage: publr plugin sdk --out <folder>
    \\
    \\The SDK sandboxed plugins are built against, as the Publr the site runs carries it,
    \\written into a new or empty folder. In a site's folder that is the site's Publr; with
    \\`--site <address> [--env <branch>]`, the release that site runs; elsewhere, the one
    \\every site runs (`publr config publr`), else the newest release kept here.
    \\
;

/// `plugin sdk --out <folder>`: Publr's own command, run by the Publr a build would use.
fn write_sdk(
    init: std.process.Init,
    config: *const Config,
    address: ?[]const u8,
    env: ?[]const u8,
    args: []const []const u8,
) !u8 {
    const arena = config.arena;

    if (args.len != 2 or !std.mem.eql(u8, args[0], "--out")) {
        std.debug.print(sdk_help, .{});
        return 2;
    }

    const here = try std.process.currentPathAlloc(init.io, arena);
    const around = try core.sites.around(init.io, arena, here);
    const publr = try publr_for(init, config, address, env, around);
    const folder = try core.sites.absolute(config, args[1]);

    return publr_run(init, publr, around orelse here, &.{ "plugin", "sdk", "--out", folder }, null);
}

/// The Publr a build uses: a copy of the release the site elsewhere runs, the one the site
/// around this folder runs, or the one every site runs (else the newest kept).
fn publr_for(
    init: std.process.Init,
    config: *const Config,
    address: ?[]const u8,
    env: ?[]const u8,
    around: ?[]const u8,
) ![]const u8 {
    if (address) |site| {
        return release_of(init, config, site, env);
    }

    if (around) |folder| {
        return versions.binary_for(config, try core.sites.load(config, folder, folder));
    }

    return versions.chosen_for_all(config) orelse try versions.kept(config, try newest_kept(config));
}

/// The folder of the branch `name` of the site around this folder, as its Publr locates it;
/// null, said, when there is no site here or no such branch.
fn branch_folder(
    init: std.process.Init,
    config: *const Config,
    publr: []const u8,
    around: ?[]const u8,
    name: []const u8,
) !?[]const u8 {
    std.debug.assert(name.len > 0);
    std.debug.assert(publr.len > 0);

    const site = around orelse {
        std.debug.print("publr plugin build: --env names a branch of a site: run it in the " ++
            "site's folder, or name a site elsewhere with --site\n", .{});
        return null;
    };
    const args: []const []const u8 = &.{ "--as-admin", "branch", "locate", "--name", name };
    const answer = try publr_output(init, config, publr, site, args) orelse return null;
    const Located = struct {
        folder: []const u8,
    };
    const located = std.json.parseFromSliceLeaky(Located, config.arena, answer, .{
        .ignore_unknown_fields = true,
    }) catch {
        std.debug.print("publr plugin build: `branch locate` answered what this command " ++
            "does not read; is the site's Publr older than branches?\n", .{});
        return null;
    };

    return located.folder;
}

pub fn parse(arena: std.mem.Allocator, args: []const []const u8) ?Request {
    var request: Request = .{
        .name = "",
    };
    var with: std.ArrayList([]const u8) = .empty;
    var index: usize = 0;

    while (index + 1 < args.len) : (index += 2) {
        const flag = args[index];
        const value = args[index + 1];

        if (std.mem.eql(u8, flag, "--name")) {
            request.name = value;
        } else if (std.mem.eql(u8, flag, "--dir")) {
            request.dir = value;
        } else if (std.mem.eql(u8, flag, "--out")) {
            request.out = value;
        } else if (std.mem.eql(u8, flag, "--with")) {
            with.append(arena, value) catch return null;
        } else {
            return null;
        }
    }

    if (index != args.len or request.name.len == 0) {
        return null;
    }

    request.with = with.items;

    return request;
}

const usage = "usage: publr plugin build --name <name> [--dir <folder>] [--with <x.wasm>]... " ++
    "[--out <file>]\n";

/// `address` names a site elsewhere; null builds for the site around this folder.
pub fn run(
    init: std.process.Init,
    config: *const Config,
    address: ?[]const u8,
    env: ?[]const u8,
    args: []const []const u8,
) !u8 {
    const arena = config.arena;
    const request = parse(arena, args) orelse {
        std.debug.print(usage, .{});
        return 2;
    };

    if (address != null and request.out != null) {
        std.debug.print("publr plugin build: --out builds here; leave out --site\n", .{});
        return 2;
    }

    const here = try std.process.currentPathAlloc(init.io, arena);
    const around = try core.sites.around(init.io, arena, here);

    if (address == null and around == null and request.out == null) {
        std.debug.print("publr plugin build: run it in a site's folder, name a site elsewhere " ++
            "with --site, or build to a file with --out\n", .{});
        return 2;
    }

    const publr = try publr_for(init, config, address, env, around);
    // A branch of the site here (`--env`): its source and its install are the branch's
    // folder's, which the site's Publr runs in as that branch.
    const branch = if (address == null and env != null)
        try branch_folder(init, config, publr, around, env.?) orelse return 1
    else
        null;

    // Where Publr runs: the site's folder (or its branch's), or for a site elsewhere and a
    // build to a file outside every site, a folder emptied for each build, so no database
    // there poses as a site of its own.
    const base = branch orelse around orelse here;
    const dir = try core.sites.absolute(config, request.dir orelse
        try std.fs.path.join(arena, &.{ base, "plugins", request.name }));
    const work = if (around) |folder|
        try std.fs.path.join(arena, &.{ folder, "data", "builds", request.name })
    else
        try std.fs.path.join(arena, &.{ here, ".publr", "builds", request.name });
    const runs_in = if (address == null and around != null)
        base
    else
        try std.fmt.allocPrint(arena, "{s}.run", .{work});
    const cwd = std.Io.Dir.cwd();

    try cwd.deleteTree(init.io, work);

    if (!std.mem.eql(u8, runs_in, base)) {
        try cwd.deleteTree(init.io, runs_in);
    }

    try cwd.createDirPath(init.io, runs_in);

    var prepare: std.ArrayList([]const u8) = .empty;

    try prepare.appendSlice(arena, &.{ "plugin", "prepare", "--name", request.name, "--dir", dir, "--out", work });

    for (request.with) |file| {
        try prepare.appendSlice(arena, &.{ "--with", try core.sites.absolute(config, file) });
    }

    if (address) |site| {
        const listing = try std.fs.path.join(arena, &.{ runs_in, "interfaces.json" });

        if (!try interfaces_of(init, site, env, listing)) {
            return 1;
        }

        try prepare.appendSlice(arena, &.{ "--interfaces", listing });
    }

    const prepared = try publr_output(init, config, publr, runs_in, prepare.items) orelse return 1;
    const Plan = struct {
        args: []const []const u8,
        module: []const u8,
        views: ?[]const u8 = null,
        dir: []const u8,
    };
    const plan = std.json.parseFromSliceLeaky(Plan, arena, prepared, .{
        .ignore_unknown_fields = true,
    }) catch {
        std.debug.print("publr plugin build: `plugin prepare` answered what this command " ++
            "does not read; is the site's Publr older than `plugin prepare`?\n", .{});
        return 1;
    };
    const tools = toolchain.unpack(init) catch |err| {
        std.debug.print("publr plugin build: the compiler could not be written out ({t}); " ++
            "set PUBLR_CACHE_DIR to a writable folder\n", .{err});
        return 1;
    };

    if (try toolchain.compile(init, tools, plan.args) != 0) {
        return 1;
    }

    var check: std.ArrayList([]const u8) = .empty;

    try check.appendSlice(arena, &.{ "plugin", "check", "--file", plan.module, "--dir", plan.dir });

    if (plan.views) |views| {
        try check.appendSlice(arena, &.{ "--views", views });
    }

    for (request.with) |file| {
        try check.appendSlice(arena, &.{ "--with", try core.sites.absolute(config, file) });
    }

    if (request.out == null) {
        try check.append(arena, "--types");
    }

    if (try publr_run(init, publr, runs_in, check.items, null) != 0) {
        return 1;
    }

    if (request.out) |file| {
        const target = try core.sites.absolute(config, file);

        try cwd.createDirPath(init.io, std.fs.path.dirname(target) orelse ".");
        try cwd.copyFile(plan.module, cwd, target, init.io, .{});
        std.debug.print("built {s}\n", .{target});
        return 0;
    }

    if (address) |site| {
        return install_there(init, site, env, request.name, plan.module);
    }

    return install_here(init, config, publr, runs_in, env, request.name, plan.module);
}

fn newest_kept(config: *const Config) ![]const u8 {
    const kept = try versions.list(config);

    return if (kept.len > 0) kept[kept.len - 1] else versions.newest(config);
}

/// The release the site at `address` runs (its `heartbeat check`), kept here.
fn release_of(
    init: std.process.Init,
    config: *const Config,
    address: []const u8,
    env: ?[]const u8,
) ![]const u8 {
    var answer: std.Io.Writer.Allocating = .init(config.arena);

    if (try core.remote.forward(init, address, &.{ "heartbeat", "check" }, env, &answer.writer) != 0) {
        return error.SiteUnavailable;
    }

    const Heartbeat = struct {
        version: []const u8,
    };
    const heartbeat = std.json.parseFromSliceLeaky(Heartbeat, config.arena, answer.written(), .{
        .ignore_unknown_fields = true,
    }) catch return error.SiteUnavailable;

    return versions.kept(config, heartbeat.version);
}

/// Every plugin interface the site elsewhere answers (`plugin interfaces`, a page at a time)
/// written to `path` as one listing, for `plugin prepare --interfaces`. False, having said
/// why, when the site did not answer.
fn interfaces_of(
    init: std.process.Init,
    address: []const u8,
    env: ?[]const u8,
    path: []const u8,
) !bool {
    const arena = init.arena.allocator();
    var all: std.ArrayList(std.json.Value) = .empty;
    var page: u32 = 0;

    while (page < interfaces_pages_max) : (page += 1) {
        var answer: std.Io.Writer.Allocating = .init(arena);
        const offset = try std.fmt.allocPrint(arena, "{d}", .{page * interfaces_page});
        const limit = try std.fmt.allocPrint(arena, "{d}", .{interfaces_page});
        const words = [_][]const u8{ "plugin", "interfaces", "--limit", limit, "--offset", offset };

        if (try core.remote.forward(init, address, &words, env, &answer.writer) != 0) {
            std.debug.print("publr plugin build: the site did not list its plugins' interfaces\n", .{});
            return false;
        }

        const Page = struct {
            interfaces: []const std.json.Value = &.{},
            more: bool = false,
        };
        const parsed = std.json.parseFromSliceLeaky(Page, arena, answer.written(), .{
            .ignore_unknown_fields = true,
        }) catch {
            std.debug.print("publr plugin build: the site's interfaces could not be read\n", .{});
            return false;
        };

        try all.appendSlice(arena, parsed.interfaces);

        if (!parsed.more) {
            break;
        }
    }

    const listing = try std.json.Stringify.valueAlloc(arena, .{
        .interfaces = all.items,
    }, .{});

    try std.Io.Dir.cwd().createDirPath(init.io, std.fs.path.dirname(path) orelse ".");
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = path,
        .data = listing,
    });

    return true;
}

/// A Publr command in `folder`, its output; null, its errors printed, when it failed.
fn publr_output(
    init: std.process.Init,
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    args: []const []const u8,
) !?[]const u8 {
    var answer: std.Io.Writer.Allocating = .init(config.arena);

    if (try publr_run(init, publr, folder, args, &answer.writer) != 0) {
        return null;
    }

    return answer.written();
}

/// A Publr command in `folder`: its stderr passed through as it comes, its stdout into
/// `into` (or passed through when null); its exit code.
pub fn publr_run(
    init: std.process.Init,
    publr: []const u8,
    folder: []const u8,
    args: []const []const u8,
    into: ?*std.Io.Writer,
) !u8 {
    std.debug.assert(args.len > 0);

    const arena = init.arena.allocator();
    var argv: std.ArrayList([]const u8) = .empty;

    try argv.append(arena, publr);
    try argv.appendSlice(arena, args);

    var child = try std.process.spawn(init.io, .{
        .argv = argv.items,
        .cwd = .{
            .path = folder,
        },
        .stdin = .ignore,
        .stdout = if (into == null) .inherit else .pipe,
        .stderr = .inherit,
    });

    if (into) |writer| {
        var buffer: [16 << 10]u8 = undefined;
        var reader = child.stdout.?.readerStreaming(init.io, &buffer);

        _ = try reader.interface.streamRemaining(writer);
    }

    return switch (try child.wait(init.io)) {
        .exited => |code| code,
        else => 1,
    };
}

/// `plugin add` as the site's operator, then `plugin enable` for a new plugin or `plugin
/// update` for its next version; nothing when the installed one is this very module and runs.
/// One whose module is missing gets it back. In the running server when one runs, so the new
/// version is live when this returns.
fn install_here(
    init: std.process.Init,
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    env: ?[]const u8,
    name: []const u8,
    module: []const u8,
) !u8 {
    const arena = config.arena;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, module, arena, .limited(module_bytes_max));
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;

    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});

    const hex = std.fmt.bytesToHex(digest, .lower);
    const listed = try std.fmt.allocPrint(arena, "\"name\": \"{s}\"", .{name});
    const plugins = try publr_output(init, config, publr, folder, &.{ "--as-admin", "plugin", "list" }) orelse return 1;

    // Asked only once the plugin is there: `plugin get` reports a missing one as an error.
    if (std.mem.indexOf(u8, plugins, listed) != null) {
        const installed = try publr_output(init, config, publr, folder, &.{ "--as-admin", "plugin", "get", "--name", name });

        if (installed) |text| {
            if (try up_to_date(arena, text, &hex)) {
                std.debug.print("{s} is up to date\n", .{name});
                return 0;
            }
        }
    }

    const added = try publr_output(init, config, publr, folder, &.{ "--as-admin", "plugin", "add", "--file", module }) orelse return 1;

    if (try restored(arena, added)) {
        std.debug.print("{s}'s module was missing and is back\n", .{name});
        return 0;
    }

    const update = std.mem.indexOf(u8, added, "\"update\": true") != null;
    // An agent switches it on as its device: what only a person may allow is asked of them.
    if (core.agent.tool_of(init.environ_map)) |tool| {
        return enable_as_agent(init, config, publr, folder, env, tool, name, update);
    }

    const next: []const []const u8 = if (update)
        &.{ "--as-admin", "plugin", "update", "--name", name }
    else
        &.{ "--as-admin", "plugin", "enable", "--names", name };

    return publr_run(init, publr, folder, next, null);
}

/// Whether the plugin `plugin get` answered is this very module, there and running (or
/// disabled): nothing to do. One without its module, or that did not load, is added again.
fn up_to_date(arena: std.mem.Allocator, answer: []const u8, hash: []const u8) !bool {
    std.debug.assert(hash.len > 0);

    const Installed = struct {
        hash: []const u8 = "",
        problem: []const u8 = "",
        module_missing: bool = false,
    };
    const installed = try std.json.parseFromSliceLeaky(Installed, arena, answer, .{
        .ignore_unknown_fields = true,
    });

    return std.mem.eql(u8, installed.hash, hash) and installed.problem.len == 0 and
        !installed.module_missing;
}

/// Whether adding the module put a missing one back (`plugin add`, or `plugin upload`'s last
/// piece): the plugin is as it was, enabled or not, with nothing to apply.
fn restored(arena: std.mem.Allocator, answer: []const u8) !bool {
    const Added = struct {
        restored: bool = false,
    };
    const Answer = struct {
        restored: bool = false,
        added: ?Added = null,
    };
    const said = try std.json.parseFromSliceLeaky(Answer, arena, answer, .{
        .ignore_unknown_fields = true,
    });

    return said.restored or (said.added != null and said.added.?.restored);
}

/// The module sent to the site elsewhere as `plugin upload` pieces, then enabled when new or
/// applied when it was there.
fn install_there(
    init: std.process.Init,
    address: []const u8,
    env: ?[]const u8,
    name: []const u8,
    module: []const u8,
) !u8 {
    const arena = init.arena.allocator();
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, module, arena, .limited(module_bytes_max));
    const encoder = std.base64.standard.Encoder;
    const file = try std.fmt.allocPrint(arena, "{s}.wasm", .{name});
    const encoded = try arena.alloc(u8, encoder.calcSize(piece_bytes_max));
    const whole: u32 = @intCast(bytes.len);
    const pieces: u32 = @max(1, (whole + piece_bytes_max - 1) / piece_bytes_max);
    var answer: std.Io.Writer.Allocating = .init(arena);

    std.debug.assert(pieces <= module_bytes_max / piece_bytes_max + 1);

    for (0..pieces) |index| {
        const offset: u32 = @as(u32, @intCast(index)) * piece_bytes_max;
        const end: u32 = @min(offset + piece_bytes_max, whole);
        const last = index + 1 == pieces;
        const at = try std.fmt.allocPrint(arena, "{d}", .{offset});
        const data = encoder.encode(encoded, bytes[offset..end]);
        const words = [_][]const u8{
            "plugin",   "upload",
            "--file",   file,
            "--offset", at,
            "--data",   data,
            "--last",   if (last) "true" else "false",
        };
        var discarded: std.Io.Writer.Discarding = .init(&.{});
        const into = if (last) &answer.writer else &discarded.writer;

        if (try core.remote.forward(init, address, &words, env, into) != 0) {
            return 1;
        }
    }

    if (try restored(arena, answer.written())) {
        std.debug.print("{s}'s module was missing and is back\n", .{name});
        return 0;
    }

    const update = std.mem.indexOf(u8, answer.written(), "\"update\": true") != null;
    const next: []const []const u8 = if (update)
        &.{ "plugin", "update", "--name", name }
    else
        &.{ "plugin", "enable", "--names", name };
    var out_buffer: [16 << 10]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    defer stdout.interface.flush() catch {};

    var enabled: std.Io.Writer.Allocating = .init(init.arena.allocator());
    const code = try core.remote.forward(init, address, next, env, &enabled.writer);

    try stdout.interface.writeAll(enabled.written());

    // An agent's install: what waits for its person opened in their browser.
    if (core.agent.tool_of(init.environ_map) != null) {
        const config = try Config.load(init.io, init.arena.allocator(), init.environ_map);

        try core.agent.after_remote(init, &config, address, env, enabled.written());
    }

    return code;
}

test "plugin build is the command's; with --files it is Publr's operation" {
    try std.testing.expect(handles(&.{ "plugin", "build", "--name", "greeter" }));
    try std.testing.expect(!handles(&.{ "plugin", "build", "--name", "greeter", "--files", "[]" }));
    try std.testing.expect(!handles(&.{ "plugin", "list" }));
    try std.testing.expect(!handles(&.{"plugin"}));
}

test "plugin build and plugin sdk answer their own help" {
    try std.testing.expect(handles(&.{ "plugin", "build", "--help" }));
    try std.testing.expect(handles(&.{ "plugin", "sdk", "--help" }));
    try std.testing.expect(handles(&.{ "plugin", "sdk", "--out", "sdk" }));
    try std.testing.expect(asks_help(&.{ "--name", "greeter", "-h" }));
    try std.testing.expect(!asks_help(&.{ "--name", "greeter" }));
    // With --files the help is the operation's, Publr's.
    try std.testing.expect(!handles(&.{ "plugin", "build", "--files", "[]", "--help" }));
}

test "a module that is missing, or did not load, is never up to date" {
    var state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer state.deinit();
    const arena = state.allocator();

    try std.testing.expect(try up_to_date(arena, "{\"name\":\"leads\",\"hash\":\"aa\"}", "aa"));
    try std.testing.expect(!try up_to_date(arena, "{\"hash\":\"bb\"}", "aa"));
    try std.testing.expect(!try up_to_date(arena, "{\"hash\":\"aa\",\"problem\":\"gone\"}", "aa"));
    try std.testing.expect(!try up_to_date(arena, "{\"hash\":\"aa\",\"module_missing\":true}", "aa"));
    try std.testing.expect(try restored(arena, "{\"name\":\"leads\",\"restored\":true}"));
    try std.testing.expect(try restored(arena, "{\"file\":\"a\",\"added\":{\"restored\":true}}"));
    try std.testing.expect(!try restored(arena, "{\"file\":\"a\",\"added\":null}"));
}

test "plugin build's words" {
    const arena = std.testing.allocator;
    var state = std.heap.ArenaAllocator.init(arena);
    defer state.deinit();

    const request = parse(state.allocator(), &.{ "--name", "greeter", "--with", "a.wasm", "--with", "b.wasm" }).?;

    try std.testing.expectEqualStrings("greeter", request.name);
    try std.testing.expectEqual(@as(usize, 2), request.with.len);
    try std.testing.expect(parse(state.allocator(), &.{"--name"}) == null);
    try std.testing.expect(parse(state.allocator(), &.{ "--dir", "x" }) == null);
}

/// The plugin switched on (or its next version applied) as the agent device of the site or
/// branch in `folder`; what waits for the person opened in their browser.
fn enable_as_agent(
    init: std.process.Init,
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    env: ?[]const u8,
    tool: []const u8,
    name: []const u8,
    update: bool,
) !u8 {
    std.debug.assert(name.len > 0);

    const device = try core.agent.device_of(init, config, folder, publr, tool);
    const next: []const []const u8 = if (update)
        &.{ "--device", device, "plugin", "update", "--name", name }
    else
        &.{ "--device", device, "plugin", "enable", "--names", name };
    var answer: std.Io.Writer.Allocating = .init(config.arena);
    const code = try publr_run(init, publr, folder, next, &answer.writer);
    var out_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);

    try stdout.interface.writeAll(answer.written());
    try stdout.interface.flush();

    const here = try std.process.currentPathAlloc(init.io, config.arena);
    const around = try core.sites.around(init.io, config.arena, here) orelse folder;
    const site = try core.sites.load(config, around, around);

    try core.agent.after(init, config, site, env, device, answer.written());

    return code;
}
