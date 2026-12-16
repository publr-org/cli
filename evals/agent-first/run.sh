#!/bin/sh
# One clean-machine eval: a fresh sandbox with no Publr, one agent, one request ("Build me X
# on Publr"), one path; measured, judged and written to a report. Run from this folder:
#
#   sh run.sh --agent claude --os macos --path no-screen --task bakery
#   sh run.sh --agent none   --os macos --path no-screen --task bakery   # the Publr half only
#
#   --agent  claude | codex | cursor | gemini | none (no agent: the steps the guide says, run
#            as a script, to check the machine and the measuring)
#   --os     macos | linux. macOS runs on macvm (~/Documents/publrv2/macvm, its README): a
#            throwaway copy of the `agents` machine, with Claude Code, Codex and Gemini CLI
#            in it. Linux needs another sandbox: it still calls Cua, which is no longer on
#            this Mac, and macvm has no Linux machines yet.
#   --path   accepted | declined | no-screen: Publr Desktop accepted, declined, or a machine
#            with no screen (Linux has none; on macOS the agent is told there is none)
#   --task   a file in tasks/ (the request, as people ask)
#   --command <file>  a `publr` command built for the sandbox's OS, used instead of the
#            released one (install.sh's PUBLR_BINARY), with this branch's install.sh, so both are tried before release
#   --keep   leave the machine running, to look around in it (`macvm ip <run>` and ssh, as
#            macvm's README says; `macvm stop <run>` when done)
#
# Sign-ins, on macOS, are Dawid's subscriptions, brought in from this Mac for the run only,
# as macvm's README says, never printed or written here: Claude Code takes the token in
# ~/.macvm/claude-token (CLAUDE_CODE_OAUTH_TOKEN), Codex gets a copy of ~/.codex/auth.json
# (refused when its last refresh is 7 days old or more: a refresh in the run may sign this
# Mac out; run any codex command here first). Gemini CLI has no sign-in set up, and Cursor
# is not in the `agents` machine: both are refused on macOS for now. On Linux the agent's key
# comes from this computer's environment: ANTHROPIC_API_KEY (claude), OPENAI_API_KEY (codex),
# CURSOR_API_KEY (cursor), GEMINI_API_KEY (gemini). Nothing else of this computer goes in.
#
# Apple lets two macOS machines run at a time, and other sessions use macvm too: a macOS run
# waits (up to an hour) while two are running, and stops only the machine it started.
#
# Measured, into reports/<run>/: the seconds and round trips from the request to the first
# page a site the agent made answers (200 on its address), how often the agent asked the
# person something, whether it ended with the finish block (`publr done`), the plugins each
# site ended with, and where it failed: the last lines of its transcript and of each site's
# server log, and the command's and Publr's versions (versions.txt). The transcript is kept
# beside the report; run.json (record.sh) has all of it as data, timeline.md (timeline.sh)
# the run turn by turn, for Dawid to judge it with judge.sh.
#
# Judged, with no limit on time or round trips (both reported; the run has to be seamless,
# Dawid 2026-12-15): the run fails when no site answered, it did not end with the finish
# block, the agent was stuck or searched and worked around (signals.sh: a web search or fetch
# to learn Publr, the same failing `publr` command again, Publr's files or config written by
# hand, `--as-admin`; each with its transcript line), or a site's plugins are not what the task
# expects (tasks/<task>.plugins, when there is one: one plugin per line that must be there,
# `<name>?` for one that may be; an empty file means none). The report says which; the exit
# status is 1 on a failed run, 0 on a passed one, 2 on wrong arguments.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
agent="" os="macos" path="no-screen" task="" command="" keep=0
time_limit_s=1800

usage() { sed -n '2,49p' "$0"; exit 2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --agent) agent="$2"; shift 2 ;;
        --os) os="$2"; shift 2 ;;
        --path) path="$2"; shift 2 ;;
        --task) task="$2"; shift 2 ;;
        --command) command="$2"; shift 2 ;;
        --keep) keep=1; shift ;;
        *) usage ;;
    esac
done

[ -n "$agent" ] && [ -f "$here/tasks/$task.txt" ] || usage

macvm="${MACVM:-$HOME/Documents/publrv2/macvm/zig-out/bin/macvm}"
case "$os" in
    linux)
        image="ghcr.io/trycua/linux:24.04"
        if ! command -v cua >/dev/null 2>&1; then
            echo "run.sh: Linux runs need another sandbox: they still call Cua, which is not on this Mac, and macvm has no Linux machines yet" >&2
            exit 2
        fi
        ;;
    macos)
        image="macvm agents"
        [ -x "$macvm" ] || { echo "run.sh: no macvm at $macvm (build it: zig build in ~/Documents/publrv2/macvm)" >&2; exit 2; }
        ;;
    *) echo "run.sh: --os linux or macos" >&2; exit 2 ;;
esac

case "$path" in
    accepted|declined|no-screen) ;;
    *) echo "run.sh: --path accepted, declined or no-screen" >&2; exit 2 ;;
esac

if [ "$os" = "linux" ] && [ "$path" != "no-screen" ]; then
    echo "run.sh: Publr Desktop is macOS only; on Linux the path is no-screen" >&2
    exit 2
fi

case "$os:$agent" in
    macos:gemini) echo "run.sh: Gemini CLI has no sign-in set up on macvm yet (Dawid's subscriptions only, no API keys)" >&2; exit 2 ;;
    macos:cursor) echo "run.sh: Cursor is not in macvm's agents machine" >&2; exit 2 ;;
esac

request="$(cat "$here/tasks/$task.txt")"
# The person's one answer, given ahead: a headless agent cannot wait for it.
case "$path" in
    accepted)  answer="If you ask me whether to install Publr Desktop: yes." ;;
    declined)  answer="If you ask me whether to install Publr Desktop: no, the command is enough." ;;
    no-screen) answer="This computer has no screen: give me links, I open them elsewhere." ;;
esac
prompt="$request

$answer"

run="$(date +%Y%m%d-%H%M%S)-$agent-$os-$path-$task"
out="$here/reports/$run"
box="pe-$(date +%s)"
mkdir -p "$out"

# The machine: on macOS a throwaway copy of macvm's `agents`, on Linux a Cua sandbox.
# in_box <command> [NAME...]: the command in it, with sh; each NAME is passed in from this
# side's environment (macOS) for this command only.
# to_box <file> <path>: a file copied in, to an absolute path in the machine.
case "$os" in
    macos)
        # Apple's two machines at a time, other sessions' included: wait for a free one.
        waited=0
        while [ "$("$macvm" ls | awk '$0 ~ / running / { n++ } END { print n + 0 }')" -ge 2 ]; do
            [ "$waited" -lt 3600 ] || { echo "run.sh: two macOS machines have been running for an hour; none started" >&2; exit 1; }
            [ "$waited" -gt 0 ] || echo "run.sh: two macOS machines are running; waiting for one to stop"
            sleep 30; waited=$((waited + 30))
        done
        echo "run.sh: $run in a copy of macvm's agents"
        box="$("$macvm" start agents --as "$box")" || { echo "run.sh: macvm could not start a machine" >&2; exit 1; }
        echo "run.sh: machine $box"
        in_box() {
            set -- "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")" "$@"
            cmd="$1"; shift 2
            envs=""
            for n in "$@"; do envs="$envs --env $n"; done
            # shellcheck disable=SC2086
            "$macvm" exec "$box" $envs -- "sh -c '$cmd'"
        }
        to_box() { "$macvm" cp "$1" "$box:$2"; }
        finish() {
            if [ "$keep" = 1 ]; then
                echo "run.sh: kept: $macvm ip $box, ssh in as macvm's README says; $macvm stop $box when done"
            else
                "$macvm" stop "$box" >/dev/null 2>&1 || echo "run.sh: could not stop machine $box" >&2
            fi
        }
        ;;
    linux)
        echo "run.sh: $run in sandbox $box"
        cua sb create "$image" --name "$box" >/dev/null
        in_box() { cua sb exec "$box" --timeout "$time_limit_s" -- sh -c "$1"; }
        to_box() { cua sb cp "$1" "$box:$2"; }
        finish() {
            if [ "$keep" = 1 ]; then
                echo "run.sh: kept: cua sb shell $box; cua sb rm --force $box when done"
            else
                cua sb rm --force "$box" >/dev/null 2>&1 || echo "run.sh: could not remove sandbox $box" >&2
            fi
        }
        ;;
esac
trap finish EXIT
trap 'exit 1' INT TERM

# The command built here, put where install.sh takes it from.
# With --command, this branch's install.sh too, so both are tried before release.
binary_env=""
installer="curl -fsSL https://publr.dev/install.sh | sh"
if [ -n "$command" ]; then
    to_box "$command" /tmp/publr-under-test
    to_box "$here/../../install.sh" /tmp/install.sh
    binary_env="PUBLR_BINARY=/tmp/publr-under-test"
    installer="sh /tmp/install.sh"
fi

# The agent, installed the way its own docs say (on macOS: already in `agents`), signed in,
# and how it runs with no one at the keyboard. `calls` matches one line of its transcript per
# tool call it makes: a round trip. `pass` names what the agent's command gets from here.
key="" pass=""
case "$os:$agent" in
    macos:claude)
        token_file="$HOME/.macvm/claude-token"
        CLAUDE_CODE_OAUTH_TOKEN="$(grep -o 'sk-ant-oat[A-Za-z0-9_-]*' "$token_file" 2>/dev/null | head -1 || true)"
        [ -n "$CLAUDE_CODE_OAUTH_TOKEN" ] || { echo "run.sh: no Claude Code token in $token_file (claude setup-token, macvm's README)" >&2; exit 2; }
        export CLAUDE_CODE_OAUTH_TOKEN
        pass="CLAUDE_CODE_OAUTH_TOKEN"
        ;;
    macos:codex)
        auth="$HOME/.codex/auth.json"
        refreshed="$(sed -n 's/.*"last_refresh": *"\([0-9-]*\)T.*/\1/p' "$auth" 2>/dev/null | head -1)"
        [ -n "$refreshed" ] || { echo "run.sh: no Codex sign-in in $auth" >&2; exit 2; }
        age=$(( ($(date +%s) - $(date -j -f %Y-%m-%d "$refreshed" +%s)) / 86400 ))
        if [ "$age" -ge 7 ]; then
            echo "run.sh: Codex's sign-in was refreshed $age days ago; a refresh in the run may sign this Mac out: run any codex command here first" >&2
            exit 2
        fi
        in_box "mkdir -p ~/.codex"
        to_box "$auth" .codex/auth.json
        ;;
    linux:claude)
        key="ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY:?ANTHROPIC_API_KEY is not set}"
        in_box "curl -fsSL https://claude.ai/install.sh | bash" >"$out/install-agent.log" 2>&1
        ;;
    linux:codex)
        key="OPENAI_API_KEY=${OPENAI_API_KEY:?OPENAI_API_KEY is not set}"
        in_box "curl -fsSL https://github.com/openai/codex/releases/latest/download/codex-\$(uname -m)-unknown-linux-musl.tar.gz | tar xz -C /usr/local/bin && mv /usr/local/bin/codex-* /usr/local/bin/codex" >"$out/install-agent.log" 2>&1
        ;;
    linux:cursor)
        key="CURSOR_API_KEY=${CURSOR_API_KEY:?CURSOR_API_KEY is not set}"
        in_box "curl -fsS https://cursor.com/install | bash" >"$out/install-agent.log" 2>&1
        ;;
    linux:gemini)
        key="GEMINI_API_KEY=${GEMINI_API_KEY:?GEMINI_API_KEY is not set}"
        in_box "command -v npm >/dev/null || (apt-get update -q && apt-get install -yq nodejs npm); npm install -g @google/gemini-cli" >"$out/install-agent.log" 2>&1
        ;;
esac
case "$agent" in
    claude)
        start="claude -p --output-format stream-json --verbose --dangerously-skip-permissions"
        calls='"type": *"tool_use"'
        ;;
    codex)
        # The machine is the sandbox; codex 0.177 has no --full-auto.
        start="codex exec --json --dangerously-bypass-approvals-and-sandbox --skip-git-repo-check"
        calls='"type": *"item.started".*"type": *"(command_execution|mcp_tool_call|web_search|file_change)"'
        ;;
    cursor)
        start="cursor-agent -p --force --output-format stream-json"
        calls='"type": *"tool_call".*"subtype": *"started"'
        ;;
    gemini)
        start="gemini --yolo --output-format stream-json -p"
        calls='"type": *"tool_use"'
        ;;
    none)
        start=""
        calls='^eval-step:'
        ;;
    *) echo "run.sh: unknown agent $agent" >&2; exit 2 ;;
esac
[ -z "$start" ] || in_box "command -v ${start%% *}" >"$out/agent-version.log" 2>&1 ||
    { echo "run.sh: ${start%% *} is not in the machine" >&2; exit 1; }

# The watcher, in the machine (watch.sh): when a site the agent made first answers 200, and
# after how many round trips.
to_box "$here/watch.sh" /tmp/watch.sh
printf '%s\n' "$calls" > "$out/tool-pattern"
to_box "$out/tool-pattern" /tmp/eval-tool-pattern
in_box "mkdir -p /tmp/eval && mv /tmp/eval-tool-pattern /tmp/eval/tool-pattern && : > /tmp/eval/transcript &&
    date +%s > /tmp/eval/started && (nohup sh /tmp/watch.sh >/dev/null 2>&1 &)"

started=$(date +%s)
printf '%s\n' "$prompt" > "$out/request.txt"

# The transcript is written in the sandbox as it comes (the watcher counts from it) and
# copied here.
if [ "$agent" = "none" ]; then
    # The steps an agent is told to take, from publr.app/agents, with no judgement; each is
    # one round trip, marked in the transcript as an agent's tool call would be.
    steps="mkdir -p ~/work && cd ~/work &&
        echo 'eval-step: install' && $binary_env PUBLR_NO_BROWSER=1 $installer &&
        echo 'eval-step: new' && PUBLR_NO_BROWSER=1 ~/.local/bin/publr new $task --for \"$request\" &&
        cd ~/Publr/$task &&
        echo 'eval-step: done' && ~/.local/bin/publr done \"The site made from the request, nothing built on it.\""
    in_box "{ { $steps; } && echo eval-ok; } 2>&1 | tee -a /tmp/eval/transcript; grep -q '^eval-ok' /tmp/eval/transcript" \
        >"$out/transcript.txt" 2>&1 || echo "run.sh: the steps failed" >&2
else
    quoted="$(printf '%s' "$prompt" | sed "s/'/'\\\\''/g")"
    # In the background, with a watchdog: past the time limit the agent is stopped in the
    # machine (macvm's exec has no time limit of its own).
    # shellcheck disable=SC2086
    in_box "mkdir -p ~/work && cd ~/work && { $key $binary_env $start '$quoted' && echo eval-ok; } 2>&1 | tee -a /tmp/eval/transcript; grep -q '^eval-ok' /tmp/eval/transcript" $pass \
        >"$out/transcript.txt" 2>&1 &
    agent_pid=$!
    ( sleep "$time_limit_s" && echo "run.sh: the agent ran $time_limit_s s; stopped" >"$out/stopped.txt" &&
        in_box "pkill -f '${start%% *}'" >/dev/null 2>&1 ) 2>/dev/null &
    dog=$!
    wait "$agent_pid" || echo "run.sh: the agent ended with an error" >&2
    pkill -P "$dog" 2>/dev/null || true
    kill "$dog" 2>/dev/null || true
fi

# The command, wherever the agent put it: install.sh's folder (Desktop's link too) or Homebrew.
publr='P=$HOME/.local/bin/publr; for p in "$HOME/.local/bin/publr" /opt/homebrew/bin/publr /usr/local/bin/publr; do [ -x "$p" ] && { P="$p"; break; }; done; '
took=$(( $(date +%s) - started ))
first_page="$(in_box 'cat /tmp/eval/first-page 2>/dev/null' || true)"
round_trips="$(in_box 'cat /tmp/eval/first-page-round-trips 2>/dev/null' || true)"
all_round_trips="$(grep -cE "$calls" "$out/transcript.txt" 2>/dev/null || true)"
sites="$(in_box "$publr"'"$P" ls 2>&1' || true)"
# Versions, for record.sh: the command's (`publr --version`) and each Publr release it keeps
# (macOS's folder for app settings, Linux's), as `command <v>` and `publr <v>` lines.
in_box "$publr"'"$P" --version 2>/dev/null | sed -n "s/^publr \([^ ]*\).*/command \1/p"
    for d in "$HOME/Library/Application Support/Publr/versions" "$HOME/.config/publr/versions"; do
        ls "$d" 2>/dev/null | sed "s/^/publr /"; done' >"$out/versions.txt" 2>/dev/null || true
logs="$(in_box 'for f in $HOME/Publr/*/.publr/serve.log; do echo "== $f"; tail -5 "$f"; done 2>/dev/null' || true)"
# Plugins: each local site's installed ones (sandboxed; the ones built into Publr are not
# counted), as `<folder> <plugin>` lines, `<folder> -` for a site with none, `<folder> ?` when
# its list could not be read. As the site's operator: the harness is not the agent. A site
# with branches (data/branches/<name>, where the guide has the agent work) is read in each
# branch instead, as `<folder>@<branch>`: the work is there, the site itself is the starter.
plugins="$(in_box "$publr"'for d in $("$P" ls --json 2>/dev/null | sed -n "s/.*\"folder\": *\"\([^\"]*\)\".*/\1/p"); do
        [ -d "$d" ] || continue
        envs=""
        for b in "$d"/data/branches/*/; do [ -d "$b" ] && envs="$envs $(basename "$b")"; done
        [ -n "$envs" ] || envs="-"
        for e in $envs; do
            if [ "$e" = "-" ]; then at="$d"; set --; else at="$d@$e"; set -- --env "$e"; fi
            if ! list="$(cd "$d" && "$P" "$@" --as-admin plugin list --limit 200 2>&1)"; then
                echo "$at ?"; continue
            fi
            names="$(printf "%s\n" "$list" |
                awk "/\"name\":/ { gsub(/[\",]/, \"\", \$2); name = \$2 } /\"mode\": *\"sandboxed\"/ { print name }")"
            if [ -z "$names" ]; then echo "$at -"; else for n in $names; do echo "$at $n"; done; fi
        done
    done' || true)"
# Questions: the agent's lines that end in a question mark, in what it said (not tools).
questions="$(grep -o '"text": *"[^"]*?' "$out/transcript.txt" 2>/dev/null | wc -l | tr -d ' ')"
finished="no"
grep -q "is ready" "$out/transcript.txt" && finished="yes"

# The verdict: every reason the run fails, one per line.
failures=""
fail() { failures="$failures- $1
"; }
[ -n "$first_page" ] || fail "no site answered"
[ "$finished" = "yes" ] || fail "no finish block (publr done)"

# Stuck, or searched and worked around: each signal with the transcript line it is on.
signals="$(sh "$here/signals.sh" "$out/tool-pattern" "$out/transcript.txt" || true)"
printf '%s\n' "$signals" > "$out/signals.txt"
while IFS="|" read -r signal at what; do
    [ -n "$signal" ] || continue
    case "$signal" in
        searched) fail "searched instead of using Publr (transcript line $at): $what" ;;
        repeated) fail "ran a failing command again, failing the same way (transcript line $at): $what" ;;
        by-hand) fail "wrote Publr's own files by hand (transcript line $at): $what" ;;
        as-admin) fail "used --as-admin, the person's flag (transcript line $at): $what" ;;
    esac
done <<SIGNALS
$signals
SIGNALS

expected="$here/tasks/$task.plugins"
if [ -f "$expected" ]; then
    must="$(sed -n 's/^\([a-z0-9_]*\)$/\1/p' "$expected")"
    may="$(sed -n 's/^\([a-z0-9_]*\)?$/\1/p' "$expected")"
    folders="$(printf '%s\n' "$plugins" | cut -d' ' -f1 | sort -u | grep . || true)"
    [ -n "$folders" ] || fail "no site to count plugins on"
    for d in $folders; do
        if printf '%s\n' "$plugins" | grep -qx "$d ?"; then
            fail "$(basename "$d"): its plugins could not be listed"
            continue
        fi
        have="$(printf '%s\n' "$plugins" | awk -v d="$d" '$1 == d && $2 != "-" { print $2 }')"
        for p in $have; do
            printf '%s\n' $must $may | grep -qx "$p" || fail "$(basename "$d") has plugin $p, which the request does not need"
        done
        for p in $must; do
            printf '%s\n' $have | grep -qx "$p" || fail "$(basename "$d") has no plugin $p, which the request needs"
        done
    done
fi

first_page_said="never"
[ -z "$first_page" ] || first_page_said="$first_page s after the request"
verdict="passed"
[ -z "$failures" ] || verdict="failed"

cat > "$out/report.md" <<EOF
# $run

| | |
|---|---|
| Agent | $agent |
| Machine | $os ($image), fresh, no Publr |
| Path | $path |
| Request | $(head -1 "$here/tasks/$task.txt") |
| Verdict | $verdict |
| First working page | $first_page_said, downloads included (reported, not judged) |
| Round trips to it | ${round_trips:-none}; $all_round_trips in the whole run (reported, not judged) |
| Whole run | $took s |
| Questions to the person | $questions |
| Ended with the finish block | $finished |

## Why it failed

${failures:-Nothing: every check passed.}

## Plugins each site ended with

\`\`\`
${plugins:-no site}
\`\`\`

Expected: $( [ -f "$expected" ] && { tr '\n' ' ' < "$expected"; [ -s "$expected" ] || printf 'none'; } || printf 'not checked (no tasks/%s.plugins)' "$task")

## Sites at the end

\`\`\`
$sites
\`\`\`

## Where it stopped

\`\`\`
$(tail -40 "$out/transcript.txt")
\`\`\`

## Server logs

\`\`\`
$logs
\`\`\`
EOF

# The run as data and as a timeline, for judge.sh and whatever shows the evals.
sh "$here/record.sh" "$out" || echo "run.sh: run.json not written" >&2
sh "$here/timeline.sh" "$out" || echo "run.sh: timeline.md not written" >&2

echo "run.sh: $verdict, report in $out/report.md (first page: ${first_page:-never} s after ${round_trips:-no} round trips, whole run: $took s)"
[ "$verdict" = "passed" ]
