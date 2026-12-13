//! The helper: the issuer a config's local sites trust, on that config's own port
//! (`sign_on.helper_port`). A site whose admin session ran out sends the browser to
//! `/sign-on?project=<name>&return=<path>`; the helper starts the site if it is stopped and
//! sends the browser back with a fresh signed link. It runs in the background, started by any
//! command that needs it, and answers only this computer. `GET /about` says it is one, for
//! which config and from which binary, so a helper of another config or a rebuilt binary's
//! old one is never taken for this one. With `publr config auto-update on` it also updates sites
//! that fall behind Publr Cloud's release (`auto_update.zig`). `GET /desktop` tells a site's Build page whether
//! Publr Desktop is on this computer.

const std = @import("std");
const auto_update = @import("auto_update.zig");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");
const server = @import("server.zig");
const sign_on = @import("sign_on.zig");
const versions = @import("versions.zig");
const command = @import("command.zig");

const Config = config_module.Config;

pub const log_name = "helper.log";
/// The first line of `/about`; the config's folder and the binary follow, a line each.
pub const about_head = "publr-cli helper";
const request_bytes_max: u32 = 8192;
const about_bytes_max: u32 = 4096;
/// How long a helper being replaced may take to let its port go, and a new one to answer.
const wait_ms_max: u32 = 5000;

/// What a helper says of itself.
const About = struct {
    root: []const u8,
    /// Its binary and when that file was last written, as it started.
    binary: []const u8,
    built_ns: i96,
};

/// This config's helper running, or started now with `self_path helper`: one left by a binary
/// written since (a rebuild), or by an older `publr`, is replaced; one a newer `publr` started
/// is left running (`command.replaces`). Refused while another program, or the helper of
/// another config, holds the port.
pub fn ensure(config: *const Config, self_path: []const u8) !void {
    std.debug.assert(self_path.len > 0);

    const port = sign_on.helper_port(config);

    if (server.listening(config.io, port)) {
        const running = about_of(config) orelse {
            std.debug.print("publr: another program holds 127.0.0.1:{d}; " ++
                "signed-in links need it free\n", .{port});
            return;
        };

        if (!std.mem.eql(u8, running.root, config.root)) {
            std.debug.print("publr: 127.0.0.1:{d} is the sign-in helper of another config " ++
                "({s}); this one ({s}) needs it free\n", .{ port, running.root, config.root });
            return;
        }

        if (!command.replaces(config.io, config.arena, self_path, running.binary, stale(config, running))) {
            return;
        }

        try quit(config, port);
    }

    try start(config, self_path, port);
}

/// Its binary was written again after it started, or is gone: it runs old code.
fn stale(config: *const Config, running: About) bool {
    const stat = std.Io.Dir.cwd().statFile(config.io, running.binary, .{}) catch return true;

    return stat.mtime.nanoseconds != running.built_ns;
}

/// The helper on `port` asked to stop, and its port let go.
fn quit(config: *const Config, port: u16) !void {
    const address = try sign_on.issuer(config);
    var body: std.Io.Writer.Allocating = .init(config.arena);

    versions.get(config.io, try std.fmt.allocPrint(config.arena, "{s}/quit", .{address}), &body.writer) catch {};

    var waited: u32 = 0;

    while (waited < wait_ms_max and server.listening(config.io, port)) : (waited += 100) {
        try std.Io.sleep(config.io, .fromMilliseconds(100), .awake);
    }
}

fn start(config: *const Config, self_path: []const u8, port: u16) !void {
    const log_path = try config.path(&.{log_name});
    const log = try std.Io.Dir.cwd().createFile(config.io, log_path, .{});
    defer log.close(config.io);

    _ = try std.process.spawn(config.io, .{
        .argv = &.{ self_path, "helper" },
        .stdin = .ignore,
        .stdout = .{
            .file = log,
        },
        .stderr = .{
            .file = log,
        },
        .pgid = 0,
    });

    var waited: u32 = 0;

    while (waited < wait_ms_max and !server.listening(config.io, port)) : (waited += 100) {
        try std.Io.sleep(config.io, .fromMilliseconds(100), .awake);
    }
}

/// What the helper on this config's port says of itself, or null when it is no helper.
fn about_of(config: *const Config) ?About {
    var body: std.Io.Writer.Allocating = .init(config.arena);
    const address = sign_on.issuer(config) catch return null;
    const url = std.fmt.allocPrint(config.arena, "{s}/about", .{address}) catch return null;

    versions.get(config.io, url, &body.writer) catch return null;

    var lines = std.mem.splitScalar(u8, body.written(), '\n');

    if (!std.mem.eql(u8, lines.next() orelse "", about_head)) {
        return null;
    }

    const root = lines.next() orelse return null;
    const binary = lines.next() orelse return null;
    const built = std.fmt.parseInt(i96, lines.next() orelse "", 10) catch return null;

    return .{
        .root = root,
        .binary = binary,
        .built_ns = built,
    };
}

/// In the foreground: `publr helper`, on its config's port, until asked to quit.
pub fn serve(init: std.process.Init) !void {
    var setup_arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer setup_arena.deinit();

    const setup = setup_arena.allocator();
    const config = try Config.load(init.io, setup, init.environ_map);
    const binary = try std.process.executablePathAlloc(init.io, setup);
    const stat = try std.Io.Dir.cwd().statFile(init.io, binary, .{});
    const about = try std.fmt.allocPrint(setup, "{s}\n{s}\n{s}\n{d}\n", .{
        about_head,
        config.root,
        binary,
        stat.mtime.nanoseconds,
    });
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", sign_on.helper_port(&config));
    var listener = try address.listen(init.io, .{
        .reuse_address = true,
    });
    defer listener.deinit(init.io);

    // Each connection on its own: a browser opens connections ahead of time and leaves them
    // idle, and one waiting for a request it may never send must not hold every other.
    var connections: std.Io.Group = .init;
    defer connections.cancel(init.io);

    connections.concurrent(init.io, auto_update.watch, .{init}) catch |err| {
        std.debug.print("publr helper: updates are not looked for: {t}\n", .{err});
    };

    while (true) {
        const stream = listener.accept(init.io) catch |err| {
            std.debug.print("publr helper: accept: {t}\n", .{err});
            continue;
        };

        connections.concurrent(init.io, connection, .{ init, stream, about }) catch {
            connection(init, stream, about);
        };
    }
}

/// One connection answered and closed; `/quit` ends the helper.
fn connection(init: std.process.Init, stream: std.Io.net.Stream, about: []const u8) void {
    defer stream.close(init.io);

    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();

    const done = answer(init, arena_state.allocator(), stream, about) catch |err| switch (err) {
        // Asking whether the helper is up: a connection and nothing sent.
        error.EndOfStream => false,
        else => blk: {
            std.debug.print("publr helper: {t}\n", .{err});
            break :blk false;
        },
    };

    if (done) {
        std.process.exit(0);
    }
}

/// One request answered; true when it asked the helper to quit.
fn answer(init: std.process.Init, arena: std.mem.Allocator, stream: std.Io.net.Stream, about: []const u8) !bool {
    var in_buffer: [request_bytes_max]u8 = undefined;
    var out_buffer: [about_bytes_max]u8 = undefined;
    var reader = stream.reader(init.io, &in_buffer);
    var writer = stream.writer(init.io, &out_buffer);
    const line = try reader.interface.takeDelimiterExclusive('\n');
    var parts = std.mem.tokenizeScalar(u8, std.mem.trimEnd(u8, line, "\r"), ' ');
    const method = parts.next() orelse "";
    const target = parts.next() orelse "/";
    const out = &writer.interface;
    const get = std.mem.eql(u8, method, "GET");

    std.debug.assert(target.len <= request_bytes_max);

    if (get and (std.mem.eql(u8, target, "/about") or std.mem.eql(u8, target, "/quit"))) {
        try out.print("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n" ++
            "Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ about.len, about });
        try out.flush();

        return std.mem.eql(u8, target, "/quit");
    }

    if (get and std.mem.eql(u8, target, "/desktop")) {
        // Any of this computer's sites' admin pages asks, each on its own origin.
        const body = if (desktop_here(init)) "{\"desktop\":true}" else "{\"desktop\":false}";

        try out.print("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n" ++
            "Access-Control-Allow-Origin: *\r\nCache-Control: no-store\r\n" ++
            "Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.len, body });
        try out.flush();

        return false;
    }

    const location = if (get) try where(init, arena, target) else null;

    if (location) |found| {
        try out.print("HTTP/1.1 303 See Other\r\nLocation: {s}\r\nCache-Control: no-store\r\n" ++
            "Content-Length: 0\r\nConnection: close\r\n\r\n", .{found});
    } else {
        const body = "Not a site here. Run `publr ls`.\n";

        try out.print("HTTP/1.1 404 Not Found\r\nContent-Type: text/plain\r\n" ++
            "Content-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.len, body });
    }

    try out.flush();

    return false;
}

/// Where Publr Desktop is when it is on this computer: in Applications, the computer's or
/// the person's own.
const desktop_apps = [_][]const u8{ "/Applications", "Applications" };
const desktop_bundle = "Publr Desktop.app";

/// `GET /desktop`: whether Publr Desktop is on this computer, so a site's Build page offers to
/// open agents through it rather than a prompt to paste.
fn desktop_here(init: std.process.Init) bool {
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const home = init.environ_map.get("HOME") orelse "";

    for (desktop_apps) |apps| {
        const path = if (std.fs.path.isAbsolute(apps))
            std.fmt.bufPrint(&buffer, "{s}/{s}", .{ apps, desktop_bundle }) catch continue
        else if (home.len > 0)
            std.fmt.bufPrint(&buffer, "{s}/{s}/{s}", .{ home, apps, desktop_bundle }) catch continue
        else
            continue;

        std.Io.Dir.cwd().access(init.io, path, .{}) catch continue;

        return true;
    }

    return false;
}

/// `/sign-on?project=<name>&return=<path>`: the site's signed link, the site started first.
fn where(init: std.process.Init, arena: std.mem.Allocator, target: []const u8) !?[]const u8 {
    std.debug.assert(target.len > 0);

    const query_at = std.mem.indexOfScalar(u8, target, '?') orelse return null;

    if (!std.mem.eql(u8, target[0..query_at], "/sign-on")) {
        return null;
    }

    var name: []const u8 = "";
    var back: []const u8 = "/admin";
    var pairs = std.mem.tokenizeScalar(u8, target[query_at + 1 ..], '&');

    while (pairs.next()) |pair| {
        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const value = try decode(arena, pair[equals + 1 ..]);

        if (std.mem.eql(u8, pair[0..equals], "project")) {
            name = value;
        } else if (std.mem.eql(u8, pair[0..equals], "return") and value.len > 0 and
            value[0] == '/' and !std.mem.startsWith(u8, value, "//"))
        {
            back = value;
        }
    }

    if (name.len == 0 or std.mem.indexOfScalar(u8, name, '/') != null) {
        return null;
    }

    const config = try Config.load(init.io, arena, init.environ_map);
    const all = try sites_module.Sites.find(&config);
    // A clone still coming down answers on its own server, until the site takes over.
    const arriving = try sites_module.cloning(&config, name);
    var site = all.named(name) catch arriving orelse return null;

    const publr = try versions.binary_for(&config, site);

    if (arriving == null and !server.running(config.io, site)) {
        try server.start(&config, &site, publr);
    }

    return try sign_on.entry(&config, &site, publr, back);
}

fn decode(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    std.debug.assert(text.len <= request_bytes_max);

    const copy = try arena.dupe(u8, text);

    for (copy) |*char| {
        if (char.* == '+') {
            char.* = ' ';
        }
    }

    return std.Uri.percentDecodeInPlace(copy);
}
