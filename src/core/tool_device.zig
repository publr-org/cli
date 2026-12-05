//! An AI tool signed in on a project made on this computer, as it is made: its person just
//! made the project here and handed it to the tool, so there is nothing for them to approve
//! again. The command offers a device as the project's first admin (`device offer`), claims
//! it under the tool's name ("Claude Code on <computer>", as `publr mcp` names a device it
//! signs in), and keeps its token where `publr mcp` finds it for the project's admin
//! address. A project with no admin yet (its setup page makes one) has no one to offer it:
//! the tool asks the person in the browser, as for any other site.

const std = @import("std");
const Config = @import("config.zig").Config;
const Site = @import("sites.zig").Site;
const credentials = @import("credentials.zig");
const project = @import("project.zig");
const server = @import("server.zig");

/// What the tool may do: everything, on its person's own project on this computer.
const scope = "publish";
/// A device's name, at most, as Publr takes it.
const name_len_max: u32 = 80;

/// `tool` ("Claude Code") signed in on `site`, which runs `publr`, for `admin`, its first
/// admin. False, and nothing kept, when the project has no admin to offer it.
pub fn approve(config: *const Config, site: Site, publr: []const u8, admin: []const u8, tool: []const u8) !bool {
    std.debug.assert(publr.len > 0);
    std.debug.assert(tool.len > 0);

    if (admin.len == 0) {
        return false;
    }

    const Offered = struct {
        code: []const u8,
    };
    const Claimed = struct {
        token: []const u8,
        scope: []const u8 = scope,
    };
    const offered_text = try project.run(config, publr, site.folder, &.{
        "--as", admin, "device", "offer", "--scope", scope,
    });
    const offered = try std.json.parseFromSliceLeaky(Offered, config.arena, offered_text, .{
        .ignore_unknown_fields = true,
    });
    const claimed_text = try project.run(config, publr, site.folder, &.{
        "device", "claim", "--device_code", offered.code, "--name", try name_of(config.arena, tool),
    });
    const claimed = try std.json.parseFromSliceLeaky(Claimed, config.arena, claimed_text, .{
        .ignore_unknown_fields = true,
    });
    const origin = try server.admin_origin(config.arena, site);
    const address = try credentials.normalize(config.arena, origin) orelse return error.BadAddress;

    try credentials.put_at(.{
        .io = config.io,
        .arena = config.arena,
        .environ = config.environ,
    }, .tools, .{
        .address = address,
        .token = claimed.token,
        .email = admin,
        .scope = claimed.scope,
    });

    return true;
}

/// "<tool> on <computer>".
fn name_of(arena: std.mem.Allocator, tool: []const u8) ![]const u8 {
    std.debug.assert(tool.len > 0);

    var buffer: [std.posix.HOST_NAME_MAX]u8 = undefined;
    const host = std.posix.gethostname(&buffer) catch "this computer";
    const computer = host[0..@min(host.len, 48)];
    const name = try std.fmt.allocPrint(arena, "{s} on {s}", .{ tool, computer });

    return name[0..@min(name.len, name_len_max)];
}
