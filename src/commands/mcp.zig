//! `publr mcp`: Publr for an agent's tool on this computer, added once for every project. An
//! MCP server over standard input and output that passes each message, as it came, to the
//! site the tool's folder works on (`mcp_local/folder.zig`), signed in as this computer
//! (`mcp_local/sign_in.zig`), and the site's answer back. The tools are the site's, so one
//! `publr` serves sites on any release; only `link` is this program's own, and the `run` of
//! `plugin build` and `plugin sdk`, which build here as `publr` does.
const std = @import("std");
const core = @import("../core.zig");
const clone = @import("clone.zig");
const directory = @import("mcp/directory.zig");
const folder_module = @import("mcp/folder.zig");
const sign_in_module = @import("mcp/sign_in.zig");
const texts = @import("mcp/texts.zig");
const plugin_build = @import("plugin_build.zig");
const plugin_module = @import("plugin_module.zig");

const credentials = core.credentials;
const remote = core.remote;
const version = @import("../main.zig").version;

/// What a site's `/mcp` speaks, as Publr's `mcp.zig` says it.
const mcp = struct {
    const route = "/mcp";
    const protocol_version = "2025-06-18";
    const args_max: u32 = 64;
    const body_bytes_max: u32 = 1 << 20;
    const instructions =
        \\This server is one Publr site, the one its person approved. Call `setup` first: it says
        \\what this device may do and how to work. If the site is on this computer, you edit its
        \\files with your own tools and run the publr CLI in its folder. Otherwise run publr
        \\commands with the `run` tool, as words: ["record", "list", "--type", "post"]. Read
        \\`guide` before building anything. Whenever you work in a branch, end your reply to your
        \\person with its merge link, the `merge` address that making it answered.
    ;
    const run_schema =
        \\{"type":"object","properties":{"args":{"type":"array","items":{"type":"string"},
        \\"description":"The command's words, as after `publr`: [\"record\", \"list\"]"}},
        \\"required":["args"]}
    ;
};

const Value = std.json.Value;
const message_bytes_max: u32 = mcp.body_bytes_max;
/// A tool talks to one process for as long as its window is open: no end but its own.
const messages_max: u64 = std.math.maxInt(u64);

const usage =
    \\usage: publr mcp [--folder <path>] [--tool <tool>]
    \\
    \\An MCP server over standard input and output, for an agent's tool on this computer. It
    \\works on the site the folder names in .publr/site, or the site the folder is, and passes
    \\every message there. Without --folder, the folder the tool starts it in. --tool names
    \\the tool (claude, codex, cursor, vscode, gemini, antigravity), as `publr setup` writes
    \\it: each tool works as its own device; without it, the name the tool gives when it
    \\connects.
    \\
;

const instructions = mcp.instructions ++
    \\
    \\
    \\This server works on the Publr site the open folder is: a site's own folder, or a
    \\folder linked to one. A session in such a folder works on that site only. Outside one,
    \\every call names its site with `site` (`sites` lists your person's sites: on this
    \\computer, self-hosted and on Publr Cloud); a call naming none, or a name two sites
    \\share, is refused with the sites to choose from. Every answer starts with the site and
    \\where it is ("bakery · on this Mac"): say it to your person. When a tool answers that
    \\the folder is not linked yet, ask your person which site it is for, then call `link`
    \\with its name or address.
    \\
    \\Plugins are built on this computer: `run` with ["plugin", "build", "--name", "<name>"]
    \\builds plugins/<name> in the open folder and installs it on the site (put "--env" and a
    \\branch's name first to install it there); ["plugin", "build", "--help"] says more.
    \\["plugin", "module", "--name", "<name>", "--out", "<file>"] writes a plugin's module from the
    \\site into the open folder, for a build to take with "--with".
;

const link_tool = "{\"name\":\"link\",\"description\":\"Link the open folder to a " ++
    "Publr site, once, when your person names it: every tool here then works on that " ++
    "site.\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"address\":" ++
    "{\"type\":\"string\",\"description\":\"The site's name, as `sites` lists it " ++
    "(bakery), or its admin address: https://shop--admin.publr.app\"}},\"required\":" ++
    "[\"address\"]}}";
const sites_tool = "{\"name\":\"sites\",\"description\":\"Your person's Publr sites: " ++
    "on this computer, self-hosted and on Publr Cloud, each with where it is and whether " ++
    "this computer may work there without asking them.\",\"inputSchema\":" ++
    "{\"type\":\"object\",\"properties\":{}}}";
/// Added to every tool's input: the site a call works on, outside a site's folder.
const site_property = "{\"type\":\"string\",\"description\":\"The site this works on, " ++
    "by its name as `sites` lists it. Needed outside a site's folder; in one, only that " ++
    "site.\"}";
const no_input = "{\"type\":\"object\",\"properties\":{}}";

/// What the tools are before the site can be asked (not linked, or not signed in yet): the
/// site's three by name, so a tool that never asks again still has them, and `link`.
const stand_ins = "{\"tools\":[{\"name\":\"setup\",\"description\":\"How to work " ++
    "on this site. Call it first.\",\"inputSchema\":" ++ no_input ++ "},{\"name\":" ++
    "\"guide\",\"description\":\"How to build on Publr: read it before anything " ++
    "else.\",\"inputSchema\":" ++ no_input ++ "},{\"name\":\"run\",\"description\":" ++
    "\"Run a publr command on the site, as its words without `publr`.\",\"inputSchema\":" ++
    mcp.run_schema ++ "}," ++ link_tool ++ "," ++ sites_tool ++ "]}";

const Local = struct {
    /// The folder the tool started this in.
    start: []const u8,
    sign_in: sign_in_module.SignIn,
    /// The Cloud approval was opened for the person once already.
    cloud_asked: bool = false,
    out: *std.Io.Writer,
    /// The tool's messages: read here too while the site asks its person something.
    in: *std.Io.Reader,
};

const Site = struct {
    address: []const u8,
    token: []const u8,
    /// "bakery · on this Mac": every answer starts with it.
    label: []const u8,
};

/// The site a call works on, before signing in: its admin address and label.
const Place = struct {
    address: []const u8,
    label: []const u8,
    kind: directory.Kind,
};

/// The site to send to, or what to answer instead.
const Reach = union(enum) {
    site: Site,
    says: []const u8,
};

pub fn run(init: std.process.Init, args: []const []const u8) !u8 {
    std.debug.assert(message_bytes_max > 0);

    const keep = init.arena.allocator();
    const flags = flags_of(args) orelse {
        std.debug.print("{s}", .{usage});
        return 2;
    };
    const named = flags.folder orelse init.environ_map.get("CLAUDE_PROJECT_DIR");
    const line_buffer = try init.gpa.alloc(u8, message_bytes_max);
    defer init.gpa.free(line_buffer);

    var output_buffer: [64 << 10]u8 = undefined;
    var stdin = std.Io.File.stdin().readerStreaming(init.io, line_buffer);
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &output_buffer);
    var message_arena = std.heap.ArenaAllocator.init(init.gpa);
    defer message_arena.deinit();

    var local: Local = .{
        .start = try folder_module.start_folder(init.io, keep, named),
        .sign_in = .{
            .keep = keep,
            .tool = flags.tool,
        },
        .out = &stdout.interface,
        .in = &stdin.interface,
    };
    var count: u64 = 0;

    while (count < messages_max) : (count += 1) {
        const line = stdin.interface.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => {
                _ = try stdin.interface.discardDelimiterInclusive('\n');
                try reply_error(local.out, .null, -32600, "Message too large");
                try local.out.flush();
                continue;
            },
            else => return err,
        } orelse return 0;

        _ = message_arena.reset(.retain_capacity);

        var scoped = init;
        scoped.arena = &message_arena;

        try answer(&local, scoped, line);
        try local.out.flush();
    }

    return 0;
}

const Flags = struct {
    /// `--folder <path>`; null without it.
    folder: ?[]const u8 = null,
    /// `--tool <tool>`; "" without it.
    tool: []const u8 = "",
};

/// `--folder <path>` and `--tool <tool>`, each at most once, in any order; null for bad words.
fn flags_of(args: []const []const u8) ?Flags {
    std.debug.assert(args.len <= mcp.args_max);

    var flags: Flags = .{};
    var index: usize = 0;

    while (index < args.len) : (index += 2) {
        if (index + 1 >= args.len) {
            return null;
        }

        const value = args[index + 1];

        if (std.mem.eql(u8, args[index], "--folder") and flags.folder == null) {
            flags.folder = value;
        } else if (std.mem.eql(u8, args[index], "--tool") and flags.tool.len == 0) {
            if (!core.tool_device.valid_tool(value)) {
                return null;
            }

            flags.tool = value;
        } else {
            return null;
        }
    }

    return flags;
}

fn answer(local: *Local, init: std.process.Init, line: []const u8) !void {
    std.debug.assert(line.len <= message_bytes_max);

    const arena = init.arena.allocator();
    const text = std.mem.trim(u8, line, " \r\t");

    if (text.len == 0) {
        return;
    }

    const message = std.json.parseFromSliceLeaky(Value, arena, text, .{}) catch {
        return reply_error(local.out, .null, -32700, "Parse error");
    };

    if (message != .object) {
        return reply_error(local.out, .null, -32600, "Invalid request");
    }

    const method = string_of(message, "method") orelse "";
    // A notification, or an answer to a request this never makes.
    const id = message.object.get("id") orelse return;

    if (method.len == 0) {
        return;
    }

    dispatch(local, init, .{
        .id = id,
        .message = message,
        .text = text,
    }, method) catch |err| {
        // A site that cannot be reached, or a file that cannot be written: the agent hears
        // why, and this keeps serving.
        const said = try std.fmt.allocPrint(arena, "publr: {t}", .{err});

        try text_result(local.out, id, said, true);
    };
}

fn dispatch(local: *Local, init: std.process.Init, asked: Asked, method: []const u8) !void {
    std.debug.assert(asked.message == .object);
    std.debug.assert(method.len > 0);

    if (eql(method, "initialize")) {
        return initialize(local, init, asked.id, asked.message);
    }

    if (eql(method, "ping")) {
        return write_result(local.out, asked.id, struct {}{});
    }

    if (eql(method, "tools/list")) {
        return list(local, init, asked.id, asked.text);
    }

    if (eql(method, "tools/call")) {
        return call(local, init, asked);
    }

    return reply_error(local.out, asked.id, -32601, "Method not found");
}

fn initialize(local: *Local, init: std.process.Init, id: Value, message: Value) !void {
    std.debug.assert(message == .object);

    const params = message.object.get("params") orelse Value.null;
    const client = if (params == .object) params.object.get("clientInfo") else null;
    const client_name = if (client) |info| (if (info == .object)
        string_of(info, "name") orelse ""
    else
        "") else "";

    if (local.sign_in.tool.len == 0) {
        local.sign_in.tool = core.tool_device.of_client(client_name) orelse "";
    }

    if (local.sign_in.name.len == 0) {
        local.sign_in.name = if (local.sign_in.tool.len > 0)
            try core.tool_device.name_of(init.io, local.sign_in.keep, local.sign_in.tool)
        else
            try sign_in_module.device_name(init.io, local.sign_in.keep, client_name);
    }

    std.debug.assert(local.sign_in.name.len > 0);

    try write_result(local.out, id, .{
        .protocolVersion = mcp.protocol_version,
        .capabilities = .{
            .tools = .{
                .listChanged = true,
            },
        },
        .serverInfo = .{
            .name = "publr",
            .version = version,
        },
        .instructions = try instructions_for(init, local.start),
    });
}

/// The instructions, and in a copy of a Cloud project, what the copy is: its files look like
/// the project's, and an agent editing them changes nothing anyone sees.
fn instructions_for(init: std.process.Init, start: []const u8) ![]const u8 {
    std.debug.assert(start.len > 0);

    const arena = init.arena.allocator();
    const found = folder_module.find(init.io, arena, start) catch return instructions;

    if (found != .copy) {
        return instructions;
    }

    return std.fmt.allocPrint(arena, "{s}\n\n{s}", .{
        instructions,
        try texts.copy(arena, found.copy.folder, found.copy.address),
    });
}

/// The site's tools, `link` and `sites`; the stand-ins while the site cannot be asked, or
/// outside a site's folder, where there is no one site to ask. Every tool takes `site`.
fn list(local: *Local, init: std.process.Init, id: Value, text: []const u8) !void {
    std.debug.assert(text.len > 0);

    const arena = init.arena.allocator();
    const in_folder = try folder_module.find(init.io, arena, local.start) != .none;
    const reached: Reach = if (in_folder) try reach(local, init, false, null) else .{
        .says = "",
    };

    if (reached == .site) {
        if (forward(init, reached.site, text)) |reply| {
            const tools = tools_of(arena, reply);

            if (tools) |found| {
                try found.array.append(try std.json.parseFromSliceLeaky(Value, arena, link_tool, .{}));
                try found.array.append(try std.json.parseFromSliceLeaky(Value, arena, sites_tool, .{}));
                try with_site(arena, found.array);
                return write_json(local.out, found.message);
            }
        } else |err| {
            std.log.warn("{s}: {t}", .{ reached.site.address, err });
        }
    }

    const fallback = try std.json.parseFromSliceLeaky(Value, arena, stand_ins, .{});

    try with_site(arena, &fallback.object.getPtr("tools").?.array);
    try write_result(local.out, id, fallback);
}

/// `site` added to every tool's input but `link` and `sites`, which take none.
fn with_site(arena: std.mem.Allocator, tools: *std.json.Array) !void {
    const property = try std.json.parseFromSliceLeaky(Value, arena, site_property, .{});

    for (tools.items) |*tool| {
        if (tool.* != .object) {
            continue;
        }

        const name = string_of(tool.*, "name") orelse continue;

        if (eql(name, "link") or eql(name, "sites")) {
            continue;
        }

        const schema = tool.object.getPtr("inputSchema") orelse continue;

        if (schema.* != .object) {
            continue;
        }

        const properties = schema.object.getPtr("properties") orelse {
            var fresh: std.json.ObjectMap = .empty;

            try fresh.put(arena, "site", property);
            try schema.object.put(arena, "properties", .{
                .object = fresh,
            });
            continue;
        };

        if (properties.* == .object) {
            try properties.object.put(arena, "site", property);
        }
    }
}

const Tools = struct {
    message: Value,
    array: *std.json.Array,
};

/// The site's answer to `tools/list`, and its list to add to; null when it is not one.
fn tools_of(arena: std.mem.Allocator, reply: remote.Reply) ?Tools {
    std.debug.assert(reply.body.len <= 64 << 20);

    if (reply.status != .ok) {
        return null;
    }

    const message = std.json.parseFromSliceLeaky(Value, arena, reply.body, .{}) catch {
        return null;
    };
    const result = if (message == .object) message.object.getPtr("result") else null;
    const holder = result orelse return null;
    const tools = if (holder.* == .object) holder.object.getPtr("tools") else null;
    const array = tools orelse return null;

    if (array.* != .array) {
        return null;
    }

    return .{
        .message = message,
        .array = &array.array,
    };
}

const Asked = struct {
    id: Value,
    message: Value,
    text: []const u8,
};

fn call(local: *Local, init: std.process.Init, asked: Asked) !void {
    std.debug.assert(asked.message == .object);

    const arena = init.arena.allocator();
    const params = asked.message.object.get("params") orelse {
        return reply_error(local.out, asked.id, -32602, "No params");
    };
    const tool = if (params == .object) string_of(params, "name") orelse "" else "";

    if (eql(tool, "link")) {
        return link(local, init, asked.id, params);
    }

    if (eql(tool, "sites")) {
        const listed = try directory.listed(arena, try directory.all(init, local.sign_in.tool));

        return text_result(local.out, asked.id, listed, false);
    }

    const named, const text_sent = try site_argument(arena, asked);
    var sent = asked;

    sent.text = text_sent;

    if (eql(tool, "run")) {
        if (try built_here(arena, params)) |words| {
            return build_here(local, init, asked.id, words, named);
        }
    }

    const site = switch (try reach(local, init, true, named)) {
        .site => |found| found,
        .says => |text| return text_result(local.out, asked.id, text, true),
    };
    if (eql(tool, "approve")) {
        return approve_on_site(local, init, sent, site);
    }

    const reply = forward(init, site, sent.text) catch |err| {
        const text = try std.fmt.allocPrint(arena, "{s}\n\nCould not reach {s}: {t}", .{
            site.label,
            site.address,
            err,
        });

        return text_result(local.out, asked.id, text, true);
    };

    if (reply.status == .unauthorized) {
        const place = credentials.place_of(init);

        if (!try credentials.remove_tool_at(place, site.address, local.sign_in.tool)) {
            _ = try credentials.remove_tool_at(place, site.address, "");
        }

        const text = try std.fmt.allocPrint(arena, "{s}\n\nThis computer's sign-in to {s} was " ++
            "revoked or has expired. Ask again: your person approves it anew.", .{
            site.label,
            site.address,
        });

        return text_result(local.out, asked.id, text, true);
    }

    if (reply.status != .ok) {
        const text = try std.fmt.allocPrint(arena, "{s}\n\n{s} answered {d}", .{
            site.label,
            site.address,
            @backingInt(reply.status),
        });

        return text_result(local.out, asked.id, text, true);
    }

    try local.out.writeAll(try labelled_reply(arena, reply.body, site.label));
    try local.out.writeByte('\n');
}

const Approving = struct {
    local: *Local,
    init: std.process.Init,
    site: Site,
};

/// `approve`: the site asks the person in this terminal. Its question goes to the tool as
/// it comes; the tool's reply goes back to the site; then the site's answer to the call.
fn approve_on_site(local: *Local, init: std.process.Init, asked: Asked, site: Site) !void {
    std.debug.assert(asked.text.len > 0);
    std.debug.assert(site.token.len > 0);

    const arena = init.arena.allocator();
    var approving: Approving = .{
        .local = local,
        .init = init,
        .site = site,
    };
    const status = remote.post_streamed(init.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}{s}", .{ site.address, mcp.route }),
        .payload = asked.text,
        .token = site.token,
    }, &approving, approving_event) catch |err| {
        const text = try std.fmt.allocPrint(arena, "Could not reach {s}: {t}", .{
            site.address,
            err,
        });

        return text_result(local.out, asked.id, text, true);
    };

    if (status != .ok) {
        const text = try std.fmt.allocPrint(arena, "{s} answered {d}", .{
            site.address,
            @backingInt(status),
        });

        return text_result(local.out, asked.id, text, true);
    }
}

/// One message from the site: handed to the tool. The page where the person decides, which
/// the site names first (`params.data.open`), is opened in their browser here.
fn approving_event(approving: *Approving, data: []const u8) anyerror!void {
    std.debug.assert(data.len > 0);

    const local = approving.local;
    const arena = approving.init.arena.allocator();

    try local.out.writeAll(std.mem.trim(u8, data, " \r\n\t"));
    try local.out.writeByte('\n');
    try local.out.flush();

    const message = std.json.parseFromSliceLeaky(Value, arena, data, .{}) catch return;
    const page = page_of(message) orelse return;

    core.login.open_browser(approving.init, page);
}

/// The page a site's message asks to open: an `http` address, never anything else.
fn page_of(message: Value) ?[]const u8 {
    if (message != .object) {
        return null;
    }

    const params = message.object.get("params") orelse return null;
    const data = if (params == .object) params.object.get("data") else null;
    const fields = data orelse return null;
    const open = if (fields == .object) fields.object.get("open") else null;
    const page = open orelse return null;

    if (page != .string) {
        return null;
    }

    const web = std.mem.startsWith(u8, page.string, "http://") or
        std.mem.startsWith(u8, page.string, "https://");

    return if (web) page.string else null;
}

/// The site a call works on and this computer's token for it; with `ask`, the person asked
/// in the browser when there is none yet. A session in a site's folder (or one linked to a
/// site) works on that site only: `named` may name it, never another. Outside one, `named`
/// is the site, by its name as `sites` lists it, and a call naming none is refused.
fn reach(local: *Local, init: std.process.Init, ask: bool, named: ?[]const u8) !Reach {
    std.debug.assert(local.start.len > 0);

    const arena = init.arena.allocator();
    const place = switch (try place_of(local, init, named)) {
        .place => |found| found,
        .says => |text| return .{
            .says = text,
        },
    };
    const address = try credentials.normalize(arena, place.address) orelse {
        return .{
            .says = try texts.bad_link(arena, place.address),
        };
    };

    if (!ask) {
        const kept = try credentials.find_tool_of(init, address, local.sign_in.tool) orelse return .{
            .says = "",
        };

        return .{
            .site = .{
                .address = address,
                .token = kept.token,
                .label = place.label,
            },
        };
    }

    // A Cloud project: the account's one approval for AI tools, exchanged for its device.
    if (place.kind == .cloud and try credentials.find_tool_of(init, address, local.sign_in.tool) == null) {
        const dashboard = directory.dashboard_of(init);
        const slug = core.cloud_tools.slug_of(address);
        const device: core.cloud_tools.Device = .{
            .tool = local.sign_in.tool,
            .name = local.sign_in.name,
        };

        switch (try core.cloud_tools.exchange(init, dashboard, address, slug, device)) {
            .token => |token| return .{
                .site = .{
                    .address = address,
                    .token = token,
                    .label = place.label,
                },
            },
            .no_grant => return .{
                .says = try labelled_text(arena, place.label, try approve_cloud(local, init, dashboard)),
            },
            // Revoked, or not the person's to work on: as any site, asked of its person.
            .refused => {},
        }
    }

    return switch (try local.sign_in.token(init, address)) {
        .token => |token| .{
            .site = .{
                .address = address,
                .token = token,
                .label = place.label,
            },
        },
        .waiting => |approve| .{
            .says = try labelled_text(arena, place.label, try texts.waiting(arena, approve)),
        },
        .refused => |state| .{
            .says = try labelled_text(arena, place.label, try texts.refused(arena, state)),
        },
    };
}

/// The dashboard's approve page for AI tools on every Cloud project, opened once a process
/// in the person's browser by `publr setup cloud`, which waits for them on its own.
fn approve_cloud(local: *Local, init: std.process.Init, dashboard: []const u8) ![]const u8 {
    if (!local.cloud_asked) {
        local.cloud_asked = true;

        const arena = init.arena.allocator();
        const self = try std.process.executablePathAlloc(init.io, arena);

        _ = std.process.spawn(init.io, .{
            .argv = &.{ self, "setup", "cloud" },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
        }) catch |err| {
            std.log.warn("publr setup cloud: {t}", .{err});
        };
    }

    return std.fmt.allocPrint(init.arena.allocator(), "Your person approves AI tools on " ++
        "this computer for every project of their Publr Cloud account, once, in the browser " ++
        "that opened ({s}). Tell them, and ask again once they have.", .{dashboard});
}

const Placed = union(enum) {
    place: Place,
    says: []const u8,
};

/// Which site: the folder's, or outside a site's folder the one `named` names.
fn place_of(local: *Local, init: std.process.Init, named: ?[]const u8) !Placed {
    const arena = init.arena.allocator();
    const dashboard = directory.dashboard_of(init);
    const fixed: ?directory.Entry = switch (try folder_module.find(init.io, arena, local.start)) {
        .linked, .copy => |found| try directory.local_at(init, found.address) orelse .{
            .name = clone.name_of(found.address),
            .kind = kind_of_address(dashboard, found.address),
            .address = found.address,
        },
        .serving => |found| .{
            .name = std.fs.path.basename(found.folder),
            .kind = .local,
            .address = found.address,
            .folder = found.folder,
        },
        .stopped => |found| .{
            .name = std.fs.path.basename(found.folder),
            .kind = .local,
            .address = started(init, found.folder) orelse return .{
                .says = try texts.stopped(arena, found.folder),
            },
            .folder = found.folder,
        },
        .none => null,
    };

    if (fixed) |entry| {
        if (named) |given| {
            if (!names(arena, entry, given)) {
                return .{
                    .says = try texts.folder_decides(arena, try directory.label(arena, entry), given),
                };
            }
        }

        return .{
            .place = .{
                .address = entry.address,
                .label = try directory.label(arena, entry),
                .kind = entry.kind,
            },
        };
    }

    const entries = try directory.all(init, local.sign_in.tool);
    const given = named orelse return .{
        .says = try texts.name_a_site(init, local.start, try directory.listed(arena, entries)),
    };

    return switch (try directory.match(arena, entries, given)) {
        .none => .{
            .says = try texts.no_such_site(arena, given, try directory.listed(arena, entries)),
        },
        .many => |matches| .{
            .says = try texts.many_sites(arena, given, try directory.listed(arena, matches)),
        },
        .one => |entry| one: {
            const address = if (entry.kind == .local)
                (started(init, entry.folder) orelse return .{
                    .says = try texts.stopped(arena, entry.folder),
                })
            else
                entry.address;

            break :one .{
                .place = .{
                    .address = address,
                    .label = try directory.label(arena, entry),
                    .kind = entry.kind,
                },
            };
        },
    };
}

/// A folder linked to a site on this computer works on a local site; else as its address says.
fn kind_of_address(dashboard: []const u8, address: []const u8) directory.Kind {
    const scheme_end = if (std.mem.indexOf(u8, address, "://")) |at| at + 3 else 0;
    const rest = address[scheme_end..];
    const host = rest[0 .. std.mem.indexOfAny(u8, rest, ":/") orelse rest.len];

    if (credentials.on_this_machine(host)) {
        return .local;
    }

    return directory.kind_of(dashboard, address);
}

/// Whether `given` names `entry`: its name in any case, or its address.
fn names(arena: std.mem.Allocator, entry: directory.Entry, given: []const u8) bool {
    const one = [_]directory.Entry{entry};
    const matched = directory.match(arena, &one, given) catch return false;

    return matched == .one;
}

/// "bakery · on this Mac", a blank line, then `text`.
fn labelled_text(arena: std.mem.Allocator, label: []const u8, text: []const u8) ![]const u8 {
    std.debug.assert(label.len > 0);

    return std.fmt.allocPrint(arena, "{s}\n\n{s}", .{ label, text });
}

/// The site's answer to a call with its label put first in its first text, as it came
/// otherwise (an answer with no text, or no JSON).
fn labelled_reply(arena: std.mem.Allocator, body: []const u8, label: []const u8) ![]const u8 {
    std.debug.assert(label.len > 0);

    const trimmed = std.mem.trim(u8, body, " \r\n\t");
    var message = std.json.parseFromSliceLeaky(Value, arena, trimmed, .{}) catch return trimmed;

    if (message != .object) {
        return trimmed;
    }

    const result = message.object.getPtr("result") orelse return trimmed;
    const content = if (result.* == .object) result.object.getPtr("content") else null;
    const items = content orelse return trimmed;

    if (items.* != .array or items.array.items.len == 0) {
        return trimmed;
    }

    const first = &items.array.items[0];
    const text = if (first.* == .object) first.object.getPtr("text") else null;
    const found = text orelse return trimmed;

    if (found.* != .string) {
        return trimmed;
    }

    found.* = .{
        .string = try labelled_text(arena, label, found.string),
    };

    return std.json.Stringify.valueAlloc(arena, message, .{});
}

/// The call's `site` argument, taken out of the message the site gets: (site, text).
fn site_argument(arena: std.mem.Allocator, asked: Asked) !struct { ?[]const u8, []const u8 } {
    var message = asked.message;
    const params = message.object.getPtr("params") orelse return .{ null, asked.text };
    const arguments = if (params.* == .object) params.object.getPtr("arguments") else null;
    const holder = arguments orelse return .{ null, asked.text };

    if (holder.* != .object) {
        return .{ null, asked.text };
    }

    const removed = holder.object.fetchSwapRemove("site") orelse return .{ null, asked.text };
    const named: ?[]const u8 = if (removed.value == .string and
        std.mem.trim(u8, removed.value.string, " ").len > 0) removed.value.string else null;

    return .{ named, try std.json.Stringify.valueAlloc(arena, message, .{}) };
}

/// A site on this computer that nothing serves, started as `publr start` starts it: its
/// admin's origin, or null when it could not be.
fn started(init: std.process.Init, folder: []const u8) ?[]const u8 {
    std.debug.assert(folder.len > 0);

    const arena = init.arena.allocator();
    const config = core.Config.load(init.io, arena, init.environ_map) catch return null;

    if (!core.sites.is_site(init.io, arena, folder)) {
        return null;
    }

    var site = core.sites.load(&config, folder, folder) catch return null;
    const publr = core.versions.binary_for(&config, site) catch return null;

    core.server.start(&config, &site, publr) catch return null;

    return core.server.admin_origin(arena, site) catch null;
}

/// The words of a `run` this program answers itself, as `publr` does: `plugin build` (but
/// for the site's own `--files` operation) and `plugin sdk`, which compile and write files
/// on this computer. Null for every other command, which goes to the site.
const Built = struct {
    /// `--env <name>` put first: a branch or environment of the site.
    env: ?[]const u8 = null,
    words: []const []const u8,
};

fn built_here(arena: std.mem.Allocator, params: Value) !?Built {
    std.debug.assert(params == .object);

    const arguments = params.object.get("arguments") orelse return null;
    const given = if (arguments == .object) arguments.object.get("args") orelse return null else {
        return null;
    };

    if (given != .array or given.array.items.len > mcp.args_max) {
        return null;
    }

    var words: std.ArrayList([]const u8) = .empty;

    for (given.array.items) |item| {
        if (item != .string) {
            return null;
        }

        try words.append(arena, item.string);
    }

    var asked: Built = .{
        .words = words.items,
    };

    const env = asked.words.len >= 2 and
        (eql(asked.words[0], "--env") or eql(asked.words[0], "--branch"));

    if (env) {
        asked.env = asked.words[1];
        asked.words = asked.words[2..];
    }

    if (!plugin_build.handles(asked.words) and !plugin_module.handles(asked.words)) {
        return null;
    }

    return asked;
}

/// Output kept from a build run here: a compiler's errors fit many times over.
const build_output_bytes_max: u32 = 1 << 20;

/// `plugin build`, `plugin sdk` or `plugin module --out` run by this very program in the folder the tool works in:
/// for a site elsewhere with `--site` (and `--env`), signed in as this tool's device; for the
/// site the folder is, by its own Publr. Its output, and its errors, are the answer.
fn build_here(local: *Local, init: std.process.Init, id: Value, asked: Built, named: ?[]const u8) !void {
    std.debug.assert(asked.words.len >= 2);

    const arena = init.arena.allocator();
    // Signed in first: the device's approval covers what the build changes on the site.
    const site = switch (try reach(local, init, true, named)) {
        .site => |found| found,
        .says => |text| return text_result(local.out, id, text, true),
    };
    var argv: std.ArrayList([]const u8) = .empty;

    try argv.append(arena, try std.process.executablePathAlloc(init.io, arena));

    const folder = switch (try folder_module.find(init.io, arena, local.start)) {
        .linked, .copy => |found| linked: {
            try argv.appendSlice(arena, &.{ "--site", site.address });

            if (asked.env) |name| {
                try argv.appendSlice(arena, &.{ "--env", name });
            }

            break :linked found.folder;
        },
        .serving, .stopped => |found| here: {
            if (asked.env != null) {
                return text_result(local.out, id, texts.env_here, true);
            }

            break :here found.folder;
        },
        .none => return text_result(local.out, id, try labelled_text(
            arena,
            site.label,
            try texts.build_in_folder(arena, local.start),
        ), true),
    };

    try argv.appendSlice(arena, asked.words);

    // The tool's own device, never the person's sign-in: its credentials are the child's.
    var environ = try init.environ_map.clone(arena);

    _ = environ.swapRemove("PUBLR_SITE");

    if (try credentials.path_of(init, .tools)) |path| {
        try environ.put("PUBLR_CREDENTIALS", path);
    }

    const result = std.process.run(arena, init.io, .{
        .argv = argv.items,
        .cwd = .{
            .path = folder,
        },
        .environ_map = &environ,
        .stdout_limit = .limited(build_output_bytes_max),
        .stderr_limit = .limited(build_output_bytes_max),
    }) catch |err| {
        const text = try std.fmt.allocPrint(arena, "publr {s} {s} could not run: {t}", .{
            asked.words[0],
            asked.words[1],
            err,
        });

        return text_result(local.out, id, text, true);
    };
    const succeeded = result.term == .exited and result.term.exited == 0;
    const said = try std.mem.concat(arena, u8, &.{ result.stdout, result.stderr });
    const text = if (std.mem.trim(u8, said, " \r\n\t").len > 0)
        said
    else if (succeeded) "Done." else "It failed and said nothing.";

    try text_result(local.out, id, try labelled_text(arena, site.label, text), !succeeded);
}

const Named = union(enum) {
    address: []const u8,
    says: []const u8,
};

/// What `link` was given as an address: an address as it is, a site's name as its admin
/// address (a local site started for it); refused when the name is no site's or several's.
fn named_address(init: std.process.Init, given: []const u8) !Named {
    const arena = init.arena.allocator();
    const looks_like_address = given.len > 0 and given[0] != '/' and
        std.mem.indexOfAny(u8, given, ".:/") != null;

    if (looks_like_address) {
        return .{
            .address = given,
        };
    }

    const entries = try directory.all(init, "");

    return switch (try directory.match(arena, entries, given)) {
        .none => .{
            .says = try texts.no_such_site(arena, given, try directory.listed(arena, entries)),
        },
        .many => |matches| .{
            .says = try texts.many_sites(arena, given, try directory.listed(arena, matches)),
        },
        .one => |entry| .{
            .address = if (entry.kind == .local)
                started(init, entry.folder) orelse return .{
                    .says = try texts.stopped(arena, entry.folder),
                }
            else
                entry.address,
        },
    };
}

/// `link`: names the site the folder works on, then signs this computer in to it.
fn link(local: *Local, init: std.process.Init, id: Value, params: Value) !void {
    std.debug.assert(params == .object);

    const arena = init.arena.allocator();
    const arguments = params.object.get("arguments") orelse Value.null;
    const typed = if (arguments == .object) string_of(arguments, "address") else null;
    const typed_or_name = typed orelse {
        return text_result(local.out, id, "`address` is the site's name or admin address", true);
    };

    if (!texts.linkable(init, local.start)) {
        return text_result(local.out, id, try texts.no_project(arena, local.start), true);
    }

    if (try folder_module.is_site(init.io, arena, local.start)) {
        return text_result(local.out, id, texts.is_a_site, true);
    }

    // A site's name, as `sites` lists it ("bakery"), stands for its admin address.
    const given = switch (try named_address(init, typed_or_name)) {
        .address => |address| address,
        .says => |text| return text_result(local.out, id, text, true),
    };
    // The MCP address, `<admin>/mcp`, names the same site.
    const site_part = if (std.mem.endsWith(u8, given, mcp.route))
        given[0 .. given.len - mcp.route.len]
    else
        given;
    const named = try credentials.normalize(arena, site_part) orelse {
        return text_result(local.out, id, try texts.bad_link(arena, given), true);
    };

    const address = remote.settle(init.io, arena, named) catch {
        return text_result(local.out, id, try texts.bad_link(arena, named), true);
    };

    // A folder linked to a site works on it: never pointed at another from a session.
    switch (try folder_module.find(init.io, arena, local.start)) {
        .linked, .copy => |found| if (!std.mem.eql(u8, found.address, address)) {
            return text_result(local.out, id, try texts.linked_already(arena, found.folder, found.address), true);
        },
        else => {},
    }

    // Signed in first, so a folder is only ever linked to a site that answered.
    const outcome = local.sign_in.token(init, address) catch |err| {
        const text = try std.fmt.allocPrint(arena, "Could not reach {s} ({t}). Check the " ++
            "address with your person.", .{ address, err });

        return text_result(local.out, id, text, true);
    };

    try folder_module.link(init.io, arena, local.start, address);
    // The folder's agent finds how to build on Publr, as a site's own folder does.
    core.skill.write_into(init.io, arena, local.start) catch |err| {
        std.log.warn("writing the skill into {s}: {t}", .{ local.start, err });
    };

    const text = switch (outcome) {
        .token => try std.fmt.allocPrint(arena, "This folder ({s}) now works on {s}.", .{
            local.start,
            address,
        }),
        .waiting => |approve| try texts.waiting(arena, approve),
        .refused => |state| try texts.refused(arena, state),
    };

    try text_result(local.out, id, text, false);
    try write_json(local.out, .{
        .jsonrpc = "2.0",
        .method = "notifications/tools/list_changed",
    });
}

fn forward(init: std.process.Init, site: Site, text: []const u8) !remote.Reply {
    std.debug.assert(site.token.len > 0);
    std.debug.assert(text.len > 0);

    const arena = init.arena.allocator();

    return remote.post(init.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}{s}", .{ site.address, mcp.route }),
        .payload = text,
        .token = site.token,
    });
}

fn write_json(out: *std.Io.Writer, value: anytype) !void {
    try std.json.Stringify.value(value, .{}, out);
    try out.writeByte('\n');
}

fn write_result(out: *std.Io.Writer, id: Value, value: anytype) !void {
    try write_json(out, .{
        .jsonrpc = "2.0",
        .id = id,
        .result = value,
    });
}

fn text_result(out: *std.Io.Writer, id: Value, text: []const u8, failed: bool) !void {
    std.debug.assert(text.len > 0);

    try write_result(out, id, .{
        .content = .{.{
            .type = "text",
            .text = text,
        }},
        .isError = failed,
    });
}

fn reply_error(out: *std.Io.Writer, id: Value, code: i32, text: []const u8) !void {
    std.debug.assert(text.len > 0);

    try write_json(out, .{
        .jsonrpc = "2.0",
        .id = id,
        .@"error" = .{
            .code = code,
            .message = text,
        },
    });
}

fn string_of(value: Value, key: []const u8) ?[]const u8 {
    const found = value.object.get(key) orelse return null;

    return if (found == .string) found.string else null;
}

fn eql(left: []const u8, right: []const u8) bool {
    return std.mem.eql(u8, left, right);
}

test "the stand-in tools are the site's three by name, link and sites" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const parsed = try std.json.parseFromSliceLeaky(Value, arena_state.allocator(), stand_ins, .{});
    const tools = parsed.object.get("tools").?.array.items;

    try std.testing.expectEqual(@as(usize, 5), tools.len);
    try std.testing.expectEqualStrings("setup", tools[0].object.get("name").?.string);
    try std.testing.expectEqualStrings("run", tools[2].object.get("name").?.string);
    try std.testing.expectEqualStrings("link", tools[3].object.get("name").?.string);
    try std.testing.expectEqualStrings("sites", tools[4].object.get("name").?.string);
    try std.testing.expect(flags_of(&.{"--folder"}) == null);
    try std.testing.expectEqualStrings("/a", flags_of(&.{ "--folder", "/a" }).?.folder.?);

    const both = flags_of(&.{ "--tool", "claude", "--folder", "/a" }).?;

    try std.testing.expectEqualStrings("claude", both.tool);
    try std.testing.expectEqualStrings("/a", both.folder.?);
    try std.testing.expect(flags_of(&.{ "--tool", "../x" }) == null);
    try std.testing.expect(flags_of(&.{ "--tool", "a", "--tool", "b" }) == null);
}

test "run builds plugins here; every other command goes to the site" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const parse = struct {
        fn params(into: std.mem.Allocator, text: []const u8) !Value {
            return std.json.parseFromSliceLeaky(Value, into, text, .{});
        }
    };
    const build = try built_here(arena, try parse.params(arena, "{\"name\":\"run\",\"arguments\":" ++
        "{\"args\":[\"--env\",\"fix\",\"plugin\",\"build\",\"--name\",\"greeter\"]}}"));

    try std.testing.expectEqualStrings("fix", build.?.env.?);
    try std.testing.expectEqual(@as(usize, 4), build.?.words.len);

    const sdk = try built_here(arena, try parse.params(arena, "{\"arguments\":" ++
        "{\"args\":[\"plugin\",\"sdk\",\"--out\",\"sdk\"]}}"));

    try std.testing.expect(sdk.?.env == null);
    try std.testing.expect(try built_here(arena, try parse.params(arena, "{\"arguments\":" ++
        "{\"args\":[\"plugin\",\"list\"]}}")) == null);
    try std.testing.expect(try built_here(arena, try parse.params(arena, "{\"arguments\":" ++
        "{\"args\":[\"plugin\",\"build\",\"--files\",\"[]\"]}}")) == null);
    try std.testing.expect(try built_here(arena, try parse.params(arena, "{}")) == null);
}

test "an answer starts with its site; a call's site is taken out before the site gets it" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"content\":[{\"type\":" ++
        "\"text\",\"text\":\"3 posts\"}]}}";
    const answered = try labelled_reply(arena, body, "bakery · on this Mac");

    try std.testing.expect(std.mem.indexOf(u8, answered, "bakery · on this Mac\\n\\n3 posts") != null);
    try std.testing.expectEqualStrings("not json", try labelled_reply(arena, "not json", "x · y"));

    const text = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":" ++
        "{\"name\":\"run\",\"arguments\":{\"args\":[\"record\",\"list\"],\"site\":\"shop\"}}}";
    const message = try std.json.parseFromSliceLeaky(Value, arena, text, .{});
    const named, const sent = try site_argument(arena, .{
        .id = .null,
        .message = message,
        .text = text,
    });

    try std.testing.expectEqualStrings("shop", named.?);
    try std.testing.expect(std.mem.indexOf(u8, sent, "site") == null);
    try std.testing.expect(std.mem.indexOf(u8, sent, "record") != null);

    var tools = try std.json.parseFromSliceLeaky(Value, arena, stand_ins, .{});

    try with_site(arena, &tools.object.getPtr("tools").?.array);

    const items = tools.object.get("tools").?.array.items;

    try std.testing.expect(items[2].object.get("inputSchema").?.object.get("properties").?.object.get("site") != null);
    try std.testing.expect(items[0].object.get("inputSchema").?.object.get("properties").?.object.get("site") != null);
    try std.testing.expect(items[3].object.get("inputSchema").?.object.get("properties").?.object.get("site") == null);
}

test "the site's tools gain link" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const reply: remote.Reply = .{
        .status = .ok,
        .body = "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"tools\":[{\"name\":\"run\"}]}}",
    };
    const found = tools_of(arena, reply).?;

    try std.testing.expectEqual(@as(usize, 1), found.array.items.len);
    try std.testing.expect(tools_of(arena, .{
        .status = .unauthorized,
        .body = "{}",
    }) == null);
}

test {
    std.testing.refAllDecls(directory);
    std.testing.refAllDecls(folder_module);
    std.testing.refAllDecls(sign_in_module);
    std.testing.refAllDecls(texts);
}
