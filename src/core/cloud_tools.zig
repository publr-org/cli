//! The AI tools on this computer on Publr Cloud: one approval for the account. The person
//! approves "AI tools on <computer>" once, on the dashboard's approve page (client
//! `publr-tools`, apart from this computer's own account sign-in, so tools never act as the
//! person); the dashboard keeps it as the account's grant and lists it in account settings
//! with Revoke. Its token is kept with the tools' own (`.tools`), under the dashboard's
//! address. When a tool needs a project, the grant is exchanged for that project's device:
//! the dashboard signs a one-use sign-on token the project trusts (`cloud.tools_sign_on`),
//! and the project redeems it (`device.redeem`), as MCP on the dashboard gets one. Projects
//! made later join the same way.
const std = @import("std");
const api = @import("publr_api");
const credentials = @import("credentials.zig");
const cloud_login = @import("cloud_login.zig");
const login = @import("login.zig");
const remote = @import("remote.zig");
const computer = @import("computer.zig");

pub const client_id = "publr-tools";
/// The grant's scope as kept here: what tells it from the account's own token.
pub const scope = "tools";
const name_len_max: u32 = 80;

/// The grant's token for `dashboard`, when the person approved it on this computer.
pub fn grant_of(init: std.process.Init, dashboard: []const u8) !?[]const u8 {
    const kept = try credentials.find_of(init, .tools, dashboard) orelse return null;

    return if (std.mem.eql(u8, kept.scope, scope)) kept.token else null;
}

/// The approve page opened in the browser, waited on, and the grant kept. Run by
/// `publr setup cloud`, which `publr mcp` starts on its own the first time a tool needs a
/// Cloud project.
pub fn approve(init: std.process.Init, out: *std.Io.Writer, dashboard: []const u8) !void {
    std.debug.assert(dashboard.len > 0);

    const arena = init.arena.allocator();
    const name = try name_of(init.io, arena);
    const component: std.Uri.Component = .{
        .raw = name,
    };
    const more = try std.fmt.allocPrint(arena, "&scope={s}&name={f}", .{
        scope,
        std.fmt.alt(component, .formatEscaped),
    });
    const token = try cloud_login.signed_in_as(init, arena, out, dashboard, .{
        .id = client_id,
        .more = more,
        .done = "AI tools on this computer now work on your Cloud projects",
    });

    try credentials.put_of(init, .tools, .{
        .address = dashboard,
        .token = token,
        .scope = scope,
    });
}

pub const Exchanged = union(enum) {
    /// The project's device token, kept for `address`.
    token: []const u8,
    /// No grant on this computer yet: the person approves it first.
    no_grant,
    /// The grant was revoked, or the person may not work on that project.
    refused,
};

/// Whose device on the project: each AI tool its own.
pub const Device = struct {
    /// `claude`, `codex`; "" for a tool not known by name.
    tool: []const u8,
    /// "Claude Code on <computer>".
    name: []const u8,
};

/// The grant exchanged for `device` on the Cloud project at `address` (its admin's), kept
/// for it and the tool in `.tools`.
pub fn exchange(
    init: std.process.Init,
    dashboard: []const u8,
    address: []const u8,
    slug: []const u8,
    device: Device,
) !Exchanged {
    std.debug.assert(address.len > 0);
    std.debug.assert(slug.len > 0);
    std.debug.assert(device.name.len > 0);

    const arena = init.arena.allocator();
    const grant = try grant_of(init, dashboard) orelse return .no_grant;
    const reply = try remote.post(init.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}/api/cloud.tools_sign_on", .{dashboard}),
        .payload = try std.json.Stringify.valueAlloc(arena, .{
            .project = slug,
            .name = device.name,
        }, .{}),
        .token = grant,
    });

    // Cloud answers a token it no longer knows, or a grant revoked, as not allowed: the
    // grant is gone either way, and the person approves again. A project they may not work
    // on is not found instead.
    if (reply.status == .unauthorized or reply.status == .forbidden) {
        _ = try credentials.remove_of(init, .tools, dashboard);
        return .no_grant;
    }

    if (reply.status != .ok) {
        return .refused;
    }

    const SignOn = struct {
        token: []const u8,
        address: []const u8 = "",
        name: []const u8 = "",
        scope: []const u8 = "write",
    };
    const sign_on = try api.result(SignOn, arena, reply.body);
    const body = try std.json.Stringify.valueAlloc(arena, .{
        .token = sign_on.token,
        .name = if (sign_on.name.len > 0) sign_on.name else device.name,
        .scope = sign_on.scope,
    }, .{});
    const Redeemed = struct {
        token: []const u8,
    };
    const redeemed = try login.call(init, Redeemed, address, "/api/device.redeem", body, null);

    try credentials.put_of(init, .tools, .{
        .address = address,
        .token = redeemed.token,
        .scope = sign_on.scope,
        .tool = device.tool,
    });

    return .{
        .token = redeemed.token,
    };
}

/// "AI tools on <computer>".
pub fn name_of(io: std.Io, arena: std.mem.Allocator) ![]const u8 {
    const name = try std.fmt.allocPrint(arena, "AI tools on {s}", .{computer.name(io, arena)});

    return name[0..@min(name.len, name_len_max)];
}

/// A Cloud project's slug from its admin's address: `shop--admin.publr.app` is `shop`.
pub fn slug_of(address: []const u8) []const u8 {
    const scheme_end = if (std.mem.indexOf(u8, address, "://")) |at| at + 3 else 0;
    const rest = address[scheme_end..];
    const first = rest[0 .. std.mem.indexOfAny(u8, rest, ".:/") orelse rest.len];

    return first[0 .. std.mem.indexOf(u8, first, "--") orelse first.len];
}

test "a project's slug is its admin's first name" {
    try std.testing.expectEqualStrings("shop", slug_of("https://shop--admin.publr.app"));
    try std.testing.expectEqualStrings("a-b", slug_of("https://a-b--admin.publr.test:8443"));
}
