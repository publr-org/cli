//! A site behind an identity-aware proxy (oauth2-proxy, IAP): every path, the API included,
//! answers only someone signed in to Google, so the command goes through as the person does.
//! `login` finds the proxy (`needed`) and signs in to Google in the browser (`google.zig`);
//! the refresh token, the ID token and its expiry are kept in `gates` beside `credentials`,
//! readable by its user only. Every request to the site then carries the ID token as
//! `Authorization: Bearer` (`bearer`, renewed before it expires) and the device's own token in
//! `X-Publr-Device` (`headers`).
const std = @import("std");
const config_module = @import("config.zig");
const credentials = @import("credentials.zig");

pub const file_name = "gates";
pub const file_bytes_max: u32 = 1 << 20;
pub const gates_max: u32 = 256;
/// Renewed this long before Google's hour runs out, so no request goes with a stale one.
pub const renew_early_s: i64 = 60;
pub const device_header = "X-Publr-Device";

/// Where the gates are kept and how to reach Google: what a command's `std.process.Init`
/// gives (`where_of`), or Desktop's own.
pub const Where = struct {
    io: std.Io,
    arena: std.mem.Allocator,
    env: *const std.process.Environ.Map,
};

pub fn where_of(init: std.process.Init) Where {
    return .{
        .io = init.io,
        .arena = init.arena.allocator(),
        .env = init.environ_map,
    };
}

pub const Gate = struct {
    /// The site's address, as `credentials` keeps it.
    address: []const u8,
    /// Who the proxy asks: `google`.
    kind: []const u8 = "google",
    /// The site owner's Google client the sign-in went through; renewals go through it too.
    /// Without one, the gate is not used and the person signs in again.
    client_id: []const u8 = "",
    client_secret: []const u8 = "",
    refresh_token: []const u8,
    id_token: []const u8,
    /// When the ID token runs out, in seconds since 1970.
    expires_s: i64,
};

const File = struct {
    gates: []const Gate = &.{},
};

/// What stands in front of a site, as its `/api/health` answers someone signed in nowhere.
pub const Need = union(enum) {
    /// Publr answers itself.
    none,
    /// A proxy that sends people to Google's sign-in.
    google,
    /// A proxy that sends people somewhere else (a Cloudflare Access team): its host.
    other: []const u8,
};

/// Asks the site's health without following its redirect: where that leads says who guards it.
pub fn needed(io: std.Io, arena: std.mem.Allocator, address: []const u8) !Need {
    std.debug.assert(address.len > 0);

    var client: std.http.Client = .{
        .allocator = arena,
        .io = io,
    };
    defer client.deinit();

    const url = try std.fmt.allocPrint(arena, "{s}/api/health", .{address});
    var request = try client.request(.GET, try std.Uri.parse(url), .{
        .keep_alive = false,
        .redirect_behavior = .unhandled,
    });
    defer request.deinit();

    try request.sendBodiless();

    const response = try request.receiveHead(&.{});

    if (response.head.status.class() != .redirect) {
        return .none;
    }

    const location = response.head.location orelse return .none;

    return need_of(try arena.dupe(u8, location));
}

/// Who a redirect away from the site leads to.
pub fn need_of(location: []const u8) Need {
    std.debug.assert(location.len <= 64 << 10);

    const uri = std.Uri.parse(location) catch return .none;
    const component = uri.host orelse return .none;
    const host = switch (component) {
        .raw, .percent_encoded => |text| text,
    };

    if (std.mem.eql(u8, host, "accounts.google.com")) {
        return .google;
    }

    return .{
        .other = host,
    };
}

/// The ID token to show the site's proxy, renewed when it is about to run out; null when the
/// site has no gate kept here.
pub fn bearer(where: Where, address: []const u8) !?[]const u8 {
    std.debug.assert(address.len > 0);
    std.debug.assert(renew_early_s > 0);

    const gate = try find(where, address) orelse return null;

    if (gate.client_id.len == 0 or gate.client_secret.len == 0) {
        return null;
    }

    const now_ms = std.Io.Timestamp.now(where.io, .real).toMilliseconds();
    const now_s = @divTrunc(now_ms, std.time.ms_per_s);

    if (gate.expires_s - renew_early_s > now_s) {
        return gate.id_token;
    }

    const google = @import("google.zig");
    const renewed = try google.renewed(where.io, where.arena, .{
        .id = gate.client_id,
        .secret = gate.client_secret,
    }, gate.refresh_token);
    var kept = gate;

    kept.id_token = renewed.id_token;
    kept.expires_s = now_s + renewed.expires_in_s;
    try put(where, kept);

    return kept.id_token;
}

/// The headers a request carries: the device's token alone, as every Publr reads it, or behind
/// a proxy the proxy's bearer and the device's token in `X-Publr-Device`.
pub fn headers(
    arena: std.mem.Allocator,
    proxy_bearer: ?[]const u8,
    device_token: ?[]const u8,
) ![]const std.http.Header {
    std.debug.assert(proxy_bearer == null or proxy_bearer.?.len > 0);
    std.debug.assert(device_token == null or device_token.?.len > 0);

    var list: std.ArrayList(std.http.Header) = .empty;

    if (proxy_bearer) |token| {
        try list.append(arena, .{
            .name = "Authorization",
            .value = try std.fmt.allocPrint(arena, "Bearer {s}", .{token}),
        });
    }

    if (device_token) |token| {
        try list.append(arena, if (proxy_bearer != null) .{
            .name = device_header,
            .value = token,
        } else .{
            .name = "Authorization",
            .value = try std.fmt.allocPrint(arena, "Bearer {s}", .{token}),
        });
    }

    return list.items;
}

fn path_of(where: Where) !?[]const u8 {
    const arena = where.arena;
    const own = where.env.get("PUBLR_CREDENTIALS") orelse "";

    if (own.len > 0) {
        return try std.fmt.allocPrint(arena, "{s}-{s}", .{ own, file_name });
    }

    const root = config_module.root_of(arena, where.env) catch return null;

    std.debug.assert(root.len > 0);

    return try std.fs.path.join(arena, &.{ root, file_name });
}

fn load(where: Where) ![]const Gate {
    const arena = where.arena;
    const path = try path_of(where) orelse return &.{};
    const limit: std.Io.Limit = .limited(file_bytes_max);
    const text = std.Io.Dir.cwd().readFileAlloc(where.io, path, arena, limit) catch |err| {
        return switch (err) {
            error.FileNotFound => &.{},
            else => err,
        };
    };
    const parsed = try std.json.parseFromSliceLeaky(File, arena, text, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });

    std.debug.assert(parsed.gates.len <= gates_max);

    return parsed.gates;
}

pub fn find(where: Where, address: []const u8) !?Gate {
    const gates = try load(where);
    const wanted = try credentials.normalize(where.arena, address) orelse return null;

    std.debug.assert(gates.len <= gates_max);

    for (gates) |gate| {
        if (std.mem.eql(u8, gate.address, wanted)) {
            return gate;
        }
    }

    return null;
}

/// Keeps `gate`, replacing what was kept for its address.
pub fn put(where: Where, gate: Gate) !void {
    std.debug.assert(gate.address.len > 0);
    std.debug.assert(gate.refresh_token.len > 0);

    const arena = where.arena;
    const gates = try load(where);
    var kept: std.ArrayList(Gate) = .empty;

    for (gates) |existing| {
        if (!std.mem.eql(u8, existing.address, gate.address)) {
            try kept.append(arena, existing);
        }
    }

    if (kept.items.len == gates_max) {
        return error.TooManyGates;
    }

    try kept.append(arena, gate);
    try save(where, kept.items);
}

/// Forgets the sign-in kept for `address`. False when there was none.
pub fn remove(where: Where, address: []const u8) !bool {
    std.debug.assert(address.len > 0);

    const arena = where.arena;
    const gates = try load(where);
    var kept: std.ArrayList(Gate) = .empty;

    for (gates) |existing| {
        if (!std.mem.eql(u8, existing.address, address)) {
            try kept.append(arena, existing);
        }
    }

    if (kept.items.len == gates.len) {
        return false;
    }

    try save(where, kept.items);

    return true;
}

fn save(where: Where, gates: []const Gate) !void {
    std.debug.assert(gates.len <= gates_max);

    const arena = where.arena;
    const path = try path_of(where) orelse return error.NoHome;
    const text = try std.json.Stringify.valueAlloc(arena, File{
        .gates = gates,
    }, .{
        .whitespace = .indent_2,
    });
    const cwd = std.Io.Dir.cwd();

    if (std.fs.path.dirname(path)) |dir| {
        try cwd.createDirPath(where.io, dir);
    }

    var file = try cwd.createFile(where.io, path, .{
        .permissions = .fromMode(0o600),
    });
    defer file.close(where.io);

    try file.writeStreamingAll(where.io, text);
}

test "a redirect to Google is a Google proxy; anywhere else is named" {
    const google = "https://accounts.google.com/o/oauth2/auth?client_id=x&redirect_uri=y";

    try std.testing.expect(need_of(google) == .google);

    const access = "https://publr.cloudflareaccess.com/cdn-cgi/access/login/a.example.com";
    const other = need_of(access);

    try std.testing.expectEqualStrings("publr.cloudflareaccess.com", other.other);
    try std.testing.expect(need_of("/admin/login") == .none);
}

test "headers: the device alone in Authorization; behind a proxy, the proxy's there" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const plain = try headers(arena, null, "device1");
    try std.testing.expectEqual(@as(usize, 1), plain.len);
    try std.testing.expectEqualStrings("Bearer device1", plain[0].value);

    const gated = try headers(arena, "google1", "device1");
    try std.testing.expectEqual(@as(usize, 2), gated.len);
    try std.testing.expectEqualStrings("Bearer google1", gated[0].value);
    try std.testing.expectEqualStrings(device_header, gated[1].name);
    try std.testing.expectEqualStrings("device1", gated[1].value);

    try std.testing.expectEqual(@as(usize, 0), (try headers(arena, null, null)).len);
}
