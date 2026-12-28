//! `publr clone <address or project> [<folder>]`: a site brought down to work on, on the
//! release it runs. Signed in as a device, the site packs itself for a clone; the pieces come
//! down, the release's Publr takes them in as the folder and, without media, as the merge base
//! `.publr/base/`; `.publr/clone.json` links the folder back. The folder is then a site of
//! this computer's: started, signed in as the account that cloned it, opened. `publr push`
//! sends the work up as a branch.

const std = @import("std");
const core = @import("../core.zig");

const Config = core.Config;
const archive = core.archive;
const credentials = core.credentials;
const links = core.links;
const site_data = core.site_data;
const transfer = core.transfer;
const versions = core.versions;
const move_module = @import("move.zig");
const Move = move_module.Move;

/// How long the site may take to open once it is in, before the command leaves it to it.
const site_wait_ms: u32 = 60_000;

pub const usage =
    \\usage: publr clone <address or project> [<folder>] [--media all|none] [--size]
    \\                   [--port <n>] [--no-open] [--no-serve] [--progress terminal|json]
    \\
;

/// What was asked: no media files come down unless `--media all` (the copy loads them from the
/// site it copies, through `media_origin`, or placeholders stand in);
/// `--size` only says what a clone would bring down.
const Asked = struct {
    given: []const u8 = "",
    folder: ?[]const u8 = null,
    media: bool = false,
    size_only: bool = false,
    /// The port its page, then the site, answers on; a free one when null.
    port: ?u16 = null,
    open: bool = true,
    serve: bool = true,
    /// `--progress json`: one JSON line per change on stdout, nothing else there.
    output: move_module.Output = .terminal,
};

fn parse(args: []const []const u8) ?Asked {
    var asked: Asked = .{};
    var index: u32 = 0;

    while (index < args.len) : (index += 1) {
        const arg = args[index];

        if (std.mem.eql(u8, arg, "--media") and index + 1 < args.len) {
            index += 1;

            const all = std.mem.eql(u8, args[index], "all");

            if (!all and !std.mem.eql(u8, args[index], "none")) {
                return null;
            }

            asked.media = all;
        } else if (std.mem.eql(u8, arg, "--port") and index + 1 < args.len) {
            index += 1;
            asked.port = std.fmt.parseInt(u16, args[index], 10) catch return null;
        } else if (std.mem.eql(u8, arg, "--size")) {
            asked.size_only = true;
        } else if (std.mem.eql(u8, arg, "--no-open")) {
            asked.open = false;
        } else if (std.mem.eql(u8, arg, "--no-serve")) {
            asked.serve = false;
        } else if (std.mem.eql(u8, arg, "--progress") and index + 1 < args.len) {
            index += 1;
            asked.output = std.meta.stringToEnum(move_module.Output, args[index]) orelse return null;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return null;
        } else if (asked.given.len == 0) {
            asked.given = arg;
        } else if (asked.folder == null) {
            asked.folder = arg;
        } else {
            return null;
        }
    }

    return if (asked.given.len > 0) asked else null;
}

pub fn run(
    init: std.process.Init,
    config: *Config,
    out: *std.Io.Writer,
    rest: []const []const u8,
    self_path: []const u8,
) !u8 {
    const asked = parse(rest) orelse {
        std.debug.print("{s}", .{usage});
        return 2;
    };
    const site = try signed_in(init, config, out, asked.given) orelse return 1;
    // Packs and pieces come from where the site is synced, past any CDN in front of it.
    const syncing = transfer.sync_of(config.io, config.arena, site);

    if (asked.size_only) {
        const text = try transfer.size_text(config.io, config.arena, syncing) orelse return 1;

        try out.print("{s}\n", .{text});
        return 0;
    }

    const release = try transfer.release_of(config.io, config.arena, site) orelse return 1;
    const publr = versions.chosen_for_all(config) orelse try versions.kept(config, release);
    const by_slug = std.mem.indexOfAny(u8, asked.given, ".:/") == null;
    const name = if (by_slug) asked.given else name_of(site.address);
    const folder = if (asked.folder) |given|
        try core.sites.absolute(config, given)
    else
        try std.fs.path.join(config.arena, &.{ config.folder, name });

    if (std.Io.Dir.cwd().access(config.io, folder, .{})) |_| {
        std.debug.print("publr clone: {s} is there already\n", .{folder});
        return 1;
    } else |_| {}

    // The folder it goes in, made on a computer with no projects yet.
    if (std.fs.path.dirname(folder)) |parent| try std.Io.Dir.cwd().createDirPath(config.io, parent);

    const port = asked.port orelse try core.ports.choose(config, &try core.Sites.find(config));
    // With `--progress json`, stdout carries the progress alone; what people read goes nowhere.
    var discard: std.Io.Writer.Discarding = .init(&.{});
    const said: *std.Io.Writer = if (asked.output == .json) &discard.writer else out;
    var move = Move.begin(config, out, asked.output, .{
        .direction = "down",
        .name = name,
        .address = site.address,
    });

    try std.Io.Dir.cwd().createDirPath(config.io, folder);

    // The folder's own server first, arriving: its admin shows the clone until the site is
    // in, then is the site, on the same address. A release without it shows no page.
    var local = try core.sites.load(config, folder, std.fs.path.dirname(folder) orelse folder);

    local.local.email = site.email;
    local.local.port = port;
    local.local.created_ms = core.server.now_ms(config.io);
    try core.sites.save(config, local);

    const arriving = asked.serve and core.server.can_arrive(config, publr);

    if (arriving) {
        const page = try core.server.admin_url(config.arena, local);

        try said.print("Bringing {s} into {s}. Follow it at {s}\n", .{ site.address, folder, page });
        try said.flush();
        move.target = .{
            .file = folder,
        };
        move.tell(true);
        try core.server.start_with(config, &local, publr, &.{"--arriving"});

        if (asked.open and init.environ_map.get("PUBLR_NO_BROWSER") == null) {
            core.login.open_browser(init, page);
        }
    } else {
        try said.print("Bringing {s} into {s}.\n", .{ site.address, folder });
        try said.flush();
        move.tell(true);
    }

    const media = asked.media;
    const latest = bring_down(config, syncing, publr, folder, media, &move) catch |err| {
        const why = stopped_because(err);

        std.debug.print("publr clone: {s}\n", .{why});
        give_up(config, &move, &local, folder, why);
        return 1;
    } orelse {
        give_up(config, &move, &local, folder, "the site could not be packed; the command said why");
        return 1;
    };

    try site_data.pin(config, folder, release);
    try links.write_clone(config, folder, .{
        .site = site.address,
        .branch = try links.new_branch(config.io, config.arena),
        .pulled = latest,
        .media = media,
    });

    // Nothing serves it: placeholders stand in for the media it did not bring.
    if (!media and !asked.serve) {
        const written = try site_data.write_placeholders(config, publr, folder);

        try said.print("Placeholders stand in for {d} media files; push never sends them.\n", .{written});
    }

    try said.print("Cloned {s} into {s}. Send it up as a branch: publr push\n", .{ site.address, folder });

    if (!asked.serve) {
        move.ready("");
        return 0;
    }

    move.step("starting");

    const code = try serve(config, said, folder, site.email, port, self_path, arriving);
    // Into the admin, signed in as the account that cloned it: the page goes there.
    const listed = try core.sites.load(config, folder, std.fs.path.dirname(folder) orelse folder);
    const enter = core.sign_on.link(config, listed, "/admin") catch "";

    move.ready(enter);

    // The arriving server opens the site and serves it: done once the site answers.
    if (arriving) {
        var waited_ms: u32 = 0;

        while (!core.server.running(config.io, listed) and waited_ms < site_wait_ms) {
            try std.Io.sleep(config.io, .fromMilliseconds(200), .awake);
            waited_ms += 200;
        }
    }

    if (!arriving and asked.open and enter.len > 0 and init.environ_map.get("PUBLR_NO_BROWSER") == null) {
        core.login.open_browser(init, enter);
    }

    // The copy loads its media from the site it copies, through `media_origin`, whose install
    // is the running site's queued work; placeholders stand in when that cannot be set up (a
    // Publr without `media.base`, the marketplace out of reach).
    if (!media) {
        if (site_data.media_from(config, publr, folder, site.address)) {
            try base_with_media_origin(config, publr, folder);
            try said.print("Media loads from {s}: none came down.\n", .{site.address});
        } else {
            const written = try placeholders_served(config, publr, folder);

            try said.print("Placeholders stand in for {d} media files; push never sends them.\n", .{written});
        }
    }

    return code;
}

/// Placeholders for a copy that is served already: its Publr writes them only while no server
/// runs, so it stops for the moment that takes.
fn placeholders_served(config: *Config, publr: []const u8, folder: []const u8) !u32 {
    std.debug.assert(folder.len > 0);

    var site = try core.sites.load(config, folder, std.fs.path.dirname(folder) orelse folder);

    try core.server.stop(config, &site);

    const written = site_data.write_placeholders(config, publr, folder);

    try core.server.start(config, &site, publr);

    return written;
}

/// `media_origin`, set up in the copy after its base came down, is the copy's own, never its
/// work: the base is made again from the copy, which holds nothing else of its own yet, so a
/// push leaves the plugin out and never installs it on the site.
fn base_with_media_origin(config: *Config, publr: []const u8, folder: []const u8) !void {
    std.debug.assert(folder.len > 0);

    var link = try links.read_clone(config, folder, publr) orelse return;

    link.since = try site_data.base_from_folder(config, publr, folder, true);
    try links.write_clone(config, folder, link);
}

/// The clone stopped: the page says why a moment before its server goes, and the folder
/// goes with it.
fn give_up(config: *Config, move: *Move, local: *core.Site, folder: []const u8, why: []const u8) void {
    move.fail(why);
    std.Io.sleep(config.io, .fromSeconds(3), .awake) catch {
        std.log.debug("clone: the page was not given its moment", .{});
    };
    core.server.stop(config, local) catch |err| {
        std.log.warn("clone: stopping the page: {t}", .{err});
    };
    std.Io.Dir.cwd().deleteTree(config.io, folder) catch |removing| {
        std.log.warn("removing {s}: {t}", .{ folder, removing });
    };
}

/// The clone as a site of this computer's: listed, signed in as the account that cloned it
/// (the only one it has, an administrator there), started, its admin opened.
fn serve(
    config: *Config,
    out: *std.Io.Writer,
    folder: []const u8,
    email: []const u8,
    port: u16,
    self_path: []const u8,
    arriving: bool,
) !u8 {
    const parent = std.fs.path.dirname(folder) orelse folder;
    var listed = false;

    for (try config.entries()) |entry| {
        listed = listed or std.mem.eql(u8, entry, parent) or std.mem.eql(u8, entry, folder);
    }

    if (!listed and try config.add(folder)) {
        try config.save();
    }

    var site = try core.sites.load(config, folder, if (listed) parent else folder);

    site.local.email = email;
    site.local.port = port;
    site.local.created_ms = core.server.now_ms(config.io);
    try core.sites.save(config, site);

    const publr = try versions.binary_for(config, site);

    // Arriving, its server is up already and becomes the site once told it is in; only the
    // way to sign in is set up here.
    if (arriving) {
        try core.sign_on.configure(config, site, publr);
        try core.helper.ensure(config, self_path);
    } else {
        try core.project.set_up(config, &site, publr, self_path);
    }

    try out.print("  site   {s}\n  admin  {s}\n", .{
        try core.server.site_url(config.arena, site),
        try core.server.admin_url(config.arena, site),
    });

    return 0;
}

/// The site packed for this clone, downloaded and taken in as the folder and its base, the
/// page told how far at each step; the site's newest change it carries. Null, having said
/// why, when the site did not pack.
fn bring_down(
    config: *const Config,
    site: credentials.Site,
    publr: []const u8,
    folder: []const u8,
    media: bool,
    move: *Move,
) !?i64 {
    const arena = config.arena;
    const cwd = std.Io.Dir.cwd();
    const asked = if (media) "{}" else "{\"media\":\"none\"}";
    const watch: transfer.Watch = .{
        .context = move,
        .packing = packing,
        .downloading = downloading,
    };
    // How far it is told through `move`; what the transfer would print of it goes nowhere.
    var quiet: std.Io.Writer.Discarding = .init(&.{});
    const made = try transfer.prepared(config.io, arena, site, asked, &quiet.writer, watch) orelse return null;
    const download = try std.fmt.allocPrint(arena, "{s}{s}", .{ folder, archive.extension });

    defer cwd.deleteFile(config.io, download) catch |err| {
        std.log.debug("removing {s}: {t}", .{ download, err });
    };

    move.step("downloading");
    move.bytes(0, made.bytes);
    try transfer.fetch(config.io, site, made.bytes, download, &quiet.writer, watch);

    const exported = try site_data.scratch_beside(config, folder, "clone");
    defer cwd.deleteTree(config.io, exported) catch |err| {
        std.log.warn("removing {s}: {t}", .{ exported, err });
    };

    move.step("unpacking");

    const manifest = try archive.read(config.io, arena, download, exported);
    const base = try std.fs.path.join(arena, &.{ folder, site_data.base_dir });

    try import_watched(config, publr, folder, exported, move);
    try site_data.import_from(config, publr, base, exported, .{
        .media = false,
    });
    try site_data.keep_only_database(config.io, arena, base);

    return manifest.latest_change;
}

fn packing(context: *anyopaque, through: u32) void {
    const move: *Move = @ptrCast(@alignCast(context));

    // In ten-thousandths of the way: told as bytes of a whole.
    move.bytes(through, 10_000);
}

fn downloading(context: *anyopaque, done_bytes: u64, total_bytes: u64) void {
    const move: *Move = @ptrCast(@alignCast(context));

    move.bytes(done_bytes, total_bytes);
}

/// The import run beside, the page told how much of the site the folder holds as it grows.
fn import_watched(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    exported: []const u8,
    move: *Move,
) !void {
    const Import = struct {
        config: Config,
        publr: []const u8,
        folder: []const u8,
        exported: []const u8,
        done: std.atomic.Value(bool) = .init(false),
        failure: ?anyerror = null,

        fn run(import: *@This()) void {
            var arena_state = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena_state.deinit();

            var own = import.config;

            own.arena = arena_state.allocator();
            site_data.import_from(&own, import.publr, import.folder, import.exported, .{}) catch |err| {
                import.failure = err;
            };
            import.done.store(true, .release);
        }
    };
    var import: Import = .{
        .config = config.*,
        .publr = publr,
        .folder = folder,
        .exported = exported,
    };
    // What the folder will hold, about: what came down, unpacked.
    const weight = @max(1, bytes_in(config, exported));
    const thread = try std.Thread.spawn(.{}, Import.run, .{&import});

    while (!import.done.load(.acquire)) {
        move.bytes(@min(bytes_in(config, folder), weight), weight);
        try std.Io.sleep(config.io, .fromMilliseconds(200), .awake);
    }

    thread.join();

    if (import.failure) |err| {
        return err;
    }
}

/// What the files under `folder` weigh, as far as a walk of it gets.
fn bytes_in(config: *const Config, folder: []const u8) u64 {
    var dir = std.Io.Dir.cwd().openDir(config.io, folder, .{
        .iterate = true,
    }) catch return 0;
    defer dir.close(config.io);

    var walker = dir.walk(config.arena) catch return 0;
    defer walker.deinit();

    var total: u64 = 0;
    var seen: u32 = 0;

    while (seen < 100_000) : (seen += 1) {
        const entry = (walker.next(config.io) catch return total) orelse return total;

        if (entry.kind != .file) {
            continue;
        }

        const stat = entry.dir.statFile(config.io, entry.basename, .{}) catch continue;

        total += stat.size;
    }

    return total;
}

/// This computer's device for the site `given` names, signing in first when it has none.
fn signed_in(
    init: std.process.Init,
    config: *const Config,
    out: *std.Io.Writer,
    given: []const u8,
) !?credentials.Site {
    const typed = if (std.mem.indexOfAny(u8, given, ".:/") == null)
        try std.fmt.allocPrint(config.arena, "https://{s}.publr.app", .{given})
    else
        given;
    const address = try credentials.normalize(config.arena, typed) orelse {
        std.debug.print("publr clone: {s} is not an address\n", .{given});
        return null;
    };

    if (try credentials.find(init, address) == null) {
        const words = [_][]const u8{ "login", address };

        if (try core.login.run(init, out, &words) != 0) {
            return null;
        }
    }

    return credentials.find(init, address);
}

/// Why a clone stopped, for people.
fn stopped_because(err: anyerror) []const u8 {
    return switch (err) {
        error.ConnectionRefused => "the site did not answer. Is it running?",
        error.ShortDownload, error.DownloadRefused => "the download broke off. Try again.",
        error.PublrFailed => "Publr could not take the site in; it said why above.",
        else => @errorName(err),
    };
}

/// A folder's name for a site given by its address: its first name, without the admin's
/// part (`test-m964yr--admin.publr.app` is `test-m964yr`, `admin.example.com` `example`).
pub fn name_of(address: []const u8) []const u8 {
    std.debug.assert(address.len > 0);

    const scheme_end = if (std.mem.indexOf(u8, address, "://")) |at| at + 3 else 0;
    const after_scheme = address[scheme_end..];
    const host_end = std.mem.indexOfAny(u8, after_scheme, ":/") orelse after_scheme.len;
    const host = after_scheme[0..host_end];
    const bare = if (std.mem.startsWith(u8, host, "admin.")) host["admin.".len..] else host;
    const first = bare[0 .. std.mem.indexOfScalar(u8, bare, '.') orelse bare.len];
    const cut = std.mem.indexOf(u8, first, "--") orelse first.len;

    return if (cut > 0) first[0..cut] else "site";
}

test "a folder is named after the site's first name" {
    try std.testing.expectEqualStrings("test-m964yr", name_of("https://test-m964yr--admin.publr.app"));
    try std.testing.expectEqualStrings("example", name_of("https://admin.example.com"));
    try std.testing.expectEqualStrings("shop", name_of("http://shop.localhost:8080/"));
}

test "clone's words" {
    try std.testing.expect(parse(&.{}) == null);
    try std.testing.expect(!parse(&.{ "shop", "--media", "none" }).?.media);
    try std.testing.expect(parse(&.{ "shop", "--media", "some" }) == null);
    try std.testing.expectEqualStrings("here", parse(&.{ "shop", "here" }).?.folder.?);
}
