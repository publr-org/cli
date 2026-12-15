//! Publr Desktop on this Mac: where it is installed, its newest release, and the steps that
//! put a release in place without a window. `publr desktop install` and Desktop's own
//! updates are this one piece of code, signature check included.
//!
//! A release is the apps repository's `desktop-v<version>` (the repository holds the other
//! apps' releases too), with `Publr-Desktop-<version>-<os>-<cpu>.<ext>` for every platform
//! and one `SHA256SUMS` and `SHA256SUMS.sig` over them, signed with the key Publr's and the
//! command's updates trust. `DESKTOP_RELEASES_LIST`, `DESKTOP_RELEASES_URL` and
//! `DESKTOP_RELEASES_PAGE` change where releases are listed, fetched and shown (for tests).

const std = @import("std");
const builtin = @import("builtin");
const versions = @import("versions.zig");

pub const repository = "publr-org/apps";
/// Desktop's releases among the repository's: `desktop-v0.2.0`.
pub const tag_prefix = "desktop-v";
pub const app_name = "Publr Desktop.app";
/// The Developer ID team Desktop is signed by; a copy signed by any other is refused.
pub const team = "8RHXG5NFYU";
pub const image_bytes_max = 256 << 20;
/// The newest releases first; Desktop's newest is among them unless the other apps made
/// a hundred releases since.
const list_default = "https://api.github.com/repos/" ++ repository ++ "/releases?per_page=100";
const downloads_default = "https://github.com/" ++ repository ++ "/releases/download";
const page_default = "https://github.com/" ++ repository ++ "/releases?q=" ++ tag_prefix;

const Environ = std.process.Environ.Map;

/// The words every agent asks the person in, printed by the command so they are the same
/// everywhere.
pub const invitation =
    \\Publr works best with Publr Desktop: your sites in one window, each admin signed in,
    \\one-click going live. Install it? It adds the app to Applications and the `publr` command.
;

/// Where Desktop is installed: `/Applications/Publr Desktop.app`, else the same in
/// `~/Applications`; null when in neither.
pub fn installed(io: std.Io, arena: std.mem.Allocator, environ: *const Environ) !?[]const u8 {
    const system = "/Applications/" ++ app_name;

    if (exists(io, system)) {
        return system;
    }

    const home = environ.get("HOME") orelse return null;
    const own = try std.fs.path.join(arena, &.{ home, "Applications", app_name });

    return if (exists(io, own)) own else null;
}

/// Desktop's command run by its full path in an account where Desktop never started (it was
/// installed by another macOS account): `~/.local/bin/publr` made a link to it and that folder
/// added to the shell's profile, as Desktop does when it starts (`command_line.zig`) and
/// install.sh does. Only where nothing is there yet (a link to a Desktop gone is replaced);
/// a copy there is Desktop's to replace. Answers the line to tell the person, or null.
pub fn put_on_path(io: std.Io, arena: std.mem.Allocator, environ: *const Environ, self_path: []const u8) ?[]const u8 {
    if (comptime builtin.os.tag != .macos) {
        return null;
    }

    if (std.mem.indexOf(u8, self_path, ".app/Contents/MacOS/") == null) {
        return null;
    }

    const home = environ.get("HOME") orelse return null;
    const cwd = std.Io.Dir.cwd();
    const bin = std.fs.path.join(arena, &.{ home, ".local", "bin" }) catch return null;
    const at = std.fs.path.join(arena, &.{ bin, "publr" }) catch return null;

    // There, and it runs: nothing to do. A link to nothing goes.
    if (cwd.access(io, at, .{})) |_| return null else |_| {}

    var buffer: [std.fs.max_path_bytes]u8 = undefined;

    if (cwd.readLink(io, at, &buffer)) |_| {
        cwd.deleteFile(io, at) catch return null;
    } else |_| {}

    cwd.createDirPath(io, bin) catch return null;
    cwd.symLink(io, self_path, at, .{}) catch return null;

    const profile = add_to_profile(io, arena, environ, home, bin) catch null;

    if (profile) |path| {
        return std.fmt.allocPrint(arena, "publr: {s} now runs Publr Desktop's command; {s} " ++
            "puts it on the PATH, so new terminals find `publr`", .{ at, path }) catch null;
    }

    return std.fmt.allocPrint(arena, "publr: {s} now runs Publr Desktop's command; new " ++
        "terminals find `publr` when {s} is on the PATH", .{ at, bin }) catch null;
}

/// The PATH line install.sh adds, added once to zsh's `.zshrc` or bash's `.bashrc`; one that
/// already names `.local/bin` is left. Answers the profile that has it, or null for another
/// shell.
fn add_to_profile(io: std.Io, arena: std.mem.Allocator, environ: *const Environ, home: []const u8, bin: []const u8) !?[]const u8 {
    const profile_bytes_max = 1 << 20;
    const shell = environ.get("SHELL") orelse return null;
    const name = if (std.mem.endsWith(u8, shell, "/zsh"))
        ".zshrc"
    else if (std.mem.endsWith(u8, shell, "/bash"))
        ".bashrc"
    else
        return null;
    const cwd = std.Io.Dir.cwd();
    const path = try std.fs.path.join(arena, &.{ home, name });
    const text = cwd.readFileAlloc(io, path, arena, .limited(profile_bytes_max)) catch |err| switch (err) {
        error.FileNotFound => "",
        else => return err,
    };

    if (std.mem.indexOf(u8, text, ".local/bin") != null) {
        return path;
    }

    try cwd.writeFile(io, .{
        .sub_path = path,
        .data = try std.fmt.allocPrint(arena, "{s}\n# publr\nexport PATH=\"{s}:$PATH\"\n", .{ text, bin }),
    });

    return path;
}

/// Where the `publr` at `path` came from: Publr Desktop, Homebrew or install.sh; null for
/// any other (one built from source, say). Links are followed, in `path` and in `HOME`.
pub fn origin(io: std.Io, arena: std.mem.Allocator, environ: *const Environ, given: []const u8) ?[]const u8 {
    const cwd = std.Io.Dir.cwd();
    const path = cwd.realPathFileAlloc(io, given, arena) catch given;

    if (std.mem.indexOf(u8, path, ".app/Contents/") != null) {
        return "Publr Desktop";
    }

    if (std.mem.indexOf(u8, path, "/Cellar/") != null or std.mem.indexOf(u8, path, "/homebrew/") != null) {
        return "Homebrew";
    }

    const home_given = environ.get("HOME") orelse return null;
    const home = cwd.realPathFileAlloc(io, home_given, arena) catch home_given;

    if (std.mem.startsWith(u8, path, home) and std.mem.eql(u8, path[home.len..], "/.local/bin/publr")) {
        return "install.sh";
    }

    return null;
}

/// Whether Desktop would be offered here: macOS, and a person at its screen (not over SSH).
pub fn has_screen(environ: *const Environ) bool {
    if (comptime builtin.os.tag != .macos) {
        return false;
    }

    for ([_][]const u8{ "SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY" }) |name| {
        if (environ.get(name) != null) {
            return false;
        }
    }

    return true;
}

/// Where a release can be downloaded by hand.
pub fn page(environ: *const Environ) []const u8 {
    return environ.get("DESKTOP_RELEASES_PAGE") orelse page_default;
}

/// The newest Desktop release's version, from where releases are listed: the highest
/// `desktop-v<version>` that is neither a draft nor a pre-release.
pub fn newest(io: std.Io, arena: std.mem.Allocator, environ: *const Environ) ![]const u8 {
    const url = environ.get("DESKTOP_RELEASES_LIST") orelse list_default;
    var body: std.Io.Writer.Allocating = .init(arena);

    try versions.get(io, url, &body.writer);

    return newest_of(arena, body.written()) orelse error.BadRelease;
}

const Release = struct {
    tag_name: []const u8,
    draft: bool = false,
    prerelease: bool = false,
};

fn newest_of(arena: std.mem.Allocator, listed: []const u8) ?[]const u8 {
    const releases = std.json.parseFromSliceLeaky([]const Release, arena, listed, .{
        .ignore_unknown_fields = true,
    }) catch return null;
    var best: ?[]const u8 = null;
    var best_version: std.SemanticVersion = undefined;

    for (releases) |r| {
        if (r.draft or r.prerelease or !std.mem.startsWith(u8, r.tag_name, tag_prefix)) {
            continue;
        }

        const v = r.tag_name[tag_prefix.len..];
        const parsed = std.SemanticVersion.parse(v) catch continue;

        if (best == null or parsed.order(best_version) == .gt) {
            best = v;
            best_version = parsed;
        }
    }

    return best;
}

/// The disk image of release `version` for this Mac, checked against the release's signed
/// checksums: `error.NotVerified` when it does not match them.
pub fn download(io: std.Io, arena: std.mem.Allocator, environ: *const Environ, version: []const u8) ![]const u8 {
    const name = try std.fmt.allocPrint(arena, "Publr-Desktop-{s}-macos-{s}.dmg", .{ version, cpu() });
    const base = environ.get("DESKTOP_RELEASES_URL") orelse downloads_default;
    var files: [3][]const u8 = undefined;

    for ([_][]const u8{ name, "SHA256SUMS", "SHA256SUMS.sig" }, 0..) |file, i| {
        const url = try std.fmt.allocPrint(arena, "{s}/" ++ tag_prefix ++ "{s}/{s}", .{ base, version, file });
        var body: std.Io.Writer.Allocating = .init(arena);

        try versions.get(io, url, &body.writer);

        if (body.written().len > image_bytes_max) {
            return error.TooBig;
        }

        files[i] = body.written();
    }

    if (versions.verified_file(files[0], name, files[1], files[2])) |problem| {
        std.debug.print("publr: Publr Desktop {s} refused: {s}\n", .{ version, problem });
        return error.NotVerified;
    }

    return files[0];
}

/// What a release needs that this Mac does not have.
pub const Unsupported = struct {
    needs: std.SemanticVersion,
    has: std.SemanticVersion,
};

/// The app in disk image `image` copied to `to` (a folder that does not exist yet), with no
/// window: attached hidden in `work`, copied, detached. The copy is kept only when Publr's
/// Developer ID signs every part of it and every program in it opens on this Mac; else it is
/// removed, and `error.NeedsNewerMacOS` fills `unsupported`.
pub fn unpack(
    io: std.Io,
    arena: std.mem.Allocator,
    image: []const u8,
    work: []const u8,
    to: []const u8,
    unsupported: *?Unsupported,
) !void {
    const cwd = std.Io.Dir.cwd();

    try cwd.deleteTree(io, work);
    try cwd.createDirPath(io, work);
    defer cwd.deleteTree(io, work) catch {};

    const dmg = try std.fs.path.join(arena, &.{ work, "update.dmg" });

    try cwd.writeFile(io, .{
        .sub_path = dmg,
        .data = image,
    });

    const mount = try std.fs.path.join(arena, &.{ work, "mount" });

    try cwd.createDirPath(io, mount);
    try run_checked(io, &.{ "/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount, dmg });
    try cwd.deleteTree(io, to);

    const copied = run_checked(io, &.{ "/usr/bin/ditto", try std.fs.path.join(arena, &.{ mount, app_name }), to });

    run_checked(io, &.{ "/usr/bin/hdiutil", "detach", "-quiet", "-force", mount }) catch {};
    try copied;
    errdefer cwd.deleteTree(io, to) catch {};

    // Signed by Publr's Developer ID, every part of it, or not taken.
    try run_checked(io, &.{
        "/usr/bin/codesign",                                                             "--verify", "--deep", "--strict",
        "-R=anchor apple generic and certificate leaf[subject.OU] = \"" ++ team ++ "\"", to,
    });

    // Built for a newer macOS than this Mac's, it would not open: kept out.
    try supported(io, arena, to, unsupported);
}

/// `/Applications/.Publr Desktop<suffix>.app` for `/Applications/Publr Desktop.app`: hidden,
/// on the same disk, so a rename swaps it.
pub fn sibling(gpa: std.mem.Allocator, bundle: []const u8, suffix: []const u8) ![]const u8 {
    const parent = std.fs.path.dirname(bundle) orelse return error.NoBundle;
    const base = std.fs.path.basename(bundle);
    const stem = if (std.mem.endsWith(u8, base, ".app")) base[0 .. base.len - 4] else base;

    return std.fmt.allocPrint(gpa, "{s}/.{s}{s}.app", .{ parent, stem, suffix });
}

fn exists(io: std.Io, path: []const u8) bool {
    std.Io.Dir.cwd().access(io, path, .{}) catch return false;

    return true;
}

fn cpu() []const u8 {
    return switch (builtin.cpu.arch) {
        .aarch64 => "aarch64",
        .x86_64 => "x86_64",
        else => "unsupported",
    };
}

fn run_checked(io: std.Io, argv: []const []const u8) !void {
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .inherit,
    });
    const term = try child.wait(io);

    if (!versions.succeeded(term)) {
        return error.CommandFailed;
    }
}

/// Every program in `app` (`Contents/MacOS`) opens on this Mac: none needs a newer macOS than
/// it runs. Read from the programs themselves, as macOS does when it opens them, not from
/// Info.plist, which a build can get wrong.
fn supported(io: std.Io, arena: std.mem.Allocator, app: []const u8, unsupported: *?Unsupported) !void {
    const has = try macos_version();
    const programs = try std.fs.path.join(arena, &.{ app, "Contents", "MacOS" });
    var dir = try std.Io.Dir.cwd().openDir(io, programs, .{
        .iterate = true,
    });
    defer dir.close(io);
    var it = dir.iterate();

    while (try it.next(io)) |entry| {
        if (entry.kind != .file) {
            continue;
        }

        const bytes = try dir.readFileAlloc(io, entry.name, arena, .limited(image_bytes_max));
        const needs = minimum_of(bytes) orelse continue;

        if (needs.order(has) == .gt) {
            unsupported.* = .{
                .needs = needs,
                .has = has,
            };
            return error.NeedsNewerMacOS;
        }
    }
}

/// This Mac's macOS version (`kern.osproductversion`: 26.2).
fn macos_version() !std.SemanticVersion {
    if (comptime builtin.os.tag != .macos) {
        return error.UnknownMacOS;
    }

    var buffer: [32]u8 = undefined;
    var len: usize = buffer.len;

    if (std.c.sysctlbyname("kern.osproductversion", &buffer, &len, null, 0) != 0) {
        return error.UnknownMacOS;
    }

    const text = std.mem.sliceTo(buffer[0..len], 0);

    return parse_macos(text) orelse error.UnknownMacOS;
}

/// `26`, `26.2` or `26.2.1` as a version, the parts left out zero.
fn parse_macos(text: []const u8) ?std.SemanticVersion {
    var parts = std.mem.splitScalar(u8, text, '.');
    var numbers: [3]usize = .{ 0, 0, 0 };

    for (&numbers) |*n| {
        const part = parts.next() orelse break;

        n.* = std.fmt.parseInt(usize, part, 10) catch return null;
    }

    return .{
        .major = numbers[0],
        .minor = numbers[1],
        .patch = numbers[2],
    };
}

/// The oldest macOS a 64-bit Mach-O program opens on (LC_BUILD_VERSION, or the older
/// LC_VERSION_MIN_MACOSX); null for anything else.
fn minimum_of(bytes: []const u8) ?std.SemanticVersion {
    const header_len = 32;

    if (bytes.len < header_len) {
        return null;
    }

    if (std.mem.readInt(u32, bytes[0..4], .little) != 0xfeedfacf) {
        return null;
    }

    const commands = std.mem.readInt(u32, bytes[16..20], .little);
    var at: usize = header_len;

    for (0..commands) |_| {
        if (at + 16 > bytes.len) {
            return null;
        }

        const command = std.mem.readInt(u32, bytes[at..][0..4], .little);
        const size = std.mem.readInt(u32, bytes[at + 4 ..][0..4], .little);
        const encoded = switch (command) {
            0x32 => std.mem.readInt(u32, bytes[at + 12 ..][0..4], .little),
            0x24 => std.mem.readInt(u32, bytes[at + 8 ..][0..4], .little),
            else => null,
        };

        if (encoded) |v| {
            return .{
                .major = v >> 16,
                .minor = (v >> 8) & 0xff,
                .patch = v & 0xff,
            };
        }

        if (size < 8) {
            return null;
        }

        at += size;
    }

    return null;
}

test newest_of {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const listed =
        \\[{"tag_name":"design-v0.9.0"},{"tag_name":"desktop-v0.3.0","draft":true},
        \\ {"tag_name":"desktop-v0.2.1-beta","prerelease":true},{"tag_name":"desktop-v0.2.0"},
        \\ {"tag_name":"desktop-v0.10.0"},{"tag_name":"desktop-vx"}]
    ;

    try std.testing.expectEqualStrings("0.10.0", newest_of(arena.allocator(), listed).?);
    try std.testing.expect(newest_of(arena.allocator(), "[]") == null);
}

test sibling {
    const gpa = std.testing.allocator;
    const got = try sibling(gpa, "/Applications/Publr Desktop.app", ".new");
    defer gpa.free(got);

    try std.testing.expectEqualStrings("/Applications/.Publr Desktop.new.app", got);
}

test "a program's minimum macOS is read from its build version" {
    var bytes: [56]u8 = @splat(0);

    std.mem.writeInt(u32, bytes[0..4], 0xfeedfacf, .little);
    std.mem.writeInt(u32, bytes[16..20], 1, .little);
    std.mem.writeInt(u32, bytes[32..36], 0x32, .little);
    std.mem.writeInt(u32, bytes[36..40], 24, .little);
    std.mem.writeInt(u32, bytes[44..48], (26 << 16) | (7 << 8) | 2, .little);

    const needs = minimum_of(&bytes).?;

    try std.testing.expectEqual(@as(usize, 26), needs.major);
    try std.testing.expectEqual(@as(usize, 7), needs.minor);
    try std.testing.expect(needs.order(parse_macos("26.2").?) == .gt);
    try std.testing.expect(parse_macos("15.0").?.order(parse_macos("26.2").?) == .lt);
    try std.testing.expect(minimum_of("not a program") == null);
}
