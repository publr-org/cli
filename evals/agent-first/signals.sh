#!/bin/sh
# Where the agent was stuck or searched and worked around, read from its transcript (one JSON
# event per line, as each agent streams it; run.sh keeps it as transcript.txt):
#
#   sh signals.sh <tool-pattern file> <transcript>
#
# The tool pattern is run.sh's `calls` for the agent: a line it matches is one tool call.
# Printed, one per line: `<signal>|<transcript line>|<what the agent ran or wrote>`, for
#
#   searched     a web search or fetch, or curl/wget to an address that is not a site here
#                (install.sh excepted): Publr's command and guide should have been enough
#   repeated     a `publr` command that failed, run again and failing the same way
#   by-hand      Publr's own files or config written by hand: a site's data/, its .publr/
#                (but plan.md), the command's config folder
#   as-admin     `--as-admin`, the person's flag, never an agent's
#
# Nothing printed: none of them. Reads Claude Code's, Codex's, Cursor's and Gemini CLI's
# stream formats: the fields differ, the words matched are the same.
set -eu

[ $# -eq 2 ] && [ -f "$1" ] && [ -f "$2" ] || { sed -n '2,18p' "$0"; exit 2; }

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
    return p ~ /(^|\/)data\// || p ~ /(^|\/)\.publr\// || p ~ /\.config\/publr(\/|$)/ || p ~ /Application Support\/Publr(\/|$)/
}
{
    line = $0
    low = tolower(line)
    command = field(line, "command")

    if (line ~ calls) {
        id = id_of(line)
        if (command ~ /publr/ && id != "") ran[id] = command

        # Searched: a web tool, or the shell fetching an address that is not a site here.
        if (low ~ /"(name|tool_name|type)": *"(websearch|webfetch|web_search|google_web_search|web_fetch)"/ ||
            low ~ /(websearchtoolcall|webfetchtoolcall)/) {
            q = field(line, "query"); if (q == "") q = field(line, "url"); if (q == "") q = field(line, "prompt")
            say("searched", q != "" ? q : "a web search")
        } else if (command ~ /(curl|wget)[^|;&]*https?:\/\// && command !~ /install\.sh/ &&
            command !~ /https?:\/\/(localhost|127\.0\.0\.1|0\.0\.0\.0|[a-z0-9.-]*\.localhost)([:\/ ]|$)/) {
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
            command !~ /\.publr\/plan\.md/) {
            say("by-hand", command)
        }
        next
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
