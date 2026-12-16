//! Making a project: its folder and `publr.zon` (pinned to a release), then the site's own
//! Publr run to set it up: its first admin, the command trusted as its sign-on issuer, its
//! server started. Publr gives a project with no `apps` folder its starter app; an
//! admin-only project gets an empty one.

const std = @import("std");
const cloud_login = @import("cloud_login.zig");
const computer = @import("computer.zig");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");
const server = @import("server.zig");
const sign_on = @import("sign_on.zig");
const helper = @import("helper.zig");
const versions = @import("versions.zig");

const Config = config_module.Config;
const Site = sites_module.Site;

pub const Options = struct {
    /// No front end: an empty `apps` folder, so Publr adds no starter app.
    admin_only: bool = false,
    /// The release to pin; the newest when empty.
    publr: []const u8 = "",
    /// The site's first admin, ahead of the config's (`config admin`); empty leaves it to the
    /// config, else the Cloud account signed in here, else this computer's account
    /// (`computer.email`).
    admin: []const u8 = "",
    /// That admin's name; empty names them by their email.
    admin_name: []const u8 = "",
    /// The site's language (`pl`), ahead of the config's (`config language`); empty leaves it
    /// to the config, else English.
    language: []const u8 = "",
    /// The site's time zone (`Europe/Warsaw`), ahead of the config's (`config time-zone`);
    /// empty leaves it to the config, else this computer's.
    time_zone: []const u8 = "",
};

pub const time_zone_len_max: u32 = 64;

/// A zone's name as the time zone database spells it (`Europe/Warsaw`, `UTC`): letters,
/// digits, `_`, `+`, `-` and `/` between parts. Publr itself says whether it knows the zone.
pub fn valid_time_zone(name: []const u8) bool {
    if (name.len == 0 or name.len > time_zone_len_max) {
        return false;
    }

    if (name[0] == '/' or name[name.len - 1] == '/' or std.mem.indexOf(u8, name, "..") != null) {
        return false;
    }

    for (name) |char| {
        const allowed = std.ascii.isAlphanumeric(char) or
            char == '_' or char == '+' or char == '-' or char == '/';

        if (!allowed) {
            return false;
        }
    }

    return true;
}

/// This computer's time zone: `TZ` when it names one, else what `/etc/localtime` links to
/// (macOS and Linux), else `UTC`.
pub fn computer_time_zone(
    io: std.Io,
    arena: std.mem.Allocator,
    environ: *const std.process.Environ.Map,
) ![]const u8 {
    if (environ.get("TZ")) |given| {
        if (zone_in(std.mem.trimStart(u8, given, ":"))) |name| {
            return name;
        }
    }

    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = std.Io.Dir.readLinkAbsolute(io, "/etc/localtime", &buffer) catch return "UTC";

    if (zone_in(buffer[0..length])) |name| {
        return arena.dupe(u8, name);
    }

    return "UTC";
}

/// The zone a `TZ` value or a link into the zone files names: `Europe/Warsaw` from itself,
/// from `/usr/share/zoneinfo/Europe/Warsaw` or `/var/db/timezone/zoneinfo/Europe/Warsaw`.
fn zone_in(text: []const u8) ?[]const u8 {
    const marker = "zoneinfo/";
    const name = if (std.mem.lastIndexOf(u8, text, marker)) |at|
        text[at + marker.len ..]
    else
        text;

    // `posixrules` and `localtime` are files of the database, not zones.
    if (std.mem.eql(u8, name, "posixrules") or std.mem.eql(u8, name, "localtime")) {
        return null;
    }

    // UTC under its other names (`Etc/UTC` is what a fresh Linux machine or container
    // links to): Publr knows it as `UTC`.
    const utc_names = [_][]const u8{ "Etc/UTC", "Etc/UCT", "Etc/Universal", "Etc/Zulu", "Etc/GMT", "Etc/GMT0", "Etc/GMT+0", "Etc/GMT-0", "Etc/Greenwich", "UCT", "Universal", "Zulu", "GMT", "GMT0", "Greenwich" };

    for (utc_names) |utc_name| {
        if (std.mem.eql(u8, name, utc_name)) {
            return "UTC";
        }
    }

    return if (valid_time_zone(name)) name else null;
}

/// The zone a new site gets: the one given, else the config's, else this computer's.
pub fn time_zone_for(config: *const Config, given: []const u8) ![]const u8 {
    if (given.len > 0) {
        return given;
    }

    if (config.time_zone.len > 0) {
        return config.time_zone;
    }

    return computer_time_zone(config.io, config.arena, config.environ);
}

/// A language's code as Publr's packs name it: two to three lowercase letters (`pl`), each
/// pack the plugin `language_<code>`.
pub fn valid_language(code: []const u8) bool {
    if (code.len < 2 or code.len > 3) {
        return false;
    }

    for (code) |letter| {
        if (letter < 'a' or letter > 'z') {
            return false;
        }
    }

    return true;
}

/// How long a language pack may take to come from the plugin server.
const pack_wait_s_max: u32 = 120;

/// A new project named `name` in the default folder: made, set up, started.
/// `self_path` is the command itself, to start the helper with.
pub fn new(config: *Config, name: []const u8, self_path: []const u8, options: Options) !Site {
    const folder = try place(config, name, options);

    return finish(config, folder, config.folder, self_path, options);
}

/// The first half of `new`: the folder made in the default folder with its release pinned, so
/// the site is listed (Desktop can open its tab) before the release is fetched. `finish` does
/// the rest, with the default folder as the entry.
pub fn place(config: *Config, name: []const u8, options: Options) ![]const u8 {
    std.debug.assert(sites_module.valid_name(name));

    const folder = try std.fs.path.join(config.arena, &.{ config.folder, name });

    std.Io.Dir.cwd().access(config.io, folder, .{}) catch |err| switch (err) {
        error.FileNotFound => {
            try lay(config, folder, options);
            return folder;
        },
        else => return err,
    };

    std.debug.print("publr: {s} exists: `publr open {s}`, or `publr rm {s}` first\n", .{
        folder,
        name,
        name,
    });
    return error.Exists;
}

/// `folder` made a project, or an existing one set up and listed.
pub fn init(config: *Config, folder: []const u8, self_path: []const u8, options: Options) !Site {
    std.debug.assert(std.fs.path.isAbsolute(folder));

    const name = std.fs.path.basename(folder);
    const entry = try entry_of(config, folder);

    if (sites_module.is_site(config.io, config.arena, folder)) {
        var site = try sites_module.load(config, folder, entry);

        try list_folder(config, folder);

        if ((try versions.pin_of(config, folder)) == null) {
            try versions.set_pin(config, folder, try pick(config, options.publr));
        }

        try set_up(config, &site, try versions.binary_for(config, site), self_path);

        return site;
    }

    if (!sites_module.valid_name(name)) {
        std.debug.print("publr: a site's folder name is lowercase letters, digits and single " ++
            "hyphens, starting with a letter (up to {d}): {s}\n", .{ sites_module.name_len_max, name });
        return error.BadName;
    }

    try list_folder(config, folder);
    try lay(config, folder, options);

    return finish(config, folder, entry, self_path, options);
}

/// `folder` made with its release pinned: a site the list shows, not yet set up or started.
fn lay(config: *Config, folder: []const u8, options: Options) !void {
    const name = std.fs.path.basename(folder);
    const version = try pick(config, options.publr);
    const cwd = std.Io.Dir.cwd();

    try cwd.createDirPath(config.io, folder);
    try cwd.writeFile(config.io, .{
        .sub_path = try std.fs.path.join(config.arena, &.{ folder, sites_module.project_file }),
        .data = try std.fmt.allocPrint(config.arena, ".{{\n    .name = \"{s}\",\n    .publr = \"{s}\",\n}}\n", .{
            name,
            version,
        }),
    });

    if (options.admin_only) {
        try cwd.createDirPath(config.io, try std.fs.path.join(config.arena, &.{ folder, "apps" }));
    }
}

/// The second half of a new project, `lay` done: its release fetched, its time zone,
/// language and first admin set, its server started.
pub fn finish(
    config: *Config,
    folder: []const u8,
    entry: []const u8,
    self_path: []const u8,
    options: Options,
) !Site {
    var site = try sites_module.load(config, folder, entry);
    const publr = try versions.binary_for(config, site);

    site.local.created_ms = server.now_ms(config.io);
    try set_time_zone(config, &site, publr, options);

    const given = if (options.language.len > 0) options.language else config.language;
    // English is built in: nothing to install or choose.
    const language = if (std.mem.eql(u8, given, "en")) "" else given;

    if (language.len > 0) {
        try speak(config, &site, publr, language);
    }

    try make_admin(config, &site, publr, language, options);
    try set_up(config, &site, publr, self_path);

    return site;
}

/// The site's time zone, before its server first starts, so its jobs run on that clock from
/// the start. A zone the person chose (`--time-zone`, `config time-zone`) that Publr refuses
/// stops here; this computer's, when refused, leaves the site on UTC.
fn set_time_zone(config: *const Config, site: *Site, publr: []const u8, options: Options) !void {
    std.debug.assert(publr.len > 0);

    const zone = try time_zone_for(config, options.time_zone);
    const chosen = options.time_zone.len > 0 or config.time_zone.len > 0;

    // Every site starts on UTC.
    if (std.mem.eql(u8, zone, "UTC")) {
        return;
    }

    const words = [_][]const u8{ "--as-admin", "project", "set_time_zone", "--time_zone", zone };

    if (run(config, publr, site.folder, &words)) |_| {} else |err| {
        if (chosen) {
            return err;
        }

        std.debug.print("publr: this computer's time zone, {s}, was not taken; {s} stays on UTC\n", .{
            zone,
            site.name,
        });
    }
}

/// The zone the site at `folder` runs on, as its Publr says; empty when it cannot say (a
/// release older than time zones).
pub fn time_zone_of(config: *const Config, publr: []const u8, folder: []const u8) []const u8 {
    const result = std.process.run(config.arena, config.io, .{
        .argv = &.{ publr, "--as-admin", "project", "time_zone" },
        .cwd = .{
            .path = folder,
        },
    }) catch return "";

    if (!versions.succeeded(result.term)) {
        return "";
    }

    const text = result.stdout;
    const Zone = struct {
        name: []const u8,
    };
    const zone = std.json.parseFromSliceLeaky(Zone, config.arena, text, .{
        .ignore_unknown_fields = true,
    }) catch return "";

    return zone.name;
}

/// Who a new site's first admin is: the one given for it, else the default account email
/// (`config admin`), else the Cloud account this computer is signed in to; empty when none.
pub fn admin_email(config: *const Config, options: Options) ![]const u8 {
    if (options.admin.len > 0) {
        return options.admin;
    }

    return if (config.admin.len > 0) config.admin else cloud_login.account(config);
}

/// The site's first admin, made before it first starts, with a password of its own nobody
/// types (the command signs them in): the person's account (`admin_email`), else this
/// computer's (`computer.email`), so a new site always opens signed in, never on the setup
/// page. Signing in to Cloud later gives such a site the account (`claim`).
fn make_admin(
    config: *const Config,
    site: *Site,
    publr: []const u8,
    language: []const u8,
    options: Options,
) !void {
    std.debug.assert(publr.len > 0);
    std.debug.assert(site.folder.len > 0);

    const person = try admin_email(config, options);
    const email = if (person.len > 0) person else computer.email(config.io, config.arena, config.environ);
    const given_name = if (options.admin.len > 0) options.admin_name else config.admin_name;
    const name = if (given_name.len > 0) given_name else email[0 .. std.mem.indexOfScalar(u8, email, '@') orelse email.len];

    const init_args: []const []const u8 = &.{ "project", "init", "--email", email, "--display_name", name, "--language", language };

    _ = try run(config, publr, site.folder, if (language.len > 0) init_args else init_args[0..6]);
    site.local.email = email;
    try sites_module.save(config, site.*);
}

/// The site made to speak `language` before anyone sets it up: its translations installed from
/// the plugin server (the server started for that), then chosen as the site's language, so
/// the setup page, if there is one, asks for the first account in it. A Publr with
/// `plugin install_language` picks the packs itself (core's words, each plugin's); a release
/// before it takes the one pack `language_<code>`.
fn speak(config: *const Config, site: *Site, publr: []const u8, language: []const u8) !void {
    std.debug.assert(valid_language(language));
    std.debug.assert(site.folder.len > 0);

    try server.ensure_port(config, site);
    try server.start(config, site, publr);

    const pack = try std.fmt.allocPrint(config.arena, "language_{s}", .{language});
    const installing: []const []const u8 = if (installs_languages(config, publr, site.folder))
        &.{ "--as-admin", "plugin", "install_language", "--locale", language }
    else
        &.{ "--as-admin", "plugin", "install", "--name", pack };
    const asked_text = try run(config, publr, site.folder, installing);
    const Asked = struct {
        asked: []const u8,
    };
    const asked = try std.json.parseFromSliceLeaky(Asked, config.arena, asked_text, .{
        .ignore_unknown_fields = true,
    });
    var waited: u32 = 0;

    while (waited < pack_wait_s_max) : (waited += 1) {
        const answer_text = try run(config, publr, site.folder, &.{ "--as-admin", "job", "answer", "--id", asked.asked });
        const Answer = struct {
            state: []const u8,
            problem: []const u8 = "",
        };
        const answer = try std.json.parseFromSliceLeaky(Answer, config.arena, answer_text, .{
            .ignore_unknown_fields = true,
        });

        if (std.mem.eql(u8, answer.state, "done")) {
            break;
        }

        if (std.mem.eql(u8, answer.state, "failed")) {
            std.debug.print("publr: the {s} language pack could not be installed: {s}\n", .{
                language,
                answer.problem,
            });
            return error.LanguageNotInstalled;
        }

        try std.Io.sleep(config.io, .fromSeconds(1), .awake);
    } else {
        std.debug.print("publr: the {s} language pack took too long to install\n", .{language});
        return error.LanguageNotInstalled;
    }

    _ = try run(config, publr, site.folder, &.{ "--as-admin", "project", "set_admin_language", "--language", language });
}

fn pick(config: *const Config, given: []const u8) ![]const u8 {
    if (given.len > 0) {
        return given;
    }

    // The release Cloud runs (the newest when Cloud cannot be asked): a new site never gets
    // ahead of Cloud, where it may go.
    return @import("compat.zig").cloud_release(config);
}

/// The site's server started, the command trusted as its sign-on issuer, the helper running.
pub fn set_up(config: *const Config, site: *Site, publr: []const u8, self_path: []const u8) !void {
    std.debug.assert(publr.len > 0);

    try server.ensure_port(config, site);
    try server.start(config, site, publr);

    try sign_on.configure(config, site.*, publr);
    try helper.ensure(config, self_path);
}

/// The entry of the list `folder` belongs under: a listed folder of sites around it, or the
/// folder itself.
fn entry_of(config: *const Config, folder: []const u8) ![]const u8 {
    const parent = std.fs.path.dirname(folder) orelse return folder;

    for (try config.entries()) |entry| {
        if (std.mem.eql(u8, entry, parent) or std.mem.eql(u8, entry, folder)) {
            return entry;
        }
    }

    return folder;
}

/// `folder` listed, unless it is a site in a listed folder of sites already.
fn list_folder(config: *Config, folder: []const u8) !void {
    const entry = try entry_of(config, folder);

    if (!std.mem.eql(u8, entry, folder)) {
        return;
    }

    if (try config.add(folder)) {
        try config.save();
    }
}

/// Whether the Publr at `publr` has `plugin install_language`: its `--help` answers, which
/// asks nothing of the site and prints nothing here.
fn installs_languages(config: *const Config, publr: []const u8, folder: []const u8) bool {
    std.debug.assert(publr.len > 0);
    std.debug.assert(folder.len > 0);

    const result = std.process.run(config.arena, config.io, .{
        .argv = &.{ publr, "plugin", "install_language", "--help" },
        .cwd = .{
            .path = folder,
        },
    }) catch return false;

    return versions.succeeded(result.term);
}

/// A Publr command in `folder`; its output, or an error with it printed.
pub fn run(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    args: []const []const u8,
) ![]const u8 {
    return run_as(config, publr, folder, args, .loud);
}

/// A Publr command in `folder`; its output, or an error with nothing printed: for a caller
/// that says in its own words what a failure means (an older Publr, a database it refuses).
pub fn run_quiet(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    args: []const []const u8,
) ![]const u8 {
    return run_as(config, publr, folder, args, .quiet);
}

fn run_as(
    config: *const Config,
    publr: []const u8,
    folder: []const u8,
    args: []const []const u8,
    failure: enum { loud, quiet },
) ![]const u8 {
    std.debug.assert(args.len > 0);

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
        if (failure == .quiet) {
            return error.PublrFailed;
        }

        std.debug.print("publr: `publr {s}` failed in {s}:\n{s}{s}\n", .{
            args[0],
            folder,
            result.stdout,
            result.stderr,
        });
        return error.PublrFailed;
    }

    return result.stdout;
}

test "UTC under its other names is UTC" {
    try std.testing.expectEqualStrings("UTC", zone_in("/usr/share/zoneinfo/Etc/UTC").?);
    try std.testing.expectEqualStrings("UTC", zone_in("Etc/UTC").?);
    try std.testing.expectEqualStrings("Europe/Warsaw", zone_in("/usr/share/zoneinfo/Europe/Warsaw").?);
}

test "time zones by their names" {
    try std.testing.expect(valid_time_zone("Europe/Warsaw"));
    try std.testing.expect(valid_time_zone("America/Argentina/Buenos_Aires"));
    try std.testing.expect(valid_time_zone("Etc/GMT+5"));
    try std.testing.expect(valid_time_zone("UTC"));
    try std.testing.expect(!valid_time_zone(""));
    try std.testing.expect(!valid_time_zone("/etc/localtime"));
    try std.testing.expect(!valid_time_zone("Europe/../Warsaw"));
    try std.testing.expect(!valid_time_zone("Europe Warsaw"));
}

test "the computer's zone from TZ or the localtime link" {
    try std.testing.expectEqualStrings("Europe/Warsaw", zone_in("/var/db/timezone/zoneinfo/Europe/Warsaw").?);
    try std.testing.expectEqualStrings("Europe/Warsaw", zone_in("/usr/share/zoneinfo/Europe/Warsaw").?);
    try std.testing.expectEqualStrings("Asia/Tokyo", zone_in("Asia/Tokyo").?);
    try std.testing.expect(zone_in("/usr/share/zoneinfo/posixrules") == null);
    try std.testing.expect(zone_in("/etc/localtime") == null);
}
