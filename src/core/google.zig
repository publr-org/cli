//! Signing in to Google for a site behind a Google proxy (`gate.zig`): OAuth with PKCE in the
//! browser, back through a one-off listener on 127.0.0.1 as `cloud login` does. The client is
//! the site owner's: a Desktop app client in the proxy's Google project, allowed at the proxy,
//! given once to `publr login --google-client` and kept with the gate. The command carries none.
const std = @import("std");
const cloud_login = @import("cloud_login.zig");
const gate = @import("gate.zig");
const login = @import("login.zig");

const authorize_url = "https://accounts.google.com/o/oauth2/v2/auth";
const token_url = "https://oauth2.googleapis.com/token";

/// A Desktop app client of the site owner's Google project.
pub const Client = struct {
    id: []const u8,
    secret: []const u8,
};

pub const Renewed = struct {
    id_token: []const u8,
    expires_in_s: i64,
};

const Answer = struct {
    id_token: []const u8 = "",
    refresh_token: []const u8 = "",
    expires_in: i64 = 0,
};

/// The browser opened on Google's sign-in; the gate for `address` kept once it comes back.
/// `out`, when given, is told where the sign-in is (`publr mcp` keeps its output for its
/// client and passes none).
pub fn sign_in(
    init: std.process.Init,
    out: ?*std.Io.Writer,
    address: []const u8,
    client: Client,
) !void {
    std.debug.assert(address.len > 0);
    std.debug.assert(client.id.len > 0);
    std.debug.assert(client.secret.len > 0);

    const arena = init.arena.allocator();
    const encoder = std.base64.url_safe_no_pad.Encoder;
    var verifier_bytes: [32]u8 = undefined;
    var state_bytes: [16]u8 = undefined;

    init.io.random(&verifier_bytes);
    init.io.random(&state_bytes);

    var verifier_text: [64]u8 = undefined;
    var challenge_text: [64]u8 = undefined;
    var state_text: [32]u8 = undefined;
    var digest: [32]u8 = undefined;
    const verifier = encoder.encode(&verifier_text, &verifier_bytes);

    std.crypto.hash.sha2.Sha256.hash(verifier, &digest, .{});

    const challenge = encoder.encode(&challenge_text, &digest);
    const state = encoder.encode(&state_text, &state_bytes);
    const loopback = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try loopback.listen(init.io, .{
        .reuse_address = true,
    });
    defer listener.deinit(init.io);

    const port = listener.socket.address.getPort();
    const back = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/callback", .{port});
    const escaped_back = std.fmt.alt(std.Uri.Component{
        .raw = back,
    }, .formatEscaped);
    const page = try std.fmt.allocPrint(arena, "{s}?response_type=code&client_id={s}" ++
        "&redirect_uri={f}&scope=openid%20email&access_type=offline&prompt=consent" ++
        "&code_challenge={s}&code_challenge_method=S256&state={s}", .{
        authorize_url,
        client.id,
        escaped_back,
        challenge,
        state,
    });

    if (out) |writer| {
        try writer.print("{s} is behind Google: sign in in the browser: {s}\n", .{ address, page });
        try writer.flush();
    }

    login.open_browser(init, page);

    const code = try cloud_login.code_from(init.io, arena, &listener, state, "Signed in to Google");
    const form = try std.fmt.allocPrint(arena, "grant_type=authorization_code&code={s}" ++
        "&code_verifier={s}&client_id={s}&client_secret={s}&redirect_uri={f}", .{
        code,
        verifier,
        client.id,
        client.secret,
        escaped_back,
    });
    const answer = try exchanged(init.io, arena, form);

    if (answer.refresh_token.len == 0 or answer.id_token.len == 0) {
        return error.Refused;
    }

    const now_ms = std.Io.Timestamp.now(init.io, .real).toMilliseconds();

    try gate.put(gate.where_of(init), .{
        .address = address,
        .client_id = client.id,
        .client_secret = client.secret,
        .refresh_token = answer.refresh_token,
        .id_token = answer.id_token,
        .expires_s = @divTrunc(now_ms, std.time.ms_per_s) + answer.expires_in,
    });
}

/// A new ID token for a kept refresh token; `Refused` when Google no longer takes it (the
/// person signed out, or was removed).
pub fn renewed(
    io: std.Io,
    arena: std.mem.Allocator,
    client: Client,
    refresh_token: []const u8,
) !Renewed {
    std.debug.assert(refresh_token.len > 0);
    std.debug.assert(client.id.len > 0);
    std.debug.assert(client.secret.len > 0);

    const escaped = std.fmt.alt(std.Uri.Component{
        .raw = refresh_token,
    }, .formatEscaped);
    const form = try std.fmt.allocPrint(arena, "grant_type=refresh_token&refresh_token={f}" ++
        "&client_id={s}&client_secret={s}", .{ escaped, client.id, client.secret });
    const answer = try exchanged(io, arena, form);

    if (answer.id_token.len == 0 or answer.expires_in <= 0) {
        return error.Refused;
    }

    return .{
        .id_token = answer.id_token,
        .expires_in_s = answer.expires_in,
    };
}

fn exchanged(io: std.Io, arena: std.mem.Allocator, form: []const u8) !Answer {
    std.debug.assert(form.len > 0);
    std.debug.assert(token_url.len > 0);

    var client: std.http.Client = .{
        .allocator = arena,
        .io = io,
    };
    defer client.deinit();

    var body: std.Io.Writer.Allocating = .init(arena);
    const result = try client.fetch(.{
        .location = .{
            .url = token_url,
        },
        .method = .POST,
        .payload = form,
        .keep_alive = false,
        .headers = .{
            .content_type = .{
                .override = "application/x-www-form-urlencoded",
            },
        },
        .response_writer = &body.writer,
    });

    if (result.status != .ok) {
        return error.Refused;
    }

    return std.json.parseFromSliceLeaky(Answer, arena, body.written(), .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
}
