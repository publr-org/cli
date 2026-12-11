#!/bin/sh
# One clean-machine eval: a fresh sandbox with no Publr, one agent, one request ("Build me X
# on Publr"), one path; measured and written to a report. Run from this folder:
#
#   sh run.sh --agent claude --os linux --path no-screen --task bakery
#   sh run.sh --agent none   --os linux --path no-screen --task bakery   # the Publr half only
#
#   --agent  claude | codex | cursor | gemini | none (no agent: the steps the guide says, run
#            as a script, to check the machine and the measuring)
#   --os     linux | macos (macOS sandboxes run on Apple silicon only)
#   --path   accepted | declined | no-screen: Publr Desktop accepted, declined, or a machine
#            with no screen (Linux has none; on macOS the agent is told there is none)
#   --task   a file in tasks/ (the request, as people ask)
#   --command <file>  a `publr` command built for the sandbox's OS, used instead of the
#            released one (install.sh's PUBLR_BINARY), with this branch's install.sh, so both are tried before release
#   --keep   leave the sandbox, to look around in it (`cua sb shell <name>`)
#
# The agent's key comes from this computer's environment and is passed to the sandbox for the
# run only: ANTHROPIC_API_KEY (claude), OPENAI_API_KEY (codex), CURSOR_API_KEY (cursor),
# GEMINI_API_KEY (gemini). Nothing else of this computer goes in.
#
# Measured, into reports/<run>/: the time from the request to the first page a site the
# agent made answers (200 on its address), how often the agent asked the person something,
# whether it ended with the finish block (`publr done`), and where it failed: the last lines
# of its transcript and of each site's server log. The transcript is kept beside the report.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
agent="" os="linux" path="no-screen" task="" command="" keep=0
time_limit_s=1800
poll_s=5

while [ $# -gt 0 ]; do
    case "$1" in
        --agent) agent="$2"; shift 2 ;;
        --os) os="$2"; shift 2 ;;
        --path) path="$2"; shift 2 ;;
        --task) task="$2"; shift 2 ;;
        --command) command="$2"; shift 2 ;;
        --keep) keep=1; shift ;;
        *) sed -n '2,32p' "$0"; exit 2 ;;
    esac
done

[ -n "$agent" ] && [ -f "$here/tasks/$task.txt" ] || { sed -n '2,32p' "$0"; exit 2; }

case "$os" in
    linux) image="ghcr.io/trycua/linux:24.04" ;;
    macos) image="ghcr.io/trycua/macos:26" ;;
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

echo "run.sh: $run in sandbox $box"
cua sb create "$image" --name "$box" >/dev/null

finish() {
    if [ "$keep" = 1 ]; then
        echo "run.sh: kept: cua sb shell $box; cua sb rm $box when done"
    else
        cua sb rm "$box" >/dev/null 2>&1 || true
    fi
}
trap finish EXIT

in_box() {
    cua sb exec "$box" --timeout "$time_limit_s" -- sh -c "$1"
}

# The command built here, put where install.sh takes it from.
# With --command, this branch's install.sh too, so both are tried before release.
binary_env=""
installer="curl -fsSL https://publr.dev/install.sh | sh"
if [ -n "$command" ]; then
    cua sb cp "$command" "$box:/tmp/publr-under-test"
    cua sb cp "$here/../../install.sh" "$box:/tmp/install.sh"
    binary_env="PUBLR_BINARY=/tmp/publr-under-test"
    installer="sh /tmp/install.sh"
fi

# The agent, installed the way its own docs say, and how it runs with no one at the keyboard.
case "$agent" in
    claude)
        key="ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY:?ANTHROPIC_API_KEY is not set}"
        in_box "curl -fsSL https://claude.ai/install.sh | bash" >"$out/install-agent.log" 2>&1
        start="claude -p --output-format stream-json --verbose --dangerously-skip-permissions"
        ;;
    codex)
        key="OPENAI_API_KEY=${OPENAI_API_KEY:?OPENAI_API_KEY is not set}"
        in_box "curl -fsSL https://github.com/openai/codex/releases/latest/download/codex-\$(uname -m)-unknown-linux-musl.tar.gz | tar xz -C /usr/local/bin && mv /usr/local/bin/codex-* /usr/local/bin/codex" >"$out/install-agent.log" 2>&1
        start="codex exec --json --full-auto"
        ;;
    cursor)
        key="CURSOR_API_KEY=${CURSOR_API_KEY:?CURSOR_API_KEY is not set}"
        in_box "curl -fsS https://cursor.com/install | bash" >"$out/install-agent.log" 2>&1
        start="cursor-agent -p --force --output-format stream-json"
        ;;
    gemini)
        key="GEMINI_API_KEY=${GEMINI_API_KEY:?GEMINI_API_KEY is not set}"
        in_box "command -v npm >/dev/null || (apt-get update -q && apt-get install -yq nodejs npm); npm install -g @google/gemini-cli" >"$out/install-agent.log" 2>&1
        start="gemini --yolo --output-format json -p"
        ;;
    none)
        key=""
        start=""
        ;;
    *) echo "run.sh: unknown agent $agent" >&2; exit 2 ;;
esac

# The watcher, in the sandbox (watch.sh): when a site the agent made first answers 200.
cua sb cp "$here/watch.sh" "$box:/tmp/watch.sh"
in_box "mkdir -p /tmp/eval && date +%s > /tmp/eval/started && (nohup sh /tmp/watch.sh >/dev/null 2>&1 &)"

started=$(date +%s)
mkdir -p "$out"
printf '%s\n' "$prompt" > "$out/request.txt"

if [ "$agent" = "none" ]; then
    # The steps an agent is told to take, from publr.app/agents, with no judgement.
    in_box "mkdir -p ~/work && cd ~/work && $binary_env PUBLR_NO_BROWSER=1 $installer &&
        PUBLR_NO_BROWSER=1 ~/.local/bin/publr new $task --for \"$request\" &&
        cd ~/Publr/$task && ~/.local/bin/publr done \"The site made from the request, nothing built on it.\"" \
        >"$out/transcript.txt" 2>&1 || echo "run.sh: the steps failed" >&2
else
    quoted="$(printf '%s' "$prompt" | sed "s/'/'\\\\''/g")"
    in_box "mkdir -p ~/work && cd ~/work && $key $binary_env $start '$quoted'" \
        >"$out/transcript.txt" 2>&1 || echo "run.sh: the agent ended with an error" >&2
fi

took=$(( $(date +%s) - started ))
first_page="$(in_box 'cat /tmp/eval/first-page 2>/dev/null' || true)"
sites="$(in_box '$HOME/.local/bin/publr ls 2>&1' || true)"
logs="$(in_box 'for f in $HOME/Publr/*/.publr/serve.log; do echo "== $f"; tail -5 "$f"; done 2>/dev/null' || true)"
# Questions: the agent's lines that end in a question mark, in what it said (not tools).
questions="$(grep -o '"text": *"[^"]*?' "$out/transcript.txt" 2>/dev/null | wc -l | tr -d ' ')"
finished="no"
grep -q "is ready" "$out/transcript.txt" && finished="yes"

cat > "$out/report.md" <<EOF
# $run

| | |
|---|---|
| Agent | $agent |
| Machine | $os ($image), fresh, no Publr |
| Path | $path |
| Request | $(head -1 "$here/tasks/$task.txt") |
| First working page | ${first_page:-never} s after the request |
| Whole run | $took s |
| Questions to the person | $questions |
| Ended with the finish block | $finished |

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

echo "run.sh: report in $out/report.md (first page: ${first_page:-never} s, whole run: $took s)"
