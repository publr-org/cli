//! A site's server: `publr serve` in its folder, on its port, in a process group of its own so
//! it outlives the command and the terminal. Whether a site runs is whether a Publr answers
//! on its port (any other program may hold the port); the recorded pid is only how it is
//! stopped.

const std = @import("std");
const skill = @import("skill.zig");
const builtin = @import("builtin");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");
const ports = @import("ports.zig");
const router = @import("router.zig");

const Config = config_module.Config;
const Site = sites_module.Site;

pub const log_name = "serve.log";
const start_wait_ms: u32 = 30_000;
const stop_wait_ms: u32 = 5_000;
const poll_ms: u32 = 100;

pub fn listening(io: std.Io, port: u16) bool {
    std.debug.assert(port > 0);

    const address = std.Io.net.IpAddress.parse("127.0.0.1", port) catch return false;
    const stream = address.connect(io, .{
        .mode = .stream,
    }) catch return false;

    stream.close(io);

    return true;
}

pub fn running(io: std.Io, site: Site) bool {
    return site.local.port > 0 and answers_publr(io, site.local.port);
}

/// How long a port has to say it is a Publr: a local server answers in a few ms.
const health_wait_ms: u32 = 500;
const health_bytes_max: u32 = 4 << 10;

/// A Publr answers on `port`: `/api/health`, asked on the admin's host (where a server with
/// the admin split answers it), says 200 and its version. Another program holding the port
/// answers something else, or nothing in time.
pub fn answers_publr(io: std.Io, port: u16) bool {
    std.debug.assert(port > 0);

    const address = std.Io.net.IpAddress.parse("127.0.0.1", port) catch return false;
    // A connection on this computer is taken or refused at once; the answer is what can wait.
    const stream = address.connect(io, .{
        .mode = .stream,
    }) catch return false;
    defer stream.close(io);

    var ask_buffer: [128]u8 = undefined;
    const ask = std.fmt.bufPrint(&ask_buffer, "GET /api/health HTTP/1.1\r\nHost: admin.localhost:{d}\r\nConnection: close\r\n\r\n", .{port}) catch return false;
    var writer = stream.writer(io, &.{});
    writer.interface.writeAll(ask) catch return false;

    const deadline: std.Io.Timeout = .{
        .deadline = .fromNow(io, .{
            .raw = .fromMilliseconds(health_wait_ms),
            .clock = .awake,
        }),
    };
    var answer: [health_bytes_max]u8 = undefined;
    var len: usize = 0;

    while (len < answer.len) {
        const got = stream.socket.receiveTimeout(io, answer[len..], deadline) catch break;
        if (got.data.len == 0) break;
        len += got.data.len;
    }

    const text = answer[0..len];
    return std.mem.startsWith(u8, text, "HTTP/1.1 200") and
        std.mem.indexOf(u8, text, "\"version\"") != null;
}

/// The site's address: its own name under `.localhost` (`http://shop.localhost`), so a
/// browser keeps its cookies apart from every other site's; with its port when it was started
/// without the router (`http://shop.localhost:8112`). `*.localhost` needs no setup on any
/// system.
pub fn site_url(arena: std.mem.Allocator, site: Site) ![]const u8 {
    return address_of(arena, site, "");
}

/// The admin's own origin: another host than the site's, so the site's scripts never run
/// beside the admin's session (`http://admin.shop.localhost`).
pub fn admin_origin(arena: std.mem.Allocator, site: Site) ![]const u8 {
    return address_of(arena, site, "admin.");
}

fn address_of(arena: std.mem.Allocator, site: Site, prefix: []const u8) ![]const u8 {
    std.debug.assert(site.local.port > 0);
    std.debug.assert(prefix.len <= 8);

    const host = if (site.local.host.len > 0) site.local.host else try router.label_of(arena, site.name);

    if (site.local.routed) {
        return std.fmt.allocPrint(arena, "http://{s}{s}.localhost", .{ prefix, host });
    }

    return std.fmt.allocPrint(arena, "http://{s}{s}.localhost:{d}", .{ prefix, host, site.local.port });
}

pub fn admin_url(arena: std.mem.Allocator, site: Site) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s}/admin", .{try admin_origin(arena, site)});
}

pub fn log_path(arena: std.mem.Allocator, site: Site) ![]const u8 {
    return std.fs.path.join(arena, &.{ site.folder, sites_module.own_folder, log_name });
}

/// The site given a port of its own, once.
pub fn ensure_port(config: *const Config, site: *Site) !void {
    if (site.local.port > 0) {
        return;
    }

    const all = try sites_module.Sites.find(config);

    site.local.port = try ports.choose(config, &all);

    if (site.local.created_ms == 0) {
        site.local.created_ms = now_ms(config.io);
    }

    try sites_module.save(config, site.*);
}

/// Started with `publr` and answering, or an error naming the log to read.
pub fn start(config: *const Config, site: *Site, publr: []const u8) !void {
    return start_with(config, site, publr, &.{});
}

/// Started with `publr` and `more` after `serve`'s own words (`--plugin <file>`).
pub fn start_with(config: *const Config, site: *Site, publr: []const u8, more: []const []const u8) !void {
    std.debug.assert(publr.len > 0);
    std.debug.assert(more.len <= 16);

    try ensure_port(config, site);
    _ = try router.claim(config, site);

    if (config.command.len > 0 and !(router.ensure(config, config.command, .always) catch false)) {
        say_no_router(site.*);
    }

    // Behind the router when one answers on port 80; else at its name on its own port.
    site.local.routed = router.up(config.io);
    try sites_module.save(config, site.*);

    // Already up, at the addresses it has now. Another program on the port is not the site:
    // serving finds the port taken and the site gets another.
    if (answers_publr(config.io, site.local.port)) {
        if (try served_at_own_addresses(config, site.*)) {
            return router.register(config, site.*);
        }

        // Started at other addresses (a Publr from before each site had a name of its own,
        // or before the router was up): started again, at these.
        try stop(config, site);
    }

    const arena = config.arena;
    const own = try std.fs.path.join(arena, &.{ site.folder, sites_module.own_folder });

    // An agent opened in the folder finds how to build on Publr, as this command has it.
    skill.write_into(config.io, arena, site.folder) catch |err| {
        std.log.warn("writing the skill into {s}: {t}", .{ site.folder, err });
    };

    try std.Io.Dir.cwd().createDirPath(config.io, own);

    var attempt: u32 = 0;

    while (try serve(config, site, publr, more) == .port_taken) : (attempt += 1) {
        const taken = site.local.port;

        if (attempt == port_retries_max) {
            std.debug.print("publr: {s} did not start: port {d} is taken\n", .{ site.name, taken });
            return error.NotStarted;
        }

        // Something took the port between choosing it and starting (a `publr` of another
        // config, say): the site gets another.
        site.local.port = 0;
        try ensure_port(config, site);
        std.debug.print("publr: port {d} was taken; {s} is on port {d}\n", .{
            taken,
            site.name,
            site.local.port,
        });
    }

    try router.register(config, site.*);

    // Arriving, the folder has no database yet: nothing to trust anyone with until it does.
    if (arriving_in(more)) {
        return;
    }

    // It trusts this config's helper: a copied folder, or a site another config set up, is
    // set again, so an ended session signs in again instead of reaching a helper that does
    // not know it.
    @import("sign_on.zig").trust(config, site.*, publr) catch |err| {
        std.log.warn("{s}: its sign-on helper: {t}", .{ site.name, err });
    };

    // With an AI tool connected on this computer, a site made or added since gets the tools'
    // device as it starts: connecting was the one approval for every site here.
    _ = @import("tool_device.zig").ensure(config, site.*, publr) catch |err| {
        std.log.warn("{s}: the AI tools' device: {t}", .{ site.name, err });
    };
}

var said_no_router = false;

/// Once a run: port 80 could not be had, so sites show their ports.
fn say_no_router(site: Site) void {
    std.debug.assert(site.local.port > 0);

    if (said_no_router) {
        return;
    }

    said_no_router = true;
    std.debug.print("publr: port 80 is taken or not open to this user, so sites are at their " ++
        "names on their own ports (http://{s}.localhost:{d})\n", .{ site.local.host, site.local.port });
}

fn arriving_in(more: []const []const u8) bool {
    for (more) |word| {
        if (std.mem.eql(u8, word, "--arriving")) {
            return true;
        }
    }

    return false;
}

/// Whether `publr` can serve a site that is still arriving (`serve --arriving`, Publr's
/// arrival page): asked of its own help, since older releases have no such page.
pub fn can_arrive(config: *const Config, publr: []const u8) bool {
    std.debug.assert(publr.len > 0);

    const result = std.process.run(config.arena, config.io, .{
        .argv = &.{ publr, "serve", "--help" },
    }) catch return false;

    return std.mem.indexOf(u8, result.stdout, "--arriving") != null or
        std.mem.indexOf(u8, result.stderr, "--arriving") != null;
}

/// How many times a site whose port was taken as it started gets another.
const port_retries_max: u32 = 3;
/// What `publr serve` says when its port is taken.
const port_taken_text = "already in use";
const log_bytes_max: u32 = 16 << 10;

const Served = enum {
    up,
    port_taken,
};

/// `publr serve` spawned once, on the site's port: up once it answers and its server wrote
/// the marker Publr's commands find it by; `port_taken` when it could not bind the port.
fn serve(config: *const Config, site: *Site, publr: []const u8, more: []const []const u8) !Served {
    std.debug.assert(site.local.port > 0);

    const arena = config.arena;
    const log = try log_path(arena, site.*);
    const file = try std.Io.Dir.cwd().createFile(config.io, log, .{});
    defer file.close(config.io);

    const port = try std.fmt.allocPrint(arena, "{d}", .{site.local.port});
    const url = try site_url(arena, site.*);
    const admin = try admin_origin(arena, site.*);
    var argv: std.ArrayList([]const u8) = .empty;

    try argv.appendSlice(arena, &.{ publr, "serve", "--port", port, "--url", url, "--admin-url", admin });
    try argv.appendSlice(arena, more);

    const spawned_ns = std.Io.Clock.real.now(config.io).nanoseconds;
    const child = try std.process.spawn(config.io, .{
        .argv = argv.items,
        .cwd = .{
            .path = site.folder,
        },
        .stdin = .ignore,
        .stdout = .{
            .file = file,
        },
        .stderr = .{
            .file = file,
        },
        .pgid = 0,
    });

    // A browser (the web build of Desktop) has no process ids.
    site.local.pid = if (builtin.os.tag == .wasi) 0 else child.id orelse 0;
    try sites_module.save(config, site.*);

    // Publr's own commands find the running server by this file; until it is there, a
    // command beside it would open the database itself. Only one this server wrote counts:
    // another server may answer on the port, and an old marker may be left from the last.
    const marker = try std.fs.path.join(arena, &.{ site.folder, "data", "publr.db.serve" });
    var answered = false;
    var waited: u32 = 0;

    while (waited < 2 * start_wait_ms) : (waited += poll_ms) {
        if (try log_says(config, log, port_taken_text)) {
            return .port_taken;
        }

        if (marker_since(config, marker, site.local.port, spawned_ns)) {
            return .up;
        }

        answered = answered or listening(config.io, site.local.port);

        // An arriving server has no database, so it writes no marker: listening is up.
        if (answered and arriving_in(more)) {
            return .up;
        }

        if (!answered and waited >= start_wait_ms) {
            std.debug.print("publr: {s} did not start; see {s}\n", .{ site.name, log });
            return error.NotStarted;
        }

        try std.Io.sleep(config.io, .fromMilliseconds(poll_ms), .awake);
    }

    // Answering all along, with no marker of its own: a release that writes none.
    return .up;
}

/// Whether the start of the log says `text`: what `serve` says when it cannot start comes
/// first, and a poll reads no more than that.
fn log_says(config: *const Config, log: []const u8, text: []const u8) !bool {
    std.debug.assert(text.len > 0);

    var buffer: [log_bytes_max]u8 = undefined;
    const written = std.Io.Dir.cwd().readFile(config.io, log, &buffer) catch |err| {
        return switch (err) {
            error.FileNotFound => false,
            else => err,
        };
    };

    return std.mem.indexOf(u8, written, text) != null;
}

/// The running server says (in its marker) it serves the site at the addresses it has now.
/// A marker that does not say is taken as yes: nothing is restarted on a guess.
fn served_at_own_addresses(config: *const Config, site: Site) !bool {
    std.debug.assert(site.local.port > 0);

    const marker = try std.fs.path.join(config.arena, &.{ site.folder, "data", "publr.db.serve" });
    var buffer: [1024]u8 = undefined;
    const text = std.Io.Dir.cwd().readFile(config.io, marker, &buffer) catch return true;
    var words = std.mem.tokenizeAny(u8, text, " \n");
    var skipped: u32 = 0;

    while (skipped < 3) : (skipped += 1) {
        _ = words.next() orelse return true;
    }

    const url = words.next() orelse return true;
    const admin = words.next() orelse return true;

    return std.mem.eql(u8, std.mem.trimEnd(u8, url, "/"), try site_url(config.arena, site)) and
        std.mem.eql(u8, std.mem.trimEnd(u8, admin, "/"), try admin_origin(config.arena, site));
}

/// The server marker (`<port> <key> <build> <url> <admin>`) names `port` and was written
/// since `since_ns`: each server writes it anew as it starts.
fn marker_since(config: *const Config, marker: []const u8, port: u16, since_ns: i96) bool {
    std.debug.assert(port > 0);

    const cwd = std.Io.Dir.cwd();
    const stat = cwd.statFile(config.io, marker, .{}) catch return false;

    // A second's slack: a file system may keep coarser times than the clock.
    if (stat.mtime.nanoseconds + std.time.ns_per_s < since_ns) {
        return false;
    }

    var buffer: [1024]u8 = undefined;
    const text = cwd.readFile(config.io, marker, &buffer) catch return false;
    var words = std.mem.tokenizeAny(u8, text, " \n");
    const port_text = words.next() orelse return false;
    const written_port = std.fmt.parseInt(u16, port_text, 10) catch return false;

    return written_port == port;
}

pub fn stop(config: *const Config, site: *Site) !void {
    std.debug.assert(site.name.len > 0);

    if (site.local.port == 0) {
        return;
    }

    if (builtin.os.tag != .wasi) {
        if (site.local.pid > 0) {
            signal(site.local.pid, std.posix.SIG.TERM);

            if (!try wait(config.io, site.local.port, false, stop_wait_ms)) {
                signal(site.local.pid, std.posix.SIG.KILL);
                _ = try wait(config.io, site.local.port, false, stop_wait_ms);
            }
        }
    }

    site.local.pid = 0;
    try sites_module.save(config, site.*);

    if (listening(config.io, site.local.port)) {
        std.debug.print("publr: port {d} still answers: something else, not {s}, holds it\n", .{
            site.local.port,
            site.name,
        });
        return error.PortHeld;
    }
}

fn signal(pid: i32, sig: std.posix.SIG) void {
    std.debug.assert(pid > 0);

    std.posix.kill(pid, sig) catch |err| switch (err) {
        error.ProcessNotFound => {},
        else => std.debug.print("publr: could not signal {d}: {t}\n", .{ pid, err }),
    };
}

/// Until the port answers (`up`) or stops answering; false when the time ran out.
fn wait(io: std.Io, port: u16, up: bool, limit_ms: u32) !bool {
    std.debug.assert(port > 0);
    std.debug.assert(limit_ms >= poll_ms);

    var waited: u32 = 0;

    while (waited < limit_ms) : (waited += poll_ms) {
        if (listening(io, port) == up) {
            return true;
        }

        try std.Io.sleep(io, .fromMilliseconds(poll_ms), .awake);
    }

    return listening(io, port) == up;
}

pub fn now_ms(io: std.Io) i64 {
    const now = std.Io.Clock.real.now(io);

    return @intCast(@divTrunc(now.nanoseconds, std.time.ns_per_ms));
}
