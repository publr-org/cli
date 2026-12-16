#!/bin/sh
# One run as a person reads it: timeline.md in the run's folder, made from its transcript.txt.
# run.sh calls it at the end; backfill.sh calls it on runs made before it existed.
#
#   sh timeline.sh <run folder>    # reports/<run>, or only <run>
#
# One entry per turn, in order: what the agent said, the command it ran, the address it
# fetched or the search it made, and the answer it got, each cut to a few lines. The signals
# (signals.txt, made with signals.sh when missing) are marked on the entry where they happen,
# and the moment the first page answered (run.json, when there is one) after the round trip
# the watcher counted. Every entry gives its transcript lines, to read the whole of it there.
#
# Reads Claude Code's stream (claude -p --output-format stream-json) and Codex's (codex exec
# --json), one JSON event per line, and the no-agent runs' plain steps (`eval-step: <name>`
# and what each printed). Lines that are not the agent's (the harness's `eval-ok`, the agent's
# own notices) are shown as printed. Needs jq.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
[ $# -eq 1 ] || { sed -n '2,17p' "$0"; exit 2; }
out="$1"
[ -d "$out" ] || out="$here/reports/$1"
[ -f "$out/transcript.txt" ] || { echo "timeline.sh: no transcript.txt in $out" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "timeline.sh: needs jq" >&2; exit 2; }

if [ ! -f "$out/signals.txt" ] && [ -f "$out/tool-pattern" ]; then
    sh "$here/signals.sh" "$out/tool-pattern" "$out/transcript.txt" > "$out/signals.txt" || true
fi
signals="[]"
[ ! -s "$out/signals.txt" ] || signals="$(jq -R -s -c '[split("\n")[] | select(length > 0) |
    capture("^(?<signal>[^|]*)\\|(?<line>[0-9]+)\\|(?<text>.*)$") | .line |= tonumber]' "$out/signals.txt")"
facts="{}"
[ ! -f "$out/run.json" ] || facts="$(jq -c . "$out/run.json")"
request=""
[ ! -f "$out/request.txt" ] || request="$(cat "$out/request.txt")"

# First the transcript as plain events, each with its line:
#   say (the agent's words), call (a tool call: id, tool, text), result (its answer: id, text,
#   failed), out (a line that is not JSON), note (the run's own events: an error, the end).
jq -R -n -c '
def text_of: if type == "string" then .
    elif type == "array" then map(if type == "string" then . elif .type == "text" then .text
        elif .type == "tool_reference" then "tool: " + .tool_name else (.type // "") end) | join("\n")
    elif . == null then "" else tojson end;
# Codex wraps every command in a login shell: show what is inside.
def unwrap: sub("^/bin/(ba|z)?sh -lc "; "")
    | if test("^\".*\"$"; "s") then .[1:-1] | gsub("\\\\\""; "\"") | gsub("\\\\\\$"; "$")
      elif test("^'"'"'.*'"'"'$"; "s") then .[1:-1] else . end;
inputs | input_line_number as $n | (try fromjson catch null) as $j |
if ($j | type) != "object" then
    if test("^eval-step: ") then { k: "call", n: $n, id: "step-\($n)", tool: "step", text: sub("^eval-step: "; "") }
    elif length > 0 then { k: "out", n: $n, text: . } else empty end
# Claude Code
elif $j.type == "assistant" then
    $j.message.content[]? |
    if .type == "text" and (.text | length) > 0 then { k: "say", n: $n, text: .text }
    elif .type == "tool_use" then
        { k: "call", n: $n, id: .id, tool: .name,
          text: (.input | if .command then .command
                 elif .url then .url + (if .prompt then "\n(asked of the page: " + .prompt + ")" else "" end)
                 elif .file_path then .file_path + (if .content then "\n(\(.content | split("\n") | length) lines written)" else "" end)
                 elif .query then .query
                 elif .pattern then .pattern
                 else tojson end) }
    else empty end
elif $j.type == "user" then
    $j.message.content[]? | select(type == "object" and .type == "tool_result") |
    { k: "result", n: $n, id: .tool_use_id, text: (.content | text_of), failed: (.is_error == true) }
elif $j.type == "result" then
    { k: "note", n: $n, text: "The agent ended: \($j.subtype // "done")\(if $j.is_error then ", with an error" else "" end), \($j.num_turns // "?") turns, \(($j.duration_ms // 0) / 1000 | floor) s." }
# Codex
elif $j.type == "item.completed" and $j.item.type == "agent_message" then
    { k: "say", n: $n, text: $j.item.text }
elif ($j.type == "item.started" or $j.type == "item.completed") and
    ($j.item.type | IN("command_execution", "mcp_tool_call", "web_search", "file_change")) then
    $j.item as $i |
    ($i | if .type == "command_execution" then .command | unwrap
          elif .type == "mcp_tool_call" then "\(.server).\(.tool) \(.arguments | tojson)"
          elif .type == "web_search" then (.query // "")
          else (.changes // [] | map("\(.kind) \(.path)") | join("\n")) end) as $what |
    if $j.type == "item.started" then { k: "call", n: $n, id: $i.id, tool: $i.type, text: $what }
    else
        { k: "result", n: $n, id: $i.id, tool: $i.type, call: $what,
          failed: ($i.status == "failed" or (($i.exit_code // 0) != 0) or ($i.error != null and $i.error != {})),
          text: ($i | if .type == "command_execution" then (.aggregated_output // "") +
                      (if (.exit_code // 0) != 0 then "\n(exit code \(.exit_code))" else "" end)
                elif .type == "mcp_tool_call" then (if .error then (.error.message // (.error | tojson)) else (.result.content | text_of) end)
                elif .type == "web_search" then (.results // [] | map("\(.title // "") - \(.url // "")") | join("\n"))
                else (.status // "") end) }
    end
elif $j.type == "turn.failed" or $j.type == "error" then
    { k: "note", n: $n, text: "Error: \($j.error.message // $j.message // ($j | tojson))" }
elif $j.type == "turn.completed" then
    { k: "note", n: $n, text: "The agent ended its turn." }
else empty end
' "$out/transcript.txt" |
jq -s -r --argjson signals "$signals" --argjson facts "$facts" --arg request "$request" --arg run "$(basename "$out")" '
# A text cut to at most $k lines of at most $w characters each.
def cut($k; $w): (. // "") | gsub("\r"; "") | sub("\\s+$"; "") | split("\n") as $l
    | ($l[0:$k] | map(if length > $w then .[0:$w] + "..." else . end) | join("\n"))
      + (if ($l | length) > $k then "\n... (\(($l | length) - $k) more lines)" else "" end);
def fence: gsub("```"; "'"'''"'");
def quote: split("\n") | map("> " + .) | join("\n");
def verb: if . == "Bash" or . == "command_execution" then "Ran"
    elif . == "WebSearch" or . == "web_search" then "Searched the web"
    elif . == "WebFetch" then "Fetched"
    elif . == "Write" or . == "Edit" or . == "MultiEdit" or . == "file_change" then "Wrote"
    elif . == "ToolSearch" then "Loaded tools"
    elif . == "mcp_tool_call" then "Called a tool"
    elif . == "step" then "Step"
    else "Used " + . end;

# The events as entries: a call takes the words said before it; its result joins it.
(reduce .[] as $e ({ entries: [], said: [], said_at: [], by_id: {} };
    if $e.k == "say" then .said += [$e.text] | .said_at += [$e.n]
    elif $e.k == "call" then
        .by_id[$e.id] = (.entries | length)
        | .entries += [{ kind: "call", tool: $e.tool, call: $e.text, said: (.said | join("\n\n")),
            lines: (.said_at + [$e.n]), open: ($e.tool == "step") }]
        | .said = [] | .said_at = []
    elif $e.k == "result" then
        if .by_id[$e.id] == null then
            .by_id[$e.id] = (.entries | length)
            | .entries += [{ kind: "call", tool: $e.tool, call: $e.call, said: (.said | join("\n\n")), lines: .said_at }]
            | .said = [] | .said_at = []
        else . end
        | .by_id[$e.id] as $i
        | .entries[$i].answer = $e.text | .entries[$i].failed = $e.failed
        | .entries[$i].lines += [$e.n]
        | if (.entries[$i].call // "") == "" then .entries[$i].call = $e.call else . end
    elif $e.k == "out" then
        if (.entries | length) > 0 and (.entries[-1].open == true or .entries[-1].kind == "out") then
            .entries[-1].answer = ((.entries[-1].answer // "") + (if .entries[-1].answer then "\n" else "" end) + $e.text)
            | .entries[-1].lines += [$e.n]
        else .entries += [{ kind: "out", answer: $e.text, lines: [$e.n] }] end
    else
        (if (.said | length) > 0 then
            .entries += [{ kind: "say", said: (.said | join("\n\n")), lines: .said_at }] | .said = [] | .said_at = []
        else . end)
        | .entries += [{ kind: "note", answer: $e.text, lines: [$e.n] }]
    end)
| if (.said | length) > 0 then .entries += [{ kind: "say", said: (.said | join("\n\n")), lines: .said_at }] else . end
| .entries) as $entries

# Signals on the entry holding their line, else the last one before it.
| ($entries | to_entries | map(.value + { i: .key, first: (.value.lines | min) })) as $all
| (reduce $signals[] as $s ({};
    ([$all[] | select(.lines | index($s.line))] | first // ([$all[] | select(.first <= $s.line)] | last)) as $at
    | if $at then .[$at.i | tostring] += [$s] else . end)) as $marks

# The round trip after which the first page answered.
| ($facts.first_page.round_trips // null) as $page_after
| ([$all[] | select(.kind == "call")] | if $page_after and $page_after > 0 then .[$page_after - 1].i else null end) as $page_i

| "# Timeline: \($run)\n",
  (if $facts.agent then
    "\($facts.agent) on \($facts.os), path \($facts.path), task \($facts.task). Harness verdict: \($facts.verdict)"
    + (if $facts.judged then "; judged \($facts.judged.verdict): \($facts.judged.note)" else "; not judged yet" end) + ".\n"
    + "First page: " + (if $facts.first_page then "\($facts.first_page.seconds) s after the request, after \($facts.first_page.round_trips) round trips" else "never" end)
    + "; whole run \($facts.seconds) s, \($facts.round_trips) round trips"
    + "; finish block: \(if $facts.finished then "yes" else "no" end).\n"
  else empty end),
  (if $request != "" then "Request:\n\n" + ($request | quote) + "\n" else empty end),
  (if ($signals | length) > 0 then
    "Signals: " + ($signals | group_by(.signal) | map("\(.[0].signal) \(length)") | join(", "))
    + "; each is marked on its entry below. Turns with one: "
    + ([$marks | keys[] | tonumber + 1] | sort | map(tostring) | join(", ")) + ".\n"
  else "Signals: none.\n" end),
  ($all[] |
    .i as $i | ($marks[$i | tostring] // []) as $m |
    "## \($i + 1). " +
    (if .kind == "call" then (.tool | verb) elif .kind == "say" then "Said" elif .kind == "note" then "The run" else "Printed" end)
    + (if .failed then ", failed" else "" end)
    + (if ($m | length) > 0 then " - signal: " + ($m | map(.signal) | unique | join(", ")) else "" end)
    + " (transcript line" + (if (.lines | length) > 1 then "s \(.lines | min)-\(.lines | max)" else " \(.lines[0])" end) + ")\n",
    ($m[] | "**Signal \(.signal)** (line \(.line)): \(.text | fence)\n"),
    (if (.said // "") != "" then "Said:\n\n" + ((if .kind == "say" then 30 else 8 end) as $k | .said | cut($k; 600) | quote) + "\n" else empty end),
    (if .kind == "call" then (.tool | verb) + ":\n\n```\n" + (.call | cut(6; 300) | fence) + "\n```\n" else empty end),
    (if .kind == "call" then
        if .answer == null then "No answer in the transcript.\n"
        else "Answer" + (if .failed then " (failed)" else "" end) + ":\n\n```\n" + (.answer | cut(10; 200) | fence) + "\n```\n" end
     elif .kind == "out" then "```\n" + (.answer | cut(10; 200) | fence) + "\n```\n"
     elif .kind == "note" then .answer + "\n"
     else empty end),
    (if $i == $page_i then "**The first page answered about here:** \($facts.first_page.seconds) s after the request, after this call, round trip \($page_after) as the watcher counted them (it checks once a second).\n" else empty end)
  )
' > "$out/timeline.md"
