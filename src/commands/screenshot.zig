//! `publr screenshot`: a page of a site on this computer, or of one of its branches, as a PNG,
//! for an agent to see what it built. A Chromium-family browser on this computer draws it,
//! headless, in a profile of its own (one already open is left alone): Chrome, Chromium,
//! Edge or Brave, or the one `PUBLR_BROWSER` names (`screenshot/devtools.zig`). The window's
//! height, or with `--full` the whole page; light unless `--dark`, whatever this computer's
//! look is. The file's path is printed.
const std = @import("std");
const builtin = @import("builtin");
const devtools = @import("screenshot/devtools.zig");

const usage =
    \\usage: publr screenshot [<name>] [<path>] [--env <branch>] [--width <px>] [--height <px>]
    \\                        [--dark] [--full] [--out <file.png>]
    \\
;

pub const Target = struct {
    /// The site's own address (`http://shop.localhost`).
    site_url: []const u8,
    /// Its name, for the file's.
    site_name: []const u8,
    /// A branch of it: the page as the branch shows it.
    env: ?[]const u8 = null,
};

const Asked = struct {
    path: []const u8 = "/",
    width: u32 = 1280,
    height: u32 = 900,
    dark: bool = false,
    full: bool = false,
    out: ?[]const u8 = null,
};

const width_max: u32 = 4096;
const height_max: u32 = 16384;

/// Where each browser is on macOS, in the order they are tried.
const mac_browsers = [_][]const u8{
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    "/Applications/Chromium.app/Contents/MacOS/Chromium",
    "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge",
    "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
};
/// Their names on a `PATH` elsewhere.
const path_browsers = [_][]const u8{
    "google-chrome",
    "google-chrome-stable",
    "chromium",
    "chromium-browser",
    "microsoft-edge",
    "brave-browser",
};

/// `rest` is what follows `screenshot` but the site's name, which the caller took.
pub fn run(
    init: std.process.Init,
    out: *std.Io.Writer,
    rest: []const []const u8,
    target: Target,
) !u8 {
    std.debug.assert(target.site_url.len > 0);

    const arena = init.arena.allocator();
    const asked = parse(rest) catch {
        std.debug.print("{s}", .{usage});
        return 2;
    };
    const browser = try find_browser(init) orelse {
        std.debug.print("publr: no Chrome, Chromium, Edge or Brave found to take it; install " ++
            "one, or name one with PUBLR_BROWSER=<path>\n", .{});
        return 1;
    };
    const branch_part = if (target.env) |branch| try std.fmt.allocPrint(arena, "/branches/{s}", .{branch}) else "";
    const url = try std.mem.concat(arena, u8, &.{ target.site_url, branch_part, asked.path });
    const file = asked.out orelse try default_file(init, target, asked);
    const absolute = try std.fs.path.resolve(arena, &.{ try std.process.currentPathAlloc(init.io, arena), file });

    std.debug.assert(std.fs.path.isAbsolute(absolute));

    if (!try take(init, browser, url, absolute, asked)) {
        std.debug.print("publr: {s} did not take a screenshot of {s}\n", .{ browser, url });
        return 1;
    }

    try out.print("{s}\n", .{absolute});
    return 0;
}

fn parse(rest: []const []const u8) !Asked {
    var asked: Asked = .{};
    var index: u32 = 0;

    while (index < rest.len) : (index += 1) {
        const word = rest[index];

        if (std.mem.eql(u8, word, "--dark")) {
            asked.dark = true;
            continue;
        }

        if (std.mem.eql(u8, word, "--full")) {
            asked.full = true;
            continue;
        }

        if (word.len > 0 and word[0] == '/') {
            asked.path = word;
            continue;
        }

        if (index + 1 >= rest.len) {
            return error.Usage;
        }

        const value = rest[index + 1];

        index += 1;

        if (std.mem.eql(u8, word, "--width")) {
            asked.width = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, word, "--height")) {
            asked.height = try std.fmt.parseInt(u32, value, 10);
        } else if (std.mem.eql(u8, word, "--out")) {
            asked.out = value;
        } else {
            return error.Usage;
        }
    }

    if (asked.width == 0 or asked.width > width_max or asked.height == 0 or asked.height > height_max) {
        return error.Usage;
    }

    return asked;
}

/// The first browser found: `PUBLR_BROWSER`, then the usual places.
fn find_browser(init: std.process.Init) !?[]const u8 {
    if (init.environ_map.get("PUBLR_BROWSER")) |named| {
        if (named.len > 0) {
            return named;
        }
    }

    if (builtin.os.tag == .macos) {
        for (mac_browsers) |path| {
            if (exists(init, path)) {
                return path;
            }
        }

        return null;
    }

    const search = init.environ_map.get("PATH") orelse return null;
    var folders = std.mem.tokenizeScalar(u8, search, std.fs.path.delimiter);

    while (folders.next()) |folder| {
        for (path_browsers) |name| {
            const path = try std.fs.path.join(init.arena.allocator(), &.{ folder, name });

            if (exists(init, path)) {
                return path;
            }
        }
    }

    return null;
}

fn exists(init: std.process.Init, path: []const u8) bool {
    std.Io.Dir.cwd().access(init.io, path, .{}) catch return false;
    return true;
}

/// `publr-<site>[-<branch>]-<width>.png` in the system's folder for passing files.
fn default_file(init: std.process.Init, target: Target, asked: Asked) ![]const u8 {
    const folder = init.environ_map.get("TMPDIR") orelse "/tmp";
    const name = try std.fmt.allocPrint(init.arena.allocator(), "publr-{s}{s}{s}-{d}.png", .{
        target.site_name,
        if (target.env != null) "-" else "",
        target.env orelse "",
        asked.width,
    });

    return std.fs.path.join(init.arena.allocator(), &.{ folder, name });
}

/// The page captured into `file`, in a fresh profile beside it, removed after.
fn take(init: std.process.Init, browser: []const u8, url: []const u8, file: []const u8, asked: Asked) !bool {
    std.debug.assert(url.len > 0);
    std.debug.assert(std.fs.path.isAbsolute(file));

    const arena = init.arena.allocator();
    const profile = try std.fmt.allocPrint(arena, "{s}.profile", .{file});
    const cwd = std.Io.Dir.cwd();
    defer cwd.deleteTree(init.io, profile) catch |err| {
        std.debug.print("publr: {s} not removed: {t}\n", .{ profile, err });
    };

    const png = devtools.capture(init, browser, profile, .{
        .url = url,
        .width = asked.width,
        .height = asked.height,
        .dark = asked.dark,
        .full = asked.full,
    }) catch |err| {
        std.debug.print("publr: the browser did not draw {s}: {t}\n", .{ url, err });
        return false;
    };

    try cwd.writeFile(init.io, .{
        .sub_path = file,
        .data = png,
    });

    return true;
}
