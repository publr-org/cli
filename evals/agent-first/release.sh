#!/bin/sh
# The evals a release runs before it goes out: every task, with every agent whose key is set,
# on fresh Linux, and on macOS on each of the three paths with --macos. One run.sh per
# combination, one after another; a summary of them all in reports/release-<time>.md. Run
# from this folder, on a Mac with cua (its sandboxes are local), before the release is started:
#
#   sh release.sh --command <publr built for linux-aarch64>              # the command to release
#   sh release.sh --command <...> --macos <publr built for macos-aarch64>  # and the Desktop paths
#   sh release.sh                                                          # the released command
#
#   --command <file>  the command to release, built for Linux (aarch64 on Apple silicon); with
#            this branch's install.sh. Without it, what publr.dev/install.sh gives today.
#   --macos <file>    also on macOS (accepted, declined, no-screen), with this command built
#            for macOS. Needs the macOS image (`cua` pulls it the first time, about 24 GB).
#   --agents "<list>" which agents (default: each of claude codex cursor gemini whose key is
#            set; `none` when no key is), e.g. --agents none for the Publr half alone
#   --tasks "<list>"  which tasks (default: every tasks/*.txt)
#
# Paid: each agent run spends its API key's calls. The exit status is 1 when any run failed,
# so the release waits until they pass or the failures are agreed to.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
command="" macos="" agents="" tasks=""

while [ $# -gt 0 ]; do
    case "$1" in
        --command) command="$2"; shift 2 ;;
        --macos) macos="$2"; shift 2 ;;
        --agents) agents="$2"; shift 2 ;;
        --tasks) tasks="$2"; shift 2 ;;
        *) sed -n '2,22p' "$0"; exit 2 ;;
    esac
done

if [ -z "$agents" ]; then
    [ -n "${ANTHROPIC_API_KEY:-}" ] && agents="$agents claude"
    [ -n "${OPENAI_API_KEY:-}" ] && agents="$agents codex"
    [ -n "${CURSOR_API_KEY:-}" ] && agents="$agents cursor"
    [ -n "${GEMINI_API_KEY:-}" ] && agents="$agents gemini"
    [ -n "$agents" ] || agents="none"
fi
[ -n "$tasks" ] || tasks="$(cd "$here/tasks" && ls *.txt | sed 's/\.txt$//')"

summary="$here/reports/release-$(date +%Y%m%d-%H%M%S).md"
mkdir -p "$here/reports"
failed=0
{
    echo "# Release evals, $(date '+%Y-%m-%d %H:%M')"
    echo
    echo "Seconds and round trips are reported, not judged; a run fails when the agent was stuck"
    echo "or searched and worked around (signals), ended without the finish block, or a site's"
    echo "plugins are not what the task expects."
    echo
    echo "| Agent | Machine | Path | Task | Verdict | First page | Round trips | Signals | Report |"
    echo "|---|---|---|---|---|---|---|---|---|"
} > "$summary"

one() {
    os="$1" path="$2" agent="$3" task="$4" binary="$5"
    set -- --agent "$agent" --os "$os" --path "$path" --task "$task"
    [ -z "$binary" ] || set -- "$@" --command "$binary"
    if line="$(sh "$here/run.sh" "$@" 2>&1 | tee /dev/stderr | tail -1)"; then :; fi
    case "$line" in
        "run.sh: passed"*) verdict="passed" ;;
        *) verdict="failed"; failed=1 ;;
    esac
    report="$(printf '%s\n' "$line" | sed -n 's/.*report in \([^ ]*\).*/\1/p')"
    seconds="$(printf '%s\n' "$line" | sed -n 's/.*first page: \([^ ]*\) s.*/\1/p')"
    trips="$(printf '%s\n' "$line" | sed -n 's/.* after \([^ ]*\) round trips.*/\1/p')"
    signals="?"
    [ -f "$(dirname "$report")/signals.txt" ] && signals="$(grep -c . "$(dirname "$report")/signals.txt" || true)"
    echo "| $agent | $os | $path | $task | $verdict | ${seconds:-never} s | ${trips:-none} | $signals | ${report#"$here/"} |" >> "$summary"
}

for agent in $agents; do
    for task in $tasks; do
        one linux no-screen "$agent" "$task" "$command"
        if [ -n "$macos" ]; then
            for path in accepted declined no-screen; do
                one macos "$path" "$agent" "$task" "$macos"
            done
        fi
    done
done

echo "release.sh: summary in $summary"
cat "$summary"
[ "$failed" = 0 ]
