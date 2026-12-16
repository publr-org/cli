//! `publr cloud login` (and `publr deploy` when not signed in yet): this computer signed in to
//! the person's Publr Cloud account by a link they open on any device and approve (OAuth's
//! device authorization grant, RFC 8628), so it works on a server or over SSH too. AI tools
//! (`cloud_tools.zig`) sign in as Publr Desktop does (`cloud/docs/projects.md`, "Apps signed
//! in to an account"): OAuth with PKCE in this computer's browser, back through a one-off
//! listener on 127.0.0.1 (`signed_in_as`). The token is kept with the CLI's others, under
//! the dashboard's address; `cloud deploy` takes it from there.
//! Desktop keeps its sign-in in the same place: signing in or out in either does it for both.
const std = @import("std");
const api = @import("publr_api");
const Config = @import("config.zig").Config;
const credentials = @import("credentials.zig");
const login = @import("login.zig");
const remote = @import("remote.zig");

pub const token_variable = "PUBLR_CLOUD_TOKEN";
pub const dashboard_variable = "PUBLR_CLOUD";
pub const dashboard_default = "https://cloud.publr.app";

const client_id = "publr-cli";
const scope = "account";
/// Requests to the listener that are not the callback (a favicon) are answered and waited
/// past, this many at most.
const callback_tries_max: u32 = 8;
const request_bytes_max: u32 = 8 << 10;

const back_page =
    \\<!doctype html><meta charset=utf-8><title>Publr</title>
    \\<body style="margin:0;height:100vh;display:grid;place-items:center;
    \\font:15px -apple-system,system-ui,sans-serif;color:#222"><div style="text-align:center">
    \\<p style="font-size:18px;font-weight:600;margin:0 0 8px">{s}</p>
    \\<p style="margin:0;color:#777">{s}</p></div>
;

/// The dashboard this computer uses: `$PUBLR_CLOUD`, else Publr Cloud's.
pub fn dashboard_of(environ: *const std.process.Environ.Map) []const u8 {
    const given = std.mem.trimEnd(u8, environ.get(dashboard_variable) orelse "", "/");

    return if (given.len > 0) given else dashboard_default;
}

/// The email of the Cloud account this computer is signed in to, from the terminal or from
/// Publr Desktop (one sign-in, kept once); empty when it is not signed in.
pub fn account(config: *const Config) ![]const u8 {
    const kept = try credentials.find_at(.{
        .io = config.io,
        .arena = config.arena,
        .environ = config.environ,
    }, .person, dashboard_of(config.environ)) orelse return "";

    return kept.email;
}

/// The account's token for `dashboard`: `PUBLR_CLOUD_TOKEN`, else the one `cloud login` kept.
pub fn token_for(init: std.process.Init, dashboard: []const u8, variable: []const u8) !?[]const u8 {
    std.debug.assert(dashboard.len > 0);
    std.debug.assert(variable.len > 0);

    if (init.environ_map.get(variable)) |token| {
        return token;
    }

    const kept = try credentials.find(init, dashboard) orelse return null;

    return if (std.mem.eql(u8, kept.scope, scope)) kept.token else null;
}

pub fn run(init: std.process.Init, out: *std.Io.Writer, dashboard: []const u8) !u8 {
    std.debug.assert(dashboard.len > 0);
    std.debug.assert(!std.mem.endsWith(u8, dashboard, "/"));

    const arena = init.arena.allocator();
    const token = signed_in(init, arena, out, dashboard) catch |err| {
        std.debug.print("publr cloud login: {s}\n", .{switch (err) {
            error.Denied => "the sign-in was denied on the link",
            error.Expired => "nobody approved the link within ten minutes; run it again",
            error.Refused => "Publr Cloud did not take the sign-in; try again",
            else => @errorName(err),
        }});
        return 1;
    };
    const email = account_email(init, arena, dashboard, token) catch "";

    try credentials.put(init, .{
        .address = dashboard,
        .token = token,
        .email = email,
        .scope = scope,
    });
    const as = if (email.len > 0) " as " else "";

    try out.print("Signed in to {s}{s}{s}.\n", .{
        dashboard,
        as,
        email,
    });

    return 0;
}

/// Who signs in at Cloud's approve page: this command for the account, or the AI tools on
/// this computer for every project (`cloud_tools.zig`).
pub const Client = struct {
    id: []const u8,
    /// More of the query, from `&`, already escaped: the tools' device name.
    more: []const u8 = "",
    /// What the browser's page says once the person said yes.
    done: []const u8 = "Signed in to Publr Cloud",
};

/// What Cloud answers a sign-in by link (RFC 8628): the link the person opens, and the code
/// this computer asks again with.
const Asked = struct {
    device_code: []const u8,
    user_code: []const u8,
    verification_uri_complete: []const u8,
    expires_in: u32,
    interval: u32,
};

/// Cloud's sign-in by link: the person opens it wherever they are (this computer's browser
/// when it has one, their phone or laptop when the command runs on a server or over SSH)
/// and allows it; this computer asks Cloud until they decide. Nothing comes back to this
/// computer, so it works where a browser here would not.
fn signed_in(
    init: std.process.Init,
    arena: std.mem.Allocator,
    out: *std.Io.Writer,
    dashboard: []const u8,
) ![]const u8 {
    std.debug.assert(dashboard.len > 0);

    const asking = try posted(init.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}/oauth/device_authorization", .{dashboard}),
        .form = "client_id=" ++ client_id,
    });

    if (asking.status != .ok) {
        return error.Refused;
    }

    const asked = try std.json.parseFromSliceLeaky(Asked, arena, asking.body, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });

    std.debug.assert(asked.interval > 0);

    try out.print("Approve this computer: open {s} on any device and sign in to Publr " ++
        "Cloud (the code is {s}).\nWaiting for the approval...\n", .{
        asked.verification_uri_complete,
        asked.user_code,
    });
    try out.flush();
    login.open_browser(init, asked.verification_uri_complete);

    return collected(init.io, arena, dashboard, asked);
}

/// Asks Cloud every `interval` seconds until the person decides or the link lapses: the
/// account's token once they allowed it.
fn collected(
    io: std.Io,
    arena: std.mem.Allocator,
    dashboard: []const u8,
    asked: Asked,
) ![]const u8 {
    std.debug.assert(asked.interval > 0);

    const url = try std.fmt.allocPrint(arena, "{s}/oauth/token", .{dashboard});
    const form = try std.fmt.allocPrint(arena, "grant_type={s}&device_code={s}&client_id={s}", .{
        "urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code",
        asked.device_code,
        client_id,
    });
    const attempts_max = asked.expires_in / asked.interval + 2;
    var interval = asked.interval;
    var attempt: u32 = 0;

    while (attempt < attempts_max) : (attempt += 1) {
        try std.Io.sleep(io, .fromSeconds(interval), .awake);

        // A network blip or Cloud restarting while the person decides is no reason to give
        // up: the request waits for them there either way.
        const answer = posted(io, arena, .{
            .url = url,
            .form = form,
        }) catch continue;

        if (answer.status == .ok) {
            return token_of(arena, answer.body);
        }

        const Refusal = struct {
            @"error": []const u8 = "",
        };
        const refusal = std.json.parseFromSliceLeaky(Refusal, arena, answer.body, .{
            .ignore_unknown_fields = true,
        }) catch continue;
        const said = refusal.@"error";

        if (std.mem.eql(u8, said, "slow_down")) {
            interval += 5;
        } else if (std.mem.eql(u8, said, "access_denied")) {
            return error.Denied;
        } else if (std.mem.eql(u8, said, "expired_token")) {
            return error.Expired;
        } else if (!std.mem.eql(u8, said, "authorization_pending")) {
            return error.Refused;
        }
    }

    return error.Expired;
}

/// The browser opened on Cloud's approve page for `client`; the token for the code it comes
/// back with.
pub fn signed_in_as(
    init: std.process.Init,
    arena: std.mem.Allocator,
    out: *std.Io.Writer,
    dashboard: []const u8,
    client: Client,
) ![]const u8 {
    std.debug.assert(dashboard.len > 0);
    std.debug.assert(client.id.len > 0);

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
    const address = try std.Io.net.IpAddress.parse("127.0.0.1", 0);
    var listener = try address.listen(init.io, .{
        .reuse_address = true,
    });
    defer listener.deinit(init.io);

    const port = listener.socket.address.getPort();
    const back = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}/callback", .{port});
    const component: std.Uri.Component = .{
        .raw = back,
    };
    const escaped_back = std.fmt.alt(component, .formatEscaped);
    const page = try std.fmt.allocPrint(arena, "{s}/oauth/authorize?response_type=code" ++
        "&client_id={s}&redirect_uri={f}&code_challenge={s}&code_challenge_method=S256" ++
        "&state={s}{s}", .{ dashboard, client.id, escaped_back, challenge, state, client.more });

    try out.print("Approve this computer in the browser: {s}\n", .{page});
    try out.flush();
    login.open_browser(init, page);

    const code = try code_from(init.io, arena, &listener, state, client.done);
    const form = try std.fmt.allocPrint(arena, "grant_type=authorization_code&code={s}" ++
        "&code_verifier={s}&client_id={s}&redirect_uri={f}", .{
        code,
        verifier,
        client.id,
        escaped_back,
    });

    return exchanged(init.io, arena, dashboard, form);
}

/// The code the browser comes back with, once; the person's no or a wrong state refuses.
/// `done` is what the page the browser lands on says after a yes.
pub fn code_from(
    io: std.Io,
    arena: std.mem.Allocator,
    listener: *std.Io.net.Server,
    state: []const u8,
    done: []const u8,
) ![]const u8 {
    std.debug.assert(state.len > 0);
    std.debug.assert(done.len > 0);

    var tries: u32 = 0;

    while (tries < callback_tries_max) : (tries += 1) {
        const stream = try listener.accept(io);
        defer stream.close(io);

        var in_buffer: [request_bytes_max]u8 = undefined;
        var out_buffer: [2 << 10]u8 = undefined;
        var reader = stream.reader(io, &in_buffer);
        var writer = stream.writer(io, &out_buffer);
        const line = reader.interface.takeDelimiterExclusive('\n') catch continue;
        var words = std.mem.tokenizeScalar(u8, std.mem.trimEnd(u8, line, "\r"), ' ');

        _ = words.next();

        const target = words.next() orelse "/";

        if (!std.mem.startsWith(u8, target, "/callback?")) {
            try writer.interface.writeAll("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\n" ++
                "Connection: close\r\n\r\n");
            try writer.interface.flush();
            continue;
        }

        const found = try callback_of(arena, target["/callback?".len..], state);
        const body = try std.fmt.allocPrint(arena, back_page, if (found != null)
            .{ done, "You can close this tab and go back to the terminal." }
        else
            .{ "Sign-in cancelled", "Nothing was signed in. You can close this tab." });

        try writer.interface.print("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8" ++
            "\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ body.len, body });
        try writer.interface.flush();

        return found orelse error.Denied;
    }

    return error.TimedOut;
}

/// The code in the callback's query, null unless its state is ours and it was not refused.
fn callback_of(arena: std.mem.Allocator, query: []const u8, state: []const u8) !?[]const u8 {
    std.debug.assert(state.len > 0);

    var code: ?[]const u8 = null;
    var came_state: []const u8 = "";
    var pairs = std.mem.tokenizeScalar(u8, query, '&');

    while (pairs.next()) |pair| {
        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        const key = pair[0..equals];
        const value = pair[equals + 1 ..];

        if (std.mem.eql(u8, key, "error")) {
            return null;
        }

        if (std.mem.eql(u8, key, "code")) {
            code = try arena.dupe(u8, value);
        } else if (std.mem.eql(u8, key, "state")) {
            came_state = value;
        }
    }

    return if (std.mem.eql(u8, came_state, state)) code else null;
}

/// The code traded for the account's token at `/oauth/token`.
fn exchanged(
    io: std.Io,
    arena: std.mem.Allocator,
    dashboard: []const u8,
    form: []const u8,
) ![]const u8 {
    std.debug.assert(form.len > 0);

    const answer = try posted(io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}/oauth/token", .{dashboard}),
        .form = form,
    });

    if (answer.status != .ok) {
        return error.Refused;
    }

    return token_of(arena, answer.body);
}

/// The access token in `/oauth/token`'s answer.
fn token_of(arena: std.mem.Allocator, body: []const u8) ![]const u8 {
    const Token = struct {
        access_token: []const u8,
    };
    const token = try std.json.parseFromSliceLeaky(Token, arena, body, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });

    if (token.access_token.len == 0) {
        return error.Refused;
    }

    return token.access_token;
}

const Form = struct {
    url: []const u8,
    form: []const u8,
};
const Answer = struct {
    status: std.http.Status,
    body: []const u8,
};

/// A form posted to Cloud's OAuth addresses: its status and body, whatever the status.
fn posted(io: std.Io, arena: std.mem.Allocator, sent: Form) !Answer {
    std.debug.assert(sent.url.len > 0);
    std.debug.assert(sent.form.len > 0);

    var client: std.http.Client = .{
        .allocator = arena,
        .io = io,
    };
    defer client.deinit();

    var body: std.Io.Writer.Allocating = .init(arena);
    const result = try client.fetch(.{
        .location = .{
            .url = sent.url,
        },
        .method = .POST,
        .payload = sent.form,
        .keep_alive = false,
        .headers = .{
            .content_type = .{
                .override = "application/x-www-form-urlencoded",
            },
        },
        .response_writer = &body.writer,
    });

    return .{
        .status = result.status,
        .body = body.written(),
    };
}

/// Who signed in, as `cloud.spaces` says.
fn account_email(
    init: std.process.Init,
    arena: std.mem.Allocator,
    dashboard: []const u8,
    token: []const u8,
) ![]const u8 {
    std.debug.assert(token.len > 0);

    const reply = try remote.post(init.io, arena, .{
        .url = try std.fmt.allocPrint(arena, "{s}/api/cloud.spaces", .{dashboard}),
        .payload = "{}",
        .token = token,
    });

    if (reply.status != .ok) {
        return error.Refused;
    }

    const Listing = struct {
        account: struct {
            email: []const u8 = "",
        } = .{},
    };
    const listing = try api.result(Listing, arena, reply.body);

    return listing.account.email;
}

test "a callback counts only with our state and no refusal" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();

    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings("c1", (try callback_of(arena, "code=c1&state=s", "s")).?);
    try std.testing.expect(try callback_of(arena, "code=c1&state=other", "s") == null);
    try std.testing.expect(try callback_of(arena, "error=access_denied&state=s", "s") == null);
    try std.testing.expect(try callback_of(arena, "state=s", "s") == null);
}
