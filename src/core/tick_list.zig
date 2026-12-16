//! A list to tick at a terminal, drawn on stderr with the terminal in raw mode: up and down
//! (or k and j) move, space ticks or unticks, enter accepts, q, Esc or Ctrl-C ticks none.
//! Only for a person at a terminal: the caller checks stdin and stderr are terminals.
const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;

pub const Key = enum {
    up,
    down,
    toggle,
    accept,
    cancel,
    other,
};

/// The first key in `bytes`, and how many bytes it took. An arrow comes as Esc `[` A or B
/// (or Esc `O` A or B); an Esc alone, with nothing after it in the same read, cancels.
pub fn key_of(bytes: []const u8) struct { Key, usize } {
    std.debug.assert(bytes.len > 0);

    return switch (bytes[0]) {
        'k', 'K' => .{ .up, 1 },
        'j', 'J' => .{ .down, 1 },
        ' ', 'x', 'X' => .{ .toggle, 1 },
        '\r', '\n' => .{ .accept, 1 },
        'q', 'Q', 3, 4 => .{ .cancel, 1 },
        0x1b => blk: {
            if (bytes.len == 1) {
                break :blk .{ .cancel, 1 };
            }

            if (bytes.len >= 3 and (bytes[1] == '[' or bytes[1] == 'O')) {
                break :blk switch (bytes[2]) {
                    'A' => .{ .up, 3 },
                    'B' => .{ .down, 3 },
                    else => .{ .other, 3 },
                };
            }

            break :blk .{ .other, 1 };
        },
        else => .{ .other, 1 },
    };
}

/// Where the list stands: the line the person is on, and what is ticked.
pub const List = struct {
    ticked: []bool,
    at: usize = 0,

    /// `key` applied; true once the list is answered (accepted, or cancelled with none
    /// ticked).
    pub fn press(list: *List, key: Key) bool {
        std.debug.assert(list.ticked.len > 0);
        std.debug.assert(list.at < list.ticked.len);

        switch (key) {
            .up => list.at = if (list.at == 0) list.ticked.len - 1 else list.at - 1,
            .down => list.at = (list.at + 1) % list.ticked.len,
            .toggle => list.ticked[list.at] = !list.ticked[list.at],
            .accept => return true,
            .cancel => {
                @memset(list.ticked, false);
                return true;
            },
            .other => {},
        }

        return false;
    }
};

/// `titles` drawn under `question`, each ticked as `ticked` starts, until the person accepts;
/// `ticked` holds the answer. Fails, `ticked` as it was given, when stdin is not a terminal
/// that can be put in raw mode.
pub fn ask(question: []const u8, titles: []const []const u8, ticked: []bool) !void {
    std.debug.assert(titles.len > 0);
    std.debug.assert(titles.len == ticked.len);

    if (builtin.os.tag == .windows) {
        return error.NotATerminal;
    }

    const stdin = posix.STDIN_FILENO;
    const before = try posix.tcgetattr(stdin);
    var raw = before;

    raw.lflag.ICANON = false;
    raw.lflag.ECHO = false;
    raw.lflag.ISIG = false;
    raw.lflag.IEXTEN = false;
    raw.iflag.IXON = false;
    raw.iflag.ICRNL = false;
    raw.cc[@backingInt(posix.V.MIN)] = 1;
    raw.cc[@backingInt(posix.V.TIME)] = 0;

    try posix.tcsetattr(stdin, .FLUSH, raw);
    defer posix.tcsetattr(stdin, .FLUSH, before) catch {};

    var list: List = .{
        .ticked = ticked,
    };

    std.debug.print("{s}\n(up and down or j and k to move, space to tick, enter to accept)\n" ++
        "\x1b[?25l", .{question});
    defer std.debug.print("\x1b[?25h", .{});

    draw(titles, &list, true, false);

    var buffer: [64]u8 = undefined;

    while (true) {
        const read = try posix.read(stdin, &buffer);

        if (read == 0) {
            _ = list.press(.cancel);
            break;
        }

        var at: usize = 0;
        var answered = false;

        while (at < read and !answered) {
            const key, const used = key_of(buffer[at..read]);

            at += used;
            answered = list.press(key);
        }

        draw(titles, &list, false, answered);

        if (answered) {
            break;
        }
    }
}

/// The list drawn, over the one drawn before unless `first`; the answered one without the
/// marker.
fn draw(titles: []const []const u8, list: *const List, first: bool, answered: bool) void {
    if (!first) {
        std.debug.print("\x1b[{d}A", .{titles.len});
    }

    for (titles, 0..) |title, index| {
        const marker = if (!answered and index == list.at) ">" else " ";
        const tick = if (list.ticked[index]) "x" else " ";

        std.debug.print("\r\x1b[2K{s} [{s}] {s}\n", .{ marker, tick, title });
    }
}

test "keys: arrows, j and k, space, enter, and the ways to tick none" {
    try std.testing.expectEqual(Key.up, key_of("\x1b[A")[0]);
    try std.testing.expectEqual(@as(usize, 3), key_of("\x1b[Bj")[1]);
    try std.testing.expectEqual(Key.down, key_of("\x1bOB")[0]);
    try std.testing.expectEqual(Key.down, key_of("j")[0]);
    try std.testing.expectEqual(Key.toggle, key_of(" ")[0]);
    try std.testing.expectEqual(Key.accept, key_of("\r")[0]);
    try std.testing.expectEqual(Key.cancel, key_of("\x1b")[0]);
    try std.testing.expectEqual(Key.cancel, key_of("\x03")[0]);
    try std.testing.expectEqual(Key.other, key_of("z")[0]);
}

test "a list starts all ticked, moves round, and ticks none on cancel" {
    var ticked = [_]bool{ true, true, true };
    var list: List = .{
        .ticked = &ticked,
    };

    try std.testing.expect(!list.press(.up));
    try std.testing.expectEqual(@as(usize, 2), list.at);
    try std.testing.expect(!list.press(.toggle));
    try std.testing.expect(!list.press(.down));
    try std.testing.expectEqual(@as(usize, 0), list.at);
    try std.testing.expect(list.press(.accept));
    try std.testing.expectEqualSlices(bool, &.{ true, true, false }, &ticked);
    try std.testing.expect(list.press(.cancel));
    try std.testing.expectEqualSlices(bool, &.{ false, false, false }, &ticked);
}
