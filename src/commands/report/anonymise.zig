//! A site's content made safe to send in a report: its shape kept, what people wrote taken
//! out. By the field's kind: numbers, booleans, times, choices, money and references stay;
//! text keeps its shape (letters `x`, digits `0`, punctuation and HTML tags as they were);
//! emails, addresses and places are replaced; passwords dropped. What has no kind (an
//! activity entry's input) keeps what reads as structure (handles, ids, operation names)
//! and shapes the rest.

const std = @import("std");

const Value = std.json.Value;

/// A content type's field, as `content_type get` answers it: enough to walk a document.
pub const Field = struct {
    name: []const u8,
    kind: []const u8,
    fields: []const Field = &.{},
};

/// Fields a document goes this deep into; deeper, everything is shaped.
const depth_max: u32 = 8;

/// The fields of the type `content_type get` answered.
pub fn fields_of(arena: std.mem.Allocator, answer: []const u8) ![]const Field {
    const Answer = struct {
        definition: struct {
            fields: []const Field = &.{},
        },
    };
    const parsed = std.json.parseFromSliceLeaky(Answer, arena, answer, .{
        .ignore_unknown_fields = true,
    }) catch return &.{};

    return parsed.definition.fields;
}

/// `record list --documents true`'s answer with each record's title and slug and each
/// document anonymised by `fields`.
pub fn records(arena: std.mem.Allocator, answer: []const u8, fields: []const Field) ![]const u8 {
    var root = std.json.parseFromSliceLeaky(Value, arena, answer, .{}) catch return "";
    if (root != .object) return "";

    if (root.object.getPtr("records")) |list| if (list.* == .array) {
        for (list.array.items) |*record| if (record.* == .object) {
            if (record.object.getPtr("title")) |title| try shape_strings(arena, title, .text);
            if (record.object.getPtr("slug")) |slug| try shape_strings(arena, slug, .text);
        };
    };

    if (root.object.getPtr("documents")) |list| if (list.* == .array) {
        for (list.array.items) |*document| try by_fields(arena, document, fields, 0);
    };

    return std.json.Stringify.valueAlloc(arena, root, .{
        .whitespace = .indent_2,
    });
}

/// `activity list`'s answer with each input anonymised: a record's document by its type's
/// fields when they are known, everything else by what reads as structure.
pub fn activity(
    arena: std.mem.Allocator,
    answer: []const u8,
    types: *const std.StringHashMapUnmanaged([]const Field),
) ![]const u8 {
    var root = std.json.parseFromSliceLeaky(Value, arena, answer, .{}) catch return "";
    if (root != .object) return "";

    const entries = root.object.getPtr("entries") orelse return "";
    if (entries.* != .array) return "";

    for (entries.array.items) |*entry| {
        if (entry.* != .object) continue;

        if (entry.object.getPtr("input")) |input| {
            if (input.* == .object) {
                const type_name = if (input.object.get("type")) |t| (if (t == .string) t.string else "") else "";
                if (types.get(type_name)) |fields| {
                    if (input.object.getPtr("document")) |document| {
                        try by_fields(arena, document, fields, 0);
                    }
                }
            }
            try structural(arena, input, 0);
        }

        if (entry.object.getPtr("lines")) |lines| try structural(arena, lines, 0);
    }

    return std.json.Stringify.valueAlloc(arena, root, .{
        .whitespace = .indent_2,
    });
}

/// A document (an object by field name) anonymised field by field.
fn by_fields(arena: std.mem.Allocator, value: *Value, fields: []const Field, depth: u32) error{OutOfMemory}!void {
    if (depth >= depth_max or value.* != .object) {
        return shape_strings(arena, value, .text);
    }

    var entries = value.object.iterator();
    while (entries.next()) |entry| {
        const field = find(fields, entry.key_ptr.*) orelse {
            try shape_strings(arena, entry.value_ptr, .text);
            continue;
        };
        try by_kind(arena, entry.value_ptr, field, depth);
    }
}

fn find(fields: []const Field, name: []const u8) ?Field {
    for (fields) |field| if (std.mem.eql(u8, field.name, name)) return field;
    return null;
}

const kept_kinds = [_][]const u8{
    "boolean", "integer", "number",   "decimal",        "datetime",        "time",
    "select",  "color",   "money",    "reference",      "terms",           "user",
    "media",   "virtual", "provider", "ledger_account", "ledger_transfer",
};
const container_kinds = [_][]const u8{ "group", "repeater", "tab", "accordion" };

fn is_one_of(kind: []const u8, kinds: []const []const u8) bool {
    for (kinds) |known| if (std.mem.eql(u8, kind, known)) return true;
    return false;
}

fn by_kind(arena: std.mem.Allocator, value: *Value, field: Field, depth: u32) error{OutOfMemory}!void {
    const kind = field.kind;

    if (is_one_of(kind, &kept_kinds)) return;

    if (is_one_of(kind, &container_kinds)) {
        switch (value.*) {
            .array => |list| for (list.items) |*row| try by_fields(arena, row, field.fields, depth + 1),
            .object => try by_fields(arena, value, field.fields, depth + 1),
            else => try shape_strings(arena, value, .text),
        }
        return;
    }

    if (std.mem.eql(u8, kind, "password")) {
        value.* = .null;
        return;
    }

    if (std.mem.eql(u8, kind, "email")) return shape_strings(arena, value, .email);
    if (std.mem.eql(u8, kind, "url")) return shape_strings(arena, value, .url);
    if (std.mem.eql(u8, kind, "richtext")) return shape_strings(arena, value, .html);

    // Places say where someone is: their numbers go too.
    if (std.mem.eql(u8, kind, "location") or std.mem.endsWith(u8, kind, ".point")) {
        return shape_strings(arena, value, .place);
    }

    // string, text, slug, message, embed, link, and any plugin's kind.
    return shape_strings(arena, value, .text);
}

const Shape = enum { text, html, email, url, place };

/// Every string in `value`, at any depth, shaped; numbers too for a place.
fn shape_strings(arena: std.mem.Allocator, value: *Value, shape: Shape) error{OutOfMemory}!void {
    switch (value.*) {
        .string => |text| value.* = .{
            .string = try shaped(arena, text, shape),
        },
        .integer, .float, .number_string => if (shape == .place) {
            value.* = .{
                .integer = 0,
            };
        },
        .array => |list| for (list.items) |*item| try shape_strings(arena, item, shape),
        .object => |*object| {
            var entries = object.iterator();
            while (entries.next()) |entry| try shape_strings(arena, entry.value_ptr, shape);
        },
        else => {},
    }
}

fn shaped(arena: std.mem.Allocator, text: []const u8, shape: Shape) ![]const u8 {
    if (text.len == 0) return text;

    return switch (shape) {
        .text, .place => text_shape(arena, text),
        .html => html_shape(arena, text),
        .email => "person@example.com",
        .url => url_shape(arena, text),
    };
}

/// Letters `x` (`X` when capital), digits `0`, everything else as it was.
pub fn text_shape(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(arena, text.len);
    for (text) |byte| try shape_byte(arena, &out, byte);
    return out.items;
}

fn shape_byte(arena: std.mem.Allocator, out: *std.ArrayList(u8), byte: u8) !void {
    if (std.ascii.isUpper(byte)) {
        try out.append(arena, 'X');
    } else if (std.ascii.isLower(byte)) {
        try out.append(arena, 'x');
    } else if (std.ascii.isDigit(byte)) {
        try out.append(arena, '0');
    } else if (byte >= 0xC0) {
        // A letter past ASCII: its first byte becomes one `x`, the rest go.
        try out.append(arena, 'x');
    } else if (byte < 0x80) {
        try out.append(arena, byte);
    }
}

/// HTML with its tags kept and its text shaped; attribute values shaped, except `class`
/// and `style`, which say how it looks and nothing of who wrote it.
pub fn html_shape(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = try .initCapacity(arena, text.len);
    var in_tag = false;
    var quote: u8 = 0;
    var keep_value = false;
    var name_start: usize = 0;

    for (text, 0..) |byte, index| {
        if (!in_tag) {
            if (byte == '<') {
                in_tag = true;
                try out.append(arena, byte);
            } else {
                try shape_byte(arena, &out, byte);
            }
            continue;
        }

        if (quote != 0) {
            if (byte == quote) {
                quote = 0;
                try out.append(arena, byte);
            } else if (keep_value) {
                try out.append(arena, byte);
            } else {
                try shape_byte(arena, &out, byte);
            }
            continue;
        }

        switch (byte) {
            '>' => in_tag = false,
            '"', '\'' => {
                quote = byte;
                const name = std.mem.trim(u8, attribute_before(text, index, name_start), " =");
                keep_value = std.ascii.eqlIgnoreCase(name, "class") or std.ascii.eqlIgnoreCase(name, "style");
            },
            ' ' => name_start = index + 1,
            else => {},
        }
        try out.append(arena, byte);
    }

    return out.items;
}

fn attribute_before(text: []const u8, quote_at: usize, name_start: usize) []const u8 {
    if (name_start >= quote_at) return "";
    return text[name_start..quote_at];
}

/// The scheme kept, the host `example.com`, the path shaped: `https://example.com/xxxx`.
pub fn url_shape(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    const scheme_end = std.mem.indexOf(u8, text, "://") orelse return text_shape(arena, text);
    const after = text[scheme_end + 3 ..];
    const path_at = std.mem.indexOfAny(u8, after, "/?#") orelse after.len;

    return std.fmt.allocPrint(arena, "{s}://example.com{s}", .{
        text[0..scheme_end],
        try text_shape(arena, after[path_at..]),
    });
}

/// Every string anywhere in `value` kept when it reads as structure, shaped when it reads
/// as something a person wrote.
fn structural(arena: std.mem.Allocator, value: *Value, depth: u32) error{OutOfMemory}!void {
    if (depth >= depth_max * 2) return shape_strings(arena, value, .text);

    switch (value.*) {
        .string => |text| if (!reads_as_structure(text)) {
            value.* = .{
                .string = try text_shape(arena, text),
            };
        },
        .array => |list| for (list.items) |*item| try structural(arena, item, depth + 1),
        .object => |*object| {
            var entries = object.iterator();
            while (entries.next()) |entry| try structural(arena, entry.value_ptr, depth + 1);
        },
        else => {},
    }
}

/// A handle, a kind, an operation, a unit or an id: lower case, digits and `_.:/*` only,
/// short; or an id of hex digits and dashes. Never an address (`://`).
pub fn reads_as_structure(text: []const u8) bool {
    if (text.len == 0) return true;
    if (std.mem.indexOf(u8, text, "://") != null) return false;

    var hex = text.len >= 12;
    for (text) |byte| {
        if (!(std.ascii.isHex(byte) or byte == '-')) hex = false;
    }
    if (hex) return true;

    if (text.len > 48) return false;
    for (text) |byte| {
        const allowed = std.ascii.isLower(byte) or std.ascii.isDigit(byte) or
            std.mem.indexOfScalar(u8, "_.:/*", byte) != null;
        if (!allowed) return false;
    }
    return true;
}

test "text keeps its shape and nothing else" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings("Xxx Xxxxx, xxx 0000.", try text_shape(arena, "Ada Bloom, tel 1234."));
    try std.testing.expectEqualStrings("Xxxxxx", try text_shape(arena, "Kraków"));
    try std.testing.expectEqualStrings(
        "<p class=\"lead big\">Xx <b>Xxx</b> <a href=\"xxxxx://xxx.xx/x\">Xx</a></p>",
        try html_shape(arena, "<p class=\"lead big\">By <b>Ada</b> <a href=\"https://ada.pl/a\">Hi</a></p>"),
    );
    try std.testing.expectEqualStrings("https://example.com/xxxx?xxx=0", try url_shape(arena, "https://ada-candles.pl/shop?ref=1"));
    try std.testing.expect(reads_as_structure("record.create"));
    try std.testing.expect(reads_as_structure("content_type:gadget"));
    try std.testing.expect(reads_as_structure("01a23e26781c00002f2e3ab4"));
    try std.testing.expect(!reads_as_structure("lavender-candle"));
    try std.testing.expect(!reads_as_structure("Lavender Candle"));
    try std.testing.expect(!reads_as_structure("ada@example.com"));
    try std.testing.expect(!reads_as_structure("https://example"));
}

test "a document by its fields" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const fields = [_]Field{
        .{ .name = "title", .kind = "string" },
        .{ .name = "contact", .kind = "email" },
        .{ .name = "price", .kind = "money" },
        .{ .name = "size", .kind = "select" },
        .{ .name = "secret", .kind = "password" },
        .{ .name = "where", .kind = "location" },
        .{
            .name = "rows",
            .kind = "repeater",
            .fields = &.{
                .{ .name = "name", .kind = "string" },
                .{ .name = "qty", .kind = "integer" },
            },
        },
    };
    const answer =
        \\{"records":[{"id":"01a2","title":"Lavender Candle","slug":"lavender-candle","status":"draft"}],
        \\"documents":[{"title":"Lavender Candle","contact":"ada@x.pl","price":{"EUR":4900},
        \\"size":"small","secret":"hunter22","where":{"lat":50.06,"name":"Rynek 1"},
        \\"rows":[{"name":"Wick","qty":2}],"extra":"Ada's note"}]}
    ;
    const clean = try records(arena, answer, &fields);

    for ([_][]const u8{ "Lavender", "lavender", "ada@x.pl", "hunter22", "50.06", "Rynek", "Wick", "Ada" }) |gone| {
        if (std.mem.indexOf(u8, clean, gone) != null) {
            std.debug.print("still there: {s}\n{s}\n", .{ gone, clean });
            return error.TestUnexpectedResult;
        }
    }
    for ([_][]const u8{ "\"EUR\": 4900", "\"size\": \"small\"", "\"qty\": 2", "\"status\": \"draft\"", "Xxxxxxxx Xxxxxx", "person@example.com" }) |kept| {
        if (std.mem.indexOf(u8, clean, kept) == null) {
            std.debug.print("missing: {s}\n{s}\n", .{ kept, clean });
            return error.TestUnexpectedResult;
        }
    }
}

test "activity keeps structure and shapes what people wrote" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var types: std.StringHashMapUnmanaged([]const Field) = .empty;
    const fields = [_]Field{.{ .name = "contact", .kind = "email" }};
    try types.put(arena, "gadget", &fields);

    const answer =
        \\{"entries":[{"operation":"record.create","input":{"type":"gadget","document":{"contact":"ada@x.pl","note":"Call Ada"}}},
        \\{"operation":"content_type.create","input":{"definition":{"handle":"gadget","name":"Gadget","fields":[{"kind":"string"}]}}}]}
    ;
    const clean = try activity(arena, answer, &types);

    try std.testing.expect(std.mem.indexOf(u8, clean, "ada@x.pl") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "Call Ada") == null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "\"handle\": \"gadget\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "\"kind\": \"string\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, clean, "\"operation\": \"record.create\"") != null);
}
