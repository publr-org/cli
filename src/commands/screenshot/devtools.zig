//! A page drawn by a Chromium-family browser and captured over its DevTools protocol: the
//! browser started headless with a debugging port of its own on this computer, the page's
//! target found at `/json/list`, then spoken to over a WebSocket. The viewport is set as a
//! device's (headless windows are never narrower than 500px, a phone's page is), the colour
//! scheme too, then the page is loaded, given a moment for its scripts, and captured: the
//! window's height, or the whole page.
const std = @import("std");

pub const Shot = struct {
    url: []const u8,
    width: u32,
    height: u32,
    dark: bool,
    /// The whole page, however tall, not only the window.
    full: bool,
};

/// No parameters: `{}`, where an empty tuple would be `[]`.
const Empty = struct {};

/// How long the browser has to open its port, and a page to load.
const start_wait_ms: u32 = 10_000;
const load_wait_ms: u32 = 20_000;
/// After the page loaded: its scripts and fonts settle.
const settle_ms: u32 = 800;
const poll_ms: u32 = 100;
/// A captured page, base64, at most: a whole page 16384px tall.
const message_bytes_max: u32 = 96 << 20;
const head_bytes_max: u32 = 16 << 10;

pub const Error = error{
    BrowserDidNotStart,
    PageDidNotLoad,
    BrowserRefused,
    BrowserClosed,
};

/// The PNG's bytes. `browser` is started and stopped here, in `profile`.
pub fn capture(init: std.process.Init, browser: []const u8, profile: []const u8, shot: Shot) ![]const u8 {
    std.debug.assert(shot.width > 0 and shot.height > 0);
    std.debug.assert(shot.url.len > 0);

    const arena = init.arena.allocator();
    const port = try free_port(init.io);
    var child = try std.process.spawn(init.io, .{
        .argv = &.{
            browser,
            "--headless=new",
            "--hide-scrollbars",
            "--no-first-run",
            "--no-default-browser-check",
            try std.fmt.allocPrint(arena, "--remote-debugging-port={d}", .{port}),
            try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{profile}),
            "about:blank",
        },
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    defer {
        child.kill(init.io);
    }

    const path = try page_socket(init, port);
    var socket = try Socket.open(init.io, port, path);
    defer socket.close();

    try socket.started(path, port);

    return drive(arena, &socket, shot);
}

fn drive(arena: std.mem.Allocator, socket: *Socket, shot: Shot) ![]const u8 {
    std.debug.assert(shot.width > 0);

    _ = try socket.call(arena, "Emulation.setDeviceMetricsOverride", .{
        .width = shot.width,
        .height = shot.height,
        .deviceScaleFactor = 1,
        .mobile = shot.width < 768,
    });
    _ = try socket.call(arena, "Emulation.setEmulatedMedia", .{
        .features = &[_]struct { name: []const u8, value: []const u8 }{.{
            .name = "prefers-color-scheme",
            .value = if (shot.dark) "dark" else "light",
        }},
    });
    _ = try socket.call(arena, "Page.enable", Empty{});
    _ = try socket.call(arena, "Page.navigate", .{
        .url = shot.url,
    });
    try socket.wait_for(arena, "Page.loadEventFired");
    try socket.io.sleep(.fromMilliseconds(settle_ms), .awake);

    var height = shot.height;

    if (shot.full) {
        const metrics = try socket.call(arena, "Page.getLayoutMetrics", Empty{});
        const content = metrics.object.get("cssContentSize") orelse {
            std.debug.print("publr: the browser gave no page size\n", .{});
            return error.BrowserRefused;
        };
        const tall = content.object.get("height") orelse return error.BrowserRefused;

        height = @max(shot.height, @as(u32, @intFromFloat(@min(16384.0, number_of(tall)))));
    }

    const captured = try socket.call(arena, "Page.captureScreenshot", .{
        .format = "png",
        .captureBeyondViewport = shot.full,
        .clip = .{
            .x = 0,
            .y = 0,
            .width = shot.width,
            .height = height,
            .scale = 1,
        },
    });
    const data = (captured.object.get("data") orelse return error.BrowserRefused).string;
    const decoder = std.base64.standard.Decoder;
    const png = try arena.alloc(u8, try decoder.calcSizeForSlice(data));

    try decoder.decode(png, data);
    std.debug.assert(png.len > 8);

    return png;
}

fn number_of(value: std.json.Value) f64 {
    return switch (value) {
        .float => |float| float,
        .integer => |integer| @floatFromInt(integer),
        else => 0,
    };
}

/// A port nobody listens on, as the system picks one.
fn free_port(io: std.Io) !u16 {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(io, .{
        .reuse_address = true,
    });
    defer listener.deinit(io);

    const port = listener.socket.address.getPort();

    std.debug.assert(port > 0);

    return port;
}

/// The path of the first page's DevTools socket, asked of `/json/list` until the browser
/// answers.
fn page_socket(init: std.process.Init, port: u16) ![]const u8 {
    std.debug.assert(port > 0);

    const arena = init.arena.allocator();
    var waited: u32 = 0;

    while (waited < start_wait_ms) : (waited += poll_ms) {
        if (try list_pages(arena, init.io, port)) |path| {
            return path;
        }

        try init.io.sleep(.fromMilliseconds(poll_ms), .awake);
    }

    return error.BrowserDidNotStart;
}

fn list_pages(arena: std.mem.Allocator, io: std.Io, port: u16) !?[]const u8 {
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", port);
    const stream = address.connect(io, .{
        .mode = .stream,
    }) catch return null;
    defer stream.close(io);

    var write_buffer: [256]u8 = undefined;
    var writer = stream.writer(io, &write_buffer);

    try writer.interface.print("GET /json/list HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\n" ++
        "Connection: close\r\n\r\n", .{port});
    try writer.interface.flush();

    var read_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    // The browser keeps the connection open whatever it is asked: the body is read by its
    // length.
    var body_len: ?u32 = null;

    while (true) {
        const line = reader.interface.takeDelimiterInclusive('\n') catch return null;

        if (std.mem.eql(u8, line, "\r\n")) {
            break;
        }

        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;

        if (std.ascii.eqlIgnoreCase(line[0..colon], "content-length")) {
            const value = std.mem.trim(u8, line[colon + 1 ..], " \r\n");

            body_len = std.fmt.parseInt(u32, value, 10) catch return null;
        }
    }

    const len = body_len orelse return null;

    if (len > head_bytes_max * 8) {
        return null;
    }

    const body = try arena.alloc(u8, len);

    reader.interface.readSliceAll(body) catch return null;

    const listed = std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{}) catch return null;

    if (listed != .array) {
        return null;
    }

    for (listed.array.items) |target| {
        const kind = target.object.get("type") orelse continue;
        const socket_url = target.object.get("webSocketDebuggerUrl") orelse continue;

        if (kind == .string and std.mem.eql(u8, kind.string, "page") and socket_url == .string) {
            const after_host = std.mem.indexOfPos(u8, socket_url.string, "ws://".len, "/") orelse continue;

            return socket_url.string[after_host..];
        }
    }

    return null;
}

/// A WebSocket to the browser, as a client: text frames out, masked; frames in, whole.
const Socket = struct {
    io: std.Io,
    stream: std.Io.net.Stream,
    write_buffer: [4096]u8 = undefined,
    read_buffer: [64 << 10]u8 = undefined,
    writer: std.Io.net.Stream.Writer = undefined,
    reader: std.Io.net.Stream.Reader = undefined,
    next_id: u32 = 0,

    fn open(io: std.Io, port: u16, path: []const u8) !Socket {
        std.debug.assert(path.len > 0 and path[0] == '/');

        const address = try std.Io.net.IpAddress.parse("127.0.0.1", port);

        return .{
            .io = io,
            .stream = try address.connect(io, .{
                .mode = .stream,
            }),
        };
    }

    fn close(socket: *Socket) void {
        socket.stream.close(socket.io);
    }

    fn started(socket: *Socket, path: []const u8, port: u16) !void {
        socket.writer = socket.stream.writer(socket.io, &socket.write_buffer);
        socket.reader = socket.stream.reader(socket.io, &socket.read_buffer);

        try socket.writer.interface.print("GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\n" ++
            "Upgrade: websocket\r\nConnection: Upgrade\r\n" ++
            "Sec-WebSocket-Key: cHVibHItc2NyZWVuc2hvdA==\r\nSec-WebSocket-Version: 13\r\n\r\n", .{ path, port });
        try socket.writer.interface.flush();

        const status = try socket.reader.interface.takeDelimiterInclusive('\n');

        if (std.mem.indexOf(u8, status, " 101 ") == null) {
            std.debug.print("publr: the browser's DevTools answered {s}", .{status});
            return error.BrowserRefused;
        }

        while (true) {
            const line = try socket.reader.interface.takeDelimiterInclusive('\n');

            if (std.mem.eql(u8, line, "\r\n")) {
                break;
            }
        }
    }

    /// A command, and its answer's `result`; a refusal is an error.
    fn call(socket: *Socket, arena: std.mem.Allocator, method: []const u8, params: anytype) !std.json.Value {
        std.debug.assert(method.len > 0);

        socket.next_id += 1;

        const id = socket.next_id;
        const text = try std.json.Stringify.valueAlloc(arena, .{
            .id = id,
            .method = method,
            .params = params,
        }, .{});

        try socket.send(text);

        while (true) {
            const message = try socket.receive(arena);
            const said = std.json.parseFromSliceLeaky(std.json.Value, arena, message, .{}) catch continue;
            const answered = said.object.get("id") orelse continue;

            if (answered != .integer or answered.integer != id) {
                continue;
            }

            if (said.object.get("error") != null) {
                std.debug.print("publr: the browser refused {s}: {s}\n", .{ method, message });
                return error.BrowserRefused;
            }

            return said.object.get("result") orelse .null;
        }
    }

    /// Messages read until the event `method` comes.
    fn wait_for(socket: *Socket, arena: std.mem.Allocator, method: []const u8) !void {
        std.debug.assert(method.len > 0);

        var heard: u32 = 0;

        while (heard < 10_000) : (heard += 1) {
            const message = try socket.receive(arena);

            if (std.mem.indexOf(u8, message, method) != null) {
                return;
            }
        }

        return error.PageDidNotLoad;
    }

    fn send(socket: *Socket, text: []const u8) !void {
        std.debug.assert(text.len < message_bytes_max);

        const out = &socket.writer.interface;

        try out.writeByte(0x81);

        if (text.len < 126) {
            try out.writeByte(0x80 | @as(u8, @intCast(text.len)));
        } else if (text.len <= 0xffff) {
            try out.writeByte(0x80 | 126);
            try out.writeInt(u16, @intCast(text.len), .big);
        } else {
            try out.writeByte(0x80 | 127);
            try out.writeInt(u64, text.len, .big);
        }

        // A zero mask: masked as the protocol asks, each byte as it is.
        try out.writeAll(&.{ 0, 0, 0, 0 });
        try out.writeAll(text);
        try out.flush();
    }

    /// One whole message, its fragments joined; a closed socket is an error.
    fn receive(socket: *Socket, arena: std.mem.Allocator) ![]const u8 {
        var message: std.ArrayList(u8) = .empty;
        const in = &socket.reader.interface;

        while (true) {
            const head = try in.takeArray(2);
            const final = head[0] & 0x80 != 0;
            const opcode = head[0] & 0x0f;
            var len: u64 = head[1] & 0x7f;

            if (len == 126) {
                len = try in.takeInt(u16, .big);
            } else if (len == 127) {
                len = try in.takeInt(u64, .big);
            }

            if (head[1] & 0x80 != 0 or message.items.len + len > message_bytes_max) {
                std.debug.print("publr: the browser sent a frame it may not\n", .{});
                return error.BrowserRefused;
            }

            if (opcode == 0x8) {
                return error.BrowserClosed;
            }

            const at = message.items.len;

            try message.resize(arena, at + @as(usize, @intCast(len)));
            try in.readSliceAll(message.items[at..]);

            // Control frames (ping, pong) between a message's fragments are not its text.
            if (opcode >= 0x8) {
                message.shrinkRetainingCapacity(at);
                continue;
            }

            if (final) {
                return message.items;
            }
        }
    }
};
