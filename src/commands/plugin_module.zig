//! `publr plugin module --name <n> --out <file>`: an installed plugin's module written to a
//! file, for a build elsewhere to take with `plugin build --with`. The site's `plugin module`
//! answers it a piece at a time (base64, `offset`, `more`); the pieces are asked in turn,
//! decoded, checked against the whole module's `size` and written. For a site elsewhere the
//! site answers; for the site around this folder, the Publr it runs. Without `--out` the
//! words are Publr's, handed on.

const std = @import("std");
const core = @import("../core.zig");
const plugin_build = @import("plugin_build.zig");

const Config = core.Config;

/// The largest module written: the largest one `plugin build` sends.
const module_bytes_max: u32 = plugin_build.module_bytes_max;
/// Each piece carries at least a byte while `more`, so a module comes in at most this many;
/// a site that answers more is refused rather than asked forever.
const pieces_max: u32 = 64;

pub const Request = struct {
    /// Publr's own words before `plugin` (`--as-admin`, `--as <email>`), given on each call.
    lead: []const []const u8,
    name: []const u8,
    out: []const u8,
};

/// `plugin module` with `--out`, after Publr's own leading words; its help stays Publr's.
pub fn handles(words: []const []const u8) bool {
    const at = start(words) orelse return false;
    var out = false;

    for (words[at + 2 ..]) |word| {
        if (std.mem.eql(u8, word, "--help") or std.mem.eql(u8, word, "-h")) {
            return false;
        }

        if (std.mem.eql(u8, word, "--out")) {
            out = true;
        }
    }

    return out;
}

/// Where `plugin module` starts in `words`: after `--as-admin` or `--as <email>`, else first.
fn start(words: []const []const u8) ?usize {
    var at: usize = 0;

    while (at < words.len) {
        if (std.mem.eql(u8, words[at], "--as-admin")) {
            at += 1;
        } else if (std.mem.eql(u8, words[at], "--as") and at + 1 < words.len) {
            at += 2;
        } else {
            break;
        }
    }

    if (at + 1 >= words.len) {
        return null;
    }

    if (!std.mem.eql(u8, words[at], "plugin") or !std.mem.eql(u8, words[at + 1], "module")) {
        return null;
    }

    return at;
}

pub fn parse(words: []const []const u8) ?Request {
    const at = start(words) orelse return null;
    const args = words[at + 2 ..];
    var request: Request = .{
        .lead = words[0..at],
        .name = "",
        .out = "",
    };
    var index: usize = 0;

    while (index + 1 < args.len) : (index += 2) {
        const flag = args[index];
        const value = args[index + 1];

        if (std.mem.eql(u8, flag, "--name")) {
            request.name = value;
        } else if (std.mem.eql(u8, flag, "--out")) {
            request.out = value;
        } else {
            return null;
        }
    }

    if (index != args.len or request.name.len == 0 or request.out.len == 0) {
        return null;
    }

    return request;
}

const usage = "usage: publr plugin module --name <name> --out <file>\n" ++
    "  the installed plugin's module written to <file>, every piece asked in turn; " ++
    "without --out, `publr plugin module --help`\n";

/// One answer of `plugin module`.
const Piece = struct {
    name: []const u8,
    version: []const u8,
    size: u64,
    offset: u64,
    data: []const u8,
    more: bool = false,
};

/// `address` names a site elsewhere; null asks the site around this folder.
pub fn run(
    init: std.process.Init,
    config: *const Config,
    address: ?[]const u8,
    env: ?[]const u8,
    words: []const []const u8,
) !u8 {
    const arena = config.arena;
    const request = parse(words) orelse {
        std.debug.print(usage, .{});
        return 2;
    };
    const asked: Asked = if (address) |site|
        .{
            .elsewhere = .{
                .address = site,
                .env = env,
            },
        }
    else
        try here(init, config) orelse return 2;
    const decoder = std.base64.standard.Decoder;
    var bytes: std.ArrayList(u8) = .empty;
    var first: ?Piece = null;
    var pieces: u32 = 0;

    while (true) : (pieces += 1) {
        if (pieces == pieces_max) {
            std.debug.print("publr plugin module: the site answered more than {d} pieces\n", .{pieces_max});
            return 1;
        }

        const offset = try std.fmt.allocPrint(arena, "{d}", .{bytes.items.len});
        var call: std.ArrayList([]const u8) = .empty;

        try call.appendSlice(arena, request.lead);
        try call.appendSlice(arena, &.{ "plugin", "module", "--name", request.name, "--offset", offset });

        const answer = try ask(init, config, asked, call.items) orelse return 1;
        const piece = std.json.parseFromSliceLeaky(Piece, arena, answer, .{
            .ignore_unknown_fields = true,
        }) catch {
            std.debug.print("publr plugin module: the site answered what this command does " ++
                "not read; does its Publr have `plugin module`?\n", .{});
            return 1;
        };

        if (piece.size > module_bytes_max) {
            std.debug.print("publr plugin module: {s} is {d} bytes, more than the {d} a build takes\n", .{
                request.name,
                piece.size,
                module_bytes_max,
            });
            return 1;
        }

        if (first) |earlier| {
            if (!std.mem.eql(u8, earlier.version, piece.version) or earlier.size != piece.size) {
                std.debug.print("publr plugin module: {s} changed while it was read; run it again\n", .{
                    request.name,
                });
                return 1;
            }
        } else {
            first = piece;
            try bytes.ensureTotalCapacityPrecise(arena, @intCast(piece.size));
        }

        if (piece.offset != bytes.items.len) {
            std.debug.print("publr plugin module: asked from byte {d}, the site answered from {d}\n", .{
                bytes.items.len,
                piece.offset,
            });
            return 1;
        }

        const length = decoder.calcSizeForSlice(piece.data) catch return bad_piece(request.name);

        if (bytes.items.len + length > piece.size) {
            return bad_piece(request.name);
        }

        const into = bytes.addManyAsSliceAssumeCapacity(length);

        decoder.decode(into, piece.data) catch return bad_piece(request.name);

        if (!piece.more) {
            break;
        }

        if (length == 0) {
            return bad_piece(request.name);
        }
    }

    const whole = first.?;

    if (bytes.items.len != whole.size) {
        std.debug.print("publr plugin module: {d} of {s}'s {d} bytes came; run it again\n", .{
            bytes.items.len,
            request.name,
            whole.size,
        });
        return 1;
    }

    const target = try core.sites.absolute(config, request.out);
    const cwd = std.Io.Dir.cwd();

    try cwd.createDirPath(init.io, std.fs.path.dirname(target) orelse ".");
    try cwd.writeFile(init.io, .{
        .sub_path = target,
        .data = bytes.items,
    });
    std.debug.print("wrote {s}: {s} {s}, {d} bytes\n", .{ target, whole.name, whole.version, whole.size });

    return 0;
}

fn bad_piece(name: []const u8) u8 {
    std.debug.print("publr plugin module: a piece of {s} could not be read; run it again\n", .{name});
    return 1;
}

/// Who answers: a site elsewhere, or the Publr of the site around this folder, in its folder.
const Asked = union(enum) {
    elsewhere: struct {
        address: []const u8,
        env: ?[]const u8,
    },
    local: struct {
        publr: []const u8,
        folder: []const u8,
    },
};

/// The site around this folder; null, having said why, outside every site.
fn here(init: std.process.Init, config: *const Config) !?Asked {
    const current = try std.process.currentPathAlloc(init.io, config.arena);
    const folder = try core.sites.around(init.io, config.arena, current) orelse {
        std.debug.print("publr plugin module: run it in a site's folder, or name a site " ++
            "elsewhere with --site\n", .{});
        return null;
    };
    const site = try core.sites.load(config, folder, folder);

    return .{
        .local = .{
            .publr = try core.versions.binary_for(config, site),
            .folder = folder,
        },
    };
}

/// One call's output; null, its errors printed, when it failed.
fn ask(
    init: std.process.Init,
    config: *const Config,
    asked: Asked,
    words: []const []const u8,
) !?[]const u8 {
    var answer: std.Io.Writer.Allocating = .init(config.arena);
    const code = switch (asked) {
        .elsewhere => |site| try core.remote.forward(init, site.address, words, site.env, &answer.writer),
        .local => |site| try plugin_build.publr_run(init, site.publr, site.folder, words, &answer.writer),
    };

    if (code != 0) {
        return null;
    }

    return answer.written();
}

test "plugin module is the command's only with --out" {
    try std.testing.expect(handles(&.{ "plugin", "module", "--name", "orders", "--out", "o.wasm" }));
    try std.testing.expect(handles(&.{ "--as-admin", "plugin", "module", "--name", "orders", "--out", "o.wasm" }));
    try std.testing.expect(!handles(&.{ "plugin", "module", "--name", "orders" }));
    try std.testing.expect(!handles(&.{ "plugin", "module", "--out", "o.wasm", "--help" }));
    try std.testing.expect(!handles(&.{ "plugin", "list", "--out", "o.wasm" }));
    try std.testing.expect(!handles(&.{"plugin"}));
}

test "plugin module's words" {
    const request = parse(&.{ "--as", "a@b.c", "plugin", "module", "--out", "o.wasm", "--name", "orders" }).?;

    try std.testing.expectEqualStrings("orders", request.name);
    try std.testing.expectEqualStrings("o.wasm", request.out);
    try std.testing.expectEqual(@as(usize, 2), request.lead.len);
    // The pieces are the command's to ask: no --offset of the person's.
    try std.testing.expect(parse(&.{ "plugin", "module", "--name", "orders", "--out", "o", "--offset", "4" }) == null);
    try std.testing.expect(parse(&.{ "plugin", "module", "--out", "o.wasm" }) == null);
}
