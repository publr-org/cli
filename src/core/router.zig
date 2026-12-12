//! The router: one per computer, on port 80, so every local site is at a name of its own and
//! no port, `http://<name>.localhost` and its admin at `http://admin.<name>.localhost`. Each
//! site's server keeps its own port; the router reads the name a browser asked for (`Host`),
//! finds the site's port in the routes and passes the connection there both ways as it is
//! (keep-alive, uploads, streams and WebSockets alike). A browser keeps a host's cookies for
//! every port, so a name per site keeps each site's cookies with it.
//!
//! The routes are one file a name in the computer's cache folder (`routes/<name>`: the port
//! and the folder), shared by every config, so a router started by any `publr` routes the
//! sites of all of them. A name is given once, to one folder, and kept: a second site of the
//! same name gets `<name>-2`. Started by any command that starts a site, and by the list
//! while a site runs, in the background; answers only this computer. Each time, every running
//! site without its route (one started by a `publr` from before the router) is given its name
//! and route as it runs, and routes no site claims any more go. Where port 80 cannot be had
//! (another program holds it, or the system keeps it for its administrator), sites are reached
//! at their names on their own ports instead (`http://<name>.localhost:<port>`), and nothing
//! else changes.

const std = @import("std");
const builtin = @import("builtin");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");
const server = @import("server.zig");
const command = @import("command.zig");

const Config = config_module.Config;
const Site = sites_module.Site;

pub const port: u16 = 80;
pub const log_name = "router.log";
/// What the router answers at `about_path`, on bare `localhost`; its binary and when that was
/// written follow, a line each.
pub const about_head = "publr router 1";
pub const about_path = "/_publr/router";
const quit_path = "/_publr/router/quit";
pub const routes_folder = "routes";
const lock_name = "routes.lock";
/// A name no site is given: the admin's prefix, and the shared admin name local sites had.
const reserved_names = [_][]const u8{ "admin", "www" };
const suffixes_max: u32 = 99;
const route_bytes_max: u32 = 4096;
/// How much of a request the router reads to find its `Host`: browsers send it first, and a
/// head this long is past what any server here takes anyway.
const head_bytes_max: u32 = 64 << 10;
const pipe_bytes: u32 = 64 << 10;
const wait_ms_max: u32 = 5000;
const ask_wait_ms: u32 = 500;
const about_bytes_max: u32 = 4096;

/// Where the routes are: the computer's cache folder for the command (`~/Library/Caches/Publr`
/// on macOS) or `$PUBLR_CACHE_DIR`, shared by every config as port 80 is.
pub fn folder_of(arena: std.mem.Allocator, environ: *const std.process.Environ.Map) ![]const u8 {
    const cache = try config_module.cache_of(arena, environ);

    std.debug.assert(cache.len > 0);

    return std.fs.path.join(arena, &.{ cache, routes_folder });
}

/// A site's name made a host label: lowercase letters, digits and single hyphens, a letter
/// first, at most `sites.name_len_max` long.
pub fn label_of(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    std.debug.assert(sites_module.name_len_max > 8);

    var label: std.ArrayList(u8) = .empty;

    for (name) |char| {
        if (label.items.len == sites_module.name_len_max) {
            break;
        }

        const lower = std.ascii.toLower(char);
        const kept = std.ascii.isLower(lower) or std.ascii.isDigit(lower);

        if (kept) {
            if (label.items.len == 0 and std.ascii.isDigit(lower)) {
                try label.appendSlice(arena, "site-");
            }

            try label.append(arena, lower);
        } else if (label.items.len > 0 and label.items[label.items.len - 1] != '-') {
            try label.append(arena, '-');
        }
    }

    while (label.items.len > 0 and label.items[label.items.len - 1] == '-') {
        _ = label.pop();
    }

    if (label.items.len == 0) {
        return "site";
    }

    std.debug.assert(sites_module.valid_name(label.items) or label.items.len > 0);

    return label.items;
}

/// The site's host name under `.localhost`, given now if it has none: its own name, else the
/// first `<name>-<n>` no other folder holds. Kept in its local data, so it never changes.
pub fn claim(config: *const Config, site: *Site) ![]const u8 {
    std.debug.assert(site.folder.len > 0);

    const arena = config.arena;
    const folder = try folder_of(arena, config.environ);
    const cwd = std.Io.Dir.cwd();

    try cwd.createDirPath(config.io, folder);

    const lock = try cwd.createFile(config.io, try std.fs.path.join(arena, &.{ folder, lock_name }), .{
        .truncate = false,
        .lock = .exclusive,
    });
    defer lock.close(config.io);

    const wanted = if (site.local.host.len > 0 and sites_module.valid_name(site.local.host))
        site.local.host
    else
        try label_of(arena, site.name);
    var suffix: u32 = 1;

    while (suffix <= suffixes_max) : (suffix += 1) {
        const label = if (suffix == 1)
            wanted
        else
            try std.fmt.allocPrint(arena, "{s}-{d}", .{ wanted[0..@min(wanted.len, 36)], suffix });

        if (!free_for(config, folder, label, site.folder)) {
            continue;
        }

        site.local.host = label;
        try write_route(config, folder, label, site.local.port, site.folder);
        try sites_module.save(config, site.*);

        return label;
    }

    return error.NoName;
}

/// `label` names no other site: no route has it, or its route's folder is this one, or a
/// folder that is no site any more.
fn free_for(config: *const Config, folder: []const u8, label: []const u8, own: []const u8) bool {
    std.debug.assert(label.len > 0);

    for (reserved_names) |reserved| {
        if (std.mem.eql(u8, label, reserved)) {
            return false;
        }
    }

    const route = read_route(config.io, config.arena, folder, label) orelse return true;

    if (std.mem.eql(u8, route.folder, own)) {
        return true;
    }

    return !sites_module.is_site(config.io, config.arena, route.folder);
}

pub const Route = struct {
    port: u16,
    folder: []const u8,
};

/// `routes/<label>`: `<port> <folder>`; null when there is none or it does not read.
pub fn read_route(io: std.Io, arena: std.mem.Allocator, folder: []const u8, label: []const u8) ?Route {
    std.debug.assert(label.len > 0);

    if (!sites_module.valid_name(label)) {
        return null;
    }

    var buffer: [route_bytes_max]u8 = undefined;
    const path = std.fs.path.join(arena, &.{ folder, label }) catch return null;
    const text = std.Io.Dir.cwd().readFile(io, path, &buffer) catch return null;
    const line = std.mem.trimEnd(u8, text, "\n");
    const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
    const route_port = std.fmt.parseInt(u16, line[0..space], 10) catch return null;

    return .{
        .port = route_port,
        .folder = arena.dupe(u8, line[space + 1 ..]) catch return null,
    };
}

fn write_route(config: *const Config, folder: []const u8, label: []const u8, site_port: u16, site_folder: []const u8) !void {
    std.debug.assert(label.len > 0);
    std.debug.assert(site_folder.len > 0);

    try std.Io.Dir.cwd().writeFile(config.io, .{
        .sub_path = try std.fs.path.join(config.arena, &.{ folder, label }),
        .data = try std.fmt.allocPrint(config.arena, "{d} {s}\n", .{ site_port, site_folder }),
    });
}

/// The site's route says its port now: written as it starts, its port chosen. Never over
/// another folder's site running at that name: that is said, and the start refused.
pub fn register(config: *const Config, site: Site) !void {
    std.debug.assert(site.local.host.len > 0);
    std.debug.assert(site.local.port > 0);

    const folder = try folder_of(config.arena, config.environ);

    try std.Io.Dir.cwd().createDirPath(config.io, folder);

    if (read_route(config.io, config.arena, folder, site.local.host)) |route| {
        const other = !std.mem.eql(u8, route.folder, site.folder);

        if (other and route.port != site.local.port and server.answers_publr(config.io, route.port)) {
            std.debug.print("publr: {s}.localhost is taken by the site in {s}; stop that " ++
                "site, or rename one of them\n", .{ site.local.host, route.folder });

            return error.NameTaken;
        }
    }

    try write_route(config, folder, site.local.host, site.local.port, site.folder);
}

/// The site's name given up (removed, renamed): its route goes, when it is still its own.
pub fn drop(config: *const Config, site: Site) void {
    std.debug.assert(site.folder.len > 0);

    if (site.local.host.len == 0) {
        return;
    }

    const folder = folder_of(config.arena, config.environ) catch return;
    const route = read_route(config.io, config.arena, folder, site.local.host) orelse return;

    if (!std.mem.eql(u8, route.folder, site.folder)) {
        return;
    }

    const path = std.fs.path.join(config.arena, &.{ folder, site.local.host }) catch return;

    std.Io.Dir.cwd().deleteFile(config.io, path) catch {};
}

/// A router answers on port 80: it says so at `about_path`.
pub fn up(io: std.Io) bool {
    var buffer: [about_bytes_max]u8 = undefined;
    const answer = ask(io, about_path, &buffer) orelse return false;

    std.debug.assert(answer.len <= buffer.len);

    return std.mem.startsWith(u8, answer, about_head);
}

/// The body port 80 answers `path` with on bare `localhost`, or null when nothing answers it
/// in time, or not with a 200.
fn ask(io: std.Io, path: []const u8, buffer: []u8) ?[]const u8 {
    std.debug.assert(path.len > 0 and path[0] == '/');
    std.debug.assert(buffer.len >= 512);

    const address = std.Io.net.IpAddress.parse("127.0.0.1", port) catch return null;
    const stream = address.connect(io, .{
        .mode = .stream,
    }) catch return null;
    defer stream.close(io);

    var head_buffer: [256]u8 = undefined;
    const head = std.fmt.bufPrint(&head_buffer, "GET {s} HTTP/1.1\r\nHost: localhost\r\n" ++
        "Connection: close\r\n\r\n", .{path}) catch return null;
    var writer = stream.writer(io, &.{});

    writer.interface.writeAll(head) catch return null;

    const deadline: std.Io.Timeout = .{
        .deadline = .fromNow(io, .{
            .raw = .fromMilliseconds(ask_wait_ms),
            .clock = .awake,
        }),
    };
    var len: usize = 0;

    while (len < buffer.len) {
        const got = stream.socket.receiveTimeout(io, buffer[len..], deadline) catch break;
        if (got.data.len == 0) break;
        len += got.data.len;
    }

    const text = buffer[0..len];

    if (!std.mem.startsWith(u8, text, "HTTP/1.1 200")) {
        return null;
    }

    const body_at = std.mem.indexOf(u8, text, "\r\n\r\n") orelse return null;

    return text[body_at + 4 ..];
}

pub const When = enum {
    /// A site is about to start.
    always,
    /// Only while a site of the list runs: listing never starts a router nothing needs.
    some_running,
};

/// A router on port 80, and every running site of the list routed behind it, as `start`
/// routes one: a site started by a `publr` from before the router (or before it had a name)
/// is given its name (`<name>-2` on a clash) and its route as it runs, no restart. Routes
/// whose folder no longer claims their name go. False when port 80 cannot be had; running
/// sites then show their ports.
pub fn ensure(config: *const Config, self_path: []const u8, when: When) !bool {
    std.debug.assert(self_path.len > 0);

    const all = try sites_module.Sites.find(config);
    const running = try config.arena.alloc(bool, all.all.len);
    var running_count: u32 = 0;

    for (all.all, running) |site, *runs| {
        runs.* = server.running(config.io, site);
        running_count += @intFromBool(runs.*);
    }

    const routed = if (when == .always or running_count > 0)
        try ensure_up(config, self_path)
    else
        false;

    for (all.all, running) |*site, runs| {
        if (runs) {
            // One site that cannot be routed keeps its port; the rest are routed still.
            pick_up(config, site, routed) catch |err| {
                std.log.warn("routing {s}: {t}", .{ site.name, err });
            };
        }
    }

    sweep(config) catch |err| {
        std.log.warn("clearing old routes: {t}", .{err});
    };

    return routed;
}

/// A running site given its name and its route at its port, unless it has both already.
fn pick_up(config: *const Config, site: *Site, routed: bool) !void {
    std.debug.assert(site.local.port > 0);

    const folder = try folder_of(config.arena, config.environ);
    const route = if (site.local.host.len > 0)
        read_route(config.io, config.arena, folder, site.local.host)
    else
        null;
    const current = if (route) |found|
        found.port == site.local.port and std.mem.eql(u8, found.folder, site.folder)
    else
        false;

    if (current and site.local.routed == routed) {
        return;
    }

    _ = try claim(config, site);
    site.local.routed = routed;
    try sites_module.save(config, site.*);
}

/// Every route whose folder is no longer a site, or whose site has another name now, gone; so
/// are files there that are no route. Folders deleted or moved by hand leave no names behind.
fn sweep(config: *const Config) !void {
    const arena = config.arena;
    const folder = try folder_of(arena, config.environ);
    const cwd = std.Io.Dir.cwd();
    var dir = cwd.openDir(config.io, folder, .{
        .iterate = true,
    }) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(config.io);

    // Under the lock `claim` takes: a name being given is never taken for a stale one.
    const lock = try dir.createFile(config.io, lock_name, .{
        .truncate = false,
        .lock = .exclusive,
    });
    defer lock.close(config.io);

    var gone: std.ArrayList([]const u8) = .empty;
    var iterator = dir.iterate();

    while (try iterator.next(config.io)) |item| {
        if (item.kind != .file or std.mem.eql(u8, item.name, lock_name)) {
            continue;
        }

        if (!claimed(config, folder, item.name)) {
            try gone.append(arena, try arena.dupe(u8, item.name));
        }
    }

    for (gone.items) |name| {
        dir.deleteFile(config.io, name) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }
}

/// `routes/<label>` reads, and its folder is a site whose name is `label`.
fn claimed(config: *const Config, folder: []const u8, label: []const u8) bool {
    std.debug.assert(label.len > 0);

    const route = read_route(config.io, config.arena, folder, label) orelse return false;

    if (!std.fs.path.isAbsolute(route.folder)) {
        return false;
    }

    if (!sites_module.is_site(config.io, config.arena, route.folder)) {
        return false;
    }

    const site = sites_module.load(config, route.folder, route.folder) catch return true;

    return std.mem.eql(u8, site.local.host, label);
}

/// A router on port 80, started now with `self_path router` if none answers there. One left by
/// a binary written since (a rebuild), or by an older `publr`, is replaced; one a newer
/// `publr` started is kept (`command.replaces`). False when port 80 cannot be had: another
/// program holds it, or the system keeps it from this user; sites then show their ports.
fn ensure_up(config: *const Config, self_path: []const u8) !bool {
    std.debug.assert(self_path.len > 0);

    if (builtin.os.tag == .wasi or builtin.os.tag == .windows) {
        return false;
    }

    var buffer: [about_bytes_max]u8 = undefined;

    if (ask(config.io, about_path, &buffer)) |answer| {
        if (!std.mem.startsWith(u8, answer, about_head)) {
            return false;
        }

        if (!command.replaces(config.io, config.arena, self_path, binary_of(answer), stale(config, answer))) {
            return true;
        }

        _ = ask(config.io, quit_path, &buffer);
        try wait_for(config.io, false);
    } else if (listening(config.io)) {
        // Another program on port 80.
        return false;
    } else if (!can_listen(config.io)) {
        // The system keeps port 80 from this user: known at once, not after a router's wait.
        return false;
    }

    try start(config, self_path);

    return up(config.io);
}

/// Port 80 can be had by this user now: taken and let go at once.
fn can_listen(io: std.Io) bool {
    const address = std.Io.net.IpAddress.parse("0.0.0.0", port) catch return false;
    var listener = address.listen(io, .{
        .reuse_address = true,
    }) catch return false;

    listener.deinit(io);

    return true;
}

/// The binary a router's answer names; empty when it names none.
fn binary_of(answer: []const u8) []const u8 {
    var lines = std.mem.splitScalar(u8, answer, '\n');

    _ = lines.next();

    return lines.next() orelse "";
}

/// Its binary was written again after it started, or is gone: it runs old code.
fn stale(config: *const Config, answer: []const u8) bool {
    std.debug.assert(answer.len > 0);

    var lines = std.mem.splitScalar(u8, answer, '\n');

    _ = lines.next();

    const binary = lines.next() orelse return true;
    const built = std.fmt.parseInt(i96, lines.next() orelse "", 10) catch return true;
    const stat = std.Io.Dir.cwd().statFile(config.io, binary, .{}) catch return true;

    return stat.mtime.nanoseconds != built;
}

fn listening(io: std.Io) bool {
    const address = std.Io.net.IpAddress.parse("127.0.0.1", port) catch return false;
    const stream = address.connect(io, .{
        .mode = .stream,
    }) catch return false;

    stream.close(io);

    return true;
}

fn wait_for(io: std.Io, answering: bool) !void {
    var waited: u32 = 0;

    while (waited < wait_ms_max and listening(io) != answering) : (waited += 100) {
        try std.Io.sleep(io, .fromMilliseconds(100), .awake);
    }
}

fn start(config: *const Config, self_path: []const u8) !void {
    std.debug.assert(self_path.len > 0);

    const log_path = try config.path(&.{log_name});
    const log = try std.Io.Dir.cwd().createFile(config.io, log_path, .{});
    defer log.close(config.io);

    _ = try std.process.spawn(config.io, .{
        .argv = &.{ self_path, "router" },
        .stdin = .ignore,
        .stdout = .{
            .file = log,
        },
        .stderr = .{
            .file = log,
        },
        .pgid = 0,
    });

    try wait_for(config.io, true);
}

/// In the foreground: `publr router`, on port 80 of every address (macOS lets a user have
/// port 80 only there), answering only this computer, until asked to quit. `--port <n>`: on
/// that port instead, beside the computer's router (a test of it).
pub fn serve(init: std.process.Init, words: []const []const u8) !void {
    const setup = init.arena.allocator();
    const listen_port = try port_of(words);
    const binary = try std.process.executablePathAlloc(init.io, setup);
    const stat = try std.Io.Dir.cwd().statFile(init.io, binary, .{});
    const routes = try folder_of(setup, init.environ_map);
    const about = try std.fmt.allocPrint(setup, "{s}\n{s}\n{d}\n", .{
        about_head,
        binary,
        stat.mtime.nanoseconds,
    });
    const shared: Shared = .{
        .gpa = init.gpa,
        .io = init.io,
        .routes = routes,
        .about = about,
    };
    const four = try std.Io.net.IpAddress.parse("0.0.0.0", listen_port);
    var listener_four = try four.listen(init.io, .{
        .reuse_address = true,
    });
    defer listener_four.deinit(init.io);

    const six = try std.Io.net.IpAddress.parse("::", listen_port);
    // Browsers try `::1` for a `.localhost` name first; without it they fall back to
    // `127.0.0.1`, a moment later.
    var listener_six: ?std.Io.net.Server = six.listen(init.io, .{
        .reuse_address = true,
    }) catch null;
    defer if (listener_six) |*listener| listener.deinit(init.io);

    std.debug.print("publr router on port {d}: routes in {s}\n", .{ listen_port, routes });

    var connections: std.Io.Group = .init;
    defer connections.cancel(init.io);

    if (listener_six) |*listener| {
        try connections.concurrent(init.io, accept_all, .{ &shared, listener, &connections });
    }

    accept_all(&shared, &listener_four, &connections);
}

fn port_of(words: []const []const u8) !u16 {
    if (words.len == 0) {
        return port;
    }

    if (words.len != 2 or !std.mem.eql(u8, words[0], "--port")) {
        return error.Usage;
    }

    const given = std.fmt.parseInt(u16, words[1], 10) catch return error.Usage;

    if (given == 0) {
        return error.Usage;
    }

    return given;
}

const Shared = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    routes: []const u8,
    about: []const u8,
};

fn accept_all(shared: *const Shared, listener: *std.Io.net.Server, connections: *std.Io.Group) void {
    std.debug.assert(shared.routes.len > 0);

    while (true) {
        const stream = listener.accept(shared.io) catch |err| switch (err) {
            error.Canceled => return,
            else => {
                std.debug.print("publr router: accept: {t}\n", .{err});
                continue;
            },
        };

        // Bound to every address for port 80, it answers this computer alone.
        if (!loopback(stream.socket.address)) {
            stream.close(shared.io);
            continue;
        }

        // Each connection on its own: one that streams or stays open never holds the rest.
        connections.concurrent(shared.io, connection, .{ shared, stream }) catch {
            connection(shared, stream);
        };
    }
}

pub fn loopback(address: std.Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |four| four.bytes[0] == 127,
        .ip6 => |six| blk: {
            const zeros: [10]u8 = @splat(0);
            const unmapped = std.mem.eql(u8, six.bytes[0..10], &zeros);
            const one = unmapped and std.mem.eql(u8, six.bytes[10..15], zeros[0..5]) and
                six.bytes[15] == 1;
            const mapped = unmapped and six.bytes[10] == 0xff and six.bytes[11] == 0xff and
                six.bytes[12] == 127;

            break :blk one or mapped;
        },
    };
}

/// One browser connection, passed to its site until either side ends it.
fn connection(shared: *const Shared, client: std.Io.net.Stream) void {
    defer client.close(shared.io);

    const io = shared.io;
    const head = shared.gpa.alloc(u8, head_bytes_max) catch return;
    defer shared.gpa.free(head);

    var len: usize = 0;
    const host: []const u8 = while (len < head.len) {
        var pieces = [_][]u8{head[len..]};
        const got = (client.readWithControl(io, &pieces, &.{}) catch return).data_len;

        if (got == 0) {
            return;
        }

        len += got;

        if (host_of(head[0..len])) |found| {
            break found;
        }

        if (std.mem.indexOf(u8, head[0..len], "\r\n\r\n") != null) {
            return reply(io, client, "400 Bad Request", "The request names no host.\n");
        }
    } else return reply(io, client, "431 Request Header Fields Too Large", "Too large.\n");

    const name = name_of(host);

    if (std.mem.eql(u8, name, "localhost") or std.mem.eql(u8, name, "127.0.0.1")) {
        return answer_own(shared, client, head[0..len]);
    }

    var arena_state = std.heap.ArenaAllocator.init(shared.gpa);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const label = label_of_host(name) orelse {
        return reply(io, client, "404 Not Found", "Not a site on this computer.\n");
    };
    const route = read_route(io, arena, shared.routes, label) orelse {
        const text = std.fmt.allocPrint(arena, "No site is named {s} on this computer. " ++
            "`publr ls` lists them.\n", .{label}) catch "";
        return reply(io, client, "404 Not Found", text);
    };
    const address = std.Io.net.IpAddress.parse("127.0.0.1", route.port) catch return;
    const site = address.connect(io, .{
        .mode = .stream,
    }) catch {
        const text = std.fmt.allocPrint(arena, "{s} is not running. Start it: " ++
            "`publr start {s}`\n", .{ label, std.fs.path.basename(route.folder) }) catch "";
        return reply(io, client, "502 Bad Gateway", text);
    };
    defer site.close(io);

    // A server started by a `publr` from before the router knows itself by its port: it is
    // asked at the names it has, and answers back on the plain ones.
    if (ported_of(io, arena, route, label)) |ported| {
        return pass_ported(io, arena, client, site, head, len, ported);
    }

    var to_site = site.writer(io, &.{});

    to_site.interface.writeAll(head[0..len]) catch return;

    // Both ways at once: the browser's bytes to the site on a task of its own, the site's
    // back here. When the site ends, so does the connection.
    var upstream = io.concurrent(pipe, .{ io, client, site }) catch {
        pipe(io, client, site);
        return;
    };

    pipe(io, site, client);
    client.shutdown(io, .both) catch {};
    upstream.cancel(io);
}

/// The names a site's server was started with, when they carry its port (`shop.localhost:8112`):
/// a server a `publr` from before the router started, until it starts again. Its marker
/// (`data/publr.db.serve`: `<port> <key> <build> <url> <admin>`) says them.
pub const Ported = struct {
    label: []const u8,
    port: u16,
    /// The server's own hosts.
    site: []const u8,
    admin: []const u8,
    /// The router's: `<label>.localhost`, `admin.<label>.localhost`.
    plain_site: []const u8,
    plain_admin: []const u8,
};

const marker_bytes_max: u32 = 1024;

/// The server on the route's port, started at names other than the plain ones; null when it
/// was started at those, or says nothing of them (a release that writes no marker).
fn ported_of(io: std.Io, arena: std.mem.Allocator, route: Route, label: []const u8) ?Ported {
    std.debug.assert(label.len > 0);

    var buffer: [marker_bytes_max]u8 = undefined;
    const path = std.fs.path.join(arena, &.{ route.folder, "data", "publr.db.serve" }) catch
        return null;
    const text = std.Io.Dir.cwd().readFile(io, path, &buffer) catch return null;

    // Its hosts outlive the buffer.
    const kept = arena.dupe(u8, text) catch return null;

    return ported_from(arena, kept, route.port, label);
}

fn ported_from(
    arena: std.mem.Allocator,
    marker: []const u8,
    route_port: u16,
    label: []const u8,
) ?Ported {
    std.debug.assert(label.len > 0);

    var words = std.mem.tokenizeAny(u8, marker, " \n");
    const marker_port = std.fmt.parseInt(u16, words.next() orelse return null, 10) catch
        return null;

    // An old marker, of a server since gone: the one on the port says nothing.
    if (marker_port != route_port) {
        return null;
    }

    _ = words.next() orelse return null;
    _ = words.next() orelse return null;

    const site = host_of_url(words.next() orelse return null) orelse return null;
    const admin = host_of_url(words.next() orelse return null) orelse return null;
    const plain_site = std.fmt.allocPrint(arena, "{s}.localhost", .{label}) catch return null;
    const plain_admin = std.fmt.allocPrint(arena, "admin.{s}", .{plain_site}) catch return null;

    if (std.ascii.eqlIgnoreCase(site, plain_site) and std.ascii.eqlIgnoreCase(admin, plain_admin)) {
        return null;
    }

    return .{
        .label = label,
        .port = route_port,
        .site = site,
        .admin = admin,
        .plain_site = plain_site,
        .plain_admin = plain_admin,
    };
}

/// `http://shop.localhost:8112/x` → `shop.localhost:8112`; null for no `scheme://`.
fn host_of_url(url: []const u8) ?[]const u8 {
    const scheme_end = std.mem.indexOf(u8, url, "://") orelse return null;
    const rest = url[scheme_end + 3 ..];
    const end = std.mem.indexOfAny(u8, rest, "/?#") orelse rest.len;

    if (end == 0) {
        return null;
    }

    return rest[0..end];
}

/// The host the server knows for a plain name the browser asked for: its own site and admin
/// hosts, and any other name of the site (an app's subdomain) with the port.
fn server_host(arena: std.mem.Allocator, ported: Ported, name: []const u8) ![]const u8 {
    std.debug.assert(name.len > 0);

    if (std.ascii.eqlIgnoreCase(name, ported.plain_admin)) {
        return ported.admin;
    }

    if (std.ascii.eqlIgnoreCase(name, ported.plain_site)) {
        return ported.site;
    }

    return std.fmt.allocPrint(arena, "{s}:{d}", .{ name, ported.port });
}

/// An address the browser sent (`Origin`, `Referer`) at a plain name of the site, at the
/// server's host instead: the server takes a request from its own origin only.
fn to_server_address(arena: std.mem.Allocator, ported: Ported, address: []const u8) ![]const u8 {
    const host = host_of_url(address) orelse return address;
    const at = @intFromPtr(host.ptr) - @intFromPtr(address.ptr);

    if (std.mem.indexOfScalar(u8, host, ':') != null) {
        return address;
    }

    const host_label = label_of_host(host) orelse return address;

    if (!std.mem.eql(u8, host_label, ported.label)) {
        return address;
    }

    return std.mem.concat(arena, u8, &.{
        address[0..at],
        try server_host(arena, ported, host),
        address[at + host.len ..],
    });
}

/// A `Location` the server sent at one of its hosts, at the plain name instead: a redirect
/// stays on the name.
fn to_plain_address(arena: std.mem.Allocator, ported: Ported, address: []const u8) ![]const u8 {
    const host = host_of_url(address) orelse return address;
    const at = @intFromPtr(host.ptr) - @intFromPtr(address.ptr);
    const plain = if (std.ascii.eqlIgnoreCase(host, ported.admin))
        ported.plain_admin
    else if (std.ascii.eqlIgnoreCase(host, ported.site))
        ported.plain_site
    else blk: {
        const colon = std.mem.lastIndexOfScalar(u8, host, ':') orelse return address;
        const host_port = std.fmt.parseInt(u16, host[colon + 1 ..], 10) catch return address;
        const host_label = label_of_host(host[0..colon]) orelse return address;

        if (host_port != ported.port or !std.mem.eql(u8, host_label, ported.label)) {
            return address;
        }

        break :blk host[0..colon];
    };

    return std.mem.concat(arena, u8, &.{ address[0..at], plain, address[at + host.len ..] });
}

const Side = enum {
    request,
    response,
};

/// A whole head (through its blank line) for the server, or back for the browser: the hosts
/// changed, and one exchange a connection (`Connection: close`), so no later request on it
/// reaches the server unchanged. An upgrade (WebSocket) keeps its `Connection`.
fn rewrite_head(
    arena: std.mem.Allocator,
    ported: Ported,
    head: []const u8,
    side: Side,
) ![]const u8 {
    std.debug.assert(std.mem.endsWith(u8, head, "\r\n\r\n"));

    const first_end = std.mem.indexOf(u8, head, "\r\n").?;
    const first = head[0..first_end];
    const upgrade = switch (side) {
        .request => header_in(head, "upgrade") != null,
        .response => std.mem.startsWith(u8, first, "HTTP/1.1 101"),
    };
    var out: std.ArrayList(u8) = .empty;

    try out.appendSlice(arena, first);
    try out.appendSlice(arena, "\r\n");

    var lines = std.mem.splitSequence(u8, head[first_end + 2 .. head.len - 4], "\r\n");

    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse {
            try out.print(arena, "{s}\r\n", .{line});
            continue;
        };
        const key = line[0..colon];
        const value = std.mem.trim(u8, line[colon + 1 ..], " \t");
        const address_header = std.ascii.eqlIgnoreCase(key, "origin") or
            std.ascii.eqlIgnoreCase(key, "referer");
        const connection_header = std.ascii.eqlIgnoreCase(key, "connection") or
            std.ascii.eqlIgnoreCase(key, "keep-alive");

        if (connection_header and !upgrade) {
            continue;
        }

        const changed = switch (side) {
            .request => if (std.ascii.eqlIgnoreCase(key, "host"))
                try server_host(arena, ported, name_of(value))
            else if (address_header)
                try to_server_address(arena, ported, value)
            else
                null,
            .response => if (std.ascii.eqlIgnoreCase(key, "location"))
                try to_plain_address(arena, ported, value)
            else
                null,
        };

        if (changed) |new_value| {
            try out.print(arena, "{s}: {s}\r\n", .{ key, new_value });
        } else {
            try out.print(arena, "{s}\r\n", .{line});
        }
    }

    if (!upgrade) {
        try out.appendSlice(arena, "Connection: close\r\n");
    }

    try out.appendSlice(arena, "\r\n");

    return out.items;
}

/// A header's value in a head, by its name in any case.
fn header_in(head: []const u8, wanted: []const u8) ?[]const u8 {
    var lines = std.mem.splitSequence(u8, head, "\r\n");

    _ = lines.next();

    while (lines.next()) |line| {
        if (line.len == 0) {
            return null;
        }

        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;

        if (std.ascii.eqlIgnoreCase(line[0..colon], wanted)) {
            return std.mem.trim(u8, line[colon + 1 ..], " \t");
        }
    }

    return null;
}

/// Reads into `buffer` past `len` until a head's blank line is in it; the head's length with
/// that line, or null when the peer ended first or the head is past `buffer`.
fn read_head(io: std.Io, from: std.Io.net.Stream, buffer: []u8, len: *usize) ?usize {
    std.debug.assert(len.* <= buffer.len);

    while (true) {
        if (std.mem.indexOf(u8, buffer[0..len.*], "\r\n\r\n")) |at| {
            return at + 4;
        }

        if (len.* == buffer.len) {
            return null;
        }

        var pieces = [_][]u8{buffer[len.*..]};
        const got = (from.readWithControl(io, &pieces, &.{}) catch return null).data_len;

        if (got == 0) {
            return null;
        }

        len.* += got;
    }
}

/// One exchange with a server on port names: the request's head at its names, the answer's
/// at the plain ones, everything after either head passed as it is.
fn pass_ported(
    io: std.Io,
    arena: std.mem.Allocator,
    client: std.Io.net.Stream,
    site: std.Io.net.Stream,
    head: []u8,
    head_len: usize,
    ported: Ported,
) void {
    std.debug.assert(head_len <= head.len);

    var len = head_len;
    const request_end = read_head(io, client, head, &len) orelse {
        return reply(io, client, "431 Request Header Fields Too Large", "Too large.\n");
    };
    const request = rewrite_head(arena, ported, head[0..request_end], .request) catch return;
    var to_site = site.writer(io, &.{});

    to_site.interface.writeAll(request) catch return;
    to_site.interface.writeAll(head[request_end..len]) catch return;

    var upstream = io.concurrent(pipe, .{ io, client, site }) catch {
        pipe(io, client, site);
        return;
    };
    defer upstream.cancel(io);

    const answer = arena.alloc(u8, head_bytes_max) catch return;
    var answer_len: usize = 0;
    var to_client = client.writer(io, &.{});

    if (read_head(io, site, answer, &answer_len)) |answer_end| {
        const answer_head = answer[0..answer_end];
        const rewritten = rewrite_head(arena, ported, answer_head, .response) catch return;

        to_client.interface.writeAll(rewritten) catch return;
        to_client.interface.writeAll(answer[answer_end..answer_len]) catch return;
        pipe(io, site, client);
    } else {
        // Ended, or a head past what any server here sends: what came, as it came.
        to_client.interface.writeAll(answer[0..answer_len]) catch return;
    }

    client.shutdown(io, .both) catch {};
}

/// `from`'s bytes to `to` until `from` ends or either fails; `to` is then told no more comes.
fn pipe(io: std.Io, from: std.Io.net.Stream, to: std.Io.net.Stream) void {
    var buffer: [pipe_bytes]u8 = undefined;
    var writer = to.writer(io, &.{});

    while (true) {
        var pieces = [_][]u8{&buffer};
        const got = (from.readWithControl(io, &pieces, &.{}) catch break).data_len;

        if (got == 0) {
            break;
        }

        writer.interface.writeAll(buffer[0..got]) catch break;
    }

    to.shutdown(io, .send) catch {};
}

/// The `Host` header's value, once its line has arrived whole.
pub fn host_of(head: []const u8) ?[]const u8 {
    std.debug.assert(head.len <= head_bytes_max);

    var at: usize = 0;

    while (std.mem.indexOfPos(u8, head, at, "\r\n")) |end| {
        const line = head[at..end];

        at = end + 2;

        if (line.len == 0) {
            return null;
        }

        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;

        if (std.ascii.eqlIgnoreCase(line[0..colon], "host")) {
            return std.mem.trim(u8, line[colon + 1 ..], " \t");
        }
    }

    return null;
}

/// A host without its port, lowercase as browsers send it.
fn name_of(host: []const u8) []const u8 {
    std.debug.assert(host.len <= head_bytes_max);

    if (host.len > 0 and host[0] == '[') {
        return host[0 .. (std.mem.indexOfScalar(u8, host, ']') orelse host.len - 1) + 1];
    }

    return host[0 .. std.mem.lastIndexOfScalar(u8, host, ':') orelse host.len];
}

/// The site a name under `.localhost` is: the label before it, so `shop.localhost`, its
/// admin `admin.shop.localhost` and its apps on subdomains (`blog.shop.localhost`) are all
/// `shop`; null for any other name.
pub fn label_of_host(name: []const u8) ?[]const u8 {
    const suffix = ".localhost";

    if (!std.ascii.endsWithIgnoreCase(name, suffix) or name.len == suffix.len) {
        return null;
    }

    const inner = name[0 .. name.len - suffix.len];
    const dot = std.mem.lastIndexOfScalar(u8, inner, '.');
    const label = if (dot) |at| inner[at + 1 ..] else inner;

    if (!sites_module.valid_name(label)) {
        return null;
    }

    return label;
}

/// What the router answers on bare `localhost`: who it is, and quitting.
fn answer_own(shared: *const Shared, client: std.Io.net.Stream, head: []const u8) void {
    std.debug.assert(head.len > 0);

    const line_end = std.mem.indexOf(u8, head, "\r\n") orelse head.len;
    const line = head[0..line_end];

    if (std.mem.startsWith(u8, line, "GET " ++ about_path ++ " ")) {
        return reply(shared.io, client, "200 OK", shared.about);
    }

    if (std.mem.startsWith(u8, line, "GET " ++ quit_path ++ " ")) {
        reply(shared.io, client, "200 OK", shared.about);
        std.process.exit(0);
    }

    reply(shared.io, client, "404 Not Found", "Each site on this computer is at " ++
        "http://<name>.localhost. `publr ls` lists them.\n");
}

fn reply(io: std.Io, client: std.Io.net.Stream, status: []const u8, body: []const u8) void {
    std.debug.assert(status.len > 0);

    var buffer: [512]u8 = undefined;
    var writer = client.writer(io, &buffer);

    writer.interface.print("HTTP/1.1 {s}\r\nContent-Type: text/plain; charset=utf-8\r\n" ++
        "Content-Length: {d}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n{s}", .{
        status,
        body.len,
        body,
    }) catch return;
    writer.interface.flush() catch {};
}

test "a site's name made a host label" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings("shop", try label_of(arena, "shop"));
    try std.testing.expectEqualStrings("my-shop", try label_of(arena, "My Shop!"));
    try std.testing.expectEqualStrings("site-2shop", try label_of(arena, "2shop"));
    try std.testing.expectEqualStrings("site", try label_of(arena, "!!!"));
}

test "the site a host names" {
    try std.testing.expectEqualStrings("shop", label_of_host("shop.localhost").?);
    try std.testing.expectEqualStrings("shop", label_of_host("admin.shop.localhost").?);
    try std.testing.expect(label_of_host("localhost") == null);
    try std.testing.expectEqualStrings("shop", label_of_host("blog.shop.localhost").?);
    try std.testing.expect(label_of_host("Shop_1.localhost") == null);
    try std.testing.expect(label_of_host("shop.example.com") == null);
    try std.testing.expectEqualStrings("shop.localhost", name_of("shop.localhost:8112"));
    try std.testing.expectEqualStrings("[::1]", name_of("[::1]:80"));
    try std.testing.expectEqualStrings(
        "admin.shop.localhost",
        host_of("GET / HTTP/1.1\r\nHost: admin.shop.localhost\r\nCookie: a=1\r\n").?,
    );
    try std.testing.expect(host_of("GET / HTTP/1.1\r\nCookie: a=1\r\nHo") == null);
    try std.testing.expect(loopback(try std.Io.net.IpAddress.parse("127.0.0.1", 80)));
    try std.testing.expect(loopback(try std.Io.net.IpAddress.parse("::1", 80)));
    try std.testing.expect(!loopback(try std.Io.net.IpAddress.parse("192.168.1.5", 80)));
}

test "a name is given once: a second folder of that name gets the next" {
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const io = std.testing.io;
    const root = try scratch.dir.realPathFileAlloc(io, ".", arena);
    var environ: std.process.Environ.Map = .init(arena);

    try environ.put("HOME", root);
    try environ.put("PUBLR_CONFIG", try std.fs.path.join(arena, &.{ root, "config" }));

    const config = try Config.load(io, arena, &environ);

    for ([_][]const u8{ "a/shop", "b/shop" }) |sub| {
        try scratch.dir.createDirPath(io, sub);
        try scratch.dir.writeFile(io, .{
            .sub_path = try std.fs.path.join(arena, &.{ sub, sites_module.project_file }),
            .data = ".{}\n",
        });
    }

    var first = try sites_module.load(&config, try std.fs.path.join(arena, &.{ root, "a/shop" }), root);
    var second = try sites_module.load(&config, try std.fs.path.join(arena, &.{ root, "b/shop" }), root);

    first.local.port = 8101;
    second.local.port = 8102;

    try std.testing.expectEqualStrings("shop", try claim(&config, &first));
    try std.testing.expectEqualStrings("shop-2", try claim(&config, &second));
    // Kept: asked again, each has its own.
    try std.testing.expectEqualStrings("shop", try claim(&config, &first));
    try std.testing.expectEqualStrings("shop-2", try claim(&config, &second));

    const routes = try folder_of(arena, &environ);

    try std.testing.expectEqual(@as(u16, 8102), read_route(io, arena, routes, "shop-2").?.port);

    drop(&config, first);

    try std.testing.expect(read_route(io, arena, routes, "shop") == null);
}

test "a running site without its route is routed; routes no site claims go" {
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();

    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const io = std.testing.io;
    const root = try scratch.dir.realPathFileAlloc(io, ".", arena);
    var environ: std.process.Environ.Map = .init(arena);

    try environ.put("HOME", root);
    try environ.put("PUBLR_CONFIG", try std.fs.path.join(arena, &.{ root, "config" }));
    try environ.put("PUBLR_CACHE_DIR", try std.fs.path.join(arena, &.{ root, "cache" }));

    const config = try Config.load(io, arena, &environ);
    const routes = try folder_of(arena, &environ);

    const expected = try std.fs.path.join(arena, &.{ root, "cache", "routes" });

    try std.testing.expectEqualStrings(expected, routes);

    for ([_][]const u8{ "a/shop", "b/shop" }) |sub| {
        try scratch.dir.createDirPath(io, sub);
        try scratch.dir.writeFile(io, .{
            .sub_path = try std.fs.path.join(arena, &.{ sub, sites_module.project_file }),
            .data = ".{}\n",
        });
    }

    const a_shop = try std.fs.path.join(arena, &.{ root, "a/shop" });
    var first = try sites_module.load(&config, a_shop, root);

    first.local.port = 8101;
    _ = try claim(&config, &first);

    // Started by a `publr` from before the router: a port, no name, no route.
    const b_shop = try std.fs.path.join(arena, &.{ root, "b/shop" });
    var second = try sites_module.load(&config, b_shop, root);

    second.local.port = 8102;
    try sites_module.save(&config, second);
    try pick_up(&config, &second, true);

    const saved = try sites_module.load(&config, second.folder, root);

    try std.testing.expectEqualStrings("shop-2", saved.local.host);
    try std.testing.expect(saved.local.routed);
    try std.testing.expectEqual(@as(u16, 8102), read_route(io, arena, routes, "shop-2").?.port);

    // Its server moved to another port: the route follows.
    second.local.port = 8103;
    try pick_up(&config, &second, true);
    try std.testing.expectEqual(@as(u16, 8103), read_route(io, arena, routes, "shop-2").?.port);

    // A folder deleted by hand, a name its site no longer has, and what is no route at all.
    const leftovers = [_][2][]const u8{
        .{ "gone", "8104 /nowhere/gone\n" },
        .{ "old", try std.fmt.allocPrint(arena, "8101 {s}\n", .{first.folder}) },
        .{ "junk.tmp", "8105 /nowhere\n" },
    };

    for (leftovers) |pair| {
        try std.Io.Dir.cwd().writeFile(io, .{
            .sub_path = try std.fs.path.join(arena, &.{ routes, pair[0] }),
            .data = pair[1],
        });
    }

    try sweep(&config);

    try std.testing.expect(read_route(io, arena, routes, "gone") == null);
    try std.testing.expect(read_route(io, arena, routes, "old") == null);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(
        io,
        try std.fs.path.join(arena, &.{ routes, "junk.tmp" }),
        .{},
    ));
    try std.testing.expectEqual(@as(u16, 8101), read_route(io, arena, routes, "shop").?.port);
    try std.testing.expectEqual(@as(u16, 8103), read_route(io, arena, routes, "shop-2").?.port);
}

test "a server on port names is asked at them and answers on the plain ones" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const marker = "8112 key 1 http://shop.localhost:8112 http://admin.shop.localhost:8112\n";
    const ported = ported_from(arena, marker, 8112, "shop").?;

    // Started at the plain names, or an old marker of another port: passed as it is.
    try std.testing.expect(ported_from(
        arena,
        "8112 key 1 http://shop.localhost http://admin.shop.localhost\n",
        8112,
        "shop",
    ) == null);
    try std.testing.expect(ported_from(arena, marker, 8113, "shop") == null);
    try std.testing.expect(ported_from(arena, "", 8112, "shop") == null);

    const request = try rewrite_head(arena, ported, "POST /api/x HTTP/1.1\r\n" ++
        "Host: admin.shop.localhost\r\nOrigin: http://admin.shop.localhost\r\n" ++
        "Referer: http://admin.shop.localhost/admin/content?a=1\r\n" ++
        "Connection: keep-alive\r\nCookie: a=1\r\n\r\n", .request);

    try std.testing.expectEqualStrings("POST /api/x HTTP/1.1\r\n" ++
        "Host: admin.shop.localhost:8112\r\nOrigin: http://admin.shop.localhost:8112\r\n" ++
        "Referer: http://admin.shop.localhost:8112/admin/content?a=1\r\n" ++
        "Cookie: a=1\r\nConnection: close\r\n\r\n", request);

    // An app's subdomain gets the port; another site's origin stays as it is.
    const app = try rewrite_head(arena, ported, "GET / HTTP/1.1\r\nHost: blog.shop.localhost\r\n" ++
        "Origin: http://other.localhost\r\n\r\n", .request);

    try std.testing.expectEqualStrings("GET / HTTP/1.1\r\nHost: blog.shop.localhost:8112\r\n" ++
        "Origin: http://other.localhost\r\nConnection: close\r\n\r\n", app);

    // A WebSocket keeps its upgrade.
    const socket = try rewrite_head(arena, ported, "GET /ws HTTP/1.1\r\nHost: shop.localhost\r\n" ++
        "Connection: Upgrade\r\nUpgrade: websocket\r\n\r\n", .request);

    try std.testing.expectEqualStrings("GET /ws HTTP/1.1\r\nHost: shop.localhost:8112\r\n" ++
        "Connection: Upgrade\r\nUpgrade: websocket\r\n\r\n", socket);

    const redirect = try rewrite_head(
        arena,
        ported,
        "HTTP/1.1 302 Found\r\n" ++
            "Location: http://admin.shop.localhost:8112/admin\r\nConnection: keep-alive\r\n\r\n",
        .response,
    );

    try std.testing.expectEqualStrings("HTTP/1.1 302 Found\r\n" ++
        "Location: http://admin.shop.localhost/admin\r\nConnection: close\r\n\r\n", redirect);

    try std.testing.expectEqualStrings(
        "http://shop.localhost/?a=1",
        try to_plain_address(arena, ported, "http://shop.localhost:8112/?a=1"),
    );
    try std.testing.expectEqualStrings(
        "http://blog.shop.localhost/",
        try to_plain_address(arena, ported, "http://blog.shop.localhost:8112/"),
    );
    try std.testing.expectEqualStrings("/admin", try to_plain_address(arena, ported, "/admin"));
    try std.testing.expectEqualStrings(
        "http://other.localhost:8112/",
        try to_plain_address(arena, ported, "http://other.localhost:8112/"),
    );

    // Started before each site had a name: its hosts are mapped as they are.
    const before_names = "8112 k 1 http://localhost:8112 http://admin.localhost:8112\n";
    const shared = ported_from(arena, before_names, 8112, "shop").?;

    try std.testing.expectEqualStrings(
        "admin.localhost:8112",
        try server_host(arena, shared, "admin.shop.localhost"),
    );
    try std.testing.expectEqualStrings(
        "http://admin.shop.localhost/admin",
        try to_plain_address(arena, shared, "http://admin.localhost:8112/admin"),
    );
}
