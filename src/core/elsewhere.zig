//! The person's sites that are not on this computer: their Cloud projects, as Cloud lists them
//! for the account signed in here, and the self-hosted sites this computer is signed in to.
//! There is no list of self-hosted sites: one is a sign-in kept in `credentials` that is
//! neither Cloud's nor for a site on this computer, so `publr login` adds it and `publr
//! logout` removes it. `publr ls` and Publr Desktop both show these.

const std = @import("std");
const api = @import("publr_api");
const Config = @import("config.zig").Config;
const credentials = @import("credentials.zig");
const cloud_login = @import("cloud_login.zig");
const links = @import("links.zig");
const remote = @import("remote.zig");
const sites_module = @import("sites.zig");

/// A Cloud project is under the dashboard's own domain (`cloud.publr.app` serves
/// `shop.publr.app` and `shop--admin.publr.app`).
pub fn on_cloud(dashboard: []const u8, address: []const u8) bool {
    const dashboard_host = host_of(dashboard);
    const domain_at = std.mem.indexOfScalar(u8, dashboard_host, '.') orelse return false;
    const domain = dashboard_host[domain_at..];
    const host = host_of(address);

    return domain.len > 1 and host.len > domain.len and std.ascii.endsWithIgnoreCase(host, domain);
}

/// The host of an address, its scheme, port and path aside.
pub fn host_of(address: []const u8) []const u8 {
    const scheme_end = if (std.mem.indexOf(u8, address, "://")) |at| at + 3 else 0;
    const rest = address[scheme_end..];
    const host_end = std.mem.indexOfAny(u8, rest, ":/") orelse rest.len;

    return rest[0..host_end];
}

/// The host and port of an address: what names a self-hosted site.
pub fn name_of(address: []const u8) []const u8 {
    const scheme_end = if (std.mem.indexOf(u8, address, "://")) |at| at + 3 else 0;
    const rest = address[scheme_end..];

    return rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len];
}

pub fn same_site(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(name_of(a), name_of(b));
}

/// The self-hosted sites signed in to here, in the order they were first signed in to.
pub fn self_hosted(place: credentials.Place, dashboard: []const u8) ![]const credentials.Site {
    std.debug.assert(dashboard.len > 0);

    var found: std.ArrayList(credentials.Site) = .empty;

    for (try credentials.load_at(place, .person)) |site| {
        const elsewhere = !credentials.on_this_machine(host_of(site.address));

        if (elsewhere and !same_site(site.address, dashboard) and !on_cloud(dashboard, site.address)) {
            try found.append(place.arena, site);
        }
    }

    return found.items;
}

pub const Project = struct {
    name: []const u8 = "",
    slug: []const u8 = "",
    /// Where visitors reach it.
    address: []const u8 = "",
    /// Only people signed in to it see it.
    preview: bool = false,
    /// What Cloud last said of it (`ready`).
    state: []const u8 = "",
};

pub const Space = struct {
    slug: []const u8 = "",
    name: []const u8 = "",
    projects: []const Project = &.{},
};

pub const Account = struct {
    email: []const u8 = "",
    spaces: []const Space = &.{},
};

pub const Cloud = union(enum) {
    /// This computer is not signed in to Cloud.
    signed_out,
    /// Cloud no longer takes the sign-in kept here.
    refused,
    /// Cloud did not answer, or not with a list.
    unreachable_now,
    account: Account,
};

/// The account's spaces and projects, asked of Cloud now.
pub fn cloud(config: *const Config, dashboard: []const u8) !Cloud {
    const place: credentials.Place = .{
        .io = config.io,
        .arena = config.arena,
        .environ = config.environ,
    };
    const token = config.environ.get(cloud_login.token_variable) orelse
        (try credentials.find_at(place, .person, dashboard) orelse return .signed_out).token;
    const reply = remote.post(config.io, config.arena, .{
        .url = try std.fmt.allocPrint(config.arena, "{s}/api/cloud.spaces", .{dashboard}),
        .payload = "{}",
        .token = token,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .unreachable_now,
    };

    if (reply.status == .unauthorized or reply.status == .forbidden) {
        return .refused;
    }

    if (reply.status != .ok) {
        return .unreachable_now;
    }

    const Listing = struct {
        account: struct {
            email: []const u8 = "",
        } = .{},
        spaces: []const Space = &.{},
    };
    const listing = api.result(Listing, config.arena, reply.body) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .unreachable_now,
    };

    return .{
        .account = .{
            .email = listing.account.email,
            .spaces = listing.spaces,
        },
    };
}

/// A one-use link into the project's admin, signed in as the account's member, as the
/// dashboard and Desktop open one; null when Cloud refuses it.
pub fn project_entry(config: *const Config, dashboard: []const u8, project: Project) !?[]const u8 {
    std.debug.assert(project.slug.len > 0);

    const arena = config.arena;
    const token = config.environ.get(cloud_login.token_variable) orelse
        (try credentials.find_at(.{
            .io = config.io,
            .arena = arena,
            .environ = config.environ,
        }, .person, dashboard) orelse return null).token;
    const reply = try remote.post(config.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}/api/cloud.sign_on_token", .{dashboard}),
        .payload = try std.json.Stringify.valueAlloc(arena, .{
            .project = project.slug,
        }, .{}),
        .token = token,
    });

    if (reply.status != .ok) {
        return null;
    }

    const Signed = struct {
        token: []const u8 = "",
        slug: []const u8 = "",
        domain: ?[]const u8 = null,
    };
    const signed = try api.result(Signed, arena, reply.body);

    if (signed.token.len == 0) {
        return null;
    }

    // Under the host the projects live on, as Cloud names it, else as the dashboard's does.
    const host = name_of(dashboard);
    const domain = signed.domain orelse
        host[(std.mem.indexOfScalar(u8, host, '.') orelse return null) + 1 ..];
    const scheme = if (std.mem.startsWith(u8, dashboard, "http://")) "http" else "https";

    return try std.fmt.allocPrint(arena, "{s}://{s}.{s}/auth/sign-on?token={s}&return=%2Fadmin", .{
        scheme,
        signed.slug,
        domain,
        signed.token,
    });
}

/// The project `name` names: by its slug or address first, else by the name its person gave
/// it, in any case. Refused when several have that name; null for none.
pub fn project_named(account: Account, name: []const u8) error{AmbiguousName}!?Project {
    var found: ?Project = null;

    for (account.spaces) |space| for (space.projects) |project| {
        if (std.mem.eql(u8, project.slug, name) or same_site(project.address, name)) {
            return project;
        }
    };

    for (account.spaces) |space| for (space.projects) |project| {
        if (std.ascii.eqlIgnoreCase(project.name, name)) {
            if (found != null) {
                return error.AmbiguousName;
            }

            found = project;
        }
    };

    return found;
}

/// The project given a new name on Cloud, its address unchanged; false when Cloud refuses it.
pub fn rename_project(config: *const Config, dashboard: []const u8, project: Project, name: []const u8) !bool {
    std.debug.assert(project.slug.len > 0);

    const arena = config.arena;
    const token = config.environ.get(cloud_login.token_variable) orelse
        (try credentials.find_at(.{
            .io = config.io,
            .arena = arena,
            .environ = config.environ,
        }, .person, dashboard) orelse return false).token;
    const reply = try remote.post(config.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}/api/cloud.rename_project", .{dashboard}),
        .payload = try std.json.Stringify.valueAlloc(arena, .{
            .project = project.slug,
            .name = name,
        }, .{}),
        .token = token,
    });

    return reply.status == .ok;
}

/// The site on this computer that is a copy of the one at `address` (cloned or deployed), by
/// its name; empty when there is none.
pub fn copy_here(config: *const Config, sites: []const sites_module.Site, address: []const u8) []const u8 {
    for (sites) |site| {
        const of = links.address_of(config, site.folder) catch continue orelse continue;

        if (same_site(of, address)) {
            return site.name;
        }
    }

    return "";
}

test "a sign-in is Cloud's under the dashboard's domain, self-hosted anywhere else" {
    const dashboard = "https://cloud.publr.app";

    try std.testing.expect(on_cloud(dashboard, "https://shop--admin.publr.app"));
    try std.testing.expect(!on_cloud(dashboard, "https://shop.example.com"));
    try std.testing.expect(!on_cloud(dashboard, "https://publr.app.evil.com"));
    try std.testing.expect(on_cloud("http://cloud.publr.test:8080", "http://shop.publr.test:8080"));
    try std.testing.expect(same_site("https://Shop.example.com/", "shop.example.com"));
    try std.testing.expect(!same_site("https://shop.example.com:8443", "shop.example.com"));
    try std.testing.expectEqualStrings("shop.example.com:8443", name_of("http://shop.example.com:8443/admin"));
}

test "a project is named by its slug or address first, then by a name only it has" {
    const account: Account = .{
        .spaces = &.{.{
            .projects = &.{
                .{ .name = "Shop", .slug = "shop-1", .address = "https://shop-1.publr.app" },
                .{ .name = "shop", .slug = "shop-2", .address = "https://shop-2.publr.app" },
                .{ .name = "shop-1", .slug = "other-3", .address = "https://other-3.publr.app" },
            },
        }},
    };

    try std.testing.expectEqualStrings("shop-1", (try project_named(account, "shop-1")).?.slug);
    try std.testing.expectEqualStrings("shop-2", (try project_named(account, "shop-2.publr.app")).?.slug);
    try std.testing.expectError(error.AmbiguousName, project_named(account, "SHOP"));
    try std.testing.expect(try project_named(account, "bakery") == null);
}

test "self-hosted sites are the sign-ins that are not Cloud's nor this computer's" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var environ: std.process.Environ.Map = .init(arena);
    const root = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}/credentials", .{tmp.sub_path});

    try environ.put("PUBLR_CREDENTIALS", root);

    const place: credentials.Place = .{
        .io = std.testing.io,
        .arena = arena,
        .environ = &environ,
    };

    for ([_][]const u8{
        "https://cloud.publr.app",
        "https://shop.publr.app",
        "http://blog.localhost",
        "https://shop.example.com",
    }) |address| {
        try credentials.put_at(place, .person, .{
            .address = address,
            .token = "t",
        });
    }

    const found = try self_hosted(place, cloud_login.dashboard_default);

    try std.testing.expectEqual(1, found.len);
    try std.testing.expectEqualStrings("https://shop.example.com", found[0].address);
    try std.testing.expect(try credentials.remove_at(place, .person, "https://shop.example.com"));
    try std.testing.expectEqual(0, (try self_hosted(place, cloud_login.dashboard_default)).len);
}
