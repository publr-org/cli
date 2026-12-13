//! Every site an agent on this computer may be asked about, for `publr mcp`: the sites the
//! command lists (on this computer), and the self-hosted sites and Cloud projects this
//! computer is signed in to, each with its kind and whether a tool's token is kept for it.
//! A site is named as the person says it ("bakery"): a local site by its folder's name, any
//! other by the first part of its admin address (`shop--admin.publr.app` is `shop`).
const std = @import("std");
const builtin = @import("builtin");
const api = @import("publr_api");
const core = @import("../../core.zig");
const clone = @import("../clone.zig");

const credentials = core.credentials;
const cloud_login = core.cloud_login;
const remote = core.remote;

pub const Kind = enum {
    local,
    cloud,
    self_hosted,

    /// As an answer says where the work went: "bakery · on this Mac".
    pub fn words(kind: Kind) []const u8 {
        return switch (kind) {
            .local => if (builtin.os.tag == .macos) "on this Mac" else "on this computer",
            .cloud => "live on Cloud",
            .self_hosted => "self-hosted",
        };
    }
};

pub const Entry = struct {
    name: []const u8,
    kind: Kind,
    /// The admin's address; for a local site that has never started, "".
    address: []const u8 = "",
    /// A local site's folder; "" for any other.
    folder: []const u8 = "",
    /// Whether a tool's token is kept for it: work there needs no approval.
    token: bool = false,
    /// A Cloud project with no token yet, while the AI tools are approved for the account:
    /// the first call gets its token, with no approval either.
    granted: bool = false,
};

pub const entries_max: u32 = core.sites.sites_max + credentials.sites_max * 2;

/// Every site, local ones first, each named once by address; `tool`'s tokens are the ones
/// that count.
pub fn all(init: std.process.Init, tool: []const u8) ![]Entry {
    const arena = init.arena.allocator();
    const every = try credentials.load_of(init, .tools);
    // This tool's own tokens, and those every tool uses: another tool's is not this one's.
    var mine: std.ArrayList(credentials.Site) = .empty;

    for (every) |site| {
        if (site.tool.len == 0 or std.mem.eql(u8, site.tool, tool)) {
            try mine.append(arena, site);
        }
    }

    const tools = mine.items;
    var found: std.ArrayList(Entry) = .empty;

    try found.appendSlice(arena, try locals(init, tools));

    const dashboard = dashboard_of(init);
    const granted = (core.cloud_tools.grant_of(init, dashboard) catch null) != null;

    // Cloud's own list first: it names each project as its person named it.
    for (cloud_projects(init, dashboard)) |project| {
        try add_remote(arena, &found, tools, dashboard, project.address, project.name);
    }

    for (try credentials.load_of(init, .person)) |site| {
        try add_remote(arena, &found, tools, dashboard, site.address, "");
    }

    for (every) |site| {
        try add_remote(arena, &found, tools, dashboard, site.address, "");
    }

    for (found.items) |*entry| {
        entry.granted = granted and entry.kind == .cloud and !entry.token;
    }

    std.debug.assert(found.items.len <= entries_max);

    return found.items;
}

/// The local site whose admin is at `address`, as `sites` names it; null for none.
pub fn local_at(init: std.process.Init, address: []const u8) !?Entry {
    const arena = init.arena.allocator();
    const wanted = try credentials.normalize(arena, address) orelse return null;

    for (try locals(init, &.{})) |entry| {
        if (std.mem.eql(u8, entry.address, wanted)) {
            return entry;
        }
    }

    return null;
}

/// The sites the command lists, each folder once.
fn locals(init: std.process.Init, tools: []const credentials.Site) ![]Entry {
    const arena = init.arena.allocator();
    var found: std.ArrayList(Entry) = .empty;

    if (core.Config.load(init.io, arena, init.environ_map)) |config_value| {
        var config = config_value;
        const found_sites = try core.sites.Sites.find(&config);

        sites: for (found_sites.all) |site| {
            // A folder listed on its own and inside a listed folder is one site.
            for (found.items) |entry| {
                if (std.mem.eql(u8, entry.folder, site.folder)) {
                    continue :sites;
                }
            }

            const address = if (site.local.port > 0)
                try core.server.admin_origin(arena, site)
            else
                "";

            try found.append(arena, .{
                .name = site.name,
                .kind = .local,
                .address = address,
                .folder = site.folder,
                .token = address.len > 0 and kept(tools, address),
            });
        }
    } else |err| {
        std.log.warn("the command's sites: {t}", .{err});
    }

    return found.items;
}

/// A site signed in to elsewhere, once; never the dashboard itself, nor a site on this
/// computer the command lists (it is there already, by its folder's name).
fn add_remote(
    arena: std.mem.Allocator,
    found: *std.ArrayList(Entry),
    tools: []const credentials.Site,
    dashboard: []const u8,
    address: []const u8,
    /// As the site's own list names it; "" for the name its address gives.
    name: []const u8,
) !void {
    std.debug.assert(address.len > 0);

    if (std.mem.eql(u8, address, dashboard) or found.items.len >= entries_max) {
        return;
    }

    for (found.items) |entry| {
        if (std.mem.eql(u8, entry.address, address)) {
            return;
        }
    }

    // A local Cloud stack's projects are on `*.localhost` too; they are Cloud's, not this
    // computer's sites.
    if (kind_of(dashboard, address) != .cloud and credentials.on_this_machine(host_of(address))) {
        return;
    }

    try found.append(arena, .{
        .name = if (name.len > 0) name else clone.name_of(address),
        .kind = kind_of(dashboard, address),
        .address = address,
        .token = kept(tools, address),
    });
}

fn kept(tools: []const credentials.Site, address: []const u8) bool {
    for (tools) |site| {
        if (std.mem.eql(u8, site.address, address)) {
            return true;
        }
    }

    return false;
}

/// The Cloud dashboard this computer uses: `$PUBLR_CLOUD`, else Publr Cloud's.
pub fn dashboard_of(init: std.process.Init) []const u8 {
    const given = init.environ_map.get(cloud_login.dashboard_variable) orelse "";

    return if (given.len > 0)
        std.mem.trimEnd(u8, given, "/")
    else
        cloud_login.dashboard_default;
}

/// A Cloud project's admin is under the dashboard's own domain (`cloud.publr.app` serves
/// `shop--admin.publr.app`); every other address is a self-hosted site.
pub fn kind_of(dashboard: []const u8, address: []const u8) Kind {
    const dashboard_host = host_of(dashboard);
    const domain_at = std.mem.indexOfScalar(u8, dashboard_host, '.') orelse return .self_hosted;
    const domain = dashboard_host[domain_at..];
    const host = host_of(address);

    if (domain.len > 1 and std.mem.endsWith(u8, host, domain) and host.len > domain.len) {
        return .cloud;
    }

    return .self_hosted;
}

fn host_of(address: []const u8) []const u8 {
    const scheme_end = if (std.mem.indexOf(u8, address, "://")) |at| at + 3 else 0;
    const rest = address[scheme_end..];
    const host_end = std.mem.indexOfAny(u8, rest, ":/") orelse rest.len;

    return rest[0..host_end];
}

const Project = struct {
    name: []const u8,
    /// The project's admin.
    address: []const u8,
};

/// The account's Cloud projects, when this computer is signed in to Cloud or its AI tools
/// are approved there; none when not or Cloud does not answer.
fn cloud_projects(init: std.process.Init, dashboard: []const u8) []const Project {
    const arena = init.arena.allocator();
    const token = cloud_login.token_for(init, dashboard, cloud_login.token_variable) catch null;
    // Without the account's own sign-in, the AI tools' grant lists the same projects.
    const grant = if (token == null) core.cloud_tools.grant_of(init, dashboard) catch null else null;
    const account = token orelse grant orelse return &.{};
    const reply = remote.post(init.io, arena, .{
        .url = std.fmt.allocPrint(arena, "{s}/api/cloud.spaces", .{dashboard}) catch return &.{},
        .payload = "{}",
        .token = account,
    }) catch return &.{};

    if (reply.status != .ok) {
        return &.{};
    }

    const Listing = struct {
        spaces: []const struct {
            projects: []const struct {
                name: []const u8 = "",
                slug: []const u8 = "",
                address: []const u8 = "",
            } = &.{},
        } = &.{},
    };
    const listing = api.result(Listing, arena, reply.body) catch return &.{};
    const domain_at = std.mem.indexOfScalar(u8, host_of(dashboard), '.') orelse return &.{};
    const domain = host_of(dashboard)[domain_at..];
    var addresses: std.ArrayList(Project) = .empty;

    for (listing.spaces) |space| for (space.projects) |project| {
        if (project.slug.len == 0 or addresses.items.len >= credentials.sites_max) {
            continue;
        }

        const address = admin_of(arena, project.address, project.slug) orelse
            std.fmt.allocPrint(arena, "https://{s}--admin{s}", .{
                project.slug,
                domain,
            }) catch return addresses.items;

        addresses.append(arena, .{
            .name = project.name,
            .address = address,
        }) catch return addresses.items;
    };

    return addresses.items;
}

/// A project's admin from its site's address, scheme and port kept:
/// `http://shop.publr.localhost:8095` is `http://shop--admin.publr.localhost:8095`.
fn admin_of(arena: std.mem.Allocator, site: []const u8, slug: []const u8) ?[]const u8 {
    const scheme_end = (std.mem.indexOf(u8, site, "://") orelse return null) + 3;
    const rest = site[scheme_end..];
    const dot = std.mem.indexOfScalar(u8, rest, '.') orelse return null;

    if (!std.mem.eql(u8, rest[0..dot], slug)) {
        return null;
    }

    return std.fmt.allocPrint(arena, "{s}{s}--admin{s}", .{
        site[0..scheme_end],
        slug,
        std.mem.trimEnd(u8, rest[dot..], "/"),
    }) catch null;
}

test "a project's admin keeps its site's scheme and port" {
    const arena = std.testing.allocator;
    const local = admin_of(arena, "http://shop.publr.localhost:8095", "shop").?;
    defer arena.free(local);

    try std.testing.expectEqualStrings("http://shop--admin.publr.localhost:8095", local);
    try std.testing.expect(admin_of(arena, "https://www.shop.com", "shop") == null);
}

pub const Match = union(enum) {
    one: Entry,
    none,
    many: []const Entry,
};

/// The site `given` names: a name as the person says it (any case), an admin address, or a
/// local site's folder.
pub fn match(arena: std.mem.Allocator, entries: []const Entry, given: []const u8) !Match {
    const wanted = std.mem.trim(u8, given, " ");
    const address = if (wanted.len > 0 and wanted[0] != '/' and
        (std.mem.indexOfScalar(u8, wanted, '.') != null or std.mem.indexOf(u8, wanted, "://") != null))
        try credentials.normalize(arena, wanted)
    else
        null;
    var matches: std.ArrayList(Entry) = .empty;

    for (entries) |entry| {
        const by_name = std.ascii.eqlIgnoreCase(entry.name, wanted);
        const by_address = if (address) |typed|
            entry.address.len > 0 and std.mem.eql(u8, entry.address, typed)
        else
            false;
        const by_folder = entry.folder.len > 0 and
            std.mem.eql(u8, std.mem.trimEnd(u8, wanted, "/"), entry.folder);

        if (by_name or by_address or by_folder) {
            try matches.append(arena, entry);
        }
    }

    return switch (matches.items.len) {
        0 => .none,
        1 => .{
            .one = matches.items[0],
        },
        else => .{
            .many = matches.items,
        },
    };
}

/// "bakery · on this Mac".
pub fn label(arena: std.mem.Allocator, entry: Entry) ![]const u8 {
    return std.fmt.allocPrint(arena, "{s} · {s}", .{ entry.name, entry.kind.words() });
}

/// The sites as a list for the agent, one a line.
pub fn listed(arena: std.mem.Allocator, entries: []const Entry) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);

    if (entries.len == 0) {
        try text.writer.writeAll("No Publr sites on this computer, and none signed in to.");
        return text.written();
    }

    for (entries, 0..) |entry, index| {
        if (index > 0) {
            try text.writer.writeByte('\n');
        }

        try text.writer.print("- {s}", .{try label(arena, entry)});

        if (entry.address.len > 0) {
            try text.writer.print(", {s}", .{entry.address});
        }

        if (entry.folder.len > 0) {
            try text.writer.print(", folder {s}", .{entry.folder});
        }

        if (!entry.token and !entry.granted) {
            try text.writer.writeAll(" (your person approves this computer there first)");
        }
    }

    return text.written();
}

test "Cloud is the dashboard's domain; the rest is self-hosted" {
    const dashboard = "https://cloud.publr.app";

    try std.testing.expectEqual(Kind.cloud, kind_of(dashboard, "https://shop--admin.publr.app"));
    try std.testing.expectEqual(Kind.self_hosted, kind_of(dashboard, "https://admin.example.com"));
    try std.testing.expectEqual(Kind.self_hosted, kind_of(dashboard, "https://publr.app.evil.com"));
    try std.testing.expectEqual(Kind.cloud, kind_of("http://cloud.publr.test:8080", "https://a--admin.publr.test"));
}

test "a name matches in any case; two sites of one name are both returned" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const entries = [_]Entry{
        .{
            .name = "bakery",
            .kind = .local,
            .address = "http://admin.bakery.localhost",
            .folder = "/s/bakery",
        },
        .{
            .name = "shop",
            .kind = .local,
            .folder = "/s/shop",
        },
        .{
            .name = "shop",
            .kind = .cloud,
            .address = "https://shop--admin.publr.app",
        },
    };

    try std.testing.expectEqualStrings("/s/bakery", (try match(arena, &entries, "Bakery")).one.folder);
    try std.testing.expectEqual(@as(usize, 2), (try match(arena, &entries, "shop")).many.len);
    try std.testing.expectEqual(Kind.cloud, (try match(arena, &entries, "shop--admin.publr.app")).one.kind);
    try std.testing.expect(try match(arena, &entries, "nope") == .none);
    try std.testing.expectEqualStrings("shop", (try match(arena, &entries, "/s/shop/")).one.name);
    try std.testing.expectEqualStrings("shop · live on Cloud", try label(arena, entries[2]));
}
