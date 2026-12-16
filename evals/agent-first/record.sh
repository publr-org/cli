#!/bin/sh
# One run's facts as data, for whatever reads the evals (judge.sh, a screen): run.json in the
# run's folder, made from what run.sh wrote there. run.sh calls it at the end; backfill.sh
# calls it on runs made before it existed.
#
#   sh record.sh <run folder>      # reports/<run>, or only <run>
#
# Read from the folder: report.md (the table, "Why it failed", the plugins block), signals.txt,
# versions.txt when run.sh wrote one (else the versions install.sh printed in transcript.txt),
# and the run's name (agent, machine, path, task, when run.sh began). Written, run.json:
#
#   run, agent, os, path, task, request (the task's first line), started (when run.sh began),
#   versions {command, publr: [...]} (null where unknown), first_page {seconds, round_trips}
#   (null: no site answered), round_trips (the whole run), seconds (the whole run),
#   questions, finished (the finish block, true/false), plugins {<site folder>: [names]} ([]
#   for none, null when they could not be listed), verdict (the harness's: passed/failed),
#   failures [the reasons, as report.md says them], signals [{signal, line, text}] (line: in
#   transcript.txt), judged (Dawid's, from judge.sh: kept when run.json is made again)
#
# Needs jq. The exit status is 2 when the folder has no report.md.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
[ $# -eq 1 ] || { sed -n '2,20p' "$0"; exit 2; }
out="$1"
[ -d "$out" ] || out="$here/reports/$1"
[ -f "$out/report.md" ] || { echo "record.sh: no report.md in $out" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "record.sh: needs jq" >&2; exit 2; }

run="$(basename "$out")"
report="$out/report.md"

# The run's name: <date>-<time>-<agent>-<os>-<path>-<task>; the path may hold a dash.
stamp="$(printf '%s\n' "$run" | cut -d- -f1-2)"
agent="$(printf '%s\n' "$run" | cut -d- -f3)"
os="$(printf '%s\n' "$run" | cut -d- -f4)"
task="${run##*-}"
path="${run#"$stamp-$agent-$os-"}"
path="${path%"-$task"}"
started="$(date -j -f %Y%m%d-%H%M%S "$stamp" +%Y-%m-%dT%H:%M:%S%z 2>/dev/null ||
    date -d "$(printf '%s\n' "$stamp" | sed 's/\(....\)\(..\)\(..\)-\(..\)\(..\)\(..\)/\1-\2-\3 \4:\5:\6/')" +%Y-%m-%dT%H:%M:%S%z)"

# One value of report.md's table.
row() { sed -n "s/^| $1 | \(.*\) |\$/\1/p" "$report" | head -1; }
number() { printf '%s\n' "$1" | sed -n 's/^\([0-9][0-9]*\).*/\1/p'; }

request="$(row Request)"
verdict="$(row Verdict)"
first_seconds="$(number "$(row 'First working page')")"
trips="$(row 'Round trips to it')"
first_trips="$(number "$trips")"
all_trips="$(number "$(printf '%s\n' "$trips" | sed -n 's/.*; *//p')")"
seconds="$(number "$(row 'Whole run')")"
questions="$(number "$(row 'Questions to the person')")"
finished="$(row 'Ended with the finish block')"

# The reasons, one per line, and the plugins block.
failures="$(awk '/^## / { on = ($0 == "## Why it failed") } on && /^- / { sub(/^- /, ""); print }' "$report")"
plugins="$(awk '
    /^## / { on = ($0 == "## Plugins each site ended with"); fence = 0; next }
    on && /^```/ { fence++; next }
    on && fence == 1 { print }
' "$report")"

# Versions: what run.sh asked the machine, else what install.sh printed.
command_version="" publr_versions=""
if [ -f "$out/versions.txt" ]; then
    command_version="$(sed -n 's/^command //p' "$out/versions.txt" | head -1)"
    publr_versions="$(sed -n 's/^publr //p' "$out/versions.txt")"
elif [ -f "$out/transcript.txt" ]; then
    command_version="$(grep -oE 'publr [0-9]+\.[0-9]+\.[0-9]+ \(' "$out/transcript.txt" | head -1 | cut -d' ' -f2 || true)"
    publr_versions="$(grep -oE 'Publr [0-9]+\.[0-9]+\.[0-9]+ kept' "$out/transcript.txt" | cut -d' ' -f2 | sort -u || true)"
fi

# Dawid's verdict: kept from run.json, else read back from report.md's "Judged" row.
judged="null"
[ ! -f "$out/run.json" ] || judged="$(jq -c '.judged // null' "$out/run.json" 2>/dev/null || echo null)"
if [ "$judged" = "null" ] && [ -n "$(row Judged)" ]; then
    judged="$(row Judged | jq -R -c 'capture("^(?<verdict>passed|failed) \\((?<at>[^)]*)\\): (?<note>.*)$") // null
        | if . then .note |= gsub("\\\\\\|"; "|") else . end')"
fi

signals=""
[ ! -f "$out/signals.txt" ] || signals="$(cat "$out/signals.txt")"

lines() { jq -R -s 'split("\n") | map(select(length > 0))'; }
num() { [ -n "$1" ] && printf '%s' "$1" || printf 'null'; }

jq -n \
    --arg run "$run" --arg agent "$agent" --arg os "$os" --arg path "$path" --arg task "$task" \
    --arg request "$request" --arg started "$started" \
    --arg command_version "$command_version" \
    --argjson publr_versions "$(printf '%s\n' "$publr_versions" | lines)" \
    --argjson first_seconds "$(num "$first_seconds")" --argjson first_trips "$(num "$first_trips")" \
    --argjson all_trips "$(num "$all_trips")" --argjson seconds "$(num "$seconds")" \
    --argjson questions "$(num "$questions")" --arg finished "$finished" \
    --arg plugins "$plugins" --arg verdict "$verdict" \
    --argjson failures "$(printf '%s\n' "$failures" | lines)" \
    --arg signals "$signals" --argjson judged "$judged" '
{
    run: $run,
    agent: $agent,
    os: $os,
    path: $path,
    task: $task,
    request: $request,
    started: $started,
    versions: {
        command: (if $command_version == "" then null else $command_version end),
        publr: (if $publr_versions == [] then null else $publr_versions end),
    },
    first_page: (if $first_seconds == null then null else { seconds: $first_seconds, round_trips: $first_trips } end),
    round_trips: $all_trips,
    seconds: $seconds,
    questions: $questions,
    finished: ($finished == "yes"),
    plugins: (reduce ($plugins | split("\n")[] | select(length > 0 and . != "no site") | capture("^(?<site>[^ ]+) (?<name>.+)$")) as $p
        ({}; if $p.name == "?" then .[$p.site] = null
             elif $p.name == "-" then .[$p.site] //= []
             else .[$p.site] = ((.[$p.site] // []) + [$p.name]) end)),
    verdict: $verdict,
    failures: $failures,
    signals: [$signals | split("\n")[] | select(length > 0) | capture("^(?<signal>[^|]*)\\|(?<line>[0-9]+)\\|(?<text>.*)$") | .line |= tonumber],
    judged: $judged,
}' > "$out/run.json.new"
mv "$out/run.json.new" "$out/run.json"
