#!/bin/sh
# The evals a release runs before it goes out: every task, with every agent signed in, on
# fresh macOS (macvm) on each of the three paths (Publr Desktop accepted, declined, no
# screen), and on fresh Linux when there is a sandbox for it. One run.sh per combination, one
# after another (one machine at a time); a summary of them all in reports/release-<time>.md,
# with an empty "Judged" column that judge.sh fills with Dawid's verdict on each run.
# Run from this folder, on the Mac with macvm, before the release is started:
#
#   sh release.sh                                       # the released command (install.sh's)
#   sh release.sh --macos-command <publr for macos-aarch64> [--command <publr for linux>]
#
#   --macos-command <file>  the command to release, built for macOS, with this branch's
#            install.sh. Without it, what publr.dev/install.sh gives today.
#   --command <file>  the same for Linux (aarch64 on Apple silicon).
#   --agents "<list>" which agents (default: claude and codex, signed in with Dawid's
#            subscriptions as macvm's README says; `none` for the Publr half alone). Gemini
#            CLI has no sign-in on macvm yet and Cursor is not in its machine: run.sh refuses
#            both on macOS, and the summary says so.
#   --tasks "<list>"  which tasks (default: every tasks/*.txt)
#   --paths "<list>"  which macOS paths (default: accepted declined no-screen)
#
# Linux runs need another sandbox: run.sh still calls Cua there, which is not on this Mac,
# and macvm has no Linux machines yet; they run only when `cua` is installed, and the summary
# says when they did not. The exit status is 1 when any run failed, so the release waits
# until they pass or the failures are agreed to.
set -eu

here="$(cd "$(dirname "$0")" && pwd)"
command="" macos_command="" agents="claude codex" tasks="" paths="accepted declined no-screen"

while [ $# -gt 0 ]; do
    case "$1" in
        --command) command="$2"; shift 2 ;;
        --macos-command) macos_command="$2"; shift 2 ;;
        --agents) agents="$2"; shift 2 ;;
        --tasks) tasks="$2"; shift 2 ;;
        --paths) paths="$2"; shift 2 ;;
        *) sed -n '2,26p' "$0"; exit 2 ;;
    esac
done

[ -n "$tasks" ] || tasks="$(cd "$here/tasks" && ls *.txt | sed 's/\.txt$//')"
linux=0
command -v cua >/dev/null 2>&1 && linux=1

summary="$here/reports/release-$(date +%Y%m%d-%H%M%S).md"
mkdir -p "$here/reports"
failed=0
{
    echo "# Release evals, $(date '+%Y-%m-%d %H:%M')"
    echo
    echo "Seconds and round trips are reported, not judged; a run fails when the agent was stuck"
    echo "or searched and worked around (signals), ended without the finish block, or a site's"
    echo "plugins are not what the task expects. macOS on macvm (a fresh copy of \`agents\`);"
    [ "$linux" = 1 ] && echo "Linux on Cua." || echo "Linux not run: it needs another sandbox (no Cua here, no Linux machines in macvm yet)."
    echo "Judged: Dawid's verdict after reading the run (judge.sh), empty until he gives it."
    echo
    echo "| Agent | Machine | Path | Task | Verdict | Judged | First page | Round trips | Signals | Report |"
    echo "|---|---|---|---|---|---|---|---|---|---|"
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
    [ -n "$report" ] && [ -f "$(dirname "$report")/signals.txt" ] && signals="$(grep -c . "$(dirname "$report")/signals.txt" || true)"
    [ -n "$report" ] || report="(no run: ${line#run.sh: })"
    echo "| $agent | $os | $path | $task | $verdict |  | ${seconds:-never} s | ${trips:-none} | $signals | ${report#"$here/"} |" >> "$summary"
}

for agent in $agents; do
    for task in $tasks; do
        for path in $paths; do
            one macos "$path" "$agent" "$task" "$macos_command"
        done
        [ "$linux" = 0 ] || one linux no-screen "$agent" "$task" "$command"
    done
done

echo "release.sh: summary in $summary"
cat "$summary"
[ "$failed" = 0 ]
