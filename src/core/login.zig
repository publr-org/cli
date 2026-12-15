//! `publr login <address>`: this computer asks the Publr there to act for someone (`device
//! start`), shows them the link to approve it in that Publr's admin, waits for the token
//! (`device poll`) and keeps it (`credentials.zig`). `logout` revokes it there and forgets it;
//! `whoami` says whose it is and what it may do.
const std = @import("std");
const api = @import("publr_api");
const builtin = @import("builtin");
const credentials = @import("credentials.zig");
const gate = @import("gate.zig");
const google = @import("google.zig");
const remote = @import("remote.zig");

/// How long a request waits for its person, as Publr's device sign-in keeps it
/// (`publr/src/model/device.zig`).
const request_lifetime_ms: i64 = 10 * std.time.ms_per_min;
/// What a device may do, as Publr names it: each gives what the last did and more.
const scopes = [_][]const u8{ "read", "write", "production", "publish" };

pub const Started = struct {
    device_code: []const u8,
    user_code: []const u8,
    approve_path: []const u8,
    expires_at: i64,
    interval_s: u32,
};
pub const Polled = struct {
    state: []const u8,
};
pub const Claimed = struct {
    token: []const u8,
    scope: []const u8,
};
pub const Item = struct {
    id: []const u8,
    name: []const u8,
    scope: []const u8,
    email: []const u8,
    current: bool,
};
const Listed = struct {
    devices: []const Item,
};

const Options = struct {
    address: ?[]const u8 = null,
    name: ?[]const u8 = null,
    scope: []const u8 = "publish",
    browser: bool = true,
    /// A sign-in offered from the admin (`device offer`): taken at once, nothing to approve.
    claim: ?[]const u8 = null,
    /// A token from the site's trusted issuer (a Publr Cloud dashboard), redeemed for a
    /// device's token at once (`device.redeem`).
    sign_on: ?[]const u8 = null,
    /// The site owner's Google client, for a site behind a Google proxy: a Desktop app
    /// client in the proxy's Google project. Kept with the sign-in; needed once.
    google_client: ?[]const u8 = null,
    google_secret: ?[]const u8 = null,
};

pub fn run(init: std.process.Init, out: *std.Io.Writer, args: []const []const u8) !u8 {
    std.debug.assert(args.len > 0);

    const command = args[0];
    const options = parse(args[1..]) orelse {
        std.debug.print(
            "usage: publr login <address> [--name <name>] [--scope read|write|production|publish] " ++
                "[--no-browser] [--claim <code>] [--sign-on <token>]\n" ++
                "             [--google-client <id> --google-secret <secret>]\n" ++
                "       publr logout [<address>]\n" ++
                "       publr whoami [<address>]\n",
            .{},
        );
        return 2;
    };

    // Without an address, the site this folder builds (`.publr/site`), else the only one.
    const address = options.address orelse try credentials.folder_site(init);

    if (std.mem.eql(u8, command, "logout")) {
        return logout(init, out, address);
    }

    if (std.mem.eql(u8, command, "whoami")) {
        return whoami(init, out, address);
    }

    std.debug.assert(std.mem.eql(u8, command, "login"));

    return login(init, out, options);
}

fn parse(args: []const []const u8) ?Options {
    std.debug.assert(args.len <= 128);

    var options: Options = .{};
    var index: u32 = 0;

    while (index < args.len) : (index += 1) {
        const arg = args[index];
        const valued = std.mem.eql(u8, arg, "--name") or std.mem.eql(u8, arg, "--scope") or
            std.mem.eql(u8, arg, "--claim") or std.mem.eql(u8, arg, "--sign-on") or
            std.mem.eql(u8, arg, "--google-client") or std.mem.eql(u8, arg, "--google-secret");

        if (valued and index + 1 == args.len) {
            return null;
        }

        if (std.mem.eql(u8, arg, "--name")) {
            index += 1;
            options.name = args[index];
        } else if (std.mem.eql(u8, arg, "--scope")) {
            index += 1;
            options.scope = args[index];
        } else if (std.mem.eql(u8, arg, "--claim")) {
            index += 1;
            options.claim = args[index];
        } else if (std.mem.eql(u8, arg, "--sign-on")) {
            index += 1;
            options.sign_on = args[index];
        } else if (std.mem.eql(u8, arg, "--google-client")) {
            index += 1;
            options.google_client = args[index];
        } else if (std.mem.eql(u8, arg, "--google-secret")) {
            index += 1;
            options.google_secret = args[index];
        } else if (std.mem.eql(u8, arg, "--no-browser")) {
            options.browser = false;
        } else if (std.mem.startsWith(u8, arg, "-") or options.address != null) {
            return null;
        } else {
            options.address = arg;
        }
    }

    if ((options.google_client == null) != (options.google_secret == null)) {
        return null;
    }

    return options;
}

fn login(init: std.process.Init, out: *std.Io.Writer, options: Options) !u8 {
    const arena = init.arena.allocator();

    std.debug.assert(options.scope.len > 0);

    const typed = options.address orelse return usage("login needs an address");
    const named = try credentials.normalize(arena, typed) orelse {
        return usage("that is not an address");
    };
    const address = remote.settle(init.io, arena, named) catch |err| switch (err) {
        error.NotHttps => return 1,
        else => return err,
    };

    if (!known_scope(options.scope)) {
        return usage("--scope is read, write, production or publish");
    }

    const google_client: ?google.Client = if (options.google_client) |id| .{
        .id = id,
        .secret = options.google_secret.?,
    } else null;

    if (!try through_proxy(init, out, address, google_client)) {
        return 1;
    }

    const name = options.name orelse try default_name(arena);
    const claimed = if (options.sign_on) |token|
        try redeemed(init, address, token, name, options.scope)
    else
        try collected(init, out, address, name, options) orelse return 1;
    const scope = claimed.scope;
    const site: credentials.Site = .{
        .address = address,
        .token = claimed.token,
        .scope = scope,
    };
    const who = try current(init, site);

    try credentials.put(init, .{
        .address = address,
        .token = site.token,
        .email = who.email,
        .scope = scope,
    });
    try out.print("✓ {s} · {s} · {s}\n", .{ who.email, address, scope });

    return 0;
}

/// Signed in to the proxy in front of the site, when there is one: Google's sign-in in the
/// browser, through the owner's client (`client`, else the one kept with the site's gate),
/// unless a sign-in kept here still works and no client was given. False, having said why,
/// when the site is behind a sign-in the command cannot go through, or no client is known.
pub fn through_proxy(
    init: std.process.Init,
    out: ?*std.Io.Writer,
    address: []const u8,
    client: ?google.Client,
) !bool {
    std.debug.assert(address.len > 0);

    const arena = init.arena.allocator();
    const need = try gate.needed(init.io, arena, address);

    switch (need) {
        .none => return true,
        .other => |host| {
            std.debug.print("publr: {s} is behind a sign-in at {s}; the publr command goes " ++
                "through Google's only\n", .{ address, host });
            return false;
        },
        .google => {},
    }

    const where = gate.where_of(init);

    if (client) |given| {
        try google.sign_in(init, out, address, given);
        return true;
    }

    const kept = gate.bearer(where, address) catch |err| switch (err) {
        error.Refused => null,
        else => return err,
    };

    if (kept != null) {
        return true;
    }

    const known = try gate.find(where, address);

    if (known) |found| {
        if (found.client_id.len > 0 and found.client_secret.len > 0) {
            try google.sign_in(init, out, address, .{
                .id = found.client_id,
                .secret = found.client_secret,
            });
            return true;
        }
    }

    std.debug.print("publr: {s} is behind Google's sign-in: sign in once with its owner's " ++
        "Google client (a Desktop app client in the proxy's Google project, allowed at the " ++
        "proxy):\n  publr login {s} --google-client <id> --google-secret <secret>\n", .{
        address,
        address,
    });

    return false;
}

/// The token a request its person approved (or a code offered from the admin) gives; null,
/// having said why, when they did not approve it.
fn collected(
    init: std.process.Init,
    out: *std.Io.Writer,
    address: []const u8,
    name: []const u8,
    options: Options,
) !?Claimed {
    std.debug.assert(address.len > 0);
    std.debug.assert(name.len > 0);

    const device_code = if (options.claim) |code|
        code
    else
        try approved(init, out, address, name, options) orelse return null;
    const body = try std.json.Stringify.valueAlloc(init.arena.allocator(), .{
        .device_code = device_code,
        .name = name,
    }, .{});

    return try call(init, Claimed, address, "/api/device.claim", body, null);
}

/// The token the site gives at once for a sign-on token its trusted issuer signed
/// (`device.redeem`): the issuer has its person's approval already.
fn redeemed(
    init: std.process.Init,
    address: []const u8,
    token: []const u8,
    name: []const u8,
    scope: []const u8,
) !Claimed {
    std.debug.assert(address.len > 0);
    std.debug.assert(token.len > 0);

    const body = try std.json.Stringify.valueAlloc(init.arena.allocator(), .{
        .token = token,
        .name = name,
        .scope = scope,
    }, .{});
    const Redeemed = struct {
        token: []const u8,
    };
    const answer = try call(init, Redeemed, address, "/api/device.redeem", body, null);

    return .{
        .token = answer.token,
        .scope = scope,
    };
}

/// The device code of a request its person approved in the admin, after showing them the
/// link; null, having said why, when they did not.
fn approved(
    init: std.process.Init,
    out: *std.Io.Writer,
    address: []const u8,
    name: []const u8,
    options: Options,
) !?[]const u8 {
    std.debug.assert(address.len > 0);
    std.debug.assert(name.len > 0);

    const arena = init.arena.allocator();
    const start_body = try std.json.Stringify.valueAlloc(arena, .{
        .name = name,
        .scope = options.scope,
    }, .{});
    const started = try call(init, Started, address, "/api/device.start", start_body, null);
    const link = try std.fmt.allocPrint(arena, "{s}{s}", .{ address, started.approve_path });

    try out.print("Open {s} to sign in.\n", .{link});
    try out.flush();

    if (options.browser) {
        open_browser(init, link);
    }

    if (!try wait(init, address, started)) {
        return null;
    }

    return started.device_code;
}

/// Asks until the person decides or the request lapses: true once approved, else false after
/// saying why not.
fn wait(init: std.process.Init, address: []const u8, started: Started) !bool {
    std.debug.assert(started.interval_s > 0);

    const arena = init.arena.allocator();
    const lifetime_s: u32 = @intCast(@divTrunc(request_lifetime_ms, std.time.ms_per_s));
    const attempts_max = lifetime_s / started.interval_s + 2;
    const body = try std.json.Stringify.valueAlloc(arena, .{
        .device_code = started.device_code,
    }, .{});
    var attempt: u32 = 0;

    while (attempt < attempts_max) : (attempt += 1) {
        try std.Io.sleep(init.io, .fromSeconds(started.interval_s), .awake);

        // A server restarting or a network blip while the person decides is no reason to
        // give up: the request waits for them there either way.
        const polled = call(init, Polled, address, "/api/device.poll", body, null) catch {
            continue;
        };

        if (std.mem.eql(u8, polled.state, "approved")) {
            return true;
        }

        if (!std.mem.eql(u8, polled.state, "pending")) {
            std.debug.print("publr: the request was {s}\n", .{polled.state});
            return false;
        }
    }

    std.debug.print("publr: the request expired\n", .{});

    return false;
}

pub fn logout(init: std.process.Init, out: *std.Io.Writer, address: ?[]const u8) !u8 {
    const site = try credentials.find(init, address) orelse {
        return usage("not signed in there; name the address");
    };

    std.debug.assert(site.token.len > 0);

    const arena = init.arena.allocator();
    const id = site.token[0..@min(site.token.len, 24)];
    const body = try std.json.Stringify.valueAlloc(arena, .{
        .id = id,
    }, .{});
    const url = try std.fmt.allocPrint(arena, "{s}/api/device.revoke", .{site.address});

    // Forgotten here whatever the answer: a device already revoked there is gone either way.
    const revoke: remote.Post = .{
        .url = url,
        .payload = body,
        .token = site.token,
        .proxy = site.proxy,
    };

    if (remote.post(init.io, arena, revoke)) |reply| {
        if (reply.status != .ok) {
            const status = @backingInt(reply.status);

            std.debug.print("publr: {s} answered {d}\n", .{ site.address, status });
        }
    } else |err| {
        std.debug.print("publr: {s}: {t}\n", .{ site.address, err });
    }

    _ = try credentials.remove(init, site.address);
    _ = try gate.remove(gate.where_of(init), site.address);
    try out.print("Signed out of {s}\n", .{site.address});

    return 0;
}

fn whoami(init: std.process.Init, out: *std.Io.Writer, address: ?[]const u8) !u8 {
    const site = try credentials.find(init, address) orelse {
        if (address) |named| {
            std.debug.print("publr: not signed in to {s}; publr login {s}\n", .{ named, named });
            return 2;
        }

        return usage("signed in to more than one site, or to none; name the address");
    };

    std.debug.assert(site.address.len > 0);

    const who = current(init, site) catch |err| {
        std.debug.print("publr: {s}: {t}\n", .{ site.address, err });
        return 1;
    };

    try out.print("{s} · {s} · {s} · {s}\n", .{ who.email, site.address, who.scope, who.name });

    return 0;
}

/// The device a token is, as the Publr it belongs to lists it.
pub fn current(init: std.process.Init, site: credentials.Site) !Item {
    std.debug.assert(site.token.len > 0);

    const listed = try call(init, Listed, site.address, "/api/device.list", "{}", site.token);

    for (listed.devices) |item| {
        if (item.current) {
            return item;
        }
    }

    return error.DeviceNotFound;
}

pub fn call(
    init: std.process.Init,
    comptime Out: type,
    address: []const u8,
    path: []const u8,
    body: []const u8,
    token: ?[]const u8,
) !Out {
    std.debug.assert(path.len > 0);

    const arena = init.arena.allocator();
    const url = try std.fmt.allocPrint(arena, "{s}{s}", .{ address, path });
    const proxy = gate.bearer(gate.where_of(init), address) catch |err| switch (err) {
        error.Refused => null,
        else => return err,
    };
    const reply = try remote.post(init.io, arena, .{
        .url = url,
        .payload = body,
        .token = token,
        .proxy = proxy,
    });

    if (reply.status.class() == .redirect) {
        std.debug.print("publr: {s} is behind a sign-in this computer is not through; " ++
            "run \"publr login {s}\"\n", .{ address, address });
        return error.Refused;
    }

    if (reply.status != .ok) {
        const refused = api.refusal(arena, reply.body);

        std.debug.print("publr: {s} answered {d}: {s}\n", .{
            address,
            @backingInt(reply.status),
            if (refused.message.len > 0) refused.message else reply.body,
        });
        return error.Refused;
    }

    return api.result(Out, arena, reply.body);
}

/// "The publr command on <this computer's name>".
fn default_name(arena: std.mem.Allocator) ![]const u8 {
    var buffer: [std.posix.HOST_NAME_MAX]u8 = undefined;
    const host = std.posix.gethostname(&buffer) catch "this machine";

    std.debug.assert(host.len > 0);

    return std.fmt.allocPrint(arena, "The publr command on {s}", .{host[0..@min(host.len, 48)]});
}

/// The link opened where a person can see it; nothing when there is no browser to open.
pub fn open_browser(init: std.process.Init, link: []const u8) void {
    std.debug.assert(link.len > 0);

    // `PUBLR_NO_BROWSER`: nothing opened (tests, scripts); the link is printed where asked.
    if (init.environ_map.get("PUBLR_NO_BROWSER") != null) {
        return;
    }

    const opener = switch (builtin.os.tag) {
        .macos => "open",
        .linux => if (init.environ_map.get("DISPLAY") != null or
            init.environ_map.get("WAYLAND_DISPLAY") != null) "xdg-open" else return,
        else => return,
    };
    var child = std.process.spawn(init.io, .{
        .argv = &.{ opener, link },
        .stdout = .ignore,
        .stderr = .ignore,
    }) catch return;

    _ = child.wait(init.io) catch return;
}

fn known_scope(scope: []const u8) bool {
    for (scopes) |known| {
        if (std.mem.eql(u8, scope, known)) {
            return true;
        }
    }

    return false;
}

fn usage(message: []const u8) u8 {
    std.debug.assert(message.len > 0);

    std.debug.print("publr: {s}\n", .{message});

    return 2;
}
