//! `publr`: one command for Publr sites on this computer and on Cloud. It answers its own
//! commands anywhere; inside a site's folder every other command goes to the Publr that site
//! runs, with the words unchanged.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core.zig");

const login_module = core.login;
const mcp_command = @import("commands/mcp.zig");
const setup_command = @import("commands/setup.zig");
const skill_command = @import("commands/skill.zig");
const upgrade_command = @import("commands/upgrade.zig");
const plugin_build_command = @import("commands/plugin_build.zig");
const plugin_module_command = @import("commands/plugin_module.zig");
const media_add_command = @import("commands/media_add.zig");
const pack_command = @import("commands/pack.zig");
const clone_command = @import("commands/clone.zig");
const pull_command = @import("commands/pull.zig");
const push_command = @import("commands/push.zig");
const deploy_command = @import("commands/deploy.zig");
const seed_command = @import("commands/seed.zig");
const report_command = @import("commands/report.zig");
const screenshot_command = @import("commands/screenshot.zig");
const done_command = @import("commands/done.zig");
const toolchain = @import("commands/toolchain.zig");
const clash = @import("clash.zig");

const Config = core.Config;
const Site = core.Site;
const Sites = core.Sites;
const server = core.server;
const versions = core.versions;
const compat = core.compat;

pub const version = "0.5.1";

const usage =
    \\publr: Publr sites on this computer and on Cloud
    \\
    \\  publr presets              the kinds of app a new site may start with
    \\  publr new <name>           a new site in the default folder, started, opened
    \\                             --for "<request>": what the person asked; picks the
    \\                             preset, answers the marketplace plugins that fit and
    \\                             starts the plan in .publr/plan.md
    \\                             --like <site>: that site's apps, design system and
    \\                             plugins (installed ones at its versions), no content
    \\                             --admin-only: no front end, / opens the admin
    \\                             --preset <name> [--answer <input>=<words>...]: its
    \\                             first app from a preset (`publr presets` lists them
    \\                             and what each asks), and the message for your AI tool
    \\                             --publr <version>: that release, not the newest
    \\                             --admin <email> [--admin-name <name>]: its first admin
    \\                             --language <code>: its language (pl), not the default
    \\                             --time-zone <name>: its time zone (Europe/Warsaw), not
    \\                             the default (else this computer's)
    \\                             --no-open: nothing opened, Desktop or browser
    \\                             (`publr open` later)
    \\  publr init [<path>]        that folder made a site, or set up and listed (.: here)
    \\  publr ls [--json]          every site: on this computer (in every listed folder), on
    \\                             Cloud, and the self-hosted ones signed in to
    \\  publr start <name>...      start sites in the background
    \\  publr stop <name>...       stop sites (--all: every one)
    \\  publr restart <name>...    stop, then start
    \\  publr open [<name>] [path] the admin in your browser, signed in (or any page: / )
    \\                             --print: the signed-in link instead (good for a minute, once)
    \\                             a whole address on the site opens at its path (a review)
    \\                             a Cloud project's name or a self-hosted site's address: its admin
    \\  publr admin <email> [<name>] [--name <their name>]
    \\                             that email the site's admin, with the link where they set
    \\                             their password (an hour, once): for a person with no
    \\                             Cloud sign-in and no `config admin`
    \\  publr logs [<name>]        the end of the site's server log (--env <branch>, or the
    \\                             branch's name: that branch's, which says why its preview
    \\                             fails)
    \\  publr screenshot [<name>] [<path>]
    \\                             a page as a PNG, its file's path printed, taken by Chrome,
    \\                             Chromium, Edge or Brave here (--env <branch>: as the branch
    \\                             shows it; --width 390: a phone's; --full: the whole page,
    \\                             not the window; --dark: its dark look; --out <file.png>)
    \\  publr [--env <branch>] done [<name>] "<what was built>"
    \\                             the finish block a session ends with: the site, its admin,
    \\                             the branch's review link or Put it live, and what
    \\                             was built, in one or two lines; then opens the site in
    \\                             Publr Desktop, or your browser without it
    \\  publr rm <name> [--yes]    stop it and move it to its folder's .trash
    \\  publr rename <name> <new>  its folder renamed (a running site restarts); one on
    \\                             Cloud is renamed on Cloud instead, its address unchanged
    \\  publr upgrade <name>...    moved to the newest Publr its host runs, once that Publr
    \\                             checked a copy of it: every plugin, every page (--check:
    \\                             only say what would stop it; --report: that, and every page
    \\                             on both releases side by side in your browser; --prompt: as
    \\                             work for an agent; --to <release>; --anyway: with what would
    \\                             stop working; --yes: agree to what is kept aside; --all:
    \\                             every site)
    \\  publr desktop [<name>]     Publr Desktop opened
    \\    desktop install [<name>]   the newest Publr Desktop put in Applications with no
    \\                               window, then opened (installed already: opened)
    \\    desktop invite             the words to ask the person in, when Desktop is missing
    \\  publr config               where sites go and which folders hold them
    \\    config folder <path>       the default folder
    \\    config folders add|remove <path>
    \\    config publr <path>|<release> [<name>...]
    \\                               a Publr those sites (or every site) run instead of
    \\                               their pinned releases (one built from source, say)
    \\    config publr --unset [<name>...]
    \\                               back to their pinned releases
    \\    config admin <email> [--name <name>]
    \\                               the default account email: every new site's first admin
    \\                               (not set: the Cloud account, else this computer's, which
    \\                               a site gives up for yours at its next sign-in); --unset
    \\    config language <code>|--unset
    \\                               every new site's language (pl), its admin speaking it
    \\                               from the start, its language pack installed
    \\    config time-zone <name>|--unset
    \\                               every new site's time zone (Europe/Warsaw); not set:
    \\                               this computer's
    \\    config auto-update on|off|--unset
    \\                               sites here move to the Publr Cloud runs by themselves,
    \\                               each only when that Publr checked a copy of it and
    \\                               everything works (not set: only while Desktop runs)
    \\  publr versions             the Publr releases kept, and which site runs which
    \\    versions use <version> <name>...|--all
    \\    versions fetch [<version>]  a release kept for new sites, fetched now (default: the
    \\                               one a new site runs), so later steps need no network
    \\
    \\  publr login <address>      this computer signed in to a Publr site, approved there
    \\                             --name, --scope read|write|production|publish,
    \\                             --no-browser, --claim <code>, --sign-on <token>
    \\  publr logout [<address>]   signed out there, and forgotten here
    \\  publr whoami [<address>]   who this computer is there, and what it may do
    \\  publr cloud login          this computer signed in to Publr Cloud by a link approved on
    \\                             any device (--cloud <dashboard>); Publr Desktop with it
    \\  publr cloud logout         signed out there, in Publr Desktop too
    \\  publr deploy               this site made a Publr Cloud project (also `cloud deploy`)
    \\                             --space, --slug <address>, --name, --cloud <dashboard>
    \\  publr clone <address>      a site brought down into the default folder, on its release,
    \\                             started and opened ([<folder>], --media all|none, --size,
    \\                             --no-open, --no-serve)
    \\  publr push                 this clone's work sent up as a branch for review
    \\  publr pull [--check]       the site brought down again (--check: where it is, as JSON)
    \\  publr pack [<file>]        the site here as one file; `publr unpack <file>` back
    \\  publr mcp [--folder <path>]  Publr for an agent's tool: the site its folder works on
    \\  publr setup cursor|claude|codex  Publr added to that tool, for every project
    \\  publr skill [install]      the build-on-publr skill, printed or written for agents
    \\                             --agent claude|codex|cursor|pi, --dir <path>
    \\  publr plugin build --name <n>  a sandboxed plugin built, checked and installed in the
    \\                             site here or at --site (--dir, --with <x.wasm>, --out <file>)
    \\  publr plugin module --name <n> --out <file>  an installed plugin's module, from the
    \\                             site here or at --site, every piece asked and written
    \\  publr media add --file <path>  a file on this computer added to the library of the
    \\                             site here or at --site (--filename, --folder, --type)
    \\  publr plugin sdk --out <folder>  the SDK plugins build against, as the site here (or at
    \\                             --site) runs it
    \\  publr zig <args>           the compiler it carries (wasm32 only)
    \\  publr report ["<what happened>"]  this session packed for Publr to see: shown first,
    \\                             sent only with --send <file> (--notes, --transcript)
    \\
    \\Inside a site's folder every other command goes to the Publr it runs:
    \\`publr content list`, `publr serve`, `publr agents`.
    \\`publr --env <branch> <command>` runs it in one of the site's branches (`--branch <branch>`
    \\is the same).
    \\To a site elsewhere: `publr --site <address> [--env <copy>] <command>`, or PUBLR_SITE,
    \\or from a folder whose .publr/site names it.
    \\`publr --publr <path>|<release> <command>`: every site runs that Publr for this call.
    \\
;

pub fn main(init: std.process.Init) u8 {
    return run(init) catch |err| {
        switch (err) {
            error.Usage => refuse_words(init),
            error.NoSuchSite => std.debug.print("publr: no such site; `publr ls` lists them\n", .{}),
            error.NotASite, error.BadConfig, error.ConfigNewer, error.Refused => {},
            error.PermissionDenied, error.AccessDenied => refused_somewhere(init),
            else => std.debug.print("publr: {t}\n", .{err}),
        }

        return 1;
    };
}

/// Words the command refused, said: a flag a command of its own does not take in one line,
/// else that command's lines of the usage; the whole usage for any other command.
fn refuse_words(init: std.process.Init) void {
    const arena = init.arena.allocator();
    const args = init.minimal.args.toSlice(arena) catch &.{};
    const text = refusal_of(arena, args) catch usage;

    std.debug.print("{s}", .{text});
}

/// What `refuse_words` says for `args` (the program's name first).
fn refusal_of(arena: std.mem.Allocator, args: []const []const u8) ![]const u8 {
    if (args.len < 2) {
        return usage;
    }

    var words: []const []const u8 = args[1..];
    _ = take_globals(arena, &words) catch return usage;

    if (words.len == 0 or own(words) == null) {
        return usage;
    }

    const name = words[0];
    const help = (try help_of(arena, usage, name)) orelse return usage;

    for (words[1..]) |word| {
        if (word.len < 2 or word[0] != '-') {
            continue;
        }

        const flag = word[0 .. std.mem.indexOfScalar(u8, word, '=') orelse word.len];

        if (takes_flag(help, flag)) {
            continue;
        }

        const flags = try flags_of(arena, help);

        if (flags.len == 0) {
            return std.fmt.allocPrint(arena, "publr: unknown flag \"{s}\"; publr {s} takes " ++
                "none (`publr {s} --help`)\n", .{ flag, name, name });
        }

        return std.fmt.allocPrint(arena, "publr: unknown flag \"{s}\"; publr {s} takes {s} " ++
            "(`publr {s} --help` says what each does)\n", .{ flag, name, flags, name });
    }

    return help;
}

/// Whether `help` names `flag` whole: `--admin` is not taken by `--admin-only` alone.
fn takes_flag(help: []const u8, flag: []const u8) bool {
    std.debug.assert(flag.len > 0);

    var from: usize = 0;

    while (std.mem.indexOfPos(u8, help, from, flag)) |at| {
        const end = at + flag.len;
        const before_ok = at == 0 or !flag_char(help[at - 1]);
        const after_ok = end == help.len or !flag_char(help[end]);

        if (before_ok and after_ok) {
            return true;
        }

        from = at + 1;
    }

    return false;
}

fn flag_char(char: u8) bool {
    return std.ascii.isAlphanumeric(char) or char == '-';
}

/// The `--flags` `help` names, each once, in order, joined by ", ".
fn flags_of(arena: std.mem.Allocator, help: []const u8) ![]const u8 {
    var seen: std.ArrayList([]const u8) = .empty;
    var index: usize = 0;

    while (std.mem.indexOfPos(u8, help, index, "--")) |at| {
        var end = at + 2;

        while (end < help.len and flag_char(help[end])) : (end += 1) {}

        index = end;

        if (end == at + 2 or (at > 0 and flag_char(help[at - 1]))) {
            continue;
        }

        const flag = help[at..end];

        for (seen.items) |known| {
            if (std.mem.eql(u8, known, flag)) break;
        } else {
            try seen.append(arena, flag);
        }
    }

    return std.mem.join(arena, ", ", seen.items);
}

test "a flag a command does not take is refused in one line" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    const said = try refusal_of(arena.allocator(), &.{ "publr", "new", "shop", "--nope" });

    try std.testing.expect(std.mem.startsWith(u8, said, "publr: unknown flag \"--nope\"; " ++
        "publr new takes --for, --like, --admin-only, --preset, --answer, --publr, --admin, "));
    try std.testing.expect(std.mem.endsWith(u8, said, "--no-open (`publr new --help` says " ++
        "what each does)\n"));
    try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, said, "\n"));

    const taken = try refusal_of(arena.allocator(), &.{ "publr", "new", "--admin" });

    try std.testing.expect(std.mem.startsWith(u8, taken, "  publr new <name>"));

    const none = try refusal_of(arena.allocator(), &.{ "publr", "rename", "-x" });

    try std.testing.expectEqualStrings("publr: unknown flag \"-x\"; publr rename takes none " ++
        "(`publr rename --help`)\n", none);
    try std.testing.expectEqualStrings(usage, try refusal_of(arena.allocator(), &.{"publr"}));
}

/// A refusal the command did not catch where it happened: the folders it writes, named, and
/// the way out of a sandbox.
fn refused_somewhere(init: std.process.Init) void {
    const arena = init.arena.allocator();
    const root = core.config.root_of(arena, init.environ_map) catch "its config folder";
    const cache = core.config.cache_of(arena, init.environ_map) catch "its cache folder";

    std.debug.print("publr: this computer refused access to a file or folder it needs: its " ++
        "config ({s}), its cache ({s}) or the site's folder\n" ++
        "  In a sandbox, run publr outside it, or point its folders at ones it may write:\n" ++
        "  PUBLR_CONFIG=$PWD/.publr/config PUBLR_CACHE_DIR=$PWD/.publr/cache publr ...\n", .{ root, cache });
}

pub const Command = enum {
    new,
    admin,
    done,
    presets,
    init,
    ls,
    start,
    stop,
    restart,
    open,
    logs,
    screenshot,
    rm,
    rename,
    upgrade,
    desktop,
    config,
    versions,
    helper,
    router,
    login,
    logout,
    whoami,
    cloud,
    mcp,
    setup,
    skill,
    zig,
    pack,
    unpack,
    clone,
    pull,
    push,
    deploy,
    help,
    @"--help",
    @"-h",
    @"--version",
};

fn run(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);

    // Before the config is read: other commands ask it (`core.command`), whatever the config.
    if (args.len == 2 and std.mem.eql(u8, args[1], "--version")) {
        try print_version(init, arena);
        return 0;
    }

    // Desktop's command run by its full path in an account where Desktop never started: on
    // the PATH from now on, said once.
    const running = std.process.executablePathAlloc(init.io, arena) catch "";

    if (core.desktop.put_on_path(init.io, arena, init.environ_map, running)) |said| {
        std.debug.print("{s}\n", .{said});
    }

    var config = try Config.load(init.io, arena, init.environ_map);

    var words: []const []const u8 = args[1..];
    var globals = try take_globals(arena, &words);

    if (words.len == 0) {
        return error.Usage;
    }

    if (globals.publr) |given| {
        if (given.len == 0) {
            return error.Usage;
        }

        config.call_publr = try versions.resolve(&config, given);
    }

    try find_branch(init, &config, &words, &globals);

    // `plugin build` is the command's; `plugin` itself, and every other word of it, Publr's.
    if (plugin_build_command.handles(words)) {
        const address = try elsewhere(init, &config, globals);

        return plugin_build_command.run_command(init, &config, address, globals.env, words);
    }

    // `report` is the command's: it packs this session, and sends it only when asked.
    if (std.mem.eql(u8, words[0], "report")) {
        const address = try elsewhere(init, &config, globals);

        return report_command.run(init, &config, address, globals.env, version, words[1..]);
    }

    // `plugin module --out` is the command's: it asks for every piece and writes the file.
    if (plugin_module_command.handles(words)) {
        const address = try elsewhere(init, &config, globals);

        if (globals.env != null and address == null) {
            return env_on_this_computer();
        }

        return plugin_module_command.run(init, &config, address, globals.env, words);
    }

    // `media add` is the command's: the file is on this computer, so it is read here.
    if (media_add_command.handles(words)) {
        return add_media(init, &config, try elsewhere(init, &config, globals), globals.env, words);
    }

    const chosen = own(words) orelse {
        if (try elsewhere(init, &config, globals)) |address| {
            // A seed's file is on this computer: read here, sent in batches.
            if (seed_command.seed_at(words) != null) {
                return seed_with_output(init, address, globals.env, words);
            }

            return forward(init, address, globals.env, words);
        }

        return hand_on(init, &config, globals.env, words);
    };

    if (globals.env != null and chosen != .logs and chosen != .screenshot and chosen != .done) {
        std.debug.print("publr: --env names a branch of a site on Cloud, for a command sent " ++
            "to it (`publr --site <address> --env <branch> <command>`); `{s}` is this " ++
            "command's own and takes none\n", .{words[0]});
        return 2;
    }

    const rest: []const []const u8 = words[1..];
    var out_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};

    // `publr new --help`: that command's lines of the usage, and nothing done.
    if (rest.len > 0 and (std.mem.eql(u8, rest[rest.len - 1], "--help") or
        std.mem.eql(u8, rest[rest.len - 1], "-h")))
    {
        try out.writeAll(try help_of(arena, usage, words[0]) orelse usage);
        return 0;
    }

    const self_path = try std.process.executablePathAlloc(init.io, arena);

    config.command = self_path;

    // A person's first steps at a terminal offer Publr to the AI tools here, once.
    if (setup_command.offers_on(words[0])) {
        setup_command.offer(init, &config, out);
    }

    switch (chosen) {
        .new => try new(init, &config, out, rest, self_path),
        .admin => try admin_of(&config, out, rest),
        .presets => try list_presets(&config, out, rest),
        .init => try init_folder(&config, out, rest, self_path),
        .ls => try list(&config, out, rest),
        .start => for (try many(&config, rest)) |site| try start(&config, out, site, self_path),
        .stop => for (try many(&config, rest)) |site| try stop(&config, out, site),
        .restart => for (try many(&config, rest)) |site| {
            try stop(&config, out, site);
            try start(&config, out, site, self_path);
        },
        .open => try open(init, &config, out, rest, self_path),
        .logs => try logs(&config, out, rest, globals.env),
        .rm => try remove(init, &config, out, rest),
        .rename => return rename_site(&config, out, rest),
        .upgrade => return upgrade_of(&config, out, rest),
        .desktop => try desktop(init, &config, out, rest),
        .config => try configure(&config, out, rest),
        .versions => try versions_command(&config, out, rest),
        .helper => try core.helper.serve(init),
        .router => try core.router.serve(init, rest),
        .login, .logout, .whoami => {
            // `--site` names the address when the words do not; else, in a site's own
            // folder, that site's.
            const named = globals.site orelse if (rest.len == 0) try site_here(init, &config) else null;
            const account = if (named != null and rest.len == 0)
                &[_][]const u8{ words[0], named.? }
            else
                words;

            return login_module.run(init, out, account);
        },
        .cloud => {
            if (std.mem.eql(u8, rest[0], "deploy")) {
                return deploy_command.run(init, &config, out, rest[1..]);
            }

            return cloud(init, out, rest);
        },
        .mcp => return mcp_command.run(init, rest),
        .setup => return setup_command.run(init, out, rest),
        .skill => return skill_command.run(init, out, rest),
        .screenshot => return screenshot(init, &config, out, rest, globals.env),
        .done => return done(init, &config, out, rest, globals.env, self_path),
        .pack => return pack_command.pack(&config, out, rest),
        .unpack => return pack_command.unpack(&config, out, rest),
        .clone => return clone_command.run(init, &config, out, rest, self_path),
        .pull => return pull_command.run(init, &config, out, rest),
        .push => return push_command.run(init, &config, out, rest),
        .deploy => return deploy_command.run(init, &config, out, rest),
        .zig => return toolchain.run(init, rest),
        .help, .@"--help", .@"-h" => try out.writeAll(usage),
        .@"--version" => try print_version(init, arena),
    }

    return 0;
}

/// The command's own, from the first words; null for every other command, which goes to a
/// site's Publr. Of `cloud`, `login`, `logout` and `deploy` are the command's.
pub fn own(words: []const []const u8) ?Command {
    std.debug.assert(words.len > 0);

    const chosen = std.meta.stringToEnum(Command, words[0]) orelse return null;

    const cloud_own = words.len >= 2 and
        (std.mem.eql(u8, words[1], "login") or std.mem.eql(u8, words[1], "logout") or
            std.mem.eql(u8, words[1], "deploy"));

    if (chosen == .cloud and !cloud_own) {
        return null;
    }

    return chosen;
}

const Globals = struct {
    /// `--site <address>`: the Publr elsewhere a command goes to.
    site: ?[]const u8 = null,
    /// `--env <name>` (or `--branch <name>`, the same): one of the site's copies, a branch, on
    /// a site elsewhere or here.
    env: ?[]const u8 = null,
    /// `--publr <release|path>`: the Publr every site runs for this call.
    publr: ?[]const u8 = null,
};

/// `--env`, or `--branch`: the same flag, naming one of the site's copies.
fn env_flag(flag: []const u8) bool {
    return std.mem.eql(u8, flag, "--env") or std.mem.eql(u8, flag, "--branch");
}

/// The leading `--site <address>`, `--env <name>` and `--publr <release|path>`, in any order,
/// taken off the words, also from among the site's Publr's own leading flags (`--as-admin
/// --env x`), which stay in their order.
fn take_globals(arena: std.mem.Allocator, words: *[]const []const u8) !Globals {
    var globals: Globals = .{};
    var kept: std.ArrayList([]const u8) = .empty;
    var index: usize = 0;

    while (index + 1 < words.len and std.mem.startsWith(u8, words.*[index], "--")) {
        const flag = words.*[index];
        const value = words.*[index + 1];

        if (std.mem.eql(u8, flag, "--site") and globals.site == null) {
            globals.site = value;
        } else if (env_flag(flag) and globals.env == null) {
            globals.env = value;
        } else if (std.mem.eql(u8, flag, "--publr") and globals.publr == null) {
            globals.publr = value;
        } else if (core.branch_words.publr_valued(flag)) {
            try kept.appendSlice(arena, &.{ flag, value });
        } else if (std.mem.eql(u8, flag, "--as-admin")) {
            try kept.append(arena, flag);
            index += 1;
            continue;
        } else {
            break;
        }

        index += 2;
    }

    std.debug.assert(index <= words.len);

    if (kept.items.len == 0) {
        words.* = words.*[index..];
    } else {
        try kept.appendSlice(arena, words.*[index..]);
        words.* = kept.items;
    }

    if (globals.site) |site| {
        if (site.len == 0) {
            return error.Usage;
        }
    }

    return globals;
}

/// The address of the site whose folder this is, or holds this one; null outside one, for
/// one that names a site elsewhere (`.publr/site`), and for one never started (no port yet).
fn site_here(init: std.process.Init, config: *const Config) !?[]const u8 {
    if (try core.credentials.folder_site(init) != null) {
        return null;
    }

    const here = try std.process.currentPathAlloc(init.io, config.arena);
    const folder = try core.sites.around(init.io, config.arena, here) orelse return null;
    const site = try core.sites.load(config, folder, folder);

    if (site.local.port == 0) {
        return null;
    }

    return try core.server.site_url(config.arena, site);
}

/// The branch a command is about, said in its words, put in `globals`: an `--env` after the
/// command (unless the command has one of its own), and the branch `merge status` asks about.
/// A branch this folder's site has not, of a folder linked to a site elsewhere, is that site's:
/// the command goes there.
fn find_branch(
    init: std.process.Init,
    config: *const Config,
    words: *[]const []const u8,
    globals: *Globals,
) !void {
    const branch_words = core.branch_words;

    if (globals.env == null and takes_env(words.*)) {
        if (try branch_words.env_after(config.arena, words.*)) |given| {
            if (!try has_own_env(init, config, globals.*, words.*)) {
                words.* = given.words;
                globals.env = given.env;
            }
        }
    }

    const address = try elsewhere(init, config, globals.*);
    const here = try std.process.currentPathAlloc(init.io, config.arena);
    const folder = if (address == null) try core.sites.around(init.io, config.arena, here) else null;
    const link = if (folder) |at| try core.links.kept(config, at) else null;
    const branch = if (link) |clone| clone.branch else null;

    if (try branch_words.status_of(config.arena, words.*, globals.env, branch)) |status| {
        words.* = status.words;

        if (folder == null or !is_branch_folder(folder.?, status.env)) {
            globals.env = status.env;
        }
    }

    if (folder == null or globals.env == null or own(words.*) != null) {
        return;
    }

    const site = try core.links.address_of(config, folder.?) orelse return;
    const publr = try versions.binary_for(config, try core.sites.load(config, folder.?, folder.?));
    const locate = [_][]const u8{ "--as-admin", "branch", "locate", "--name", globals.env.? };

    if (core.project.run_quiet(config, publr, folder.?, &locate)) |_| {
        return;
    } else |err| if (err != error.PublrFailed) {
        return err;
    }

    std.debug.print("publr: {s} is no branch here; asking {s}\n", .{ globals.env.?, site });
    globals.site = site;
}

/// Whether the command may name a branch: every command of a site's, and the command's own
/// that look at one.
fn takes_env(words: []const []const u8) bool {
    const chosen = own(words) orelse return true;

    return chosen == .logs or chosen == .screenshot or chosen == .done;
}

/// Whether the command has an `--env` of its own (a plugin's operation with that field), by
/// its `--help`. The commands this one runs itself have none.
fn has_own_env(
    init: std.process.Init,
    config: *const Config,
    globals: Globals,
    words: []const []const u8,
) !bool {
    const command = core.branch_words.command_of(words);
    const ours = own(words) != null or std.mem.eql(u8, command[0], "report") or
        plugin_build_command.handles(words) or plugin_module_command.handles(words) or
        media_add_command.handles(words);

    if (ours or command.len < 2) {
        return false;
    }

    const asked = [_][]const u8{ command[0], command[1], "--help" };

    if (try elsewhere(init, config, globals)) |address| {
        var help: std.Io.Writer.Allocating = .init(config.arena);

        _ = try core.remote.forward(init, address, &asked, null, &help.writer);

        return core.branch_words.own_env(help.written());
    }

    const here = try std.process.currentPathAlloc(init.io, config.arena);
    const folder = try core.sites.around(init.io, config.arena, here) orelse return false;
    const publr = try versions.binary_for(config, try core.sites.load(config, folder, folder));
    const help = core.project.run_quiet(config, publr, folder, &asked) catch |err| switch (err) {
        // No such command: it says so itself when it runs.
        error.PublrFailed => return false,
        else => return err,
    };

    return core.branch_words.own_env(help);
}

/// Whether `folder` is the branch `name`'s own (`.../branches/<name>`).
fn is_branch_folder(folder: []const u8, name: []const u8) bool {
    const parent = std.fs.path.dirname(folder) orelse return false;

    return std.mem.eql(u8, std.fs.path.basename(folder), name) and
        std.mem.eql(u8, std.fs.path.basename(parent), "branches");
}

/// `--env` with no site elsewhere, for `plugin module`, which reads a site elsewhere; a
/// branch of a site here builds with `plugin build`.
fn env_on_this_computer() u8 {
    std.debug.print("publr: `plugin module` reads a site elsewhere (`publr --site <address> " ++
        "--env <branch> plugin module ...`); a branch of a site here builds with `publr " ++
        "--env <branch> plugin build --name <name>`\n", .{});

    return 2;
}

/// The Publr elsewhere a command goes to: `--site`, else `PUBLR_SITE`, else the one this
/// folder's `.publr/site` names, unless this folder is a site of its own. Null to run it here.
fn elsewhere(init: std.process.Init, config: *const Config, globals: Globals) !?[]const u8 {
    if (globals.site) |site| {
        return site;
    }

    if (init.environ_map.get("PUBLR_SITE")) |variable| {
        if (variable.len > 0) {
            return variable;
        }
    }

    const here = try std.process.currentPathAlloc(init.io, config.arena);

    if (try core.sites.around(init.io, config.arena, here) != null) {
        return null;
    }

    return core.credentials.folder_site(init);
}

/// `media add --file <path>`: sent to the site at `address`, or left where the uploads of
/// the site around this folder arrive and taken in by its own `media upload`, as the agent's
/// device when an agent runs this.
fn add_media(
    init: std.process.Init,
    config: *const Config,
    address: ?[]const u8,
    env: ?[]const u8,
    words: []const []const u8,
) !u8 {
    const request = media_add_command.asked(words) orelse return 2;

    if (address) |elsewhere_address| {
        var out_buffer: [4096]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
        const out = &stdout.interface;
        defer out.flush() catch {};

        return media_add_command.send(init, elsewhere_address, env, request, out);
    }

    const here = try std.process.currentPathAlloc(init.io, config.arena);
    const folder = try core.sites.around(init.io, config.arena, here) orelse
        return hand_on(init, config, env, words);
    const publr = try versions.binary_for(config, try core.sites.load(config, folder, folder));
    const kept_in = if (env) |name|
        try core.agent.branch_folder(config, folder, publr, name)
    else
        folder;
    const arrived = try media_add_command.arrive(init, config.arena, kept_in, request) orelse
        return 1;
    defer arrived.clear(init.io);

    if (core.agent.tool_of(init.environ_map)) |tool| {
        return as_agent(init, config, folder, tool, env, arrived.words);
    }

    var argv: std.ArrayList([]const u8) = .empty;

    if (env) |name| {
        try argv.appendSlice(config.arena, &.{ "--env", name });
    }

    try argv.appendSlice(config.arena, arrived.words);

    return plugin_build_command.publr_run(init, publr, folder, argv.items, null);
}

fn seed_with_output(
    init: std.process.Init,
    address: []const u8,
    env: ?[]const u8,
    words: []const []const u8,
) !u8 {
    var out_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};

    return seed_command.run(init, address, env, words, out);
}

fn forward(
    init: std.process.Init,
    address: []const u8,
    env: ?[]const u8,
    words: []const []const u8,
) !u8 {
    std.debug.assert(words.len > 0);

    var out_buffer: [64 << 10]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};

    if (core.agent.tool_of(init.environ_map) == null) {
        return core.remote.forward(init, address, words, env, out);
    }

    // An agent: told what its person decided since, and what waits for them opened in their
    // browser.
    const config = try Config.load(init.io, init.arena.allocator(), init.environ_map);
    const asking: Asking = .{
        .init = init,
        .address = address,
    };

    try core.agent.before_remote(init, &config, address, out, asking, Asking.ask);

    var answer: std.Io.Writer.Allocating = .init(config.arena);
    const code = try core.remote.forward(init, address, words, env, &answer.writer);

    try out.writeAll(answer.written());
    try out.flush();
    try core.agent.after_remote(init, &config, address, env, answer.written());

    return code;
}

/// One command sent to a site elsewhere, its answer kept.
const Asking = struct {
    init: std.process.Init,
    address: []const u8,

    fn ask(asking: Asking, words: []const []const u8, env: ?[]const u8) anyerror![]const u8 {
        var answer: std.Io.Writer.Allocating = .init(asking.init.arena.allocator());

        _ = try core.remote.forward(asking.init, asking.address, words, env, &answer.writer);

        return answer.written();
    }
};

/// `cloud login|logout [--cloud <dashboard>]`.
fn cloud(init: std.process.Init, out: *std.Io.Writer, rest: []const []const u8) !u8 {
    std.debug.assert(rest.len > 0);

    const words = rest[1..];
    var dashboard = core.cloud_login.dashboard_of(init.environ_map);

    if (words.len == 2 and std.mem.eql(u8, words[0], "--cloud")) {
        dashboard = words[1];
    } else if (words.len != 0) {
        return error.Usage;
    }

    dashboard = std.mem.trimEnd(u8, dashboard, "/");

    if (std.mem.eql(u8, rest[0], "logout")) {
        return core.login.logout(init, out, dashboard);
    }

    return core.cloud_login.run(init, out, dashboard);
}

/// Every other command: run by the Publr of the site around this folder, in its folder,
/// with the words unchanged (`--env` given back to it, for the copies it keeps). The process
/// becomes that Publr, so its input, output, signals and exit code are the person's.
/// Outside every site only `agents` is handed on, to the newest release kept: its guide.
fn hand_on(
    init: std.process.Init,
    config: *const Config,
    env: ?[]const u8,
    words: []const []const u8,
) !u8 {
    std.debug.assert(words.len > 0);

    const here = try std.process.currentPathAlloc(init.io, config.arena);
    const around = try core.sites.around(init.io, config.arena, here);
    var argv: std.ArrayList([]const u8) = .empty;

    // An agent works on a site as its agent device, never as its owner.
    if (around) |folder| {
        if (core.agent.tool_of(init.environ_map)) |tool| {
            if (!std.mem.eql(u8, words[0], "serve")) {
                return as_agent(init, config, folder, tool, env, words);
            }
        }
    }

    const publr = if (around) |folder| blk: {
        const site = try core.sites.load(config, folder, folder);

        break :blk try versions.binary_for(config, site);
    } else if (std.mem.eql(u8, words[0], "agents")) blk: {
        const kept = try versions.list(config);
        const chosen = if (kept.len > 0) kept[kept.len - 1] else try versions.newest(config);

        break :blk try versions.kept(config, chosen);
    } else {
        std.debug.print("publr: `{s}` is a site's command: run it in a site's folder " ++
            "(`publr ls` lists them), or see `publr help`\n", .{words[0]});
        return error.NotASite;
    };

    try argv.append(config.arena, publr);

    if (env) |name| {
        try argv.appendSlice(config.arena, &.{ "--env", name });
    }

    try argv.appendSlice(config.arena, words);

    // Publr reads its project from the folder it runs in.
    if (around) |folder| {
        if (!std.mem.eql(u8, here, folder)) {
            var dir = try std.Io.Dir.cwd().openDir(init.io, folder, .{});
            defer dir.close(init.io);

            try std.process.setCurrentDir(init.io, dir);
        }
    }

    // The guide is the site's Publr's; what this computer has is the command's to say.
    if (std.mem.eql(u8, words[0], "agents")) {
        var buffer: [4096]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);

        try this_computer(init, config, &stdout.interface);
        try stdout.interface.flush();
        tell_if_older(config, try std.process.executablePathAlloc(init.io, config.arena), publr);
    }

    const err = std.process.replace(init.io, .{
        .argv = argv.items,
    });

    std.debug.print("publr: could not run {s}: {t}\n", .{ publr, err });
    return err;
}

/// `publr 0.3.5 (Publr Desktop)`: the version and where this copy came from (Publr Desktop,
/// Homebrew or install.sh; nothing for one built from source).
/// The lines of `text` (the usage) about command `name`: each `  publr <name>` line with the
/// indented lines under it. Null when it has none.
fn help_of(arena: std.mem.Allocator, text: []const u8, name: []const u8) !?[]const u8 {
    std.debug.assert(name.len > 0);

    var found: std.ArrayList(u8) = .empty;
    var taking = false;
    var lines = std.mem.splitScalar(u8, text, '\n');

    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "  publr ")) {
            const after = line["  publr ".len..];

            taking = std.mem.startsWith(u8, after, name) and
                (after.len == name.len or after[name.len] == ' ');
        } else if (!std.mem.startsWith(u8, line, "    ")) {
            taking = false;
        }

        if (taking) {
            try found.appendSlice(arena, line);
            try found.append(arena, '\n');
        }
    }

    return if (found.items.len > 0) found.items else null;
}

test "a command's help is its lines of the usage" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    const new_help = (try help_of(arena.allocator(), usage, "new")).?;

    try std.testing.expect(std.mem.startsWith(u8, new_help, "  publr new <name>"));
    try std.testing.expect(std.mem.indexOf(u8, new_help, "--for") != null);
    try std.testing.expect(std.mem.indexOf(u8, new_help, "publr init") == null);

    const cloud_help = (try help_of(arena.allocator(), usage, "cloud")).?;

    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, cloud_help, "  publr cloud"));
    try std.testing.expect(try help_of(arena.allocator(), usage, "ne") == null);
}

fn print_version(init: std.process.Init, arena: std.mem.Allocator) !void {
    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const out = &stdout.interface;
    const self_path = try std.process.executablePathAlloc(init.io, arena);

    if (core.desktop.origin(init.io, arena, init.environ_map, self_path)) |from| {
        try out.print("publr {s} ({s})\n", .{ version, from });
    } else {
        try out.print("publr {s}\n", .{version});
    }

    try out.flush();
}

/// One line on stderr when this command is older than the one the site's Publr's guide
/// expects (`publr --version --json`), with how to update it. Nothing when that Publr does
/// not say; never fails the command.
fn tell_if_older(config: *const Config, self_path: []const u8, publr: []const u8) void {
    const expected = core.command.expected_by(config.io, config.arena, publr) orelse return;
    const from = core.desktop.origin(config.io, config.arena, config.environ, self_path);
    const note = core.command.older_note(config.arena, version, expected, from) catch return;

    if (note) |line| {
        std.debug.print("{s}\n", .{line});
    }
}

/// Which `publr` runs and whether Publr Desktop is installed, ahead of `publr agents`'
/// guide; the invitation when Desktop is missing and there is a screen.
fn this_computer(init: std.process.Init, config: *const Config, out: *std.Io.Writer) !void {
    const self_path = try std.process.executablePathAlloc(init.io, config.arena);
    const bundle = try core.desktop.installed(init.io, config.arena, config.environ);

    try out.print("# This computer\n\n", .{});

    if (core.desktop.origin(init.io, config.arena, config.environ, self_path)) |from| {
        try out.print("- This `publr`: {s} ({s}), version {s}\n", .{ self_path, from, version });
    } else {
        try out.print("- This `publr`: {s}, version {s}\n", .{ self_path, version });
    }

    if (bundle) |path| {
        try out.print("- Publr Desktop: installed, {s}\n\n", .{path});
    } else if (builtin.os.tag == .macos) {
        try out.print("- Publr Desktop: not installed\n", .{});
        try invite(config, out);
        try out.print("\n", .{});
    } else {
        try out.print("- Publr Desktop: not on this system (macOS only for now)\n\n", .{});
    }
}

/// The sites named, the site around this folder when none is, or every site for `--all`.
fn many(config: *const Config, rest: []const []const u8) ![]Site {
    const sites = try Sites.find(config);

    if (rest.len == 1 and std.mem.eql(u8, rest[0], "--all")) {
        return sites.all;
    }

    var chosen: std.ArrayList(Site) = .empty;

    if (rest.len == 0) {
        try chosen.append(config.arena, try here_site(config, &sites));
        return chosen.items;
    }

    for (rest) |name| {
        try chosen.append(config.arena, try sites.named(name));
    }

    return chosen.items;
}

/// `publr upgrade`: its flags taken out of the words, the rest naming sites.
fn upgrade_of(config: *const Config, out: *std.Io.Writer, rest: []const []const u8) !u8 {
    var flags: upgrade_command.Flags = .{};
    var names: std.ArrayList([]const u8) = .empty;

    var skip = false;

    for (rest, 0..) |word, index| {
        if (skip) {
            skip = false;
        } else if (std.mem.eql(u8, word, "--check")) {
            flags.check = true;
        } else if (std.mem.eql(u8, word, "--report")) {
            // Only looks, as --check does.
            flags.check = true;
            flags.report = true;
        } else if (std.mem.eql(u8, word, "--yes")) {
            flags.yes = true;
        } else if (std.mem.eql(u8, word, "--anyway")) {
            flags.anyway = true;
        } else if (std.mem.eql(u8, word, "--prompt")) {
            flags.prompt = true;
        } else if (std.mem.eql(u8, word, "--to") and index + 1 < rest.len) {
            flags.to = rest[index + 1];
            skip = true;
        } else {
            try names.append(config.arena, word);
        }
    }

    return upgrade_command.run(config, out, try many(config, names.items), flags);
}

/// The site around this folder, as the list knows it.
fn here_site(config: *const Config, sites: *const Sites) !Site {
    const here = try std.process.currentPathAlloc(config.io, config.arena);
    const folder = (try core.sites.around(config.io, config.arena, here)) orelse return error.Usage;

    for (sites.all) |site| {
        if (std.mem.eql(u8, site.folder, folder)) {
            return site;
        }
    }

    std.debug.print("publr: {s} is not in a listed folder: `publr init .` lists it\n", .{folder});
    return error.NoSuchSite;
}

fn one(config: *const Config, name: ?[]const u8) !Site {
    const sites = try Sites.find(config);

    if (name) |given| {
        return sites.named(given);
    }

    return here_site(config, &sites);
}

fn new(
    init: std.process.Init,
    config: *Config,
    out: *std.Io.Writer,
    rest: []const []const u8,
    self_path: []const u8,
) !void {
    var name: ?[]const u8 = null;
    var options: core.project.Options = .{};
    var preset: []const u8 = "";
    var answers: std.ArrayList(core.presets.Answer) = .empty;
    var request: []const u8 = "";
    var like: []const u8 = "";
    var opens = true;
    var index: usize = 0;

    while (index < rest.len) : (index += 1) {
        const word = rest[index];

        if (std.mem.eql(u8, word, "--admin-only")) {
            options.admin_only = true;
        } else if (std.mem.eql(u8, word, "--no-open")) {
            opens = false;
        } else if (std.mem.eql(u8, word, "--for") and index + 1 < rest.len) {
            index += 1;
            request = std.mem.trim(u8, rest[index], " \t\n");

            if (request.len == 0 or request.len > core.plan.request_len_max) {
                return error.Usage;
            }
        } else if (std.mem.eql(u8, word, "--like") and index + 1 < rest.len) {
            index += 1;
            like = rest[index];
        } else if (std.mem.eql(u8, word, "--preset") and index + 1 < rest.len) {
            index += 1;
            preset = rest[index];
        } else if (std.mem.eql(u8, word, "--answer") and index + 1 < rest.len) {
            index += 1;

            // `<input>=<answer>`: the input's name, then the person's words.
            const equals = std.mem.indexOfScalar(u8, rest[index], '=') orelse return error.Usage;

            try answers.append(config.arena, .{
                .name = rest[index][0..equals],
                .value = rest[index][equals + 1 ..],
            });
        } else if (std.mem.eql(u8, word, "--publr") and index + 1 < rest.len) {
            index += 1;
            options.publr = rest[index];
        } else if (std.mem.eql(u8, word, "--admin") and index + 1 < rest.len) {
            index += 1;
            options.admin = rest[index];
        } else if (std.mem.eql(u8, word, "--admin-name") and index + 1 < rest.len) {
            index += 1;
            options.admin_name = rest[index];
        } else if (std.mem.eql(u8, word, "--language") and index + 1 < rest.len) {
            index += 1;
            options.language = rest[index];

            if (!core.project.valid_language(options.language)) {
                return error.Usage;
            }
        } else if (std.mem.eql(u8, word, "--time-zone") and index + 1 < rest.len) {
            index += 1;
            options.time_zone = rest[index];

            if (!core.project.valid_time_zone(options.time_zone)) {
                return error.Usage;
            }
        } else if (name == null and word.len > 0 and word[0] != '-') {
            name = word;
        } else {
            return error.Usage;
        }
    }

    const chosen = name orelse return error.Usage;

    if (answers.items.len > 0 and preset.len == 0) {
        return error.Usage;
    }

    // Like another site: its apps, plugins and design, so no preset and no starter.
    const like_site: ?Site = if (like.len > 0) blk: {
        if (preset.len > 0) {
            return error.Usage;
        }

        const sites = try Sites.find(config);

        options.admin_only = true;
        break :blk try sites.named(like);
    } else null;

    // What the person asked picks the preset, unless one is named (or the site has no front
    // end): a release with no presets keeps Publr's starter.
    var pick: ?core.plan.Pick = null;

    if (request.len > 0 and preset.len == 0 and !options.admin_only) {
        const all = core.presets.list(config) catch &.{};

        pick = core.plan.fitting_preset(all, request);

        if (pick) |picked| {
            preset = picked.preset;

            if (picked.answer) |answer| {
                try answers.append(config.arena, answer);
            }
        }
    }

    // A preset brings the app: the project starts with none, and Publr's starter is not written.
    if (preset.len > 0) {
        if (options.admin_only) {
            return error.Usage;
        }

        options.admin_only = true;
    }

    if (!core.sites.valid_name(chosen)) {
        std.debug.print("publr: a name is lowercase letters, digits and single hyphens, " ++
            "starting with a letter (up to {d})\n", .{core.sites.name_len_max});
        return error.BadName;
    }

    // The folder first, its tab open in Desktop ("Starting…") while its release is fetched
    // and its server started.
    const folder = try core.project.place(config, chosen, options);
    // `--no-open`: nothing opened, Desktop included; `publr open` does it later.
    const shown: Shown = if (opens) try show_in_desktop(init, config, out, folder, true) else .absent;
    var site = try core.project.finish(config, folder, config.folder, self_path, options);

    try out.print("created {s} in {s}\n", .{ site.name, site.folder });

    if (like_site) |other| {
        const copied = try core.like.copy(init, config, self_path, other, site);

        try out.print("  like   {s}: {d} apps, {d} installed plugins; no content\n", .{
            other.name,
            copied.apps.len,
            copied.plugins.len,
        });

        for (copied.not_copied) |plugin| {
            try out.print("  not brought  {s}: {s} could not hand it over; in the new site's folder, " ++
                "`publr plugin install --name {s}` if it is in the marketplace\n", .{ plugin, other.name, plugin });
        }

        for (copied.not_enabled) |problem| {
            try out.print("  not enabled  {s}\n", .{problem});
        }
    }

    if (preset.len > 0) {
        const applied = try core.presets.apply(config, site, preset, answers.items);

        try out.print("  app    {s} at {s}\n", .{ applied.app, applied.path });
        try out.print("\nFor your AI tool, in {s}:\n{s}\n\n", .{ site.folder, applied.message });
    }

    try print_links(config, out, site);

    const publr = try versions.binary_for(config, site);

    _ = try print_admin(config, out, site, publr);
    tell_if_older(config, self_path, publr);

    const zone = core.project.time_zone_of(config, publr, site.folder);

    if (zone.len > 0) {
        try out.print("  zone   {s}\n", .{zone});
    }

    if (request.len > 0) {
        try out.flush();
        try plan_for(config, out, site, publr, request, pick);
    }

    try invite(config, out);

    if (opens and shown != .opened) {
        try out.flush();
        _ = try show_link(init, out, shown, try core.sign_on.entry(config, &site, publr, "/admin"));
    }

    // Last, the one line to run next.
    try out.print("\nNext: cd {s} && {s} agents start\n", .{ site.folder, typed(config, self_path) });
    try out.flush();
}

/// What fits the person's request, answered and written as the start of the site's plan
/// (`.publr/plan.md`): the preset it started from and the marketplace's plugins. Nothing is
/// installed: the agent agrees the plan with the person first.
fn plan_for(
    config: *Config,
    out: *std.Io.Writer,
    site: Site,
    publr: []const u8,
    request: []const u8,
    pick: ?core.plan.Pick,
) !void {
    std.debug.print("publr: asking the marketplace which plugins fit…\n", .{});

    const found = core.plan.find_plugins(config, publr, site.folder, request);
    const path = try core.plan.write(config, site.folder, .{
        .site = site.name,
        .request = request,
        .pick = pick,
        .found = found,
    });

    try out.print("\nFits \"{s}\":\n", .{request});

    if (pick) |picked| {
        try out.print("  preset  {s} ({s})\n", .{ picked.preset, picked.label });
    }

    switch (found) {
        .plugins => |plugins| {
            if (plugins.len == 0) {
                try out.print("  plugins none in the marketplace; build what it needs\n", .{});
            }

            for (plugins) |plugin| {
                try out.print("  plugin  {s}: {s}\n", .{ plugin.name, plugin.summary });

                if (plugin.scope.len > 0) {
                    try out.print("          scope: {s}\n", .{plugin.scope});
                }
            }
        },
        .unavailable => try out.print("  plugins this Publr cannot ask the marketplace\n", .{}),
        .failed => |why| try out.print("  plugins the marketplace could not be asked ({s})\n", .{why}),
    }

    try out.print("\nPlan: {s}\nWrite what the visitor and the admin will see there and agree it " ++
        "with the person before you build. The starter already has `pages`; install any other " ++
        "plugin only when the request names what " ++
        "it does.\n", .{path});
}

/// The kinds of app a new project may start with, from the Publr it would run.
fn list_presets(config: *Config, out: *std.Io.Writer, rest: []const []const u8) !void {
    if (rest.len > 0) {
        return error.Usage;
    }

    for (try core.presets.list(config)) |preset| {
        try out.print("{s:<12} {s}: {s}\n", .{ preset.name, preset.label, preset.description });

        for (preset.inputs) |input| {
            const need = if (input.required) ", required" else "";

            try out.print("             --answer {s}=...  {s}{s}\n", .{ input.name, input.label, need });
        }
    }
}

fn init_folder(
    config: *Config,
    out: *std.Io.Writer,
    rest: []const []const u8,
    self_path: []const u8,
) !void {
    var given: []const u8 = ".";
    var options: core.project.Options = .{};
    var index: usize = 0;

    while (index < rest.len) : (index += 1) {
        const word = rest[index];

        if (std.mem.eql(u8, word, "--admin-only")) {
            options.admin_only = true;
        } else if (std.mem.eql(u8, word, "--publr") and index + 1 < rest.len) {
            index += 1;
            options.publr = rest[index];
        } else if (std.mem.eql(u8, word, "--admin") and index + 1 < rest.len) {
            index += 1;
            options.admin = rest[index];
        } else if (std.mem.eql(u8, word, "--admin-name") and index + 1 < rest.len) {
            index += 1;
            options.admin_name = rest[index];
        } else if (word.len > 0 and word[0] != '-') {
            given = word;
        } else {
            return error.Usage;
        }
    }

    const folder = try core.sites.absolute(config, given);
    const site = try core.project.init(config, folder, self_path, options);

    try out.print("{s} is a site, listed: {s}\n", .{ site.name, site.folder });
    try print_links(config, out, site);

    const publr = try versions.binary_for(config, site);

    if (try print_admin(config, out, site, publr)) {
        try out.print("  publr open {s}   opens the admin, signed in\n", .{site.name});
    }

    tell_if_older(config, self_path, publr);
}

fn list(config: *const Config, out: *std.Io.Writer, rest: []const []const u8) !void {
    const json = rest.len == 1 and std.mem.eql(u8, rest[0], "--json");

    if (rest.len > 0 and !json) {
        return error.Usage;
    }

    // A site left running by a `publr` from before the router is routed now, and listed at
    // its own name.
    if (config.command.len > 0) {
        _ = core.router.ensure(config, config.command, .some_running) catch |err| {
            std.log.warn("the router: {t}", .{err});
        };
    }

    const sites = try Sites.find(config);

    if (json) {
        return list_json(config, out, sites);
    }

    if (sites.all.len == 0) {
        try out.print("no sites on this computer yet: publr new <name>\n", .{});
    }

    var entry: []const u8 = "";
    var can_update = false;
    var local_only = false;

    for (sites.all) |site| {
        if (!std.mem.eql(u8, entry, site.entry)) {
            entry = site.entry;
            try out.print("\n{s}\n", .{entry});
            try out.print("  {s:<24} {s:<8} {s:<18} {s:<13} {s:<24} {s}\n", .{ "NAME", "STATE", "PUBLR", "VERSION", "SITE", "ADMIN" });
        }

        const state = if (server.running(config.io, site)) "running" else "stopped";
        const publr = versions.running_label(config, site) catch "unreadable";
        const found = compat.of(config, site, .{}) catch null;
        const standing = if (found) |measured| compat.label(measured) else "unknown";

        if (found) |measured| {
            can_update = can_update or measured.state == .update_available;
            local_only = local_only or measured.state == .local_only;
        }

        if (site.local.port == 0) {
            try out.print("  {s:<24} {s:<8} {s:<18} {s:<13} {s:<24} {s}\n", .{ site.name, state, publr, standing, "-", "-" });
            continue;
        }

        try out.print("  {s:<24} {s:<8} {s:<18} {s:<13} {s:<24} {s}\n", .{
            site.name,
            state,
            publr,
            standing,
            try server.site_url(config.arena, site),
            try server.admin_url(config.arena, site),
        });
    }

    if (can_update) {
        try out.print("\ncan update: Publr Cloud runs a newer Publr; `publr upgrade <name>` moves the site to it\n", .{});
    }

    if (local_only) {
        try out.print("\nlocal only: it runs a Publr newer than Publr Cloud does, or one Cloud cannot open the database of\n", .{});
    }

    // What is here shows before Cloud is asked.
    try out.flush();
    try list_elsewhere(config, out, sites);
}

/// The sites not on this computer: the Cloud account's projects, then the self-hosted sites.
fn list_elsewhere(config: *const Config, out: *std.Io.Writer, sites: Sites) !void {
    const away = core.elsewhere;
    const dashboard = core.cloud_login.dashboard_of(config.environ);
    const header = "  {s:<24} {s:<24} {s:<10} {s:<24} {s}\n";

    switch (try away.cloud(config, dashboard)) {
        .signed_out => try out.print("\nCloud: not signed in; `publr cloud login` lists your projects\n", .{}),
        .refused => try out.print("\nCloud: the sign-in here has ended; `publr cloud login` again\n", .{}),
        .unreachable_now => try out.print("\nCloud: could not be reached, its projects are not listed\n", .{}),
        .account => |account| {
            try out.print("\nCloud · {s}\n", .{account.email});
            var count: u32 = 0;

            for (account.spaces) |space| for (space.projects) |project| {
                if (count == 0) {
                    try out.print(header, .{ "NAME", "SPACE", "STATE", "COPY HERE", "SITE" });
                }

                count += 1;
                try out.print(header, .{
                    project.name,
                    space.name,
                    if (project.preview) "preview" else project.state,
                    or_dash(away.copy_here(config, sites.all, project.address)),
                    project.address,
                });
            };

            if (count == 0) {
                try out.print("  no projects yet: `publr deploy` in a site's folder makes one\n", .{});
            }
        },
    }

    const hosted = try away.self_hosted(place_of(config), dashboard);

    if (hosted.len == 0) {
        return;
    }

    try out.print("\nSelf-hosted\n  {s:<36} {s:<30} {s}\n", .{ "SITE", "SIGNED IN AS", "COPY HERE" });

    for (hosted) |site| {
        try out.print("  {s:<36} {s:<30} {s}\n", .{
            site.address,
            or_dash(site.email),
            or_dash(away.copy_here(config, sites.all, site.address)),
        });
    }
}

fn place_of(config: *const Config) core.credentials.Place {
    return .{
        .io = config.io,
        .arena = config.arena,
        .environ = config.environ,
    };
}

fn or_dash(text: []const u8) []const u8 {
    return if (text.len > 0) text else "-";
}

fn list_json(config: *const Config, out: *std.Io.Writer, sites: Sites) !void {
    const Row = struct {
        name: []const u8,
        /// Where it is: on this computer, a Cloud project, or a self-hosted site signed in to.
        /// The fields of a site on this computer are empty for the other two.
        kind: enum { local, cloud, self_hosted } = .local,
        folder: []const u8 = "",
        entry: []const u8 = "",
        running: bool = false,
        publr: []const u8 = "",
        port: u16 = 0,
        site: []const u8,
        admin: []const u8 = "",
        /// A Cloud project's space and slug.
        space: []const u8 = "",
        slug: []const u8 = "",
        /// The site on this computer that is its copy, by name.
        copy: []const u8 = "",
        /// Where it stands against Cloud's release: `compat.Version`; null when it could not be told.
        version: ?compat.Version = null,
    };
    var rows: std.ArrayList(Row) = .empty;

    for (sites.all) |site| {
        const port = site.local.port;

        try rows.append(config.arena, .{
            .name = site.name,
            .folder = site.folder,
            .entry = site.entry,
            .running = server.running(config.io, site),
            .publr = versions.running_label(config, site) catch "unreadable",
            .port = port,
            .site = if (port > 0) try server.site_url(config.arena, site) else "",
            .admin = if (port > 0) try server.admin_url(config.arena, site) else "",
            .version = compat.of(config, site, .{}) catch null,
        });
    }

    const away = core.elsewhere;
    const dashboard = core.cloud_login.dashboard_of(config.environ);

    switch (try away.cloud(config, dashboard)) {
        // Said apart from the list, so a list without Cloud's projects is not taken as whole.
        .signed_out => std.debug.print("publr: not signed in to Cloud; its projects are not listed\n", .{}),
        .refused => std.debug.print("publr: the Cloud sign-in has ended; its projects are not listed\n", .{}),
        .unreachable_now => std.debug.print("publr: Cloud could not be reached; its projects are not listed\n", .{}),
        .account => |account| for (account.spaces) |space| for (space.projects) |project| {
            try rows.append(config.arena, .{
                .name = project.name,
                .kind = .cloud,
                .site = project.address,
                .space = space.name,
                .slug = project.slug,
                .copy = away.copy_here(config, sites.all, project.address),
            });
        },
    }

    for (try away.self_hosted(place_of(config), dashboard)) |site| {
        try rows.append(config.arena, .{
            .name = away.name_of(site.address),
            .kind = .self_hosted,
            .site = site.address,
            .admin = try std.fmt.allocPrint(config.arena, "{s}/admin", .{site.address}),
            .copy = away.copy_here(config, sites.all, site.address),
        });
    }

    try std.json.Stringify.value(rows.items, .{
        .whitespace = .indent_2,
    }, out);
    try out.writeAll("\n");
}

fn start(config: *const Config, out: *std.Io.Writer, chosen: Site, self_path: []const u8) !void {
    var site = chosen;

    const publr = try versions.binary_for(config, site);

    try server.start(config, &site, publr);
    try core.helper.ensure(config, self_path);
    try out.print("{s} running\n", .{site.name});
    try print_links(config, out, site);
    tell_if_older(config, self_path, publr);
}

fn stop(config: *const Config, out: *std.Io.Writer, chosen: Site) !void {
    var site = chosen;

    try server.stop(config, &site);
    try out.print("{s} stopped\n", .{site.name});
}

fn print_links(config: *const Config, out: *std.Io.Writer, site: Site) !void {
    try out.print("  site   {s}\n  admin  {s}\n", .{
        try server.site_url(config.arena, site),
        try server.admin_url(config.arena, site),
    });
}

/// Who administers the new site; or that nobody does yet, and what to do about it, so whoever
/// ran the command (an agent, often) says so. True when it has an administrator.
fn print_admin(config: *const Config, out: *std.Io.Writer, site: Site, publr: []const u8) !bool {
    std.debug.assert(publr.len > 0);

    const email = try core.sign_on.claim(config, site, publr, try core.sign_on.first_admin(config, site, publr));

    if (email.len > 0 and std.mem.eql(u8, email, core.computer.email(config.io, config.arena, config.environ))) {
        // Said for the agent: it asks its person, who has no account of their own here yet.
        try out.print("  signs in as {s}, this computer's account: your person has no Publr " ++
            "sign-in yet.\n  Ask them to sign in to Publr Cloud (Publr Desktop, or `publr cloud " ++
            "login`) or for the email to use (`publr config admin <email>`): the site takes it " ++
            "at its next sign-in. Without either, ask for their email and run `publr admin " ++
            "<email>`: it prints the link where they set a password.\n", .{email});
        return true;
    }

    if (email.len > 0) {
        try out.print("  signs in as {s}\n", .{email});
        return true;
    }

    try out.print("  no administrator yet: the admin's address above asks for the first one.\n" ++
        "  For the next sites: `publr cloud login`, or `publr config admin <email>`.\n", .{});

    return false;
}

/// `publr admin <email> [<name>] [--name <their name>]`: that email the site's admin, by the
/// link where they set their password in their own browser (where their password manager
/// is), for a person with no Cloud sign-in and no `config admin`. Once they set it, the site
/// signs in as them and their account replaces this computer's at the next signed-in link
/// (`sign_on.entry`: `open`, `done`, Desktop); until then the computer's stays, and with it
/// the agent's device. Asked again, a fresh link.
fn admin_of(config: *Config, out: *std.Io.Writer, rest: []const []const u8) !void {
    var email: []const u8 = "";
    var site_name: ?[]const u8 = null;
    var given_name: []const u8 = "";
    var index: usize = 0;

    while (index < rest.len) : (index += 1) {
        const word = rest[index];

        if (std.mem.eql(u8, word, "--name") and index + 1 < rest.len) {
            index += 1;
            given_name = rest[index];
        } else if (email.len == 0 and std.mem.indexOfScalar(u8, word, '@') != null) {
            email = word;
        } else if (site_name == null and word.len > 0 and word[0] != '-') {
            site_name = word;
        } else {
            return error.Usage;
        }
    }

    if (email.len == 0) {
        return error.Usage;
    }

    var site = try one(config, site_name);
    const publr = try versions.binary_for(config, site);
    const name = if (given_name.len > 0) given_name else email[0..std.mem.indexOfScalar(u8, email, '@').?];
    const Made = struct {
        link: ?struct {
            path: []const u8,
        } = null,
    };
    var made = try std.process.run(config.arena, config.io, .{
        .argv = &.{ publr, "--as-admin", "user", "create", "--email", email, "--display_name", name, "--roles", "admin", "--password_link", "true" },
        .cwd = .{
            .path = site.folder,
        },
    });

    // An account with that email already: a fresh link for it.
    if (!versions.succeeded(made.term)) {
        made = try std.process.run(config.arena, config.io, .{
            .argv = &.{ publr, "--as-admin", "user", "password_link", "--user", email },
            .cwd = .{
                .path = site.folder,
            },
        });
    }

    if (!versions.succeeded(made.term)) {
        std.debug.print("publr: {s} could not make {s} its admin:\n{s}", .{ site.name, email, made.stderr });
        return error.PublrFailed;
    }

    const answer = try std.json.parseFromSliceLeaky(Made, config.arena, made.stdout, .{
        .ignore_unknown_fields = true,
    });
    const link = answer.link orelse return error.PublrFailed;

    site.local.email = email;
    try core.sites.save(config, site);

    try out.print("{s} is {s}'s admin once they open this link and set a password " ++
        "(good for an hour, once; `publr admin {s} {s}` again for a new one):\n  {s}{s}\n", .{
        email,
        site.name,
        email,
        site.name,
        try server.admin_origin(config.arena, site),
        link.path,
    });
}

/// The path of a whole address on the site (`http://admin.shop.localhost/admin/x` is
/// `/admin/x`), so a link a command answered opens as it is; null for an address without a
/// path and for any other word.
fn path_of_address(word: []const u8) ?[]const u8 {
    const schemes = [_][]const u8{ "http://", "https://" };

    for (schemes) |scheme| {
        if (std.mem.startsWith(u8, word, scheme)) {
            const rest = word[scheme.len..];
            const at = std.mem.indexOfScalar(u8, rest, '/') orelse return null;

            return rest[at..];
        }
    }

    return null;
}

test "--env and --site are taken from among the site's Publr's leading flags" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var words: []const []const u8 = &.{ "--as-admin", "--env", "b", "--as", "a@b.c", "--site", "s", "branch", "list" };
    const globals = try take_globals(arena_state.allocator(), &words);

    try std.testing.expectEqualStrings("b", globals.env.?);
    try std.testing.expectEqualStrings("s", globals.site.?);
    try std.testing.expectEqual(@as(usize, 5), words.len);
    try std.testing.expectEqualStrings("--as-admin", words[0]);
    try std.testing.expectEqualStrings("a@b.c", words[2]);
    try std.testing.expectEqualStrings("list", words[4]);

    var plain: []const []const u8 = &.{ "--env", "b", "merge", "status" };
    const only = try take_globals(arena_state.allocator(), &plain);

    try std.testing.expectEqualStrings("b", only.env.?);
    try std.testing.expectEqualStrings("merge", plain[0]);
}

test "a leading --branch is --env; behind the command it is the command's own" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    var words: []const []const u8 = &.{ "--as-admin", "--branch", "b", "seed", "--type", "t" };
    const globals = try take_globals(arena_state.allocator(), &words);

    try std.testing.expectEqualStrings("b", globals.env.?);
    try std.testing.expectEqualStrings("--as-admin", words[0]);
    try std.testing.expectEqualStrings("seed", words[1]);

    var behind: []const []const u8 = &.{ "merge", "request", "--branch", "b" };
    const none = try take_globals(arena_state.allocator(), &behind);

    try std.testing.expect(none.env == null);
    try std.testing.expectEqual(@as(usize, 4), behind.len);
}

test "a whole address opens at its path" {
    try std.testing.expectEqualStrings("/admin/merge/a/approve", path_of_address(
        "http://admin.shop.localhost/admin/merge/a/approve",
    ).?);
    try std.testing.expect(path_of_address("https://x.publr.app") == null);
    try std.testing.expect(path_of_address("branchy") == null);
}

/// `[<name>] [path] [--print]`: a word starting with `/` is the path, and a whole
/// address on the site stands for its path.
fn open(
    init: std.process.Init,
    config: *const Config,
    out: *std.Io.Writer,
    rest: []const []const u8,
    self_path: []const u8,
) !void {
    var name: ?[]const u8 = null;
    var back: []const u8 = "/admin";
    var printed = false;

    for (rest) |word| {
        if (std.mem.eql(u8, word, "--print")) {
            printed = true;
        } else if (word.len > 0 and word[0] == '/') {
            back = word;
        } else if (path_of_address(word)) |path| {
            back = path;
        } else if (name == null) {
            name = word;
        } else {
            return error.Usage;
        }
    }

    var site = one(config, name) catch |err| {
        if (err != error.NoSuchSite or name == null) {
            return err;
        }

        const link = try entry_elsewhere(config, name.?, back) orelse return err;

        if (printed) {
            return out.print("{s}\n", .{link});
        }

        if (try show_link(init, out, .absent, link)) {
            try out.print("opened {s}\n", .{name.?});
        }

        return;
    };

    const publr = try versions.binary_for(config, site);

    try server.start(config, &site, publr);
    try core.helper.ensure(config, self_path);

    const link = try core.sign_on.entry(config, &site, publr, back);

    if (printed) {
        return out.print("{s}\n", .{link});
    }

    // The site's tab in Desktop, unless a page of it was asked for: that is the browser's.
    const shown: Shown = if (std.mem.eql(u8, back, "/admin"))
        try show_in_desktop(init, config, out, site.folder, false)
    else
        .absent;

    if (shown == .opened) {
        return out.print("opened {s} in Publr Desktop\n", .{site.name});
    }

    if (!try show_link(init, out, shown, link)) {
        return;
    }

    const origin = if (std.mem.startsWith(u8, back, "/admin"))
        try server.admin_origin(config.arena, site)
    else
        try server.site_url(config.arena, site);

    try out.print("opened {s}{s}\n", .{ origin, back });
}

/// The way into the site not on this computer that `name` names: a self-hosted site by its
/// address, where the browser keeps its own sign-in, or a Cloud project by its name or slug,
/// signed in. Null when none is named so.
fn entry_elsewhere(config: *const Config, name: []const u8, back: []const u8) !?[]const u8 {
    std.debug.assert(back.len > 0 and back[0] == '/');

    const away = core.elsewhere;
    const dashboard = core.cloud_login.dashboard_of(config.environ);

    for (try away.self_hosted(place_of(config), dashboard)) |site| {
        if (away.same_site(site.address, name)) {
            return try std.fmt.allocPrint(config.arena, "{s}{s}", .{ site.address, back });
        }
    }

    const account = switch (try away.cloud(config, dashboard)) {
        .account => |account| account,
        else => return null,
    };
    const project = try named_project(account, name) orelse return null;

    // A page of the site needs no sign-in.
    if (!std.mem.startsWith(u8, back, "/admin")) {
        return try std.fmt.allocPrint(config.arena, "{s}{s}", .{ project.address, back });
    }

    return away.project_entry(config, dashboard, project);
}

fn named_project(account: core.elsewhere.Account, name: []const u8) !?core.elsewhere.Project {
    return core.elsewhere.project_named(account, name) catch |err| {
        std.debug.print("publr: more than one Cloud project is named {s}; name it by its address\n", .{name});
        return err;
    };
}

/// How a site was shown in Publr Desktop.
const Shown = enum {
    /// Its tab is open in Desktop.
    opened,
    /// Desktop is not installed, or not offered here (not macOS): the browser it is.
    absent,
    /// No one at this computer's screen (over SSH): nothing can open.
    no_screen,
    /// Desktop is installed and did not open: an AI tool's sandbox refused to start it, say.
    refused,
};

/// The site in `folder` opened in Publr Desktop, on its tab, whether Desktop runs or not.
/// `starting`: the command is starting the site, its tab waits for it.
fn show_in_desktop(
    init: std.process.Init,
    config: *const Config,
    out: *std.Io.Writer,
    folder: []const u8,
    starting: bool,
) !Shown {
    std.debug.assert(std.fs.path.isAbsolute(folder));

    // Tests open nothing, Desktop included.
    if (builtin.os.tag != .macos or init.environ_map.get("PUBLR_NO_BROWSER") != null) {
        return .absent;
    }

    const bundle = try core.desktop.installed(config.io, config.arena, config.environ) orelse return .absent;

    if (!core.desktop.has_screen(config.environ)) {
        return .no_screen;
    }

    try out.flush();

    return if (try open_in_desktop(init, config, bundle, folder, starting)) .opened else .refused;
}

/// `publr://open?folder=<folder>` handed to the Desktop at `bundle`: macOS starts it when it
/// is not running and gives the link to it either way. False when it did not open.
fn open_in_desktop(
    init: std.process.Init,
    config: *const Config,
    bundle: []const u8,
    folder: []const u8,
    starting: bool,
) !bool {
    var link: std.Io.Writer.Allocating = .init(config.arena);

    try link.writer.writeAll("publr://open?folder=");
    try std.Uri.Component.percentEncode(&link.writer, folder, unreserved);

    if (starting) {
        try link.writer.writeAll("&starting=1");
    }

    // Its path, not its name: one just copied in is not known to macOS by name yet.
    var child = std.process.spawn(init.io, .{
        .argv = &.{ "/usr/bin/open", "-a", bundle, link.written() },
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return false;

    return versions.succeeded(child.wait(init.io) catch return false);
}

fn unreserved(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '-' or c == '.' or c == '_' or c == '~' or c == '/';
}

/// `link` (a one-use sign-in) in the browser when nothing opened in Desktop; with no screen
/// here, or Desktop or the browser refused, said so with the link printed. True when the
/// browser opened it.
fn show_link(init: std.process.Init, out: *std.Io.Writer, shown: Shown, link: []const u8) !bool {
    std.debug.assert(shown != .opened);

    switch (shown) {
        .opened => unreachable,
        .no_screen => {
            try out.print("No screen here to open Publr Desktop on; open this link on this computer:\n  {s}\n", .{link});
            return false;
        },
        .refused => {
            try out.print("Publr Desktop did not open from here (an AI tool's sandbox may stop it: " ++
                "allow `publr desktop` to run); open this link:\n  {s}\n", .{link});
            return false;
        },
        .absent => {
            if (!browser_here(init.environ_map)) {
                try out.print("No screen here to open a browser on; open this link on this computer:\n  {s}\n", .{link});
                return false;
            }

            if (browse(init, link)) |_| {
                return true;
            } else |_| {
                try out.print("The browser did not open from here; open this link:\n  {s}\n", .{link});
                return false;
            }
        },
    }
}

/// Whether a browser can open in front of someone here: not over SSH, and on Linux a display
/// to open on.
fn browser_here(environ: *const std.process.Environ.Map) bool {
    for ([_][]const u8{ "SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY" }) |name| {
        if (environ.get(name) != null) {
            return false;
        }
    }

    if (builtin.os.tag == .macos) {
        return true;
    }

    return environ.get("DISPLAY") != null or environ.get("WAYLAND_DISPLAY") != null;
}

pub fn browse(init: std.process.Init, link: []const u8) !void {
    std.debug.assert(link.len > 0);

    if (init.environ_map.get("PUBLR_NO_BROWSER") != null) {
        return;
    }

    const opener = switch (builtin.os.tag) {
        .macos => "open",
        else => "xdg-open",
    };
    var child = try std.process.spawn(init.io, .{
        .argv = &.{ opener, link },
        .stdout = .ignore,
        .stderr = .ignore,
    });

    if (!versions.succeeded(try child.wait(init.io))) {
        return error.NotOpened;
    }
}

/// The end of a site's server log, or of one of its branches' (`--env <branch>`), whose
/// server Publr starts in the branch's folder with its output in `data/serve.log`.
fn logs(config: *const Config, out: *std.Io.Writer, rest: []const []const u8, env: ?[]const u8) !void {
    if (rest.len > 1) {
        return error.Usage;
    }

    const asked = try logs_of(config, if (rest.len == 1) rest[0] else null, env);
    const site = asked.site;
    const path = if (asked.branch) |branch| try branch_log_path(config.arena, site, branch) else try server.log_path(config.arena, site);
    const text = std.Io.Dir.cwd().readFileAlloc(config.io, path, config.arena, .limited(1 << 24)) catch |err| {
        if (err == error.FileNotFound) {
            if (asked.branch) |branch| {
                return out.print("{s} has no branch {s}, or it has no log yet (`publr --as-admin branch list` names them)\n", .{ site.name, branch });
            }

            return out.print("{s} has no log yet\n", .{site.name});
        }

        return err;
    };
    var start_at = text.len;
    var lines: u32 = 0;

    while (start_at > 0 and lines <= 40) : (start_at -= 1) {
        if (text[start_at - 1] == '\n') {
            lines += 1;
        }
    }

    try out.writeAll(text[start_at..]);
}

const Logged = struct {
    site: Site,
    branch: ?[]const u8 = null,
};

/// Whose log `logs` shows: the site named, or, when no site has the name, the branch of the
/// site around this folder that has it.
fn logs_of(config: *const Config, name: ?[]const u8, env: ?[]const u8) !Logged {
    const site = one(config, name) catch |err| {
        if (err != error.NoSuchSite or name == null or env != null) {
            return err;
        }

        const here = one(config, null) catch return err;
        const path = branch_log_path(config.arena, here, name.?) catch return err;
        const data = std.fs.path.dirname(path).?;

        std.Io.Dir.cwd().access(config.io, data, .{}) catch {
            std.debug.print("publr: no site is named {s}, and {s} has no such branch " ++
                "(`publr ls` lists the sites, `publr branch list` the branches)\n", .{
                name.?,
                here.name,
            });
            return error.Refused;
        };

        return .{
            .site = here,
            .branch = name,
        };
    };

    return .{
        .site = site,
        .branch = env,
    };
}

/// A page of a site here as a PNG (`commands/screenshot.zig`): the site named first, if one
/// is, started if it was stopped.
fn screenshot(
    init: std.process.Init,
    config: *const Config,
    out: *std.Io.Writer,
    rest: []const []const u8,
    env: ?[]const u8,
) !u8 {
    const named = rest.len > 0 and rest[0].len > 0 and rest[0][0] != '/' and rest[0][0] != '-';
    var site = try one(config, if (named) rest[0] else null);

    if (env) |branch| {
        // The same check a log's path has: a branch's slug, nothing else.
        _ = try branch_log_path(config.arena, site, branch);
    }

    try server.start(config, &site, try versions.binary_for(config, site));

    return screenshot_command.run(init, out, rest[@intFromBool(named)..], .{
        .site_url = try server.site_url(config.arena, site),
        .site_name = site.name,
        .env = env,
    });
}

/// `publr done [<name>] "<what was built>"`: the site here, or the one named; then its tab in
/// Desktop, or without Desktop the branch's review or the admin in the browser, signed in.
fn done(
    init: std.process.Init,
    config: *const Config,
    out: *std.Io.Writer,
    rest: []const []const u8,
    env: ?[]const u8,
    self_path: []const u8,
) !u8 {
    var site = switch (rest.len) {
        1 => try one(config, null),
        2 => try one(config, rest[0]),
        else => {
            std.debug.print("{s}", .{done_command.usage});
            return 2;
        },
    };

    if (env) |branch| {
        _ = try branch_log_path(config.arena, site, branch);
    }

    const finish = switch (try done_command.run(config, out, &site, env, rest[rest.len - 1])) {
        .refused => |code| return code,
        .printed => |printed| printed,
    };
    const shown = try show_in_desktop(init, config, out, site.folder, false);

    if (shown == .opened) {
        try out.print("\nopened {s} in Publr Desktop\n", .{site.name});
        return 0;
    }

    try core.helper.ensure(config, self_path);

    const back = if (finish.branch) |branch| path_of_address(branch.review) orelse "/admin" else "/admin";
    const publr = try versions.binary_for(config, site);

    try out.print("\n", .{});
    _ = try show_link(init, out, shown, try core.sign_on.entry(config, &site, publr, back));
    return 0;
}

/// `data/branches/<branch>/data/serve.log` in the site's folder; a name that is no branch's
/// slug (lower-case letters, digits and `-`) is refused before it reaches a path.
fn branch_log_path(arena: std.mem.Allocator, site: Site, branch: []const u8) ![]const u8 {
    if (branch.len == 0 or branch.len > 64) {
        return error.Usage;
    }

    for (branch) |char| {
        const slug_char = std.ascii.isLower(char) or std.ascii.isDigit(char) or char == '-';

        if (!slug_char) {
            return error.Usage;
        }
    }

    return std.fs.path.join(arena, &.{ site.folder, "data", "branches", branch, "data", server.log_name });
}

fn remove(init: std.process.Init, config: *Config, out: *std.Io.Writer, rest: []const []const u8) !void {
    const sure = rest.len == 2 and std.mem.eql(u8, rest[1], "--yes");

    if (rest.len == 0 or (rest.len == 2 and !sure) or rest.len > 2) {
        return error.Usage;
    }

    const sites = try Sites.find(config);
    var site = try sites.named(rest[0]);
    const parent = std.fs.path.dirname(site.folder) orelse return error.Usage;
    const trash = try std.fs.path.join(config.arena, &.{ parent, ".trash" });

    if (!sure and !try confirmed(init, site.name, trash)) {
        try out.print("kept {s}\n", .{site.name});
        return;
    }

    try server.stop(config, &site);
    // Its name is free for another site.
    core.router.drop(config, site);

    const kept = try std.fmt.allocPrint(config.arena, "{s}-{d}", .{ site.name, server.now_ms(config.io) });
    const cwd = std.Io.Dir.cwd();

    try cwd.createDirPath(config.io, trash);
    try cwd.rename(site.folder, cwd, try std.fs.path.join(config.arena, &.{ trash, kept }), config.io);

    // A single site's own entry goes off the list with it.
    if (std.mem.eql(u8, site.entry, site.folder) and try config.remove(site.folder)) {
        try config.save();
    }

    try out.print("removed {s}; it is in {s}/{s} until you delete it\n", .{ site.name, trash, kept });
}

fn confirmed(init: std.process.Init, name: []const u8, trash: []const u8) !bool {
    std.debug.print("remove {s}? its folder moves to {s} [y/N] ", .{ name, trash });

    var buffer: [64]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(init.io, &buffer);
    const line = stdin.interface.takeDelimiterExclusive('\n') catch return false;
    const answer = std.mem.trim(u8, line, " \r\t");

    return std.ascii.eqlIgnoreCase(answer, "y") or std.ascii.eqlIgnoreCase(answer, "yes");
}

/// `publr desktop [<name>]`: Publr Desktop opened, on a site when one is named.
/// `publr desktop install [<name>]`: the newest release put in Applications with no window,
/// then opened the same way. `publr desktop invite`: the words to ask the person in, when
/// Desktop is not installed and this computer has a screen; nothing otherwise.
fn desktop(init: std.process.Init, config: *const Config, out: *std.Io.Writer, rest: []const []const u8) !void {
    const word = if (rest.len > 0) rest[0] else "";

    if (std.mem.eql(u8, word, "invite")) {
        if (rest.len > 1) {
            return error.Usage;
        }

        return invite(config, out);
    }

    const install = std.mem.eql(u8, word, "install");
    const names = if (install) rest[1..] else rest;

    if (names.len > 1) {
        return error.Usage;
    }

    if (builtin.os.tag != .macos) {
        std.debug.print("publr: Publr Desktop is for macOS for now\n", .{});
        return error.NoDesktop;
    }

    // The site first: a name that is not one stops before anything is downloaded.
    const folder: ?[]const u8 = if (names.len == 1)
        (try one(config, names[0])).folder
    else
        try core.sites.around(config.io, config.arena, try std.process.currentPathAlloc(config.io, config.arena));
    const bundle = try core.desktop.installed(config.io, config.arena, config.environ) orelse blk: {
        if (!install) {
            try out.print("Publr Desktop is not installed; `publr desktop install` installs it.\n", .{});
            return error.NoDesktop;
        }

        break :blk try install_desktop(config, out);
    };

    if (install) {
        try out.print("Publr Desktop is in {s}\n", .{bundle});
        try hand_over(config, out, bundle);
    }

    try out.flush();

    if (!core.desktop.has_screen(config.environ)) {
        std.debug.print("publr: no screen here to open Publr Desktop on; `publr open --print` gives a site's sign-in link\n", .{});
        return if (install) {} else error.NoDesktop;
    }

    // On the site: its link, which a running Desktop takes too (it drops arguments).
    const opened = if (folder) |path|
        try open_in_desktop(init, config, bundle, path, false)
    else
        open_app(init, bundle);

    if (!opened) {
        std.debug.print("publr: Publr Desktop did not open from here (an AI tool's sandbox may stop it: " ++
            "allow `publr desktop` to run); open it from {s}\n", .{bundle});
        return error.NoDesktop;
    }
}

/// The Desktop at `bundle` opened, or brought forward. Its own path, not its name: one just
/// copied in is not known to macOS by name yet.
fn open_app(init: std.process.Init, bundle: []const u8) bool {
    var child = std.process.spawn(init.io, .{
        .argv = &.{ "/usr/bin/open", bundle },
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return false;

    return versions.succeeded(child.wait(init.io) catch return false);
}

/// The newest Desktop, downloaded, checked against its signed checksums and Publr's
/// Developer ID, and copied into `/Applications` (`~/Applications` when this account cannot
/// write there) with no window: its path.
fn install_desktop(config: *const Config, out: *std.Io.Writer) ![]const u8 {
    const io = config.io;
    const arena = config.arena;
    const cwd = std.Io.Dir.cwd();
    const applications = blk: {
        if (cwd.access(io, "/Applications", .{
            .write = true,
        })) |_| {
            break :blk "/Applications";
        } else |_| {}

        const home = config.environ.get("HOME") orelse return error.NoHome;
        const home_applications = try std.fs.path.join(arena, &.{ home, "Applications" });

        try cwd.createDirPath(io, home_applications);
        try out.print("/Applications is not writable by this account: installing in {s}\n", .{home_applications});
        break :blk home_applications;
    };
    const bundle = try std.fs.path.join(arena, &.{ applications, core.desktop.app_name });
    const release = try core.desktop.newest(io, arena, config.environ);

    try out.print("downloading Publr Desktop {s}\n", .{release});
    try out.flush();

    const image = try core.desktop.download(io, arena, config.environ, release);
    const work = try core.desktop.sibling(arena, bundle, ".install");
    const fresh = try core.desktop.sibling(arena, bundle, ".new");
    var unsupported: ?core.desktop.Unsupported = null;

    core.desktop.unpack(io, arena, image, work, fresh, &unsupported) catch |err| {
        if (unsupported) |u| {
            std.debug.print("publr: Publr Desktop {s} needs macOS {d}.{d}; this Mac has {d}.{d}\n", .{
                release, u.needs.major, u.needs.minor, u.has.major, u.has.minor,
            });
        }

        return err;
    };
    errdefer cwd.deleteTree(io, fresh) catch {};

    try cwd.rename(fresh, cwd, bundle, io);

    return bundle;
}

/// One `publr` per machine: `~/.local/bin/publr` made a link to the command inside the Desktop
/// just installed, so the agent's next `publr` is Desktop's, with no new shell. The copy running
/// now (install.sh's) is replaced, and said so here; a file there this command cannot vouch
/// for is left for Desktop to sort out as it starts (`command_line.zig`). Another `publr`
/// earlier on the PATH (Homebrew's) is named, not touched.
fn hand_over(config: *const Config, out: *std.Io.Writer, bundle: []const u8) !void {
    const io = config.io;
    const arena = config.arena;
    const cwd = std.Io.Dir.cwd();
    const home = config.environ.get("HOME") orelse return error.NoHome;
    const bin = try std.fs.path.join(arena, &.{ home, ".local", "bin" });
    const at = try std.fs.path.join(arena, &.{ bin, "publr" });
    const target = try std.fs.path.join(arena, &.{ bundle, "Contents", "MacOS", "publr" });
    const self_path = try std.process.executablePathAlloc(io, arena);
    const self_real = cwd.realPathFileAlloc(io, self_path, arena) catch self_path;
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    var replaced_copy = false;

    if (cwd.readLink(io, at, &buffer)) |length| {
        if (!std.mem.eql(u8, buffer[0..length], target)) {
            try cwd.deleteFile(io, at);
        }
    } else |err| switch (err) {
        error.FileNotFound => {},
        error.NotLink => {
            const at_real = cwd.realPathFileAlloc(io, at, arena) catch at;

            if (!std.mem.eql(u8, at_real, self_real)) {
                return;
            }

            try cwd.deleteFile(io, at);
            replaced_copy = true;
        },
        else => return err,
    }

    if (cwd.access(io, at, .{})) |_| {} else |_| {
        try cwd.createDirPath(io, bin);
        try cwd.symLink(io, target, at, .{});
    }

    if (replaced_copy) {
        try out.print("~/.local/bin/publr is now Publr Desktop's command, updated with the app; " ++
            "the copy installed there before is gone\n", .{});
    }

    const first = first_on_path(config, arena) orelse return;
    const first_real = cwd.realPathFileAlloc(io, first, arena) catch first;

    if (!std.mem.eql(u8, first_real, target)) {
        const from = core.desktop.origin(io, arena, config.environ, first_real) orelse "installed separately";
        // Homebrew's is the person's to remove, not this command's.
        const how = if (std.mem.eql(u8, from, "Homebrew")) "run `brew uninstall publr`" else "remove it";

        try out.print("note: `publr` on the PATH is still {s} ({s}), before Publr Desktop's " ++
            "{s}; {s} so one `publr` runs\n", .{ first, from, at, how });
    }
}

/// The first `publr` on the PATH, as a shell would run it.
fn first_on_path(config: *const Config, arena: std.mem.Allocator) ?[]const u8 {
    const path = config.environ.get("PATH") orelse return null;
    var dirs = std.mem.tokenizeScalar(u8, path, ':');

    while (dirs.next()) |dir| {
        const candidate = std.fs.path.join(arena, &.{ dir, "publr" }) catch continue;

        if (std.Io.Dir.cwd().access(config.io, candidate, .{})) |_| return candidate else |_| {}
    }

    return null;
}

/// How to type this command in the shell that ran it: `publr` when the PATH finds this one,
/// else its full path, quoted when it has a space (a shell opened before install.sh added
/// the PATH line, as an agent's is; Desktop's command inside the app).
fn typed(config: *const Config, self_path: []const u8) []const u8 {
    const cwd = std.Io.Dir.cwd();
    const self_real = cwd.realPathFileAlloc(config.io, self_path, config.arena) catch self_path;

    if (first_on_path(config, config.arena)) |first| {
        const first_real = cwd.realPathFileAlloc(config.io, first, config.arena) catch first;

        if (std.mem.eql(u8, first_real, self_real)) {
            return "publr";
        }
    }

    // The link install.sh and Desktop make has no space in it.
    if (config.environ.get("HOME")) |home| {
        const linked = std.fs.path.join(config.arena, &.{ home, ".local", "bin", "publr" }) catch return self_path;
        const linked_real = cwd.realPathFileAlloc(config.io, linked, config.arena) catch "";

        if (std.mem.eql(u8, linked_real, self_real)) {
            return linked;
        }
    }

    if (std.mem.indexOfScalar(u8, self_path, ' ') != null) {
        return std.fmt.allocPrint(config.arena, "\"{s}\"", .{self_path}) catch self_path;
    }

    return self_path;
}

/// The invitation, for the agent to ask the person in, with what a yes runs; only when
/// Desktop is missing and someone sits at this computer's screen.
fn invite(config: *const Config, out: *std.Io.Writer) !void {
    if (!core.desktop.has_screen(config.environ)) {
        return;
    }

    if (try core.desktop.installed(config.io, config.arena, config.environ) != null) {
        return;
    }

    try out.print(
        \\
        \\Publr Desktop is not installed. Ask the person, in these words:
        \\
        \\{s}
        \\
        \\Yes: `publr desktop install` (in a site's folder, or with its name, it opens on that site).
        \\No: carry on with the command alone.
        \\
    , .{core.desktop.invitation});
}

fn configure(config: *Config, out: *std.Io.Writer, rest: []const []const u8) !void {
    if (rest.len == 0) {
        try out.print("default folder  {s}\n", .{config.folder});

        for (config.folders) |folder| {
            try out.print("also            {s}\n", .{folder});
        }

        try out.print("publr           {s}\n", .{if (config.publr.len > 0) config.publr else "each site's pinned release"});
        const admin = try core.project.admin_email(config, .{});
        const whose = if (config.admin.len == 0 and admin.len > 0) " (the Cloud account)" else "";

        try out.print("admin           {s}{s}\n", .{
            if (admin.len > 0) admin else "not set: not signed in to Cloud, so a new site's admin is this computer's account",
            whose,
        });
        try out.print("language        {s}\n", .{if (config.language.len > 0) config.language else "English"});

        if (config.time_zone.len > 0) {
            try out.print("time zone       {s}\n", .{config.time_zone});
        } else {
            const computer = try core.project.computer_time_zone(config.io, config.arena, config.environ);

            try out.print("time zone       this computer's ({s})\n", .{computer});
        }

        try out.print("auto-update     {s}\n", .{if (config.auto_update) |on|
            (if (on) "on: sites move to the Publr Cloud runs by themselves" else "off: `publr upgrade` updates a site")
        else
            "not set: by themselves while Publr Desktop runs"});
        try out.print("config          {s}\n", .{try config.path(&.{core.config.file_name})});
        return;
    }

    if (std.mem.eql(u8, rest[0], "folder") and rest.len == 2) {
        config.folder = try core.sites.absolute(config, rest[1]);
        try std.Io.Dir.cwd().createDirPath(config.io, config.folder);
    } else if (std.mem.eql(u8, rest[0], "publr") and rest.len >= 2) {
        const unset = std.mem.eql(u8, rest[1], "--unset");
        const chosen = if (unset) "" else try versions.resolve(config, rest[1]);

        if (rest.len == 2) {
            config.publr = chosen;
        } else {
            // Named sites only: the choice is theirs, kept on this computer.
            for (try many(config, rest[2..])) |chosen_site| {
                var site = chosen_site;

                const was_running = server.running(config.io, site);

                if (was_running) {
                    try server.stop(config, &site);
                }

                site.local.publr = chosen;
                try core.sites.save(config, site);

                if (was_running) {
                    try server.start(config, &site, try versions.binary_for(config, site));
                }

                try out.print("{s} runs {s}\n", .{ site.name, if (unset) "its pinned release" else chosen });
            }

            return;
        }
    } else if (std.mem.eql(u8, rest[0], "admin") and rest.len >= 2) {
        if (std.mem.eql(u8, rest[1], "--unset") and rest.len == 2) {
            config.admin = "";
            config.admin_name = "";
        } else if (rest.len == 2 or (rest.len == 4 and std.mem.eql(u8, rest[2], "--name"))) {
            if (std.mem.indexOfScalar(u8, rest[1], '@') == null) {
                return error.Usage;
            }

            config.admin = rest[1];
            config.admin_name = if (rest.len == 4) rest[3] else "";
        } else {
            return error.Usage;
        }
    } else if (std.mem.eql(u8, rest[0], "language") and rest.len == 2) {
        const unset = std.mem.eql(u8, rest[1], "--unset") or std.mem.eql(u8, rest[1], "en");

        if (!unset and !core.project.valid_language(rest[1])) {
            return error.Usage;
        }

        config.language = if (unset) "" else rest[1];
    } else if (std.mem.eql(u8, rest[0], "time-zone") and rest.len == 2) {
        const unset = std.mem.eql(u8, rest[1], "--unset");

        if (!unset and !core.project.valid_time_zone(rest[1])) {
            return error.Usage;
        }

        config.time_zone = if (unset) "" else rest[1];
    } else if (std.mem.eql(u8, rest[0], "auto-update") and rest.len == 2) {
        if (std.mem.eql(u8, rest[1], "--unset")) {
            config.auto_update = null;
        } else if (std.mem.eql(u8, rest[1], "on") or std.mem.eql(u8, rest[1], "off")) {
            config.auto_update = std.mem.eql(u8, rest[1], "on");
        } else {
            return error.Usage;
        }
    } else if (std.mem.eql(u8, rest[0], "folders") and rest.len == 3) {
        const folder = try core.sites.absolute(config, rest[2]);

        if (std.mem.eql(u8, rest[1], "add")) {
            if (!try config.add(folder)) {
                return out.print("{s} is listed already\n", .{folder});
            }
        } else if (std.mem.eql(u8, rest[1], "remove")) {
            if (!try config.remove(folder)) {
                return out.print("{s} is not listed\n", .{folder});
            }
        } else {
            return error.Usage;
        }
    } else {
        return error.Usage;
    }

    try config.save();

    // The helper does the updating without Desktop: running from now on, not from the next
    // command that needs it.
    if (std.mem.eql(u8, rest[0], "auto-update") and (config.auto_update orelse false)) {
        try core.helper.ensure(config, config.command);
    }

    try configure(config, out, &.{});
}

fn versions_command(config: *const Config, out: *std.Io.Writer, rest: []const []const u8) !void {
    if (rest.len == 0) {
        const kept = try versions.list(config);
        const sites = try Sites.find(config);

        try out.print("kept:", .{});

        for (kept) |held| {
            try out.print(" {s}", .{held});
        }

        try out.print("{s}\n", .{if (kept.len == 0) " none" else ""});

        for (sites.all) |site| {
            try out.print("  {s:<24} {s}\n", .{ site.name, versions.running_label(config, site) catch "unreadable" });
        }

        return;
    }

    // The release a new site would run (as `publr new` picks it), kept now: install.sh asks
    // for it, so the install is the one step that needs the network.
    if (std.mem.eql(u8, rest[0], "fetch")) {
        if (rest.len > 2) {
            return error.Usage;
        }

        const wanted = if (rest.len == 2) rest[1] else try compat.cloud_release(config);
        const path = try versions.kept(config, wanted);

        try out.print("publr: Publr {s} kept for new sites, at {s}\n", .{ wanted, path });
        return;
    }

    if (!std.mem.eql(u8, rest[0], "use") or rest.len < 3) {
        return error.Usage;
    }

    const chosen = rest[1];
    const targets = try many(config, rest[2..]);

    _ = try versions.kept(config, chosen);

    for (targets) |site| {
        var running = site;
        const was_running = server.running(config.io, site);

        if (was_running) {
            try server.stop(config, &running);
        }

        try versions.set_pin(config, site.folder, chosen);

        if (was_running) {
            try server.start(config, &running, try versions.binary_for(config, site));
        }

        try out.print("{s} runs {s}\n", .{ site.name, chosen });
    }
}

test {
    std.testing.refAllDecls(core);
    std.testing.refAllDecls(mcp_command);
    std.testing.refAllDecls(setup_command);
    std.testing.refAllDecls(skill_command);
    std.testing.refAllDecls(screenshot_command);
    std.testing.refAllDecls(done_command);
    std.testing.refAllDecls(plugin_build_command);
    std.testing.refAllDecls(plugin_module_command);
    std.testing.refAllDecls(media_add_command);
    std.testing.refAllDecls(pack_command);
    std.testing.refAllDecls(clone_command);
    std.testing.refAllDecls(pull_command);
    std.testing.refAllDecls(push_command);
    std.testing.refAllDecls(deploy_command);
    std.testing.refAllDecls(seed_command);
    std.testing.refAllDecls(report_command);
    std.testing.refAllDecls(toolchain);
    std.testing.refAllDecls(clash);
}

test "of `cloud` only `login`, `logout` and `deploy` are the command's own" {
    try std.testing.expectEqual(Command.cloud, own(&.{ "cloud", "login" }).?);
    try std.testing.expectEqual(Command.cloud, own(&.{ "cloud", "logout" }).?);
    try std.testing.expectEqual(Command.cloud, own(&.{ "cloud", "deploy" }).?);
    try std.testing.expect(own(&.{ "cloud", "spaces" }) == null);
    try std.testing.expect(own(&.{ "content", "list" }) == null);
    try std.testing.expectEqual(Command.ls, own(&.{"ls"}).?);
}

/// `rename <name> <new>`: the site's folder takes the new name; a Cloud project, or the copy
/// of one here, is renamed on Cloud.
fn rename_site(config: *Config, out: *std.Io.Writer, rest: []const []const u8) !u8 {
    if (rest.len != 2) {
        return error.Usage;
    }

    const sites = try Sites.find(config);
    const site = sites.named(rest[0]) catch |err| {
        return if (err == error.NoSuchSite) rename_on_cloud(config, out, rest[0], rest[1]) else err;
    };

    if (try core.links.address_of(config, site.folder)) |address| {
        return rename_on_cloud(config, out, address, rest[1]);
    }

    const renamed = core.rename.rename(config, site, rest[1]) catch |err| {
        const why = switch (err) {
            error.InvalidName => "lowercase letters, numbers and single dashes, a letter first",
            error.NameTaken => "a site or folder of that name is there already",
            error.Linked => "it is a copy of a site elsewhere, which names it",
            else => return err,
        };

        std.debug.print("publr: cannot rename {s} to {s}: {s}\n", .{ site.name, rest[1], why });
        return 1;
    };

    try out.print("{s} is now {s} ({s})\n", .{ site.name, renamed.name, renamed.folder });

    return 0;
}

/// The Cloud project `named` (its name, slug or address) given the name `new_name`.
fn rename_on_cloud(config: *const Config, out: *std.Io.Writer, named: []const u8, new_name: []const u8) !u8 {
    const away = core.elsewhere;
    const dashboard = core.cloud_login.dashboard_of(config.environ);
    const name = std.mem.trim(u8, new_name, " \t");

    for (try away.self_hosted(place_of(config), dashboard)) |site| {
        if (away.same_site(site.address, named)) {
            std.debug.print("publr: {s} is self-hosted: its name is set in its own admin, under Settings\n", .{named});
            return 1;
        }
    }

    const account = switch (try away.cloud(config, dashboard)) {
        .account => |account| account,
        .signed_out, .refused => {
            std.debug.print("publr: {s} is not a site on this computer; for a Cloud project, " ++
                "`publr cloud login` first\n", .{named});
            return 1;
        },
        .unreachable_now => {
            std.debug.print("publr: Cloud could not be reached; try again\n", .{});
            return 1;
        },
    };
    const project = try named_project(account, named) orelse return error.NoSuchSite;

    if (name.len == 0 or name.len > project_name_len_max or std.mem.indexOfAny(u8, name, "\r\n") != null) {
        std.debug.print("publr: a Cloud project's name is 1 to {d} characters on one line\n", .{project_name_len_max});
        return 1;
    }

    if (!try away.rename_project(config, dashboard, project, name)) {
        std.debug.print("publr: Cloud did not rename {s}\n", .{project.name});
        return 1;
    }

    try out.print("{s} is now {s} on Cloud ({s})\n", .{ project.name, name, project.address });

    return 0;
}

/// As Cloud's own rename takes it.
const project_name_len_max: u32 = 60;

/// A site's command run by an agent: refused as the owner, else run as the site's agent
/// device, the person told in their browser what waits for them, the agent what they decided.
fn as_agent(
    init: std.process.Init,
    config: *const Config,
    folder: []const u8,
    tool: []const u8,
    env: ?[]const u8,
    words: []const []const u8,
) !u8 {
    std.debug.assert(words.len > 0);
    std.debug.assert(tool.len > 0);

    if (core.agent.acts_as_person(words)) |flag| {
        std.debug.print(core.agent.refused, .{flag});
        return 2;
    }

    const site = try core.sites.load(config, folder, folder);
    const publr = try versions.binary_for(config, site);
    // A branch keeps its own database, so its own device.
    const runs_in = if (env) |name| try core.agent.branch_folder(config, folder, publr, name) else folder;
    const device = try core.agent.device_of(init, config, runs_in, publr, tool);
    var out_buffer: [64 << 10]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &out_buffer);
    const out = &stdout.interface;
    defer out.flush() catch {};

    try core.agent.before(init, config, site, publr, out);

    if (std.mem.eql(u8, words[0], "agents")) {
        tell_if_older(config, try std.process.executablePathAlloc(init.io, config.arena), publr);
    }

    var argv: std.ArrayList([]const u8) = .empty;

    try argv.append(config.arena, publr);

    if (env) |name| {
        try argv.appendSlice(config.arena, &.{ "--env", name });
    }

    // Its own device given: as it is.
    const given = for (words) |word| {
        if (std.mem.eql(u8, word, "--device")) {
            break true;
        }
    } else false;

    if (!given) {
        try argv.appendSlice(config.arena, &.{ "--device", device });
    }

    try argv.appendSlice(config.arena, words);

    const result = try std.process.run(config.arena, init.io, .{
        .argv = argv.items,
        .cwd = .{
            .path = folder,
        },
        .stdout_limit = .limited(64 << 20),
        .stderr_limit = .limited(64 << 20),
    });

    try out.writeAll(result.stdout);
    try out.flush();
    std.debug.print("{s}", .{result.stderr});
    try core.agent.after(init, config, site, env, device, result.stdout);

    return switch (result.term) {
        .exited => |code| code,
        else => 1,
    };
}
