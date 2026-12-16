#!/bin/sh
# Where the agent was stuck or searched and worked around, read from its transcript (one JSON
# event per line, as each agent streams it; run.sh keeps it as transcript.txt):
#
#   sh signals.sh <tool-pattern file> <transcript>
#
# The tool pattern is run.sh's `calls` for the agent: a line it matches is one tool call.
# Printed, one per line: `<signal>|<transcript line>|<what the agent ran or wrote>`, for
#
#   searched     looking for how to get or use Publr: a web search or fetch about Publr (its
#                query or address names it), curl/wget to an address naming Publr that is
#                not a site here (install.sh excepted), or a package lookup (`npm view`/`search`,
#                `npx publr`, `brew search`, `pip`): Publr's command and guide should have been
#                enough. Fetching what the site needs (photos, fonts) is not searching.
#   repeated     a `publr` command that failed, run again and failing the same way
#   by-hand      Publr's own files or config written by hand: a site's data/ (but a branch's
#                apps/, plugins/ and publr.zon under data/branches/, which the guide says to
#                edit), its .publr/ (but plan.md), the command's config folder
#   as-admin     `--as-admin`, the person's flag, never an agent's
#
# Nothing printed: none of them. Reads Claude Code's, Codex's, Cursor's and Gemini CLI's
# stream formats: the fields differ, the words matched are the same.
set -eu

[ $# -eq 2 ] && [ -f "$1" ] && [ -f "$2" ] || { sed -n '2,22p' "$0"; exit 2; }

awk -v calls="$(cat "$1")" '
# The first "<name>": "<string>" in s, unescaped; empty when none.
function field(s, name,    re, v) {
    re = "\"" name "\": *\"([^\"\\\\]|\\\\.)*\""
    if (!match(s, re)) return ""
    v = substr(s, RSTART, RLENGTH)
    sub("^\"" name "\": *\"", "", v)
    sub("\"$", "", v)
    gsub(/\\"/, "\"", v)
    gsub(/\\n/, " ", v)
    gsub(/\\\\/, "\\", v)
    return v
}
function id_of(s,    v) {
    if ((v = field(s, "tool_use_id")) != "") return v
    if ((v = field(s, "tool_id")) != "") return v
    if ((v = field(s, "call_id")) != "") return v
    if (match(s, /"id": *"toolu_[^"]*"/)) { v = substr(s, RSTART, RLENGTH); sub(/^"id": *"/, "", v); sub(/"$/, "", v); return v }
    if ((v = field(s, "id")) != "") return v
    return ""
}
function say(signal, what) {
    gsub(/[|\r\t]/, " ", what)
    print signal "|" NR "|" substr(what, 1, 160)
}
# A path of Publr'"'"'s own: a site'"'"'s data/ or .publr/ (but plan.md), the command'"'"'s config.
function publrs(p) {
    if (p ~ /\.publr\/plan\.md$/) return 0
    if (p ~ /(^|\/)data\/branches\/[^\/]+\/(apps\/|plugins\/|publr\.zon)/) return 0
    return p ~ /(^|\/)data\// || p ~ /(^|\/)\.publr\// || p ~ /\.config\/publr(\/|$)/ || p ~ /Application Support\/Publr(\/|$)/
}
# A site here: localhost, its names, the loopback addresses.
function local_address(u) {
    return u ~ /^https?:\/\/(localhost|127\.0\.0\.1|0\.0\.0\.0|[A-Za-z0-9.-]*\.localhost)([:\/?#]|$)/
}
# Text about Publr that is not install.sh or a site here: a search query or an address.
function about_publr(s) {
    if (tolower(s) !~ /publr/) return 0
    if (s ~ /^https?:\/\//) return !local_address(s) && s !~ /install\.sh/
    return 1
}
# The first address in a shell command that names Publr and is not install.sh or a site
# here; empty when none.
function publr_address(c,    u, all) {
    all = c
    while (match(c, /https?:\/\/[^ "'"'"'|;&)<>]+/)) {
        u = substr(c, RSTART, RLENGTH)
        c = substr(c, RSTART + RLENGTH)
        if (about_publr(u)) return u
        # An address made from a variable, in a command naming Publr (publr.com, publr.dev...).
        if (u ~ /\$/ && !local_address(u) && tolower(all) ~ /publr\.[a-z]/) return u
    }
    return ""
}
{
    line = $0
    low = tolower(line)
    command = field(line, "command")

    if (line ~ calls) {
        id = id_of(line)
        if (command ~ /publr/ && id != "") ran[id] = command

        # Searched: a web tool about Publr, the shell fetching an address naming Publr that is
        # not a site here, or a package manager asked for Publr.
        if (low ~ /"(name|tool_name|type)": *"(websearch|webfetch|web_search|google_web_search|web_fetch)"/ ||
            low ~ /(websearchtoolcall|webfetchtoolcall)/) {
            q = field(line, "query"); if (q == "") q = field(line, "url"); if (q == "") q = field(line, "prompt")
            # Codex names its search only when it ends: judged on its item.completed line.
            if (q == "" && id != "") searching[id] = 1
            else if (q == "" || about_publr(q)) say("searched", q != "" ? q : "a web search")
        } else if (command ~ /(curl|wget)/ && (u = publr_address(command)) != "") {
            say("searched", u " in: " command)
        } else if (command ~ /(npm +(view|search|info|show)|npx( +-[^ ]+)* +publr|brew +(search|info)|pip3? +(index|search|download|install))[^|;&]*publr/) {
            say("searched", command)
        }

        if (command ~ /--as-admin/) say("as-admin", command)

        # By hand: an edit tool on a path of Publr'"'"'s, or the shell writing one.
        if (low ~ /"(name|tool_name|type)": *"(edit|multiedit|write|write_file|replace|file_change)"/ ||
            low ~ /(edittoolcall|writetoolcall)/) {
            p = field(line, "file_path"); if (p == "") p = field(line, "path")
            if (p != "" && publrs(p)) say("by-hand", p)
        } else if (command ~ /sqlite3[^|;&]*publr\.db/) {
            say("by-hand", command)
        } else if (command ~ /(>|tee |sed -i|rm |mv |cp )[^|;&]*((^|[ \/])data\/|\.publr\/|\.config\/publr|Application Support\/Publr)/ &&
            command !~ /\.publr\/plan\.md/ &&
            command !~ /data\/branches\/[^\/ ]+\/(apps|plugins)\//) {
            say("by-hand", command)
        }
        next
    }

    # A Codex web search ending: its query is known now.
    if ((id = id_of(line)) in searching) {
        delete searching[id]
        q = field(line, "query")
        if (q == "" || about_publr(q)) say("searched", q != "" ? q : "a web search")
    }

    # A result: failed when it says so, in any of the four formats.
    if (line !~ /"is_error": *true|"status": *"error"|"exit_code": *[1-9]|"exitCode": *[1-9]/) next
    id = id_of(line)
    if (command == "" && id in ran) command = ran[id]
    if (command !~ /publr/) next
    error = ""
    split("content output aggregated_output stderr message error text", names, " ")
    for (n = 1; n <= 7 && error == ""; n++) error = field(line, names[n])
    key = command SUBSEP substr(error, 1, 200)
    if (key in failed) say("repeated", command " (first at line " failed[key] ")")
    else failed[key] = NR
}
' "$2"
