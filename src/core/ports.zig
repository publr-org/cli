//! Choosing a site's port so that no two get the same one, even when separate `publr`
//! processes (other configs, Desktop beside a terminal) choose at the same moment. The choice
//! is made under an exclusive lock on `ports.lock` in the command's cache, which every config
//! on this computer shares, and written to `ports` beside it as a reservation: a port chosen
//! a moment ago is not chosen again before its server has had the time to start. A port is
//! free when no site here holds it, no reservation does, nothing answers on it and a socket
//! can be bound to it.

const std = @import("std");
const config_module = @import("config.zig");
const sites_module = @import("sites.zig");

const Config = config_module.Config;
const Sites = sites_module.Sites;

pub const lock_name = "ports.lock";
pub const reservations_name = "ports";
/// How long a chosen port stays reserved: longer than a server takes to start.
pub const reserved_ms: i64 = 120_000;
const reservations_max: u32 = sites_module.last_port - sites_module.first_port + 1;
const reservations_bytes_max: u32 = reservations_max * 32;

/// A port chosen a moment ago, by any process on this computer.
pub const Reservation = struct {
    port: u16,
    at_ms: i64,
};

/// A free port, reserved for the caller. Without a cache to lock in (none writable), the
/// port is still checked by binding it; only the reservation is left out.
pub fn choose(config: *const Config, sites: *const Sites) !u16 {
    const cache = try config_module.cache_of(config.arena, config.environ);
    const cwd = std.Io.Dir.cwd();

    cwd.createDirPath(config.io, cache) catch |err| {
        std.log.warn("ports: no cache to lock in ({s}: {t}); choosing without", .{ cache, err });
        return sites.free_port(&.{}, &free);
    };

    const lock_path = try std.fs.path.join(config.arena, &.{ cache, lock_name });
    const lock = try cwd.createFile(config.io, lock_path, .{
        .truncate = false,
        .lock = .exclusive,
    });
    defer lock.close(config.io);

    const path = try std.fs.path.join(config.arena, &.{ cache, reservations_name });
    const now = now_ms(config.io);
    const held = try current(config, path, now);
    var taken: std.ArrayList(u16) = .empty;

    for (held) |reservation| {
        try taken.append(config.arena, reservation.port);
    }

    const port = try sites.free_port(taken.items, &free);
    var kept: std.ArrayList(Reservation) = .empty;

    try kept.appendSlice(config.arena, held);
    try kept.append(config.arena, .{
        .port = port,
        .at_ms = now,
    });
    try cwd.writeFile(config.io, .{
        .sub_path = path,
        .data = try encode(config.arena, kept.items),
    });

    return port;
}

/// Nothing answers on `port` and a listening socket can be bound to it, on the address a
/// site's server binds.
pub fn free(io: std.Io, port: u16) bool {
    std.debug.assert(port > 0);

    const address = std.Io.net.IpAddress.parse("127.0.0.1", port) catch return false;

    if (address.connect(io, .{
        .mode = .stream,
    })) |stream| {
        stream.close(io);
        return false;
    } else |_| {}

    var server = address.listen(io, .{}) catch return false;

    server.deinit(io);

    return true;
}

/// The reservations in `path` not yet expired at `now`.
fn current(config: *const Config, path: []const u8, now: i64) ![]const Reservation {
    const limit: std.Io.Limit = .limited(reservations_bytes_max);
    const text = std.Io.Dir.cwd().readFileAlloc(config.io, path, config.arena, limit) catch |err| {
        return switch (err) {
            error.FileNotFound, error.StreamTooLong => &.{},
            else => err,
        };
    };

    return decode(config.arena, text, now);
}

/// One reservation a line, `<port> <ms>`; lines that do not read, and those past
/// `reserved_ms` (or ahead of `now`, a clock set back), are dropped.
pub fn decode(arena: std.mem.Allocator, text: []const u8, now: i64) ![]const Reservation {
    var all: std.ArrayList(Reservation) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');

    while (lines.next()) |line| {
        if (all.items.len == reservations_max) {
            break;
        }

        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const port_text = words.next() orelse continue;
        const at_text = words.next() orelse continue;
        const port = std.fmt.parseInt(u16, port_text, 10) catch continue;
        const at_ms = std.fmt.parseInt(i64, at_text, 10) catch continue;

        if (port == 0 or at_ms > now or now - at_ms >= reserved_ms) {
            continue;
        }

        try all.append(arena, .{
            .port = port,
            .at_ms = at_ms,
        });
    }

    return all.items;
}

pub fn encode(arena: std.mem.Allocator, reservations: []const Reservation) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);

    for (reservations) |reservation| {
        try out.writer.print("{d} {d}\n", .{ reservation.port, reservation.at_ms });
    }

    return out.written();
}

fn now_ms(io: std.Io) i64 {
    const now = std.Io.Clock.real.now(io);

    return @intCast(@divTrunc(now.nanoseconds, std.time.ns_per_ms));
}

test "reservations last a while, then go" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();
    const now: i64 = 1_000_000;
    const text = try encode(arena, &.{
        .{
            .port = 8100,
            .at_ms = now - 1_000,
        },
        .{
            .port = 8101,
            .at_ms = now - reserved_ms,
        },
        .{
            .port = 8102,
            .at_ms = now + 5,
        },
    });
    const held = try decode(arena, try std.mem.concat(arena, u8, &.{ text, "junk\n0 5\n" }), now);

    try std.testing.expectEqual(@as(usize, 1), held.len);
    try std.testing.expectEqual(@as(u16, 8100), held[0].port);
}
