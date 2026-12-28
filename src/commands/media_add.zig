//! `publr media add --file <path>`: one file on this computer added to a site's media library.
//! The site never reads this computer's disk: the command reads the file and sends its bytes.
//! To a site elsewhere (`--site`) they go to `/media/upload` with this computer's device
//! token; for the site around this folder they are put where its uploads arrive, and its own
//! `media upload` takes them in as whoever runs the command. Either way the site checks who
//! may add a file, and the file itself. As the site's operator (`--as-admin`) the words are
//! Publr's, which reads the path itself. Many files are not this command's work.

const std = @import("std");
const core = @import("../core.zig");
const plugin_build = @import("plugin_build.zig");

const Config = core.Config;

/// The largest file a library keeps.
const file_bytes_max: u32 = 32 << 20;
/// Where a site's uploads arrive, in its folder or its branch's.
const incoming_folder = "data/media/.incoming";
const token_len: u32 = 20;

const usage = "usage: publr media add --file <path> [--filename <name>] [--folder <id>] " ++
    "[--type <handle>]\n" ++
    "  a file on this computer added to the library of the site here, or at --site <address>\n";

pub const Request = struct {
    /// Publr's own words before `media` (`--as <email>`).
    lead: []const []const u8,
    file: []const u8 = "",
    filename: []const u8 = "",
    folder: []const u8 = "",
    type: []const u8 = "",

    /// The name it is kept under: the one given, else the path's own.
    fn name(request: Request) []const u8 {
        return if (request.filename.len > 0) request.filename else std.fs.path.basename(request.file);
    }
};

/// `media add`, but its help and the operator's: both are Publr's.
pub fn handles(words: []const []const u8) bool {
    const at = start(words) orelse return false;

    for (words[at + 2 ..]) |word| {
        if (std.mem.eql(u8, word, "--help") or std.mem.eql(u8, word, "-h")) {
            return false;
        }
    }

    return true;
}

/// Where `media add` starts in `words`: first, or after `--as <who>` or `--device <id>`.
fn start(words: []const []const u8) ?usize {
    var at: usize = 0;

    while (at + 1 < words.len and
        (std.mem.eql(u8, words[at], "--as") or std.mem.eql(u8, words[at], "--device")))
    {
        at += 2;
    }

    if (at + 1 >= words.len) {
        return null;
    }

    if (!std.mem.eql(u8, words[at], "media") or !std.mem.eql(u8, words[at + 1], "add")) {
        return null;
    }

    return at;
}

pub fn parse(words: []const []const u8) ?Request {
    const at = start(words) orelse return null;
    const args = words[at + 2 ..];
    var request: Request = .{
        .lead = words[0..at],
    };
    var index: usize = 0;

    while (index + 1 < args.len) : (index += 2) {
        const flag = args[index];
        const value = args[index + 1];

        if (std.mem.eql(u8, flag, "--file")) {
            request.file = value;
        } else if (std.mem.eql(u8, flag, "--filename")) {
            request.filename = value;
        } else if (std.mem.eql(u8, flag, "--folder")) {
            request.folder = value;
        } else if (std.mem.eql(u8, flag, "--type")) {
            request.type = value;
        } else {
            return null;
        }
    }

    return if (index == args.len and request.file.len > 0) request else null;
}

/// The request in `words`, or null having said how the command is written.
pub fn asked(words: []const []const u8) ?Request {
    return parse(words) orelse {
        std.debug.print("{s}", .{usage});
        return null;
    };
}

/// The file's bytes; null, having said why, when it cannot be read or is no file to keep.
fn read(init: std.process.Init, arena: std.mem.Allocator, request: Request) !?[]const u8 {
    const limit: std.Io.Limit = .limited(file_bytes_max + 1);
    const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, request.file, arena, limit) catch |err| {
        switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.StreamTooLong => std.debug.print("publr media add: {s} is larger than the 32 MiB " ++
                "a library keeps\n", .{request.file}),
            else => std.debug.print("publr media add: {s}: {t}\n", .{ request.file, err }),
        }

        return null;
    };

    if (bytes.len == 0) {
        std.debug.print("publr media add: {s} is empty\n", .{request.file});
        return null;
    }

    return bytes;
}

/// The file sent to the site at `address`, or its copy `env`; the library's answer on `out`.
pub fn send(
    init: std.process.Init,
    address: []const u8,
    env: ?[]const u8,
    request: Request,
    out: *std.Io.Writer,
) !u8 {
    std.debug.assert(address.len > 0);

    const arena = init.arena.allocator();

    if (request.lead.len > 0) {
        std.debug.print("publr media add: a site elsewhere takes it from this computer's own " ++
            "sign-in; leave out {s}\n", .{request.lead[0]});
        return 2;
    }

    const site = try core.credentials.find(init, address) orelse {
        std.debug.print("publr: not signed in to {s}; run \"publr login {s}\"\n", .{ address, address });
        return 1;
    };
    const target = if (env) |name|
        try core.remote.copy_address(init, site, name) orelse return 1
    else
        site.address;
    const bytes = try read(init, arena, request) orelse return 1;
    const reply = try core.remote.post(init.io, arena, .{
        .url = try upload_url(arena, target, request),
        .payload = bytes,
        .token = site.token,
        .proxy = site.proxy,
        .content_type = "application/octet-stream",
    });

    if (reply.status == .created) {
        // As Publr prints an answer.
        const item = std.json.parseFromSliceLeaky(std.json.Value, arena, reply.body, .{}) catch {
            try out.print("{s}\n", .{reply.body});
            return 0;
        };

        try std.json.Stringify.value(item, .{
            .whitespace = .indent_2,
        }, out);
        try out.writeByte('\n');
        return 0;
    }

    try refusal(arena, target, reply);
    return 1;
}

/// `<target>/media/upload` with what the library needs to know of the file.
fn upload_url(arena: std.mem.Allocator, target: []const u8, request: Request) ![]const u8 {
    var url: std.Io.Writer.Allocating = .init(arena);

    try url.writer.print("{s}/media/upload?filename=", .{target});
    try std.Uri.Component.percentEncode(&url.writer, request.name(), unreserved);

    for ([_][2][]const u8{
        .{ "folder", request.folder },
        .{ "type", request.type },
    }) |pair| {
        if (pair[1].len > 0) {
            try url.writer.print("&{s}=", .{pair[0]});
            try std.Uri.Component.percentEncode(&url.writer, pair[1], unreserved);
        }
    }

    return url.written();
}

fn unreserved(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or std.mem.indexOfScalar(u8, "-._~", byte) != null;
}

/// Why the site did not take the file, in its own words when it gave any.
fn refusal(arena: std.mem.Allocator, target: []const u8, reply: core.remote.Reply) !void {
    const Refused = struct {
        @"error": []const u8 = "",
        message: []const u8 = "",
    };
    const said = std.json.parseFromSliceLeaky(Refused, arena, reply.body, .{
        .ignore_unknown_fields = true,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => Refused{},
    };

    if (said.message.len > 0) {
        std.debug.print("publr: {s}\n", .{said.message});
    } else if (reply.status == .unauthorized) {
        std.debug.print("publr: {s} did not take the file from this device: its sign-in ended " ++
            "(\"publr login {s}\"), or the site's Publr is older than this command and takes " ++
            "uploads only in its admin\n", .{ target, target });
    } else if (reply.status == .forbidden) {
        std.debug.print("publr: this device may not add files to {s}\n", .{target});
    } else {
        std.debug.print("publr: {s} answered {d} {s}\n", .{
            target,
            @backingInt(reply.status),
            said.@"error",
        });
    }
}

/// The file put where the uploads of the site or branch in `folder` arrive, and what to run
/// there for its library to take it in; null, having said why, when it cannot be read.
pub const Arrived = struct {
    /// `media upload --upload <token> …`, after the request's own leading words.
    words: []const []const u8,
    /// Where the bytes are until the site takes them.
    path: []const u8,

    /// Nothing left behind when the site refused the file.
    pub fn clear(arrived: Arrived, io: std.Io) void {
        std.Io.Dir.cwd().deleteFile(io, arrived.path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => std.log.warn("{s}: {t}", .{ arrived.path, err }),
        };
    }
};

pub fn arrive(
    init: std.process.Init,
    arena: std.mem.Allocator,
    folder: []const u8,
    request: Request,
) !?Arrived {
    std.debug.assert(folder.len > 0);

    const bytes = try read(init, arena, request) orelse return null;
    var random: [token_len / 2]u8 = undefined;

    init.io.random(&random);

    const token = std.fmt.bytesToHex(random, .lower);
    const incoming = try std.fs.path.join(arena, &.{ folder, incoming_folder });
    const path = try std.fs.path.join(arena, &.{ incoming, &token });
    var words: std.ArrayList([]const u8) = .empty;

    try std.Io.Dir.cwd().createDirPath(init.io, incoming);
    try std.Io.Dir.cwd().writeFile(init.io, .{
        .sub_path = path,
        .data = bytes,
    });
    try words.appendSlice(arena, request.lead);
    try words.appendSlice(arena, &.{
        "media",      "upload",       "--upload", try arena.dupe(u8, &token),
        "--filename", request.name(),
    });

    for ([_][2][]const u8{
        .{ "--folder", request.folder },
        .{ "--type", request.type },
    }) |pair| {
        if (pair[1].len > 0) {
            try words.appendSlice(arena, &pair);
        }
    }

    return .{
        .words = words.items,
        .path = path,
    };
}

test "media add is the command's, but its help and the operator's" {
    try std.testing.expect(handles(&.{ "media", "add", "--file", "a.png" }));
    try std.testing.expect(handles(&.{ "--as", "ada@example.com", "media", "add", "--file", "a.png" }));
    try std.testing.expect(!handles(&.{ "--as-admin", "media", "add", "--file", "a.png" }));
    try std.testing.expect(!handles(&.{ "media", "add", "--help" }));
    try std.testing.expect(!handles(&.{ "media", "list" }));
    try std.testing.expect(!handles(&.{"media"}));
    try std.testing.expect(parse(&.{ "media", "add" }) == null);
    try std.testing.expect(parse(&.{ "media", "add", "--file" }) == null);
    try std.testing.expect(parse(&.{ "media", "add", "--file", "a.png", "--url", "x" }) == null);
}

test "an upload's address carries the file's name, folder and type" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const plain = parse(&.{ "media", "add", "--file", "photos/Harbour & sea.png" }).?;

    try std.testing.expectEqualStrings(
        "https://a.example/media/upload?filename=Harbour%20%26%20sea.png",
        try upload_url(arena, "https://a.example", plain),
    );

    const filed = parse(&.{ "media", "add", "--file", "a.png", "--filename", "b.png", "--folder", "f1" }).?;

    try std.testing.expectEqualStrings(
        "https://a.example/media/upload?filename=b.png&folder=f1",
        try upload_url(arena, "https://a.example", filed),
    );
}

test "a file arrives where the site's uploads do, under a token its library takes" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    var scratch = std.testing.tmpDir(.{});
    defer scratch.cleanup();

    const io = std.testing.io;
    const folder = try std.fmt.allocPrint(arena, ".zig-cache/tmp/{s}", .{scratch.sub_path});
    var environ: std.process.Environ.Map = .init(arena);
    var init: std.process.Init = undefined;

    init.io = io;
    init.environ_map = &environ;
    init.arena = &arena_state;

    try scratch.dir.writeFile(io, .{
        .sub_path = "a.png",
        .data = "bytes",
    });

    const file = try std.fs.path.join(arena, &.{ folder, "a.png" });
    const arrived = (try arrive(init, arena, folder, .{
        .lead = &.{ "--as", "ada@example.com" },
        .file = file,
        .folder = "f1",
    })).?;
    const token = std.fs.path.basename(arrived.path);

    try std.testing.expectEqual(@as(usize, token_len), token.len);
    try std.testing.expectEqualStrings("bytes", try std.Io.Dir.cwd().readFileAlloc(io, arrived.path, arena, .limited(64)));
    try std.testing.expectEqual(@as(usize, 10), arrived.words.len);
    try std.testing.expectEqualStrings(token, arrived.words[5]);
    try std.testing.expectEqualStrings("a.png", arrived.words[7]);
    try std.testing.expectEqualStrings("f1", arrived.words[9]);

    arrived.clear(io);
    try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().access(io, arrived.path, .{}));
}
