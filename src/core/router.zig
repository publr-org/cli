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
//! same name gets `<name>-2`. Started by any command that starts a site, in the background;
//! answers only this computer. Where port 80 cannot be had (another program holds it, or the
//! system keeps it for its administrator), sites are reached at their names on their own
//! ports instead (`http://<name>.localhost:<port>`), and nothing else changes.

const std = @import("std");
const builtin = @import("builtin");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");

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
/// on macOS), whatever `PUBLR_CACHE_DIR` says, as port 80 is one for the whole computer.
pub fn folder_of(arena: std.mem.Allocator, environ: *const std.process.Environ.Map) ![]const u8 {
    const home = environ.get("HOME") orelse return error.NoHome;

    std.debug.assert(home.len > 0);

    const cache = switch (builtin.os.tag) {
        .macos => try std.fs.path.join(arena, &.{ home, "Library", "Caches", "Publr" }),
        else => if (environ.get("XDG_CACHE_HOME")) |xdg|
            try std.fs.path.join(arena, &.{ xdg, "publr" })
        else
            try std.fs.path.join(arena, &.{ home, ".cache", "publr" }),
    };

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

/// The site's route says its port now: written as it starts, its port chosen.
pub fn register(config: *const Config, site: Site) !void {
    std.debug.assert(site.local.host.len > 0);
    std.debug.assert(site.local.port > 0);

    const folder = try folder_of(config.arena, config.environ);

    try std.Io.Dir.cwd().createDirPath(config.io, folder);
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

/// A router on port 80, started now with `self_path router` if none answers there. One left by
/// a binary written since (a rebuild) is replaced. False when port 80 cannot be had: another
/// program holds it, or the system keeps it from this user; sites then show their ports.
pub fn ensure(config: *const Config, self_path: []const u8) !bool {
    std.debug.assert(self_path.len > 0);

    if (builtin.os.tag == .wasi or builtin.os.tag == .windows) {
        return false;
    }

    var buffer: [about_bytes_max]u8 = undefined;

    if (ask(config.io, about_path, &buffer)) |answer| {
        if (!std.mem.startsWith(u8, answer, about_head)) {
            return false;
        }

        if (!stale(config, answer)) {
            return true;
        }

        _ = ask(config.io, quit_path, &buffer);
        try wait_for(config.io, false);
    } else if (listening(config.io)) {
        // Another program on port 80.
        return false;
    }

    try start(config, self_path);

    return up(config.io);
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
/// port 80 only there), answering only this computer, until asked to quit.
pub fn serve(init: std.process.Init) !void {
    const setup = init.arena.allocator();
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
    const four = try std.Io.net.IpAddress.parse("0.0.0.0", port);
    var listener_four = try four.listen(init.io, .{
        .reuse_address = true,
    });
    defer listener_four.deinit(init.io);

    const six = try std.Io.net.IpAddress.parse("::", port);
    // Browsers try `::1` for a `.localhost` name first; without it they fall back to
    // `127.0.0.1`, a moment later.
    var listener_six: ?std.Io.net.Server = six.listen(init.io, .{
        .reuse_address = true,
    }) catch null;
    defer if (listener_six) |*listener| listener.deinit(init.io);

    std.debug.print("publr router on port {d}: routes in {s}\n", .{ port, routes });

    var connections: std.Io.Group = .init;
    defer connections.cancel(init.io);

    if (listener_six) |*listener| {
        try connections.concurrent(init.io, accept_all, .{ &shared, listener, &connections });
    }

    accept_all(&shared, &listener_four, &connections);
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
