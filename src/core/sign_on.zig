//! Signed-in links. Every local site trusts the command as its issuer (`sign_on configure`):
//! it holds an Ed25519 seed in its own folder (`sign-on.key`) and signs a token, good for a
//! minute and once, for the site's admin. The format is core's (`publr/src/model/sign_on_token.zig`):
//! `<payload>.<signature>`, base64url without padding, JSON claims, Ed25519 over the
//! payload's text.

const std = @import("std");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");
const server = @import("server.zig");
const versions = @import("versions.zig");
const computer = @import("computer.zig");
const project = @import("project.zig");
const agent = @import("agent.zig");

const Ed25519 = std.crypto.sign.Ed25519;
const base64 = std.base64.url_safe_no_pad;
const Config = config_module.Config;
const Site = sites_module.Site;

pub const key_name = "sign-on.key";
const lifetime_ms: i64 = 60 * std.time.ms_per_s;

/// The helpers' ports: one per config, worked out from its folder, so a config's sites only
/// ever reach their own config's helper (a test's config never answers for yours). Above the
/// sites' ports (`sites.first_port` .. `last_port`).
const helper_ports_first: u16 = 9100;
const helper_ports_count: u16 = 900;

/// The port this config's helper listens on.
pub fn helper_port(config: *const Config) u16 {
    std.debug.assert(config.root.len > 0);
    comptime std.debug.assert(helper_ports_first > sites_module.last_port);

    const hash = std.hash.Wyhash.hash(0, config.root);

    return helper_ports_first + @as(u16, @intCast(hash % helper_ports_count));
}

/// The issuer this config's sites trust: its helper's address.
pub fn issuer(config: *const Config) ![]const u8 {
    return std.fmt.allocPrint(config.arena, "http://127.0.0.1:{d}", .{helper_port(config)});
}

/// `site` trusts this config's helper, signing with this config's key, under its own name: set
/// again when it trusts another local helper or another name (a test's config, a copied
/// folder, a site from before helpers had a port per config). An issuer that is not a local
/// helper (a Cloud dashboard) is left alone.
pub fn trust(config: *const Config, site: Site, publr: []const u8) !void {
    std.debug.assert(publr.len > 0);
    std.debug.assert(site.folder.len > 0);

    const text = try project.run(config, publr, site.folder, &.{ "--as-admin", "sign_on", "status" });
    const Status = struct {
        issuer: []const u8 = "",
        audience: []const u8 = "",
    };
    const status = try std.json.parseFromSliceLeaky(Status, config.arena, text, .{
        .ignore_unknown_fields = true,
    });
    const own = try issuer(config);
    const local = status.issuer.len == 0 or std.mem.startsWith(u8, status.issuer, "http://127.0.0.1:");
    const same = std.mem.eql(u8, status.issuer, own) and std.mem.eql(u8, status.audience, site.name);

    if (!local or same) {
        return;
    }

    try configure(config, site, publr);
}

/// `site` set to trust this config's helper and key, under its name.
pub fn configure(config: *const Config, site: Site, publr: []const u8) !void {
    std.debug.assert(publr.len > 0);

    const key = try public_key_hex(config);

    _ = try project.run(config, publr, site.folder, &.{
        "--as-admin",
        "sign_on",
        "configure",
        "--issuer",
        try issuer(config),
        "--public_key",
        &key,
        "--audience",
        site.name,
    });
}

pub fn seed(config: *const Config) ![Ed25519.KeyPair.seed_length]u8 {
    std.debug.assert(config.root.len > 0);

    const key_path = try config.path(&.{key_name});
    var out: [Ed25519.KeyPair.seed_length]u8 = undefined;
    const cwd = std.Io.Dir.cwd();

    if (cwd.readFileAlloc(config.io, key_path, config.arena, .limited(256))) |hex| {
        if (hex.len == out.len * 2) {
            _ = try std.fmt.hexToBytes(&out, hex);
            return out;
        }
    } else |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    }

    config.io.random(&out);

    const hex = std.fmt.bytesToHex(out, .lower);

    try cwd.writeFile(config.io, .{
        .sub_path = key_path,
        .data = &hex,
        .flags = .{
            .permissions = .fromMode(0o600),
        },
    });

    return out;
}

pub fn public_key_hex(config: *const Config) ![Ed25519.PublicKey.encoded_length * 2]u8 {
    const pair = try Ed25519.KeyPair.generateDeterministic(try seed(config));

    return std.fmt.bytesToHex(pair.public_key.toBytes(), .lower);
}

/// How many accounts one `user list` page holds, and how many pages are read at most.
const users_page: u32 = 200;
const users_pages_max: u32 = 64;
const users_bytes_max: u32 = 16 << 20;

/// The way into the running site at `back`: signed in as its first admin, or, before it has
/// any account, the plain address (for the admin, Publr's setup page, where the first admin is
/// made). The admin is asked of the site's own Publr each time and kept in `.publr/local.json`.
pub fn entry(config: *const Config, site: *Site, publr: []const u8, back: []const u8) ![]const u8 {
    std.debug.assert(back.len > 0 and back[0] == '/');
    std.debug.assert(publr.len > 0);

    const admin = try claim(config, site.*, publr, try first_admin(config, site.*, publr));

    // The person's account, made by `publr admin`, is active now (they set its password):
    // the computer's goes, as `claim` does at a sign-in.
    if (admin.len > 0 and !std.ascii.eqlIgnoreCase(admin, computer.email(config.io, config.arena, config.environ))) {
        drop_computer(config, site.*, publr);
    }

    if (!std.mem.eql(u8, admin, site.local.email)) {
        site.local.email = admin;
        try sites_module.save(config, site.*);
    }

    if (admin.len > 0) {
        return link(config, site.*, back);
    }

    if (std.mem.startsWith(u8, back, "/admin")) {
        return std.fmt.allocPrint(config.arena, "{s}/admin", .{try server.admin_origin(config.arena, site.*)});
    }

    return std.fmt.allocPrint(config.arena, "{s}{s}", .{ try server.site_url(config.arena, site.*), back });
}

/// The account `site` signs in as: the one it remembers while that is still an active admin,
/// else the earliest active admin; empty when it has none.
pub fn first_admin(config: *const Config, site: Site, publr: []const u8) ![]const u8 {
    const User = struct {
        email: []const u8,
        roles: []const []const u8 = &.{},
        active: bool = true,
    };
    const Page = struct {
        users: []const User = &.{},
        total: u32 = 0,
    };
    var earliest: []const u8 = "";
    var offset: u32 = 0;
    var pages: u32 = 0;

    while (pages < users_pages_max) : (pages += 1) {
        const limit = try std.fmt.allocPrint(config.arena, "{d}", .{users_page});
        const from = try std.fmt.allocPrint(config.arena, "{d}", .{offset});
        const result = try std.process.run(config.arena, config.io, .{
            .argv = &.{ publr, "--as-admin", "user", "list", "--limit", limit, "--offset", from },
            .cwd = .{
                .path = site.folder,
            },
            .stdout_limit = .limited(users_bytes_max),
        });

        if (!versions.succeeded(result.term)) {
            std.debug.print("publr: could not list {s}'s accounts:\n{s}", .{ site.name, result.stderr });
            return error.PublrFailed;
        }

        const page = try std.json.parseFromSliceLeaky(Page, config.arena, result.stdout, .{
            .ignore_unknown_fields = true,
        });

        for (page.users) |user| {
            if (!user.active or !holds_admin(user.roles)) {
                continue;
            }

            if (site.local.email.len > 0 and std.mem.eql(u8, user.email, site.local.email)) {
                return user.email;
            }

            if (earliest.len == 0) {
                earliest = user.email;
            }
        }

        offset += @intCast(page.users.len);

        if (page.users.len == 0 or offset >= page.total) {
            break;
        }
    }

    return earliest;
}

/// The admin a site signs in as, after the person's own account took over from this
/// computer's: a site made before they signed in to Cloud (in Desktop or `publr cloud login`)
/// or set `config admin` has this computer's account as its admin (`computer.email`); the
/// first sign-in after makes their account its admin, with a password nobody types, and
/// removes the computer's. Any other admin is answered as it is.
pub fn claim(config: *const Config, site: Site, publr: []const u8, admin: []const u8) ![]const u8 {
    std.debug.assert(publr.len > 0);

    if (!std.mem.eql(u8, admin, computer.email(config.io, config.arena, config.environ))) {
        return admin;
    }

    const person = try project.admin_email(config, .{});

    if (person.len == 0 or std.ascii.eqlIgnoreCase(person, admin)) {
        return admin;
    }

    const name = if (config.admin_name.len > 0)
        config.admin_name
    else
        person[0 .. std.mem.indexOfScalar(u8, person, '@') orelse person.len];
    const made = try std.process.run(config.arena, config.io, .{
        .argv = &.{ publr, "--as-admin", "user", "create", "--email", person, "--display_name", name, "--roles", "admin" },
        .cwd = .{
            .path = site.folder,
        },
    });

    if (!versions.succeeded(made.term)) {
        std.debug.print("publr: {s} could not take {s} as its admin:\n{s}", .{ site.name, person, made.stderr });
        return admin;
    }

    drop_computer(config, site, publr);

    return person;
}

/// Removes this computer's account (`computer.email`) from the site, once the person's own
/// account is its active admin; a site that refuses, or has none, keeps what it has. The
/// agent's device goes with the account, so it is forgotten: the agent's next command makes
/// a new one with the person's account.
pub fn drop_computer(config: *const Config, site: Site, publr: []const u8) void {
    std.debug.assert(publr.len > 0);

    const result = std.process.run(config.arena, config.io, .{
        .argv = &.{ publr, "--as-admin", "user", "delete", "--user", computer.email(config.io, config.arena, config.environ) },
        .cwd = .{
            .path = site.folder,
        },
    }) catch return;

    if (versions.succeeded(result.term)) {
        agent.forget_device(config.io, site.folder);
    }
}

fn holds_admin(roles: []const []const u8) bool {
    for (roles) |role| {
        if (std.mem.eql(u8, role, "admin")) {
            return true;
        }
    }

    return false;
}

/// `http://admin.<name>.localhost/auth/sign-on?token=…&return=<path>`: opened, it signs the
/// admin in and lands on `path` (a page of the site opens on the site's host, toolbar shown).
pub fn link(config: *const Config, site: Site, back: []const u8) ![]const u8 {
    std.debug.assert(back.len > 0 and back[0] == '/');
    std.debug.assert(site.local.email.len > 0);

    const now = std.Io.Clock.real.now(config.io);
    const now_ms: i64 = @intCast(@divTrunc(now.nanoseconds, std.time.ns_per_ms));
    var nonce: [16]u8 = undefined;

    config.io.random(&nonce);

    const claims = .{
        .aud = site.name,
        .sub = site.local.email,
        .exp = now_ms + lifetime_ms,
        .jti = &std.fmt.bytesToHex(nonce, .lower),
    };
    const json = try std.json.Stringify.valueAlloc(config.arena, claims, .{});
    const payload = try encode(config.arena, json);
    const pair = try Ed25519.KeyPair.generateDeterministic(try seed(config));
    const signature = try pair.sign(payload, null);
    const signed = try encode(config.arena, &signature.toBytes());
    const admin_address = try server.admin_origin(config.arena, site);
    const query = try percent(config.arena, back);

    return std.fmt.allocPrint(config.arena, "{s}/auth/sign-on?token={s}.{s}&return={s}", .{
        admin_address,
        payload,
        signed,
        query,
    });
}

fn encode(arena: std.mem.Allocator, bytes: []const u8) ![]const u8 {
    std.debug.assert(bytes.len > 0);

    const out = try arena.alloc(u8, base64.Encoder.calcSize(bytes.len));

    return base64.Encoder.encode(out, bytes);
}

fn percent(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    std.debug.assert(text.len > 0);

    var out: std.Io.Writer.Allocating = .init(arena);

    try std.Uri.Component.percentEncode(&out.writer, text, unreserved);

    return out.written();
}

fn unreserved(char: u8) bool {
    return std.ascii.isAlphanumeric(char) or char == '-' or char == '.' or char == '_' or
        char == '~' or char == '/';
}
