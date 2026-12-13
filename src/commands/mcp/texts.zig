//! What `publr mcp` tells the agent when it cannot reach the site yet: each says what to ask
//! the person or what to do next.
const std = @import("std");
const credentials = @import("../../core.zig").credentials;

pub const env_here = "This site is on this computer: build a branch's plugin in the branch's " ++
    "folder (`publr branch locate --name <name>` gives it), with `publr plugin build " ++
    "--name <plugin>` there.";

pub const is_a_site = "This folder is a Publr site itself: it works on itself, and is never " ++
    "linked to another.";

pub fn not_linked(init: std.process.Init, start: []const u8) ![]const u8 {
    std.debug.assert(start.len > 0);

    const arena = init.arena.allocator();

    if (!linkable(init, start)) {
        return no_project(arena, start);
    }

    const sites = try credentials.load(init);
    var text: std.Io.Writer.Allocating = .init(arena);

    try text.writer.print("This folder ({s}) is not linked to a Publr site yet. Ask your " ++
        "person which site it is for, then call `link` with its admin address.", .{start});

    if (sites.len == 0) {
        try text.writer.writeAll(" They find it on their site's Settings › Devices.");
    } else {
        try text.writer.writeAll("\n\nSites this computer is signed in to:");

        for (sites) |site| {
            try text.writer.print("\n- {s}", .{site.address});
        }
    }

    std.debug.assert(text.written().len > 0);

    return text.written();
}

/// A folder may be linked unless it is the home folder or the root: a link there would
/// reach every folder under it.
pub fn linkable(init: std.process.Init, start: []const u8) bool {
    std.debug.assert(start.len > 0);

    const trimmed = std.mem.trimEnd(u8, start, "/");
    const home = std.mem.trimEnd(u8, init.environ_map.get("HOME") orelse "", "/");

    return trimmed.len > 0 and !std.mem.eql(u8, trimmed, home);
}

pub fn no_project(arena: std.mem.Allocator, start: []const u8) ![]const u8 {
    std.debug.assert(start.len > 0);

    return std.fmt.allocPrint(arena, "No project folder is open (this runs in {s}). Name " ++
        "the site in each call with `site` (`sites` lists them), or ask your person to open " ++
        "their project's folder in this tool.", .{start});
}

/// A session in a site's folder asked to work on another site.
pub fn folder_decides(arena: std.mem.Allocator, label: []const u8, given: []const u8) ![]const u8 {
    std.debug.assert(label.len > 0);

    return std.fmt.allocPrint(arena, "This session works on {s}, the site its folder is, " ++
        "and cannot be pointed at \"{s}\". To work on that site, your person opens its " ++
        "folder in a new session, or one outside any site's folder.", .{ label, given });
}

/// A call outside a site's folder that names no site.
pub fn name_a_site(init: std.process.Init, start: []const u8, listed: []const u8) ![]const u8 {
    std.debug.assert(start.len > 0);

    const arena = init.arena.allocator();
    const link_hint = if (linkable(init, start))
        " Or, when this folder is for one site, `link` it to that site."
    else
        "";

    return std.fmt.allocPrint(arena, "This session is outside any site's folder ({s}), so " ++
        "each call names its site with `site`. Ask your person which one if they have not " ++
        "said.{s}\n\n{s}", .{ start, link_hint, listed });
}

pub fn no_such_site(arena: std.mem.Allocator, given: []const u8, listed: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "No site is named \"{s}\". The sites:\n\n{s}", .{
        given,
        listed,
    });
}

pub fn many_sites(arena: std.mem.Allocator, given: []const u8, listed: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "More than one site is named \"{s}\": ask your " ++
        "person which, and name it by its address (or, on this computer, its folder).\n\n{s}", .{ given, listed });
}

pub fn build_in_folder(arena: std.mem.Allocator, start: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "Plugins are built from a folder: this session is " ++
        "outside any site's folder ({s}). Ask your person to open the site's folder, or a " ++
        "folder linked to it, in this tool.", .{start});
}

pub fn linked_already(arena: std.mem.Allocator, folder: []const u8, address: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "This folder ({s}) works on {s}, and a session never " ++
        "points it at another site. To work elsewhere, your person opens another folder; to " ++
        "change what this folder works on, they remove {s}/.publr/site.", .{ folder, address, folder });
}

pub fn stopped(arena: std.mem.Allocator, folder: []const u8) ![]const u8 {
    std.debug.assert(folder.len > 0);

    return std.fmt.allocPrint(arena, "This folder is the Publr site in {s}, and nothing " ++
        "serves it, nor could it be started. Start it with `publr start` in that folder, " ++
        "then ask again.", .{folder});
}

pub fn copy(arena: std.mem.Allocator, folder: []const u8, project: []const u8) ![]const u8 {
    std.debug.assert(folder.len > 0);
    std.debug.assert(project.len > 0);

    return std.fmt.allocPrint(arena, "The open folder ({s}) is a copy of the Publr Cloud " ++
        "project {s}, brought down to this computer. This server works on that project " ++
        "itself, never on the copy: its files and publr commands run in it change only the " ++
        "copy, which no one sees. Do every change through the `run` tool, in a branch, " ++
        "as `setup` and `guide` say, and end with the branch's merge link.", .{ folder, project });
}

pub fn bad_link(arena: std.mem.Allocator, address: []const u8) ![]const u8 {
    std.debug.assert(address.len <= 64 << 10);

    return std.fmt.allocPrint(arena, "\"{s}\" is not an address this computer can sign in " ++
        "to. A site's admin address looks like https://shop--admin.publr.app.", .{address});
}

pub fn waiting(arena: std.mem.Allocator, approve: []const u8) ![]const u8 {
    std.debug.assert(approve.len > 0);

    return std.fmt.allocPrint(arena, "Your person approves this computer for the site in " ++
        "the browser that opened ({s}), and chooses what it may do. Tell them, and ask " ++
        "again once they have.", .{approve});
}

pub fn refused(arena: std.mem.Allocator, state: []const u8) ![]const u8 {
    std.debug.assert(state.len > 0);

    return std.fmt.allocPrint(arena, "The sign-in was {s}. Ask again to start over.", .{state});
}

test "the texts name what to do" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const waiting_text = try waiting(arena, "https://shop--admin.publr.app/admin/approve/x");

    try std.testing.expect(std.mem.indexOf(u8, waiting_text, "/admin/approve/x") != null);
    try std.testing.expect(std.mem.indexOf(u8, try stopped(arena, "/s"), "publr start") != null);
    try std.testing.expect(std.mem.indexOf(u8, try refused(arena, "denied"), "denied") != null);
}
